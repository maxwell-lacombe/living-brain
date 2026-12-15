# Principles

Each rule here exists because its absence failed in a real brain.

## Maintenance is the product

A knowledge base is "living" only if something keeps it true. Writing is cheap and keeping it true is expensive, and the usual death is not a crash but a quiet drift into an archive: capture keeps working while consolidation stops, and nothing complains. So the loop is scheduled, its output is checked (gate check 19 fails a nightly that skipped a section), and the core card shows the queue depth and the last nightly at the top of every session.

## Enforce red lines in code, not prompts

A rule written in a prompt is a request. A model under pressure, or reading an injected instruction in an email, can reason its way past it. Where a line must never be crossed, make crossing it impossible:

- Gmail mailboxes are opened `readonly=True` and fetched with `BODY.PEEK`, so the server refuses changes. The script imports no SMTP library.
- The Telegram sender reads its one destination from an env file and has no recipient argument. A sender with a destination parameter is one prompt injection from messaging anyone.
- The jobs, not the model, fetch mail, stamp run dates and deliver the brief. A model told to "fetch, then stamp" will one night do neither and still exit 0.

## Burned once, build a gate

When a failure happens, the fix is a check, not a resolution to be careful. `brain-verify.sh` is that list. It runs in the pre-commit hook, so nothing reaches history without passing.

## Retire a rule's old phrasing in the same turn

One rule change can leave stale copies in three files, and a stale rule is indistinguishable from a live one. The turn that changes a rule is the only one that knows what it used to say, so it registers the old phrasing in `Agent/retired.md`. Gate check 15 then fails anywhere it survives.

## A claim about capability carries its proof

A rule saying the system can or cannot do something can outlive the code that made it true. `Agent/capabilities.md` pairs each such claim with a shell command; gate check 17 runs them all.

## Provenance and freshness

Facts age at different rates: a principle lasts years, a location lasts weeks, a price lasts days. Every substantive note says how it knows (`source_grade`: stated, observed, inferred, external) and when it was last checked (`verified`). The nightly may build on `stated` and `observed`; it re-verifies `inferred` and `external` first. The weekly re-verifies the stalest, most-linked notes.

## The live thing wins

When a note contradicts what you observe, the note is corrected in the same turn and the error goes in `Agent/corrections.md` with a cause from its taxonomy. The weekly mines that ledger and changes the machinery when a cause recurs. Working around a stale note is how an archive rots.

## Links that mean something

Daily notes do not count as inbound links (gate check 5). A daily note linking to a decision means the decision happened on a Tuesday, not that it relates to anything. Counting those produced a graph that was over 90% hub edges. Being reachable only through a hub is reported, not failed: forcing a link that does not exist manufactures junk.

## Keep the reasoning, not just the result

A session that measures something and changes a rule leaves the rule behind and loses the reasoning. `Analysis/` holds dated snapshots of reasoning with `question` and `conclusion` in the frontmatter, never edited to stay current; an overturned conclusion gets a new analysis that supersedes the old.

## Machine-scoped versus account-scoped

Files (the vault, CLAUDE.md, hooks, skills, memory) follow the disk. Authorizations (connectors, chat history, published artifacts, cloud routines) follow the Claude account, and anyone who shares the account can use them. The two look identical at the point of use. Before giving Claude access to anything personal, ask which side of that line the authorization sits on. Personal data belongs on the machine side: the vault in a private repo you own, mail through credentials on your machine.

## Verify whose account you are acting as

"Logged in" never answers "logged in as whom". With several GitHub accounts on one machine, creating a repo under the wrong active account succeeds and reports success. Gate check 14 (`BRAIN_REMOTE_OWNER`) enforces the vault's case.
