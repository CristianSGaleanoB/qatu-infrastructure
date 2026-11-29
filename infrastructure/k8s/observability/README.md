# Observability for the local Qatu cluster

Single-node MicroK8s lab setup. It adds metrics, centralized logs and dashboards to the `qatu`
namespace deployed by `../deploy-local.sh`. It is not a production monitoring design.

## Stack

| Component | Role | Data source in Grafana |
|---|---|---|
| Prometheus (kube-prometheus-stack) | Scrapes node, kubelet/cAdvisor and kube-state-metrics every 30s | `Prometheus` |
| Loki + Promtail | Collects the stdout/stderr of every pod and indexes it by labels (`namespace`, `pod`, `container`, `app`) | `Loki` |
| Grafana | Dashboards, Explore (PromQL/LogQL) and alert visualization | n/a |
| Alertmanager | Receives the alerts defined in `prometheus-rules.yaml` | n/a |

## Enable

Run on the VM that hosts MicroK8s:

```bash
microk8s enable observability
microk8s kubectl apply -f infrastructure/infrastructure/k8s/observability/prometheus-rules.yaml
microk8s kubectl -n observability get pods
```

Access Grafana from the host:

```bash
microk8s kubectl -n observability port-forward --address 0.0.0.0 svc/kube-prom-stack-grafana 3001:80
```

Then open `http://VM_IP:3001`. The initial admin password is stored in the Grafana Secret; read it
from the cluster and do not paste it into documents, issues or screenshots.

## Observability criteria

The application exposes no `/metrics` endpoint yet, so the first iteration relies on platform
signals and logs. Instrumenting the backend (for example with `prom-client`) is the next step to
obtain request rate, errors and latency per route.

| Signal | Source | Query | Threshold |
|---|---|---|---|
| Availability | kube-state-metrics | `kube_deployment_status_replicas_available{namespace="qatu"}` | available < desired for 2m |
| Readiness | kube-state-metrics | `kube_pod_status_ready{namespace="qatu",condition="false"}` | > 0 for 2m |
| Restarts | kube-state-metrics | `increase(kube_pod_container_status_restarts_total{namespace="qatu"}[10m])` | > 3 |
| CPU | cAdvisor | `sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="qatu",container!=""}[1m]))` | trend and saturation |
| Memory | cAdvisor | `sum by (pod) (container_memory_working_set_bytes{namespace="qatu",container!=""})` | > 512 MiB for 10m |
| Volume usage | kubelet | `kubelet_volume_stats_used_bytes / kubelet_volume_stats_capacity_bytes` | > 80% for 10m |
| Errors in logs | Loki | `sum by (app) (count_over_time({namespace="qatu"} \|~ "(?i)error" [5m]))` | sustained growth |
| HTTP traffic | Loki (morgan) | `{namespace="qatu", app="backend"} \|~ "GET\|POST"` | 5xx share |

Useful LogQL for troubleshooting:

```logql
{namespace="qatu"}
{namespace="qatu", app="backend"} |= "error"
{namespace="qatu", app="backend"} |~ " 5[0-9]{2} "
```

## Troubleshooting runbook

1. **Symptom**: an alert fires or the frontend shows API errors.
2. **Scope**: in Grafana, check `kube_pod_status_ready` and restarts for the `qatu` namespace.
3. **Cause**: in Explore, filter Loki by the affected `app` and the time window of the alert.
4. **Confirm**: `microk8s kubectl -n qatu describe pod <pod>` and `get events --sort-by=.lastTimestamp`.
5. **Fix and verify**: apply the correction, wait for `rollout status`, and confirm that the alert
   resolves and the error rate in Loki returns to its baseline.

## Known issues found in the lab

- **node-exporter does not start on WSL2** (`CreateContainerError`, `path "/" is mounted on "/" but
  it is not a shared mount`). The WSL root filesystem uses private mount propagation. Run
  `sudo mount --make-rshared /` and delete the node-exporter pod. The change does not survive a WSL
  restart; add it to a boot command in `/etc/wsl.conf` if the cluster is reused.
- **The backend exits if PostgreSQL is not reachable at startup** (`ECONNREFUSED`, exit code 1) and
  relies on Kubernetes restarts. Enabling the addon restarts kubelite and reproduces it. Recommended:
  an `initContainer` that waits for `db:5432`, or connection retries with backoff in the backend.
- **"Utilisation" panels show No data** in the namespace dashboard because the Qatu containers do not
  declare `resources.requests/limits`. Defining them is a prerequisite for capacity alerts and HPA.
- **Logs volume panel fails in Explore** (`parse error ... unexpected IDENTIFIER`): Grafana 12 sends a
  volume query that Loki 2.6.1 does not support. Log search itself works; collapse the panel or
  upgrade Loki.
- **Noisy backend logs**: the backend prints full response bodies (`--- API RESPONSE BODY ---`). This
  inflates Loki storage and may expose user data; log only method, route, status and latency.

## Retention and limits

- Lab defaults: Prometheus keeps 10 days of metrics; Loki stores logs on local hostpath storage. Data
  is lost if the VM disk is reset.
- One node: if the node goes down, the observability stack goes down with the application. In a
  shared environment, monitoring must run outside the cluster it observes or be replicated.
- Logs can contain personal data or tokens. Do not log credentials, and restrict access to Grafana.
