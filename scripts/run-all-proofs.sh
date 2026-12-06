#!/usr/bin/env bash
#
# run-all-proofs.sh — execute every committed proof-test harness in this registry.
#
# Born from ac-on0y.1. At its writing 14 shell harnesses and 1 python harness existed
# and NOT ONE workflow executed any of them: `grep -l 'test\.sh' .github/workflows/*.yml`
# exited 1. A proof test that never runs is documentation, not assurance — the same
# failure class lint.sh Check 18 was born from.
#
# Usage:
#   run-all-proofs.sh          run every discovered harness; exit 1 if any fails
#   run-all-proofs.sh --list   print the harnesses that WOULD run (repo-relative,
#                                 sorted, one per line) and exit 0 — this is the
#                                 exact inventory the CI `proofs` job runs
#                                 (.github/workflows/registry-lint.yml)
#
# Harness exit contract:
#   0    pass
#   77   self-skip: a precondition this runner cannot provision. Reported LOUDLY and
#        counted — never silently swallowed. A run in which EVERY harness skipped
#        fails, because it verified nothing.
#   any  fail
#
# Discovery is repo-wide on purpose. A harness that lands somewhere unexpected must be
# RUN, not missed — CI's `proofs` job invokes this script directly
# (.github/workflows/registry-lint.yml), so a narrowed glob here is a visible diff in
# that job's own definition, not a silent coverage loss.
#
set -uo pipefail

ROOT="${AC_HARNESS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# Harnesses push only to local bare repos. A git command that escapes its sandbox must
# fail, never publish this checkout: block ssh and credential prompts for the whole run.
export GIT_SSH_COMMAND=false GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=false

# ---------------------------------------------------------------------------
# Known-red quarantine — "<repo-relative harness>|<bead id>|<why>"
# ---------------------------------------------------------------------------
# A quarantined harness STILL RUNS and its full output is printed; only its failure
# is prevented from failing the job. That is the difference between quarantine and a
# skip, and the reason a quarantine is never silent.
#
# SELF-EXPIRING: if a quarantined harness PASSES, this runner FAILS. A quarantine that
# outlives its defect is a lie about what is covered, and nobody remembers to remove it.
QUARANTINE=(
)

# ---------------------------------------------------------------------------
# Known-flaky — "<repo-relative harness>|<bead id>|<why>"
# ---------------------------------------------------------------------------
# Retried up to FLAKY_RETRIES times. If a retry was NEEDED, that fact is printed loudly
# and named in the summary: a flake that passes on retry is still evidence, not silence.
FLAKY=(
)
FLAKY_RETRIES=2

# ---------------------------------------------------------------------------

# Print every harness this runner would execute, repo-relative and sorted.
# Tracked plus untracked-not-ignored: a gitignored copy of the tree (a scratch snapshot,
# _archive/) is never a harness, and neither is a lint fixture (lint/fixtures/ holds files
# that lint checks read, not harnesses to run).
# Outside a git checkout (a fixture tree), fall back to the walk.
discover() {
  if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$ROOT" ls-files --cached --others --exclude-standard -- '*.test.sh' '*.test.py' \
        ':(exclude)lint/fixtures/**' \
      | while IFS= read -r f; do [ -f "$ROOT/$f" ] && printf '%s\n' "$f"; done
  else
    find "$ROOT" \( -type d \( -name node_modules -o -name _archive -o -name .git \) \
      -o -path "$ROOT/lint/fixtures" \) -prune -o \
      -type f \( -name '*.test.sh' -o -name '*.test.py' \) -print 2>/dev/null | sed "s#^$ROOT/##"
  fi | LC_ALL=C sort -u
}

# registry_lookup <repo-relative path> <entry...> -> echoes "<bead>|<why>", rc 0 if found
registry_lookup() {
  local want="$1" entry
  shift
  for entry in "$@"; do
    [ -n "$entry" ] || continue
    if [ "${entry%%|*}" = "$want" ]; then
      printf '%s\n' "${entry#*|}"
      return 0
    fi
  done
  return 1
}

# Every path named by a registry must exist, or the registry is stale and lying.
# verify_registry <label> <entry...>
verify_registry() {
  local label="$1" entry rc=0
  shift
  for entry in "$@"; do
    [ -n "$entry" ] || continue
    if [ ! -f "$ROOT/${entry%%|*}" ]; then
      echo "FAIL: $label names '${entry%%|*}', which does not exist — stale registry entry"
      rc=1
    fi
  done
  return $rc
}

