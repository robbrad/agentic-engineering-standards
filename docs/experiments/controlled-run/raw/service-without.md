Assumptions: this is an internal, single-region pilot; order data must remain synthetic; stakeholder identities may be real; no payment, fulfillment, or public API is required. The service will run for 56 days and will not delete itself automatically.

## 1. Architecture and project tier

**Tier:** Tier 2 controlled pilot.

This tier fits a stakeholder-facing AWS deployment with authentication and an external event consumer, but synthetic data, no production SLO, and a fixed eight-week lifetime.

```text
Browser
  │
  ├── CloudFront ── private S3 bucket
  │                    └── statically exported Next.js application
  │
  ├── Cognito managed login
  │       └── authorization-code flow with PKCE and required MFA
  │
  └── API Gateway HTTP API
          └── JWT authorizer and OAuth scopes
                ├── POST /orders ── Lambda
                └── GET  /orders ── Lambda
                                   │
                                   └── DynamoDB
                                         ├── orders
                                         ├── idempotency records
                                         └── transactional outbox
                                                   │
                                              DynamoDB Stream
                                                   │
                                         Outbox publisher Lambda
                                                   │
                                              EventBridge bus
                                                   │
                                      Notification service rule/target
```

The POST transaction atomically writes the order, idempotency record, and outbox event. The stream publisher provides at-least-once event delivery. Consumers deduplicate on `detail.eventId`.

One CDK stack, `OrderIntake-<stage>`, owns the pilot resources. Constructs and application packages remain separate despite the single deployment unit. This avoids cross-stack cycles between CloudFront, Cognito callback URLs, API CORS, and runtime web configuration.

Primary choices:

- TypeScript throughout.
- Node.js 22 and `pnpm` workspaces.
- Next.js static export with no server components requiring a runtime, server actions, middleware, or API routes.
- Amazon Cognito managed login, authorization code with PKCE, no client secret.
- API Gateway HTTP API with JWT authorization.
- Lambda functions for API handlers and outbox publication.
- DynamoDB on-demand capacity.
- A custom EventBridge bus.
- AWS CDK v2.
- `us-east-1` as the default region, configurable at deployment.

The web shell is publicly retrievable from CloudFront, but it immediately redirects unauthenticated users to Cognito. API data and operations require a valid access token. Unauthenticated CORS preflight requests contain no business data.

---

## 2. Repository tree and module boundaries

```text
.
├── .github/
│   ├── CODEOWNERS
│   └── workflows/
│       ├── ci.yml
│       ├── integration.yml
│       └── deploy.yml
├── apps/
│   └── web/
│       ├── next.config.ts
│       ├── package.json
│       ├── public/
│       └── src/
│           ├── app/
│           │   ├── auth/callback/page.tsx
│           │   ├── layout.tsx
│           │   └── page.tsx
│           ├── components/
│           │   ├── CreateOrderForm.tsx
│           │   └── OrderList.tsx
│           └── lib/
│               ├── api-client.ts
│               ├── auth.ts
│               └── runtime-config.ts
├── services/
│   ├── orders-api/
│   │   ├── package.json
│   │   └── src/
│   │       ├── handlers/
│   │       │   ├── get-orders.ts
│   │       │   └── post-orders.ts
│   │       ├── application/
│   │       │   ├── create-order.ts
│   │       │   └── list-orders.ts
│   │       ├── ports/
│   │       │   └── order-repository.ts
│   │       └── adapters/
│   │           ├── dynamodb-order-repository.ts
│   │           └── api-gateway.ts
│   └── outbox-publisher/
│       ├── package.json
│       └── src/
│           ├── handler.ts
│           └── eventbridge-publisher.ts
├── packages/
│   ├── contracts/
│   │   ├── package.json
│   │   ├── http/
│   │   │   └── openapi.yaml
│   │   ├── events/
│   │   │   ├── order-placed.v1.schema.json
│   │   │   └── examples/order-placed.v1.json
│   │   └── src/
│   │       ├── http.ts
│   │       └── order-placed-v1.ts
│   └── domain/
│       ├── package.json
│       └── src/
│           ├── order.ts
│           ├── money.ts
│           └── identifiers.ts
├── infra/
│   ├── bin/app.ts
│   ├── lib/
│   │   ├── order-intake-stack.ts
│   │   └── constructs/
│   │       ├── api.ts
│   │       ├── authentication.ts
│   │       ├── eventing.ts
│   │       ├── persistence.ts
│   │       ├── monitoring.ts
│   │       └── web-hosting.ts
│   └── test/order-intake-stack.test.ts
├── tests/
│   ├── contract/
│   ├── integration/
│   └── e2e/
├── docs/
│   ├── adr/
│   │   ├── 001-controlled-pilot.md
│   │   ├── 002-transactional-outbox.md
│   │   └── 003-static-web-authentication.md
│   └── operations.md
├── cdk.json
├── package.json
├── pnpm-lock.yaml
├── pnpm-workspace.yaml
├── tsconfig.base.json
└── README.md
```

