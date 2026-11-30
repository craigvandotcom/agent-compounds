#!/usr/bin/env python3
"""bead.py — the one bead reader every tool parses cards through (ac-m9y4.1).

Canon: skills/beads-standards/reference/bead-schema.md (the plan that beadified this file:
_plans/_done/2026-09-27-1331-one-bead-model.md, deliverable D2).

Three Delivers extractors (`delivers-paths.sh`, `needs-device-gate.sh`'s own `extract_paths()`,
an inline pipeline in `close-evidence-check.sh`), a `dependency_type` reader in five scripts,
and eight `is_open` predicates each re-derive one fact their own way — a card can pass one
check and fail the next. This module is the one parser: thin adapters normalise a bead that
EXISTS (`br show --json`, a `.beads/issues.jsonl` row) and a bead being FILED (`br create`
argv, a markdown draft) into one canonical shape, and a handful of plain-text extractors read
that shape's `description` body — the same extractors a PLAN's own `## Deliverables` section
can call, since they take plain text, never a bead object.

`bead.py check <id|file>` (ac-m9y4.2) holds every rule a script can MEASURE — probe RED at
HEAD, banned probe shapes, touchers freshness (delegates to touchers.sh), a Consumes artifact
existing or promised by its blocker's own Delivers, a Delivers path never a symlink into
another repo, exactly one `origin:` label, `refined` never beside `human-gate`, and
`sensitive-prod` derived by calling prod-write-tripwire.sh (never a second copy of its rule).
Exit 0 clean, 1 refused (each refusal named on stderr), 2 NOT-GATED (the input, a blocker, or
a called tool could not be read/run — never silently treated as clean). A human-gate bead is
exempt from the probe-rule legs only (a ruled exemption — the plan's Decisions section);
every other leg still runs.

OUT OF SCOPE (this bead, ac-m9y4.2): moving any EXISTING gate onto this reader (the D3
beads — flight-check.sh, stamp-refined.sh, etc. keep their own copies until their own bead
lands). This file parses and checks; it does not yet replace anything.

Canonical bead dict (every adapter below returns this shape):
    {
      "id": str | None,
      "title": str,
      "description": str,
      "status": str,
      "issue_type": str,
      "priority": int | None,
      "labels": [str, ...],
      "dependencies": [{"id": str, "dependency_type": str | None}, ...],
      "parent": str | None,
      "comments": [dict, ...],
    }
"""
from __future__ import annotations

import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile

# ---------------------------------------------------------------------------
# `br --json` adapter — envelope-safe. Reads `br` itself, so this file joins
# lint 36's SANCTIONED list beside bead-artifact.py (its python twin).
# ---------------------------------------------------------------------------


