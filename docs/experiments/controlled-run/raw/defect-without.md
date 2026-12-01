**Assumptions:** `orderId` is immutable and unique within the payment-provider account. The queue is an SQS Standard queue. The provider preserves an idempotency result for at least the SQS retention period plus the operational DLQ redrive window. AWS CDK manages the infrastructure.

## 1. Ordered implementation and refactoring sequence

1. **Capture current behavior**
   - Add characterization tests around valid orders, provider failures, DynamoDB failures, and the exact `OrderCompleted` EventBridge entry.
   - Save the current event as a golden contract fixture.
   - Record the current handler path and Lambda/SQS settings.

2. **Apply the smallest duplicate-charge fix**
   - Derive one stable payment idempotency key from the provider account scope and `orderId`.
   - Send that key on every payment attempt.
   - Never derive it from the SQS message ID, receive count, Lambda request ID, or attempt number.
   - Keep the key algorithm stable across deployments.

3. **Perform the requested rename separately**
   - Rename `processor.py` to `order_processor.py`.
   - Update the Lambda handler setting from `processor.handler` to `order_processor.handler`.
   - Update imports and packaging configuration without changing behavior.

4. **Extract boundaries without changing behavior**
   - Move parsing, payment, persistence, and event publication behind typed interfaces.
   - Construct boto3 clients once during cold start.
   - Inject adapters into the application service for tests.

5. **Add the durable order-processing state machine**
   - Persist the idempotency key and a fingerprint of payment-critical input.
   - Use conditional DynamoDB updates for state transitions.
   - On an ambiguous provider timeout, retry with the same key.
   - Detect conflicting reuse of an `orderId` with different payment details.
   - Quarantine legacy records whose payment outcome cannot be determined safely.

6. **Move retry ownership out of the handler**
   - Remove the hand-written retry loop.
   - Let SQS redelivery own workflow retries.
   - Use bounded AWS SDK retries for DynamoDB and EventBridge.
   - Make one payment HTTP attempt per Lambda invocation, always with the stable key.

7. **Harden the SQS boundary**
   - Enable `ReportBatchItemFailures`.
   - Map known errors to retryable, permanent, or terminal business outcomes.
   - Stop logging the incoming message body.
   - Add structured, redacted logs and metrics.

8. **Update infrastructure, documentation, and release controls**
   - Configure timeouts, visibility timeout, DLQ, alarms, concurrency, and deployment canary.
   - Reconcile ambiguous pre-release orders before enabling the new consumer.

The principal invariant is:

> Any number of deliveries for the same unchanged order may issue multiple provider requests, but every request uses the same idempotency key, so the provider creates at most one charge.

---

## 2. Before and after module structure

### Before

```text
src/
└── processor.py              # 180 lines:
                              # parsing, boto3 construction, DynamoDB,
                              # payment HTTP, retries, event publishing

infra/
└── stack.py                  # handler="processor.handler"

tests/
└── (none)
```

### After

```text
src/orders/
├── order_processor.py        # composition root and SQS/Lambda boundary
├── domain.py                 # Order, Money, ProcessingState
├── service.py                # OrderProcessingService state machine
├── errors.py                 # typed application errors
├── idempotency.py            # stable key and request fingerprint
├── ports.py                  # repository, payments, events protocols
└── adapters/
    ├── dynamodb_orders.py
    ├── payment_provider.py
    └── eventbridge_events.py

tests/
├── characterization/
│   └── test_legacy_behavior.py
├── unit/
│   ├── test_order_processor.py
│   ├── test_service.py
│   ├── test_idempotency.py
│   └── test_error_mapping.py
├── property/
│   └── test_redelivery_properties.py
├── contract/
│   ├── order_completed.schema.json
│   ├── order_completed.golden.json
│   └── test_order_completed_contract.py
├── integration/
│   ├── test_dynamodb_repository.py
│   └── test_duplicate_delivery.py
└── failure_paths/
    └── test_interruption_points.py

infra/
└── stack.py                  # handler="orders.order_processor.handler"

docs/
├── order-processing.md
└── runbooks/
    ├── payment-reconciliation.md
    └── order-consumer-rollback.md
```

