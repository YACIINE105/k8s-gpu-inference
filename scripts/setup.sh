#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> 1. Starting Minikube with NVIDIA GPU and NGINX Ingress"
minikube start \
  --driver=docker \
  --container-runtime=docker \
  --gpus=all \
  --cpus=8 \
  --memory=10240 \
  --addons=ingress

echo "==> 2. Configuring NVIDIA Device Plugin with 4x GPU Time-Slicing"
minikube addons disable nvidia-device-plugin || true
kubectl label node minikube nvidia.com/gpu.present=true --overwrite
helm repo add nvdp https://nvidia.github.io/k8s-device-plugin >/dev/null 2>&1 || true
helm repo update nvdp >/dev/null
helm upgrade -i nvdp nvdp/nvidia-device-plugin \
  --namespace nvidia-device-plugin \
  --create-namespace \
  -f "${ROOT_DIR}/manifests/01-nvidia-device-plugin/values.yaml" \
  --wait

echo "==> 3. Installing Kueue (v0.11.4)"
helm upgrade -i kueue oci://registry.k8s.io/kueue/charts/kueue \
  --version 0.11.4 \
  --namespace kueue-system \
  --create-namespace \
  -f "${ROOT_DIR}/manifests/04-kueue/values.yaml" \
  --wait --timeout 180s

echo "==> 4. Creating namespace, Kueue queues, persistent model cache, vLLM Deployment, Service, and Ingress"
kubectl apply -f "${ROOT_DIR}/manifests/00-namespace.yaml"
kubectl apply -f "${ROOT_DIR}/manifests/04-kueue/queues.yaml"
kubectl apply -f "${ROOT_DIR}/manifests/02-storage/model-cache-pv.yaml"
kubectl apply -f "${ROOT_DIR}/manifests/03-vllm/deployment.yaml"
kubectl apply -f "${ROOT_DIR}/manifests/03-vllm/service-ingress.yaml"

echo "==> 5. Waiting for vLLM Pod to become Ready (model download + GPU load on first run)"
kubectl rollout status deployment/vllm-qwen -n ai-inference --timeout=600s

MINIKUBE_IP="$(minikube ip)"
echo "==> Done! Test inference via NGINX Ingress:"
echo "curl -s -H 'Host: llm.local' http://${MINIKUBE_IP}/v1/chat/completions -H 'Content-Type: application/json' -d '{\"model\":\"qwen2.5-0.5b-instruct\",\"messages\":[{\"role\":\"user\",\"content\":\"Explain Kubernetes GPU time-slicing in two sentences.\"}],\"max_tokens\":80}'"
