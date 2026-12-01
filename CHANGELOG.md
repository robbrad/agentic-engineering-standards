# Changelog

All notable changes to this project are documented here.

## Unreleased

### Added

- Agent-neutral engineering standards for AWS serverless work.
- Generated Kiro adapter with 17 steering files.
- Safety rules that project defaults may not relax, covering untrusted content, approvals, targets, secrets, and real data.
- Repeatable global and workspace installer with project-specific AWS configuration templates.
- Primary-source register for time-sensitive product claims.
- Public release verifier and read-only CI workflow.
- Appendix-free article source and retained controlled-comparison evidence.

### Changed

- Replaced organization-specific credential guidance with generic named-profile and IAM Identity Center guidance.
- Made undeclared AWS targets and project tiers fail closed.
- Consolidated approval boundaries under the safety standard and made authentication plus private-origin denial a fail-closed release gate before frontend publication.
- Strengthened object-level authorization, secret delivery, idempotency scoping, SQS partial-batch guidance, and a consistent snake_case convention for OpenAPI path-parameter names.
- Corrected canonical pattern examples to preserve caller authorization, explicit SDK timeouts and retries, trace privacy, event envelopes, and transactional outbox behavior.
- Recast CDK replacement and teardown statements as tier-aware risk controls.
- Updated Kiro custom-agent guidance for current CLI V3 inheritance behavior.

### Removed

- Active global AWS configuration template from generated steering. Global installs no longer create project-specific account or tier configuration, and upgrades back up and remove legacy global `aws-config.md` files for workspace migration.