---

## 3. Representative implementation

### Domain types

```python
# domain.py
from dataclasses import dataclass, field
from enum import StrEnum

class ProcessingState(StrEnum):
    PAYMENT_PENDING = "PAYMENT_PENDING"
    PAID = "PAID"
    EVENT_PUBLISHING = "EVENT_PUBLISHING"
    COMPLETED = "COMPLETED"
    DECLINED = "DECLINED"
    REQUIRES_RECONCILIATION = "REQUIRES_RECONCILIATION"

@dataclass(frozen=True)
class Money:
    amount_minor: int
    currency: str

    def __post_init__(self) -> None:
        if self.amount_minor <= 0:
            raise ValueError("amount_minor must be positive")
        if len(self.currency) != 3:
            raise ValueError("currency must be an ISO-4217 code")

@dataclass(frozen=True)
class OrderCommand:
    order_id: str
    merchant_scope: str
    money: Money
    payment_method_token: str = field(repr=False)

@dataclass(frozen=True)
class PaymentResult:
    payment_id: str
    provider_request_id: str | None
```

Amounts use integer minor units, never floating point.

### Stable idempotency key and request fingerprint

```python
# idempotency.py
import base64
import hashlib
import json

KEY_VERSION = "op-v1"  # Changing this can create a second charge.

def payment_idempotency_key(merchant_scope: str, order_id: str) -> str:
    material = f"{merchant_scope}\0{order_id}".encode()
    digest = hashlib.sha256(material).digest()
    encoded = base64.urlsafe_b64encode(digest).decode().rstrip("=")
    return f"{KEY_VERSION}-{encoded}"

def payment_fingerprint(command: OrderCommand) -> str:
    # Include every field that changes what the provider charges.
    value = {
        "orderId": command.order_id,
        "merchantScope": command.merchant_scope,
        "amountMinor": command.money.amount_minor,
        "currency": command.money.currency.upper(),
        "paymentMethodTokenHash": hashlib.sha256(
            command.payment_method_token.encode()
        ).hexdigest(),
    }
    canonical = json.dumps(value, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canonical.encode()).hexdigest()
```

The full payment token, message body, and full idempotency key are not logged.

### Processing state

A newly created DynamoDB record contains:

```json
{
  "orderId": "ord-123",
  "processingVersion": 1,
  "state": "PAYMENT_PENDING",
  "paymentIdempotencyKey": "op-v1-...",
  "paymentFingerprint": "...",
  "amountMinor": 2500,
  "currency": "USD",
  "createdAt": "...",
  "updatedAt": "..."
}
```

Important transitions use conditional writes:

```text
absent  -> PAYMENT_PENDING
PAYMENT_PENDING -> PAID
PAYMENT_PENDING -> DECLINED
PAID -> EVENT_PUBLISHING
expired EVENT_PUBLISHING -> EVENT_PUBLISHING
EVENT_PUBLISHING -> COMPLETED
legacy/ambiguous -> REQUIRES_RECONCILIATION
```

`create_or_get()` uses `attribute_not_exists(orderId)`. If the item already exists, it performs a strongly consistent read and verifies the fingerprint.

An existing record without `processingVersion`, payment state, or an attributable provider result is not charged automatically. It is marked `REQUIRES_RECONCILIATION` and sent through the DLQ path. The old implementation may have charged such an order immediately before crashing, so assigning a new idempotency key would not protect that prior charge.

### Application service

