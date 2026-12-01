---
inclusion: auto
name: design-patterns
description: "Use when deciding whether to introduce a design pattern or abstraction, or when implementing one."
---

# Design Patterns

Patterns are tools, not goals. Use one when it removes duplication, coupling, or rigidity you have today, and accept its indirection only when that benefit is clear. principles.md sets the ground rules: the simplest design first, AWS at the edges, and shared abstractions only after three concrete cases.

The snippets show the shape and trade-offs of each pattern, not a complete application. They still follow the security, contract, configuration, and testing standards. If a snippet and another standard ever disagree, follow the standard and report the inconsistency.

## Prefer AWS-native mechanisms

| Need | In-code pattern | Prefer |
|---|---|---|
| React to events | Observer | EventBridge, SNS, DynamoDB Streams |
| Queue work for later | Command queue | SQS with a dead-letter queue |
| Multi-step workflow or state machine | State | Step Functions |
| Cache reads | Caching proxy | CloudFront, API Gateway caching, DAX, ElastiCache |
| Request pipeline (auth, validation, logging) | Chain of responsibility | API Gateway authorizers and Powertools middleware |

## Selection guide

| Problem | Use | Notes |
|---|---|---|
| Object creation varies by a runtime value | Factory function | Dictionary dispatch |
| Many optional fields | Dataclass or Pydantic model with defaults | A Builder class is rarely needed in Python or TypeScript |
| An AWS or third-party response shape leaks into your code | Adapter | Map to domain types at the edge |
| One business operation spans several services | Facade | One class or function per business operation |
| Cross-cutting behavior (logging, tracing, error mapping) | Decorators and middleware | Powertools first |
| Interchangeable algorithms with two or more real implementations | Strategy | `Protocol` in Python, an interface in TypeScript |
| Work that runs later or elsewhere | Command | A typed message on SQS |

Rarely worth it here: Abstract Factory, Prototype, Bridge, Flyweight, Memento, Visitor (except CDK Aspects, which use it), Singleton (except module-level SDK clients in Lambda), and Template Method built on inheritance. Instead of a base handler class with overridable hooks, pass the varying step in as a function, or use the Powertools event handler, which already handles routing, validation, and error mapping.

## Factory function

```python
from collections.abc import Callable

REPOSITORIES: dict[str, Callable[[], OrderRepository]] = {
    "dynamodb": DynamoDBOrderRepository,
    "aurora": AuroraOrderRepository,
}


def create_order_repository(storage_type: str) -> OrderRepository:
    """Return the order repository for the configured storage type."""
    factory = REPOSITORIES.get(storage_type)
    if factory is None:
        raise ValueError(f"Unknown storage type: {storage_type}")
    return factory()
```

```typescript
const repositories: Record<string, () => OrderRepository> = {
  dynamodb: () => new DynamoDBOrderRepository(),
  aurora: () => new AuroraOrderRepository(),
}

/** Returns the order repository for the configured storage type. */
export function createOrderRepository(storageType: string): OrderRepository {
  const factory = repositories[storageType]
  if (!factory) throw new Error(`Unknown storage type: ${storageType}`)
  return factory()
}
```

## Model with defaults instead of a Builder

```python
from pydantic import BaseModel, Field


class ApiResponse(BaseModel):
    status_code: int
    body: dict[str, object]
    headers: dict[str, str] = Field(default_factory=dict)
    cache_ttl_seconds: int | None = None


response = ApiResponse(
    status_code=200,
    body={"data": items, "meta": {"requestId": request_id, "timestamp": timestamp}},
    cache_ttl_seconds=300,
)
```

## Adapter
Map AWS response shapes to domain types at the edge, so the rest of the code never sees them. The static types come from `boto3-stubs`, a development dependency, so their imports stay under `TYPE_CHECKING` and never run in Lambda.

```python
from __future__ import annotations

from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from mypy_boto3_cognito_idp.type_defs import AdminGetUserResponseTypeDef


class CognitoUserMappingError(ValueError):
    """Raised when a Cognito user lacks required domain attributes."""


def user_from_cognito(response: AdminGetUserResponseTypeDef) -> User:
    """Map a Cognito AdminGetUser response to the domain User."""
    attributes = {
        attr["Name"]: attr["Value"]
        for attr in response.get("UserAttributes", [])
        if "Value" in attr
    }
    try:
        email = attributes["email"]
        name = attributes["name"]
    except KeyError as error:
        raise CognitoUserMappingError(f"Missing required Cognito attribute: {error.args[0]}") from error
    return User(
        id=response["Username"],
        email=email,
        name=name,
        verified=attributes.get("email_verified") == "true",
    )
```

