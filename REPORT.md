# CSS4005 Final Project Report — Board games library

> DRAFT. Everything in `[TODO …]` must be filled in or checked by me before export to PDF.
> Figure numbers = screenshot file names `ci-zhaniya-abuova-8580_NN_*.png`.

## 0. Cover

| | |
|---|---|
| Student | Zhaniya Abuova, s23068299 |
| Course / stream | CSS4005 — [TODO ENG-1 / ENG-2] |
| Track | AWS — AWS Academy Learner Lab |
| Region / zones | `us-east-1`, zones `us-east-1a`, `us-east-1b` |
| Repository | https://github.com/zhaniyaabuova-alt/ci-zhaniya-abuova-8580 (public) |
| Demo video (if torn down) | [TODO link] |
| Submission date | 11 December 2026 |

## 1. Variant applied

| Field | My value | Where it is applied (file / screenshot) |
|---|---|---|
| theme | Board games library | `APP_NAME` in `k8s/10-configmap.yaml`; items are board games (Fig. 01, 25) |
| resource_prefix | ci-zhaniya-abuova-8580 | every resource name + `Project` tag via `default_tags` in `infra/main.tf` (Fig. 09–12) |
| vpc_cidr | 10.33.0.0/16 | `infra/terraform.tfvars`; subnets carved with `cidrsubnet()` (Fig. 10) |
| traffic_pattern | spiky | HPA fast scale-up / 120 s scale-down (`k8s/50-hpa.yaml`); ASG target tracking (`modules/cluster`); load test (Fig. 41) |
| rpo | 1 h | hourly EBS snapshots + mysqldump every 30 min + async replication (Fig. 18a/b, 35) |
| rto | 30 min | restore 2 s (Fig. 19); failover [TODO N] s (Fig. 35) |
| monthly_budget_usd | 25 | Learner Lab spend counter (Fig. 04); cost section 13 |
| db_engine | mysql | MySQL 8.0 primary + replica on VMs (Fig. 17a) |
| clickhouse_required | no | not deployed (`clickhouse_required = false`) |
| cluster | k3s-on-autoscaled-vms | k3s server + agents in an ASG over 2 zones (Fig. 23) |
| hpa_cpu_target | 70 | `k8s/50-hpa.yaml` (Fig. 26) |
| password_min_length | 16 | MySQL `validate_password.length = 16` (Fig. 17b), app checker (Fig. 02), CI test `tests/test_password_policy.py` |
| password_require_symbol | yes | `validate_password.special_char_count = 1`, `has_symbol` in the app, CI test |
| alert_cpu_pct | 80 | CloudWatch CPU alarms (`modules/monitoring`, Fig. [TODO 44]) |
| alert_5xx_per_min | 5 | CloudWatch 5xx alarm (Fig. [TODO 45]) |
| backup_retention_days | 30 | S3 lifecycle `expire-backups` 30 days (Fig. 11b), snapshot cleanup in `db-snapshot` script |

## 2. Architecture

### 2.1 Diagram

[TODO insert diagram]

```
Internet ──443/80──► ALB (public subnets 10.33.1.0/24 a, 10.33.2.0/24 b, self-signed cert in ACM)
                      │  NodePort 30080, health check /readyz
          ┌───────────┴─────────────── app subnets (private) ───────────────┐
          │ k3s server 10.33.11.10 (a)   k3s agents: ASG 2–4 (a + b)        │
          │ Traefik ingress → Service → Deployment boardgames (HPA 2–8)     │
          └───────────┬──────────────────────────────────────────────────────┘
                      │ 3306 (SG app → db, NACL)
          ┌───────────┴──── db subnets (private) ─────┐
          │ MySQL primary 10.33.21.10 (a) ──GTID──► replica 10.33.22.10 (b) │
          │ separate encrypted EBS data disks, hourly snapshots          │
          └──────────────────────────────────────────────┘
NAT gateway (1, in public a) for egress · S3 bucket ci-zhaniya-abuova-8580-files (attachments, backups)
ECR ci-zhaniya-abuova-8580-app · Secrets Manager (7 secrets) · CloudWatch alarms + dashboard + SNS · GitHub Actions
Access to VMs: SSM only (no SSH, no public IPs)
```

