#!/usr/bin/env python3
"""brain_models.py: which Claude model each brain job runs on, decided in one table.

WHY THIS EXISTS
---------------
Left alone, every scheduled job runs on whatever model the installed Claude Code
defaults to, which is not a choice anyone made and changes when the client
upgrades. Choices scattered across scripts and env files drift: one job ends up
pinned to a model a generation old while another silently floats. Nothing makes
a stale choice visible.

Scheduled jobs draw on the same subscription as your own interactive sessions,
and Claude Code keeps separate Opus and Sonnet limits, so the model a job runs
on decides which quota it spends.

So the table at .claude/scripts/model-routes decides, and nothing else may name
a model. The `check` command (run by the verify gate) fails on a hardcoded model
ID, a script that runs `claude -p` without asking the router, a typo, a legacy
model as a route's primary, or Fable anywhere.

FAILS OPEN
----------
If the table is missing or unreadable, `args` prints nothing and the job runs on
the CLI default, exactly as it did before this file existed. A router that can
stop the nightly is worse than no router. Python callers get None and fall back
the same way.

VERSION AWARE
-------------
The API refuses some models from an old client: "Claude Code <old> does not
support this model; version <new> or newer is required". A route whose model needs a newer Claude Code than this machine has
runs on its fallback and says so on stderr, rather than sending every turn a
request the server will refuse.

  brain_models.py args <job>         flags for `claude -p`
  brain_models.py get <job> <field>  model | effort | fallback | via
  brain_models.py list               every route, resolved for this machine
  brain_models.py check              offline validation (gate check 21)
  brain_models.py doctor [job ...]   one live call per route, on this machine
  brain_models.py usage [--days N]   tokens and API-rate cost by job, from local transcripts
  brain_models.py alerts [--hours N] jobs that ran on their fallback model (the brief prints these)
  brain_models.py sync-agents        write agent frontmatter models from the table

Stdlib only. The model rows in model-routes are seed data: prices and IDs go
stale, so update them from Anthropic's published pricing and model list.
"""

import collections
import glob
import json
import os
import re
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
VAULT = os.path.abspath(os.environ.get("BRAIN_VAULT") or os.path.join(HERE, "..", ".."))
CLAUDE = os.environ.get("CLAUDE_BIN") or "claude"
TABLE = os.environ.get("BRAIN_MODEL_ROUTES", os.path.join(HERE, "model-routes"))
EFFORTS = ("low", "medium", "high", "xhigh", "max")
VIAS = ("cli", "agent")

# Any string that names a model. Used to find hardcodes, so it is deliberately
# broad: a version digit after the family is what separates an ID from prose.
MODEL_ID = re.compile(r"claude-(?:fable|mythos|opus|sonnet|haiku)-\d")

# How `usage` tells jobs apart: a phrase from each job's opening prompt. Headless
# sessions carry no other label. `check` confirms each phrase still appears in the
# script that sends it, so editing a prompt cannot silently break attribution.
SIGNATURES = {
    "nightly": ("jobs/nightly.sh", "Run the nightly distillation. Read Agent/distill.md"),
    "brief": ("jobs/brief.sh", "Compose the morning brief. Read Agent/brief.md"),
    "weekly": ("jobs/weekly.sh", "Run the weekly synthesis. Read Agent/weekly.md"),
}


def warn(msg):
    print(f"brain_models: {msg}", file=sys.stderr)


def _version(s):
    m = re.search(r"(\d+)\.(\d+)\.(\d+)", s or "")
    return tuple(int(x) for x in m.groups()) if m else None


