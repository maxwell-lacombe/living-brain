# Architecture

## Layout of a vault

```
<vault>/
  CLAUDE.md              structure contract, loaded into every session
  Home.md                front door for a human in Obsidian
  Agent/                 soul, user, identity (behavior); distill, brief, weekly,
                         fastpath, capture (the loop); ledgers (triggers, questions,
                         question-bank, corrections, retired, capabilities, tags,
                         vocabulary, session-signals)
  MOCs/<you>.md          the live picture: "Right now", rewritten never appended
  MOCs/Todo.md           next actions
  People/ Companies/ Projects/ Decisions/ Meetings/ Knowledge/ Analysis/
  Daily/                 one note per day; Daily/_capture/ holds raw captures
  Templates/ Attachments/
  .claude/
    brain.conf           the one config file
    settings.json        project hooks and permissions
    hooks/brain-capture.sh
    scripts/             gate, packs, router, sync, jobs/, modules
    logs/ tmp/           per machine, never committed
  .githooks/pre-commit   runs the gate
```

Files go in the folder that matches their **type**, never their topic. MOCs assemble topics. See `CLAUDE.md` in a vault for the full contract.

## Who reads what

| File | Read by | When |
|---|---|---|
| `CLAUDE.md` + `Agent/soul.md`, `user.md`, `identity.md` | Claude Code (imports) | Every session |
| `MOCs/<you>.md` Right now, `MOCs/Todo.md`, deadlines tables, queue | `brain-pack.py --core` (SessionStart hook) | Every session start |
| Hub notes and their links | `brain-pack.py --hook` (UserPromptSubmit) | When a prompt names a topic |
| `Daily/_capture/*.md` | `Agent/distill.md` | Nightly |
| `Agent/triggers.md` | distill (matches), brief (delivers), any session (live) | Nightly, morning, live |
| `Agent/corrections.md`, `Agent/session-signals.md` | `Agent/weekly.md` | Weekly |
| `Agent/retired.md`, `Agent/capabilities.md`, `Agent/tags.md` | `brain-verify.sh` | Every commit |
| `.claude/scripts/model-routes` | `brain_models.py` (jobs, gate check 21) | Every job |
| `.claude/kit-defaults/model-routes` | `install.sh --upgrade` (to tell your edits from an old default) | Every upgrade |
| `.claude/logs/brain-sync.status` | `brain-doctor.sh` | Every sync |

## Hooks

Installed in the vault's `.claude/settings.json`:

| Event | Runs |
|---|---|
| SessionStart | `brain-sync.sh pull`, then `brain-pack.py --core` |
| UserPromptSubmit | `brain-pack.py --hook` (data only, never instructions) |
| SessionEnd | `brain-capture.sh` and `brain-sync.sh push` (async) |
| PreCompact | `brain-capture.sh` |

With `--global-capture`, SessionEnd and PreCompact capture move to `~/.claude/settings.json` with an absolute path, so sessions in any folder are captured. The scheduled jobs set `BRAIN_NO_CAPTURE=1`, so the brain never captures its own passes.

## Jobs

`.claude/scripts/jobs/{nightly,brief,weekly}.sh` share `brain-job.sh`: a mkdir lock, `brain-sync.sh pull`, mail prefetch (Gmail module), the model call with arguments from `model-routes`, a mechanical stamp (`Agent/.last-distill`, `Agent/.last-brief`) that is put back if the gate refuses the commit, commit through the gate, push. A run exits 0 (done), 1 (failed, stamps unchanged) or 3 (done here, not synced); see [the scheduler doc](modules/scheduler.md#exit-codes). The model does only the part that needs judgment. Logs go to `.claude/logs/brain-<job>.log`.

Run them by hand with `brain-schedule.sh run <job>`, or put them on a clock with `brain-schedule.sh install` (launchd on macOS, cron on Linux).

## Sync

`brain-sync.sh` pulls with `--rebase --autostash` and aborts any rebase it cannot finish, so the worst case is "not synced yet", never a half-done rebase that later syncs commit conflict markers over. With no `origin` remote it commits locally and stops. A failed pull, push or commit exits non-zero, which the jobs turn into an alert and exit 3. A pull whose autostash cannot be put back leaves conflicts; the job checks for that after the pull and stops before the pass. The git calls whose messages are read run with `LANGUAGE=en`, so a translated git is classified the same way. Run the jobs on one machine only.

## Claude Code memory in the vault (optional)

If you want Claude Code's auto-memory to live in the vault (visible and versioned), symlink the harness memory folder to `Agent/memory/`. Gate check 7c then requires every memory file to be indexed in `Agent/memory/MEMORY.md`, because an unindexed memory never loads.

## Upgrades

`install.sh --upgrade <vault>` replaces the kit's code in `.claude/scripts/` and `.claude/hooks/`. Everything else is yours after install and is never overwritten; the upgrade lists prompts that differ from the kit so you can merge by hand. `model-routes` is configuration, not code: the kit's copy is recorded at `.claude/kit-defaults/model-routes`, an unedited `model-routes` takes new defaults, and an edited one is kept, with the `diff` command printed when the defaults changed.

An install that stops partway (an error, Ctrl-C, a failed gate) removes what it wrote, so a plain retry works. If the machine itself dies mid-install, a marker in `.claude/tmp` makes the retry say the folder holds an incomplete install, with the command to clear it, instead of deleting anything.

`bash .claude/scripts/brain-doctor.sh` checks the install, the capture hook, the scheduler and job login, the last successful nightly, the capture queue, git and sync, and the gate, and prints counts and dates only.
