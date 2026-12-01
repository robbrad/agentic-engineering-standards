## 1. Architecture and project tier

**Tier: prototype.** The service will run for eight weeks, serve stakeholders, and store only synthetic data. Prototype controls apply: service-managed encryption, isolated integration stacks, `DESTROY` removal policies, tracing, a budget alert, and no production-grade multi-Region or retention requirements.

```mermaid
flowchart LR
    User[Authenticated stakeholder]
    Cognito[Amazon Cognito<br/>Managed login + PKCE]
    CloudFront[CloudFront]
    S3[Private S3 bucket<br/>Next.js static export]
    API[API Gateway REST API<br/>/v1/orders]
    Orders[Orders Lambda]
    Table[DynamoDB<br/>Orders + idempotency]
    Stream[DynamoDB Stream]
    Publisher[Event publisher Lambda]
    Bus[EventBridge custom bus]
    DLQ[SQS failure queue]
    Notification[Notification service<br/>separate agent]

    User -->|HTTPS| CloudFront
    CloudFront --> S3
    User -->|Authorization Code + PKCE| Cognito
    User -->|Access token| API
    API --> Orders
    Orders --> Table
    Table --> Stream
    Stream --> Publisher
    Publisher --> Bus
    Publisher -. failed records .-> DLQ
    Bus --> Notification
```

Decisions:

- Next.js uses `output: 'export'`. CloudFront serves the generated files from a private S3 bucket through origin access control.
- Cognito disables self-sign-up. Administrators invite stakeholder accounts.
- The browser uses Cognito managed login with Authorization Code and PKCE. The app client has no secret.
- API Gateway uses a Cognito authorizer and OAuth scopes:
  - `order-intake/orders.read`
  - `order-intake/orders.write`
- Each Cognito `sub` owns a private order partition. Users cannot submit or query another user's ID.
- A single on-demand DynamoDB table stores orders and idempotency records.
- DynamoDB Streams reliably initiates event publication. This avoids a write-to-DynamoDB/write-to-EventBridge dual-write gap.
- Delivery to EventBridge and downstream consumers is at least once. `eventId` is stable across retries, and consumers must deduplicate it.

---

## 2. Repository tree and module boundaries

```text
.
├── README.md
├── pyproject.toml
├── uv.lock
├── .env.example
├── .gitignore
├── contracts/
│   ├── openapi.yaml
│   └── events/
│       └── order-placed.v1.json
├── docs/
│   ├── structure.md
│   ├── architecture.md
│   └── decisions/
│       ├── 0001-use-dynamodb-stream-for-event-publication.md
│       └── 0002-use-cognito-managed-login.md
├── services/
│   └── orders/
│       └── src/
│           └── order_intake/
│               ├── domain.py
│               ├── application.py
│               ├── errors.py
│               ├── ports.py
│               ├── api_models.py
│               ├── event_models.py
│               ├── adapters/
│               │   └── dynamodb_repository.py
│               └── entrypoints/
│                   ├── api_handler.py
│                   └── stream_handler.py
├── web/
│   ├── app/
│   │   ├── layout.tsx
│   │   └── page.tsx
│   ├── components/
│   │   ├── order-form.tsx
│   │   └── order-list.tsx
│   ├── lib/
│   │   ├── api-client.ts
│   │   ├── auth.ts
│   │   ├── runtime-config.ts
│   │   └── schemas.ts
│   ├── generated/
│   │   └── openapi.ts
│   ├── next.config.ts
│   ├── package.json
│   └── tsconfig.json
├── infra/
│   ├── bin/app.ts
│   ├── lib/
│   │   ├── order-intake-stack.ts
│   │   ├── api-construct.ts
│   │   ├── eventing-construct.ts
│   │   └── website-construct.ts
│   ├── test/order-intake-stack.test.ts
│   ├── cdk.json
│   ├── package.json
│   └── tsconfig.json
├── tests/
│   ├── unit/
│   ├── contract/
│   ├── integration/
│   └── e2e/
└── scripts/
    ├── check.sh
    ├── synth.sh
    ├── diff.sh
    ├── deploy.sh
    ├── deploy-frontend.sh
    ├── test-integration.sh
    ├── test-e2e.sh
    └── destroy.sh
```

`docs/structure.md` defines these boundaries:

