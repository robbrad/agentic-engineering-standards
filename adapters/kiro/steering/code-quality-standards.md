---
inclusion: always
---

# Code Quality Standards

## Verify as you go
Run the checks that apply while you work, not only at the end, because a failure is cheapest to fix right after the edit that caused it. Fix what fails, and report the results:
- Build or compile.
- The project's configured linters, formatters, and type checkers (typically `ruff check`, `ruff format`, and `mypy` or `pyright` for Python; `eslint`, `prettier`, and `tsc --noEmit` for TypeScript). Run the formatter only on files you changed, and don't introduce one to an existing project unasked.
- Tests for the code you touched. New behavior gets tests, and a bug fix starts with a test that fails without the fix.
- Infrastructure changes: `cdk synth` (which runs cdk-nag) and `cdk diff`. Deploying needs the user's confirmation (`agent-safety.md`).
- API changes: check request and response shapes against the contract.
- Production-tier, internet-facing code: also run a security scanner (ruff's `S` rules, Semgrep).

Tests verify the solution; they don't define it. Never weaken, skip, or delete a test, or special-case inputs, to make it pass. If a test looks wrong, say so. The same applies to other checks: do not silence a linter, type checker, or cdk-nag rule to get a clean run. A justified suppression covers one rule in one place, states the reason beside it, and appears in your report. If you couldn't run a check because of missing dependencies, credentials, or environment, say which one and why.

## Errors and resilience
- Handle an error where you can do something useful with it: translate it, retry it, or add context. Let everything else propagate to one top-level handler that logs it and returns a proper response.
- Never swallow exceptions silently. Catch specific exception types, never a bare `except:`.
- Map expected failures to domain errors. For example, turn a DynamoDB `ConditionalCheckFailedException` into an `OrderAlreadyExistsError` that the API layer returns as 409.
- Give every remote call an explicit timeout, sized from the dependency's normal latency and shorter than the caller's own timeout. SDK defaults are often far longer than a Lambda timeout; boto3 waits up to 60 seconds to connect and another 60 to read.
- Retry at one layer only, because retries multiply across layers. AWS SDK clients already retry throttling and transient errors with exponential backoff and jitter, so tune them with `retry_mode` and `max_attempts` rather than wrapping calls in your own loops. Don't add retries where SQS redelivery, Step Functions, or the caller already retries, and retry only idempotent operations.
- Fail fast rather than adding fallback paths. A fallback runs only during failures, so it's rarely tested; make the primary path reliable and surface the error instead.
- Validate at system boundaries: API input, environment configuration, queue messages, and third-party API responses.
- TypeScript: handle every promise rejection; no floating promises.

## Logging
- Use structured JSON logs: Powertools Logger in Lambda (`aws-lambda-powertools` for Python, `@aws-lambda-powertools/logger` for TypeScript), `structlog` or `pino` elsewhere. Put values in fields, not interpolated into the message.
- Finish each unit of work (request, message, job) with one summary entry: outcome, latency, the dependencies called with their latency and status, and the request ID. Powertools `inject_lambda_context` adds the request ID; propagate trace IDs to downstream calls.
- Keep client errors (bad input, 4xx) distinguishable from server errors (bugs and dependency failures, 5xx) in logs and metrics.
- Levels: DEBUG for development detail, INFO for significant events, WARNING for recoverable problems, ERROR for failures that need attention.
- Never log secrets, tokens, or personal data. Add fields deliberately rather than logging whole payloads. Traces count as logs here: do not let a tracer capture request or response bodies that carry those values.

## Configuration
- Runtime configuration comes from environment variables, validated at startup so a missing value fails fast with a clear message: a `pydantic-settings` `BaseSettings` model in Python, `zod` in TypeScript.
- Secrets come from Secrets Manager or SSM Parameter Store, never from code or committed files. An environment variable carries the secret's name or ARN, never its value (`security-wellarchitected.md`).
- Keep a `.env.example` that lists every variable with a description.

## Dependencies
- Before adding a library, check whether the project already has one that does the job, or whether 20 lines of code would do.
- Verify every new package before installing it. AI assistants invent plausible package names, and attackers register them. Check that:
  - it exists on the official registry under exactly that name, and isn't a look-alike of a more popular package;
  - it has released in the last year and is widely used;
  - it has no known serious vulnerabilities, and has an OSI-approved license.
- Install packages with the language's official package manager.
- Commit lockfiles: `uv.lock` or a pinned `requirements.txt`; `package-lock.json` or `pnpm-lock.yaml`. In production, pin container base images by digest.
- Run `pip-audit` and `npm audit` in CI.

## Observability
How much to add depends on the project tier (project-tiers.md).
- Tracing: Powertools Tracer (`@tracer.capture_lambda_handler` in Python, `@aws-lambda-powertools/tracer` in TypeScript) with active tracing on Lambda and API Gateway.
- Metrics: Powertools Metrics for business events, such as orders created or payments failed.
- Production alarms: error rate, p99 latency, throttles, and DLQ depth, each wired to an action.

## Event handlers
- Make handlers for asynchronous and queue-triggered events idempotent, because events can arrive more than once (Powertools Idempotency).
- Use partial batch responses for SQS, Kinesis, and DynamoDB Streams so one bad record does not force the default whole-batch retry behavior (Powertools Batch). The event source mapping must opt in with the service's partial-failure response type, `ReportBatchItemFailures`; otherwise Lambda ignores the response and, because the function returned successfully, failed records count as processed and may be lost. For SQS, prove the wiring with a test in which one failed record is retried while successful records are not. For ordered streams, prove where processing stops and which failed or unprocessed records are retried.
