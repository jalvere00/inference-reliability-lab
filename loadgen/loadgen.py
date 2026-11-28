"""Closed-loop load generator for the vLLM chat endpoint (docs/slo.md, reference workload).

N workers each send one streaming chat request at a time, back to back, for a fixed duration.
Every request becomes one JSON line on stdout: this log is the SLO source of truth.

    python loadgen.py --url http://vllm.inference.svc:8000 --concurrency 8 --duration 1920 --warmup 120

Needs httpx (pip install httpx==0.28.1).
"""

import argparse
import asyncio
import json
import random
import sys
import time
import uuid

import httpx

# Plain words for synthetic prompts. A random order per request means no two prompts share a prefix,
# so vLLM's prefix cache can't make prefill look cheaper than it is.
WORDS = (
    "system network request latency token model memory server cluster queue batch stream node "
    "metric alert budget window error failure recovery capacity load test drill signal trace "
    "cache disk weight engine kernel graph tensor layer output input prompt client service "
    "region zone spot price hour minute second record table chart value range limit target"
).split()


def make_prompt(rng: random.Random, words: int) -> str:
    body = " ".join(rng.choice(WORDS) for _ in range(words))
    return f"Request {uuid.uuid4()}. Summarise these notes as a short report:\n{body}"


async def one_request(client, args, rng, worker, t0):
    payload = {
        "model": args.model,
        "messages": [{"role": "user", "content": make_prompt(rng, args.prompt_words)}],
        "max_tokens": args.max_tokens,
        # Always generate exactly max_tokens, so output length is part of the workload, not the model's choice.
        "ignore_eos": True,
        "stream": True,
        "stream_options": {"include_usage": True},
    }
    rec = {"type": "request", "worker": worker, "start": time.time()}
    rec["warmup"] = rec["start"] - t0 < args.warmup
    begin = time.perf_counter()
    ttft = None
    done = False
    usage = {}
    finish = None
    try:
        # httpx timeouts are per read; the SLO's 60 s limit is for the whole request.
        async with asyncio.timeout(args.timeout), \
                client.stream("POST", f"{args.url}/v1/chat/completions", json=payload) as resp:
            rec["status"] = resp.status_code
            if resp.status_code != 200:
                rec["error"] = (await resp.aread()).decode(errors="replace")[:200]
            else:
                async for line in resp.aiter_lines():
                    if not line.startswith("data: "):
                        continue
                    data = line[6:]
                    if data == "[DONE]":
                        done = True
                        break
                    chunk = json.loads(data)
                    if chunk.get("usage"):
                        usage = chunk["usage"]
                    for choice in chunk.get("choices", []):
                        if ttft is None and choice.get("delta", {}).get("content"):
                            ttft = time.perf_counter() - begin
                        finish = choice.get("finish_reason") or finish
                if not done:
                    rec["error"] = "stream ended without [DONE]"
    except (TimeoutError, httpx.TimeoutException):
        rec["error"] = f"timeout after {args.timeout:g} s"
    except httpx.HTTPError as e:
        rec["error"] = f"{type(e).__name__}: {e}"[:200]

    rec["e2e"] = round(time.perf_counter() - begin, 4)
    rec["ttft"] = round(ttft, 4) if ttft is not None else None
    rec["prompt_tokens"] = usage.get("prompt_tokens")
    rec["output_tokens"] = usage.get("completion_tokens")
    rec["finish_reason"] = finish
    rec["ok"] = rec.get("status") == 200 and done and "error" not in rec
    return rec


async def worker_loop(client, args, worker, t0, deadline, out):
    rng = random.Random(args.seed * 1000 + worker)
    while time.time() < deadline:
        rec = await one_request(client, args, rng, worker, t0)
        out(rec)
        if not rec["ok"]:
            # A real client backs off; without this, an outage would log thousands of instant failures.
            await asyncio.sleep(args.backoff)


async def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--url", default="http://vllm.inference.svc:8000")
    p.add_argument("--model", default="qwen2.5-7b")
    p.add_argument("--concurrency", type=int, default=8)
    p.add_argument("--duration", type=float, default=1920, help="seconds, including warm-up")
    p.add_argument("--warmup", type=float, default=120, help="seconds at the start marked warmup=true")
    p.add_argument("--prompt-words", type=int, default=380, help="~512 prompt tokens with the default vocabulary")
    p.add_argument("--max-tokens", type=int, default=128)
    p.add_argument("--timeout", type=float, default=60, help="whole-request timeout, seconds (SLO: 60)")
    p.add_argument("--backoff", type=float, default=1.0, help="pause after a failed request, seconds")
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--label", default="run")
    args = p.parse_args()

    def out(rec):
        print(json.dumps(rec), flush=True)

    t0 = time.time()
    out({"type": "start", "time": t0, "label": args.label, "args": vars(args)})
    limits = httpx.Limits(max_connections=args.concurrency, max_keepalive_connections=args.concurrency)
    async with httpx.AsyncClient(timeout=httpx.Timeout(args.timeout), limits=limits) as client:
        await asyncio.gather(*(
            worker_loop(client, args, w, t0, t0 + args.duration, out) for w in range(args.concurrency)
        ))
    out({"type": "end", "time": time.time()})


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        sys.exit(130)
