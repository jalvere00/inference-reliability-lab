# Availability burn

**Alert:** more than 10% (fast) or 2% (slow) of chat requests return 5xx, against a 1% budget per run.

**Blind spot:** this alert only sees errors vLLM itself returns. If the pod or node is gone, vLLM records nothing and this alert stays quiet; clients get connection errors instead. That case is caught by the load generator's log and, after 10 minutes, by [vllm-down](vllm-down.md).

## Check (2 minutes)

1. `kubectl -n inference get pods -o wide`: is the pod `Running`, `1/1` ready, and has `RESTARTS` gone up?
2. `kubectl -n inference logs deploy/vllm --tail 100`: look for a traceback, `EngineDeadError`, `CUDA error` or `out of memory`.
3. Grafana "vLLM serving" → **Request rate by status**: are the 5xx a burst (one event) or steady (ongoing)?

## Likely causes

| What you see | Cause | Fix |
|---|---|---|
| `EngineDeadError` or a CUDA error in the logs, pod still Running | The engine process died but the API server is still up and answers 500 | `kubectl -n inference rollout restart deploy/vllm` (about 4.5 min cold start; no serving meanwhile) |
| `RESTARTS` went up, `OOMKilled` in `describe pod` | Container hit the 12Gi memory limit (CPU memory, not GPU) | Raise `limits.memory` in `k8s/vllm/deployment.yaml` if the node has room; check for a memory leak in the logs first |
| 5xx while the pod is `0/1` ready | Liveness or readiness probe failing; requests hit a pod that is being restarted | Read the probe failures in `kubectl -n inference get events`; see [vllm-down](vllm-down.md) |
| 5xx only for some requests, with a validation message | Bad requests answered as 5xx rather than 4xx | Fix the client or load generator; not a server outage |

## Stop the bleeding

- If a restart doesn't clear it within one cold start (~5 min), stop the load test so the budget stops burning, then debug.
- If the node was preempted, there is nothing to fix: wait for GKE to bring the node back (5–8 min) and follow [vllm-down](vllm-down.md).