def _run_br(args, timeout=30):
    """A wedged `br` must not hang every caller forever — bounded, same shape as a
    refused read (empty stdout, non-zero rc) so callers need no third branch."""
    try:
        r = subprocess.run(["br", *args], capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return 124, "", f"br {' '.join(args)} timed out after {timeout}s"
    return r.returncode, r.stdout or "", r.stderr or ""


def read_bead(bead_id):
    """`br show --json <id>` -> (bead-dict, None) or (None, error-string).

    With --json, a `br` failure is a VALID error envelope on stdout at rc 0 with an
    EMPTY stderr — a raw decode reads that as "a bead with nothing on it" instead of
    a failed read. Mirrors bead-artifact.py's `show()`.
    """
    rc, out, err = _run_br(["show", "--json", bead_id])
    if rc != 0 or not out.strip():
        return None, f"br show exited {rc}: {err.strip()[:200]}"
    try:
        data = json.loads(out)
    except json.JSONDecodeError as exc:
        return None, f"br show returned unparseable JSON: {exc}"
    return from_br_json(data)


def from_br_json(data):
    """Normalise a `br show --json` payload — a dict, a one-element array, or an
    error envelope — into the canonical bead dict. Returns (dict, None) or
    (None, error-string)."""
    if isinstance(data, dict) and "error" in data:
        err_body = data.get("error")
        msg = err_body.get("message") if isinstance(err_body, dict) else err_body
        return None, f"br-read-failed: {msg}"
    if isinstance(data, list):
        if not data:
            return None, "br show returned an empty array — the id did not resolve"
        data = data[0]
    if not isinstance(data, dict):
        return None, f"br show returned an unexpected shape: {type(data).__name__}"
    data = data.get("issue", data)
    return _canonical(data, dep_key="dependency_type", target_key="id"), None


def parent_child_children(show_data):
    """The ids from a `br show <epic> --json` payload's OWN `dependents` list that carry
    a parent-child edge — the epic's children, read from the PARENT side (the mirror of
    `dependencies`, which `from_br_json`/`_canonical` already normalise from the CHILD
    side; `br show` never puts the reverse edge in `dependencies`, so a second reader is
    needed here rather than a second call into that one). Accepts the same envelope
    shapes as `from_br_json` (dict, array-of-one, error envelope). Returns (ids, None) —
    `ids` may be empty — or (None, error-string)."""
    if isinstance(show_data, dict) and "error" in show_data:
        err_body = show_data.get("error")
        msg = err_body.get("message") if isinstance(err_body, dict) else err_body
        return None, f"br-read-failed: {msg}"
    if isinstance(show_data, list):
        if not show_data:
            return None, "br show returned an empty array — the id did not resolve"
        show_data = show_data[0]
    if not isinstance(show_data, dict):
        return None, f"br show returned an unexpected shape: {type(show_data).__name__}"
    ids = []
    for edge in show_data.get("dependents") or []:
        if not isinstance(edge, dict):
            continue
        eid = edge.get("id")
        if eid and edge.get("dependency_type") == "parent-child":
            ids.append(eid)
    return ids, None


def is_child_of(show_data, epic_id):
    """True when a `br show <bead> --json` payload's own (forward) `dependencies` carry
    a parent-child edge naming `epic_id` — the child's own view of the same edge
    `parent_child_children` reads from the parent's `dependents` list, routed through
    `from_br_json`'s existing normalisation rather than a second copy of it. Returns
    (bool, None) or (None, error-string)."""
    canon, err = from_br_json(show_data)
    if err:
        return None, err
    is_child = any(
        d["id"] == epic_id and d["dependency_type"] == "parent-child"
        for d in canon["dependencies"]
    )
    return is_child, None


def from_jsonl_row(row):
    """Normalise one `.beads/issues.jsonl` row (an already-parsed dict) into the
    canonical bead dict. Same field names as `br show --json` EXCEPT each
    `dependencies` edge carries `type`/`depends_on_id` where `br show` carries
    `dependency_type`/`id` — the exact normalisation the plan names."""
    if not isinstance(row, dict):
        return None, f"jsonl row is not an object: {type(row).__name__}"
    return _canonical(row, dep_key="type", target_key="depends_on_id"), None


def _canonical(data, dep_key, target_key):
    deps = []
    for edge in data.get("dependencies") or []:
        if not isinstance(edge, dict):
            continue
        tid = edge.get(target_key)
        if not tid:
            continue
        deps.append({"id": tid, "dependency_type": edge.get(dep_key)})
    return {
        "id": data.get("id"),
        "title": data.get("title") or "",
        "description": data.get("description") or "",
        "status": data.get("status") or "",
        "issue_type": data.get("issue_type") or "task",
        "priority": data.get("priority"),
        "labels": labels_of(data.get("labels")),
        "dependencies": deps,
        "parent": data.get("parent") or data.get("parent_id"),
        "comments": data.get("comments") or [],
    }


# ---------------------------------------------------------------------------
# A bead being FILED, not yet on the board: `br create` argv, or a markdown draft.
# ---------------------------------------------------------------------------


def _flag_value(tokens, names, prefixes):
    """Value of the first matching flag, in two-token, `=`-joined, or attached form
    (same shape as hooks/bead-capture-guard.py's `flag_value`)."""
    for i, tok in enumerate(tokens):
        if tok in names:
            if i + 1 < len(tokens):
                return tokens[i + 1]
        for p in prefixes:
            if tok.startswith(p) and len(tok) > len(p):
                return tok[len(p):]
    return None


def from_create_argv(argv):
    """Normalise a `br create` (or `br q`) argv list into the canonical bead dict.
    Thin: title, description, issue_type, labels and parent only — a bead being
    filed has no id, status (`open` by convention), dependencies or comments yet.
    `argv` may or may not carry the leading `br create` tokens."""
    tokens = list(argv)
    if tokens and tokens[0].rsplit("/", 1)[-1] == "br":
        tokens = tokens[1:]
    if tokens and tokens[0] in ("create", "q"):
        tokens = tokens[1:]

    title = _flag_value(tokens, {"--title"}, ("--title=",))
    if title is None:
        for tok in tokens:
            if not tok.startswith("-"):
                title = tok
                break

    desc = _flag_value(tokens, {"-d", "--description", "--body"}, ("--description=", "--body="))
    desc_file = _flag_value(tokens, {"--description-file"}, ("--description-file=",))
    if desc is None and desc_file and desc_file not in ("-",) and os.path.isfile(desc_file):
        try:
            with open(desc_file, "r", encoding="utf-8", errors="replace") as fh:
                desc = fh.read()
        except OSError:
            desc = None

    issue_type = _flag_value(tokens, {"-t", "--type"}, ("--type=",)) or "task"

    labels = []
    for i, tok in enumerate(tokens):
        val = None
        if tok in ("-l", "--labels"):
            if i + 1 < len(tokens):
                val = tokens[i + 1]
        elif tok.startswith("--labels="):
            val = tok.split("=", 1)[1]
        elif tok.startswith("-l") and len(tok) > 2:
            val = tok[2:]
        if val:
            labels.extend(p.strip() for p in val.split(",") if p.strip())

    return {
        "id": None,
        "title": title or "",
        "description": desc or "",
        "status": "open",
        "issue_type": issue_type,
        "priority": None,
        "labels": labels,
        "dependencies": [],
        "parent": _flag_value(tokens, {"--parent"}, ("--parent=",)),
        "comments": [],
    }


_TITLE_HEADING_RE = re.compile(r"^#\s+(.*\S)\s*$")
_TITLE_FIELD_RE = re.compile(r"^Title:\s*(.*\S)\s*$", re.IGNORECASE)


def from_markdown(text):
    """Normalise a bead drafted as a markdown document — a leading `# Title`
    heading or a `Title:` field line, with the remainder as the description body —
    into the canonical bead dict. A bead staged as a file before `br create` ever
    runs (an ac-beadify draft, a PLAN's own body) shares this shape."""
    lines = (text or "").splitlines()
    title = ""
    body_start = 0
    for i, line in enumerate(lines):
        if not line.strip():
            continue
        m = _TITLE_HEADING_RE.match(line) or _TITLE_FIELD_RE.match(line)
        if m:
            title = m.group(1).strip()
            body_start = i + 1
        break  # only the FIRST non-blank line is ever a title line
    description = "\n".join(lines[body_start:]).lstrip("\n")
    return {
        "id": None,
        "title": title,
        "description": description,
        "status": "open",
        "issue_type": "task",
        "priority": None,
        "labels": [],
        "dependencies": [],
        "parent": None,
        "comments": [],
    }


def labels_of(value):
    """Labels as a list, whichever shape the source carries them in — a list
    (`br show --json`, a jsonl row) or a comma-joined string (an argv `-l` value)."""
    if value is None:
        return []
    if isinstance(value, list):
        return [str(v).strip() for v in value if str(v).strip()]
    if isinstance(value, str):
        return [p.strip() for p in value.split(",") if p.strip()]
    return []


# --- the meta-header line a bead's canonical FILE FORM carries ---------------------------

_META_HEADER_RE = re.compile(
    r"^type:\s*(?P<type>[A-Za-z_-]+)\b.*?\blabels:\s*(?P<labels>[^\n]*?)\s*(?:·\s*base:.*)?$",
    re.MULTILINE,
)


def parse_meta_header(text):
    """The `type: <t> · priority: <p> · (parent: ...·)? labels: <csv|none>( · base: ...)?`
    line a bead's canonical FILE FORM carries — `bead-artifact.py export`'s own block header
    and `bead-schema.md`'s own "Example bead" (explicitly `sed`-extractable as a standalone
    description body) both spell it identically, one order of fields, `labels:` last before
    an optional `base:`. Searched only in the file's own leading slice (a title/header line,
    never a coincidental match buried in prose further down). Returns `(issue_type,
    labels-list)`, or `(None, None)` when no such line is present — a bare description body
    with no header carries no recoverable type/labels and the caller must skip those legs,
    never guess one."""
    m = _META_HEADER_RE.search((text or "")[:600])
    if not m:
        return None, None
    labels_raw = m.group("labels").strip()
    labels = [] if labels_raw.lower() == "none" else labels_of(labels_raw)
    return m.group("type").strip(), labels


# ---------------------------------------------------------------------------
# Plain-text extractors over a `description` body. Take plain text, never a bead
# object, so a PLAN's own `## Deliverables` section can call the same extractor a
# bead's `## Delivers` uses (`heading=` on `delivers()`).
# ---------------------------------------------------------------------------

_SECTION_RE_CACHE = {}


def section(text, name):
    """The body of `## <name>` up to the next `## ` heading, or the end of text."""
    pattern = _SECTION_RE_CACHE.get(name)
    if pattern is None:
        pattern = re.compile(
            r"^##[ \t]*" + re.escape(name) + r"[ \t]*\n(.*?)(?=^##[ \t]|\Z)",
            re.MULTILINE | re.DOTALL,
        )
        _SECTION_RE_CACHE[name] = pattern
    m = pattern.search(text or "")
    return m.group(1) if m else ""


_PROBE_RE = re.compile(r"Probe:\s*`([^`]*)`")


def probes(text):
    """Every `Probe: \\`<command>\\`` line's command, in document order."""
    return _PROBE_RE.findall(text or "")


# --- Consumes: `<blocker-id> -> <artifact>` / `→`; `none`; a `<placeholder>` ------------

_PLACEHOLDER_RE = re.compile(r"<[^>]*>")
_BLOCKER_ID_RE = re.compile(r"^([A-Za-z][A-Za-z0-9._-]*)")
_GATE_ONLY_RE = re.compile(r"^none\s*\(gate\)\.?$", re.IGNORECASE)


def _is_label_token(tok):
    """A `word:` label prefixed onto an artifact (`- ac-x.1 -> api: lib/haptics/…`,
    `-> example-app: ~/mission/…`) — a token ending in `:` with no `/` or `.`, so a
    real path (`docs/plan.md`, `./x.md`) or a bare `Namespace::thing` token is never
    mistaken for one."""
    return tok.endswith(":") and "/" not in tok and "." not in tok


def consumes(text):
    """Every `## Consumes` line as `{"raw","blocker","artifact","placeholder","malformed"}`.
    Accepts `->` and the unicode `→` (normalised to `->`); the literal word `none`
    (any case, optional trailing period), alone, declares zero entries. An artifact
    naming an unfilled `<placeholder>` is flagged `placeholder: True` so a caller can
    refuse it — this reader never refuses on its own (OUT: the check subcommand,
    ac-m9y4.2)."""
    body = (text or "").strip()
    if not body or re.match(r"^none\.?$", body, re.IGNORECASE):
        return []
    out = []
    for raw_line in body.splitlines():
        line = re.sub(r"^[ \t]*[-*][ \t]*", "", raw_line.strip())
        line = line.replace("→", "->")
        if not line or re.match(r"^none\.?$", line, re.IGNORECASE):
            continue
        if "->" not in line:
            continue
        blocker_part, _, artifact_part = line.partition("->")
        blocker_stripped = blocker_part.strip()
        m = _BLOCKER_ID_RE.match(blocker_stripped)
        # A REAL Consumes line's left side is JUST the bead id — nothing else. A
        # multi-line bullet's own continuation prose (a sentence quoting a `-> …`
        # edge-verification aside in backticks, e.g. "…this session: `br dep list
        # bd-x` shows `-> bd-y (blocks)`) — the head-to-head …") also contains a
        # bare "->" and re-parses as a bogus new entry whose "blocker" is just the
        # sentence's leading word (`this`, `time-to-zone`, `Edge`) — a bead id never
        # carries trailing prose after it, so any leftover text past the matched
        # prefix means this is not a real blocker id (ac-m9y4 recheck 2026-09-27:
        # bd-18wpl.3/.4, bd-0qske — a garbage "blocker" reached `br show`, which
        # exited non-zero on the unresolvable id and read as NOT-GATED instead of
        # the malformed-line defect it actually is).
        blocker = None
        malformed = False
        if m:
            leftover = blocker_stripped[m.end():].strip()
            if leftover:
                malformed = True
            else:
                blocker = m.group(1).rstrip("-._")
        artifact_remainder = artifact_part.strip()
        # `none (gate)`: a GATE-ONLY blocker — a decision, human-gate, or milestone bead
        # that delivers no artifact of its own; the dependency is satisfied by the blocker
        # simply being CLOSED, never a path to cross-reference (checker recheck 2026-09-27,
        # evidence bd-pz8md/bd-1s800: a real Consumes edge to a gate-only closed blocker was
        # refused because "none" parsed as a literal (and absent) artifact token). Checked
        # BEFORE the placeholder/artifact reads below so it never falls into either.
        gate_only = bool(_GATE_ONLY_RE.match(artifact_remainder))
        # An unfilled placeholder is read over the WHOLE remainder — it may spell
        # itself as a multi-word sentence (`<the artifact ac-other promises>`), not
        # just one token. The artifact itself, once it is a real path rather than a
        # placeholder, is the first whitespace-delimited token after the arrow that
        # is not a `word:` label prefix (`api:`, `example-app:` naming which app's
        # Territory the path belongs to) — a trailing note (`(this bead stops the
        # lane pushing; …)`, `(landed)`) is commentary, never part of the path
        # (fbde324c: "a Consumes artifact is a whole word", settled earlier in
        # flight-check.sh; this is that same rule's one home now that flight-check
        # reads Consumes through this reader).
        placeholder = (not gate_only) and bool(
            artifact_remainder and _PLACEHOLDER_RE.search(artifact_remainder)
        )
        artifact = None
        if not gate_only:
            for tok in artifact_remainder.split():
                if _is_label_token(tok):
                    continue
                artifact = tok
                break
        out.append({
            "raw": raw_line,
            "blocker": blocker,
            "artifact": artifact,
            "placeholder": placeholder,
            "malformed": malformed,
            "gate": gate_only,
        })
    return out


# --- Delivers: whole-word paths, repo-root files, `.hidden/path`, `~/cross-repo`, ------
# --- the `deleted-<kind>:` grammar, and the touchers-line exclusion (defined ONCE) -----

# Conventional files with no extension and no `/`. A bare word is path-shaped ONLY when it is
# one of these exact (case-sensitive) names; any other extensionless word stays prose.
EXTENSIONLESS_FILES = (
    "Makefile", "Dockerfile", "Procfile", "Gemfile", "Rakefile", "Justfile", "Brewfile",
    "Podfile", "Vagrantfile", "Jenkinsfile", "Fastfile", "CODEOWNERS", "LICENSE", "VERSION",
)

# Bare dotfile names (no leading dot) that are path-shaped on their own. A one-segment dotted
# word (`.md`, `.ts`, `.status`) is far likelier an extension or a prose fragment, so it stays
# prose unless its name is listed here; a dotfile with a further dot (`.env.example`,
# `.env.local`) is never an extension mention and needs no entry. Widen this list for a real
# dotfile that misses, never loosen the rule.
DOTFILE_NAMES = frozenset({
    "env", "gitignore", "gitattributes", "gitmodules", "mailmap", "npmrc", "nvmrc",
    "prettierrc", "prettierignore", "eslintrc", "babelrc", "editorconfig", "vercelignore",
    "ubsignore", "cursorignore", "gitleaksignore", "dockerignore", "mdcignore", "bashrc",
    "zshrc", "nojekyll", "tool-versions",
})

ARTIFACT_RE = re.compile(
    r"(?<![\w./-])(?:\./)?(?:"
    r"~/[A-Za-z0-9_@.(){}\[\]-]+(?:/[A-Za-z0-9_@.(){}\[\]-]+)*"                      # ~/cross-repo path
    r"|\.[A-Za-z0-9_@(){}\[\]-]+(?:/[A-Za-z0-9_@.(){}\[\]-]+)+(?:\.[A-Za-z0-9]{1,10})?"  # .hidden/path (ext optional)
    r"|[A-Za-z0-9_@(){}\[\]-]+(?:/[A-Za-z0-9_@.(){}\[\]-]+)+\.[A-Za-z0-9]{1,10}"     # dir/dir/file.ext
    r"|[A-Za-z0-9_@(){}\[\]-]+(?:\.[A-Za-z0-9_@(){}\[\]-]+)*\.[A-Za-z0-9]{1,10}"     # repo-root file(.mid)*.ext
    r"|\.[A-Za-z_][A-Za-z0-9_@.-]*"                                                    # bare dotfile (.gitignore, .env.example)
    r"|(?:" + "|".join(EXTENSIONLESS_FILES) + r")"                                       # bare Makefile, Dockerfile, ...
    r")(?![\w/-])"
)

# A dotted CHILD BEAD ID (`ac-2h8w.3`) is path-shaped to ARTIFACT_RE but is not a file —
# the same exclusion close-evidence-check.sh already applies inline (this is that one home).
_BEAD_ID_SHAPE_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)+(\.[0-9]+)+$")

