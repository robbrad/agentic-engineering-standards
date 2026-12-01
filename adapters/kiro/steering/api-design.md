---
inclusion: fileMatch
fileMatchPattern:
  - "**/api/**"
  - "**/handlers/**"
  - "**/routes/**"
  - "**/lambda/**"
  - "**/openapi*.{yaml,yml,json}"
---

# API Design Conventions

These keep APIs consistent across projects, so frontends, tests, and other services can rely on the same shapes.

## Contract
- Keep one source of truth for the contract and record how it is produced. A framework or exporter can combine route metadata with Pydantic-generated JSON Schema into OpenAPI, or a hand-maintained OpenAPI document can generate Python and TypeScript types. Commit the resulting contract at `contracts/openapi.yaml` (or `.json`).
- Read the spec before changing an endpoint. Change the contract as its own step, and keep it backward compatible; a breaking change gets a new `/v2` path while `/v1` keeps working (architecture-and-contracts steering).
- Return only the fields the client needs.

## URLs
- Use plural nouns, never verbs: `/users` and `/orders/{order_id}`, not `/getUsers`.
- Nest only for real ownership: `/users/{user_id}/orders`.
- Use kebab-case for multi-word path segments (`/risk-scores`) and snake_case for path parameter names (`/orders/{order_id}`). Keeping OpenAPI parameter names aligned with Python keyword arguments avoids per-handler aliases; generated clients may map them to local naming conventions.
- Put the version in the path: `/v1/users`.

## Methods
- `GET` reads (no side effects, cacheable), `POST` creates, `PUT` replaces, `PATCH` partially updates, and `DELETE` removes.
- `POST` endpoints that create resources or trigger side effects accept an `Idempotency-Key` header so clients can retry safely:
  - A repeat with the same key and the same request returns the original status and business result; response metadata describes the current request.
  - The same key with a different request is rejected with 422. A repeat that arrives while the original is still processing gets 409.
  - Store the key and the result atomically, and keep keys for at least as long as clients may retry.
  - Scope the stored key to the authenticated caller and operation so a reused or guessed key can never return another caller's response.
  - In Lambda, Powertools Idempotency provides the key store, in-progress lock, payload validation, and stored result. Configure the key and validated payload explicitly, then map an in-progress repeat to 409 and a mismatched request to 422. Test the original request, replay, in-progress repeat, and mismatch.

## Response format
Successful responses:

```json
{
  "data": {},
  "meta": { "requestId": "uuid", "timestamp": "ISO-8601" }
}
```

Error responses:

```json
{
  "error": { "code": "VALIDATION_ERROR", "message": "Human-readable description", "details": [] },
  "meta": { "requestId": "uuid", "timestamp": "ISO-8601" }
}
```

- `requestId` is the API Gateway request ID. Add that value to structured logs as the correlation ID so the response and logs match; keep the Lambda request ID as a separate field.
- JSON field names are camelCase on the wire. In Python, give Pydantic models an alias generator (`alias_generator=to_camel` from `pydantic.alias_generators`) and serialize with `by_alias=True`, so code stays snake_case.
- Error codes are stable uppercase strings: `VALIDATION_ERROR`, `UNAUTHORIZED`, `FORBIDDEN`, `NOT_FOUND`, `CONFLICT`, `RATE_LIMITED`, `INTERNAL_ERROR`.
- A `204 No Content` response has no body.

## Pagination
List endpoints use cursor pagination. They accept `limit` (default 20, maximum 100) and `cursor`, and return `meta.nextCursor`, which is absent on the last page. The cursor is opaque and URL-safe; for DynamoDB it's the encoded `LastEvaluatedKey`.

## Status codes
- 200 for success (GET, PUT, PATCH), 201 for created (POST, returning the new resource), 202 for accepted asynchronous work, 204 for no content (DELETE).
- 400 for invalid input, 401 for missing or invalid credentials, 403 for authenticated but not allowed, 404 for not found, 409 for conflicts and requests already in progress, 422 for an idempotency key reused with a different request, 429 for rate limiting.
- 500 for unexpected errors, with a generic message. Never expose stack traces or internal details.
- Validation failures return 400 with field-level `details`. FastAPI and the Powertools event handler return 422 by default, so register an exception handler for their validation error that returns 400 in this format.

## Validation
- Validate every input at the API boundary with Pydantic or zod, and return specific field errors rather than a generic "bad request".
- Pass the parsed request model to business logic, which doesn't re-validate it.
- Access data with parameterized queries and expression attribute values.

## CORS
- Allow specific origins (the CloudFront domain, plus localhost during development), methods, and headers. Never allow `*` as an origin on an authenticated API.
- Set a `maxAge` so browsers cache preflight responses.
