---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, meta]
---

# vocabulary.md

**A glossary of {{OWNER}}'s world.** Acronyms, jargon, nicknames, and proper nouns that will never be filenames, so the agent reads and spells them correctly.

## Why this exists

Without a glossary, an agent meets a term it has never seen and does one of two bad things: guesses a meaning, or writes a person or company into the vault under the wrong spelling. Names and acronyms are the weak point, and a misspelled name in `People/` or `Companies/` becomes a separate entity that nothing downstream can tell from a real one.

Only list words that are **not already filenames**. A name that has a note in `People/`, `Companies/`, or `Projects/` is already known to the vault; listing it again is duplication.

If a transcription module is installed (voice notes, meeting recordings), the list below can be passed to the transcriber as an initial prompt, and note filenames in `People/`, `Companies/`, and `Projects/` can be included automatically. The kit ships none, so by default this is a reference for the agent only.

## The list

One term per line: the term, then what it means or how it is spelled and said.

```vocab
```

## Maintenance

The nightly adds a term here when it meets a proper noun or piece of jargon that {{OWNER}} used and the vault had never seen, or that a transcript plainly mangled. A term that becomes a note filename should be **removed**, because the filename already covers it.

## Links

- [[capture]] how sessions and other inputs become captures
- [[distill]] the nightly, which maintains this list
