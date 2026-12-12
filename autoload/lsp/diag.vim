vim9script

# LSP client for Vim - showing what a server reports about a buffer
# Maintainer: Hirohito Higashi <h.east.727@gmail.com>
# Latest Change: 2026 Aug 21

import autoload './util.vim'

# LSP numbers the severities from 1 to 4.  Index zero stands for an item that
# arrives without one, which the protocol allows; it is treated as an error.
const SEVERITY = [
  {label: 'Error', sign: 'LspDiagErrorSign', prop: 'LspDiagErrorText',
    qf: 'E', priority: 40},
  {label: 'Error', sign: 'LspDiagErrorSign', prop: 'LspDiagErrorText',
    qf: 'E', priority: 40},
  {label: 'Warning', sign: 'LspDiagWarningSign', prop: 'LspDiagWarningText',
    qf: 'W', priority: 30},
  {label: 'Info', sign: 'LspDiagInfoSign', prop: 'LspDiagInfoText',
    qf: 'I', priority: 20},
  {label: 'Hint', sign: 'LspDiagHintSign', prop: 'LspDiagHintText',
    qf: 'N', priority: 10},
]

const SIGN_GROUP = 'lsp'
const PROP_TYPES = ['LspDiagErrorText', 'LspDiagWarningText',
  'LspDiagInfoText', 'LspDiagHintText']

# What is kept for a buffer, by "<bufnr>":
#   reports    what each server reported, one list per server, since a buffer
#              may be held by more than one and each of them reports the
#              whole of what it found every time
#   encodings  how each of those servers counts a position: the marks are
#              drawn again long after the answer arrived
#   list       where |:LspDiag| put the reports, kept the same as they are;
#              empty when there is no such list
var buffers: dict<dict<any>> = {}

# The record of a buffer, made when there is none yet.
def Record(bufnr: number): dict<any>
  var key = string(bufnr)
  if !buffers->has_key(key)
    buffers[key] = {reports: {}, encodings: {}, list: {}}
  endif
  return buffers[key]
enddef

def Reported(bufnr: number): dict<list<dict<any>>>
  return buffers->get(string(bufnr), {})->get('reports', {})
enddef

# The servers that have reported on a buffer, in a settled order.
def Servers(bufnr: number): list<string>
  return Reported(bufnr)->keys()->sort()
enddef

def EncodingFor(bufnr: number, server: string): string
  return buffers->get(string(bufnr), {})->get('encodings', {})
    ->get(server, 'utf-16')
enddef

# Everything reported for a buffer, whoever reported it.
def AllFor(bufnr: number): list<dict<any>>
  var out: list<dict<any>> = []
  var reported = Reported(bufnr)
  for server in Servers(bufnr)
    out += reported[server]
  endfor
  return out
enddef

var defined = false

def Define()
  if defined
    return
  endif
  defined = true

  highlight default link LspDiagError       ErrorMsg
  highlight default link LspDiagWarning     WarningMsg
  highlight default link LspDiagInfo        Directory
  highlight default link LspDiagHint        Comment
  highlight default link LspDiagErrorText   SpellBad
  highlight default link LspDiagWarningText SpellCap
  highlight default link LspDiagInfoText    SpellRare
  highlight default link LspDiagHintText    SpellLocal

  sign_define([
    {name: 'LspDiagErrorSign', text: 'E>', texthl: 'LspDiagError'},
    {name: 'LspDiagWarningSign', text: 'W>', texthl: 'LspDiagWarning'},
    {name: 'LspDiagInfoSign', text: 'I>', texthl: 'LspDiagInfo'},
    {name: 'LspDiagHintSign', text: 'H>', texthl: 'LspDiagHint'},
  ])
  for name in PROP_TYPES
    if prop_type_get(name)->empty()
      prop_type_add(name, {highlight: name, priority: 10})
    endif
  endfor
enddef

def Kind(item: dict<any>): dict<any>
  var severity = item->get('severity', 0)
  return SEVERITY[severity > 0 && severity < len(SEVERITY) ? severity : 0]
enddef

# The line count comes with a list of every sign in the buffer, so it is
# taken once for all the reports.
def LastLine(bufnr: number): number
  return getbufinfo(bufnr)->get(0, {})->get('linecount', 0)
enddef

