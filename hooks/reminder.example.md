# Reminder layer file — format

A reminder layer is `<dir>/.agents/reminder.md`. `hooks/reminder-cascade.sh` reads one per
directory from `$HOME` down to the session folder and emits them outermost first, inside a
single `<reminder>` block, each headed by `# <label>` (`machine` for `$HOME`, otherwise the
directory name). Missing layers are skipped.

A layer file is plain lines: no tags, no heading, no frontmatter. One rule per line, short,
each worth its per-prompt cost. A rule belongs in the outermost layer that needs it; an inner
layer adds only what its level changes.

Example `.agents/reminder.md`:

```
Delegate: multi-file reads go to a subagent; keep the answer, not the dump.
Commit often: logical groups preferred, sooner ok, never late.
Text: clear, concise, simple.
```

Emitted for a session two levels below `$HOME`:

```
<reminder>
# machine
<lines of $HOME/.agents/reminder.md>
# work
<lines of $HOME/work/.agents/reminder.md>
</reminder>
```
