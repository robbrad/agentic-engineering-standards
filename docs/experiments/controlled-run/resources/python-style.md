---
inclusion: fileMatch
fileMatchPattern:
  - "**/*.py"
  - "**/pyproject.toml"
---

# Python Style

These are team decisions beyond what ruff and the type checker enforce. In existing code, follow its conventions.

## Types
- Type every function signature, and keep the project's type checker clean.
- Accept abstract types and return concrete ones: parameters take `Iterable`, `Sequence`, or `Mapping`, and functions return `list`, `dict`, or a specific class. Avoid union return types, because they force an `isinstance` check on every caller.
- Use built-in generics (`list[str]`) and `X | None`. For a value that can be anything, use `object`, not `Any`.
- Represent closed sets of values with `Enum` or `Literal`, and let types rule out invalid states instead of checking for them at runtime.

## Data
- Data that crosses a boundary (API requests and responses, events, stored items, configuration) is a Pydantic model, parsed once at the edge.
- Internal value objects are frozen dataclasses: `@dataclass(frozen=True, slots=True)`.
- Times are timezone-aware UTC: `datetime.now(UTC)`. `datetime.utcnow()` has been deprecated since Python 3.12 and returns a naive value.
- Money and other exact quantities use `Decimal`, never `float`. boto3 already returns DynamoDB numbers as `Decimal`.
- File paths use `pathlib.Path`.

## Errors
- Each package defines one base exception (for example `OrdersError`) and specific subclasses for expected failures.
- When wrapping a lower-level error, keep the cause: `raise OrderNotFoundError(order_id) from error`.

## Code
- Application code logs through the logger, never `print`.
- Keep comprehensions to one loop and a simple condition; anything more complex is clearer as a loop.

## Ruff baseline for new projects
This enables bug, modernization, simplification, pathlib, timezone, security, and stray-print checks alongside the defaults.

```toml
[tool.ruff]
target-version = "py312"

[tool.ruff.lint]
select = ["E", "W", "F", "I", "B", "UP", "SIM", "C4", "PTH", "DTZ", "S", "T20", "RUF"]

[tool.ruff.lint.per-file-ignores]
"tests/**" = ["S101"]
```
