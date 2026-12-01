# Kiro comparison evidence

The article's comparison is backed by the retained controlled run under [`controlled-run/`](controlled-run/).

The evidence bundle includes:

- exact service and defect prompts;
- both custom-agent configurations;
- workspace settings;
- the synthetic AWS configuration;
- SHA-256 hashes for every steered resource;
- all four raw model outputs;
- output hashes, sizes, exit codes, and privacy normalizations;
- a scoring rubric written before the final outputs were read;
- a line-cited scoring ledger.

The final run used Kiro CLI V3 on one local headless execution surface. An alternate empty `KIRO_HOME` excluded personal global steering and settings while preserving authentication. The workspace contained no default `.kiro/steering` directory. The custom agents used the same prompt, model, tools, MCP configuration, and permissions. Their identity metadata differed; the only substantive context-input difference was that the steered agent explicitly loaded the standards from a non-default resource directory.

This remains one run per condition. It demonstrates the review work left by these outputs under these standards; it is not a statistical model benchmark and does not test Kiro's selective `auto` or `fileMatch` activation behavior.
