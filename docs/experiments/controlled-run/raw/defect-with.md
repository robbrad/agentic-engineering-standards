**Assumptions:** `OrderCompleted` already uses the standard v1 envelope with a stable `eventId`. One order permits one charge. The payment provider retains idempotency results longer than the SQS retry window. Production changes go through the existing deployment pipeline.

## 1. Ordered implementation and refactoring sequence

1. **Freeze the public behavior and contract**
   - Commit the current `OrderCompleted` v1 schema and examples if they are not already committed.
   - Add characterization tests for valid messages, successful processing, payment decline, malformed messages, and event payload shape.
   - Do not characterize full-message logging, hand-written retries, or duplicate charging.

2. **Rename without changing behavior**
   - Rename `processor.py` to `order_processor.py`.
   - Update the Lambda handler path, imports, tests, and CDK references.
   - Run characterization tests before any extraction.

3. **Extract seams while preserving behavior**
   - Move message parsing, orchestration, DynamoDB access, payment access, and event creation into separate modules.
   - Define repository and payment protocols because production adapters and test fakes are both real implementations.
   - Construct boto3 clients and adapters once at module scope.
   - Keep the Lambda handler limited to parsing, correlation context, calling the application service, and reporting partial batch failures.

4. **Add the failing duplicate-delivery test**
   - Simulate payment succeeding and the DynamoDB completion write failing.
   - Redeliver the same SQS message.
   - Require one underlying provider charge and one completed order.

5. **Implement durable payment idempotency**
   - Conditionally create a `PAYMENT_PENDING` order record before calling the provider.
   - Store a deterministic payment idempotency key and request fingerprint.
   - Send the same key on every attempt for that order.
   - Treat completed and declined orders as terminal.
   - Reject the same order ID with different payment input.
   - Fail closed for ambiguous legacy records rather than risking a second charge.

6. **Make completion and event creation atomic**
   - In one DynamoDB transaction:
     - change the order from `PAYMENT_PENDING` to `COMPLETED`;
     - store the provider charge reference;
     - create an outbox item containing the unchanged `OrderCompleted` v1 event.
   - Publish outbox inserts through a DynamoDB Stream-triggered Lambda.
   - Use the persisted `eventId` on every publication attempt. EventBridge remains at-least-once, so consumers continue deduplicating on `eventId`.

7. **Remove the whole-operation retry loop**
   - Let SQS redelivery retry the business operation.
   - Enable `ReportBatchItemFailures`.
   - Keep bounded AWS SDK retries in botocore.
   - Make one payment request per Lambda invocation. SQS owns retries after provider timeouts or transient errors.

8. **Add infrastructure, alarms, and documentation**
   - Enable the DynamoDB stream without changing the table construct ID.
   - Add the outbox publisher, failure destination or DLQ, least-privilege grants, tracing, metrics, and alarms.
   - Document provider idempotency retention and legacy-record reconciliation.
   - Complete local, isolated-stack, pre-production, and release verification.

## 2. Before and after module structure

### Before

```text
src/orders/
└── processor.py              # 180-line handler and all dependencies

tests/
└──                         # no order-processing tests
```

### After

```text
src/orders/
├── domain.py                 # order states, value types, domain errors
├── messages.py               # Pydantic SQS boundary models
├── application.py            # process_order orchestration
├── ports.py                  # repository and payment protocols
├── events.py                 # OrderCompleted v1 construction
├── adapters/
│   ├── dynamodb_orders.py    # conditional writes and transactions
│   ├── payment_provider.py   # timeout/error translation/idempotency header
│   └── eventbridge_outbox.py # EventBridge publication
└── handlers/
    ├── order_processor.py    # SQS Lambda boundary
    └── outbox_publisher.py   # DynamoDB Streams Lambda boundary

contracts/events/
└── order-completed.v1.json   # unchanged public contract

tests/
├── unit/
├── property/
├── contract/
├── integration/
└── failure_paths/
```

The CDK construct IDs for the existing queue, table, and order Lambda remain unchanged. Renaming the Python module must not cause an infrastructure replacement.

## 3. Representative implementation decisions

### Boundary and domain types

