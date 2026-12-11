# ADR-4: Self-signed TLS certificate imported into ACM.

Status: accepted · Date: 2026-12-10

Context: HTTPS is required on the ALB but I have no domain. Decision: Terraform `tls_self_signed_cert` is imported into ACM; HTTP 80 redirects to 443; the TLS policy is `ELBSecurityPolicy-TLS13-1-2-2021-06`. Alternatives: an ACM public certificate (needs a domain and DNS validation), no HTTPS. Consequences: the traffic is encrypted, but browsers show a warning (Fig. 25b). With a real domain, ACM DNS validation removes the warning and renews the certificate automatically. The private key is in the Terraform state, so the state must stay private.