_DELETED_KIND_RE = re.compile(r"^[ \t]*[-*][ \t]*deleted-([A-Za-z0-9_-]+):")
_TOUCHERS_LINE_RE = re.compile(r"^[ \t]*touchers:")
_BULLET_RE = re.compile(r"^[ \t]*[-*][ \t]")

# A raw ARTIFACT_RE match is edge-stripped before it is judged: the char classes above
# intentionally allow `(`/`)`/`[`/`]`/`{`/`}` MID-path (a Next.js route group, a `[id]` segment,
# a `pac solution unpack` `{guid}.xml`), so
# they cannot also be excluded from the START/END — prose routinely wraps a citation in a
# bracket (`see (lib/a.ts)`, `the blocker (bd-x.1)`) and the match spills the wrapper in
# (checker recheck 2026-09-27: `(bd-x.1` read as a file, the bead-id-shape exclusion below
# never firing because the leading `(` kept it from matching that shape). Only the OUTER
# edge is ever stripped, never a bracket the token's own middle legitimately carries.
_LEADING_PUNCT_RE = re.compile(r"^[(\[{]+")
_TRAILING_PUNCT_RE = re.compile(r"[)\]}.,;:!?'\"]+$")
_PURELY_NUMERIC_RE = re.compile(r"^[0-9]+(?:\.[0-9]+)*$")

# Extensions a REPO-ROOT bare token (`word.ext`, no `/`) must end in to be trusted as a
# file rather than a `word.word` prose shape (`foods.status`, a SQL column reference) — a
# token carrying a `/` is already directory-qualified by ARTIFACT_RE's own alternation and
# never needs this list (checked first, below). Drawn from this registry's own tracked
# extensions plus the wider Next.js/Supabase/Capacitor stack's own tracked set (a consuming
# app's own repo) — not exhaustive by construction, but a `word.ext` bullet whose extension
# is missing here is a gap to WIDEN this list for, never a reason to loosen the rule back to
# "any word.word passes".
KNOWN_FILE_EXTENSIONS = frozenset({
    # docs / text / config
    "md", "mdx", "mdc", "txt", "json", "jsonl", "yml", "yaml", "toml", "xml", "ini",
    "cfg", "conf", "env", "example", "lock", "lockb", "editorconfig", "gitignore",
    "gitattributes", "npmrc", "nvmrc", "prettierrc", "prettierignore", "eslintrc",
    "babelrc", "vercelignore", "ubsignore", "cursorignore", "gitleaksignore", "ignore",
    "mdcignore", "diff", "patch", "log", "sha", "snap", "resolved", "bak", "capacitor",
    # code
    "sh", "bash", "py", "ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts",
    "sql", "rs", "go", "rb", "java", "kt", "kts", "swift", "m", "mm", "h", "hpp", "c",
    "cc", "cpp", "vue", "svelte", "graphql", "gql", "proto",
    # native / build
    "plist", "entitlements", "xcconfig", "xcscheme", "xcprivacy", "pbxproj",
    "storyboard", "xib", "podspec", "gemspec", "gradle", "properties", "storekit",
    # data / assets
    "csv", "tsv", "psv", "svg", "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf",
    "docx", "woff", "woff2", "ttf",
})


def _looks_like_file_path(tok):
    """`tok` (already edge-stripped) is path-shaped enough to trust: it contains a `/`
    (already directory-qualified by ARTIFACT_RE's own alternation), or it is a conventional
    EXTENSIONLESS_FILES name, or its final `.<ext>` is a KNOWN file extension. Never a purely numeric decimal (`0.68`) either way —
    `_PURELY_NUMERIC_RE` is checked before the extension lookup so a numeric "extension"
    (`0.68` -> ext `68`) is never accidentally legalised by a future list edit."""
    if "/" in tok or tok in EXTENSIONLESS_FILES:
        return True
    if tok.startswith("."):  # bare dotfile: a further dot, or a listed name (see DOTFILE_NAMES)
        return "." in tok[1:] or tok[1:].lower() in DOTFILE_NAMES
    if _PURELY_NUMERIC_RE.match(tok):
        return False
    dot = tok.rfind(".")
    if dot == -1:
        return False
    return tok[dot + 1:].lower() in KNOWN_FILE_EXTENSIONS