### 2.2 Shared responsibility

AWS is responsible for the physical data centres, the hypervisor, the network fabric, and the managed services I use (ALB, NAT gateway, S3, ECR, Secrets Manager, CloudWatch). I am responsible for everything inside my VMs and my configuration: the Ubuntu OS and its patches (unattended-upgrades), k3s, the security groups and NACLs, IAM use, encryption settings, the app image and its vulnerabilities, and my data. Because the database is self-hosted and not RDS, I also own MySQL installation, replication, backups, restore, failover and password policy. With RDS these would mostly be AWS's job.

### 2.3 Architecture Decision Records

**ADR-1: One NAT gateway instead of one per zone.**
Context: the private app and db subnets need outbound internet for packages, k3s, ECR, SSM and Secrets Manager. A NAT gateway costs about $33 per month plus data. Decision: one NAT gateway in us-east-1a with one private route table for both zones. Alternatives: a NAT per zone (HA, double cost), a NAT instance (cheaper, I would have to manage it), VPC endpoints (interface endpoints are also charged per hour). Consequences: if us-east-1a fails, the private subnets in 1b lose egress. Running pods and the database keep working, but new nodes cannot install k3s. This is acceptable for my $25 budget.

**ADR-2: Async GTID replication for the self-hosted MySQL.**
Context: RPO 1 h, RTO 30 min, the engine is MySQL, RDS is not allowed. Decision: primary in 1a and replica in 1b, asynchronous row-based replication with GTID auto-position and SSL. The replica is `super_read_only`; failover is scripted. Alternatives: semi-synchronous replication (less data loss, but higher write latency), Group Replication / InnoDB Cluster (needs 3 nodes, more cost and complexity). Consequences: replication lag stays at 0 s under my load (Fig. 17a), so the possible data loss is far below RPO 1 h. Failover is manual by script, not automatic.

**ADR-3: k3s on VMs, with the ALB in front of the Traefik ingress through a NodePort.**
Context: the variant is `k3s-on-autoscaled-vms`, Learner Lab has no EKS and no IAM roles for the AWS Load Balancer Controller. Decision: one k3s server plus agents in an ASG. The built-in servicelb is disabled. Traefik runs as a NodePort service (30080), and the ALB target group points at the ASG nodes. Alternatives: EKS (not allowed in the lab, $0.10/h), an AWS Load Balancer Controller (needs an IAM role), a LoadBalancer service with klipper (no cloud LB). Consequences: simple and cheap. The k3s server is a single point of failure for the control plane, and in my build both Traefik replicas ended up on the server node (Fig. 33). Next step: spread Traefik over the zones.

**ADR-4: Self-signed TLS certificate imported into ACM.**
Context: HTTPS is required on the ALB but I have no domain. Decision: Terraform `tls_self_signed_cert` is imported into ACM; HTTP 80 redirects to 443; the TLS policy is `ELBSecurityPolicy-TLS13-1-2-2021-06`. Alternatives: an ACM public certificate (needs a domain and DNS validation), no HTTPS. Consequences: the traffic is encrypted, but browsers show a warning (Fig. 25b). With a real domain, ACM DNS validation removes the warning and renews the certificate automatically. The private key is in the Terraform state, so the state must stay private.

**ADR-5: CI credentials in Learner Lab.**
Context: GitHub OIDC needs an IAM role and identity provider, which Learner Lab cannot create. Decision: the short-lived lab credentials (key, secret, session token) are stored as GitHub Secrets and updated at the start of each lab session. Deploy goes through SSM, so the Kubernetes API is never exposed. Consequences: deploys fail when the lab token expires. In a real account I would use OIDC with a role limited to ECR push and `ssm:SendCommand` on the k3s server.

## 3. Networking

| Tier | Zone | CIDR | Route |
|---|---|---|---|
| public | us-east-1a | 10.33.1.0/24 | rt-public: 0.0.0.0/0 → IGW |
| public | us-east-1b | 10.33.2.0/24 | rt-public |
| app | us-east-1a | 10.33.11.0/24 | rt-private: 0.0.0.0/0 → NAT |
| app | us-east-1b | 10.33.12.0/24 | rt-private |
| db | us-east-1a | 10.33.21.0/24 | rt-private |
| db | us-east-1b | 10.33.22.0/24 | rt-private |

