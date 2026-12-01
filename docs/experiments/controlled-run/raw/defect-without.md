**Assumptions:** The Lambda uses an SQS event source with a DLQ, DynamoDB stores one item per order, and deployment uses AWS CDK. EventBridge delivery remains at least once. The payment provider’s documented idempotency retention period will be configured and must exceed normal SQS retry time.

## 1. Ordered implementation and refactoring sequence

1. **Freeze current external behavior**
   - Add golden fixtures for accepted SQS messages and the exact `OrderCompleted` detail.
   - Characterize the current happy path, validation rules, payment request, DynamoDB fields, and EventBridge parameters.
   - Add a failing regression test that redelivers the same order after a simulated successful-but-ambiguous payment response.

2. **Rename the module without changing behavior**
   - `git mv processor.py order_processor.py`.
   - Change the deployed handler from `processor.lambda_handler` to `order_processor.lambda_handler`.
   - Update imports, tests, CDK configuration, and operational documentation.

3. **Extract boundaries**
   - Move parsing and domain types out of the handler.
   - Introduce repository, payment gateway, and event publisher interfaces.
   - Construct boto3 clients once at module import and inject adapters into the service.
   - Keep the existing event serializer unchanged.

4. **Introduce durable processing state**
   - Claim a new order in DynamoDB before charging.
   - Store a request fingerprint, stable payment idempotency key, payment state, and event state.
   - Use conditional writes and strongly consistent reads.
   - Treat legacy records without reliable payment state as ambiguous. Do not charge them automatically.

5. **Make charging idempotent**
   - Derive the payment idempotency key solely from the immutable order ID and operation version.
   - Send the same key on every retry and redelivery.
   - Reject reuse of an order ID with different charge parameters.
   - If payment succeeds but the Lambda times out before recording success, the next invocation repeats the API call with the same key and receives the original payment result.

6. **Resume from durable state**
   - `PAYMENT_SUCCEEDED`: skip charging and continue with event publication.
   - `EVENT_PUBLISHED`: return successfully.
   - `PAYMENT_DECLINED`: return successfully without publishing `OrderCompleted`.
   - `PAYMENT_PENDING`: retry only with the original idempotency key.
   - Stale ambiguous attempts beyond the provider’s guaranteed idempotency window go to DLQ/manual reconciliation rather than being charged again.

7. **Remove the whole-operation retry loop**
   - Let boto3 retry AWS service calls.
   - Let the payment adapter perform narrowly bounded transient retries with the same idempotency key.
   - Let SQS/Lambda own invocation-level retries through partial batch failure reporting.

8. **Harden event publication**
   - Use a DynamoDB event lease to prevent concurrent invocations from publishing simultaneously.
   - Record `EVENT_PUBLISHED` after a successful EventBridge response.
   - Accept that a crash after EventBridge accepts the event but before the state update can produce a duplicate event. This is consistent with the existing at-least-once contract.

9. **Replace full-message logging**
   - Log identifiers, state transitions, outcomes, and safe error codes.
   - Never log the SQS body, payment method, customer details, provider response body, or credentials.

10. **Finish tests, infrastructure, alarms, and runbooks**
    - Enable `ReportBatchItemFailures`.
    - Verify SQS visibility timeout and DLQ settings.
    - Add alarms for payment ambiguity, order conflicts, DLQ depth, Lambda errors, and oldest-message age.

---

## 2. Before and after module structure

### Before

```text
src/
└── processor.py              # 180 lines: parsing, boto3 construction,
                              # DynamoDB, payment, EventBridge, retries, logging

tests/
└── (none)
```

### After

```text
src/
├── order_processor.py        # Lambda boundary and module-level composition root
├── application/
│   └── process_order.py      # Processing state machine
├── domain/
│   ├── order.py              # OrderCommand, Money, OrderState
│   └── errors.py             # Typed application/domain errors
├── ports/
│   ├── order_repository.py
│   ├── payment_gateway.py
│   └── event_publisher.py
└── adapters/
    ├── dynamodb_orders.py
    ├── payment_provider.py
    └── eventbridge_events.py

tests/
├── characterization/
├── unit/
├── property/
├── contract/
├── integration/
└── failure_paths/
```

The package split can be reduced if the repository is small, but the Lambda boundary, state machine, and external adapters should remain separate.

---

## 3. Representative implementation

### Domain types

