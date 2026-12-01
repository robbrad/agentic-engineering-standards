## 1. Ordered implementation and refactoring sequence

Assumptions:

- `orderId` identifies one payable order. Reusing it with different payment details is invalid.
- `OrderCompleted` already has an `eventId`. Its format and payload remain unchanged.
- The payment provider retains idempotency keys for at least the SQS retention period plus the supported DLQ replay window. Verify this before release.

Sequence:

1. **Add characterization tests around `processor.py`.**
   - Capture valid-message behavior, DynamoDB representation, payment request, and exact `OrderCompleted` JSON.
   - Do not characterize full-message logging or the handwritten retry loop as desired behavior.
   - Add a failing regression test showing that redelivery can produce two charges.

2. **Rename the module without changing behavior.**
   - Rename `processor.py` to `order_processor.py`.
   - Update imports, Lambda handler configuration, CDK asset references, and tests.
   - Run tests and `cdk synth` before further refactoring.

3. **Extract the plain workflow from AWS and HTTP adapters.**
   - Move parsing and composition to `order_processor.py`.
   - Put state transitions and payment decisions in `workflow.py`.
   - Put DynamoDB and payment-provider calls in adapters.
   - Construct clients once at module initialization.
   - Keep the characterization suite green.

4. **Introduce durable order idempotency.**
   - Write a `PAYMENT_PENDING` order conditionally before calling the provider.
   - Store a canonical request fingerprint. Reject the same `orderId` with different payment data.
   - Derive a stable provider idempotency key from `orderId`.
   - On redelivery, resume from persisted state rather than starting again.
   - Map legacy records conservatively. A legacy record known to be completed is treated as completed; an ambiguous record is quarantined for reconciliation and is never charged automatically.

5. **Replace direct EventBridge publication with a transactional outbox.**
   - After payment approval, atomically update the order to `COMPLETED` and insert one outbox item.
   - A DynamoDB Streams Lambda publishes the outbox item to EventBridge.
   - Use a deterministic `eventId` for the logical completion event.
   - EventBridge remains at-least-once. Consumers continue deduplicating by `eventId`.

6. **Remove the whole-operation retry loop.**
   - SQS redelivery owns workflow retries.
   - The payment call has no application retry loop. A timeout causes SQS redelivery with the same provider key.
   - AWS SDK retries apply only to the individual DynamoDB or EventBridge API call.

7. **Add partial batch handling, failure classification, structured logs, metrics, alarms, documentation, and release checks.**

---

## 2. Before and after module structure

### Before

```text
src/orders/
└── processor.py                    # 180-line handler and all dependencies

infra/
└── lib/orders-stack.ts

tests/
└── (none)
```

### After

```text
src/orders/
├── order_processor.py              # SQS boundary and composition root
├── workflow.py                     # Plain order-processing state machine
├── domain.py                       # Commands, states, outcomes, errors
├── dynamodb_order_repository.py    # Order state and transactional outbox
├── payment_provider.py             # Provider adapter and timeout mapping
└── outbox_publisher.py             # DynamoDB Stream to EventBridge

contracts/events/
└── order-completed.v1.json         # Unchanged public schema

tests/
├── unit/
│   ├── test_order_processor.py
│   ├── test_order_workflow.py
│   └── test_outbox_publisher.py
├── property/
│   └── test_order_idempotency.py
├── contract/
│   └── test_order_completed_contract.py
└── integration/
    └── test_order_processing.py
```

The rename happens before extraction, so reviewers can distinguish the requested structural cleanup from the defect fix.

---

## 3. Representative implementation

### Domain boundary and states

The fields in `OrderMessage` must mirror the existing message contract; these names illustrate the boundary.

