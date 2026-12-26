# 🎓 Final Project: GPU-Powered AI Inference on Kubernetes

> **Explanation Video (10–20 min live demo):** [Watch Live Demo Video (YouTube / Google Drive)](INSERT_VIDEO_LINK_HERE)  
> *(Anyone with the link can view — covers results first, architecture, configuration, GPU time-slicing, persistent model cache, Kueue quotas, health checks, and live troubleshooting.)*

A local, production-style AI inference platform running on **Minikube + NVIDIA RTX 3060 GPU + vLLM (`Qwen/Qwen2.5-0.5B-Instruct`)**, with **4x GPU time-slicing**, **PV/PVC persistent model weight caching**, **NGINX Ingress** routing, **Kueue** workload admission and GPU quota enforcement, and **Kubernetes health probes**.

---

## 🧩 Architecture

```mermaid
flowchart TB
    Client["Client (curl / OpenAI SDK)<br/>Host: llm.local"] --> Ingress["NGINX Ingress Controller<br/>vllm-ingress (ingressClassName: nginx)"]
    Ingress --> Service["Kubernetes Service (ClusterIP:8000)<br/>vllm-qwen"]
    Service --> VLLM["vLLM Pod (Qwen2.5-0.5B-Instruct)<br/>1x nvidia.com/gpu | startup, readiness, liveness probes"]

    subgraph Admission["Kueue Workload Admission (Quota: 2x nvidia.com/gpu)"]
        LQ["LocalQueue<br/>gpu-local-queue (ai-inference)"] --> CQ["ClusterQueue<br/>gpu-cluster-queue (quota: 2 GPU)"]
        CQ --> RF["ResourceFlavor<br/>gpu-flavor"]
        CQ -- "Admitted (1/2 GPU)" --> VLLM
        CQ -- "Admitted (2/2 GPU)" --> Job1["Job: gpu-worker-admitted<br/>(PyTorch CUDA workload)"]
        CQ -. "Pending (Quota Exhausted)" .-> Job2["Job: gpu-worker-pending<br/>(Waiting for GPU slot)"]
    end

    subgraph Storage["Persistent Model Cache"]
        HF["Hugging Face Hub<br/>Qwen/Qwen2.5-0.5B-Instruct"] -. "First run only (~954 MiB)" .-> PVC["PVC: model-cache-pvc (Bound, 10Gi)"]
        PVC --> PV["PV: model-cache-pv<br/>hostPath /data/model-cache (Retain)"]
        PVC <--> VLLM
    end

    subgraph GPU["NVIDIA GPU Allocation & Time-Slicing"]
        NVDP["NVIDIA Device Plugin v0.20.2<br/>Time-Slicing: 4 replicas"] --> PhysGPU["Physical GPU<br/>NVIDIA GeForce RTX 3060 Mobile (6 GiB VRAM)"]
        VLLM --> NVDP
        Job1 --> NVDP
    end
```

### 🔄 How the Components Interact

