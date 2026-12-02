#!/usr/bin/env bash
# touchers.sh — derive the referrers of a path: the rg command that lists every file that names it.
#
# Used by the plan-level seams reader (ac-plan, ac-polish seams) as its SOURCE row. It is NOT a
# bead gate: beads carry no `touchers:` line any more — a worker reviews diff-closure.sh's
# caller list at self-review, and type-check + tests are the gate for a broken caller.
#
# ASSURANCE (ac-pipeline/references/assurance-declarations.md § The four fields):
#   PROBE:      skills/_tools/touchers.test.sh — every derive verdict, both polarities
#   SCHEDULE:   every plan-seams SOURCE derivation (`derive`); and on every CI run via
#               scripts/run-all-proofs.sh
#   MODE:       advisory
#   ON-FAILURE: closed — a command that could not be verified runnable is NOT-GATED, never
#               read as "no referrers"
#
# Usage — sourced, or run:
#   . <path>/touchers.sh ; touchers_derive <rel-path>
#   bash <path>/touchers.sh derive <rel-path>
#
# `derive <rel-path>` prints one TAB-separated line `<stem>\t<command>`, where the command is
# an rg shape written to run from the repo root. A path git does not track prints `new`.
#
# Exit codes (assurance-declarations § NOT-GATED):
#   0  derived (or `new`)
#   2  touchers: NOT-GATED — rg absent or broken, or no repo; nothing is claimed
#
# Deliberately NO `set -u` / `set -e` / `pipefail` at top level: this file may be SOURCED,
# and shell options set here would leak into every caller.

# Self-location, bash and zsh, sourced or executed (same construction as stamp-refined.sh).
# zsh does not populate BASH_SOURCE; bash does not set $0 to the file when sourced.
if [ -n "${ZSH_VERSION:-}" ]; then
  _TOUCHERS_SELF="$0"
else
  _TOUCHERS_SELF="${BASH_SOURCE[0]}"
fi

# The exclusion set is part of the DERIVATION, not a caller's taste. `.beads/**`, `_plans/**` and the doc dirs are excluded
# because a bead body or a retired plan naming a path is not a caller of it. `_scratch/**` is
# excluded the same way, not left to each consuming repo's own `.gitignore`: an agent's
# session scratch (CLAUDE.md's `_scratch/<run-id>/` convention) routinely holds a COPY of a
# tracked file's own text, and a fresh checkout — or one whose `.gitignore` has not yet
# picked up the convention — leaves rg's default ignore with nothing to exclude on, so a
# scratch artifact counts as a live referrer (measured: a temp repo with no `_scratch/`
# `.gitignore` rule at all still matched `_scratch/leak.md` against a tracked file's stem).
_touchers_globs() {
  local _tg_q="'"
  printf -- '-g %s!.git/**%s -g %s!node_modules/**%s -g %s!.beads/**%s -g %s!_plans/**%s -g %s!_backlog/**%s -g %s!_docs/**%s -g %s!docs/**%s -g %s!memory/**%s -g %s!CHANGELOG*%s -g %s!_scratch/**%s' \
    "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q" \
    "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q" \
    "$_tg_q" "$_tg_q" "$_tg_q" "$_tg_q"
}

# The stem is the last TWO path segments with the extension dropped — narrow enough that
# `foods` does not match every food in the tree, wide enough to catch an import written as
# `../db/foods`. A monorepo container directory (`src`, `lib`, `test`, `tests`, `dist`) is
# generic by design — `packages/a/src/index.ts` and `packages/b/src/index.ts` both reduce to
# `src/index`, collapsing two distinct artifacts into one touchers count. When the path opens
# `packages/` or `apps/` and a container segment sits directly above the file, the stem is
# widened by one more segment: the one directly above the container (`$(NF-2)`, computed from
# the END of the path, never a fixed `$2` — deeper nesting must still read a CONTIGUOUS suffix
# of the path, not an arbitrary early segment). Invariant: the stem is always a contiguous
# suffix of the path with the extension dropped. Trade-off accepted: a relative import written
# from INSIDE the package itself, like `../src/event`, no longer matches the widened stem at
# derive time — diff-closure's caller report still lists it at self-review.
_touchers_stem() {
  printf '%s' "$1" | awk -F/ '
    {
      s = $NF
      sub(/\.[^.]*$/, "", s)
      if (NF > 2 && ($1 == "packages" || $1 == "apps")) {
        container = $(NF - 1)
        if (container == "src" || container == "lib" || container == "test" || \
            container == "tests" || container == "dist") {
          print $(NF - 2) "/" container "/" s
          next
        }
      }
      if (NF > 1) s = $(NF - 1) "/" s
      print s
    }
  '
}