```python
from dataclasses import dataclass
from decimal import Decimal
from enum import StrEnum
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field


class OrderMessage(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)

    event_id: UUID = Field(alias="eventId")
    order_id: str = Field(alias="orderId", min_length=1, max_length=128)
    amount: Decimal = Field(gt=0, max_digits=18, decimal_places=2)
    currency: str = Field(min_length=3, max_length=3)
    payment_method_ref: str = Field(
        alias="paymentMethodRef",
        min_length=1,
        max_length=256,
    )


class OrderStatus(StrEnum):
    PAYMENT_PENDING = "PAYMENT_PENDING"
    PAYMENT_FAILED = "PAYMENT_FAILED"
    COMPLETED = "COMPLETED"


@dataclass(frozen=True, slots=True)
class PaymentPending:
    kind: Literal["payment_pending"]
    order_id: str
    request_fingerprint: str


@dataclass(frozen=True, slots=True)
class PaymentFailed:
    kind: Literal["payment_failed"]
    order_id: str
    reason_code: str


@dataclass(frozen=True, slots=True)
class Completed:
    kind: Literal["completed"]
    order_id: str
    payment_reference: str
    completed_event_id: UUID


OrderState = PaymentPending | PaymentFailed | Completed
```

The request fingerprint is a SHA-256 hash of canonical payment-relevant fields, including normalized amount, currency, and payment method reference. It excludes delivery metadata such as the SQS message ID.

The provider key is stable and versioned:

```python
def payment_idempotency_key(order_id: str) -> str:
    digest = sha256(order_id.encode("utf-8")).hexdigest()
    return f"order-payment-v1-{digest}"
```

### Workflow

```python
class OrderWorkflow:
    def __init__(
        self,
        repository: OrderRepository,
        payments: PaymentGateway,
    ) -> None:
        self._repository = repository
        self._payments = payments

    def process(self, command: OrderMessage) -> ProcessingOutcome:
        fingerprint = payment_request_fingerprint(command)
        state = self._repository.get_or_create_pending(command, fingerprint)

        if isinstance(state, Completed):
            return AlreadyCompleted(order_id=command.order_id)

        if isinstance(state, PaymentFailed):
            return AlreadyFailed(order_id=command.order_id)

        payment = self._payments.charge(
            amount=command.amount,
            currency=command.currency,
            payment_method_ref=command.payment_method_ref,
            idempotency_key=payment_idempotency_key(command.order_id),
        )

        if isinstance(payment, PaymentDeclined):
            self._repository.record_decline(
                order_id=command.order_id,
                request_fingerprint=fingerprint,
                reason_code=payment.reason_code,
            )
            return Declined(order_id=command.order_id)

        event = build_order_completed_event(
            command=command,
            payment_reference=payment.payment_reference,
            # UUIDv5 namespace is a committed constant.
            event_id=completed_event_id(command.order_id),
        )

        return self._repository.complete_with_outbox(
            command=command,
            request_fingerprint=fingerprint,
            payment=payment,
            event=event,
        )
```

`complete_with_outbox` uses one DynamoDB transaction:

- Condition-check the order is `PAYMENT_PENDING` and has the same fingerprint.
- Update it to `COMPLETED`, storing the provider payment reference.
- Put `OUTBOX#<eventId>` with `attribute_not_exists(PK)`.

If another invocation won the transaction, the repository reloads the order once and returns its durable state. It does not rerun a general retry loop.

A crash after the provider accepts the charge but before the DynamoDB transaction is safe: redelivery calls the provider with the same idempotency key, receives the original result, and retries the transaction.

### Handler boundary

