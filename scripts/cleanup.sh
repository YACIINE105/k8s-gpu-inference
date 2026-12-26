#!/usr/bin/env bash
set -euo pipefail

echo "==> Removing troubleshooting and Kueue demo workloads"
kubectl delete -f manifests/05-troubleshooting/broken-probe-pod.yaml --ignore-not-found
kubectl delete -f manifests/04-kueue/gpu-job-pending.yaml --ignore-not-found
kubectl delete -f manifests/04-kueue/gpu-job-admitted.yaml --ignore-not-found

echo "==> Removing vLLM Deployment, Service, Ingress, and PVC/PV"
kubectl delete -f manifests/03-vllm/service-ingress.yaml --ignore-not-found
kubectl delete -f manifests/03-vllm/deployment.yaml --ignore-not-found
kubectl delete -f manifests/02-storage/model-cache-pv.yaml --ignore-not-found
kubectl delete -f manifests/04-kueue/queues.yaml --ignore-not-found
kubectl delete -f manifests/00-namespace.yaml --ignore-not-found

echo "==> Uninstalling Kueue and NVIDIA Device Plugin Helm releases"
helm uninstall kueue -n kueue-system || true
helm uninstall nvdp -n nvidia-device-plugin || true

echo "==> To completely remove the Minikube cluster and reclaimed disk space, run:"
echo "    minikube delete"
