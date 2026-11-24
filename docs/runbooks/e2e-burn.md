# E2E burn (end-to-end latency)

**Alert:** more than 50% (fast) or 10% (slow) of requests took over 15 s from arrival to last token, against a 5% budget.

End-to-end time = time to first token + (output tokens × time per output token). This alert is usually a symptom; find which part grew.

## Check (2 minutes)

1. Are the [TTFT](ttft-burn.md) or [TPOT](tpot-burn.md) alerts also firing? If so, follow that runbook; it has the cause.
2. If not, check output length: Grafana "vLLM serving" → **Tokens/s → generated** divided by **Requests/s** gives tokens per request. The reference workload is 128. At ~55 ms per token, 128 tokens take about 7 s; 300 tokens would take about 16 s and break the SLO with nothing else wrong.

## Likely causes

| What you see | Cause | Fix |
|---|---|---|
| TTFT or TPOT burning too | Queueing or slow decode | Use that runbook |
| Tokens per request well above 128 | Load generator not setting `max_tokens`, or a prompt that makes the model ramble | Set `max_tokens: 128` in the load generator. The SLO only holds for the reference workload. |
| Neither | Long tail from a few requests, e.g. KV cache preemptions | Grafana "vLLM serving" → **Queueing and preemption** |

## Stop the bleeding

Same as the underlying cause: lower load, or fix the request mix.
