" GWEB webs (.gw) and their change files (.ch).
"
" Vim already claims .ch for change files and others, and this file is read
" after those rules, so the filetype is set outright -- but only for a .ch that
" sits next to a web of the same name.

autocmd BufNewFile,BufRead *.gw setlocal filetype=gweb
autocmd BufNewFile,BufRead *.ch
      \ if filereadable(expand('<afile>:p:r') . '.gw') | setlocal filetype=gweb | endif
