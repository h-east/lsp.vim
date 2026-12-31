vim9script

# LSP client for Vim - conversions between Vim and LSP representations
# Maintainer: Hirohito Higashi <h.east.727@gmail.com>
# Latest Change: 2026 Aug 21

# Characters that may appear in a URI path without being escaped.
const UNRESERVED = '[A-Za-z0-9\-._~/]'

def PercentEncode(s: string): string
  var out = ''
  for byte in str2blob([s])->blob2list()
    out ..= printf('%%%02X', byte)
  endfor
  return out
enddef

# An escape stands for one byte, not one character, so the bytes are collected
# first and only then read back as text.
def PercentDecode(s: string): string
  var bytes: list<number> = []
  var i = 0
  var len = strlen(s)
  while i < len
    var c = strpart(s, i, 1)
    if c == '%' && i + 2 < len
      bytes->add(str2nr(strpart(s, i + 1, 2), 16))
      i += 3
    else
      bytes->add(char2nr(c))
      i += 1
    endif
  endwhile
  return list2blob(bytes)->blob2str()->get(0, '')
enddef

# A relative name is made absolute first, so the result does not depend on the
# current directory.
export def PathToUri(path: string): string
  var full = fnamemodify(path, ':p')
  if has('win32')
    full = substitute(full, '\\', '/', 'g')
    # A drive letter needs a leading slash: "C:/x" becomes "/C:/x".
    if full =~ '^\a:'
      full = '/' .. full
    endif
  endif
  return 'file://' .. substitute(full, UNRESERVED .. '\@!.',
    (m) => PercentEncode(m[0]), 'g')
enddef

# A URI with any other scheme is returned unchanged: there is no file for it
# to name.
export def UriToPath(uri: string): string
  if uri !~? '^file://'
    return uri
  endif
  var path = PercentDecode(uri[7 : ])
  if has('win32') && path =~ '^/\a:'
    path = path[1 : ]
  endif
  return simplify(path)
enddef

# The name to open a file under.  A server names it in full; Vim shows one
# under the current directory by the short name.
export def OpenName(path: string): string
  return fnamemodify(path, ':.')
enddef

# A path the way |:ls| names a file: the short name under the current
# directory, "~" for the home directory, in full otherwise.
export def ShortPath(path: string): string
  return fnamemodify(path, ':~:.')
enddef

# Whether two paths name the same file.  Windows names it whichever case it is
# written in, which a server may not write the way Vim did.
export def SamePath(a: string, b: string): bool
  var one = fnamemodify(a, ':p')
  var two = fnamemodify(b, ':p')
  return has('win32') ? one ==? two : one == two
enddef

const TYPES = {E: ' error', W: ' warning', I: ' info', N: ' note'}

# 'quickfixtextfunc' for the lists the client fills.  Vim's own line names a
# file outside the current directory in full; this names it the way |:ls|
# does, and keeps the indent of the text.
export def ListText(info: dict<any>): list<string>
  var what = {id: info.id, items: 1}
  var items = info.quickfix ? getqflist(what).items
    : getloclist(info.winid, what).items
  var out: list<string> = []
  for item in items[info.start_idx - 1 : info.end_idx - 1]
    var name = item.bufnr > 0 ? ShortPath(bufname(item.bufnr)) : ''
    var where = ''
    if item.lnum > 0
      where = item.lnum .. (item.col > 0 ? ' col ' .. item.col : '')
        .. TYPES->get(toupper(item.type), '')
    endif
    out->add(printf('%s|%s| %s', name, where,
      item.text->substitute('\n\s*', ' ', 'g')))
  endfor
  return out
enddef

# Puts "items" into a new list titled "title" and opens it: the location list
# of the current window when "loclist" is true, the quickfix list otherwise.
# Returns where the list is, for the functions below.
export def ShowList(loclist: bool, title: string,
    items: list<dict<any>>): dict<any>
  var what = {title: title, items: items, quickfixtextfunc: ListText}
  var where = {loclist: loclist, winid: win_getid(), id: 0}
  if loclist
    setloclist(0, [], ' ', what)
    where.id = getloclist(0, {id: 0}).id
    lopen
  else
    setqflist([], ' ', what)
    where.id = getqflist({id: 0}).id
    copen
  endif
  return where
enddef

# Whether the list "where" is still there: one that newer lists pushed off the
# stack is gone, and so is a location list whose window was closed.  An id of
# zero is no list, though asking for it gets the current one.
export def ListAlive(where: dict<any>): bool
  if where->empty() || where.id == 0
    return false
  elseif where.loclist
    return win_id2win(where.winid) > 0
      && getloclist(where.winid, {id: where.id}).id != 0
  endif
  return getqflist({id: where.id}).id != 0
enddef

# Puts "items" in place of what the list "where" holds, keeping the entry that
# is selected.
export def FillList(where: dict<any>, items: list<dict<any>>)
  if where.loclist
    setloclist(where.winid, [], 'u', {id: where.id, items: items})
  else
    setqflist([], 'u', {id: where.id, items: items})
  endif
enddef

# Makes the list "where" the current one of its stack and opens it.  A
# location list has to be that of the current window.
export def ReopenList(where: dict<any>)
  if where.loclist
    execute $'silent :{getloclist(0, {id: where.id, nr: 0}).nr}lhistory'
    lopen
  else
    execute $'silent :{getqflist({id: where.id, nr: 0}).nr}chistory'
    copen
  endif