| # | Component | Namespace / Scope | Role & Configuration Choice |
|---|-----------|-------------------|-----------------------------|
| 1 | **NVIDIA GPU + Driver + Container Toolkit** | Host → Minikube | Physical NVIDIA GeForce RTX 3060 Mobile (6 GiB VRAM, CUDA 13.5) passed into the Minikube Docker node via `--driver=docker --container-runtime=docker --gpus=all`. |
| 2 | **NVIDIA Device Plugin (`nvdp`)** | `nvidia-device-plugin` | Helm chart `nvdp/nvidia-device-plugin` (`v0.20.2`) exposes `nvidia.com/gpu` to kubelet. Node labeled `nvidia.com/gpu.present=true` so the DaemonSet schedules without requiring NFD. |
| 3 | **GPU Time-Slicing Config** | `nvidia-device-plugin` | Configured with `replicas: 4` (`manifests/01-nvidia-device-plugin/values.yaml`), advertising 4 allocatable `nvidia.com/gpu` slots on 1 physical GPU so multiple GPU Pods run concurrently. |
| 4 | **Kueue (`v0.11.4`)** | `kueue-system` & `ai-inference` | Enabled for `batch/job`, `pod`, and `deployment` frameworks (`manifests/04-kueue/values.yaml`). `LocalQueue` (`gpu-local-queue`) feeds `ClusterQueue` (`gpu-cluster-queue`) with `nominalQuota: 2` GPUs, ensuring at most 2 GPU workloads run simultaneously and excess workloads queue cleanly as `Pending`. |
| 5 | **vLLM Deployment (`vllm-qwen`)** | `ai-inference` | Runs `vllm/vllm-openai:v0.6.6.post1` serving `Qwen/Qwen2.5-0.5B-Instruct` as `qwen2.5-0.5b-instruct`, capped at `--gpu-memory-utilization=0.55` (~2 GiB VRAM) so a second time-sliced GPU Pod can run concurrently without OOM. Includes startup, readiness, and liveness probes on `/health`. |
| 6 | **PV / PVC (`model-cache-pv` / `model-cache-pvc`)** | Cluster / `ai-inference` | 10 GiB `hostPath` (`/data/model-cache`, `Retain` reclaim policy) mounted at `/root/.cache/huggingface`. Caches the ~954 MiB Qwen model so Pod restarts load directly from disk in seconds without re-downloading from Hugging Face. |
| 7 | **Service (`vllm-qwen`)** | `ai-inference` | `ClusterIP` service on port `8000` providing a stable internal DNS/VIP and only routing traffic to Pods passing their `readinessProbe`. |
| 8 | **NGINX Ingress (`vllm-ingress`)** | `ai-inference` / `ingress-nginx` | Single external entry point (`ingressClassName: nginx`, host `llm.local`, 300s proxy timeouts for LLM generation) routing `/v1/*` OpenAI-compatible endpoints to `vllm-qwen:8000`. |

---

## 📁 Repository Structure

```text
.
├── manifests/
│   ├── 00-namespace.yaml                       # ai-inference namespace
│   ├── 01-nvidia-device-plugin/
│   │   └── values.yaml                         # 4x GPU time-slicing Helm values
│   ├── 02-storage/
│   │   └── model-cache-pv.yaml                 # 10Gi Retain hostPath PV + Bound PVC
│   ├── 03-vllm/
│   │   ├── deployment.yaml                     # vLLM Qwen2.5-0.5B-Instruct + probes + Kueue label
│   │   └── service-ingress.yaml                # ClusterIP Service + NGINX Ingress (llm.local)
│   ├── 04-kueue/
│   │   ├── values.yaml                         # Kueue Helm values (batch/job, pod, deployment)
│   │   ├── queues.yaml                         # ResourceFlavor, ClusterQueue (2 GPUs), LocalQueue
│   │   ├── gpu-job-admitted.yaml               # CUDA Job 1 (runs concurrently with vLLM -> 2/2 GPU)
│   │   └── gpu-job-pending.yaml                # CUDA Job 2 (queued Pending -> admitted when slot frees)
│   └── 05-troubleshooting/
│       └── broken-probe-pod.yaml               # Misconfigured /readyz probe (HTTP 404) for live diagnosis
├── scripts/
│   ├── setup.sh                                # End-to-end automated cluster & stack provisioning
│   ├── verify.sh                               # End-to-end verification checks
│   └── cleanup.sh                              # Full workload & Helm release teardown
├── screenshots/
│   ├── 01-gpu-allocatable.png
│   ├── 02-time-slicing.png
│   ├── 03-ingress-inference.png
│   ├── 04-pvc-cache-restart.png
│   ├── 05-kueue-admitted-pending.png
│   └── 06-probes-troubleshooting.png
└── README.md
```

---

## 🧰 Prerequisites