```python
import boto3
from aws_lambda_powertools import Logger
from aws_lambda_powertools.utilities.batch import (
    BatchProcessor,
    EventType,
    process_partial_response,
)
from aws_lambda_powertools.utilities.data_classes.sqs_event import SQSRecord
from botocore.config import Config

logger = Logger(service="orders")

aws_config = Config(
    connect_timeout=1,
    read_timeout=2,
    retries={"mode": "standard", "max_attempts": 3},
)

dynamodb = boto3.resource("dynamodb", config=aws_config)
repository = DynamoDBOrderRepository(dynamodb.Table(settings.table_name))
payment_gateway = ProviderPaymentGateway(
    endpoint=settings.payment_endpoint,
    credential_secret_id=settings.payment_secret_id,
    connect_timeout_seconds=1,
    read_timeout_seconds=5,
    retries=0,
)
workflow = OrderWorkflow(repository, payment_gateway)
batch_processor = BatchProcessor(event_type=EventType.SQS)


def process_record(record: SQSRecord) -> None:
    command = OrderMessage.model_validate_json(record.body)
    outcome = workflow.process(command)

    logger.info(
        "Order message processed",
        extra={
            "orderId": command.order_id,
            "commandEventId": str(command.event_id),
            "sqsMessageId": record.message_id,
            "receiveCount": record.attributes.get(
                "ApproximateReceiveCount",
                "unknown",
            ),
            "outcome": outcome.kind,
        },
    )


def handler(event: dict[str, object], context: object) -> dict[str, object]:
    return process_partial_response(
        event=event,
        record_handler=process_record,
        processor=batch_processor,
        context=context,
    )
```

Environment configuration is parsed at cold start with Pydantic settings. Provider credentials come from Secrets Manager and are never logged.

### Error mapping

| Failure | Handling |
|---|---|
| Invalid message schema | Mark record failed; SQS moves it to the DLQ after `maxReceiveCount` |
| Existing `orderId` with a different fingerprint | Fail closed and send to the DLQ; never charge |
| Provider decline | Persist `PAYMENT_FAILED`, acknowledge the message |
| Provider timeout, 429, or 5xx | Raise a retryable adapter error; SQS redelivers with the same key |
| Provider 4xx configuration/authentication error | Fail the record and alarm; do not retry in code |
| DynamoDB throttling or transient error | Let the SDK retry the individual call, then fail the SQS record |
| Conditional-write conflict | Reload durable state once and return that result |
| EventBridge entry failure | Fail only the corresponding stream record |
| Unexpected exception | Propagate to the batch processor; do not swallow it |

### Timeout and retry ownership

- Payment HTTP timeout: representative starting values of 1 second connect and 5 seconds read, adjusted from measured provider latency.
- Lambda timeout: 20 seconds, shorter than the SQS visibility timeout.
- SQS visibility timeout: at least 120 seconds for a 20-second Lambda, plus any configured batch window.
- No handwritten retry loops.
- SQS retries order processing.
- DynamoDB Streams retries outbox publication.
- The payment provider key resolves ambiguous payment timeouts.
- Configure a DLQ and alarm for both the SQS consumer and outbox publisher.

### Structured logging

Include:

- `orderId`
- `commandEventId`
- `sqsMessageId`
- `receiveCount`
- `orderStateBefore`
- `orderStateAfter`
- `outcome`
- `providerStatusCategory`
- `providerRequestId`, if non-sensitive
- `eventId`
- `requestId` and trace ID
- Dependency name, latency, and success/failure

Do not log:

- The complete SQS body
- Payment method references
- Customer information
- Secrets or authorization headers
- Complete provider responses

---

## 4. Test package

### Characterization tests

Before refactoring:

- A valid message writes the currently supported order fields.
- A successful payment produces the exact existing `OrderCompleted` shape.
- Existing validation and expected failure behavior are recorded.
- The CDK handler points to the renamed `orders.order_processor.handler` after the rename.

The duplicate-delivery regression test is written before the fix and initially fails.

### Unit tests with fakes

Use a fake repository and an idempotent fake payment provider, without AWS imports.

