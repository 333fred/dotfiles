import html
import json
import urllib.error
import urllib.request
from collections import deque
from collections.abc import Callable
from dataclasses import dataclass

from anki import hooks
from anki.collection import Collection
from anki.decks import DeckId
from anki.notes import Note, NoteId
from anki.utils import strip_html
from aqt import gui_hooks, mw
from aqt.browser import Browser
from aqt.operations import CollectionOp, QueryOp
from aqt.qt import QAction, QTimer, QWidget, qconnect
from aqt.utils import askUser, showWarning, tooltip

MARKER_CLASS = "sentence-translation"
SYSTEM_PROMPT = (
    "Translate the Japanese sentence into natural English. It is usually manga "
    "dialogue, so keep its tone and register. Reply with only the translation."
)


@dataclass(frozen=True)
class Candidate:
    note_id: NoteId
    sentence_html: str
    sentence: str
    original: str


_pending_notes: deque[tuple[Collection, Note]] = deque()
_automatic_running = False


def _config() -> dict:
    return mw.addonManager.getConfig(__name__)


def _translate(sentence: str, config: dict) -> str:
    body = json.dumps(
        {
            "model": config["model"],
            "messages": [
                {"role": "system", "content": SYSTEM_PROMPT},
                {"role": "user", "content": sentence},
            ],
        }
    ).encode()
    # Azure accepts api-key; other OpenAI-compatible endpoints expect a bearer token.
    request = urllib.request.Request(
        config["base_url"].rstrip("/") + "/chat/completions",
        data=body,
        headers={
            "Content-Type": "application/json",
            "api-key": config["api_key"],
            "Authorization": f"Bearer {config['api_key']}",
        },
    )
    try:
        with urllib.request.urlopen(
            request, timeout=config.get("timeout_seconds", 60)
        ) as response:
            data = json.load(response)
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")[:500]
        raise RuntimeError(f"HTTP {error.code}: {detail}") from error
    choice = data["choices"][0]
    if choice.get("finish_reason") != "stop":
        raise ValueError(f"Translation did not complete: {choice.get('finish_reason')}")
    content = choice["message"].get("content")
    if not isinstance(content, str) or not content.strip():
        raise ValueError("The translation service returned no translation.")
    return content.strip()


