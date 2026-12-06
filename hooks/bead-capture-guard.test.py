# ASSURANCE-ROLE: test-harness
# CALLER: scripts/run-all-proofs.sh (glob-discovered, executed by the registry-lint
# `proofs` CI job).
# Deliberately UNWIRED in engine/hooks.wiring.json: it is the PROOF for bead-capture-guard.py,
# not a hook itself. Declared so orphan detection (lint Check 21) does not read a live
# proof harness as a dead executable.
import json
import os
import pathlib
import subprocess
import sys
import tempfile

G = os.path.join(os.path.dirname(os.path.abspath(__file__)), "bead-capture-guard.py")
BLOCK, ALLOW = 2, 0
cases = [
 (BLOCK, 'br create "x" -t task -p 2',                              "bare create, no labels"),
 (ALLOW, 'br create "x" -t task -l "origin:ac-review,unrefined,impact:data" -d "- AC: x. Probe: `true` - tier: none"', "create with origin + probe"),
 (BLOCK, 'br create "x" -t task -l "triage,unrefined"',             "labels but no origin"),
 (ALLOW, 'br create --help',                                        "help"),
 (ALLOW, 'br list --json',                                          "other subcommand"),
 (ALLOW, 'bv --robot-next',                                         "bv untouched"),
 (ALLOW, 'br q "x" -t epic -l origin:manual',                       "quick capture with origin"),
 (BLOCK, 'br q "x" -l unrefined',                                   "quick capture without"),
 (ALLOW, 'br create "t" -t epic -l "origin:x" -d "then run br create foo"', "br create inside description"),
 (ALLOW, 'echo "br create foo"',                                    "br create inside echo string"),
 (ALLOW, 'git commit -m "br create thing"',                         "br create in commit msg"),
 (BLOCK, 'cd /tmp && br create "y" -t task',                        "chained after cd"),
  (ALLOW, 'cd /tmp && br create "y" -t task -l origin:ac-land,unrefined,impact:data -d "- AC: x. Probe: `true` - tier: none"', "chained, labelled"),
 (ALLOW, 'br create "x" -t epic --labels=origin:ac-backlog',        "--labels= form"),
 (BLOCK, 'br create "x" --labels=hygiene',                          "--labels= without origin"),
 (BLOCK, 'FOO=1 br create "x" -t task',                             "env-prefixed"),
 (BLOCK, 'br create "x" -l "notorigin:sneaky"',                     "origin as substring must not pass"),
  (ALLOW, 'br create "x" -t investigation -l "unrefined,origin:ac-qa,impact:data"', "origin second in list"),
 (ALLOW, 'br create "x" -t task -l "origin:unknown,unrefined" -d "- AC: x. Probe: `true` - tier: none"', "unknown is legal"),
 (ALLOW, "cat <<'EOF'\nbr create nope\nEOF",                        "heredoc body"),
 # --- origin gate: multi-line shapes (ac-y25j). A heredoc body is DATA, never a
 # command position: `br create` inside it stays ALLOW, but a `br create` on its own
 # line after a heredoc (or after any statement) is a real command and must be checked.
 (BLOCK, 'echo hi\nbr create "t" -t task -p 2 -l human-gate',
         "newline-separated create, no origin"),
 (BLOCK, "cat > /tmp/x.md <<'EOF'\nit's a body\nEOF\nbr create \"t\" -t task -p 2 -l human-gate",
         "apostrophe in heredoc body, then create, no origin"),
 (ALLOW, 'br create "x" -t epic -l "origin:a" ; br create "y" -t epic -l origin:b', "two labelled creates"),
 (BLOCK, 'br create "x" -l origin:a ; br create "y" -t task',       "second create unlabelled"),
 (ALLOW, 'echo "unbalanced \'quote',                                "unparseable -> fail open"),
 (ALLOW, '/Users/x/.local/bin/br create "z" -t epic -l origin:ac-review,impact:data', "absolute path br"),
 (BLOCK, '/Users/x/.local/bin/br create "z" -t bug',                "absolute path br, no origin"),
# qa-shared.md ships an origin placeholder the caller must substitute. An UNsubstituted
  # placeholder must still block — otherwise a copy-paste files beads with a literal
  # "origin:<ac-qa>" and the provenance data is junk.
  (BLOCK, 'br create "x" -t bug --labels "origin:<ac-qa>,qa-finding,unrefined"',
          "unsubstituted placeholder must block"),
  (ALLOW, 'br create "x" -t bug --labels "origin:ac-qa,qa-finding,unrefined,impact:data" -d "- AC: x. Probe: `true` - tier: none"',
          "substituted placeholder passes"),
 # --- readiness axis ---
 (BLOCK, 'br create "x" -t task -l "origin:ac-review"',        "task, origin but no readiness"),
 (BLOCK, 'br create "x" -t bug -l "origin:ac-review,review-finding"', "bug, no readiness"),
 (ALLOW, 'br create "x" -t task -l "origin:ac-review,unrefined,impact:data" -d "- AC: x. Probe: `true` - tier: none"',  "task + unrefined"),
 (ALLOW, 'br create "x" -t decision -l "origin:dream,human-gate"',    "decision + human-gate"),
 (BLOCK, 'br create "x" -t task -l "origin:x,refined" -d "- AC: x. Probe: `true` - tier: none"',  "refined rejected at create, sole writer is stamp-refined.sh"),
 # ac-4y7l.13: `refined` must be refused whatever readiness label rides beside it and
 # whatever the type — a readiness label present does not make it exempt.
 (BLOCK, 'br create "x" -t task -l "origin:x,unrefined,refined" -d "- AC: x. Probe: `true` - tier: none"',
         "refined beside a readiness label is still blocked"),
 (BLOCK, 'br create "x" -t task -l "origin:x,unrefined" -l "refined" -d "- AC: x. Probe: `true` - tier: none"',
         "refined in a separate -l flag is still blocked"),
 (BLOCK, 'br create "x" -l "origin:x,unrefined,refined" -d "- AC: x. Probe: `true` - tier: none"',
         "refined with no -t (defaults to task) is still blocked"),
 (BLOCK, 'br create "Epic: x" -t epic -l "origin:x,refined"',
         "refined on an epic is still blocked — no type exemption"),
 # Epics are containers, never picked up — exempt, and must stay exempt or every
 # epic-creation template in the registry breaks.
 (ALLOW, 'br create "Epic: x" -t epic -l "origin:ac-review,impact:data"',        "epic exempt from readiness"),
 (ALLOW, 'br create "Epic: x" --type=epic -l "origin:ac-hygiene,impact:data"',   "epic via --type= form"),
 # Unknowable type must SKIP readiness, not block: `<type>` could stand for epic.
 (ALLOW, 'br create "x" -t <type> -l "origin:ac-backlog"',      "placeholder type skips readiness"),
 (BLOCK, 'br create "x" -l "origin:ac-backlog"',                "no -t defaults to task, still needs readiness"),
 # -l is repeatable; readiness may live in the SECOND flag.
  (ALLOW, 'br create "x" -t task -l "origin:x" -l "unrefined" -d "- AC: x. Probe: `true` - tier: none"', "readiness in a repeated -l"),
  (BLOCK, 'br create "x" -t task -l "origin:x" -l "backend"',         "repeated -l, still no readiness"),
  # --- probe axis: born probe-bearing (ac-v5vi). Implementable types (bug/task/feature)
  # need one `Probe: `<command>`` ... tier: line in the body; epic/decision/investigation
  # are exempt; an absent description blocks; a placeholder body skips (bead_type doctrine).
  (BLOCK, 'br create "x" -t bug -l "origin:ac-triage,unrefined"',        "bug without Probe -> refused"),
 (ALLOW, 'br create "x" -t bug -l "origin:ac-triage,unrefined,impact:data" -d "- AC: x. Probe: `true` - tier: none"', "bug with Probe -> admitted"),
 (ALLOW, 'br create "x" -t investigation -l "origin:ac-triage,unrefined,impact:data"', "investigation without Probe -> admitted"),
  (ALLOW, 'br create "Epic: x" -t epic -l "origin:ac-triage,impact:data"',           "epic without Probe -> admitted"),
  (BLOCK, 'br create "x" -t task -l "origin:ac-triage,unrefined"',       "task, absent description -> blocked"),
  (ALLOW, 'br create "x" -t task -l "origin:ac-triage,unrefined,impact:data" -d "<body>"', "placeholder body skips probe"),
  # a human-gate card closes on the human's act, not a probe: the canonical ACTION card
  # (human-gate-template.md, `-t task`) is admitted probe-less; drop human-gate and it is not.
  (ALLOW, 'br create "ACTION: renew cert" -t task -l "origin:manual,human-gate" -d "## Intent\nrenew"', "ACTION card, human-gate task without Probe -> admitted"),
  (BLOCK, 'br create "ACTION: renew cert" -t task -l "origin:manual,unrefined" -d "## Intent\nrenew"', "same card without human-gate -> refused"),
  # --- one origin per bead (ac-m9y4.6): the impact axis (ac-wp8i.3) is retired — an
  # `impact:` label is now inert prose, never checked. `origin:a,origin:b` used to exit 0
  # on the strength of "at least one origin present"; it must now block.
  (ALLOW, 'br create "x" -t task -l "origin:ac-implement,unrefined" -d "- AC: x. Probe: `true` - tier: none"',
          "automated origin, no impact label -> admitted (the impact axis is retired)"),
  (BLOCK, 'br create "x" -t epic -p 2 -l "origin:ac-beadify,origin:manual" -d y',
          "two origin: labels -> blocked (one origin per bead)"),
  (BLOCK, 'br create "x" -t task -l "origin:a" -l "origin:b,unrefined" -d "- AC: x. Probe: `true` - tier: none"',
          "two origin: labels across separate -l flags -> blocked"),
  (ALLOW, 'br create "x" -t task -l "origin:ac-review,unrefined,impact:data" -d "- AC: x. Probe: `true` - tier: none"',
          "exactly one origin, an incidental impact: label alongside it -> admitted"),
  # --- subagent refusal (ac-wp8i.3): a subagent files NOTHING — every create, fork
  # included, is refused and returned to the coordinator as a PROPOSED-BEAD.
  (BLOCK, 'br create "x" -t task -l "origin:ac-review,unrefined,impact:data" -d "- AC: x. Probe: `true` - tier: none"',
          "subagent, non-gate create -> refused", {"agent_id": "sub-1"}),
  (BLOCK, 'br create "x" -t decision -l "origin:ac-review,human-gate"',
          "subagent, human-gate fork -> refused", {"agent_id": "sub-1"}),
  # --- evasion classes (ac-review 2026-09-10): the guard must see a `br create` reached
  # through command substitution, a shell `-c` wrapper, or a command wrapper.
  (BLOCK, 'out=$(br create "x" -t task)',         "command substitution, no origin"),
  (BLOCK, '`br create "x" -t task`',              "backtick substitution, no origin"),
  (BLOCK, "sh -c 'br create \"x\" -t task'",      "shell -c wrapper, no origin"),
  (BLOCK, 'bash -c "br create x -t task"',        "bash -c wrapper, no origin"),
  (BLOCK, 'xargs br create "x" -t task',          "xargs wrapper, no origin"),
  (BLOCK, 'env br create "x" -t task',            "env wrapper, no origin"),
  (ALLOW, 'out=$(date)',                          "substitution with no bead create"),
  (BLOCK, 'br create "x" -t task -l "origin:ac-review,unrefined,impact:data,human-gate" -d "- AC: x. Probe: `true` - tier: none"',
          "subagent, bare human-gate on a task -> refused", {"agent_id": "sub-1"}),
  (BLOCK, 'br create "ACTION: do x" -t task -l "origin:ac-review,human-gate" -d "<body>"',
          "subagent, ACTION fork -> refused", {"agent_id": "sub-1"}),
  # --- subagent marker via the ambient AC_SUBAGENT env seam (harnesses that cannot supply
  # the agent_id stdin field set this instead).
  (BLOCK, 'br create "x" -t decision -l "origin:ac-review,human-gate"',
          "subagent via AC_SUBAGENT, decision fork -> refused", {}, {"AC_SUBAGENT": "1"}),
  (BLOCK, 'br create "x" -t task -l "origin:ac-review,unrefined,impact:data" -d "- AC: x. Probe: `true` - tier: none"',
          "subagent via AC_SUBAGENT, non-gate create -> refused", {}, {"AC_SUBAGENT": "1"}),
  # --- glued separators (ac-48vu): shlex keeps `;` / `&&` / `||` / `|` stuck to the
  # previous word, so the following `br create` was never a command of its own.
  (BLOCK, 'true; br create x -t task -l origin:x,refined',
          "glued semicolon, refined create is still inspected"),
  (BLOCK, 'cd /tmp; br create "y" -t task',
          "glued semicolon after cd, no origin"),
  (BLOCK, 'true&&br create "x" -t task',
          "glued && before br create, no origin"),
  (BLOCK, 'true||br create "x" -t task',
          "glued || before br create, no origin"),
  (BLOCK, 'true|br create "x" -t task',
          "glued pipe before br create, no origin"),
  (ALLOW, 'echo "true; br create foo"',
          "glued separator inside quotes is not a command"),
  (ALLOW, 'br create "x" -t epic -l "origin:manual" -d "a;b && c || d | e"',
          "separators inside a description stay data"),
]

