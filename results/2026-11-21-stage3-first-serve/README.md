# 2026-11-21 — Stage 3: first successful serve

First deploy of vLLM on the lab cluster. Endpoint came up on the third attempt and answered a chat completion.
No load test yet, so no SLO numbers in this run.

## Configuration

| Item | Value |
| --- | --- |
| Cluster | GKE zonal `inference-lab`, us-central1-a, 1.36.4-gke.2377000 |
| GPU node | g2-standard-4 spot, 1x L4 24 GB, driver 580.x, 100 GB pd-balanced boot disk |
| Image | `vllm/vllm-openai:v0.32.0` |
| Model | `Qwen/Qwen2.5-7B-Instruct` @ `a09a35458c702b33eeacc393d103063234e8bc28`, bf16 |
| vLLM args | `--max-model-len=4096 --gpu-memory-utilization=0.90` |
| Weights | Downloaded from Hugging Face on every start into an `emptyDir` |
| Manifests | `k8s/vllm/` (kustomize) |

## Results

**Smoke test:** `/v1/chat/completions`, "Say hi in five words." → `"Hello, nice to meet you."` (35 prompt / 8 completion tokens).

**Pod cold start: 4m30s** (pod created 01:08:53Z → Ready 01:13:23Z). Image was already on the node from earlier attempts.

| Phase | Time | Source |
| --- | --- | --- |
| Container start, imports, engine setup | ~47 s | log timestamps |
| Model download from Hugging Face | ~96 s | 165 s total load − 69 s weight read |
| Weight load into GPU | 69 s | `Loading weights took 68.78 seconds` |
| torch.compile + CUDA graphs + KV cache init | 56 s | `init engine ... took 56.39 s (compilation: 24.26 s)` |

**Estimated time to recover from a spot preemption: ~15 min.** New node + driver (~5–8 min, from `terraform apply`)
+ image pull (~5 min, first attempt's `ContainerCreating`) + pod cold start (4.5 min). Rough, not yet measured as a
drill.

**Capacity:**
- Weights use 14.29 GiB of GPU memory; KV cache gets 3.87 GiB = **72,416 tokens**.
- vLLM reports max concurrency of 17.7x at 4,096 tokens per request. At the SLO reference workload (~640 tokens per
  request) that is ~110 concurrent sequences, so 8 streams will be compute-bound, not memory-bound.

**Infra timings:** `terraform apply` 8m47s, `teardown.nu` 9m26s (both clean).

## Failures on the way

Two startup failures. Both were caught only after slow steps (image pull, model download), so each cost 5+ minutes
of GPU time. Candidates for Stage 6 postmortems.

### 1. Wrong image variant: missing CUDA 13 library

- **Symptom:** container exits ~20 s after start, `CrashLoopBackOff`.
- **Error:** `OSError: libnvrtc.so.13: cannot open shared object file` while importing `torchcodec`.
- **Cause:** `v0.32.0-cu129` ships a `torchcodec` build linked against CUDA 13 inside a CUDA 12.9 image. vLLM's CLI
  imports it on every start, even with no audio/video in use. The variant was picked to be conservative about the
  580 driver; the default image was the tested path.
- **Fix:** switched to the default `v0.32.0` tag (CUDA 13; driver 580 supports it).
- **Detected after:** ~5 min image pull.
- **Prevention:** smoke-test a new image before it reaches the GPU node: `vllm --help` fails the same way without a
  GPU, so it can run anywhere the image can be pulled.

### 2. Kubernetes service env vars collide with vLLM's config

- **Symptom:** container runs ~4.5 min, then exits with `Error`; restarts fail faster (~3 min, model already cached).
- **Error:** `ValueError: VLLM_PORT 'tcp://34.118.228.221:8000' appears to be a URI`.
- **Cause:** the Service is named `vllm`, so Kubernetes injects `VLLM_PORT`, `VLLM_SERVICE_HOST`, etc. into every
  pod in the namespace. vLLM treats any `VLLM_*` variable as its own setting.
- **Fix:** `enableServiceLinks: false` in the pod spec (service discovery uses DNS, not env vars).
- **Detected after:** full model download + load (~4.5 min).
- **Prevention:** keep `enableServiceLinks: false` on any workload whose config is read from env vars with a
  prefix that could match a Service name.

## Follow-ups

- Cache weights in GCS (same region) to remove the ~96 s download and the Hugging Face dependency.
- Faster disk for weight reads (69 s on pd-balanced), and persist vLLM's compile cache (~24 s).
- Filter `/health` probe requests from the access log before Stage 4.
- Measure time to recover as a real drill instead of the estimate above.
