Assumptions: the SQS message has an immutable `orderId`, the current `OrderCompleted` v1 envelope already has an `eventId`, and the queue is a standard SQS queue. Treat this workload as production despite the repository’s prototype account configuration. Production deployment must use the registered production pipeline, not the configured sandbox profile.

## 1. Ordered implementation and refactoring sequence

1. **Pin down current behavior**
   - Add characterization tests around `processor.handler`.
   - Capture the accepted SQS shape, DynamoDB representation, payment request, `OrderCompleted` envelope, and current error behavior.
   - Add a failing regression test for redelivery after the payment succeeds but before processing completes.

2. **Rename without changing behavior**
   - Rename `processor.py` to `order_processor.py`.
   - Update Lambda handler configuration from `processor.handler` to `order_processor.handler`.
   - Update imports and tests.
   - Run the characterization suite before further changes.

3. **Separate the current responsibilities**
   - Extract Pydantic boundary models.
   - Extract plain order-processing logic with injected repository, payment gateway, and clock.
   - Move DynamoDB, payment HTTP, and EventBridge code into adapters.
   - Construct clients once at module scope.
   - Keep behavior unchanged while extracting.

4. **Introduce durable payment idempotency**
   - Derive a stable payment idempotency key from the merchant scope and immutable order ID.
   - Store that key and a canonical request digest in DynamoDB before calling the provider.
   - Acquire a conditional payment lease so concurrent deliveries do not normally call the provider together.
   - Always reuse the stored key after a timeout, crash, lease expiry, or redelivery.
   - Reject an order ID reused with different payment input before contacting the provider.

5. **Replace direct event publication with a transactional outbox**
   - After a successful charge, use one DynamoDB transaction to:
     - conditionally mark the order completed;
     - store the provider’s payment reference;
     - insert one outbox item containing the unchanged `OrderCompleted` v1 event.
   - Give the outbox item a deterministic key and the event a deterministic UUID derived from `orderId` and event version.
   - Publish outbox inserts through a DynamoDB Streams Lambda.
   - Configure partial batch responses and an on-failure destination.

6. **Handle legacy records safely**
   - Treat legacy records already marked paid or completed as duplicates.
   - Do not automatically charge an existing legacy record whose payment state is ambiguous.
   - Send ambiguous records to reconciliation/DLQ with order identifiers only.
   - Require an authorized reconciliation process before replaying them.

7. **Remove the handwritten retry loop**
   - Let the AWS SDK retry transient DynamoDB and EventBridge failures.
   - Let SQS redelivery retry the workflow.
   - Let the payment provider deduplicate ambiguous payment retries by idempotency key.
   - Do not add another application retry layer.

8. **Add release documentation, infrastructure checks, and deployed tests**
   - Update the module map, architecture diagram, operations runbook, and release procedure.
   - Verify the Lambda event source mappings include `ReportBatchItemFailures`.

The delivery guarantee becomes:

- **Payment:** at-most-one financial charge for a logical order, enforced by the provider’s idempotency key.
- **Order and outbox:** atomic in DynamoDB.
- **EventBridge:** at-least-once. Retries may publish the same deterministic `eventId`, so consumers continue to deduplicate by `eventId`.

## 2. Before and after module structure

### Before

```text
orders/
└── processor.py              # 180-line handler, AWS calls, payment, retries, logging

infra/
└── lib/orders-stack.ts       # handler: orders.processor.handler

tests/
└── none
```

### After

```text
orders/
├── order_processor.py        # thin SQS boundary and module-scope dependencies
├── outbox_publisher.py       # DynamoDB Streams to EventBridge boundary
├── models.py                 # Pydantic SQS and stored-item models
├── domain.py                 # plain process_order operation and domain types
├── errors.py                 # package exception hierarchy
├── settings.py               # startup-validated configuration
└── adapters/
    ├── dynamodb_orders.py    # conditional state changes and transactions
    ├── payment_provider.py   # HTTP adapter and provider error translation
    └── eventbridge_outbox.py # batched EventBridge publication

contracts/
└── events/
    └── order-completed.v1.json   # unchanged public contract

tests/
├── unit/
│   ├── test_process_order.py
│   ├── test_order_state.py
│   └── test_payment_provider.py
├── contract/
│   └── test_order_completed_contract.py
└── integration/
    ├── test_order_redelivery.py
    ├── test_order_failure_windows.py
    └── test_outbox_publication.py

infra/
├── lib/orders-stack.ts
└── test/orders-stack.test.ts
```