```python
# service.py
class OrderProcessingService:
    def __init__(self, orders, payments, events, clock, token_factory):
        self.orders = orders
        self.payments = payments
        self.events = events
        self.clock = clock
        self.token_factory = token_factory

    def process(self, command: OrderCommand) -> None:
        key = payment_idempotency_key(
            command.merchant_scope, command.order_id
        )
        fingerprint = payment_fingerprint(command)

        record = self.orders.create_or_get(
            command=command,
            idempotency_key=key,
            fingerprint=fingerprint,
        )

        if record.is_legacy_ambiguous:
            self.orders.require_reconciliation(record.order_id)
            raise LegacyAmbiguousOrder(record.order_id)

        if record.fingerprint != fingerprint:
            raise ConflictingOrder(record.order_id)

        if record.state in {
            ProcessingState.COMPLETED,
            ProcessingState.DECLINED,
        }:
            return

        if record.state == ProcessingState.PAYMENT_PENDING:
            try:
                payment = self.payments.charge(
                    order=command,
                    idempotency_key=record.payment_idempotency_key,
                )
            except PaymentDeclined as exc:
                self.orders.mark_declined(record.order_id, exc.code)
                return

            # If another invocation already stored the same provider result,
            # the conditional-write failure is resolved by rereading.
            record = self.orders.mark_paid_or_reload(
                order_id=record.order_id,
                expected_state=ProcessingState.PAYMENT_PENDING,
                payment=payment,
            )

        if record.state in {
            ProcessingState.PAID,
            ProcessingState.EVENT_PUBLISHING,
        }:
            claim = self.orders.claim_event_publication(
                order_id=record.order_id,
                token=self.token_factory(),
                now=self.clock.now(),
                lease_seconds=35,
            )
            if claim is None:
                raise EventPublicationInProgress(record.order_id)

            # build_order_completed preserves the existing public shape.
            self.events.publish(build_order_completed(record))

            self.orders.mark_completed(
                order_id=record.order_id,
                claim_token=claim.token,
            )
```

If the process stops:

- Before payment: redelivery calls the provider using the same key.
- During or after an ambiguous payment response: redelivery uses the same key and receives the original result.
- After `PAID`: redelivery skips payment.
- After event publication but before `COMPLETED`: the event can be published again after the lease expires. EventBridge is at-least-once, so consumers must already deduplicate by `orderId`.

### Lambda boundary and client lifetime

```python
# order_processor.py
import boto3

_dynamodb = boto3.resource("dynamodb")
_eventbridge = boto3.client(
    "events",
    config=aws_sdk_config,  # standard bounded retry mode
)

_service = OrderProcessingService(
    orders=DynamoOrderRepository(_dynamodb.Table(ORDER_TABLE)),
    payments=PaymentProviderClient(
        base_url=PAYMENT_URL,
        connect_timeout_seconds=1.0,
        read_timeout_seconds=5.0,
        automatic_retries=0,
    ),
    events=EventBridgeOrderEvents(_eventbridge, EVENT_BUS),
    clock=SystemClock(),
    token_factory=uuid4,
)

def handler(event: dict, context) -> dict:
    failures: list[dict[str, str]] = []

    for record in event["Records"]:
        message_id = record["messageId"]
        receive_count = int(
            record.get("attributes", {}).get("ApproximateReceiveCount", "1")
        )

        try:
            command = parse_order_message(record["body"])
            _service.process(command)
        except ProcessingError as exc:
            log_processing_error(
                error=exc,
                message_id=message_id,
                receive_count=receive_count,
                aws_request_id=context.aws_request_id,
            )
            failures.append({"itemIdentifier": message_id})

    # Unexpected programming errors are not swallowed. They fail the
    # invocation, trigger alarms, and cause the batch to be retried.
    return {"batchItemFailures": failures}
```

For a FIFO queue, processing must stop after the first failed record and return that record plus all unprocessed records. The assumed Standard queue can report failures independently.

### Error mapping

| Condition | Mapping | SQS result |
|---|---|---|
| Provider timeout, connection failure, `429`, or `5xx` | `RetryablePaymentError` | Item failure |
| DynamoDB throttling or service failure | `RetryablePersistenceError` | Item failure |
| EventBridge failed entry, timeout, or service failure | `RetryableEventError` | Item failure |
| Card/payment decline | `PaymentDeclined`; persist `DECLINED` | Acknowledge |
| Provider authentication/configuration error | `PermanentPaymentConfigurationError`, alarm | Item failure, then DLQ |
| Invalid message/schema | `InvalidOrderMessage` | Item failure, then DLQ |
| Same `orderId`, different fingerprint | `ConflictingOrder`, critical alarm | Item failure, then DLQ |
| Legacy item with unknown payment result | `LegacyAmbiguousOrder` | Reconcile; do not charge |
| Unexpected programming error | Not broadly caught | Whole invocation fails |

