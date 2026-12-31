#!/usr/bin/env bash
# Rebind kubeadm control-plane metrics so Prometheus can scrape the node IP.
# Run once on liav-homelab with sudo, from a checkout of this repository:
#   sudo kubeadm/expose-control-plane-metrics.sh
#
# Idempotent: already-rebound manifests are left alone, and the original
# static-pod files are copied only on the first run. Backups live outside
# /etc/kubernetes/manifests so the kubelet does not start them as pods.
set -euo pipefail

NODE_IP="${NODE_IP:-192.168.10.114}"
NODE_NAME="${NODE_NAME:-liav-homelab}"
MANIFEST_DIR="${MANIFEST_DIR:-/etc/kubernetes/manifests}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/kubeadm-control-plane-metrics}"
KUBECONFIG="${KUBECONFIG:-/etc/kubernetes/admin.conf}"
WAIT_SECONDS="${WAIT_SECONDS:-180}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLUSTER_CONFIGURATION="${CLUSTER_CONFIGURATION:-$SCRIPT_DIR/cluster-configuration.yaml}"

CONTROLLER_MANIFEST="$MANIFEST_DIR/kube-controller-manager.yaml"
SCHEDULER_MANIFEST="$MANIFEST_DIR/kube-scheduler.yaml"
ETCD_MANIFEST="$MANIFEST_DIR/etcd.yaml"

log() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

need() {
  command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"
}

require_root() {
  [[ "$(id -u)" -eq 0 ]] || die "run this script with sudo"
}

require_files() {
  [[ -f "$CLUSTER_CONFIGURATION" ]] || die "ClusterConfiguration not found: $CLUSTER_CONFIGURATION"
  [[ -f "$CONTROLLER_MANIFEST" ]] || die "missing $CONTROLLER_MANIFEST"
  [[ -f "$SCHEDULER_MANIFEST" ]] || die "missing $SCHEDULER_MANIFEST"
  [[ -f "$ETCD_MANIFEST" ]] || die "missing $ETCD_MANIFEST"
  [[ -f "$KUBECONFIG" ]] || die "missing $KUBECONFIG"
  grep -q 'name: bind-address' "$CLUSTER_CONFIGURATION" \
    || die "$CLUSTER_CONFIGURATION is missing controller-manager/scheduler bind-address extraArgs"
  grep -q 'value: 0.0.0.0' "$CLUSTER_CONFIGURATION" \
    || die "$CLUSTER_CONFIGURATION does not set bind-address 0.0.0.0"
  grep -q 'listen-metrics-urls' "$CLUSTER_CONFIGURATION" \
    || die "$CLUSTER_CONFIGURATION is missing etcd listen-metrics-urls extraArgs"
  grep -q 'http://0.0.0.0:2381' "$CLUSTER_CONFIGURATION" \
    || die "$CLUSTER_CONFIGURATION does not set listen-metrics-urls http://0.0.0.0:2381"
}

backup_manifests() {
  mkdir -p "$BACKUP_DIR"
  local name
  for name in kube-controller-manager.yaml kube-scheduler.yaml etcd.yaml; do
    if [[ -f "$BACKUP_DIR/$name" ]]; then
      log "backup already present: $BACKUP_DIR/$name"
    else
      cp -a "$MANIFEST_DIR/$name" "$BACKUP_DIR/$name"
      log "backed up $MANIFEST_DIR/$name -> $BACKUP_DIR/$name"
    fi
  done
}

# Replace a kubeadm flag of the form --flag=value. Accept the desired value as
# already applied so a second run is a no-op.
rebind_flag() {
  local file="$1" flag="$2" old="$3" new="$4"
  if grep -q -- "--${flag}=${new}" "$file"; then
    log "$file already has --${flag}=${new}"
    return 0
  fi
  if grep -q -- "--${flag}=${old}" "$file"; then
    sed -i "s|--${flag}=${old}|--${flag}=${new}|g" "$file"
    log "updated $file: --${flag}=${old} -> --${flag}=${new}"
    return 0
  fi
  die "$file has neither --${flag}=${old} nor --${flag}=${new}"
}

kubectl_ready() {
  kubectl --kubeconfig "$KUBECONFIG" get --raw=/readyz >/dev/null 2>&1
}

wait_for_api() {
  local deadline=$((SECONDS + WAIT_SECONDS))
  until kubectl_ready; do
    if (( SECONDS >= deadline )); then
      die "Kubernetes API did not become ready within ${WAIT_SECONDS}s"
    fi
    sleep 2
  done
}

wait_for_pod() {
  local component="$1"
  local pod="${component}-${NODE_NAME}"
  wait_for_api
  kubectl --kubeconfig "$KUBECONFIG" -n kube-system wait \
    --for=condition=Ready "pod/${pod}" --timeout="${WAIT_SECONDS}s"
}

# Unauthenticated scrapes of controller-manager and scheduler return 401/403.
# Any HTTP status means the port answered; connection refused is the failure.
wait_for_metrics() {
  local url="$1"
  local deadline=$((SECONDS + WAIT_SECONDS))
  local code
  while true; do
    code="$(curl -k -sS -o /dev/null -w '%{http_code}' --connect-timeout 3 --max-time 5 "$url" || true)"
    if [[ "$code" =~ ^[1-5][0-9][0-9]$ ]]; then
      log "metrics answered: $url (HTTP $code)"
      return 0
    fi
    if (( SECONDS >= deadline )); then
      die "metrics port did not answer: $url"
    fi
    sleep 2
  done
}

upload_cluster_configuration() {
  wait_for_api
  log "uploading $CLUSTER_CONFIGURATION to kube-system/kubeadm-config"
  kubeadm init phase upload-config kubeadm \
    --config "$CLUSTER_CONFIGURATION" \
    --kubeconfig "$KUBECONFIG"
  kubectl --kubeconfig "$KUBECONFIG" -n kube-system get configmap kubeadm-config \
    -o jsonpath='{.data.ClusterConfiguration}' \
    | grep -q '0.0.0.0' \
    || die "kubeadm-config ConfigMap does not contain the rebound addresses"
}

main() {
  require_root
  need kubectl
  need kubeadm
  need curl
  need grep
  need sed
  export KUBECONFIG
  require_files

  log "This rebinds control-plane metrics onto ${NODE_IP}."
  log "controller-manager and scheduler stay available; etcd is restarted last."
  log "WARNING: the Kubernetes API drops out briefly while etcd restarts."
  log "These ports will be reachable on the home LAN."

  backup_manifests

  rebind_flag "$CONTROLLER_MANIFEST" bind-address 127.0.0.1 0.0.0.0
  wait_for_pod kube-controller-manager
  wait_for_metrics "https://${NODE_IP}:10257/metrics"

  rebind_flag "$SCHEDULER_MANIFEST" bind-address 127.0.0.1 0.0.0.0
  wait_for_pod kube-scheduler
  wait_for_metrics "https://${NODE_IP}:10259/metrics"

  upload_cluster_configuration

  log "Restarting etcd next. The API will be unavailable until etcd is Ready again."
  rebind_flag "$ETCD_MANIFEST" listen-metrics-urls "http://127.0.0.1:2381" "http://0.0.0.0:2381"
  wait_for_pod etcd
  wait_for_metrics "http://${NODE_IP}:2381/metrics"

  log "Control-plane metrics are listening on ${NODE_IP}."
  log "Original manifests are in ${BACKUP_DIR}."
}

main "$@"