# Where "pos" of a report is in the buffer, whose last line is "last".  One
# about something missing at the end of the file may point past the last
# line; it is put at the end of that line.
def PosIn(bufnr: number, pos: dict<any>, encoding: string,
    last: number): list<number>
  var [lnum, col] = util.PosFromLsp(bufnr, pos, encoding)
  if last == 0 || lnum <= last
    return [lnum, col]
  endif
  return [last, getbufline(bufnr, last)[0]->len() + 1]
enddef

# Nothing has been drawn before the types are there, and asking to remove a
# type that was never made is an error.
def Erase(bufnr: number)
  if !defined
    return
  endif
  sign_unplace(SIGN_GROUP, {buffer: bufnr})
  prop_remove({types: PROP_TYPES, bufnr: bufnr, all: true})
enddef

# Where an item is marked: [lnum, col, end_lnum, end_col].
def Span(bufnr: number, encoding: string, item: dict<any>,
    last: number): list<number>
  var range = item->get('range', {})
  var [lnum, col] = PosIn(bufnr, range->get('start', {}), encoding, last)
  var [end_lnum, end_col] = PosIn(bufnr, range->get('end', {}), encoding,
    last)
  # A zero-width range would not be visible, widen it to one character.
  if end_lnum == lnum && end_col <= col
    end_col = col + 1
  endif
  return [lnum, col, end_lnum, end_col]
enddef

def Mark(bufnr: number, item: dict<any>, span: list<number>)
  try
    prop_add(span[0], span[1], {end_lnum: span[2], end_col: span[3],
      bufnr: bufnr, type: Kind(item).prop})
  catch /^Vim\%((\a\+)\)\=:E96[456]:/
    # The buffer moved on since the server looked at it; the next round will
    # line up again.
  endtry
enddef

# The buffer has to be loaded: an unloaded one has no lines to draw on.
# The marks are put again only on the lines where they differ from what is
# there: marks removed all over the buffer have Vim work out the syntax
# highlighting again.  A report over more than one line has them all put
# again.
def Draw(bufnr: number)
  sign_unplace(SIGN_GROUP, {buffer: bufnr})
  var signs: list<dict<any>> = []
  # "<lnum>": [item, span] for each mark wanted on the line.
  var wanted: dict<list<list<any>>> = {}
  var reported = Reported(bufnr)
  var last = LastLine(bufnr)
  for server in Servers(bufnr)
    var encoding = EncodingFor(bufnr, server)
    for item in reported[server]
      var kind = Kind(item)
      var span = Span(bufnr, encoding, item, last)
      signs->add({buffer: bufnr, group: SIGN_GROUP, lnum: span[0],
        name: kind.sign, priority: kind.priority})
      var key = string(span[0])
      if !wanted->has_key(key)
        wanted[key] = []
      endif
      wanted[key]->add([item, span])
    endfor
  endfor

  var there = prop_list(1, {bufnr: bufnr, end_lnum: -1, types: PROP_TYPES})
  var lines = wanted->keys()
  if there->indexof((_, p) => !p.start || !p.end) >= 0
      || wanted->values()->flattennew(1)
      ->indexof((_, m) => m[1][0] != m[1][2]) >= 0
    prop_remove({types: PROP_TYPES, bufnr: bufnr, all: true})
  else
    # "<lnum>": [col, length, type] of each mark, for comparing.
    var have: dict<list<string>> = {}
    for p in there
      var key = string(p.lnum)
      if !have->has_key(key)
        have[key] = []
      endif
      have[key]->add(string([p.col, p.length, p.type]))
    endfor
    var Want = (key: string) => wanted->get(key, [])->mapnew((_, m) =>
      string([m[1][1], m[1][3] - m[1][1], Kind(m[0]).prop]))->sort()
    lines = (lines + have->keys())->sort()->uniq()
      ->filter((_, key) => Want(key) != have->get(key, [])->sort())
    for key in lines
      prop_remove({types: PROP_TYPES, bufnr: bufnr, all: true}, str2nr(key))
    endfor
  endif
  for key in lines
    for [item, span] in wanted->get(key, [])
      Mark(bufnr, item, span)
    endfor
  endfor
  if !signs->empty()
    sign_placelist(signs)
  endif
enddef

# What a server reports replaces what it reported before, and leaves what the
# other servers reported where it is.
export def Update(bufnr: number, server: string, items: list<dict<any>>,
    encoding: string)
  Define()
  var record = Record(bufnr)
  record.reports[server] = items
  record.encodings[server] = encoding
  if bufloaded(bufnr)
    Draw(bufnr)
  endif
  RefreshList(bufnr)
