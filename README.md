# Board games library — a production-grade cloud platform on AWS

CSS4005 final project · Zhaniya Abuova (s23068299) · AWS Academy Learner Lab · `us-east-1`

A small web app (FastAPI) for a board games library, and the cloud platform around it. I built and operated the platform myself: networking, a k3s cluster on autoscaled VMs, a self-hosted MySQL with replication and backups, a load balancer with HTTPS, CI/CD with security scans, monitoring and alerts, and tested failure drills. Everything is code: Terraform, startup scripts, Kubernetes manifests and GitHub Actions.

Full report: [`REPORT.md`](REPORT.md) / `REPORT.pdf` · Decisions: [`docs/adr/`](docs/adr/)

## Architecture

```
Internet ──443/80──► ALB (public subnets 10.33.1.0/24 a, 10.33.2.0/24 b, TLS)
                      │  NodePort 30080, health check /readyz
          ┌───────────┴────────── app subnets 10.33.11-12.0/24 ──────────┐
          │ k3s server (a) + agents in an Auto Scaling Group (a + b)      │
          │ Traefik Ingress → Service → Deployment (HPA 2–8 pods, 70 % CPU)│
          └───────────┬───────────────────────────────────────────────────┘
                      │ 3306 (security group app → db, NACL)
          ┌───────────┴──── db subnets 10.33.21-22.0/24 ─────┐
          │ MySQL primary (a) ──GTID──► replica (b)          │
          │ encrypted data disks · hourly snapshots           │
          └───────────────────────────────────────────────────┘
S3 (attachments, backups) · ECR · Secrets Manager · CloudWatch + SNS · 1 NAT gateway · GitHub Actions
No public IP on any VM, no SSH: access through SSM Session Manager.
```

## My variant

| | |
|---|---|
| Prefix / VPC | `ci-zhaniya-abuova-8580` · `10.33.0.0/16` |
| Traffic | spiky → fast HPA scale-up, ASG target tracking |
| RPO / RTO | 1 h / 30 min |
| Budget | 25 USD per month |
| Database | MySQL, self-hosted (no RDS), no ClickHouse |
| Cluster | k3s on autoscaled VMs, HPA CPU 70 % |
| Passwords | at least 16 characters with a symbol |
| Alarms | CPU > 80 %, 5xx > 5 per minute |
| Backups | kept 30 days |

## Repository

| Path | What is there |
|---|---|
| `app/`, `tests/` | the FastAPI app and its tests (incl. the password-policy test of my variant) |
| `infra/` | Terraform: `network`, `security`, `storage`, `secrets`, `database`, `cluster`, `lb`, `monitoring` modules |
| `infra/modules/*/*.sh.tpl` | startup scripts for the MySQL VMs, the k3s server and the k3s agents |
| `k8s/` | Deployment, Service, Ingress, HPA, PDB, ConfigMap |
| `app/sql/` | MySQL role and grant scripts |
| `scripts/` | deploy, build, SSM helper, DB verify / restore / failover / failback, drills, load-test recorder |
| `.github/workflows/ci.yml` | lint → test → terraform → gitleaks → Trivy (IaC, image) → push to ECR → deploy → rollback |
| `docs/adr/` | Architecture Decision Records |

## How to deploy

You need: Terraform ≥ 1.6, AWS CLI v2, Docker (buildx), an AWS account or Learner Lab session in `us-east-1`.

```bash
# 1. Infrastructure (network, DB servers, k3s cluster, ALB, monitoring)
cd infra
terraform init
terraform apply -var alert_email=you@example.com   # then confirm the SNS email
cd ..

# 2. Check the database (bootstrap, replication, roles, password policy, backups)
bash scripts/db-verify.sh
scripts/db-schema.sh                                  # the DB owner creates the app table

# 3. Build, push and deploy the app
scripts/build-push.sh                                 # tag = git SHA
scripts/k8s-deploy.sh "$(git rev-parse --short HEAD)"

# 4. Open it
curl -k "$(cd infra && terraform output -raw app_url)/readyz"
```

After that, every push to `main` builds, scans and deploys through GitHub Actions. The pipeline needs the secrets `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN` (Learner Lab keys, refreshed every session). Rollback: run the workflow by hand with `rollback_tag` set to an older image tag.

Useful commands:

```bash
scripts/kubectl.sh "get pods -n boardgames -o wide"   # kubectl on the private k3s server through SSM
scripts/probe.sh 120                                  # count HTTP codes during a rollout or drill
bash scripts/db-restore-test.sh                       # restore the newest backup, measure the time
bash scripts/db-failover.sh && bash scripts/db-failback.sh
```

Teardown: `cd infra && terraform destroy`. Then empty and delete the S3 bucket, which was created with the CLI.

## Results

| Drill / test | Result |
|---|---|
| Rolling update and rollback | no failed requests (`maxUnavailable: 0`, readiness probe, preStop) |
| Zone 1b drained | both pods moved to zone 1a, the site stayed up |
| Node VM terminated | 306 of 320 requests OK; the ASG started a new VM and it joined k3s by itself |
| DB failover | replica promoted, app switched, no data lost (marker row) |
| Restore from backup | 2 seconds (RTO 30 min) |
| Load test (100 clients, 8 min) | HPA went from 2 to 8 pods in about 40 s, back to 2 two minutes later |
| Alarm drill | 5xx and unhealthy-target alarms fired, sent email, and went back to OK |

## What I learned

- When everything is in Terraform and startup scripts, a broken server is easy to replace.
- Testing failures on purpose shows the weak points early: in my build, both Traefik replicas were on one node, and a strict zone rule could block pods.
- A self-hosted database is a lot of work: replication, backups, restore, failover and patching are all mine. For a real team I would choose RDS.
- Learner Lab limits (no IAM roles, no OIDC, no Budgets) need workarounds, and I wrote each one down in the report.

## Run the app locally

```bash
docker compose up --build        # http://localhost:8080
pytest -q && ruff check .
```
