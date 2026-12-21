#!/usr/bin/env bash
# ASSURANCE-ROLE: test-harness
# CALLER: scripts/run-all-proofs.sh (glob-discovered; the CI proofs job runs it)
# pre-commit.test.sh — the pre-commit gate judges STAGED content: a clean index passes (relative
# or absolute GIT_INDEX_FILE), a staged dangling /ac- citation and a staged undefined Python name
# are refused even when the working tree is clean. Runs the real hook against throwaway indexes;
# the real index and working tree are never touched. It also proves the CONSUMER side (ac-4hpn):
# the same hook, installed as sync.sh installs it in a consumer app (a relative symlink into this
# registry), runs check 35 against the consumer root — an invalid board is refused, a valid board
# passes, and a repo with no board skips.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$ROOT/hooks/pre-commit"
command -v uvx >/dev/null 2>&1 || command -v ruff >/dev/null 2>&1 || { echo "SKIP: no ruff/uvx"; exit 77; }
cd "$ROOT" || exit 2
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# Run registry-side cases in an isolated clone so we never mutate $ROOT/.git/objects
# or $ROOT/_scratch/, and never read live gitignored FRICTIONS.md / .beads/.
REG="$T/registry"
git clone -q --no-hardlinks "$ROOT" "$REG"
fails=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails+1)); }
fresh() { cp "$(git -C "$REG" rev-parse --git-path index)" "$1"; }
stage() {  # stage <index> <path> <text-to-append>
  local b; b=$( { GIT_INDEX_FILE="$1" git -C "$REG" show ":$2"; printf '%s' "$3"; } | git -C "$REG" hash-object -w --stdin)
  GIT_INDEX_FILE="$1" git -C "$REG" update-index --cacheinfo "$(git -C "$REG" ls-files -s -- "$2" | cut -d' ' -f1),$b,$2"
}

fresh "$T/abs.index"
( cd "$REG" && GIT_INDEX_FILE="$T/abs.index" bash "$HOOK" >/dev/null 2>&1 ) && ok "clean index (absolute path) passes" || bad "clean index (absolute path) refused"

mkdir -p "$REG/_scratch"; REL="_scratch/pre-commit-test-$$.index"; fresh "$REG/$REL"
( cd "$REG" && GIT_INDEX_FILE="$REL" bash "$HOOK" >/dev/null 2>&1 ) && ok "clean index (relative path) passes" || bad "clean index (relative path) refused"
rm -f "$REG/$REL"

fresh "$T/cite.index"; stage "$T/cite.index" skills/ac-board/SKILL.md $'\nRun `/ac-no-such-skill` next.\n'
out="$(cd "$REG" && GIT_INDEX_FILE="$T/cite.index" bash "$HOOK" 2>&1)" && bad "staged dangling citation passed" \
  || { echo "$out" | grep -q 'ac-no-such-skill' && ok "staged dangling citation refused, named" || bad "refused, but not for the citation"; }

fresh "$T/py.index"; stage "$T/py.index" skills/ac-board/scripts/render.py $'\nprint(undefined_name_xyz)\n'
out="$(cd "$REG" && GIT_INDEX_FILE="$T/py.index" bash "$HOOK" 2>&1)" && bad "staged undefined Python name passed" \
  || { echo "$out" | grep -q 'undefined_name_xyz' && ok "staged undefined Python name refused by ruff (working tree clean)" || bad "refused, but not by ruff"; }

# --- consumer repos: the shared 60-ac-lint entry judges THEIR board (ac-4hpn) ----
# Build the layout sync.sh installs in a consumer app: the chain entry is a
# RELATIVE symlink into this registry, so the hook must resolve the canon through
# its own path — not the consumer checkout (which has no lint.sh).
CONSUMER="$T/consumer-app"
mkdir -p "$CONSUMER/.beads"
git init -q "$CONSUMER"
git -C "$CONSUMER" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
LINK_DIR="$CONSUMER/.git/hooks/hooks.d/pre-commit"
mkdir -p "$LINK_DIR"
ln -s "$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[2], sys.argv[1]))' "$LINK_DIR" "$HOOK")" "$LINK_DIR/60-ac-lint"

