# Kiro adapter

This directory contains the generated Kiro implementation of the agent-neutral standards. Generation and installation are tested in CI. A retained Kiro CLI run verifies `always` inclusion for `agent-safety.md`; `auto` and `fileMatch` activation are not integration-tested.

Files under `steering/` and `templates/` are generated. Edit `standards/`, `templates/`, or `config/kiro-adapter.json`, then run:

```shell
python3 scripts/build_kiro_adapter.py
```

Install in one workspace, which also creates an inactive-until-completed `aws-config.md` when needed:

```shell
./adapters/kiro/install.sh /path/to/project
```

Install the standards globally without creating AWS account configuration. When `KIRO_HOME` is set, the installer creates or uses that Kiro profile instead of `~/.kiro`. Upgrading an older global installation backs up and removes its active `aws-config.md` so the values can be moved into each workspace:

```shell
./adapters/kiro/install.sh
```

Kiro CLI V3 supports `always`, `auto`, `fileMatch`, and `manual` inclusion modes. See the current [Kiro steering documentation](https://kiro.dev/docs/steering.md) before adapting the generated metadata.
