---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, ledger]
---

# triggers.md

The ledger of things {{OWNER}} wants to happen **when a condition is met**, plus the machinery that notices the condition.

The gap this closes: a brain is good at storing a commitment and blind to the moment it becomes actionable. It records "dinner with Sam next time in the city" and separately reports "you have a flight on the 14th," and connects neither.

The failure is never intelligence. Any reader seeing those two lines together makes the connection instantly. The failure is that nothing puts them together, because the commitment lives as prose inside a note and prose is not matchable. This file stores the same commitment as a **condition that can be tested**, which is the only difference that matters.

Collecting information without putting it into practice at the right moment is the whole job failing quietly. This ledger is how the brain acts on what it already knows.

## Who does the matching

**[[distill]] owns it, nightly.** Its trigger step checks every `open` trigger against what the brain now knows, flips status, and writes the surfacing line into `Daily/YYYY-MM-DD.md` under `## Triggers`.

[[brief]] does not match. It carries the `## Triggers` section into the morning brief. This is the house split: **distillation thinks, the brief reports.** Two reasons. A brief run without any outside data produces nothing, so a match discovered there would vanish. And the ledger's status has to be written back, which is distillation's job and not the brief's.

**Live sessions match opportunistically.** If {{OWNER}} mentions mid-conversation that they are going somewhere, or a person with an open trigger comes up, say so then rather than waiting for the nightly. The retrieval contract in `CLAUDE.md` covers this.

## The six classes

A trigger is only useful if its condition can actually be tested against something the brain sees. These six can be. Anything that cannot be expressed as one of them is a note, not a trigger.

| Class | Fires when | Tested against |
|---|---|---|
| `location` | {{OWNER}} will be somewhere they are not usually | Travel confirmations (flights, hotels, rail) if the Gmail module is on, mail forwarded by a person, and {{OWNER}} stating a trip |
| `date` | A date arrives or a window opens | Today's date |
| `person` | A specific person surfaces, **or goes quiet** | Mail from them, a meeting with them, {{OWNER}} naming them. Or the absence of all three |
| `state` | A note in the vault changes state | The watched note's named field or section |
| `topic` | Material on a subject crosses the brain's path | New `Knowledge/` notes, captures, articles saved, and the daily mail or newsletter scan if the Gmail module is on |
| `habit` | A recurring thing {{OWNER}} wants prompting on, and today's instance is not done | `last_done` against `cadence`, inside `window` |

`state` is deliberately narrow. It watches **a note**, not the world. "When the contract is signed" is checkable if a note records that status; "when the market turns" is not checkable and does not belong here.

`topic` exists because the brain reads a river of content and throws away half its value. A story matching an open `topic` trigger should not just get reported, it should get **routed**: this is the piece you wanted to send Sam. Same scan, one more question asked of it.

`habit` is the only class that fires **during the day** rather than out of the nightly, because a reminder to record today's journal is worthless at 23:00 after the pass that would have read it. It needs a channel that can reach {{OWNER}} in the daytime, such as the Telegram module.

**Its defining constraint outranks everything else: if {{OWNER}} says the thing is done, a reminder must never go out stale.** A nudge for something already done is worse than no nudge, because it proves the brain was not listening, and one of those teaches the owner to ignore the channel permanently. So completion is a stored field rather than an inference, and the check is mechanical:

- **`last_done` is set the moment {{OWNER}} says they did it**, by the real-time triage in [[capture]] or [[fastpath]], not by the nightly. If "did my journal" is said at 4pm, the 8pm nudge must already know.
- **A habit whose `last_done` satisfies its `cadence` cannot fire.** Not "is deprioritised": cannot. This is a hard gate before any judgment about whether the nudge is welcome.
- **`last_nudged` stops a second nudge the same period**, so a miss is mentioned once and then left alone. Nagging is the failure mode a habit nudge invites.
- **`snoozed_until` is what "not today" means.** "Not tonight" is data, not a refusal to be handled again tomorrow.

`person` runs in two modes, set by a `mode` field. `surfaces` fires when they appear, for "next time I talk to Sam, ask about the move." `goes_quiet` fires on **absence**, after `quiet_days` with no contact in either direction, which is the relationship-upkeep job: a person you meant to stay close to going cold is invisible precisely because nothing happens.

