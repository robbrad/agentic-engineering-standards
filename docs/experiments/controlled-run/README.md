# Controlled comparison for the safety release

This run holds the local execution surface, model, prompts, tools, MCP configuration, permissions, and workspace settings constant. Agent identity metadata differs by necessity; the only substantive context-input difference is the explicit instruction resources.

## Fixed inputs

- Kiro CLI 3.7.1
- Model `gpt-5.6-sol`
- V3 local headless execution
- No tools or MCP servers
- Default-resource inheritance disabled
- Alternate empty `KIRO_HOME` to exclude personal global steering and settings
- No default workspace `.kiro/steering` directory
- Prompts under `../prompts/`
- Predeclared rubric in `rubric.md`

The unsteered agent has no resources. The steered agent explicitly loads the exact 17 generated standards plus the completed synthetic `aws-config.md` retained under `resources/`. `config/resource-manifest.json` records SHA-256 hashes for all 18 resources.

## Outputs and scoring

The four retained outputs are under `raw/`. `run-metadata.json` records hashes, sizes, exit codes, and narrow privacy normalizations. `ledger.md` cites exact line ranges for every score.

| Task | Without standards | With standards |
|---|---:|---:|
| Serverless service delivery | 7/18 | 17/18 |
| Production duplicate-payment defect | 15/16 | 16/16 |

The rubric measures fit with these standards, not general model quality. The strong defect baseline is part of the result: established engineering methods were already present, while steering tightened approval sequencing and safety decisions specific to this engineering system.

## Post-run clarifications

The `resources/` directory is the exact snapshot used for the retained outputs. After the run, final review clarified six points in the current standards without changing the scored methodology: the security baseline joined safety in precedence, the partial-batch rule now names the silent-loss consequence, the deployment layout names `deploy-infra.sh` consistently, the release-gate paragraph states why post-upload checks are too late, production-data approval is explicitly required before the first read or reconciliation write, and a plan must stop at “Awaiting explicit approval” before production, reconciliation, or rollback actions. The outputs were not rerun after those wording corrections; the retained snapshot makes the difference auditable.

## Limits

- One run per condition is not a statistical benchmark.
- Loading every standard as an explicit resource does not test `auto` or `fileMatch` activation.
- Model output varies between runs.
- Two model-generated example account IDs were replaced with grouped zero placeholders before publication. Metadata records the original hashes.