def extract_paths(text):
    """Whole-word path-shaped tokens in plain text, sorted and deduped. A path token must
    contain a `/`, be an EXTENSIONLESS_FILES name, be a bare dotfile (DOTFILE_NAMES or `.a.b`), or end in a KNOWN file extension, and must never be purely numeric —
    `foods.status` (a SQL column reference), `0.68` (a measured ratio) and `(bd-x.1` (a
    paren-wrapped bead id) are prose, never a file (checker recheck 2026-09-27)."""
    out = []
    for m in ARTIFACT_RE.finditer(text or ""):
        tok = _LEADING_PUNCT_RE.sub("", m.group(0))
        tok = _TRAILING_PUNCT_RE.sub("", tok)
        if not tok or _BEAD_ID_SHAPE_RE.match(tok):
            continue
        if not _looks_like_file_path(tok):
            continue
        out.append(tok)
    return sorted(set(out))


def is_cross_repo(path):
    return bool(path) and path.startswith("~/")


def expand_cross_repo(path):
    return os.path.expanduser(path) if is_cross_repo(path) else path


def delivers(text, heading="Delivers"):
    """Every `## <heading>` bullet (default `Delivers`; pass `heading="Deliverables"`
    for a plan) as `{"path","paths","deleted_kind","touchers","raw"}`.

    A `deleted-<kind>:` bullet promises the artifact's ABSENCE — the deletion IS the
    deliverable — so `deleted_kind` carries the kind while `path` still names the
    (absent) artifact. The bullet's own `touchers:` line is excluded from path
    extraction (it names paths inside its own `-g` glob and reason, never a
    delivery) but is returned verbatim for a caller that wants it — ONE home for
    the exclusion every one of the four existing readers duplicated inline."""
    body = section(text, heading)
    numbered = []
    block_idx = -1
    for line in body.splitlines():
        if _BULLET_RE.match(line):
            block_idx += 1
        numbered.append((block_idx, line))
    max_idx = max((i for i, _ in numbered), default=-1)

    out = []
    for want in range(0, max_idx + 1):
        block_lines = [ln for i, ln in numbered if i == want]
        if not block_lines:
            continue
        block = "\n".join(block_lines)
        touchers_line = next(
            (ln.strip() for ln in block_lines if _TOUCHERS_LINE_RE.match(ln)), None
        )
        content = "\n".join(ln for ln in block_lines if not _TOUCHERS_LINE_RE.match(ln))
        dm = _DELETED_KIND_RE.match(block_lines[0])
        deleted_kind = dm.group(1) if dm else None
        paths = extract_paths(content)
        out.append({
            "path": paths[0] if paths else None,
            "paths": paths,
            "deleted_kind": deleted_kind,
            "touchers": touchers_line,
            "raw": block,
        })
    return out


# --- blocking_ids — the dependency_type axis, read once here (ac-m9y4.8) --------------


def blocking_ids(canon):
    """The ids a bead is BLOCKED BY — every dependency edge whose axis is `blocks`.
    `parent-child` (an epic's own child edge) and `related` are never blockers; this is
    the one home for that select so a caller (bead-artifact.py's `blocking_deps`) never
    re-derives `dependency_type` by hand."""
    return [d.get("id") for d in (canon.get("dependencies") or [])
            if d.get("dependency_type") == "blocks"]


# --- is_open / gate_kind — the two predicates every other reader re-derives -----------


def is_open(status):
    """`closed` is the sole terminal state — `open`, `in_progress` and `blocked`
    are all still open work. Blocking logic (a Consumes blocker, a dependency edge)
    reads this same axis: a blocker is satisfying only once it is `closed`."""
    return (status or "").strip().lower() != "closed"


_GATE_PREFIX_RE = re.compile(r"^([A-Za-z]+):")
_GATE_PREFIX_KIND = {"DECISION": "DECISION", "HUMAN": "DECISION", "ACTION": "ACTION"}


def gate_kind(title):
    """`DECISION` for a `DECISION:`/`HUMAN:` title, `ACTION` for `ACTION:`, else
    `None` — docket.sh's binary split and lint 19's `PREFIX_KIND` both already map
    `HUMAN:` to the decision side; this is the third reader that must agree."""
    m = _GATE_PREFIX_RE.match((title or "").strip())
    if not m:
        return None
    return _GATE_PREFIX_KIND.get(m.group(1).upper())


# =======================================================================================
# `bead.py check <id|file>` (ac-m9y4.2) — every rule a script can MEASURE, one refusing
# command. The plan's D2 list, each leg below named by which bullet it is. A bead handed
# in as an EXISTING FILE (an offline body dump, a fixture) carries no labels or
# dependencies — the label/dependency-scoped legs (origin, refined/human-gate,
# sensitive-prod) are skipped for that shape, never guessed at.
# =======================================================================================

_TOOLS_DIR = os.path.dirname(os.path.abspath(__file__))