def load(path=None):
    """Parse the table. Returns (models, routes, errors); never raises."""
    models, routes, errors = {}, {}, []
    path = path or TABLE
    try:
        lines = open(path).read().splitlines()
    except OSError as e:
        return models, routes, [f"cannot read {path}: {e}"]
    for n, raw in enumerate(lines, 1):
        f = raw.split("#", 1)[0].split()
        if not f:
            continue
        where = f"model-routes:{n}"
        if f[0] == "model":
            if len(f) != 7:
                errors.append(f"{where}: a model row has 7 fields, this has {len(f)}")
                continue
            _, mid, pin, pout, pread, min_cli, status = f
            try:
                prices = tuple(float(x) for x in (pin, pout, pread))
            except ValueError:
                errors.append(f"{where}: {mid} prices are not numbers")
                continue
            if status not in ("current", "legacy"):
                errors.append(f"{where}: {mid} status must be current or legacy, not {status}")
            if min_cli != "-" and not _version(min_cli):
                errors.append(f"{where}: {mid} min_cli must be a version or -, not {min_cli}")
            if mid in models:
                errors.append(f"{where}: {mid} is listed twice")
            models[mid] = {"in": prices[0], "out": prices[1], "read": prices[2],
                           "min_cli": _version(min_cli), "status": status}
        elif f[0] == "route":
            if len(f) != 6:
                errors.append(f"{where}: a route row has 6 fields, this has {len(f)}")
                continue
            _, job, via, model, effort, fallback = f
            if job in routes:
                errors.append(f"{where}: job {job} is routed twice")
            if via not in VIAS:
                errors.append(f"{where}: {job} via must be one of {', '.join(VIAS)}")
            if effort != "-" and effort not in EFFORTS:
                errors.append(f"{where}: {job} effort must be one of {', '.join(EFFORTS)} or -")
            routes[job] = {"job": job, "via": via, "model": model,
                           "effort": None if effort == "-" else effort,
                           "fallback": [] if fallback == "-" else fallback.split(","),
                           "line": n}
        else:
            errors.append(f"{where}: rows start with model or route, not {f[0]}")
    return models, routes, errors


_cli = []


def cli_version():
    """This machine's Claude Code version as a tuple, or None if it cannot tell."""
    if not _cli:
        try:
            out = subprocess.run([CLAUDE, "--version"], capture_output=True,
                                 text=True, timeout=30).stdout
            _cli.append(_version(out))
        except Exception:
            _cli.append(None)
    return _cli[0]


def route(job, quiet=False):
    """The route for a job, resolved for this machine, or None if the table cannot answer.

    None means: run the way you ran before the router existed. Callers treat it
    exactly like an unset model.
    """
    models, routes, _ = load()
    r = routes.get(job)
    if not r or r["model"] not in models:
        if not quiet:
            warn(f"no usable route for '{job}'; running on the default model")
        return None
    chain = [m for m in [r["model"]] + r["fallback"] if m in models]
    if r["via"] == "cli":
        have = cli_version()
        if have:
            runnable = [m for m in chain if not models[m]["min_cli"] or have >= models[m]["min_cli"]]
            if runnable and runnable[0] != r["model"] and not quiet:
                need = ".".join(map(str, models[r["model"]]["min_cli"]))
                warn(f"{job}: {r['model']} needs Claude Code {need}, this is "
                     f"{'.'.join(map(str, have))}; running {runnable[0]}")
            chain = runnable or chain
    return {"job": job, "via": r["via"], "model": chain[0], "wanted": r["model"],
            "effort": r["effort"], "fallback": chain[1:]}


def cli_args(job, quiet=False):
    r = route(job, quiet=quiet)
    if not r:
        return []
    out = ["--model", r["model"]]
    if r["effort"]:
        out += ["--effort", r["effort"]]
    if r["fallback"]:
        out += ["--fallback-model", ",".join(r["fallback"])]
    return out


# ---------------------------------------------------------------- check

def _code_files():
    """Every file that can run a model: scripts, hooks, git hooks."""
    for root in (".claude/scripts", ".claude/hooks"):
        for dirpath, dirs, files in os.walk(os.path.join(VAULT, root)):
            dirs[:] = [d for d in dirs if d != "__pycache__"]
            for name in files:
                if name == "model-routes" or name.endswith((".pyc", ".plist", ".example", ".md")):
                    continue
                yield os.path.join(dirpath, name)


def _runs_claude(path, text):
    """True if this file executes `claude -p`, ignoring prose that mentions it."""
    if path.endswith(".py"):
        return bool(re.search(r"""\[\s*["']claude["']\s*,\s*["']-p["']""", text))
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("#"):
            continue
        if re.search(r"(^|[\s;|&(`])claude\s+-p\b", s):
            return True
    return False


def _frontmatter(path):
    try:
        text = open(path).read()
    except OSError:
        return None, ""
    m = re.match(r"---\n(.*?)\n---\n", text, re.S)
    return (m.group(1) if m else None), text