## 3. Representative implementation

### Domain types

```python
from dataclasses import dataclass
from datetime import datetime
from decimal import Decimal
from enum import Enum
from typing import Protocol


class ProcessResult(Enum):
    COMPLETED = "completed"
    DUPLICATE = "duplicate"
    PAYMENT_DECLINED = "payment_declined"


@dataclass(frozen=True, slots=True)
class OrderCommand:
    order_id: str
    customer_id: str
    amount: Decimal
    currency: str
    source_event_id: str


@dataclass(frozen=True, slots=True)
class PaymentLease:
    order_id: str
    lease_token: str
    payment_idempotency_key: str
    request_digest: str


@dataclass(frozen=True, slots=True)
class ChargeReceipt:
    payment_reference: str
    provider_request_id: str


class OrderRepository(Protocol):
    def acquire_payment(
        self,
        command: OrderCommand,
        *,
        request_digest: str,
        payment_idempotency_key: str,
        now: datetime,
    ) -> PaymentLease: ...

    def record_completed_with_outbox(
        self,
        lease: PaymentLease,
        receipt: ChargeReceipt,
        event: "OrderCompleted",
    ) -> None: ...

    def record_payment_declined(
        self,
        lease: PaymentLease,
        *,
        reason_code: str,
    ) -> None: ...


class PaymentGateway(Protocol):
    def charge(
        self,
        command: OrderCommand,
        *,
        idempotency_key: str,
    ) -> ChargeReceipt: ...
```

The repository raises specific errors such as:

```python
class OrdersError(Exception):
    """Base exception for order-processing failures."""


class OrderAlreadyCompletedError(OrdersError):
    """The order has already completed successfully."""


class OrderConflictError(OrdersError):
    """The order ID was reused with different payment input."""


class PaymentLeaseHeldError(OrdersError):
    """Another delivery currently owns the payment lease."""


class LegacyOrderRequiresReconciliationError(OrdersError):
    """A legacy order has an ambiguous payment state."""


class PaymentDeclinedError(OrdersError):
    """The provider declined the payment."""


class PaymentUnavailableError(OrdersError):
    """The payment outcome is unknown or the provider is unavailable."""
```

### Core operation

```python
def process_order(
    command: OrderCommand,
    *,
    orders: OrderRepository,
    payments: PaymentGateway,
    clock: Clock,
) -> ProcessResult:
    request_digest = payment_request_digest(command)
    proposed_key = payment_idempotency_key(command.order_id)

    try:
        lease = orders.acquire_payment(
            command,
            request_digest=request_digest,
            payment_idempotency_key=proposed_key,
            now=clock.now(),
        )
    except OrderAlreadyCompletedError:
        return ProcessResult.DUPLICATE

    try:
        receipt = payments.charge(
            command,
            idempotency_key=lease.payment_idempotency_key,
        )
    except PaymentDeclinedError as error:
        orders.record_payment_declined(lease, reason_code=error.reason_code)
        return ProcessResult.PAYMENT_DECLINED

    event = build_order_completed(
        command,
        receipt,
        occurred_at=clock.now(),
    )
    orders.record_completed_with_outbox(lease, receipt, event)
    return ProcessResult.COMPLETED
```

`PaymentUnavailableError`, `PaymentLeaseHeldError`, DynamoDB errors, and unexpected failures propagate so Powertools reports only that SQS record as failed.

If the payment succeeds but the DynamoDB transaction fails, the next delivery calls the provider with the same stored key. The provider returns the original charge result instead of making another charge.

### Idempotency records and transitions

The order item stores:

```text
PK                       ORDER#<orderId>
entityType               ORDER
state                    PAYMENT_IN_PROGRESS | COMPLETED | PAYMENT_DECLINED
requestDigest            SHA-256 of canonical payment input
paymentIdempotencyKey    stable, persisted provider key
leaseToken               random token for the current attempt
leaseExpiresAt           epoch seconds
paymentReference         present after successful charge
completedAt              stable completion time
```

The payment key is bounded and contains no customer data:

```python
def payment_idempotency_key(order_id: str) -> str:
    source = f"orders:charge:v1:{settings.merchant_scope}:{order_id}"
    return hashlib.sha256(source.encode("utf-8")).hexdigest()
```

The repository persists the key during initial acquisition and always returns the stored value afterward. A configuration change therefore cannot change the key for an in-flight order.

The completion transaction conditionally checks the lease token and request digest, updates the order, and inserts:

```text
PK             OUTBOX#<deterministic-event-id>
entityType     OUTBOX
eventType      OrderCompleted
version        1
payload        complete existing v1 envelope
```

### Handler boundary

```python
logger = Logger(service="orders")
tracer = Tracer(service="orders")
metrics = Metrics(namespace="Orders")

aws_config = Config(
    connect_timeout=1,
    read_timeout=3,
    retries={"mode": "standard", "total_max_attempts": 3},
)

dynamodb = boto3.resource("dynamodb", config=aws_config)
orders = DynamoDbOrderRepository(
    dynamodb.Table(settings.orders_table_name),
)
payments = PaymentProvider(
    endpoint=settings.payment_endpoint,
    credential_secret_arn=settings.payment_credential_secret_arn,
    connect_timeout_seconds=2,
    read_timeout_seconds=8,
)

batch_processor = BatchProcessor(event_type=EventType.SQS)


def process_record(record: SQSRecord) -> None:
    try:
        envelope = OrderEnvelope.model_validate_json(record.body)
    except ValidationError as error:
        raise InvalidOrderMessageError(record.message_id) from error

    with logger.append_keys(
        messageId=record.message_id,
        eventId=envelope.event_id,
        orderId=envelope.data.order_id,
        receiveCount=record.attributes.approximate_receive_count,
    ):
        result = process_order(
            envelope.to_command(),
            orders=orders,
            payments=payments,
            clock=SystemClock(),
        )
        logger.info("Order message processed", outcome=result.value)


@logger.inject_lambda_context(clear_state=True)
@tracer.capture_lambda_handler(capture_response=False)
@metrics.log_metrics
def handler(
    event: dict[str, object],
    context: LambdaContext,
) -> dict[str, list[dict[str, str]]]:
    return process_partial_response(
        event=event,
        record_handler=process_record,
        processor=batch_processor,
        context=context,
    )
```

The handler never logs `record.body`, customer details, payment credentials, tokens, or the provider idempotency key.

### Error mapping

| Condition | State/action | SQS result |
|---|---|---|
| Existing completed order, same digest | No external calls | Acknowledge as duplicate |
| Same order ID, different digest | No payment call; conflict log/metric | Fail to DLQ |
| Active payment lease | No payment call | Retry |
| Expired lease | Acquire new lease; reuse stored provider key | Continue |
| Payment declined | Persist terminal decline | Acknowledge |
| Payment timeout or unknown response | Leave state retryable | Retry with same key |
| DynamoDB failure before payment | No payment call | Retry |
| DynamoDB failure after payment | Provider result recovered with same key | Retry |
| Malformed message | No external calls | Retry to DLQ |
| Ambiguous legacy order | No payment call | Fail to reconciliation/DLQ |
| EventBridge partial failure | Return failed stream record only | Stream retry |

### Timeout and retry ownership

- Payment HTTP client: 2-second connect and 8-second read timeout.
- DynamoDB/EventBridge clients: 1-second connect, 3-second read, standard SDK retries, three total attempts.
- Order Lambda: initially 30 seconds, then tune from measured latency.
- SQS visibility timeout: at least six times the Lambda timeout, initially 180 seconds.
- Payment lease: longer than the Lambda timeout but shorter than SQS visibility, initially 60 seconds.
- No handwritten retry loops.
- SQS retries the order workflow.
- DynamoDB Streams retries outbox publication.
- The payment provider owns charge deduplication.
- EventBridge delivery remains at-least-once.

### Structured logging fields

Each record produces one summary entry containing:

```text
service
awsRequestId
messageId
eventId
orderId
receiveCount
outcome
duplicate
orderState
paymentStatus
paymentProviderRequestId
dynamodbLatencyMs
paymentLatencyMs
totalLatencyMs
```

The payment provider request ID may be logged only if it contains no token or customer information. Errors include an error class and safe reason code, not response bodies.

## 4. Test package

### Characterization tests

Before extraction or rename:

- A valid message creates the currently expected order fields.
- A successful payment emits an `OrderCompleted` event with the current v1 shape.
- A payment decline does not emit `OrderCompleted`.
- Existing response and batch-failure shapes are preserved.
- The module rename changes only the handler import path.

The temporary characterization seams may patch existing factories because the original code constructs clients internally. Remove those patches after dependency extraction.

### Unit tests

Plain domain tests use an in-memory repository and an idempotent fake payment provider:

- A new order is charged and completed.
- A completed duplicate does not call the payment adapter.
- Concurrent duplicate acquisition returns `PaymentLeaseHeldError`.
- A stale lease can be reacquired and retains the original payment key.
- Reusing an order ID with a different amount or currency is rejected before payment.
- A provider timeout propagates for SQS retry.
- A payment decline becomes a terminal state.
- A transaction failure after successful payment is safe on redelivery.
- A legacy completed record is treated as a duplicate.
- An ambiguous legacy record is never charged.
- The outbox event ID and `occurredAt` remain stable after replay.

Each test has one Act and uses Arrange, Act, Assert spacing.

### Property-based tests

Use Hypothesis for state-transition invariants:

- For any sequence of delivery, timeout, crash, and redelivery actions, the fake provider records no more than one financial charge for an order.
- Identical logical payment input always produces the same digest.
- A change to amount, currency, customer, or order ID changes the digest.
- An order can move to `COMPLETED` only with a payment reference and an outbox item.
- At most one outbox item exists for a logical order.
- Every published replay has the same `eventId` and payload.
- Lease ownership prevents an old attempt from completing after another attempt acquires the lease.

### Contract tests

- Build `OrderCompleted` through the production serializer and validate it against `contracts/events/order-completed.v1.json`.
- Feed every schema example through the outbox publisher’s parser.
- Assert exact `eventType`, version, producer, camelCase fields, decimal money representation, and UTC timestamp format.
- Verify additional fields are tolerated by consumers.
- Run backward-compatibility comparison against the schema on `main`.

### Integration tests

Deploy an isolated stack with real SQS, DynamoDB, DynamoDB Streams, EventBridge, IAM, and Lambda resources. Use a controlled payment test endpoint that records provider idempotency keys.

- Send the same SQS message twice and assert one financial charge, one completed order, and one logical outbox event.
- Make the payment endpoint charge and then time out. Assert redelivery reuses the key and does not create another charge.
- Inject a DynamoDB failure after payment. Assert replay completes safely.
- Verify an EventBridge target receives the existing v1 event.
- Force one outbox publication failure and prove only the failed stream record is retried.
- Verify a malformed message reaches the DLQ after the configured receive count.
- Verify IAM permits the required table, stream, secret, and event bus operations and nothing broader.

The tests clean up their orders and messages. Running them requires one approval for the isolated stack per session.

### Failure-path and infrastructure tests

Use targeted mocks for hard-to-trigger failures:

- Payment connect timeout, read timeout, 429, 5xx, decline, and malformed response.
- DynamoDB conditional failure, throttling, and transaction cancellation.
- EventBridge per-entry failure and throttling.
- Secret retrieval failure.
- An old lease token attempting to complete an order.
- CDK assertions for:
  - `ReportBatchItemFailures`;
  - stream on-failure destination;
  - explicit log retention;
  - tracing;
  - least-privilege IAM;
  - no table replacement or public resource;
  - encrypted SQS queues and DLQs;
  - cdk-nag compliance.

## 5. Contract compatibility treatment

`OrderCompleted` remains version 1. Do not rename, remove, retype, or make optional any existing field. Keep its EventBridge `source`, `detail-type`, and `detail` envelope unchanged.

No public contract commit is required because the schema does not change. The implementation changes how the event is delivered, not its public representation.

The existing `eventId` becomes deterministic for one logical order completion. This remains compatible with its UUID and uniqueness requirements and lets consumers deduplicate publication retries. `occurredAt` is generated once when the completion transaction is prepared and stored in the outbox, rather than regenerated during each publication attempt.

CI must compare the checked-out schema with `main` and fail if the change is breaking. Producer and consumer contract tests must both use the committed schema.

## 6. Documentation updates

- **README**
  - Describe SQS, DynamoDB, payment provider, outbox, and EventBridge flow.
  - State that EventBridge delivery is at-least-once.
  - Document required environment variables, including only the payment secret ARN.
  - Document DLQs and deliberately public endpoints, if any.

- **Architecture diagram**
  - Show SQS → order Lambda → DynamoDB transaction.
  - Show payment Lambda call → external provider with idempotency key.
  - Show DynamoDB Stream → outbox publisher → EventBridge.
  - Label retry and DLQ paths.

- **`docs/structure.md`**
  - Record module responsibilities, owned data, contracts, and allowed dependencies.

- **ADR**
  - Add “Transactional outbox and provider idempotency for order completion.”
  - Record the at-least-once EventBridge consequence.