def _run(
    parent: QWidget,
    note_ids: list[NoteId],
    *,
    added_note: Note | None = None,
    on_finished: Callable[[], None] = lambda: None,
) -> None:
    config = _config()
    collection = mw.col
    automatic = added_note is not None
    missing = [key for key in ("base_url", "api_key", "model") if not config.get(key)]
    if missing:
        showWarning(
            f"Set {', '.join(missing)} in Tools > Add-ons > Config.", parent=parent
        )
        on_finished()
        return

    sentence_field = config["sentence_field"]
    translation_field = config["translation_field"]

    def fail(error: Exception) -> None:
        showWarning(f"Sentence translation failed: {error}", parent=parent)
        on_finished()

    def collect(col: Collection) -> list[Candidate]:
        if col is not collection:
            raise RuntimeError("The active collection changed; run translation again.")
        ids = note_ids
        if added_note is not None:
            # Collection operations are serialized, so the add has finished here.
            if not added_note.id:
                raise ValueError("The new note was not saved; translation was skipped.")
            ids = list(col.find_notes(f"nid:{added_note.id} ({config['search']})"))
        candidates = []
        for note_id in ids:
            note = col.get_note(note_id)
            if sentence_field not in note or translation_field not in note:
                continue
            source = note[sentence_field]
            sentence = strip_html(source).strip()
            original = note[translation_field]
            if sentence and MARKER_CLASS not in original:
                candidates.append(Candidate(note_id, source, sentence, original))
        return candidates

    def begin(candidates: list[Candidate]) -> None:
        if not candidates:
            if not automatic:
                tooltip("No sentences need translating.", parent=parent)
            on_finished()
            return
        if not automatic and not askUser(
            f"Send {len(candidates)} sentence(s) to {config['base_url']} "
            f"for translation with {config['model']}?",
            parent=parent,
        ):
            on_finished()
            return

        def translate_all(
            _: Collection,
        ) -> tuple[list[tuple[Candidate, str]], Exception | None]:
            translations = []
            for index, candidate in enumerate(candidates):
                if not automatic:
                    mw.taskman.run_on_main(
                        lambda index=index: mw.progress.update(
                            label=f"Translating {index + 1}/{len(candidates)}",
                            value=index,
                            max=len(candidates),
                        )
                    )
                try:
                    translation = _translate(candidate.sentence, config)
                except (
                    urllib.error.URLError,
                    TimeoutError,
                    ValueError,
                    KeyError,
                    TypeError,
                    IndexError,
                    RuntimeError,
                ) as error:
                    return translations, RuntimeError(f"Note {candidate.note_id}: {error}")
                translations.append((candidate, translation))
            return translations, None

        operation = QueryOp(
            parent=parent, op=translate_all, success=save
        ).without_collection()
        if not automatic:
            operation.with_progress("Translating sentences")
        operation.failure(fail).run_in_background()

    def save(result: tuple[list[tuple[Candidate, str]], Exception | None]) -> None:
        translations, error = result
        saved = []
        conflicts = []

        def update(col: Collection):
            if col is not collection:
                raise RuntimeError("The active collection changed; no translations saved.")
            notes = []
            for candidate, translation in translations:
                note = col.get_note(candidate.note_id)
                if (
                    note[translation_field] != candidate.original
                    or note[sentence_field] != candidate.sentence_html
                ):
                    conflicts.append(candidate.note_id)
                    continue
                note[translation_field] = (
                    candidate.original
                    + f'<div class="{MARKER_CLASS}">{html.escape(translation)}</div>'
                )
                notes.append(note)
            saved.extend(notes)
            return col.update_notes(notes)

        def report(_) -> None:
            message = f"Translated {len(saved)} sentence(s)."
            if conflicts:
                message += f" Skipped notes edited during translation: {conflicts}."
            if error:
                showWarning(f"{message}\n\nStopped after an error: {error}", parent=parent)
            elif conflicts:
                showWarning(message, parent=parent)
            else:
                tooltip(message, parent=parent)
            on_finished()

        if translations:
            CollectionOp(parent, update).success(report).failure(
                fail
            ).run_in_background()
        else:
            report(None)

    QueryOp(parent=parent, op=collect, success=begin).failure(fail).run_in_background()


def _next_automatic() -> None:
    global _automatic_running
    if _automatic_running:
        return
    while _pending_notes:
        collection, note = _pending_notes.popleft()
        if collection is mw.col and _config().get("auto_translate_new_notes", True):
            break
    else:
        return
    _automatic_running = True

    def finished() -> None:
        global _automatic_running
        _automatic_running = False
        _next_automatic()

    _run(mw, [], added_note=note, on_finished=finished)


def _note_will_be_added(col: Collection, note: Note, _deck_id: DeckId) -> None:
    if note.note_type()["name"] != "Lapis":
        return

    def enqueue() -> None:
        _pending_notes.append((col, note))
        _next_automatic()

    # AnkiConnect may add on the main thread; defer until that call returns too.
    mw.taskman.run_on_main(lambda: QTimer.singleShot(0, enqueue))


def _translate_search() -> None:
    _run(mw, list(mw.col.find_notes(_config()["search"])))


def _add_browser_action(browser: Browser) -> None:
    action = QAction("Translate Sentences", browser)
    qconnect(action.triggered, lambda: _run(browser, browser.selected_notes()))
    browser.form.menu_Notes.addAction(action)


_action = QAction("Translate Sentences", mw)
qconnect(_action.triggered, _translate_search)
mw.form.menuTools.addAction(_action)
gui_hooks.browser_menus_did_init.append(_add_browser_action)
hooks.note_will_be_added.append(_note_will_be_added)