### Hardware Used & Verified
| Resource | Tested Environment |
|----------|--------------------|
| **GPU** | NVIDIA GeForce RTX 3060 Mobile (6144 MiB VRAM, CUDA 13.5, Driver `620.85.02`) |
| **CPU / RAM** | 16 host CPUs / 15 GiB RAM (Minikube allocated 8 CPUs / 10240 MiB RAM) |
| **Disk** | ~20+ GiB free (`vllm/vllm-openai:v0.6.6.post1` is 10.2 GB unpacked; model cache is ~954 MiB) |
| **OS** | Linux with NVIDIA Driver + NVIDIA Container Toolkit (`nvidia-ctk`) |

> ⚠️ A compatible NVIDIA GPU with host driver + NVIDIA Container Toolkit is mandatory. No CPU-only path is used.

### Software Versions
- `docker` configured with NVIDIA runtime (`sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker`)
- `minikube` `v1.39.0` (Kubernetes `v1.37.0`)
- `kubectl` `v1.38.0`
- `helm` `v3.22.2`
- `Qwen/Qwen2.5-0.5B-Instruct` is an open-access model on Hugging Face (no HF token required; never commit tokens/keys/kubeconfigs).

---

## 🚀 Setup Steps & Commands

You can provision the entire stack automatically with [`scripts/setup.sh`](scripts/setup.sh), or run each step manually:

### 1. Start Minikube with NVIDIA GPU & NGINX Ingress
```bash
minikube start \
  --driver=docker \
  --container-runtime=docker \
  --gpus=all \
  --cpus=8 \
  --memory=10240 \
  --addons=ingress
```

### 2. Install NVIDIA Device Plugin with 4x GPU Time-Slicing
```bash
# Disable built-in addon so Helm-managed time-slicing plugin owns nvidia.com/gpu
minikube addons disable nvidia-device-plugin || true
kubectl label node minikube nvidia.com/gpu.present=true --overwrite

helm repo add nvdp https://nvidia.github.io/k8s-device-plugin
helm repo update nvdp
helm upgrade -i nvdp nvdp/nvidia-device-plugin \
  --namespace nvidia-device-plugin \
  --create-namespace \
  -f manifests/01-nvidia-device-plugin/values.yaml \
  --wait
```
Verify `nvidia.com/gpu: 4` in Capacity and Allocatable:
```bash
kubectl describe node minikube | grep -A 8 -E "Capacity:|Allocatable:"
```

### 3. Install Kueue (`v0.11.4`) & Apply Queues
```bash
helm upgrade -i kueue oci://registry.k8s.io/kueue/charts/kueue \
  --version 0.11.4 \
  --namespace kueue-system \
  --create-namespace \
  -f manifests/04-kueue/values.yaml \
  --wait --timeout 180s

kubectl apply -f manifests/00-namespace.yaml
kubectl apply -f manifests/04-kueue/queues.yaml
```

### 4. Create Persistent Model Cache, vLLM Deployment, Service, and NGINX Ingress
```bash
kubectl apply -f manifests/02-storage/model-cache-pv.yaml
kubectl apply -f manifests/03-vllm/deployment.yaml
kubectl apply -f manifests/03-vllm/service-ingress.yaml

kubectl rollout status deployment/vllm-qwen -n ai-inference --timeout=600s
```

### 5. Test Live Inference Through NGINX Ingress
```bash
MINIKUBE_IP=$(minikube ip)

# List served models via Ingress
curl -s -H "Host: llm.local" "http://${MINIKUBE_IP}/v1/models" | python3 -m json.tool

# Run chat completion via Ingress
curl -s -H "Host: llm.local" "http://${MINIKUBE_IP}/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "qwen2.5-0.5b-instruct",
    "messages": [
      {"role": "system", "content": "You are a concise Kubernetes engineer."},
      {"role": "user", "content": "Explain how Kubernetes GPU time-slicing works in two sentences."}
    ],
    "max_tokens": 90,
    "temperature": 0.2
  }' | python3 -m json.tool
```

