# Local MicroK8s deployment

This is a single-node teaching environment, not a production deployment. It builds Qatu images locally, imports them into MicroK8s and applies the lab resources. Firebase must be configured separately. Do not use production data or credentials.

## Prerequisites

- Ubuntu VM with MicroK8s ready, DNS and hostpath storage enabled, Docker, OpenSSL and sufficient disk space. The user must have access to Docker and MicroK8s.
- Sibling directories `frontend`, `backend` and `infrastructure` containing the selected project revisions. This script does not clone or update repositories.
- A Firebase project with Authentication enabled, web app configuration and a separate service-account JSON file for the backend. Keep the JSON outside the repositories with restrictive permissions. Never paste it into issues, screenshots or chat.
- The Firebase web values are embedded in the frontend image at build time; they are not the private Admin key. Configure Firebase's authorized domains and API restrictions appropriately.

## Deployment

1. Copy `firebase-web.env.example` to a private location outside the repositories and fill in the web app values. It is sourced as shell code: use only a file you trust.
2. From the Ubuntu VM run:

   ```bash
   bash infrastructure/infrastructure/k8s/deploy-local.sh /path/to/firebase-web.env /path/to/firebase-admin.json
   ```

3. Inspect `microk8s kubectl -n qatu get pods,svc` and test the frontend at `http://VM_IP:30080/` and the API using `curl -i http://VM_IP:30300/`. A VM using VirtualBox NAT requires appropriate host-only networking, NAT forwarding or an SSH tunnel; the guest NAT address may not be reachable directly from the host.

The database password is generated on the first run and stored as a Kubernetes Secret. Repeated runs preserve existing database and Firebase Secrets. The SQL ConfigMap initializes a **new empty** PostgreSQL volume; changing the SQL files does not migrate an existing database. Deployment restarts do not reset the database password or remove persistent data.

The bundled MQTT broker permits anonymous connections inside the cluster for the isolated lab only; it does not implement authentication, ACLs or TLS. The Service is internal, not a NodePort. The current frontend connects to `localhost:9001` on the browser's computer. To test real-time messaging from the host, run `microk8s kubectl -n qatu port-forward svc/mosquitto 9001:9001` on the VM and a separate SSH tunnel from the host to the VM's loopback port 9001. Real-time functionality is not verified by the deployment script.

## Secrets and rotation

Kubernetes Secrets are not automatically encrypted by base64. Protect access to the cluster and configure and verify encryption at rest separately if required. This script does not encrypt the source Admin JSON or the Kubernetes datastore.

Replacing a Firebase key requires updating the Secret from a new file, restarting the backend, verifying access and revoking the old key through the authorized Firebase project. Changing the database Secret alone does not change the password inside an existing PostgreSQL database: rotate the database role and its clients together. Do not delete PVCs to troubleshoot without an approved backup and recovery plan.

## Evidence for the laboratory

Capture the MicroK8s node and Kompose version, generated manifests, `kubectl -n qatu get pods,svc`, frontend in the browser, and the backend HTTP response. Do not capture credentials. Document the architecture and decisions in the team Wiki and use commits on `main` or tags pointing to `main` as required by the assignment. A successful deployment and integration must be observed before claiming completion.

## Local script checks

Run `bash infrastructure/infrastructure/k8s/tests/test-deploy-local.sh` from the workspace root. The test substitutes Docker, MicroK8s and OpenSSL with local stubs; it checks Secret creation and preservation, lookup errors and the existing-PVC guard. It does not deploy or validate real containers, network access or Firebase.

## Optional observability

On a disposable VM only, follow the [Week 6 observability guide](../terraform/observability/README.md)
before invoking `deploy-local.sh` with `--observability` as the third argument.
The default two-argument deployment does not enable the browser OTLP route,
backend OTLP exporter, or dedicated internal metrics listener.
