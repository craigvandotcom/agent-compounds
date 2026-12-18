"""Deterministic release state machine (`ac ship`, backing `ac-publish`)."""
import json
import os
import re
import subprocess
import sys

from ac_cli.core import repo_root, run_git
from ac_cli.push import cmd_push

_HELP_TEXT = """ac ship — run a project's `.claude/factory.json` ship block deterministically.

Usage:
  ac ship check
  ac ship prove   --route release|beta [--no-push]
  ac ship promote --route release|beta --sha <proven-sha> --targets <t1,t2|all|none> [--no-tag-push]
"""

_SEMVER_RE = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$")


def _parse_semver(s):
    """Return sortable tuple where prerelease sorts BELOW release (2.0.0-ws2 < 2.0.0)."""
    m = _SEMVER_RE.match((s or "").strip())
    if not m:
        return None
    major, minor, patch = int(m.group(1)), int(m.group(2)), int(m.group(3))
    pre = m.group(4)
    if pre is None:
        return (major, minor, patch, 1, ())
    pre_parts = tuple((0, int(p)) if p.isdigit() else (1, p) for p in pre.split("."))
    return (major, minor, patch, 0, pre_parts)


def _load_ship_block(root):
    fpath = os.path.join(root, ".claude", "factory.json")
    if not os.path.isfile(fpath):
        return None, f"NOT-GATED: missing {fpath}"
    try:
        with open(fpath, "r", encoding="utf-8", errors="replace") as f:
            data = json.load(f)
    except (OSError, ValueError) as exc:
        return None, f"NOT-GATED: cannot parse {fpath}: {exc}"
    ship = data.get("ship") if isinstance(data, dict) else None
    if not isinstance(ship, dict):
        return None, f"NOT-GATED: no 'ship' object in {fpath}"
    if not isinstance(ship.get("preflight"), list):
        return None, "NOT-GATED: ship.preflight must be an array"
    if not isinstance(ship.get("prove"), str) or not ship["prove"].strip():
        return None, "NOT-GATED: ship.prove must be a non-empty string (null prove is forbidden)"
    targets = ship.get("targets")
    if not isinstance(targets, list) or not all(
        isinstance(t, dict) and isinstance(t.get("name"), str) and t["name"] for t in targets
    ):
        return None, "NOT-GATED: ship.targets must be an array of objects with string 'name'"
    ver = ship.get("version")
    if ver is not None:
        if not isinstance(ver, dict) or not isinstance(ver.get("bump"), str) or not isinstance(ver.get("read"), str):
            return None, "NOT-GATED: ship.version must be null or {bump, read}"
    return ship, None


def _run_step(cmd, cwd, env, capture_stdout=False):
    return subprocess.run(
        ["bash", "-lc", cmd],
        cwd=cwd,
        env=env,
        stdout=subprocess.PIPE if capture_stdout else None,
        stderr=subprocess.PIPE if capture_stdout else None,
        text=True,
    )


def _latest_semver_tag(root):
    r = run_git(["tag", "-l", "v*"], cwd=root)
    if r.returncode != 0:
        return None, None
    best_sv = None
    best_tag = None
    for tag in r.stdout.splitlines():
        sv = _parse_semver(tag.strip())
        if sv is not None and (best_sv is None or sv > best_sv):
            best_sv = sv
            best_tag = tag.strip()
    return best_tag, best_sv


def _route_targets(ship, route):
    if route == "beta":
        return [t for t in ship["targets"] if t.get("beta") is True]
    return list(ship["targets"])


def _cmd_check(root):
    ship, err = _load_ship_block(root)
    if err:
        print(err, file=sys.stderr)
        return 2
    beta_targets = _route_targets(ship, "beta")
    routes = ["release", "beta"] if beta_targets else ["release"]
    print(f"OK: ship block valid — routes={','.join(routes)} targets={len(ship['targets'])}")
    return 0


