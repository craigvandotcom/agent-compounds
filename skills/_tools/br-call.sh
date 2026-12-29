#!/usr/bin/env bash
# br-call.sh — the ONE `br … --json` invocation shape (ac-heyt.3). SOURCED, never executed.
#
# With `--json`, a br failure is a VALID JSON error envelope on STDOUT and stderr is EMPTY
# (error_envelope_on_stderr: false) — so a raw `br … --json` read with stderr discarded turns
# a dead read into EMPTY DATA. Measured: `_show_json` on a missing id yields labels null at rc 0.
# `br_call` runs the read and REFUSES on either failure shape — a non-zero exit, or a zero
# exit whose stdout is an object carrying `.error` — returning 2 with the envelope's
# `.error.message` on stderr, so a caller can branch instead of jq-ing nothing. On success it
# prints the payload unchanged and a caller's existing jq pipeline is unaffected.
#
# SOURCING GOTCHA: sets NO shell options at top level (`set -e` / `set -u` / `set -o
# pipefail`) — they would leak into every caller and change their control flow invisibly.
# And it never redirects a br read's stderr to /dev/null — that redirect is the exact habit
# this helper exists to replace; br stderr passes through to the caller untouched.
#
# br's stdout goes to a regular file, never a pipe: a reader that exits early (a dead parent,
# `head`) cannot hand br an EPIPE to panic on. The file lives under the cache dir, falling back to TMPDIR.
#
# Usage:   br_call <br-args…>
# Example: data=$(br_call show ac-xyz --json) || return $?
# Env:     AC2_BR_CMD — the br binary to use (default: br). The seam close-gate.sh and
#          coordinator.sh declare; honoring it here keeps a converted caller's read and
#          write on the SAME binary when the seam is set (ac-heyt.4).
# Canon:   skills/ac-pipeline/SKILL.md (one engine per pattern); proof: br-call.test.sh

br_call() {
  local out rc br_cmd tmp dir
  br_cmd="${AC2_BR_CMD:-br}"
  dir="${XDG_CACHE_HOME:-${TMPDIR:-/tmp}}/br-call"
  mkdir -p "$dir" && tmp=$(mktemp "$dir/out.XXXXXX") || { echo "br_call: cannot create a capture file under $dir" >&2; return 2; }
  "$br_cmd" "$@" >"$tmp"
  rc=$?
  out="$(cat "$tmp")"
  rm -f "$tmp"
  if [ "$rc" -ne 0 ]; then
    # Non-zero exit: surface the envelope's message when stdout carried one, then the raw
    # payload, both on stderr — never a silent empty data.
    printf '%s' "$out" | jq -r '.error.message // empty' 2>&- | grep -v '^$' | head -1 >&2
    printf '%s' "$out" >&2
    return 2
  fi
  if ! { [ -n "$out" ] && printf '%s' "$out" | jq -e . >/dev/null 2>&1; }; then
    echo "br_call: empty or non-JSON stdout from $br_cmd" >&2
    [ -n "$out" ] && printf '%s\n' "$out" >&2
    return 2
  fi
  if printf '%s' "$out" | jq -e '.error' >/dev/null 2>&-; then
    # rc 0 but an error envelope on stdout — the shape that made stamp-refined read
    # "no labels held" and proceed. This is the refusal that envelope always meant.
    printf '%s' "$out" | jq -r '.error.message // "br refused"' >&2 2>&-
    return 2
  fi
  printf '%s\n' "$out"
}

# br_issues <br-args…> — normalize any `br … --json` response (`[…]`, `{"issues":[…]}`,
# `{"issue":{…}}`, or a bare `{…}` object) into a single JSON array `[…]`. Callers never
# branch on which envelope a br subcommand chose.
br_issues() {
  local raw
  raw=$(br_call "$@") || return $?
  printf '%s' "$raw" | jq -c '
    if type == "array" then .
    elif type == "object" and has("issues") and (.issues | type == "array") then .issues
    elif type == "object" and has("issue") and (.issue | type == "object") then [.issue]
    elif type == "object" then [.]
    else []
    end
  ' 2>/dev/null || { echo "br_issues: unparseable JSON from br" >&2; return 2; }
}

# br_one <br-args…> — normalize a single-bead `br show … --json` response (`[{…}]`, `{…}`,
# or `{"issue":{…}}`) into a single JSON object `{…}`. Returns 2 if empty/unparseable.
br_one() {
  local raw obj
  raw=$(br_issues "$@") || return $?
  obj=$(printf '%s' "$raw" | jq -ce 'if length > 0 then .[0] else empty end' 2>/dev/null) \
    || { echo "br_one: br returned no bead" >&2; return 2; }
  printf '%s\n' "$obj"
}