---
name: ac-publish
description: 'The ship spine — runs a project''s `.claude/factory.json` ship block: preflight, version, prove, human authorize, promote, verify, tag; `beta` route for test builds. Triggers: "ac2 publish", "ship the ac2 batch", "release this batch", "ship to testflight", "submit for review", "prove this commit" — run by the operator once a batch is ready to ship. NOT the commands themselves: the project owns them, bound by ship-contract.'
---

# ac-publish — run the project's ship block

Stack-free: the project declares every command under `ship` in `.claude/factory.json`; this skill
runs them in order and owns none of the mechanics. Rules each command holds:
`references/ship-contract.md`. Onboarding: `references/distribution.template.md`. Schema:
`templates/factory.json`.

| | |
| --- | --- |
| **Input** | A closed batch on the committed tree; the project's `ship` block |
| **Output** | A promoted and verified build at a PROVEN SHA, tagged on release — or a refusal and no ship |
| **Verification** | The block's own `prove` and `verify`; `scripts/needs-device-gate.sh` (apps declare it in preflight) |

## Run start — check the block

```bash
python3 skills/_tools/ac ship check
```

Non-zero, or no `ship` block: `NOT-GATED` — refuse, ship nothing. A `null` `version`, `promote` or
`verify` logs `SKIP (declared): <step>` and the run continues. A `null` `prove` is `NOT-GATED`: a
gate that cannot verify never reads as a pass.

## Route

Ask `release` or `beta`; offer `beta` only when `ac ship check` lists `beta`. `beta` runs only
the targets declared `"beta": true`, bumps no version and tags nothing.

## Ship, in this order

1. **Preflight + Version + Prove:** run `python3 skills/_tools/ac ship prove --route <release|beta>` — executes `ship.preflight[]` with `AC_PUBLISH_ROUTE=<route>`, checks semver (`2.0.0-ws2 < 2.0.0`) and bumps once if needed, pushes the bumped commit via `ac push` before proving, and runs `ship.prove --ref <HEAD>`, printing `PROVEN_SHA: <sha>` and `ELIGIBLE_TARGETS`. Any non-zero stops the ship.
2. **Authorize:** one `AskUserQuestion` listing `ELIGIBLE_TARGETS` (none: confirm the tag); the human picks which run. Unattended: stop and leave the ship on the docket (`ac-human`).
3. **Promote + Verify + Tag:** run `python3 skills/_tools/ac ship promote --route <route> --sha <PROVEN_SHA> --targets <t1,t2|all|none>` — runs each picked target's `promote` then `verify`, and on `release` tags `v<version.read>` at `<PROVEN_SHA>` and pushes the tag. Any non-zero stops before tagging.

Out of scope: the commands behind each step (the project's), QA selection (the verification-gate
class table in `skills/ac-pipeline/references/`), inbound triage.

Next: /ac-land