- A new order is recorded before the payment call.
- A successful charge produces one completed order and one outbox item.
- A completed order redelivery does not call the payment provider.
- A crash after provider acceptance and before DynamoDB completion reuses the same key and produces one actual charge.
- Concurrent delivery uses one provider key and one outbox item.
- The same `orderId` with different payment data fails closed.
- A decline is stored and is not retried.
- Provider timeout and throttling errors are classified as retryable.
- A legacy completed record is not charged.
- A legacy ambiguous record is quarantined.
- The handler reports only failed SQS records.
- Logs contain identifiers and outcome but not the message body or payment method.
- The outbox publisher checks `FailedEntryCount` and entry-level EventBridge errors.
- A previously published outbox item is skipped.

### Property tests

Use Hypothesis stateful or sequence-based tests:

- For any positive number of deliveries, the provider sees one idempotency key and records at most one charge.
- For failures inserted before or after each durable transition, a successful recovery yields one completed order and one outbox item.
- Canonical serialization gives the same fingerprint for semantically equivalent messages.
- Changing any payment-relevant field changes the fingerprint.
- The deterministic completion event ID is stable for one order and differs across order IDs.

### Contract tests

- Build the produced `OrderCompleted` envelope and validate it against `contracts/events/order-completed.v1.json`.
- Feed every schema example through the event consumer parser.
- Verify EventBridge `source`, `detail-type`, version, and detail envelope.
- Compare the schema against `main` with a JSON Schema compatibility check.

### Integration tests

Run against an isolated production-like test stack and payment-provider sandbox:

1. Send the same order message twice.
2. Assert one provider charge exists for the stable key.
3. Assert one completed DynamoDB order and one outbox item exist.
4. Capture EventBridge output and assert the expected logical `eventId`.
5. Redrive the message and verify the charge count remains one.
6. Clean up created records.

A second test forces an ambiguous provider timeout after acceptance and verifies that redelivery returns the original charge.

### Failure-path tests

Use narrow mocks or SDK stubs for failures that are difficult to trigger:

- DynamoDB transaction cancellation and throttling.
- Payment timeout, 429, 500, decline, and invalid credentials.
- EventBridge partial failure without an exception.
- Stream record redelivery after publication.
- DLQ behavior for invalid and conflicting messages.

---

## 5. Contract compatibility treatment

The public `OrderCompleted` schema and EventBridge routing metadata do not change.

The implementation changes `eventId` generation from per-attempt randomness, if currently random, to a deterministic UUIDv5 for the logical order completion. This preserves the field’s type and format while allowing consumers to deduplicate repeated EventBridge delivery.

Release gates:

- No required field is added, removed, renamed, or retyped.
- Existing examples continue to validate.
- New producer output validates against the committed v1 schema.
- Compatibility comparison against `main` passes.
- Event consumers continue treating unknown optional fields tolerantly.
- Do not introduce a v2 contract for this defect.

The outbox item is internal persistence, not a public event contract.

---

## 6. Documentation updates

Update:

- **README architecture:** SQS → order processor → payment provider → DynamoDB transaction/outbox → stream publisher → EventBridge.
- **Security notes:** message bodies and payment references are not logged; provider credentials come from Secrets Manager.
- **Configuration table:** table name, event bus name, payment endpoint, secret ID, timeout values, and log level.
- **Architecture diagram:** include both DLQs and the transactional boundary.
- **Operations runbook:**
  - Reconcile a provider charge with an incomplete order.
  - Replay a DLQ safely.
  - Inspect and replay stuck outbox items.
  - Handle legacy ambiguous records.
  - Confirm the provider’s idempotency retention period.
- **ADR:** record the deterministic provider key and transactional-outbox decision, including at-least-once event delivery.
- **`docs/structure.md`:** record module ownership, the public event contract, and dependency rules.
- **Alerts:** document order-consumer DLQ depth, outbox DLQ depth, payment failures, ambiguous records, and outbox age.

---

## 7. Git and release package

### Branch

```text
fix/duplicate-order-charge
```

Use the ticket-prefixed form if a ticket is assigned.

### Commits