def check():
    """Every way the table and the code it governs can disagree. Returns problem strings."""
    models, routes, problems = load()
    for job, r in routes.items():
        for m in [r["model"]] + r["fallback"]:
            if m not in models:
                problems.append(f"route {job}: unknown model {m} (list it as a model row first)")
            elif re.match(r"claude-(fable|mythos)-", m):
                problems.append(f"route {job}: {m} is Fable-tier, which `claude -p` bills to "
                                f"usage credits without asking; no route may use it")
        if r["model"] in models and models[r["model"]]["status"] != "current":
            problems.append(f"route {job}: {r['model']} is legacy; a route's model must be current")
        if r["model"] in r["fallback"]:
            problems.append(f"route {job}: falls back to itself")

    asked = set()
    for path in _code_files():
        rel = os.path.relpath(path, VAULT)
        if rel == ".claude/scripts/brain_models.py":
            continue
        try:
            text = open(path, errors="replace").read()
        except OSError:
            continue
        for n, line in enumerate(text.splitlines(), 1):
            if MODEL_ID.search(line):
                problems.append(f"{rel}:{n}: names a model; route it through model-routes")
        asked.update(re.findall(r"brain_models\.py\"?\s+args\s+([\w:.-]+)", text))
        asked.update(re.findall(r"""brain_models\.(?:route|cli_args)\(\s*["']([\w:.-]+)["']""", text))
        if _runs_claude(path, text) and "brain_models" not in text:
            problems.append(f"{rel}: runs `claude -p` without asking brain_models.py for a model")
    for job in sorted(asked - set(routes)):
        problems.append(f"a script asks for job '{job}', which model-routes does not route")

    for job, (script, phrase) in SIGNATURES.items():
        spath = os.path.join(HERE, script)
        if not os.path.exists(spath):
            continue  # the scheduler module is optional; nothing to attribute yet
        if phrase not in open(spath).read():
            problems.append(f"usage signature for {job} ('{phrase}') no longer appears in {script}")

    agent_routes = {j.split(":", 1)[1]: r for j, r in routes.items() if r["via"] == "agent"}
    for path in sorted(glob.glob(os.path.join(VAULT, "Agent/agents/*.md"))):
        name = os.path.basename(path)[:-3]
        fm, _ = _frontmatter(path)
        have = re.search(r"^model:\s*(\S+)", fm or "", re.M)
        r = agent_routes.get(name)
        if r is None:
            if have and MODEL_ID.search(have.group(1)):
                problems.append(f"Agent/agents/{name}.md pins {have.group(1)} with no "
                                f"route agent:{name}; add one")
            continue
        if not have or have.group(1) != r["model"]:
            problems.append(f"Agent/agents/{name}.md model is "
                            f"{have.group(1) if have else 'unset'}, table says {r['model']}; "
                            f"run brain_models.py sync-agents")
    for name in agent_routes:
        if not os.path.exists(os.path.join(VAULT, f"Agent/agents/{name}.md")):
            problems.append(f"route agent:{name} has no Agent/agents/{name}.md")
    return problems


# ---------------------------------------------------------------- sync-agents

def sync_agents():
    _, routes, _ = load()
    changed = 0
    for job, r in routes.items():
        if r["via"] != "agent":
            continue
        path = os.path.join(VAULT, "Agent/agents", job.split(":", 1)[1] + ".md")
        fm, text = _frontmatter(path)
        if fm is None:
            warn(f"{path} has no frontmatter; skipped")
            continue
        new = fm
        for key, val in (("model", r["model"]), ("effort", r["effort"])):
            if val is None:
                new = re.sub(rf"^{key}:.*\n?", "", new, flags=re.M).rstrip("\n")
            elif re.search(rf"^{key}:", new, re.M):
                new = re.sub(rf"^{key}:.*$", f"{key}: {val}", new, flags=re.M)
            else:
                new += f"\n{key}: {val}"
        if new != fm:
            with open(path, "w") as out:
                out.write(text.replace(fm, new, 1))
            print(f"updated {os.path.relpath(path, VAULT)}: model {r['model']}"
                  + (f", effort {r['effort']}" if r["effort"] else ""))
            changed += 1
    if not changed:
        print("agents already match the table")


# ---------------------------------------------------------------- doctor

def _oauth_env():
    """The child env for a live call. Reads the token the way the jobs do, never prints it."""
    env = dict(os.environ)
    if env.get("CLAUDE_CODE_OAUTH_TOKEN") or env.get("ANTHROPIC_API_KEY"):
        return env
    try:
        for line in open(os.path.expanduser("~/.claude/claude.env")):
            m = re.match(r"^\s*(?:export\s+)?CLAUDE_CODE_OAUTH_TOKEN=[\"']?([^\"'\n]+)", line)
            if m:
                env["CLAUDE_CODE_OAUTH_TOKEN"] = m.group(1)
    except OSError:
        pass
    return env


