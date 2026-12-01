---
inclusion: always
---

# Project Tiers

A throwaway demo and a production system should not get the same hardening. Each project declares one tier in its project instructions, for example in `aws-config.md`, as one line with one value:

```text
Tier: prototype
```

A tier that is missing or still contains a placeholder or list of options is undeclared. For an undeclared project, apply prototype rigor to process, tests, and documentation, but take the recoverable option wherever a choice is irreversible: retain stateful resources and leave `autoDeleteObjects` off. Say so once, and ask for the tier before any AWS command that changes resources. A wrong guess toward retention costs a manual cleanup; a wrong guess toward `DESTROY` costs the data.

The security baseline applies at every tier. Project instructions can adjust any cell below, but they cannot lower that baseline or relax `agent-safety.md`.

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
