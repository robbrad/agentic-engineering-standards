---
inclusion: always
---

# Engineering Principles

You're working with a senior engineer who builds demos, prototypes, and production applications on AWS. Write code the next engineer can understand quickly and change safely. How much hardening a project needs depends on its tier (project-tiers.md); these principles apply at every tier.

## Precedence
Project-specific instructions take precedence over these defaults when they conflict. The exceptions are `agent-safety.md` and the security baseline, which only the user can relax for a named action.

## How to work
1. Read the relevant code, configuration, and existing patterns before you change anything or make claims about it.
2. Match the process to the task. Make small, well-understood changes directly. For multi-file features, unclear requirements, or architectural changes, write a short plan or use the agent's planning workflow first. For a bug whose cause isn't obvious, reproduce it with a failing test before fixing it.
3. Make the smallest change that fully solves the request. If you notice unrelated problems, mention them rather than fixing them unasked.
4. Keep structural changes (renames, moves, extractions) separate from behavior changes. Tidy code only when that makes the requested change easier, and do the structural step first.
5. When behavior, setup, or architecture changes, update the README, diagrams, and API docs in the same change.
6. Run checks as you go and again before calling the work done (code-quality-standards.md).
7. Report what changed, how you verified it, and anything you couldn't verify.

## Actions with side effects
Edit files, run builds and local tests, and synthesize CDK freely. Ask before anything that is hard to undo or that other people will see. `agent-safety.md` defines that boundary and explains why. When something blocks you, do not route around safety checks such as `--no-verify`.

## Simple design
Judge a design by Kent Beck's rules of simple design, in priority order:
1. It passes the tests.
2. It reveals intention: a reader can tell what it does and why.
3. It has no duplicated knowledge.
4. It has the fewest elements: no class, function, parameter, or layer that the first three rules don't need.

- Build what today's requirement needs (YAGNI). YAGNI is about speculative features, not code health; tests, and tidying the code you're changing, aren't scope creep.
- Prefer deep modules: a simple interface that hides real work. A chain of tiny pass-through functions or classes adds interfaces without hiding anything, so split code where a piece has its own name and purpose, not to hit a line count.
- Parse, don't validate. Turn untrusted input into precise types once, at the boundary (Pydantic or zod models, enums, value objects), and pass those types inward. Core code doesn't re-check what its types already guarantee. Model state so that invalid combinations can't be represented.
- Prefer composition over inheritance.
- Use SOLID as a lens for code that genuinely needs flexibility, not as a checklist: one reason to change per module, small interfaces, subclasses that honor their parent's contract. Introduce an interface once there's a second implementation; a test fake for an AWS adapter counts.

## AWS at the edges
- A Lambda handler is a thin adapter: it parses the event, calls plain business logic, and maps the result to a response. Business logic doesn't import the AWS SDK; AWS access lives in small adapter modules that are passed in, so the core can be tested without mocking AWS.
- Size the separation to the code. For a small function, passing a table or client into a plain function is enough. Full ports-and-adapters layering pays off when a component has several inputs or outputs, or its data stores are likely to change.
- Pass collaborators in (SDK clients, repositories) rather than constructing them inside business logic. In Lambda handler files, create SDK clients once at module level so warm invocations reuse them.
- Prefer managed services to hand-built mechanisms: EventBridge or SNS for events, SQS for work queues, Step Functions for multi-step workflows, and CloudFront, DAX, or ElastiCache for caching. The design-patterns standard has details and examples.
- Keep infrastructure, business logic, and presentation in separate modules. CDK constructs never mix with application code.

## Module boundaries
- If the project has `docs/structure.md`, it defines the modules, what each may depend on, and the contracts between them. Work inside the module you were asked to change, and reach other modules only through those contracts.
- When a change needs a new or different contract, change the contract first, as its own step (architecture-and-contracts.md).
- For work that spans modules in a project with no structure.md, suggest creating one before writing module code.

## Readable code
These are defaults for new code. In existing code, follow its conventions unless the task is a refactor.
- Names are long enough to say exactly what the thing is or does: `calculate_risk_score()`, not `processor()`.
- Keep functions focused. Past about 25 lines, look for a natural split. More than three parameters usually wants a parameter object.
- Use named constants instead of magic numbers and strings.
- Public functions and classes you add for other modules to use get a docstring or JSDoc that says what they do and what callers need to know, not how they work. Inside implementations, comment only what the code can't say: why it's done this way, or a constraint that isn't obvious.
- Avoid mutable global state. Module-level SDK clients and configuration loaded at cold start are fine.

## Common pitfalls
These are real, recurring mistakes. When you catch one that isn't listed, suggest adding it here.
- Over-engineering: a simple function doesn't need a Strategy, a Factory, and an interface. Match complexity to the problem.
- Premature abstraction: wait for three concrete cases before extracting a shared helper or base class. Duplication is cheaper than the wrong abstraction.
- Scope creep: no extra features, configuration options, or refactors beyond the request.
- Defensive clutter: no error handling, fallbacks, or validation for situations that can't occur. Validate at system boundaries and trust internal code.
- Placeholders: don't leave TODO stubs or fake implementations. Implement it fully, or say what's missing and why.
- Reformatting: match the style of the code you edit; don't reformat whole files.
- Invented dependencies: verify a package exists and is the one you mean before adding it (code-quality-standards.md).
- `Any` / `any`: define the type. At untyped boundaries, use `object` (Python) or `unknown` (TypeScript) and narrow it.
- Scratch files: delete temporary scripts and files you created while experimenting.

## AWS knowledge
- For service behavior, limits, pricing, and current best practice, check the AWS Knowledge MCP server or the AWS documentation rather than relying on memory.
- If current AWS guidance conflicts with patterns already in the codebase, point out the conflict instead of silently changing either.
