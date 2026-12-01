## 1. Architecture and project tier

**Tier: prototype.** The service will run for eight weeks, uses synthetic data, and supports stakeholder evaluation. Stateful resources use `RemovalPolicy.DESTROY`; teardown deliberately deletes synthetic data.

**Assumptions**

- Primary Region: `us-east-1`.
- Stakeholder accounts are created by an administrator. Public sign-up is disabled.
- The notification service runs in the same AWS account and Region but is deployed independently.
- The configured account ID is currently a placeholder. Deployment remains blocked until `aws-config.md` contains the approved 12-digit account ID.

```mermaid
flowchart LR
    User[Authenticated stakeholder]
    Cognito[Amazon Cognito]
    CF[CloudFront]
    S3[Private S3 web bucket]
    API[API Gateway REST API]
    Orders[Orders Lambda]
    DDB[(DynamoDB)]
    Publisher[Outbox publisher Lambda]
    Bus[EventBridge custom bus]
    Notification[Notification service]

    User -->|Authorization Code + PKCE| Cognito
    User -->|HTTPS, access token| CF
    CF -->|Static files through OAC| S3
    CF -->|/orders requests| API
    API -->|Cognito authorizer| Orders
    Orders -->|Order and outbox transaction| DDB
    DDB -->|DynamoDB Stream| Publisher
    Publisher -->|OrderPlaced| Bus
    Bus -->|Versioned event contract| Notification
```

The API writes the order and its outbox event in one DynamoDB transaction. DynamoDB Streams invokes a publisher that sends the stable event envelope to EventBridge. Delivery is at least once; consumers deduplicate with `eventId`.

---

## 2. Repository tree and module boundaries

```text
.
├── apps/
│   └── web/
│       ├── app/
│       │   ├── auth/callback/page.tsx
│       │   ├── orders/page.tsx
│       │   ├── layout.tsx
│       │   └── page.tsx
│       ├── src/
│       │   ├── api/
│       │   ├── auth/
│       │   └── components/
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
│       │   │   ├── list-orders.ts
│       │   │   └── ports.ts
│       │   ├── adapters/
│       │   │   ├── dynamodb-order-repository.ts
│       │   │   └── eventbridge-publisher.ts
│       │   └── handlers/
│       │       ├── orders-api.ts
│       │       └── outbox-stream.ts
│       └── package.json
├── packages/
│   └── contracts/
│       └── src/generated/
├── contracts/
│   ├── openapi.yaml
│   └── events/
│       └── order-placed.v1.json
├── infra/
│   ├── bin/app.ts
│   ├── lib/
│   │   ├── order-intake-stack.ts
│   │   └── constructs/
│   │       ├── identity.ts
│   │       ├── orders-api.ts
│   │       ├── order-events.ts
│   │       └── web-hosting.ts
│   ├── test/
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
│       └── 0001-transactional-outbox.md
├── scripts/
│   ├── verify-target.sh
│   ├── synth.sh
│   ├── diff.sh
│   ├── deploy-infra.sh
│   ├── verify-access-gates.sh
│   ├── deploy-frontend.sh
│   ├── smoke.sh
│   └── destroy.sh
├── aws-config.md
├── package.json
├── package-lock.json
├── tsconfig.json
└── README.md
```

### Boundaries

| Module | Responsibility | Allowed dependencies |
|---|---|---|
| `apps/web` | Static UI, Cognito redirect flow, API client | Generated OpenAPI types |
| `services/orders/domain` | Order state and exact money calculations | No AWS SDK, framework, or web code |
| `services/orders/application` | Create/list use cases and ports | Domain only |
| `services/orders/adapters` | DynamoDB and EventBridge implementation | Application ports, AWS SDK |
| `services/orders/handlers` | Parse AWS events, authenticate, validate, map responses | Application and adapters |
| `infra` | AWS resources and permissions | CDK constructs; no application internals |
| `contracts` | HTTP and event boundary source of truth | No runtime code |
| Notification service | Consumes `OrderPlaced` | Event contract only; no imports from Orders |