Dependency rules:

- `domain` has no AWS, HTTP, React, or CDK dependencies.
- `contracts` owns wire formats and does not import application code.
- `orders-api` depends on `domain` and `contracts`.
- `outbox-publisher` depends only on `contracts` and AWS SDK clients.
- `web` depends on HTTP types from `contracts`, never service internals.
- `infra` may depend on service entry points for Lambda bundling, but services never import CDK.
- The notification service depends only on the event schema/package and EventBridge bus ARN.

---

## 3. Exact API contract

The HTTP API uses the `$default` stage, so paths have no stage prefix.

### Authentication

Every business route requires:

```http
Authorization: Bearer <Cognito access token>
```

Scopes:

| Method | Path | Required scope |
|---|---|---|
| `POST` | `/orders` | `orders/write` |
| `GET` | `/orders` | `orders/read` |

Cognito self-registration is disabled. Users are created by an administrator. MFA is required.

### `POST /orders`

Headers:

```http
Content-Type: application/json
Idempotency-Key: 550e8400-e29b-41d4-a716-446655440000
```

`Idempotency-Key` is required and must match:

```regex
^[A-Za-z0-9][A-Za-z0-9._:-]{7,127}$
```

Request:

```json
{
  "customerReference": "SYN-CUSTOMER-1042",
  "currency": "USD",
  "lineItems": [
    {
      "sku": "SYN-RED-WIDGET",
      "quantity": 2,
      "unitPriceCents": 1299
    }
  ]
}
```

Validation:

- Unknown properties are rejected.
- Maximum body size: 64 KiB.
- `customerReference`: `^SYN-[A-Z0-9._-]{1,60}$`.
- `currency`: currently only `USD`.
- `lineItems`: 1–50 entries.
- `sku`: `^SYN-[A-Z0-9._-]{1,60}$`.
- `quantity`: integer, 1–1,000.
- `unitPriceCents`: integer, 0–10,000,000.
- Calculated order total must not exceed 100,000,000 cents.
- There are no free-text, address, card, or customer email fields.

Response, first successful request:

```http
HTTP/1.1 201 Created
Idempotency-Replayed: false
X-Request-Id: 7b7a...
Content-Type: application/json
```

```json
{
  "order": {
    "id": "ord_01JNV64YBY7E44P0H2ZTB5PYJD",
    "customerReference": "SYN-CUSTOMER-1042",
    "currency": "USD",
    "lineItems": [
      {
        "sku": "SYN-RED-WIDGET",
        "quantity": 2,
        "unitPriceCents": 1299,
        "lineTotalCents": 2598
      }
    ],
    "totalAmountCents": 2598,
    "status": "RECEIVED",
    "submittedAt": "2026-03-02T15:04:05.123Z"
  }
}
```

A retry with the same key and semantically identical normalized request returns:

```http
HTTP/1.1 200 OK
Idempotency-Replayed: true
```

It returns the original order and does not create another outbox event.

A retry with the same key and a different normalized request returns `409 IDEMPOTENCY_CONFLICT`.

Implementation:

```text
TransactWriteItems:
  Put order       if PK/SK does not exist
  Put idempotency if PK/SK does not exist
  Put outbox      if PK/SK does not exist
```

The request hash is SHA-256 over RFC 8785 canonical JSON after schema validation and string trimming. Idempotency records have a 24-hour TTL. DynamoDB TTL deletion is asynchronous, so keys can remain reserved for longer than 24 hours.

### `GET /orders`

Request:

```http
GET /orders?limit=25&cursor=<opaque-cursor>
Authorization: Bearer <token>
```

Query parameters:

- `limit`: optional integer, 1–100, default 25.
- `cursor`: optional cursor returned by the previous response.
- Unknown query parameters are rejected.

Response:

