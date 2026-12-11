# Qatu on a local cluster

Runs Qatu with autoscaling on any machine with Docker: Linux, macOS, or Windows
with Docker Desktop. It applies the same Terraform configuration as the pipeline,
but to a disposable k3s cluster with its own state. It never touches the team
cluster or the shared GitLab state.

## Requirements

- Docker with about 4 CPUs and 4 GB of memory available.
- Bash. On Windows, use Git Bash.
- Access to the project registry: `docker login registry.gitlab.com` with a
  personal access token that has the `read_registry` scope.
- Ports 30080 and 30300 free. Only `observability` also needs 3000, 9090 and 9093.
- Only for the purchase test (`checkout-test`): a real Firebase service account
  passed to `up` with `FIREBASE_ADMIN_JSON`, and the public Firebase web API key
  of the same project (`VITE_FIREBASE_API_KEY` of the frontend) in
  `FIREBASE_WEB_API_KEY`. Without them `up` still works with a placeholder key,
  but nothing that needs a login does.

Terraform, kubectl, k6 and metrics-server are included; do not install them.

## Run it

From the root of this repository:

```bash
bash infrastructure/local/qatu-local.sh up      # about 5 minutes the first time
bash infrastructure/local/qatu-local.sh test    # about 6 minutes
bash infrastructure/local/qatu-local.sh down    # deletes everything
```

1. `up` creates the cluster, loads the images, runs `terraform apply` and checks
   the result. It ends with `Deployment verified: all checks passed.` Then open
   <http://localhost:30080>.
2. `test` sends load for four minutes and samples both HPAs every 10 seconds. It
   fails if a request threshold is not met, or if a service does not scale up and
   return to its minimum.
3. `down` removes the cluster, the database and the Terraform state.

To follow the pods while the test runs, use a second terminal:

```bash
bash infrastructure/local/qatu-local.sh kubectl -n qatu get hpa,pods
```

## Purchase load test

`test` only reads public pages. `checkout-test` drives the whole buyer journey
and needs the `POST /api/purchases` endpoint, so deploy a backend image that
includes it (`BACKEND_IMAGE_TAG` for `up`) and a real service account:

```bash
FIREBASE_ADMIN_JSON=/path/to/service-account.json bash infrastructure/local/qatu-local.sh up
FIREBASE_WEB_API_KEY=<public web API key> bash infrastructure/local/qatu-local.sh checkout-test   # about 8 minutes of load
bash infrastructure/local/qatu-local.sh checkout-clean   # deletes the seeded data
```

What `checkout-test` does, through `infrastructure/load-tests/checkout.sh`:

1. Mints one Firebase custom token per seeded buyer inside the backend pod, with
   the service account the pod already has. The tokens go to a private temporary
   file that is deleted on exit; they are never printed or stored in the results.
2. Seeds PostgreSQL with `seed.sql` through `kubectl exec` into the `db`
   Deployment: 8 categories, 5 sellers with one store each, 400 products with a
   large stock, one `Flash Sale Loadtest` product with a small stock and the
   buyers. The seeded users are marked (`@loadtest.qatu.invalid` emails,
   `qatu-loadtest-` `iam_id` values), and stores and products count as seeded
   only when they belong to a seeded seller. Running it again deletes the purchases of
   the seeded products and restores their stock.
3. Runs `checkout.js` through `run.sh`, so the HPAs are sampled every 10 seconds
   as in `test`. The script exchanges each custom token for an ID token with
   Firebase in `setup()`, then runs three scenarios through the frontend:
   `visitors` browse the catalogue anonymously, `buyers` read their profile and
   buy products, and `flash_sale` makes every seeded buyer compete for the small
   stock during the peak (`201` and `409` are both expected answers). The profile
   ramps up for 1 minute, holds the peak for 3.5 minutes, spikes to twice the
   peak for 1 minute, recovers and ramps down.
4. Compares the database with the k6 counters and prints `OK:` or `FAIL:` for
   each check: purchases stored equal `purchases_created` (or lie between it and
   that plus the purchases that got no answer, when there were any), for every seeded
   product the initial stock minus the stock equals the units sold and
   `total_sales`, no stock is negative, the flash sale did not oversell, and its
   stock is 0 when any purchase answered `409`.
5. Writes `rates.txt` and exits non-zero if the load, the thresholds, the HPA
   checks or the integrity check failed.

The seeded data stays after the test so it can be inspected; `checkout-clean`
removes it, and only it.

## Observability

`observability` adds the stack of
[`infrastructure/terraform/observability`](../terraform/observability/README.md)
(Prometheus, Grafana, Loki, Tempo, Alloy, the OpenTelemetry Collector and
Alertmanager) to a running cluster and makes Qatu send its metrics, logs and
traces to it:

```bash
bash infrastructure/local/qatu-local.sh observability   # about 5 minutes the first time
```

1. It needs a running cluster with Qatu deployed by `up`.
2. It applies the observability root with its own state in `/state/observability`
   (never the GitLab state) and a private copy of the cluster kubeconfig. The
   node pulls the component images from the Internet.
3. It applies the Qatu root again with `observability = { enabled = true }`,
   keeping the image tags that are deployed. The backend gets its metrics port,
   the headless Service `backend-metrics` gives Prometheus one target per pod,
   so the pods the HPA adds appear on their own, and the frontend serves the
   tracing flag and proxies the browser traces. The setting is kept in
   `/state/settings.env`, so a later `up` keeps it. The backend image must
   include the metrics and tracing support (use `BACKEND_IMAGE_TAG` and
   `FRONTEND_IMAGE_TAG` with `up` for a release that has it).
4. It runs the `scripts/verify.sh` of the observability root: component
   rollouts, a backend target that is up, the dashboard and its queries.
5. It starts the container `qatu-local-forward`, which keeps
   `kubectl port-forward` running for each service, restarts it when a pod is
   replaced and publishes the ports on `127.0.0.1`, and prints the addresses:

| Service | Address |
| --- | --- |
| Grafana, dashboard "Qatu - Observability" | <http://127.0.0.1:3000/d/qatu-overview> |
| Prometheus | <http://127.0.0.1:9090> |
| Alertmanager | <http://127.0.0.1:9093> |

Run `checkout-test` afterwards and watch the dashboard: the panel `Pods del
backend con métricas` follows the HPA and `Compras por segundo por estado HTTP`
shows the purchases. Run `observability` again to restart the forwards, for
example after restarting the Docker container of the cluster. `down` deletes
`qatu-local-forward` together with the cluster.

## Results

`infrastructure/load-tests/results` contains:

| File | Content |
| --- | --- |
| `hpa.csv` | CPU, current, desired and ready replicas of each service |
| `k6.txt` | Requests, failures and latency |
| `events.txt` | Scaling decisions reported by Kubernetes |

`checkout-test` writes to `infrastructure/load-tests/results/checkout`, with the
same three files plus:

| File | Content |
| --- | --- |
| `summary.json` | Complete k6 metrics, including the purchase counters |
| `run.log` | Console output of the run (HPA samples, peak replicas, load end time) |
| `rates.txt` | Requests and purchases per second, failure rates, p95 latency, peak replicas, seconds until the first scale-up and until both HPAs returned to the minimum |

In `k6.txt`, `checkout-test` prints a short text summary and the threshold
results.

## Options

| Variable for `up` | Use |
| --- | --- |
| `BACKEND_IMAGE_TAG`, `FRONTEND_IMAGE_TAG` | Image tags to deploy. Default: `actividad-7-entrega`, the images of this release. An image with that tag already in Docker is used as is |
| `FIREBASE_ADMIN_JSON` | Path of the Firebase service account. Without it the catalogue works, but login does not |

| Variable for `checkout-test` | Use |
| --- | --- |
| `FIREBASE_WEB_API_KEY` | Required. Public Firebase web API key used to exchange the custom tokens |
| `PEAK_VISITORS`, `PEAK_BUYERS` | Virtual users of the `visitors` and `buyers` scenarios at the peak. Default: 60 and 30 |
| `BUYERS` | Seeded buyers, one Firebase identity each, and virtual users of the `flash_sale` scenario. Default: 50 |
| `FLASH_STOCK` | Initial stock of the flash-sale product. Default: 200 |

On a MicroK8s host with `kubectl`, `jq`, `k6` and `curl`, run
`FIREBASE_WEB_API_KEY=... bash infrastructure/load-tests/checkout.sh <frontend-url> [results-dir]`
directly. It reads `NAMESPACE` (default `qatu`) and uses the current kubeconfig.

## If something fails

- `Cannot pull ...`: repeat `docker login`; the token is missing or expired.
- `Could not mint custom tokens` or `Firebase token exchange failed`: the backend
  has no real service account (pass `FIREBASE_ADMIN_JSON` to `up`), or
  `FIREBASE_WEB_API_KEY` belongs to another Firebase project.
- `invalid option name` or `\r` errors on Windows: the clone has Windows line
  endings. Clone the repository again; `.gitattributes` prevents it.
- `port is already allocated`: stop the process that uses 30080 or 30300 (for
  `observability`: 3000, 9090 or 9093) and run the command again.