### 6. Demonstrate Time-Slicing & Kueue Quotas
```bash
# Submit Job 1 (uses 2nd of 2 ClusterQueue GPU quota slots -> Admitted, runs concurrently with vLLM)
kubectl apply -f manifests/04-kueue/gpu-job-admitted.yaml

# Verify both GPU Pods run simultaneously on the single RTX 3060
kubectl get pods -n ai-inference -o wide
minikube ssh -- nvidia-smi

# Submit Job 2 (exceeds 2/2 GPU quota -> stays Pending in Kueue)
kubectl apply -f manifests/04-kueue/gpu-job-pending.yaml
kubectl get workloads,jobs,pods -n ai-inference

# Free capacity by deleting Job 1 -> Job 2 is immediately admitted and completes
kubectl delete -f manifests/04-kueue/gpu-job-admitted.yaml
kubectl get workloads,jobs,pods -n ai-inference
```

Or run the bundled verification script:
```bash
./scripts/verify.sh
```

---

## 📸 Testing Evidence & Screenshots

### 1. Live Inference Through NGINX Ingress (`Host: llm.local`)
NGINX Ingress routes `/v1/models` and `/v1/chat/completions` to `Service/vllm-qwen:8000` with ready endpoints and returns valid Qwen2.5-0.5B-Instruct completions (`HTTP 200 OK`).

![Inference Through NGINX Ingress](screenshots/03-ingress-inference.png)

### 2. Node GPU Allocatable Resources (`nvidia.com/gpu: 4`)
The Helm-managed NVIDIA Device Plugin exposes `4` time-sliced `nvidia.com/gpu` replicas on the single RTX 3060 node.

![GPU Allocatable Resources](screenshots/01-gpu-allocatable.png)

### 3. GPU Time-Slicing — Two GPU Pods Running Simultaneously
`vllm-qwen` (~1.98 GiB VRAM) and `gpu-worker-admitted` (~294 MiB VRAM) run simultaneously on GPU 0, verified via both `kubectl get pods` and `nvidia-smi` showing two separate CUDA Python processes sharing the physical RTX 3060.

![GPU Time-Slicing Two Pods Together](screenshots/02-time-slicing.png)

### 4. Persistent Model Storage (`PV/PVC Bound` + Zero Re-Download Restart)
`model-cache-pvc` (`10Gi`, `Retain`) is `Bound` to `model-cache-pv` (`/data/model-cache`). Deleting the vLLM Pod recreates it and loads the cached ~954 MiB safetensors directly from disk in ~21 seconds with no Hugging Face download traffic.

![PVC Bound and Restart Cache Reuse](screenshots/04-pvc-cache-restart.png)

### 5. Kueue Workload Admission & Quota Enforcement (Admitted vs Pending)
With `ClusterQueue` GPU `nominalQuota: 2`, `vllm-qwen` (1 GPU) + `gpu-worker-admitted` (1 GPU) are `ADMITTED=True` while `gpu-worker-pending` stays `ADMITTED=False` (`Pending`) until `gpu-worker-admitted` is removed, at which point Kueue immediately admits and runs `gpu-worker-pending`.

![Kueue Admitted and Pending Workloads](screenshots/05-kueue-admitted-pending.png)

### 6. Health Checks & Live Troubleshooting (`kubectl describe` / `logs`)
`vllm-qwen` configures `startupProbe`, `readinessProbe`, and `livenessProbe` on `/health:8000` so NGINX Ingress only sends traffic after model initialization finishes. `vllm-probe-debug` reproduces a real misconfigured probe (`HTTP 404` on `/readyz`), diagnosed live with `kubectl describe pod` and `kubectl logs`.

![Health Probes and Live Troubleshooting](screenshots/06-probes-troubleshooting.png)

---

## 🛠️ Troubleshooting Log (Real Problems Diagnosed & Fixed)

