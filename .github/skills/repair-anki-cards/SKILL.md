---
name: repair-anki-cards
description: Audit, update, or repair Anki notes and cards, including Lapis/Yomitan metadata and audio. Use when asked to fix, migrate, or review an Anki deck or its cards.
---

# Repair Anki cards

Use the configured Anki MCP server and work on the local collection. Establish
the requested deck, notes, and changes before acting. Do not sync unless the
user explicitly requests or approves it. A full-sync conflict can overwrite one
side of the collection: never choose upload or download without approval for
that direction.

## Inspect and plan

For repair-oriented requests, including checking whether newly added or synced
cards need repairs, complete the audit and prepare one consolidated list of all
proposed fixes before changing anything. Include each target, the current and
proposed values, evidence and source, and any external provider, backup, schema,
or sync implications. Ask the user to approve that list once. After approval,
proceed with every listed fix without asking again for routine confirmation; do
not expand the work beyond the approved list. If the user explicitly requests
an audit or review only, report findings without making changes. If a new issue
or a materially different action arises during execution, stop and seek approval
for that change rather than silently proceeding.

1. List decks and find the scoped notes; account for subdecks and pagination.
   Compare note IDs **and card IDs** with a saved baseline when checking for
   new cards; equal counts alone do not prove the collection is unchanged.
   Do not assume cards on another device are present locally.
2. Read the actual note types and the full relevant fields with `notes_info`.
   Inspect `model_field_names`, `model_templates`, and `model_styling` where
   needed. A requested migration may already be complete. Treat note IDs,
   card IDs, and note types as distinct. Respect tool batch limits: currently
   `find_notes` returns at most 500 IDs per page and `notes_info` and
   `update_notes` accept at most 100 notes per call. Never write back excerpts.
3. Inventory the specific problems and their evidence. Preserve unrelated
   fields, tags, media, card IDs, and scheduling. For bulk or destructive edits,
   include confirmation of a recoverable backup in the consolidated approval
   request; do not assume undo or a previous session's backup is sufficient.
   Save original values, proposed replacements, sources, card IDs, and available
   scheduling data in the session workspace, not in the repository.
4. Snapshot stable scheduling properties where available, including card type,
   queue, interval, due date, and review/lapse counts. `cards_stats` provides
   compact deck-wide data; `get_card_memory_state` provides more detail when
   FSRS is enabled. Do not enable FSRS or claim unobservable properties were
   preserved. Compare stable properties, not time-dependent retrievability.

Changing a note type or its schema may create or remove cards or force a
one-way full sync. Do it only when requested, after mapping fields and card
templates and agreeing on a backup and preservation plan. Do not delete and
recreate notes as a shortcut; if a safe conversion is unavailable, stop and
explain the limitation.

## Lapis and Yomitan repairs

Adapt to the installed model rather than assuming every deck uses Lapis. For
Lapis, inspect `Expression`, `ExpressionReading`, `ExpressionFurigana`,
`ExpressionAudio`, `MainDefinition`, `Glossary`, `PitchPosition`, `Frequency`,
and `FreqSort` as relevant, and check the templates and existing good notes for
the required representation.

The Lapis `Mining` front template ends with the local customization in
[`lapis-leech-sentence.html`](lapis-leech-sentence.html), which shows the
sentence on leech cards without changing their fields. Lapis updates replace
the templates, so append it again after updating and ask the user to check a
leech card's rendering.

- Ask for the exact dictionary export or other data location; do not scan
  personal or add-on directories to discover it. Yomitan exports can be large
  and come in different formats. Inspect their schema and stream targeted
  records rather than loading the whole export into context or memory.
  Dexie exports can contain pitch and frequency data in `termMeta` and
  dictionary entries in `terms`; account for any row wrappers in that export.
- Match dictionary, expression, and reading; retain source and reading
  provenance. A spelling variant needs evidence that it is the same lexeme,
  reading, and relevant sense. A shared Jitendex sequence alone does not prove
  equivalent meaning or pitch. Leave ambiguous matches unchanged.
- Preserve every applicable attested pitch position in the expected Lapis
  representation.
  Use the dictionary's frequency display and the actual Yomitan/Lapis sort
  convention; a display rank and a numeric frequency need not mean the same
  thing. Update `FreqSort` only when its prior value is empty or a confirmed
  missing-value placeholder and the replacement is reliable.
- Convert furigana only when its base and reading reconstruct the note's
  expression and reading. For example, Lapis may expect `base[reading]suffix`
  rather than HTML ruby; leave complex or mismatched markup for review.
- Clear a duplicate `Glossary` only if the retained `MainDefinition` preserves
  the same information. Account for harmless HTML serialization differences,
  but do not discard additional dictionaries, definitions, or attribution.
  Fill an empty main definition only from an identified, retained source.

## Audio

Prefer existing local media and sources the user has supplied. Get permission
before sending words, readings, or alternate spellings to an additional external
provider; send only the minimum needed, not sentences or other private note
content. Get separate approval before substituting synthetic speech or using a
spelling variant. Respect source licensing and retain attribution and provenance.

Require a reliable word-and-reading match. For alternate spellings, verify the
dictionary relationship and rule out ambiguous readings or pitch where
possible. Yomitan's Jisho source matches a word and reading in the audio entry;
its JapanesePod101 source can return a playable no-audio placeholder, so a
successful HTTP response or MP3 decode alone is not proof of a match. A local
Forvo server can return an empty list when its upstream is blocked; distinguish
that from a genuine missing recording. Use known controls when diagnosing
sources, respect rate limits and `Retry-After`, and never bypass access controls.

Validate downloaded audio and its format with an available decoder, reject
placeholders, and check the destination media name for collisions before
storing it. Use a unique filename and the note type's sound reference syntax,
such as `[sound:filename.mp3]`. Never overwrite existing media. If a candidate
cannot be verified, leave the field unchanged and report it.

## Apply and verify

Only write changes included in the user's approved list. That approval is
sufficient to proceed with all listed fixes; do not ask for another confirmation
for routine steps. Re-read each target field immediately before writing; if it
no longer matches the planned original, skip it and report the conflict. Use
partial field updates, with exact-match patching for suitable nonempty snippets,
and dry-run batch updates before applying.
Stop on unexpected failures; do not treat a partial batch as complete. If an
edited note is open in Anki's browser, ask the user to close or switch it before
retrying rather than assuming the update took effect.

Read back every changed field and compare affected card IDs and available stable
scheduling properties with the snapshot. Report conflicts, failed writes,
unmatched data, and any unverified scheduling properties. Clean up only the
specific temporary downloads created for the task after the stored media and
note references have been verified; keep the rollback plan in the session
workspace.