## Resolving vague references

People do not say "next time I am in San Francisco." They say **"next time in the city"**, and which city that is depends on who they are talking about. Same for "home", "back east", "up there", "the office". These are context-dependent by nature, and an alias list that guesses at every possible meaning is not a resolution, it is a shrug that fires wrongly.

The rule: work it out from where {{OWNER}} is and where the person is, and if that is genuinely impossible, ask in the next morning brief.

**Resolution order, at the moment the trigger is written:**

1. **The person's `Based in`.** "Dinner with Sam next time in the city" resolves to wherever Sam lives, because that is the only city where the dinner can happen.
2. **The person's `From`**, if they live nowhere recorded but come from somewhere. Weaker, since people visit home rather than live there, so it resolves with `resolution: pending` rather than as fact.
3. **Where {{OWNER}} was when they said it.** If a trip had just been mentioned, "the city" is probably that one.
4. **Shared context.** If {{OWNER}} and the person are both in the same place, that place.
5. **Otherwise, ask.** Write the question into [[questions]] with its `if_answered` plan, and set `resolution: pending` on the trigger.

**A pending trigger still fires, and says that it is guessing.** Set the provisional `match` wide and have `surfaces_as` name the uncertainty: firing early and slightly wrong costs one clarifying word, while staying silent until a question is answered costs the dinner. The `resolution` field flips to `resolved` and the `match` narrows the moment the owner tells you.

**When the owner's home base is unknown**, write `home_bases: unknown` and ask for it in [[questions]]. Until it is answered, treat any match as arrival and let `surfaces_as` say the trigger cannot yet tell home from away.

**One rule is not negotiable:** `home_bases` still suppresses ordinary presence after resolution. If "the city" resolves to the owner's home city, the trigger fires when they **return from being away**, never on an ordinary Tuesday.

## Two rules that stop a trigger from being noise

**Location triggers fire on arrival, not on residence.** A trigger matching the owner's home city with no exclusion would fire every single day and teach them to ignore the section. Every `location` trigger carries `home_bases`: places where ordinary presence does not count. The trigger fires when the owner is **travelling into** somewhere, and a home base only counts if they are returning from being away.

**Lead time is part of the trigger.** Telling {{OWNER}} they are in San Francisco on the day they land is useless for arranging a dinner. `lead_days` is how far ahead the condition should surface, defaulting to 14 to match the brief's radar window. Set it from what the commitment actually needs: a dinner needs two weeks, a "grab coffee when you're both around" needs three days.

## Entry format

Every field is required except `expires`. The gate (check 12) enforces the required fields, the class and status vocabularies, `home_bases` on `location`, `mode` on `person`, and the four habit fields on `habit`. It parses only what sits under the `# Live ledger` heading at the bottom of this file, so this documentation is never mistaken for entries.

```
## T-000: Short title

status: open
created: YYYY-MM-DD
class: location | date | person | state | topic | habit
match: the testable form (see below)
home_bases: only on class: location. Places where ordinary presence does not count, or `unknown`
resolution: only on a location whose place was inferred. pending | resolved
mode: only on class: person. surfaces | goes_quiet
quiet_days: only on mode: goes_quiet
lead_days: 14
commitment: What the owner actually wants, in their own terms where possible.
source: Where it came from and when.
surfaces_as: "The exact line to put in the brief, with <placeholders> for what the match fills in."
expires: YYYY-MM-DD | none
```

Entry ids count up from `T-001` and are never reused. Each entry is a `## T-NNN: Title` heading followed by `key: value` lines, one per line, with no blank line inside the block.

**`match` by class:**

- `location`: an alias list covering every way the place can appear. City name, metro area, airport codes, neighbouring cities that count. `San Francisco | SF | SFO | Oakland | OAK | San Jose | SJC | Palo Alto | Bay Area`. Under-listing is the common failure: a flight to OAK does not say "San Francisco" anywhere in the confirmation.
- `date`: `YYYY-MM-DD`, or a window as `after YYYY-MM-DD`.
- `person`: the person's note name plus every email address and name variant they appear under.
- `state`: `[[Note Name]] :: the condition`, naming the note and the specific change to watch for.
- `topic`: the subject matter plus the terms it actually shows up under. `IPO | initial public offering | direct listing | S-1 | went public | debut`. Same under-listing risk as `location`: a story about a direct listing may never use the word "IPO".
- `habit`: the cadence, as `daily`, `weekdays`, or `weekly:<day>`. Carries four extra required fields, plus two optional ones:

