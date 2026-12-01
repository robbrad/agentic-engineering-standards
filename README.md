# Agentic Engineering Standards

Opinionated engineering standards for coding agents building on AWS with Python, TypeScript, and CDK. The sources are agent-neutral Markdown; this release ships one generated adapter, for Kiro.

This repository records decisions that a capable coding agent cannot infer reliably from a codebase: project tier, architecture boundaries, security defaults, testing responsibilities, documentation, Git workflow, deployment approval, and cleanup. The goal is coherent delivery across a substantial change rather than isolated code-style compliance.

> These are personal working conventions. They are not official guidance from AWS, Kiro, Anthropic, or any other vendor. Review and adapt them for your organization, stack, controls, and risk tolerance.

## Why standards exist

Product documentation tells an agent what a tool can do today. Engineering standards tell it which choices to make, when to make them, what evidence good work requires, and why those practices exist.

The pack preserves engineering judgment that product manuals do not: simple design, characterization and regression testing, safe refactoring, contract-first boundaries, idempotency, retry ownership, dependency inversion, least privilege, observability, decision records, documentation discipline, reviewable changes, and tests divided by what they prove. Volatile APIs, versions, limits, and syntax remain linked to primary sources rather than replacing that judgment.

A durable rule should let an engineer or agent recover its intent when the exact situation changes. It states the decision and why it matters, then adds the trigger, proof, or legitimate exception when those change what good work looks like.

## Current support

| Adapter | Status | Location |
|---|---|---|
| Kiro | Available; generation, installation, and safety `always` activation checked | `adapters/kiro/` |
| Claude Code | Planned | Not included in this release |
| AGENTS.md | Planned | Not included in this release |

Only the Kiro adapter is implemented. CI verifies generation, metadata, and installation. A retained Kiro CLI run verifies `always` inclusion for the safety standard through workspace and global installation paths. Kiro's `auto` and `fileMatch` activation remain untested. The standards are the source of truth. Generated adapter files must not be edited directly.

## Installation prerequisites

- Git
- Bash 3.2 or later

## Install the Kiro adapter

Clone the repository:

```shell
git clone https://github.com/robbrad/agentic-engineering-standards.git
cd agentic-engineering-standards
```

Install in one workspace, which is recommended:

```shell
./install.sh /path/to/project
```

Or install the standards globally for all Kiro workspaces:

```shell
./install.sh
```

The workspace path must already exist and must not itself be a symbolic link. The installer resolves parent path components before writing. It:

- copies the 17 generated standards to `<project>/.kiro/steering/`, `$KIRO_HOME/steering/` when `KIRO_HOME` is set, or `~/.kiro/steering/`;
- backs up changed files before replacing them;
- backs up and removes an `aws-config.md.example` left by an earlier release;
- creates workspace `aws-config.md` from `templates/aws-config.md` when the project has none;
- leaves an existing workspace `aws-config.md` untouched;
- never creates `aws-config.md` during a global install because one account, profile, and tier should not silently apply to every workspace;
- backs up and removes a legacy global `aws-config.md`, preserving its values for migration into each workspace.

Fill in workspace `aws-config.md` before asking the agent to run AWS or CDK commands. Until every placeholder is replaced, the agent treats the target and tier as undeclared and asks.

## Repository structure

```text
standards/                  Agent-neutral engineering decisions
templates/                  Project files copied by installers, never loaded as standards
adapters/kiro/              Generated Kiro steering, templates, and installer
config/kiro-adapter.json    Kiro inclusion metadata
scripts/                    Adapter build and release verification
docs/sources.md             Product claims, primary sources, and verification status
docs/                       Article source and experiment evidence
.kiro/steering/structure.md Repository module map
```

The repository has no runtime API or event contracts. Its boundaries are generated-file boundaries: standards flow into adapters through the build script, and adapters never flow back into standards.

## Change the standards

Contributors need Python 3.12, matching CI.

1. Edit files under `standards/`.
2. Update `config/kiro-adapter.json` if Kiro loading metadata changes.
3. Update `docs/sources.md` when a rule depends on current product behavior.
4. Regenerate the adapter:

   ```shell
   python3 scripts/build_kiro_adapter.py
   ```

5. Run the release checks:

   ```shell
   python3 scripts/verify_release.py
   ```

CI confirms that generated files and templates are current, examples parse, safety-critical example markers remain present, the installer works in isolation, controlled-run evidence hashes match, the article remains below 40,000 characters, and common private or internal identifiers are absent.

## Known limitations

- These standards guide a model; they are not a hard security boundary. Tool permissions, platform controls, and human approval still enforce consequential actions.
- Kiro's `auto` and `fileMatch` activation is not integration-tested. A retained one-run check verifies `always` inclusion for `agent-safety.md` through workspace and global installation paths.
- Code examples in the standards are parsed and checked for safety-critical markers, not executed as complete applications. The surrounding standard remains authoritative.
- Product facts not checked against a primary source remain marked pending in `docs/sources.md`.
- Tier describes the project. Per-stage hardening for disposable and production deployments is not fully modeled yet.
- Apart from the named configuration template, the installer does not remove files that a later release drops.

## Article and evidence

The appendix-free article source is in [`docs/kiro-steering-v2-article.md`](docs/kiro-steering-v2-article.md). Its controlled comparison retains prompts, configurations, exact steering snapshots, raw outputs, hashes, a predeclared rubric, and line-cited scoring under [`docs/experiments/controlled-run/`](docs/experiments/controlled-run/).

## License

Licensed under the Apache License, Version 2.0. See [`LICENSE`](LICENSE).
