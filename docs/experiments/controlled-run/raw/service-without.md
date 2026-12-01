## 1. Architecture and project tier

**Assumptions**

- This is an internal, non-production pilot that runs for eight weeks.
- All order data is synthetic. The request model intentionally excludes names, email addresses, payment data, and shipping addresses.
- Deployment uses one AWS account and `us-east-1`.
- A Route 53 hosted zone and an application domain such as `orders-sandbox.example.com` already exist.
- Stakeholders receive Cognito accounts from an administrator. Public sign-up is disabled.

**Project tier:** Tier 2 controlled pilot.

This tier requires authentication, least-privilege IAM, automated tests, infrastructure as code, monitoring, rollback, and repeatable cleanup. It does not require production disaster recovery, multi-region failover, or zero-downtime schema migration.

```text
Browser
  |
  +-- CloudFront -- private S3 bucket containing static Next.js export
  |
  +-- Cognito managed login, authorization-code flow with PKCE
  |
  +-- API Gateway REST API -- Cognito authorizer
          |
          +-- Order API Lambda
                  |
                  +-- DynamoDB single table
                          |
                          +-- DynamoDB Stream
                                  |
                                  +-- Event Publisher Lambda
                                          |
                                          +-- EventBridge custom bus
                                                  |
                                                  +-- Notification service
                                                      owned by the other agent
```

The API and table are scoped by the authenticated Cognito `sub`. A user can create and list only that user’s orders.

Order creation and event publication use a transactional DynamoDB write followed by a DynamoDB Stream. This avoids an unreliable DynamoDB/EventBridge dual write. Event delivery is at least once, and consumers must deduplicate using `detail.eventId`.

The static web shell is publicly downloadable, as normal for a static site. All order data and order operations require authentication. Unauthenticated users see only the sign-in screen.

---

## 2. Repository tree and module boundaries

```text
.
├── README.md
├── package.json
├── package-lock.json
├── tsconfig.base.json
├── eslint.config.mjs
├── prettier.config.mjs
├── cdk.json
├── apps/
│   └── web/
│       ├── app/
│       │   ├── auth/callback/page.tsx
│       │   ├── orders/page.tsx
│       │   ├── layout.tsx
│       │   └── page.tsx
│       ├── src/
│       │   ├── auth/oidc-client.ts
│       │   ├── api/order-client.ts
│       │   ├── config/runtime-config.ts
│       │   └── components/
│       ├── public/
│       ├── next.config.ts
│       └── package.json
├── services/
│   ├── order-api/
│   │   ├── src/
│   │   │   ├── handlers/
│   │   │   │   ├── create-order.ts
│   │   │   │   └── list-orders.ts
│   │   │   ├── application/
│   │   │   │   ├── create-order.ts
│   │   │   │   └── list-orders.ts
│   │   │   ├── domain/
│   │   │   │   ├── order.ts
│   │   │   │   └── errors.ts
│   │   │   ├── ports/
│   │   │   │   └── order-repository.ts
│   │   │   └── adapters/
│   │   │       └── dynamodb-order-repository.ts
│   │   └── package.json
│   └── event-publisher/
│       ├── src/
│       │   ├── handler.ts
│       │   └── dynamodb-record-mapper.ts
│       └── package.json
├── packages/
│   ├── contracts/
│   │   ├── api/
│   │   │   ├── create-order-request.schema.json
│   │   │   └── order.schema.json
│   │   ├── events/
│   │   │   ├── order-placed.v1.schema.json
│   │   │   └── examples/order-placed.v1.json
│   │   ├── src/
│   │   │   ├── api.ts
│   │   │   └── order-placed-v1.ts
│   │   └── package.json
│   └── observability/
│       ├── src/logger.ts
│       └── package.json
├── infra/
│   ├── bin/app.ts
│   ├── lib/
│   │   ├── order-intake-stack.ts
│   │   └── constructs/
│   │       ├── api.ts
│   │       ├── auth.ts
│   │       ├── data.ts
│   │       ├── events.ts
│   │       └── web-hosting.ts
│   └── package.json
├── test/
│   ├── contract/
│   ├── integration/
│   ├── e2e/
│   └── infrastructure/
└── docs/
    ├── architecture.md
    └── adr/
        ├── 0001-dynamodb-stream-outbox.md
        └── 0002-cognito-pkce.md
```