Evidence: Fig. 09, 10.

| SG | Rule | Source / destination | Port | Why |
|---|---|---|---|---|
| lb | in | 0.0.0.0/0 | 80, 443 | the only public entry; 80 redirects to 443 |
| lb | out | SG app | 30080 | to the Traefik NodePort, incl. health checks |
| app | in | SG lb | 30080 | only the ALB reaches the nodes |
| app | in | SG app (self) | all | k3s API 6443, flannel VXLAN, kubelet between nodes |
| app | out | 0.0.0.0/0 | all | through NAT: packages, ECR, SSM, Secrets Manager, S3 |
| db | in | SG app | 3306 | only the app tier reaches MySQL |
| db | in | SG db (self) | 3306 | replication primary ↔ replica |
| db | out | 0.0.0.0/0 | all | through NAT: packages, AWS APIs (snapshots, S3) |

Rules use SG references, not CIDRs (Fig. 07). Second layer (Fig. 08): the network ACL on the db subnets allows 3306 only from 10.33.11–12.0/24 and 10.33.21–22.0/24 and denies 3306 from everywhere else (rule 140). Rule 200 allows return traffic on 1024–65535 because NACLs are stateless.

DB unreachable (Fig. 13): no VM has a public IP, and `nc -vz 10.33.21.10 3306` from the internet times out. The public tier holds only the ALB and the NAT gateway, and neither is allowed by `SG db`.

## 4. Compute, Linux and the Kubernetes cluster

- Launch templates with startup scripts for every role: `modules/database/userdata.sh.tpl` (MySQL), `modules/cluster/server.sh.tpl`, `modules/cluster/agent.sh.tpl`. VMs come up fully configured; no secrets are in user data. The k3s join token and DB passwords are read from Secrets Manager at boot.
- Hardening: SSH is disabled and there is no port 22. Access is through SSM Session Manager (`scripts/ssm-run.sh`). `unattended-upgrades` is installed. IMDSv2 is required. All disks are encrypted. `mysqld` runs as `mysql` and backups as the `dbbackup` user (Fig. 17c). App pods run as UID 10001 with a read-only root filesystem, all capabilities dropped, and seccomp RuntimeDefault. Open ports: Fig. 15 and 17c.
- Cluster (Fig. 23): k3s `v1.35.10+k3s1`, server 10.33.11.10 (1a), and agents in ASG `ci-zhaniya-abuova-8580-asg-k3s-agents` (min 2, max 4, both app subnets). Each node gets `topology.kubernetes.io/zone` from IMDS.
- Workload (`k8s/`, Fig. 26): Deployment with 2 replicas, requests 100m/160Mi, limits 500m/384Mi, readiness `/readyz`, liveness `/healthz`, non-root. `topologySpreadConstraints` by zone (`DoNotSchedule`, `nodeTaintsPolicy: Honor`) and by host. ClusterIP Service, Traefik Ingress, ConfigMap. The Secret `app-secrets` is created at deploy time from Secrets Manager by `scripts/remote-deploy.sh` and mounted as files (`DB_PASSWORD_FILE`, `SECRET_KEY_FILE`, mode 0440 with fsGroup 10001). It is never in git. The ECR pull secret is built on the node and refreshed every 6 h.
- HPA: CPU target 70 %, min 2, max 8 (Fig. 26).
- Rolling update (Fig. 27): `maxSurge 1`, `maxUnavailable 0`, preStop sleep 5 s. Probe during the rollout: [TODO N requests, all 200]. History: Fig. 28. Rollback with `kubectl rollout undo`: Fig. 29 [TODO probe result].
- Zone drill (Fig. 30, 31): I cordoned and drained the only node in us-east-1b. Both pods moved to 1a, and the PDB kept ≥ 1 pod running. Probe: [TODO N requests, all 200].
- Self-healing: deleting a pod → it is replaced at once (Fig. 32). Terminating agent VM i-02d73942be33a700a → the ASG launched i-086dbde396fe6bc4e, which joined the cluster by itself (Fig. 33, 34). User impact: 320 requests in 6 min, 306 × 200, 14 errors (9 timeouts, 5 × 502) in the first ~40 s until the node became NotReady.