def _probe_cli(r):
    cmd = [CLAUDE, "-p", "Reply with the single word ok.", "--output-format", "json"] + cli_args(r["job"], quiet=True)
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=240, cwd=tempfile.gettempdir(),
                           stdin=subprocess.DEVNULL, env=_oauth_env())
        d = json.loads(p.stdout or "{}")
    except FileNotFoundError:
        return False, "the claude CLI is not on PATH here"
    except Exception as e:
        return False, f"{type(e).__name__}: {str(e)[:120]}"
    served = [m for m in (d.get("modelUsage") or {}) if not m.startswith("claude-haiku-4-5")] \
        or list(d.get("modelUsage") or {})
    if d.get("is_error"):
        return False, (d.get("result") or "error")[:160]
    ok = any(m.startswith(r["model"]) for m in served)
    cost = d.get("total_cost_usd") or 0
    return ok, f"served by {', '.join(served) or 'nothing'}, ~${cost:.4f}"


def doctor(jobs):
    _, routes, errors = load()
    if errors:
        print("table has errors; run check first")
        return 1
    bad = 0
    for job in jobs or list(routes):
        r = route(job, quiet=True)
        if not r:
            print(f"FAIL {job:28} not routed")
            bad += 1
            continue
        if r["via"] == "agent":
            print(f"skip {job:28} agent file, checked offline by check")
            continue
        ok, detail = _probe_cli(r)
        note = f" (wanted {r['wanted']})" if r["wanted"] != r["model"] else ""
        print(f"{'ok  ' if ok else 'FAIL'} {job:28} {r['model']}{note}, effort {r['effort'] or 'default'}: {detail}")
        bad += 0 if ok else 1
    return 1 if bad else 0


# ---------------------------------------------------------------- usage

def _runs(hours):
    """Each headless run on this machine in the last `hours`, from Claude Code transcripts.

    Yields (job, per-model token counters). The job comes from the opening
    prompt (SIGNATURES); an interactive session is "session". Counts each API
    response once: Claude Code writes one transcript line per content block,
    each carrying the same usage, so counting lines overstates everything.
    """
    slug = re.sub(r"[^A-Za-z0-9]", "-", VAULT)
    cut = time.time() - hours * 3600
    for f in glob.glob(os.path.expanduser(f"~/.claude/projects/{slug}/*.jsonl")):
        try:
            if os.path.getmtime(f) < cut:
                continue
            lines = open(f, errors="replace")
        except OSError:
            continue
        job, seen = None, set()
        per = collections.defaultdict(collections.Counter)
        for line in lines:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            m = e.get("message") or {}
            if job is None and e.get("type") == "user":
                t = m.get("content")
                t = t if isinstance(t, str) else json.dumps(t)[:20000]
                job = next((j for j, (_, s) in SIGNATURES.items() if s in t), "session")
            u = m.get("usage")
            if e.get("type") != "assistant" or not u or m.get("id") in seen:
                continue
            seen.add(m.get("id"))
            per[m.get("model", "?")].update({
                "turns": 1, "in": u.get("input_tokens", 0), "out": u.get("output_tokens", 0),
                "read": u.get("cache_read_input_tokens", 0), "write": u.get("cache_creation_input_tokens", 0)})
        yield job or "session", per


def usage(days):
    """Tokens and API-rate cost per job, from this machine's Claude Code transcripts."""
    models, _, _ = load()
    jobs = collections.defaultdict(collections.Counter)
    by_model = collections.defaultdict(collections.Counter)
    for job, per in _runs(days * 24):
        jobs[job]["runs"] += 1
        for model, k in per.items():
            jobs[job].update(k)
            by_model[job][model] += k["turns"]
            p = models.get(re.sub(r"-\d{8}$", "", model))
            if p:
                jobs[job]["usd"] += (k["in"] * p["in"] + k["write"] * p["in"] * 1.25
                                     + k["read"] * p["read"] + k["out"] * p["out"]) / 1e6
    if not jobs:
        print(f"no transcripts for this vault in the last {days} days")
        return
    print(f"last {days} days, {sum(k['runs'] for k in jobs.values())} runs. "
          f"usd = API-rate equivalent, a proxy for quota, not a bill")
    print(f"{'job':12}{'runs':>6}{'turns':>7}{'out':>11}{'cache_read':>13}{'cache_write':>13}{'usd':>9}  models")
    for job, k in sorted(jobs.items(), key=lambda x: -x[1]["usd"]):
        mix = ", ".join(f"{m} {n}" for m, n in by_model[job].most_common())
        print(f"{job:12}{k['runs']:6}{k['turns']:7}{k['out']:11,}{k['read']:13,}{k['write']:13,}"
              f"{k['usd']:9.2f}  {mix}")


