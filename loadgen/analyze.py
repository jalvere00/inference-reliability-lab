"""Compute the SLIs in docs/slo.md from load generator logs.

    python analyze.py run.jsonl [more.jsonl ...] [--include-warmup]

One file: full report (SLO table, errors, outages). Several files (e.g. a concurrency sweep): one row per file.
Lines that aren't JSON (e.g. pip output in a pod log) are ignored.
"""

import argparse
import json
import math
from collections import Counter

BUDGET = 0.01  # 99.0% availability
SLOS = [  # (name, field, percentile, threshold seconds)
    ("TTFT p50", "ttft", 50, 0.5),
    ("TTFT p95", "ttft", 95, 2.0),
    ("TPOT p95", "tpot", 95, 0.1),
    ("E2E p50", "e2e", 50, 8.0),
    ("E2E p95", "e2e", 95, 15.0),
]


def load(path):
    start, reqs = {}, []
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            if not isinstance(rec, dict):
                continue
            if rec.get("type") == "start":
                start = rec
            elif rec.get("type") == "request":
                if rec["ok"] and rec["ttft"] is not None and (rec["output_tokens"] or 0) > 1:
                    rec["tpot"] = (rec["e2e"] - rec["ttft"]) / (rec["output_tokens"] - 1)
                reqs.append(rec)
    return start, sorted(reqs, key=lambda r: r["start"])


def pct(values, p):
    """Nearest-rank percentile."""
    if not values:
        return None
    values = sorted(values)
    return values[max(0, math.ceil(p / 100 * len(values)) - 1)]


def outages(reqs):
    """Runs of consecutive failed requests (by start time). Recovery = first failure to next success."""
    out, cur = [], None
    for r in reqs:
        if not r["ok"]:
            if cur is None:
                cur = {"first_fail": r["start"], "failed": 0}
            cur["failed"] += 1
        elif cur is not None:
            cur["recovered"] = r["start"]
            out.append(cur)
            cur = None
    if cur is not None:
        cur["recovered"] = None
        out.append(cur)
    return out


def summarize(path, include_warmup):
    start, reqs = load(path)
    counted = [r for r in reqs if include_warmup or not r["warmup"]]
    ok = [r for r in counted if r["ok"]]
    s = {"path": path, "label": start.get("label", path), "args": start.get("args", {}), "reqs": counted, "ok": ok}
    s["n"], s["n_ok"] = len(counted), len(ok)
    s["availability"] = len(ok) / len(counted) if counted else None
    s["budget"] = BUDGET * len(counted)
    s["budget_used"] = (len(counted) - len(ok)) / s["budget"] if counted else None
    span = (counted[-1]["start"] + counted[-1]["e2e"] - counted[0]["start"]) if counted else 0
    s["span"] = span
    s["req_s"] = len(ok) / span if span else None
    s["tok_s"] = sum(r["output_tokens"] or 0 for r in ok) / span if span else None
    for name, field, p, _ in SLOS:
        s[name] = pct([r[field] for r in ok if r.get(field) is not None], p)
    s["prompt_tokens"] = sum(r["prompt_tokens"] or 0 for r in ok) / len(ok) if ok else None
    s["output_tokens"] = sum(r["output_tokens"] or 0 for r in ok) / len(ok) if ok else None
    return s


def fmt(v, unit=""):
    if v is None:
        return "n/a"
    if unit == "s":  # latency: ms below one second
        return f"{v * 1000:.0f} ms" if v < 1 else f"{v:.2f} s"
    if unit == "%":
        return f"{v * 100:.2f}%"
    return f"{v:.2f}"


def report(s):
    print(f"## {s['label']}\n")
    a = s["args"]
    print(f"Concurrency {a.get('concurrency', '?')}, {s['n']} requests counted over {s['span'] / 60:.1f} min "
          f"(warm-up excluded), {fmt(s['req_s'])} req/s, {fmt(s['tok_s'])} output tok/s.")
    print(f"Mean prompt {fmt(s['prompt_tokens'])} tokens, mean output {fmt(s['output_tokens'])} tokens.\n")
    print("| SLI | Measured | SLO | Met |\n| --- | --- | --- | --- |")
    met = s["availability"] is not None and s["availability"] >= 1 - BUDGET
    print(f"| Availability | {fmt(s['availability'], '%')} | >= {(1 - BUDGET) * 100:.1f}% | {'yes' if met else 'NO'} |")
    for name, _, _, limit in SLOS:
        v = s[name]
        print(f"| {name} | {fmt(v, 's')} | <= {fmt(limit, 's')} | {'yes' if v is not None and v <= limit else 'NO'} |")
    print(f"\nError budget: {s['budget']:.1f} failed requests allowed, "
          f"{s['n'] - s['n_ok']} failed = **{fmt(s['budget_used'], '%')} of budget**.")

    errors = Counter((r.get("status"), r.get("error", "")[:80]) for r in s["reqs"] if not r["ok"])
    if errors:
        print("\n| Status | Error | Count |\n| --- | --- | --- |")
        for (status, err), n in errors.most_common(10):
            print(f"| {status} | {err.replace('|', '/')} | {n} |")

    outs = outages(s["reqs"])
    if outs:
        t0 = s["reqs"][0]["start"]
        print("\n| Outage start (s into run) | Failed requests | Time to recover |\n| --- | --- | --- |")
        for o in outs:
            ttr = f"{o['recovered'] - o['first_fail']:.1f} s" if o["recovered"] else "not recovered"
            print(f"| {o['first_fail'] - t0:.1f} | {o['failed']} | {ttr} |")
    print()


def sweep(rows):
    print("| Run | Concurrency | Req/s | Output tok/s | TTFT p50 | TTFT p95 | TPOT p95 | E2E p95 | Availability |")
    print("| --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    for s in rows:
        print(f"| {s['label']} | {s['args'].get('concurrency', '?')} | {fmt(s['req_s'])} | {fmt(s['tok_s'])} "
              f"| {fmt(s['TTFT p50'], 's')} | {fmt(s['TTFT p95'], 's')} | {fmt(s['TPOT p95'], 's')} "
              f"| {fmt(s['E2E p95'], 's')} | {fmt(s['availability'], '%')} |")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("files", nargs="+")
    p.add_argument("--include-warmup", action="store_true")
    args = p.parse_args()
    rows = [summarize(f, args.include_warmup) for f in args.files]
    if len(rows) == 1:
        report(rows[0])
    else:
        sweep(rows)


if __name__ == "__main__":
    main()