```python
from dataclasses import dataclass
from datetime import datetime
from enum import StrEnum
from typing import Protocol


@dataclass(frozen=True)
class Money:
    amount_minor: int
    currency: str

    def __post_init__(self) -> None:
        if self.amount_minor <= 0:
            raise InvalidOrder("amount must be positive")
        if len(self.currency) != 3 or not self.currency.isupper():
            raise InvalidOrder("currency must be uppercase ISO-4217")


@dataclass(frozen=True)
class OrderCommand:
    order_id: str
    customer_id: str
    payment_method_token: str
    total: Money


class PaymentState(StrEnum):
    PENDING = "PENDING"
    SUCCEEDED = "SUCCEEDED"
    DECLINED = "DECLINED"


class EventState(StrEnum):
    PENDING = "PENDING"
    PUBLISHING = "PUBLISHING"
    PUBLISHED = "PUBLISHED"


@dataclass(frozen=True)
class OrderRecord:
    command: OrderCommand
    request_fingerprint: str
    payment_idempotency_key: str
    payment_started_at: datetime
    payment_state: PaymentState
    event_state: EventState
    provider_payment_id: str | None = None


@dataclass(frozen=True)
class PaymentResult:
    provider_payment_id: str
    provider_request_id: str | None


class PaymentGateway(Protocol):
    def charge(
        self,
        *,
        order_id: str,
        total: Money,
        payment_method_token: str,
        idempotency_key: str,
        timeout_seconds: float,
    ) -> PaymentResult: ...


class OrderRepository(Protocol):
    def claim(
        self,
        command: OrderCommand,
        fingerprint: str,
        idempotency_key: str,
    ) -> OrderRecord: ...

    def record_payment_succeeded(
        self, order_id: str, fingerprint: str, result: PaymentResult
    ) -> OrderRecord: ...

    def record_payment_declined(
        self, order_id: str, fingerprint: str, decline_code: str
    ) -> None: ...

    def acquire_event_lease(
        self, order_id: str, owner: str, lease_seconds: int
    ) -> bool: ...

    def mark_event_published(self, order_id: str, owner: str) -> None: ...
```

Store money as an integer in minor units. Do not use floating-point amounts.

### Stable identity and request fingerprint

```python
import hashlib
import json


def payment_idempotency_key(order_id: str) -> str:
    digest = hashlib.sha256(order_id.encode("utf-8")).hexdigest()
    return f"order-charge-v1:{digest}"


def request_fingerprint(command: OrderCommand) -> str:
    # Include every field that can affect the charge or completed event.
    canonical = json.dumps(
        {
            "order_id": command.order_id,
            "customer_id": command.customer_id,
            "payment_method_token": command.payment_method_token,
            "amount_minor": command.total.amount_minor,
            "currency": command.total.currency,
        },
        sort_keys=True,
        separators=(",", ":"),
    )
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()
```

The fingerprint is stored, but the payment token is not logged. If the same order ID arrives with a different fingerprint, processing stops before any payment call.

### Application state machine

```python
class ProcessOrder:
    def __init__(
        self,
        orders: OrderRepository,
        payments: PaymentGateway,
        events: EventPublisher,
        idempotency_window_seconds: int,
    ) -> None:
        self.orders = orders
        self.payments = payments
        self.events = events
        self.idempotency_window_seconds = idempotency_window_seconds

    def execute(
        self,
        command: OrderCommand,
        *,
        invocation_id: str,
        remaining_seconds: float,
        now: datetime,
    ) -> None:
        fingerprint = request_fingerprint(command)
        key = payment_idempotency_key(command.order_id)

        order = self.orders.claim(command, fingerprint, key)

        if order.request_fingerprint != fingerprint:
            raise OrderConflict(command.order_id)

        if order.payment_state == PaymentState.DECLINED:
            return

        if order.payment_state == PaymentState.PENDING:
            age = (now - order.payment_started_at).total_seconds()
            safe_window = self.idempotency_window_seconds - 300

            if age >= safe_window:
                # The provider may no longer deduplicate the operation.
                raise AmbiguousPayment(command.order_id)

            timeout = min(5.0, remaining_seconds - 3.0)
            if timeout <= 0:
                raise RetryableProcessingError("insufficient invocation time")

            try:
                result = self.payments.charge(
                    order_id=command.order_id,
                    total=command.total,
                    payment_method_token=command.payment_method_token,
                    idempotency_key=key,
                    timeout_seconds=timeout,
                )
            except PaymentDeclined as exc:
                self.orders.record_payment_declined(
                    command.order_id, fingerprint, exc.code
                )
                return

            order = self.orders.record_payment_succeeded(
                command.order_id, fingerprint, result
            )

        if order.event_state == EventState.PUBLISHED:
            return

        acquired = self.orders.acquire_event_lease(
            command.order_id,
            owner=invocation_id,
            lease_seconds=30,
        )
        if not acquired:
            raise RetryableProcessingError("event publication is leased")

        # This serializer is moved unchanged from the old implementation.
        event = order_completed_event(order)
        self.events.publish(event)
        self.orders.mark_event_published(command.order_id, invocation_id)
```