`docs/structure.md` records ownership, dependencies, contracts, and boundary-check commands. The parallel notification agent owns its service and must not edit the order implementation.

---

## 3. API contract

The explicit public paths are:

- `POST /orders`
- `GET /orders`

CloudFront routes these paths to API Gateway without caching. Every method requires a Cognito access token. API Gateway validates the token and OAuth scope:

- `orders/write` for `POST`
- `orders/read` for `GET`

The order owner always comes from the authenticated `sub` claim. The API never accepts an owner ID from the request.

### `POST /orders`

Required header:

```http
Idempotency-Key: 6f65aba5-d868-4a16-9305-1dc1ef34d995
```

The key must contain 8–128 printable ASCII characters.

Request:

```json
{
  "customerReference": "WEB-1001",
  "currency": "USD",
  "items": [
    {
      "sku": "SKU-RED-01",
      "quantity": 2,
      "unitPrice": "12.50"
    }
  ]
}
```

Validation:

- `customerReference`: optional, 1–64 characters, `^[A-Za-z0-9._-]+$`.
- `currency`: currently the literal `USD`.
- `items`: 1–50 items.
- `sku`: 1–64 characters, `^[A-Za-z0-9._-]+$`.
- `quantity`: integer from 1 through 100.
- `unitPrice`: decimal string matching `^(0|[1-9][0-9]{0,7})\.[0-9]{2}$`.
- Totals are calculated in integer cents, never floating point.

Response, `201 Created`:

```json
{
  "data": {
    "orderId": "ord_5JtBJy6zqH4HyvJUbjZNDh",
    "status": "PLACED",
    "customerReference": "WEB-1001",
    "currency": "USD",
    "items": [
      {
        "sku": "SKU-RED-01",
        "quantity": 2,
        "unitPrice": "12.50",
        "lineTotal": "25.00"
      }
    ],
    "total": "25.00",
    "createdAt": "2026-05-12T14:30:00.000Z"
  },
  "meta": {
    "requestId": "api-gateway-request-id",
    "timestamp": "2026-05-12T14:30:00.120Z"
  }
}
```

### Idempotency

- The persistent key is scoped to authenticated subject, operation, and header value.
- The normalized request body is hashed and stored.
- Powertools Idempotency provides the in-progress lock and saved result.
- A matching replay returns the original `201` business result with current response metadata.
- An in-progress replay returns `409`.
- Reusing the key with different input returns `422`.
- Idempotency records expire after seven days.
- The order ID is also deterministic from the scoped idempotency key. The order stores the request hash. This prevents duplicate orders if a Lambda invocation commits DynamoDB but fails before Powertools records completion.
- The order and outbox record are written with `TransactWriteCommand` and conditional expressions.

### `GET /orders`

Query parameters:

- `limit`: optional integer, default 20, maximum 100.
- `cursor`: optional opaque, URL-safe cursor, maximum 2,048 characters.

Response, `200 OK`:

```json
{
  "data": [
    {
      "orderId": "ord_5JtBJy6zqH4HyvJUbjZNDh",
      "status": "PLACED",
      "customerReference": "WEB-1001",
      "currency": "USD",
      "itemCount": 2,
      "total": "25.00",
      "createdAt": "2026-05-12T14:30:00.000Z"
    }
  ],
  "meta": {
    "requestId": "api-gateway-request-id",
    "timestamp": "2026-05-12T14:31:00.000Z",
    "nextCursor": "eyJwayI6Ii4uLiJ9"
  }
}
```

`nextCursor` is absent on the last page. Results are newest first. The query uses a DynamoDB GSI partitioned by a SHA-256 owner identifier and sorted by `createdAt#orderId`. Because it is a GSI, a newly created order can take a short time to appear in the list.

The cursor contains only the DynamoDB continuation keys. It is decoded and parsed with zod, bounded by length, and checked against the authenticated caller’s owner partition. A forged cross-owner cursor fails with `400`.