# The stem alone misses a caller that names the script by BARE FILENAME rather than its
# stem path — `close-gate.sh` in prose, or `$HERE/close-gate.sh` / a runtime-built path whose
# static text still carries the plain filename (measured 2026-09-26: worker.md, refly.sh and
# flight-check.sh all cite touchers.sh's own subjects this way and derive missed every one).
# The extension survives here — the stem drops it, so the two patterns are never redundant.
_touchers_basename() {
  printf '%s' "$1" | awk -F/ '{print $NF}'
}

# A basename many tracked files share (SKILL.md, MAINTENANCE.md, README.md, …) identifies
# no single artifact — counting ITS referrers means counting every unrelated file's referrers
# too (measured 2026-09-27, ac-dovy: ~174 "referrers" for any SKILL.md). The bare-filename
# alternative is only added when exactly one tracked file carries that basename.
_touchers_basename_unique() {
  local root="$1" base="$2" n
  n=$(git -C "$root" ls-files -- '*' 2>/dev/null | awk -F/ -v b="$base" '$NF == b' | grep -c .)
  [ "$n" = 1 ]
}

# A TS/JS target is imported by a RELATIVE path — `./Widget`, `../ui/Widget`,
# `./Widget/index` — that neither the two-segment stem nor the basename can match.
# The relative-import leg keys on the LEAF: the file name without its extension (NOT
# `_touchers_stem`, which planned-layer.sh copies and which stays untouched).
_touchers_is_tsjs() {
  case "$1" in
    *.ts|*.tsx|*.js|*.jsx|*.mjs|*.cjs|*.mts|*.cts) return 0 ;;
  esac
  return 1
}

# The leaf, extension dropped: `app/(auth)/[id]/Widget.tsx` -> `Widget`.
_touchers_leaf() {
  printf '%s' "$1" | awk -F/ '{ s = $NF; sub(/\.[^.]*$/, "", s); print s }'
}

# A leaf many tracked files share (`types`, `index`, `page`) identifies no single artifact — the
# leg would count every importer of every same-named file (same reasoning as
# _touchers_basename_unique). Only files an extensionless import can resolve to are counted: a
# `Widget.css` does not make `./Widget` ambiguous.
_touchers_leaf_unique() {
  local root="$1" leaf="$2" n
  n=$(git -C "$root" ls-files -- '*' 2>/dev/null | awk -F/ -v l="$leaf" '
    { f = $NF; if (f !~ /\.(ts|tsx|js|jsx|mjs|cjs|mts|cts)$/) next
      sub(/\.[^.]*$/, "", f); if (f == l) c++ }
    END { print c + 0 }')
  [ "$n" = 1 ]
}

# ONE rg run has ONE mode: `-F` covers every `-e`, so a command that carries a regex leg must
# put the stem and basename in regex mode too. Escape them so `.` stays a dot and a Next.js
# `[id]` / `(auth)` segment stays literal (unescaped, `[id]` matches one letter and an
# unbalanced `(` makes rg exit 2, which derive reads as NOT-GATED). A literal `|` becomes `[|]`,
# never `\|` (a markdown-table escape some callers rewrite to `|` before running).
_touchers_rx_escape() {
  printf '%s' "$1" | sed -E 's/[][\\.^$*+?(){}]/\\&/g; s/[|]/[|]/g'
}

# The same path as an rg --glob pattern: `[id]` is a character class there, not a literal.
_touchers_glob_escape() {
  printf '%s' "$1" | sed -E 's/[][\\*?{}]/\\&/g'
}

# The command a reader pastes: rooted at `.` so it runs from the repo root.
# Two -F alternatives when the basename is unique — the stem catches a path-shaped reference,
# the basename catches a bare-filename or built-path one; a shared basename keeps the stem-only
# command, since a bare-filename alternative there would match every file of that name.
#
# A TS/JS target whose leaf is unique also gains two REGEX legs (a static `from '<rel>'` and a
# dynamic `import('<rel>')`); the command then drops `-F` and escapes the other legs (see
# _touchers_rx_escape). Quotes are written `\x27` / `\x22` and every argument is single-quoted, so
# the command carries no quote of its own to break when it is stored in backticks and re-run
# with `bash -c`. A target that gains no leg keeps the
# original -F shape byte for byte, so already-stamped commands stay valid.
_touchers_command() {
  local _tc_q="'" root="$1" rel="$2" stem="$3" base leaf grel
  local _tc_qc='[\x27\x22]' _tc_relp='\.{1,2}/([^\x27\x22]*/)?' _tc_idx='(/index)?'
  base=$(_touchers_basename "$rel")
  grel=$(_touchers_glob_escape "$rel")
  leaf=""
  if _touchers_is_tsjs "$rel"; then
    leaf=$(_touchers_leaf "$rel")
    # A quote in a name would break the single-quoted argument: no leg, never a broken command.
    case "$leaf$stem$base" in *"'"*) leaf="" ;; esac
    if [ -n "$leaf" ] && ! _touchers_leaf_unique "$root" "$leaf"; then leaf=""; fi
  fi
  if [ -n "$leaf" ]; then
    local lrx
    lrx=$(_touchers_rx_escape "$leaf")
    printf 'rg -l --hidden -e %s%s%s' "$_tc_q" "$(_touchers_rx_escape "$stem")" "$_tc_q"
    if _touchers_basename_unique "$root" "$base"; then
      printf ' -e %s%s%s' "$_tc_q" "$(_touchers_rx_escape "$base")" "$_tc_q"
    fi
    # Pattern text travels as %s arguments only: a backslash in a printf FORMAT is an escape.
    printf ' -e %s%s%s%s%s%s%s%s' "$_tc_q" 'from\s+' "$_tc_qc" "$_tc_relp" "$lrx" "$_tc_idx" "$_tc_qc" "$_tc_q"
    printf ' -e %s%s%s%s%s%s%s%s' "$_tc_q" 'import\(\s*' "$_tc_qc" "$_tc_relp" "$lrx" "$_tc_idx" "$_tc_qc" "$_tc_q"
    printf ' . -g %s!%s%s %s' "$_tc_q" "$grel" "$_tc_q" "$(_touchers_globs)"
  elif _touchers_basename_unique "$root" "$base"; then
    printf 'rg -l -F --hidden -e "%s" -e "%s" . -g %s!%s%s %s' "$stem" "$base" "$_tc_q" "$grel" "$_tc_q" "$(_touchers_globs)"
  else
    printf 'rg -l -F --hidden -e "%s" . -g %s!%s%s %s' "$stem" "$_tc_q" "$grel" "$_tc_q" "$(_touchers_globs)"
  fi
}

