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
#   listed     the reports in the order of that list
var buffers: dict<dict<any>> = {}

# The record of a buffer, made when there is none yet.
def Record(bufnr: number): dict<any>
  var key = string(bufnr)
  if !buffers->has_key(key)
    buffers[key] = {reports: {}, encodings: {}, list: {}, listed: []}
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
  SetCount(bufnr)
enddef

# How many reports there are of each severity, in b:lsp_diag_count, which is
# there only while a server has a report on the buffer.
def SetCount(bufnr: number)
  if !bufexists(bufnr)
    return
  endif
  if Reported(bufnr)->empty()
    var vars = getbufvar(bufnr, '')
    if vars->has_key('lsp_diag_count')
      vars->remove('lsp_diag_count')
    endif
    return
  endif
  var count: dict<number> = {}
  for level in LEVELS
    count[level] = 0
  endfor
  for item in AllFor(bufnr)
    count[Kind(item).label->tolower()] += 1
  endfor
  setbufvar(bufnr, 'lsp_diag_count', count)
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
# reported it.  Returns the buffers it had reported on.
export def Forget(server: string): list<number>
  var changed: list<number> = []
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
    SetCount(bufnr)
    Drop(bufnr)
    changed->add(bufnr)
  endfor
  return changed
enddef

# An unloaded buffer is reported on again once it is loaded, so the list
# |:LspDiag| made for it is kept.  Returns whether anything was reported.
export def Clear(bufnr: number): bool
  if !buffers->has_key(string(bufnr))
    return false
  endif
  var record = buffers[string(bufnr)]
  var had = !record.reports->empty()
  record.reports = {}
  record.encodings = {}
  if bufloaded(bufnr)
    Erase(bufnr)
  endif
  RefreshList(bufnr)
  SetCount(bufnr)
  Drop(bufnr)
  return had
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

# Every report on a buffer with where it is, [lnum, col, end_lnum, end_col],
# in the order they are moved through and listed in: by where they start, then
# the most severe, then the narrowest.  An unloaded buffer has no lines to
# count a character offset in, so there the protocol's columns are taken.
def Sorted(bufnr: number): list<dict<any>>
  var found: list<list<any>> = []
  var loaded = bufloaded(bufnr)
  var reported = Reported(bufnr)
  var last = LastLine(bufnr)
  for server in Servers(bufnr)
    var encoding = EncodingFor(bufnr, server)
    for item in reported[server]
      var span: list<number>
      if loaded
        span = Span(bufnr, encoding, item, last)
      else
        var range = item->get('range', {})
        var [start, end] = [range->get('start', {}), range->get('end', {})]
        span = [start->get('line', 0) + 1, start->get('character', 0) + 1,
          end->get('line', 0) + 1, end->get('character', 0) + 1]
      endif
      found->add([[span[0], span[1], SeverityOf('prop', Kind(item).prop),
        span[2] - span[0], span[3] - span[1]],
        {item: item, encoding: encoding, span: span}])
    endfor
  endfor
  return found->sort(ByKeys)->mapnew((_, f) => f[1])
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

# The diagnostic |:LspDiagNext| or |:LspDiagPrev| last moved to: {winid,
# bufnr, tick, lnum, col, item, n, total}, "n" counting from zero among the
# "total" that start where it does.  It is forgotten when the buffer is
# changed and once the cursor is seen elsewhere, so that coming back to the
# place does not bring it back.  The one selected in the list of |:LspDiag|
# at the cursor takes its place, so that a move goes on from where |:cnext|
# went.
var stepped: dict<any> = {}

def Stepped(): dict<any>
  var bufnr = bufnr('%')
  var [lnum, col] = [line('.'), col('.')]
  if !stepped->empty() && (stepped.winid != win_getid()
      || stepped.bufnr != bufnr
      || stepped.tick != getbufvar(bufnr, 'changedtick')
      || [stepped.lnum, stepped.col] != [lnum, col]
      || AllFor(bufnr)->indexof((_, i) => i is stepped.item) < 0)
    stepped = {}
  endif
  var selected = ListSelected(bufnr)
  if !selected->empty() && stepped->get('item', {}) isnot selected
    var stops = Stops(bufnr, len(LEVELS))
    var to = stops->indexof((_, s) => s.lnum == lnum && s.col == col
      && s.item is selected)
    stepped = to < 0 ? {} : StepTo(stops[to])
  endif
  return stepped
enddef

def StepTo(to: dict<any>): dict<any>
  var bufnr = bufnr('%')
  return to.item->empty() ? {} : {winid: win_getid(), bufnr: bufnr,
    tick: getbufvar(bufnr, 'changedtick'), lnum: to.lnum, col: to.col,
    item: to.item, n: to.n, total: to.total}
enddef