# --- probe axis: file bodies and the dollar hatch (ac-6ian) ---
# `<body>` / `$VAR` stay a skip. `$(...)` does not: a command substitution the guard
# cannot reduce to one file is refused, and `$(cat path)` / `--description-file` are
# read so a real Probe line passes and a probe-less body does not.
_labelled = 'br create "x" -t task -l "origin:ac-triage,unrefined,impact:data" '
def _body_file(text):
    fh = tempfile.NamedTemporaryFile("w", suffix=".md", delete=False)
    fh.write(text)
    fh.close()
    return fh.name
_with_probe = _body_file("- AC: x. Probe: `true` - tier: none\n")
_without_probe = _body_file("a body with no probe line\n")
cases += [
  (ALLOW, _labelled + '-d "$BODY"',
          "unsubstituted $VAR body still skips the probe axis"),
  (ALLOW, _labelled + "-d '${BODY}'",
          "unsubstituted ${VAR} body still skips the probe axis"),
  (BLOCK, _labelled + '-d "$(printf no-probe)"',
          "command substitution is not waved through"),
  (ALLOW, _labelled + '-d "$(cat <file>)"',
          "unsubstituted cat <file> template still skips"),
  (ALLOW, _labelled + '-d "$(cat ' + _with_probe + ')"',
          "cat substitution with a Probe line is inspected and admitted"),
  (BLOCK, _labelled + '-d "$(cat ' + _without_probe + ')"',
          "cat substitution without a Probe line is refused"),
  (ALLOW, _labelled + '--description-file ' + _with_probe,
          "description-file with a Probe line is inspected and admitted"),
  (BLOCK, _labelled + '--description-file ' + _without_probe,
          "description-file without a Probe line is refused"),
  (BLOCK, _labelled + '--description-file ' + _with_probe + '.missing',
          "description-file that cannot be read is refused"),
  (BLOCK, _labelled + '--description-file -',
          "description-file from stdin cannot be verified and is refused"),
]