| Module | Responsibility and ownership | Allowed dependencies |
|---|---|---|
| `services/orders` | Owns order creation, listing, idempotency, and the Orders table | Python standard library, Pydantic, Powertools, ports, AWS adapter libraries |
| `web` | Authentication UI, order form, and order list | `contracts/openapi.yaml`; never imports backend code |
| `infra` | Cognito, API Gateway, Lambda, DynamoDB, EventBridge, S3, and CloudFront | CDK constructs and deployment configuration |
| `contracts` | Source of truth for HTTP and event interfaces | No application dependencies |
| Notification service | Owned by the parallel agent; subscribes to EventBridge | Event contract only; never imports Orders internals or reads its table |

The notification agent receives `contracts/events/order-placed.v1.json` and an `IEventBus` construct reference. Contract changes occur before either implementation changes.

---

## 3. API contract

The committed source of truth is `contracts/openapi.yaml`.

### Routes

The API Gateway stage is `v1`, producing these external paths:

- `POST /v1/orders`
- `GET /v1/orders`

There is no unversioned alias. Both routes require a valid Cognito access token. CORS preflight `OPTIONS` is the only unauthenticated API operation and exposes no application data.

### Create an order

```http
POST /v1/orders
Authorization: Bearer <access-token>
Idempotency-Key: 01JQ0VJTX45A7Y95RJ8R49HK9E
Content-Type: application/json
```

```json
{
  "customerReference": "SYNTH-CUSTOMER-1042",
  "currency": "USD",
  "items": [
    {
      "sku": "WIDGET-BLUE",
      "quantity": 2,
      "unitPrice": "12.50"
    }
  ]
}
```

Validation:

- `Idempotency-Key`: required, 16–128 printable ASCII characters.
- `customerReference`: 1–64 characters, `^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`.
- `currency`: initially the closed value `USD`.
- `items`: 1–50 entries.
- `sku`: 1–64 characters, `^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`.
- `quantity`: integer from 1 through 100.
- `unitPrice`: decimal string matching `^(0|[1-9][0-9]{0,7})\.[0-9]{2}$`.
- The server calculates totals with Python `Decimal`; clients cannot submit a total.

Successful response, `201 Created`:

```json
{
  "data": {
    "orderId": "31b3a815-9c4c-4a12-88c0-b292dc37ffbc",
    "customerReference": "SYNTH-CUSTOMER-1042",
    "status": "PLACED",
    "currency": "USD",
    "items": [
      {
        "sku": "WIDGET-BLUE",
        "quantity": 2,
        "unitPrice": "12.50",
        "lineTotal": "25.00"
      }
    ],
    "total": "25.00",
    "createdAt": "2026-06-15T14:32:11.918Z"
  },
  "meta": {
    "requestId": "9ba581d6-5032-4a8b-a22c-d84081225c20",
    "timestamp": "2026-06-15T14:32:11.930Z"
  }
}
```

The authenticated user's Cognito `sub` is the owner. It is never accepted from the request body.

### List orders

```http
GET /v1/orders?limit=20&cursor=<opaque-cursor>
Authorization: Bearer <access-token>
```

- `limit` defaults to 20 and must be from 1 through 100.
- Results are newest first.
- Queries use the authenticated user's partition and strongly consistent reads so a newly created order appears immediately.
- `cursor` is a URL-safe Base64 encoding of the validated DynamoDB continuation key. The server rejects cursors whose partition does not match the authenticated user.
- `nextCursor` is absent on the final page.

```json
{
  "data": {
    "orders": [
      {
        "orderId": "31b3a815-9c4c-4a12-88c0-b292dc37ffbc",
        "customerReference": "SYNTH-CUSTOMER-1042",
        "status": "PLACED",
        "currency": "USD",
        "items": [
          {
            "sku": "WIDGET-BLUE",
            "quantity": 2,
            "unitPrice": "12.50",
            "lineTotal": "25.00"
          }
        ],
        "total": "25.00",
        "createdAt": "2026-06-15T14:32:11.918Z"
      }
    ]
  },
  "meta": {
    "requestId": "e5120e6b-d196-4527-96bb-7503a35be8d9",
    "timestamp": "2026-06-15T14:33:01.024Z",
    "nextCursor": "eyJQSyI6IlVTRVIjLi4uIiwiU0siOiJPUkRFUiMuLi4ifQ"
  }
}
```

### Idempotency

The table keys are:

```text
Order:
  PK = USER#<cognito-sub>
  SK = ORDER#<created-at>#<order-id>

Idempotency:
  PK = USER#<cognito-sub>
  SK = IDEMPOTENCY#<sha256-of-key>
```

The server hashes a canonical representation of the request. A DynamoDB transaction writes the order and completed idempotency response atomically.

