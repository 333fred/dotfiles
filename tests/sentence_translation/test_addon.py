import html
import importlib.util
import io
import json
from pathlib import Path
import re
import sys
from collections import deque
from types import ModuleType, SimpleNamespace
import unittest
from unittest.mock import Mock, patch


ADDON = (
    Path(__file__).resolve().parents[2]
    / "AppData" / "Roaming" / "Anki2" / "addons21" / "sentence_translation"
)


class Note(dict):
    def __init__(self, note_id=0, model="Lapis", **fields):
        super().__init__(Sentence="<b>Test</b> sentence", MiscInfo="Source title")
        self.update(fields)
        self.id = note_id
        self.model = model

    def note_type(self):
        return {"name": self.model}


class TranslationTests(unittest.TestCase):
    def setUp(self):
        self.config = json.loads((ADDON / "config.json").read_text())
        self.config.update(base_url="https://example.invalid/openai/v1", api_key="test", model="test")
        self.main_calls = deque()
        self.operations = deque()
        self.notes = {}
        self.col = SimpleNamespace(
            get_note=lambda note_id: self.notes[note_id],
            find_notes=Mock(side_effect=lambda query: [int(re.search(r"nid:(\d+)", query)[1])]),
            update_notes=Mock(return_value=SimpleNamespace()),
        )
        self.mw = SimpleNamespace(
            col=self.col,
            addonManager=SimpleNamespace(getConfig=lambda _: self.config),
            taskman=SimpleNamespace(run_on_main=self.main_calls.append),
            form=SimpleNamespace(menuTools=Mock()),
            progress=Mock(),
        )
        owner = self

        class Operation:
            def __init__(self, parent, op, success=None):
                self.op = op
                self.on_success = success
                self.on_failure = None
                self.uses_collection = True

            def success(self, callback):
                self.on_success = callback
                return self

            def failure(self, callback):
                self.on_failure = callback
                return self

            def without_collection(self):
                self.uses_collection = False
                return self

            def with_progress(self, _):
                return self

            def run_in_background(self):
                owner.operations.append(self)

        def module(name, **attributes):
            value = ModuleType(name)
            value.__dict__.update(attributes)
            return value

        self.warning = Mock()
        self.ask = Mock(return_value=True)
        modules = {
            "anki": module("anki", hooks=SimpleNamespace(note_will_be_added=[])),
            "anki.collection": module("anki.collection", Collection=object),
            "anki.decks": module("anki.decks", DeckId=int),
            "anki.notes": module("anki.notes", Note=Note, NoteId=int),
            "anki.utils": module("anki.utils", strip_html=lambda s: html.unescape(re.sub("<[^>]+>", "", s))),
            "aqt": module("aqt", mw=self.mw, gui_hooks=SimpleNamespace(browser_menus_did_init=[])),
            "aqt.browser": module("aqt.browser", Browser=object),
            "aqt.operations": module("aqt.operations", CollectionOp=Operation, QueryOp=Operation),
            "aqt.qt": module(
                "aqt.qt",
                QAction=lambda *a: SimpleNamespace(triggered=object()),
                QWidget=object,
                QTimer=SimpleNamespace(singleShot=lambda _, f: self.main_calls.append(f)),
                qconnect=Mock(),
            ),
            "aqt.utils": module("aqt.utils", askUser=self.ask, showWarning=self.warning, tooltip=Mock()),
        }
        self.modules_patch = patch.dict(sys.modules, modules)
        self.modules_patch.start()
        self.addCleanup(self.modules_patch.stop)
        spec = importlib.util.spec_from_file_location("sentence_translation_test", ADDON / "__init__.py")
        self.addon = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = self.addon
        self.addCleanup(sys.modules.pop, spec.name, None)
        spec.loader.exec_module(self.addon)
        self.real_translate = self.addon._translate
        self.translate = Mock(return_value="A <translation> & more.")
        self.addon._translate = self.translate

    def drain_main(self):
        while self.main_calls:
            self.main_calls.popleft()()

    def step(self):
        operation = self.operations.popleft()
        try:
            result = operation.op(self.mw.col)
        except Exception as error:
            if operation.on_failure is None:
                raise
            operation.on_failure(error)
        else:
            operation.on_success(result)
        self.drain_main()
        return operation

    def drain(self):
        self.drain_main()
        while self.operations:
            self.step()

    def add(self, note_id=1, **fields):
        note = Note(**fields)
        self.addon._note_will_be_added(self.col, note, 1)
        self.drain_main()
        note.id = note_id
        self.notes[note_id] = note
        return note

    def test_new_note_waits_for_add_and_preserves_existing_info(self):
        note = self.add()
        self.step()  # Read the saved note after its ID is assigned.
        network = self.step()
        self.assertFalse(network.uses_collection)
        self.drain()
        self.translate.assert_called_once_with("Test sentence", self.config)
        self.assertEqual(note["MiscInfo"], 'Source title<div class="sentence-translation">A &lt;translation&gt; &amp; more.</div>')
        self.ask.assert_not_called()
        self.col.find_notes.assert_called_once_with(f"nid:1 ({self.config['search']})")
        self.assertFalse(self.addon._automatic_running)

    def test_only_new_lapis_notes_in_search_scope_are_translated(self):
        self.addon._note_will_be_added(self.col, Note(model="Other"), 1)
        self.drain()
        self.assertFalse(self.operations)
        self.col.find_notes.return_value = []
        self.col.find_notes.side_effect = None
        self.add()
        self.drain()
        self.translate.assert_not_called()

    def test_disabled_and_already_translated_notes_are_skipped(self):
        self.config["auto_translate_new_notes"] = False
        self.add()
        self.drain()
        self.translate.assert_not_called()
        self.config["auto_translate_new_notes"] = True
        self.add(2, MiscInfo='<div class="sentence-translation">Done</div>')
        self.drain()
        self.translate.assert_not_called()

    def test_new_notes_are_queued_one_at_a_time(self):
        self.add(1)
        self.add(2)
        self.assertEqual(len(self.operations), 1)
        self.drain()
        self.assertEqual(self.translate.call_count, 2)
        self.assertEqual(self.col.update_notes.call_count, 2)

    def test_edits_during_request_are_not_overwritten(self):
        for field in ["Sentence", "MiscInfo"]:
            with self.subTest(field=field):
                note = self.add()
                self.step()
                self.step()
                note[field] = "Edited"
                self.drain()
                self.assertNotIn('class="sentence-translation"', note["MiscInfo"])
                self.assertIn("Skipped notes edited", self.warning.call_args[0][0])

    def test_failure_is_reported_and_next_note_still_runs(self):
        self.translate.side_effect = [RuntimeError("HTTP 429"), "Success"]
        first = self.add(1)
        second = self.add(2)
        self.drain()
        self.assertEqual(first["MiscInfo"], "Source title")
        self.assertIn("Success", second["MiscInfo"])
        self.assertIn("HTTP 429", self.warning.call_args[0][0])
        self.assertFalse(self.addon._automatic_running)

    def test_collection_switch_does_not_write_to_new_collection(self):
        note = self.add()
        self.step()
        self.step()
        self.mw.col = SimpleNamespace()
        self.drain()
        self.assertEqual(note["MiscInfo"], "Source title")
        self.assertIn("collection changed", self.warning.call_args[0][0])

    def test_manual_action_still_requires_confirmation(self):
        self.notes[1] = Note(1)
        self.ask.return_value = False
        self.addon._run(self.mw, [1])
        self.drain()
        self.ask.assert_called_once()
        self.translate.assert_not_called()

    def test_service_rejects_empty_and_incomplete_responses(self):
        for content, reason in [("", "stop"), (None, "stop"), ("Partial", "length"), ("Blocked", "content_filter")]:
            response = io.BytesIO(json.dumps({"choices": [{"message": {"content": content}, "finish_reason": reason}]}).encode())
            with self.subTest(content=content, reason=reason), patch("urllib.request.urlopen", return_value=response):
                with self.assertRaises(ValueError):
                    self.real_translate("Test", self.config)


if __name__ == "__main__":
    unittest.main()