```json
{
  "orders": [
    {
      "id": "ord_01JNV64YBY7E44P0H2ZTB5PYJD",
      "customerReference": "SYN-CUSTOMER-1042",
      "currency": "USD",
      "lineItems": [
        {
          "sku": "SYN-RED-WIDGET",
          "quantity": 2,
          "unitPriceCents": 1299,
          "lineTotalCents": 2598
        }
      ],
      "totalAmountCents": 2598,
      "status": "RECEIVED",
      "submittedAt": "2026-03-02T15:04:05.123Z"
    }
  ],
  "nextCursor": "eyJ2IjoxLCJhZnRlciI6Ik9SREVSI29yZF8wMUpOVjY0WSJ9"
}
```

`nextCursor` is `null` on the last page. Orders are sorted newest first.

The cursor is base64url-encoded JSON:

```json
{
  "v": 1,
  "after": "ORDER#ord_01JNV64YBY7E44P0H2ZTB5PYJD"
}
```

The server validates the version, key shape, and authenticated user's partition before using it as DynamoDB’s exclusive start key. A caller can only query `PK = USER#<token-sub>`, so a modified cursor cannot access another user's orders.

### Storage keys

```text
Order:
  PK = USER#<Cognito sub>
  SK = ORDER#<order ID>

Idempotency:
  PK = USER#<Cognito sub>
  SK = IDEMP#<idempotency key>

Outbox:
  PK = OUTBOX#<event ID>
  SK = EVENT
```

Order IDs and event IDs use prefixed ULIDs.

### Errors

Application-generated errors use:

```json
{
  "error": {
    "code": "VALIDATION_ERROR",
    "message": "The request body is invalid.",
    "requestId": "7b7a...",
    "details": [
      {
        "path": "lineItems[0].quantity",
        "message": "Must be an integer between 1 and 1000."
      }
    ]
  }
}
```

| Status | Code or body | Condition |
|---|---|---|
| `400` | `INVALID_JSON` | Malformed JSON |
| `400` | `MISSING_IDEMPOTENCY_KEY` | Header absent or malformed |
| `400` | `INVALID_CURSOR` | Cursor cannot be decoded or validated |
| `401` | `{"message":"Unauthorized"}` | Missing, expired, or invalid JWT |
| `403` | `{"message":"Forbidden"}` | Required OAuth scope absent |
| `409` | `IDEMPOTENCY_CONFLICT` | Key reused for another request |
| `413` | `PAYLOAD_TOO_LARGE` | Body exceeds 64 KiB |
| `415` | `UNSUPPORTED_MEDIA_TYPE` | Not JSON |
| `422` | `VALIDATION_ERROR` | Parsed body violates the schema |
| `429` | `{"message":"Too Many Requests"}` | API Gateway throttling |
| `500` | `INTERNAL_ERROR` | Unclassified server error |
| `503` | `SERVICE_UNAVAILABLE` | Transient DynamoDB failure |

Internal exceptions, request bodies, tokens, and customer references are not written to logs.

---

## 4. Event contract

Canonical contract:

```text
packages/contracts/events/order-placed.v1.schema.json
```

Representative fixture:

```text
packages/contracts/events/examples/order-placed.v1.json
```

TypeScript export:

```text
@order-intake/contracts/events/order-placed-v1
```

Representative EventBridge event:

```json
{
  "version": "0",
  "id": "cd2b726f-6a1f-4c85-a488-8d576da8d81f",
  "detail-type": "OrderPlaced",
  "source": "com.orderintake.orders",
  "account": "0000-0000-0000",
  "time": "2026-03-02T15:04:05Z",
  "region": "us-east-1",
  "resources": [],
  "detail": {
    "schemaVersion": 1,
    "eventId": "evt_01JNV64YC0D0ZK0AZPA6YB5JEF",
    "occurredAt": "2026-03-02T15:04:05.123Z",
    "order": {
      "id": "ord_01JNV64YBY7E44P0H2ZTB5PYJD",
      "customerReference": "SYN-CUSTOMER-1042",
      "currency": "USD",
      "lineItems": [
        {
          "sku": "SYN-RED-WIDGET",
          "quantity": 2,
          "unitPriceCents": 1299,
          "lineTotalCents": 2598
        }
      ],
      "totalAmountCents": 2598,
      "status": "RECEIVED",
      "submittedAt": "2026-03-02T15:04:05.123Z"
    },
    "actor": {
      "subject": "248289f4-8a9d-4c5c-a173-82f3b3ea2b72"
    }
  }
}
```

