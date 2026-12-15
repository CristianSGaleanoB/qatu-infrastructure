# Run Qatu observability on an isolated local cluster

This Terraform root provisions the Week 6 stack without changing the shared
Qatu state or deploying through the shared MicroK8s runner. Use a **disposable
Linux VM** with its own MicroK8s cluster. Never use a shared cluster, a remote
kubeconfig, or a tunnel to make a remote API appear local.

## Deploy the local lab

1. Deploy the instrumented backend and frontend revisions using the
   [local Kubernetes guide](../../k8s/README.md), initially without
   `--observability`. The Qatu deployment owns the `qatu` namespace, app
   workloads and credentials. Terraform expects that namespace to exist.
2. Create a dedicated kubeconfig **inside the disposable VM**. Run the commands
   below once; the second command redirects credentials to a private file, not
   to the terminal or repository.

   ```bash
   umask 077
   mkdir -p "$HOME/.config/qatu-observability"
   export TF_VAR_kubeconfig_path="$HOME/.config/qatu-observability/kubeconfig"
   microk8s config --use-loopback > "$TF_VAR_kubeconfig_path"
   current=$(kubectl --kubeconfig "$TF_VAR_kubeconfig_path" config current-context)
   kubectl --kubeconfig "$TF_VAR_kubeconfig_path" config rename-context "$current" qatu-observability-local
   ```

   Install standalone `kubectl`, Terraform 1.9 or later and `jq` in the VM.
   Terraform rejects non-loopback endpoints, multiple contexts, proxies and
   external authentication helpers. Treat the file as a cluster credential.
3. From the infrastructure repository root, preview the lab using a dedicated
   local state path; apply only after confirming the plan and the VM identity.

   ```bash
   cd infrastructure/terraform/observability
   umask 077
   state_dir="$HOME/.local/state/qatu-observability"
   mkdir -p "$state_dir"
   terraform init -lockfile=readonly -backend-config="path=$state_dir/terraform.tfstate"
   terraform plan -out="$state_dir/local.tfplan"
   terraform apply "$state_dir/local.tfplan"
   terraform output
   ```

4. Repeat the local Qatu deployment with the `--observability` third argument.
   The [Kustomize overlay](../../observability/qatu-overlay/) starts the
   backend metrics listener, exposes it on the internal `backend-metrics:9464`
   Service, and sets the backend OTLP URL. It also mounts the Terraform-owned
   Nginx config and serves `/qatu-observability-config.json` with an explicit
   browser tracing flag. It changes no shared application workload or
   ConfigMap. Re-run the overlay deployment after editing the Nginx routes so
   the frontend reloads them.

Prometheus finds the backend with `dns_sd_configs` (type `A`) on the host and
port of `backend_metrics_address`, refreshed every 15 seconds. A headless
Service, such as the `backend-metrics` Service of the Qatu Terraform root with
`observability = { enabled = true }`, returns one address per ready pod, so every
pod the HPA adds is scraped and the `instance` label is the pod address; a
ClusterIP Service still gives one target. When no backend pod exists there is no
`up` series at all, so `QatuBackendMetricsUnavailable` also uses
`absent(up{job="qatu-backend"})` and fires in that case too.

## Verify and capture

After applying the app overlay, run `bash scripts/verify.sh` from this directory
with the same `TF_VAR_kubeconfig_path`. It checks rollouts, the backend scrape, the dashboard
and the readiness of Loki, Tempo and Alertmanager. It does not generate traces
or prove notification delivery.

In separate terminals inside the VM, expose only the ports needed for evidence:

```bash
microk8s kubectl -n observability port-forward --address 127.0.0.1 svc/grafana 3000:3000
microk8s kubectl -n observability port-forward --address 127.0.0.1 svc/alertmanager 9093:9093
```

