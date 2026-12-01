# Controlled local Kiro comparison

This rerun holds the execution surface, model, prompt, tools, MCP configuration, permissions, and workspace settings constant. Agent identity metadata differs by necessity; the only substantive context-input difference is the explicit instruction resources.

## Fixed inputs

- Kiro CLI: recorded in `run-metadata.json`.
- Model: `gpt-5.6-sol`.
- Agent engine: V3.
- Tools: none.
- MCP servers: none.
- Default-resource inheritance: disabled at workspace scope.
- Global Kiro profile: isolated with an alternate empty `KIRO_HOME`; authentication state is not included.
- Default workspace steering: absent.
- Prompts: the files in `../prompts/`.
- Synthetic AWS configuration: `config/aws-config.md`.
- Exact steering snapshot used by the steered condition: `resources/`.
- Steered resource hashes: `config/resource-manifest.json`.
- Scoring criteria: `rubric.md`, written before reading outputs.

The two agent configurations use the same prompt, model, tool list, MCP configuration, and permissions. Their agent names differ, and Kiro's automatic upgrade records a different source fingerprint for each file. The only substantive context-input difference is `resources`:

- `unsteered-comparison.json` has no resources;
- `steered-comparison.json` loads `comparison-resources/steering/**/*.md`.

## Outputs

The four retained outputs are stored under `raw/`. `ledger.md` cites their line ranges and records the predeclared rubric scores. `run-metadata.json` records hashes, sizes, timestamps, exit codes, and the narrow privacy and formatting normalizations applied before publication.

## Limits

- This remains one run per condition, not a statistical benchmark.
- Loading every steering file as an explicit resource does not test Kiro's `auto` or `fileMatch` activation behavior.
- Model output varies between runs.
- The rubric measures fit with these standards, so it does not measure general model quality or prove that another team's conventions are better or worse.
