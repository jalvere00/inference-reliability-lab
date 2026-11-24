# TTFT burn (time to first token)

**Alert:** more than 50% (fast) or 10% (slow) of requests waited over 2 s for their first token, against a 5% budget.

Time to first token = time in the queue + time to process the prompt (prefill). Almost always the queue.

## Check (2 minutes)

Grafana "vLLM serving":

1. **Waiting requests**: above 0 for more than a few seconds means requests are queueing because the server is full.
2. **KV cache used**: near 100% means new requests can't be admitted until running ones finish.
3. **Queueing and preemption**: rising queue time p95 confirms the queue; preemptions mean the KV cache is so full that vLLM evicts running requests and recomputes them later.
4. **Tokens/s → prompt**: a jump means longer prompts than the reference workload (~512 tokens).

Grafana "GPU (L4)" → **Temperature and clock**: a falling SM clock means the GPU is throttling and everything is slower.

## Likely causes

| What you see | Cause | Fix |
|---|---|---|
| Waiting > 0, KV cache high | Offered load is above capacity | Lower the load generator's concurrency. This is the capacity limit the Stage 5 load tests are meant to find. |
| Prompt tokens/s jumped | Longer prompts than the reference workload | Check the load generator's prompt mix; long prompts take longer to prefill |
| Only right after startup | First requests after a cold start are slower | Expected; the SLO window starts after the 2-minute warm-up |
| SM clock dropping, temperature high | GPU thermal or power throttling | Nothing to fix in config; note it in the results, since it limits capacity on this spot node |

## Stop the bleeding

Reduce the request rate (concurrency) to below the saturation point measured in Stage 5. Restarting vLLM does not help with load and costs a 4.5-minute outage.
