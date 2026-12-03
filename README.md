# GWEB — Literate programming for Go

[![CI](https://github.com/sjnam/gweb/actions/workflows/ci.yml/badge.svg)](https://github.com/sjnam/gweb/actions/workflows/ci.yml)
[![License: Unlicense](https://img.shields.io/badge/license-Unlicense-blue.svg)](LICENSE)

**GWEB** is a [literate programming](https://www-cs-faculty.stanford.edu/~knuth/lp.html)
system for Go, modeled closely on Donald Knuth and Silvio Levy's **CWEB**. You write
one `.gw` file that interleaves TeX documentation with Go code, and two tools turn it
into a program or a typeset document:

| CWEB       | GWEB       | purpose                                             |
|------------|------------|-----------------------------------------------------|
| `ctangle`  | `gtangle`  | extract compilable source (`.go`) for the machine   |
| `cweave`   | `gweave`   | produce a typeset document (`.tex` → PDF) for people |

## Install

You need Go and a TeX distribution such as [TeX Live](https://tug.org/texlive/) or
MacTeX. From a checkout:

```sh
./install.sh                           # into /usr/local (may need sudo)
./install.sh --prefix="$HOME/.local"   # or a prefix of your own
```

This installs both commands, the TeX macros, and the man page; `./install.sh --help`
lists the options.

## Usage

```sh
gtangle foo.gw    # -> foo.go
gweave  foo.gw    # -> foo.tex
pdftex  foo.tex   # -> foo.pdf
```

Both commands take an optional change file, as in `gtangle foo.gw foo.ch`, which
patches the web without editing it. Compiler errors and panic traces point at lines of
the `.gw` file, not the generated Go.

For webs written in Korean, put `\input kotexgweb` at the top, typeset with `luatex`,
and install these fonts: [Noto Serif CJK KR][noto-serif], [Noto Sans CJK KR][noto-sans],
and [Noto Sans Mono CJK KR][noto-mono].

[noto-serif]: https://github.com/notofonts/noto-cjk/releases/download/Serif2.003/08_NotoSerifCJKkr.zip
[noto-sans]: https://github.com/notofonts/noto-cjk/releases/download/Sans2.004/07_NotoSansCJKkr.zip
[noto-mono]: https://github.com/notofonts/noto-cjk/releases/download/Sans2.004/12_NotoSansMonoCJKkr.zip

## Documentation

* **Manual** — [gwebman.tex](gwebman.tex) (`make manual`), or in Korean
  [gwebman-ko.tex](gwebman-ko.tex) (`make manual-ko`)
* **File format** — [format.md](format.md), every control code
* **Editor support** — [editors/vscode](editors/vscode), a VS Code extension

## Examples and related projects

Small examples are in [examples/](examples). Larger work, mostly Knuth's programs
translated into Go with Korean commentary:

* [gweb-examples](https://github.com/sjnam/gweb-examples) — some forty literate programs
* [tex-the-program](https://github.com/sjnam/tex-the-program) — *TeX: The Program*
* [metafont-the-program](https://github.com/sjnam/metafont-the-program) —
  *METAFONT: The Program*
* [go-mmix](https://github.com/sjnam/go-mmix) — MMIXware
* [go-sgb](https://github.com/sjnam/go-sgb) — the Stanford GraphBase
* [go-advent](https://github.com/sjnam/go-advent) — Colossal Cave Adventure, playable in
  Korean

**GWEB**'s sister program [gtwill](https://github.com/sjnam/gtwill), the counterpart of
Knuth's CTWILL, typesets a web as a book with a mini-index on every right-hand page.

## Development

**GWEB** is written in itself, so edit the `.gw` files, not the generated Go.

```sh
make build        # build bin/gtangle and bin/gweave
make test         # run the tests
make tangle       # regenerate the Go from the .gw sources
make bootstrap    # check that GWEB reproduces itself
```

On a fresh checkout, build with `make` rather than `go build ./...`: the Go for `gweave`
is generated, not committed.

## License

Public domain, under [the Unlicense](LICENSE).
