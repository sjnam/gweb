" GWEB support for Vim and Neovim: the functions behind ftplugin/gweb.vim.
"
" gtangle writes a `//line file.gw:N` directive for virtually every line of its
" output, so the tangled .go next to a .gw is a line-accurate source map back to
" the web.  A jump to a Go definition from a .gw code part is mapped through that
" table to the tangled .go, answered by `gopls definition` (its command-line
" form, so no LSP client is needed), and mapped back the same way.  Section names
" (@<name@>) are resolved here, without gopls.  This is the logic of the VS Code
" extension's weblib.js, written again in Vim script.

let s:save_cpo = &cpo
set cpo&vim

" ---------------------------------------------------------------------------
" @<section name@> spans.

" s:Canon mirrors the parser: whitespace runs collapse to one space, ends
" trimmed.
function! s:Canon(s) abort
  return substitute(trim(a:s), '\s\+', ' ', 'g')
endfunction

" gweb#Spans finds every @<...@> on one line, as a list of
" {name, start, end, isdef} with 0-based byte columns, end just past the `@>`.
" `@@` is a literal at-sign both outside and inside a name.  A span followed by
" `=` (but not `==`) is a definition.
function! gweb#Spans(line) abort
  let spans = []
  let n = strlen(a:line)
  let i = stridx(a:line, '@')
  while i >= 0 && i < n
    let c = a:line[i + 1]
    if c ==# '@'
      let i = stridx(a:line, '@', i + 2)
      continue
    endif
    if c !=# '<'
      let i = stridx(a:line, '@', i + 1)
      continue
    endif
    let j = i + 2
    let name = ''
    let closed = 0
    while j < n
      if a:line[j] ==# '@'
        let d = a:line[j + 1]
        if d ==# '@'
          let name .= '@'
          let j += 2
          continue
        endif
        if d ==# '>'
          let closed = 1
          break
        endif
      endif
      let name .= a:line[j]
      let j += 1
    endwhile
    if !closed
      break
    endif
    let end = j + 2
    let isdef = strpart(a:line, end) =~# '^[ \t]*=\%(=\)\@!'
    call add(spans, {'name': s:Canon(name), 'start': i, 'end': end, 'isdef': isdef})
    let i = stridx(a:line, '@', end)
  endwhile
  return spans
endfunction

" s:Index scans a list of lines: the definition sites keyed by (unresolved)
" name, as {name: [lnum, ...]} with 1-based line numbers, and the full
" (unabbreviated) names, needed to resolve `prefix...` abbreviations.
function! s:Index(lines) abort
  let defs = {}
  let full = {}
  let lnum = 0
  for line in a:lines
    let lnum += 1
    if stridx(line, '@<') < 0
      continue
    endif
    for s in gweb#Spans(line)
      if s.name !~# '\.\.\.$'
        let full[s.name] = 1
      endif
      if s.isdef
        if !has_key(defs, s.name)
          let defs[s.name] = []
        endif
        call add(defs[s.name], lnum)
      endif
    endfor
  endfor
  return {'defs': defs, 'full': keys(full)}
endfunction

" s:Resolve expands a `prefix...` abbreviation to the unique full name that
" begins with the prefix; a full name resolves to itself; an ambiguous or
" unmatched abbreviation resolves to ''.
function! s:Resolve(name, full) abort
  if a:name !~# '\.\.\.$'
    return a:name
  endif
  let prefix = substitute(a:name, '\s*\.\.\.$', '', '')
  let m = filter(copy(a:full), 'strpart(v:val, 0, strlen(prefix)) ==# prefix')
  return len(m) == 1 ? m[0] : ''
endfunction

