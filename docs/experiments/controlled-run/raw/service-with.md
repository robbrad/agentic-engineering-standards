## 1. Architecture and project tier

**Tier: prototype.** Stakeholders will use the service for eight weeks with synthetic data. Stateful resources use `RemovalPolicy.DESTROY`; the S3 bucket uses `autoDeleteObjects: true`. DynamoDB point-in-time recovery remains enabled during the trial.

```mermaid
flowchart LR
    User[Stakeholder browser]
    CF[CloudFront]
    S3[Private S3 bucket]
    Cognito[Cognito user pool]
    API[API Gateway REST API<br/>/v1/orders]
    Orders[Order API Lambda]
    DDB[(DynamoDB orders table)]
    Stream[DynamoDB Stream]
    Publisher[Event publisher Lambda]
    Bus[EventBridge custom bus]
    DLQ[SQS failure queue]
    Notification[Notification service<br/>separate stack and agent]

    User -->|HTTPS static assets| CF
    CF -->|Origin access control| S3
    User -->|Authorization code + PKCE| Cognito
    User -->|Cognito access token| API
    API --> Orders
    Orders -->|Transactional order + idempotency record| DDB
    DDB --> Stream
    Stream --> Publisher
    Publisher -->|OrderPlaced v1| Bus
    Stream -. failed batches .-> DLQ
    Bus --> Notification
```

The API base URL ends in `/v1`. The requested operations are `POST /orders` and `GET /orders`, giving public absolute paths of `POST /v1/orders` and `GET /v1/orders`.

The DynamoDB stream publishes an event only for newly inserted order records. Delivery through the stream and EventBridge is at least once. Every retry reuses the event’s stored `eventId`; consumers must deduplicate by that value.

---

## 2. Repository tree and module boundaries

```text
.
├── apps/
│   └── web/
│       ├── app/
│       ├── components/
│       ├── lib/
│       │   ├── api/
│       │   └── auth/
│       ├── public/
│       ├── next.config.ts
│       └── package.json
├── services/
│   └── orders/
│       ├── src/
│       │   ├── domain/
│       │   │   ├── order.ts
│       │   │   ├── money.ts
│       │   │   └── errors.ts
│       │   ├── application/
│       │   │   ├── create-order.ts
│       │   │   └── list-orders.ts
│       │   ├── adapters/
│       │   │   ├── dynamodb-order-repository.ts
│       │   │   └── eventbridge-event-publisher.ts
│       │   ├── handlers/
│       │   │   ├── api-handler.ts
│       │   │   └── order-stream-handler.ts
│       │   └── settings.ts
│       └── package.json
├── packages/
│   └── contracts/
│       ├── src/
│       │   ├── order-api.ts
│       │   └── order-placed.ts
│       └── package.json
├── contracts/
│   ├── openapi.yaml
│   └── events/
│       └── order-placed.v1.json
├── infra/
│   ├── bin/app.ts
│   ├── lib/order-intake-stack.ts
│   ├── test/order-intake-stack.test.ts
│   ├── cdk.json
│   └── package.json
├── tests/
│   ├── unit/
│   ├── contract/
│   ├── integration/
│   └── e2e/
├── docs/
│   ├── structure.md
│   └── decisions/
│       ├── 0001-use-dynamodb-order-stream.md
│       └── 0002-use-cognito-hosted-authentication.md
├── scripts/
│   ├── synth.sh
│   ├── diff.sh
│   ├── deploy-infra.sh
│   ├── verify-access-gates.sh
│   ├── deploy-frontend.sh
│   ├── test-integration.sh
│   ├── smoke.sh
│   └── destroy.sh
├── aws-config.md
├── package.json
├── package-lock.json
├── tsconfig.json
├── eslint.config.js
├── .prettierrc
├── .env.example
└── README.md
```

Boundaries recorded in `docs/structure.md`:

| Module | Owns | May depend on |
|---|---|---|
| `apps/web` | Static user interface and browser authentication | Committed OpenAPI contract and generated client types |
| `services/orders/domain` | Order, money, and pagination rules | No AWS SDK or web framework |
| `services/orders/application` | Create and list use cases | Domain types and repository interfaces |
| `services/orders/adapters` | DynamoDB and EventBridge mappings | Application interfaces and AWS SDK v3 |
| `services/orders/handlers` | API and stream event parsing | Contracts, application services, adapters |
| `packages/contracts` | Producer schemas and contract generation | Zod only |
| `infra` | AWS resources and wiring | CDK constructs; never application internals |
| Notification service | Notifications and delivery state | `contracts/events/order-placed.v1.json` only |

