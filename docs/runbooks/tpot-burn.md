# TPOT burn (time per output token)

**Alert:** more than 50% (fast) or 10% (slow) of requests averaged over 100 ms per output token, against a 5% budget.

Each decode step reads the whole model (~15 GB) from GPU memory once, whatever the batch size. So per-token time is set by memory bandwidth, plus extra work per request in the batch, plus any prompt processing that cuts in between decode steps.

## Check (2 minutes)

Grafana "vLLM serving":

1. **Running requests**: a bigger batch makes every step a bit slower for everyone. Compare with the reference load (8 concurrent requests).
2. **Tokens/s → prompt**: bursts of long prompts steal time from decode steps.

Grafana "GPU (L4)":

3. **Memory bandwidth**: pinned near 100% means decode can't go any faster on this GPU.
4. **Temperature and clock**: a falling SM clock means throttling.

## Likely causes

| What you see | Cause | Fix |
|---|---|---|
| Running requests well above 8 | More concurrency than the SLO was set for | Lower load; or cap the batch with `--max-num-seqs` in `k8s/vllm/deployment.yaml` (trades throughput for per-token speed, and moves the wait into TTFT) |
| Prompt tokens/s bursts line up with the TPOT spikes | Prefill interrupting decode | Shorter prompts in the load mix; a smaller `--max-num-batched-tokens` makes vLLM split long prompts into smaller chunks |
| Bandwidth near 100% at normal load | This GPU's limit for this model | Not fixable by config; a smaller or quantized model is the real lever (out of scope for v0.1) |
| SM clock dropping | GPU throttling | Note it in the results |

## Stop the bleeding

Lower concurrency. Changing `--max-num-seqs` or `--max-num-batched-tokens` means a redeploy and a 4.5-minute outage, so do it between runs, not during one.