The schema has `additionalProperties: false` for `detail` and all nested business objects. The top-level EventBridge envelope permits AWS-added fields.

Delivery guarantees:

- Events are delivered at least once.
- Ordering is not guaranteed.
- `detail.eventId` is stable across publisher retries.
- Consumers must deduplicate using `detail.eventId`, not the top-level EventBridge `id`.
- A successful POST means the event is durably in the outbox, not necessarily already delivered.
- The EventBridge archive retains seven days for replay.
- Breaking contract changes require a new detail type or `schemaVersion: 2`. Version 1 is immutable except for documented optional fields.

The notification service imports the bus ARN from:

```text
SSM parameter: /order-intake/<stage>/events/bus-arn
CloudFormation output: EventBusArn
```

Its rule should match:

```json
{
  "source": ["com.orderintake.orders"],
  "detail-type": ["OrderPlaced"],
  "detail": {
    "schemaVersion": [1]
  }
}
```

The producer intentionally excludes email addresses. Recipient lookup and delivery policy belong to the notification service.

---

## 5. Key CDK security and hosting decisions

### Authentication and API

- Cognito self-sign-up disabled.
- Required software-token MFA.
- Authorization-code flow with PKCE.
- Public browser client with no client secret.
- OAuth scopes `orders/read` and `orders/write`.
- Access tokens stored in `sessionStorage`, not `localStorage`.
- GET and POST routes use the API Gateway JWT authorizer and route-specific scopes.
- CORS allows only the generated CloudFront origin. Localhost is available only with an explicit `allowLocalhost=true` development context.
- HTTP API default throttle: 20 requests/second, burst 40.
- API Gateway access logs contain request ID, route, status, latency, and integration status only.

### DynamoDB and Lambda

- On-demand DynamoDB capacity.
- Point-in-time recovery enabled.
- AWS-managed encryption at rest.
- DynamoDB Streams configured with `NEW_IMAGE`.
- API Lambda can read and write only the table.
- API Lambda cannot call EventBridge.
- Publisher Lambda can read the table stream and call `PutEvents` only on the pilot bus.
- Publisher uses partial batch failure reporting.
- Publisher retries for up to 23 hours, then sends failed records to an encrypted SQS DLQ.
- Alarms cover API 5xx responses, Lambda errors/throttles, DynamoDB throttling, and visible DLQ messages.
- Lambda logs use structured JSON, omit bodies and tokens, and expire after 30 days.
- No secrets are stored in Lambda environment variables.

### Web hosting

- Next.js uses `output: "export"` and `trailingSlash: true`.
- The S3 bucket blocks all public access.
- CloudFront accesses S3 through Origin Access Control.
- HTTPS is mandatory.
- CloudFront uses the managed security headers policy plus a CSP permitting only the API and Cognito endpoints required by the application.
- HSTS, `frame-ancestors 'none'`, `X-Content-Type-Options`, and a strict referrer policy are enabled.
- Hashed Next.js assets are cached for one year.
- HTML and `/config.json` use short or no-cache policies.
- `/config.json` is generated by CDK and contains only the API URL, Cognito issuer/client ID, scopes, and callback URL.
- CloudFront Price Class 100 limits cost.
- No custom domain is required for the pilot.
- WAF is omitted because the API is authenticated and throttled, and the web tier contains only static assets. This is documented as a pilot-specific decision.

### Lifecycle

- All resources are tagged with `Project=OrderIntake`, `DataClassification=Synthetic`, `Stage`, and `ExpiresOn`.
- Stakeholder stacks enable CloudFormation termination protection.
- Resources use removal policy `DESTROY` because the data is synthetic and cleanup is required after eight weeks.
- Cleanup remains manual to prevent an unattended scheduler from deleting an active pilot.
- CI stacks disable termination protection and use short log/archive retention.

---

## 6. Application structure, types, and dependency boundaries

Core types:

```ts
export type Currency = "USD";
export type OrderStatus = "RECEIVED";

export interface CreateOrderRequest {
  customerReference: string;
  currency: Currency;
  lineItems: Array<{
    sku: string;
    quantity: number;
    unitPriceCents: number;
  }>;
}

export interface OrderLine {
  sku: string;
  quantity: number;
  unitPriceCents: number;
  lineTotalCents: number;
}

export interface Order {
  id: string;
  customerReference: string;
  currency: Currency;
  lineItems: OrderLine[];
  totalAmountCents: number;
  status: OrderStatus;
  submittedAt: string;
}
```