### Errors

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
    "timestamp": "2026-05-12T14:30:00.120Z"
  }
}
```

| Status | Code | Condition |
|---:|---|---|
| 400 | `VALIDATION_ERROR` | Invalid body, query, header, or cursor |
| 401 | `UNAUTHORIZED` | Missing, expired, or invalid token |
| 403 | `FORBIDDEN` | Token lacks the method’s OAuth scope |
| 409 | `CONFLICT` | Conditional order conflict |
| 409 | `IDEMPOTENCY_IN_PROGRESS` | Matching request is still running |
| 422 | `IDEMPOTENCY_KEY_REUSED` | Key was used with different input |
| 429 | `RATE_LIMITED` | API Gateway throttled the caller |
| 500 | `INTERNAL_ERROR` | Unexpected failure; no internal detail returned |

API Gateway gateway responses are configured so authentication, authorization, throttling, and routing failures use the same envelope.

---

## 4. Event contract

**Source of truth:**

```text
contracts/events/order-placed.v1.json
```

It is JSON Schema draft 2020-12. Generated TypeScript types live under `packages/contracts/src/generated/`. The producer and notification consumer both test against the committed schema.

EventBridge mapping:

- Bus: custom `order-intake` bus.
- `source`: `order-intake.orders`
- `detail-type`: `OrderPlaced`
- `detail`: the versioned envelope below.

Representative EventBridge event:

```json
{
  "version": "0",
  "id": "0a7ab8c8-e354-49ba-b4d3-442fe1f7a583",
  "detail-type": "OrderPlaced",
  "source": "order-intake.orders",
  "account": "0000-0000-0000",
  "time": "2026-05-12T14:30:00Z",
  "region": "us-east-1",
  "resources": [],
  "detail": {
    "eventId": "499c7358-e97f-48cc-a90e-b5a74f7e6183",
    "eventType": "OrderPlaced",
    "version": 1,
    "occurredAt": "2026-05-12T14:30:00Z",
    "producer": "orders",
    "data": {
      "orderId": "ord_5JtBJy6zqH4HyvJUbjZNDh",
      "userId": "cognito-subject",
      "customerReference": "WEB-1001",
      "itemCount": 2,
      "total": "25.00",
      "currency": "USD"
    }
  }
}
```

The event contains no email address, token, or item-level details. The notification service uses `userId` to locate its own notification destination.

The outbox item retains the same `eventId` across stream retries. EventBridge can still deliver duplicates, so the notification service must persistently deduplicate by `eventId`.

---

## 5. CDK security and hosting decisions

### Authentication

- Cognito User Pool with public sign-up disabled.
- Administrator-created stakeholder accounts.
- Authorization Code flow with PKCE.
- Public web client with no client secret.
- OAuth scopes `orders/read` and `orders/write`.
- Password policy requires at least 12 characters and mixed character classes.
- MFA is optional for this synthetic-data prototype.
- Tokens are held in browser session storage, not local storage.
- API code derives ownership only from the validated `sub` claim.

### API

- Regional API Gateway REST API behind CloudFront.
- Cognito authorizer attached to every method.
- Stage throttling and request limits.
- Structured access logs exclude bodies, tokens, and headers.
- X-Ray tracing enabled.
- CloudFront disables caching for `/orders*` and forwards the authorization, content type, idempotency header, query string, and body.
- Direct API Gateway access remains authenticated even if callers bypass CloudFront.
- No unauthenticated API route exists.

### Storage and events

- DynamoDB on-demand capacity.
- Default encryption at rest.
- Point-in-time recovery enabled for the eight-week evaluation.
- Streams use `NEW_IMAGE`.
- Order and outbox writes use one transaction.
- Publisher event source mapping enables:
  - `ReportBatchItemFailures`
  - bisect-on-error
  - bounded retry attempts and record age
  - SQS failure destination
- The publisher checks every `PutEvents` result entry and reports partial failures.
- API Lambda can access only the orders and idempotency tables.
- Publisher Lambda can read only the table stream and put events on the named custom bus.
- No wildcard service actions are authored manually.

### Static hosting

- Next.js uses `output: 'export'`.
- S3 blocks all public access and enforces TLS.
- CloudFront accesses S3 through Origin Access Control.
- TLS 1.2 minimum and HTTPS redirect.
- Security response headers include CSP, HSTS, `X-Content-Type-Options`, referrer policy, and frame denial.
- Runtime `config.json` contains only public Cognito identifiers, issuer URL, Region, and API base path.
- The full site is uploaded only after direct S3 access fails and CloudFront access succeeds.

### Operations

- Node.js 22 Lambda runtime.
- Explicit 90-day log groups, deleted with the prototype stack.
- Powertools structured logging, tracing, and metrics.
- Resources tagged with `Project`, `Environment`, and `Owner`.
- `AwsSolutionsChecks` applies to the whole CDK app.
- A configurable monthly AWS Budget alert is included for the prototype.
- DynamoDB, S3, Cognito, logs, and other state are destroyed during approved teardown.

---

## 6. Application structure and types

Untrusted input is parsed with zod in the handler. Business logic receives precise types and has no AWS SDK imports.

```typescript
export type CreateOrderRequest = Readonly<{
  customerReference?: string
  currency: 'USD'
  items: readonly Readonly<{
    sku: string
    quantity: number
    unitPrice: string
  }>[]
}>

