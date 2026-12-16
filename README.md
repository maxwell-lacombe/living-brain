# living-brain

A second brain that maintains itself. An Obsidian vault plus the machinery that lets Claude Code keep it true: every session is captured, a nightly pass turns the day into typed and linked notes, a deterministic gate refuses any commit that breaks the graph, and every new session starts by loading what the brain already knows.

Most personal knowledge bases fail the same way. Writing is cheap, keeping it true is expensive, and nothing tells you when it has quietly turned into an archive. living-brain treats maintenance as the product.

## The loop

| Stage | What runs | When |
|---|---|---|
| **Capture** | `.claude/hooks/brain-capture.sh` saves the session verbatim into `Daily/_capture/`, credentials redacted. No model involved. | Every session end |
| **Retrieve** | `brain-pack.py` puts a core card (where you are, what is due, the queue) in front of every session, and a topic pack whenever your message names a known topic. | Every session start and prompt |
| **Consolidate** | `Agent/distill.md`: captures become People, Projects, Decisions and Knowledge notes, links, triggers and questions. | Nightly |
| **Report** | `Agent/brief.md`: what changed, what is due, what needs you. | Morning |
| **Synthesize** | `Agent/weekly.md`: merges fragments, proposes links, reviews decisions that are due, re-verifies the stalest notes, mines the error log. | Weekly |
| **Enforce** | `brain-verify.sh`: 22 checks on every commit. Broken links, orphans, duplicate names, missing provenance, leaked credentials, stale rules, claims the code no longer supports. | Every commit |

## What makes it different

- **It checks its own claims.** `Agent/retired.md` lists phrasings that used to be true, and the gate fails if any survives anywhere. `Agent/capabilities.md` pairs each claim about what the system can do with a shell command that proves it, and the gate runs them all.
- **Commitments are conditions, not reminders.** `Agent/triggers.md` stores "when X happens, do Y" as testable conditions (location, date, person, state, topic, habit), matched nightly and live in conversation.
- **Provenance on every note.** `source_grade` (stated, observed, inferred, external) and `verified` dates, so a stale number is distinguishable from a durable principle.
- **Red lines live in code.** Gmail is opened read-only by the IMAP server, not by a promise. The Telegram sender has no recipient argument. A rule a model could talk itself out of is not a rule.
- **You own it.** Plain Markdown in a git repo under your account. No service to shut down, no memory locked in someone else's product.

## Quickstart