# Show the diagnostic nearest to the cursor, and after it how many others are
# as near, which a long message does not push out.  Where a move stopped, it
# is the one moved to instead, with where it is among those starting there in
# front, which stays in place while they are gone through.  On a line without
# one only what was shown for another goes, not a message of something else.
export def EchoAtCursor()
  var at = Stepped()
  var [where, more] = ['', '']
  if !at->empty()
    where = at.total > 1 ? printf('(%d/%d) ', at.n + 1, at.total) : ''
  else
    at = AtCursor(bufnr('%'), line('.'), col('.'))
    if at->empty()
      util.ClearNote('diagnostic')
      return
    endif
    more = at.more > 0 ? printf(' (+%d)', at.more) : ''
  endif
  # What was shown for another diagnostic goes, not to be taken for this one.
  if ListShowsCursor(bufnr('%'))
    echo ''
    return
  endif
  var text = printf('%s%s: %s', where, Kind(at.item).label,
    at.item->get('message', '')->substitute('\n', ' ', 'g'))
  util.EchoNote('diagnostic', util.ForEcho(text, more))
enddef

# What |:LspDiagPrev| and |:LspDiagNext| take, the most severe first: the
# severity LSP gives is one more than the index.
export const LEVELS = SEVERITY[1 :]->mapnew((_, k) => k.label->tolower())

# The severity that the sign or text property type "name" stands for; "key"
# is 'sign' or 'prop'.  Index zero repeats the error, and is skipped.
def SeverityOf(key: string, name: string): number
  return SEVERITY->indexof((_, k) => k[key] == name, {startidx: 1})
enddef

# Where a move can stop in the buffer for diagnostics of "severity" or a more
# severe one, in order: {lnum, col, item, n, total}, once for each diagnostic
# starting there.  The places are those of the marks, which move with the text
# when it is edited; a line with a sign but no highlight is stopped at in the
# first column.  The reports are matched to them in order when there are as
# many places as there are reported, and by place otherwise.  A place no
# report matches has an empty "item".
def Stops(bufnr: number, severity: number): list<dict<any>>
  var places: list<list<number>> = prop_list(1, {bufnr: bufnr, end_lnum: -1,
      types: PROP_TYPES})
    ->filter((_, p) => p.start && SeverityOf('prop', p.type) <= severity)
    ->mapnew((_, p) => [p.lnum, p.col])
  var marked = places->mapnew((_, p) => p[0])
  for s in sign_getplaced(bufnr, {group: SIGN_GROUP})[0].signs
    if SeverityOf('sign', s.name) <= severity && marked->index(s.lnum) < 0
      places->add([s.lnum, 1])
    endif
  endfor
  places->sort((a, b) => a[0] != b[0] ? a[0] - b[0] : a[1] - b[1])->uniq()

  # "<lnum> <col>": the reports starting there.
  var at: dict<list<dict<any>>> = {}
  var starts: list<string> = []
  for r in Sorted(bufnr)
    if SeverityOf('prop', Kind(r.item).prop) > severity
      continue
    endif
    var key = $'{r.span[0]} {r.span[1]}'
    if !at->has_key(key)
      at[key] = []
      starts->add(key)
    endif
    at[key]->add(r.item)
  endfor
  var stops: list<dict<any>> = []
  for k in range(len(places))
    var [lnum, col] = places[k]
    var key = len(places) == len(starts) ? starts[k] : $'{lnum} {col}'
    var items = at->get(key, [])
    var total = max([len(items), 1])
    for n in range(total)
      stops->add({lnum: lnum, col: col, item: items->get(n, {}), n: n,
        total: total})
    endfor
  endfor
  return stops
enddef

# Moves the cursor "count" diagnostics of "severity" or a more severe one
# forward, or back when not "forward", as far as there are such diagnostics.
# Those starting at the same place are gone through one by one with the
# cursor staying there.  Returns false when there is nothing to move to.
export def Move(forward: bool, count: number, severity: number): bool
  var bufnr = bufnr('%')
  var stops = Stops(bufnr, severity)
  var [lnum, col] = [line('.'), col('.')]
  var at = Stepped()
  var here = at->empty() ? -1
    : stops->indexof((_, s) => s.lnum == lnum && s.col == col
      && s.item is at.item)
  var i: number
  if here >= 0
    i = here + (forward ? 1 : -1)
  elseif forward
    # The cursor at the start of a diagnostic is at the first one there.
    i = stops->indexof((_, s) => s.lnum > lnum
      || (s.lnum == lnum && (s.col > col || (s.col == col && s.n > 0))))
  else
    i = len(stops) - 1
    while i >= 0 && (stops[i].lnum > lnum
        || (stops[i].lnum == lnum && stops[i].col >= col))
      i -= 1
    endwhile
  endif
  if i < 0 || i >= len(stops)
    return false
  endif
  i = forward ? min([i + count - 1, len(stops) - 1]) : max([i - count + 1, 0])

  var to = stops[i]
  if [to.lnum, to.col] != [lnum, col]
    execute "normal! m'"
    cursor(to.lnum, to.col)
  endif
  stepped = StepTo(to)
  Select(bufnr, to.item)
  EchoAtCursor()
  return true