The notification agent must not import Orders internals or read the Orders table. It creates an EventBridge rule on the exported custom bus and validates every message against the event contract.

---

## 3. API contract

### Authentication

- Cognito authorization-code flow with PKCE.
- No app-client secret.
- Self-registration disabled.
- `GET /v1/orders` requires the `order-intake-api/orders.read` scope.
- `POST /v1/orders` requires the `order-intake-api/orders.write` scope.
- The caller identity is the token’s `sub` claim. No user ID is accepted in a path, query, or body.
- CORS preflight `OPTIONS` is the only unauthenticated API method. It performs no business operation.

### `POST /v1/orders`

Headers:

```http
Authorization: Bearer <Cognito access token>
Content-Type: application/json
Idempotency-Key: 550e8400-e29b-41d4-a716-446655440000
```

`Idempotency-Key` must be a UUID. It is scoped to the authenticated subject and `POST /orders`.

Request:

```json
{
  "customerReference": "PO-1001",
  "currency": "USD",
  "items": [
    {
      "sku": "SKU-123",
      "quantity": 2,
      "unitPrice": "12.50"
    }
  ]
}
```

Validation:

- `customerReference`: optional, 1–64 characters.
- `currency`: exactly `USD` for v1.
- `items`: 1–50 entries.
- `sku`: `^[A-Z0-9][A-Z0-9._-]{0,63}$`.
- `quantity`: integer from 1 through 100.
- `unitPrice`: decimal string from `0.01` through `999999.99`, with at most two fractional digits.
- Unknown properties are rejected.
- Money is converted to integer cents before arithmetic. Floating-point arithmetic is not used.

Response, `201 Created`:

```json
{
  "data": {
    "order": {
      "orderId": "ord_8c9d7995-7e43-4428-b999-8cd16ea158f4",
      "customerReference": "PO-1001",
      "status": "RECEIVED",
      "currency": "USD",
      "total": "25.00",
      "items": [
        {
          "sku": "SKU-123",
          "quantity": 2,
          "unitPrice": "12.50",
          "lineTotal": "25.00"
        }
      ],
      "createdAt": "2026-11-12T14:30:00.000Z"
    }
  },
  "meta": {
    "requestId": "api-gateway-request-id",
    "timestamp": "2026-11-12T14:30:00.010Z"
  }
}
```

The Order API writes the order and idempotency record in one DynamoDB transaction. The idempotency record contains a SHA-256 digest of the canonical parsed request and the stored response. It expires after seven days.

- Same key and same request: return the original `201` and order with fresh response metadata.
- Same key and different request: return `422 IDEMPOTENCY_KEY_REUSED`.
- A transaction still contending with the original request: return `409 REQUEST_IN_PROGRESS`.

### `GET /v1/orders`

Query parameters:

- `limit`: optional integer, default 20, range 1–100.
- `cursor`: optional opaque Base64URL cursor, maximum 2,048 characters.

Orders are sorted newest first and are always restricted to the authenticated subject. The cursor contains only the last order sort key; the server reconstructs the partition key from the authenticated subject and validates the decoded value.

Response, `200 OK`:

```json
{
  "data": {
    "orders": [
      {
        "orderId": "ord_8c9d7995-7e43-4428-b999-8cd16ea158f4",
        "customerReference": "PO-1001",
        "status": "RECEIVED",
        "currency": "USD",
        "total": "25.00",
        "items": [
          {
            "sku": "SKU-123",
            "quantity": 2,
            "unitPrice": "12.50",
            "lineTotal": "25.00"
          }
        ],
        "createdAt": "2026-11-12T14:30:00.000Z"
      }
    ]
  },
  "meta": {
    "requestId": "api-gateway-request-id",
    "timestamp": "2026-11-12T14:31:00.000Z",
    "nextCursor": "T1JERVIjMjAyNi0xMS0xMlQxNDozMDowMC4wMDBaI29yZF84Yzlk..."
  }
}
```

`nextCursor` is omitted on the last page.

### Errors

Application errors use:

```json
{
  "error": {
    "code": "VALIDATION_ERROR",
    "message": "The request is invalid",
    "details": [
      {
        "field": "items.0.quantity",
        "message": "Must be between 1 and 100"
      }
    ]
  },
  "meta": {
    "requestId": "api-gateway-request-id",
    "timestamp": "2026-11-12T14:30:00.010Z"
  }
}
```

| Status | Code | Cause |
|---|---|---|
| 400 | `VALIDATION_ERROR` | Invalid body, query, header, or cursor |
| 401 | `UNAUTHORIZED` | Missing, invalid, or expired token |
| 403 | `FORBIDDEN` | Token lacks the required scope |
| 409 | `REQUEST_IN_PROGRESS` | Matching idempotent transaction is still contending |
| 422 | `IDEMPOTENCY_KEY_REUSED` | Key reused with different parsed input |
| 429 | `RATE_LIMITED` | API Gateway throttling |
| 500 | `INTERNAL_ERROR` | Unexpected application or dependency failure |

Stack traces and DynamoDB details never appear in responses. REST API Gateway Responses map gateway-originated 401, 403, and 429 failures into the same error envelope.

---

## 4. Event contract

Location:

```text
contracts/events/order-placed.v1.json
```

The file is JSON Schema draft 2020-12. It contains realistic `examples` and is the committed interface between the Orders and Notification modules.

EventBridge routing:

```text
Event bus: exported OrderIntake event bus
source: order-intake.orders
detail-type: OrderPlaced
detail: the versioned envelope below
```

Representative EventBridge event:

```json
{
  "version": "0",
  "id": "61be4f62-12c5-4306-b5d6-d7d0ff173f68",
  "detail-type": "OrderPlaced",
  "source": "order-intake.orders",
  "account": "0000-0000-0000",
  "time": "2026-11-12T14:30:00Z",
  "region": "us-east-1",
  "resources": [],
  "detail": {
    "eventId": "7bb1287f-d739-48a1-a7fa-c70af0865465",
    "eventType": "OrderPlaced",
    "version": 1,
    "occurredAt": "2026-11-12T14:30:00.000Z",
    "producer": "orders",
    "data": {
      "orderId": "ord_8c9d7995-7e43-4428-b999-8cd16ea158f4",
      "customerId": "9e7a42c8-65fa-4c65-8dc0-62b974cd55d0",
      "total": "25.00",
      "currency": "USD",
      "itemCount": 2
    }
  }
}
```

The event excludes email addresses, tokens, and item details. The notification service uses `customerId` to resolve its own notification destination. It deduplicates on `eventId`.

Breaking changes create `order-placed.v2.json`. V1 remains published until all consumers listed in `docs/structure.md` migrate.

---

## 5. Key CDK security and hosting decisions

- One `OrderIntakeStack` is sufficient because all resources share the prototype lifecycle.
- API Gateway is Regional, HTTPS-only, with explicit `GET`, `POST`, and `OPTIONS` methods.
- Cognito authorizer and scopes are attached to both business methods.
- API access logs include request ID, status, latency, and integration status, but no token or request body.
- API and Lambda active tracing are enabled.
- API throttling is configured at the stage.
- Cognito:
  - self-sign-up disabled;
  - authorization code and PKCE only;
  - no client secret;
  - verified email required for invited users;
  - strong password policy;
  - admin-created stakeholder accounts;
  - callback and logout URLs restricted to the CloudFront domain and configured localhost development origin.
- DynamoDB:
  - on-demand billing;
  - default encryption at rest;
  - point-in-time recovery enabled;
  - `NEW_IMAGE` stream;
  - partition key `PK`, sort key `SK`;
  - stream filter accepts only records with `entityType = "ORDER"`.
- Item keys:
  - order: `PK=USER#<sub>`, `SK=ORDER#<createdAt>#<orderId>`;
  - idempotency: `PK=USER#<sub>`, `SK=IDEMPOTENCY#POST_ORDERS#<key>`.
- Lambda roles receive only table query/transaction permissions or `events:PutEvents` on the named bus.
- SDK clients and Powertools utilities are created at module scope.
- Stream processing enables `ReportBatchItemFailures`, bounded retries, record age limits, bisect-on-error, and an encrypted SQS failure destination.
- The EventBridge bus ARN and name are stack outputs for the independently deployed notification stack.
- The frontend bucket:
  - blocks all public access;
  - enforces TLS;
  - enables versioning;
  - is accessible only through CloudFront origin access control;
  - does not use S3 website hosting.