export type Order = Readonly<{
  orderId: string
  ownerId: string
  status: 'PLACED'
  customerReference?: string
  currency: 'USD'
  items: readonly OrderItem[]
  total: string
  createdAt: string
}>

export interface OrderRepository {
  createWithOutbox(command: CreateOrderCommand): Promise<CreateOrderResult>
  listForOwner(query: ListOrdersQuery): Promise<OrderPage>
}

export type CreateOrderResult =
  | Readonly<{ kind: 'created'; order: Order }>
  | Readonly<{ kind: 'replayed'; order: Order }>
```

An exhaustive switch handles result variants:

```typescript
switch (result.kind) {
  case 'created':
  case 'replayed':
    return createdResponse(result.order)
  default: {
    const exhaustive: never = result
    return exhaustive
  }
}
```

Dependency direction:

```text
handlers -> application -> domain
handlers -> adapters -> application ports
domain -X-> AWS SDK
application -X-> AWS SDK
web -> generated API contract types
notification -> generated event contract types
```

AWS SDK v3 clients and Powertools utilities are created once at module scope. Caught values remain `unknown` and are narrowed. Every promise is returned or awaited.

The table stores distinct item types:

```text
ORDER:
  PK = ORDER#<orderId>
  SK = ORDER
  GSI1PK = OWNER#<sha256(cognito-sub)>
  GSI1SK = <createdAt>#<orderId>

OUTBOX:
  PK = EVENT#<eventId>
  SK = EVENT
  entityType = ORDER_PLACED_EVENT
  expiresAt = <seven-day TTL>