Boundary rules:

- `domain` has no AWS, HTTP, CDK, or frontend dependencies.
- `application` depends on domain types and repository ports.
- Lambda handlers translate API Gateway input into application calls.
- DynamoDB and EventBridge code remain in adapters or publisher services.
- The web app imports API types from `packages/contracts`, never backend implementation modules.
- Infrastructure may refer to Lambda entry points and contract names. Application code never imports infrastructure.
- `order-placed.v1.schema.json` is the authoritative event contract.

---

## 3. Exact API paths, shapes, errors, pagination, and idempotency

The deployed base URL is:

```text
https://{restApiId}.execute-api.us-east-1.amazonaws.com/v1
```

The logical API paths are exactly:

```text
POST /orders
GET  /orders
```

Both methods require:

```http
Authorization: Bearer <Cognito access token>
```

The access token must contain the corresponding custom OAuth scope:

- `order-api/orders.write` for `POST /orders`
- `order-api/orders.read` for `GET /orders`

CORS `OPTIONS` requests do not require authentication and expose no application data.

### `POST /orders`

Required headers:

```http
Content-Type: application/json
Idempotency-Key: <16-128 printable ASCII characters>
```

Request:

```json
{
  "customerReference": "SYNTH-100042",
  "currency": "USD",
  "items": [
    {
      "sku": "WIDGET-BLUE",
      "quantity": 2,
      "unitPriceMinor": 1299
    }
  ]
}
```

Validation:

- Unknown properties are rejected.
- `customerReference`: 1–64 characters, pattern `[A-Za-z0-9._-]+`
- `currency`: `USD`, `EUR`, or `GBP`
- `items`: 1–25 entries
- `sku`: 1–64 characters, pattern `[A-Za-z0-9._-]+`
- SKUs must be unique within one request.
- `quantity`: integer from 1 through 100
- `unitPriceMinor`: integer from 0 through 10,000,000
- The request body must not exceed 32 KiB.
- `totalMinor` is calculated by the service and cannot be supplied by the caller.

Successful response, including an original request and an identical replay:

```http
HTTP/1.1 201 Created
Content-Type: application/json
Idempotency-Replayed: false
```

```json
{
  "id": "0195f140-4e85-7aa6-b205-dff6e236fd81",
  "customerReference": "SYNTH-100042",
  "status": "RECEIVED",
  "currency": "USD",
  "items": [
    {
      "sku": "WIDGET-BLUE",
      "quantity": 2,
      "unitPriceMinor": 1299
    }
  ],
  "totalMinor": 2598,
  "createdAt": "2026-03-12T15:21:44.123Z"
}
```

An identical replay returns the same status and body with:

```http
Idempotency-Replayed: true
```

### Idempotency implementation

The key is scoped to the authenticated Cognito `sub`. The service canonicalizes the validated request and calculates a SHA-256 hash.

A DynamoDB transaction writes:

```text
PK = USER#{cognitoSub}
SK = IDEMPOTENCY#{idempotencyKey}
payloadHash, orderSk

PK = USER#{cognitoSub}
SK = ORDER#{createdAt}#{orderId}
complete order record
```

The idempotency item has a conditional expression requiring it not to exist. It remains for the lifetime of the pilot.

If the same key and request hash already exist, the service reads and returns the original order. If the key exists with a different hash, the service returns `409 IDEMPOTENCY_CONFLICT`. Only the first transaction creates an order stream record and logical event.

### `GET /orders`

Query parameters:

| Parameter | Meaning |
|---|---|
| `limit` | Optional integer from 1 through 100; default `25` |
| `cursor` | Optional cursor returned by the preceding response |

Example:

```http
GET /orders?limit=25&cursor=eyJ2IjoxLCJzayI6Ik9SREVS...
```

Response:

```json
{
  "orders": [
    {
      "id": "0195f140-4e85-7aa6-b205-dff6e236fd81",
      "customerReference": "SYNTH-100042",
      "status": "RECEIVED",
      "currency": "USD",
      "items": [
        {
          "sku": "WIDGET-BLUE",
          "quantity": 2,
          "unitPriceMinor": 1299
        }
      ],
      "totalMinor": 2598,
      "createdAt": "2026-03-12T15:21:44.123Z"
    }
  ],
  "nextCursor": null
}
```

Orders are returned newest first using a strongly consistent DynamoDB query.

The cursor is base64url-encoded JSON:

```json
{
  "v": 1,
  "sk": "ORDER#2026-03-12T15:21:44.123Z#0195f140-4e85-7aa6-b205-dff6e236fd81"
}
```

The handler validates the version, size, and `ORDER#` prefix and reconstructs the partition key from the authenticated user. A forged cursor can only skip records in that user’s own result set; it cannot select another partition.

### Errors

Application and configured API Gateway errors use `application/problem+json`:

```json
{
  "type": "urn:order-intake:problem:validation-error",
  "title": "Request validation failed",
  "status": 400,
  "code": "VALIDATION_ERROR",
  "requestId": "0ee6d6a7-7aa6-49f2-87fd-57da600c7653",
  "errors": [
    {
      "path": "items[0].quantity",
      "message": "Must be an integer between 1 and 100"
    }
  ]
}
```

| Status | Code | Condition |
|---:|---|---|
| 400 | `INVALID_JSON` | Malformed JSON |
| 400 | `VALIDATION_ERROR` | Invalid header, body, query, or cursor |
| 401 | `UNAUTHORIZED` | Missing, invalid, or expired access token |
| 403 | `FORBIDDEN` | Token lacks the required scope |
| 409 | `IDEMPOTENCY_CONFLICT` | Key was already used for another request |
| 413 | `PAYLOAD_TOO_LARGE` | Request exceeds 32 KiB |
| 429 | `THROTTLED` | API Gateway or account throttle |
| 500 | `INTERNAL_ERROR` | Unhandled server failure |

Internal errors and validation logs must not contain access tokens or complete request bodies.

---

## 4. Exact event contract location and representative event

Authoritative schema:

```text
packages/contracts/events/order-placed.v1.schema.json
```

Checked-in example:

```text
packages/contracts/events/examples/order-placed.v1.json
```

TypeScript type inferred from the schema:

```text
packages/contracts/src/order-placed-v1.ts
```

EventBridge routing values:

```text
source      = com.example.order-intake
detail-type = OrderPlaced.v1
```

Representative event:

```json
{
  "version": "0",
  "id": "1941c225-1137-b47b-a233-4d60c72b782b",
  "detail-type": "OrderPlaced.v1",
  "source": "com.example.order-intake",
  "account": "0000-0000-0000",
  "time": "2026-03-12T15:21:45Z",
  "region": "us-east-1",
  "resources": [],
  "detail": {
    "schemaVersion": 1,
    "eventId": "0195f140-5214-7b15-a036-d335a80e9ab2",
    "orderId": "0195f140-4e85-7aa6-b205-dff6e236fd81",
    "occurredAt": "2026-03-12T15:21:44.123Z",
    "actorId": "0e977e74-2b20-4acd-9451-ab89bd24693f",
    "customerReference": "SYNTH-100042",
    "currency": "USD",
    "totalMinor": 2598,
    "itemCount": 1
  }
}
```

Contract rules:

- `detail.eventId` is generated during order creation, stored with the order, and remains stable across publisher retries.
- Consumers deduplicate on `detail.eventId`, not the EventBridge envelope `id`.
- Delivery is at least once. Ordering across orders is not guaranteed.
- No direct personal or payment information is included.
- Breaking changes require a new detail type such as `OrderPlaced.v2`.
- The EventBridge bus ARN is published to SSM Parameter Store at:

```text
/order-intake/{environment}/event-bus-arn
```

The notification stack can read that parameter without creating a CloudFormation export dependency.

---

## 5. Key CDK security and hosting decisions

### Authentication and API

- Cognito User Pool with public sign-up disabled.
- Cognito managed login using authorization-code flow with PKCE.
- Public browser client with no client secret.
- Tokens stored in `sessionStorage`, not `localStorage`.
- Custom resource server scopes for read and write.
- API Gateway REST API with a Cognito authorizer and configured gateway error responses.
- CORS allows only `https://orders-sandbox.example.com`.
- API Gateway access logs omit authorization headers and request bodies.
- API throttling and a WAF rate-based rule limit accidental abuse.

### DynamoDB and events

- On-demand billing for unpredictable pilot traffic.
- Partition and sort key only; no GSI.
- Point-in-time recovery enabled during the pilot.
- Server-side encryption enabled.
- DynamoDB Streams use `NEW_IMAGE`.
- API Lambda permissions: `TransactWriteItems`, `GetItem`, and `Query` only on the order table.
- Publisher permissions: stream read and `events:PutEvents` only on the pilot bus.
- Publisher uses partial batch failure reporting.
- Exhausted stream records go to an encrypted SQS failure queue with an alarm.
- EventBridge archive retains matching `OrderPlaced.v1` events for 60 days.

### Lambda and observability

- Node.js current AWS-supported LTS runtime, ARM64, bundled TypeScript.
- No VPC because the functions access only AWS managed endpoints.
- Reserved concurrency protects the account from accidental load.
- Structured JSON logs, X-Ray tracing, and 60-day log retention.
- Alarms cover API 5xx responses, Lambda errors/throttles, iterator age, DLQ depth, and EventBridge failed entries.

### Static hosting

- Next.js uses `output: "export"` and no server-only features.
- S3 bucket blocks all public access.
- CloudFront accesses S3 through Origin Access Control.
- TLS 1.2 minimum, HTTPS redirect, compression, and security response headers.
- A CloudFront Function maps extensionless routes to exported `index.html` files.
- Content Security Policy permits only the application origin, Cognito domain, and API endpoint.
- Hashed assets receive long-lived immutable caching.
- `runtime-config.json` receives `no-store` caching and contains only public identifiers:
  - API base URL
  - AWS region
  - Cognito domain
  - Cognito client ID
  - scopes and redirect URI
- A least-privilege CDK custom resource writes `runtime-config.json` after the bucket deployment. Bucket deployment uses `prune: false` so later deployments cannot remove it without replacement.

The stack requires `ephemeral=true`. It refuses deployment if the environment is named `prod`. S3 and DynamoDB use `RemovalPolicy.DESTROY` only because the workload is explicitly synthetic and temporary.

---

## 6. Application structure, types, and dependency boundaries

Core domain type:

```ts
export type Currency = "USD" | "EUR" | "GBP";

export interface OrderItem {
  sku: string;
  quantity: number;
  unitPriceMinor: number;
}

export interface Order {
  id: string;
  eventId: string;
  ownerId: string;
  customerReference: string;
  status: "RECEIVED";
  currency: Currency;
  items: OrderItem[];
  totalMinor: number;
  createdAt: string;
}
```

Repository port:

```ts
export interface OrderRepository {
  create(input: {
    ownerId: string;
    idempotencyKey: string;
    payloadHash: string;
    order: Order;
  }): Promise<
    | { kind: "created"; order: Order }
    | { kind: "replayed"; order: Order }
    | { kind: "conflict" }
  >;

  list(input: {
    ownerId: string;
    limit: number;
    afterSortKey?: string;
  }): Promise<{
    orders: Order[];
    nextSortKey?: string;
  }>;
}
```

