#!/usr/bin/env bash
# Install the generated Kiro steering adapter.
#
#   ./adapters/kiro/install.sh                  installs globally
#   ./adapters/kiro/install.sh /path/to/project installs in one workspace

set -euo pipefail

ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$ADAPTER_DIR/steering"

resolve_install_root() {
  local requested="$1"
  local physical
  if [ ! -d "$requested" ] || [ -L "$requested" ]; then
    echo "error: install root must be an existing, non-symbolic-link directory: $requested" >&2
    exit 1
  fi
  physical="$(cd "$requested" && pwd -P)"
  printf '%s\n' "$physical"
}

if [ "$#" -ge 1 ]; then
  INSTALL_ROOT="$(resolve_install_root "$1")"
else
  INSTALL_ROOT="$(resolve_install_root "$HOME")"
fi
KIRO_DIR="$INSTALL_ROOT/.kiro"
DEST="$KIRO_DIR/steering"
BACKUP_ROOT="$KIRO_DIR/steering-backups"

if [ ! -d "$SRC" ]; then
  echo "error: generated steering files not found at $SRC" >&2
  exit 1
fi

validate_directory_path() {
  local path="$1"
  if [ -L "$path" ]; then
    echo "error: refusing symbolic-link directory: $path" >&2
    exit 1
  fi
  if [ -e "$path" ] && [ ! -d "$path" ]; then
    echo "error: expected a directory path: $path" >&2
    exit 1
  fi
}

validate_target() {
  local path="$1"
  if [ -L "$path" ]; then
    echo "error: refusing symbolic-link target: $path" >&2
    exit 1
  fi
  if [ -e "$path" ] && [ ! -f "$path" ]; then
    echo "error: refusing non-file target: $path" >&2
    exit 1
  fi
}

copy_regular_file() {
  local source_path="$1"
  local target_path="$2"
  local temporary_path
  temporary_path="$(mktemp "$DEST/.kiro-install.XXXXXX")"
  cp "$source_path" "$temporary_path"
  chmod 0644 "$temporary_path"
  mv -f "$temporary_path" "$target_path"
}

# Validate every writable path before creating or replacing anything.
validate_directory_path "$KIRO_DIR"
validate_directory_path "$DEST"
validate_directory_path "$BACKUP_ROOT"
for src in "$SRC"/*.md; do
  validate_target "$DEST/$(basename "$src")"
done
validate_target "$DEST/aws-config.md"

mkdir -p "$DEST"

# Prepare one backup directory outside the active steering tree only when needed.
needs_backup=0
for src in "$SRC"/*.md; do
  target="$DEST/$(basename "$src")"
  if [ -f "$target" ] && ! cmp -s "$src" "$target"; then
    needs_backup=1
  fi
done

BACKUP=""
if [ "$needs_backup" -eq 1 ]; then
  mkdir -p "$BACKUP_ROOT"
  STAMP="$(date +%Y%m%d-%H%M%S)"
  BACKUP="$BACKUP_ROOT/$STAMP"
  if [ -e "$BACKUP" ] || [ -L "$BACKUP" ]; then
    echo "error: refusing existing backup path: $BACKUP" >&2
    exit 1
  fi
  mkdir "$BACKUP"
fi

backed_up=0
for src in "$SRC"/*.md; do
  name="$(basename "$src")"
  target="$DEST/$name"
  if [ -f "$target" ]; then
    if cmp -s "$src" "$target"; then
      echo "unchanged  $name"
      continue
    fi
    cp "$target" "$BACKUP/$name"
    backed_up=1
    echo "replaced   $name  (old copy in $BACKUP)"
  else
    echo "installed  $name"
  fi
  copy_regular_file "$src" "$target"
done

if [ -f "$SRC/aws-config.md.example" ]; then
  config_target="$DEST/aws-config.md"
  if [ -f "$config_target" ]; then
    echo "kept       aws-config.md (existing configuration left unchanged)"
  else
    copy_regular_file "$SRC/aws-config.md.example" "$config_target"
    echo "installed  aws-config.md  >>> EDIT THIS BEFORE RUNNING AWS COMMANDS"
  fi
fi

printf '\nDone. Kiro steering installed to %s\n' "$DEST"
if [ "$backed_up" -eq 1 ]; then
  echo "Replaced files were backed up outside the steering tree at $BACKUP"
fi
echo "Start a new Kiro session to load the changes."