enddef

# Completion takes the word it is replacing away, and the text properties on
# it go with the text.  The server has no reason to report the same thing
# twice, so what it last reported is drawn again from here, on line "lnum"
# only: the marks elsewhere have moved along with what was typed since the
# report, and would all be put back where it has them on every move in the
# menu.
export def Redraw(bufnr: number, lnum: number)
  if Reported(bufnr)->empty() || !bufloaded(bufnr)
    return
  endif
  var marks: list<list<any>> = []
  var reported = Reported(bufnr)
  var last = LastLine(bufnr)
  for server in Servers(bufnr)
    var encoding = EncodingFor(bufnr, server)
    for item in reported[server]
      var span = Span(bufnr, encoding, item, last)
      if span[0] > lnum || span[2] < lnum
        continue
      elseif span[0] != span[2]
        # Drawn again on the line alone, it would be doubled on the others.
        Draw(bufnr)
        return
      endif
      marks->add([item, span])
    endfor
  endfor
  prop_remove({types: PROP_TYPES, bufnr: bufnr, all: true}, lnum)
  for [item, span] in marks
    Mark(bufnr, item, span)
  endfor
enddef

# What a server that is gone reported, on every buffer.  One started again in
# its place is known by the same name, and would otherwise be taken to have
# reported it.
export def Forget(server: string)
  for [key, record] in buffers->items()
    if !record.reports->has_key(server)
      continue
    endif
    remove(record.reports, server)
    remove(record.encodings, server)
    var bufnr = str2nr(key)
    if bufloaded(bufnr)
      Draw(bufnr)
    endif
    RefreshList(bufnr)
    Drop(bufnr)
  endfor
enddef

# An unloaded buffer is reported on again once it is loaded, so the list
# |:LspDiag| made for it is kept.
export def Clear(bufnr: number)
  if !buffers->has_key(string(bufnr))
    return
  endif
  var record = buffers[string(bufnr)]
  record.reports = {}
  record.encodings = {}
  if bufloaded(bufnr)
    Erase(bufnr)
  endif
  RefreshList(bufnr)
  Drop(bufnr)
enddef

# The record of a buffer goes when nothing is left in it, or when the buffer
# is gone.
def Drop(bufnr: number)
  var key = string(bufnr)
  var record = buffers[key]
  if !bufexists(bufnr)
      || (record.reports->empty() && record.list->empty())
    remove(buffers, key)
  endif
enddef

# Orders "a" and "b", each [keys, item], by their keys.
def ByKeys(a: list<any>, b: list<any>): number
  for i in range(len(a[0]))
    if a[0][i] != b[0][i]
      return a[0][i] - b[0][i]
    endif
  endfor
  return 0
enddef

# The diagnostic shown for the cursor at "lnum" and "col", out of those that
# start on that line: the nearest one, one the cursor is in counting as the
# nearest of all; of those as near, the most severe, then the narrowest.
# Returns {item: it, more: how many others are as near}, empty when the line
# has none.
export def AtCursor(bufnr: number, lnum: number, col: number): dict<any>
  var found: list<list<any>> = []
  var reported = Reported(bufnr)
  var last = LastLine(bufnr)
  for server in Servers(bufnr)
    var encoding = EncodingFor(bufnr, server)
    for item in reported[server]
      # Only the reports on the line have their columns worked out, which
      # costs; one past the last line counts as on that line.
      var from = item->get('range', {})->get('start', {})->get('line', 0) + 1
      if from != lnum && !(lnum == last && from > last)
        continue
      endif
      var [l, c, el, ec] = Span(bufnr, encoding, item, last)
      var near = col < c ? c - col
        : el > l || col < ec ? 0
        : col - ec + 1
      found->add([[near, SeverityOf('prop', Kind(item).prop), el - l, ec - c,
        len(found)], item])
    endfor
  endfor
  if found->empty()
    return {}
  endif
  found->sort(ByKeys)
  var farther = found->indexof((_, f) => f[0][0] != found[0][0][0])
  return {item: found[0][1], more: (farther < 0 ? len(found) : farther) - 1}
enddef