```

The idempotency table uses the Powertools persistence format and seven-day expiry.

---

## 7. Test plan

### Unit tests

Run without AWS credentials or network access.

- Exact integer-cent line and order calculations.
- Boundary quantities, prices, item counts, and total formatting.
- Deterministic order ID generation.
- Create and list use cases with simple repository fakes.
- Created and replayed result handling.
- Cursor encoding, decoding, size checks, malformed input, and owner mismatch.
- Error-to-response mapping.
- Property tests with fast-check:
  - formatted totals always have two decimal places;
  - totals equal the sum of line totals;
  - cursor round trips preserve valid continuation keys.

### Contract tests

- Validate `contracts/openapi.yaml`.
- Generate frontend types and fail if generated files differ.
- Validate the producer’s exact `OrderPlaced` envelope against `order-placed.v1.json`.
- Feed every schema example through the order event parser.
- The notification agent must feed the same examples through its consumer parser.
- Check OpenAPI and JSON Schema backward compatibility against `main`.

### Integration tests

Run against a unique deployed stack after once-per-stack approval.

- Anonymous `GET` and `POST` return 401 or 403.
- A valid user creates an order and can list it.
- A matching idempotent replay returns the same order.
- A concurrent replay returns 409.
- A mismatched replay returns 422.
- A second user cannot list the first user’s order.
- A forged cross-user cursor is rejected.
- The test receives the resulting event through a temporary SQS target attached to the custom bus and validates it against the event schema.
- One failing stream record is retried while successful records are not.
- Test-created users, orders, event rules, and messages are cleaned up.

The isolated integration stack includes a test-only Cognito client for automated authentication. The stakeholder client remains Authorization Code plus PKCE only.

### End-to-end tests

Playwright covers one release-blocking journey:

1. Sign in through Cognito managed login.
2. Submit a synthetic order.
3. See its confirmation.
4. See the order in the list.
5. Sign out and verify `/orders` requires sign-in.

Tests poll bounded observable state rather than sleeping.

### CDK tests

Assert:

- Every API method has the Cognito authorizer and required scope.
- S3 public access is blocked and CloudFront uses OAC.
- CloudFront redirects to HTTPS and uses TLS 1.2 or later.
- API behavior has caching disabled.
- DynamoDB uses on-demand billing, PITR, encryption, and streams.
- Stream mapping enables partial batch failures and a failure destination.
- Lambda functions have explicit log groups.
- IAM resources are scoped to the table, stream, queue, or event bus.
- Prototype resources synthesize with deletion policies.
- Stateful logical IDs remain stable.
- `cdk-nag` has no unexplained findings.

---

## 8. Build, synth, diff, deploy, and cleanup

The actual 12-digit account ID must first replace the placeholder in `aws-config.md`.

```bash
PROFILE=example-Admin
REGION=us-east-1
STACK_PREFIX=order-intake-dev-rbrad
```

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
npm run build
```

### Target verification, synth, and diff

These scripts take the profile and Region explicitly. `verify-target.sh` calls STS and requires the returned account to equal the account recorded in `aws-config.md`.

```bash
./scripts/verify-target.sh "$PROFILE" "$REGION"
./scripts/synth.sh "$PROFILE" "$REGION" "$STACK_PREFIX"
./scripts/diff.sh "$PROFILE" "$REGION" "$STACK_PREFIX"
```

Review the diff for:

- replacements or deletions;
- IAM changes;
- authentication and public-access changes;
- DynamoDB or S3 retention changes;
- new recurring cost;
- EventBridge contract or routing changes.

### Deployment

Deployment requires explicit confirmation naming the verified account, `us-east-1`, stack prefix, commands, public CloudFront endpoint, and prototype deletion policy.

```bash
./scripts/deploy-infra.sh "$PROFILE" "$REGION" "$STACK_PREFIX"
./scripts/verify-access-gates.sh "$PROFILE" "$REGION" "$STACK_PREFIX"
./scripts/deploy-frontend.sh "$PROFILE" "$REGION" "$STACK_PREFIX"
./scripts/smoke.sh "$PROFILE" "$REGION" "$STACK_PREFIX"
```

The access gate:

1. Requires anonymous order requests to fail.
2. Uploads one harmless probe object.
3. Requires direct S3 access to fail.
4. Requires CloudFront access to succeed.
5. Removes the probe.

After once-per-stack approval, run integration and E2E tests:

```bash
npm run test:integration -- \
  --profile "$PROFILE" \
  --region "$REGION" \
  --stack-prefix "$STACK_PREFIX"

npm run test:e2e -- \
  --profile "$PROFILE" \
  --region "$REGION" \
  --stack-prefix "$STACK_PREFIX"
```

### Cleanup

After separate deletion confirmation:

```bash
./scripts/destroy.sh "$PROFILE" "$REGION" "$STACK_PREFIX"
```

The script runs a final diff, destroys the prototype stack, and reports any remaining buckets, tables, log groups, queues, or snapshots. Teardown permanently deletes the synthetic orders.

---

## 9. README contents

`README.md` contains:

1. **What**
   - Eight-week authenticated order intake prototype using synthetic data.
2. **Architecture**
   - The Mermaid diagram above.
   - Request, storage, transactional outbox, and event flow.
3. **Prerequisites**
   - Node.js 22+, npm, AWS CLI v2, AWS CDK v2, approved AWS profile.
4. **Quick start**
   - Clone, `npm ci`, contract generation, checks, and local static build.
5. **Deploy**
   - Target verification, synth, diff, confirmation boundary, access gate, frontend upload, and smoke test.
6. **Configuration**

   | Setting | Purpose | Secret |
   |---|---|---:|
   | `profile` | Approved AWS named profile | No |
   | `region` | Deployment Region | No |
   | `stackPrefix` | Unique developer or branch stack prefix | No |
   | `owner` | Cost allocation tag | No |
   | `budgetEmail` | Budget notification recipient | No |
   | Cognito IDs in `config.json` | Browser OIDC configuration | No |

7. **API**
   - Link to `contracts/openapi.yaml`.
   - Request, response, error, cursor, and idempotency examples.
8. **Event contract**
   - Link to `contracts/events/order-placed.v1.json`.
   - EventBridge source and detail type.
   - At-least-once delivery and deduplication requirement.
9. **Security notes**
   - No public routes.
   - Cognito authentication and resource ownership.
   - Private S3 origin.
   - Synthetic data stored in DynamoDB.
   - No secrets or tokens in logs.
10. **Testing**
    - Local and deployed test commands.
    - Isolated-stack approval requirement.
11. **Cleanup**
    - Exact destroy command.
    - Explicit warning that prototype data is deleted.
12. **Known limitations**
    - GSI list visibility is eventually consistent.
    - Notifications can receive duplicate events.
    - The system is prototype-tier, not approved for production data.

---

## 10. Git and review package

### Branch

```text
feat/order-intake-service
```

Create it from `main`.

### Commit sequence

```text
chore(project): scaffold TypeScript workspace
docs(architecture): define modules and service boundaries
feat(contracts): define order API and event contracts
feat(orders): add order domain and use cases
feat(orders): add DynamoDB repository and outbox
feat(events): publish OrderPlaced events
feat(web): add authenticated order interface
feat(infra): add serverless AWS infrastructure
test(orders): cover API, events, and infrastructure
docs(readme): add deployment and cleanup guide
```

The contract commit precedes producer and consumer implementation. Generated contract types are committed with that contract change.

### Pull request title

```text
feat(orders): add authenticated serverless order intake
```

### Pull request description

- **Problem:** Stakeholders need an authenticated eight-week order intake prototype.
- **Approach:** Static Next.js, Cognito, API Gateway, Lambda, DynamoDB transactional outbox, and EventBridge.
- **Testing:** Unit, property, contract, CDK, isolated integration, and Playwright checks listed above.
- **Security:** No public API routes, caller-derived ownership, private S3 origin, scoped IAM, and no request-body logging.
- **Notification integration:** `OrderPlaced` v1 is the only shared boundary. The parallel notification service generates its types from that schema.

### Risks

- DynamoDB GSI results are eventually consistent.
- Stream and EventBridge delivery are at least once.
- Cognito stakeholder account provisioning is administrative.
- CloudFront and Cognito callback configuration must be tested after deployment.
- A contract mismatch could block the parallel notification service; contract tests and generated types reduce this risk.
- `DESTROY` cleanup permanently removes all synthetic data.
- Package versions and current AWS behavior must be checked during implementation review because this design was prepared without registry or AWS documentation access.

### Rollback

- CloudFormation automatically rolls back a failed infrastructure deployment.
- For a functional regression, deploy the previous reviewed Git SHA and upload its matching static frontend.
- Keep `OrderPlaced` v1 published during rollback; do not change or remove its existing fields.
- If event publication is faulty, roll back the publisher Lambda while retaining outbox records for replay.
- If the prototype is no longer needed, run the approved destroy script. No production or irreplaceable data is expected.