### DynamoDB conditions

The initial claim uses:

```text
PutItem:
  ConditionExpression: attribute_not_exists(pk)
```

A conditional failure triggers a strongly consistent read. The adapter then:

- Returns the existing version-2 record when its fingerprint matches.
- Raises `OrderConflict` when its fingerprint differs.
- Raises `LegacyOrderAmbiguous` for a legacy record with no reliable payment result. It must not call the provider.

Recording payment success uses a condition equivalent to:

```text
request_fingerprint = :fingerprint
AND payment_state = :pending
```

If the condition fails, the adapter rereads the item:

- Existing `SUCCEEDED` with the same provider payment ID is success.
- Existing `SUCCEEDED` with a different payment ID is an invariant violation and alarm condition.
- Any fingerprint mismatch is a permanent conflict.

The event lease can be acquired when:

```text
event_state = PENDING
OR (event_state = PUBLISHING AND event_lease_until < :now)
```

### Lambda boundary and client lifecycle

```python
import boto3
from botocore.config import Config

_AWS_CONFIG = Config(
    connect_timeout=2,
    read_timeout=4,
    retries={"mode": "standard", "max_attempts": 3},
)

_dynamodb = boto3.client("dynamodb", config=_AWS_CONFIG)
_eventbridge = boto3.client("events", config=_AWS_CONFIG)

_service = build_service(
    dynamodb_client=_dynamodb,
    eventbridge_client=_eventbridge,
)


def lambda_handler(event: dict, context) -> dict:
    failures: list[dict[str, str]] = []

    for record in event["Records"]:
        message_id = record["messageId"]
        receive_count = int(record["attributes"]["ApproximateReceiveCount"])

        try:
            command = parse_sqs_record(record)
            _service.execute(
                command,
                invocation_id=context.aws_request_id,
                remaining_seconds=context.get_remaining_time_in_millis() / 1000,
                now=utc_now(),
            )
        except PaymentDeclined:
            # Normally handled and persisted in the service; included defensively.
            continue
        except (
            InvalidOrder,
            OrderConflict,
            LegacyOrderAmbiguous,
            AmbiguousPayment,
            RetryableProcessingError,
            DependencyUnavailable,
        ) as exc:
            log_processing_failure(
                message_id=message_id,
                order_id=getattr(exc, "order_id", None),
                aws_request_id=context.aws_request_id,
                receive_count=receive_count,
                error_code=exc.code,
                retryable=exc.retryable,
            )
            # Permanent poison messages also fail until the SQS redrive policy
            # moves them to the DLQ. They are not silently discarded.
            failures.append({"itemIdentifier": message_id})

    # Unexpected exceptions are not caught or converted to success. They fail
    # the invocation and are retried safely through the durable state machine.
    return {"batchItemFailures": failures}
```

The event source mapping must enable `ReportBatchItemFailures`.

### Error mapping

| Condition | Mapping | Result |
|---|---|---|
| Invalid JSON/schema or unsupported version | `InvalidOrder` | Fail record until DLQ; never charge |
| Existing order ID with different fingerprint | `OrderConflict` | Fail to DLQ and alarm |
| Legacy order with unknown payment state | `LegacyOrderAmbiguous` | Fail to DLQ; manual reconciliation |
| Provider decline | `PaymentDeclined` | Persist `DECLINED`, acknowledge message |
| Provider authentication/configuration 4xx | `DependencyMisconfigured` | Fail record and alarm |
| Provider idempotency conflict for different parameters | `OrderConflict` | Fail to DLQ and alarm |
| Provider “request in progress”, 429, 5xx, timeout, connection reset | `DependencyUnavailable` | Retry with the same key |
| DynamoDB throttling or transient failure | `DependencyUnavailable` | SQS retry |
| EventBridge failed entry or transient failure | `DependencyUnavailable` | SQS retry; payment is skipped |
| Stale pending payment outside the guaranteed provider window | `AmbiguousPayment` | Never charge; DLQ/manual reconciliation |
| Programming error | Unmapped | Fail the Lambda invocation |