# A code action request carries these, so the server knows which reports it is
# being asked to act on.
# Only what the server being asked reported: another one's reports mean
# nothing to it.
export def ForRange(bufnr: number, server: string, first: number,
    last: number): list<dict<any>>
  return Reported(bufnr)->get(server, [])
    ->copy()
    ->filter((_, item) => {
      var range = item->get('range', {})
      var from = range->get('start', {})->get('line', 0) + 1
      var to = range->get('end', {})->get('line', 0) + 1
      return from <= last && to >= first
    })
enddef

# Show the diagnostic nearest to the cursor, and after it how many others are
# as near, which a long message does not push out.  A line without one is left
# alone rather than cleared, so this does not wipe other messages.
export def EchoAtCursor()
  var at = AtCursor(bufnr('%'), line('.'), col('.'))
  if at->empty()
    return
  endif
  var text = printf('%s: %s', Kind(at.item).label,
    at.item->get('message', '')->substitute('\n', ' ', 'g'))
  var more = at.more > 0 ? printf(' (+%d)', at.more) : ''
  echo util.Truncate(text, v:echospace - strdisplaywidth(more)) .. more
enddef

# What |:LspDiagPrev| and |:LspDiagNext| take, the most severe first: the
# severity LSP gives is one more than the index.
export const LEVELS = SEVERITY[1 :]->mapnew((_, k) => k.label->tolower())

# The severity that the sign or text property type "name" stands for; "key"
# is 'sign' or 'prop'.  Index zero repeats the error, and is skipped.
def SeverityOf(key: string, name: string): number
  return SEVERITY->indexof((_, k) => k[key] == name, {startidx: 1})
enddef

# Moves the cursor "count" diagnostics of "severity" or a more severe one on,
# down or up when not "forward", as far as there are such diagnostics, each to
# where it starts: what is further along the line is not passed over.  The one
# the cursor is in is not stopped at, so that a move always goes somewhere
# else.  The lines and columns are those of the marks, which move with the
# text when it is edited.  Returns false when the cursor cannot move.
export def Move(forward: bool, count: number, severity: number): bool
  var bufnr = bufnr('%')
  var lnum = line('.')
  var col = col('.')
  def Nearer(a: dict<any>, b: dict<any>): bool
    if a.lnum != b.lnum
      return forward ? a.lnum < b.lnum : a.lnum > b.lnum
    endif
    return forward ? a.col < b.col : a.col > b.col
  enddef
  def Find(): dict<any>
    var best: dict<any> = {}
    for i in range(1, severity)
      var at = prop_find({bufnr: bufnr, type: SEVERITY[i].prop, lnum: lnum,
        col: col, skipstart: true}, forward ? 'f' : 'b')
      if !at->empty() && (best->empty() || Nearer(at, best))
        best = at
      endif
    endfor
    return best
  enddef

  for _ in range(count)
    var at = Find()
    if at->empty()
      break
    endif
    lnum = at.lnum
    col = at.col
  endfor
  if lnum == line('.') && col == col('.')
    return false
  endif

  execute "normal! m'"
  cursor(lnum, col)
  Select(bufnr, lnum, col, severity)
  return true
enddef

# The list |:LspDiag| made for the buffer gets the diagnostic at "lnum",
# "column" of "severity" or a more severe one selected, so that |:cnext| goes
# on from there; when it is not in the list, the leftmost one on the line.
# A location list is changed only by a move in the window it belongs to.  The
# list stays where it is on the stack.  Its lines move with the text as the
# marks do.
def Select(bufnr: number, lnum: number, col: number, severity: number)
  var where = buffers->get(string(bufnr), {})->get('list', {})
  if !util.ListAlive(where) || (where.loclist && where.winid != win_getid())
    return
  endif
  var what = {id: where.id, items: 0}
  var items = where.loclist ? getloclist(where.winid, what).items
    : getqflist(what).items
  # The related information has no type.  Each server's reports are in the
  # order of the columns, but not all of them together.
  var types = SEVERITY[1 : severity]->mapnew((_, k) => k.qf)
  var idx = 0
  for i in range(len(items))
    var e = items[i]
    if e.bufnr == bufnr && e.lnum == lnum && types->index(e.type) >= 0
      if e.col == col
        idx = i + 1
      elseif idx == 0 || e.col < items[idx - 1].col
        idx = i + 1
      endif
    endif
  endfor
  if idx == 0
    return
  elseif where.loclist
    setloclist(where.winid, [], 'a', {id: where.id, idx: idx})
  else
    setqflist([], 'a', {id: where.id, idx: idx})
  endif
enddef