- CloudFront redirects HTTP to HTTPS, uses TLS 1.2 or later, and adds HSTS, content-type, frame, referrer, and CSP headers.
- CORS permits only the CloudFront origin and the configured localhost origin. It never permits `*`.
- Log groups are explicit, encrypted by the service default, retained for three months, and destroyed with the prototype stack.
- `AwsSolutionsChecks` applies to the whole CDK app. Any remaining suppression is limited to one resource and includes a written prototype-specific reason.
- Tags on every resource: `Project=order-intake`, `Environment=<stage>`, `Owner=<configured-owner>`.

---

## 6. Application structure, types, and dependencies

Representative boundary schema:

```typescript
import { z } from 'zod'

const moneySchema = z
  .string()
  .regex(/^(?:0\.(?:0[1-9]|[1-9]\d)|[1-9]\d{0,5}(?:\.\d{1,2})?)$/)

export const createOrderRequestSchema = z
  .object({
    customerReference: z.string().min(1).max(64).optional(),
    currency: z.literal('USD'),
    items: z
      .array(
        z
          .object({
            sku: z.string().regex(/^[A-Z0-9][A-Z0-9._-]{0,63}$/),
            quantity: z.number().int().min(1).max(100),
            unitPrice: moneySchema,
          })
          .strict(),
      )
      .min(1)
      .max(50),
  })
  .strict()

export type CreateOrderRequest = z.infer<typeof createOrderRequestSchema>
```

Core types remain independent of AWS:

```typescript
export interface OrderRepository {
  create(
    order: Order,
    idempotency: IdempotencyRequest,
  ): Promise<CreateOrderResult>

  listByCustomer(
    customerId: string,
    page: OrderPageRequest,
  ): Promise<OrderPage>
}

export type CreateOrderResult =
  | { readonly kind: 'created'; readonly order: Order }
  | { readonly kind: 'replayed'; readonly order: Order }
  | { readonly kind: 'inProgress' }
  | { readonly kind: 'keyMismatch' }
```

Dependency direction:

```text
handlers -> application -> domain
handlers -> adapters -> application interfaces
domain -X-> AWS SDK
web -> committed OpenAPI contract
notification -> committed event contract
notification -X-> Orders table or Orders source
infra -X-> domain/application internals
```

The API handler:

1. Reads the authenticated `sub` from authorizer context and fails closed if absent.
2. Parses headers, query parameters, and body with Zod.
3. Calls the application operation.
4. Maps the discriminated result to the API contract.
5. Emits one structured summary log without payloads or tokens.

The stream handler parses DynamoDB records into a typed stored-order model before constructing `OrderPlaced`. It checks the partial `PutEvents` response and reports only failed stream records.

---

## 7. Test plan

### Unit tests

Run without AWS credentials or network access.

- Money parsing, formatting, overflow bounds, and total calculation.
- Order creation assigns one order ID, event ID, timestamp, and `RECEIVED` status.
- Canonical idempotency hashing ignores JSON property order.
- Idempotency result mapping for created, replayed, in-progress, and mismatch.
- Cursor encoding, decoding, malformed cursors, and cross-customer cursor rejection.
- Order serialization and event construction.
- Property-based tests:
  - formatted totals always have two decimal places;
  - line and order totals equal integer-cent arithmetic;
  - valid cursor round trips preserve the sort key.

### Contract tests

- Validate `contracts/openapi.yaml`.
- Check generated TypeScript API types are current.
- Pass every OpenAPI request example through the runtime Zod parser.
- Validate actual producer `OrderPlaced` values against `order-placed.v1.json`.
- Pass every event schema example through the producer parser.
- The notification agent must feed every schema example through its consumer parser.
- Compare generated contracts with committed files in CI.
- Run backward-compatibility checks against `main`.

### Integration tests

Run against an isolated deployed stack after one approval per stack.

- Anonymous `GET` and `POST` return 401 or 403.
- A token without the required scope is refused.
- A valid POST returns 201 and appears in the same caller’s GET result.
- A second caller cannot see the first caller’s order.
- Replaying the same key and request returns the same order.
- Reusing the key with a different request returns 422.
- Pagination returns stable, non-duplicated descending pages.
- A POST produces an `OrderPlaced` message on a test SQS target attached to the real EventBridge bus.
- The event matches the committed schema and contains the authenticated subject.
- Created orders, idempotency records, queue messages, and rules are cleaned up.