enddef

# LSP counts a position the way the server chose at startup, Vim
# counts bytes.  "utf-8" is the same thing and needs no conversion; the other
# two count a composing character on its own.  Every direction rounds down to
# the start of a character.
#
# Two servers holding the same buffer may have chosen differently, so what to
# count in is handed in rather than looked up.
export def PosToLsp(bufnr: number, lnum: number, col: number,
    encoding: string): dict<number>
  if encoding == 'utf-8'
    return {line: lnum - 1, character: col - 1}
  endif
  var line = getbufline(bufnr, lnum)->get(0, '')
  var idx = encoding == 'utf-32' ? charidx(line, col - 1, true)
    : utf16idx(line, col - 1, 1)
  return {line: lnum - 1, character: idx < 0 ? 0 : idx}
enddef

# Takes the line itself rather than a buffer, so it also works for a file that
# is not open; the encoding has to come along for the same reason.
export def ColFromLsp(line: string, character: number,
    encoding: string): number
  if encoding == 'utf-8'
    var last = line->strlen()
    return (character > last ? last : character) + 1
  endif
  var idx = encoding == 'utf-32' ? byteidxcomp(line, character)
    : byteidxcomp(line, character, true)
  return (idx < 0 ? line->strlen() : idx) + 1
enddef

export def PosFromLsp(bufnr: number, pos: dict<number>,
    encoding: string): list<number>
  var lnum = pos->get('line', 0) + 1
  var line = getbufline(bufnr, lnum)->get(0, '')
  return [lnum, ColFromLsp(line, pos->get('character', 0), encoding)]
enddef

export def CursorPosToLsp(encoding: string): dict<number>
  return PosToLsp(bufnr('%'), line('.'), col('.'), encoding)
enddef

# A loaded buffer wins over what is on disk so that unsaved changes count;
# bufnr() would take the path as a pattern, hence the walk.
export def FileLines(path: string): list<string>
  for info in getbufinfo({bufloaded: 1})
    if info.name == path
      return getbufline(info.bufnr, 1, '$')
    endif
  endfor
  return filereadable(path) ? readfile(path) : []
enddef

# Empty when none of "patterns" is found from "path" upwards.
export def FindRoot(path: string, patterns: list<string>): string
  var dir = fnamemodify(path, ':p:h')
  for pattern in patterns
    # The root is the directory holding the marker, not the marker itself, so
    # a directory marker needs one more ":h" than a file marker.
    var found = finddir(pattern, dir .. ';')
    if !found->empty()
      return fnamemodify(found, ':p:h:h')
    endif
    found = findfile(pattern, dir .. ';')
    if !found->empty()
      return fnamemodify(found, ':p:h')
    endif
  endfor
  return ''
enddef

export def ErrorMsg(msg: string)
  echohl ErrorMsg
  echomsg 'lsp: ' .. msg
  echohl None
enddef

# Whether "s" fits where |:echo| writes without the hit-enter prompt.  The
# lines 'cmdheight' gives above the last one are taken in full, and a wide
# character that does not fit at the end of one goes on the next.  The last
# line is only as wide as |v:echospace|, which leaves room for 'showcmd' and
# 'ruler'.
def FitsEcho(s: string): bool
  var last = max([&cmdheight, 1])
  var [row, col] = [1, 0]
  for c in s->split('\zs')
    var w = strdisplaywidth(c)
    if col + w > (row < last ? &columns : v:echospace)
      if row == last
        return false
      endif
      [row, col] = [row + 1, 0]
    endif
    col += w
  endfor
  return true
enddef

# "s" cut to fit where |:echo| writes without the hit-enter prompt, with a ">"
# where it was cut, and "tail" after it whole.
export def ForEcho(s: string, tail: string = ''): string
  if FitsEcho(s .. tail)
    return s .. tail
  endif
  var chars = s->split('\zs')
  # The most characters of "s" that fit together with the ">" and "tail".
  var [lo, hi] = [0, len(chars) - 1]
  while lo < hi
    var mid = (lo + hi + 1) / 2
    if FitsEcho(chars->slice(0, mid)->join('') .. '>' .. tail)
      lo = mid
    else
      hi = mid - 1
    endif
  endwhile
  return chars->slice(0, lo)->join('') .. '>' .. tail
enddef

# The last message that can be cleared again, and what it is about.
var note = {about: '', text: ''}

export def EchoNote(about: string, text: string)
  echo text
  note = {about: about, text: text}
enddef

# Whether the message line still shows the note about "about".  It is read
# from the screen: nothing tells when another message takes its place.
export def NoteShown(about: string): bool
  if note.about != about || note.text->empty() || mode() =~ '^[cr]'
    return false
  endif
  var row = &lines - &cmdheight + 1
  var seen = range(1, &columns)->mapnew((_, col) => screenstring(row, col))
    ->join('')
  return stridx(seen, note.text->strcharpart(0, &columns / 2)) == 0
enddef

export def ClearNote(about: string)
  if NoteShown(about)
    echo ''
  endif
enddef

export def WarningMsg(msg: string)
  echohl WarningMsg
  echomsg 'lsp: ' .. msg
  echohl None
enddef

# test/run sets this to have every :def compiled as the script is read.
if $LSP_COMPILE_CHECK != ''
  defcompile
endif

# vim: ts=2 sw=0 et
