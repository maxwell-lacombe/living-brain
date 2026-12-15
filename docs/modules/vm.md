# Running the jobs on a server

A laptop that is shut all night skips the nightly. A small always-on Linux box fixes that. The vault stays in your private git repo; the server clones it, runs the jobs, and pushes. Your laptop pulls at each session start.

## Size

Claude Code is a Node process and the model runs on Anthropic's servers, so the box only needs Node plus file I/O. 1 to 2 GB of RAM with swap is enough. Any provider works (a small instance on AWS, Azure, GCP, Hetzner, DigitalOcean).

## Setup

1. Create an Ubuntu or Debian instance and SSH in as a normal user with sudo.
2. Copy `.claude/scripts/vm-bootstrap.sh` from your vault to the server and run it with your vault's SSH clone URL:

   ```bash
   bash vm-bootstrap.sh git@github.com:<you>/<your-vault>.git
   ```

   It adds swap, installs git, python3, jq, cron, Node 22 and Claude Code, makes an SSH key and waits while you add it as a **deploy key with write access** on the vault repo, clones the vault, turns session upload and remote control off in `~/.claude/settings.json`, and installs the cron schedule.
3. Authenticate Claude Code for headless use:

   ```bash
   claude setup-token
   ```

   Put the token in `~/.claude/claude.env` as `CLAUDE_CODE_OAUTH_TOKEN=...` and `chmod 600` it. The jobs source it; it never enters the repo.
4. Fill in `~/.claude/gmail.env` and `~/.claude/telegram.env` if you enabled those modules.
5. On your laptop, stop its schedule: `bash .claude/scripts/brain-schedule.sh uninstall`.
6. Test: `bash ~/<your-vault>/.claude/scripts/brain-schedule.sh run nightly`, then read `.claude/logs/brain-nightly.log`.

## Timezone

Cron fires in the system timezone. If you travel, the nightly can write an IANA zone name to `Agent/.timezone`, and `vm-tz.sh` (scheduled by the bootstrap) validates it and sets the system clock, so the brief keeps arriving at 07:00 where you are. It needs passwordless sudo for `timedatectl`; without it, it logs the refusal and changes nothing.

## What the server must not have

No MCP connectors, no session upload, no remote control. The jobs need none of them, and a box with nothing attached has nothing extra to reach if it is compromised.