def _cmd_prove(args, root):
    route = ""
    no_push = False
    i = 0
    while i < len(args):
        if args[i] == "--route":
            route = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif args[i] == "--no-push":
            no_push = True
            i += 1
        else:
            print(f"ac ship prove: unknown argument '{args[i]}'", file=sys.stderr)
            return 2
    if route not in ("release", "beta"):
        print("ac ship prove: --route release|beta is required", file=sys.stderr)
        return 2

    ship, err = _load_ship_block(root)
    if err:
        print(err, file=sys.stderr)
        return 2

    env = dict(os.environ, AC_PUBLISH_ROUTE=route)

    # 1. Preflight
    for idx, cmd in enumerate(ship["preflight"], 1):
        print(f"ac ship: preflight [{idx}/{len(ship['preflight'])}] {cmd}")
        r = _run_step(cmd, root, env)
        if r.returncode != 0:
            print(f"SHIP-REFUSED [preflight]: command failed (exit {r.returncode}): {cmd}", file=sys.stderr)
            return 1

    # 2. Version (release only)
    ver = ship.get("version")
    bumped = False
    if route == "release":
        if ver is None:
            print("SKIP (declared): version")
        else:
            rd = _run_step(ver["read"], root, env, capture_stdout=True)
            if rd.returncode != 0 or not rd.stdout.strip():
                print(f"SHIP-REFUSED [version.read]: failed (exit {rd.returncode})", file=sys.stderr)
                return 1
            cur_ver = rd.stdout.strip().splitlines()[-1].strip()
            cur_sv = _parse_semver(cur_ver)
            if cur_sv is None:
                print(f"SHIP-REFUSED [version.read]: '{cur_ver}' is not valid semver", file=sys.stderr)
                return 1
            latest_tag, latest_sv = _latest_semver_tag(root)
            if latest_sv is not None and cur_sv <= latest_sv:
                print(f"ac ship: version {cur_ver} <= latest tag {latest_tag}; running version.bump")
                bp = _run_step(ver["bump"], root, env)
                if bp.returncode != 0:
                    print(f"SHIP-REFUSED [version.bump]: failed (exit {bp.returncode})", file=sys.stderr)
                    return 1
                bumped = True
            else:
                print(f"ac ship: reusing version {cur_ver} (above latest tag {latest_tag or 'none'})")

    # Push bumped commit BEFORE prove so remote CI sees the exact bumped SHA
    if bumped and not no_push:
        print("ac ship: pushing bumped commit via ac push before prove")
        prc = cmd_push([])
        if prc != 0:
            print(f"SHIP-REFUSED [push-before-prove]: ac push failed (exit {prc})", file=sys.stderr)
            return 1

    # 3. Prove
    head_sha = run_git(["rev-parse", "HEAD"], cwd=root).stdout.strip()
    prove_cmd = f"{ship['prove']} --ref {head_sha}"
    print(f"ac ship: prove {prove_cmd}")
    pr = _run_step(prove_cmd, root, env, capture_stdout=True)
    if pr.stdout:
        sys.stdout.write(pr.stdout)
    if pr.stderr:
        sys.stderr.write(pr.stderr)
    if pr.returncode != 0:
        print(f"SHIP-REFUSED [prove]: failed (exit {pr.returncode})", file=sys.stderr)
        return 1
    out_lines = [ln.strip() for ln in (pr.stdout or "").splitlines() if ln.strip()]
    if not out_lines:
        print("SHIP-REFUSED [prove]: prove emitted no PROVEN SHA on stdout", file=sys.stderr)
        return 1
    proven_sha = out_lines[-1]
    targets = [t["name"] for t in _route_targets(ship, route)]
    print(f"PROVEN_SHA: {proven_sha}")
    print(f"ELIGIBLE_TARGETS: {','.join(targets) if targets else 'none'}")
    return 0


