#!/usr/bin/env bash
# run-all-proofs.test.sh — the runner discovers tracked and untracked-not-ignored harnesses,
# never a gitignored copy of the tree and never a lint fixture, in a checkout or outside one.
set -uo pipefail
RUNNER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/run-all-proofs.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

mkdir -p "$T/repo/skills/a" "$T/repo/_scratch/snap" "$T/repo/lint/fixtures/x/skills/a"
cp -r "$T/repo" "$T/plain"
touch "$T/plain/skills/a/tracked.test.sh" "$T/plain/skills/a/new.test.py" \
  "$T/plain/lint/fixtures/x/skills/a/pushes.test.sh"
git -C "$T/repo" init -q
echo "_scratch/" > "$T/repo/.gitignore"
touch "$T/repo/skills/a/tracked.test.sh" "$T/repo/skills/a/new.test.py" \
  "$T/repo/_scratch/snap/copy.test.sh" "$T/repo/lint/fixtures/x/skills/a/pushes.test.sh"
git -C "$T/repo" add .gitignore skills/a/tracked.test.sh lint/fixtures

want=$'skills/a/new.test.py\nskills/a/tracked.test.sh'
fails=0
for tree in repo plain; do
  got="$(AC_HARNESS_ROOT="$T/$tree" bash "$RUNNER" --list)"
  [ "$got" = "$want" ] && continue
  printf 'FAIL run-all-proofs.test.sh (%s): --list gave\n%s\nwant\n%s\n' "$tree" "$got" "$want"
  fails=1
done
[ "$fails" -eq 0 ] && echo "run-all-proofs.test.sh: ok"
exit "$fails"
