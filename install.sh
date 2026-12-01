#!/usr/bin/env bash
# Install the currently supported Kiro adapter.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$ROOT/adapters/kiro/install.sh" "$@"
