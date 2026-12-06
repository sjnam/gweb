# GWEB support for Emacs

`gweb-mode`, a major mode for [GWEB](https://github.com/sjnam/gweb)
literate-programming files (`.gw` webs and their `.ch` change files):
syntax highlighting, jumps to section and Go definitions and references,
section-name completion, and tangle on save. It does what the
[VS Code extension](../vscode) does, without needing an LSP client.

## Features

**Syntax highlighting** for the control codes (section openers with their
titles, code starts, `@<name@>` references and definitions, directives,
includes, index entries and other control texts, `@@`, `@%`, and change-file
`@x`/`@y`/`@z`), **Go** in every code part and in `|…|` spans, and light **TeX**
in the commentary.

**`M-.` and `M-?` through xref** (and `M-,` to come back):

* On a `@<section name@>`, `M-.` goes to its `@<section name@>=` definition;
  a name defined in several pieces lists them all, and `prefix...`
  abbreviations resolve. `M-?` lists every use of the name.
* On an identifier in a code part, `M-.` goes to its Go definition and `M-?`
  lists its references. gtangle writes a `//line file.gw:N` directive for
  virtually every line of its output, so the tangled `.go` next to the web is a
  line-accurate source map back to it. The mode maps point through that table
  to the `.go`, asks `gopls definition` (or `gopls references`) on the command
  line, and maps the answer back, into whichever web the code came from.
  Definitions in plain Go (the standard library, dependencies) open as they
  are.

**`C-c C-d`** shows what gopls says about the identifier at point (its
declaration and doc comment). On a section name, eldoc says where it is
defined.

**Section-name completion.** Typing `@<` offers every section name declared or
defined so far, in this web and in the files it `@i`-includes, annotated with
where it is defined; accepting one completes `name@>`, replacing the rest of a
name when point is inside one. `C-M-i` brings the completions back.

**Tangle on save.** Saving a `.gw` re-runs gtangle in the background so the
source map stays fresh, but only for a web whose tangled `.go` already exists;
`C-c C-t` (`gweb-tangle`) tangles one for the first time. gtangle is run so
that the `//line` paths it records keep the form they had.

**`C-c C-g`** (`gweb-goto-go`) visits the same place in the tangled `.go`, and
`M-x gweb-goto-go` in a tangled `.go` goes back to the web. With eglot or
lsp-mode in the `.go`, this puts rename and the rest of it one command away.

**Also:** imenu lists the starred sections and the named code parts, `M-q`
fills commentary and leaves code alone, and `M-;` comments with `@%`.

## Requirements

* Emacs 28.1 or later.
* **gtangle** and **gopls** on your `PATH`.
* The tangled `.go` next to the `.gw` (the normal GWEB workflow). Go
  definitions are found from the **last saved** state of the web.

## Installing

```elisp
(add-to-list 'load-path "/path/to/gweb/editors/emacs")
(require 'gweb-mode)
```

or, with use-package,

```elisp
(use-package gweb-mode
  :load-path "/path/to/gweb/editors/emacs")
```

or straight from the repository, on Emacs 30 or later:

```elisp
(package-vc-install '(gweb-mode :url "https://github.com/sjnam/gweb"
                                :lisp-dir "editors/emacs"))
```

## Settings

`M-x customize-group RET gweb`:

| option | default | meaning |
|---|---|---|
| `gweb-gtangle-program` | `"gtangle"` | gtangle executable |
| `gweb-gopls-program` | `"gopls"` | gopls executable |
| `gweb-tangle-on-save` | `t` | re-tangle a saved web whose `.go` exists |
| `gweb-complete-on-at-lt` | `t` | offer section names on `@<` |

The faces are in the same group (`gweb-title-face`, `gweb-section-def-face`,
`gweb-section-ref-face`, and so on).

## Mode detection

`.gw` files are GWEB; a `.ch` file is GWEB when a `.gw` of the same name sits
beside it.

## Limitations

* Positions are mapped by line (exactly, via `//line`) and by identifier
  occurrence within the line, since gofmt re-indents; on rare heavily
  transformed lines a jump may land at the start of the right line.
* Each Go jump starts a fresh gopls, so it takes a second or so.
* Section names that span lines are not recognized.