```
cadence: daily | weekdays | weekly:sunday
window: 20:00-22:00          when a nudge is welcome, local time
last_done: YYYY-MM-DD        set by triage the moment the owner says they did it
last_nudged: YYYY-MM-DD      one nudge per period, never two
snoozed_until: YYYY-MM-DD    optional, what "not tonight" means
done_phrases: did my journal | recorded it | journaled     optional
```

`done_phrases` is the hint list for completion detection, not a whitelist. Triage judges meaning; these are the phrasings the owner actually uses, so the common cases never depend on judgment at all.

**A worked example, fictional.** {{OWNER}} says "next time I'm in the city, grab dinner with Alex." Alex's person note says `Based in: San Francisco`. That decomposes into a `location` trigger:

```
## T-000: Dinner with Alex when in San Francisco

status: open
created: 2026-01-15
class: location
match: San Francisco | SF | SFO | Oakland | OAK | San Jose | SJC | Bay Area
home_bases: Chicago | ORD | MDW
lead_days: 14
commitment: Dinner with Alex next time in San Francisco.
source: Said in a session on 2026-01-15, resolved via Alex's Based in.
surfaces_as: "You land in <place> on <date>. You wanted dinner with Alex next time you were there."
expires: none
```

The example sits in a code fence under the format spec on purpose: the gate reads only the live ledger, so a spec example is never mistaken for a real entry.

**`surfaces_as` is written before the trigger ever fires.** This is the same contract as `if_answered` in [[questions]] and for the same reason: a fresh agent with no memory of the conversation that created the trigger has to surface it correctly. If the line cannot be written now, the trigger is not specified well enough to be useful later.

**`done_source` and `stale_after`, for anything an external tracker owns.** A trigger can name a status file that some other tool publishes and ask it one question before surfacing: is this already done? When `done_source` points at such a file, a missing or unreadable file, a non-empty errors list, or a generation time older than `stale_after` hours all mean the trigger cannot fire, because a reminder for finished work is worse than none. Skip this field unless you have wired up such a tracker.

## Statuses

`unconfirmed` (might be a real commitment, might be an example, ask before it can fire) -> `open` (waiting) -> `fired` (surfaced in a brief, awaiting the owner) -> `done` (they acted) | `expired` (window passed) | `dropped` (never real, or they said no)

**`unconfirmed` never fires.** It exists because an illustration can get recorded as a commitment and then announced as firing. When the framing is ambiguous, this status is what "ask instead of guessing" looks like in the ledger.

**A fired trigger that recurs goes back to `open`, not to `done`.** Travelling to a city and not getting the dinner means the trigger is still live for the next trip. Only the owner acting on it, or saying to drop it, closes it. A trigger that fires a second time states the streak plainly: "second trip since you said this."

## Rules

- **Never invent a trigger.** It comes from something {{OWNER}} actually said. An inferred want is a note, not a commitment.
- **A trigger comes from a commitment, not from an example of one.** "Something like", "for example", "imagine" mark an illustration. Record those as `unconfirmed` or not at all.
- **Never fire silently.** A trigger that matched and was not surfaced is the exact failure this file exists to prevent.
- **Decompose the whole utterance.** One casual line usually implies more than one write: a person note, a trigger, a todo. See the commitments lens in [[distill]].
- **Ambiguity is recorded, not guessed.** If "the city" could be two places, the match covers both and the ambiguity is stated in the brief line so the owner corrects it in one word. Firing twice is recoverable; never firing is not.
- **A person named in a trigger gets a note in `People/`**, created in the same pass, linked both ways.
- **Test against fixtures, never against live entries.** Feeding a real commitment to a test can rewrite it into something the owner never said.
- Cap the ledger's noise, not its size: `expires` exists so stale wants age out instead of accumulating.

---

# Live ledger