## Facade
One business operation across several services, behind one method. boto3 is synchronous, so the facade is too.

```python
from __future__ import annotations

from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from mypy_boto3_dynamodb.service_resource import Table
    from mypy_boto3_s3.service_resource import Bucket
    from mypy_boto3_sns.service_resource import Topic


class DocumentPublisher:
    """Publish a document: store the file, record its metadata, and announce it."""

    def __init__(self, bucket: Bucket, table: Table, topic: Topic) -> None:
        self._bucket = bucket
        self._table = table
        self._topic = topic

    def publish(self, document: Document) -> str:
        key = f"documents/{document.id}/{document.filename}"
        self._bucket.put_object(Key=key, Body=document.content)
        self._table.put_item(Item=document.to_item(s3_key=key))
        event = DocumentPublishedEnvelope.from_stored_document(document)
        self._topic.publish(Message=event.model_dump_json(by_alias=True))
        return key
```

This facade is not atomic across S3, DynamoDB, and SNS. Deterministic storage keys make the first two writes idempotent, but a retry can publish the announcement more than once. When partial state is recoverable, deterministic retries are usually simpler than compensation logic. Use this shape only when consumers deduplicate on an `eventId` stored with the document and reused by `from_stored_document`. When the database record and event must agree, persist an outbox record in the same database transaction and publish it separately.

## Decorators and middleware
For cross-cutting behavior in Lambda, stack the Powertools decorators on a thin handler and let the event handler do routing and error mapping. SDK clients and repositories are created once at module level.

```python
from collections.abc import Mapping
from datetime import UTC, datetime

import boto3
from botocore.config import Config
from aws_lambda_powertools import Logger, Metrics, Tracer
from aws_lambda_powertools.event_handler import APIGatewayRestResolver, Response, content_types
from aws_lambda_powertools.logging import correlation_paths
from aws_lambda_powertools.utilities.typing import LambdaContext

from orders.adapters import DynamoDBOrderRepository
from orders.domain import OrderNotFoundError, get_order
from orders.settings import settings

logger = Logger()
tracer = Tracer()
metrics = Metrics(namespace="Orders")
app = APIGatewayRestResolver()
aws_client_config = Config(
    connect_timeout=settings.aws_connect_timeout_seconds,
    read_timeout=settings.aws_read_timeout_seconds,
    retries={"mode": "standard", "max_attempts": settings.aws_max_attempts},
)
orders = DynamoDBOrderRepository(
    boto3.resource("dynamodb", config=aws_client_config).Table(settings.table_name)
)


def response_meta() -> dict[str, str]:
    return {
        "requestId": app.current_event.request_context.request_id,
        "timestamp": datetime.now(UTC).isoformat(),
    }


def authenticated_subject(claims: Mapping[str, object] | None) -> str:
    """Return the authenticated subject, failing closed on malformed context."""
    if claims is None:
        raise RuntimeError("Authorizer context has no claims")
    subject = claims.get("sub")
    if not isinstance(subject, str) or not subject:
        raise RuntimeError("Authorizer context has no subject")
    return subject


@app.get("/v1/orders/<order_id>")
@tracer.capture_method(capture_response=False)
def read_order(order_id: str) -> dict[str, object]:
    subject = authenticated_subject(
        app.current_event.request_context.authorizer.claims
    )
    order = get_order(orders, order_id, requested_by=subject)
    return {"data": order.model_dump(by_alias=True), "meta": response_meta()}


@app.exception_handler(OrderNotFoundError)
def handle_order_not_found(error: OrderNotFoundError) -> Response:
    logger.info("Order was not available to caller")
    return Response(
        status_code=404,
        content_type=content_types.APPLICATION_JSON,
        body={
            "error": {"code": "NOT_FOUND", "message": "Order not found", "details": []},
            "meta": response_meta(),
        },
    )


@logger.inject_lambda_context(correlation_id_path=correlation_paths.API_GATEWAY_REST)
@tracer.capture_lambda_handler(capture_response=False)
@metrics.log_metrics
def handler(event: dict[str, object], context: LambdaContext) -> dict[str, object]:
    return app.resolve(event, context)
```

