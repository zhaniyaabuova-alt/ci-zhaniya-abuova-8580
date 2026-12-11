# ADR-3: k3s on VMs, with the ALB in front of the Traefik ingress through a NodePort.

Status: accepted · Date: 2026-12-10

Context: the variant is `k3s-on-autoscaled-vms`, Learner Lab has no EKS and no IAM roles for the AWS Load Balancer Controller. Decision: one k3s server plus agents in an ASG. The built-in servicelb is disabled. Traefik runs as a NodePort service (30080), and the ALB target group points at the ASG nodes. Alternatives: EKS (not allowed in the lab, $0.10/h), an AWS Load Balancer Controller (needs an IAM role), a LoadBalancer service with klipper (no cloud LB). Consequences: simple and cheap. The k3s server is a single point of failure for the control plane, and in my build both Traefik replicas ended up on the server node (Fig. 33). Next step: spread Traefik over the zones.