## 5. Load balancing and auto scaling

- ALB `ci-zhaniya-abuova-8580-alb` in both public subnets. Listener 80 → 301 to 443; listener 443 (TLS 1.2/1.3) → target group on port 30080. Health check `/readyz` every 15 s, healthy 2, unhealthy 3, deregistration delay 30 s.
- Pod level: the HPA at 70 % CPU with scale-up of 100 % every 15 s and no stabilization window, so a spike is handled within one sync. Scale-down waits 120 s.
- Node level: ASG target tracking on average CPU 60 %, just below the 80 % alarm, so nodes are added before the alarm fires.
- Load test (Fig. 37–41): `hey -z 8m -c 100` on `/api/items` through the ALB. Pods went 2 → 8 in ~40 s and back to 2 two minutes after the load stopped. The ASG stayed at 2 agents: 8 pods fit on 3 nodes, and basic EC2 metrics (5 min) make node scaling slow. Improvements: higher `maxReplicas`, detailed monitoring, a scheduled minimum before known peaks. hey summary: [TODO requests/s, p95 latency, status codes].
- HTTPS: Fig. 25, 25b, ADR-4.

## 6. Storage

- Bucket `ci-zhaniya-abuova-8580-files`: versioning Enabled, SSE AES256, all four Block Public Access settings on. Lifecycle: noncurrent versions expire after 30 days, `items/` moves to STANDARD_IA after 30 days, `backups/` expires after 30 days (Fig. 11, 11b).
- Presigned URLs: `GET /api/items/{id}/attachment` redirects (307) to an S3 presigned URL, and `GET /api/items/{id}/attachment-url` returns the link. The links are signed with the node role, and their expiry is `PRESIGN_EXPIRES_SECONDS = 120` [TODO Fig. 48: link works, then `AccessDenied / Request has expired` after 2 min].
- DB data disk: a separate 10 GB gp3 encrypted EBS volume mounted on `/data`, with `/var/lib/mysql` bind-mounted from it. The OS disk is separate (Fig. 17c).
- Snapshots: a cron job at :05 every hour on both DB servers runs `db-snapshot`, which also deletes snapshots older than 30 days (Fig. 18a).

## 7. Self-hosted database

- MySQL 8.0.46 on Ubuntu 24.04: primary 10.33.21.10 (1a), replica 10.33.22.10 (1b). GTID, ROW binlog, SSL replication; replica `super_read_only`. Lag 0 s (Fig. 17a).
- ClickHouse: not required by my variant.
- Roles: `admin` (owner of `boardgames`, not used by the app), `app_rw` (SELECT/INSERT/UPDATE/DELETE only), `app_ro` (SELECT), `repl`. Denied actions (Fig. 17b): `app_ro` INSERT → ERROR 1142; `app_rw` CREATE TABLE → ERROR 1142; `admin` reading `mysql.user` → ERROR 1142. Because `app_rw` cannot create tables, the schema is created by the owner with `scripts/db-schema.sh`.
- Password policy: `validate_password` with length 16, policy MEDIUM, 1 special character. A short password and a long password without a symbol are both rejected with ERROR 1819 (Fig. 17b). The app checker rejects `qwerty` (Fig. 02). The CI test checks the generated passwords.
- Backups: hourly EBS snapshots on both servers plus `mysqldump` of the replica every 30 min to `s3://…/backups/mysql/`, kept for 30 days. Worst-case data loss from backups alone is ≤ 30 min, which is under RPO 1 h; with replication it is ~0.
- Restore test (Fig. 19): the newest dump was restored into a new database `boardgames_restore`, and the data is there. Time: 2 s (RTO 30 min).
- Failover drill (Fig. 35): MySQL on the primary was stopped, the replica was promoted, and the app was pointed to it (ConfigMap + rollout restart). Downtime [TODO N] s, which is under RTO 30 min. The marker row written just before the failure is on the new primary, so there was no data loss. Failback with planned switchover: Fig. 36.