- First request: creates the order and returns `201`.
- Same user, key, and body within 24 hours: returns the original `201` response and publishes no second event.
- Same user and key with a different body: returns `422 IDEMPOTENCY_KEY_REUSED`.
- A concurrent transaction conflict before a result becomes readable: returns `409 IDEMPOTENCY_REQUEST_IN_PROGRESS`.
- Idempotency records expire after 24 hours through DynamoDB TTL.

### Errors

```json
{
  "error": {
    "code": "VALIDATION_ERROR",
    "message": "The request contains invalid fields.",
    "details": [
      {
        "field": "items[0].quantity",
        "message": "Must be between 1 and 100."
      }
    ]
  },
  "meta": {
    "requestId": "49e477cf-e08a-4f5c-9a63-6f8445986f15",
    "timestamp": "2026-06-15T14:35:24.003Z"
  }
}
```

| Status | Code | Condition |
|---|---|---|
| 400 | `VALIDATION_ERROR` | Invalid JSON, fields, limit, cursor, or missing idempotency key |
| 401 | `UNAUTHORIZED` | Missing, invalid, or expired token |
| 403 | `FORBIDDEN` | Token lacks the route's OAuth scope |
| 409 | `IDEMPOTENCY_REQUEST_IN_PROGRESS` | Concurrent request with the same key |
| 422 | `IDEMPOTENCY_KEY_REUSED` | Same key used with a different body |
| 429 | `RATE_LIMITED` | API Gateway throttle exceeded |
| 500 | `INTERNAL_ERROR` | Unexpected application or dependency failure |

API Gateway gateway responses are configured so authentication, authorization, and throttling failures use the same error envelope. Internal errors never expose stack traces, table keys, or AWS error text.

---

## 4. Event contract

**Location:** `contracts/events/order-placed.v1.json`
**JSON Schema:** draft 2020-12
**EventBridge source:** `order-intake.orders`
**EventBridge detail type:** `OrderPlaced`
**EventBridge detail:** the complete envelope below.

```json
{
  "eventId": "4c78fd4b-12f0-49d7-9852-142ac29be8db",
  "eventType": "OrderPlaced",
  "version": 1,
  "occurredAt": "2026-06-15T14:32:11.918Z",
  "producer": "orders",
  "data": {
    "orderId": "31b3a815-9c4c-4a12-88c0-b292dc37ffbc",
    "ownerId": "b7bd9e8b-49c4-4d5e-8e21-d930749367f6",
    "customerReference": "SYNTH-CUSTOMER-1042",
    "currency": "USD",
    "total": "25.00",
    "itemCount": 2
  }
}
```

The order item stores `eventId` and `occurredAt`, so retries publish the same logical event. The event omits email addresses and access-token claims. The notification service resolves its own recipient or preference data from `ownerId`.

The schema contains this representative value in its top-level `examples` array. Producer tests validate emitted messages against it. Notification consumer tests parse every contract example and deduplicate by `eventId`.

Compatible v1 changes may add optional fields. Removing, renaming, or changing a field requires `order-placed.v2.json` and parallel publication during migration.

---

## 5. Key CDK security and hosting decisions

- Use AWS CDK v2 in TypeScript with strict compiler settings.
- Apply `AwsSolutionsChecks` to the entire app. Each suppression requires a resource-specific written reason.
- Apply `Project`, `Environment`, and `Owner` tags at app scope.
- Use a private S3 bucket with:
  - `BlockPublicAccess.BLOCK_ALL`
  - `enforceSSL: true`
  - S3-managed encryption
  - versioning for frontend rollback
  - `RemovalPolicy.DESTROY`
  - `autoDeleteObjects: true`
- Use `S3BucketOrigin.withOriginAccessControl`; do not use S3 website hosting or an origin access identity.
- Set the CloudFront minimum protocol to TLS 1.2 and redirect HTTP to HTTPS.
- Serve `config.json` with no-cache headers. It contains only public identifiers: API URL, Region, User Pool ID, app client ID, and Cognito domain.
- Disable Cognito self-registration. Use strong password policy, optional MFA for the prototype, account-recovery controls, and an app client without a secret.
- Permit only Authorization Code with PKCE. Do not enable implicit grant.
- Configure exact CORS origins:
  - the deployed CloudFront domain;
  - `http://localhost:3000` only in the development configuration.
