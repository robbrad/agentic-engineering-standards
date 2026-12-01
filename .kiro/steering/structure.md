---
inclusion: always
---

# Repository structure

## Modules

| Path | Responsibility | May depend on |
|---|---|---|
| `standards/` | Agent-neutral engineering decisions and examples | Nothing under `adapters/` |
| `templates/` | Project configuration copied by an adapter, never loaded as standards | Nothing under `adapters/` |
| `config/` | Adapter-specific loading metadata | Standard filenames |
| `adapters/kiro/` | Generated Kiro distribution and installer | `standards/` and `templates/` through the build script |
| `scripts/` | Generation and release verification | `standards/`, `templates/`, `config/`, and generated adapters |
| `docs/` | Methodology, source register, review decisions, and experiment evidence | Published standards and verifier results |

## Boundaries

- `standards/` is the source of truth.
- Generated files under `adapters/` are never edited by hand.
- Adapter-specific loading metadata stays under `config/`.
- A future adapter gets its own directory and build path. It does not change another adapter's files.
- This repository exposes no runtime API or event contract.

## Checks

```shell
python3 scripts/build_kiro_adapter.py --check
python3 scripts/verify_release.py
```