def _cmd_promote(args, root):
    route = ""
    sha = ""
    targets_arg = ""
    no_tag_push = False
    i = 0
    while i < len(args):
        if args[i] == "--route":
            route = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif args[i] == "--sha":
            sha = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif args[i] == "--targets":
            targets_arg = args[i + 1] if i + 1 < len(args) else ""
            i += 2
        elif args[i] == "--no-tag-push":
            no_tag_push = True
            i += 1
        else:
            print(f"ac ship promote: unknown argument '{args[i]}'", file=sys.stderr)
            return 2
    if route not in ("release", "beta") or not sha or not targets_arg:
        print("ac ship promote: --route, --sha, and --targets are required", file=sys.stderr)
        return 2

    ship, err = _load_ship_block(root)
    if err:
        print(err, file=sys.stderr)
        return 2

    eligible = _route_targets(ship, route)
    by_name = {t["name"]: t for t in eligible}
    if targets_arg == "none":
        picked = []
    elif targets_arg == "all":
        picked = eligible
    else:
        picked = []
        for name in [n.strip() for n in targets_arg.split(",") if n.strip()]:
            if name not in by_name:
                print(f"SHIP-REFUSED [targets]: '{name}' is not an eligible {route} target", file=sys.stderr)
                return 1
            picked.append(by_name[name])

    env = dict(os.environ, AC_PUBLISH_ROUTE=route)
    for t in picked:
        tname = t["name"]
        prom = t.get("promote")
        verf = t.get("verify")
        if prom is None:
            print(f"SKIP (declared): promote ({tname})")
        else:
            print(f"ac ship: promote {tname} @ {sha}")
            r = _run_step(f"{prom} {sha}", root, env)
            if r.returncode != 0:
                print(f"SHIP-REFUSED [promote]: {tname} failed (exit {r.returncode})", file=sys.stderr)
                return 1
        if verf is None:
            print(f"SKIP (declared): verify ({tname})")
        else:
            print(f"ac ship: verify {tname} @ {sha}")
            r = _run_step(f"{verf} {sha}", root, env)
            if r.returncode != 0:
                print(f"SHIP-REFUSED [verify]: {tname} failed (exit {r.returncode})", file=sys.stderr)
                return 1

    # Tag (release only, when version != null)
    ver = ship.get("version")
    if route == "release" and ver is not None:
        rd = _run_step(ver["read"], root, env, capture_stdout=True)
        if rd.returncode != 0 or not rd.stdout.strip():
            print("SHIP-REFUSED [tag]: version.read failed before tagging", file=sys.stderr)
            return 1
        vstr = rd.stdout.strip().splitlines()[-1].strip().lstrip("v")
        tag = f"v{vstr}"
        tg = run_git(["tag", tag, sha], cwd=root)
        if tg.returncode != 0:
            print(f"SHIP-REFUSED [tag]: git tag {tag} {sha} failed: {tg.stderr.strip()}", file=sys.stderr)
            return 1
        print(f"TAGGED: {tag} -> {sha}")
        if not no_tag_push:
            pt = run_git(["push", "origin", tag], cwd=root)
            if pt.returncode != 0:
                print(f"SHIP-REFUSED [tag-push]: git push origin {tag} failed: {pt.stderr.strip()}", file=sys.stderr)
                return 1
            print(f"PUSHED_TAG: {tag}")
    return 0


def cmd_ship(args):
    """CLI handler for `ac ship`."""
    if not args or args[0] in ("-h", "--help"):
        print(_HELP_TEXT.strip())
        return 0
    root = repo_root()
    if not root:
        print("NOT-GATED: ac ship must run inside a git repository", file=sys.stderr)
        return 2
    sub, rest = args[0], args[1:]
    if sub == "check":
        return _cmd_check(root)
    if sub == "prove":
        return _cmd_prove(rest, root)
    if sub == "promote":
        return _cmd_promote(rest, root)
    print(f"NOT-GATED: ac ship unknown subcommand '{sub}' (expected: check | prove | promote)", file=sys.stderr)
    return 2