### Timeout and retry ownership

- Payment connect timeout: **1 second**.
- Payment read timeout: **5 seconds**.
- Payment adapter retries: **zero within an invocation**.
- Lambda timeout: **30 seconds**.
- SQS visibility timeout: **at least 180 seconds**.
- SQS/DLQ `maxReceiveCount`: **5**, subject to existing operational policy.
- DynamoDB and EventBridge: botocore standard bounded retry mode.
- Workflow retry: SQS redelivery only.
- Reserved concurrency: capped to the provider’s documented rate limit.
- No hand-written retry or sleep loop.

### Structured logging fields

```json
{
  "event": "order_processing_failed",
  "order_id": "ord-123",
  "sqs_message_id": "...",
  "aws_request_id": "...",
  "receive_count": 2,
  "processing_state": "PAYMENT_PENDING",
  "payment_key_hash": "first-12-hash-characters",
  "provider_request_id": "...",
  "payment_id": "...",
  "error_code": "PAYMENT_TIMEOUT",
  "retryable": true,
  "duration_ms": 512
}
```

Do not log:

- SQS message bodies
- Payment method tokens
- Customer names or addresses
- Full provider requests or responses
- Full idempotency keys
- Provider credentials

---

## 4. Test package

### Characterization tests

Run against the current implementation before refactoring:

- Valid order writes the expected DynamoDB item, charges the expected amount, and publishes the current event.
- EventBridge `Source`, `DetailType`, bus, and `Detail` are captured exactly.
- Current parsing rules for required and optional fields are documented.
- Existing provider decline and infrastructure-failure behavior is recorded.
- The test exposing the defect delivers the same order twice and demonstrates two legacy charge calls before the fix.

### Unit tests

- Parser rejects missing IDs, invalid currencies, non-positive amounts, and malformed JSON.
- Boto3 and payment clients are constructed outside `handler`.
- Stable input always creates the same idempotency key.
- Different merchant scopes or order IDs create different keys.
- Redelivery never uses the SQS message ID as the payment key.
- A payment timeout leaves the record retryable.
- A provider decline transitions to `DECLINED` and is acknowledged.
- A second delivery in `PAID` does not call `charge`.
- A second delivery in `COMPLETED` performs no side effects.
- Fingerprint mismatch raises `ConflictingOrder`.
- Conditional-write races are resolved by rereading.
- Partial batch failures contain only failed message IDs.
- Logs do not contain the body, token, or full key.

### Property tests

Use Hypothesis to generate valid orders, duplicate counts, and interruption points:

```python
@given(order=orders(), deliveries=integers(min_value=1, max_value=20))
def test_redelivery_uses_one_payment_identity(order, deliveries):
    for _ in range(deliveries):
        run_with_random_failure_point(order)

    assert fake_provider.distinct_charge_count(order.order_id) <= 1
    assert fake_provider.keys_for(order.order_id) == {
        payment_idempotency_key(order.merchant_scope, order.order_id)
    }
```

Additional properties:

- Canonical serialization is independent of JSON field order.
- Retry count does not alter the key or charged amount.
- A changed payment-critical field changes the fingerprint and is rejected.
- No execution publishes `OrderCompleted` before the record is `PAID`.
- `COMPLETED` is terminal.

### Contract tests

- Validate generated `OrderCompleted` details against the existing JSON Schema.
- Compare generated events with the golden fixture, excluding only EventBridge-generated envelope fields such as event ID and timestamp.
- Verify no existing field is removed, renamed, retyped, or made conditionally absent.
- Verify `Source`, `DetailType`, and resource identifiers remain unchanged.
- Verify the payment adapter sends the idempotency header and the existing request body shape.

### Integration tests

Run against DynamoDB Local/LocalStack for fast checks and a real AWS test account before release:

- Concurrent deliveries for one order result in one stored payment identity.
- Conditional state transitions reject stale updates.
- An expired event lease can be reclaimed.
- A non-expired event lease cannot be stolen.
- EventBridge partial entry failures become retryable errors.
- SQS partial batch responses redeliver only failed records.
- A duplicate order with a different amount is quarantined.
- A legacy record is never automatically charged.

Use a provider sandbox to confirm that repeated requests with the same key produce one charge and return the original payment result.

### Failure-path tests

Inject termination or exceptions:

1. After initial DynamoDB write, before payment.
2. During provider connection.
3. After the provider accepts payment, before the response is received.
4. After the payment response, before `PAID` is persisted.
5. After `PAID`, before event publication.
6. During an EventBridge timeout.
7. After EventBridge accepts the event, before `COMPLETED`.
8. During each conditional DynamoDB update.
9. During concurrent processing by multiple Lambda invocations.

The acceptance criterion is one provider charge. Event publication remains at-least-once.

---

## 5. Contract compatibility treatment

The `OrderCompleted` public contract remains unchanged:

```json
{
  "Source": "<existing source>",
  "DetailType": "OrderCompleted",
  "Detail": {
    "orderId": "ord-123",
    "paymentId": "pay-456",
    "amount": 2500,
    "currency": "USD"
  }
}
```

The implementation must use the exact existing field names and types from the characterization fixture. The example above is representative.

Compatibility controls:

- Do not add a new required event field.
- Do not rename or remove an existing field.
- Do not change amount units or numeric/string types.
- Do not change `Source`, `DetailType`, event bus, or resource values.
- Treat event detail ordering as irrelevant, but compare parsed JSON structurally.
- Keep DynamoDB processing attributes internal and additive.
- Treat the Python module rename as deployment configuration, not a public API change.
- Document that EventBridge delivery is at-least-once and `orderId` remains the consumer deduplication key.

---

## 6. Documentation updates

Update:

- **Order processing design:** state diagram, invariants, and side-effect ordering.
- **Payment integration:** key derivation, immutable key version, provider retention requirement, timeout behavior, and decline mapping.
- **Event contract:** link to the schema and golden fixture; state that the payload is unchanged.
- **Operations runbook:** metrics, alarms, DLQ inspection, safe redrive, and provider reconciliation.
- **Legacy reconciliation runbook:** how to inspect provider transactions before moving `REQUIRES_RECONCILIATION` to `PAID` or `PAYMENT_PENDING`.
- **Security/logging guide:** fields allowed in logs and fields that must be redacted.
- **Deployment guide:** handler rename, cutover procedure, canary, and safe rollback.
- **Architecture decision record:** SQS owns workflow retries; the provider idempotency key prevents duplicate charges; EventBridge remains at-least-once.

---

## 7. Branch, commits, pull request, risks, and rollback

### Branch

```text
fix/order-payment-idempotency
```

### Commit sequence

```text
test: characterize order processing and freeze event contract
fix: send stable idempotency key for order charges
chore: rename processor module to order_processor
refactor: extract order domain and external service adapters
fix: persist payment state and handle duplicate deliveries
fix: map processing errors and return partial batch failures
chore: configure timeouts dlq alarms and concurrency
docs: add reconciliation deployment and rollback runbooks
```

The second commit is independently deployable as an emergency hotfix if the full cleanup cannot pass release review quickly.

### Pull request title

```text
Prevent duplicate order charges and harden SQS order processing
```

### Main risks

- **Existing ambiguous orders:** the legacy code may have charged them without recording a result. Never assign a new key and charge them automatically.
- **Provider retention:** if the provider forgets keys before messages can be redriven, an ambiguous old attempt could charge again. Confirm retention or add provider lookup/reconciliation.
- **Key algorithm changes:** changing merchant scope or `KEY_VERSION` can create a second payment identity.
- **Order ID reuse:** a reused ID with changed amount or payment method must be rejected.
- **Event duplication:** a crash after EventBridge acceptance can produce a duplicate event.
- **Rename/package error:** the deployed artifact must contain `orders/order_processor.py`, and the Lambda handler path must match.
- **Partial-batch misconfiguration:** returning `batchItemFailures` has no effect unless the event source mapping enables it.
- **Provider overload:** SQS concurrency must remain within provider limits.
- **Mixed-version processing:** old and new Lambda versions must not process the same queue concurrently during cutover unless both send the same stable key.

