# xterm.js, vendored

The terminal pane (`../terminal.js`) is drawn with [xterm.js](https://github.com/xtermjs/xterm.js). It is the one library in the window's page, an exception to its no-libraries rule (see the README's "How it is put together").

These files are the published packages' own, unchanged:

| File | Package | From it |
|---|---|---|
| `xterm.js` | `@xterm/xterm` 6.0.0 | `lib/xterm.js` |
| `xterm.css` | `@xterm/xterm` 6.0.0 | `css/xterm.css` |
| `LICENSE` | `@xterm/xterm` 6.0.0 | `LICENSE` (MIT) |
| `addon-fit.js` | `@xterm/addon-fit` 0.11.0 | `lib/addon-fit.js` |
| `LICENSE-addon-fit` | `@xterm/addon-fit` 0.11.0 | `LICENSE` (MIT) |

The packages' npm integrity:

- `@xterm/xterm@6.0.0`: `sha512-TQwDdQGtwwDt+2cgKDLn0IRaSxYu1tSUjgKarSDkUM0ZNiSRXFpjxEsvc/Zgc5kq5omJ+V0a8/kIM2WD3sMOYg==`
- `@xterm/addon-fit@0.11.0`: `sha512-jYcgT6xtVYhnhgxh3QgYDnnNMYTcf8ElbxxFzX0IZo+vabQqSPAjC3c1wJrKB5E19VwQei89QCiZZP86DCPF7g==`

SHA-256 of the files here:

```text
14903579ff54664cd72f8e8699e6961a6272c21863ec1c3b118cdc8af5d4a972  xterm.js
854a7c0fb70e8b1a083c16797ab827299fb18744f5ad34f227b48337e33293c6  xterm.css
ba3ea256ce0620a0992a197d6c9baea64823fc93d8da07a9e366ca9943c18527  addon-fit.js
```

To move to another release, `npm pack` both packages, check their integrity against `npm view <package>@<version> dist.integrity`, copy the same five files over these, update this table, and run the tests: `TerminalPaneTests` drive the page's pane through xterm itself. The `sourceMappingURL` lines point at map files that are not shipped; the page never asks for them.