- Protect both order methods with the Cognito authorizer and route-specific OAuth scopes.
- Add REST API throttling and a Regional WAF Web ACL with AWS managed common rules and a rate-based rule.
- Use DynamoDB on-demand capacity, service-managed encryption, TTL for idempotency records, and a stream with `NEW_IMAGE`.
- Grant the Orders Lambda access through table `grantReadWriteData`.
- Grant only the stream publisher Lambda `events:PutEvents` on the custom event bus.
- Configure stream filtering for `INSERT` records whose `entityType` is `ORDER`.
- Configure partial batch failure handling, bounded retries, bisect-on-error, and an encrypted SQS on-failure queue.
- Create explicit Lambda log groups with 30-day retention and `DESTROY` removal.
- Enable Lambda and API Gateway tracing and structured Powertools logging.
- Configure SDK connection/read timeouts shorter than Lambda timeouts. Rely on SDK standard retries rather than application retry loops.
- Create an AWS Budget for the primary prototype stack. The deploy operator provides the approved billing-alert address through deployment configuration.
- Export the API URL, event bus ARN, User Pool ID, app client ID, website bucket name, CloudFront domain, and distribution ID as stack outputs.

---

## 6. Application structure, types, and dependency boundaries

The core imports neither boto3 nor Lambda event types.

```python
from dataclasses import dataclass
from decimal import Decimal
from typing import Protocol
from uuid import UUID


@dataclass(frozen=True, slots=True)
class OrderItem:
    sku: str
    quantity: int
    unit_price: Decimal
    line_total: Decimal


@dataclass(frozen=True, slots=True)
class Order:
    order_id: UUID
    owner_id: UUID
    customer_reference: str
    currency: str
    items: tuple[OrderItem, ...]
    total: Decimal
    created_at: str
    event_id: UUID


@dataclass(frozen=True, slots=True)
class IdempotentCreateResult:
    order: Order
    replayed: bool


class OrderRepository(Protocol):
    def create_idempotently(
        self,
        order: Order,
        idempotency_key_hash: str,
        request_hash: str,
    ) -> IdempotentCreateResult: ...

    def list_for_owner(
        self,
        owner_id: UUID,
        limit: int,
        cursor: str | None,
    ) -> OrderPage: ...
```

Responsibilities:

- `domain.py`: immutable order value objects and total calculation.
- `application.py`: create and list use cases; no AWS imports.
- `ports.py`: repository protocol and concrete result types.
- `api_models.py`: Pydantic request/response models and camelCase aliases.
- `event_models.py`: Pydantic event envelope matching the committed schema.
- `dynamodb_repository.py`: DynamoDB item mapping, transactions, consistent queries, and cursor parsing.
- `api_handler.py`: Powertools routing, Cognito claim extraction, boundary validation, and error mapping.
- `stream_handler.py`: parses DynamoDB stream records and sends contract-compliant events to EventBridge.

AWS clients and repositories are created once at module scope in handler modules.

The frontend enables:

```json
{
  "compilerOptions": {
    "strict": true,
    "noUncheckedIndexedAccess": true,
    "noImplicitOverride": true,
    "noFallthroughCasesInSwitch": true
  }
}
```

Frontend boundaries:

- `generated/openapi.ts` contains generated compile-time API types.
- Zod schemas parse runtime configuration and API responses.
- `api-client.ts` is the only module that sends HTTP requests.
- `auth.ts` owns the PKCE session and token retrieval.
- Components receive typed functions and data rather than importing authentication details.
- Modules use named exports. Next.js route entrypoints use default exports only where the framework requires them.

---

## 7. Test plan

### Unit tests

Run locally without AWS credentials:

- Total calculation uses exact decimal arithmetic.
- Invalid item quantities and empty orders fail at boundary parsing.
- Order creation derives the owner from authenticated context.
- Replayed idempotent requests return the original order.
- Reused keys with different hashes raise the expected domain error.
- Pagination cursors round-trip and reject another user's partition.
- Event mapping preserves `eventId`, totals, timestamps, and item counts.
- Frontend API client parses successful and error responses.
- Order form prevents submission before local validation succeeds.

Use fakes for `OrderRepository`. Do not mock DynamoDB in core tests.

### Contract tests

- Validate `contracts/openapi.yaml`.
- Generate TypeScript types and fail CI if the committed output is stale.
- Validate each published `OrderPlaced` event with `order-placed.v1.json`.
- Parse every event schema example through the producer event model.
- The notification agent parses the same examples through its consumer.
- Compare OpenAPI and event schemas against `main` for backward compatibility.

### Integration tests

Run against a uniquely named deployed stack:

- Obtain a real Cognito token for an isolated test user.
- Verify unauthenticated POST and GET are rejected.
- Create an order and assert the `201` response.
- Repeat with the same idempotency key and assert the same order ID.
- Reuse the key with a different body and assert `422`.
- List orders and assert owner isolation and cursor pagination.
- Deploy a test-only EventBridge rule and SQS probe queue, create an order, and poll until the matching `OrderPlaced` event arrives.
- Validate the received event against the committed schema.
- Delete test users, queue messages, and created data during cleanup.

The integration stack never points at a shared or production table.

### End-to-end tests

Playwright covers the release-blocking journey:

1. Sign in through Cognito managed login.
2. Submit a synthetic order.
3. See the created order in the list.
4. Sign out and confirm that order data is no longer available.

The test fixture creates a temporary Cognito user through administrative APIs, holds its generated password only in process memory, and deletes it afterward.

### CDK tests

Use `Template.fromStack` to assert:

- S3 public access is blocked and SSL is enforced.
- CloudFront uses OAC and TLS 1.2.
- Both API methods use the Cognito authorizer and correct scope.
- DynamoDB stream, encryption, TTL, and on-demand billing are enabled.
- Lambda functions have explicit log groups and tracing.
- IAM grants name the table, stream, event bus, and queue rather than `*`.
- Stream failure handling and the encrypted DLQ exist.
- Stateful resource construct IDs remain stable.
- `AwsSolutionsChecks` has no unexplained findings.

---

## 8. Build, synth, diff, deploy, and cleanup

Scripts accept the profile and Region explicitly. `STACK_PREFIX` keeps developer and pull-request stacks isolated.

```bash
PROFILE=example-Admin
REGION=us-east-1
STACK_PREFIX=order-intake-review-example-user
OWNER=example-user
BUDGET_ALERT_EMAIL='<approved-billing-contact>'
```

### Local verification

```bash
./scripts/check.sh
```

`check.sh` runs one-shot commands equivalent to:

```bash
uv sync --frozen
uv run ruff check services/orders tests
uv run ruff format --check services/orders tests
uv run mypy services/orders tests/unit tests/contract
uv run pytest tests/unit tests/contract

npm --prefix web ci
npm --prefix web run lint
npm --prefix web run format:check
npm --prefix web run typecheck
npm --prefix web run test -- --run
npm --prefix web run build

npm --prefix infra ci
npm --prefix infra run lint
npm --prefix infra run format:check
npm --prefix infra run typecheck
npm --prefix infra run test -- --run
```

### Synthesize and review

```bash
./scripts/synth.sh \
  "$PROFILE" "$REGION" "$STACK_PREFIX" "$OWNER" "$BUDGET_ALERT_EMAIL"

./scripts/diff.sh \
  "$PROFILE" "$REGION" "$STACK_PREFIX" "$OWNER" "$BUDGET_ALERT_EMAIL"
```

Review the diff for:

- resource replacement;
- broad IAM permissions;
- new public access;
- WAF, NAT, provisioned capacity, or other cost changes;
- changes to the DynamoDB table or Cognito User Pool.

### Deploy after approval

```bash
./scripts/deploy.sh \
  "$PROFILE" "$REGION" "$STACK_PREFIX" "$OWNER" "$BUDGET_ALERT_EMAIL"

./scripts/deploy-frontend.sh \
  "$PROFILE" "$REGION" "$STACK_PREFIX"
```

`deploy-frontend.sh` reads CloudFormation outputs, writes the public runtime `config.json` into the ignored `web/out/` directory, runs `aws s3 sync --delete`, and invalidates CloudFront with the single path `/*`. Every AWS CLI invocation includes `--profile` and `--region`.

### Deployed checks

```bash
./scripts/test-integration.sh \
  "$PROFILE" "$REGION" "$STACK_PREFIX"

./scripts/test-e2e.sh \
  "$PROFILE" "$REGION" "$STACK_PREFIX"
```

### Cleanup after the eight-week period or a review deployment

```bash
./scripts/destroy.sh \
  "$PROFILE" "$REGION" "$STACK_PREFIX"
```

The destroy script runs CDK destroy, then checks for retained stack resources, log groups, buckets, tables, queues, and snapshots and reports anything left. Prototype data and Cognito users are disposable and are not retained.

---

## 9. README contents

`README.md` contains:

1. **What**
   - Purpose, eight-week prototype lifetime, and synthetic-data restriction.
2. **Architecture**
   - The Mermaid diagram above and the order/event flow.
