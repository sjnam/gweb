# GWEB support for Vim and Neovim

Support for [GWEB](https://github.com/sjnam/gweb) literate-programming files
(`.gw` webs and their `.ch` change files): syntax highlighting, jumps to
section and Go definitions, section-name completion, and tangle on save. It does
what the [VS Code extension](../vscode) does, without needing an LSP client.

## Features

**Syntax highlighting** for the control codes (section openers with their
titles, code starts, `@<name@>` references and definitions, directives,
includes, index entries and other control texts, `@@`, `@%`, and change-file
`@x`/`@y`/`@z`), with **Go** from Vim's own `syntax/go.vim` in every code part
and in `|…|` spans, and light **TeX** in the commentary.

**Jump to a definition with `CTRL-]`** (and `g]`, `CTRL-W ]`, and `CTRL-T` to
come back, since the plugin is a `'tagfunc'`):

* On a `@<section name@>`, the jump goes to its `@<section name@>=`
  definition; a name defined in several pieces lists them all (`:tselect`), and
  `prefix...` abbreviations resolve.
* On an identifier in a code part, the jump goes to its Go definition.
  gtangle writes a `//line file.gw:N` directive for virtually every line of its
  output, so the tangled `.go` next to the web is a line-accurate source map
  back to it. The plugin maps the cursor through that table to the `.go`, asks
  `gopls definition` on the command line, and maps the answer back, into
  whichever web the code came from. Definitions in plain Go (the standard
  library, dependencies) open as they are.
* Anywhere else, the tags files are used as usual.

**`K`** shows what gopls says about the identifier under the cursor (its
declaration and doc comment), or where a section is defined.

**Section-name completion.** Typing `@<` pops up every section name declared or
defined so far, in this web and in the files it `@i`-includes, defined names
first; accepting one completes `name@>`. `CTRL-X CTRL-O` brings the menu back.

**Tangle on save.** Writing a `.gw` re-runs gtangle in the background so the
source map stays fresh, but only for a web whose tangled `.go` already exists;
`:GwebTangle` tangles one for the first time. gtangle is run so that the
`//line` paths it records keep the form they had.

**`:GwebGo`** opens the same place in the tangled `.go`, and from a tangled
`.go` goes back to the web. With an LSP client of your own, this puts rename,
references and the rest of it one command away.

## Requirements

* Vim 8.2 or Neovim 0.5 (for `'tagfunc'`).
* **gtangle** and **gopls** on your `PATH`.
* The tangled `.go` next to the `.gw` (the normal GWEB workflow). Go
  definitions are found from the **last written** state of the web.

## Installing

With Vim's own packages, link (or copy) this directory into a `start`
directory:

```sh
mkdir -p ~/.vim/pack/gweb/start
ln -s /path/to/gweb/editors/vim ~/.vim/pack/gweb/start/gweb
# Neovim: ~/.local/share/nvim/site/pack/gweb/start/gweb
```

With vim-plug: `Plug 'sjnam/gweb', { 'rtp': 'editors/vim' }`.

`filetype plugin on` and `syntax on` must be in your vimrc (Neovim has them on
by default).

## Settings

| variable | default | meaning |
|---|---|---|
| `g:gweb_gtangle` | `'gtangle'` | gtangle executable |
| `g:gweb_gopls` | `'gopls'` | gopls executable |
| `g:gweb_tangle_on_save` | `1` | re-tangle a written web whose `.go` exists |
| `g:gweb_complete_on_at_lt` | `1` | open the completion menu on `@<` |

## Filetype detection

`.gw` files are GWEB; a `.ch` file is GWEB when a `.gw` of the same name sits
beside it.

## Limitations

* Positions are mapped by line (exactly, via `//line`) and by identifier
  occurrence within the line, since gofmt re-indents; on rare heavily
  transformed lines a jump may land at the start of the right line.
* Each Go jump starts a fresh gopls, so it takes a second or so.
* Section names that span lines are not recognized.