# run_one <repo-relative path> -> exit code of the harness
run_one() {
  local rel="$1" abs="$ROOT/$1"
  case "$rel" in
    *.py) python3 "$abs" 2>&1 ;;
    *)    bash "$abs" 2>&1 ;;
  esac
}

if [ "${1:-}" = "--list" ]; then
  discover
  exit 0
fi

if [ "${1:-}" != "" ]; then
  echo "usage: $(basename "$0") [--list]" >&2
  exit 2
fi

mapfile -t HARNESSES < <(discover)

echo "=== proof-test harnesses: $ROOT ==="
echo ""

FAILED=()
PASSED=()
SKIPPED=()
QUARANTINED_RED=()
QUARANTINE_STALE=()
FLAKE_RETRIED=()

# Bounded parallelism: every harness runs in its own mktemp sandbox and is independent.
# Buffer per-index output and replay in exact sorted HARNESSES order so output/exit are isomorphic.
_DEFAULT_JOBS=1
if command -v nproc >/dev/null 2>&1; then
  _DEFAULT_JOBS=$(nproc)
elif command -v sysctl >/dev/null 2>&1; then
  _DEFAULT_JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 1)
fi
[ "$_DEFAULT_JOBS" -gt 8 ] && _DEFAULT_JOBS=8
JOBS="${AC_PROOF_JOBS:-$_DEFAULT_JOBS}"
case "$JOBS" in ''|*[!0-9]*|0) JOBS=1 ;; esac

_PROOF_TMP=$(mktemp -d "${TMPDIR:-/tmp}/run-all-proofs.XXXXXX")
trap 'rm -rf "$_PROOF_TMP"' EXIT

_run_harness_slot() {
  local idx="$1" rel="$2" f_meta="$3" attempts=1 n=0 rc=0
  [ -n "$f_meta" ] && attempts=$(( FLAKY_RETRIES + 1 ))
  while : ; do
    n=$(( n + 1 ))
    run_one "$rel" >"$_PROOF_TMP/$idx.out" 2>&1
    rc=$?
    { [ "$rc" -eq 0 ] || [ "$rc" -eq 77 ] || [ "$n" -ge "$attempts" ]; } && break
    printf '%s\n' "--- $rel: attempt $n exited $rc, retrying (known-flaky ${f_meta%%|*}) ---" >>"$_PROOF_TMP/$idx.retry"
  done
  printf '%s %s\n' "$rc" "$n" >"$_PROOF_TMP/$idx.meta"
}

_ACTIVE=0
for idx in "${!HARNESSES[@]}"; do
  rel="${HARNESSES[$idx]}"
  [ -n "$rel" ] || continue
  f_meta=$(registry_lookup "$rel" ${FLAKY[@]+"${FLAKY[@]}"}) || f_meta=""
  if [ "$JOBS" -le 1 ]; then
    _run_harness_slot "$idx" "$rel" "$f_meta"
  else
    _run_harness_slot "$idx" "$rel" "$f_meta" &
    _ACTIVE=$(( _ACTIVE + 1 ))
    if [ "$_ACTIVE" -ge "$JOBS" ]; then
      wait -n 2>/dev/null || wait
      _ACTIVE=$(( _ACTIVE - 1 ))
    fi
  fi
done
wait

for idx in "${!HARNESSES[@]}"; do
  rel="${HARNESSES[$idx]}"
  [ -n "$rel" ] || continue

  q_meta=""; f_meta=""
  q_meta=$(registry_lookup "$rel" ${QUARANTINE[@]+"${QUARANTINE[@]}"}) || q_meta=""
  f_meta=$(registry_lookup "$rel" ${FLAKY[@]+"${FLAKY[@]}"}) || f_meta=""

  [ -f "$_PROOF_TMP/$idx.retry" ] && cat "$_PROOF_TMP/$idx.retry"
  read -r rc n <"$_PROOF_TMP/$idx.meta"
  out=$(cat "$_PROOF_TMP/$idx.out")

  if [ "$rc" -eq 0 ] && [ "$n" -gt 1 ]; then
    FLAKE_RETRIED+=("$rel (passed on attempt $n; bead ${f_meta%%|*})")
  fi

  if [ "$rc" -eq 0 ]; then
    if [ -n "$q_meta" ]; then
      # The quarantine outlived the defect. Fail loudly: stale quarantine reads as coverage.
      printf 'STALE-QUARANTINE  %s  (bead %s)\n' "$rel" "${q_meta%%|*}"
      QUARANTINE_STALE+=("$rel (bead ${q_meta%%|*})")
    else
      printf 'PASS              %s\n' "$rel"
      PASSED+=("$rel")
    fi
  elif [ "$rc" -eq 77 ]; then
    printf 'SKIP              %s  (exit 77 — precondition unavailable)\n' "$rel"
    printf '%s\n' "$out" | sed 's/^/                  | /'
    SKIPPED+=("$rel")
  elif [ -n "$q_meta" ]; then
    printf 'QUARANTINED-RED   %s  (bead %s — %s)\n' "$rel" "${q_meta%%|*}" "${q_meta#*|}"
    printf '%s\n' "$out" | sed 's/^/                  | /'
    QUARANTINED_RED+=("$rel (bead ${q_meta%%|*})")
  else
    printf 'FAIL              %s  (exit %s)\n' "$rel" "$rc"
    printf '%s\n' "$out" | sed 's/^/                  | /'
    FAILED+=("$rel")
  fi
