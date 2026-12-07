Translates note sentences with an OpenAI-compatible chat completions endpoint
and appends them to the translation field.

- `base_url`: endpoint up to `/chat/completions`, such as
  `https://<resource>.services.ai.azure.com/openai/v1`.
- `api_key`: stored by Anki in this add-on's `meta.json`, outside the dotfiles.
- `model`: model or deployment name.
- `auto_translate_new_notes`: automatically translates newly added Lapis notes
  matching `search`, including notes added through Yomitan/AnkiConnect. Enabled
  by default; sends sentence text to the configured endpoint without a per-note
  prompt and may incur usage charges. Imports, syncs, and existing notes do not
  trigger it. Restart Anki after installing an add-on update.
- `search`: notes used by **Tools > Translate Sentences**. The browser's
  **Notes > Translate Sentences** uses the selected notes instead.

Notes whose translation field already contains a translation are skipped;
remove the `sentence-translation` block to translate again.

New-note requests run one at a time in the background. Existing field contents
are preserved, and a translation is skipped if its sentence or destination has
changed while the request was in flight. Errors are reported; failed notes can
be retried from the browser's **Notes > Translate Sentences** action. Wait for
translation to finish before syncing or closing Anki.