printf 'not json at all\n' > "$CONSUMER/.beads/issues.jsonl"
# Unrelated staged commit skips board check even when issues.jsonl on disk is broken
printf 'hello\n' > "$CONSUMER/app.txt"
git -C "$CONSUMER" add app.txt
( cd "$CONSUMER" && bash "$LINK_DIR/60-ac-lint" >/dev/null 2>&1 ) && ok "consumer unrelated commit skips board check" || bad "consumer unrelated commit blocked by unstaged board"
git -C "$CONSUMER" reset -q HEAD app.txt

git -C "$CONSUMER" add .beads/issues.jsonl
out="$(cd "$CONSUMER" && bash "$LINK_DIR/60-ac-lint" 2>&1)" && bad "consumer invalid board passed" \
  || { echo "$out" | grep -q 'not JSON' && ok "consumer invalid board refused by the shared hook" || bad "consumer board refused, but not for the board: $out"; }

printf '%s\n' '{"id":"ac-ok","status":"open","created_at":"2026-08-25T10:00:00Z","labels":["origin:manual"],"title":"ok"}' > "$CONSUMER/.beads/issues.jsonl"
git -C "$CONSUMER" add .beads/issues.jsonl
( cd "$CONSUMER" && bash "$LINK_DIR/60-ac-lint" >/dev/null 2>&1 ) && ok "consumer valid board passes" || bad "consumer valid board refused"

# consumer repos grandfather pre-2026-12-19 closures but refuse new ones without a landing record
printf '%s\n' '{"id":"ac-legacy","status":"closed","created_at":"2026-10-01T10:00:00Z","closed_at":"2026-12-18T12:00:00Z","labels":["origin:manual"],"title":"legacy close"}' > "$CONSUMER/.beads/issues.jsonl"
git -C "$CONSUMER" add .beads/issues.jsonl
( cd "$CONSUMER" && bash "$LINK_DIR/60-ac-lint" >/dev/null 2>&1 ) && ok "consumer grandfathers pre-2026-12-19 closure" || bad "consumer refused legacy closure"
printf '%s\n' '{"id":"ac-new","status":"closed","created_at":"2026-10-01T10:00:00Z","closed_at":"2026-12-19T12:00:00Z","labels":["origin:manual"],"title":"new close"}' > "$CONSUMER/.beads/issues.jsonl"
git -C "$CONSUMER" add .beads/issues.jsonl
out="$(cd "$CONSUMER" && bash "$LINK_DIR/60-ac-lint" 2>&1)" && bad "consumer new closure without landing passed" \
  || { echo "$out" | grep -q 'ac-new' && ok "consumer refuses 2026-12-19+ closure without landing record" || bad "consumer refused, wrong reason: $out"; }
printf '%s\n' '{"id":"ac-ok","status":"open","created_at":"2026-08-25T10:00:00Z","labels":["origin:manual"],"title":"ok"}' > "$CONSUMER/.beads/issues.jsonl"
git -C "$CONSUMER" add .beads/issues.jsonl

# the consumer's own friction logs: an unscorable entry is refused, a scorable one passes
mkdir -p "$CONSUMER/skills/s"
printf -- '---\nskill: s\n---\n\n## f\n- impact: M\n- frequency: every build\n- perceptibility: loud\n- recurrence: 1\n- status: open\n' > "$CONSUMER/skills/s/FRICTIONS.md"
out="$(cd "$CONSUMER" && bash "$LINK_DIR/60-ac-lint" 2>&1)" && bad "consumer unscorable friction passed" \
  || { echo "$out" | grep -q 'NOT-SCORABLE: f ' && ok "consumer unscorable friction refused" || bad "refused, but not for the friction: $out"; }
sed -i 's/every build/frequent/' "$CONSUMER/skills/s/FRICTIONS.md"
( cd "$CONSUMER" && bash "$LINK_DIR/60-ac-lint" >/dev/null 2>&1 ) && ok "consumer scorable friction passes" || bad "consumer scorable friction refused"
rm -r "$CONSUMER/skills"
rm -f "$CONSUMER/.beads/issues.jsonl"
( cd "$CONSUMER" && bash "$LINK_DIR/60-ac-lint" >/dev/null 2>&1 ) && ok "consumer with no board skips (exit 0)" || bad "consumer with no board refused"

echo "pre-commit.test.sh: $fails failure(s)"
[ "$fails" -eq 0 ]
