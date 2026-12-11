# Qatu infrastructure baseline

This repository contains Qatu's infrastructure and deployment automation: shared Docker Compose services, Nginx, Mosquitto, SonarQube, and Ansible blue/green automation. It was imported as the Week 1 Capstone baseline from `qatu-service` commit `083853407804eb205e9bd32bfb94135040c6792e`.

## Quick path

1. Install Docker Compose and, only when required, Ansible.
2. Start shared local services with `docker compose -f infrastructure/docker-compose-shared.yml up -d`.
3. Inspect services with `docker compose -f infrastructure/docker-compose-shared.yml ps`.

The shared compose configuration exposes Nginx, Mosquitto on TCP 1883/WebSocket 9001, and SonarQube with its PostgreSQL database.

To run Qatu with autoscaling on your machine and load test it, see
[Qatu on a local cluster](infrastructure/local/README.md).

For a step-by-step explanation of the autoscaling lab, and how to run it from
scratch locally or with your own GitLab runner, see the
[Lab 7 guide (Spanish)](docs/lab-07-autoescalado.md).

For the Week 6 metrics, logs, traces and simulated alert lab, see
[Run Qatu observability on an isolated local cluster](infrastructure/terraform/observability/README.md).
This lab is separate from the shared Qatu Terraform state and runner.

## Architecture boundary

| Component | Responsibility |
| --- | --- |
| `infrastructure/` | Shared services, Nginx routing, Mosquitto, SonarQube, and blue/green Compose definitions |
| `ansible/` | Docker-host bootstrap and blue/green deployment playbooks |
| Frontend dependency | Nginx serves the SPA and forwards `/api`; browser clients use MQTT WebSocket |
| Backend dependency | Backend is routed through Nginx and connects to PostgreSQL/Firebase/MQTT outside this repository |

For blue/green Compose definitions, set `QATU_BACKEND_IMAGE` and `QATU_FRONTEND_IMAGE` to images in the team's registry. Database and application values such as `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, `DB_NAME`, `DB_SCHEMA`, `NODE_ENV`, and `JWT_SECRET` must be provided outside version control.

## Migration safeguards

The original source files were retained except for the following environment-specific operational references:

- The production Ansible inventory is now a non-operational template; the previous host and jump-host were removed.
- Blue/green compose files require explicit image variables and default to a non-routable example registry, preventing accidental pulls from the legacy registry.
- Nginx uses `qatu.localhost`, `dev.qatu.localhost`, and `sonar.qatu.localhost` instead of legacy public deployment domains. Configure approved production server names through a reviewed deployment change.
- The inherited GitLab deployment pipeline was intentionally excluded because it can publish images and run Ansible against a legacy environment.

## Current limitations

- This baseline does not deploy cloud resources or configure production credentials.
- Blue/green automation must not be run until the team defines a target environment, registry, inventory, protected variables, and review process.
- The Week 1 CI task will add validation-only pipeline stages; it will not enable real deployment.