| | Self-hosted MySQL (this project) | Amazon RDS for MySQL |
|---|---|---|
| Backups | my cron scripts: snapshots + mysqldump, my retention | automated, point-in-time restore to the second |
| Patching | I patch the OS and MySQL | AWS patches in a maintenance window |
| Failover | my script, ~[TODO] s, manual start | Multi-AZ automatic failover, ~60–120 s |
| Monitoring | I set up metrics and logs | Enhanced Monitoring, Performance Insights |
| Cost (24/7) | 2 × t3.small + 2 × 22 GB gp3 ≈ $34/month | db.t3.small Multi-AZ ≈ $50/month + storage |
| Effort | high: I own everything | low |

Conclusion: I would choose RDS for a production team without DB specialists, because it gives safer failover, PITR and patching for little extra money. Self-hosting makes sense when you need full control (versions, plugins, OS tuning), very low cost at small scale, or, as here, to learn how it all works.

## 8. Identity and secrets

- All VMs use `LabInstanceProfile` (Learner Lab cannot create roles). Pods use the node role through IMDSv2 (hop limit 2). There are no access keys on servers or in images.
- The least-privilege policy I would attach in a real account (node role):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {"Sid": "ReadOwnSecrets", "Effect": "Allow", "Action": "secretsmanager:GetSecretValue",
     "Resource": "arn:aws:secretsmanager:us-east-1:339713067178:secret:ci-zhaniya-abuova-8580/*"},
    {"Sid": "AppBucketPrefix", "Effect": "Allow", "Action": ["s3:GetObject", "s3:PutObject"],
     "Resource": "arn:aws:s3:::ci-zhaniya-abuova-8580-files/items/*"},
    {"Sid": "ListOwnBucket", "Effect": "Allow", "Action": "s3:ListBucket",
     "Resource": "arn:aws:s3:::ci-zhaniya-abuova-8580-files"},
    {"Sid": "PullOwnImage", "Effect": "Allow",
     "Action": ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"],
     "Resource": "arn:aws:ecr:us-east-1:339713067178:repository/ci-zhaniya-abuova-8580-app"},
    {"Sid": "EcrToken", "Effect": "Allow", "Action": "ecr:GetAuthorizationToken", "Resource": "*"},
    {"Sid": "Ssm", "Effect": "Allow",
     "Action": ["ssm:UpdateInstanceInformation", "ssmmessages:*", "ec2messages:*"], "Resource": "*"}
  ]
}
```

  The DB servers would get a separate role: their own secrets, `s3:PutObject` on `backups/*`, and `ec2:CreateSnapshot` / `DeleteSnapshot` / `DescribeSnapshots` limited by tag `Project=ci-zhaniya-abuova-8580`. The gap: `LabRole` is much broader than this.
- Secrets in Secrets Manager (Fig. 12): `mysql-root`, `db-admin`, `db-app-rw`, `db-app-ro`, `db-replication`, `app-secret-key` (48 chars), `k3s-token`. They are generated by `random_password` (24 chars, 2 symbols). VMs read them at boot; the DB backup credentials file has mode 0400. Pods get them as a Kubernetes Secret created at deploy time and mounted as files.
- Nothing secret in git, images, user data or outputs: gitleaks scans the whole history in CI (section 10). Terraform outputs contain only IDs and names. The Terraform state does contain the passwords and the TLS key: it is local, in `.gitignore`, and only on my laptop. In a real setup I would use an S3 backend with encryption, versioning and locking.
- Rotation plan for `app_rw` without downtime: (1) create `app_rw2` with the same grants and a new password from Secrets Manager; (2) update the secret and the ConfigMap user, redeploy (rolling, zero downtime); (3) after all pods use `app_rw2`, drop `app_rw`. Alternative: MySQL 8 dual passwords (`ALTER USER … RETAIN CURRENT PASSWORD`, then `DISCARD OLD PASSWORD`).

## 9. Containers and CI/CD

- Image: multi-stage `Dockerfile`, python:3.12-slim with OS updates, runs as non-root UID 10001, HEALTHCHECK. Built for linux/amd64 and pushed to ECR `ci-zhaniya-abuova-8580-app` with immutable tags (git SHA). Scan on push is on, and lifecycle keeps 10 images (Fig. 22).
- Pipeline `.github/workflows/ci.yml`: lint (ruff) → tests (pytest, incl. the password-policy test) → `terraform fmt -check` / `validate` → gitleaks (whole history) → Trivy config (IaC) → docker build → Trivy image (fails on CRITICAL) → on `main`: push to ECR → `scripts/k8s-deploy.sh` (fails if `rollout status` times out, i.e. readiness probes fail). Rollback: manual run with input `rollback_tag` deploys a previous tag. [TODO Fig. 42 green run, Fig. 43 blocked run]
- Deploy and rollback evidence: Fig. 24, 27–29.
- CI authentication: see ADR-5.

## 10. Security checks — findings table

| Check | Tool | Finding | Severity | Status |
|---|---|---|---|---|
| Secret scan | gitleaks (CI, full history) | [TODO result] | — | [TODO] |
| Image scan | Trivy + ECR scan on push | [TODO counts] | [TODO] | build fails on CRITICAL; [TODO] |
| IaC scan | Trivy config | [TODO e.g. ALB is internet-facing, SG egress 0.0.0.0/0, no VPC flow logs] | HIGH | accepted: the ALB must be public; egress needed via NAT; flow logs = future work |
| Password policy | MySQL validate_password + app checker + CI test | weak passwords rejected | — | fixed / enforced |
| Network review | manual (section 3) | only the ALB has 0.0.0.0/0 inbound (80/443) | — | OK |
| Network review | manual | single NAT = egress SPOF | low | accepted (ADR-1) |
| Storage review | manual | BPA on, SSE on bucket, EBS encrypted, ECR AES256 | — | OK |
| IAM review | manual | LabRole broader than needed | medium | accepted, Learner Lab limit; ideal policy in section 8 |
| TLS | manual | self-signed certificate → browser warning | low | accepted (ADR-4) |
| Reliability | manual | both Traefik replicas on the k3s server node | medium | to fix: spread Traefik over zones |

## 11. Infrastructure as Code

```
infra/
  main.tf  variables.tf  outputs.tf  terraform.tfvars (variant, no secrets)
  modules/network     VPC, 6 subnets, IGW, NAT, routes, NACL
  modules/security    security groups (lb, app, db)
  modules/storage     S3 bucket settings (bucket created by CLI: Learner Lab SCP)
  modules/secrets     random_password + Secrets Manager
  modules/database    launch templates, MySQL VMs, data disks, startup script
  modules/cluster     ECR, k3s server, agent launch template + ASG + scaling policy
  modules/lb          ALB, target group, ACM certificate, listeners
  modules/monitoring  SNS, CloudWatch alarms, dashboard
k8s/                  manifests applied by scripts/remote-deploy.sh (CI deploy job)
```

- State: local `terraform.tfstate`, in `.gitignore`, never committed (it contains secrets). Real setup: S3 backend with versioning, SSE and locking.
- `fmt -check` and `validate` run in CI.
- Reproducibility: [TODO destroy → apply time, or: "a full destroy/apply was not run before the defense, to keep the demo environment. Every resource is in Terraform; the only manual step is `terraform apply`."]
- Learner Lab notes: S3 bucket creation goes through the CLI because an SCP denies `GetBucketObjectLockConfiguration`; `LabInstanceProfile` is used instead of own roles.

## 12. Monitoring and logging

- Dashboard `ci-zhaniya-abuova-8580-dashboard`: ALB requests and 5xx, latency p50/p95, healthy/unhealthy nodes, CPU of agents, server and DB, ASG size, alarm status [TODO Fig. 44].
- Alarms → SNS `ci-zhaniya-abuova-8580-alerts`: CPU > 80 % (agents, k3s server, DB primary, DB replica), 5xx > 5 per minute, unhealthy targets > 0, p95 latency > 1 s.
- Alarm firing → resolving: [TODO Fig. 45/46: the Deployment was scaled to 0 → 5xx and unhealthy-target alarms went ALARM (email), then back to 2 replicas → OK].
- Logs: the app writes JSON lines with `request_id` (`kubectl logs`). [TODO / gap: shipping pod logs to CloudWatch Logs with Fluent Bit and a saved Logs Insights query by request_id is planned but not built. App RED metrics are exposed on `/metrics` but not scraped into CloudWatch.]

## 13. High availability, Well-Architected and cost

- Zone drill: section 4 (Fig. 30–31). Node drill: Fig. 33–34. DB failover: Fig. 35.
- **Operational excellence:** everything is in Terraform and scripts; deploys and drills are repeatable scripts (`k8s-deploy.sh`, `db-failover.sh`, `probe.sh`); CI runs every check.
- **Security:** no public IPs except the ALB; SG chaining by reference plus a NACL; no SSH; secrets only in Secrets Manager; encryption everywhere; non-root containers; scans in CI.
- **Reliability:** 2 zones for the ALB, nodes, pods and DB; HPA plus ASG; PDB; tested zone, node, pod and DB failover and restore. Weak points: single NAT, single k3s server, Traefik on one node.
- **Performance efficiency:** the HPA reacts within seconds (Fig. 41); t3.small fits the load; the lightweight k3s distribution.
- **Cost optimization:** single NAT, k3s instead of EKS, small instances, S3 lifecycle to IA and expiry, ECR keeps 10 images, alarms only on key metrics.
- **Sustainability:** small burstable instances, scale-in after spikes, resources destroyed after grading.

Cost estimate for 24/7, one month (us-east-1, on-demand) [TODO confirm in AWS Pricing Calculator + screenshot]:

| Item | Calculation | $/month |
|---|---|---|
| EC2 5 × t3.small (2 DB, k3s server, 2 agents) | 5 × $0.0208 × 730 h | 75.9 |
| EBS gp3 ~104 GB | 104 × $0.08 | 8.3 |
| NAT gateway | $0.045 × 730 + data | ~33.5 |
| ALB | $0.0225 × 730 + ~1 LCU | ~22.3 |
| Public IPv4 (NAT EIP + 2 ALB) | 3 × $0.005 × 730 | 11.0 |
| Secrets Manager 7 secrets | 7 × $0.40 | 2.8 |
| S3, ECR, snapshots, CloudWatch alarms | small | ~3 |
| **Total** | | **≈ $157** |

24/7 does not fit my **$25** budget. How I stayed inside it: the lab runs only in work sessions (~$0.20/h for EC2, NAT, ALB and IPv4), which is ~$16 for 80 h plus storage. Actual spend from the lab counter: [TODO $X of $50] (Fig. 04). Optimizations applied: one NAT (ADR-1), k3s instead of EKS (saves $73/month), t3.small sizes, S3 lifecycle, ECR lifecycle. Further: ARM t4g.small (free trial until 31 Dec 2026), Spot instances for agents (~70 % cheaper), a NAT instance or VPC endpoints instead of the NAT gateway, scheduled scale-in at night, and a budget alarm at $25 in a real account (AWS Budgets is not available in Learner Lab).

Teardown proof: [TODO after grading: `terraform destroy` + screenshot of empty EC2/ELB/NAT lists].

## 14. Reflection

- Hardest problems:
  1. The replica disk appeared after cloud-init had already given up waiting ("data disk did not appear"). I reran the bootstrap through SSM and documented a longer wait.
  2. `RunInstances` rejected the k3s server because the security group was in the launch template while the instance set its own subnet and IP. I moved the SG to the instance.
  3. Zone spread with `DoNotSchedule` would block pods when a zone is drained. I added `nodeTaintsPolicy: Honor`.
  4. The app user has no CREATE privilege by design, so the schema is created by the owner (`db-schema.sh`).
- Next time: an S3 remote state backend; Fluent Bit to CloudWatch Logs; spread Traefik; detailed monitoring for faster node scaling; automatic DB failover (Orchestrator / ProxySQL).
- Sources and tools: AWS docs (VPC, ALB, ASG, ACM, SSM, Secrets Manager, CloudWatch), k3s docs (server/agent install, HelmChartConfig for Traefik), Kubernetes docs (HPA v2, topology spread, PDB), MySQL 8.0 manual (GTID replication, validate_password), the course Free Tier Guide. AI assistant (Claude) helped write the Terraform modules, scripts and this draft and explained errors. I ran every command myself, checked the outputs, and can explain every file.