enddef

def ListGetter(where: dict<any>): func(dict<any>): dict<any>
  return where.loclist
    ? (what: dict<any>): dict<any> => getloclist(where.winid, what)
    : (what: dict<any>): dict<any> => getqflist(what)
enddef

# The diagnostic selected in the list |:LspDiag| made for buffer "bufnr" when
# its entry is at the cursor, as it is after |:LspDiagNext| or |:cnext|; empty
# otherwise.  A location list counts only in the window it belongs to.
def ListSelected(bufnr: number): dict<any>
  var record = buffers->get(string(bufnr), {})
  var where = record->get('list', {})
  if !util.ListAlive(where) || (where.loclist && where.winid != win_getid())
    return {}
  endif
  var Get = ListGetter(where)
  var idx = Get({id: where.id, idx: 0}).idx
  var e = Get({id: where.id, idx: idx, items: 0}).items->get(0, {})
  if e->empty() || e.bufnr != bufnr || e.type->empty()
      || [e.lnum, e.col] != [line('.'), col('.')]
    return {}
  endif
  # The related information has no type.
  var nth = Get({id: where.id, items: 0}).items->slice(0, idx - 1)
    ->filter((_, i) => !i.type->empty())->len()
  return record.listed->get(nth, {})
enddef

# Whether a window shows the list |:LspDiag| made for buffer "bufnr" with the
# entry at the cursor selected.  The message line then leaves the diagnostic
# to the window, as Vim does for |:cnext|.
def ListShowsCursor(bufnr: number): bool
  if ListSelected(bufnr)->empty()
    return false
  endif
  var where = buffers[string(bufnr)].list
  var Get = ListGetter(where)
  # A window shows the list that is the current one of its stack.
  return Get({id: 0}).id == where.id
    && win_id2win(Get({winid: 0}).winid) > 0
enddef

# The list |:LspDiag| made for the buffer gets diagnostic "item" selected, so
# that |:cnext| goes on from there.  A location list is changed only by a move
# in the window it belongs to.  The list stays where it is on the stack.
def Select(bufnr: number, item: dict<any>)
  var record = buffers->get(string(bufnr), {})
  var where = record->get('list', {})
  if item->empty() || !util.ListAlive(where)
      || (where.loclist && where.winid != win_getid())
    return
  endif
  var nth = record.listed->indexof((_, i) => i is item)
  if nth < 0
    return
  endif
  var what = {id: where.id, items: 0}
  var items = where.loclist ? getloclist(where.winid, what).items
    : getqflist(what).items
  # The related information has no type.
  var idx = 0
  for e in items
    idx += 1
    if !e.type->empty()
      nth -= 1
      if nth < 0
        break
      endif
    endif
  endfor
  if nth >= 0
    return
  elseif where.loclist
    setloclist(where.winid, [], 'a', {id: where.id, idx: idx})
  else
    setqflist([], 'a', {id: where.id, idx: idx})
  endif
enddef

# A report may point at other places that explain it, such as where a name was
# declared before.  Those follow it in the list, indented.
def RelatedEntries(item: dict<any>, encoding: string): list<dict<any>>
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
      filename: util.OpenName(path),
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
    entries += EntriesOf(path, bufnr, item, encoding)
  endfor
  return entries
enddef

# The entry of report "item" on the file "path", whose buffer is "bufnr" if
# there is one, followed by those of its related information.
def EntriesOf(path: string, bufnr: number, item: dict<any>,
    encoding: string): list<dict<any>>
  var start = item->get('range', {})->get('start', {})
  var lnum = start->get('line', 0) + 1
  var col = start->get('character', 0) + 1
  if bufnr > 0 && bufloaded(bufnr)
    [lnum, col] = util.PosFromLsp(bufnr, start, encoding)
  endif
  var source = item->get('source', '')
  var entries = [{
    filename: util.OpenName(path),
    lnum: lnum,
    col: col,
    type: Kind(item).qf,
    text: (source->empty() ? '' : '[' .. source .. '] ')
      .. item->get('message', '')->substitute('\n', ' ', 'g'),
  }]
  if bufnr > 0
    entries += RelatedEntries(item, encoding)
  endif
  return entries
enddef

# The entries of what all the servers reported on a buffer, in the order the
# moves go through them, and that order kept in its record.
def ListEntries(bufnr: number): list<dict<any>>
  var sorted = Sorted(bufnr)
  if buffers->has_key(string(bufnr))
    buffers[string(bufnr)].listed = sorted->mapnew((_, r) => r.item)
  endif
  var entries: list<dict<any>> = []
  for r in sorted
    entries += EntriesOf(bufname(bufnr), bufnr, r.item, r.encoding)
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
    record.listed = []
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