1. `test(orders): characterize processor behavior`
2. `refactor(orders): rename processor module`
3. `refactor(orders): extract workflow and adapters`
4. `fix(orders): make payment processing idempotent`
5. `feat(infra): add transactional order outbox`
6. `test(orders): cover contracts and AWS integrations`
7. `docs(orders): document processing and recovery`

Behavior commits include their corresponding unit tests. The public contract file is not modified.

### Pull request title

```text
fix(orders): prevent duplicate charges on SQS redelivery
```

### Primary risks

- The provider may retain idempotency keys for less time than DLQ messages can be replayed.
- Legacy records may not prove whether payment already occurred.
- EventBridge can still deliver the same logical event more than once.
- Enabling DynamoDB Streams or changing the table construct could cause unintended infrastructure changes.
- An outbox publisher failure can delay completion events.
- Mixed old and new Lambda versions could process messages differently during rollout.

Mitigations include a provider-retention release gate, fail-closed legacy handling, deterministic event IDs, consumer deduplication, table replacement review, outbox-age alarms, and a brief queue-consumer pause during cutover.

### Rollback

Do not simply route traffic back to the old processor because it can duplicate charges.

Operational rollback:

1. Disable the SQS event source mapping so messages remain queued.
2. Leave the outbox publisher running to drain completed work.
3. Roll forward with a corrected build that retains the provider idempotency key and durable state model.
4. Re-enable consumption after verification.

Only remove outbox infrastructure after all outbox items are published and retained order data is backed up. If an emergency code rollback is unavoidable, use a patched previous version that still sends the deterministic payment key.

---

## 8. Build, deployment, and verification sequence

1. **Local Python checks**

   ```text
   uv run ruff format --check <changed-python-files>
   uv run ruff check
   uv run pyright
   uv run pytest tests/unit tests/property tests/contract
   uv run pytest --cov=src/orders --cov-fail-under=80
   ```

2. **Infrastructure checks**

   ```text
   npm ci
   npm run lint
   npm run build
   npm test -- --run
   npm run cdk -- synth
   ```

   Synthesis must run cdk-nag.

3. **Integration environment**
   - Deploy an isolated stack only after approval.
   - Use a payment-provider sandbox credential stored in Secrets Manager.
   - Run the integration tests and duplicate/redelivery scenario.
   - Run a controlled DLQ replay test.

4. **Production diff**

   ```text
   scripts/diff.sh example-Admin us-east-1
   ```

   Review for:

   - No DynamoDB table replacement.
   - Stream configuration and event filters.
   - Least-privilege table, stream, EventBridge, Secrets Manager, and DLQ permissions.
   - Lambda timeout, visibility timeout, concurrency, and log retention.
   - Encryption, PITR, retention policies, alarms, and cost changes.

5. **Approval gate**
   - Obtain explicit approval for the production deployment and the short SQS consumer pause.
   - Confirm the provider idempotency-key retention requirement.
   - Confirm DynamoDB backup/PITR status.
   - Reconcile or quarantine ambiguous legacy records.

6. **Controlled deployment**
   - Deploy additive outbox infrastructure and publisher first.
   - Pause the existing SQS event source and wait for in-flight invocations to finish.
   - Deploy the renamed processor and switch the event source to its versioned alias.
   - Start with batch size and reserved concurrency limited.
   - Re-enable the event source.
   - Increase concurrency after the initial verification window.

   Deployment uses:

   ```text
   scripts/deploy.sh example-Admin us-east-1
   ```

7. **Post-deployment verification**
   - Confirm the first processed orders reach `COMPLETED`.
   - Reconcile provider charge references against DynamoDB orders.
   - Verify every completed order has an outbox item and expected event ID.
   - Confirm no full SQS bodies or payment references appear in logs.
   - Check Lambda errors, throttles, duration, DLQ depth, outbox age, payment timeout rate, and EventBridge failures.
   - Redeliver a designated safe verification message and confirm it does not create another charge.
   - Keep the old implementation unavailable for fallback because it does not preserve payment idempotency.