Application port:

```ts
export interface OrderRepository {
  create(input: {
    principalId: string;
    idempotencyKey: string;
    requestHash: string;
    order: Order;
    event: OrderPlacedV1;
  }): Promise<
    | { kind: "created"; order: Order }
    | { kind: "replayed"; order: Order }
    | { kind: "conflict" }
  >;

  list(input: {
    principalId: string;
    limit: number;
    cursor?: string;
  }): Promise<{
    orders: Order[];
    nextCursor: string | null;
  }>;
}
```

The POST handler performs only transport work:

1. Extract the JWT `sub`.
2. Check content type and body size.
3. Parse and validate the DTO.
4. Normalize strings.
5. Calculate line and order totals with integer arithmetic.
6. Calculate the canonical request hash.
7. Call `createOrder`.
8. Map the application result to HTTP.

The repository owns DynamoDB key shapes and transactions. The application layer does not expose DynamoDB attribute maps.

The outbox record stores the already validated event detail. The publisher:

1. Filters stream records to inserted `OUTBOX` entities.
2. Deserializes and validates each event against the version 1 schema.
3. Sends batches of at most ten entries to EventBridge.
4. Reports individual failures for Lambda retry.
5. Never synthesizes a new logical `eventId` during retry.

The web application:

- Loads runtime configuration from `/config.json`.
- Uses `oidc-client-ts` for Cognito PKCE.
- Redirects unauthenticated users to managed login.
- Sends the access token only to the configured API origin.
- Generates a UUID idempotency key when the form is submitted and retains it until the request receives a conclusive response.
- Displays create, replay, validation, and transient retry states.
- Loads all pages through `GET /orders` pagination.

---

## 7. Test plan

### Unit tests

Vitest tests cover:

- Integer total calculation and maximum totals.
- Request normalization and validation boundaries.
- Canonical request hashing.
- Synthetic reference and SKU restrictions.
- Pagination cursor encode/decode and principal validation.
- Repository mapping.
- Idempotency outcomes, including concurrent conditional failures.
- HTTP status and error mapping.
- Outbox batch handling and partial failures.
- Web API client token and idempotency behavior.

AWS SDK clients are injected and mocked at adapter boundaries. Domain tests contain no AWS mocks.

### Contract tests

- Validate the representative event against `order-placed.v1.schema.json` with Ajv.
- Validate publisher output against the same schema.
- Assert the generated TypeScript event type matches the schema.
- Lint `openapi.yaml`.
- Exercise request and response fixtures against OpenAPI.
- Detect unreviewed changes to generated contract files.
- Treat removal or narrowing of version 1 event fields as a breaking test failure.

### Integration tests

Run against an ephemeral `ci-<run-id>` stack:

- Missing token returns 401.
- Token without the required scope returns 403.
- A valid POST returns 201 and calculated totals.
- Replaying the same request returns 200 and the same order.
- Reusing the key with another request returns 409.
- GET returns only the authenticated user's orders.
- Pagination has no overlap or omission.
- Invalid and cross-user cursors cannot expose another partition.
- The transaction writes order, idempotency, and outbox records atomically.
- A test-only EventBridge rule and SQS queue receive one logical `OrderPlaced`.
- An idempotent POST replay does not emit a second logical event.

The event-capture queue exists only when `testHarness=true`.

### End-to-end tests

Playwright covers:

1. Cognito managed login and MFA.
2. Redirect back to `/auth/callback/`.
3. Create a synthetic order.
4. Verify the created order appears first.
5. Reload and verify the session and order list.
6. Sign out and verify API-backed content is inaccessible.
7. Verify keyboard navigation and basic accessibility with Axe.

Test user credentials and TOTP seed live in CI secrets. No users or credentials are committed.

### CDK tests

CDK assertions and `cdk-nag` verify:

- S3 public access is blocked.
- CloudFront uses OAC and HTTPS.
- Cognito has no self-registration, requires MFA, and has no client secret.
- GET and POST have JWT authorizers and correct scopes.
- Production CORS contains only the CloudFront origin.
- DynamoDB has PITR, encryption, TTL, and a stream.
- API Lambda lacks `events:PutEvents`.
- Publisher EventBridge permissions reference only the custom bus.
- Publisher has a DLQ and bounded stream retry settings.
- Logs have explicit retention.
- SSM publishes the event bus ARN.
- Required resource tags exist.
- No high-severity `cdk-nag` finding is left without a documented suppression.

