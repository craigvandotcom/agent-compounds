# Commit discipline — shared-checkout git canon (H7d)

**The one home for trunk-direct commit rules.** Every skill that commits on a
shared checkout points here; none restates.

**H7d, the core rule:** only files YOU changed (and, under Agent Mail, reserved)
enter YOUR commits — **pathspec-mandatory**: `git commit -- <files>`. **Never
`git add -A` / `git add .` / `git commit -a`** — a wildcard add sweeps whatever
foreign WIP sits in the shared tree into your commit under your message
(incident: staged-sweep). Pathspec commits are atomic and self-documenting —
no staging window for another session to race. **Never an unscoped `git stash`** —
a bare, whole-tree stash pop can surface other sessions' entries and corrupt
unrelated files (incident: stash-corruption); a single-path SCOPED
`stash push --` (the no-stash escalation ladder's step 4 below) is not that
incident. Foreign uncommitted work: inventory it, never touch it, never
commit it "on their behalf".

**Branch rule:** Agents never create, switch, delete, merge into, or rebase onto another
branch. Finishing or integrating the current branch's own upstream is allowed
(`pull --rebase`, `rebase --continue|--skip|--abort`). If the branch has no upstream yet,
skip the pull and publish it with `push.sh --branch <name>` (skills/ac-pipeline/scripts/push.sh).

---

## ToC
- Pre-commit deletion check
- Never blind-commit formatter output on markdown
- Commit + push sequence
- Cross-repo skill/infra beads (commit-root)
- No-stash escalation ladder (when rebase/push is blocked by foreign WIP)
- Abandoned-rebase recovery protocol
- Rules

## Pre-commit deletion check

Before any commit that could carry deletions, run `git status --short` and look for `D`
entries. **Unexpected deletions STOP the commit** — surface them ("about to delete X
files — intentional?") and wait for confirmation (interactive) or abort-and-report
(headless). Deletions you authored deliberately proceed; deletions you cannot explain
are someone else's work or an accident — never commit them. (Promoted from the
plan-chain safety check, Pass B station 1 — six skills carried copies.)

## Never blind-commit formatter output on markdown

**Diff a formatter's markdown output before committing it. Never run a repo-wide format and
commit the result unread.** Check the diff for prose that has become a pipe-delimited table
cell — that is the known failure mode.

The trap is that the corruption arrives disguised as the fix. A formatter absorbs prose
that abuts a table row into the table, so the format gate goes red, and the obvious remedy —
format, then commit — is what destroys the text. The correct fix is a blank line between the
table and the prose, THEN format. The prose stays visible, so review does not catch it.

Never format a file wholesale to fix one file's gate failure. Format the file you changed.

## Commit + push sequence

```bash
export GIT_IDENTITY_ENABLED=1
export AGENT_NAME=<your session name>   # re-assert every shell

# 0. Refuse detached HEAD or mid-rebase BEFORE committing (ask git, never the
#    filesystem — this repo is a submodule; `.git` is a file, so `ls .git/rebase-merge`
#    is a false negative). Empty segments FAIL LOUDLY.
HEAD_REF=$(git rev-parse --abbrev-ref HEAD)
GIT_DIR=$(git rev-parse --git-dir)
[ -n "$HEAD_REF" ] || { echo "FATAL: empty HEAD ref" >&2; exit 2; }
[ -n "$GIT_DIR" ] || { echo "FATAL: empty git-dir" >&2; exit 2; }
if [ "$HEAD_REF" = "HEAD" ]; then
  echo "REFUSE: detached HEAD — will not commit. Recover per § Abandoned-rebase recovery protocol." >&2
  exit 2
fi
if [ -d "$GIT_DIR/rebase-merge" ] || [ -d "$GIT_DIR/rebase-apply" ]; then
  echo "REFUSE: rebase in progress at $GIT_DIR — will not commit. Recover per § Abandoned-rebase recovery protocol." >&2
  exit 2
fi

# 1. Fetch + 0-behind check (preferred over pull --rebase when foreign WIP exists)
BRANCH=$(git symbolic-ref --short HEAD)
UPSTREAM=$(git rev-parse --symbolic-full-name '@{upstream}' 2>/dev/null || true)
if [ -n "$UPSTREAM" ]; then
  git fetch origin
  BEHIND=$(git rev-list --count "HEAD..$UPSTREAM")
  if [ "$BEHIND" = "0" ]; then
    : # nothing to integrate
  else
    # See no-stash escalation ladder below before pull --rebase.
    # --empty=drop + rebase.empty=drop: an empty replay must never pause for
    # --skip/--continue (no operator). Do NOT swallow failure with `|| true` —
    # a paused rebase used to look like a successful integrate and every later
    # commit landed detached (2026-07-27, 8h, ~26 sessions).
    if ! git -c rebase.empty=drop pull --rebase; then
      echo "REFUSE: pull --rebase failed (conflict or mid-rebase). Do not commit. See § Abandoned-rebase recovery protocol." >&2
      exit 2
    fi
  fi
else
  echo "No upstream for $BRANCH; skipping pull until the first push."
fi

# 2. Pathspec commit (tracked files)
git commit -m "feat(scope): summary

Bead: <id>" -- path/to/file1 path/to/file2

# 2b. New untracked files: stage first, then pathspec-commit exactly those paths
git add path/to/new-file.ts
git commit -m "..." -- path/to/new-file.ts

# 2c. Paths with parentheses or brackets (Next.js route groups, etc.):
# NEVER put `app/(auth)/…` bare on the CLI — the shell eats the parens.
# Use --pathspec-from-file:
printf '%s\n' 'app/(auth)/login/page.tsx' 'app/(protected)/app/page.tsx' \
  > /tmp/pathspec-$$.txt
git commit -m "..." --pathspec-from-file=/tmp/pathspec-$$.txt
rm -f /tmp/pathspec-$$.txt

# 3. Push — commit often; push only through the push layer, never a bare `git push`.
#    push.sh owns the fetch+merge, the repo's whole-tree checks, and the push — the full
#    quality-gate proof is NOT dispatched per push; ac-publish's prove step dispatches it exactly once,
#    at publish (skills/ac-pipeline/scripts/push.sh; bd-fugib.8).
bash skills/ac-pipeline/scripts/push.sh --branch "$BRANCH"
```

---

## Cross-repo skill/infra beads (commit-root)

**The board that holds the ticket is not always the git repo that holds the files.**
App boards (a consuming app's especially) file `cross-repo` beads whose `## Repo
ownership` names `agent-compounds` (shared skills, via the app's `.claude/skills/*`
symlinks) or `infrastructure` (infra/jobs). The **app loop must implement them** —
the target repo's beads db does not contain these IDs, so they are invisible there.
Skipping them in the app loop is how they sit in limbo.

**Detect:** label `cross-repo`, **or** the bead body names `CROSS-REPO` / `Repo
ownership` pointing at a repo that is not `git rev-parse --show-toplevel` of the
checkout you claimed from.

**Commit in the repo that tracks the bytes, on that repo's mainline.** Resolve
the target: `git -C "$(realpath <edited-file>)" rev-parse --show-toplevel`.
An app checkout's `.claude/skills/ac-align` is a symlink — editing it dirties
**agent-compounds**, not the app. `git status` in the app checkout staying clean is
the signal you are about to close a bead against an empty commit. Run `git status`
in the resolved target before committing.

**Never one commit across a repo boundary.** A bead that edits both an app file
and a skill file is two pathspec commits (app repo, then target repo), then one
`br close` citing both SHAs. Skill/markdown-only diffs skip app gates (`pnpm
test` / `test:all` / `type-check` / the build hook) — the gate is the bead's
own grep/diff ACs. Reserve files in **both** Agent Mail projects (board repo +
target repo) before editing.

**Do not open the app's `wave/*` branch for these.** Doctrine and skill text go
to the target's `main`.

---

## No-stash escalation ladder (when rebase/push is blocked by foreign WIP)

Cheapest first — stop at the first that applies. **Never an unscoped `git stash`.**

1. **The current branch's upstream is already at `HEAD` → skip rebase entirely.**
   ```bash
   if git rev-parse --verify --quiet '@{upstream}' >/dev/null; then
     git fetch origin
     if [ "$(git rev-parse HEAD)" = "$(git rev-parse '@{upstream}')" ]; then
       bash skills/ac-pipeline/scripts/push.sh --branch "$(git symbolic-ref --short HEAD)"
     fi
   else
     bash skills/ac-pipeline/scripts/push.sh --branch "$(git symbolic-ref --short HEAD)"
   fi
   ```

2. **0-behind (or only unstaged foreign WIP) → fast-forward push is safe.**
   ```bash
   if git rev-parse --verify --quiet '@{upstream}' >/dev/null; then
     git fetch origin
     BEHIND=$(git rev-list --count "HEAD..@{upstream}")
     if [ "$BEHIND" = "0" ]; then
       bash skills/ac-pipeline/scripts/push.sh --branch "$(git symbolic-ref --short HEAD)"
     fi
   else
     bash skills/ac-pipeline/scripts/push.sh --branch "$(git symbolic-ref --short HEAD)"
   fi
   # Unstaged foreign files do NOT block a fast-forward push of YOUR commit.
   ```

3. **Foreign STAGED rename blocks merge → mixed reset (content-safe), then merge.**
   ```bash
   # Mixed reset leaves working tree untouched; only unstages.
   # ONLY unstage paths you did NOT author this session.
   git reset HEAD -- path/that/is/foreign
   if git rev-parse --verify --quiet '@{upstream}' >/dev/null; then
     git merge '@{upstream}'
     bash skills/ac-pipeline/scripts/push.sh --branch "$(git symbolic-ref --short HEAD)"
   else
     bash skills/ac-pipeline/scripts/push.sh --branch "$(git symbolic-ref --short HEAD)"
   fi
   ```

4. **Foreign ledger churn blocking rebase → a pathspec-scoped stash-push over that one
   machine-local generated file, never the whole tree.** Only for a file you did NOT edit
   this session (e.g. `.beads/issues.jsonl`, `.compounds/state/tidy-runs.jsonl`): in words —
   `stash push --` that ONE path only (never a bare, unscoped `git stash`), rebase, pop,
   verify by arithmetic, then push. The same scoped-stash-push recipe for
   `.beads/issues.jsonl` is documented at `skills/jef-flywheel/lessons/10_dcg.md`.

5. **Worst case — foreign WIP truly can't be reset → object-DB rebase via scratch index
   (never touch the working tree):**
   ```bash
   # Apply YOUR change onto the current branch's upstream in a throwaway index,
   # commit-tree, and push the current branch name.
   BRANCH=$(git symbolic-ref --short HEAD)
   UPSTREAM=$(git rev-parse --symbolic-full-name '@{upstream}')
   GIT_INDEX_FILE=/tmp/scratch-idx-$$ git read-tree "$UPSTREAM"
   # … stage your blob(s) into that index …
   # NEW=$(git commit-tree $(git write-tree) -p "$UPSTREAM" -m "…")
   # git push origin "$NEW":"refs/heads/$BRANCH"
   # Leaves the dirty working tree completely alone.
   ```

---

## Abandoned-rebase recovery protocol

**May I continue this rebase?** Answer from this section — do not escalate a
conflict-free empty-commit stall.

Ask git, never the filesystem (submodule `.git` is a file):

```bash
git status
git rev-parse --abbrev-ref HEAD          # "HEAD" when detached
git rev-parse --git-dir                  # resolves the real git dir
ls "$(git rev-parse --git-dir)"/rebase-merge
```

| State | Who may act | What to do |
|---|---|---|
| Rebase **this session started**, still in progress | This session | Finish it (`--continue` / `--skip` / `--abort` as appropriate). |
| Rebase **another session started**, age **< 8 hours** | Nobody else | Leave it. Do not `--continue`, `--abort`, or `git checkout` a different branch. Surface and wait. |
| Rebase **abandoned ≥ 8 hours**, **conflict-free**, empty-commit stall (`You are currently editing a commit while rebasing`, no conflicted paths, often a `drop_redundant_commits` marker) | Any conductor | `GIT_EDITOR=true git rebase --skip` when the replay is empty; `--continue` only if `git status` shows a real commit to keep. Then push. |
| Rebase with **conflicts** | Human | Do not auto-continue. Surface the conflicted paths. |
| Checkout has **26+ live agent processes** | Nobody | Do **not** `git checkout` / switch branches under them — that is a worse failure than a paused rebase (2026-07-27: 26–36 live agents). |

Automated `git pull --rebase` MUST pass `--empty=drop` (or `rebase.empty=drop`) so
an empty replay cannot pause. Failures are not swallowed (`|| true` is banned on
this path).

---

## Rules

- Pathspec-limited commits for every trunk-direct agent commit (H7d).
- Commit often with fast, scoped checks; push only through the push layer
  (`skills/ac-pipeline/scripts/push.sh`) — never a bare `git push`. The push layer runs the
  repo's own whole-tree checks before it pushes, so `--no-verify` is retired: there is no
  false-positive to dodge when the check that runs is scoped to the tree actually being
  pushed, not a neighbour's uncommitted WIP.
- Never force-push `main`.
- `--force-with-lease` on a NON-main working branch (e.g. a pre-PR wave-branch push) is the sanctioned exception — branch-scoped only, never `main`.
- Never an unscoped stash (a bare `git stash` with no pathspec). Never `git add -A`.
- `cross-repo` beads: commit in the repo that tracks the files (see § Cross-repo).
- Unattended (`AC2_AUTOPILOT=1` and an enabled `autopilot` block in `.claude/factory.json`),
  `swarm-commit.sh` refuses `autopilot-protected` before staging: any edit or deletion of a
  path the block's `protect` ERE matches, judged on the set `git add --dry-run` resolves, never
  the argv. The remedy is `NEXT: handback`, not a repair. `.beads/issues.jsonl` is never
  protected. A block the helper cannot read exits 6 NOT-GATED.
- One scheduled writer per generated artifact (`.beads/issues.jsonl`, tidy
  proposals). Mapping lives on the job objects in `infrastructure/jobs/daily.json`
  / `weekly.json` (`_authorized_commits` / `_do_not_commit`). The ruling tap
  (`ac-human/references/action-loop.md`), tidy and triage stay outside swarm-commit.sh's lane
  on purpose — each is a single, already-scoped writer, and the lane's concurrent-writer
  refusal set is kept whole for the concurrent writers it was built for, not diluted onto
  solitary ones.
