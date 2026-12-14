#!/usr/bin/env bash
# Install the OpenViking pi extension, patched for oh-my-pi, into omp.
#
#   ./install.sh [--dry-run] [--test] [--force]
#
#   --dry-run  print what would happen; change nothing (no fetch, no writes)
#   --test     run the upstream test suite (plus the omp compat test) before installing; always rebuilds
#   --force    reinstall even when the installed copy is already this repo commit + upstream sha
#
# Environment: PI_CODING_AGENT_DIR (default ~/.omp/agent), OMP_OPENVIKING_HOME
# (backups, default ~/.openviking), OMP_OPENVIKING_CACHE, OMP_OPENVIKING_SKIP_OMP_CONFIG=1.
set -euo pipefail

# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/scripts/common.sh"

RUN_TESTS=0
FORCE=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --test) RUN_TESTS=1 ;;
    --force) FORCE=1 ;;
    -h|--help) sed -n '2,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $arg (try --help)" ;;
  esac
done

[[ "$OPENVIKING_COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "upstream.env: OPENVIKING_COMMIT must be a full 40-hex sha"
[ -f "$PATCH_FILE" ] || die "missing $PATCH_FILE"

check_deps

info "upstream $OPENVIKING_REPO @ ${OPENVIKING_COMMIT:0:12}"
info "target   $EXT_DIR"

# What an installed copy records in INSTALLED_FROM, as install.sh writes it below.
own_commit="$(git -C "$REPO_ROOT" rev-parse --verify -q HEAD 2>/dev/null || echo unknown)"
if [ -n "$(git -C "$REPO_ROOT" status --porcelain 2>/dev/null)" ]; then own_commit="$own_commit (uncommitted changes)"; fi

# Already this exact build: nothing to rebuild, no backup to make.
up_to_date=0
if [ "$FORCE" = 0 ] && [ "$RUN_TESTS" = 0 ] && [ -f "$EXT_DIR/INSTALLED_FROM" ] && [ -f "$EXT_DIR/index.ts" ] \
  && [ "$own_commit" != unknown ] && [[ "$own_commit" != *"(uncommitted changes)" ]] \
  && grep -qxF "omp-openviking: $own_commit" "$EXT_DIR/INSTALLED_FROM" \
  && grep -qxF "upstream-commit: $OPENVIKING_COMMIT" "$EXT_DIR/INSTALLED_FROM"; then
  up_to_date=1
fi

if [ "$DRY_RUN" = 1 ]; then
  if [ "$up_to_date" = 1 ]; then
    plan "already installed from this repo commit and upstream sha: nothing to rebuild (--force reinstalls)"
  else
    plan "fetch ${OPENVIKING_COMMIT:0:12} into $CACHE_DIR (sparse) and check it out clean"
    plan "generate shared/ and skills/ with sync.mjs"
    plan "git apply --check, then git apply patches/omp-compat.patch"
    if [ "$RUN_TESTS" = 1 ]; then plan "npm ci, then node --test tests/*.test.mjs in $CACHE_EXT"; fi
    plan "build into a staging dir under $AGENT_DIR (npm ci --omit=dev --ignore-scripts), write INSTALLED_FROM"
    if [ -e "$EXT_DIR" ] || [ -L "$EXT_DIR" ]; then plan "move the existing $EXT_DIR to $OV_HOME/backup-<timestamp>/openviking"; fi
    plan "move the staging dir to $EXT_DIR, then keep only the newest $KEEP_BACKUPS backups made by this tool"
  fi
  if have_omp; then
    plan "omp config: ensure $EXT_DIR/skills is in skills.customDirectories (currently $(omp_skill_dirs))"
  else
    plan "omp config skipped; register $EXT_DIR/skills in skills.customDirectories yourself"
  fi
  if [ ! -f "$OVCLI_CONF" ]; then
    warn "$OVCLI_CONF is missing; after installing run: node $EXT_DIR/scripts/setup.mjs"
  fi
  info "dry run complete; nothing was changed"
  exit 0
fi

if [ "$up_to_date" = 1 ]; then
  info "already installed from this repo commit and upstream ${OPENVIKING_COMMIT:0:12}; nothing to rebuild (--force reinstalls)"
  omp_skill_dirs_edit add "$EXT_DIR/skills"
  if [ ! -f "$OVCLI_CONF" ]; then
    warn "$OVCLI_CONF does not exist. Create it with:  node $EXT_DIR/scripts/setup.mjs"
  fi
  exit 0
fi

checkout_upstream "$OPENVIKING_COMMIT"
[ "$UPSTREAM_SHA" = "$OPENVIKING_COMMIT" ] || die "fetched $UPSTREAM_SHA, expected $OPENVIKING_COMMIT"
sync_upstream

info "applying patches/omp-compat.patch"
git -C "$CACHE_DIR" apply --check "$PATCH_FILE" \
  || die "the patch does not apply to upstream ${OPENVIKING_COMMIT:0:12}; see scripts/update-upstream.sh"
git -C "$CACHE_DIR" apply "$PATCH_FILE"

if [ "$RUN_TESTS" = 1 ]; then
  run_upstream_tests
fi

# Build next to the target (same filesystem, outside extensions/ so omp never
# scans it), then swap in one rename.
mkdir -p "$AGENT_DIR/extensions"
STAGE="$(mktemp -d "$AGENT_DIR/.openviking-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

info "building the extension"
tar -C "$CACHE_EXT" --exclude=./node_modules --exclude=./tests --exclude=.DS_Store -cf - . | tar -C "$STAGE" -xf -
(cd "$STAGE" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund --loglevel=error)

for required in index.ts shared skills node_modules; do
  [ -e "$STAGE/$required" ] || die "build is missing $required"
done

version="$(node -p 'require(process.argv[1]).version' "$STAGE/package.json")"
cat >"$STAGE/INSTALLED_FROM" <<INFO
omp-openviking: $own_commit
upstream: $OPENVIKING_REPO
upstream-commit: $UPSTREAM_SHA
upstream-version: $version
installed-at: $(date -u +%Y-%m-%dT%H:%M:%SZ)
INFO
chmod 755 "$STAGE"

if [ -e "$EXT_DIR" ] || [ -L "$EXT_DIR" ]; then
  backup="$OV_HOME/backup-$(timestamp)"
  info "backing up the existing copy to $backup/"
  mkdir -p "$backup"
  touch "$backup/$BACKUP_MARKER"
  mv "$EXT_DIR" "$backup/openviking"
fi
mv "$STAGE" "$EXT_DIR"
trap - EXIT
info "installed $EXT_DIR"
prune_backups

omp_skill_dirs_edit add "$EXT_DIR/skills"

if [ ! -f "$OVCLI_CONF" ]; then
  warn "$OVCLI_CONF does not exist. Create it with:  node $EXT_DIR/scripts/setup.mjs"
fi
info "done. Restart omp, then check with: PI_CODING_AGENT_DIR=$AGENT_DIR node $EXT_DIR/scripts/ov-memory-doctor.mjs"
