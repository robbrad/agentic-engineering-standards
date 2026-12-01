# Agentic Engineering Standards

Opinionated, vendor-neutral engineering standards for coding agents, with an AWS-focused Kiro adapter.

This repository records decisions that a capable coding agent cannot infer reliably from a codebase: project tier, architecture boundaries, security defaults, testing responsibilities, documentation, Git workflow, deployment approval, and cleanup. The goal is coherent delivery across a substantial change rather than isolated code-style compliance.

> These are personal working conventions. They are not official guidance from AWS, Kiro, Anthropic, or any other vendor. Review and adapt them for your organization, stack, controls, and risk tolerance.

## Current support

| Adapter | Status | Location |
|---|---|---|
| Kiro | Generated and installation-checked; inclusion activation not integration-tested | `adapters/kiro/` |
| Claude Code | Planned | Not included in this release |
| AGENTS.md | Planned | Not included in this release |

Only the Kiro adapter is implemented. CI verifies generation, metadata, and installation; it does not integration-test Kiro's `auto` or `fileMatch` activation. The vendor-neutral standards are the source of truth. Generated adapter files must not be edited directly.

## Prerequisites

- Git
- Bash 3.2 or later
- Python 3.12, matching CI

## Install the Kiro adapter

Clone the repository:

```shell
git clone https://github.com/robbrad/agentic-engineering-standards.git
cd agentic-engineering-standards
```

Install globally for all Kiro workspaces:

```shell
./install.sh
```

Or install in one workspace:

```shell
./install.sh /path/to/project
```

The workspace path must already exist and must not itself be a symbolic link. The installer resolves parent path components before writing. The installer:

- copies the generated adapter to `~/.kiro/steering/` or `<project>/.kiro/steering/`;
- backs up changed files before replacing them;
- leaves an existing `aws-config.md` untouched;
- creates `aws-config.md` from the placeholder template on a first install.

Review the files and edit `aws-config.md` before running AWS or CDK commands.

## Repository structure

```text
standards/                  Vendor-neutral engineering decisions
adapters/kiro/              Generated Kiro steering and installer
config/kiro-adapter.json    Kiro inclusion metadata
scripts/                    Adapter build and release verification
docs/                       Article source and experiment notes
.kiro/steering/structure.md Repository module map
```

The repository has no runtime API or event contracts. Its boundaries are generated-file boundaries: standards flow into adapters through the build script, and adapters never flow back into standards.

## Change the standards

1. Edit files under `standards/`.
2. Update `config/kiro-adapter.json` if Kiro loading metadata changes.
3. Regenerate the adapter:

   ```shell
   python3 scripts/build_kiro_adapter.py
   ```

4. Run the release checks:

   ```shell
   python3 scripts/verify_release.py
   ```

CI confirms that generated files are current, examples parse, the installer works in isolation, the article remains below 40,000 characters, and common private or internal identifiers are absent.

## Article

The appendix-free article source is in [`docs/kiro-steering-v2-article.md`](docs/kiro-steering-v2-article.md). It links to this repository rather than embedding approximately 72,000 characters of generated steering files.

## License

Licensed under the Apache License, Version 2.0. See [`LICENSE`](LICENSE).