### Timeout and retry ownership

- Lambda timeout: **30 seconds**.
- SQS visibility timeout: at least **180 seconds**, subject to the existing batch window.
- boto3: standard retry mode, maximum three attempts for DynamoDB and EventBridge.
- Payment adapter:
  - Connect timeout: 2 seconds.
  - Response timeout: 5 seconds.
  - At most two attempts within one invocation.
  - Retry only connection failures, timeouts, 429, and documented transient 5xx responses.
  - Use the same idempotency key for every attempt.
  - Honor `Retry-After` only when enough Lambda time remains.
  - Do not retry declines or other permanent 4xx responses.
- SQS/Lambda owns retries beyond that budget.
- Remove every whole-operation `for`/`while` retry loop.

The EventBridge adapter must inspect `FailedEntryCount`; HTTP 200 alone is not success.

### Structured logging

Use JSON records with:

```text
level
event                         # order_received, payment_requested, payment_succeeded,
                              # payment_declined, payment_skipped, event_published,
                              # processing_failed
aws_request_id
sqs_message_id
sqs_receive_count
order_id
request_fingerprint_prefix    # optional first 12 characters
payment_state
event_state
payment_idempotency_key_hash  # hash or short suffix, not the full key
provider_request_id
provider_error_code
error_type
retryable
duration_ms
outcome
```

Do not log:

- Full SQS records or message bodies.
- Payment method tokens.
- Customer names, addresses, email addresses, or phone numbers.
- Raw provider request/response bodies.
- Authorization headers or secrets.

---

## 4. Test package

### Characterization tests

- A valid current message produces the same charge parameters.
- The exact existing `OrderCompleted` `source`, `detail-type`, bus, and detail fields are preserved.
- Existing amount and currency conversions remain unchanged.
- Existing valid and invalid fixture outcomes are captured before refactoring.
- The moved serializer produces semantically identical JSON.

### Unit tests

- Parsing rejects missing, extra-forbidden, and incorrectly typed fields.
- Money rejects zero, negative, floating-point, and invalid currency values.
- The idempotency key is stable across invocations and process restarts.
- Claiming an existing order with the same fingerprint resumes processing.
- A changed amount, currency, customer, or payment token causes `OrderConflict`.
- `PAYMENT_SUCCEEDED` skips the payment gateway.
- `EVENT_PUBLISHED` skips payment and EventBridge.
- A decline is recorded and acknowledged.
- Provider timeout maps to a retryable failure.
- EventBridge `FailedEntryCount > 0` maps to a retryable failure.
- An expired event lease can be recovered.
- A live event lease cannot be stolen.
- Legacy ambiguous records never call the provider.
- Stale pending payments outside the idempotency window never call the provider.
- Logs contain approved fields and do not contain the message body or payment token.

### Property tests

Using Hypothesis:

- Any equivalent serialization of the same validated command produces the same fingerprint.
- Any change to a charge-affecting field changes the fingerprint.
- Any order ID produces a valid provider idempotency key within the provider’s length limit.
- Across arbitrary redelivery and transient-failure sequences, the fake provider records at most one financial side effect for an idempotency key.
- Once DynamoDB reaches `PAYMENT_SUCCEEDED`, no later execution calls `charge` for that order.
- State transitions never move backward from `SUCCEEDED` to `PENDING` or `PUBLISHED` to `PENDING`.

### Contract tests

- Validate `OrderCompleted` against the currently published JSON Schema.
- Run existing consumer-driven contract tests.
- Compare `source`, `detail-type`, event bus, field names, required fields, value types, and enum values with a golden fixture.
- Ensure no internal processing fields appear in the public event.
- Verify the payment adapter sends the provider’s required idempotency header or parameter.

### Integration tests

Run against DynamoDB Local or an ephemeral AWS account, a payment HTTP stub, and a test EventBridge bus:

- Process a new order end to end.
- Redeliver the same SQS message and confirm one provider-side charge.
- Deliver two copies concurrently and confirm one financial side effect.
- Return provider success for the first call but time out the client. Confirm the retry receives the original result through the same key.
- Throttle DynamoDB and verify retry behavior.
- Return partial EventBridge failure and verify payment is not repeated.
- Verify DynamoDB conditional writes under concurrent workers.
- Verify SQS partial batch failure response behavior.