Authentication belongs in the API Gateway authorizer rather than a handler decorator. Authorization for this order belongs in the domain call: `get_order` receives the authenticated caller and raises `OrderNotFoundError` when the order is missing or belongs to someone else, so another caller's order looks the same as a nonexistent one.

## Strategy
Use it when there are at least two real implementations, chosen at runtime.

```python
from __future__ import annotations

from collections.abc import Mapping
from enum import Enum
from typing import TYPE_CHECKING, Protocol

if TYPE_CHECKING:
    from mypy_boto3_sesv2 import SESV2Client
    from mypy_boto3_sns import SNSClient


class Channel(Enum):
    EMAIL = "email"
    SMS = "sms"


class Notifier(Protocol):
    """Sends a message to one recipient over one channel."""

    def send(self, recipient: str, message: str) -> None: ...


class EmailNotifier:
    """Sends notifications by email through Amazon SES."""

    def __init__(self, ses: SESV2Client, sender: str) -> None:
        self._ses = ses
        self._sender = sender

    def send(self, recipient: str, message: str) -> None:
        self._ses.send_email(
            FromEmailAddress=self._sender,
            Destination={"ToAddresses": [recipient]},
            Content={"Simple": {"Subject": {"Data": "Notification"}, "Body": {"Text": {"Data": message}}}},
        )


class SmsNotifier:
    """Sends notifications by SMS through Amazon SNS."""

    def __init__(self, sns: SNSClient) -> None:
        self._sns = sns

    def send(self, recipient: str, message: str) -> None:
        self._sns.publish(PhoneNumber=recipient, Message=message)


def notify(user: User, message: str, notifiers: Mapping[Channel, Notifier]) -> None:
    """Send a message to the user over their preferred channel."""
    notifiers[user.preferred_channel].send(user.contact, message)
```

## Command
A typed message describes work to do later, and a handler with its dependencies passed in performs it.

```python
from pydantic import BaseModel


class CreateOrder(BaseModel):
    """A request to create an order, delivered through SQS."""

    customer_id: str
    items: list[OrderItem]
    idempotency_key: str


class CreateOrderHandler:
    """Creates an order from a CreateOrder command."""

    def __init__(self, orders: OrderRepository) -> None:
        self._orders = orders

    def handle(self, command: CreateOrder) -> str:
        order = Order.create(command.customer_id, command.items)
        return self._orders.save_with_event(
            order,
            event=OrderCreated(order_id=order.id),
            idempotency_key=command.idempotency_key,
        )
```

The SQS-triggered Lambda parses each record into `CreateOrder` and calls the handler. `save_with_event` is one deep repository operation: it conditionally saves the order and a versioned outbox event in the same DynamoDB transaction, returns the stored order ID for an identical replay, and raises a conflict when the key is reused with different input. A separate publisher delivers the outbox event and reuses its `eventId` on retries. Powertools Batch reports failed records individually. The caller-scoped idempotency key prevents duplicate orders when SQS redelivers a message.

## Caching proxy
In Lambda, an in-memory cache lives only as long as one execution environment, and concurrent environments don't share it. Use one only for data that can be up to `ttlMs` stale; when every caller must see the same data, use DAX or ElastiCache.

```typescript
/** Caches users from another repository for a short time, with a bounded number of entries. */
export class CachedUserRepository implements UserRepository {
  private readonly cache = new Map<string, { user: User; expiresAt: number }>()

  constructor(
    private readonly delegate: UserRepository,
    private readonly ttlMs = 60_000,
    private readonly maxEntries = 1_000,
  ) {}

  async getById(id: string): Promise<User> {
    const cached = this.cache.get(id)
    if (cached && cached.expiresAt > Date.now()) return cached.user

    const user = await this.delegate.getById(id)
    this.cache.delete(id)
    this.evictOldestIfFull()
    this.cache.set(id, { user, expiresAt: Date.now() + this.ttlMs })
    return user
  }

  private evictOldestIfFull(): void {
    if (this.cache.size < this.maxEntries) return
    const oldestKey = this.cache.keys().next().value
    if (oldestKey !== undefined) this.cache.delete(oldestKey)
  }
}
```