# --- bash drops the backslash before a backtick or `$` inside double quotes; shlex keeps it ---
cases += [
  (ALLOW, _labelled + r'-d "x Probe: \`grep -q foo bar.txt\` - tier: none"',
          "inline -d probe written with escaped backticks is admitted"),
  (ALLOW, _labelled + r'-d "x Probe: \`grep -q \$HOME bar.txt\` - tier: none"',
          "inline -d probe with an escaped dollar is admitted"),
  (BLOCK, _labelled + r'-d "x Probe: \`grep -c foo bar.txt\` - tier: none"',
          "escaped-backtick probe still goes through the shape check (grep -c refused)"),
  (BLOCK, _labelled + r'-d "x no probe here \`true\`"',
          "escaped backticks without a Probe line are still refused"),
]

# --- probe-shape axis (moved from lint Check 19, ac-review ruling 5): a `Probe:` line
# that runs must still MEASURE — these three shapes pass `no probe, no bead` (a runnable
# command with no syntax error) while measuring nothing, so they are born-refused here
# rather than caught later as a stale skill-doc template.
cases += [
  (BLOCK, _labelled + '-d "- AC: x. Probe: `pnpm test:integration:local -- __tests__/x.test.ts` - tier: supabase-integration"',
          "pnpm -- passthrough probe -> refused"),
  (BLOCK, _labelled + '-d "- AC: x. Probe: `npx vitest run __tests__/x.test.ts` - tier: standing-vitest"',
          "bare vitest run probe -> refused"),
  (BLOCK, _labelled + '-d "- AC: x. Probe: `grep -c foo file.ts` - tier: none"',
          "grep -c pass/fail probe -> refused"),
  (ALLOW, _labelled + '-d "- AC: x. Probe: `pnpm test:one __tests__/x.test.ts` - tier: standing-vitest"',
          "pnpm test:one probe -> admitted"),
  (ALLOW, _labelled + '-d "- AC: x. Probe: `VITEST_AFFECTED_DISABLED=1 npx vitest run __tests__/x.test.ts` - tier: standing-vitest"',
          "affected-disabled vitest probe -> admitted"),
  (ALLOW, _labelled + '-d "- AC: x. Probe: `npx vitest run --config vitest.integration.local.config.mts __tests__/x.test.ts` - tier: supabase-integration"',
          "integration-config vitest probe -> admitted"),
  (ALLOW, _labelled + '-d "- AC: x. Probe: `grep -q foo file.ts` - tier: none"',
          "grep -q probe -> admitted"),
  (ALLOW, _labelled + '-d "- AC: x. Probe: `! grep -q foo file.ts` - tier: none"',
          "! grep -q probe -> admitted"),
  # the shapes bead.py banned and this guard once did not: one rule, both callers.
  (BLOCK, _labelled + '-d "- AC: x. Probe: `pnpm exec vitest run` - tier: none"',
          "bare whole-suite vitest run probe -> refused"),
  (BLOCK, _labelled + '-d "- AC: x. Probe: `pnpm test` - tier: none"',
          "bare pnpm test probe -> refused"),
  (BLOCK, _labelled + '-d "- AC: x. Probe: `bash scripts/run-all-proofs.sh` - tier: none"',
          "run-all-proofs probe -> refused"),
  (BLOCK, _labelled + '-d "- AC: x. Probe: `supabase db push` - tier: none"',
          "supabase CLI probe -> refused"),
  (BLOCK, _labelled + '-d "- AC: x. Probe: `pnpm db:reset` - tier: none"',
          "db:reset probe -> refused"),
  (BLOCK, _labelled + '-d "- AC: x. Probe: `pnpm db:verify` - tier: none"',
          "db:verify probe -> refused"),
  (BLOCK, _labelled + '-d "- AC: x. Probe: `echo hi` - tier: none"',
          "echo-only probe -> refused"),
  (ALLOW, _labelled + '-d "- AC: x. Probe: `grep -cE foo file.ts | grep -qx 0` - tier: none"',
          "grep -c compared explicitly -> admitted"),
  # every Probe: line must be sound — one sound line no longer carries a banned one.
  (BLOCK, _labelled + '-d "- AC: a. Probe: `true` - tier: none\n- AC: b. Probe: `pnpm test` - tier: none"',
          "one sound probe beside a banned one -> refused"),
  # a `$`-expanded body path is its own refusal, never "no Probe: line".
  (BLOCK, _labelled + '--description-file $BODY',
          "description-file $VAR path -> refused as non-literal"),
  (BLOCK, _labelled + '--description-file $D/C1.md',
          "description-file $D/path -> refused as non-literal"),
  (BLOCK, _labelled + '-d "$(cat $BODY)"',
          "cat of a $VAR path -> refused as non-literal"),
  # --- optional markdown bold around Probe: ---
  (ALLOW, _labelled + '-d "- AC: x. **Probe:** `true` - tier: none"',
          "bold **Probe:** -> admitted"),
  (ALLOW, _labelled + '-d "- AC: x. **Probe**: `true` - tier: none"',
          "bold **Probe**: -> admitted"),
  (BLOCK, _labelled + '-d "- AC: x. **Probe:** `pnpm test` - tier: none"',
          "bold **Probe:** still goes through shape check"),
]
fails = 0
for case in cases:
    want, cmd, name = case[0], case[1], case[2]
    extra = case[3] if len(case) > 3 else {}
    env_extra = case[4] if len(case) > 4 else None
    payload = {"tool_name": "Bash", "tool_input": {"command": cmd}}
    payload.update(extra)
    env = dict(os.environ)
    if env_extra:
        env.update(env_extra)
    p = subprocess.run([sys.executable, G], input=json.dumps(payload),
                       capture_output=True, text=True, env=env, timeout=30, check=False)
    got = p.returncode
    ok = got == want
    if not ok:
        fails += 1
        print(f"FAIL  want={want} got={got}  {name}\n      cmd: {cmd!r}\n      err: {p.stderr[:150]}")
    else:
        print(f"ok    {('BLOCK' if want==2 else 'ALLOW'):5}  {name}")