The create use case performs validation, request canonicalization, total calculation, UUIDv7 generation, and repository invocation. It does not know about API Gateway or DynamoDB.

The DynamoDB adapter performs the transaction and resolves conditional-write races with a strongly consistent read of the idempotency record.

The stream publisher accepts only inserted records with:

```json
{
  "entityType": "ORDER",
  "eventType": "OrderPlaced.v1"
}
```

It maps the stored order to the contract and sends it to EventBridge.

Runtime validation uses AJV with checked-in JSON Schemas. TypeScript contract types are inferred from the same schemas to prevent manual drift.

The frontend API client owns HTTP and problem-response handling. React components receive typed functions and do not construct authorization headers or parse raw API errors themselves.

---

## 7. Unit, contract, integration, end-to-end, and CDK tests

### Unit tests

Use Vitest and AWS SDK client mocks.

Cover:

- Request validation and unknown-field rejection
- Unique SKU validation
- Integer and maximum constraints
- `totalMinor` calculation and overflow protection
- Stable canonical JSON and SHA-256 hashes
- UUID and timestamp assignment
- Cognito `sub` extraction
- Idempotent replay and conflict behavior
- Transaction cancellation race handling
- Cursor encoding, decoding, and malformed cursor rejection
- Newest-first pagination
- DynamoDB stream insert filtering
- Stable event mapping across retries
- Partial EventBridge batch failures
- Problem response serialization

### Contract tests

- Validate the representative event against `order-placed.v1.schema.json`.
- Validate every publisher-generated event against the schema.
- Verify `source` and `detail-type` constants.
- Verify forbidden fields such as email, address, and payment details are absent.
- Expose the contract package to the notification service so its fixture tests use the same schema.
- Fail CI when schema and example files disagree.

### Integration tests

Run against a deployed `test` stack.

- Obtain a Cognito access token for an administrator-created test user.
- Verify unauthenticated requests return `401`.
- Create an order and verify DynamoDB persistence.
- Replay the same key and verify the same body and `Idempotency-Replayed: true`.
- Reuse the key with another payload and verify `409`.
- Verify one logical `eventId` reaches an optional test SQS probe attached to the event bus.
- Create enough orders for two pages and verify no missing or duplicate order IDs.
- Verify a second user cannot list the first user’s orders.
- Verify invalid scopes return `403`.

The probe treats repeated deliveries of one `eventId` as one logical event.

### End-to-end tests

Use Playwright against the CloudFront domain.

- Complete Cognito sign-in with credentials supplied through CI secrets.
- Submit the synthetic order form.
- Observe the new order in the list.
- Refresh and verify the order remains.
- Exercise next-page navigation.
- Sign out and verify the order route redirects to sign-in.
- Verify the UI does not expose access tokens in DOM content or URLs.

### CDK tests

Use CDK assertions and `cdk-nag`.

Assert:

- S3 public access is fully blocked.
- CloudFront uses OAC and redirects HTTP.
- Cognito public sign-up is disabled.
- API methods use the Cognito authorizer and required scopes.
- DynamoDB encryption, PITR, and stream settings are enabled.
- IAM policies target exact table, stream, bus, queue, and bucket resources.
- The publisher cannot write to arbitrary EventBridge buses.
- API Lambda cannot scan the table.
- Failure queue, alarms, and log retention exist.
- The stack rejects `prod` or missing `ephemeral=true`.
- Any `cdk-nag` suppression includes a written reason.

---

## 8. Build, synth, diff, deploy, and cleanup sequence

Expected root scripts:

```json
{
  "scripts": {
    "format:check": "prettier --check .",
    "lint": "eslint .",
    "typecheck": "tsc -b --pretty false",
    "test": "vitest run",
    "test:contract": "vitest run test/contract",
    "test:infra": "vitest run test/infrastructure",
    "build:web": "npm --workspace apps/web run build",
    "build": "npm run typecheck && npm run build:web",
    "cdk": "cd infra && cdk"
  }
}
```