- **Operations runbook**
  - Explain lease expiry, SQS and stream replay, DLQ handling, and safe replay.
  - Document legacy ambiguous-order reconciliation.
  - State that operators must never invent a new payment key during replay.
  - Include metrics and alarms for payment failures, lease contention, DLQ depth, outbox publication failures, and order-processing latency.

## 7. Git and release package

### Branch

```text
fix/order-payment-idempotency
```

### Commits

1. `test(orders): characterize current processor behavior`
2. `refactor(orders): rename processor module`
3. `refactor(orders): separate domain and service adapters`
4. `fix(orders): make payment completion idempotent`
5. `feat(orders): publish completions through an outbox`
6. `test(orders): cover redelivery and failure windows`
7. `docs(orders): document payment recovery and outbox flow`

The rename commit contains only the file rename, import changes, and Lambda handler-path update. Public contracts are not changed.

### Pull request title

```text
fix(orders): prevent duplicate charges after SQS redelivery
```

### Main risks

- Existing records may have an ambiguous payment state.
- A table stream or event source mapping could be misconfigured.
- EventBridge may deliver the same deterministic event more than once.
- Payment provider idempotency retention may be shorter than SQS/DLQ replay retention.
- Updating the handler module path incorrectly would prevent Lambda initialization.
- Running old and new queue consumers concurrently could allow the old code to charge without the stable key.

Mitigations include fail-closed legacy handling, deployed integration tests, contract tests, a provider-retention check, CDK assertions, DLQs, and a quiesced production cutover.

### Rollback

Do not roll the active queue consumer directly back to the defective version.

If the release fails:

1. Disable the SQS event source mapping through the production pipeline.
2. Allow in-flight invocations to finish.
3. Leave DynamoDB records and outbox items intact.
4. Disable the new stream publisher only if it is the failing component.
5. Deploy a corrected forward fix or roll back code while keeping the queue paused.
6. Resume processing only when the active version preserves the stored payment idempotency key.

The schema additions are backward compatible and require no destructive database rollback.

## 8. Build, approval, deployment, and verification sequence

1. Run local Python checks:

   ```text
   .venv/bin/ruff format --check <changed-python-files>
   .venv/bin/ruff check <changed-python-files-and-tests>
   .venv/bin/mypy orders tests
   .venv/bin/pytest tests/unit tests/contract
   .venv/bin/pytest tests/unit --cov=orders --cov-fail-under=80
   ```

2. Run targeted mutation testing for `process_order` and payment state transitions.

3. Run infrastructure checks:

   ```text
   npm run lint
   npm run typecheck
   npm test -- --run
   npx cdk synth --profile example-Admin --region us-east-1
   scripts/diff.sh example-Admin us-east-1
   ```

   Review the diff for table replacement, stream changes, IAM expansion, new queues, log retention, and recurring cost. The production diff must use the production pipeline’s registered account and Region, not `example-Admin`.

4. Before deploying an isolated integration stack:
   - Show its account, Region, stack name, resources, exact deploy command, and expected cost.
   - Run STS identity verification.
   - Obtain one approval for deployment and test writes to that stack.

5. Deploy the isolated stack and run integration tests. Do not deploy if contract, cdk-nag, redelivery, timeout-after-charge, or partial-batch tests fail.

6. Merge through the protected branch after review. Build one immutable artifact and promote that artifact.

7. Before production deployment:
   - Review `cdk diff`.
   - Confirm no stateful resource replacement.
   - Confirm the payment provider retains idempotency keys longer than the maximum message and DLQ replay window.
   - Reconcile or explicitly quarantine ambiguous legacy records. Reading production records requires separate authorization.
   - Obtain production approval through the normal pipeline.

8. Use a quiesced cutover rather than a weighted queue-consumer canary:
   - Disable the SQS event source mapping through the pipeline.
   - Wait at least the old Lambda timeout and verify no old invocations remain.
   - Deploy the renamed handler, state logic, stream, outbox publisher, IAM, alarms, and DLQs.
   - Run configuration and initialization checks.
   - Re-enable the SQS mapping.

9. Verify:
   - Lambda initialization has no import or configuration errors.
   - SQS age and depth begin falling.
   - Completed orders have one stored payment key, payment reference, and outbox item.
   - EventBridge receives a schema-valid v1 event.
   - No full payloads or payment data appear in logs.
   - Payment, Lambda error, lease-contention, outbox failure, and DLQ alarms remain healthy.
   - In an approved non-production stage, redeliver the same message and repeat the timeout-after-charge test.
   - If the provider supports a non-settling production test instrument, run one separately approved production canary and redelivery. Otherwise, do not create a real charge solely for verification.