# --- fail-posture cases (ac-m9y4.6): the guard's own contract has three distinct
# postures, and each needs its own dedicated case — the "unparseable -> fail open" table
# row above already pins the first.
#
# malformed stdin JSON fails OPEN (exit 0), same doctrine as an unparseable shell command
# — a guard must not wedge an unattended loop on either input shape.
extra_total = 2
extra_fails = 0
p = subprocess.run([sys.executable, G], input="not valid json {{{",
                    capture_output=True, text=True, env=dict(os.environ), timeout=30, check=False)
if p.returncode == 0:
    print("ok    ALLOW  malformed stdin JSON -> fails open")
else:
    extra_fails += 1
    print(f"FAIL  want=0 got={p.returncode}  malformed stdin JSON -> fails open\n      err: {p.stderr[:150]}")

# A CRASH — bead.py missing or unloadable — fails CLOSED (exit 2), the opposite posture:
# a crash is not a parse failure. BEAD_MODULE_PATH overrides the real path so this never
# touches the actual file in a shared checkout.
crash_env = dict(os.environ)
crash_env["BEAD_MODULE_PATH"] = "/nonexistent/bead.py"
crash_payload = {"tool_name": "Bash", "tool_input": {"command": 'br create "x" -t task'}}
p = subprocess.run([sys.executable, G], input=json.dumps(crash_payload),
                    capture_output=True, text=True, env=crash_env, timeout=30, check=False)