### Failure-path tests

Inject failures at each boundary:

1. Before DynamoDB claim.
2. After claim but before payment.
3. After the provider commits the charge but before returning a response.
4. After the provider response but before `PAYMENT_SUCCEEDED` is stored.
5. After payment state is stored but before EventBridge.
6. After EventBridge accepts the event but before `EVENT_PUBLISHED` is stored.
7. During the conditional state update.
8. Near the Lambda timeout.

For every sequence:

- The provider records no more than one financial side effect.
- A paid order is never charged again.
- Event publication eventually occurs after recoverable failures.
- A duplicate `OrderCompleted` is allowed only for the crash-after-publish ambiguity.
- Stale ambiguous payment attempts are quarantined rather than recharged.

---

## 5. Contract compatibility treatment

The public `OrderCompleted` contract remains unchanged:

- Same EventBridge bus.
- Same `source`.
- Same `detail-type`.
- Same detail field names, types, required fields, enum values, and meanings.
- No internal idempotency key, fingerprint, lease, or processing state is added.
- The existing serializer is moved without redesign.

DynamoDB changes are additive because it is schemaless:

```text
processing_version
request_fingerprint
payment_idempotency_key
payment_started_at
payment_state
provider_payment_id
payment_completed_at
event_state
event_lease_owner
event_lease_until
event_published_at
```

Compatibility rules:

- New version-2 records use the state machine.
- Existing records with a trustworthy payment identifier are mapped to `PAYMENT_SUCCEEDED`.
- Existing records that clearly represent completed orders are not charged again.
- Legacy records whose payment outcome cannot be proven are quarantined for reconciliation.
- The deployment must not infer “not charged” merely because a legacy field is absent.

EventBridge remains at-least-once. Consumers must continue to tolerate duplicate events. This change does not claim exactly-once event delivery.

---

## 6. Documentation updates

Update:

- Lambda handler path: `order_processor.lambda_handler`.
- Architecture diagram showing SQS, Lambda, DynamoDB state, payment idempotency, and EventBridge.
- Processing-state table and allowed transitions.
- Payment provider idempotency retention guarantee and configured safety margin.
- Retry ownership and timeout budgets.
- SQS visibility timeout, redrive policy, and partial batch response behavior.
- Public `OrderCompleted` schema version and compatibility policy.
- Structured logging allowlist and prohibited fields.
- Runbooks for:
  - `AmbiguousPayment`.
  - `LegacyOrderAmbiguous`.
  - Order fingerprint conflicts.
  - Provider idempotency conflicts.
  - DLQ inspection and replay.
  - Reconciling provider payment IDs before changing DynamoDB state.
- Rollback warning that the original non-idempotent handler must not be restored.
- Release verification query for duplicate provider transactions by order ID/idempotency key.

---

## 7. Branch, commits, pull request, risks, and rollback

### Branch

```text
fix/order-payment-idempotency
```

### Commit sequence

Each commit should build and pass its applicable tests.

```text
test: characterize order processing and OrderCompleted contract
refactor: rename processor module to order_processor
refactor: extract order domain and dependency boundaries
fix: persist payment state and use stable provider idempotency keys
fix: replace operation retries with typed failure handling
fix: resume event publication without repeating payment
test: add redelivery concurrency property and failure-path coverage
infra: enable partial batch failures and processing alarms
docs: document idempotency reconciliation release and rollback
```

The defect fix commit must contain its regression tests rather than committing a knowingly failing test separately.

### Pull request title

```text
Prevent duplicate order charges with durable payment idempotency
```

### Main risks

- **Provider retention period:** A retry after the provider forgets an idempotency key could create another charge. Stale pending attempts are therefore quarantined.
- **Legacy records:** Some records may not prove whether payment occurred. They must be reconciled, not automatically retried.
- **Concurrent delivery:** Concurrent workers may call the payment API with the same key. Provider behavior for an in-progress duplicate must be verified and mapped to retryable.
- **Event duplicates:** A crash after EventBridge acceptance can still duplicate the event.
- **Module rename:** An incorrect handler path would prevent Lambda initialization.
- **Partial batch configuration:** Returning batch failures has no effect unless the event source mapping enables `ReportBatchItemFailures`.
- **Unexpected payload changes:** A producer reusing an order ID with changed payment data will now be rejected deliberately.
- **Logging regression:** Provider SDK debug logging could expose payloads and must remain disabled.