### Rollback

Do not blindly restore the original implementation while the event source remains enabled. That would reintroduce duplicate charging.

1. Disable or pause the SQS event source mapping.
2. Let active Lambda invocations finish.
3. Preserve DynamoDB state and queued messages; do not delete or rewrite records.
4. Roll back to a prepared compatibility artifact that retains:
   - The stable payment idempotency key.
   - Recognition of the new processing states.
   - The unchanged event contract.
5. Re-enable the event source at low concurrency.
6. Reconcile `REQUIRES_RECONCILIATION` and DLQ records before redrive.
7. Prefer a forward fix when the failure concerns state interpretation.

---

## 8. Build, approval, deployment, and verification sequence

1. **Local validation**
   ```text
   ruff format --check .
   ruff check .
   mypy src
   pytest tests/unit tests/property tests/contract
   pytest tests/characterization
   pip-audit
   ```

2. **Build the deployment artifact**
   - Build in the Lambda-compatible Python runtime/container.
   - Confirm `orders/order_processor.py` and all adapters are packaged.
   - Import the packaged handler in a clean environment.
   - Scan the package for credentials and unexpected files.

3. **Integration validation**
   ```text
   pytest tests/integration tests/failure_paths
   ```
   - Run the provider-sandbox duplicate test.
   - Run the real AWS test-account SQS/DynamoDB/EventBridge flow.
   - Deliver the same order concurrently and verify one sandbox charge.

4. **Synthesize infrastructure**
   ```text
   cdk synth
   ```
   Confirm the synthesized template contains:

   - New handler path.
   - `ReportBatchItemFailures`.
   - Thirty-second Lambda timeout.
   - SQS visibility timeout of at least 180 seconds.
   - DLQ and redrive policy.
   - Reserved concurrency.
   - Least-privilege DynamoDB and EventBridge permissions.
   - Alarms for errors, throttles, DLQ depth, payment failures, reconciliation records, and age of oldest message.

5. **Review the infrastructure diff**
   ```text
   cdk diff
   ```
   Reject any unexpected queue replacement, table replacement, IAM wildcard, event bus change, or public event change.

6. **Cutover preparation**
   - Pause the event source mapping.
   - Wait for active invocations to reach zero.
   - Inspect queued messages and legacy DynamoDB records.
   - Reconcile records that may already have been charged.
   - Verify the provider idempotency retention period.
   - Record queue depth and oldest-message age.

7. **Approval**
   Obtain application-owner, payments-owner, and operations approval for:
   - Contract test results.
   - Provider sandbox evidence.
   - Infrastructure diff.
   - Legacy reconciliation result.
   - Canary and rollback plan.

8. **Deploy**
   - Deploy the new Lambda version with the event source still paused.
   - Run a packaged-handler smoke test.
   - Point the Lambda alias to the new version.
   - Enable the event source at low reserved concurrency.
   - Increase concurrency gradually after metrics remain healthy.

9. **Production verification**
   - Confirm valid orders transition through `PAYMENT_PENDING`, `PAID`, and `COMPLETED`.
   - Confirm provider requests contain the expected stable key.
   - Redeliver an approved synthetic order and verify the provider reports one charge.
   - Compare `OrderCompleted` events against the golden contract.
   - Monitor Lambda errors, throttles, provider errors, reconciliation count, DLQ depth, queue age, and event publication failures.
   - Do not replay real failed orders until their provider payment status has been reconciled.

10. **Complete the release**
    - Keep enhanced monitoring through at least the SQS retention/redrive window.
    - Record deployment evidence and the deployed key version.
    - Redrive only reconciled DLQ messages.
    - Close the incident after confirming no new duplicate-charge reports.