### End-to-end tests

Playwright covers the release-blocking journey:

1. Load the CloudFront site.
2. Sign in through Cognito.
3. Submit a valid order.
4. See the new order in the list.
5. Sign out and confirm API-backed content is inaccessible.

### Failure-path mocks

`aws-sdk-client-mock` is limited to failures difficult to trigger against AWS:

- DynamoDB transaction cancellation.
- EventBridge partial `PutEvents` failure.
- Stream retry result containing only failed item identifiers.

### CDK tests

Assert:

- Both business methods use the Cognito authorizer and correct scopes.
- Only `OPTIONS` is unauthenticated.
- S3 blocks public access and CloudFront uses OAC.
- DynamoDB has PITR, encryption, on-demand capacity, and a stream.
- Lambda tracing, explicit log groups, retention, and failure destination exist.
- IAM policies are resource-scoped.
- Event source mapping enables partial batch failures.
- Stack outputs include API URL, CloudFront URL, bucket name, distribution ID, user-pool configuration, and event-bus ARN.
- `cdk-nag` has no unexplained findings.

---

## 8. Build, synth, diff, deploy, and cleanup

The configured account ID is currently a placeholder. Before any AWS-changing command, replace it in `aws-config.md` with the actual account ID. Deployment scripts run `aws sts get-caller-identity` and stop unless it matches.

### Local verification

```bash
npm ci
npm run contracts:generate
npm run contracts:check
npm run format:check
npm run lint
npm run typecheck
npm run test:unit
npm run test:contract
npm run test:cdk
npm run build:services
```

All test scripts use one-shot Vitest commands, never watch mode.

### Synthesize and review

```bash
./scripts/synth.sh example-Admin us-east-1 dev
./scripts/diff.sh example-Admin us-east-1 dev
```

Review the diff for IAM changes, resource replacement, public access, retained costs, and the DynamoDB logical ID.

### Deploy

These commands change AWS resources and require explicit confirmation against the displayed account, Region, stage, stack, and command:

```bash
./scripts/deploy-infra.sh example-Admin us-east-1 dev
./scripts/verify-access-gates.sh example-Admin us-east-1 dev
./scripts/deploy-frontend.sh example-Admin us-east-1 dev
```

`verify-access-gates.sh`:

- verifies anonymous requests fail on both business methods;
- uploads one harmless S3 probe;
- verifies direct S3 access fails;
- verifies CloudFront access succeeds;
- deletes the probe.

`deploy-frontend.sh` reads public stack outputs, runs the Next.js static build, syncs `apps/web/out/` to the private bucket, and invalidates `/*`.

With an approved test-user secret name stored in Secrets Manager:

```bash
./scripts/test-integration.sh \
  example-Admin us-east-1 dev \
  /order-intake/dev/e2e-user

./scripts/smoke.sh \
  example-Admin us-east-1 dev \
  /order-intake/dev/e2e-user
```

The secret value is read at runtime, never printed, written to disk, passed on the command line, or placed in frontend configuration.

### Cleanup

Destroy the notification stack first because it owns rules targeting the Orders event bus. Then run:

```bash
./scripts/destroy.sh example-Admin us-east-1 dev
```

The script displays the account, Region, stage, stack, and prototype data-loss warning before destruction. It then checks for remaining log groups, buckets, tables, queues, and EventBridge rules and reports anything retained.

---

## 9. README contents

`README.md` contains:

1. **What**
   - Eight-week authenticated order-intake prototype using synthetic order data.
   - Explicit statement that it is not approved for production or payment data.

2. **Architecture**
   - The Mermaid diagram above.
   - Request, persistence, stream, and event flow.
   - At-least-once event delivery and `eventId` deduplication.
   - Link to `docs/structure.md` and ADRs.

3. **Prerequisites**
   - Node.js 22 or 24 LTS.
   - npm matching the lockfile.
   - AWS CLI v2.
   - AWS CDK v2.
   - Named AWS profile and a configured account ID.
   - Approved Cognito test-user secret for deployed tests.

4. **Quick start**
   - Clone, `npm ci`, contract generation, lint, type-check, tests, and local static build.
   - No local unit test requires AWS credentials.

