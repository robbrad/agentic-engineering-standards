# Kiro adapter

This directory contains the generated Kiro implementation of the vendor-neutral standards. Generation and installation are tested in CI; Kiro `auto` and `fileMatch` activation are not integration-tested.

Files under `steering/` are generated. Edit `standards/` or `config/kiro-adapter.json`, then run:

```shell
python3 scripts/build_kiro_adapter.py
```

Install globally:

```shell
./adapters/kiro/install.sh
```

Install in one workspace:

```shell
./adapters/kiro/install.sh /path/to/project
```

Kiro CLI V3 supports `always`, `auto`, `fileMatch`, and `manual` inclusion modes. See the current [Kiro steering documentation](https://kiro.dev/docs/steering.md) before adapting the generated metadata.
