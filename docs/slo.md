# Service Level Objectives — Inference Endpoint

Status: **draft v0.1** (2026-11-19). Written before the serving stack exists, on purpose: targets come from what a
user of a chat-style endpoint needs, not from what the system happens to do. They may be revised once, after the
Stage 5 baseline, with the reason written down in the changelog at the bottom.

## Service

An OpenAI-compatible `/v1/chat/completions` endpoint, served by vLLM, running a 7–8B instruct model in bf16 on one
spot NVIDIA L4 (24 GB) in GKE. Clients stream responses. No auth, single tenant.

## Reference workload

Latency depends heavily on prompt and output length, so every SLO is measured against this workload:

| Parameter | Value |
| --- | --- |
| Prompt length | ~512 input tokens |
| Output length | 128 tokens (`max_tokens: 128`) |
| Load | 8 concurrent streaming clients, closed loop |
| Run length | 30 min steady state, after a 2 min warm-up that is not counted |

The load level is provisional. After the Stage 5 baseline it is reset to ~60% of the measured saturation point and
then frozen.

## SLIs and SLOs

| SLI | Definition | SLO |
| --- | --- | --- |
| Availability | Successful requests ÷ valid requests. Success = HTTP 200 and a complete stream. Failure = any 5xx, 429, timeout (60 s), or a stream that breaks mid-response. Valid = everything except client 4xx (bad requests). | **≥ 99.0%** |
| Time to first token (TTFT) | Time from request sent to first streamed token, measured at the client. | **p50 ≤ 500 ms, p95 ≤ 2 s** |
| Time per output token (TPOT) | (End-to-end − TTFT) ÷ (output tokens − 1), per request. | **p95 ≤ 100 ms** (≥ 10 tok/s per stream) |
| End-to-end latency | Request sent to last token received, for successful requests. | **p50 ≤ 8 s, p95 ≤ 15 s** |

Latency SLOs count successful requests only; failures are already charged to availability.

**Why these numbers.** Decode on an L4 is memory-bandwidth bound: ~16 GB of weights at ~300 GB/s gives a floor of
roughly 55 ms per token for a single stream, so 100 ms p95 leaves room for batching 8 streams. TTFT under 500 ms is
where a chat UI still feels responsive; 2 s p95 allows for queueing behind other prefills. End-to-end p95 follows
from the other two: 2 s + 127 × 100 ms ≈ 15 s.

## Measurement

- **Source of truth:** the load generator's per-request log (client side), saved to the repo with each run.
  It sees what a user sees, including failures that never reach vLLM.
- **Cross-check:** vLLM's Prometheus histograms for TTFT, per-token and end-to-end latency. A large gap between
  client and server numbers is itself a finding (network, queueing outside vLLM).
- **Window:** one SLO window = one 30-minute reference run. The cluster only exists during sessions, so calendar
  windows (e.g. 28 days) don't apply.

## Error budget

At 99.0% availability, a run's budget is 1% of its requests. At the provisional load that is on the order of a few
dozen failed requests per run — the exact number is fixed once the baseline throughput is known.

Each failure drill (pod kill, spot preemption, OOM, saturation) is run inside a reference run and reported as
**budget consumed** (failed requests ÷ budget) plus **time to recover** (first failure to first success after it).

**Policy:** if a non-drill run burns more than 50% of its budget, stop new feature work and fix reliability first;
the cause gets a postmortem like a drill would.

## Known risk

With one spot GPU there is no redundancy. A preemption takes the endpoint down until a new node is provisioned and
the model reloads — likely several minutes, which at the reference load spends many times a whole run's budget.
This SLO is expected to fail that drill. Reducing time to recover (cached weights, fast startup) and the stretch
failover gateway are the two answers to it.

## Out of scope

Throughput SLOs (tracked as a capacity number, not an objective), output quality, cold start of a fresh cluster,
and anything during `terraform apply` / teardown.

## Changelog

- v0.1 (2026-11-19): first draft, before serving.
