" :GwebGo jumps between a web and its tangled .go, so it is defined for every
" buffer, not only for GWEB ones.

if exists('g:loaded_gweb')
  finish
endif
let g:loaded_gweb = 1

command! -bar GwebGo call gweb#GotoGo()