```python
# messages.py
from decimal import Decimal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, SecretStr
from pydantic.alias_generators import to_camel


class OrderMessage(BaseModel):
    """An order command parsed from one SQS record."""

    model_config = ConfigDict(
        alias_generator=to_camel,
        populate_by_name=True,
        extra="forbid",
        frozen=True,
    )

    event_id: UUID
    order_id: UUID
    amount: Decimal = Field(gt=Decimal("0"), max_digits=18, decimal_places=2)
    currency: str = Field(pattern=r"^[A-Z]{3}$")
    payment_method: SecretStr
```

```python
# domain.py
from dataclasses import dataclass
from decimal import Decimal
from enum import Enum
from uuid import UUID


class OrderStatus(Enum):
    PAYMENT_PENDING = "PAYMENT_PENDING"
    COMPLETED = "COMPLETED"
    PAYMENT_FAILED = "PAYMENT_FAILED"


@dataclass(frozen=True, slots=True)
class OrderCommand:
    event_id: UUID
    order_id: UUID
    amount: Decimal
    currency: str
    payment_method: str


@dataclass(frozen=True, slots=True)
class ChargeReceipt:
    provider_charge_id: str


class OrderProcessingError(Exception):
    """Base exception for order-processing failures."""


class OrderPayloadConflictError(OrderProcessingError):
    """The order ID was reused with different payment input."""


class LegacyOrderRequiresReconciliationError(OrderProcessingError):
    """A legacy order cannot safely be classified as charged or uncharged."""


class PaymentDeclinedError(OrderProcessingError):
    """The provider declined the payment."""


class PaymentTemporarilyUnavailableError(OrderProcessingError):
    """A retryable provider failure occurred."""
```

The payment method is parsed at the boundary but never logged or stored in the order item. DynamoDB stores only its request fingerprint.

### Stable idempotency values

```python
import hashlib
import json
from decimal import Decimal
from uuid import UUID


def payment_idempotency_key(order_id: UUID) -> str:
    return f"order-charge:v1:{order_id}"


def payment_fingerprint(
    *,
    amount: Decimal,
    currency: str,
    payment_method: str,
) -> str:
    canonical_input = json.dumps(
        {
            "amount": format(amount.quantize(Decimal("0.01")), "f"),
            "currency": currency,
            "paymentMethod": payment_method,
        },
        sort_keys=True,
        separators=(",", ":"),
    )
    return hashlib.sha256(canonical_input.encode("utf-8")).hexdigest()
```

The fingerprint prevents an order ID or idempotency key from being reused with different payment details. It is not sent to logs.

### Processing flow

```python
# application.py
class OrderProcessor:
    """Processes one order command with durable payment idempotency."""

    def __init__(
        self,
        orders: OrderRepository,
        payments: PaymentProvider,
        clock: Clock,
    ) -> None:
        self._orders = orders
        self._payments = payments
        self._clock = clock

    def process(self, command: OrderCommand) -> OrderStatus:
        key = payment_idempotency_key(command.order_id)
        fingerprint = payment_fingerprint(
            amount=command.amount,
            currency=command.currency,
            payment_method=command.payment_method,
        )

        order = self._orders.begin_payment(
            command=command,
            payment_idempotency_key=key,
            payment_fingerprint=fingerprint,
        )

        if order.status in {OrderStatus.COMPLETED, OrderStatus.PAYMENT_FAILED}:
            return order.status

        try:
            receipt = self._payments.charge(
                amount=command.amount,
                currency=command.currency,
                payment_method=command.payment_method,
                idempotency_key=key,
            )
        except PaymentDeclinedError as error:
            self._orders.mark_payment_failed(
                order_id=command.order_id,
                reason_code=error.reason_code,
            )
            return OrderStatus.PAYMENT_FAILED

        completed_event = create_order_completed_event(
            event_id=order.completion_event_id,
            command=command,
            provider_charge_id=receipt.provider_charge_id,
            occurred_at=self._clock.now(),
        )

        self._orders.complete_with_outbox_event(
            order_id=command.order_id,
            expected_status=OrderStatus.PAYMENT_PENDING,
            receipt=receipt,
            event=completed_event,
        )
        return OrderStatus.COMPLETED
```

`begin_payment` uses a conditional put. On a condition failure, it performs a consistent read:

- Matching fingerprint and `COMPLETED`: return without calling the provider.
- Matching fingerprint and `PAYMENT_FAILED`: return without calling the provider.
- Matching fingerprint and `PAYMENT_PENDING`: call the provider with the previously stored key.
- Different fingerprint: raise `OrderPayloadConflictError`.
- Legacy record with no reliable payment state: raise `LegacyOrderRequiresReconciliationError`.

If two invocations race while the order is pending, both may call the provider, but both use the same provider idempotency key. The provider performs only one underlying charge. Only one DynamoDB completion transaction can succeed.

### Atomic completion and outbox

The DynamoDB transaction performs:

```text
Update order item:
  condition: status = PAYMENT_PENDING
  set:
    status = COMPLETED
    providerChargeId = <receipt>
    completedAt = <UTC timestamp>

Put outbox item:
  condition: attribute_not_exists(PK)
  values:
    PK = OUTBOX#<eventId>
    eventType = OrderCompleted
    version = 1
    payload = <existing v1 envelope>
    publicationStatus = READY
```

If the transaction loses a race, the adapter performs a consistent read. It treats an already completed matching order as success. Any other state is returned as a retryable processing failure.

The outbox publisher checks every `PutEvents` result entry. It marks the outbox item as published only after EventBridge accepts the event. A crash between those operations may publish the event again, but the event retains the same `eventId`.

### Thin SQS handler and module-scope clients

```python
# handlers/order_processor.py
import os

import boto3
from aws_lambda_powertools import Logger, Metrics, Tracer
from aws_lambda_powertools.utilities.batch import (
    BatchProcessor,
    EventType,
    process_partial_response,
)
from aws_lambda_powertools.utilities.data_classes.sqs_event import SQSRecord
from botocore.config import Config
from pydantic import ValidationError

logger = Logger()
metrics = Metrics(namespace="Orders")
tracer = Tracer()
batch_processor = BatchProcessor(event_type=EventType.SQS)

aws_config = Config(
    connect_timeout=1,
    read_timeout=2,
    retries={"mode": "standard", "max_attempts": 3},
)
dynamodb = boto3.resource("dynamodb", config=aws_config)
orders_table = dynamodb.Table(os.environ["ORDERS_TABLE_NAME"])

order_processor = OrderProcessor(
    orders=DynamoDBOrderRepository(orders_table),
    payments=PaymentProviderClient.from_environment(
        connect_timeout_seconds=1,
        read_timeout_seconds=5,
        max_retries=0,
    ),
    clock=UtcClock(),
)


def process_record(record: SQSRecord) -> None:
    try:
        message = OrderMessage.model_validate_json(record.body)
    except ValidationError as error:
        logger.warning(
            "Order message validation failed",
            extra={
                "sqsMessageId": record.message_id,
                "receiveCount": record.attributes.get(
                    "ApproximateReceiveCount"
                ),
            },
        )
        raise InvalidOrderMessageError() from error

    with logger.append_keys(
        eventId=str(message.event_id),
        orderId=str(message.order_id),
        sqsMessageId=record.message_id,
        receiveCount=record.attributes.get("ApproximateReceiveCount"),
    ):
        outcome = order_processor.process(message.to_command())
        logger.info(
            "Order processing finished",
            extra={"outcome": outcome.value},
        )


@logger.inject_lambda_context(log_event=False)
@tracer.capture_lambda_handler(capture_response=False)
@metrics.log_metrics
def handler(event: dict[str, object], context: object) -> dict[str, object]:
    return process_partial_response(
        event=event,
        record_handler=process_record,
        processor=batch_processor,
        context=context,
    )
```

The Lambda event source mapping opts into `ReportBatchItemFailures`, so one failed record does not replay successful records.

### Error mapping

| Failure | Result |
|---|---|
| Payment declined | Persist `PAYMENT_FAILED`; acknowledge SQS record |
| Existing completed order | No provider call; acknowledge |
| Provider timeout, 429, or 5xx | Fail only that record; SQS redelivers |
| DynamoDB throttle or transient service error | Fail only that record |
| Completion condition race | Consistent read; acknowledge if already completed |
| Reused order ID with different payload | Fail to the source queue DLQ; never charge |
| Ambiguous legacy record | Fail closed to DLQ and raise reconciliation alarm |
| Invalid message | Fail to DLQ without logging its body |
| EventBridge rejected entry | Fail outbox stream record for retry |
| Unexpected exception | Log exception class and correlation fields; fail record |

