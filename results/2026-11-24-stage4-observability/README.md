# 2026-11-24 — Stage 4: observability check

First GPU session with the Stage 4 stack: Managed Prometheus scraping vLLM, Grafana with three dashboards, and
SLO burn-rate alerts in Cloud Monitoring. Goal was to confirm every piece works end to end before Stage 5 load tests.
All of it works after one fix (bucket labels, below). Traffic was a smoke test, so no SLO numbers yet.

## Configuration

Same cluster, image and model as [Stage 3](../2026-11-21-stage3-first-serve/README.md). New in this session:

| Item | Value |
| --- | --- |
| Scraping | `PodMonitoring` `vllm` (`k8s/vllm/podmonitoring.yaml`), `/metrics` every 15 s |
| vLLM args | `+ --disable-access-log-for-endpoints=/health,/metrics`, `+ --custom-histogram-buckets` (TTFT 2.0, E2E 8.0) |
| Query path | `gmp-frontend` v0.19.4-gke.0 (node service account) → Grafana 13.3.1, both in `monitoring` namespace |
| Dashboards | vLLM serving, GPU (L4), SLO (`k8s/monitoring/dashboards/`) |
| Alerts | 8 burn-rate policies (4 SLIs × fast/slow) + vLLM down, one email channel (`terraform/alerts.tf`) |
| Runbooks | `docs/runbooks/`, one per alert |

## What was verified

| Check | Result |
| --- | --- |
| Chat completion | OK |
| Streaming (`stream: true`) | OK, `data:` chunks then `data: [DONE]` |
| GMP scrapes vLLM | `up{namespace="inference",job="vllm"} = 1`; `PodMonitoring` status `ConfigurationCreateSuccess` |
| `vllm:` metric names | Arrive unchanged (colons kept); labels `model_name`, `engine` plus GMP's `namespace`, `job`, `pod`, `instance` |
| GKE DCGM metrics | `DCGM_FI_PROF_*` and `DCGM_FI_DEV_*` present for `gpu="0"` |
| Frontend auth | Queries work with the node service account; no token to manage |
| Grafana dashboards | All three show data (after the fix below for the SLO dashboard) |
| Alert policies | All 9 created and enabled; Cloud Monitoring accepted every PromQL query |
| Alert firing | **Not tested.** No load was high enough to burn budget; Stage 5 drills will trigger them |

## Results

**Traffic:** 42 chat requests, one at a time (2 smoke + 2 × 20 haikus). All 2xx, 0 preemptions, 41 stopped normally,
1 hit `max_tokens`. Prompts averaged 36 tokens and outputs 18, far below the reference workload (~512 in / 128 out),
so these are single-stream baselines, not SLO measurements.

| Metric | Value | SLO threshold |
| --- | --- | --- |
| TTFT | mean 65 ms, all ≤ 80 ms | 2 s |
| Time per output token | mean 57 ms, all 50–75 ms | 100 ms |
| End-to-end | mean 1.05 s, 41/42 ≤ 1.5 s | 15 s |
| Queue time | 0 | — |

57 ms per token is ~17.5 tokens/s for a single stream. That is close to what memory bandwidth allows: the L4 reads
~300 GB/s and each decode step reads ~15 GB of weights, so the ceiling is ~20 steps/s.

**Pod cold start: 9m30s** (created 13:22:39Z → Ready 13:32:09Z).

| Phase | Time | Source |
| --- | --- | --- |
| Image pull (9.2 GB, not cached on this node) | 4m52s | `Successfully pulled image ... in 4m51.73s` |
| Weight download + load | 164 s (69 s reading weights) | `Model loading took 14.29 GiB memory and 164.44 seconds` |
| torch.compile + CUDA graphs + KV cache init | 56 s | `init engine ... took 55.78 s (compilation: 23.48 s)` |

After the image pull, startup took 4m38s, matching Stage 3's 4m30s. KV cache is again 72,416 tokens.

The startup probe logged one `Unhealthy` event (`connection refused` at 13:31:39Z) before the server started
listening. That is expected; the probe allows 15 minutes.

## Bug found: bucket labels change in Managed Prometheus

- **Symptom:** SLO dashboard panels for TTFT ≤ 2 s, E2E ≤ 8 s and E2E ≤ 15 s were blank. TTFT ≤ 0.5 s and TPOT ≤ 0.1 s
  worked.
- **Cause:** vLLM exports `le="2.0"`, but Managed Prometheus stores bucket bounds in their shortest form: `le="2"`,
  `le="8"`, `le="15"`. `le="0.5"` and `le="0.1"` are unchanged, which is why only some panels broke.
- **Impact:** the 4 TTFT and E2E burn alerts matched no series. They would never have fired, and nothing would have
  shown it: an empty query looks the same as a healthy one.
- **Fix:** match the stored form (`le="2"`, `le="15"`) in `terraform/alerts.tf` and the SLO dashboard. Applied the
  same session (4 policies updated in place). Commit `84c5042`.
- **Lesson:** check every alert query against real data at least once. Cloud Monitoring's validation only checks
  syntax, not that the query returns anything.

## Incident: cluster left running ~10 hours

The cluster was created the evening before (03:09Z) for this session, and teardown didn't run that night. The GPU
node ran idle for ~10 hours, roughly $3–4 of the budget. Nothing in place stopped it: the budget alerts are email
only and trigger at $50, far above one night's cost.

## Follow-ups

- **Idle guard** so a forgotten session can't run overnight: `max_run_duration` on the spot node pool, or a scheduled
  scale-to-zero.
- **Image pull is now the biggest startup cost** (4m52s of 9m30s). Options: GKE image streaming, or preloading the
  image on a secondary boot disk. This matters for spot recovery time.
- **Cache weights in GCS** (carried over from Stage 3).
- **Trigger every alert once** in Stage 5 (load past capacity for TTFT/E2E, stop vLLM for vllm-down) and confirm the
  email arrives.
- Two `4xx` responses with `handler="none"` (requests to unknown paths) were seen; source not identified.