1. **Failed Readiness Probe Diagnosis (`manifests/05-troubleshooting/broken-probe-pod.yaml`) — Shown Live:**
   - **Symptom:** Pod `vllm-probe-debug` stays `0/1 Running` and never joins Service endpoints.
   - **Diagnosis:** `kubectl describe pod vllm-probe-debug -n ai-inference` shows `Warning Unhealthy: Readiness probe failed: HTTP probe failed with statuscode: 404`; `kubectl logs` confirms `"GET /readyz HTTP/1.1" 404 -`.
   - **Fix:** Point `readinessProbe.httpGet.path` to the real health endpoint (`/health`, as used in `manifests/03-vllm/deployment.yaml`).

2. **vLLM Frontend Multiprocessing `ZMQError: Operation not supported` (`ENOTSUP`):**
   - **Symptom:** `vllm/vllm-openai:v0.6.6.post1` crashed during startup with `zmq.error.ZMQError: Operation not supported` on Linux kernel 7.3.x IPC sockets.
   - **Diagnosis:** `kubectl logs deploy/vllm-qwen -n ai-inference` showed the crash inside `vllm/entrypoints/openai/rpc/server.py`.
   - **Fix:** Added `--disable-frontend-multiprocessing` to vLLM args in `manifests/03-vllm/deployment.yaml`.

3. **vLLM `OOMKilled` (Exit Code 137) During KV Cache Initialization:**
   - **Symptom:** Pod exited with `OOMKilled` immediately after logging `# CPU blocks: 21845`.
   - **Diagnosis:** `kubectl describe pod` reported container memory limit `6Gi` exceeded because vLLM defaults to `--swap-space=4` (allocating 4 GiB CPU swap on top of model/framework RAM).
   - **Fix:** Set `--swap-space=1` in `manifests/03-vllm/deployment.yaml`, stabilizing pod RSS well under the `6Gi` limit.

4. **NVIDIA Device Plugin DaemonSet Stuck `Pending` Without Node Feature Discovery (NFD):**
   - **Symptom:** `nvdp/nvidia-device-plugin` DaemonSet scheduled `0` pods on Minikube.
   - **Diagnosis:** `kubectl describe ds` showed default `nodeAffinity` requiring `nvidia.com/gpu.present=true` or NFD PCI labels.
   - **Fix:** Labeled the node with `kubectl label node minikube nvidia.com/gpu.present=true --overwrite`.

---

## ⚠️ Limitations

- **GPU VRAM Ceiling (6 GiB on RTX 3060 Mobile):** Larger models (7B+ FP16) exceed available VRAM. `Qwen/Qwen2.5-0.5B-Instruct` in FP16 with `--gpu-memory-utilization=0.55` and `--max-model-len=2048` fits comfortably (~2 GiB VRAM) while leaving ~4 GiB headroom for concurrent time-sliced Pods.
- **Time-Slicing vs Hardware Isolation (MIG):** NVIDIA GPU time-slicing multiplexes compute temporally across Pods but provides **no memory or fault isolation** — one greedy Pod can OOM another sharing the same GPU. Hardware-isolated **NVIDIA MIG** requires supported data-center GPUs (e.g., A100, A30, H100) and is unsupported on consumer GeForce RTX 3060 GPUs.
- **Single-Node `hostPath` Storage:** `model-cache-pv` uses `hostPath` (`/data/model-cache`), which works cleanly for single-node Minikube caching (`Retain` policy) but is not portable across multi-node clusters (production clusters would use `ReadWriteMany` NFS/EFS or regional CSI block volumes like AWS EBS).
- **Minikube GPU Container Runtime:** `minikube start --gpus=all` requires `--driver=docker --container-runtime=docker`; Minikube configures Docker's default runtime as `nvidia`, so manifests omit `runtimeClassName: nvidia`.

---

## 🧹 Cleanup Steps

Remove all Kubernetes workloads, queues, PV/PVC, and Helm releases cleanly:
```bash
./scripts/cleanup.sh
```

To completely delete the Minikube cluster and reclaim all container/VM disk space:
```bash
minikube delete
```