---

## 8. Build, synth, diff, deploy, and cleanup

Prerequisites:

- Node.js 22
- Corepack
- AWS CLI v2
- AWS credentials for the target account
- An already approved CDK bootstrap operation
- Test credentials only when running integration or E2E tests

Set deployment values:

```sh
export AWS_REGION="us-east-1"
export AWS_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
export STAGE="pilot"
export EXPIRES_ON="$(node -e 'const d=new Date(); d.setUTCDate(d.getUTCDate()+56); console.log(d.toISOString().slice(0,10))')"
```

Install and verify:

```sh
corepack enable
pnpm install --frozen-lockfile
pnpm generate
git diff --exit-code
pnpm format:check
pnpm lint
pnpm typecheck
pnpm test:unit
pnpm test:contract
pnpm test:cdk
pnpm build
```

`pnpm build` builds packages, Lambda bundles, CDK code, and `apps/web/out`. CDK synthesis fails if the static export is absent.

Bootstrap once per account and region:

```sh
pnpm exec cdk bootstrap "aws://${AWS_ACCOUNT_ID}/${AWS_REGION}"
```

Synthesize:

```sh
pnpm exec cdk synth \
  -c "stage=${STAGE}" \
  -c "expiresOn=${EXPIRES_ON}"
```

Review both full and IAM/security diffs:

```sh
pnpm exec cdk diff "OrderIntake-${STAGE}" \
  -c "stage=${STAGE}" \
  -c "expiresOn=${EXPIRES_ON}"

pnpm exec cdk diff "OrderIntake-${STAGE}" \
  --security-only \
  -c "stage=${STAGE}" \
  -c "expiresOn=${EXPIRES_ON}"
```

Deploy after review:

```sh
pnpm exec cdk deploy "OrderIntake-${STAGE}" \
  --require-approval broadening \
  --outputs-file "cdk-outputs.${STAGE}.json" \
  -c "stage=${STAGE}" \
  -c "expiresOn=${EXPIRES_ON}"
```

Create stakeholder users with `admin-create-user`, then require them to configure software-token MFA through managed login. Do not place temporary passwords on command lines or in shell history.

Post-deployment checks:

```sh
pnpm test:integration -- --outputs "cdk-outputs.${STAGE}.json"
pnpm test:e2e -- --outputs "cdk-outputs.${STAGE}.json"
```

CI deployment uses GitHub Actions OIDC and an environment approval. It does not use long-lived AWS access keys.

### Cleanup after eight weeks

Cleanup is an explicit approval gate because it deletes the table, users, archive, and logs.

Optionally create an on-demand DynamoDB backup first. Then disable termination protection and destroy:

```sh
aws cloudformation update-termination-protection \
  --no-enable-termination-protection \
  --stack-name "OrderIntake-${STAGE}" \
  --region "${AWS_REGION}"

pnpm exec cdk destroy "OrderIntake-${STAGE}" \
  --force \
  -c "stage=${STAGE}" \
  -c "expiresOn=${EXPIRES_ON}"

rm -f "cdk-outputs.${STAGE}.json"
```

After deletion, verify that the stack, S3 bucket, log groups, Cognito user pool, EventBridge archive, SQS DLQ, and SSM parameter no longer exist.

---

## 9. README contents

`README.md` should contain these sections:

### Purpose

- Internal eight-week Order Intake pilot.
- Synthetic order data only.
- No payment, shipping, production customer, or free-text data.
- Supported operations are POST and GET orders.

### Architecture

- The architecture diagram from section 1.
- The transactional outbox rationale.
- At-least-once event delivery and consumer deduplication requirements.

### Prerequisites

- Node.js 22, pnpm through Corepack, AWS CLI v2.
- Required AWS permissions and CDK bootstrap.
- Supported AWS region and deployment stage naming.

### Local development

```sh
pnpm install
pnpm dev:web
```

The local web uses an explicitly configured development API and Cognito client. It does not bypass API authentication.

### Repository layout

- A shortened version of the tree from section 2.
- Dependency direction and ownership rules.

### Authentication

- How an administrator creates a user.
- Cognito managed login and MFA enrollment.
- OAuth scopes and token lifetime.
- Why browser tokens use `sessionStorage`.
- How to revoke a pilot user.

### API