### Timeout and retry ownership

- **SQS** owns retries of the complete business operation.
- **Payment adapter** makes one request per invocation with explicit connect and read timeouts. It has no internal retry loop.
- **Payment provider** deduplicates repeated requests using `order-charge:v1:<orderId>`.
- **botocore** owns bounded retries for transient AWS failures.
- **DynamoDB Stream** owns outbox publication retries.
- Lambda timeout must exceed payment and DynamoDB timeouts while remaining shorter than the SQS visibility timeout.
- The SQS retention and permitted DLQ replay period must not exceed the provider’s idempotency-key retention. A later replay requires provider reconciliation first.

### Structured logging fields

Allowed fields:

```text
orderId
eventId
sqsMessageId
receiveCount
requestId
lambdaRequestId
traceId
processingVersion
outcome
orderStatus
dependency
dependencyStatus
dependencyLatencyMs
totalLatencyMs
errorType
```

Do not log:

```text
SQS body
payment method or token
full provider request or response
amount unless explicitly approved as non-sensitive
customer details
authorization headers
secret values
```

## 4. Test package

### Characterization tests

Add before refactoring:

- A valid message creates the same externally visible order fields.
- A successful payment produces the existing `OrderCompleted` v1 payload.
- A provider decline does not publish `OrderCompleted`.
- Malformed JSON fails the record.
- Existing event field names, decimal formatting, and timestamp format remain unchanged.
- Freeze time and IDs so payload comparisons are deterministic.

Do not assert that clients are constructed inside the handler or that the old retry loop runs.

### Unit tests

Use plain fakes for repository, payment provider, and clock:

- A new order is charged using `order-charge:v1:<orderId>`.
- A completed order makes no payment call.
- A declined payment is persisted as `PAYMENT_FAILED`.
- A transient provider failure leaves the order pending and propagates.
- Reusing an order ID with different payment input is rejected before charging.
- A completion transaction writes the order and outbox event atomically.
- A completion race returns success when a consistent read finds `COMPLETED`.
- An ambiguous legacy record is never charged.
- One invalid SQS record does not cause successful records in the batch to retry.

The central regression test:

```python
def test_redelivery_after_completion_write_failure_charges_once():
    payments = IdempotentFakePaymentProvider()
    orders = FailFirstCompletionRepository()
    processor = OrderProcessor(orders, payments, FrozenClock())

    with pytest.raises(RepositoryTemporarilyUnavailableError):
        processor.process(build_order_command(order_id=ORDER_ID))

    result = processor.process(build_order_command(order_id=ORDER_ID))

    assert result is OrderStatus.COMPLETED
    assert payments.underlying_charge_count == 1
    assert orders.completed_order_ids == {ORDER_ID}
    assert orders.outbox_event_count == 1
```

### Property-based tests

Use Hypothesis for:

- Equivalent decimal representations produce the same canonical fingerprint.
- JSON object field order does not affect the fingerprint.
- Redelivering any valid command zero or more times produces at most one underlying charge.
- Once an order reaches `COMPLETED` or `PAYMENT_FAILED`, no later transition returns it to `PAYMENT_PENDING`.
- Changing any payment-relevant field changes the request fingerprint.
- Generated provider idempotency keys remain deterministic and within the provider’s documented length and character limits.

Do not claim that a property test proves cryptographic collision resistance.

### Contract tests

- Validate every produced `OrderCompleted` event against `contracts/events/order-completed.v1.json`.
- Feed every schema example through the publisher’s parsing and serialization path.
- Compare fixed characterization fixtures before and after the refactor.
- Verify EventBridge uses the existing source, detail type, version, and envelope.
- Run a JSON Schema backward-compatibility check against the main branch.

### Integration tests

Run against an isolated deployed stack, never production:

- Send one order and assert the DynamoDB order becomes `COMPLETED`.
- Send the identical command twice and verify one provider-sandbox charge.
- Force redelivery after the payment response but before completion, using a controlled test payment endpoint and injected repository fault. Verify one underlying charge.
- Capture EventBridge events in a test queue and validate the event against the committed schema.
- Send one valid and one invalid record in a batch. Verify only the invalid record is retried and eventually reaches the DLQ.
- Verify the Lambda role cannot write unrelated tables or event buses.
- Verify the outbox publisher retries a failed item without changing `eventId`.
- Clean up every order, outbox item, queue message, and provider-sandbox object created by the test.

