# ADR-1: One NAT gateway instead of one per zone.

Status: accepted · Date: 2026-12-10

Context: the private app and db subnets need outbound internet for packages, k3s, ECR, SSM and Secrets Manager. A NAT gateway costs about $33 per month plus data. Decision: one NAT gateway in us-east-1a with one private route table for both zones. Alternatives: a NAT per zone (HA, double cost), a NAT instance (cheaper, I would have to manage it), VPC endpoints (interface endpoints are also charged per hour). Consequences: if us-east-1a fails, the private subnets in 1b lose egress. Running pods and the database keep working, but new nodes cannot install k3s. This is acceptable for my $25 budget.
