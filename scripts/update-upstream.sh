#!/usr/bin/env bash
# Move the pin to a newer upstream OpenViking commit.
#
#   scripts/update-upstream.sh <sha|branch|tag>
#
# Fetches the ref, applies patches/omp-compat.patch with a 3-way merge, runs the
# upstream test suite (including tests/omp-compat.test.mjs), and only if all of
# that passes rewrites upstream.env and the patch. On any failure both files are
# left untouched.
set -euo pipefail

# shellcheck source=scripts/common.sh
# shellcheck source-path=SCRIPTDIR
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
  sed -n '2,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  exit 0
fi
[ $# -eq 1 ] || die "usage: scripts/update-upstream.sh <sha|branch|tag>"
ref="$1"

fail() {
  printf '\nerror: %s\n' "$1" >&2
  printf 'upstream.env and patches/omp-compat.patch are unchanged.\n' >&2
  printf 'The upstream checkout with the failed attempt is at %s\n' "$CACHE_DIR" >&2
  exit 1
}

check_deps
checkout_upstream "$ref"
new_sha="$UPSTREAM_SHA"
# The old commit's blobs let the 3-way merge find the patch's base; the new
# commit is already checked out, so this is best effort.
git -C "$CACHE_DIR" fetch -q --depth 1 --filter=blob:none origin "$OPENVIKING_COMMIT" 2>/dev/null || true
sync_upstream

info "applying patches/omp-compat.patch to ${new_sha:0:12} (3-way)"
git -C "$CACHE_DIR" apply --3way "$PATCH_FILE" \
  || fail "the patch no longer applies to ${new_sha:0:12}; resolve the conflicts above (in $CACHE_DIR), regenerate the patch by hand, then edit upstream.env"
if [ -n "$(git -C "$CACHE_DIR" diff --name-only --diff-filter=U)" ]; then
  fail "the 3-way merge left conflicts in $CACHE_DIR"
fi

run_upstream_tests || fail "the upstream test suite fails with the patch on ${new_sha:0:12}"

new_patch="$(mktemp "${TMPDIR:-/tmp}/omp-compat.XXXXXX")"
trap 'rm -f "$new_patch"' EXIT
git -C "$CACHE_DIR" diff --cached --full-index --no-renames --no-color --no-ext-diff \
  --src-prefix=a/ --dst-prefix=b/ HEAD >"$new_patch"
[ -s "$new_patch" ] || fail "the regenerated patch is empty"

if [ "$new_sha" = "$OPENVIKING_COMMIT" ] && cmp -s "$new_patch" "$PATCH_FILE"; then
  info "already at ${new_sha:0:12}; patch unchanged"
  exit 0
fi

cp "$new_patch" "$PATCH_FILE"
sed "s/^OPENVIKING_COMMIT=.*/OPENVIKING_COMMIT=$new_sha/" "$UPSTREAM_ENV" >"$UPSTREAM_ENV.tmp"
mv "$UPSTREAM_ENV.tmp" "$UPSTREAM_ENV"
info "pinned ${new_sha:0:12} (was ${OPENVIKING_COMMIT:0:12}); review and commit:"
git -C "$REPO_ROOT" status --short