if p.returncode == 2 and "internal error" in p.stderr:
    print("ok    BLOCK  bead.py missing (crash) -> fails closed")
else:
    extra_fails += 1
    print(f"FAIL  want=2 got={p.returncode}  bead.py missing (crash) -> fails closed\n      err: {p.stderr[:150]}")

# A --description-file the same command is about to write does not exist at PreToolUse
# time: the refusal must say to write it in a prior command, not "no Probe: line".
extra_total += 1
p = subprocess.run([sys.executable, G], input=json.dumps(
                    {"tool_name": "Bash", "tool_input": {"command": _labelled + "--description-file " + _with_probe + ".missing"}}),
                    capture_output=True, text=True, env=dict(os.environ), timeout=30, check=False)
if p.returncode == 2 and "prior command" in p.stderr:
    print("ok    BLOCK  missing description-file -> refusal says to write it in a prior command")
else:
    extra_fails += 1
    print(f"FAIL  want=2+'prior command' got={p.returncode}  missing description-file message\n      err: {p.stderr[:200]}")

# What the refusal SAYS, not just that it refuses: a two-violation create is refused once,
# naming both probes; a `$`-expanded path says "path must be literal" in both forms.
def _refusal(command):
    return subprocess.run([sys.executable, G], input=json.dumps(
                          {"tool_name": "Bash", "tool_input": {"command": command}}),
                          capture_output=True, text=True, env=dict(os.environ), timeout=30, check=False)

