# Runbooks

One runbook per alert in [`terraform/alerts.tf`](../../terraform/alerts.tf). Each alert email names its runbook.

| Alert | Runbook | Severity |
|---|---|---|
| availability fast / slow burn | [availability-burn.md](availability-burn.md) | Critical / Warning |
| TTFT p95 <= 2 s fast / slow burn | [ttft-burn.md](ttft-burn.md) | Critical / Warning |
| TPOT p95 <= 100 ms fast / slow burn | [tpot-burn.md](tpot-burn.md) | Critical / Warning |
| E2E p95 <= 15 s fast / slow burn | [e2e-burn.md](e2e-burn.md) | Critical / Warning |
| vLLM metrics endpoint down | [vllm-down.md](vllm-down.md) | Warning |

**Fast burn** means the run's whole error budget will be gone in about 3 minutes: act now.
**Slow burn** means it will be gone in about 15 minutes: investigate before the run ends.

## Before anything else

1. **Is this a drill?** If a Stage 5 failure drill is running, the alert is expected. Note the time it fired (that is the detection time) and carry on with the drill.
2. **Is the GPU still billing?** If you can't fix it within 30 minutes, tear down (`nu scripts/teardown.nu`) and pick it up next session. A broken lab is not worth an overnight GPU bill. As a backstop, the idle guard scales the GPU pool to 0 four hours after `terraform apply` (`gpu_max_hours` in `terraform/variables.tf`); the vllm-down alert then fires, which doubles as the notice that it happened.

## Shared checks

Commands work in Nushell as written. The namespace is `inference`.

```nu
# Pod state, restarts and which node it is on
kubectl -n inference get pods -o wide

# Is the GPU node there, and is it spot?
kubectl get nodes -L cloud.google.com/gke-accelerator,cloud.google.com/gke-spot

# Recent events: scheduling failures, probe failures, OOM kills, preemption
kubectl -n inference get events --sort-by .lastTimestamp

# Does the Service have a ready pod behind it? Empty = nothing is serving.
kubectl -n inference get endpoints vllm

# Server logs, and the logs of the previous container if it restarted
kubectl -n inference logs deploy/vllm --tail 100
kubectl -n inference logs deploy/vllm --previous --tail 100

# Was the spot VM preempted?
gcloud.cmd compute operations list --project ai-infra-lab-jalv --filter "operationType=compute.instances.preempted"
```

Talk to the server directly (second terminal):

```nu
kubectl -n inference port-forward svc/vllm 8000:8000
http get http://localhost:8000/health
```

Dashboards: `kubectl -n monitoring port-forward svc/grafana 3000:3000`, then open <http://localhost:3000> → folder "Inference lab".

## Afterwards

Record in the run's `results/` folder: when the alert fired, when service recovered, and the budget used (SLO report dashboard, time range = the run). Outside a drill, burning more than 50% of a run's budget means a postmortem and a reliability fix ([SLO policy](../slo.md)).
