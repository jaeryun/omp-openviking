#!/usr/bin/env bash
# Shared helpers, sourced by install.sh, uninstall.sh and update-upstream.sh.
# shellcheck shell=bash
# shellcheck disable=SC2034  # variables are read by the sourcing scripts
# shellcheck source-path=SCRIPTDIR

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPSTREAM_ENV="$REPO_ROOT/upstream.env"
PATCH_FILE="$REPO_ROOT/patches/omp-compat.patch"

# shellcheck source=../upstream.env
source "$UPSTREAM_ENV"

EXT_REL="examples/pi-coding-agent-extension"
# Everything sync.mjs and the extension read from the upstream repo.
SPARSE_PATHS=(
  examples/pi-coding-agent-extension
  examples/memory-plugin-shared
  examples/agent-hook-plugin
  examples/skills
  agent-plugins
)
MIN_NODE="22.19.0"
KEEP_BACKUPS=3
# Marks the backup-<timestamp> dirs this tool made, so pruning never touches others.
BACKUP_MARKER=.omp-openviking-backup

expand_home() {
  case "$1" in
    \~) printf '%s\n' "$HOME" ;;
    \~/*) printf '%s\n' "$HOME/${1#\~/}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

AGENT_DIR="$(expand_home "${PI_CODING_AGENT_DIR:-$HOME/.omp/agent}")"
EXT_DIR="$AGENT_DIR/extensions/openviking"
# Backups and disabled copies. Overridable so a test run leaves ~/.openviking alone.
OV_HOME="$(expand_home "${OMP_OPENVIKING_HOME:-$HOME/.openviking}")"
OVCLI_CONF="$(expand_home "${OPENVIKING_CLI_CONFIG_FILE:-$HOME/.openviking/ovcli.conf}")"
CACHE_DIR="${OMP_OPENVIKING_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/omp-openviking/OpenViking}"
CACHE_EXT="$CACHE_DIR/$EXT_REL"

DRY_RUN=0

info() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

timestamp() { date -u +%Y%m%dT%H%M%SZ; }

plan() { printf '[dry-run] %s\n' "$*"; }

# Run a command, or only print it under --dry-run.
run() {
  if [ "$DRY_RUN" = 1 ]; then
    plan "$*"
  else
    "$@"
  fi
}

have_omp() { command -v omp >/dev/null 2>&1 && [ "${OMP_OPENVIKING_SKIP_OMP_CONFIG:-0}" != 1 ]; }

check_deps() {
  local missing=0 cmd
  for cmd in git node npm tar; do
    command -v "$cmd" >/dev/null 2>&1 || { warn "missing dependency: $cmd"; missing=1; }
  done
  [ "$missing" = 0 ] || die "install the missing dependencies and retry"
  node -e '
    const need = process.argv[1].split(".").map(Number);
    const have = process.versions.node.split(".").map(Number);
    for (let i = 0; i < 3; i++) {
      if (have[i] !== need[i]) process.exit(have[i] > need[i] ? 0 : 1);
    }
  ' "$MIN_NODE" || die "node >= $MIN_NODE required (found $(node -v))"
  if ! have_omp; then
    warn "omp not found (or OMP_OPENVIKING_SKIP_OMP_CONFIG=1): the skills path will not be registered"
  fi
}

# Fetch <ref> (sha, branch or tag) into the sparse cache clone and check it out
# clean and detached. Sets UPSTREAM_SHA.
checkout_upstream() {
  local ref="$1"
  mkdir -p "$CACHE_DIR"
  if [ ! -d "$CACHE_DIR/.git" ]; then
    git init -q "$CACHE_DIR"
  fi
  if git -C "$CACHE_DIR" remote get-url origin >/dev/null 2>&1; then
    git -C "$CACHE_DIR" remote set-url origin "$OPENVIKING_REPO"
  else
    git -C "$CACHE_DIR" remote add origin "$OPENVIKING_REPO"
  fi
  # Files a previous run generated or patched (sync.mjs also rewrites tracked
  # files) would make git warn that the sparse patterns are not up to date.
  if git -C "$CACHE_DIR" rev-parse -q --verify HEAD >/dev/null; then
    git -C "$CACHE_DIR" reset -q --hard
    git -C "$CACHE_DIR" clean -fdxq
  fi
  git -C "$CACHE_DIR" sparse-checkout set --cone "${SPARSE_PATHS[@]}"
  info "fetching $ref from $OPENVIKING_REPO"
  git -C "$CACHE_DIR" fetch -q --depth 1 --filter=blob:none origin "$ref"
  UPSTREAM_SHA="$(git -C "$CACHE_DIR" rev-parse 'FETCH_HEAD^{commit}')"
  git -C "$CACHE_DIR" checkout -q --force --detach "$UPSTREAM_SHA"
  # Drop generated and patched files from an earlier run.
  git -C "$CACHE_DIR" clean -fdxq
}

# Generate shared/ and skills/, which upstream does not commit.
sync_upstream() {
  info "generating shared/ and skills/ (sync.mjs)"
  (cd "$CACHE_DIR" && node examples/memory-plugin-shared/sync.mjs >/dev/null)
}

run_upstream_tests() {
  info "running the upstream test suite"
  # Chained with &&: callers use this in `||`, where set -e does not apply.
  (
    cd "$CACHE_EXT" \
      && npm ci --ignore-scripts --no-audit --no-fund --loglevel=error \
      && node --test tests/*.test.mjs
  )
}

# --- omp skills.customDirectories ---

# Print the global-layer array as JSON. Project overlays are left out, so
# nothing project-local is copied into the global config.
omp_skill_dirs() {
  omp config list --scope=global --json | node -e '
    let raw = "";
    process.stdin.on("data", (chunk) => { raw += chunk; });
    process.stdin.on("end", () => {
      const entry = JSON.parse(raw)["skills.customDirectories"];
      process.stdout.write(JSON.stringify(Array.isArray(entry?.value) ? entry.value : []));
    });
  '
}

# omp_skill_dirs_edit add|remove <path>: update the array, only writing on change.
omp_skill_dirs_edit() {
  local action="$1" dir="$2" current next
  if ! have_omp; then
    warn "omp config unavailable; ${action} skills.customDirectories entry manually: $dir"
    return 0
  fi
  current="$(omp_skill_dirs)"
  next="$(node -e '
    const [action, dir, current] = process.argv.slice(1);
    const dirs = JSON.parse(current).filter((entry) => entry !== dir);
    if (action === "add") dirs.push(dir);
    process.stdout.write(JSON.stringify(dirs));
  ' "$action" "$dir" "$current")"
  # `add` keeps an existing entry in place; compare as sets so it is a no-op.
  if node -e '
    const [a, b] = process.argv.slice(1);
    const A = JSON.parse(a), B = JSON.parse(b);
    process.exit(A.length === B.length && B.every((x) => A.includes(x)) ? 0 : 1);
  ' "$current" "$next"; then
    info "skills.customDirectories already up to date"
  elif [ "$next" = "[]" ]; then
    run omp config reset skills.customDirectories
  else
    run omp config set skills.customDirectories "$next"
  fi
}

# Keep only the newest $KEEP_BACKUPS backups made by install.sh. The names embed a
# UTC timestamp, so the glob order is chronological.
prune_backups() {
  local dirs=() dir count i
  for dir in "$OV_HOME"/backup-*/; do
    [ -f "${dir}${BACKUP_MARKER}" ] && dirs+=("${dir%/}")
  done
  count=${#dirs[@]}
  if [ "$count" -gt "$KEEP_BACKUPS" ]; then
    for ((i = 0; i < count - KEEP_BACKUPS; i++)); do
      info "removing old backup ${dirs[i]}"
      rm -rf "${dirs[i]}"
    done
  fi
}