### Failure-path tests

Use targeted mocks for failures that are difficult to induce safely:

- Payment connect timeout, read timeout, 429, and 5xx.
- Provider authentication or configuration error.
- DynamoDB throttling and transaction cancellation.
- EventBridge response with `FailedEntryCount > 0`.
- Outbox publication succeeds but marking the item published fails.
- Lambda receives malformed JSON or a contract-invalid message.
- Legacy records with missing payment state.
- SQS partial-batch response contains exactly the failed message IDs.

CDK tests must also assert:

- `ReportBatchItemFailures` is enabled.
- The source queue has a bounded redrive policy and DLQ.
- The DynamoDB stream and outbox publisher are connected.
- EventBridge permissions are scoped to the intended bus.
- Log retention, encryption, tracing, and alarms match production policy.
- Existing stateful logical IDs have not changed.

## 5. Contract compatibility treatment

- Keep `contracts/events/order-completed.v1.json` unchanged.
- Publish only v1 during this change.
- Preserve all field names, required fields, decimal representation, event source, detail type, and version.
- Reuse the existing envelope `eventId`; persist it before charging and reuse it for every publication attempt.
- Treat the DynamoDB outbox item as an internal storage format, not a public contract.
- Compare generated events with fixed pre-refactor fixtures and validate them against the committed schema.
- Run the schema compatibility checker against `main`. Any unexpected contract diff blocks release.
- EventBridge delivery remains at-least-once. Consumers continue deduplicating by `eventId`; this change does not promise exactly-once event delivery.

If the checked-in v1 contract does not currently contain `eventId`, do not silently add a required field. Use an internal stable outbox ID for this release and propose an optional additive field as a separate contract-first change.

## 6. Documentation updates

Update:

- **README**
  - Revised order-processing flow.
  - Queue, table, payment provider, outbox, and EventBridge architecture.
  - Required configuration names, excluding secret values.
  - Data classification and stored payment metadata.
  - Test, deploy, verification, and cleanup commands.
  - Public event contract location.

- **Architecture diagram**
  - SQS → order processor → DynamoDB/payment provider.
  - DynamoDB transaction → outbox item.
  - DynamoDB Stream → outbox publisher → EventBridge.
  - Retry and DLQ paths.

- **`docs/structure.md`**
  - Module ownership and dependency direction.
  - Public contract source of truth.
  - Contract and boundary-check commands.

- **ADR**
  - “Durable payment idempotency and transactional outbox.”
  - Explain the crash window, provider-key choice, DynamoDB state machine, at-least-once event delivery, and consumer deduplication.

- **Operations runbook**
  - How to investigate pending and legacy-ambiguous orders.
  - How to reconcile an order against the payment provider.
  - Why operators must not replay an old DLQ message after provider key expiry without reconciliation.
  - Alarm response for pending-order age, DLQ depth, payment errors, and outbox failures.
  - Safe rollback procedure.

- **Security notes**
  - The payment credential remains in Secrets Manager and is fetched at runtime.
  - Message bodies and payment data are excluded from logs and traces.
  - DynamoDB stores provider references and fingerprints, not payment credentials.

## 7. Git and release package

### Branch

```text
fix/order-payment-idempotency
```

### Commit sequence

```text
test(orders): characterize current order processing
refactor(orders): rename processor module
refactor(orders): separate handler core and service adapters
fix(payments): make order charges idempotent
feat(events): persist completed events in transactional outbox
build(infra): wire outbox publishing and partial batch failures
test(orders): cover redelivery contracts and failure paths
docs(orders): document payment recovery and outbox flow
```

The rename commit changes paths and references only. The behavior fix stays separate. There is no contract commit because the public contract does not change.

### Pull request title

```text
fix(orders): prevent duplicate charges after SQS redelivery
```

### Main risks

- The provider’s idempotency retention may be shorter than the allowed replay period.
- Legacy records may not reveal whether the provider already charged the order.
- Mixed old and new Lambda versions during rollout could bypass the new state handling.
- EventBridge can still receive a duplicate event after a publisher crash.
- Enabling a DynamoDB stream adds throughput, operational, and cost considerations.
- A construct ID or handler-path mistake could replace production resources or leave the event source pointing at the old module.

