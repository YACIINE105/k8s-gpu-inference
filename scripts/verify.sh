#!/usr/bin/env bash
set -euo pipefail

MINIKUBE_IP="$(minikube ip)"

echo "=== 1. Node GPU Allocatable (Time-Slicing) ==="
kubectl describe node minikube | grep -A 8 -E 'Capacity:|Allocatable:'

echo "=== 2. Running Pods & Service Endpoints ==="
kubectl get pods,svc,endpoints,ingress,pvc -n ai-inference -o wide

echo "=== 3. Live Inference Through NGINX Ingress ==="
curl -s -H "Host: llm.local" "http://${MINIKUBE_IP}/v1/models" | python3 -m json.tool
curl -s -H "Host: llm.local" "http://${MINIKUBE_IP}/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen2.5-0.5b-instruct","messages":[{"role":"user","content":"What is vLLM in one sentence?"}],"max_tokens":64,"temperature":0.2}' \
  | python3 -m json.tool

echo "=== 4. Kueue Queues & Workloads ==="
kubectl get resourceflavors,clusterqueues
kubectl get localqueues,workloads -n ai-inference
