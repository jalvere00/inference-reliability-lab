# Inference Reliability Lab

Running an LLM endpoint the way an SRE team would, on a hobby budget. One 7B model on one spot GPU, held to
written SLOs, watched by dashboards and burn-rate alerts, load-tested, then broken on purpose and written up.

vLLM serves **Qwen2.5-7B-Instruct** (bf16) on a single **NVIDIA L4 spot VM** in GKE. The whole lab is created with
Terraform at the start of each session and destroyed at the end; total budget is $30–100.

## Why

Serving a model is the easy part. The interesting questions are operational: what does "up" mean for a streaming
endpoint, how much latency can users tolerate, what happens when the only GPU is preempted, and how fast does it
come back. This repo answers them with measurements instead of guesses.

## Architecture

```mermaid
flowchart LR
    subgraph GKE["GKE zonal cluster (us-central1-a)"]
        subgraph sys["system pool: e2-standard-2 spot"]
            loadgen["load generator pod"]
            grafana["Grafana"]
            frontend["GMP query frontend"]
        end
        subgraph gpu["GPU pool: g2-standard-4 spot, 1x L4"]
            vllm["vLLM<br/>Qwen2.5-7B-Instruct"]
        end
        loadgen -- "streaming /v1/chat/completions" --> vllm
    end
    vllm -- "/metrics (PodMonitoring)" --> gmp[("Managed Prometheus")]
    dcgm["GKE DCGM GPU metrics"] --> gmp
    gmp --> frontend --> grafana
    gmp --> alerts["Cloud Monitoring<br/>burn-rate alerts"] --> email["email"]
    scheduler["Cloud Scheduler<br/>idle guard"] -- "resize GPU pool to 0 after 4 h" --> GKE
```

## What's in it

| Area | Details |
| --- | --- |
| **SLOs** | [docs/slo.md](docs/slo.md), written before the stack existed: availability ≥ 99%, TTFT p95 ≤ 2 s, time per output token p95 ≤ 100 ms, end-to-end p95 ≤ 15 s, against a fixed reference workload |
| **Infrastructure** | [terraform/](terraform/): GKE cluster, spot system and GPU node pools, alert policies, idle guard |
| **Serving** | [k8s/vllm/](k8s/vllm/): vLLM v0.32.0, pinned model revision, histogram buckets aligned to the SLO thresholds |
| **Observability** | [k8s/monitoring/](k8s/monitoring/): Google Managed Prometheus, Grafana with serving, GPU and SLO dashboards |
| **Alerting** | Multi-window burn-rate alerts for all four SLIs, plus a "vLLM down" alert; each links to a [runbook](docs/runbooks/) |
| **Load testing** | [loadgen/](loadgen/): closed-loop streaming client that logs every request, and a report script for SLIs, error budget and time to recover |
| **Results** | [results/](results/): one write-up per session, including what broke and why |

## Findings so far

- **Cold start is 9.5 minutes, and half of it is the image pull.** Pulling the 9.2 GB vLLM image takes 4m52s on a
  fresh node; model download, weight loading and compilation take the other 4m38s. For a single spot GPU, this
  is the recovery time after a preemption. ([Stage 4](results/2026-11-24-stage4-observability/README.md))
- **A silent alert is worse than no alert.** Managed Prometheus stores vLLM's `le="2.0"` bucket label as `le="2"`,
  so four of the SLO alerts matched no data and could never fire. Cloud Monitoring accepted the queries because
  they were valid. Found by checking every query against live data.
- **Kubernetes service env vars broke vLLM's startup.** A Service named `vllm` injects `VLLM_PORT=tcp://...` into
  pods, which vLLM reads as its own setting. Fixed with `enableServiceLinks: false`.
  ([Stage 3](results/2026-11-21-stage3-first-serve/README.md))
- **A forgotten session ran the GPU for 10 hours.** Now a Cloud Scheduler job scales the GPU pool to 0 four hours
  after `terraform apply`.

Single-stream baseline on the L4: ~65 ms to first token and ~57 ms per output token, close to the ~50 ms floor
set by reading 15 GB of weights per token at the L4's ~300 GB/s memory bandwidth.

## Status

- [x] GKE cluster with a spot L4 node pool, and a teardown script that verifies nothing is left billing
- [x] SLO draft
- [x] vLLM serving Qwen2.5-7B
- [x] Metrics, dashboards, burn-rate alerts and runbooks
- [ ] Load tests: find the saturation point, set the reference load, 30-minute SLO run
- [ ] Failure drills inside reference runs: pod kill, spot preemption, OOM, overload; report budget consumed and
      time to recover
- [ ] Cut recovery time (cached weights, faster image pull) and measure before and after
- [ ] Postmortems for the drills
- [ ] Stretch: gateway that fails over to a hosted API when the GPU is gone

## Running it

Needs a GCP project with L4 spot quota, Terraform ≥ 1.5, `gcloud`, `kubectl` and [Nushell](https://www.nushell.sh/)
for the scripts. Costs roughly $0.30–0.40 per hour while the cluster exists.

```nu
# 1. Create the cluster (~9 min). Copy terraform.tfvars.example to terraform.tfvars first.
terraform -chdir=terraform apply
gcloud container clusters get-credentials inference-lab --zone us-central1-a --project <project-id>

# 2. Deploy vLLM and monitoring (vLLM is ready after ~5-10 min)
kubectl apply -k k8s/vllm
kubectl apply -k k8s/monitoring

# 3. Dashboards at http://localhost:3000
kubectl -n monitoring port-forward svc/grafana 3000:3000

# 4. Load test from inside the cluster; the log and report land in results/
nu scripts/loadtest.nu smoke --concurrency 2 --duration 60 --warmup 0

# 5. Tear everything down and check nothing is still billing
nu scripts/teardown.nu
```

## Repository layout

```
docs/        SLOs and runbooks
k8s/         vLLM and monitoring manifests (kustomize)
loadgen/     load generator and SLO report
results/     one write-up per session
scripts/     load test launcher, teardown with leftover-resource check
terraform/   cluster, node pools, alerts, idle guard
```
