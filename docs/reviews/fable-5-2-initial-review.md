# Fable 5.2 initial standards review

## Purpose

Claude Fable 5.2 reviewed the first public-release candidate before publication. The review challenged contradictions, unsafe defaults, copied examples, inclusion modes, AWS claims, and instruction load. A second planning pass applied this repository's north star:

> Product documentation tells an agent what a tool can do today. Engineering standards tell it which choices to make, when to make them, what evidence good work requires, and why those practices exist.

The review informed the changes; it did not replace engineering judgment or primary-source verification.

## Review method

- Model: `us.anthropic.claude-fable-5-2`
- Region: `us-east-1`
- Thinking: adaptive, effort `max`
- Files: README, Kiro adapter manifest, and all 17 standards
- Source SHA-256 hashes were recorded with each Bedrock response
- Initial review: 28,472 input tokens, 128,000 output tokens, stopped at `max_tokens`
- Continuation: 45,816 input tokens, 124,278 output tokens, completed with `end_turn`
- Focused implementation plan: 67,443 input tokens, 96,761 output tokens, completed with `end_turn`

Fable did not consult external sources. It marked recalled product behavior with `[verify]`. Those claims were either checked against primary sources, given durable fallback wording, or deferred.

## Accepted for the first release

- Add a non-overridable safety standard and treat repository and tool content as information rather than instruction.
- Consolidate approval boundaries and cover AWS mutations, real-data reads, external publication, destructive Git operations, and changes outside the workspace.
- Treat placeholder account and tier configuration as undeclared and fail toward recoverability.
- Stop global installation from creating one AWS account and tier configuration for every workspace.
- Confirm AWS account identity before mutating commands and stop on access denial.
- Add object-level authorization, caller-scoped idempotency, runtime secret retrieval, and trace privacy.
- Require `ReportBatchItemFailures` alongside partial batch responses.
- Correct the Pydantic settings package and Powertools idempotency behavior.
- Fix canonical examples that omitted caller authorization, leaked static type packages into runtime, captured responses in traces, or published events without durable outbox treatment.
- Add a primary-source register for time-sensitive product claims.
- Preserve the decision and reason behind durable software methodologies.

## Rejected or deferred

- Do not delete the refactoring smell map. It connects recognized symptoms to named, behavior-preserving techniques.
- Do not reduce design-pattern guidance to product syntax. Keep selection triggers, trade-offs, and reasons; test or qualify copyable examples.
- Do not impose an arbitrary character budget that rewards deleting rationale.
- Do not weaken idempotency, compatibility, or test discipline by project tier without evidence.
- Do not add speculative CI/CD, frontend, privacy, migration, and container standards in the first safety pass. Add them when their decisions and reasons are established.
- Defer the full information-architecture and neutral-manifest refactor until the first adapter is safe and published.
- Defer changes to conditional loading globs until Kiro activation behavior is tested.

## Corrected reviewer claim

Fable recalled that the CDK CLI lacked `--region`. CDK CLI `2.1146.1` on the review machine documents both `--profile` and `--region`. The standards kept the explicit target rule, and `docs/sources.md` records the checked version.

## Result

The first release keeps the long-lived engineering judgment that product manuals cannot provide while moving volatile product facts into a visible source register. Safety additions explain why the boundary exists rather than replacing the rest of the pack with prohibitions.
