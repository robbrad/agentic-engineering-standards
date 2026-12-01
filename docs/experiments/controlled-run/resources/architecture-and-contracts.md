---
inclusion: auto
name: architecture-and-contracts
description: "Use when designing or changing interfaces between modules or services, adding a module, splitting work across agents, or setting up contract and boundary checks."
---

# Architecture and Contracts

Code written in different sessions, or by different agents, fits together only when every boundary between modules is defined once, written down in the repository, and checked by tools. Conventions make modules look alike; contracts make them compatible.

## The project map
Every project with more than one module keeps `docs/structure.md`, which agents and contributors can read. It lists:
- the project tier;
- each module, with its path, responsibility, the data it owns, and what it may depend on;
- each contract, with its file, source of truth, producer, and consumers;
- the commands that check contracts and boundaries.

If work spans modules and the project has no structure map, propose and agree one before writing module code. A change that adds a module, a contract, or a dependency updates the map in the same change.

## Boundaries
- A module talks to another module only through a contract: an HTTP API, an event, a queue message, or a typed interface published in `contracts/`. It never imports another module's internals or reads another module's tables.
- Each piece of data has one owning module. Other modules get it through that module's API or events.
- Shared code holds only cross-cutting utilities with no business rules. Domain concepts that several modules need are defined in a contract, not in shared code.

## Contracts
- Every contract is a committed file in `contracts/` at the repository root: `contracts/openapi.yaml` (or `.json`) for HTTP APIs, and `contracts/events/<event-name>.v<major>.json` (JSON Schema, draft 2020-12) for events and queue messages.
- A contract file is either written by hand or exported from the producer's models (Pydantic or zod); structure.md records which. Either way, the committed file is what other modules build against.
- Consumers generate their types from contract files (`openapi-typescript`, `json-schema-to-typescript`, `datamodel-code-generator`) instead of writing them by hand.
- Every event schema has at least one realistic example in `examples`. Producer tests validate what they publish against the schema, and consumer tests parse the schema's examples, so both sides are tested against the same file.

## Event envelope
All events and queue messages share one shape, so every consumer can route, deduplicate, and version them the same way:

```json
{
  "eventId": "0f8fad5b-d9cb-469f-a165-70867728950e",
  "eventType": "OrderPlaced",
  "version": 1,
  "occurredAt": "2026-10-30T12:00:00Z",
  "producer": "orders",
  "data": { "orderId": "ord-123", "total": "42.50", "currency": "USD" }
}
```

- `eventId` is unique per event, and consumers deduplicate on it.
- On EventBridge, set `source` to `<project>.<producer>`, set `detail-type` to the `eventType`, and put the envelope in `detail`. On SQS or SNS, the envelope is the message body.
- Field names are camelCase, times are ISO 8601 in UTC, and money is a decimal string plus a currency code.

## Changing a contract
- Within a version, change a contract only by adding things: optional fields, new endpoints, new event types. Removing or renaming a field, changing its type, or making a required field optional breaks consumers.
- A breaking change gets a new version: a `/v2` path for HTTP, an `order-placed.v2.json` file for an event. The producer publishes both versions until every consumer listed in structure.md has moved, and an ADR records when the old version is retired.
- Consumers are tolerant readers: they ignore fields they don't use, and handle enum values they don't recognize with a default branch.
- A contract change is its own step, before any implementation: update the contract (or its source model), regenerate types, run the checks, and commit. Then change producers and consumers. A contract never changes quietly inside a feature.

## Splitting work across sessions or agents
1. Agree on the module map and the contracts first, in one session, and commit them.
2. Build a walking skeleton: the thinnest end-to-end path through every module (one request, one event, one consumer), with an integration test that passes against a deployed stack. This proves the wiring before anyone builds features.
3. Give each later session or agent one module plus the contracts it uses. A session changes only its own module. If it needs a contract change, it stops and proposes the change.
4. Merge at least daily, and run the contract checks and integration tests on every merge, so mismatches surface within a day.
5. One session or person owns the plan and the contracts, and reviews every contract change.
6. Record every interface decision in the repository, as a contract change, a structure.md update, or an ADR. A decision that exists only in a chat is lost to the next session.

## Checks
Instructions can't guarantee compatibility; automated checks can.
- CI verifies that exported contracts and generated types are current.
- CI checks backward compatibility against the main branch with tools such as oasdiff for OpenAPI and a JSON Schema compatibility checker for events.
- Module-boundary checks use import-linter for Python or dependency-cruiser for TypeScript where those languages are present.
- Contract checks and integration tests run on every pull request.
- Automation in the agent tool may run the same checks after relevant edits, but deployment and deletion still require the confirmation defined in `agent-safety.md`.