### Rollback

Do not roll back to the original non-idempotent implementation while messages or version-2 records exist.

Safe rollback procedure:

1. Disable or set reserved concurrency to zero on the SQS consumer to retain messages.
2. Leave the queue and DynamoDB records intact.
3. Deploy a prebuilt rollback version that still:
   - Reads version-2 payment state.
   - Skips `PAYMENT_SUCCEEDED`.
   - Sends the stable provider idempotency key.
   - Refuses ambiguous legacy or expired pending records.
4. Re-enable consumption after smoke tests.
5. Roll forward with a corrected release.

If no compatible rollback artifact is available, keep consumption paused and roll forward. Never delete processing-state attributes or replay ambiguous DLQ messages without provider reconciliation.

---

## 8. Release sequence

### Build

Assuming Python, pytest, Ruff, mypy, and CDK:

```bash
python -m pip install -r requirements-dev.txt
python -m ruff format --check .
python -m ruff check .
python -m mypy src
python -m compileall -q src
```

Build the Lambda artifact in the same Linux/Python runtime used by Lambda and verify that `order_processor.lambda_handler` imports successfully.

### Test

```bash
python -m pytest tests/characterization tests/unit tests/property
python -m pytest tests/contract
python -m pytest tests/integration tests/failure_paths
```

Also run:

- Dependency and container/package vulnerability scans.
- A log-capture test for sensitive-data leakage.
- Concurrent duplicate-delivery tests.
- The provider sandbox idempotency test using an actual provider test account.

### Synth

```bash
cdk synth
```

Fail synthesis if configuration does not include:

- Correct renamed handler.
- `ReportBatchItemFailures`.
- Lambda timeout and SQS visibility timeout relationship.
- DLQ and maximum receive count.
- Required DynamoDB conditional-write permissions.
- EventBridge `PutEvents` permission limited to the target bus.
- Provider secret access limited to the required secret.
- Alarms for errors, ambiguity, DLQ depth, and queue age.

### Diff

```bash
cdk diff
```

Review specifically:

- No table replacement or deletion.
- No queue replacement.
- No EventBridge bus or public rule replacement.
- No broader IAM wildcard permissions.
- Handler path changes only to `order_processor.lambda_handler`.
- Expected environment variables for idempotency retention and event lease duration.
- Expected event source mapping update.

### Approval gate

Release approval requires:

- Provider idempotency parameter and retention guarantee verified from provider documentation.
- Queue retry duration below the configured safe idempotency window.
- Contract suite passing against existing consumers.
- Legacy-record query completed and ambiguous records identified.
- Rollback artifact tested.
- Security review of logging and IAM changes.
- No unexpected infrastructure replacement in the diff.

### Deployment

1. Deploy to a development account.
2. Process a test order and redeliver it concurrently.
3. Confirm one provider-side charge and one persisted payment ID.
4. Deploy to staging with the real provider sandbox and test EventBridge consumers.
5. Verify timeout-after-payment and event-publication recovery.
6. Deploy to production through a Lambda alias using a canary, such as 10% for ten minutes followed by 100%.
7. Do not replay existing DLQ messages during the deployment.
8. Stop the rollout automatically on:
   - Lambda error-rate increase.
   - `AmbiguousPayment` or invariant-violation alarms.
   - DLQ growth.
   - Provider idempotency conflicts.
   - Event contract failures.

### Production verification

For a synthetic production-safe order or approved test merchant:

1. Submit the order once.
2. Redeliver the same command.
3. Confirm DynamoDB contains:
   - One fingerprint.
   - One idempotency key.
   - `PAYMENT_SUCCEEDED`.
   - One provider payment ID.
   - `EVENT_PUBLISHED`.
4. Confirm the provider reports one financial transaction for the idempotency key.
5. Confirm the public `OrderCompleted` detail matches the golden contract.
6. Confirm no message body, payment token, or customer data appears in logs.
7. Monitor for at least the queue’s maximum retry interval:
   - Charge count by idempotency key.
   - Payment retries.
   - Event publish retries.
   - Lambda errors and duration.
   - Queue age and DLQ depth.
   - Ambiguous or legacy records.

The release is successful when redelivery and injected transient failures produce one provider-side charge per order, processing resumes from DynamoDB state, and the public event remains compatible.