_schema = (pathlib.Path(__file__).resolve().parent.parent / "skills/beads-standards/reference/bead-schema.md").read_text(encoding="utf-8")
_template_probe = next(l.strip() for l in _schema.split("<!-- ac-example-bead:start -->")[1].splitlines()
                       if l.strip().startswith("Probe:"))
_two = _refusal(_labelled + '-d "- AC: a. Probe: `grep -c x f` - tier: none\n- AC: b. Probe: `pnpm test` - tier: none"')
_say = [
    (_two.returncode == 2 and "grep -c x f" in _two.stderr and "pnpm test" in _two.stderr,
     "two-violation create -> one refusal naming both probes", _two),
    # the refusal prints the schema's Example bead, so its Probe line is in the message.
    (_template_probe in _refusal('br create "x" -t task -l "origin:x,unrefined,impact:data" -d "no probe"').stderr,
     "probe-less create -> the refusal prints the schema's example Probe line", _two),
    (_refusal(_labelled + "--description-file $D/x.md").stderr.count("path must be literal") == 1,
     "description-file $D/x.md -> 'path must be literal'", _two),
    (_refusal(_labelled + '-d "$(cat $F)"').stderr.count("path must be literal") == 1,
     "-d $(cat $F) -> 'path must be literal'", _two),
    ("without inline `tier:` / backticks" in _refusal(_labelled + '-d "- AC: x. Probe: true - tier: none"').stderr,
     "Probe: without backticks -> distinguishes malformed Probe: from absent Probe:", _two),
    ("without inline `tier:` / backticks" in _refusal(_labelled + '-d "- AC: x. **Probe:** `true`"').stderr,
     "bold **Probe:** without inline tier: -> distinguishes malformed Probe: from absent Probe:", _two),
    ("no `Probe:` line in the body" in _refusal(_labelled + '-d "plain description"').stderr,
     "no Probe: line -> reports 'no `Probe:` line in the body'", _two),
]
for ok, name, _p in _say:
    extra_total += 1
    if ok:
        print(f"ok    BLOCK  {name}")
    else:
        extra_fails += 1
        print(f"FAIL  {name}")

# The guard's `probe_shape_violation` is an alias of bead.py's: one verdict per shape.
import importlib.util
_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(_root, "skills", "_tools"))
import bead
_spec = importlib.util.spec_from_file_location("g", G)
_g = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_g)
_shapes = ["npx vitest run x.test.ts", "pnpm exec vitest run", "pnpm test", "grep -c x f", "echo hi",
           "pnpm test:i -- f", "supabase db push", "pnpm db:reset", "pnpm db:verify",
           "bash scripts/run-all-proofs.sh", "pnpm test:one f", "grep -q x f"]
extra_total += 1
if all(_g.probe_shape_violation(x) == bead.probe_shape_violation(x) for x in _shapes) \
        and all(bead.probe_shape_violation(x) for x in _shapes[:10]) \
        and not any(bead.probe_shape_violation(x) for x in _shapes[10:]):
    print("ok    ALLOW  guard.probe_shape_violation is bead.probe_shape_violation (every shape, both sets)")
else:
    extra_fails += 1
    print("FAIL  guard.probe_shape_violation drifted from bead.probe_shape_violation")

fails += extra_fails
print(f"\n{len(cases) + extra_total - fails}/{len(cases) + extra_total} passed")
sys.exit(1 if fails else 0)
