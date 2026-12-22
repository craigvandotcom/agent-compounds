#!/usr/bin/env bash
# project-key-guard.test.sh — Layer-2 must use the canonical resolved git root
# (`realpath "$(git rev-parse --show-toplevel)"`), never a short repo slug or raw cwd.
#
# Extracts the key resolver ac-land publishes and runs it against a fixture git repo
# (from a subdir and through a symlink) and against the live repo.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AC_LAND="$SCRIPT_DIR/../SKILL.md"
TEARDOWN="$SCRIPT_DIR/../references/teardown.md"
FAILURES=0
CASES=0

expect() {
  CASES=$((CASES + 1))
  if [ "$1" = 1 ]; then
    printf '  PASS  %s\n' "$2"
  else
    printf '  FAIL  %s\n' "$2"
    FAILURES=$((FAILURES + 1))
  fi
}

echo "--- ac-land Layer-2 project-key resolution ---"

# The spine may delegate the resolver detail to references/teardown.md; either location
# naming realpath git-root resolution counts.
expect "$( { grep -q 'realpath "\$(git rev-parse --show-toplevel)"' "$AC_LAND" || grep -q 'realpath "\$(git rev-parse --show-toplevel)"' "$TEARDOWN"; } && echo 1 || echo 0 )" \
  "ac-land names realpath git-root as the canonical project_key source"

# Must not assign raw cwd ($PWD) or a legacy AGENTS.md slug sed parser as the key.
if grep -nE 'PINNED_KEY=\$\(sed|project_key: *\$\(pwd|human_key: *\$\(pwd' "$AC_LAND" "$TEARDOWN" >/dev/null 2>&1; then
  expect 0 "ac-land must not use legacy short-slug sed parser or raw pwd as project_key"
else
  expect 1 "ac-land must not use legacy short-slug sed parser or raw pwd as project_key"
fi

# Extract the resolver ac-land publishes and run it against a fixture git repo (from subdir + symlink).
FIXTURE=$(mktemp -d /tmp/project-key-guard-XXXXXX)
trap 'rm -rf "$FIXTURE"' EXIT
mkdir -p "$FIXTURE/real/example-app/sub/dir"
git -C "$FIXTURE/real/example-app" init -q
ln -s "$FIXTURE/real/example-app" "$FIXTURE/link-app"
WANT_ROOT=$(realpath "$FIXTURE/real/example-app")

RESOLVER=$(grep -m1 'CANONICAL_PROJECT_KEY=' "$AC_LAND" || true)
if [ -z "$RESOLVER" ]; then
  RESOLVER=$(grep -m1 'CANONICAL_PROJECT_KEY=' "$TEARDOWN" || true)
fi
if [ -z "$RESOLVER" ]; then
  expect 0 "ac-land publishes a CANONICAL_PROJECT_KEY= resolver"
else
  expect 1 "ac-land publishes a CANONICAL_PROJECT_KEY= resolver"
  GOT_SUB=$(cd "$FIXTURE/real/example-app/sub/dir" && eval "$RESOLVER" && printf '%s' "$CANONICAL_PROJECT_KEY")
  if [ "$GOT_SUB" = "$WANT_ROOT" ]; then
    expect 1 "resolver from subdir returns canonical git root"
  else
    expect 0 "resolver from subdir returns canonical git root (got: $GOT_SUB, want: $WANT_ROOT)"
  fi
  GOT_LINK=$(cd "$FIXTURE/link-app/sub" && eval "$RESOLVER" && printf '%s' "$CANONICAL_PROJECT_KEY")
  if [ "$GOT_LINK" = "$WANT_ROOT" ]; then
    expect 1 "resolver through symlink returns canonical realpath git root"
  else
    expect 0 "resolver through symlink returns canonical realpath git root (got: $GOT_LINK, want: $WANT_ROOT)"
  fi
fi

# Live check: the repo this test runs in resolves to its realpath git root.
REPO_ROOT=$(realpath "$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel 2>/dev/null)")
if [ -n "$REPO_ROOT" ] && [ -n "$RESOLVER" ]; then
  GOT=$(cd "$REPO_ROOT" && eval "$RESOLVER" && printf '%s' "$CANONICAL_PROJECT_KEY")
  if [ "$GOT" = "$REPO_ROOT" ]; then
    expect 1 "live key equals canonical resolved git root ($GOT)"
  else
    expect 0 "live key equals canonical resolved git root (got: $GOT, want: $REPO_ROOT)"
  fi
else
  echo "  SKIP  live key check (no git root)"
fi

echo ""
echo "project-key-guard.test: ${CASES} cases, ${FAILURES} failures"
[ "$FAILURES" -eq 0 ]
