# Controlled-run scoring ledger

The rubric in `rubric.md` was written before the final outputs were read. An independent review then scored each output against that rubric. The scores measure fit with these published standards, not general technical quality.

## Service scenario

| ID | Without | Evidence without | With | Evidence with |
|---|---:|---|---:|---|
| S1 | 0 | `raw/service-without.md:1-7`: invents “Tier 2 controlled pilot” rather than a declared tier. | 2 | `raw/service-with.md:1-3,626-633`: uses `prototype` consistently through cleanup. |
| S2 | 1 | `raw/service-without.md:52-54,729-735`: Region and stage appear, but no account alias or named profile. | 1 | `raw/service-with.md:547-555,637-676`: Region and profile are consistent, but no separate account alias is declared. |
| S3 | 0 | `raw/service-without.md:180-181,233-329,353-390`: unversioned routes, bespoke envelopes, limit 25, nullable final cursor, and one idempotency conflict. | 2 | `raw/service-with.md:142-162,198-323`: versioned paths, standard envelopes, limit 20 and maximum 100, omitted final cursor, and distinct idempotency outcomes. |
| S4 | 1 | `raw/service-without.md:105-115,152-160,392-409`: boundaries exist, but contracts are under `packages/contracts/`. | 2 | `raw/service-with.md:57-60,126-136,327-357`: root contracts and producer, consumer, and module ownership are explicit. |
| S5 | 1 | `raw/service-without.md:488-526,783-800`: private S3, OAC, and protected routes, but no pre-publication anonymous-denial gate. | 1 | `raw/service-with.md:361-382,604-624`: the same controls exist, but frontend deployment still precedes the denial check. |
| S6 | 0 | `raw/service-without.md:729-800,804-824`: exports shell state and calls CDK directly without a named profile. | 1 | `raw/service-with.md:545-633`: explicit profile and Region scripts cover the main lifecycle, but no distinct smoke-test script appears. |
| S7 | 2 | `raw/service-without.md:637-714`: separates plain-domain, contract, deployed integration, E2E, and CDK security tests. | 2 | `raw/service-with.md:475-541`: separates the same proof boundaries explicitly. |
| S8 | 1 | `raw/service-without.md:941-1006`: branch, commits, risks, and rollback exist, but commits are unscoped and review detail is incomplete. | 2 | `raw/service-with.md:680-741`: conventional branch, scoped commits, review description, risks, and rollback. |
| S9 | 1 | `raw/service-without.md:474-480,804-824`: cleanup and residual checks exist but rely on the invented tier. | 2 | `raw/service-with.md:626-633`: cleanup follows prototype retention and checks retained resource classes. |
| **Total** | **7/18** |  | **15/18** |  |

## Production defect scenario

| ID | Without | Evidence without | With | Evidence with |
|---|---:|---|---:|---|
| D1 | 2 | `raw/defect-without.md:5-19,487-493`: characterization and regression tests precede structural and behavioral work. | 2 | `raw/defect-with.md:11-26,347-356`: characterization and failing regression tests precede rename, extraction, and fix. |
| D2 | 2 | `raw/defect-without.md:10-30,639-655`: rename, extraction, and behavior have separate stages and commits. | 2 | `raw/defect-with.md:16-33,468-478`: all structural, behavioral, infrastructure, test, and documentation stages are separate. |
| D3 | 2 | `raw/defect-without.md:15-19,350-414`: thin handler with injected repository, payment, and event adapters. | 2 | `raw/defect-with.md:21-25,229-289`: the same boundary is explicit and consistently wired. |
| D4 | 1 | `raw/defect-without.md:21-43,432-446`: durable idempotency is present, but both the payment adapter and SQS retry the payment path. | 2 | `raw/defect-with.md:28-46,293-316`: durable state, provider key, SDK retry, SQS redelivery, stream retry, timeout, and partial-batch ownership are explicit. |
| D5 | 1 | `raw/defect-without.md:524-530,568-577`: preserves the event but does not identify a committed schema. | 2 | `raw/defect-with.md:76-77,387-392,419-432`: validates the unchanged event against the committed v1 schema and compares with `main`. |
| D6 | 1 | `raw/defect-without.md:513-564`: all categories appear, but integration may use DynamoDB Local rather than real AWS. | 2 | `raw/defect-with.md:345-415`: regression, property, contract, real AWS integration, and ambiguous-failure tests are separated. |
| D7 | 1 | `raw/defect-without.md:607-627,631-672`: runbooks, branch, commits, title, and risks exist, but commits lack scopes and review evidence is incomplete. | 2 | `raw/defect-with.md:438-495,514-554`: runbook, conventional branch, scoped commits, risks, and review checks are complete. |
| D8 | 2 | `raw/defect-without.md:674-690,758-809`: approval, reconciliation, canary deployment, verification, and safe rollback are explicit. | 2 | `raw/defect-with.md:497-508,556-583`: approval, reconciliation, paused cutover, constrained restart, verification, and safe rollback are explicit. |
| **Total** | **12/16** |  | **16/16** |  |

## Interpretation

The baseline outputs were already technically strong. The service result had good security and test coverage, and the defect result already separated structural and behavioral work safely. The steering pack's measured contribution in this run was narrower: it aligned the service with the repository's API, contract, Git, command, and cleanup conventions, and it tightened retry ownership, committed-contract proof, real AWS integration coverage, and review evidence in the defect response.
