---
inclusion: always
---

# Project Tiers

A throwaway demo and a production system shouldn't get the same hardening. Each project declares one tier in its workspace steering, for example in `.kiro/steering/aws-config.md`:

```text
Tier: demo | prototype | production
```

If no tier is declared, treat the project as a prototype, say so once, and suggest adding the line. The security baseline in security-wellarchitected.md applies at every tier. Workspace steering can override anything below.

| Area | Demo | Prototype | Production |
|---|---|---|---|
| Purpose | One presentation, then torn down | Shared with stakeholders for weeks or months | Real users or real data |
| Data | Synthetic only | Synthetic or sanitized | Real; classify it before storing |
| Encryption at rest | Service defaults | Service defaults | Customer-managed KMS keys where compliance or key-policy control requires them |
| Networking | No VPC unless a service needs one | VPC only for services that need one | Private subnets and VPC endpoints for compute that reaches VPC resources |
| Availability | Single AZ | Single AZ | Multi-AZ for stateful services; backups and point-in-time recovery |
| Removal policy | `DESTROY` with `autoDeleteObjects: true` | `DESTROY` unless the data is hard to recreate | `RETAIN` and deletion protection for stateful resources |
| Observability | Structured logs | Logs and tracing | Logs, tracing, business metrics, and alarms wired to an action |
| Tests | Unit tests for core logic and a smoke test of the deployed stack | Plus integration tests for each AWS integration | Plus E2E tests for critical journeys; CI tests an isolated stack before promotion |
| Documentation | README with what, deploy, and cleanup | Full README and an architecture diagram | Plus decision records and an operations runbook |
| Cost control | Tags and a teardown script | Plus an AWS Budgets alert | Plus a cost review of every `cdk diff` |
