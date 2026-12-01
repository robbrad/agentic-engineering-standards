#!/usr/bin/env bash
# Install the generated Kiro steering adapter.
#
#   ./adapters/kiro/install.sh                  installs globally
#   ./adapters/kiro/install.sh /path/to/project installs in one workspace

set -euo pipefail

ADAPTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$ADAPTER_DIR/steering"
CONFIG_TEMPLATE="$ADAPTER_DIR/templates/aws-config.md"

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

prepare_kiro_home() {
  local requested="$1"
  local parent
  local name
  local physical_parent
  if [ -e "$requested" ] || [ -L "$requested" ]; then
    resolve_install_root "$requested"
    return
  fi
  case "$requested" in
    /*) ;;
    *)
      echo "error: KIRO_HOME must be an absolute path: $requested" >&2
      exit 1
      ;;
  esac
  parent="$(dirname "$requested")"
  name="$(basename "$requested")"
  physical_parent="$(resolve_install_root "$parent")"
  mkdir "$physical_parent/$name"
  resolve_install_root "$physical_parent/$name"
}

HOME_ROOT="$(resolve_install_root "$HOME")"
if [ "$#" -ge 1 ]; then
  INSTALL_ROOT="$(resolve_install_root "$1")"
else
  INSTALL_ROOT="$HOME_ROOT"
fi
if [ "$INSTALL_ROOT" = "$HOME_ROOT" ]; then
  IS_WORKSPACE=0
  if [ -n "${KIRO_HOME:-}" ]; then
    KIRO_DIR="$(prepare_kiro_home "$KIRO_HOME")"
  else
    KIRO_DIR="$HOME_ROOT/.kiro"
  fi
else
  IS_WORKSPACE=1
  KIRO_DIR="$INSTALL_ROOT/.kiro"
fi
DEST="$KIRO_DIR/steering"
BACKUP_ROOT="$KIRO_DIR/steering-backups"
CONFIG_TARGET="$DEST/aws-config.md"
STALE_CONFIG_TEMPLATE="$DEST/aws-config.md.example"

if [ ! -d "$SRC" ]; then
  echo "error: generated steering files not found at $SRC" >&2
  exit 1
fi
if [ ! -f "$CONFIG_TEMPLATE" ] || [ -L "$CONFIG_TEMPLATE" ]; then
  echo "error: AWS configuration template not found at $CONFIG_TEMPLATE" >&2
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

write_workspace_config() {
  local temporary_path
  temporary_path="$(mktemp "$DEST/.kiro-install.XXXXXX")"
  {
    printf '%s\n' '---' 'inclusion: always' '---' ''
    cat "$CONFIG_TEMPLATE"
  } > "$temporary_path"
  chmod 0644 "$temporary_path"
  mv -f "$temporary_path" "$CONFIG_TARGET"
}

# Validate every writable path before creating or replacing anything.
validate_directory_path "$KIRO_DIR"
validate_directory_path "$DEST"
validate_directory_path "$BACKUP_ROOT"
for src in "$SRC"/*.md; do
  validate_target "$DEST/$(basename "$src")"
done
validate_target "$CONFIG_TARGET"
validate_target "$STALE_CONFIG_TEMPLATE"

mkdir -p "$DEST"

# Prepare one backup directory outside the active steering tree only when needed.
needs_backup=0
for src in "$SRC"/*.md; do
  target="$DEST/$(basename "$src")"
  if [ -f "$target" ] && ! cmp -s "$src" "$target"; then
    needs_backup=1
  fi
done
if [ -f "$STALE_CONFIG_TEMPLATE" ]; then
  needs_backup=1
fi
if [ "$IS_WORKSPACE" -eq 0 ] && [ -f "$CONFIG_TARGET" ]; then
  needs_backup=1
fi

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

if [ -f "$STALE_CONFIG_TEMPLATE" ]; then
  cp "$STALE_CONFIG_TEMPLATE" "$BACKUP/aws-config.md.example"
  rm "$STALE_CONFIG_TEMPLATE"
  backed_up=1
  echo "removed    aws-config.md.example  (old copy in $BACKUP)"
fi

if [ "$IS_WORKSPACE" -eq 1 ]; then
  if [ -f "$CONFIG_TARGET" ]; then
    echo "kept       aws-config.md (existing configuration left unchanged)"
  else
    write_workspace_config
    echo "installed  aws-config.md  >>> EDIT THIS BEFORE RUNNING AWS COMMANDS"
  fi
elif [ -f "$CONFIG_TARGET" ]; then
  cp "$CONFIG_TARGET" "$BACKUP/aws-config.md"
  rm "$CONFIG_TARGET"
  backed_up=1
  echo "removed    global aws-config.md  (old copy in $BACKUP; move its values into each workspace)"
fi

printf '\nDone. Kiro steering installed to %s\n' "$DEST"
if [ "$backed_up" -eq 1 ]; then
  echo "Replaced files were backed up outside the steering tree at $BACKUP"
fi
echo "Start a new Kiro session to load the changes."
