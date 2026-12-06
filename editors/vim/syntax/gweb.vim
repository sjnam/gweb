" GWEB literate programs: the control codes, Go in every code part and in
" |...| spans, and light TeX in the commentary.

if exists('b:current_syntax')
  finish
endif

" Go, from Vim's own syntax/go.vim, for the code parts and |...| spans.
syntax include @gwebGo syntax/go.vim
unlet! b:current_syntax

" Go's interpreted-string and rune literals never span lines.  Vim's go.vim
" lets them, so a stray quote -- an apostrophe in a section name, say -- would
" run on to the next quote anywhere, pages away.  Read them one line at a time.
syntax clear goString goCharacter
syntax region goString start=+"+ skip=+\\\\\|\\"+ end=+"+ oneline contained contains=@goStringGroup
syntax region goCharacter start=+'+ skip=+\\\\\|\\'+ end=+'+ oneline contained contains=@goCharacterGroup
syntax cluster gwebGo add=goString,goCharacter

" Light TeX for the commentary and limbo.
syntax match gwebTeXComment /\\\@<!%.*$/ contains=@Spell
syntax match gwebTeXCommand /\\\a\+/
syntax match gwebTeXCommand /\\[^a-zA-Z]/
syntax region gwebMath matchgroup=gwebMathDelim start=/\\\@<!\$\$/ end=/\$\$/ contains=gwebTeXCommand,gwebInline,@gwebCodes
syntax region gwebMath matchgroup=gwebMathDelim start=/\\\@<!\$\$\@!/ skip=/\\\$/ end=/\$/ contains=gwebTeXCommand,gwebInline,@gwebCodes

" |...| spans: Go inside the commentary.  keepend lets the closing bar end
" whatever Go has opened, so |func f() {| does not swallow the rest.
syntax region gwebInline matchgroup=gwebInlineDelim start=/\\\@<!|/ end=/|/ keepend contains=@gwebCodes,@gwebGo

" Control codes that may appear anywhere.
syntax region gwebIndex matchgroup=gwebControl start=/@[\^.:]/ end=/@>/ oneline
syntax region gwebVerbatim matchgroup=gwebControl start=/@=/ end=/@>/ oneline
syntax region gwebTeXPart matchgroup=gwebControl start=/@t/ end=/@>/ oneline
syntax region gwebIgnored matchgroup=gwebControl start=/@q/ end=/@>/ oneline
syntax match gwebSectionRef /@<\%([^@]\|@@\)\{-}@>/
syntax match gwebAtAt /@@/
syntax match gwebAtComment /@%.*$/
syntax match gwebPunct /@[&,/|#!+;\[\]]/
syntax match gwebChange /^\s*@[xyz]\s*$/
syntax cluster gwebCodes contains=gwebIndex,gwebVerbatim,gwebTeXPart,gwebIgnored,gwebSectionRef,gwebAtAt,gwebAtComment,gwebPunct,gwebChange

" Section openers: @* (with its title, up to the first period), @*N, and @ .
syntax match gwebStar /^\s*@\*\+\d*/ nextgroup=gwebTitle skipwhite
syntax match gwebTitle /[^.]*\./ contained contains=gwebTeXCommand,gwebInline,@gwebCodes
syntax match gwebOpener /^\s*@\%(\s\|$\)\@=/

" The definition part.
syntax match gwebDirective /^\s*@[dfs]\s\@=/
syntax match gwebInclude /^\s*@i\s.*$/

" A code part: @c or @p, @<name@>=, or @(file@>=, perhaps after an opener on
" the same line, runs to the next section opener.
syntax region gwebCode
      \ start=/^\s*\%(@\s\+\)\=\zs\ze\%(@[cp]\%(\s\|$\)\|@[<(]\%([^@]\|@@\)\{-}@>\s*=\)/
      \ end=/^\ze\s*@\%(\*\|\s\|$\)/
      \ keepend contains=gwebCodeStart,gwebSectionDef,gwebFileDef,@gwebCodes,@gwebGo
syntax match gwebCodeStart /@[cp]\%(\s\|$\)\@=/ contained
syntax match gwebSectionDef /@<\%([^@]\|@@\)\{-}@>\ze\s*=\%(=\)\@!/ contained
syntax match gwebFileDef /@(\%([^@]\|@@\)\{-}@>\ze\s*=/ contained

highlight default link gwebStar       Statement
highlight default link gwebTitle      Title
highlight default link gwebOpener     Statement
highlight default link gwebCodeStart  PreProc
highlight default link gwebSectionDef Function
highlight default link gwebFileDef    Function
highlight default link gwebSectionRef Identifier
highlight default link gwebDirective  PreProc
highlight default link gwebInclude    Include
highlight default link gwebControl    Special
highlight default link gwebIndex      Comment
highlight default link gwebVerbatim   String
highlight default link gwebTeXPart    Special
highlight default link gwebIgnored    Comment
highlight default link gwebAtAt       SpecialChar
highlight default link gwebAtComment  Comment
highlight default link gwebPunct      Special
highlight default link gwebChange     PreProc
highlight default link gwebTeXComment Comment
highlight default link gwebTeXCommand Statement
highlight default link gwebMathDelim  Special
highlight default link gwebMath       Special
highlight default link gwebInlineDelim Delimiter

syntax sync fromstart

let b:current_syntax = 'gweb'