3. **Project tier**
   - `Tier: prototype`, removal behavior, and non-production limitations.
4. **Prerequisites**
   - Node.js 22+, Python 3.12+, `uv`, AWS CLI v2, CDK v2, and profile `example-Admin`.
5. **Quick start**
   - Install dependencies, run checks, build the static site, and run local frontend tests.
6. **Configuration**
   - `AWS_PROFILE`, `AWS_REGION`, `STACK_PREFIX`, `OWNER`, and `BUDGET_ALERT_EMAIL`.
   - Generated public runtime configuration fields.
   - Lambda variables provisioned by CDK: `TABLE_NAME`, `EVENT_BUS_NAME`, `POWERTOOLS_SERVICE_NAME`, and `LOG_LEVEL`.
7. **API**
   - Authentication flow, OAuth scopes, both endpoint examples, pagination, idempotency, and errors.
8. **Events**
   - Schema path, EventBridge source/detail type, at-least-once semantics, and consumer deduplication.
9. **Security notes**
   - Public surfaces:
     - CloudFront-hosted static assets;
     - Cognito managed login;
     - unauthenticated CORS preflight.
   - No unauthenticated business API routes.
   - Data resides in DynamoDB and contains synthetic values only.
   - Secrets are not stored in the repository or frontend configuration.
10. **Testing**
    - Local, contract, integration, E2E, and CDK commands.
11. **Deploy**
    - Exact synth, diff, deploy, frontend deploy, and output commands.
12. **Cleanup**
    - Destroy command, destructive prototype retention policy, and residual-resource check.
13. **Notification integration**
    - Contract ownership, event bus output, subscription filter, and deduplication requirement.
14. **Known limitations**
    - Single Region, no durable data retention, possible duplicate events, and no production recovery objective.

---

## 10. Git and review package

### Branch

```text
feat/order-intake-service
```

The contract commit must land before the notification agent starts implementation. That agent works from a separate branch and depends only on the committed event schema and event bus interface.

### Commit sequence

```text
chore(project): initialize repository tooling
feat(contracts): define order API and event contracts
docs(architecture): define modules and service boundaries
feat(orders): add order domain and application logic
feat(api): add authenticated order endpoints
feat(events): publish OrderPlaced events from DynamoDB
feat(web): add authenticated order intake interface
feat(infra): provision order intake infrastructure
test(integration): verify deployed order and event flows
docs(readme): document operation and cleanup
```

`feat(contracts)` remains a separate commit so parallel consumers can review and adopt the boundary before implementation.

### Pull request title

```text
feat(order-intake): add authenticated serverless order service
```

### Pull request description

Include:

- **Problem:** Stakeholders need an authenticated, temporary order-intake application using synthetic data.
- **Approach:** Static Next.js, Cognito, API Gateway, Lambda, DynamoDB, DynamoDB Streams, and EventBridge.
- **Testing:** List unit, contract, CDK, deployed integration, and Playwright results.
- **Security review:** Auth scopes, owner partitioning, private S3/OAC, least-privilege IAM, WAF, CORS, and synthetic-data restriction.
- **Cost review:** On-demand services, no VPC or NAT gateway, prototype budget, and eight-week teardown date.
- **CDK diff:** Attach or summarize additions and confirm there are no replacements.

### Risks

- DynamoDB Streams and EventBridge provide at-least-once delivery. The stable `eventId` and consumer deduplication address duplicates.
- The notification implementation can drift if it changes the schema independently. Contract checks and `docs/structure.md` prevent quiet changes.
- Destroying the prototype stack deletes all orders, users, and website versions.
- Cognito redirect or CORS configuration can block browser sign-in if the CloudFront domain is wrong. Integration and E2E tests cover the deployed values.
- Idempotency protection expires after 24 hours; clients must not retry an old request after that period expecting the original result.
- The design is single-Region and has no production recovery objective.

### Rollback

- CloudFormation handles failed infrastructure deployment rollback.
- For application rollback, check out the previous reviewed commit and rerun `deploy.sh`.
- For frontend rollback, build the previous commit, rerun `deploy-frontend.sh`, and invalidate `/*`.
- The table schema has no destructive migration, so the previous Lambda can read existing order items.
- Keep event contract v1 published during rollback. Do not remove or mutate the schema.
- If event publication is faulty, disable the publisher event-source mapping, deploy the prior publisher, then re-enable it. Unprocessed stream records remain available within the DynamoDB Streams retention window.
- Use `destroy.sh` only for final prototype teardown, not routine rollback.