- Exact POST and GET contracts.
- Validation limits.
- Error table.
- Pagination cursor handling.
- Idempotency behavior and 24-hour minimum retention.
- Link to `packages/contracts/http/openapi.yaml`.

### Events

- Source, detail type, and schema version.
- Link to the schema and example.
- Bus ARN SSM location.
- At-least-once and unordered semantics.
- `detail.eventId` deduplication requirement.
- Notification consumer EventBridge pattern.

### Configuration

- `stage`, `expiresOn`, `allowLocalhost`, and optional alarm settings.
- Runtime `/config.json` contents.
- Statement that no secrets belong in runtime configuration.

### Testing

- Unit, contract, CDK, integration, and E2E commands.
- CI test user secret requirements.
- How ephemeral integration stacks are named and removed.

### Deployment

- Build, synth, diff, and deploy commands from section 8.
- Manual environment approval.
- GitHub OIDC setup.
- CloudFormation outputs.

### Operations

- CloudWatch dashboard and alarms.
- DLQ inspection and controlled redrive.
- EventBridge archive replay.
- User revocation.
- Incident response and log locations.
- Synthetic-data boundary.

### Cleanup

- Pilot expiry date.
- Termination protection removal.
- Optional backup.
- CDK destroy and post-delete verification.

### Known limitations

- No custom domain.
- No production SLO.
- No order update or individual-order endpoint.
- No guaranteed event ordering.
- Static-browser authentication cannot use server-set HTTP-only cookies.
- The service is not approved for production customer data.

### Decision records

Links to the tier, outbox, and static authentication ADRs.

---

## 10. Branch, commits, pull request, risks, and rollback

### Branch

```text
feat/serverless-order-intake
```

### Commit sequence

```text
chore: initialize TypeScript pnpm workspace and CI checks
feat: define order HTTP and OrderPlaced v1 contracts
feat: add order domain and DynamoDB repository
feat: implement authenticated order API and idempotency
feat: publish OrderPlaced events through transactional outbox
feat: add static Next.js order intake interface
feat: add CDK authentication hosting persistence and monitoring
test: add unit contract integration e2e and CDK coverage
docs: add deployment operations cleanup and architecture decisions
```

Each commit should build and keep generated contracts synchronized. The branch should not contain `cdk.out`, Next.js output, deployment output files, credentials, or test-user secrets.

### Pull request title

```text
feat: add authenticated serverless Order Intake pilot
```

### Review focus

- HTTP and event contract compatibility.
- User partition isolation.
- DynamoDB transaction and idempotency race handling.
- Outbox retry and DLQ behavior.
- Cognito callback/logout URLs and OAuth scopes.
- IAM resource boundaries.
- Synthetic-data validation.
- Destructive cleanup settings and expiry date.

### Risks

| Risk | Mitigation |
|---|---|
| Duplicate events | Stable `detail.eventId`; consumer deduplication |
| Delayed event publication | Durable outbox, bounded retries, DLQ alarm |
| Out-of-order notifications | Contract explicitly disclaims ordering |
| Browser token theft through XSS | Session storage, strict CSP, no third-party scripts, short token lifetime |
| Accidental real data entry | Restricted schema, synthetic prefixes, no free text or customer identity fields |
| Accidental stack deletion | CloudFormation termination protection |
| Resources left after eight weeks | `ExpiresOn` tags, documented owner, cleanup calendar, destroy verification |
| Notification consumer is not ready | Seven-day EventBridge archive and independent bus contract |
| CloudFront URL changes after recreation | Cognito client and runtime config are managed in the same stack |
| Pilot controls reused for production | README and ADR explicitly prohibit production data and document missing production controls |

### Rollback

- CloudFormation automatically rolls back a failed deployment.
- For an application regression, redeploy the last known-good Git commit with the same stage and context.
- Do not replace or delete the DynamoDB table during normal rollback.
- Event contract version 1 is immutable. If a breaking event change escapes, restore the previous publisher, deploy a version 2 contract, then replay affected archived events where safe.
- If the publisher fails repeatedly, disable its event source mapping, inspect the DLQ, deploy the fix, re-enable the mapping, and redrive messages.
- If authentication is misconfigured, restore the previous Cognito client and API authorizer configuration through CDK rather than creating a second user pool.
- A data recovery operation uses DynamoDB point-in-time recovery into a new table followed by an explicit configuration deployment. It does not overwrite the existing table.
- Full stack destruction is cleanup, not rollback.