# A report may point at other places that explain it, such as where a name was
# declared before.  Those follow it in the list, indented.
def RelatedEntries(bufnr: number, item: dict<any>,
    encoding: string): list<dict<any>>
  var out: list<dict<any>> = []
  for related in item->get('relatedInformation', [])
    if type(related) != v:t_dict
      continue
    endif
    var loc = related->get('location', {})
    var path = util.UriToPath(loc->get('uri', ''))
    if path->empty()
      continue
    endif
    var start = loc->get('range', {})->get('start', {})
    var lnum = start->get('line', 0) + 1
    var line = util.FileLines(path)->get(lnum - 1, '')
    out->add({
      filename: path,
      lnum: lnum,
      col: util.ColFromLsp(line, start->get('character', 0), encoding),
      text: '  ' .. related->get('message', '')->substitute('\n', ' ', 'g'),
    })
  endfor
  return out
enddef

# Orders diagnostics "a" and "b" by where they start.
def ByStart(a: dict<any>, b: dict<any>): number
  var sa = a->get('range', {})->get('start', {})
  var sb = b->get('range', {})->get('start', {})
  var d = sa->get('line', 0) - sb->get('line', 0)
  return d != 0 ? d : sa->get('character', 0) - sb->get('character', 0)
enddef

# What |setqflist()| and |setloclist()| take for a file, whether or not there
# is a buffer for it: one without has no lines to count a character offset
# in, so the column is the one the protocol gives.  The protocol leaves the
# order of the diagnostics to the server; they are put in the order of the
# lines, each with its related information after it.
export def Entries(path: string, items: list<any>,
    encoding: string): list<dict<any>>
  var bufnr = bufnr(util.OpenName(path))
  var entries: list<dict<any>> = []
  var diags: list<dict<any>> = items->copy()
    ->filter((_, item) => type(item) == v:t_dict)
  for item in diags->sort(ByStart)
    var start = item->get('range', {})->get('start', {})
    var lnum = start->get('line', 0) + 1
    var col = start->get('character', 0) + 1
    if bufnr > 0 && bufloaded(bufnr)
      [lnum, col] = PosIn(bufnr, start, encoding, LastLine(bufnr))
    endif
    var source = item->get('source', '')
    entries->add({
      filename: path,
      lnum: lnum,
      col: col,
      type: Kind(item).qf,
      text: (source->empty() ? '' : '[' .. source .. '] ')
        .. item->get('message', '')->substitute('\n', ' ', 'g'),
    })
    if bufnr > 0
      entries += RelatedEntries(bufnr, item, encoding)
    endif
  endfor
  return entries
enddef

def ListEntries(bufnr: number): list<dict<any>>
  var reported = Reported(bufnr)
  var entries: list<dict<any>> = []
  for server in Servers(bufnr)
    entries += Entries(bufname(bufnr), reported[server],
      EncodingFor(bufnr, server))
  endfor
  return entries
enddef

# The list |:LspDiag| made for a buffer follows the reports, also when it is
# not the current one.
def RefreshList(bufnr: number)
  var record = buffers[string(bufnr)]
  if util.ListAlive(record.list)
    util.FillList(record.list, ListEntries(bufnr))
  else
    record.list = {}
  endif
enddef

# Asked again, it goes back to the list made before rather than putting
# another one on the stack; to a location list only in the window that has it.
export def ToList(bufnr: number, loclist: bool)
  var entries = ListEntries(bufnr)
  if entries->empty()
    echo 'lsp: the server reported nothing for this buffer'
    return
  endif
  var record = Record(bufnr)
  if util.ListAlive(record.list) && record.list.loclist == loclist
      && (!loclist || record.list.winid == win_getid())
    util.FillList(record.list, entries)
    util.ReopenList(record.list)
  else
    record.list = util.ShowList(loclist, 'LSP diagnostics', entries)
  endif
enddef

export def Count(bufnr: number): number
  return len(AllFor(bufnr))
enddef

# What one server reported over all buffers, which is what |:LspStatus| shows
# against it.
export def CountFor(server: string): number
  var count = 0
  # A buffer that was never attached keeps its reports after it is wiped out.
  for [key, record] in buffers->items()
    if bufexists(str2nr(key))
      count += len(record.reports->get(server, []))
    endif
  endfor
  return count
enddef

# test/run sets this to have every :def compiled as the script is read.
if $LSP_COMPILE_CHECK != ''
  defcompile
endif

# vim: ts=2 sw=0 et
