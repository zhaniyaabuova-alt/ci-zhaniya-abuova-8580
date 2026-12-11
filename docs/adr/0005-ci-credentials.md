# ADR-5: CI credentials in Learner Lab.

Status: accepted · Date: 2026-12-10

Context: GitHub OIDC needs an IAM role and identity provider, which Learner Lab cannot create. Decision: the short-lived lab credentials (key, secret, session token) are stored as GitHub Secrets and updated at the start of each lab session. Deploy goes through SSM, so the Kubernetes API is never exposed. Consequences: deploys fail when the lab token expires. In a real account I would use OIDC with a role limited to ECR push and `ssm:SendCommand` on the k3s server.
