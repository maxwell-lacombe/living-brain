---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, ledger, systems]
---

# capabilities.md

**What the machinery can actually do, checked against the code rather than the docs.** Every row is a capability the instructions claim, paired with the thing in the repo that proves it exists. Gate check 17 runs the proofs.

## The failure this exists to stop

[[retired]] catches **strings** that are no longer true. This catches **claims about what the system can do** that the code stopped supporting.

The shape: a connector or script is removed, and three files go on describing a capability built on it for days. Nothing is lying. The rule simply outlived its mechanism, and no check could tell, because every word of it was still grammatical, still sensible, and still wrong.

Two more shapes of the same failure: a gate's enforcement that lives somewhere git does not track, so a second machine never gets it, and a safeguard documented as structural that is really only a promise in a prompt.

**A capability claim needs a proof, and the proof needs to be executable.** A sentence asserting something is true is not evidence that it still is.

## The register

`proof` is a shell command run from the vault root. Exit 0 means the capability is real. Anything else means the docs promise something the code cannot deliver.

Proofs for an optional module are written to pass when the module's script is not installed (`if [ -f X ]; then ...; fi` passes when the file is absent), so a vault without the module is not penalised for a capability it never claimed.

| Capability | Claimed in | Proof |
|---|---|---|
| Every commit passes the integrity gate, through a tracked hook that travels with the repo | `CLAUDE.md`, `.githooks/pre-commit` | `grep -q "brain-verify.sh" .githooks/pre-commit && bash -n .claude/scripts/brain-verify.sh` |
| Secrets in env files never reach git | `CLAUDE.md`, `.gitignore` | `grep -q -F "*.env" .gitignore` |
| Credentials are redacted before they are written into any capture | [[capture]] | `python3 -c "import sys; sys.path.insert(0, '.claude/scripts'); from brain_redact import redact; t, k = redact('gh' + 'p_' + 'a' * 40); sys.exit(0 if k else 1)"` |
| The capture hook files each kind of transcript record where the contract says, and never files a compaction summary as the owner's words | [[capture]], [[corrections]] | `bash -n .claude/hooks/brain-capture.sh && python3 .claude/scripts/brain-capture-selftest.py` |
| Every scheduled job picks its model from one routing table, and nothing else names a model | `CLAUDE.md` | `python3 .claude/scripts/brain_models.py check` |
| Gmail is read-only, no write path exists (Gmail module) | `CLAUDE.md`, [[brief]] | `if [ -f .claude/scripts/brain-mail.py ]; then ! grep -q "import smtplib" .claude/scripts/brain-mail.py && grep -q "readonly=True" .claude/scripts/brain-mail.py; fi` |
| Telegram send cannot target anyone but the owner (Telegram module) | `CLAUDE.md`, [[capture]] | `if [ -f .claude/scripts/brain-telegram-send.py ]; then ! grep -q -e "--to" -e "--chat" .claude/scripts/brain-telegram-send.py; fi` |

## Adding a row

**When you write a rule that asserts the system can or cannot do something, add its proof here in the same turn.** If you cannot write an executable proof, the claim is probably too vague to be worth making, and that is useful to learn while writing it rather than a year later.

A proof should fail loudly if the capability is removed. **Prefer grepping for the mechanism over grepping for a comment about the mechanism**, since a comment survives the deletion of the thing it describes. A proof that searches a file for the word `APPEND` will fail on a file that carries a comment explaining there is no APPEND path, while doing exactly the right thing. `import smtplib` is the mechanism; a sentence about SMTP is not.

**No `|` characters in a proof.** This is a markdown table and the gate splits each row on the pipe, so a pipe ends the cell and silently truncates the command, and `||` breaks it the same way. Use `grep -q -e X -e Y` rather than alternation, and `if ...; then ...; fi` rather than `||`. No backticks either: the gate strips a backtick at each end of the cell.

Columns are: the capability as a sentence, where the claim is made, and the proof in a single backtick pair.

## Links

- [[retired]] the sibling register, for phrasings rather than capabilities
- [[corrections]] where failures of this kind are logged