| Evidence | Check |
| --- | --- |
| Metrics | Send a few requests through the local Qatu frontend. Open the [Qatu dashboard](http://127.0.0.1:3000/d/qatu-overview) in Grafana and wait at least two scrape intervals. Verify the scrape is up and the request counters and p95 latency have samples. |
| Logs | Open Grafana Explore with Loki and query `{app="backend"}`. Compare a recent line to the backend pod logs. Alloy collects only backend logs via the Kubernetes API. |
| Traces | In the local browser, exercise an action that issues a same-origin `/api/` request. Confirm a POST to `/otel/v1/traces` succeeds in Network, then find the trace in Grafana Explore with Tempo. Confirm it contains both `qatu-frontend` and `qatu-backend` spans with the same trace ID. |
| Alert rule | `QatuBackendMetricsUnavailable` becomes firing after Prometheus cannot scrape Qatu for one minute. An active scrape can be seen via `up{job="qatu-backend"}`; the rule test checks pending, firing and recovery without stopping Qatu. |
| Simulated notification | POST the lab alert below to the forwarded Alertmanager port. Read the webhook pod logs for a `simulated_notification` record. This exercises routing and delivery separately from the Prometheus rule. |

```bash
ends_at=$(date -u -d '+2 minutes' +%FT%TZ)
jq -n --arg end "$ends_at" '[{
  labels: {alertname: "QatuLabNotificationTest", severity: "info"},
  annotations: {summary: "Synthetic notification check"},
  endsAt: $end
}]' | curl --fail-with-body http://127.0.0.1:9093/api/v2/alerts \
  -H 'Content-Type: application/json' --data-binary @-
# Wait for the configured group_wait (5 seconds), then inspect delivery:
microk8s kubectl -n observability logs deployment/alert-webhook --tail=10
```

### Verify raw proxy logs are excluded

Use only synthetic requests in the disposable lab. Forward the frontend with
`microk8s kubectl -n qatu port-forward --address 127.0.0.1 svc/frontend 8081:80`,
then run:

```bash
marker="qatu-lab-no-loki-$(date -u +%s)"
curl --silent --show-error --output /dev/null \
  "http://127.0.0.1:8081/api/products/search?q=$marker"
microk8s kubectl -n qatu logs deployment/frontend --since=5m | grep -F -- "$marker"
printf 'Loki query: {app=~".+"} |= "%s"\n' "$marker"
```

The marker must appear in the raw frontend pod log, but the printed query in
Grafana Explore (Loki, last five minutes) must return no lines after the
collector has had time to ship logs. As a positive control, confirm
`{app="backend"}` shows a recent backend record in the same period; an empty
Loki instance is not proof of filtering. The restriction prevents new frontend
ingestion and does not remove old records from a previously deployed lab.

Revert application integration by re-running the normal local deployment
without `--observability` before removing the lab stack. The base manifest
removes the listener and the proxy mount, but client-side apply does not prune
the overlay-only `backend-metrics` Service. Delete that Service separately
when decommissioning the isolated lab. The baseline Qatu Terraform
configuration does not read this root or its state.

## CI boundaries

- Standard CI validates formatting and providers without configuring a backend,
  runs cluster-free Terraform plans against a mock provider, and checks the
  Prometheus rules and Alertmanager configuration.
- The optional `plan:observability-lab`, `deploy:observability-lab`, and
  `verify:observability-lab` jobs are manual and require a protected ref. Start
  a web pipeline with `OBSERVABILITY_LAB=true` **only after** registering a
  project-locked, protected shell runner tagged `qatu-observability-local` on
  the disposable VM. Do not add the tag to the shared `microk8s` runner.
- Set protected project variable `OBSERVABILITY_LAB_RUNNER_ID` to that runner's
  ID and prepare the private kubeconfig and state directory under the runner
  user's home, not your workstation or checkout. Restrict who can run the
  environment deployment. The jobs compare the assigned runner ID, keep the
  plan in the runner's state directory and apply only that pipeline's reviewed
  plan. After the deploy job, enable the local Qatu overlay before starting the
  verify job. Lab pipeline selection disables the shared Qatu cluster jobs.
- The lab uses single replicas, ephemeral storage, unauthenticated internal
  data endpoints and port forwarding to loopback. Grafana is a local
  anonymous Viewer. Do not expose the VM services publicly or collect
  real-user data. The Nginx trace route accepts bounded POST bodies and does
  not forward cookies or Authorization. No real email or chat service is used.

## References

- [Canonical: MicroK8s command reference](https://canonical.com/microk8s/docs/command-reference)
- [Prometheus: rule testing](https://prometheus.io/docs/prometheus/latest/configuration/unit_testing_rules/) and [Alertmanager API](https://prometheus.io/docs/alerting/latest/alerts_api/)
- [Grafana: Alloy Kubernetes log collection](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.kubernetes/) and [Loki local storage](https://grafana.com/docs/loki/latest/configure/examples/configuration-examples/)
- [OpenTelemetry: Collector configuration](https://opentelemetry.io/docs/collector/configuration/)
