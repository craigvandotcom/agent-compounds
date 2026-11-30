#!/usr/bin/env bash
# ASSURANCE-ROLE: test-harness
# CALLER: scripts/run-all-proofs.sh (glob-discovered; the CI proofs job runs it)
# reminder-cascade.test.sh — layers come out outermost first, labelled, once each, in one block,
# and the hook never fails.
#   PROBE: bash hooks/reminder-cascade.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
H="$HERE/reminder-cascade.sh"
S="$(mktemp -d)"
trap 'rm -rf "$S"' EXIT
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails+1)); }
layer() { mkdir -p "$1/.agents"; printf '%s\n' "$2" >"$1/.agents/reminder.md"; }
# run <home> <session-or-empty>: sets OUT and RC
run() {
  if [ -n "$2" ]; then OUT="$(HOME="$1" CLAUDE_PROJECT_DIR="$2" bash "$H" </dev/null 2>/dev/null)"
  else OUT="$(cd "$1" && env -u CLAUDE_PROJECT_DIR HOME="$1" bash "$H" </dev/null 2>/dev/null)"; fi
  RC=$?
}
expect() { # name expected-output
  if [ "$OUT" = "$2" ] && [ "$RC" -eq 0 ]; then pass "$1"; else fail "$1 (rc $RC, got: $OUT)"; fi
}

# fake tree: HOME > mission > software > app  (a path with a space in the middle level)
HM="$S/home"
mkdir -p "$HM/mission/my software/app"
layer "$HM" "machine line"
layer "$HM/mission/my software" "domain line"
layer "$HM/mission/my software/app" "app line"

run "$HM" "$HM/mission/my software/app"
expect "order, labels, skipped missing level (mission), space in path" "<reminder>
# machine
machine line
# my software
domain line
# app
app line
</reminder>"

run "$HM/" "$HM/mission/my software/app"
expect "HOME with a trailing slash" "<reminder>
# machine
machine line
# my software
domain line
# app
app line
</reminder>"

run "$HM" "$HM/mission/my software"
expect "session folder IS a layer: emitted once, deeper levels absent" "<reminder>
# machine
machine line
# my software
domain line
</reminder>"

run "$HM" "$HM"
expect "session folder is HOME: machine layer once" "<reminder>
# machine
machine line
</reminder>"

OUTSIDE="$S/elsewhere/proj"
mkdir -p "$OUTSIDE"
layer "$OUTSIDE" "outside line"
run "$HM" "$OUTSIDE"
expect "session outside HOME: only the HOME layer" "<reminder>
# machine
machine line
</reminder>"

run "$HM" ""
expect "no CLAUDE_PROJECT_DIR: PWD is the session folder" "<reminder>
# machine
machine line
</reminder>"

EMPTY="$S/emptyhome"
mkdir -p "$EMPTY/a/b"
run "$EMPTY" "$EMPTY/a/b"
expect "no files: prints nothing" ""

mkdir -p "$EMPTY/a/.agents"; : >"$EMPTY/a/.agents/reminder.md"
run "$EMPTY" "$EMPTY/a/b"
expect "an empty layer file counts as none" ""

# symlinked layer file, and dedupe by realpath when two levels resolve to one file
LK="$S/linkhome"
mkdir -p "$LK/store" "$LK/x/y"
printf 'linked line\n' >"$LK/store/real.md"
mkdir -p "$LK/.agents" "$LK/x/.agents"
ln -s "$LK/store/real.md" "$LK/.agents/reminder.md"
run "$LK" "$LK/x/y"
expect "symlinked layer file is read through the link" "<reminder>
# machine
linked line
</reminder>"
ln -s "$LK/store/real.md" "$LK/x/.agents/reminder.md"
run "$LK" "$LK/x/y"
expect "two layers with one realpath: emitted once, outermost wins" "<reminder>
# machine
linked line
</reminder>"
ln -sf "$LK/store/gone.md" "$LK/x/.agents/reminder.md"
run "$LK" "$LK/x/y"
expect "dangling symlink is skipped" "<reminder>
# machine
linked line
</reminder>"

# exit 0 always: unreadable layer, missing HOME, missing session folder
layer "$S/unr" "secret"; chmod 000 "$S/unr/.agents/reminder.md"
run "$S/unr" "$S/unr"
[ "$RC" -eq 0 ] && pass "exit 0 on an unreadable layer" || fail "exit 0 on an unreadable layer (rc $RC)"
run "$S/no-such-home" "$S/no-such-home"
expect "exit 0, silent, when HOME does not exist" ""
run "$HM" "$S/no-such-session"
expect "exit 0, HOME layer only, when the session folder does not exist" "<reminder>
# machine
machine line
</reminder>"
OUT="$(HOME="" CLAUDE_PROJECT_DIR="" bash "$H" </dev/null 2>/dev/null)"; RC=$?
expect "exit 0, silent, when HOME is empty" ""
chmod 600 "$S/unr/.agents/reminder.md"

[ "$fails" -eq 0 ]