### Rollback

Prefer a forward fix because reverting to the old handler restores the duplicate-charge defect.

If rollback is unavoidable:

1. Stop traffic by disabling the SQS event source mapping through the production pipeline after explicit approval.
2. Wait for active invocations to finish.
3. Reconcile every `PAYMENT_PENDING` and legacy-ambiguous order with the provider.
4. Keep the table, new state fields, and outbox records. They are additive.
5. Roll back the Lambda alias only to a release that still sends the stable payment idempotency key.
6. Verify no pending outbox items are stranded.
7. Re-enable the event source after approval and monitor duplicate-payment and DLQ metrics.

Do not roll back directly to the original non-idempotent implementation while messages remain available for delivery.

## 8. Build, deployment, and verification sequence

No commands are executed as part of this artifact. The release sequence is:

1. **Install and local quality gates**

   ```bash
   uv sync --frozen
   uv run ruff check .
   uv run ruff format --check src tests
   uv run pyright
   uv run pytest tests/unit tests/property tests/contract tests/failure_paths \
     --cov=src/orders --cov-report=term-missing
   ```

   Require at least 80% line coverage for the order-processing core and run mutation testing on the idempotency and state-transition tests.

2. **Infrastructure checks**

   ```bash
   npm --prefix infra ci
   npm --prefix infra run lint
   npm --prefix infra run format:check
   npm --prefix infra run typecheck
   npm --prefix infra test -- --run
   ```

   CDK tests must confirm existing stateful logical IDs.

3. **Synthesis and static review**

   ```bash
   scripts/synth.sh <test-profile> <test-region>
   ```

   Require a clean cdk-nag result. Review the template for IAM scope, stream configuration, DLQs, encryption, log retention, tracing, and alarms.

4. **Diff the isolated test stack**

   ```bash
   scripts/diff.sh <test-profile> <test-region>
   ```

   Stop if the diff replaces the table, queue, existing Lambda, KMS key, or other stateful resource.

5. **Obtain isolated-stack approval**
   - Show the account ID, Region, profile, stack names, exact deploy command, resources created or modified, and expected ongoing cost.
   - Confirm once for integration tests that write to this disposable stack.

6. **Deploy and test the isolated stack**

   ```bash
   scripts/deploy.sh <test-profile> <test-region>
   uv run pytest tests/integration
   ```

   Use real AWS resources and either the provider sandbox or a controlled HTTPS payment test service. Never use real funds or production data.

7. **Pre-production verification**
   - Run the provider sandbox idempotency test.
   - Verify duplicate delivery causes one charge.
   - Verify a simulated completion-write failure is recovered on redelivery.
   - Verify the event payload against the committed v1 schema.
   - Verify partial batch behavior and DLQ redrive.
   - Confirm logs contain correlation fields but no message body or payment data.
   - Confirm alarms and dashboards receive test signals.

8. **Production diff and approval**
   - Resolve the actual production account, Region, profile, and stack from production configuration. Do not use the example sandbox target.
   - Run the production diff through the approved pipeline.
   - Review replacements, IAM changes, stream costs, concurrency, alarms, and rollback steps.
   - Obtain explicit approval naming the production account, Region, stack, release version, and exact pipeline action.

9. **Production deployment**
   - Deploy through the production pipeline.
   - Publish an immutable Lambda version.
   - Shift a small percentage of traffic to the new alias.
   - Do not run destructive migrations or scan production order data.
   - Keep ambiguous legacy orders fail-closed for manual reconciliation.

10. **Post-deployment verification**
    - Submit a synthetic production-safe order using the provider’s non-charging verification mode, if available.
    - Redeliver the same order and confirm the stored provider charge reference is unchanged.
    - Confirm one completed order, one outbox item, and a schema-valid `OrderCompleted` event.
    - Monitor payment calls per order, pending-order age, Lambda errors, throttles, DLQ depth, outbox age, EventBridge failures, and p99 latency.
    - Complete the traffic shift only after the observation window remains clean.
    - If duplicate-charge or ambiguous-state metrics rise, stop the rollout and follow the rollback runbook.
