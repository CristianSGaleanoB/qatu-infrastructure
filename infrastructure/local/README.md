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
- Ports 30080 and 30300 free.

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

## Results

`infrastructure/load-tests/results` contains:

| File | Content |
| --- | --- |
| `hpa.csv` | CPU, current, desired and ready replicas of each service |
| `k6.txt` | Requests, failures and latency |
| `events.txt` | Scaling decisions reported by Kubernetes |

## Options

| Variable for `up` | Use |
| --- | --- |
| `BACKEND_IMAGE_TAG`, `FRONTEND_IMAGE_TAG` | Image tags to deploy. Default: `actividad-7-entrega`, the images of this release. An image with that tag already in Docker is used as is |
| `FIREBASE_ADMIN_JSON` | Path of the Firebase service account. Without it the catalogue works, but login does not |

## If something fails

- `Cannot pull ...`: repeat `docker login`; the token is missing or expired.
- `invalid option name` or `\r` errors on Windows: the clone has Windows line
  endings. Clone the repository again; `.gitattributes` prevents it.
- `port is already allocated`: stop the process that uses 30080 or 30300.
