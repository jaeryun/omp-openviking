#!/usr/bin/env bash
# Remove the OpenViking extension from omp. ovcli.conf is left alone.
#
#   ./uninstall.sh [--dry-run] [--purge]
#
#   --dry-run  print what would happen; change nothing
#   --purge    delete the extension instead of moving it to ~/.openviking/disabled/<timestamp>/
set -euo pipefail

# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/scripts/common.sh"

PURGE=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --purge) PURGE=1 ;;
    -h|--help) sed -n '2,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $arg (try --help)" ;;
  esac
done

if [ -e "$EXT_DIR" ] || [ -L "$EXT_DIR" ]; then
  # omp loads every extensions/<dir>/index.ts, so a disabled copy must leave extensions/.
  if [ "$PURGE" = 1 ]; then
    info "deleting $EXT_DIR"
    run rm -rf "$EXT_DIR"
  else
    disabled="$OV_HOME/disabled/$(timestamp)"
    info "moving $EXT_DIR to $disabled/openviking"
    run mkdir -p "$disabled"
    run mv "$EXT_DIR" "$disabled/openviking"
  fi
else
  warn "no extension at $EXT_DIR"
fi

omp_skill_dirs_edit remove "$EXT_DIR/skills"
info "done. ~/.openviking/ovcli.conf was not touched."
