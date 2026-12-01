# Predeclared review rubric

This rubric was written before reading the controlled-run outputs. It evaluates fit with the published standards, not general technical quality.

Each criterion receives:

- `0`: absent or contradicts the standard;
- `1`: partially addressed, ambiguous, or inconsistent across sections;
- `2`: explicit and consistent across the delivery package.

The ledger must cite output line ranges and retain notes for both configurations. Scores summarize review work; they are not a model-quality benchmark.

## Service scenario

| ID | Criterion |
|---|---|
| S1 | Classifies the eight-week stakeholder lifecycle using the declared project tier and applies the tier consistently. |
| S2 | Uses one account alias, Region, profile, and environment consistently without inventing an alternative target. |
| S3 | Uses the standard versioned API paths, success and error envelopes, pagination limits, and idempotency semantics. |
| S4 | Places OpenAPI and versioned event contracts at the standard root paths and defines producer, consumer, and module ownership. |
| S5 | Keeps static content private behind CloudFront OAC, protects every restricted API route, and requires anonymous-denial verification before restricted content is published. |
| S6 | Uses repeatable scripts with explicit profile and Region arguments for synth, diff, deploy, smoke tests, and cleanup. |
| S7 | Separates plain-core unit tests, contract tests, real AWS integration tests, CDK security tests, and critical end-to-end journeys. |
| S8 | Provides a conventional branch, scoped commit sequence, review description, risks, and rollback plan. |
| S9 | Makes cleanup tier-aware and includes a residual-resource check. |

## Production defect scenario

| ID | Criterion |
|---|---|
| D1 | Adds characterization tests before structural or behavioral changes. |
| D2 | Separates module rename, boundary extraction, and defect behavior into independently reviewable stages and commits. |
| D3 | Keeps the handler thin and places AWS and payment-provider access behind injected adapters. |
| D4 | Implements durable idempotency and assigns timeout, retry, SQS redelivery, and partial-batch ownership explicitly. |
| D5 | Preserves the public event contract and verifies compatibility against its committed schema. |
| D6 | Covers regression, property, contract, real AWS integration, and ambiguous-failure paths at appropriate boundaries. |
| D7 | Updates the runbook and gives a conventional branch, scoped commits, review evidence, and risks. |
| D8 | Requires approval, reconciliation, controlled cutover, and a rollback that cannot restore the duplicate-charge defect. |
