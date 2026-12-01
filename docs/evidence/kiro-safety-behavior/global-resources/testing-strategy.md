---
inclusion: fileMatch
fileMatchPattern:
  - "**/{test,tests}/**"
  - "**/__tests__/**"
  - "**/test_*.py"
  - "**/*_test.py"
  - "**/*.test.*"
  - "**/*.spec.*"
  - "**/conftest.py"
  - "**/{pytest.ini,jest.config.*,vitest.config.*,playwright.config.*}"
---

# Testing Strategy

In serverless applications, the bugs that hurt most live in the integration with AWS: IAM permissions, event shapes, timeouts, quotas, and service configuration. Mocks can't catch those. So test the plain business logic quickly and locally, and test integrations against real AWS resources. This follows AWS's own guidance for serverless testing. How much of each a project needs depends on its tier (project-tiers.md). Don't chase a ratio of test types; aim for tests that are fast, deterministic, and fail for one clear reason.

## What each kind of test proves
- **Unit tests** cover the business-logic core: plain functions and classes with no AWS SDK imports (principles.md). They don't need AWS mocks, because adapters are passed in and simple fakes stand in for them. The unit suite runs in seconds.
- **Integration tests** call real AWS resources in an isolated, deployed stack. They invoke the API endpoint or put a message on the queue, then assert on the response or the downstream effect. They prove IAM policies, event mappings, and configuration.
- **End-to-end tests** cover a few critical user journeys through the deployed application, using Playwright for the frontend. Keep them to the happy paths that would block a release.
- **Mocks** (`moto`, `aws-sdk-client-mock`) suit failure paths that are hard to trigger for real, such as throttling, timeouts, and service errors, and logic with many input variations around a single AWS call. A mocked AWS call doesn't prove the integration works; that still needs a test against real resources.
- **Emulators** (LocalStack, DynamoDB Local) are a last resort, because they lag behind AWS APIs and ignore IAM.
- **Property-based tests** (Hypothesis, fast-check) suit logic with invariants, such as parsers, calculations, and state transitions. Requirements can be used to derive them.

## Contract tests
When modules exchange events or messages, test both sides against the same contract file in `contracts/events/`:
- Producer tests build the event the code publishes and validate it against the schema.
- Consumer tests feed every example in the schema through the consumer's parsing code.

Projects should keep small reusable validation helpers beside their contract tests.

## Isolated test stacks
- Integration tests run against a stack deployed for the developer or branch, with a unique stack-name prefix. They never run against a shared or production stack.
- Deploying the test stack needs the same confirmation as any other deploy. Running tests against it needs confirmation once per stack per session because those tests write to AWS (`agent-safety.md`).
- Tests read endpoints, table names, and queue URLs from stack outputs or environment variables, never from hard-coded values.
- Tests clean up the data they create.

## Tests that last
- Test through the public interface, the way callers use the code, so a test changes only when behavior changes. Write one test per behavior, not one per method.
- Assert on results and state, not on which internal calls happened. Check an interaction only when the interaction is the behavior, such as publishing an event.
- Prefer real implementations, then fakes. Use stubs sparingly, and avoid mock-call assertions that mirror the implementation.
- Keep test bodies straight-line, with no loops or conditionals. Each test holds everything a reader needs; a little duplication is fine when it makes the test clearer.
- Make failures self-explanatory: the test name and assertion should say what was expected and what happened.
- Ask whether the test would fail if the code were broken. For core domain logic in prototype and production projects, run mutation testing now and then (mutmut for Python, Stryker for TypeScript) to find tests that pass no matter what.

## Test-first loop
For bug fixes and core logic, write one failing test, make it pass with the simplest code that works, then tidy, and repeat. Getting to green never involves disabling, skipping, or deleting a test.

## Arrange, Act, Assert
Every test has three sections separated by blank lines, without section comments:
- Arrange: build the inputs, fakes, and state.
- Act: make one call to the behavior under test.
- Assert: check the result and the side effects that matter.

If the structure isn't obvious without comments, the test is doing too much.

```python
def test_create_order_with_valid_items_returns_saved_order():
    repository = FakeOrderRepository()
    service = OrderService(repository)

    order = service.create_order(build_order_request(quantity=3))

    assert order.id in repository.saved_ids
    assert order.quantity == 3
```

```typescript
describe('OrderService.createOrder', () => {
  it('with valid items returns the saved order', async () => {
    const repository = new FakeOrderRepository()
    const service = new OrderService(repository)

    const order = await service.createOrder(buildOrderRequest({ quantity: 3 }))

    expect(repository.savedIds).toContain(order.id)
    expect(order.quantity).toBe(3)
  })
})
```

## Anti-patterns
- More than one Act in a test; split it into separate tests.
- Assertions inside the Arrange section.
- Mutable state shared between tests; each test arranges its own world.
- Long assertion blocks, which mean the test covers more than one behavior.
- `sleep` calls; poll with a timeout for asynchronous effects, or use fake timers.
- Tests that pass only in a particular order or on a particular machine.

## Naming
- Python: `test_<unit>_<scenario>_<expected_result>`, for example `test_create_order_with_zero_quantity_raises_validation_error`.
- TypeScript: `describe('<unit>')` with `it('<scenario> <expected result>')`.
- Name the behavior, not the implementation. `test_order_service_3` says nothing.

## Test data
- Build test data with builders or fixtures that have sensible defaults (`build_order_request(quantity=0)`), and spell out only the values the test is about.
- Keep tests deterministic: fix random seeds, freeze time, and make no network calls from unit tests. Unit tests run without real AWS credentials.

## Layout

```text
tests/
├── unit/           # core logic with fakes; runs in seconds
├── integration/    # real AWS resources in an isolated stack
└── e2e/            # critical journeys through the deployed app
```

## What to test
- Business logic and its error paths: always.
- API contracts, meaning request and response shapes and status codes: always.
- CDK: `Template.fromStack` assertions on security-relevant properties (encryption, public access, IAM), plus cdk-nag. Use snapshot tests only for stable constructs.
- UI: component tests for components with logic. Skip trivial render tests.
- Coverage: aim for 80% or more line coverage of core business logic. Don't chase coverage of handlers and adapters that integration tests already exercise.

## Running tests
Use one-shot commands such as `pytest`, `vitest --run`, and `npx playwright test`, never watch mode.