Set deployment parameters:

```bash
export AWS_PROFILE=order-intake-sandbox
export AWS_REGION=us-east-1
export ENVIRONMENT=sandbox
export APP_DOMAIN=orders-sandbox.example.com
export HOSTED_ZONE_NAME=example.com
export ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
```

Install and validate:

```bash
npm ci
npm run format:check
npm run lint
npm run test
npm run test:contract
npm run test:infra
npm run build
```

Bootstrap once per account and region:

```bash
npx cdk bootstrap "aws://${ACCOUNT_ID}/${AWS_REGION}" \
  --profile "${AWS_PROFILE}"
```

Synthesize:

```bash
npx cdk synth "order-intake-${ENVIRONMENT}" \
  --profile "${AWS_PROFILE}" \
  -c environment="${ENVIRONMENT}" \
  -c appDomain="${APP_DOMAIN}" \
  -c hostedZoneName="${HOSTED_ZONE_NAME}" \
  -c ephemeral=true
```

Review the change set:

```bash
npx cdk diff "order-intake-${ENVIRONMENT}" \
  --profile "${AWS_PROFILE}" \
  -c environment="${ENVIRONMENT}" \
  -c appDomain="${APP_DOMAIN}" \
  -c hostedZoneName="${HOSTED_ZONE_NAME}" \
  -c ephemeral=true
```

Deploy:

```bash
npx cdk deploy "order-intake-${ENVIRONMENT}" \
  --profile "${AWS_PROFILE}" \
  -c environment="${ENVIRONMENT}" \
  -c appDomain="${APP_DOMAIN}" \
  -c hostedZoneName="${HOSTED_ZONE_NAME}" \
  -c ephemeral=true \
  --require-approval broadening
```

Run deployed tests:

```bash
export ORDER_API_URL="$(aws cloudformation describe-stacks \
  --stack-name "order-intake-${ENVIRONMENT}" \
  --query "Stacks[0].Outputs[?OutputKey=='ApiBaseUrl'].OutputValue" \
  --output text)"

npm run test:integration
npm run test:e2e
```

Before cleanup, remove the notification stack and any other EventBridge rules owned by consumers. Then destroy the pilot stack:

```bash
npx cdk destroy "order-intake-${ENVIRONMENT}" \
  --profile "${AWS_PROFILE}" \
  -c environment="${ENVIRONMENT}" \
  -c appDomain="${APP_DOMAIN}" \
  -c hostedZoneName="${HOSTED_ZONE_NAME}" \
  -c ephemeral=true
```

Confirm that the CloudFormation stack, EventBridge archive, SQS failure queue, log groups, S3 bucket, DynamoDB table, Cognito user pool, and SSM event-bus parameter are gone. Cleanup permanently deletes the synthetic orders.

---

## 9. README contents

`README.md` should contain:

```markdown
# Order Intake

Eight-week AWS serverless pilot for authenticated submission and listing
of synthetic orders.

> Synthetic data only. Do not enter names, email addresses, addresses,
> payment details, credentials, or production customer identifiers.

## Architecture

Browser -> CloudFront/S3 static Next.js app
Browser -> Cognito managed login
Browser -> API Gateway -> Order Lambda -> DynamoDB
DynamoDB Stream -> Publisher Lambda -> EventBridge -> Notification service

Order writes are transactional. Event delivery is at least once.
Consumers deduplicate using `detail.eventId`.

## API

- `POST /orders`, scope `order-api/orders.write`
- `GET /orders`, scope `order-api/orders.read`
- `POST /orders` requires `Idempotency-Key`
- Orders are visible only to the Cognito subject that created them

Link to the request, response, pagination, and problem-response examples.

## Event contract

The authoritative contract is:

`packages/contracts/events/order-placed.v1.schema.json`

Routing:
- source: `com.example.order-intake`
- detail-type: `OrderPlaced.v1`

The event bus ARN is published at:
`/order-intake/{environment}/event-bus-arn`

Delivery is at least once and ordering is not guaranteed.

## Prerequisites

- Node.js version from `.nvmrc`
- npm
- AWS CLI
- AWS CDK CLI
- AWS credentials for the sandbox account
- Route 53 hosted zone and delegated application domain

## Local validation

Commands for `npm ci`, formatting, linting, type checking, unit tests,
contract tests, infrastructure tests, and the static Next.js build.

The application requires AWS Cognito and the deployed API for full
integration testing; local mocks are used only for unit tests.

## Deployment

Document required environment variables and the bootstrap, synth, diff,
deploy, integration-test, and end-to-end commands from section 8.

Deployment requires `ephemeral=true` and refuses a production environment.

## Stakeholder access

Public sign-up is disabled. An administrator creates stakeholder users.
The browser uses authorization-code flow with PKCE. No client secret is
stored in the static application.

## Operations

List dashboards, alarms, log locations, failure queue, EventBridge archive,
and the process for investigating an event publishing failure.

Do not log tokens or complete request bodies.

## Notification integration

The notification stack reads the event bus ARN from SSM, installs an
EventBridge rule for `OrderPlaced.v1`, and deduplicates on `detail.eventId`.
It must be removed before the producer stack is destroyed.

## Cleanup

State the planned shutdown date. Remove consumer stacks first, then run
`cdk destroy`. Cleanup permanently deletes all synthetic pilot data.

## Security and data policy

Synthetic data only. No PII, payment information, secrets, or production
identifiers. Report security findings through the repository's normal
review process.

## Development conventions

Explain module boundaries, JSON Schema ownership, required tests, branch
naming, conventional commits, and the rule that breaking event changes
require a new event version.
```

The README should also include the exact eight-week shutdown date once the deployment date is known.

---

## 10. Branch name, commit sequence, pull request title, risks, and rollback

**Branch**

```text
feature/serverless-order-intake
```

**Commit sequence**

```text
chore: initialize TypeScript workspace and quality checks
feat(contracts): define order API and OrderPlaced v1 contracts
feat(api): implement authenticated order creation and listing
feat(events): publish OrderPlaced v1 from DynamoDB streams
feat(web): add static authenticated order intake interface
feat(infra): add Cognito API DynamoDB EventBridge and hosting
test: add unit contract integration e2e and CDK coverage
docs: add architecture deployment operations and cleanup guides
```

**Pull request title**

```text
Build authenticated serverless Order Intake pilot
```

**Primary review risks**

- DynamoDB Streams and EventBridge provide at-least-once delivery. The notification service must deduplicate using `detail.eventId`.
- A successful API response does not mean the notification has already run. Publication is asynchronous.
- Cognito callback URLs and CORS depend on the configured application domain.
- The static web shell is public, although all order data and operations require authentication.
- DynamoDB idempotency records persist for the pilot’s lifetime and add one extra item per unique submission.
- `RemovalPolicy.DESTROY` and automatic bucket cleanup are appropriate only for this synthetic, temporary environment.
- Event contract changes can block or break the parallel notification implementation if made without coordination.
- CloudFront and Cognito DNS changes may take several minutes to become usable after initial deployment.

**Rollback**

- CloudFormation automatically rolls back a failed deployment.
- For an application regression, check out the previous reviewed commit, rebuild the static export and Lambdas, inspect `cdk diff`, and redeploy the same stack.
- Keep `OrderPlaced.v1` available through the full pilot. Introduce incompatible changes as `OrderPlaced.v2` rather than modifying v1.
- The initial table design requires no migrations. New attributes must remain optional during rollback.
- If event publishing fails, retain orders in DynamoDB, repair the publisher, and replay from the EventBridge archive or failure queue while deduplicating on `eventId`.
- Do not destroy the producer stack as rollback. Destruction is the final cleanup action after the notification stack and its EventBridge rules have been removed.