5. **Deploy**
   - Exact commands from section 8.
   - Confirmation boundary for AWS-changing commands.
   - Expected stack outputs.
   - Infrastructure, access-gate, then frontend deployment order.

6. **Configuration**

   | Name | Description | Example |
   |---|---|---|
   | `NEXT_PUBLIC_API_BASE_URL` | Versioned API URL | `https://example.execute-api.us-east-1.amazonaws.com/v1` |
   | `NEXT_PUBLIC_COGNITO_USER_POOL_ID` | Public Cognito pool ID | `us-east-1_example` |
   | `NEXT_PUBLIC_COGNITO_CLIENT_ID` | Public PKCE client ID | `exampleclientid` |
   | `NEXT_PUBLIC_COGNITO_DOMAIN` | Managed-login domain | `https://example.auth.us-east-1.amazoncognito.com` |
   | `NEXT_PUBLIC_COGNITO_SCOPE` | Requested API scopes | `openid email order-intake-api/orders.read order-intake-api/orders.write` |

   These are public browser configuration values, not secrets.

7. **API**
   - Link to `contracts/openapi.yaml`.
   - Request, response, pagination, error, and idempotency examples.
   - Seven-day idempotency retention.

8. **Events**
   - Link to `contracts/events/order-placed.v1.json`.
   - EventBridge source and detail type.
   - Consumer deduplication requirement.
   - Notification-service ownership boundary.

9. **Security notes**
   - Static assets are public through CloudFront; S3 is private.
   - All business API methods require Cognito.
   - `OPTIONS` is the only deliberately public API method.
   - CORS allowlist.
   - Orders are scoped from the authenticated `sub`.
   - Synthetic order data is stored in DynamoDB.
   - No secrets or tokens are stored in frontend configuration or logs.

10. **Testing**
    - Local commands.
    - Isolated-stack requirement and confirmation.
    - Test-user secret handling.

11. **Cleanup**
    - Destroy notification consumers first.
    - Exact destroy command.
    - Prototype resources and data are deleted.
    - Post-destroy retained-resource check.

---

## 10. Git and review package

**Branch**

```text
feat/order-intake-service
```

**Commit sequence**

```text
feat(contracts): define order API and OrderPlaced event
docs(architecture): define service boundaries and decisions
build(project): initialize TypeScript workspace
feat(orders): implement order creation and listing
feat(events): publish OrderPlaced events from DynamoDB stream
feat(infra): add authenticated serverless order stack
feat(web): add static order intake interface
test(orders): add contract and deployed-stack coverage
chore(scripts): add deployment and cleanup workflows
docs(readme): document operation and security
```

The first commit contains only `contracts/`. The notification agent can branch from that contract commit and work independently.

**Pull request title**

```text
feat(orders): add authenticated serverless order intake
```

**Pull request description**

- Problem: stakeholders need an authenticated, temporary order-intake workflow.
- Approach: static Next.js, Cognito, API Gateway, Lambda, DynamoDB, DynamoDB Streams, and EventBridge.
- Testing: list every local check, CDK synth/diff result, access-gate result, integration test, and Playwright result.
- Security: identity-derived ownership, private S3 origin, scoped IAM, strict validation, and no secrets in frontend configuration.
- Contract impact: introduces Order API v1 and `OrderPlaced` v1.
- Deployment order: infrastructure, access gates, frontend, integration tests, smoke test.

**Risks**

- Stream and EventBridge delivery is at least once. The notification service must deduplicate `eventId`.
- A stream record can age out after repeated failures. The SQS failure destination must be monitored and redriven promptly.
- Cognito callback URLs and frontend public configuration depend on stack outputs.
- Destroying the prototype stack deletes synthetic orders and Cognito users.
- The notification stack must be removed before deleting the custom event bus.
- The absolute API path is versioned as `/v1/orders`; clients must use the stack’s exported base URL.

**Rollback**

- CloudFormation rolls back a failed infrastructure deployment automatically.
- For an application rollback, check out the previous reviewed commit and rerun `deploy-infra.sh`, the access gate, and `deploy-frontend.sh`.
- S3 versioning preserves previous frontend object versions until cleanup.
- The initial DynamoDB schema is stable and requires no data migration.
- Do not roll back the event contract independently while any notification consumer depends on it. Continue publishing v1 until all consumers migrate.
- If event publication fails after deployment, disable the notification rule or roll back the publisher Lambda while retaining the table and stream for recovery.