def _git_root():
    try:
        r = subprocess.run(
            ["git", "rev-parse", "--show-toplevel"],
            capture_output=True, text=True, timeout=10,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if r.returncode != 0:
        return None
    out = (r.stdout or "").strip()
    return out or None


# --- probe shapes: banned, and "does it even resolve" -----------------------------------

_SHELL_BUILTINS = {
    "test", "[", "cd", ":", ".", "source", "echo", "printf", "true", "false",
    "exit", "return", "export", "unset", "eval", "set",
}


def _leading_word(cmd):
    """The probe's leading command word, past a leading `!` negation."""
    toks = (cmd or "").strip().split()
    i = 0
    while i < len(toks) and toks[i] == "!":
        i += 1
    return toks[i] if i < len(toks) else ""


def probe_is_executable(cmd):
    """False when the probe's leading interpreter does not resolve on this PATH — the
    NOT-EXECUTED case (never a silent skip: the caller lists it, never drops it)."""
    lead = _leading_word(cmd)
    if not lead or lead.startswith("#") or "=" in lead:
        return True
    if lead in _SHELL_BUILTINS:
        return True
    return shutil.which(lead) is not None


def run_probe(cmd, timeout=60):
    """Run a probe once and return its exit code (124 on a timeout — bounded, per the
    bead's own Gotcha: probe execution must stay bounded, never watch a runaway).

    Runs `sh -c cmd` in its OWN process group (`start_new_session=True`) and, on a
    timeout, kills the WHOLE group — not just the `sh` pid. A plain `subprocess.run(...,
    timeout=)` only ever kills the direct child: a probe that shells out to a longer-
    running grandchild (`pnpm vitest`, a backgrounded `&` job — `sh` job control keeps a
    non-interactive backgrounded job in the SAME process group as `sh`) outlives `sh`'s
    own death as an orphan, still running with real side effects well past the point the
    caller believes the probe is done (ac-m9y4 recheck 2026-09-27: observed 140s past
    return)."""
    try:
        proc = subprocess.Popen(
            ["sh", "-c", cmd],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        return 127
    try:
        return proc.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
        except (ProcessLookupError, PermissionError, OSError):
            pass
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass
        return 124


_COUNT_LITERAL_RE = re.compile(r"^-?\d+$")
_NUMERIC_COMPARE_OPS = {"-eq", "-ne", "-gt", "-lt", "-ge", "-le"}


def _is_explicit_count_comparison(clause_tokens):
    """A CLAUSE (its own token list, one already split at `&&`/`||`/`;`/`|`) that
    explicitly COMPARES a count against a literal number, rather than just reading it:
    `grep -qx <N>` (quiet, exact-line match against a digit literal — the checker
    recheck's own `grep -cE ... | grep -qx 0` shape) piped from the count, or a
    `test`/`[`/`[[` clause carrying a numeric comparison operator."""
    if not clause_tokens:
        return False
    head = clause_tokens[0]
    if head in ("grep", "egrep", "fgrep", "rg"):
        rest = clause_tokens[1:]
        quiet = any(
            t in ("--quiet",) or (t.startswith("-") and not t.startswith("--") and "q" in t[1:])
            for t in rest
        )
        literal = next((t for t in reversed(rest) if not t.startswith("-")), None)
        return bool(quiet and literal and _COUNT_LITERAL_RE.match(literal))
    if head in ("test", "[", "[["):
        return any(t in _NUMERIC_COMPARE_OPS for t in clause_tokens)
    return False


def _has_grep_dash_c(cmd):
    """A `grep`/`rg`/`egrep`/`fgrep` clause carrying a `-c`/`--count` flag: bare count
    output always exits 0 on any match, so a probe naming only the count proves nothing
    unless the count is compared — banned outright per the plan's D2 list. EXEMPT: the
    count piped straight into an explicit comparison clause (`grep -cE ... | grep -qx 0`,
    `rg -c ... | test ... -eq 3`) — that IS a comparison, not a bare count read (checker
    recheck: the two were conflated, refusing a probe that already compares)."""
    try:
        tokens = shlex.split(cmd)
    except ValueError:
        tokens = cmd.split()
    n = len(tokens)
    i = 0
    while i < n:
        if tokens[i] in ("grep", "egrep", "fgrep", "rg"):
            j = i + 1
            has_c = False
            while j < n and tokens[j] not in ("&&", "||", ";", "|"):
                tok = tokens[j]
                if tok == "--count":
                    has_c = True
                if tok.startswith("-") and not tok.startswith("--") and "c" in tok[1:]:
                    has_c = True
                j += 1
            if has_c:
                if j < n and tokens[j] == "|":
                    k = j + 1
                    m = k
                    while m < n and tokens[m] not in ("&&", "||", ";", "|"):
                        m += 1
                    if _is_explicit_count_comparison(tokens[k:m]):
                        i = m
                        continue
                return True
            i = j
            continue
        i += 1
    return False


_QUOTED_SPAN_RE = re.compile(r"'[^']*'|\"[^\"]*\"")


def _unquoted(cmd):
    """`cmd` with every single- or double-quoted span blanked out (same length, so a
    caller's own word-boundary regex still lines up on what remains) — a command word
    never sits inside a quoted string; only an UNQUOTED position is a real invocation.
    Shared by the two legs below that used to substring-match the raw command (ac-m9y4
    recheck 2026-09-27, evidence ac-tv83.14): a `rg -q 'lookupCompoundRecipe\\(supabase,
    slug' app/` search pattern and a `jq -e '.[] | test("run-all-proofs.sh")'` string
    literal were both refused on the strength of a match that only existed inside quotes."""
    return _QUOTED_SPAN_RE.sub(lambda m: " " * len(m.group(0)), cmd or "")


_VITEST_RUN_RE = re.compile(r"pnpm\s+exec\s+vitest\s+run\b")
_PNPM_WHOLE_TEST_RE = re.compile(r"\bpnpm\s+test(:all)?\s*(?:$|&&|\|\||;)")


def _is_bare_vitest_run(cmd):
    """`pnpm exec vitest run` with nothing scoping it to one file runs the WHOLE suite."""
    m = _VITEST_RUN_RE.search(cmd or "")
    if not m:
        return False
    rest = cmd[m.end():]
    first_seg = re.split(r"&&|\|\||;|\|", rest, maxsplit=1)[0].strip()
    return first_seg == "" or first_seg.startswith("-")


def _split_clauses(cmd):
    return [c.strip() for c in re.split(r"&&|\|\||;", cmd or "") if c.strip()]


_SUPABASE_CLI_RE = re.compile(
    r"(?:^|[;&|(]|\$\()\s*"
    r"(?:(?:npx|pnpx|bunx|yarn)\s+|pnpm\s+(?:exec\s+)?)?"
    r"supabase\b"
)


def _invokes_supabase_cli(cmd):
    """True only when `supabase` is INVOKED as a command word — leading the probe, or
    right after a `;`/`&&`/`||`/`|`/`(`/`$(` separator, optionally through `npx`/`pnpx`/
    `pnpm [exec]`/`bunx`/`yarn` — never a bare substring match. A probe merely NAMING
    a path that contains "supabase" (`supabase/migrations/*.sql`,
    `lib/supabase/types.ts`, a `__tests__/supabase-integration/*.test.ts` file) is never
    banned by this leg (ac-m9y4 recheck 2026-09-27: 28 of the recheck's refused probes
    were a path mention, not a CLI call). Matched against the UNQUOTED view only: a
    literal `(` inside a quoted search pattern (`rg -q 'fn\\(supabase, x' app/`) is not a
    shell subshell/group open and must never be read as one (ac-tv83.14 evidence)."""
    return bool(_SUPABASE_CLI_RE.search(_unquoted(cmd)))


def _is_echo_only(cmd):
    """Every top-level clause is a bare `echo` — an echo cannot fail, so a probe built
    entirely from them certifies nothing (a negated `! grep …` clause is NOT echo, and is
    deliberately never stripped here — it still runs something, unlike a bare `grep`)."""
    clauses = _split_clauses(cmd)
    if not clauses:
        return False
    return all(re.match(r"^echo(\s|$)", c) for c in clauses)


_VITEST_AFFECTED_RE = re.compile(r"\b(pnpm|npx)\s+vitest\s+run\b")


def _has_pnpm_passthrough(cmd):
    """`pnpm <script> -- <file>`: pnpm forwards the literal `--`, so a bare test-runner
    script sees `-- <file>` as its OWN args and runs its whole-suite default instead."""
    seen_pnpm = False
    for tok in (cmd or "").split():
        if tok.rsplit("/", 1)[-1] == "pnpm":
            seen_pnpm = True
        elif seen_pnpm and tok == "--":
            return True
    return False


def probe_shape_violation(cmd):
    """The refused-shape reason for `cmd`, or `None` when it is clean. THE one list of
    banned probe shapes — the capture guard (hooks/bead-capture-guard.py) calls this and
    keeps no second copy. bead-schema.md § The probe rule / the plan's D2 refused-shapes
    list: `grep -c`, a bare whole-suite script (`pnpm exec vitest run` unscoped,
    `pnpm test`/`pnpm test:all` bare, `run-all-proofs.sh`), `pnpm <script> -- <file>`, a
    bare `pnpm|npx vitest run <file>` (vitest-affected can silently drop the file unless
    VITEST_AFFECTED_DISABLED=1 or --config is set), a destructive/whole-environment
    invocation (`supabase`, `db:reset`, `db:verify`), or every clause being an echo."""
    if not (cmd or "").strip():
        return None
    if _has_pnpm_passthrough(cmd):
        return ("uses `pnpm <script> -- <file>` — pnpm forwards the literal `--`, so this does "
                "not scope to <file>; use `pnpm test:one <file>`")
    if (_VITEST_AFFECTED_RE.search(cmd) and "VITEST_AFFECTED_DISABLED=1" not in cmd
            and "--config" not in cmd):
        return ("uses a bare vitest run that vitest-affected can silently drop — set "
                "VITEST_AFFECTED_DISABLED=1, add --config <integration config>, or use "
                "`pnpm test:one <file>`")
    if _has_grep_dash_c(cmd):
        return ("bare `grep -c`/`--count` always exits 0 on any match count > 0; "
                "compare the count explicitly instead of naming the bare count")
    if re.search(r"\brun-all-proofs(?:\.sh)?\b", _unquoted(cmd)):
        return "`run-all-proofs.sh` runs the WHOLE suite; name this bead's own test file instead"
    if _is_bare_vitest_run(cmd):
        return "bare `pnpm exec vitest run` runs the WHOLE suite; scope it to this bead's own test file"
    if _PNPM_WHOLE_TEST_RE.search(cmd):
        return "bare `pnpm test`/`pnpm test:all` runs the WHOLE suite; name this bead's own test file"
    if _invokes_supabase_cli(cmd):
        return "invokes `supabase` directly; a probe never drives a live/whole-environment command"
    if re.search(r"\bdb:reset\b", cmd):
        return "invokes `db:reset`, which wipes data; a probe never runs a destructive command"
    if re.search(r"\bdb:verify\b", cmd):
        return "invokes `db:verify`, a whole-environment command; verify this bead's own artifact instead"
    if _is_echo_only(cmd):
        return "every clause is `echo`, which cannot fail; name a command that goes RED when the work is absent"
    return None


# --- PROBE-PRESENCE: a code Delivers needs a probe that runs something -------------------

_INERT_PROBE_CLAUSE_RE = re.compile(r"^(?:grep|rg)(?:\s|$)")
_INERT_TEST_EXIST_RE = re.compile(r"^test\s+-[efx](?:\s|$)")


def probe_runs_something(cmd):
    """False once every `&&`/`||`/`;`-joined clause of `cmd` is stripped down to a bare
    `grep`/`rg` read or a `test -e|-f|-x` existence predicate — the survivor test the
    PROBE-PRESENCE leg below applies. `test -x p && bash p` still counts: only the first
    clause is inert; `bash p` survives. Ported from stamp-refined.sh's identical
    `probe_runs_something` (checker recheck 2026-09-28, evidence org-uv40/org-gv6: VALIDATE
    — `bead.py check` alone — carried no PROBE-PRESENCE leg at all, passing beads the
    restamp gate's own copy of it then refused; ONE home now covers both callers, the same
    precedent as `task_feature_delivers_violation`'s 2026-09-27 move)."""
    for clause in _split_clauses(cmd):
        if _INERT_PROBE_CLAUSE_RE.match(clause) or _INERT_TEST_EXIST_RE.match(clause):
            continue
        return True
    return False


_CODE_DELIVERS_EXT_RE = re.compile(
    r"\.(ts|tsx|js|jsx|mjs|cjs|sh|bash|py|go|rs|rb|java|swift|kt)$"
)
_DELIVERS_CODE_TOKEN_RE = re.compile(r"[A-Za-z0-9_.][A-Za-z0-9_./-]*\.[A-Za-z0-9]+")


def probe_presence_code_violation(desc):
    """The PROBE-PRESENCE leg itself: when `## Delivers` (its `touchers:` lines excluded)
    names a code file, at least one `Probe:` line must `probe_runs_something` — a probe
    that is only grep/rg reads or `test -e/-f/-x` existence predicates leaves nothing to
    run, and a `refined` stamp on it certifies nothing a worker can execute. Pure content:
    no board access, so id mode and file mode both carry it alike, never a file-mode skip."""
    body = section(desc, "Delivers")
    non_touchers = "\n".join(
        ln for ln in body.splitlines() if not _TOUCHERS_LINE_RE.match(ln)
    )
    code = None
    for tok in _DELIVERS_CODE_TOKEN_RE.findall(non_touchers):
        if _CODE_DELIVERS_EXT_RE.search(tok):
            code = tok
            break
    if not code:
        return None
    for cmd in probes(desc):
        if probe_runs_something(cmd):
            return None
    return (
        "nothing left to run once grep, rg and test -e/-f/-x clauses are removed; "
        f"## Delivers names a code file ('{code}') and no probe runs something"
    )


def probe_red_violations(probe_list, human_gate_exempt, timeout=60):
    """Every named probe RED at HEAD, plus the banned-shape leg — the plan's D2 bullets
    1-2 together, since both read the same probe list. Returns (refused, not_gated, info)
    — `info` carries the NOT-EXECUTED list (never a silent skip, never a refusal on its
    own: an unresolvable interpreter cannot be judged either way)."""
    if human_gate_exempt:
        return [], [], ["probe rule: skipped — a human-gate bead is exempt (a ruled exemption)"]
    refused = []
    info = []
    if not probe_list:
        return refused, [], info
    not_executed = []
    executed = []
    green = []
    for p in probe_list:
        reason = probe_shape_violation(p)
        if reason:
            refused.append(f"banned probe shape: `{p}` — {reason}")
            continue
        if not probe_is_executable(p):
            not_executed.append(p)
            continue
        rc = run_probe(p, timeout=timeout)
        if rc in (124, 127):
            # a timeout or a command-not-found measured nothing — never RED, never a verdict
            not_executed.append(p)
            continue
        executed.append(p)
        if rc == 0:
            green.append(p)
    if not_executed:
        info.append("NOT-EXECUTED: " + "; ".join(f"`{p}`" for p in not_executed))
    if executed and len(green) == len(executed):
        refused.append(
            "RED: all %d executable probe(s) are already GREEN at HEAD (%s) — "
            "there is nothing left for this bead's work to flip"
            % (len(executed), "; ".join(f"`{p}`" for p in green))
        )
    return refused, [], info


# --- touchers freshness — delegates to touchers.sh, never a second copy of its rule -----


def touchers_freshness_check(desc, label=""):
    """Calls `touchers.sh check` on the description body. Returns (rc, message):
    0 OK, 1 REFUSED, 2 NOT-GATED. One home for the derivation (touchers.sh); this is
    only a caller."""
    touchers_path = os.path.join(_TOOLS_DIR, "touchers.sh")
    if not os.path.isfile(touchers_path):
        return 2, f"touchers.sh not found at '{touchers_path}'"
    fd, tmp = tempfile.mkstemp(prefix="bead-check-touchers-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(desc or "")
        r = subprocess.run(
            ["bash", touchers_path, "check", tmp, label or "description"],
            capture_output=True, text=True, timeout=60,
        )
        msg = (r.stderr or r.stdout or "").strip()
        return r.returncode, msg
    except subprocess.TimeoutExpired:
        return 2, "touchers.sh timed out"
    finally:
        try:
            os.unlink(tmp)
        except OSError:
            pass


# --- Consumes: exists on the tree, or promised by the blocker's own Delivers ------------


def consumes_violations(cons_entries, root, resolve_blocker=None):
    """An unfilled `<placeholder>` is always refused (the plan's canon: Consumes accepts
    `->`/`→` and `none`, never a placeholder). A `none (gate)` entry names a blocker that
    delivers no artifact of its own (a decision, human-gate, or milestone) — the dependency
    is a plain `blocks` edge, valid whether that blocker is OPEN or CLOSED: an open one just
    means the bead is still waiting on it, exactly like any other blocker, and
    flight-check.sh/pick.sh already refuse to hand a bead to a worker while a real `blocks`
    edge is still open (they read the dependency graph directly) — re-deriving "and it must
    already be closed" here duplicated that gate and refused an otherwise-legal Consumes
    line for no reason of its own (checker recheck 2026-09-27). Otherwise: the artifact must
    already exist on the tree, OR the named blocker's own `## Delivers` must promise that
    exact path. `resolve_blocker` defaults to `read_bead` (a real `br show`); a caller
    injects a fake for a test that must not shell out. Returns (refused, not_gated)."""
    if resolve_blocker is None:
        resolve_blocker = read_bead
    refused = []
    not_gated = []
    for c in cons_entries:
        if c.get("placeholder"):
            refused.append(f"Consumes: unfilled <placeholder> artifact ({c['raw'].strip()})")
            continue
        if c.get("gate"):
            if c.get("malformed"):
                refused.append(
                    f"Consumes: malformed line — the left side is not a bead id "
                    f"({c['raw'].strip()})"
                )
                continue
            blocker = c.get("blocker")
            if not blocker:
                refused.append(
                    f"Consumes: 'none (gate)' names no blocker to verify "
                    f"({c['raw'].strip()})"
                )
                continue
            bcanon, berr = resolve_blocker(blocker)
            if berr:
                not_gated.append(
                    f"Consumes: cannot verify gate-only blocker '{blocker}' resolves — {berr}"
                )
            # Valid open or closed (see docstring) — no status check. The blocker only
            # needed to resolve to a real bead, checked above.
            continue
        artifact = c.get("artifact")
        if not artifact:
            continue
        full = expand_cross_repo(artifact) if is_cross_repo(artifact) else os.path.join(root, artifact)
        if os.path.exists(full):
            continue
        if c.get("malformed"):
            # The left side of this line is not a bead id at all (a continuation
            # line's own prose re-parsed as a bogus new entry — a bead id never
            # carries trailing text after it). Reported here, by name, rather than
            # handed to `br show` — an unresolvable garbage id there exits non-zero
            # and reads as a confusing NOT-GATED instead of the malformed-line
            # defect it actually is.
            refused.append(
                f"Consumes: malformed line — the left side is not a bead id "
                f"({c['raw'].strip()})"
            )
            continue
        blocker = c.get("blocker")
        if not blocker:
            refused.append(f"Consumes: artifact '{artifact}' is absent from the tree and names no blocker to check a promise")
            continue
        bcanon, berr = resolve_blocker(blocker)
        if berr:
            not_gated.append(f"Consumes: cannot verify blocker '{blocker}' for artifact '{artifact}' — {berr}")
            continue
        bdelivers = delivers(bcanon.get("description", ""))
        promised = {p for d in bdelivers for p in d["paths"]}
        if artifact not in promised:
            refused.append(
                f"Consumes: artifact '{artifact}' is absent from the tree and blocker "
                f"'{blocker}' does not promise it in its own Delivers"
            )
    return refused, not_gated


# --- Delivers: never a symlink into another repo ----------------------------------------


def delivers_symlink_violations(delivers_entries, root):
    """A `## Delivers` path that resolves, via a symlink, OUTSIDE this repo — the
    canonical file lives elsewhere and this bead cannot claim to deliver it. A declared
    cross-repo `~/` path is a different, intentional shape and is exempt."""
    out = []
    root_real = os.path.realpath(root)
    for d in delivers_entries:
        for p in d.get("paths", []):
            if is_cross_repo(p):
                continue
            full = os.path.join(root, p)
            if not os.path.islink(full):
                continue
            resolved = os.path.realpath(full)
            if resolved == root_real or resolved.startswith(root_real + os.sep):
                continue
            out.append(
                f"Delivers: '{p}' is a symlink resolving outside this repo ({resolved}) — "
                "edit at the canonical source, or declare it as cross-repo with a ~/ path"
            )
    return out


# --- origin / refined-human-gate label rules --------------------------------------------

_ORIGIN_LABEL_RE = re.compile(r"^origin:[A-Za-z0-9]")


def origin_violation(labels, bead_id="<id>"):
    """Exactly one `origin:` label — zero is unattributed, two is corrupt data. The zero
    message carries the repair command: the stamp's own copy of this rule (and its hint)
    is deleted, so this is the one place the hint lives."""
    origins = [l for l in (labels or []) if _ORIGIN_LABEL_RE.match(l)]
    if len(origins) == 0:
        return (f"origin: no origin:<skill> label present (bead-schema.md § Required axes). "
                f"Repair: br update {bead_id} --add-label origin:<skill> "
                "(origin:unknown when unattributable)")
    if len(origins) > 1:
        return f"origin: {len(origins)} origin: labels present ({', '.join(origins)}) — exactly one is required"
    return None


def refined_human_gate_violation(labels):
    """`refined` never beside `human-gate` — a human-gate bead is a decision/action for a
    human, never a worker claim."""
    labels = labels or []
    if "refined" in labels and "human-gate" in labels:
        return "refined: co-present with human-gate — a human-gate bead never carries refined"
    return None


# --- task/feature Delivers: NO-DELIVERS / UNVERIFIABLE-DELIVERS -------------------------


def task_feature_delivers_violation(issue_type, desc):
    """A `task`/`feature`/`bug` bead (a bug may be FILED without files; it cannot be `refined`
    until polish names them) whose `## Delivers` is empty (NO-DELIVERS) or prose-only —
    no path-shaped artifact once each bullet's own `touchers:` line is excluded
    (UNVERIFIABLE-DELIVERS) — can never carry a closable claim: close-evidence-check.sh
    already refuses these closes, so passing either through VALIDATE or a restamp sends a
    structurally unclosable bead through a worker claim. ONE HOME for the rule both readers
    apply (checker recheck 2026-09-27: VALIDATE ran `bead.py check` alone, which lacked this
    leg, and passed a bead the restamp gate's own copy of it then downgraded — evidence
    bd-pz8md, bd-1s800). The caller exempts a human-gate bead (a decision/action for a
    human, routinely typed `task`, never expected to carry an artifact) — never checked
    here, since this function has no label to read."""
    if issue_type not in ("task", "feature", "bug"):
        return None
    body = section(desc, "Delivers")
    if not body.strip():
        return ("NO-DELIVERS: task/feature/bug bead has no populated '## Delivers' section, "
                 "so no close can carry evidence")
    non_touchers = "\n".join(
        ln for ln in body.splitlines() if not _TOUCHERS_LINE_RE.match(ln)
    )
    if not extract_paths(non_touchers):
        return ("UNVERIFIABLE-DELIVERS: task/feature/bug bead's '## Delivers' is prose-only; "
                 "add a path-shaped artifact")
    return None


# --- no-probe: the PROBE axis itself, zero extractable Probe: lines -----------------------

_IMPLEMENTABLE_ISSUE_TYPES = ("task", "bug", "feature")


def no_probe_violation(issue_type, human_gate, desc):
    """The PROBE axis (bead-schema.md § Required axes): a `task`/`bug`/`feature` bead needs
    at least one extractable `Probe: \\`<command>\\`` line — zero probes certifies nothing a
    worker can run. Exempt by type (`epic`/`decision`/`investigation`) and by label
    (`human-gate`, regardless of type) — an epic's own Success Criteria or the recorded
    human ruling IS the acceptance criterion there, never a command
    (bead-schema.md's own Probe row). `issue_type` not in the implementable set (including
    `None`/unknown) is exempt here — the CALLER decides whether "unknown" should instead be
    a skip (never silently exempt) or fail toward requiring a probe; this function only
    encodes the type/label rule itself, same division of labour as
    `task_feature_delivers_violation` above.

    ONE HOME (checker recheck 2026-09-28, evidence bd-1fse3/bd-qer3r's sibling gap): the
    stamp once carried its own inline copy with no type/label exemption, which wrongly
    refused a decision/epic/investigation bead. The stamp's copy is deleted (ac-stcs);
    every reader — the stamp, VALIDATE, flight-check — gets this one function by running
    `bead.py check`."""
    if human_gate:
        return None
    if issue_type not in _IMPLEMENTABLE_ISSUE_TYPES:
        return None
    if probes(desc):
        return None
    return ("no executable 'Probe: `<command>`' line; a refined bead must be "
            "probe-bearing (beads-standards: refined)")


# --- seams-missing: a plan-less implementable bead owes its `## Seams` section -----------


def seams_missing_violation(issue_type, human_gate, labels, desc):
    """A plan-less `task`/`bug`/`feature` bead that names at least one `## Delivers` path
    needs a non-empty `## Seams` section. A beadified bead inherits its plan's Seams
    (`origin:ac-beadify`); `human-gate` beads, epics, decisions, investigations and beads
    whose Delivers carry no path (prose-only bullets have `path: None`) owe none.
    ONE HOME: `bead.py check` runs this, and the stamp, VALIDATE and
    flight-check's re-gate all run `bead.py check`."""
    if human_gate or issue_type not in _IMPLEMENTABLE_ISSUE_TYPES:
        return None
    if "origin:ac-beadify" in (labels or []):
        return None
    if not any(d["path"] for d in delivers(desc)):
        return None
    if section(desc, "Seams").strip():
        return None
    return ("[seams-missing] a plan-less bead with a `## Delivers` path needs a `## Seams` "
            "section; run the polish bead-mode seams sweep")


# --- element 4: the assertion is carried by probes ---------------------------------------

_ELEMENT4_EXEMPT_TYPES = ("decision", "investigation")
_DECLARED_RED_RE = re.compile(r"^## Declared RED[ \t\r]*$")
_AC_HEADER_RE = re.compile(r"^## Acceptance[ \t]+Criteria", re.IGNORECASE)
_RED_NA_RE = re.compile(r"^[ \t]*RED:[ \t]*n/a", re.IGNORECASE | re.MULTILINE)
_RED_NA_REASON_RE = re.compile(
    r"^[ \t]*RED:[ \t]*n/a[ \t]*(?:[-\u2014:]|--)[ \t]*\S", re.IGNORECASE | re.MULTILINE
)
_RED_OBSERVABLE_RE = re.compile(r"must FAIL|assert|expect|exit|violations|returns", re.IGNORECASE)
_AC_PROBE_RE = re.compile(r"Probe:[ \t]*`[^`]+`")


def _after_heading(lines, heading_re):
    """The lines after the first line matching `heading_re`, up to the next `## ` heading."""
    out, inside = [], False
    for ln in lines:
        if inside and ln.startswith("## "):
            break
        if inside:
            out.append(ln)
        elif heading_re.match(ln):
            inside = True
    return out, inside


def element4_violation(issue_type, human_gate, desc):
    """Element 4 of the implementation contract: the ASSERTION is declared. Returns
    `(violation, warning)`, each a string or None. Epics are GRADED like any other type; only
    `decision` and `investigation` beads and the `human-gate` label are exempt (the human
    ruling IS the acceptance criterion there).

    Two accepted shapes, and which one applies is an explicit rule, never grep order:
      - `## Declared RED` present -> that shape decides, alone: `RED: n/a — <reason>` passes,
        an empty section or a reasonless `n/a` is refused, a section naming no observable
        (assert/expect/exit code) only WARNS.
      - `## Declared RED` absent -> EVERY top-level bullet of `## Acceptance Criteria` names
        an executable `Probe: \\`<command>\\``; a bulletless section is refused (vacuously
        "every bullet has a probe") and so is PARTIAL coverage."""
    if human_gate or issue_type in _ELEMENT4_EXEMPT_TYPES:
        return None, None
    lines = (desc or "").splitlines()
    red, has_red = _after_heading(lines, _DECLARED_RED_RE)
    if not has_red:
        ac, has_ac = _after_heading(lines, _AC_HEADER_RE)
        if not has_ac:
            return ("no '## Declared RED' header and no '## Acceptance Criteria' section — "
                    "element 4 of the implementation contract is missing"), None
        bullets = probed = 0
        current = has_probe = False
        for ln in ac:
            if re.match(r"[-*][ \t]+", ln):
                probed += 1 if current and has_probe else 0
                bullets += 1
                current, has_probe = True, False
            if current and _AC_PROBE_RE.search(ln):
                has_probe = True
        probed += 1 if current and has_probe else 0
        if bullets == 0:
            return ("'## Acceptance Criteria' has no AC bullets — 'every AC names a probe' is "
                    "vacuously true of zero ACs, so this declares nothing"), None
        if probed < bullets:
            return (f"no '## Declared RED' header, and {bullets - probed} of {bullets} "
                    "'## Acceptance Criteria' bullets name no executable probe (expected "
                    "`Probe: `<command>`` on the AC) — element 4 of the implementation "
                    "contract is missing"), None
        return None, None
    body = "\n".join(red)
    if not body.strip():
        return "'## Declared RED' section is EMPTY — a header alone declares nothing", None
    if _RED_NA_RE.search(body):
        if _RED_NA_REASON_RE.search(body):
            return None, None
        return "'RED: n/a' with no reason — the escape hatch requires 'RED: n/a — <why>'", None
    if not _RED_OBSERVABLE_RE.search(body):
        return None, ("the '## Declared RED' section names no observable (assert/expect/exit "
                      "code). Element 4 asks for the ASSERTION, not just the test title.")
    return None, None


_SEAMS_SECTION_RE = re.compile(r"^##[ \t]*Seams[ \t]*\n.*?(?=^##[ \t]|\Z)", re.MULTILINE | re.DOTALL)


# --- sensitive-prod — derived by calling prod-write-tripwire.sh, never a second copy ----


def sensitive_prod_check(desc, labels, decision_blocks_count, label=""):
    """Calls prod-write-tripwire.sh — the ONE home of the prod-write signal predicate.
    Returns (rc, message): 0 OK, 1 REFUSED, 2 NOT-GATED."""
    tripwire_path = os.path.join(_TOOLS_DIR, "prod-write-tripwire.sh")
    if not os.path.isfile(tripwire_path):
        return 2, f"prod-write-tripwire.sh not found at '{tripwire_path}'"
    fd, tmp = tempfile.mkstemp(prefix="bead-check-prodwrite-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            # Seams rows quote SQL, `psql` and migrations as the surfaces they read: the
            # section describes callers, never a write this bead performs.
            fh.write(_SEAMS_SECTION_RE.sub("", desc or ""))
        labels_csv = ",".join(labels or [])
        r = subprocess.run(
            ["bash", tripwire_path, tmp, labels_csv, str(decision_blocks_count), label or "description"],
            capture_output=True, text=True, timeout=30,
        )
        msg = (r.stderr or r.stdout or "").strip()
        return r.returncode, msg
    except subprocess.TimeoutExpired:
        return 2, "prod-write-tripwire.sh timed out"
    finally:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def _decision_blocks_count(bead_id):
    """How many `blocks` dependency edges point at a `DECISION`-titled bead — read
    directly off `br show --json` (never through the canonical dependency dict, which
    drops `title` on purpose: adding it there would silently break every existing exact
    equality assertion the ac-m9y4.1 reader already shipped). Returns `None` on a
    cannot-check read, never a guessed zero."""
    rc, out, err = _run_br(["show", "--json", bead_id])
    if rc != 0 or not out.strip():
        return None
    try:
        data = json.loads(out)
    except json.JSONDecodeError:
        return None
    if isinstance(data, list):
        data = data[0] if data else {}
    if not isinstance(data, dict):
        return None
    data = data.get("issue", data)
    count = 0
    for edge in data.get("dependencies") or []:
        if not isinstance(edge, dict):
            continue
        if edge.get("dependency_type") == "blocks" and str(edge.get("title") or "").startswith("DECISION"):
            count += 1
    return count


# --- the orchestrator --------------------------------------------------------------------


def cmd_check(target):
    """`bead.py check <id|file>` — every rule above, one refusing command. Prints OK /
    REFUSED / NOT-GATED lines and returns the process exit code: 0 clean, 1 refused (each
    named), 2 NOT-GATED (never read as a pass).

    File mode runs every CONTENT rule id mode runs — touchers, Consumes, Delivers symlink
    safety, probe-presence (a code Delivers needs a probe that runs something), and
    (whenever the file carries a `parse_meta_header` line) origin, refined-vs-human-gate,
    task/feature NO-DELIVERS/UNVERIFIABLE-DELIVERS and no-probe (a task/bug/feature bead
    needs at least one extractable Probe: line; epic/decision/investigation and
    human-gate stay exempt) and seams-missing (a plan-less task/bug/feature with a Delivers
    path needs a `## Seams` section) too. Only the
    legs that genuinely need the BOARD stay skipped for a file target: sensitive-prod (its
    own DECISION-blocks count is a dependency-edge lookup against a real bead id, which a
    file path is not) always, and the label/type-scoped legs when the file carries no
    `parse_meta_header` line at all. Every skip is named on one info line — never silent."""
    root = _git_root() or os.getcwd()
    refused = []
    not_gated = []
    info = []
    skipped = []

    meta_issue_type = None
    meta_labels = None

    if os.path.isfile(target):
        try:
            with open(target, "r", encoding="utf-8", errors="replace") as fh:
                desc = fh.read()
        except OSError as exc:
            print(f"bead.py check: NOT-GATED {target} — cannot read file: {exc}", file=sys.stderr)
            return 2
        meta_issue_type, meta_labels = parse_meta_header(desc)
        labels = meta_labels or []
        canon = None
        bead_id = target
    else:
        canon, err = read_bead(target)
        if err:
            print(f"bead.py check: NOT-GATED {target} — {err}", file=sys.stderr)
            return 2
        desc = canon.get("description", "")
        labels = canon.get("labels") or []
        bead_id = canon.get("id") or target

    # A real bead ALWAYS carries a (possibly empty) label list; a file only does when its
    # own `parse_meta_header` line is present. "Known empty" and "unknown" are different
    # things — only the latter is a skip.
    labels_known = canon is not None or meta_labels is not None
    # A header-less file, like a bead with no recorded type, is graded as a `task`.
    issue_type = (canon.get("issue_type") if canon is not None else meta_issue_type) or "task"

    human_gate = labels_known and "human-gate" in labels

    p_refused, p_not_gated, p_info = probe_red_violations(probes(desc), human_gate)
    refused += p_refused
    not_gated += p_not_gated
    info += p_info

    ppv = probe_presence_code_violation(desc)
    if ppv:
        refused.append(f"probe-presence: {ppv}")

    t_rc, t_msg = touchers_freshness_check(desc, bead_id)
    if t_rc == 1:
        refused.append(f"touchers: {t_msg}")
    elif t_rc not in (0, 1):
        not_gated.append(f"touchers: {t_msg}")

    cons = consumes(section(desc, "Consumes"))
    c_refused, c_not_gated = consumes_violations(cons, root)
    refused += c_refused
    not_gated += c_not_gated

    refused += delivers_symlink_violations(delivers(desc), root)

    if labels_known:
        ov = origin_violation(labels, bead_id if canon is not None else "<id>")
        if ov:
            refused.append(ov)
        rhv = refined_human_gate_violation(labels)
        if rhv:
            refused.append(rhv)
    else:
        skipped.append("origin/refined-human-gate (no labels available — file input carries no meta-header line)")

    # A human-gate bead is exempt (decision/action for a human, routinely typed
    # `task`, never expected to carry an artifact) — the same exemption the probe
    # rule already carries above.
    if not human_gate:
        tfd = task_feature_delivers_violation(issue_type, desc)
        if tfd:
            refused.append(tfd)
    npv = no_probe_violation(issue_type, human_gate, desc)
    if npv:
        refused.append(f"no-probe: {npv}")

    e4, e4_warn = element4_violation(issue_type, human_gate, desc)
    if e4:
        refused.append(f"element-4: {e4}")
    if e4_warn:
        info.append(f"WARN: {e4_warn}")

    if labels_known:
        smv = seams_missing_violation(issue_type, human_gate, labels, desc)
        if smv:
            refused.append(smv)
    else:
        skipped.append("seams-missing (no labels available — file input carries no meta-header line)")

    if canon is not None:
        dbc = _decision_blocks_count(bead_id)
        if dbc is None:
            not_gated.append("sensitive-prod: could not re-read dependency titles to count DECISION blocks edges")
        else:
            s_rc, s_msg = sensitive_prod_check(desc, labels, dbc, bead_id)
            if s_rc == 1:
                refused.append(f"sensitive-prod: {s_msg}")
            elif s_rc not in (0, 1):
                not_gated.append(f"sensitive-prod: {s_msg}")
    else:
        skipped.append("sensitive-prod (file mode cannot resolve this bead's DECISION-blocks count off the board)")

    if skipped:
        info.append("file mode skipped: " + "; ".join(skipped))

    for m in info:
        print(f"bead.py check: {m}")
    for m in refused:
        print(f"bead.py check: REFUSED {bead_id} — {m}", file=sys.stderr)
    for m in not_gated:
        print(f"bead.py check: NOT-GATED {bead_id} — {m}", file=sys.stderr)

    if not_gated:
        return 2
    if refused:
        return 1
    print(f"bead.py check: OK {bead_id}")
    return 0


def main(argv):
    if len(argv) >= 2 and argv[0] == "check":
        return cmd_check(argv[1])
    print("usage: bead.py check <id|file>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
