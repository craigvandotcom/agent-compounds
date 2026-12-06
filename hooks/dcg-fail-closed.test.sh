#!/usr/bin/env bash
# ASSURANCE-ROLE: test-harness
# CALLER: scripts/run-all-proofs.sh (glob-discovered; the CI proofs job runs it)
# dcg-fail-closed.test.sh — the wrapper passes dcg's decisions, blocks when dcg cannot decide,
# and needs no writable /tmp to do either.
#   PROBE: bash hooks/dcg-fail-closed.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$HERE/dcg-fail-closed.sh"
S="$(mktemp -d)"
trap 'rm -rf "$S"' EXIT
fails=0
PAYLOAD='{"tool_name":"Bash","tool_input":{"command":"ls"}}'
stub() { printf '#!/bin/sh\n%s\n' "$2" >"$S/$1"; chmod +x "$S/$1"; }
check() { # name expected-rc stub [TMPDIR] [want-stdout] [want-stderr-substr]
  local name="$1" want_rc="$2" st="$3" tmpd="${4:-$S}" want_out="${5-}" want_err="${6-}"
  local rc out err
  DCG_UNDER_TEST="$S/$st" TMPDIR="$tmpd" sh "$W" <<<"$PAYLOAD" >"$S/stdout" 2>"$S/stderr"
  rc=$?
  out="$(cat "$S/stdout")"
  err="$(cat "$S/stderr")"
  if [ "$rc" -ne "$want_rc" ]; then
    echo "FAIL $name (rc $rc, want $want_rc) err=$err"
    fails=$((fails+1))
    return
  fi
  if [ -n "$want_out" ] && [ "$out" != "$want_out" ]; then
    echo "FAIL $name (stdout '$out', want '$want_out')"
    fails=$((fails+1))
    return
  fi
  if [ -n "$want_err" ] && ! printf '%s' "$err" | grep -qF "$want_err"; then
    echo "FAIL $name (stderr missing '$want_err': '$err')"
    fails=$((fails+1))
    return
  fi
  echo "PASS $name"
}
stub allow 'exit 0'
stub deny 'printf "%s" "{\"decision\":\"block\"}"; exit 0'
stub crash 'echo boom >&2; exit 3'
stub garbage 'echo not-json; exit 0'
check "silent allow passes" 0 allow
check "json decision passes" 0 deny "$S" '{"decision":"block"}'
check "crash blocks" 2 crash "$S" "" "BLOCKED"
check "non-json blocks with snippet" 2 garbage "$S" "" "BLOCKED"
grep -qF "not-json" "$S/stderr" && echo "PASS non-json stderr includes output snippet" || { echo "FAIL non-json stderr missing snippet: $(cat "$S/stderr")"; fails=$((fails+1)); }
check "missing dcg blocks" 2 absent "$S" "" "BLOCKED"
check "allow passes with no usable tmp dir" 0 allow /nonexistent
check "crash blocks with no usable tmp dir" 2 crash /nonexistent "" "BLOCKED"
# missing jq on PATH -> fail closed naming jq and BLOCKED
NOJQ="$S/nojq"; mkdir -p "$NOJQ"
DCG_UNDER_TEST="$S/allow" PATH="$NOJQ" /bin/sh "$W" <<<"$PAYLOAD" >"$S/stdout" 2>"$S/stderr"
rc=$?
if [ "$rc" -eq 2 ] && grep -qF "jq" "$S/stderr" && grep -qF "BLOCKED" "$S/stderr"; then
  echo "PASS missing jq blocks naming jq"
else
  echo "FAIL missing jq (rc $rc, err=$(cat "$S/stderr"))"; fails=$((fails+1))
fi
grep -q 'mktemp' "$W" && { echo "FAIL wrapper still makes a temp file"; fails=$((fails+1)); } || echo "PASS no temp file"
[ "$fails" -eq 0 ]