# ---------------------------------------------------------------- alerts

def alerts(hours=26):
    """One plain sentence per job that ran, or will run, on its fallback model.

    The router degrades safely when a model outpaces the server's Claude Code,
    which is exactly why nobody would notice. The morning brief prints these as
    actionables. Two sources, because each
    misses a case the other catches:

    - the version gate: a route whose model needs a newer Claude Code than this
      machine has resolves to its fallback right now, cause known;
    - the transcripts: a run in the last `hours` that never once reached its
      route's model but did reach a fallback. That catches a refusal the table
      cannot predict, a model added with min_cli unknown, which Claude Code's
      own --fallback-model then quietly rescues.

    Silent when nothing is wrong, and never raises: the brief must not break.
    """
    out = []
    try:
        models, routes, _ = load()
        have = cli_version()
        here = ".".join(map(str, have)) if have else "unknown"
        flagged = set()
        for job, r in routes.items():
            if r["via"] != "cli":
                continue
            res = route(job, quiet=True)
            if res and res["model"] != res["wanted"]:
                need = ".".join(map(str, models[res["wanted"]]["min_cli"] or ()))
                out.append(f"{job}: routed to {res['wanted']} but running on {res['model']}, "
                           f"because this machine's Claude Code is {here} and {res['wanted']} "
                           f"needs {need}. Upgrading Claude Code here restores it.")
                flagged.add(job)
        for job, per in _runs(hours):
            r = routes.get(job)
            if not r or r["via"] != "cli" or job in flagged:
                continue
            served = {re.sub(r"-\d{8}$", "", m) for m in per if m != "<synthetic>"}
            fell = sorted(served & set(r["fallback"]))
            if served and r["model"] not in served and fell:
                out.append(f"{job}: routed to {r['model']} but its last run used only {', '.join(fell)}. "
                           f"A whole run on the fallback usually means the API refused the model "
                           f"to this Claude Code ({here}); an outage is the other cause.")
                flagged.add(job)
    except Exception as e:
        warn(f"alerts failed: {type(e).__name__}: {e}")
    return out


# ---------------------------------------------------------------- list / main

def show():
    models, routes, errors = load()
    for e in errors:
        print(f"ERROR {e}")
    v = cli_version()
    print(f"Claude Code here: {'.'.join(map(str, v)) if v else 'not found'}")
    for job in routes:
        r = route(job, quiet=True)
        if not r:
            print(f"  {job:28} UNRESOLVED")
            continue
        p = models[r["model"]]
        swap = f" (wants {r['wanted']}, CLI too old)" if r["wanted"] != r["model"] else ""
        print(f"  {job:28} {r['via']:5} {r['model']:18} effort {r['effort'] or 'default':8}"
              f" fallback {','.join(r['fallback']) or '-':18} ${p['in']:g}/${p['out']:g}{swap}")


def main(argv):
    cmd = argv[1] if len(argv) > 1 else ""
    if cmd == "args" and len(argv) == 3:
        # Fails open: an empty line means "run as you did before".
        print(" ".join(cli_args(argv[2])))
        return 0
    if cmd == "get" and len(argv) == 4:
        r = route(argv[2], quiet=True)
        val = (r or {}).get(argv[3])
        print(",".join(val) if isinstance(val, list) else (val or ""))
        return 0
    if cmd == "list":
        show()
        return 0
    if cmd == "check":
        problems = check()
        for p in problems:
            print(f"FAIL {p}")
        if not problems:
            _, routes, _ = load()
            print(f"clean ({len(routes)} routes)")
        return 1 if problems else 0
    if cmd == "doctor":
        return doctor(argv[2:])
    if cmd == "usage":
        days = int(argv[argv.index("--days") + 1]) if "--days" in argv else 7
        usage(days)
        return 0
    if cmd == "alerts":
        hours = int(argv[argv.index("--hours") + 1]) if "--hours" in argv else 26
        for line in alerts(hours):
            print(line)
        return 0
    if cmd == "sync-agents":
        sync_agents()
        return 0
    print("usage: brain_models.py args <job> | get <job> <field> | list | check | "
          "doctor [job ...] | usage [--days N] | alerts [--hours N] | sync-agents", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