" s:DefSites: the sorted line numbers defining (possibly abbreviated) `name`,
" resolving abbreviations on both sides.
function! s:DefSites(name, index) abort
  let canon = s:Resolve(a:name, a:index.full)
  if canon ==# ''
    return []
  endif
  let sites = []
  for [def, lnums] in items(a:index.defs)
    if s:Resolve(def, a:index.full) ==# canon
      call extend(sites, lnums)
    endif
  endfor
  return sort(sites, 'n')
endfunction

" s:SpanAtCursor: the @<...@> span under the cursor, or {}.
function! s:SpanAtCursor() abort
  let col = col('.') - 1
  for s in gweb#Spans(getline('.'))
    if col >= s.start && col < s.end
      return s
    endif
  endfor
  return {}
endfunction

" s:Includes: the file names named by @i lines (quoted or bare), in order.
function! s:Includes(lines) abort
  let out = []
  for line in a:lines
    let m = matchlist(line, '^[ \t]*@i[ \t]\+\%("\([^"]\+\)"\|\(\S\+\)\)')
    if !empty(m)
      call add(out, m[1] !=# '' ? m[1] : m[2])
    endif
  endfor
  return out
endfunction

" ---------------------------------------------------------------------------
" //line directives.
"
" Go's semantics: a comment `//line file:N` in column 1 declares that the NEXT
" line came from file:N; following lines increment N until the next directive.

let s:origins = {}   " gopath -> {'time': ftime, 'origins': [...]}

" s:Origins: for a .go file, a list indexed by 1-based line number holding
" [file, line] or [] (directive lines and any preamble); [] when the file has no
" directives.  Cached on the file's modification time.
function! s:Origins(gopath) abort
  let t = getftime(a:gopath)
  let hit = get(s:origins, a:gopath, {})
  if !empty(hit) && hit.time == t
    return hit.origins
  endif
  let origins = []
  if t >= 0
    let lines = readfile(a:gopath)
    if match(lines, '^//line ') >= 0
      let origins = [[]]
      let cur = []
      for line in lines
        let m = matchlist(line, '^//line \(.\{-1,}\):\(\d\+\)\%(:\d\+\)\=$')
        if !empty(m)
          let cur = [m[1], str2nr(m[2])]
          call add(origins, [])
        elseif !empty(cur)
          call add(origins, copy(cur))
          let cur[1] += 1
        else
          call add(origins, [])
        endif
      endfor
    endif
  endif
  let s:origins[a:gopath] = {'time': t, 'origins': origins}
  return origins
endfunction

" s:MatchesW: does a //line path refer to the web at wpath?  The path gtangle
" records is whatever it was invoked with, so try it against the .go file's
" directory, then fall back to a basename match.
function! s:MatchesW(ofile, godir, wpath) abort
  if fnamemodify(a:ofile, ':p') ==# a:wpath
    return 1
  endif
  if simplify(a:godir . '/' . a:ofile) ==# a:wpath
    return 1
  endif
  return fnamemodify(a:ofile, ':t') ==# fnamemodify(a:wpath, ':t')
endfunction

" s:Maps: for the web at wpath, every .go in its directory whose //line
" directives mention it, as a list of {'go': path, 'map': {wline: [goline...]}}.
function! s:Maps(wpath) abort
  let dir = fnamemodify(a:wpath, ':h')
  let entries = []
  for go in glob(dir . '/*.go', 1, 1)
    let origins = s:Origins(go)
    let w2g = {}
    let gl = 0
    for o in origins
      if !empty(o) && s:MatchesW(o[0], dir, a:wpath)
        let w2g[o[1]] = get(w2g, o[1], []) + [gl]
      endif
      let gl += 1
    endfor
    if !empty(w2g)
      call add(entries, {'go': go, 'map': w2g, 'origins': origins})
    endif
  endfor
  return entries
endfunction

" s:OriginPath: the path in a //line directive, resolved to a real file.
function! s:OriginPath(ofile, godir) abort
  for c in [simplify(a:godir . '/' . a:ofile), fnamemodify(a:ofile, ':p'),
        \ a:godir . '/' . fnamemodify(a:ofile, ':t')]
    if filereadable(c)
      return c
    endif
  endfor
  return ''
endfunction

" ---------------------------------------------------------------------------
" Identifier occurrences.  gofmt re-indents the tangled code, so columns in the
" .go differ from the .gw; lines map exactly, and within a line the identifier
" is found by text, matching the occurrence ordinal so `x = x + 1` resolves the
" right `x`.  Columns are 0-based bytes.

function! s:Occurrences(text, word) abort
  let cols = []
  let pat = '\C\V\<' . escape(a:word, '\') . '\>'
  let start = 0
  while 1
    let p = match(a:text, pat, start)
    if p < 0
      break
    endif
    call add(cols, p)
    let start = p + strlen(a:word)
  endwhile
  return cols
endfunction

function! s:OccurrenceAt(text, word, col) abort
  let i = 0
  for c in s:Occurrences(a:text, a:word)
    if a:col >= c && a:col <= c + strlen(a:word)
      return i
    endif
    let i += 1
  endfor
  return -1
endfunction

function! s:PickOccurrence(text, word, n) abort
  let cols = s:Occurrences(a:text, a:word)
  if empty(cols)
    return -1
  endif
  return cols[max([0, min([a:n, len(cols) - 1])])]
endfunction

" s:WordAtCursor: [word, 0-based byte column of its start], or ['', -1].
function! s:WordAtCursor() abort
  let line = getline('.')
  let col = col('.') - 1
  let pat = '\k*\%' . (col + 1) . 'c\k\+'
  let [w, s, e] = matchstrpos(line, pat)
  if s < 0
    return ['', -1]
  endif
  return [w, s]
endfunction

" ---------------------------------------------------------------------------
" Forwarding to gopls.

" s:ToGo maps the identifier under the cursor to [gopath, goline, gocol]
" (1-based line and byte column), or [] when the line has no tangled code.
function! s:ToGo(word, wcol) abort
  let wpath = expand('%:p')
  let lnum = line('.')
  let occ = s:OccurrenceAt(getline('.'), a:word, a:wcol)
  for e in s:Maps(wpath)
    let lines = readfile(e.go)
    for gl in get(e.map, lnum, [])
      if gl > len(lines)
        continue
      endif
      let c = s:PickOccurrence(lines[gl - 1], a:word, occ >= 0 ? occ : 0)
      if c >= 0
        return [e.go, gl, c + 1]
      endif
    endfor
  endfor
  return []
endfunction

function! s:UriPath(uri) abort
  let p = substitute(a:uri, '^file://', '', '')
  return substitute(p, '%\(\x\x\)', '\=nr2char(str2nr(submatch(1), 16))', 'g')
endfunction

" s:Gopls asks `gopls definition -json` about a position in a .go file and
" returns the decoded answer, or {} with the error in s:goplsError.
let s:goplsError = ''
function! s:Gopls(gopath, line, col) abort
  let gopls = get(g:, 'gweb_gopls', 'gopls')
  let cmd = shellescape(gopls) . ' definition -json '
        \ . shellescape(a:gopath . ':' . a:line . ':' . a:col)
  let out = system(cmd)
  if v:shell_error
    let s:goplsError = trim(out)
    return {}
  endif
  try
    return json_decode(out)
  catch
    let s:goplsError = 'gopls: cannot read its answer'
    return {}
  endtry
endfunction

" s:Back maps a gopls span back: a place in a tangled .go whose line has a
" //line origin becomes [wpath, line, col] in the web; anything else (the
" standard library, plain Go packages) is returned as it came.  1-based.
function! s:Back(span) abort
  let path = s:UriPath(a:span.uri)
  let line = a:span.start.line
  let col = a:span.start.column
  if path =~# '\.go$'
    let origins = s:Origins(path)
    let o = line < len(origins) ? origins[line] : []
    if !empty(o)
      let wpath = s:OriginPath(o[0], fnamemodify(path, ':h'))
      if wpath !=# ''
        let goline = readfile(path, '', line)[line - 1]
        let word = strpart(goline, col - 1, a:span.end.column - col)
        let occ = s:OccurrenceAt(goline, word, col - 1)
        let wlines = readfile(wpath, '', o[1])
        let wcol = 1
        if len(wlines) >= o[1]
          let c = s:PickOccurrence(wlines[o[1] - 1], word, occ >= 0 ? occ : 0)
          if c >= 0
            let wcol = c + 1
          endif
        endif
        return [wpath, o[1], wcol]
      endif
    endif
  endif
  return [path, line, col]
endfunction

" s:Define: gopls's answer for the identifier under the cursor, or {}.
function! s:Define() abort
  let [word, wcol] = s:WordAtCursor()
  if word ==# ''
    return {}
  endif
  let g = s:ToGo(word, wcol)
  if empty(g)
    let s:goplsError = 'gweb: no tangled code for this line (save, or :GwebTangle)'
    return {}
  endif
  return s:Gopls(g[0], g[1], g[2])
endfunction

" ---------------------------------------------------------------------------
" 'tagfunc': CTRL-], g], :tjump and the tag stack.  On a @<section name@>, the
" tags are its definitions; on an identifier in a code part, the definition
" gopls finds.  Anything else falls back to the tags files.

function! gweb#TagFunc(pattern, flags, info) abort
  if a:flags !~# 'c'
    return v:null
  endif
  let span = s:SpanAtCursor()
  if !empty(span)
    let index = s:Index(getline(1, '$'))
    let file = expand('%:p')
    return map(s:DefSites(span.name, index),
          \ '{"name": a:pattern, "filename": file, "cmd": string(v:val)}')
  endif
  let ans = s:Define()
  if empty(ans)
    if s:goplsError !=# ''
      echohl WarningMsg | echomsg s:goplsError | echohl None
    endif
    return v:null
  endif
  let [file, line, col] = s:Back(ans.span)
  return [{'name': a:pattern, 'filename': file,
        \ 'cmd': 'call cursor(' . line . ',' . col . ')'}]
endfunction

" ---------------------------------------------------------------------------
" K (through 'keywordprg'): what gopls says about the identifier, or where a
" section is defined.

function! gweb#Doc() abort
  let span = s:SpanAtCursor()
  if !empty(span)
    let index = s:Index(getline(1, '$'))
    let sites = s:DefSites(span.name, index)
    let name = s:Resolve(span.name, index.full)
    let text = empty(sites)
          \ ? ['<' . span.name . '> -- no definition found in this file']
          \ : ['<' . (name !=# '' ? name : span.name) . '> -- defined at line '
          \     . join(sites, ', ')]
  else
    let ans = s:Define()
    if empty(ans)
      echohl WarningMsg | echomsg s:goplsError | echohl None
      return
    endif
    let text = split(get(ans, 'description', ''), "\n")
  endif
  call s:Show(text)
endfunction

function! s:Show(text) abort
  if exists('*popup_atcursor')
    call popup_atcursor(a:text, {'border': [], 'padding': [0, 1, 0, 1],
          \ 'moved': 'any', 'maxwidth': 80})
  elseif exists('*nvim_open_win')
    let buf = nvim_create_buf(v:false, v:true)
    call nvim_buf_set_lines(buf, 0, -1, v:true, a:text)
    let width = min([80, max(map(copy(a:text), 'strdisplaywidth(v:val)')) + 1])
    let win = nvim_open_win(buf, v:false, {'relative': 'cursor', 'row': 1,
          \ 'col': 0, 'width': max([width, 1]), 'height': len(a:text),
          \ 'style': 'minimal', 'border': 'single'})
    execute 'autocmd CursorMoved,InsertEnter,BufLeave <buffer> ++once'
          \ 'silent! call nvim_win_close(' . win . ', v:true)'
  else
    echo join(a:text, "\n")
  endif
endfunction

" ---------------------------------------------------------------------------
" :GwebGo -- the same place in the tangled .go, and back.  Useful with an LSP
" client of your own: rename, references and the rest work in the .go.

function! gweb#GotoGo() abort
  let path = expand('%:p')
  if path =~# '\.go$'
    let o = get(s:Origins(path), line('.'), [])
    if empty(o)
      echohl WarningMsg | echomsg 'gweb: this line came from no web' | echohl None
      return
    endif
    let wpath = s:OriginPath(o[0], fnamemodify(path, ':h'))
    if wpath ==# ''
      echohl WarningMsg | echomsg 'gweb: cannot find ' . o[0] | echohl None
      return
    endif
    execute 'edit' fnameescape(wpath)
    call cursor(o[1], 1)
    return
  endif
  let [word, wcol] = s:WordAtCursor()
  let g = word !=# '' ? s:ToGo(word, wcol) : []
  if empty(g)
    for e in s:Maps(path)
      if has_key(e.map, line('.'))
        let g = [e.go, e.map[line('.')][0], 1]
        break
      endif
    endfor
  endif
  if empty(g)
    echohl WarningMsg | echomsg 'gweb: no tangled code for this line' | echohl None
    return
  endif
  execute 'edit' fnameescape(g[0])
  call cursor(g[1], g[2])
endfunction

" ---------------------------------------------------------------------------
" Section-name completion ('omnifunc'): every name declared or defined so far,
" in this web and in the files it @i-includes; defined names first.

function! s:IncludeNames(path, depth, seen, out) abort
  if a:depth > 4 || has_key(a:seen, a:path) || !filereadable(a:path)
    return
  endif
  let a:seen[a:path] = 1
  let lines = readfile(a:path)
  for n in s:Index(lines).full
    call add(a:out, [n, fnamemodify(a:path, ':t')])
  endfor
  for inc in s:Includes(lines)
    call s:IncludeNames(simplify(fnamemodify(a:path, ':h') . '/' . inc),
          \ a:depth + 1, a:seen, a:out)
  endfor
endfunction

" s:OpenStart: the byte column just past an `@<` whose name is still open at
" the end of `prefix`; -1 when the cursor is not inside a section name.
function! s:OpenStart(prefix) abort
  let open = -1
  let i = 0
  let n = strlen(a:prefix)
  while i < n
    if a:prefix[i] ==# '@'
      let c = a:prefix[i + 1]
      if c ==# '@'
        let i += 1
      elseif c ==# '<'
        let open = i + 2
        let i += 1
      elseif c ==# '>'
        let open = -1
        let i += 1
      endif
    endif
    let i += 1
  endwhile
  return open
endfunction

function! gweb#Complete(findstart, base) abort
  if a:findstart
    let s:start = s:OpenStart(strpart(getline('.'), 0, col('.') - 1))
    return s:start < 0 ? -3 : s:start
  endif
  let index = s:Index(getline(1, '$'))
  let words = []
  let seen = {}
  for n in sort(copy(index.full))
    let sites = s:DefSites(n, index)
    let seen[n] = 1
    call add(words, {'word': substitute(n, '@', '@@', 'g') . '@>', 'abbr': n,
          \ 'menu': empty(sites) ? 'not yet defined' : 'line ' . join(sites, ', '),
          \ 'rank': empty(sites) ? 1 : 0})
  endfor
  let incs = []
  let dir = expand('%:p:h')
  let visited = {expand('%:p'): 1}
  for inc in s:Includes(getline(1, '$'))
    call s:IncludeNames(simplify(dir . '/' . inc), 1, visited, incs)
  endfor
  for [n, file] in incs
    if !has_key(seen, n)
      let seen[n] = 1
      call add(words, {'word': substitute(n, '@', '@@', 'g') . '@>', 'abbr': n,
            \ 'menu': 'from ' . file, 'rank': 2})
    endif
  endfor
  let base = s:Canon(a:base)
  call filter(words, 'stridx(v:val.abbr, base) == 0')
  return sort(words, {a, b -> a.rank - b.rank})
endfunction

" Typing `@<` pops the completion menu up at once.
function! gweb#LessThan() abort
  let before = strpart(getline('.'), 0, col('.') - 1)
  if before =~# '@$' && before !~# '\%(^\|[^@]\)\%(@@\)\+$'
    return "<\<C-x>\<C-o>"
  endif
  return '<'
endfunction

" ---------------------------------------------------------------------------
" Tangling.  On save the web is re-tangled so the source map stays fresh, but
" only when tangled output already exists; a web is never tangled for the first
" time behind your back.  :GwebTangle always runs.

let s:running = {}

function! gweb#Tangle(force) abort
  let wpath = expand('%:p')
  if wpath !~# '\.gw$'
    return
  endif
  let maps = s:Maps(wpath)
  if !a:force && (!get(g:, 'gweb_tangle_on_save', 1) || empty(maps))
    return
  endif
  if has_key(s:running, wpath)
    return
  endif
  " Run gtangle the way the existing output was made, so the //line paths it
  " records keep their form: from the directory that the recorded path is
  " relative to, else from the web's own directory.
  let cwd = fnamemodify(wpath, ':h')
  let arg = fnamemodify(wpath, ':t')
  if !empty(maps)
    for o in maps[0].origins
      if !empty(o) && s:MatchesW(o[0], cwd, wpath)
        if o[0] =~# '^/'
          let [cwd, arg] = ['/', o[0]]
        elseif strpart(wpath, strlen(wpath) - strlen(o[0]) - 1) ==# '/' . o[0]
          let [cwd, arg] = [strpart(wpath, 0, strlen(wpath) - strlen(o[0]) - 1), o[0]]
        endif
        break
      endif
    endfor
  endif
  let cmd = [get(g:, 'gweb_gtangle', 'gtangle'), arg]
  let s:running[wpath] = {'out': [], 'cwd': cwd, 'cmd': cmd}
  if has('nvim')
    call jobstart(cmd, {'cwd': cwd,
          \ 'on_stdout': function('s:NvimOut', [wpath]),
          \ 'on_stderr': function('s:NvimOut', [wpath]),
          \ 'on_exit': {id, status, ev -> s:Done(wpath, status)}})
  elseif exists('*job_start')
    call job_start(cmd, {'cwd': cwd,
          \ 'out_cb': {ch, msg -> add(s:running[wpath].out, msg)},
          \ 'err_cb': {ch, msg -> add(s:running[wpath].out, msg)},
          \ 'exit_cb': {job, status -> s:Done(wpath, status)}})
  else
    let out = system('cd ' . shellescape(cwd) . ' && '
          \ . join(map(copy(cmd), 'shellescape(v:val)')) . ' 2>&1')
    let s:running[wpath].out = split(out, "\n")
    call s:Done(wpath, v:shell_error)
  endif
endfunction

function! s:NvimOut(wpath, id, data, ev) abort
  call extend(s:running[a:wpath].out, filter(copy(a:data), 'v:val !=# ""'))
endfunction

function! s:Done(wpath, status) abort
  let r = remove(s:running, a:wpath)
  if a:status != 0
    echohl ErrorMsg
    echomsg 'gtangle failed (in ' . r.cwd . '):'
    for l in r.out
      echomsg l
    endfor
    echohl None
  elseif !empty(filter(copy(r.out), 'v:val =~? "warning"'))
    echohl WarningMsg
    for l in r.out
      echomsg l
    endfor
    echohl None
  else
    echo 'gweb: tangled ' . fnamemodify(a:wpath, ':t')
  endif
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
