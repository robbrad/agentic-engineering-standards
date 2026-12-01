#!/usr/bin/env python3
"""Build the Kiro steering adapter from vendor-neutral standards."""

from __future__ import annotations

import argparse
import json
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "config" / "kiro-adapter.json"
STANDARDS = ROOT / "standards"
OUTPUT = ROOT / "adapters" / "kiro" / "steering"
TEMPLATE_SOURCE = ROOT / "templates" / "aws-config.md"
TEMPLATE_OUTPUT = ROOT / "adapters" / "kiro" / "templates" / "aws-config.md"


@dataclass(frozen=True, slots=True)
class AdapterFile:
    """Describe one generated Kiro steering file."""

    source: str
    target: str
    front_matter: str


def load_manifest() -> list[AdapterFile]:
    """Parse and validate the adapter manifest."""
    document: object = json.loads(MANIFEST.read_text(encoding="utf-8"))
    if not isinstance(document, dict) or not isinstance(document.get("files"), list):
        raise ValueError("config/kiro-adapter.json must contain a files array")

    files: list[AdapterFile] = []
    for item in document["files"]:
        if not isinstance(item, dict):
            raise ValueError("Every files entry must be an object")
        values = (item.get("source"), item.get("target"), item.get("frontMatter"))
        if not all(isinstance(value, str) and value for value in values):
            raise ValueError("Every files entry needs source, target, and frontMatter")
        source, target, front_matter = values
        files.append(AdapterFile(source, target, front_matter))

    targets = [item.target for item in files]
    if len(targets) != len(set(targets)):
        raise ValueError("Adapter target names must be unique")
    return files


def render(item: AdapterFile) -> str:
    """Render one standard with Kiro YAML front matter."""
    content = (STANDARDS / item.source).read_text(encoding="utf-8").rstrip("\n")
    return f"---\n{item.front_matter}\n---\n\n{content}\n"


def build(check: bool) -> list[str]:
    """Write generated files or return differences in check mode."""
    files = load_manifest()
    expected_targets = {item.target for item in files}
    differences: list[str] = []

    for item in files:
        path = OUTPUT / item.target
        expected = render(item)
        if check:
            if not path.exists():
                differences.append(f"missing generated file: {path.relative_to(ROOT)}")
            elif path.read_text(encoding="utf-8") != expected:
                differences.append(f"stale generated file: {path.relative_to(ROOT)}")
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(expected, encoding="utf-8")

    for path in OUTPUT.glob("*.md*"):
        if path.name not in expected_targets:
            if check:
                differences.append(
                    f"unexpected generated file: {path.relative_to(ROOT)}"
                )
            else:
                path.unlink()

    template = TEMPLATE_SOURCE.read_text(encoding="utf-8")
    if check:
        if not TEMPLATE_OUTPUT.exists():
            differences.append(
                f"missing generated template: {TEMPLATE_OUTPUT.relative_to(ROOT)}"
            )
        elif TEMPLATE_OUTPUT.read_text(encoding="utf-8") != template:
            differences.append(
                f"stale generated template: {TEMPLATE_OUTPUT.relative_to(ROOT)}"
            )
    else:
        TEMPLATE_OUTPUT.parent.mkdir(parents=True, exist_ok=True)
        TEMPLATE_OUTPUT.write_text(template, encoding="utf-8")

    return differences


def main() -> None:
    """Build or verify the generated Kiro adapter."""
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--check", action="store_true", help="fail if generated files are stale"
    )
    args = parser.parse_args()

    differences = build(check=args.check)
    if differences:
        for difference in differences:
            print(f"FAIL: {difference}")
        raise SystemExit(1)

    action = "Verified" if args.check else "Generated"
    print(f"{action} {len(load_manifest())} Kiro steering files")


if __name__ == "__main__":
    main()
