#!/usr/bin/env python3
"""The brain's one config file, read by every script.

Lives at <vault>/.claude/brain.conf as shell KEY="value" lines, so shell scripts
`source` it and Python reads it here. Unknown keys are kept; missing keys fall
back to DEFAULTS, so an old config keeps working after an upgrade adds a key.

  brain_config.py get KEY      print one value (empty line if unset)
  brain_config.py show         print every resolved value
  brain_config.py vault        print the vault root

The vault root is BRAIN_VAULT if set, else two levels above this file
(<vault>/.claude/scripts/brain_config.py), so nothing ever pins an absolute path.
"""
import os
import re
import sys

DEFAULTS = {
    # Your first name. It heads your turns in captures and is how the prompts address you.
    "BRAIN_OWNER": "Owner",
    # IANA timezone for dates in notes and for the schedulers.
    "BRAIN_TZ": "UTC",
    # GitHub owner the vault's origin must live under (gate check 14). Empty skips the check.
    "BRAIN_REMOTE_OWNER": "",
    # Pipe-separated strings the gate forbids in notes (check 6). Empty disables it.
    "BRAIN_BANNED_STRINGS": "",
    # Sections the nightly must write into the Daily note (check 19), pipe-separated.
    "BRAIN_REQUIRED_NIGHTLY_SECTIONS": "Distillation",
    # Where the morning brief goes: daily (the Daily note only) or telegram (also sent).
    "BRAIN_BRIEF_DELIVERY": "daily",
    # Opt-in modules.
    "BRAIN_MODULE_GMAIL": "0",
    "BRAIN_MODULE_TELEGRAM": "0",
    # Git branch the sync and jobs push to.
    "BRAIN_GIT_BRANCH": "main",
    # The claude CLI the scheduled jobs run.
    "CLAUDE_BIN": "claude",
}

_LINE = re.compile(r'^\s*(?:export\s+)?([A-Z][A-Z0-9_]*)=(.*)$')


def vault_root():
    env = os.environ.get("BRAIN_VAULT")
    if env:
        return os.path.abspath(os.path.expanduser(env))
    return os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))


def _unquote(v):
    v = v.strip()
    # Drop a trailing comment only when the value is unquoted.
    if v[:1] in "\"'" and v[-1:] == v[:1] and len(v) >= 2:
        return v[1:-1]
    return v.split(" #", 1)[0].strip()


def load(vault=None):
    cfg = dict(DEFAULTS)
    path = os.path.join(vault or vault_root(), ".claude", "brain.conf")
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                m = _LINE.match(line)
                if m:
                    cfg[m.group(1)] = _unquote(m.group(2))
    except OSError:
        pass
    # The environment wins, so a test or a one-off run can override any key.
    for k in list(cfg):
        if k in os.environ and k != "BRAIN_VAULT":
            cfg[k] = os.environ[k]
    return cfg


def get(key, vault=None):
    return load(vault).get(key, "")


def listed(key, vault=None):
    """A pipe-separated value as a list, empty items dropped."""
    return [s for s in get(key, vault).split("|") if s]


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "show"
    if cmd == "get" and len(sys.argv) > 2:
        print(get(sys.argv[2]))
    elif cmd == "vault":
        print(vault_root())
    elif cmd == "show":
        for k, v in sorted(load().items()):
            print(f'{k}="{v}"')
    else:
        print(__doc__.strip())
        sys.exit(2)
