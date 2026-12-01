# Source register

Product behavior changes faster than engineering judgment. The standards keep durable decisions and their reasons in the instruction files; this register records the current product facts those decisions rely on. A row marked pending remains visible until it is checked against a primary source.

| Claim | Used in | Primary source | Checked in | Status |
|---|---|---|---|---|
| Kiro supports `always`, `auto`, `fileMatch`, and `manual` steering modes; the safety standard loads through workspace and global installation paths | Adapter manifest and README | https://kiro.dev/docs/steering.md and [`docs/evidence/kiro-safety-behavior/`](evidence/kiro-safety-behavior/) | 2026-12-01 | Documented modes; `always` safety inclusion observed once per installation path |
| CDK CLI 2.1146.1 supports `--profile` and `--region` as common options; a hard-coded stack `env` takes precedence over profile-derived environment values | `aws-credentials.md`, `tech-stack.md`, `deployment-conventions.md` | [`docs/evidence/cdk-2.1146.1-help.txt`](evidence/cdk-2.1146.1-help.txt) and https://docs.aws.amazon.com/cdk/v2/guide/configure-env.html | 2026-12-01 | Verified locally for CLI options and against AWS documentation for environment precedence; recheck on upgrade |
| Pydantic v2 settings use the separate `pydantic-settings` package and `BaseSettings` import | `code-quality-standards.md` | https://pydantic.dev/docs/validation/latest/concepts/pydantic_settings/ | 2026-12-01 | Verified |
| SQS partial batch responses require `ReportBatchItemFailures` on the event source mapping | `code-quality-standards.md` | https://docs.aws.amazon.com/lambda/latest/dg/services-sqs-errorhandling.html | 2026-12-01 | Verified |
| CloudFormation `AWS::SSM::Parameter` does not support `SecureString` | `security-wellarchitected.md` | https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-ssm-parameter.html | 2026-12-01 | Verified |
| Powertools Idempotency stores results, locks in-progress requests, validates selected payload fields, and raises distinct in-progress and validation errors | `api-design.md` | https://docs.aws.amazon.com/powertools/python/3.15.0/utilities/idempotency/ and https://docs.aws.amazon.com/powertools/python/latest/api_doc/idempotency/exceptions/ | 2026-12-01 | Verified for Powertools Python 3.15 documentation |
| Powertools Tracer captures method and handler responses by default and supports `capture_response=False` | `design-patterns.md` | https://docs.aws.amazon.com/powertools/python/3.13.0/core/tracer/ | 2026-12-01 | Verified |
| API Gateway REST authorizer context exposes Cognito claims through `request_context.authorizer.claims` | `design-patterns.md` | https://docs.aws.amazon.com/powertools/python/latest/api/utilities/data_classes/api_gateway_proxy_event.html | 2026-12-01 | Verified |
| Supported Lambda Python and Node.js runtimes and deprecation dates | `tech-stack.md` | https://docs.aws.amazon.com/lambda/latest/dg/lambda-runtimes.html and https://docs.aws.amazon.com/lambda/latest/dg/runtime-support-policy.html | 2026-12-01 | Verified; time-sensitive |
| CDK logical-ID stability, deterministic synthesis, stack boundaries, and `cdk.context.json` guidance | `deployment-conventions.md` | https://docs.aws.amazon.com/cdk/v2/guide/best-practices.html | 2026-12-01 | Verified |
| `next export` behavior and static-export requirements | `deployment-conventions.md` | Next.js documentation | Not checked | Pending |
| CloudFront `/*` counts as one invalidation path | `deployment-conventions.md` | CloudFront documentation | Not checked | Pending |
| Current OWASP Top 10 ordering | `security-wellarchitected.md` | OWASP | Not checked | Pending |
| S3 and DynamoDB gateway endpoint pricing | `security-wellarchitected.md` | AWS PrivateLink and VPC pricing documentation | Not checked | Pending |
| boto3 default connection and read timeouts | `code-quality-standards.md` | botocore configuration documentation | Not checked | Pending |
| `datetime.utcnow()` deprecation status | `python-style.md` | Python documentation | Not checked | Pending |
| TypeScript ESLint presets catch floating promises, explicit `any`, and unnecessary conditions | `typescript-style.md` | typescript-eslint documentation | Not checked | Pending |
| JSON Schema draft and generator support | `architecture-and-contracts.md` | JSON Schema and generator documentation | Not checked | Pending |

A pending row does not turn recollection into fact. Before changing code based on it, verify the claim or use wording that remains correct if the product behavior changed.
