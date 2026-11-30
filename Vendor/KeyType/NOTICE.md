# Vendored KeyType Packages

The following Swift packages in this directory are vendored from
[johnbean393/KeyType](https://github.com/johnbean393/KeyType) under the MIT License
(see [LICENSE](./LICENSE)):

- `AutocompleteCore`
- `AppCompatibility`
- `MacContextCapture`
- `TextInsertion`

Source commit: `21df2cc1f5271d3712d567e3c2491ac09174caf3` (2026-08-29).

## Local Modifications

- `MacContextCapture/Sources/MacContextCapture/Accessibility/FocusedFieldReader.swift`:
  included `"AXSearchField"` in `isTextRole`, and required `kAXFocusedAttribute == true` on
  descendant text elements when walking `AXWebArea` so unfocused page inputs (e.g. Google Meet's
  "Ask Gemini" bar) never trigger suggestions until actively clicked.
- `MacContextCapture/Sources/MacContextCapture/Accessibility/FocusedFieldReader+ElementResolution.swift`:
  added additive public helpers (`focusedTextElement()`, `focusedSnapshotAndElement()`,
  and `resolveTextElement(for:)`) so Prefill can collect sibling AX context around the
  resolved focused text element without changing any existing KeyType APIs.
