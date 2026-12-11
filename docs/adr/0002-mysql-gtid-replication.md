# ADR-2: Async GTID replication for the self-hosted MySQL.

Status: accepted · Date: 2026-12-10

Context: RPO 1 h, RTO 30 min, the engine is MySQL, RDS is not allowed. Decision: primary in 1a and replica in 1b, asynchronous row-based replication with GTID auto-position and SSL. The replica is `super_read_only`; failover is scripted. Alternatives: semi-synchronous replication (less data loss, but higher write latency), Group Replication / InnoDB Cluster (needs 3 nodes, more cost and complexity). Consequences: replication lag stays at 0 s under my load (Fig. 17a), so the possible data loss is far below RPO 1 h. Failover is manual by script, not automatic.
