"""Worker hold and minted-actor gates (`ac hold`, `ac minted`)."""
import getpass
import json
import os
import re
import sys
import tempfile

from ac_cli.core import git_common_dir, run_br, run_git

_STATIC_ACTOR_RE = re.compile(r"^ac-[0-9]{8}-[0-9]{6}-[0-9]+$")


def cmd_minted(args):
    """CLI handler for `ac minted` (shimmed by `require-minted-actor.sh`)."""
    actor = ""
    i = 0
    while i < len(args):
        if args[i] == "--actor":
            actor = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif args[i] in ("-h", "--help"):
            print("Usage: ac minted --actor <name> — verify a swarm worker has a minted identity.", file=sys.stderr)
            return 2
        else:
            print(f"require-minted-actor: unknown argument: {args[i]}", file=sys.stderr)
            return 2

    def refuse(reason):
        fdir = os.environ.get("AC2_FLIGHT_DIR") or os.path.join(git_common_dir() or ".", "ac-flight")
        os.makedirs(fdir, exist_ok=True)
        with open(os.path.join(fdir, "hand-back"), "w", encoding="utf-8") as f:
            f.write(f"HAND-BACK: mint failed; actor={actor or '<empty>'}; claiming nothing\n")
        print(f"require-minted-actor: hand back — {reason}", file=sys.stderr)
        print("NEXT: handback", file=sys.stderr)
        return 1

    if not actor:
        return refuse("no actor")
    chore_id = os.environ.get("AC_CHORE_IDENTITY", "")
    if chore_id and actor == chore_id:
        return refuse("chore identity cannot claim")
    if _STATIC_ACTOR_RE.match(actor):
        return refuse("static ac-<ts>-<pid> fallback")
    try:
        me = getpass.getuser()
    except Exception:
        me = ""
    if me and actor == me:
        return refuse("OS user is not a minted actor")
    git_name = run_git(["config", "--get", "user.name"]).stdout.strip()
    if git_name and actor == git_name:
        return refuse("git user.name is not a minted actor")
    return 0


def cmd_hold(args):
    """CLI handler for `ac hold` (shimmed by `return-hold.sh`)."""
    if args and args[0] in ("-h", "--help"):
        print("Usage: ac hold <id> --reason <fork|authorization|intent|action ...> --actor <name>")
        return 0

    bead_id = ""
    reason = ""
    actor = ""
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--reason":
            reason = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a == "--actor":
            actor = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif a.startswith("--"):
            print(f"return-hold.sh: unknown argument: {a}", file=sys.stderr)
            return 1
        else:
            if bead_id:
                print(f"return-hold.sh: unexpected argument: {a}", file=sys.stderr)
                return 1
            bead_id = a
            i += 1

    if not bead_id:
        print("return-hold.sh: a bead id is required", file=sys.stderr)
        return 1
    if not reason:
        print("return-hold.sh: --reason is required (e.g. authorization)", file=sys.stderr)
        return 1
    if not actor:
        print("return-hold.sh: --actor is required", file=sys.stderr)
        return 1
    if reason.split(" ", 1)[0] not in ("fork", "authorization", "intent", "action"):
        print(
            "return-hold.sh: --reason must start with fork|authorization|intent|action "
            "(beads-standards § Human-gate template)",
            file=sys.stderr,
        )
        return 1

    marker = f"Gate-reason: {reason}"
    r = run_br(["show", "--json", bead_id])
    if r.returncode != 0 or not r.stdout.strip():
        print(f"return-hold.sh: could not read {bead_id} — hold uncertain, claim retained", file=sys.stderr)
        return 1
    try:
        data = json.loads(r.stdout)
        row = data[0] if isinstance(data, list) else data
        if not isinstance(row, dict):
            raise ValueError("not an object")
    except (ValueError, IndexError):
        print(f"return-hold.sh: could not parse {bead_id} — hold uncertain, claim retained", file=sys.stderr)
        return 1

    labels = row.get("labels") or []
    if "human-gate" not in labels or "refined" in labels:
        u = run_br(["update", bead_id, "--add-label", "human-gate", "--remove-label", "refined", "--actor", actor])
        if u.returncode != 0:
            print(
                f"return-hold.sh: could not label {bead_id} human-gate — hold uncertain, claim retained",
                file=sys.stderr,
            )
            return 1

    body = row.get("description") or ""
    if not any(line.startswith(marker) for line in body.splitlines()):
        tf = ""
        try:
            fd, tf = tempfile.mkstemp()
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(f"{marker} — returned by {actor}\n{body}\n")
            u2 = run_br(["update", bead_id, "--description-file", tf, "--actor", actor])
            if u2.returncode != 0:
                print(
                    f"return-hold.sh: could not record the marker on {bead_id} — hold uncertain, claim retained",
                    file=sys.stderr,
                )
                return 1
        except OSError:
            print("return-hold.sh: mktemp failed — hold uncertain, claim retained", file=sys.stderr)
            return 1
        finally:
            if tf:
                try:
                    os.unlink(tf)
                except OSError:
                    pass

    u3 = run_br(["update", bead_id, "--status", "open", "--assignee", "", "--priority", "1", "--actor", actor])
    if u3.returncode != 0:
        print(
            "return-hold.sh: hold applied but the claim could not be released — retry, never leave silently",
            file=sys.stderr,
        )
        return 1

    print(f"return-hold: {bead_id} held (human-gate + '{marker}'), claim released")
    return 0
