# Qatu on MicroK8s with Terraform

Terraform configuration that deploys the Qatu frontend, backend, PostgreSQL and
Mosquitto to the `qatu` namespace of the single-node MicroK8s lab cluster. It
replaces the manual `kubectl apply` of `../k8s/qatu.yaml`: from now on the
cluster is changed only through the infrastructure pipeline.

## Layout

| File | Content |
| --- | --- |
| `versions.tf` | Terraform and provider versions, `kubernetes` provider, GitLab HTTP state backend |
| `variables.tf` | Images and tags, NodePorts, autoscaling limits, storage, database, secrets and the opt-in `observability` telemetry |
| `main.tf` | Namespace, registry pull secret, generated DB password, Firebase Admin secret |
| `database.tf` | PostgreSQL Deployment, PVC, ClusterIP Service and SQL init ConfigMap |
| `mosquitto.tf` | MQTT broker (internal ClusterIP) |
| `backend.tf` | Backend Deployment (init container waits for the DB), uploads PVC, NodePort Service, optional headless `backend-metrics` Service |
| `frontend.tf` | Frontend Deployment, nginx proxy ConfigMap (`/api`, `/uploads`, optional telemetry routes), NodePort Service |
| `autoscaling.tf` | One `autoscaling/v2` HPA for the backend and one for the frontend |
| `outputs.tf` | Node IP, endpoints, deployed images, Service exposure, autoscaling limits |
| `scripts/verify.sh` | Post-deploy checks used by the `verify` stage |
| `tests/` | Cluster-free `terraform test` checks with mocked providers |
| `sql/` | Database init scripts copied from the backend repository |

All resources use native `kubernetes_*_v1` resources and carry the label
`app.kubernetes.io/managed-by=terraform`.

## Pipeline flow

```
backend / frontend repo (main)                     infrastructure repo
check -> build -> test -> publish -> plan  ==trigger==>  check -> plan -> deploy -> verify
                         (registry: :<sha>)   IMAGE_TAG          terraform plan   terraform apply
```

1. The application pipeline publishes `registry.gitlab.com/.../<app>:<short-sha>`.
2. Its `plan:infrastructure` job triggers this project with `BACKEND_IMAGE_TAG` or
   `FRONTEND_IMAGE_TAG`. The tag that was not sent keeps its deployed value,
   read from the Terraform outputs in the remote state.
3. `plan:terraform` runs `terraform plan` and keeps the readable plan (`plan.txt`) and the resolved tags as artifacts.
4. `deploy:terraform` (automatic, `main` only) receives the tags resolved by
   the plan job through a dotenv artifact and applies them, so CI and CD deploy
   the same images. It plans again only because the registry pull secret must
   carry its own short-lived job token.
5. `verify:deployment` checks rollouts, pods `Running`/`Ready`, image tags,
   Service types, HTTP 200 on the NodePorts, and that each HPA reads CPU metrics
   with the planned limits.

## Autoscaling

| Service | Replicas | CPU request | Target |
| --- | --- | --- | --- |
| `backend` | 1 to 5 | 100m | 60% of the request |
| `frontend` | 1 to 4 | 50m | 60% of the request |

- The limits come from the `autoscaling` variable. The Deployments do not set
  `replicas`, so the HPA owns the replica count.
- Scale-up adds up to two pods every 15 seconds. Scale-down waits for 60 seconds
  below the target and then removes one pod every 15 seconds.
- The cluster must serve the `metrics.k8s.io` API. On MicroK8s enable it once with
  `microk8s enable metrics-server`.
- The backend pods share the ReadWriteOnce uploads volume, which works on a single
  node. A multi-node cluster needs a ReadWriteMany volume before scaling, and a
  long-lived read-only registry credential: the job token in the pull secret
  expires, so a node without the cached image could not start new pods.
- PostgreSQL and Mosquitto are stateful and stay at one replica.

To try autoscaling on any machine with Docker, use the
[local environment](../local/README.md).

On another cluster, run the load test from a host that reaches the NodePort, with
`k6`, `kubectl` and `jq`. It writes the HPA samples, the k6 summary and the HPA
events:

```bash
bash infrastructure/load-tests/run.sh http://<node-ip>:30080 results
```

## Observability

The `observability` variable is off by default and the plan does not change.
The stack that receives the telemetry is a separate root,
[`observability/`](observability/README.md), deployed only on a disposable local
cluster. Enable it with:

```hcl
observability = { enabled = true }
# optional: otlp_endpoint = "http://otel-collector.observability.svc.cluster.local:4318", metrics_port = 9464
```

When enabled:

- The backend gets the named port `metrics` and the variables
  `OBSERVABILITY_METRICS_PORT` and `OTEL_EXPORTER_OTLP_ENDPOINT`.
- The headless Service `backend-metrics` selects `app=backend`, so its DNS name
  returns one address per ready pod, including each pod the HPA adds.
- The frontend nginx serves `/qatu-observability-config.json` with
  `{"tracingEnabled":true}` and proxies `POST /otel/v1/traces` to the collector
  (512 KB body limit, no access log, `Authorization` and `Cookie` cleared). The
  collector name is resolved through the cluster DNS (`kube-dns.kube-system`) on
  each request, so the frontend starts and serves the shop even if the
  observability stack does not exist yet; the trace route answers 502 until it does.
- `otlp_endpoint` takes a fully qualified host (nginx ignores the DNS search
  domains) and an optional port with no path, and
  `metrics_port` must be between 1024 and 65535 and differ from `backend_port`.

Disabling the variable again removes the Service and the telemetry settings.

## Runner and variables

The cluster API is not reachable from GitLab.com shared runners, so `plan`,
`deploy` and `verify` run on a project runner installed on the MicroK8s host
(shell executor, tag `microk8s`, kubeconfig in `~gitlab-runner/.kube/config`).
The `check` jobs run on the project Docker runner.

To deploy to another cluster, start the pipeline with its runner tag in
`CLUSTER_RUNNER_TAG` and a new state name in `TF_STATE_NAME`. Two clusters must
never share a state.

| Input | Source | Use |
| --- | --- | --- |
| `TF_VAR_registry_username` / `TF_VAR_registry_password` | `gitlab-ci-token` / `CI_JOB_TOKEN` of the job | Pull secret for the private registry; the token expires with the job and the node keeps the pulled images |
| `FIREBASE_ADMIN_JSON` | `/etc/qatu/firebase-admin.json` on the runner host | Firebase Admin service account for the backend |

The backend and frontend projects allow the infrastructure job token in their
CI/CD job token allowlist, so it can read their registries.

The state is stored in the GitLab-managed Terraform state `microk8s` of this
project and the job token authenticates to it. The database password is created
by `random_password` and only lives in that state and in the `db-credentials`
Secret.

## Outputs

```
terraform output
api_via_frontend_url = "http://<node-ip>:30080/api/categories"
backend_url          = "http://<node-ip>:30300"
frontend_url         = "http://<node-ip>:30080"
node_ip              = "<node-ip>"
services             = { backend = { type = "NodePort", ... }, db = { type = "ClusterIP", ... } }
```

## Static checks

```bash
cd infrastructure/terraform
terraform init -backend=false   # syntax and provider checks
terraform validate
```

Changes to the team cluster must go through the pipeline so the state, the plan and
the deployed tags stay consistent.
