# Qatu on MicroK8s with Terraform

Terraform configuration that deploys the Qatu frontend, backend, PostgreSQL and
Mosquitto to the `qatu` namespace of the single-node MicroK8s lab cluster. It
replaces the manual `kubectl apply` of `../k8s/qatu.yaml`: from now on the
cluster is changed only through the infrastructure pipeline.

## Layout

| File | Content |
| --- | --- |
| `versions.tf` | Terraform and provider versions, `kubernetes` provider, GitLab HTTP state backend |
| `variables.tf` | Images and tags, NodePorts, replicas, storage, database and secrets |
| `main.tf` | Namespace, registry pull secret, generated DB password, Firebase Admin secret |
| `database.tf` | PostgreSQL Deployment, PVC, ClusterIP Service and SQL init ConfigMap |
| `mosquitto.tf` | MQTT broker (internal ClusterIP) |
| `backend.tf` | Backend Deployment (init container waits for the DB), uploads PVC, NodePort Service |
| `frontend.tf` | Frontend Deployment, nginx proxy ConfigMap (`/api`, `/uploads`), NodePort Service |
| `outputs.tf` | Node IP, endpoints, deployed images, Service exposure |
| `scripts/verify.sh` | Post-deploy checks used by the `verify` stage |
| `sql/` | Database init scripts copied from the backend repository |

All resources use native `kubernetes_*_v1` resources and carry the label
`app.kubernetes.io/managed-by=terraform`.

## Pipeline flow

```
backend / frontend repo (main)                     infrastructure repo
check -> build -> test -> publish -> plan  ==trigger==>  check -> plan -> deploy (manual) -> verify
                         (registry: :<sha>)   IMAGE_TAG          terraform plan   terraform apply
```

1. The application pipeline publishes `registry.gitlab.com/.../<app>:<short-sha>`.
2. Its `plan:infrastructure` job triggers this project with `BACKEND_IMAGE_TAG` or
   `FRONTEND_IMAGE_TAG`. The tag that was not sent keeps its deployed value,
   read from the Terraform outputs in the remote state.
3. `plan:terraform` runs `terraform plan` and keeps the readable plan (`plan.txt`) and the resolved tags as artifacts.
4. `deploy:terraform` (manual approval, `main` only) receives the tags resolved by
   the plan job through a dotenv artifact and applies them, so CI and CD deploy
   the same images. It plans again only because the registry pull secret must
   carry its own short-lived job token.
5. `verify:deployment` checks rollouts, pods `Running`/`Ready`, image tags,
   Service types and HTTP 200 on the NodePorts.

## Runner and variables

The cluster API is not reachable from GitLab.com shared runners, so `plan`,
`deploy` and `verify` run on a project runner installed on the MicroK8s host
(shell executor, tag `microk8s`, kubeconfig in `~gitlab-runner/.kube/config`).
The `check` jobs run on shared runners.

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

## Local run (troubleshooting only)

```bash
cd infrastructure/terraform
terraform init -backend=false   # syntax and provider checks
terraform validate
```

Changes to the cluster must go through the pipeline so the state, the plan and
the deployed tags stay consistent.
