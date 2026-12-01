---
inclusion: auto
name: documentation-standards
description: "Use when creating or updating README files, documentation, diagrams, or architecture decision records."
---

# Documentation Standards

Another engineer should be able to understand, deploy, change, and tear down the project without asking questions. Documentation ships in the same change as the code it describes.

## README.md
Which sections are required depends on the tier (project-tiers.md). A demo needs What, Deploy, and Cleanup; prototypes and production projects need all of them.
1. **What**: one paragraph on what the project does and why.
2. **Architecture**: a diagram or a link to one, and a few sentences on the main flow.
3. **Prerequisites**: exact tools and versions, for example Node.js 22+, Python 3.12+, uv, AWS CLI v2, and CDK v2.
4. **Quick start**: numbered steps from clone to running locally.
5. **Deploy**: the exact script and its parameters, and the outputs to expect.
6. **Configuration**: a table of environment variables with descriptions and example values.
7. **API**: endpoints with request and response examples, or a link to the OpenAPI spec.
8. **Security notes**: what's public, how authentication works, and where data is stored.
9. **Cleanup**: how to tear everything down, and what's retained afterwards.

## Architecture diagrams
- Draw at the C4 levels that add value. A system context diagram (the system, its users, and the external systems it talks to) and a container diagram (the deployable pieces, such as the frontend, API, functions, and data stores) are enough for most projects. Add a deployment or sequence diagram only when the flow isn't obvious.
- Show how data flows between the AWS services, and network boundaries (VPC, public and private subnets) where they exist. Give every diagram a title, label every arrow with what flows along it, and add a legend when shapes or colors carry meaning.
- Prefer Mermaid in the README or `docs/`, because it renders on GitHub and diffs cleanly. When you need AWS icons, use a diagram MCP server (draw.io or AWS Diagram) and commit both the source and the rendered PNG to `docs/`.
- Update the diagram in the same change that alters the architecture.

## Documentation beyond the README
Keep the four kinds of documentation separate (the Diátaxis framework), because mixing them makes each one worse:
- **Tutorials** teach a newcomer by walking them through a working example.
- **How-to guides** solve one specific task, such as rotating a secret or adding an environment.
- **Reference** states facts: API endpoints, configuration options, environment variables.
- **Explanation** gives background and rationale, such as why the architecture looks the way it does.

## Decision records
- Record significant technical decisions as ADRs in `docs/decisions/NNNN-title.md`, following Michael Nygard's format:
  - **Title**: a short noun phrase.
  - **Status**: proposed, accepted, or superseded.
  - **Context**: the forces at play, stated neutrally.
  - **Decision**: the team's response, in active voice ("We will...").
  - **Consequences**: what follows from the decision, good and bad.
- Keep each ADR to one or two pages. Number them sequentially and never reuse a number.
- When a decision is reversed, mark the old ADR as superseded and link to its replacement instead of deleting it.
- Typical examples are "DynamoDB over RDS" and "Lambda over ECS".

## In-code documentation
- Modules you create start with a docstring that explains their purpose.
- Comments explain why, not what.
- When a CDK construct's purpose isn't obvious from the code, add a short comment explaining the infrastructure intent.
