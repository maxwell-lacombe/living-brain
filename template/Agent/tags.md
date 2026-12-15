---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, ledger]
---

# tags.md

The controlled tag vocabulary. Every tag on every note must exist here; the integrity gate (check 7b) fails on any tag it does not find. The registry only grows by deliberate edit.

**To add a tag:** add a bullet to this file **in the same edit** that first uses the tag, as a backticked tag followed by one line on what it covers. The gate reads every backticked lowercase word in this file as a registered tag (letters, digits and hyphens only), so a tag must be written in backticks to count, and ordinary words you backtick in prose also register by accident. Keep prose backticks to real tags.

Convention per note: `tags: [type, domain, topics...]` on one line in the frontmatter. Type first, one domain where applicable, then at most two or three topics. A note needing five topic tags is usually two notes.

Templates, raw captures and the machinery under `Agent/skills` are exempt from the registry check, so scaffolds can carry placeholders. Everything else is checked.

## Type tags

Mirror the frontmatter `type` so the tag pane doubles as a type filter.

- `agent` the brain's own machinery files
- `analysis` the reasoning behind a conclusion, dated
- `capture` raw session or email captures
- `company` one organization
- `daily` the daily log
- `decision` a recorded choice
- `home` the front door
- `knowledge` durable insight
- `ledger` an agent file that is a running ledger (triggers, questions, corrections)
- `meeting` a meeting record
- `memory` cross-session agent memory
- `moc` a Map of Content
- `person` one human
- `project` an effort with an end state
- `template` a note scaffold

## Domain tags

Which part of life the note touches. A starter set; replace it with your own.

- `work` your job or company
- `investing` research, theses, positions of interest
- `finance` personal money
- `health` body, training, medical
- `learning` school, courses, self-study
- `personal` life outside the other domains
- `family` a relative rather than a colleague or contact. Worth keeping distinct: family relationships have no professional cadence, and the `goes_quiet` logic that suits a contact would misread a sibling
- `meta` the brain about the brain

## Company-type tags

Mirror the `company_type` frontmatter on company notes so the folder is filterable from the tag pane too: `vendor`, `partner`, `employer`, `research`, `competitor`, `service`.

## Topic tags

A starter set. Add topics as real clusters appear, and merge near-duplicates rather than letting them multiply.

- `ai` AI products, guardrails, model behavior
- `architecture` how systems are structured
- `compliance` regulatory, legal and policy constraints
- `design` visual and product design
- `ideation` idea exploration
- `launch` go-live work and gates
- `method` reusable ways of working
- `pricing` pricing and money mechanics
- `product` product strategy and positioning
- `security` security and auth
- `systems` operational systems and automation
- `thesis` an investment or strategic thesis
- `writing` publishing and prose

## Retiring a tag

When two tags mean the same thing, keep one, move every note to it, and list the old one here under a heading of its own so nobody reintroduces it. Delete it from the live lists above, since a tag still listed would still pass the gate.
