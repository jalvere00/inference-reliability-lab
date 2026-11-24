# vLLM down

**Alert:** for 10 minutes, Managed Prometheus either could not scrape vLLM's `/metrics` or had no vLLM pod to scrape (pod `Pending`, or not deployed yet).

It also fires if you `terraform apply` and don't deploy vLLM within 10 minutes; ignore it then.

A normal cold start takes about 4.5 minutes and recovery from a spot preemption about 15, so this alert can fire during a preemption that is recovering by itself. Check before acting.

## Check (2 minutes)

```nu
kubectl -n inference get pods -o wide
kubectl get nodes -L cloud.google.com/gke-accelerator,cloud.google.com/gke-spot
```

Then find the pod's state in the table below.

## By pod state

| Pod state | Cause | What to do |
|---|---|---|
| `Pending`, session older than 4 h | The idle guard (`terraform/idle_guard.tf`) scaled the GPU pool to 0. Working as intended. | Finished: tear down. Still working: `terraform -chdir=terraform apply -replace=google_cloud_scheduler_job.gpu_idle_guard` restores the node and sets a new 4 h deadline. |
| `Pending` | No GPU node. Usually spot preemption or a spot stockout; the GPU quota is 1, so only one GPU node can exist. | `kubectl -n inference describe pod -l app=vllm` → Events. Check preemption with the `gcloud.cmd compute operations list` command in the [README](README.md). GKE recreates the node by itself; if there is still no GPU node after 20 minutes, spot capacity is gone: tear down and retry later. |
| `ContainerCreating` for a long time | Pulling the large vLLM image (about 5 min on a new node) | Wait. `describe pod` shows `Pulling image`. |
| `CrashLoopBackOff` or `RESTARTS` going up | vLLM crashes at startup | `kubectl -n inference logs deploy/vllm --previous --tail 100`. Past examples: `libnvrtc.so.13` missing (wrong image tag) and `VLLM_PORT ... appears to be a URI` (Service env vars; fixed with `enableServiceLinks: false`). See `results/2026-11-21-stage3-first-serve/`. |
| `Running` but `0/1` ready | Still starting: downloading weights (~1.5 min), loading (~1 min), compiling (~1 min) | `kubectl -n inference logs deploy/vllm --tail 20` shows the stage. The startup probe allows 15 minutes before restarting the pod. |
| `Running`, `1/1` ready | vLLM is fine; scraping is broken | `kubectl -n inference get podmonitoring vllm -o yaml` → `status`; check `/metrics` answers through the port-forward in the [README](README.md). |
| `OOMKilled` in `describe pod` | Hit the 12Gi container memory limit | Raise `limits.memory` in `k8s/vllm/deployment.yaml` |

## Record

For a preemption, note the timestamps: preemption, node ready, pod ready. Those are the Stage 5 recovery-time numbers.
