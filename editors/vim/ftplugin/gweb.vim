" GWEB literate programs: navigation, completion, and tangle on save.
" The functions are in autoload/gweb.vim.

if exists('b:did_ftplugin')
  finish
endif
let b:did_ftplugin = 1

setlocal comments=:@% commentstring=@%\ %s
setlocal omnifunc=gweb#Complete
setlocal keywordprg=:GwebDoc
if exists('+tagfunc')
  setlocal tagfunc=gweb#TagFunc
endif

command! -buffer -bar GwebTangle call gweb#Tangle(1)
command! -buffer -nargs=* GwebDoc call gweb#Doc()

if get(g:, 'gweb_complete_on_at_lt', 1)
  inoremap <buffer> <expr> < gweb#LessThan()
endif

augroup gweb_tangle
  autocmd! * <buffer>
  autocmd BufWritePost <buffer> call gweb#Tangle(0)
augroup END

let b:undo_ftplugin = 'setlocal comments< commentstring< omnifunc< keywordprg<'
      \ . (exists('+tagfunc') ? ' tagfunc<' : '')
      \ . ' | delcommand GwebTangle | delcommand GwebDoc'
      \ . ' | silent! iunmap <buffer> <'
      \ . ' | execute "autocmd! gweb_tangle * <buffer>"'