# Existence is a GIT fact, not a disk fact: a path on disk but untracked is a NEW artifact.
_touchers_tracked() {
  git -C "$1" ls-files --error-unmatch -- "$2" >/dev/null 2>&1
}

# touchers_derive <rel-path>
#   -> `<stem>\t<command>`  (path is git-tracked; the command is verified runnable)
#   -> `new`                (path is not tracked yet)
#   -> exit 2               (rg absent or broken; runnability is UNKNOWN, never assumed clean)
touchers_derive() {
  local rel="${1:-}" root stem cmd rc
  rel="${rel#./}"
  if [ -z "$rel" ]; then
    printf 'touchers: NOT-GATED derive needs a repo-relative path\n' >&2
    return 2
  fi
  root=$(git rev-parse --show-toplevel 2>/dev/null)
  if [ -z "$root" ]; then
    printf 'touchers: NOT-GATED not inside a git repo, so touchers cannot be derived; refusing rather than guessing.\n' >&2
    return 2
  fi
  if ! _touchers_tracked "$root" "$rel"; then
    printf 'new\n'
    return 0
  fi
  stem=$(_touchers_stem "$rel")
  cmd=$(_touchers_command "$root" "$rel" "$stem")
  # rg exits 0 (matches) or 1 (none) — both are a verified-runnable command. Anything else —
  # 127 absent, 2 bad invocation — means the command was never verified; reading that as fine
  # would hide a missing tool, so it is a refusal, never a silent pass.
  (cd "$root" && bash -c "$cmd") >/dev/null 2>&1; rc=$?
  if [ "$rc" -gt 1 ]; then
    printf 'touchers: NOT-GATED rg exited %s deriving touchers for `%s` (absent or broken); refusing rather than reading it as clean.\n' "$rc" "$rel" >&2
    return 2
  fi
  printf '%s\t%s\n' "$stem" "$cmd"
}

_touchers_main() {
  local sub="${1:-}"
  case "$sub" in
    derive) shift; touchers_derive "$@" ;;
    *)
      printf 'usage: touchers.sh derive <rel-path>\n' >&2
      return 2 ;;
  esac
}

# Executed, or sourced? bash compares BASH_SOURCE[0] to $0. zsh sets $0 to the file in BOTH
# modes, so it cannot discriminate — read zsh_eval_context, whose last frame is `toplevel`
# when executed and `file` when sourced. Top level only: inside a function zsh appends
# `shfunc` and it never matches (which is what makes `. touchers.sh` legal from inside
# stamp_refined without running the CLI).
_TOUCHERS_DIRECT=0
if [ -n "${ZSH_VERSION:-}" ]; then
  [ "${zsh_eval_context[-1]-}" = toplevel ] && _TOUCHERS_DIRECT=1
else
  [ "${BASH_SOURCE[0]-}" = "${0}" ] && _TOUCHERS_DIRECT=1
fi

if [ "$_TOUCHERS_DIRECT" = 1 ]; then
  _touchers_main "$@"
  exit $?
fi
