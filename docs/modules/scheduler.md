# Scheduler

`.claude/scripts/brain-schedule.sh` puts the nightly, the brief and the weekly on a clock. It is always installed.

```bash
bash .claude/scripts/brain-schedule.sh install                      # defaults
bash .claude/scripts/brain-schedule.sh install --nightly 01:30 --brief 06:45 --weekly Sun@19:00
bash .claude/scripts/brain-schedule.sh install --brief off
bash .claude/scripts/brain-schedule.sh status
bash .claude/scripts/brain-schedule.sh run nightly                  # once, now
bash .claude/scripts/brain-schedule.sh uninstall
```

Defaults: nightly 02:00, brief 07:00, weekly Sunday 18:00, in the machine's clock.

## Backends

- **macOS: launchd.** One LaunchAgent per job in `~/Library/LaunchAgents/com.living-brain.<vault>-<hash>.<job>.plist`. A calendar job missed while the Mac slept runs when it wakes, so a closed lid delays the nightly rather than skipping it. A Mac that is shut down all night still misses it.
- **Linux: cron.** Lines tagged `# living-brain <vault path>`, so reinstalling replaces them and never duplicates.

Use `--backend launchd|cron` to override.

**After changing time zones, launchd may keep the old one.** Observed on macOS 26: the background agent that schedules calendar jobs keeps the time zone it started with, so after a flight the nightly fires at the old zone's clock time (02:00 at home becomes 22:00 four zones west) until you log out or restart. To see what launchd actually registered:

```bash
/usr/bin/log show --last 10m --predicate 'eventMessage CONTAINS "living-brain"' | grep "Registered StartCalendarInterval"
```

## Running in one place

Schedule the jobs on exactly one machine. Two machines running the nightly distill the same queue twice and race each other's pushes. When moving to a server, run `uninstall` on the laptop.

## Sign-in for scheduled jobs

A scheduled job runs `claude -p` with no one at the keyboard, so it needs a login that does not expire overnight. The desktop app's sign-in does not carry over, and an interactive CLI login can lapse when its refresh fails. Use a long-lived token:

```bash
claude setup-token
```

Put the token in `~/.claude/claude.env` as `CLAUDE_CODE_OAUTH_TOKEN=...`, then `chmod 600 ~/.claude/claude.env`. Every job sources that file. Check it works with `brain-schedule.sh run nightly` before trusting the clock.

## Workspace trust

Claude Code ignores a project's `permissions.allow` until someone has accepted the folder's trust dialog in an interactive session, and a server never does. The jobs therefore pass their tool allowlist on the command line (`--allowedTools`), so a pass can run the gate on a vault nobody has opened. You will still see an "Ignoring permissions.allow entries" line in the log on an untrusted vault; it is harmless.

## The claude CLI under launchd and cron

Both start with a bare `PATH`. The jobs add the usual install locations (`/usr/local/bin`, `/opt/homebrew/bin`, `~/.local/bin`, `~/.npm-global/bin`). If `claude` lives elsewhere, set `CLAUDE_BIN` in `.claude/brain.conf` to its absolute path. A missing CLI is reported in `.claude/logs/brain-<job>.log` (and to Telegram if that module is on), never skipped silently.

## Exit codes

Every job ends through one path, which writes `=== <job> done rc=N sync=S` to its log and exits with `N`:

| Exit | Meaning | Stamp (`Agent/.last-distill`, `Agent/.last-brief`) |
|---|---|---|
| 0 | Processed, committed, and pushed (or there is no `origin`: `sync=local`) | advanced |
| 1 | The pass failed (the CLI's own code, such as 127 or a timeout, is logged as `pass=N`), its commit was refused by the gate or by git, the pull left a rebase or conflict unfinished, another job held the lock for too long (`sync=skipped`), or the job was stopped by a signal | unchanged, on disk and in the index |
| 3 | Processed and committed on this machine, but the push to `origin` failed (`sync=failed`). A pull that failed earlier in the run does not count once the push works. | advanced; the commit goes up with the next sync that works |

Each failure also writes an `ALERT:` line naming the fix (and sends it to Telegram if that module is on). `brain-schedule.sh run <job>` prints `OK`, `OK on this machine, but NOT synced`, or `FAILED` with those alerts, and exits with the job's code.

## Missed runs

launchd runs a calendar job missed while the Mac slept once it wakes; cron skips it. Either way nothing is lost: captures stay queued until a nightly reads them, and the nightly reads mail since the last stamp that was committed. `brain-doctor.sh` warns when the last successful nightly is more than a day old while jobs are scheduled.

## Logs

`.claude/logs/brain-<job>.log` for each pass, `.claude/logs/launchd-<job>.log` for launchd's own output, and `.claude/logs/brain-sync.status` for the outcome of the last sync. `status` prints the last completed run of each job and the run stamps; `brain-doctor.sh` reads all of it.