done

echo ""
echo "=== summary ==="
printf 'discovered %s · passed %s · failed %s · quarantined-red %s · skipped %s\n' \
  "${#HARNESSES[@]}" "${#PASSED[@]}" "${#FAILED[@]}" "${#QUARANTINED_RED[@]}" "${#SKIPPED[@]}"

RC=0

# A gate that verified nothing must fail. An empty inventory means the glob broke.
if [ "${#HARNESSES[@]}" -eq 0 ]; then
  echo "FAIL: discovered ZERO harnesses — this run verified nothing (NOT-GATED)"
  RC=1
fi

# Likewise if every harness opted out.
if [ "${#HARNESSES[@]}" -gt 0 ] && [ "${#SKIPPED[@]}" -eq "${#HARNESSES[@]}" ]; then
  echo "FAIL: EVERY harness self-skipped — this run verified nothing (NOT-GATED)"
  RC=1
fi

verify_registry QUARANTINE ${QUARANTINE[@]+"${QUARANTINE[@]}"} || RC=1
verify_registry FLAKY ${FLAKY[@]+"${FLAKY[@]}"} || RC=1

if [ "${#SKIPPED[@]}" -gt 0 ]; then
  echo "NOT-FULLY-GATED: ${#SKIPPED[@]} harness(es) self-skipped — coverage is incomplete this run:"
  printf '  - %s\n' "${SKIPPED[@]}"
fi

if [ "${#FLAKE_RETRIED[@]}" -gt 0 ]; then
  echo "FLAKE-RETRY-USED: a known-flaky harness needed a retry (evidence, not silence):"
  printf '  - %s\n' "${FLAKE_RETRIED[@]}"
fi

if [ "${#QUARANTINED_RED[@]}" -gt 0 ]; then
  echo "QUARANTINED (red, not gating — each cites an open bead):"
  printf '  - %s\n' "${QUARANTINED_RED[@]}"
fi

if [ "${#QUARANTINE_STALE[@]}" -gt 0 ]; then
  echo "FAIL: quarantined harness(es) now PASS — remove the QUARANTINE entry and close the bead:"
  printf '  - %s\n' "${QUARANTINE_STALE[@]}"
  RC=1
fi

if [ "${#FAILED[@]}" -gt 0 ]; then
  echo "FAIL: ${#FAILED[@]} harness(es) failed:"
  printf '  - %s\n' "${FAILED[@]}"
  RC=1
fi

# Make the loud parts loud where the workflow actually shows them.
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Proof-test harnesses"
    echo ""
    echo "discovered ${#HARNESSES[@]} · passed ${#PASSED[@]} · failed ${#FAILED[@]} · quarantined-red ${#QUARANTINED_RED[@]} · skipped ${#SKIPPED[@]}"
    [ "${#SKIPPED[@]}" -gt 0 ] && { echo ""; echo "**NOT-FULLY-GATED — self-skipped:**"; printf -- '- %s\n' "${SKIPPED[@]}"; }
    [ "${#FLAKE_RETRIED[@]}" -gt 0 ] && { echo ""; echo "**Flake retry used:**"; printf -- '- %s\n' "${FLAKE_RETRIED[@]}"; }
    [ "${#QUARANTINED_RED[@]}" -gt 0 ] && { echo ""; echo "**Quarantined (red, not gating):**"; printf -- '- %s\n' "${QUARANTINED_RED[@]}"; }
    [ "${#FAILED[@]}" -gt 0 ] && { echo ""; echo "**Failed:**"; printf -- '- %s\n' "${FAILED[@]}"; }
  } >> "$GITHUB_STEP_SUMMARY"
fi

[ $RC -eq 0 ] && echo "OK: every non-quarantined harness passed"
exit $RC
