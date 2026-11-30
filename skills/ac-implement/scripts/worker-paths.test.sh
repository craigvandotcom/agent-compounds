#!/usr/bin/env bash
# worker-paths.test.sh — worker.md and SKILL.md name <scripts>, never a repo-relative literal.
#
# ASSURANCE
#   PROBE:      bash skills/ac-implement/scripts/worker-paths.test.sh
#   SCHEDULE:   every scripts/run-all-proofs.sh run (repo-wide *.test.sh discovery),
#               scheduled by CI's `proofs` job.
#   MODE:       blocking
#   ON-FAILURE: closed
#
# worker.md is spawned VERBATIM into consumer repos via .agents/skills/ (and equivalents),
# where there is no root skills/ dir — a literal `skills/ac-implement/scripts/…` or
# `skills/ac-pipeline/SKILL.md` path resolves nowhere there. Delegation contract
# (skills/ac-pipeline/references/delegation-contract.md): literal paths only, never a
# shell var — shell state does not persist across tool calls. The fix is a placeholder,
# `<scripts>`, substituted from a `SCRIPTS=<absolute path>` line the conductor appends to
# the spawn prompt (the same convention as `<id>`).
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
WORKER="$HERE/../references/worker.md"
SKILL="$HERE/../SKILL.md"

PASS=0
FAIL=0
ok()  { PASS=$(( PASS + 1 )); echo "  ok   — $*"; }
bad() { FAIL=$(( FAIL + 1 )); echo "  FAIL — $*"; }

[ -f "$WORKER" ] || { echo "worker-paths.test: worker.md missing at $WORKER"; exit 1; }
[ -f "$SKILL" ]  || { echo "worker-paths.test: SKILL.md missing at $SKILL"; exit 1; }

# --- worker.md: no literal scripts/skill path survives -----------------------------------

grep -q 'skills/ac-implement/scripts' "$WORKER" \
  && bad "worker.md still spells the literal 'skills/ac-implement/scripts' path" \
  || ok "worker.md names no literal 'skills/ac-implement/scripts' path"

grep -q 'skills/ac-pipeline/SKILL.md' "$WORKER" \
  && bad "worker.md still spells the literal 'skills/ac-pipeline/SKILL.md' path" \
  || ok "worker.md names no literal 'skills/ac-pipeline/SKILL.md' path"

grep -q '<scripts>' "$WORKER" \
  && ok "worker.md uses the <scripts> placeholder" \
  || bad "worker.md never uses <scripts>"

# --- worker.md: the session-start SCRIPTS= stop rule --------------------------------------

grep -q 'SCRIPTS=' "$WORKER" \
  && ok "worker.md names the SCRIPTS= line it substitutes <scripts> from" \
  || bad "worker.md never names a SCRIPTS= line"

grep -q 'No `SCRIPTS=` line' "$WORKER" && grep -q 'stop (§9)' "$WORKER" \
  && ok "worker.md states the no-SCRIPTS-line stop rule (§9, never a repo-relative fallback)" \
  || bad "worker.md is missing the no-SCRIPTS-line -> stop rule"

grep -qi 'repo-relative' "$WORKER" \
  && ok "worker.md names the repo-relative fallback it forbids" \
  || bad "worker.md does not forbid a repo-relative fallback"

# --- worker.md: the autopilot-boundary hand-back -------------------------------------------
# The commit lane's `NEXT: handback` routes to §9, whose unclaim is a plain `--status open`;
# only this line makes a protected or deleting bead return gated instead of claimable.
# return-hold.sh refuses a reason that does not start fork|authorization|intent|action.

grep -q 'return-hold.sh <id> --reason "authorization autopilot-boundary"' "$WORKER" \
  && ok "worker.md hands an autopilot-boundary bead back through return-hold.sh with an accepted reason" \
  || bad "worker.md never names the autopilot-boundary hand-back (return-hold.sh, reason 'authorization autopilot-boundary')"

grep -q 'AC2_AUTOPILOT' "$WORKER" && grep -q 'autopilot-protected' "$WORKER" \
  && ok "worker.md names the switch and the commit-lane refusal that trigger it" \
  || bad "worker.md does not name AC2_AUTOPILOT and autopilot-protected as the trigger"

# --- worker.md: the registration_token clause ------------------------------------------------
# macro_start_session returns the token beside the name; every later Agent Mail call (the
# first reservation, its renew, its release) is refused without it, and without this clause a
# spawned worker learns that only from the refusal (ac-po78). It points at the agent-mail
# skill by name, never a repo-relative path, and treats a token-less mint as a mint failure.

grep -q 'registration_token' "$WORKER" && grep -q 'every Agent Mail call' "$WORKER" \
  && ok "worker.md keeps the registration_token from the mint and passes it on every Agent Mail call" \
  || bad "worker.md never says to keep the registration_token and pass it on every Agent Mail call"

grep -q 'registration_token' "$WORKER" && grep -q 'returns no token, hand back' "$WORKER" \
  && ok "worker.md treats a mint that returns no registration_token as a mint failure" \
  || bad "worker.md does not treat a token-less mint (registration_token) as a mint failure"

grep -q '`agent-mail` skill' "$WORKER" && grep -q 'session-procedure.md' "$WORKER" \
  && ok "worker.md points at the agent-mail skill's session-procedure.md by name for the mint" \
  || bad "worker.md does not point at the agent-mail skill's session-procedure.md (registration_token)"

# --- worker.md: the hand-back receipt runs verbatim (dcg refuses a redirect to a variable path) ---

grep -qF 'tee "${d}hand-back"' "$WORKER" && ! grep -qF '> "${d}hand-back"' "$WORKER" \
  && ok "worker.md writes the hand-back receipt through tee, not a bare dynamic redirect" \
  || bad "worker.md's hand-back receipt is not a tee write (dcg refuses the bare redirect)"

if command -v dcg >/dev/null 2>&1; then
  dcg test "$(grep -m1 'tee .*hand-back' "$WORKER")" >/dev/null 2>&1 \
    && ok "dcg allows worker.md's hand-back receipt command as written" \
    || bad "dcg refuses worker.md's hand-back receipt command as written"
fi

# --- SKILL.md: <scripts> is defined, and the appended SCRIPTS= line is named --------------

grep -qE '`<scripts>`.*=|`<scripts>` is its' "$SKILL" \
  && ok "SKILL.md defines <scripts>" \
  || bad "SKILL.md never defines <scripts>"

grep -q 'SCRIPTS=' "$SKILL" \
  && ok "SKILL.md names the appended SCRIPTS= line" \
  || bad "SKILL.md never names an appended SCRIPTS= line"

grep -q 'skills/ac-implement/scripts' "$SKILL" \
  && bad "SKILL.md still spells the literal 'skills/ac-implement/scripts' path" \
  || ok "SKILL.md names no literal 'skills/ac-implement/scripts' path"

echo ""
echo "worker-paths.test: $PASS passed, $FAIL failed"
if [ "$PASS" -eq 0 ]; then
  echo "worker-paths.test: NOT-GATED — zero cases ran; a harness that asserted nothing is not a pass"
  exit 1
fi
[ "$FAIL" -eq 0 ]