Requirements: macOS or Linux, [Claude Code](https://claude.com/claude-code), git, python 3.9+, jq. [Obsidian](https://obsidian.md) to read the vault (optional; it is just Markdown).

```bash
git clone https://github.com/maxwell-lacombe/living-brain.git
cd living-brain
./install.sh ~/brain --owner Alex --schedule
```

If something is missing, the installer names it with the command that installs it, before it writes anything.

Then:

```bash
cd ~/brain && claude
```

Work as usual. Every session in the vault is captured when it ends. The nightly turns captures into notes; run it once by hand to see it work:

```bash
bash .claude/scripts/brain-schedule.sh run nightly
```

It prints `nightly: OK`, or `FAILED` with the reason and the fix. Then check the whole setup in one command:

```bash
bash .claude/scripts/brain-doctor.sh
```

It reports the install, capture hook, scheduler, last successful nightly, pending captures, git sync and the integrity gate, each with a fix when something is wrong, and never prints the contents of your notes.

Scheduled jobs need a login that survives the night. Run `claude setup-token` and put the token in `~/.claude/claude.env` as `CLAUDE_CODE_OAUTH_TOKEN=...` (`chmod 600`). The desktop app's sign-in does not carry over to launchd or cron. See [docs/modules/scheduler.md](docs/modules/scheduler.md).

Push the vault to a **private** repo you own. It will hold your life. Create an empty private repository, then in the vault:

```bash
git remote add origin <your-private-repo-url>
bash .claude/scripts/brain-sync.sh push
```

From then on every session pulls when it starts and pushes when it ends.

### Install options

| Option | Does |
|---|---|
| `--owner NAME` | Your first name. Heads your turns in captures; the prompts address you by it. |
| `--tz ZONE` | IANA timezone (defaults to this machine's). |
| `--global-capture` | Capture every Claude Code session on this machine, not only sessions opened in the vault. Edits `~/.claude/settings.json` after a timestamped backup. |
| `--schedule` | Put nightly (02:00), brief (07:00) and weekly (Sun 18:00) on this machine's clock: launchd on macOS, cron on Linux. |
| `--gmail` | Read-only Gmail module. See [docs/modules/gmail.md](docs/modules/gmail.md). |
| `--telegram` | Send-to-yourself Telegram module, for the brief and alerts. See [docs/modules/telegram.md](docs/modules/telegram.md). |
| `--remote-owner GH` | The GitHub owner your vault must live under. The gate fails a push to any other account. |

Upgrading the machinery never touches your notes, ledgers, prompts or config:

```bash
./install.sh --upgrade ~/brain
```

It lists any prompt that differs from the new kit version so you can merge by hand. `model-routes` counts as config: if you edited it, it is kept, and when the kit's defaults change the upgrade prints the `diff` command to review them (the kit's copy lives at `.claude/kit-defaults/model-routes`). If you never edited it, it takes the new defaults.

## Configuration

One file, `<vault>/.claude/brain.conf`, read by every script. Environment variables override it.

| Key | Default | Meaning |
|---|---|---|
| `BRAIN_OWNER` | set at install | Your first name |
| `BRAIN_TZ` | set at install | Timezone for dates and jobs |
| `BRAIN_REMOTE_OWNER` | empty | GitHub owner the remote must be under (gate check 14) |
| `BRAIN_BANNED_STRINGS` | empty | Pipe-separated strings the gate forbids in notes (check 6) |
| `BRAIN_REQUIRED_NIGHTLY_SECTIONS` | `Distillation` | Sections the nightly must write into the Daily note (check 19) |
| `BRAIN_BRIEF_DELIVERY` | `daily` | `daily` writes the brief into the Daily note; `telegram` also sends it |
| `BRAIN_MODULE_GMAIL`, `BRAIN_MODULE_TELEGRAM` | `0` | Modules |
| `CLAUDE_BIN` | `claude` | The CLI the scheduled jobs run |

Which model each job uses lives in `.claude/scripts/model-routes`, one table. The gate fails a model named anywhere else.

Scheduled jobs exit 0 when done, 1 when the pass failed or was refused (the run stamps stay where they were), and 3 when the work is committed on this machine but could not reach `origin`. See [docs/modules/scheduler.md](docs/modules/scheduler.md#exit-codes).

## What it cannot do

- **It does not run while your machine is off.** launchd catches up on wake, but a laptop that is shut all night skips that night. For always-on, run the jobs on a small server: [docs/modules/vm.md](docs/modules/vm.md).
- **It does not send email, ever.** No send, no draft, no label. The only outbound channel is Telegram to your own chat.
- **It does not capture anything but Claude Code sessions** out of the box. Meetings, voice notes and messages need your own ingest; captures are plain Markdown, so anything that writes the capture format joins the queue.
- **The nightly costs model usage.** Every night, on your Claude plan or API key. The route table decides how much.
- **It is opinionated.** Type-first folders, a gate that refuses commits, provenance fields. If that is too much structure, this is not your tool.

## Privacy model

Your vault, your captures and the scripts' credentials live on your machine and in your repo: **machine-scoped**. Anything attached to your Claude account (connectors, chat history, published artifacts, cloud routines) is **account-scoped** and visible to anyone who shares that account. The kit keeps personal data on the machine side of that line: mail is read with credentials in `~/.claude/gmail.env`, not a connector, and the VM setup turns session upload off. See [docs/principles.md](docs/principles.md).

## Docs

- [Architecture](docs/architecture.md): every file and what reads it
- [Principles](docs/principles.md): why the rules are what they are
- Modules: [scheduler](docs/modules/scheduler.md), [VM](docs/modules/vm.md), [Gmail](docs/modules/gmail.md), [Telegram](docs/modules/telegram.md)

## Tests

```bash
bash tests/run.sh
```

Installs throwaway vaults and checks the gate (clean on a new vault, failing on each planted defect), the hook and pack selftests, upgrade safety with customized config, interrupted installs, global capture in a sandboxed home, all three jobs end to end with a fake `claude` against local bare git remotes (reachable, unreachable, rejecting, empty), capture duplicate prevention, the doctor, and the scheduler with a sandboxed crontab. No network, no model calls.

## License

MIT. See [LICENSE](LICENSE).
