# kubeadm control-plane metrics

kubeadm binds kube-controller-manager, kube-scheduler and etcd metrics to
`127.0.0.1`. Prometheus runs as a normal Pod, so it scrapes the node IP
(`192.168.10.114`) and those targets fail with connection refused.

This directory holds the host-side half of the fix for that scrape path:

- `cluster-configuration.yaml` is the kubeadm `ClusterConfiguration` with
  `controllerManager`/`scheduler` `bind-address: 0.0.0.0` and etcd
  `listen-metrics-urls: http://0.0.0.0:2381`. kubeadm stores that object in
  the `kube-system/kubeadm-config` ConfigMap and reuses it on upgrade, so
  the bind addresses survive `kubeadm upgrade`.
- `expose-control-plane-metrics.sh` is the one-shot node script. It backs up
  the static-pod manifests outside `/etc/kubernetes/manifests`, edits the
  three flags in place, uploads the ClusterConfiguration, and waits until
  the pods are Ready and the metrics ports answer on the node IP.

## Why this is not applied by Flux

Flux Kustomizations in this repository apply only paths under `./k8s`.
`ClusterConfiguration` is a kubeadm config file, not a Kubernetes resource,
and the static-pod manifests live on the node filesystem. Flux cannot
reconcile either of those. Git still holds the desired ClusterConfiguration
so the owner can upload it; the node script is the apply step.

The Helm values that stop scraping kube-proxy and pin the remaining
control-plane ServiceMonitors *are* in Git and *are* applied by Flux
(`k8s/platform/monitoring/controllers/kube-prometheus-stack/release.yaml`).

## Apply order

1. Merge the pull request so Flux can disable kube-proxy monitoring.
2. On `liav-homelab`, update this checkout to the merged `main`.
3. Run `sudo kubeadm/expose-control-plane-metrics.sh`.
4. Confirm Prometheus targets for controller-manager, scheduler and etcd
   are up, and that `KubeProxyDown` is gone.

The owner accepts that ports 10257, 10259 and 2381 are then reachable on
the home LAN. etcd is restarted last; the API drops out briefly during
that restart.

The script is idempotent. Original manifests are kept in
`/var/backups/kubeadm-control-plane-metrics`.
