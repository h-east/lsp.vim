vim9script

# Tests for the LSP client.  Run them with test/run.
# Author: Hirohito Higashi <h.east.727@gmail.com>
# Created: 2026 Aug 22

import './helper.vim' as t
import autoload '../autoload/lsp/util.vim'

# The message history holds every file that was opened as well.
def LastMessage(): string
  return split(execute('messages'), "\n")->get(-1, '')
enddef

# Document sync is all a server has to offer for a buffer to be handed over.
const SYNC: dict<any> = {textDocumentSync: 2}

def Offering(what: dict<any>): dict<any>
  return extend(SYNC->copy(), what)
enddef

# The guard finishes before anything is defined again, so a second read must
# leave what the first one put there alone.
def g:Test_the_plugin_can_be_read_again()
  const PLUGIN = fnamemodify(t.SRC, ':h:h') .. '/plugin/lsp.vim'
  execute 'source ' .. fnameescape(PLUGIN)

  # Attaching runs a script-local function of that script.
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;']))
enddef

def g:Test_snippets_are_asked_for_only_when_they_are_wanted()
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;']))
  var caps = t.Sent('initialize')[0].params.capabilities
  assert_false(caps.textDocument.completion.completionItem.snippetSupport)

  t.StopServer()
  g:lsp_client_config = {snippet: true}
  defer remove(g:, 'lsp_client_config')
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;']))
  caps = t.Sent('initialize')[0].params.capabilities
  assert_true(caps.textDocument.completion.completionItem.snippetSupport)
enddef

def g:Test_what_a_server_takes_at_startup_is_handed_over()
  const OPTIONS = {semanticTokens: true, analyses: {unusedparams: true}}
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;'],
    {initializationOptions: OPTIONS}))

  assert_equal(OPTIONS, t.Sent('initialize')[0].params.initializationOptions)
enddef

def g:Test_a_server_set_up_with_nothing_is_handed_nothing()
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;']))

  # Not an empty Dictionary: a server tells the two apart.
  assert_false(t.Sent('initialize')[0].params
    ->has_key('initializationOptions'))
enddef

def g:Test_didopen_carries_the_text()
  assert_true(t.StartServer({capabilities: SYNC},
    ['int main(void)', '{', '    return 0;', '}']),
  'the server should come up')

  # The document follows the handshake, so it may still be on its way.
  assert_true(t.WaitFor(() => !t.Sent('textDocument/didOpen')->empty()),
    'the document should be sent')
  var opened = t.Sent('textDocument/didOpen')
  assert_equal(1, len(opened))
  var doc = opened[0].params.textDocument
  assert_equal("int main(void)\n{\n    return 0;\n}\n", doc.text)
  assert_equal('c', doc.languageId)
  assert_match('/Xsrc\.c$', doc.uri)
enddef

def g:Test_a_change_is_sent_as_a_range()
  assert_true(t.StartServer({capabilities: SYNC}, ['one', 'two', 'three']))

  setline(2, 'TWO')
  listener_flush()
  assert_true(t.WaitFor(() => !t.Sent('textDocument/didChange')->empty()),
    'the change should go out')

  var changes = t.Sent('textDocument/didChange')[0].params.contentChanges
  assert_equal(1, len(changes))
  assert_equal({line: 1, character: 0}, changes[0].range.start)
  assert_equal({line: 2, character: 0}, changes[0].range.end)
  assert_equal("TWO\n", changes[0].text)
enddef

def g:Test_a_renamed_buffer_is_handed_over_under_its_new_name()
  const OTHER = t.SRC->substitute('\.c$', '_renamed.c', '')
  defer delete(OTHER)
  assert_true(t.StartServer({capabilities: SYNC}, ['one', 'two']))
  assert_true(t.WaitFor(() => !t.Sent('textDocument/didOpen')->empty()),
    'the document should be sent')
  g:seen = []
  augroup lsp_test_events
    autocmd!
    autocmd User LspAttached add(g:seen, 'attached')
    autocmd User LspDetached add(g:seen, 'detached')
  augroup END
  defer execute('autocmd! lsp_test_events')
  defer execute('unlet g:seen')

  execute 'saveas ' .. fnameescape(OTHER)
  assert_true(t.WaitFor(() => len(t.Sent('textDocument/didOpen')) == 2),
    'the document should be sent under the new name')
  var closed = t.Sent('textDocument/didClose')
  assert_equal(1, len(closed))
  assert_equal(util.PathToUri(t.SRC), closed[0].params.textDocument.uri)
  var doc = t.Sent('textDocument/didOpen')[1].params.textDocument
  assert_equal(util.PathToUri(OTHER), doc.uri)
  assert_equal("one\ntwo\n", doc.text)
  assert_equal(['detached', 'attached'], g:seen)

  setline(2, 'TWO')
  listener_flush()
  assert_true(t.WaitFor(() => !t.Sent('textDocument/didChange')->empty()),
    'the change should go out')
  assert_equal(util.PathToUri(OTHER),
    t.Sent('textDocument/didChange')[0].params.textDocument.uri)
enddef

def g:Test_diagnostics_reach_the_location_list()
  const REPORT = {
    range: {start: {line: 2, character: 4}, end: {line: 2, character: 10}},
    severity: 2,
    source: 'test',
    message: 'a warning',
    relatedInformation: [{
      location: {uri: 'file://' .. t.SRC,
        range: {start: {line: 0, character: 4},
          end: {line: 0, character: 8}}},
      message: 'declared here',
    }],
  }
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [REPORT]}}],
  }, ['int main(void)', '{', '    return 0;', '}']))

  assert_true(t.WaitFor(() =>
    !sign_getplaced('%', {group: 'lsp'})[0].signs->empty()),
  'a sign should be placed')

  LspDiag
  var items = getqflist()
  assert_equal(2, len(items), 'the report and what it points at')
  assert_equal(3, items[0].lnum)
  assert_equal(5, items[0].col)
  assert_equal('W', items[0].type)
  assert_equal('[test] a warning', items[0].text)
  assert_equal(1, items[1].lnum)
  assert_equal('  declared here', items[1].text)
  cclose
enddef

# The server may report in any order; the list is in the order of the lines
# and columns, the related information staying after its report.
def g:Test_the_list_is_in_the_order_of_the_lines()
  def Report(line: number, character: number, message: string): dict<any>
    return {range: {start: {line: line, character: character},
      end: {line: line, character: character + 1}}, message: message}
  enddef
  var related = Report(2, 4, 'third')
  related.relatedInformation = [{
    location: {uri: 'file://' .. t.SRC, range: {
      start: {line: 1, character: 0}, end: {line: 1, character: 1}}},
    message: 'declared here',
  }]
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [
        related, Report(0, 7, 'second'), Report(0, 4, 'first')]}}],
  }, ['int a, b;', 'int main(void)', '    return a + b;']))

  assert_true(t.WaitFor(() =>
    !sign_getplaced('%', {group: 'lsp'})[0].signs->empty()),
    'the signs should be placed')

  LspDiag
  assert_equal([[1, 5, 'first'], [1, 8, 'second'], [3, 5, 'third'],
    [2, 1, '  declared here']],
    getqflist()->mapnew((_, e) => [e.lnum, e.col,
      e.text->substitute('^\[.\{-}\] ', '', '')]))
  cclose
enddef

# Only a file under the home directory and not under the current one is named
# with "~".
def g:Test_a_list_names_the_file_as_ls_does()
  const REPORT = {
    range: {start: {line: 2, character: 4}, end: {line: 2, character: 10}},
    severity: 2,
    source: 'test',
    message: 'a warning',
    relatedInformation: [{
      location: {uri: 'file://' .. t.SRC,
        range: {start: {line: 0, character: 4},
          end: {line: 0, character: 8}}},
      message: 'declared here',
    }],
  }
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [REPORT]}}],
  }, ['int main(void)', '{', '    return 0;', '}']))
  assert_true(t.WaitFor(() =>
    !sign_getplaced('%', {group: 'lsp'})[0].signs->empty()),
  'a sign should be placed')

  var home = $HOME
  var cwd = getcwd()
  try
    $HOME = fnamemodify(t.SRC, ':h')
    cd $HOME/..
    LspDiag
    assert_equal(['~/Xsrc.c|3 col 5 warning| [test] a warning',
      '~/Xsrc.c|1 col 5|   declared here'], getline(1, '$'))
    cclose
  finally
    $HOME = home
    execute 'cd' fnameescape(cwd)
  endtry
enddef

def g:Test_a_file_opened_from_a_list_has_the_short_name()
  const REFERRING = t.SRC->substitute('\.c$', '_referring.c', '')
  const RELATED = t.SRC->substitute('\.c$', '_related.c', '')
  const REPORTED = t.SRC->substitute('\.c$', '_reported.c', '')
  for file in [REFERRING, RELATED, REPORTED]
    writefile(['int one;'], file, 'D')
  endfor
  def At(file: string): dict<any>
    return {uri: 'file://' .. file, range: {start: {line: 0, character: 4},
      end: {line: 0, character: 7}}}
  enddef
  var report = ErrorAt(0, 'here')
  report.relatedInformation = [{location: At(RELATED), message: 'there'}]
  assert_true(t.StartServer({
    capabilities: Offering({referencesProvider: true, diagnosticProvider:
      {interFileDependencies: true, workspaceDiagnostics: true}}),
    replies: {'textDocument/references': [At(REFERRING)]},
    hold: ['workspace/diagnostic'],
    notify: [
      {method: 'textDocument/publishDiagnostics',
        params: {uri: 'file://' .. REPORTED,
          diagnostics: [ErrorAt(0, 'elsewhere')]}},
      {method: 'textDocument/publishDiagnostics',
        params: {uri: 'file://' .. t.SRC, diagnostics: [report]}}],
  }, ['int one;']))
  assert_true(t.WaitFor(() =>
    !sign_getplaced('%', {group: 'lsp'})[0].signs->empty()),
    'a sign should be placed')
  defer chdir(getcwd())
  chdir(fnamemodify(t.SRC, ':h'))

  def Names(): list<string>
    return getqflist()->mapnew((_, e) => bufname(e.bufnr))
  enddef
  # Vim itself shortens the names when it fills a quickfix buffer left from an
  # earlier list.
  def WipeListBuffer()
    execute 'bwipe!' getqflist({qfbufnr: 0}).qfbufnr
  enddef
  LspDiag
  assert_equal('Xsrc_related.c', Names()->get(1, ''))
  WipeListBuffer()
  LspWorkspaceDiag
  assert_true(index(Names(), 'Xsrc_reported.c') >= 0,
    'the names: ' .. string(Names()))
  WipeListBuffer()
  setqflist([], 'f')
  LspReferences
  assert_true(t.WaitFor(() => len(getqflist()) == 1),
    'the reference should be listed')
  assert_equal(['Xsrc_referring.c'], Names())
  cfirst
  assert_equal('Xsrc_referring.c', bufname('%'))
enddef

# An error at the start of line "line", the way a server reports it.
def ErrorAt(line: number, message: string): dict<any>
  return {range: {start: {line: line, character: 0},
    end: {line: line, character: 3}}, severity: 1, message: message}
enddef

# The texts of the entries of the quickfix list "id".
def ListTexts(id: number): list<string>
  return getqflist({id: id, items: 0}).items->mapnew((_, e) => e.text)
enddef

# The list :LspDiag made follows the reports while another list is the
# current one, and is that list again when :colder goes back to it.
def g:Test_the_diagnostic_list_follows_the_reports()
  defer setqflist([], 'f')
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [ErrorAt(0, 'before')]}}],
    ask: {'textDocument/didChange': [{notify: true,
      method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [ErrorAt(1, 'after')]}}]},
  }, ['int one;', 'int two;']))
  assert_true(t.WaitFor(() =>
    !sign_getplaced('%', {group: 'lsp'})[0].signs->empty()),
    'a sign should be placed')

  LspDiag
  cclose
  var id = getqflist({id: 0}).id
  assert_equal(['before'], ListTexts(id))
  setqflist([], ' ', {title: 'other'})

  setline(1, 'int three;')
  listener_flush()
  assert_true(t.WaitFor(() => ListTexts(id) == ['after']),
    'the list should follow: ' .. string(ListTexts(id)))
  assert_equal('other', getqflist({title: 0}).title)
  colder
  assert_equal([id, ['after']], [getqflist({id: 0}).id, ListTexts(0)])
enddef

# :LspDiag again goes back to the list it made before, rather than putting
# another one on the stack, and keeps the entry that was selected.  A list
# pushed off the stack is made again.
def g:Test_LspDiag_again_goes_back_to_its_list()
  defer setqflist([], 'f')
  setqflist([], 'f')
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC,
        diagnostics: [ErrorAt(0, 'first'), ErrorAt(1, 'second')]}}],
  }, ['int one;', 'int two;']))
  assert_true(t.WaitFor(() =>
    len(sign_getplaced('%', {group: 'lsp'})[0].signs) == 2),
    'the signs should be placed')

  LspDiag
  cclose
  var id = getqflist({id: 0}).id
  setqflist([], 'a', {idx: 2})
  setqflist([], ' ', {title: 'other'})
  assert_equal(2, getqflist({nr: '$'}).nr)

  LspDiag
  cclose
  assert_equal([2, id, 2], [getqflist({nr: '$'}).nr, getqflist({id: 0}).id,
    getqflist({idx: 0}).idx])

  for i in range(10)
    setqflist([], ' ', {title: 'other ' .. i})
  endfor
  assert_equal(0, getqflist({id: id}).id, 'the list should be pushed off')
  LspDiag
  cclose
  assert_notequal(id, getqflist({id: 0}).id)
  assert_equal('LSP diagnostics', getqflist({title: 0}).title)
enddef

# The reports go when the buffer is unloaded, and the list is left empty;
# loaded again, the buffer gets its reports into the same list.
def g:Test_the_diagnostic_list_follows_an_unloaded_buffer()
  defer setqflist([], 'f')
  assert_true(t.StartServer({
    capabilities: SYNC,
    ask: {'textDocument/didOpen': [{notify: true,
      method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [ErrorAt(0, 'here')]}}]},
  }, ['int one;']))
  assert_true(t.WaitFor(() =>
    !sign_getplaced('%', {group: 'lsp'})[0].signs->empty()),
    'a sign should be placed')
  var bufnr = bufnr()

  LspDiag
  cclose
  var id = getqflist({id: 0}).id
  enew
  assert_false(bufloaded(bufnr))
  assert_equal([], ListTexts(id))

  execute 'buffer ' .. bufnr
  setfiletype c
  assert_true(t.WaitFor(() => ListTexts(id) == ['here']),
    'the list should be filled in again: ' .. string(ListTexts(id)))
enddef

# The same with the location list, which :LspDiag goes back to only in the
# window it belongs to.
def g:Test_the_diagnostic_location_list_follows_the_reports()
  g:lsp_client_config = get(g:, 'lsp_client_config', {})
  g:lsp_client_config.location_list = true
  defer execute('unlet g:lsp_client_config.location_list')
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [ErrorAt(0, 'before')]}}],
    ask: {'textDocument/didChange': [{notify: true,
      method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [ErrorAt(1, 'after')]}}]},
  }, ['int one;', 'int two;']))
  defer setloclist(0, [], 'f')
  setloclist(0, [], 'f')
  assert_true(t.WaitFor(() =>
    !sign_getplaced('%', {group: 'lsp'})[0].signs->empty()),
    'a sign should be placed')
  var Texts = (winid: number, id: number) =>
    getloclist(winid, {id: id, items: 0}).items->mapnew((_, e) => e.text)

  var winid = win_getid()
  LspDiag
  lclose
  var id = getloclist(winid, {id: 0}).id
  setloclist(winid, [], ' ', {title: 'other'})

  setline(1, 'int three;')
  listener_flush()
  assert_true(t.WaitFor(() => Texts(winid, id) == ['after']),
    'the list should follow: ' .. string(Texts(winid, id)))

  LspDiag
  lclose
  assert_equal([2, id], [getloclist(winid, {nr: '$'}).nr,
    getloclist(winid, {id: 0}).id])

  # Another window gets a list of its own.
  split
  var other = win_getid()
  LspDiag
  lclose
  assert_notequal(id, getloclist(other, {id: 0}).id)
  assert_equal(['after'], Texts(other, 0))
  win_execute(other, 'close')
enddef

# Line 2 has an info item and an error, line 4 a warning and line 6 a hint.
def StartWithSeverities(): bool
  def At(line: number, character: number, severity: number): dict<any>
    return {range: {start: {line: line, character: character},
      end: {line: line, character: character + 3}}, severity: severity,
      message: 'severity ' .. severity}
  enddef
  var ok = t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [
        At(1, 0, 3), At(1, 4, 1), At(3, 4, 2), At(5, 0, 4)]}}],
  }, ['int one;', 'int two;', 'int three;', 'int four;', 'int five;',
    'int six;'])
  return ok && t.WaitFor(() =>
    len(sign_getplaced('%', {group: 'lsp'})[0].signs) == 4)
enddef

# Every diagnostic is stopped at, where it starts, also the second one on a
# line.  A count goes as far as there are diagnostics.
def g:Test_LspDiagNext_and_LspDiagPrev_go_from_diagnostic_to_diagnostic()
  assert_true(StartWithSeverities(), 'the signs should be placed')

  cursor(1, 1)
  var seen: list<list<number>> = []
  for _ in range(4)
    LspDiagNext
    seen->add([line('.'), col('.')])
  endfor
  assert_equal([[2, 1], [2, 5], [4, 5], [6, 1]], seen)
  LspDiagNext
  assert_equal([6, 1], [line('.'), col('.')])
  assert_equal('lsp: no later diagnostic', LastMessage())

  LspDiagPrev
  assert_equal([4, 5], [line('.'), col('.')])
  normal! ``
  assert_equal([6, 1], [line('.'), col('.')], 'the jumplist has the start')

  :9LspDiagPrev
  assert_equal([2, 1], [line('.'), col('.')])
  LspDiagPrev
  assert_equal('lsp: no earlier diagnostic', LastMessage())
  :2LspDiagNext
  assert_equal([4, 5], [line('.'), col('.')])

  # From inside a diagnostic, back goes to where it starts.
  cursor(2, 6)
  LspDiagPrev
  assert_equal([2, 5], [line('.'), col('.')])
  cursor(2, 6)
  LspDiagNext
  assert_equal([4, 5], [line('.'), col('.')])
enddef

# Line 2 has three diagnostics starting at the same place, an error over "H",
# another over "H(), C" and a warning over "H(", and an error over "C" after
# them.
def StartWithOnePlace(): bool
  def At(from: number, to: number, severity: number,
      message: string): dict<any>
    return {range: {start: {line: 1, character: from},
      end: {line: 1, character: to}}, severity: severity, message: message}
  enddef
  var ok = t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [
        At(4, 6, 2, 'warning'), At(4, 10, 1, 'wide'), At(9, 10, 1, 'C'),
        At(4, 5, 1, 'narrow')]}}],
  }, ['void G() {', '    H(), C();', '}'])
  return ok && t.WaitFor(() =>
    !sign_getplaced('%', {group: 'lsp'})[0].signs->empty())
enddef

def Echoed(): string
  return execute('call lsp#diag#EchoAtCursor()')->trim("\n", 1)
enddef

def MessageLine(): string
  redraw
  return range(1, &columns)
    ->mapnew((_, col) => screenstring(&lines - &cmdheight + 1, col))
    ->join('')->substitute('\s\s.*', '', '')
enddef

def Moved(lnum: number)
  redraw
  cursor(lnum, 1)
  doautocmd <nomodeline> CursorMoved
enddef

def Errors(): number
  return b:->get('lsp_diag_count', {})->get('error', 0)
enddef

const FAULT = {range: {start: {line: 0, character: 4},
  end: {line: 0, character: 7}}, severity: 1, message: 'a fault'}

def Published(items: list<dict<any>>): dict<any>
  return {notify: true, method: 'textDocument/publishDiagnostics',
    params: {uri: 'file://' .. t.SRC, diagnostics: items}}
enddef

def g:Test_the_message_goes_with_the_diagnostic()
  set cmdheight=1
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [Published([FAULT])],
    ask: {'textDocument/didChange': [Published([])]},
  }, ['int one;', 'int two;']))
  assert_true(t.WaitFor(() => Errors() == 1), 'the fault should be reported')

  Moved(1)
  assert_equal('Error: a fault', MessageLine())
  Moved(2)
  assert_equal('', MessageLine(), 'on a line without one')
  echo 'something else'
  Moved(2)
  assert_equal('something else', MessageLine())
  Moved(1)
  redraw
  echo 'something else'
  setline(2, 'int three;')
  listener_flush()
  assert_true(t.WaitFor(() => Errors() == 0))
  assert_equal('something else', MessageLine(), 'not taken for its own')
enddef

def g:Test_the_message_goes_when_the_diagnostic_is_fixed()
  set cmdheight=1
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [Published([FAULT])],
    ask: {'textDocument/didChange': [Published([])]},
  }, ['int one;']))
  assert_true(t.WaitFor(() => Errors() == 1), 'the fault should be reported')
  Moved(1)
  assert_equal('Error: a fault', MessageLine())
  setline(1, 'int fixed;')
  listener_flush()
  assert_true(t.WaitFor(() => Errors() == 0))
  assert_equal('', MessageLine())
enddef

def g:Test_what_a_server_that_exited_has_shown_goes()
  g:lsp_client_config.inlay_hint = true
  defer execute('unlet g:lsp_client_config.inlay_hint')
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true, inlayHintProvider: true}),
    replies: {'textDocument/inlayHint': [
      {position: {line: 0, character: 7}, label: ': int', kind: 1}]},
    notify: [Published([FAULT])],
    die: ['textDocument/hover'],
  }, ['int one;']))
  var Signs = () => sign_getplaced('%', {group: 'lsp'})[0].signs
  var Hints = () => prop_list(1)->filter((_, p) => p.type =~ '^LspInlay')
  doautocmd WinScrolled
  assert_true(t.WaitFor(() => !Signs()->empty() && !Hints()->empty()),
    'the sign and the hint should be shown')
  silent! LspHover
  assert_true(t.WaitFor(() => Signs()->empty()), 'the sign should go')
  assert_equal([], Hints())
  assert_equal(0, Errors())
  assert_match('exited  1 buffer  0 diagnostics', execute('LspStatus'))
  assert_notmatch('no server', execute('LspLog'))
enddef

# Diagnostics starting at the same place are gone through one by one, the
# most severe and then the narrowest first, with the cursor staying there and
# the message line telling which one it is.
def g:Test_diagnostics_at_the_same_place_are_gone_through_one_by_one()
  assert_true(StartWithOnePlace(), 'the signs should be placed')

  cursor(1, 1)
  var seen: list<list<any>> = []
  for _ in range(4)
    LspDiagNext
    seen->add([line('.'), col('.'), Echoed()])
  endfor
  assert_equal([[2, 5, '(1/3) Error: narrow'], [2, 5, '(2/3) Error: wide'],
    [2, 5, '(3/3) Warning: warning'], [2, 10, 'Error: C']], seen)
  LspDiagPrev
  assert_equal([2, 5, '(3/3) Warning: warning'],
    [line('.'), col('.'), Echoed()], 'coming back stops at the last one')
  LspDiagPrev
  assert_equal('(2/3) Error: wide', Echoed())
  normal! ``
  assert_equal([2, 10], [line('.'), col('.')],
    'a move that stays is not in the jumplist')

  cursor(1, 1)
  :2LspDiagNext
  assert_equal([2, 5, '(2/3) Error: wide'], [line('.'), col('.'), Echoed()])
  LspDiagNext error
  assert_equal([2, 10, 'Error: C'], [line('.'), col('.'), Echoed()])
  LspDiagPrev error
  assert_equal('(2/2) Error: wide', Echoed(), 'only the errors are counted')

  # Leaving the place forgets where in it the cursor was; the cursor at the
  # start of a diagnostic is at the first one there.
  cursor(2, 6)
  doautocmd <nomodeline> CursorMoved
  cursor(2, 5)
  doautocmd <nomodeline> CursorMoved
  assert_equal('Error: narrow (+2)', Echoed())
  LspDiagNext
  assert_equal('(2/3) Error: wide', Echoed())

  # So does a change in the buffer.
  setline(3, '} ')
  LspDiagNext
  assert_equal('(2/3) Error: wide', Echoed())
enddef

def g:Test_LspDiagNext_stops_at_what_is_as_severe_as_asked()
  assert_true(StartWithSeverities(), 'the signs should be placed')

  cursor(1, 1)
  LspDiagNext error
  assert_equal([2, 5], [line('.'), col('.')], 'the error, not the info item')
  LspDiagNext error
  assert_equal([2, 5], [line('.'), col('.')])
  LspDiagNext warning
  assert_equal([4, 5], [line('.'), col('.')])
  LspDiagNext info
  assert_equal([4, 5], [line('.'), col('.')], 'a hint is less severe')
  LspDiagPrev info
  assert_equal([2, 5], [line('.'), col('.')])

  # The start of the name is enough.
  LspDiagNext w
  assert_equal([4, 5], [line('.'), col('.')])
  LspDiagPrev err
  assert_equal([2, 5], [line('.'), col('.')])

  LspDiagNext bogus
  assert_equal([2, 5], [line('.'), col('.')])
  assert_equal('lsp: not a severity: bogus', LastMessage())
  LspDiagNext errors
  assert_equal('lsp: not a severity: errors', LastMessage())
  assert_equal(['error', 'warning', 'info', 'hint'],
    getcompletion('LspDiagNext ', 'cmdline'))
  assert_equal(['warning'], getcompletion('LspDiagPrev w', 'cmdline'))
enddef

# The marks move with the text before the server reports again, and so does
# where the mappings go.  In Visual mode the selection is taken along.
def g:Test_the_diagnostic_mappings_follow_the_marks()
  assert_true(StartWithSeverities(), 'the signs should be placed')

  append(0, 'int zero;')
  cursor(1, 1)
  execute "normal \<Plug>(lsp-diag-next)"
  assert_equal([3, 1], [line('.'), col('.')])
  execute "normal 2\<Plug>(lsp-diag-next)"
  assert_equal([5, 5], [line('.'), col('.')])
  execute "normal \<Plug>(lsp-diag-prev)"
  assert_equal([3, 5], [line('.'), col('.')])
  assert_equal('Error: severity 1', Echoed(), 'the report is still found')

  cursor(1, 1)
  execute "normal v\<Plug>(lsp-diag-next)\<Esc>"
  assert_equal([[1, 1], [3, 1]], [getpos("'<")[1 : 2], getpos("'>")[1 : 2]])
  normal! ``
  assert_equal([1, 1], [line('.'), col('.')])

  # The mapping for a severity that the help suggests.
  nnoremap ]E <Cmd>execute v:count1 'LspDiagNext warning'<CR>
  defer execute('nunmap ]E')
  normal ]E
  assert_equal([3, 5], [line('.'), col('.')])
  normal 2]E
  assert_equal([5, 5], [line('.'), col('.')])
enddef

# A server reports a brace missing at the end of the file past the last line.
# It is shown on the last line, empty or not, and :LspDiagNext goes there.
def g:Test_a_diagnostic_past_the_last_line_is_on_the_last_one()
  const LINES = ['void F() {', '  {', '    ;', '  }', '', 'void G() {}']
  for lines in [LINES, LINES + ['']]
    t.StopServer()
    assert_true(t.StartServer({
      capabilities: SYNC,
      notify: [{method: 'textDocument/publishDiagnostics',
        params: {uri: 'file://' .. t.SRC, diagnostics: [
          {range: {start: {line: len(lines), character: 0},
            end: {line: len(lines), character: 0}},
          severity: 1, message: "expected '}'"}]}}],
    }, lines))
    assert_true(t.WaitFor(() =>
      !sign_getplaced('%', {group: 'lsp'})[0].signs->empty()),
      'a sign should be placed')

    assert_equal([len(lines)], sign_getplaced('%', {group: 'lsp'})[0].signs
      ->mapnew((_, s) => s.lnum))
    assert_equal("expected '}'",
      lsp#diag#AtCursor(bufnr(), len(lines), 1).item.message)
    assert_equal([len(lines[-1]) + 1],
      prop_list(len(lines))->mapnew((_, p) => p.col))
    cursor(1, 1)
    LspDiagNext
    assert_equal(len(lines), line('.'))
  endfor
enddef

# Of the diagnostics on the cursor line, the one shown is the nearest to the
# cursor, then the most severe, then the narrowest, with how many others are
# as near.
def g:Test_the_diagnostic_shown_is_the_one_at_the_cursor()
  def At(from: number, to: number, severity: number,
      message: string): dict<any>
    return {range: {start: {line: 1, character: from},
      end: {line: 1, character: to}}, severity: severity, message: message}
  enddef
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [
        At(4, 12, 2, 'wide'), At(4, 5, 1, 'H'), At(9, 10, 1, 'C'),
        At(9, 10, 1, 'C again')]}}],
  }, ['void G() {', '    H(), C();', '}']))
  assert_true(t.WaitFor(() =>
    !sign_getplaced('%', {group: 'lsp'})[0].signs->empty()),
    'the signs should be placed')

  var Shown = (col: number) => lsp#diag#AtCursor(bufnr(), 2, col)
    ->mapnew((k, v) => k == 'item' ? v.message : v)
  assert_equal({item: 'H', more: 1}, Shown(1), 'before both H and wide')
  assert_equal({item: 'H', more: 1}, Shown(5), 'on both H and wide')
  assert_equal({item: 'wide', more: 0}, Shown(7), 'on wide only')
  assert_equal({item: 'C', more: 2}, Shown(10), 'the first of two the same')
  assert_equal({item: 'wide', more: 0}, Shown(13), 'just past wide')
  assert_equal({}, lsp#diag#AtCursor(bufnr(), 1, 1))

  cursor(2, 10)
  assert_equal("\nError: C (+2)", execute('call lsp#diag#EchoAtCursor()'))
enddef

# Moving to a diagnostic selects it in the list of :LspDiag, also when another
# list has been made since, and :cnext goes on from there.
def g:Test_moving_to_a_diagnostic_selects_it_in_the_list()
  defer setqflist([], 'f')
  assert_true(StartWithSeverities(), 'the signs should be placed')
  LspDiag
  var id = getqflist({id: 0}).id
  wincmd p
  setqflist([], ' ', {title: 'other'})
  var Selected = () => getqflist({id: id, idx: 0}).idx

  cursor(1, 1)
  LspDiagNext
  assert_equal(1, Selected(), 'the info item, first on line 2')
  cursor(1, 1)
  LspDiagNext error
  assert_equal(2, Selected(), 'the error on line 2')
  execute "normal \<Plug>(lsp-diag-next)"
  assert_equal(3, Selected(), 'the warning on line 4')
  assert_equal('other', getqflist({title: 0}).title)

  colder
  cnext
  assert_equal([6, 1], [line('.'), col('.')], 'the hint after the warning')
  cclose

  copen
  var qfwin = win_getid()
  wincmd p
  cursor(3, 1)
  LspDiagNext warning
  assert_equal([3, "\n3"], [getqflist({idx: 0}).idx,
    win_execute(qfwin, 'echo line(".")')], 'the window follows')
  cclose
enddef

# The list has the diagnostics starting at the same place in the order the
# moves go through them, and :cnext goes on from the one moved to.
def g:Test_moving_selects_each_diagnostic_at_the_same_place()
  defer setqflist([], 'f')
  assert_true(StartWithOnePlace(), 'the signs should be placed')
  LspDiag
  cclose
  assert_equal(['narrow', 'wide', 'warning', 'C'],
    getqflist()->mapnew((_, e) => e.text))
  var Selected = () => getqflist({idx: 0}).idx

  cursor(1, 1)
  LspDiagNext
  assert_equal(1, Selected())
  LspDiagNext
  assert_equal(2, Selected())
  cnext
  assert_equal([3, [2, 5]], [Selected(), [line('.'), col('.')]])

  # The moves go on from where :cnext and :cprevious went.
  assert_equal('(3/3) Warning: warning', Echoed())
  LspDiagNext
  assert_equal([4, [2, 10]], [Selected(), [line('.'), col('.')]])
  cprevious
  assert_equal('(3/3) Warning: warning', Echoed())
  LspDiagPrev
  assert_equal([2, '(2/3) Error: wide'], [Selected(), Echoed()])
enddef

# While the window of the list shows the diagnostic at the cursor selected,
# the message line is left to it.
def g:Test_the_message_line_is_left_to_the_window_of_the_list()
  defer setqflist([], 'f')
  assert_true(StartWithOnePlace(), 'the signs should be placed')
  LspDiag
  wincmd p
  defer execute('cclose')

  cursor(1, 1)
  LspDiagNext
  assert_equal('', Echoed())
  LspDiagNext
  assert_equal('', Echoed())
  cnext
  assert_equal('', Echoed(), 'after :cnext too')

  cursor(2, 10)
  assert_equal('Error: C (+1)', Echoed(), 'not the one selected')
  cclose
  cursor(1, 1)
  :2LspDiagNext
  assert_equal('(2/3) Error: wide', Echoed(), 'without the window')
  copen
  wincmd p
  setqflist([], ' ', {title: 'other'})
  assert_equal('(2/3) Error: wide', Echoed(), 'with another list in it')
enddef

# The location list changes only for a move in the window it belongs to.
def g:Test_moving_selects_in_the_location_list_of_the_window()
  g:lsp_client_config = get(g:, 'lsp_client_config', {})
  g:lsp_client_config.location_list = true
  defer execute('unlet g:lsp_client_config.location_list')
  assert_true(StartWithSeverities(), 'the signs should be placed')
  var winid = win_getid()
  LspDiag
  lclose
  var id = getloclist(winid, {id: 0}).id
  var Selected = () => getloclist(winid, {id: id, idx: 0}).idx

  split
  var other = win_getid()
  cursor(3, 1)
  LspDiagNext
  assert_equal(1, Selected(), 'not from another window')
  win_execute(other, 'close')

  cursor(3, 1)
  LspDiagNext
  assert_equal(3, Selected())
  setloclist(winid, [], 'f')
enddef

const TRIGGERS = {resolveProvider: false, triggerCharacters: ['.']}

# What Vim asks on its own, rather than 'omnifunc': "keys" is typed at the end
# of "line", which is what drives the completion.  Only one character is
# typed, so what goes out is what that character brought on.
def TypeInto(line: string, keys: string): bool
  var ok = t.StartServer({
    capabilities: Offering({completionProvider: TRIGGERS}),
    replies: {'textDocument/completion': {isIncomplete: false, items: []}},
  }, ['int main(void)', '{', line, '}'])
  setlocal complete=o
  setlocal autocomplete
  # Autocompletion holds off while a key is waiting, which is all feedkeys()
  # ever leaves.
  test_override('char_avail', 1)
  cursor(3, 1)
  feedkeys('A' .. keys .. "\<Esc>", 'tx')
  return ok
enddef

def CleanUp()
  test_override('ALL', 0)
  setlocal noautocomplete
  setlocal complete=.,w,b,u,t,i
enddef

def g:Test_nothing_is_asked_for_where_a_word_does_not_start()
  assert_true(TypeInto('    ', '('))
  assert_false(t.WaitFor(() =>
    !t.Sent('textDocument/completion')->empty(), 200),
  'the server should be left alone after a bracket')
  CleanUp()
enddef

# The server is told why it is being asked; see |completion-context|.
def g:Test_the_server_is_told_why_it_was_asked()
  assert_true(TypeInto('    (', '.'))
  assert_true(t.WaitFor(() => !t.Sent('textDocument/completion')->empty()),
    'the server should be asked after a trigger character')
  assert_equal({triggerKind: 2, triggerCharacter: '.'},
    t.Sent('textDocument/completion')[0].params.context)
  CleanUp()
enddef

# A list the server cut short is asked for again as the word grows, rather
# than narrowed down here.
def g:Test_a_list_the_server_cut_short_is_asked_for_again()
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: TRIGGERS}),
    replies: {'textDocument/completion': {isIncomplete: true, items: [
      {label: 'alpha'}, {label: 'alphabet'}]}},
  }, ['int main(void)', '{', '    al', '}']))

  cursor(3, 7)
  call('lsp#OmniFunc', [1, ''])
  var answer = call('lsp#OmniFunc', [0, 'al'])
  assert_equal(v:t_dict, type(answer))
  assert_equal('always', answer.refresh)
  assert_equal(['alpha', 'alphabet'],
    answer.words->mapnew((_, w) => w.word))
  assert_equal(1, t.Sent('textDocument/completion')[0].params.context.triggerKind)

  # The next round asks again about the same list.
  call('lsp#OmniFunc', [0, 'alp'])
  assert_equal(3,
    t.Sent('textDocument/completion')[1].params.context.triggerKind)
  doautocmd CompleteDone
enddef

# The items start with the word, or with "fuzzy" in 'completeopt' match it
# the way matchfuzzy() does.
def g:Test_the_word_is_matched_as_completeopt_says()
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: TRIGGERS}),
    replies: {'textDocument/completion': {isIncomplete: false, items: [
      {label: 'list2str'}, {label: 'strlen'}, {label: 'l2s_table'}]}},
  }, ['int main(void)', '{', '    l2s', '}']))
  var save_completeopt = &completeopt
  try
    cursor(3, 8)
    set completeopt=menu
    call('lsp#OmniFunc', [1, ''])
    assert_equal(['l2s_table'], call('lsp#OmniFunc', [0, 'l2s'])
      ->mapnew((_, w) => w.word))
    set completeopt=menu,fuzzy
    call('lsp#OmniFunc', [1, ''])
    assert_equal(['list2str', 'l2s_table'], call('lsp#OmniFunc', [0, 'l2s'])
      ->mapnew((_, w) => w.word))
  finally
    &completeopt = save_completeopt
  endtry
  doautocmd CompleteDone
enddef

# What the server returned for one list does not carry into the next.
def g:Test_a_list_cut_short_does_not_outlive_its_completion()
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: TRIGGERS}),
    replies: {'textDocument/completion': {isIncomplete: true, items: [
      {label: 'alpha'}, {label: 'alphabet'}]}},
  }, ['int main(void)', '{', '    al', '}']))

  cursor(3, 7)
  call('lsp#OmniFunc', [1, ''])
  call('lsp#OmniFunc', [0, 'al'])
  call('lsp#OmniFunc', [1, ''])
  call('lsp#OmniFunc', [0, 'alp'])
  doautocmd CompleteDone
  call('lsp#OmniFunc', [1, ''])
  call('lsp#OmniFunc', [0, 'al'])

  # Asked, asked again about the same list, and asked afresh.
  assert_equal([1, 3, 1], t.Sent('textDocument/completion')
    ->mapnew((_, m) => m.params.context.triggerKind))
  doautocmd CompleteDone
enddef

def g:Test_a_trigger_character_is_a_place_to_complete()
  assert_true(TypeInto('    (', '.'))
  assert_true(t.WaitFor(() => !t.Sent('textDocument/completion')->empty()),
    'the server should be asked after a trigger character')
  CleanUp()
enddef

def g:Test_what_is_asked_for_by_hand_reaches_the_server_anywhere()
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: TRIGGERS}),
    replies: {'textDocument/completion': {isIncomplete: false, items: []}},
  }, ['int main(void)', '{', '    f(', '}']))

  cursor(3, 1)
  feedkeys("A\<C-X>\<C-O>\<Esc>", 'tx')
  assert_true(t.WaitFor(() => !t.Sent('textDocument/completion')->empty()),
    'CTRL-X CTRL-O should ask even after a bracket')
  # Nothing brought it on, a key asked for it.
  assert_equal({triggerKind: 1},
    t.Sent('textDocument/completion')[0].params.context)
enddef

# A key asking through the entry in 'complete' is not held to a place worth
# completing at, the way what Vim asks on its own is.
def g:Test_a_key_asking_through_complete_reaches_the_server_too()
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: TRIGGERS}),
    replies: {'textDocument/completion': {isIncomplete: false, items: []}},
  }, ['int main(void)', '{', '    f(', '}']))

  setlocal complete=o
  cursor(3, 1)
  feedkeys("A\<C-N>\<Esc>", 'tx')
  assert_true(t.WaitFor(() => !t.Sent('textDocument/completion')->empty()),
    'CTRL-N should ask even after a bracket')
  CleanUp()
enddef

def g:Test_the_edits_around_a_completed_word()
  const ITEM = {
    label: 'printf',
    filterText: 'printf',
    insertText: 'printf',
    insertTextFormat: 1,
    kind: 3,
    additionalTextEdits: [{
      newText: "#include <stdio.h>\n",
      range: {start: {line: 0, character: 0}, end: {line: 0, character: 0}},
    }],
  }
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false}}),
    replies: {'textDocument/completion': {isIncomplete: false, items: [ITEM]}},
  }, ['int main(void)', '{', '    prin', '}']))

  stopped_at = []
  cursor(3, 8)
  # The edits around the word land after the event that carries the word, so
  # the typing waits for them.
  feedkeys("A\<C-X>\<C-O>\<C-Y>(\<C-R>=g:StopWhenEdited()\<CR>\<Esc>", 'tx')
  assert_equal('#include <stdio.h>', getline(1), 'the include should be added')
  assert_equal('    printf(', getline(4))
  assert_equal([4, 12], stopped_at, 'the cursor should go down with its line')
  assert_equal(4, line('.'))
enddef

# Read from the typeahead, so that Insert mode is still on; the sleep gives
# the edits and the answers to them their turn.
var asked_at: list<any> = []

def g:SignatureAsked(): string
  sleep 400m
  asked_at = t.Sent('textDocument/signatureHelp')
    ->mapnew((_, m) => m.params.position)
  return ''
enddef

# The server is asked about a place in the file, and an import put in above
# the call moves it after the asking.
def g:Test_the_signature_of_a_call_a_completion_imported_for()
  const ITEM = {
    label: 'printf',
    filterText: 'printf',
    insertText: 'printf',
    insertTextFormat: 1,
    kind: 3,
    additionalTextEdits: [{
      newText: "#include <stdio.h>\n",
      range: {start: {line: 0, character: 0}, end: {line: 0, character: 0}},
    }],
  }
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false},
      signatureHelpProvider: {triggerCharacters: ['(']}}),
    replies: {
      'textDocument/completion': {isIncomplete: false, items: [ITEM]},
      'textDocument/signatureHelp': {signatures: [{label: 'printf(fmt)'}],
        activeSignature: 0, activeParameter: 0},
    },
  }, ['int main(void)', '{', '    prin', '}']))
  defer popup_clear()

  var save_delay = &autocompletedelay
  defer execute('set autocompletedelay=' .. save_delay)
  setlocal complete=o
  setlocal autocomplete
  set autocompletedelay=0
  test_override('char_avail', 1)

  asked_at = []
  cursor(3, 8)
  feedkeys("A\<C-N>\<C-Y>(\<C-R>=g:SignatureAsked()\<CR>\<Esc>", 'tx')
  CleanUp()

  assert_equal('    printf(', getline(4))
  assert_equal(2, len(asked_at), 'asked once before the import, once after')
  assert_equal({line: 3, character: 11}, asked_at[1],
    'the call is asked about where the import left it')
enddef

# Where the cursor is left has to be read while Insert mode is still on, so
# it is read from the typeahead itself.
var stopped_at: list<number> = []

def g:SnippetStop(): string
  stopped_at = [line('.'), col('.')]
  return ''
enddef

# The edits land from a timer, which the wait gives room to run.
def g:StopWhenEdited(): string
  t.WaitFor(() => getline(1) == '#include <stdio.h>')
  stopped_at = [line('.'), col('.')]
  return ''
enddef

def g:Test_a_snippet_is_put_in_with_its_stops_taken_out()
  const ITEM = {
    label: 'demo',
    filterText: 'demo',
    insertTextFormat: 2,
    kind: 3,
    textEdit: {
      # Written against the line as it is when the server is asked, which is
      # from the column completion starts at.
      range: {start: {line: 2, character: 4}, end: {line: 2, character: 4}},
      newText: 'demo(${1:int a}, ${2:int b})',
    },
  }
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false}}),
    replies: {'textDocument/completion': {isIncomplete: false, items: [ITEM]}},
  }, ['int main(void)', '{', '    dem', '}']))

  cursor(3, 7)
  feedkeys("A\<C-X>\<C-O>\<C-Y>\<C-R>=g:SnippetStop()\<CR>\<Esc>", 'tx')
  assert_equal('    demo(int a, int b)', getline(3))
  # On the first stop, ready for it to be typed over.
  assert_equal([3, 10], stopped_at)
enddef

def g:Test_a_snippet_may_reach_over_more_than_one_line()
  const ITEM = {
    label: 'do',
    filterText: 'do',
    insertTextFormat: 2,
    kind: 15,
    textEdit: {
      range: {start: {line: 2, character: 4}, end: {line: 2, character: 4}},
      newText: "do {\n\n} while ($0);",
    },
  }
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false}}),
    replies: {'textDocument/completion': {isIncomplete: false, items: [ITEM]}},
  }, ['int main(void)', '{', '    d', '}']))

  cursor(3, 5)
  feedkeys("A\<C-X>\<C-O>\<C-Y>\<C-R>=g:SnippetStop()\<CR>\<Esc>", 'tx')
  assert_equal(['    do {', '', '} while ();'], getline(3, 5))
  # "$0" wins over the first stop.
  assert_equal([5, 10], stopped_at)
enddef

def g:Test_the_stops_of_a_snippet_are_stepped_through()
  const ITEM = {
    label: 'demo',
    filterText: 'demo',
    insertTextFormat: 2,
    kind: 3,
    textEdit: {
      range: {start: {line: 2, character: 4}, end: {line: 2, character: 4}},
      newText: 'demo(${1:int a}, ${2:int b})$0',
    },
  }
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false}}),
    replies: {'textDocument/completion': {isIncomplete: false, items: [ITEM]}},
  }, ['int main(void)', '{', '    dem', '}']))

  imap <buffer> <F5> <Plug>(lsp-snippet-prev)
  smap <buffer> <F5> <Plug>(lsp-snippet-prev)
  imap <buffer> <F6> <Plug>(lsp-snippet-next)
  smap <buffer> <F6> <Plug>(lsp-snippet-next)

  cursor(3, 7)
  feedkeys("A\<C-X>\<C-O>\<C-Y>", 'tx')

  # Each stop in turn is selected, so what it stands for is typed over, and
  # going back reaches the one before.
  feedkeys("i\<F6>\<F6>\<F5>A\<Esc>", 'tx')
  assert_equal('    demo(A, int b)', getline(3))

  # "$0" comes after the numbered ones, wherever it is written.
  feedkeys("i\<F6>B\<F6>!\<Esc>", 'tx')
  assert_equal('    demo(A, B)!', getline(3))
enddef

def g:Test_the_next_snippet_starts_at_its_own_first_stop()
  const ITEM = {
    label: 'demo',
    filterText: 'demo',
    insertTextFormat: 2,
    kind: 3,
    textEdit: {
      range: {start: {line: 2, character: 4}, end: {line: 2, character: 4}},
      newText: 'demo(${1:int a}, ${2:int b})',
    },
  }
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false}}),
    replies: {'textDocument/completion': {isIncomplete: false, items: [ITEM]}},
  }, ['int main(void)', '{', '    dem', '}']))

  imap <buffer> <F6> <Plug>(lsp-snippet-next)
  smap <buffer> <F6> <Plug>(lsp-snippet-next)

  # Step into the first one, so that there is something to be left behind.
  cursor(3, 7)
  feedkeys("A\<C-X>\<C-O>\<C-Y>", 'tx')
  feedkeys("i\<F6>\<F6>\<Esc>", 'tx')

  # Another one, with a line of its own above it: taking an item with CTRL-Y
  # while the cursor is moved from CompleteDone copies a character from the
  # line above, which an empty one has none of.
  append(3, ['', '    dem'])
  cursor(5, 7)
  feedkeys("A\<C-X>\<C-O>\<C-Y>", 'tx')
  assert_equal('    demo(int a, int b)', getline(5))

  # Stepping on reaches the first stop of the new one, rather than carrying
  # on from where the one before was left.
  assert_match('cursor(5, 10)', lsp#SnippetKeys(1))
enddef

def Answered(id: string): list<dict<any>>
  return t.Trace()->filter((_, m) => string(m->get('id', '')) == "'" .. id
    .. "'")
enddef

def g:Test_the_server_is_handed_the_settings_it_asks_for()
  const SETTINGS = {fake: {on: true, nested: {deep: 7}}}
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': v:null},
    ask: {'textDocument/definition': [{
      id: 'cfg',
      method: 'workspace/configuration',
      params: {items: [{section: 'fake'}, {section: 'fake.nested.deep'},
        {section: 'nothing.here'}, {}]},
    }]},
  }, ['int one;'], {settings: SETTINGS}))

  var caps = t.Sent('initialize')[0].params.capabilities
  assert_true(caps.workspace.configuration,
    'a server has to be told it can ask')

  LspDefinition
  assert_true(t.WaitFor(() => !Answered('cfg')->empty()),
    'the server should be handed what it asked for')
  # A section is a path into "settings"; an item without one takes the lot.
  assert_equal([SETTINGS.fake, 7, v:null, SETTINGS],
    Answered('cfg')[0].result)
enddef

def g:Test_the_servers_are_told_the_settings_changed()
  assert_true(t.StartServer({
    capabilities: Offering({}),
    ask: {'workspace/didChangeConfiguration': [{
      id: 'again',
      method: 'workspace/configuration',
      params: {items: [{section: 'fake'}]},
    }]},
  }, ['int one;'], {settings: {fake: 'before'}}))

  # A whole new List, the way sourcing a vimrc again leaves one, so the entry
  # the server started from is not the one that holds the new settings.
  var entry = g:lsp_server_list[0]->copy()
  entry.settings = {fake: 'after'}
  g:lsp_server_list = [entry]
  assert_match('1 server told', execute('LspConfigReload'))
  assert_true(t.WaitFor(() => !Answered('again')->empty()),
    'the server should ask for its settings again')
  # Answered from the entry as it stands now, not the one it started with.
  assert_equal(['after'], Answered('again')[0].result)
enddef

def g:Test_a_message_comes_with_answers_to_pick_from()
  defer popup_clear()
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': v:null},
    ask: {'textDocument/definition': [{
      id: 'ask',
      method: 'window/showMessageRequest',
      params: {type: 3, message: 'start over?',
        actions: [{title: 'Yes'}, {title: 'No'}]},
    }]},
  }, ['int one;']))

  LspDefinition
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the answers should be put in a menu')
  # The menu takes the first entry on <CR>.
  feedkeys("\<CR>", 'tx')
  assert_true(t.WaitFor(() => !Answered('ask')->empty()),
    'the server should be told what was picked')
  assert_equal('Yes', Answered('ask')[0].result.title)
enddef

def g:Test_the_server_asks_for_a_file_to_be_looked_at()
  const OTHER = t.SRC->substitute('\.c$', '_more.c', '')
  writefile(['int here;', 'int there;'], OTHER)
  defer delete(OTHER)
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': v:null},
    ask: {'textDocument/definition': [{
      id: 'show',
      method: 'window/showDocument',
      params: {uri: 'file://' .. OTHER,
        selection: {start: {line: 1, character: 4},
          end: {line: 1, character: 9}}},
    }]},
  }, ['int one;']))

  LspDefinition
  assert_true(t.WaitFor(() => !Answered('show')->empty()),
    'the server should be told how it went')
  assert_true(Answered('show')[0].result.success)
  assert_match('_more\.c$', bufname('%'), 'the file should be open')
  assert_equal([2, 5], [line('.'), col('.')], 'at the place it named')
enddef

def g:Test_the_server_is_told_when_a_file_is_not_shown()
  const OTHER = t.SRC->substitute('\.c$', '_more.c', '')
  writefile(['int here;', 'int there;'], OTHER)
  defer delete(OTHER)
  const PLACE = {start: {line: 1, character: 4},
    end: {line: 1, character: 9}}
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': v:null},
    ask: {'textDocument/definition': [
      {id: 'other', method: 'window/showDocument',
        params: {uri: 'file://' .. OTHER, selection: PLACE}},
      {id: 'same', method: 'window/showDocument',
        params: {uri: 'file://' .. t.SRC, selection: PLACE}},
    ]},
  }, ['int one;', 'int two;']))
  defer execute('set hidden& | setlocal nomodified')
  set nohidden

  setline(1, 'int won;')
  cursor(1, 1)
  LspDefinition
  assert_true(t.WaitFor(() => !Answered('same')->empty()),
    'the server should be told how it went')
  assert_equal(false, Answered('other')[0].result.success)
  # The file with the changes is on the screen already.
  assert_true(Answered('same')[0].result.success)
  assert_equal(fnamemodify(t.SRC, ':t'), expand('%:t'))
  assert_equal([2, 5], [line('.'), col('.')])
enddef

def g:Test_the_tag_function_jumps_where_the_server_points()
  const OTHER = t.SRC->substitute('\.c$', '_def.c', '')
  writefile(['int here;', 'int there;', 'int demo;'], OTHER)
  defer delete(OTHER)
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': {uri: 'file://' .. OTHER,
      range: {start: {line: 2, character: 4},
        end: {line: 2, character: 8}}}},
  }, ['int demo;', 'demo = 1;']))

  setlocal tagfunc=lsp#TagFunc
  cursor(2, 1)
  feedkeys("\<C-]>", 'tx')
  assert_match('_def\.c$', bufname('%'), 'the file the server named')
  assert_equal([3, 5], [line('.'), col('.')], 'at the column too')
enddef

def g:Test_the_tag_function_leaves_the_tags_files_a_name_and_a_pattern()
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': {uri: 'file://' .. t.SRC,
      range: {start: {line: 0, character: 4},
        end: {line: 0, character: 8}}}},
  }, ['int demo;', 'demo = 1;']))

  setlocal tagfunc=lsp#TagFunc
  cursor(2, 1)
  # ":tag demo", ":tag /demo" and completion are not the server's to answer.
  # With a tags file to look in, v:null sends Vim there.
  const TAGS = t.SRC->substitute('\.c$', '_tags', '')
  writefile(["demo\t" .. t.SRC .. "\t1"], TAGS)
  defer delete(TAGS)
  var saved = &l:tags
  execute 'setlocal tags=' .. fnameescape(TAGS)
  assert_equal(v:null, lsp#TagFunc('demo', '', {}))
  assert_equal(v:null, lsp#TagFunc('demo', 'r', {}))
  assert_equal(v:null, lsp#TagFunc('demo', 'cir', {}))
  # Without one, v:null would only make Vim report that there is no tags
  # file.  An empty local value uses the global one, which may find a "tags"
  # file in the current directory.
  var saved_global = &g:tags
  setlocal tags=
  &g:tags = ''
  assert_equal([], lsp#TagFunc('demo', '', {}))
  assert_equal([], lsp#TagFunc('demo', 'cir', {}))
  &l:tags = saved
  &g:tags = saved_global
  assert_true(t.Sent('textDocument/definition')->empty(),
    'the server should not have been asked')

  # A jump from the cursor is.
  var tags = lsp#TagFunc('demo', 'c', {})
  assert_equal(1, len(tags))
  assert_equal('demo', tags[0].name)
  assert_equal('call cursor(1, 5)', tags[0].cmd)
enddef

def g:Test_the_server_puts_the_file_right_on_the_way_to_disk()
  assert_true(t.StartServer({
    capabilities: {textDocumentSync: {change: 2, willSave: true,
      willSaveWaitUntil: true}},
    replies: {'textDocument/willSaveWaitUntil': [{
      newText: '#include <stdio.h>',
      range: {start: {line: 0, character: 0}, end: {line: 0, character: 8}},
    }]},
  }, ['#include', 'int one;']))

  write
  # The write waits for the answer, so the change is in the file as well.
  assert_equal('#include <stdio.h>', getline(1))
  assert_equal('#include <stdio.h>', readfile(t.SRC)->get(0, ''))
  assert_equal(1, len(t.Sent('textDocument/willSave')),
    'the server is told first, then asked')
  assert_equal(1, t.Sent('textDocument/willSave')[0].params.reason)
enddef

def g:Test_renaming_a_file_takes_what_refers_to_it_along()
  const OTHER = t.SRC->substitute('\.c$', '_moved.c', '')
  defer delete(OTHER)
  const FILE_OPS = {fileOperations: {
    willRename: {filters: [{pattern: {glob: '**/*.c', matches: 'file'}}]},
    didRename: {filters: [{pattern: {glob: '**/*.c', matches: 'file'}}]},
  }}
  assert_true(t.StartServer({
    capabilities: extend(Offering({}), {workspace: FILE_OPS}),
    replies: {'workspace/willRenameFiles': {changes: {['file://' .. t.SRC]: [{
      newText: '// moved',
      range: {start: {line: 0, character: 0}, end: {line: 0, character: 8}},
    }]}}},
  }, ['int one;', 'int two;']))

  execute 'LspRenameFile ' .. fnameescape(OTHER)

  # What the server asked to change is in before the file moves.
  assert_equal('// moved', getline(1))
  assert_match('_moved\.c$', bufname('%'), 'the buffer should follow')
  assert_true(filereadable(OTHER), 'the file should be there under its new name')
  assert_false(filereadable(t.SRC), 'and gone from the old one')

  assert_true(t.WaitFor(() => !t.Sent('workspace/didRenameFiles')->empty()),
    'the server should be told it moved')
  assert_match('Xsrc\.c is now Xsrc_moved\.c, the server was told',
    LastMessage())
  var told = t.Sent('workspace/didRenameFiles')[0].params.files[0]
  assert_match('Xsrc\.c$', told.oldUri)
  assert_match('_moved\.c$', told.newUri)
enddef

def g:Test_the_commands_say_what_they_did()
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;']))

  LspStart
  assert_match('already has a server', LastMessage())

  LspStop
  assert_match('1 server stopped', LastMessage())
  LspStop
  assert_match('no server was running', LastMessage())
enddef

def g:LspTestCommand(): list<string>
  return t.CMD
enddef

# A "cmd" may be a Funcref, called when the server starts.
def g:Test_the_command_can_come_from_a_function()
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;'],
    {cmd: function('g:LspTestCommand')}))
  assert_match('ready', execute('LspStatus'))
enddef

# The function of a plugin that is not installed is reported when the server
# would start, not when the vimrc is read.
def g:Test_a_command_from_a_plugin_that_is_not_there()
  var saved = g:lsp_server_list
  defer execute('g:lsp_server_list = ' .. string(saved))
  g:lsp_server_list = [{filetypes: ['ghostft'], name: 'ghost',
    cmd: function('nosuchplugin#Command')}]
  assert_match('the configuration is good', execute('LspConfigCheck'))

  var file = fnamemodify(t.SRC, ':h') .. '/Xghost.txt'
  writefile([''], file)
  defer delete(file)
  messages clear
  execute 'edit! ' .. fnameescape(file)
  defer execute('bwipe!')
  setfiletype ghostft
  assert_match('server "ghost": .*E117.*nosuchplugin#Command', LastMessage())
enddef

# A buffer named like a URL has no local file behind it: no server is started
# on it, and nothing is said until it is asked for.
def g:Test_a_buffer_named_like_a_url_gets_no_server()
  var saved = get(g:, 'lsp_server_list', [])
  defer execute('g:lsp_server_list = ' .. string(saved))
  g:lsp_server_list = [{filetypes: ['c'], name: 'fake', cmd: t.CMD,
    rootPatterns: ['.git']}]

  execute 'edit! ' .. fnameescape('fugitive://' .. t.SRC .. '//0/Xsrc.c')
  defer execute('bwipe!')
  messages clear
  setfiletype c
  assert_equal([], get(b:, 'lsp_client_keys', []))
  assert_true(LastMessage() !~ 'lsp:', 'it should say nothing on its own')

  LspStart
  assert_match('this buffer is not a local file', LastMessage())
enddef

# A root that is not a directory is reported as such, rather than as the
# error job_start() answers with.
def g:Test_a_root_that_is_not_a_directory_is_reported()
  var saved = get(g:, 'lsp_server_list', [])
  defer execute('g:lsp_server_list = ' .. string(saved))
  g:lsp_server_list = [{filetypes: ['c'], name: 'fake', cmd: t.CMD,
    rootPatterns: ['.git']}]

  # Nothing above it holds a root marker, so its own directory is the root.
  execute 'edit! ' .. fnameescape('/Xnosuchdir/Xsrc.c')
  defer execute('bwipe!')
  messages clear
  setfiletype c
  assert_match('server "fake": .*Xnosuchdir.* is not a directory',
    LastMessage())
  assert_equal([], get(b:, 'lsp_client_keys', []))
enddef

def g:Test_a_file_that_is_there_is_not_written_over()
  const OTHER = t.SRC->substitute('\.c$', '_taken.c', '')
  writefile(['do not lose me'], OTHER)
  defer delete(OTHER)
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;']))

  execute 'LspRenameFile ' .. fnameescape(OTHER)
  assert_equal(['do not lose me'], readfile(OTHER), 'it should be untouched')
  assert_true(filereadable(t.SRC), 'and the file should not have moved')
  assert_match('Xsrc\.c$', bufname('%'))
enddef

def g:Test_the_server_asks_for_things_to_be_asked_for_again()
  g:lsp_client_config.semantic_tokens = true
  g:lsp_client_config.folding = true
  defer execute('unlet g:lsp_client_config.semantic_tokens')
  defer execute('unlet g:lsp_client_config.folding')
  assert_true(t.StartServer({
    capabilities: Offering({
      definitionProvider: true,
      semanticTokensProvider: {legend: LEGEND, full: true},
      foldingRangeProvider: true,
      diagnosticProvider: {interFileDependencies: true,
        workspaceDiagnostics: false},
    }),
    replies: {
      'textDocument/definition': v:null,
      'textDocument/semanticTokens/full': {data: TOKENS},
      'textDocument/foldingRange': [],
      'textDocument/diagnostic': {kind: 'full', resultId: '1', items: []},
    },
    ask: {'textDocument/definition': [
      {id: 'sem', method: 'workspace/semanticTokens/refresh', params: v:null},
      {id: 'fold', method: 'workspace/foldingRange/refresh', params: v:null},
      {id: 'diag', method: 'workspace/diagnostic/refresh', params: v:null},
    ]},
  }, SOURCE))

  assert_true(t.WaitFor(() =>
    len(t.Sent('textDocument/semanticTokens/full')) == 1),
  'asked for once to start with')
  var first = len(t.Sent('textDocument/diagnostic'))
  var folds = len(t.Sent('textDocument/foldingRange'))

  LspDefinition
  assert_true(t.WaitFor(() => !Answered('sem')->empty()
    && !Answered('fold')->empty()
    && !Answered('diag')->empty()),
    'all three should be answered')
  assert_true(t.WaitFor(() =>
    len(t.Sent('textDocument/semanticTokens/full')) == 2),
  'the tokens should be asked for again')
  assert_true(t.WaitFor(() =>
    len(t.Sent('textDocument/foldingRange')) > folds),
  'the folds should be asked for again')
  assert_true(t.WaitFor(() =>
    len(t.Sent('textDocument/diagnostic')) > first),
  'the diagnostics should be asked for again')
  assert_false(t.Sent('textDocument/diagnostic')[-1].params
    ->has_key('previousResultId'),
    'what was reported before no longer stands')
enddef

def g:Test_a_second_root_is_added_to_the_server_that_is_running()
  const DIR = t.SRC->substitute('/[^/]*$', '/Xelsewhere', '')
  mkdir(DIR .. '/.git', 'p')
  defer delete(DIR, 'rf')
  writefile(['int two;'], DIR .. '/Xtwo.c')
  assert_true(t.StartServer({
    capabilities: extend(Offering({}), {workspace: {workspaceFolders: {
      supported: true,
      changeNotifications: 'workspace/didChangeWorkspaceFolders',
    }}}),
    ask: {'textDocument/didSave': []},
  }, ['int one;']))

  # The root it started with goes out with the handshake.
  var folders = t.Sent('initialize')[0].params.workspaceFolders
  assert_equal(1, len(folders))

  execute 'edit ' .. fnameescape(DIR .. '/Xtwo.c')
  setfiletype c
  assert_true(t.WaitFor(() =>
    !t.Sent('workspace/didChangeWorkspaceFolders')->empty()),
  'the server should be told about the other root')
  var added = t.Sent('workspace/didChangeWorkspaceFolders')[0]
    .params.event.added
  assert_equal(1, len(added))
  assert_match('Xelsewhere/\=$', added[0].uri)

  # One server, not two; the folders it holds go under its own line.
  assert_equal(1, execute('LspStatus')->split("\n")
    ->filter((_, l) => l =~ 'fake@')->len())
enddef

def g:Test_a_folder_is_added_and_taken_back_by_hand()
  const DIR = t.SRC->substitute('/[^/]*$', '/Xlibrary', '')
  mkdir(DIR, 'p')
  defer delete(DIR, 'rf')
  assert_true(t.StartServer({
    capabilities: extend(Offering({}), {workspace: {workspaceFolders: {
      supported: true,
      changeNotifications: 'workspace/didChangeWorkspaceFolders',
    }}}),
  }, ['int one;']))

  execute 'LspWorkspaceFolderAdd ' .. fnameescape(DIR)
  assert_match('now covers .*Xlibrary$', LastMessage())
  assert_true(t.WaitFor(() =>
    !t.Sent('workspace/didChangeWorkspaceFolders')->empty()),
  'the server should be told about the folder')
  var event = t.Sent('workspace/didChangeWorkspaceFolders')[0].params.event
  assert_equal([], event.removed)
  assert_equal(1, len(event.added))
  assert_match('Xlibrary/\=$', event.added[0].uri)
  assert_equal('Xlibrary', event.added[0].name)

  # Both are listed, and only the added one can be taken back.
  assert_match('folders:', execute('LspStatus'))
  assert_equal([DIR], getcompletion('LspWorkspaceFolderRemove ', 'cmdline'))

  execute 'LspWorkspaceFolderRemove ' .. fnameescape(DIR)
  assert_match('no longer covers .*Xlibrary$', LastMessage())
  assert_true(t.WaitFor(() =>
    len(t.Sent('workspace/didChangeWorkspaceFolders')) == 2),
  'the server should be told the folder is gone')
  event = t.Sent('workspace/didChangeWorkspaceFolders')[1].params.event
  assert_equal([], event.added)
  assert_equal(1, len(event.removed))
  assert_match('Xlibrary/\=$', event.removed[0].uri)
  assert_equal([], getcompletion('LspWorkspaceFolderRemove ', 'cmdline'))
  assert_notmatch('folders:', execute('LspStatus'))
enddef

def g:Test_a_command_the_server_offers_is_run_by_hand()
  assert_true(t.StartServer({
    capabilities: extend(Offering({}), {executeCommandProvider:
      {commands: ['fake.two', 'fake.one', 'other']}}),
    replies: {'workspace/executeCommand': v:null},
  }, ['int one;']))
  assert_equal(['fake.one', 'fake.two'],
    getcompletion('LspExecuteCommand fake', 'cmdline'))

  LspExecuteCommand fake.two
  assert_true(t.WaitFor(() => !t.Sent('workspace/executeCommand')->empty()),
    'the command should be sent')
  var sent = t.Sent('workspace/executeCommand')[0].params
  assert_equal('fake.two', sent.command)
  assert_match('^lsp-execute-\d\+$', sent.workDoneToken)
  assert_true(t.WaitFor(() => LastMessage() == 'lsp: fake.two is done'))

  # What the server does not offer is not sent.
  LspExecuteCommand fake.three
  assert_match('no server for this buffer offers "fake.three"', LastMessage())
  sleep 100m
  assert_equal(1, len(t.Sent('workspace/executeCommand')))
enddef

def g:Test_a_folder_is_refused_by_a_server_taking_one_root()
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;']))

  execute 'LspWorkspaceFolderAdd '
    .. fnameescape(t.SRC->substitute('/[^/]*$', '', ''))
  assert_match('does not take workspace folders', LastMessage())
  assert_true(t.Sent('workspace/didChangeWorkspaceFolders')->empty())
enddef

def g:Test_a_position_is_counted_the_way_the_server_said()
  # Three bytes in UTF-8, one unit in UTF-16, one in UTF-32, so which one the
  # server picked shows in the numbers.
  const WIDE = nr2char(0x3042)
  const LINE = 'int ' .. WIDE .. ' = 1;'
  const REPORT = {
    # Byte counted: the name starts at 4 and is three bytes long.
    range: {start: {line: 0, character: 4}, end: {line: 0, character: 7}},
    severity: 1,
    message: 'a fault',
  }
  assert_true(t.StartServer({
    capabilities: {textDocumentSync: 2, positionEncoding: 'utf-8',
      hoverProvider: true},
    replies: {'textDocument/hover': {contents: 'x'}},
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [REPORT]}}],
  }, [LINE]))

  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the report should be shown')
  var shown = prop_list(1)[0]
  assert_equal([5, 3], [shown.col, shown.length],
    'the byte columns the server meant')

  # And the same the other way: the cursor after the name is at byte 7.
  popup_clear()
  defer popup_clear()
  cursor(1, 8)
  LspHover
  # Waiting for the popup, not only for the request: an answer that arrives
  # after the test would put one up in the middle of the next one.
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the server should be asked and answer')
  assert_equal(7, t.Sent('textDocument/hover')[0].params.position.character)
enddef

def g:Test_a_log_message_is_kept_for_LspLog()
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'window/logMessage',
      params: {type: 4, message: 'for the record'}}],
  }, ['int x;']))

  # The notification follows "initialized", so it may not have arrived yet.
  # :LspLog goes by the buffer it is called from and opens one of its own, so
  # each look starts from the source buffer again.
  const SRC_BUF = bufnr('%')
  var found = false
  for _ in range(40)
    execute 'buffer ' .. SRC_BUF
    silent! LspLog
    if getline(1) == '--- window/logMessage ---'
      found = true
      break
    endif
    sleep 25m
  endfor
  assert_true(found, 'the message should be kept for :LspLog')
  assert_equal('for the record', getline(2))
enddef

def g:Test_references_land_in_the_quickfix_list()
  const HERE = {uri: 'file://' .. t.SRC,
    range: {start: {line: 0, character: 4},
      end: {line: 0, character: 7}}}
  const THERE = {uri: 'file://' .. t.SRC,
    range: {start: {line: 1, character: 4},
      end: {line: 1, character: 7}}}
  assert_true(t.StartServer({
    capabilities: Offering({referencesProvider: true}),
    replies: {'textDocument/references': [HERE, THERE]},
  }, ['int one;', 'int two;']))

  cursor(1, 5)
  LspReferences
  assert_true(t.WaitFor(() => len(getqflist()) == 2),
    'both mentions should be listed')
  var items = getqflist()
  assert_equal([1, 5, 'int one;'],
    [items[0].lnum, items[0].col, items[0].text])
  assert_equal([2, 5, 'int two;'],
    [items[1].lnum, items[1].col, items[1].text])
  cclose
enddef

def g:Test_rename_changes_what_the_server_says()
  var edit = {
    newText: 'ONE',
    range: {start: {line: 0, character: 4}, end: {line: 0, character: 7}},
  }
  assert_true(t.StartServer({
    capabilities: Offering({renameProvider: true}),
    replies: {'textDocument/rename':
      {changes: {['file://' .. t.SRC]: [edit]}}},
  }, ['int one;', 'int two;']))

  cursor(1, 5)
  LspRename ONE
  assert_true(t.WaitFor(() => getline(1) == 'int ONE;'),
    'the name should be replaced')
  assert_equal('int two;', getline(2))
enddef

def g:Test_a_file_loaded_for_a_rename_is_listed()
  const UNOPENED = t.SRC->substitute('\.c$', '_unopened.c', '')
  const DELETED = t.SRC->substitute('\.c$', '_deleted.c', '')
  const UNLISTED = t.SRC->substitute('\.c$', '_unlisted.c', '')
  const FILES = [UNOPENED, DELETED, UNLISTED]
  var edit = {
    newText: 'ONE',
    range: {start: {line: 0, character: 4}, end: {line: 0, character: 7}},
  }
  var changes: dict<any> = {['file://' .. t.SRC]: [edit]}
  for file in FILES
    writefile(['int one;'], file, 'D')
    changes['file://' .. file] = [edit]
  endfor
  assert_true(t.StartServer({
    capabilities: Offering({renameProvider: true}),
    replies: {'textDocument/rename': {changes: changes}},
  }, ['int one;']))

  defer execute('set ' .. (&hidden ? '' : 'no') .. 'hidden')
  set hidden
  execute 'edit' fnameescape(DELETED)
  execute 'edit' fnameescape(UNLISTED)
  setlocal nobuflisted
  execute 'edit' fnameescape(t.SRC)
  execute 'bdelete' bufnr(DELETED)

  cursor(1, 5)
  LspRename ONE
  assert_true(t.WaitFor(() => FILES->copy()
    ->filter((_, f) => getbufline(f, 1) != ['int ONE;'])->empty()),
    'every file should be changed')
  assert_true(buflisted(UNOPENED))
  assert_true(buflisted(DELETED))
  assert_false(buflisted(UNLISTED), 'a loaded buffer is left as it was')
enddef

def g:Test_a_rename_is_turned_down_before_it_is_sent()
  assert_true(t.StartServer({
    capabilities: Offering({renameProvider: {prepareProvider: true}}),
    # Nothing at all: there is no name at the cursor to rename.
    replies: {'textDocument/prepareRename': v:null},
  }, ['int one;']))

  cursor(1, 4)
  LspRename ONE
  assert_true(t.WaitFor(() =>
    !t.Sent('textDocument/prepareRename')->empty()),
  'the server should be asked first')
  assert_true(t.WaitFor(() => LastMessage() =~ 'no name to rename'),
    'the answer should be passed on')
  assert_equal([], t.Sent('textDocument/rename'),
    'a rename the server turned down should not be sent')
  assert_equal('int one;', getline(1))
enddef

def g:Test_the_rename_goes_ahead_once_the_server_allows_it()
  var edit = {
    newText: 'ONE',
    range: {start: {line: 0, character: 4}, end: {line: 0, character: 7}},
  }
  assert_true(t.StartServer({
    capabilities: Offering({renameProvider: {prepareProvider: true}}),
    replies: {
      # A bare range, which is what a server answers with when the name is
      # the text it covers.
      'textDocument/prepareRename': {start: {line: 0, character: 4},
        end: {line: 0, character: 7}},
      'textDocument/rename': {changes: {['file://' .. t.SRC]: [edit]}},
    },
  }, ['int one;']))

  cursor(1, 5)
  LspRename ONE
  assert_true(t.WaitFor(() => getline(1) == 'int ONE;'),
    'the name should be replaced')
enddef

def g:Test_format_replaces_the_buffer_in_one_undo()
  var edit = {
    newText: "int main(void)\n{\n    return 0;\n}",
    range: {start: {line: 0, character: 0}, end: {line: 3, character: 1}},
  }
  assert_true(t.StartServer({
    capabilities: Offering({documentFormattingProvider: true}),
    replies: {'textDocument/formatting': [edit]},
  }, ['int  main(void)', '{', '  return 0;', '}']))

  LspFormat
  assert_true(t.WaitFor(() => getline(1) == 'int main(void)'),
    'the buffer should be formatted')
  assert_equal('    return 0;', getline(3))

  undo
  assert_equal('int  main(void)', getline(1))
  assert_equal('  return 0;', getline(3))
enddef

def g:Test_format_before_the_buffer_is_written()
  var edit = {
    newText: 'int main(void);',
    range: {start: {line: 0, character: 0}, end: {line: 0, character: 16}},
  }
  assert_true(t.StartServer({
    capabilities: Offering({documentFormattingProvider: true}),
    replies: {'textDocument/formatting': [edit]},
  }, ['int  main(void);']))
  autocmd BufWritePre <buffer> LspFormat
  defer execute('autocmd! BufWritePre <buffer>')

  # Writing resets 'modified', which moves b:changedtick on as a change does.
  setline(1, getline(1))
  assert_true(&modified)
  write
  assert_equal(['int main(void);'], readfile(t.SRC))
  assert_false(&modified)
enddef

def g:Test_format_of_a_formatted_buffer_is_quiet()
  assert_true(t.StartServer({
    capabilities: Offering({documentFormattingProvider: true}),
    replies: {'textDocument/formatting': []},
  }, ['int main(void);']))

  var before = execute('messages')
  LspFormat
  # A reply handled later would have shown its warning by now.
  sleep 200m
  assert_equal(before, execute('messages'))
  assert_equal('int main(void);', getline(1))
enddef

def g:Test_format_gives_up_after_format_timeout()
  assert_true(t.StartServer({
    capabilities: Offering({documentFormattingProvider: true}),
    hold: ['textDocument/formatting'],
  }, ['int  main(void);']))
  g:lsp_client_config.format_timeout = 200
  defer execute('unlet g:lsp_client_config.format_timeout')

  LspFormat
  assert_match('textDocument/formatting: no answer within 200ms',
    LastMessage())
  assert_equal('int  main(void);', getline(1))
enddef

def g:Test_format_asks_about_the_range_it_was_given()
  var edit = {
    newText: '    return 0;',
    range: {start: {line: 2, character: 0}, end: {line: 2, character: 11}},
  }
  assert_true(t.StartServer({
    capabilities: Offering({documentRangeFormattingProvider: true}),
    replies: {'textDocument/rangeFormatting': [edit]},
  }, ['int  main(void)', '{', '  return 0;', '}']))

  :2,3LspFormat
  assert_true(t.WaitFor(() => getline(3) == '    return 0;'),
    'the range should be formatted')
  # The first line is outside the range, so it is left as it is.
  assert_equal('int  main(void)', getline(1))

  var asked = t.Sent('textDocument/rangeFormatting')
  assert_equal(1, len(asked))
  assert_equal({line: 1, character: 0}, asked[0].params.range.start)
  assert_equal({line: 2, character: 11}, asked[0].params.range.end)

  # This server formats a range and nothing else, so the whole buffer is not
  # on offer.
  LspFormat
  assert_match('no server here offers formatting', LastMessage())
  assert_true(t.Sent('textDocument/formatting')->empty())
enddef

def g:Test_format_asks_for_the_indent_of_shiftwidth()
  assert_true(t.StartServer({
    capabilities: Offering({documentFormattingProvider: true}),
    replies: {'textDocument/formatting': []},
  }, ['if true', 'echo "test"', 'endif']))

  # The size of one indent is 'shiftwidth', not the width of a tab.
  setlocal shiftwidth=4 tabstop=8 expandtab
  LspFormat
  assert_true(t.WaitFor(() => !t.Sent('textDocument/formatting')->empty()),
    'the buffer should be asked about')
  assert_equal({tabSize: 4, insertSpaces: true},
    t.Sent('textDocument/formatting')[0].params.options)

  # A zero 'shiftwidth' stands for 'tabstop'.
  setlocal shiftwidth=0 tabstop=6 noexpandtab
  LspFormat
  assert_true(t.WaitFor(() => len(t.Sent('textDocument/formatting')) == 2),
    'the buffer should be asked about again')
  assert_equal({tabSize: 6, insertSpaces: false},
    t.Sent('textDocument/formatting')[1].params.options)
enddef

def g:Test_an_edit_wider_than_the_word()
  # The server wants "obj->fie" to become "obj.field", which is more than the
  # word before the cursor that omni completion can replace on its own.
  const ITEM = {
    label: 'field',
    filterText: 'fie',
    insertText: 'field',
    insertTextFormat: 1,
    kind: 5,
    textEdit: {
      newText: '.field',
      range: {start: {line: 2, character: 7}, end: {line: 2, character: 12}},
    },
  }
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false}}),
    replies: {'textDocument/completion': {isIncomplete: false, items: [ITEM]}},
  }, ['int main(void)', '{', '    obj->fie', '}']))

  cursor(3, 12)
  feedkeys("A\<C-X>\<C-O>\<C-Y>\<Esc>", 'tx')
  assert_equal('    obj.field', getline(3))

  # Both what completion did and the fix belong to the one keystroke.
  undo
  assert_equal('    obj->fie', getline(3))
enddef

def g:Test_an_edit_taking_in_text_before_the_word()
  # "<" is no keyword character, so the word is "b" while each item replaces
  # "<b".
  def Item(name: string): dict<any>
    return {
      label: name,
      kind: 14,
      textEdit: {
        newText: name,
        range: {start: {line: 2, character: 8}, end: {line: 2, character: 10}},
      },
    }
  enddef
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false}}),
    replies: {'textDocument/completion': {isIncomplete: false,
      items: [Item('<bar>'), Item('<buffer>'), Item('<expr>')]}},
  }, ['int main(void)', '{', '    x = <b', '}']))

  var save_cot = &completeopt
  set completeopt=menuone,noinsert
  try
    # "<expr>" does not start with "<b"; typing "u" with the menu up leaves
    # "<buffer>".
    cursor(3, 10)
    feedkeys("A\<C-X>\<C-O>\<C-R>=string(complete_info(['items']).items"
      .. "->mapnew((_, v) => v.abbr))\<CR>\<Esc>", 'tx')
    assert_equal("    x = <b['<bar>', '<buffer>']", getline(3))

    setline(3, '    x = <b')
    cursor(3, 10)
    feedkeys("A\<C-X>\<C-O>u\<C-Y>\<Esc>", 'tx')
    assert_equal('    x = <buffer>', getline(3))
  finally
    &completeopt = save_cot
  endtry
enddef

# The report on the word that completion replaces is drawn again as the menu
# moves, and only on that line.
def g:Test_completion_draws_the_report_on_its_line_again()
  def Report(line: number, from: number, to: number): dict<any>
    return {
      range: {start: {line: line, character: from},
        end: {line: line, character: to}},
      severity: 4,
      message: 'reported',
    }
  enddef
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false}}),
    replies: {'textDocument/completion': {isIncomplete: false,
      items: [{label: 'foo'}, {label: 'fob'}]}},
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC,
        diagnostics: [Report(0, 4, 7), Report(2, 4, 6)]}}],
  }, ['int one;', 'int two;', '    fo']))
  assert_true(t.WaitFor(() =>
    len(prop_list(1)) == 1 && len(prop_list(3)) == 1),
    'both reports should be drawn')

  # The mark on line 1 moves along with what is typed before it; drawing the
  # whole buffer again would put it back where the report has it.
  feedkeys("ggIXX\<Esc>", 'tx')
  assert_equal(7, prop_list(1)[0].col)

  var save_cot = &completeopt
  set completeopt=menuone,noinsert
  try
    cursor(3, 1)
    feedkeys("A\<C-X>\<C-O>\<C-N>\<C-R>=string(prop_list(3)"
      .. "->mapnew((_, p) => [p.col, p.type]))\<CR>\<Esc>", 'tx')
    assert_equal("    fob[[5, 'LspDiagHintText']]", getline(3))
    assert_equal(7, prop_list(1)[0].col)
  finally
    &completeopt = save_cot
  endtry
enddef

# A report running on from the line above is neither lost on the line of the
# word nor doubled on the other.
def g:Test_completion_draws_a_report_over_lines_again()
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false}}),
    replies: {'textDocument/completion': {isIncomplete: false,
      items: [{label: 'foo'}, {label: 'fob'}]}},
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [{
        range: {start: {line: 0, character: 4},
          end: {line: 1, character: 6}},
        severity: 4,
        message: 'reported',
      }]}}],
  }, ['int one;', '    fo']))
  assert_true(t.WaitFor(() =>
    len(prop_list(1)) == 1 && len(prop_list(2)) == 1),
    'the report should be drawn')

  var save_cot = &completeopt
  set completeopt=menuone,noinsert
  try
    cursor(2, 1)
    feedkeys("A\<C-X>\<C-O>\<C-N>\<C-R>=len(prop_list(1)) .. len(prop_list(2))"
      .. "\<CR>\<Esc>", 'tx')
    assert_equal('    fob11', getline(2))
  finally
    &completeopt = save_cot
  endtry
enddef

# A server may ask for the argument of a command to be completed as on the
# command line.
def g:Test_completion_as_on_the_command_line()
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: false,
      triggerCharacters: ['=']}}),
    replies: {'textDocument/completion':
      {isIncomplete: false, items: [], cmdlineCompletion: true}},
  }, ['int main(void)', '{', '    set cot=menu,po', '}']))
  assert_equal({cmdlineCompletion: true},
    t.Sent('initialize')[0].params.capabilities.experimental)

  var save_cot = &completeopt
  set completeopt=menuone,noinsert
  try
    cursor(3, 1)
    feedkeys("A\<C-X>\<C-O>\<C-R>=string(complete_info(['items']).items"
      .. "->mapnew((_, v) => [v.word, v.kind]))\<CR>\<Esc>", 'tx')
    assert_equal("    set cot=menu,po[['popup', 'v'], ['popuphidden', 'v']]",
      getline(3))

    # What Vim replaces reaches back before the word, which is "bu".
    setline(3, '    nnoremap <bu')
    feedkeys("A\<C-X>\<C-O>\<C-Y>\<Esc>", 'tx')
    assert_equal('    nnoremap <buffer>', getline(3))

    # A shell command is not completed on MS-Windows or in WSL.
    var Shell = () => {
      setline(3, '    !l')
      feedkeys("A\<C-X>\<C-O>\<C-R>=complete_info(['items']).items->len()"
        .. "\<CR>\<Esc>", 'tx')
      return getline(3)
    }
    if !has('win32') && !has('win32unix')
      assert_notequal('    !l0', Shell())
    endif
    var save_wslenv = getenv('WSLENV')
    $WSLENV = 'x'
    try
      assert_equal('    !l0', Shell())
    finally
      setenv('WSLENV', save_wslenv)
    endtry

    # As the user types too, from the trigger character on.
    setline(3, '    set bg')
    setlocal complete=o
    setlocal autocomplete
    test_override('char_avail', 1)
    feedkeys("A=\<C-R>=string(complete_info(['items']).items"
      .. "->mapnew((_, v) => v.word))\<CR>\<Esc>", 'tx')
    # The current value comes first.
    var other = &background == 'light' ? 'dark' : 'light'
    assert_equal($"    set bg={[&background, other]}", getline(3))
  finally
    &completeopt = save_cot
    CleanUp()
  endtry
enddef

# An item without documentation gets a blank info, and is asked about.
def g:Test_an_item_without_documentation_is_resolved()
  const ITEM = {label: 'printf', kind: 3, data: {tag: 'printf()'}}
  assert_true(t.StartServer({
    capabilities: Offering({completionProvider: {resolveProvider: true}}),
    replies: {
      'textDocument/completion': {isIncomplete: false, items: [ITEM]},
      'completionItem/resolve': extend(ITEM->copy(),
        {documentation: 'prints things'}),
    },
  }, ['int main(void)', '{', '    prin', '}']))

  # A single match opens the menu, and with it the event, only with "menuone".
  var save_cot = &completeopt
  set completeopt=menuone,popup
  try
    cursor(3, 8)
    feedkeys("A\<C-X>\<C-O>\<C-Y>\<Esc>", 'tx')
    assert_equal(' ', v:completed_item.info)
    assert_true(t.WaitFor(() => !t.Sent('completionItem/resolve')->empty()),
      'the item should be asked about')
    assert_equal('printf', t.Sent('completionItem/resolve')[0].params.label)
  finally
    &completeopt = save_cot
  endtry
enddef

def g:Test_a_save_is_announced()
  assert_true(t.StartServer({
    capabilities: extend(SYNC->copy(),
      {textDocumentSync: {change: 2, save: {includeText: true}}}),
  }, ['int x;']))

  setline(1, 'int y;')
  write
  assert_true(t.WaitFor(() => !t.Sent('textDocument/didSave')->empty()),
    'the save should be announced')
  var saved = t.Sent('textDocument/didSave')[0].params
  assert_match('/Xsrc\.c$', saved.textDocument.uri)
  # The server asked for the text, so it comes along.
  assert_equal("int y;\n", saved.text)
enddef

def g:Test_a_save_without_the_text()
  assert_true(t.StartServer({capabilities: SYNC}, ['int x;']))

  write
  assert_true(t.WaitFor(() => !t.Sent('textDocument/didSave')->empty()),
    'the save should be announced')
  assert_false(t.Sent('textDocument/didSave')[0].params->has_key('text'),
    'the text should be left out when it was not asked for')
enddef

def g:Test_the_server_hands_over_an_edit()
  assert_true(t.StartServer({
    capabilities: Offering({codeActionProvider: true,
      executeCommandProvider: {commands: ['fix']}}),
    replies: {'textDocument/codeAction': [
      {title: 'let the server do it', command: 'fix', arguments: [1]}]},
    ask: {'workspace/executeCommand': [{
      method: 'workspace/applyEdit',
      params: {edit: {changes: {['file://' .. t.SRC]: [{
        newText: 'ONE',
        range: {start: {line: 0, character: 4},
          end: {line: 0, character: 7}},
      }]}}},
    }]},
  }, ['int one;', 'int two;']))

  LspCodeAction
  # The menu takes the first entry on <CR>.
  assert_true(t.WaitFor(() => !popup_list()->empty()), 'a menu should be up')
  feedkeys("\<CR>", 'tx')

  assert_true(t.WaitFor(() =>
    !t.Sent('workspace/executeCommand')->empty()),
  'the command should be sent on')
  var sent = t.Sent('workspace/executeCommand')[0].params
  assert_equal('fix', sent.command)
  assert_equal([1], sent.arguments)

  # Running it, the server hands back the change through applyEdit.
  assert_true(t.WaitFor(() => getline(1) == 'int ONE;'),
    'what the server sent should be applied')
  assert_equal('int two;', getline(2))
enddef

def g:Test_the_rest_of_a_code_action_is_asked_for()
  const EDIT = {
    newText: 'ONE',
    range: {start: {line: 0, character: 4}, end: {line: 0, character: 7}},
  }
  assert_true(t.StartServer({
    capabilities: Offering({codeActionProvider:
      {resolveSupport: {properties: ['edit']}}}),
    replies: {
      # No edit, only what it would be worked out from.
      'textDocument/codeAction': [{title: 'rename it', data: 'the rest'}],
      'codeAction/resolve': {title: 'rename it',
        edit: {changes: {['file://' .. t.SRC]: [EDIT]}}},
    },
  }, ['int one;', 'int two;']))

  LspCodeAction
  assert_true(t.WaitFor(() => !popup_list()->empty()), 'a menu should be up')
  feedkeys("\<CR>", 'tx')

  assert_true(t.WaitFor(() => getline(1) == 'int ONE;'),
    'the edit that was asked for should be applied')
  assert_equal('the rest', t.Sent('codeAction/resolve')[0].params.data,
    'the action goes back as it came')
enddef

def g:Test_a_request_named_with_a_string()
  # Vim answers a request of its own accord only when the id is a number, and
  # a server is free to name one with a string.
  const ASKED = 'e8a1-4c2f'
  assert_true(t.StartServer({
    capabilities: Offering({codeActionProvider: true,
      executeCommandProvider: {commands: ['fix']}}),
    replies: {'textDocument/codeAction': [
      {title: 'let the server do it', command: 'fix', arguments: []}]},
    ask: {'workspace/executeCommand': [{
      id: ASKED,
      method: 'workspace/applyEdit',
      params: {edit: {changes: {['file://' .. t.SRC]: [{
        newText: 'ONE',
        range: {start: {line: 0, character: 4},
          end: {line: 0, character: 7}},
      }]}}},
    }]},
  }, ['int one;']))

  LspCodeAction
  assert_true(t.WaitFor(() => !popup_list()->empty()), 'a menu should be up')
  feedkeys("\<CR>", 'tx')

  assert_true(t.WaitFor(() => getline(1) == 'int ONE;'),
    'what the server sent should be applied')
  # The answer carries the id back as it came, rather than failing to go out.
  var Answers = (): list<dict<any>> => t.Trace()->filter((_, m) =>
    type(m->get('id', 0)) == v:t_string && m.id == ASKED)
  assert_true(t.WaitFor(() => !Answers()->empty()),
    'the request should be answered')
  assert_equal({applied: true}, Answers()[0].result)
enddef

def g:Test_outline_reads_a_tree_of_symbols()
  # DocumentSymbol nests; the depth shows as indent.
  const TREE = [{
    name: 'main',
    kind: 12,
    range: {start: {line: 0, character: 0}, end: {line: 3, character: 1}},
    selectionRange: {start: {line: 0, character: 4},
      end: {line: 0, character: 8}},
    children: [{
      name: 'inner',
      kind: 13,
      range: {start: {line: 2, character: 4}, end: {line: 2, character: 14}},
      selectionRange: {start: {line: 2, character: 8},
        end: {line: 2, character: 13}},
    }],
  }]
  assert_true(t.StartServer({
    capabilities: Offering({documentSymbolProvider: true}),
    replies: {'textDocument/documentSymbol': TREE},
  }, ['int main(void)', '{', '    int inner;', '}']))

  LspOutline
  assert_true(t.WaitFor(() => len(getqflist()) == 2),
    'both symbols should be listed')
  var items = getqflist()
  assert_equal([1, 5, '[Function] main'],
    [items[0].lnum, items[0].col, items[0].text])
  assert_equal([3, 9, '  [Variable] inner'],
    [items[1].lnum, items[1].col, items[1].text])
  cclose
enddef

def g:Test_outline_reads_a_flat_list_too()
  # SymbolInformation carries a location instead of ranges.
  const FLAT = [{
    name: 'main',
    kind: 12,
    location: {uri: 'file://' .. t.SRC,
      range: {start: {line: 0, character: 4},
        end: {line: 0, character: 8}}},
  }]
  assert_true(t.StartServer({
    capabilities: Offering({documentSymbolProvider: true}),
    replies: {'textDocument/documentSymbol': FLAT},
  }, ['int main(void)', '{', '}']))

  LspOutline
  assert_true(t.WaitFor(() => len(getqflist()) == 1))
  assert_equal('[Function] main', getqflist()[0].text)
  cclose
enddef

# With "location_list" the diagnostics and the symbols go into the location
# list of the window, and the quickfix list is left as it was.
def g:Test_location_list_takes_diagnostics_and_symbols()
  const REPORT = {
    range: {start: {line: 0, character: 4}, end: {line: 0, character: 8}},
    severity: 1,
    message: 'an error',
  }
  const FLAT = [{
    name: 'main',
    kind: 12,
    location: {uri: 'file://' .. t.SRC,
      range: {start: {line: 0, character: 4},
        end: {line: 0, character: 8}}},
  }]
  g:lsp_client_config = get(g:, 'lsp_client_config', {})
  g:lsp_client_config.location_list = true
  defer execute('unlet g:lsp_client_config.location_list')
  assert_true(t.StartServer({
    capabilities: Offering({documentSymbolProvider: true}),
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [REPORT]}}],
    replies: {'textDocument/documentSymbol': FLAT},
  }, ['int main(void)', '{', '}']))
  assert_true(t.WaitFor(() =>
    !sign_getplaced('%', {group: 'lsp'})[0].signs->empty()),
    'a sign should be placed')
  setqflist([], ' ', {title: 'before'})

  LspDiag
  assert_equal('LSP diagnostics', getloclist(0, {title: 0}).title)
  assert_equal(['an error'],
    getloclist(0)->mapnew((_, e) => e.text))
  lclose

  setloclist(0, [], 'f')
  LspOutline
  assert_true(t.WaitFor(() => len(getloclist(0)) == 1),
    'the symbol should be listed')
  assert_equal('LSP symbols in this file', getloclist(0, {title: 0}).title)
  assert_equal('[Function] main', getloclist(0)[0].text)
  lclose

  assert_equal('before', getqflist({title: 0}).title)
enddef

def g:Test_a_jump_to_the_declaration()
  assert_true(t.StartServer({
    capabilities: Offering({declarationProvider: true}),
    replies: {'textDocument/declaration': {uri: 'file://' .. t.SRC,
      range: {start: {line: 2, character: 4},
        end: {line: 2, character: 7}}}},
  }, ['int one;', 'int two;', 'int three;']))

  cursor(1, 1)
  LspDeclaration
  assert_true(t.WaitFor(() => line('.') == 3), 'the cursor should move')
  assert_equal(5, col('.'))
enddef

def g:Test_a_jump_can_be_stepped_back_from()
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': {uri: 'file://' .. t.SRC,
      range: {start: {line: 2, character: 4},
        end: {line: 2, character: 9}}}},
  }, ['int one;', 'int two;', 'int three;']))

  settagstack(win_getid(), {items: []})
  defer settagstack(win_getid(), {items: []})
  clearjumps
  defer execute('clearjumps')

  cursor(1, 5)
  LspDefinition
  assert_true(t.WaitFor(() => line('.') == 3), 'the cursor should move')

  const STACK = gettagstack(win_getid())
  assert_equal(1, STACK.length, 'the jump should go on the tag stack')
  assert_equal('one', STACK.items[0].tagname)

  # CTRL-O leads back, though the jump stayed in the file.
  feedkeys("\<C-O>", 'tx')
  assert_equal([1, 5], [line('.'), col('.')])
  feedkeys("\<C-I>", 'tx')
  assert_equal([3, 5], [line('.'), col('.')])

  # So does CTRL-T.
  feedkeys("\<C-T>", 'tx')
  assert_equal([1, 5], [line('.'), col('.')])
enddef

# Every answer below leads to the call on line 5.
const CALL_RANGE = {start: {line: 4, character: 11},
  end: {line: 4, character: 17}}
const CALLEE = {name: 'callee', kind: 12, uri: 'file://' .. t.SRC,
  range: {start: {line: 0, character: 4}, end: {line: 0, character: 10}},
  selectionRange: {start: {line: 0, character: 4},
    end: {line: 0, character: 10}}}
const LIST_SERVER = {
  capabilities: Offering({referencesProvider: true,
    callHierarchyProvider: true, typeHierarchyProvider: true}),
  replies: {
    'textDocument/references': [{uri: 'file://' .. t.SRC,
      range: CALL_RANGE}],
    'textDocument/prepareCallHierarchy': [CALLEE],
    'callHierarchy/incomingCalls': [{from: CALLEE->extendnew({
      name: 'caller'}), fromRanges: [CALL_RANGE]}],
    'callHierarchy/outgoingCalls': [{to: CALLEE,
      fromRanges: [CALL_RANGE]}],
    'textDocument/prepareTypeHierarchy': [CALLEE],
    'typeHierarchy/supertypes': [CALLEE->extendnew({range: CALL_RANGE,
      selectionRange: CALL_RANGE})],
    'typeHierarchy/subtypes': [CALLEE->extendnew({range: CALL_RANGE,
      selectionRange: CALL_RANGE})],
  },
}
const LIST_LINES = ['int callee(void);', '', 'int caller(void)', '{',
  '    return callee();', '}']

def g:Test_a_list_can_be_stepped_back_from()
  assert_true(t.StartServer(LIST_SERVER, LIST_LINES))
  var win = win_getid()
  var buf = bufnr()
  defer settagstack(win, {items: []})

  for cmd in ['LspReferences', 'LspIncomingCalls', 'LspOutgoingCalls',
      'LspSuperTypes', 'LspSubTypes']
    settagstack(win, {items: []})
    setqflist([], 'f')
    cursor(1, 5)
    execute cmd
    assert_true(t.WaitFor(() => !getqflist()->empty()),
      cmd .. ' should fill the list')

    assert_equal(0, gettagstack(win).length, cmd .. ' before a jump')

    feedkeys("\<CR>", 'txc')
    assert_equal([win, 5, 12], [win_getid(), line('.'), col('.')], cmd)
    var stack = gettagstack(win)
    assert_equal(1, stack.length, cmd .. ' should go on the tag stack')
    assert_equal('callee', stack.items[0].tagname, cmd)
    assert_equal([buf, 1, 5, 0], stack.items[0].from, cmd)
    feedkeys("\<C-T>", 'tx')
    assert_equal([1, 5], [line('.'), col('.')], cmd)
    cclose
  endfor
enddef

def g:Test_a_chain_of_calls_can_be_retraced()
  assert_true(t.StartServer(LIST_SERVER, LIST_LINES))
  var win = win_getid()
  settagstack(win, {items: []})
  defer settagstack(win, {items: []})

  cursor(1, 5)
  LspIncomingCalls
  assert_true(t.WaitFor(() => getqflist({nr: '$'}).nr == 1))
  feedkeys("\<CR>", 'txc')
  LspIncomingCalls
  assert_true(t.WaitFor(() => getqflist({nr: '$'}).nr == 2))
  feedkeys("\<CR>", 'txc')
  cclose

  assert_equal(2, gettagstack(win).length)
  feedkeys("\<C-T>", 'tx')
  assert_equal([2, 5, 12], [gettagstack(win).curidx, line('.'), col('.')])
  feedkeys("\<C-T>", 'tx')
  assert_equal([1, 1, 5], [gettagstack(win).curidx, line('.'), col('.')])
enddef

const TWO_REFERENCES = {
  capabilities: Offering({referencesProvider: true}),
  replies: {'textDocument/references': [
    {uri: 'file://' .. t.SRC, range: CALL_RANGE},
    {uri: 'file://' .. t.SRC, range: {start: {line: 2, character: 4},
      end: {line: 2, character: 10}}}]},
}

def g:Test_another_entry_leads_back_after_ctrl_t()
  assert_true(t.StartServer(TWO_REFERENCES, LIST_LINES))
  var win = win_getid()
  settagstack(win, {items: []})
  defer settagstack(win, {items: []})

  cursor(1, 5)
  LspReferences
  assert_true(t.WaitFor(() => !getqflist()->empty()))
  feedkeys("\<CR>", 'txc')
  feedkeys("\<C-T>", 'tx')
  assert_equal([1, 5], [line('.'), col('.')])

  copen
  cursor(2, 1)
  feedkeys("\<CR>", 'txc')
  assert_equal([win, 3, 5], [win_getid(), line('.'), col('.')])
  cclose
  assert_equal(1, gettagstack(win).length)
  feedkeys("\<C-T>", 'tx')
  assert_equal([1, 5], [line('.'), col('.')])
enddef

def g:Test_another_entry_takes_the_same_step()
  assert_true(t.StartServer(TWO_REFERENCES, LIST_LINES))
  var win = win_getid()
  settagstack(win, {items: []})
  defer settagstack(win, {items: []})

  cursor(1, 5)
  LspReferences
  assert_true(t.WaitFor(() => !getqflist()->empty()))
  feedkeys("\<CR>", 'txc')
  assert_equal([5, 12], [line('.'), col('.')])

  copen
  cursor(2, 1)
  feedkeys("\<CR>", 'txc')
  assert_equal([win, 3, 5], [win_getid(), line('.'), col('.')])
  cclose
  assert_equal([1, 2], [gettagstack(win).length, gettagstack(win).curidx])
  feedkeys("\<C-T>", 'tx')
  assert_equal([1, 5], [line('.'), col('.')])
enddef

def g:Test_another_list_leaves_the_tag_stack_alone()
  assert_true(t.StartServer(LIST_SERVER, LIST_LINES))
  var win = win_getid()
  var buf = bufnr()
  settagstack(win, {items: []})
  defer settagstack(win, {items: []})

  cursor(1, 5)
  LspReferences
  assert_true(t.WaitFor(() => !getqflist()->empty()))
  setqflist([{bufnr: buf, lnum: 3, col: 5}], ' ')
  feedkeys("\<CR>", 'txc')
  assert_equal([win, 3, 5], [win_getid(), line('.'), col('.')])
  cclose
  assert_equal(0, gettagstack(win).length)
enddef

def g:Test_a_mapped_enter_in_the_list_is_kept()
  assert_true(t.StartServer(LIST_SERVER, LIST_LINES))
  var win = win_getid()
  settagstack(win, {items: []})
  defer settagstack(win, {items: []})

  setqflist([{bufnr: bufnr(), lnum: 3, col: 5}], ' ')
  copen
  nnoremap <buffer> <CR> <Cmd>g:lsp_test_enter = 1<CR>
  # Wiping the list's buffer takes the mapping along.
  defer execute($'bwipe {bufnr()}')
  wincmd p
  g:lsp_test_enter = 0
  defer execute('unlet g:lsp_test_enter')

  cursor(1, 5)
  LspReferences
  assert_true(t.WaitFor(() => getqflist({title: 0}).title == 'LSP references'))
  feedkeys("\<CR>", 'tx')
  assert_equal(1, g:lsp_test_enter)
  assert_equal(0, gettagstack(win).length)
enddef

def g:Test_an_empty_list_leaves_the_tag_stack_alone()
  assert_true(t.StartServer({
    capabilities: Offering({referencesProvider: true}),
    replies: {'textDocument/references': []},
  }, ['int one;']))
  settagstack(win_getid(), {items: []})
  defer settagstack(win_getid(), {items: []})

  cursor(1, 5)
  LspReferences
  assert_true(t.WaitFor(() => LastMessage() =~ 'no references found'))
  assert_equal(0, gettagstack(win_getid()).length)
enddef

# A server may write the path in another case than Vim did, which on Windows
# is the same file: the jump stays in the buffer rather than opening it again,
# which a buffer with unsaved changes would not take.
def g:Test_a_jump_to_the_same_file_in_another_case_stays_in_it()
  if !has('win32')
    return
  endif
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': {uri: 'file://' .. toupper(t.SRC),
      range: {start: {line: 2, character: 4},
        end: {line: 2, character: 9}}}},
  }, ['int one;', 'int two;', 'int three;']))

  cursor(1, 5)
  setline(1, 'int one; ')
  LspDefinition
  assert_true(t.WaitFor(() => line('.') == 3), 'the cursor should move')
  assert_equal(5, col('.'))
enddef

def g:Test_a_file_is_opened_by_the_short_name()
  const OTHER = t.SRC->substitute('\.c$', '_more.c', '')
  writefile(['int one;', 'int two;'], OTHER)
  defer delete(OTHER)
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': {uri: 'file://' .. OTHER,
      range: {start: {line: 1, character: 4},
        end: {line: 1, character: 7}}}},
  }, ['int here;']))

  LspDefinition
  assert_true(t.WaitFor(() => bufname('%') =~ '_more\.c$'),
    'the other file should open')
  # Not the full path the server named.
  assert_equal(fnamemodify(OTHER, ':.'), bufname('%'))
enddef

def g:Test_a_jump_that_is_refused_stays_where_it_is()
  const OTHER = t.SRC->substitute('\.c$', '_more.c', '')
  writefile(['int one;', 'int two;'], OTHER)
  defer delete(OTHER)
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': {uri: 'file://' .. OTHER,
      range: {start: {line: 1, character: 4},
        end: {line: 1, character: 7}}}},
  }, ['int here;', 'int there;']))
  defer execute('set hidden& | setlocal nomodified winfixbuf&')
  set nohidden

  setline(1, 'int hero;')
  cursor(1, 5)
  messages clear
  LspDefinition
  assert_true(t.WaitFor(() => LastMessage() =~ '^lsp: E37:'),
    'the changes should be reported: ' .. execute('messages'))
  assert_equal(fnamemodify(t.SRC, ':t'), expand('%:t'))
  assert_equal([1, 5], [line('.'), col('.')])

  # A split keeps the changed buffer in its own window.
  only
  vertical LspDefinition
  assert_true(t.WaitFor(() => winnr('$') == 2), 'a window should open')
  assert_match('_more\.c$', bufname('%'))
  close

  setlocal nomodified winfixbuf
  messages clear
  LspDefinition
  assert_true(t.WaitFor(() => LastMessage() =~ '^lsp: E1513:'),
    'the window should be reported: ' .. execute('messages'))
  assert_equal(fnamemodify(t.SRC, ':t'), expand('%:t'))

  # With 'hidden' the changes are no reason to refuse.
  setlocal nowinfixbuf modified
  set hidden
  LspDefinition
  assert_true(t.WaitFor(() => bufname('%') =~ '_more\.c$'),
    'the other file should open')
  execute 'buffer' bufnr(t.SRC)
enddef

def g:Test_a_jump_can_open_a_window_of_its_own()
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': {uri: 'file://' .. t.SRC,
      range: {start: {line: 2, character: 4},
        end: {line: 2, character: 9}}}},
  }, ['int one;', 'int two;', 'int three;']))

  only
  defer execute('only')
  cursor(1, 5)
  vertical LspDefinition
  assert_true(t.WaitFor(() => winnr('$') == 2), 'a window should open')
  assert_equal('row', winlayout()[0], 'beside the one it came from')
  assert_equal([3, 5], [line('.'), col('.')], 'the cursor should be in it')

  # A modifier that names no window opens none.
  only
  cursor(1, 5)
  silent LspDefinition
  assert_true(t.WaitFor(() => line('.') == 3), 'the cursor should move')
  assert_equal(1, winnr('$'), 'in the window it was already in')
enddef

def g:Test_a_jump_updates_the_status_line()
  assert_true(t.StartServer({
    capabilities: Offering({definitionProvider: true}),
    replies: {'textDocument/definition': {uri: 'file://' .. t.SRC,
      range: {start: {line: 2, character: 4},
        end: {line: 2, character: 9}}}},
  }, ['int one;', 'int two;', 'int three;']))

  defer execute('set laststatus& statusline&')
  set laststatus=2 statusline=%l
  cursor(1, 5)
  redraw
  const ROW = win_screenpos(0)[0] + winheight(0)
  assert_equal('1', screenstring(ROW, 1))
  LspDefinition
  assert_true(t.WaitFor(() => line('.') == 3), 'the cursor should move')
  assert_equal('3', screenstring(ROW, 1))
enddef

def g:Test_the_status_names_the_version()
  const LINES = execute('LspStatus')->split("\n")
    ->filter((_, l) => l =~ '^lsp\.vim ')
  assert_equal(1, len(LINES))
  # ViAI is named rather than the Vim it is based on.
  assert_match('^lsp\.vim \d\+\.\d\+\.\d\+  ('
    .. (has('viai') ? 'ViAI' : 'Vim') .. ' \d\+\.\d\+\.\d\+)$', LINES[0])
enddef

def g:Test_a_request_the_server_does_not_offer()
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;']))

  # Nothing is asked for when the server never offered to answer.
  LspTypeDefinition
  sleep 100m
  assert_true(t.Sent('textDocument/typeDefinition')->empty(),
    'no request should go out')
enddef

def g:Test_the_symbol_under_the_cursor_is_marked()
  # Two mentions of "one": the second writes to it.
  const MARKS = [
    {range: {start: {line: 0, character: 4}, end: {line: 0, character: 7}},
      kind: 2},
    {range: {start: {line: 2, character: 0}, end: {line: 2, character: 3}},
      kind: 3},
  ]
  assert_true(t.StartServer({
    capabilities: Offering({documentHighlightProvider: true}),
    replies: {'textDocument/documentHighlight': MARKS},
  }, ['int one;', 'int two;', 'one = 1;']))

  # The marks follow a timer, so this waits for it as well as for the reply.
  cursor(1, 5)
  doautocmd CursorMoved
  assert_true(t.WaitFor(() =>
    len(prop_list(1)) == 1 && len(prop_list(3)) == 1),
  'both mentions should be marked')

  var read = prop_list(1)[0]
  assert_equal([5, 3, 'LspHighlightRead'],
    [read.col, read.length, read.type])
  var write = prop_list(3)[0]
  assert_equal([1, 3, 'LspHighlightWrite'],
    [write.col, write.length, write.type])

  # Moving takes them away again.
  cursor(2, 1)
  doautocmd CursorMoved
  assert_equal([], prop_list(1))
  assert_equal([], prop_list(3))
enddef

def g:Test_the_marks_go_away_when_the_text_is_edited()
  const MARKS = [
    {range: {start: {line: 0, character: 4}, end: {line: 0, character: 7}},
      kind: 2},
    {range: {start: {line: 2, character: 0}, end: {line: 2, character: 3}},
      kind: 3},
  ]
  assert_true(t.StartServer({
    capabilities: Offering({documentHighlightProvider: true}),
    replies: {'textDocument/documentHighlight': MARKS},
  }, ['int one;', 'int two;', 'one = 1;']))

  def Marked(): bool
    cursor(1, 5)
    doautocmd CursorMoved
    return t.WaitFor(() => len(prop_list(1)) == 1 && len(prop_list(3)) == 1)
  enddef

  assert_true(Marked(), 'both mentions should be marked')
  doautocmd InsertEnter
  assert_equal([], prop_list(1), 'the marks should go on entering Insert mode')
  assert_equal([], prop_list(3))

  # An edit that leaves the cursor where it is has no CursorMoved to clear
  # them, hence TextChanged.
  assert_true(Marked(), 'both mentions should be marked again')
  doautocmd TextChanged
  assert_equal([], prop_list(1), 'the marks should go on an edit')
  assert_equal([], prop_list(3))
enddef

def g:Test_a_trigger_character_has_the_server_look_at_the_text()
  g:lsp_client_config.on_type_formatting = true
  defer execute('unlet g:lsp_client_config.on_type_formatting')
  assert_true(t.StartServer({
    capabilities: Offering({documentOnTypeFormattingProvider:
      {firstTriggerCharacter: "\n"}}),
    # Put the indent clangd would put on the line the newline opened.
    replies: {'textDocument/onTypeFormatting': [{
      newText: "\n\t",
      range: {start: {line: 0, character: 10}, end: {line: 1, character: 0}},
    }]},
  }, ['if (one) {', '}']))
  # Vim throws its own indent away again on leaving Insert mode, which would
  # count as the buffer having changed under the reply.
  setlocal noautoindent nocindent indentexpr=

  setlocal shiftwidth=4 tabstop=8 noexpandtab

  # Vim holds TextChangedI back until it waits for a key, which it never does
  # here.  <Cmd> fires it where the cursor stands in Insert mode, rather than
  # where leaving Insert mode puts it.
  cursor(1, 11)
  feedkeys("a\<CR>\<Cmd>doautocmd TextChangedI\<CR>\<Esc>", 'tx')
  assert_true(t.WaitFor(() =>
    !t.Sent('textDocument/onTypeFormatting')->empty()),
  'the newline should reach the server')
  var sent = t.Sent('textDocument/onTypeFormatting')[0].params
  assert_equal("\n", sent.ch)
  assert_equal({line: 1, character: 0}, sent.position)
  assert_equal({tabSize: 4, insertSpaces: false}, sent.options)

  assert_true(t.WaitFor(() => getline(2) == "\t"),
    'the indent the server sent should be applied')
  assert_equal('if (one) {', getline(1))
  assert_equal('}', getline(3))
enddef

def g:Test_a_trigger_puts_in_what_the_server_makes_of_it()
  g:lsp_client_config.on_type_formatting = true
  defer execute('unlet g:lsp_client_config.on_type_formatting')
  assert_true(t.StartServer({
    capabilities: Offering({documentOnTypeFormattingProvider:
      {firstTriggerCharacter: '{'}}),
    # What basedpyright answers a "{" inside a string with: the "f" that
    # makes it an f-string, put in ahead of where the cursor stands.
    replies: {'textDocument/onTypeFormatting': [{
      newText: 'f',
      range: {start: {line: 0, character: 4}, end: {line: 0, character: 4}},
    }]},
  }, ['x = "abc"']))

  cursor(1, 9)
  feedkeys("i{\<Cmd>doautocmd TextChangedI\<CR>\<Esc>", 'tx')
  assert_true(t.WaitFor(() =>
    !t.Sent('textDocument/onTypeFormatting')->empty()),
  'the trigger should reach the server')
  var sent = t.Sent('textDocument/onTypeFormatting')[0].params
  assert_equal('{', sent.ch)
  # The position is where the cursor stands, past the character just typed.
  assert_equal({line: 0, character: 9}, sent.position)

  assert_true(t.WaitFor(() => getline(1) == 'x = f"abc{"'),
    'what the server sent should be put in')
enddef

def g:Test_text_typed_after_a_newline_is_not_a_newline()
  # Tests run in name order and one of them takes the whole thing away, so
  # this puts it back rather than counting on it being there.
  g:lsp_client_config = get(g:, 'lsp_client_config', {})
  g:lsp_client_config.on_type_formatting = true
  defer execute('unlet g:lsp_client_config.on_type_formatting')
  assert_true(t.StartServer({
    capabilities: Offering({documentOnTypeFormattingProvider:
      {firstTriggerCharacter: "\n"}}),
  }, ['if (one) {', '}']))
  setlocal noautoindent nocindent indentexpr=

  # Both changes reach one TextChangedI.  The line grew, but what stands
  # before the cursor is the "x", so that is what was typed last; a request
  # about the newline would name a position past it and take it along.
  cursor(1, 11)
  feedkeys("a\<CR>x\<Cmd>doautocmd TextChangedI\<CR>\<Esc>", 'tx')
  sleep 500m
  assert_true(t.Sent('textDocument/onTypeFormatting')->empty(),
    'the newline should not be reported once more was typed')
  assert_equal('x', getline(2))
enddef

def g:Test_the_text_is_left_alone_while_typing_when_turned_off()
  assert_true(t.StartServer({
    capabilities: Offering({documentOnTypeFormattingProvider:
      {firstTriggerCharacter: "\n"}}),
  }, ['if (one) {', '}']))

  cursor(1, 11)
  feedkeys("a\<CR>\<Cmd>doautocmd TextChangedI\<CR>\<Esc>", 'tx')
  sleep 500m
  assert_true(t.Sent('textDocument/onTypeFormatting')->empty(),
    'nothing should be sent with the setting off')
enddef

def g:Test_a_character_the_server_did_not_name_is_left_alone()
  g:lsp_client_config.on_type_formatting = true
  defer execute('unlet g:lsp_client_config.on_type_formatting')
  assert_true(t.StartServer({
    capabilities: Offering({documentOnTypeFormattingProvider:
      {firstTriggerCharacter: '}'}}),
  }, ['int one;']))

  cursor(1, 8)
  feedkeys("ax\<Cmd>doautocmd TextChangedI\<CR>\<Esc>", 'tx')
  sleep 500m
  assert_true(t.Sent('textDocument/onTypeFormatting')->empty(),
    'only what the server named should reach it')
enddef

def g:Test_the_marks_are_left_alone_when_turned_off()
  g:lsp_client_config.document_highlight = false
  defer execute('unlet g:lsp_client_config.document_highlight')
  assert_true(t.StartServer({
    capabilities: Offering({documentHighlightProvider: true}),
    replies: {'textDocument/documentHighlight': [
      {range: {start: {line: 0, character: 4},
        end: {line: 0, character: 7}}, kind: 2}]},
  }, ['int one;']))

  cursor(1, 5)
  doautocmd CursorMoved
  sleep 500m
  assert_true(t.Sent('textDocument/documentHighlight')->empty(),
    'nothing should be asked for')
  assert_equal([], prop_list(1))
enddef

def g:Test_a_document_link_leads_where_the_server_says()
  g:lsp_client_config.document_link = true
  defer execute('unlet g:lsp_client_config.document_link')
  const HEADER = t.SRC->substitute('\.c$', '.h', '')
  writefile(['int one;'], HEADER)
  defer delete(HEADER)
  const LINKS = [
    {range: {start: {line: 0, character: 10}, end: {line: 0, character: 17}},
      target: 'file://' .. HEADER, tooltip: 'the header'},
  ]
  assert_true(t.StartServer({
    capabilities: Offering({documentLinkProvider: {resolveProvider: false}}),
    replies: {'textDocument/documentLink': LINKS},
  }, ['#include "Xsrc.h"', 'int two;']))

  doautocmd BufEnter
  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the link should be marked')
  var shown = prop_list(1)[0]
  assert_equal([11, 7, 'LspDocumentLink'],
    [shown.col, shown.length, shown.type])

  # What the link reports about itself, where it is.
  cursor(1, 12)
  popup_clear()
  defer popup_clear()
  LspDocumentLinkInfo
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the tooltip should be shown')
  assert_equal('the header',
    getbufline(winbufnr(popup_list()[0]), 1)->get(0, ''))

  # And where it leads, unless Vim refuses to leave the buffer.
  defer execute('set hidden&')
  set nohidden
  setlocal modified
  messages clear
  LspDocumentLinkOpen
  assert_match('^lsp: E37:', LastMessage())
  assert_equal(fnamemodify(t.SRC, ':t'), expand('%:t'))
  setlocal nomodified
  LspDocumentLinkOpen
  assert_equal(fnamemodify(HEADER, ':t'), expand('%:t'))
  execute 'edit ' .. fnameescape(t.SRC)

  # Off again takes the mark out.
  LspDocumentLink
  assert_equal([], prop_list(1))
enddef

def g:Test_a_document_link_the_server_finishes_later()
  g:lsp_client_config.document_link = true
  defer execute('unlet g:lsp_client_config.document_link')
  const HEADER = t.SRC->substitute('\.c$', '.h', '')
  writefile(['int one;'], HEADER)
  defer delete(HEADER)
  const RANGE = {start: {line: 0, character: 10},
    end: {line: 0, character: 17}}
  assert_true(t.StartServer({
    capabilities: Offering({documentLinkProvider: {resolveProvider: true}}),
    replies: {'textDocument/documentLink': [{range: RANGE, data: 'x'}],
      'documentLink/resolve': {range: RANGE, data: 'x',
        target: 'file://' .. HEADER}},
  }, ['#include "Xsrc.h"', 'int two;']))

  doautocmd BufEnter
  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the link should be marked')

  # A link with no target is asked about when it is opened, not before.
  assert_true(t.Sent('documentLink/resolve')->empty(),
    'the server should be left alone until then')
  cursor(1, 12)
  LspDocumentLinkOpen
  assert_true(t.WaitFor(() =>
    expand('%:t') == fnamemodify(HEADER, ':t')),
  'the link should lead to the header')
  execute 'edit ' .. fnameescape(t.SRC)
enddef

def g:Test_the_selection_grows_the_way_the_file_is_built()
  # innermost first, each holding the one before it
  const CHAIN = {
    range: {start: {line: 2, character: 8}, end: {line: 2, character: 11}},
    parent: {
      range: {start: {line: 2, character: 4}, end: {line: 2, character: 14}},
      parent: {
        range: {start: {line: 1, character: 0}, end: {line: 3, character: 1}},
      },
    },
  }
  assert_true(t.StartServer({
    capabilities: Offering({selectionRangeProvider: true}),
    replies: {'textDocument/selectionRange': [CHAIN]},
  }, ['int main(void)', '{', '    one = two;', '}']))

  # On "two", which is what the innermost holds.
  cursor(3, 11)
  call feedkeys("\<Plug>(lsp-selection-expand)", 'x')
  assert_true(t.WaitFor(() => mode() =~ '^v'),
    'the innermost should be selected')
  assert_equal([3, 9, 3, 11], [line('v'), col('v'), line('.'), col('.')])

  # Out to the statement, then to the block, and no further.
  call feedkeys("\<Plug>(lsp-selection-expand)", 'x')
  assert_equal([3, 5, 3, 14], [line('v'), col('v'), line('.'), col('.')])
  call feedkeys("\<Plug>(lsp-selection-expand)", 'x')
  assert_equal([2, 1, 4, 1], [line('v'), col('v'), line('.'), col('.')])
  call feedkeys("\<Plug>(lsp-selection-expand)", 'x')
  assert_equal([2, 1, 4, 1], [line('v'), col('v'), line('.'), col('.')])
  assert_match('nothing wider', execute('messages'))

  # And back in the way it came.
  call feedkeys("\<Plug>(lsp-selection-shrink)", 'x')
  assert_equal([3, 5, 3, 14], [line('v'), col('v'), line('.'), col('.')])
  call feedkeys("\<Plug>(lsp-selection-shrink)", 'x')
  assert_equal([3, 9, 3, 11], [line('v'), col('v'), line('.'), col('.')])
  # All the way in is where it began: no selection, cursor where it was.
  call feedkeys("\<Plug>(lsp-selection-shrink)", 'x')
  assert_equal('n', mode())
  assert_equal([3, 11], [line('.'), col('.')])

  # The chain is asked for once, however often it is stepped through.
  assert_equal(1, len(t.Sent('textDocument/selectionRange')))
enddef

# A server may answer with a range holding nothing, which clangd does where
# the cursor is outside anything it can name.
def g:Test_a_range_with_nothing_in_it_selects_nothing()
  const EMPTY = {range: {start: {line: 0, character: 3},
    end: {line: 0, character: 3}}}
  assert_true(t.StartServer({
    capabilities: Offering({selectionRangeProvider: true}),
    replies: {'textDocument/selectionRange': [EMPTY]},
  }, ['int one;', 'int two;']))

  cursor(1, 4)
  call feedkeys("\<Plug>(lsp-selection-expand)", 'x')
  assert_true(t.WaitFor(() =>
    execute('messages') =~ 'nothing to select'),
  'the server should be reported to have found nothing')
  assert_equal('n', mode())
  assert_equal([1, 4], [line('.'), col('.')])
enddef

def g:Test_a_code_lens_sits_above_its_line()
  g:lsp_client_config.code_lens = true
  defer execute('unlet g:lsp_client_config.code_lens')
  const LENSES = [
    {range: {start: {line: 1, character: 4}, end: {line: 1, character: 10}},
      command: {title: '2 uses', command: 'probe.say', arguments: ['one']}},
    {range: {start: {line: 1, character: 4}, end: {line: 1, character: 10}},
      command: {title: 'run', command: 'probe.run', arguments: []}},
  ]
  assert_true(t.StartServer({
    capabilities: Offering({codeLensProvider: {resolveProvider: false}}),
    replies: {'textDocument/codeLens': LENSES},
  }, ['int main(void)', '    int one;']))

  doautocmd BufEnter
  assert_true(t.WaitFor(() => !prop_list(2)->empty()),
    'the lens should be shown')

  # Both lenses of the line are one row, lined up with what they are about.
  var shown = prop_list(2)[0]
  assert_equal(['    2 uses | run', 'LspCodeLens'], [shown.text, shown.type])

  # Running one of two asks which, so this picks the second.
  cursor(2, 1)
  LspCodeLensRun
  feedkeys("j\<CR>", 'x')
  assert_true(t.WaitFor(() => !t.Sent('workspace/executeCommand')->empty()),
    'the command should be run')
  assert_equal('probe.run',
    t.Sent('workspace/executeCommand')[0].params.command)

  # Turning them off takes the text out of the window.
  LspCodeLens
  assert_equal([], prop_list(2))
enddef

def g:Test_the_rest_of_a_code_lens_is_asked_for()
  g:lsp_client_config.code_lens = true
  defer execute('unlet g:lsp_client_config.code_lens')
  const RANGE = {start: {line: 1, character: 4},
    end: {line: 1, character: 10}}
  assert_true(t.StartServer({
    capabilities: Offering({codeLensProvider: {resolveProvider: true}}),
    replies: {
      # A place in the file and no text for it yet.
      'textDocument/codeLens': [{range: RANGE, data: 'the rest'}],
      'codeLens/resolve': {range: RANGE,
        command: {title: '2 uses', command: 'probe.say'}},
    },
  }, ['int main(void)', '    int one;']))

  doautocmd BufEnter
  assert_true(t.WaitFor(() => !prop_list(2)->empty()),
    'what was asked for should be shown')
  assert_equal('    2 uses', prop_list(2)[0].text)
  assert_equal('the rest', t.Sent('codeLens/resolve')[0].params.data,
    'the lens goes back as it came')
enddef

def g:Test_the_place_of_a_workspace_symbol_is_asked_for()
  assert_true(t.StartServer({
    capabilities: Offering({workspaceSymbolProvider: {resolveProvider: true}}),
    replies: {
      # The file it is in, but not where in it.
      'workspace/symbol': [{name: 'two', kind: 13, data: 'the rest',
        location: {uri: 'file://' .. t.SRC}}],
      'workspaceSymbol/resolve': {
        name: 'two', kind: 13,
        location: {uri: 'file://' .. t.SRC,
          range: {start: {line: 1, character: 4},
            end: {line: 1, character: 7}}},
      },
    },
  }, ['int one;', 'int two;']))

  LspSymbol two
  assert_true(t.WaitFor(() => !getqflist()->empty()),
    'the symbol should be listed')
  var items = getqflist()
  assert_equal([2, 5], [items[0].lnum, items[0].col],
    'the place that was asked for')
  assert_equal('the rest', t.Sent('workspaceSymbol/resolve')[0].params.data,
    'the symbol goes back as it came')
  cclose
enddef

def g:Test_the_signature_goes_with_the_call_it_describes()
  popup_clear()
  defer popup_clear()
  const SIGNATURE = {signatures: [{label: 'void f(int count)',
    parameters: [{label: 'int count'}]}]}
  assert_true(t.StartServer({
    capabilities: Offering({signatureHelpProvider:
      {triggerCharacters: ['(']}}),
    sequence: {'textDocument/signatureHelp':
      [SIGNATURE, SIGNATURE, {signatures: []}]},
  }, ['    f(x)']))

  # As if the "(" had just been typed, with the cursor right after it.
  cursor(1, 7)
  doautocmd TextChangedI
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the signature should be shown')
  assert_equal('void f(int count)',
    getbufline(winbufnr(popup_list()[0]), 1)->get(0, ''))

  # The cursor can be taken out of the call without the text changing, so a
  # move is worth asking about too.
  cursor(1, 5)
  doautocmd CursorMovedI
  assert_true(t.WaitFor(() =>
    len(t.Sent('textDocument/signatureHelp')) == 2),
  'a move should be asked about')

  # The call is deleted, so there is nothing left to describe.  The server
  # reports that by answering with no signature at all.
  setline(1, '    ')
  cursor(1, 4)
  doautocmd TextChangedI
  assert_true(t.WaitFor(() => popup_list()->empty()),
    'the signature should go with the call')
  assert_equal(3, len(t.Sent('textDocument/signatureHelp')))
enddef

# The offsets of a parameter are counted as the positions are, so a
# multibyte character in front of it does not move the mark.
def g:Test_the_signature_marks_the_parameter_in_the_encoding_taken()
  const LABEL = 'void f(char *s = "あ", int n)'
  const START = stridx(LABEL, 'int n')
  const UNITS = strutf16len(strpart(LABEL, 0, START))
  # A different call each time: the same one is not asked about again.
  for [encoding, from, call] in [['utf-8', START, '    f(x, '],
      ['utf-16', UNITS, '    f(y, ']]
    popup_clear()
    assert_true(t.StartServer({
      capabilities: Offering({positionEncoding: encoding,
        signatureHelpProvider: {triggerCharacters: ['(', ',']}}),
      sequence: {'textDocument/signatureHelp': [{signatures: [{
        label: LABEL, activeParameter: 1,
        parameters: [{label: [7, 20]}, {label: [from, from + 5]}]}]}]},
    }, [call]))
    cursor(1, 10)
    doautocmd TextChangedI
    assert_true(t.WaitFor(() => !popup_list()->empty()), encoding)
    var props = prop_list(1, {bufnr: winbufnr(popup_list()[0])})
    assert_equal([[START + 1, 5]],
      props->mapnew((_, p) => [p.col, p.length]), encoding)
  endfor
  popup_clear()
enddef

# A message is cut to what :echo can write without the hit-enter prompt, on
# one line and on two, also with a wide character across the end of the first.
def g:Test_a_message_is_cut_to_the_cells_it_may_take()
  var cmdheight = &cmdheight
  defer execute($'set cmdheight={cmdheight}')
  var Wide = (n: number) => repeat('あ', n)
  const TAIL = ' (+1)'

  set cmdheight=1
  assert_equal('short' .. TAIL, util.ForEcho('short', TAIL))
  var full = repeat('x', v:echospace)
  assert_equal(full, util.ForEcho(full))
  assert_equal(repeat('x', v:echospace - 1) .. '>', util.ForEcho(full .. 'x'))
  assert_equal(repeat('x', v:echospace - 1 - strdisplaywidth(TAIL)) .. '>'
    .. TAIL, util.ForEcho(full, TAIL), 'the tail is kept whole')
  assert_equal(Wide((v:echospace - 1) / 2) .. '>',
    util.ForEcho(Wide(v:echospace)))

  set cmdheight=2
  full = repeat('x', &columns + v:echospace)
  assert_equal(full, util.ForEcho(full), 'the line above is taken in full')
  assert_equal(full[: -2] .. '>', util.ForEcho(full .. 'x'))
  # The wide character goes on the last line, leaving a cell on the first.
  var across = repeat('x', &columns - 1) .. 'あ' .. repeat('y', v:echospace - 2)
  assert_equal(across, util.ForEcho(across))
  assert_equal(across[: -2] .. '>', util.ForEcho(across .. 'y'))
enddef

def g:Test_the_signature_stands_over_the_call_it_describes()
  popup_clear()
  defer popup_clear()
  assert_true(t.StartServer({
    capabilities: Offering({signatureHelpProvider:
      {triggerCharacters: ['(']}}),
    replies: {'textDocument/signatureHelp': {signatures: [
      {label: 'clear_oparg(oparg_T *oap) -> void',
        parameters: [{label: 'oparg_T *oap'}]}]}},
  }, ['    clear_oparg(x)']))

  # As if the "(" had just been typed, with the cursor right after it.
  cursor(1, 17)
  doautocmd TextChangedI
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the signature should be shown')
  # The name in the signature over the name of the call, not over the cursor.
  assert_equal(screenpos(win_getid(), 1, 5).col,
    popup_getpos(popup_list()[0]).core_col)
enddef

# An argument list that goes on over lines: the popup goes above the line
# the call opens on, not over it.
def g:Test_the_signature_keeps_clear_of_a_call_that_started_above()
  popup_clear()
  defer popup_clear()
  assert_true(t.StartServer({
    capabilities: Offering({signatureHelpProvider:
      {triggerCharacters: [',']}}),
    replies: {'textDocument/signatureHelp': {signatures: [
      {label: 'printf(fmt, x)', parameters: [{label: 'fmt'}, {label: 'x'}]}],
      activeParameter: 1}},
  }, ['int main(void)', '{', '', '', '    printf("%d",', '        1,2', '}']))

  # As if the "," had just been typed, with the cursor right after it.
  cursor(6, 11)
  doautocmd TextChangedI
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the signature should be shown')
  var pos = popup_getpos(popup_list()[0])
  var call_row = screenpos(win_getid(), 5, 5).row
  assert_true(pos.line + pos.height - 1 < call_row,
    $'the popup ending at row {pos.line + pos.height - 1} should stay above'
    .. $' the call on row {call_row}')
  assert_equal(screenpos(win_getid(), 5, 5).col, pos.core_col,
    'the popup should stand over the name of the call')
enddef

def g:Test_inlay_hints_are_put_in_the_window()
  g:lsp_client_config.inlay_hint = true
  defer execute('unlet g:lsp_client_config.inlay_hint')
  # A parameter name before the argument, and a type after the name.
  const HINTS = [
    {position: {line: 0, character: 8}, label: 'count:', kind: 2,
      paddingRight: true},
    {position: {line: 1, character: 5}, label: [{value: ': int'}], kind: 1},
  ]
  assert_true(t.StartServer({
    capabilities: Offering({inlayHintProvider: true}),
    replies: {'textDocument/inlayHint': HINTS},
  }, ['    f(10);', 'var x = 1;']))

  doautocmd WinScrolled
  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the hint should be shown')

  var first = prop_list(1)[0]
  assert_equal(['count: ', 'LspInlayParameter'],
    [first.text, first.type])
  var second = prop_list(2)[0]
  assert_equal([': int', 'LspInlayType'], [second.text, second.type])

  # What the server was asked about is the part on screen.
  var asked = t.Sent('textDocument/inlayHint')[0].params.range
  assert_equal(0, asked.start.line)
  assert_equal(1, asked.end.line)
enddef

def g:Test_inlay_hints_stay_away_unless_asked_for()
  assert_true(t.StartServer({
    capabilities: Offering({inlayHintProvider: true}),
    replies: {'textDocument/inlayHint': [
      {position: {line: 0, character: 8}, label: 'count:', kind: 2}]},
  }, ['    f(10);']))

  doautocmd WinScrolled
  sleep 200m
  assert_true(t.Sent('textDocument/inlayHint')->empty(),
    'nothing should be asked for while the option is off')
  assert_equal([], prop_list(1))
enddef

def g:Test_the_rest_of_an_inlay_hint_is_asked_for()
  g:lsp_client_config.inlay_hint = true
  defer execute('unlet g:lsp_client_config.inlay_hint')
  defer popup_clear()
  const HINT = {position: {line: 1, character: 9}, label: ': int', kind: 1,
    data: 'the rest'}
  assert_true(t.StartServer({
    capabilities: Offering({inlayHintProvider: {resolveProvider: true}}),
    replies: {
      'textDocument/inlayHint': [HINT],
      # What the hint carries besides the text it shows.
      'inlayHint/resolve': extend(HINT->copy(), {
        tooltip: 'the type it works out to',
        textEdits: [{newText: ': int',
          range: {start: {line: 1, character: 9},
            end: {line: 1, character: 9}}}],
      }),
    },
  }, ['int main(void)', '    var x = 1;']))

  doautocmd WinScrolled
  assert_true(t.WaitFor(() => !prop_list(2)->empty()),
    'the hint should be shown')

  # Nothing is asked for until the hint is acted on.
  assert_equal([], t.Sent('inlayHint/resolve'))

  cursor(2, 9)
  LspInlayHintInfo
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'what the hint reports should be shown')
  assert_equal('the type it works out to',
    getbufline(winbufnr(popup_list()[0]), 1)->get(0, ''))
  assert_equal('the rest', t.Sent('inlayHint/resolve')[0].params.data,
    'the hint goes back as it came')

  popup_clear()
  LspInlayHintApply
  assert_true(t.WaitFor(() => getline(2) == '    var x: int = 1;'),
    'the change that goes with the hint should be made')
enddef

def g:Test_inlay_hints_can_be_turned_on_and_off()
  defer execute('unlet! g:lsp_client_config.inlay_hint')
  assert_true(t.StartServer({
    capabilities: Offering({inlayHintProvider: true}),
    replies: {'textDocument/inlayHint': [
      {position: {line: 0, character: 8}, label: 'count:', kind: 2}]},
  }, ['    f(10);']))

  # Off to start with, so nothing is there.
  assert_equal([], prop_list(1))

  LspInlayHint
  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the hints should appear')
  assert_true(g:lsp_client_config.inlay_hint)

  LspInlayHint
  assert_equal([], prop_list(1), 'the hints should be taken away')
  assert_false(g:lsp_client_config.inlay_hint)
enddef

# TextChanged comes before Vim hands the change to the listener.  What is
# asked about the text then must reach the server after the change, or the
# answer is about the text as it was.
def g:Test_what_is_asked_on_a_change_follows_the_change()
  for name in ['inlay_hint', 'code_lens', 'document_link', 'folding']
    g:lsp_client_config[name] = true
    defer execute('unlet g:lsp_client_config.' .. name)
  endfor
  const METHODS = ['textDocument/inlayHint', 'textDocument/codeLens',
    'textDocument/documentLink', 'textDocument/foldingRange']
  assert_true(t.StartServer({
    capabilities: Offering({inlayHintProvider: true, codeLensProvider: {},
      documentLinkProvider: {}, foldingRangeProvider: true}),
  }, ['int x = 1;']))
  assert_true(t.WaitFor(() =>
    METHODS->copy()->filter((_, m) => t.Sent(m)->empty())->empty()),
    'each should be asked about the opened file')

  setline(1, 'int y = 1;')
  doautocmd TextChanged
  assert_true(t.WaitFor(() =>
    METHODS->copy()->filter((_, m) => len(t.Sent(m)) < 2)->empty()),
    'each should be asked again after the change')

  var trace = t.Trace()->mapnew((_, m) => m->get('method', ''))
  var change = index(trace, 'textDocument/didChange')
  assert_true(change >= 0, 'the change should be sent')
  for m in METHODS
    var again = index(trace, m, index(trace, m) + 1)
    assert_true(change < again, m .. ' should come after the change')
  endfor
enddef

# Five numbers per token, each counted from the one before: line, start,
# length, type, modifiers.
const LEGEND = {tokenTypes: ['type', 'variable', 'function'],
  tokenModifiers: []}
const TOKENS = [0, 0, 3, 0, 0,
  0, 4, 1, 1, 0,
  1, 0, 4, 0, 0,
  0, 5, 1, 2, 0]
const SOURCE = ['int x = 1;', 'void f(void);']

def PaintedOn(lnum: number): list<list<any>>
  return prop_list(lnum)->mapnew((_, p) => [p.col, p.length, p.type])
enddef

def g:Test_the_server_colors_what_it_parsed()
  g:lsp_client_config.semantic_tokens = true
  defer execute('unlet g:lsp_client_config.semantic_tokens')
  assert_true(t.StartServer({
    capabilities: Offering({semanticTokensProvider:
      {legend: LEGEND, full: true}}),
    replies: {'textDocument/semanticTokens/full': {data: TOKENS}},
  }, SOURCE))

  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the text should be colored')
  assert_equal([[1, 3, 'LspSemType'], [5, 1, 'LspSemVariable']],
    PaintedOn(1))
  assert_equal([[1, 4, 'LspSemType'], [6, 1, 'LspSemFunction']],
    PaintedOn(2))

  # A change made in Insert mode is asked about too, so what is coming out
  # from under a comment marker does not keep its old colors until <Esc>.
  setline(1, '// int x = 1;')
  doautocmd TextChangedI
  assert_true(t.WaitFor(() =>
    len(t.Sent('textDocument/semanticTokens/full')) == 2),
  'an edit in Insert mode should be asked about')
enddef

def g:Test_a_delta_is_folded_into_what_was_there()
  g:lsp_client_config.semantic_tokens = true
  defer execute('unlet g:lsp_client_config.semantic_tokens')
  assert_true(t.StartServer({
    capabilities: Offering({semanticTokensProvider:
      {legend: LEGEND, full: {delta: true}}}),
    replies: {
      'textDocument/semanticTokens/full': {resultId: '1', data: TOKENS},
      # The first token becomes a function, the rest stays as it was.
      'textDocument/semanticTokens/full/delta':
        {resultId: '2',
          edits: [{start: 0, deleteCount: 5, data: [0, 0, 3, 2, 0]}]},
    },
  }, SOURCE))

  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the text should be colored')

  setline(1, 'int y = 1;')
  doautocmd TextChanged
  assert_true(t.WaitFor(() =>
    !t.Sent('textDocument/semanticTokens/full/delta')->empty()),
  'a change should be asked about with a delta')
  var asked = t.Sent('textDocument/semanticTokens/full/delta')[0]
  assert_equal('1', asked.params.previousResultId)

  assert_true(t.WaitFor(() => PaintedOn(1)[0][2] == 'LspSemFunction'),
    'the delta should reach the buffer')
  assert_equal([[1, 3, 'LspSemFunction'], [5, 1, 'LspSemVariable']],
    PaintedOn(1))
enddef

def g:Test_a_modifier_takes_over_from_the_token_type()
  g:lsp_client_config.semantic_tokens = true
  defer execute('unlet g:lsp_client_config.semantic_tokens')
  const MODS = {tokenTypes: ['variable', 'function'],
    tokenModifiers: ['declaration', 'readonly', 'deprecated']}
  # A plain variable, a readonly one, and a deprecated function.
  const MARKED = [0, 0, 1, 0, 0,
    0, 2, 1, 0, 2,
    0, 2, 1, 1, 4]
  assert_true(t.StartServer({
    capabilities: Offering({semanticTokensProvider:
      {legend: MODS, full: true}}),
    replies: {'textDocument/semanticTokens/full': {data: MARKED}},
  }, ['a b c']))

  assert_true(t.WaitFor(() => len(prop_list(1)) == 3),
    'every token should be painted')
  assert_equal([[1, 1, 'LspSemVariable'],
    [3, 1, 'LspSemReadonly'],
    [5, 1, 'LspSemDeprecated']], PaintedOn(1))

  # A group for the pair is more telling than one for the modifier alone,
  # so it is the one that is used.
  highlight link LspSemVariableReadonly Todo
  defer execute('highlight clear LspSemVariableReadonly')
  setline(1, 'a b c ')
  doautocmd TextChanged
  assert_true(t.WaitFor(() => PaintedOn(1)
    ->copy()
    ->filter((_, p) => p[2] == 'LspSemVariableReadonly')
    ->len() == 1),
    'the group for the pair should win')
enddef

def g:Test_the_colors_can_be_turned_on_and_off()
  defer execute('unlet! g:lsp_client_config.semantic_tokens')
  assert_true(t.StartServer({
    capabilities: Offering({semanticTokensProvider:
      {legend: LEGEND, full: true}}),
    replies: {'textDocument/semanticTokens/full': {data: TOKENS}},
  }, SOURCE))

  # Off to start with, so nothing is painted.
  assert_equal([], prop_list(1))

  LspSemanticTokens
  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the colors should appear')
  assert_true(g:lsp_client_config.semantic_tokens)

  LspSemanticTokens
  assert_equal([], prop_list(1), 'the colors should be taken away')
  assert_false(g:lsp_client_config.semantic_tokens)
enddef

def g:Test_only_the_part_on_screen_without_a_full_request()
  g:lsp_client_config.semantic_tokens = true
  defer execute('unlet g:lsp_client_config.semantic_tokens')
  assert_true(t.StartServer({
    capabilities: Offering({semanticTokensProvider:
      {legend: LEGEND, range: true}}),
    replies: {'textDocument/semanticTokens/range': {data: TOKENS}},
  }, SOURCE))

  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the text should be colored')
  assert_true(t.Sent('textDocument/semanticTokens/full')->empty(),
    'a request the server does not offer should not be sent')
  var asked = t.Sent('textDocument/semanticTokens/range')[0].params.range
  assert_equal(0, asked.start.line)
  assert_equal(1, asked.end.line)
enddef

def g:Test_a_request_that_was_turned_down_is_not_asked_again()
  g:lsp_client_config.semantic_tokens = true
  defer execute('unlet g:lsp_client_config.semantic_tokens')
  # A server can offer the tokens and turn every request for them down.
  assert_true(t.StartServer({
    capabilities: Offering({semanticTokensProvider:
      {legend: LEGEND, full: true}}),
    errors: {'textDocument/semanticTokens/full':
      {code: -32603, message: 'semantictokens are disabled'}},
  }, SOURCE))

  # The reply is what the message comes from, so the request being on its way
  # is not far enough.
  assert_true(t.WaitFor(() =>
    execute('messages') =~ 'semantictokens are disabled'),
  'the turn-down should be reported')

  # Every change after that leaves the server alone.
  setline(1, 'int y = 2;')
  doautocmd TextChanged
  sleep 400m
  assert_equal(1, len(t.Sent('textDocument/semanticTokens/full')))
enddef

def g:Test_the_diagnostics_are_asked_for_when_they_are_not_sent()
  const REPORT = {
    range: {start: {line: 0, character: 4}, end: {line: 0, character: 8}},
    severity: 1,
    message: 'a fault',
  }
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {identifier: 'test', interFileDependencies: false,
        workspaceDiagnostics: false}}),
    sequence: {'textDocument/diagnostic': [
      {kind: 'full', resultId: '1', items: [REPORT]},
      {kind: 'unchanged', resultId: '1'},
    ]},
  }, ['int main(void)', '{', '}']))

  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the report should be shown')
  var first = t.Sent('textDocument/diagnostic')[0].params
  assert_equal('test', first.identifier)
  assert_false(first->has_key('previousResultId'),
    'there is nothing to hand back the first time')

  # The answer to the second one reports nothing changed, so what is on the
  # screen is what was reported before.
  setline(2, '{ ')
  doautocmd TextChanged
  assert_true(t.WaitFor(() =>
    len(t.Sent('textDocument/diagnostic')) == 2),
  'a change should be asked about')
  assert_equal('1',
    t.Sent('textDocument/diagnostic')[1].params.previousResultId)
  assert_false(prop_list(1)->empty(), 'the report should still stand')
enddef

# Typing in Insert mode asks for nothing; leaving it does.
def g:Test_the_diagnostics_are_asked_for_after_insert_mode()
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: false, workspaceDiagnostics: false}}),
    replies: {'textDocument/diagnostic': {kind: 'full', items: []}},
  }, ['int main(void)', '{', '}']))
  assert_true(t.WaitFor(() =>
    !t.Sent('textDocument/diagnostic')->empty()))
  sleep 400m
  var first = len(t.Sent('textDocument/diagnostic'))

  setline(2, '{ ')
  doautocmd TextChangedI
  doautocmd TextChangedP
  sleep 400m
  assert_equal(first, len(t.Sent('textDocument/diagnostic')),
    'nothing should be asked while typing')
  doautocmd InsertLeave
  assert_true(t.WaitFor(() =>
    len(t.Sent('textDocument/diagnostic')) > first),
    'leaving Insert mode should ask')
enddef

# With "diagnostics_in_insert" typing asks too, once it stops for a moment.
def g:Test_the_diagnostics_are_asked_for_in_insert_mode()
  g:lsp_client_config.diagnostics_in_insert = true
  defer execute('unlet g:lsp_client_config.diagnostics_in_insert')
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: false, workspaceDiagnostics: false}}),
    replies: {'textDocument/diagnostic': {kind: 'full', items: []}},
  }, ['int main(void)', '{', '}']))
  assert_true(t.WaitFor(() =>
    !t.Sent('textDocument/diagnostic')->empty()))
  sleep 400m
  var first = len(t.Sent('textDocument/diagnostic'))

  setline(2, '{ ')
  doautocmd TextChangedI
  sleep 100m
  assert_equal(first, len(t.Sent('textDocument/diagnostic')),
    'nothing should be asked before 200 msec')
  assert_true(t.WaitFor(() =>
    len(t.Sent('textDocument/diagnostic')) > first),
    'typing should ask')
enddef

def g:Test_a_report_is_asked_for_once_the_server_registers_for_it()
  const REPORT = {
    range: {start: {line: 0, character: 4}, end: {line: 0, character: 7}},
    severity: 1,
    message: 'a fault',
  }
  const REG = {
    id: 'd1',
    method: 'textDocument/diagnostic',
    registerOptions: {identifier: 'late', interFileDependencies: false,
      workspaceDiagnostics: false},
  }
  # Nothing at startup: what the server offers arrives while it answers a
  # hover, the way pyright waits until it has read the settings.
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    replies: {'textDocument/hover': {contents: 'something'},
      'textDocument/diagnostic':
        {kind: 'full', resultId: '1', items: [REPORT]}},
    ask: {'textDocument/hover': [{id: 'reg',
      method: 'client/registerCapability',
      params: {registrations: [REG]}}]},
  }, ['int one;']))

  setline(1, 'int two;')
  doautocmd TextChanged
  sleep 500m
  assert_true(t.Sent('textDocument/diagnostic')->empty(),
    'nothing should be asked for before the server registers')

  # The registration itself is what has the buffer asked about: waiting for
  # the next change would leave a file just opened with nothing on it.
  LspHover
  assert_true(t.WaitFor(() =>
    !t.Sent('textDocument/diagnostic')->empty()),
  'a report should be asked for once the registration arrives')
  assert_equal('late', t.Sent('textDocument/diagnostic')[0].params.identifier)
  assert_true(t.WaitFor(() => !prop_list(1)->empty()),
    'the report should be shown')
enddef

def g:Test_a_method_registered_again_is_taken_as_the_later_word()
  # basedpyright registers this once with what it can offer before it has read
  # the settings, and again under another id once it has.
  const FIRST = {
    id: 'd1', method: 'textDocument/diagnostic',
    registerOptions: {identifier: 'early', interFileDependencies: false,
      workspaceDiagnostics: false},
  }
  const SECOND = {
    id: 'd2', method: 'textDocument/diagnostic',
    registerOptions: {identifier: 'late', interFileDependencies: true,
      workspaceDiagnostics: true},
  }
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true, definitionProvider: true}),
    replies: {'textDocument/hover': {contents: 'something'},
      'textDocument/definition': v:null,
      'textDocument/diagnostic': {kind: 'full', resultId: '1', items: []}},
    ask: {
      'textDocument/hover': [{id: 'r1', method: 'client/registerCapability',
        params: {registrations: [FIRST]}}],
      'textDocument/definition': [{id: 'r2',
        method: 'client/registerCapability',
        params: {registrations: [SECOND]}}],
    },
  }, ['int one;']))

  LspHover
  assert_true(t.WaitFor(() =>
    t.Trace()->copy()
    ->filter((_, m) => string(m->get('id', '')) == "'r1'")
    ->len() == 1),
  'the first registration should be answered')
  setline(1, 'int two;')
  doautocmd TextChanged
  assert_true(t.WaitFor(() => !t.Sent('textDocument/diagnostic')->empty()),
    'the first registration should have a report asked for')
  assert_equal('early', t.Sent('textDocument/diagnostic')[0].params.identifier)

  # The second one arrives under an id of its own, and is what counts from
  # then on.
  LspDefinition
  assert_true(t.WaitFor(() =>
    t.Trace()->copy()
    ->filter((_, m) => string(m->get('id', '')) == "'r2'")
    ->len() == 1),
  'the second registration should be answered')
  var asked = len(t.Sent('textDocument/diagnostic'))
  setline(1, 'int three;')
  doautocmd TextChanged
  assert_true(t.WaitFor(() =>
    len(t.Sent('textDocument/diagnostic')) > asked),
  'a report should be asked for again')
  assert_equal('late', t.Sent('textDocument/diagnostic')[-1].params.identifier)
enddef

def g:Test_a_report_is_left_alone_once_the_server_gives_it_up()
  const REG = {
    id: 'd1',
    method: 'textDocument/diagnostic',
    registerOptions: {interFileDependencies: false,
      workspaceDiagnostics: false},
  }
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true, definitionProvider: true}),
    replies: {'textDocument/hover': {contents: 'something'},
      'textDocument/definition': v:null,
      'textDocument/diagnostic': {kind: 'full', resultId: '1', items: []}},
    ask: {
      'textDocument/hover': [{id: 'reg', method: 'client/registerCapability',
        params: {registrations: [REG]}}],
      'textDocument/definition': [{id: 'unreg',
        method: 'client/unregisterCapability',
        params: {unregisterations: [
          {id: 'd1', method: REG.method}]}}],
    },
  }, ['int one;']))

  LspHover
  assert_true(t.WaitFor(() => !t.Sent('textDocument/diagnostic')->empty()),
    'the registration should have it asked for')

  LspDefinition
  assert_true(t.WaitFor(() =>
    t.Trace()->copy()
    ->filter((_, m) => string(m->get('id', '')) == "'unreg'")
    ->len() == 1),
  'the server should have given it up')
  var asked = len(t.Sent('textDocument/diagnostic'))
  setline(1, 'int two;')
  doautocmd TextChanged
  sleep 500m
  assert_equal(asked, len(t.Sent('textDocument/diagnostic')),
    'nothing more should be asked for')
enddef

def g:Test_the_workspace_is_pulled_for_as_long_as_the_server_answers()
  defer execute('cclose')
  g:lsp_client_config = get(g:, 'lsp_client_config', {})
  g:lsp_client_config.workspace_diagnostics = true
  defer execute('unlet g:lsp_client_config.workspace_diagnostics')
  const HEADER = t.SRC->substitute('\.c$', '.h', '')
  defer delete(HEADER)
  writefile(['int two;'], HEADER)
  const THERE = {
    uri: 'file://' .. HEADER,
    kind: 'full',
    resultId: 'b',
    items: [{range: {start: {line: 0, character: 4},
      end: {line: 0, character: 7}},
    severity: 2, source: 'test', message: 'a fault there'}],
  }
  # The report arrives as a part while the request is still open; the answer
  # itself is empty, which is what the protocol asks of a server that streams.
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {identifier: 'test', interFileDependencies: true,
        workspaceDiagnostics: true}}),
    replies: {'workspace/diagnostic': {items: []}},
    ask: {'workspace/diagnostic': [{
      notify: true, before: true, method: '$/progress',
      params: {token: '$partialResultToken', value: {items: [THERE]}},
    }]},
  }, ['int one;']))

  assert_true(t.WaitFor(() => !t.Sent('workspace/diagnostic')->empty()),
    'the workspace should be asked about on its own')
  var sent = t.Sent('workspace/diagnostic')[0].params
  assert_equal('test', sent.identifier)
  assert_equal([], sent.previousResultIds)
  assert_match('^lsp-workspace-diagnostic-\d\+$', sent.partialResultToken)

  # The answer closed the request, so it goes out again; by then the part
  # that came before it has been taken.
  assert_true(t.WaitFor(() => len(t.Sent('workspace/diagnostic')) >= 2),
    'a closed request should be sent again')
  var again = t.Sent('workspace/diagnostic')[1].params
  assert_equal([{uri: 'file://' .. HEADER, value: 'b'}],
    again.previousResultIds)

  LspWorkspaceDiag
  var items = getqflist()->copy()
    ->filter((_, e) => e.text =~ 'a fault there')
  assert_equal(1, len(items))
  assert_equal('W', items[0].type)
  assert_equal(HEADER, fnamemodify(bufname(items[0].bufnr), ':p'))
enddef

def g:Test_the_workspace_is_left_alone_where_the_server_says_no()
  g:lsp_client_config = get(g:, 'lsp_client_config', {})
  g:lsp_client_config.workspace_diagnostics = true
  defer execute('unlet g:lsp_client_config.workspace_diagnostics')
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: false,
        workspaceDiagnostics: false}}),
  }, ['int one;']))

  sleep 300m
  assert_true(t.Sent('workspace/diagnostic')->empty(),
    'nothing should be asked for')
enddef

# A file where no root marker is found is in no project, so the setting does
# not have its workspace read; :LspWorkspaceDiag still asks.
def g:Test_the_workspace_is_left_alone_where_no_root_is_found()
  defer execute('cclose')
  g:lsp_client_config = get(g:, 'lsp_client_config', {})
  g:lsp_client_config.workspace_diagnostics = true
  defer execute('unlet g:lsp_client_config.workspace_diagnostics')
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: false,
        workspaceDiagnostics: true}}),
    replies: {'workspace/diagnostic': {items: []}},
  }, ['int one;'], {rootPatterns: ['Xno-such-marker']}))

  sleep 300m
  assert_true(t.Sent('workspace/diagnostic')->empty(),
    'nothing should be asked for outside a project')
  LspWorkspaceDiag
  assert_true(t.WaitFor(() => !t.Sent('workspace/diagnostic')->empty()),
    'the command should ask')
enddef

# With the setting off the workspace is not asked about when the server
# starts; :LspWorkspaceDiag asks, tells that the server is still reading,
# and the request goes on from then as it does with the setting on.
def g:Test_the_workspace_is_asked_about_by_the_command()
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: false,
        workspaceDiagnostics: true}}),
    replies: {'workspace/diagnostic': {items: []}},
  }, ['int one;']))

  sleep 300m
  assert_true(t.Sent('workspace/diagnostic')->empty(),
    'nothing should be asked for with the setting off')
  assert_match('lsp: reading the workspace so far',
    execute('LspWorkspaceDiag'))
  assert_true(t.WaitFor(() => !t.Sent('workspace/diagnostic')->empty()),
    'the command should ask about the workspace')
  assert_match('^lsp-workspace-work-\d\+$',
    t.Sent('workspace/diagnostic')[0].params.workDoneToken)
  # The answer closed the request; it is made again all the same.
  assert_true(t.WaitFor(() => len(t.Sent('workspace/diagnostic')) >= 2),
    'a closed request should be sent again')
enddef

# What the server tells of how far it has got with the workspace is shown,
# and the list tells that it is not complete yet.
def g:Test_how_far_the_workspace_has_got_is_told()
  const HEADER = t.SRC->substitute('\.c$', '.h', '')
  defer delete(HEADER)
  writefile(['int two;'], HEADER)
  const THERE = {uri: 'file://' .. HEADER, kind: 'full',
    items: [{range: {start: {line: 0, character: 4},
      end: {line: 0, character: 7}},
    severity: 2, source: 'test', message: 'a fault there'}]}
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: true, workspaceDiagnostics: true}}),
    hold: ['workspace/diagnostic'],
    ask: {'workspace/diagnostic': [
      {notify: true, before: true, method: '$/progress',
        params: {token: '$partialResultToken', value: {items: [THERE]}}},
      {notify: true, before: true, method: '$/progress',
        params: {token: '$workDoneToken', value: {kind: 'begin',
          title: 'Reading', percentage: 30}}}]},
  }, ['int one;']))

  LspWorkspaceDiag
  # The list is opened while the server reads, and the window taken.
  wincmd p
  assert_true(t.WaitFor(() => ProgressShown()
      == ['fake: Reading [###-------]  30%']),
    'the progress should be shown: ' .. string(ProgressShown()))
  assert_match('lsp: reading the workspace, 30% so far',
    execute('LspWorkspaceDiag'))
  assert_equal(1, getqflist()->filter((_, e) => e.text =~ 'a fault there')
    ->len())
  cclose
enddef

# The end of reading the workspace is told when nothing was reported.
def g:Test_the_end_of_reading_the_workspace_is_told_when_nothing_came()
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: false, workspaceDiagnostics: true}}),
    hold: ['workspace/diagnostic'],
    ask: {'workspace/diagnostic': [
      {notify: true, before: true, method: '$/progress',
        params: {token: '$workDoneToken', value: {kind: 'begin',
          title: 'Reading'}}},
      {notify: true, before: true, method: '$/progress',
        params: {token: '$workDoneToken', value: {kind: 'end'}}}]},
  }, ['int one;']))

  messages clear
  assert_match('lsp: reading the workspace so far',
    execute('LspWorkspaceDiag'))
  assert_true(t.WaitFor(() => execute('messages')
      =~ 'lsp: the server has reported nothing for the workspace'),
    'the end should be told: ' .. execute('messages'))
  assert_equal([], getqflist())
  cclose
enddef

def g:Test_a_watched_file_being_written_is_reported()
  defer popup_clear()
  const HEADER = t.SRC->substitute('\.c$', '.h', '')
  defer delete(HEADER)
  const WATCH = {
    id: 'w1',
    method: 'workspace/didChangeWatchedFiles',
    registerOptions: {watchers: [{globPattern: '**/*.h'}]},
  }
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true, definitionProvider: true}),
    replies: {'textDocument/hover': {contents: 'something'},
      'textDocument/definition': v:null},
    # The server asks for the watch while answering a hover, and gives it up
    # again while answering a definition.
    ask: {
      'textDocument/hover': [{id: 'reg', method: 'client/registerCapability',
        params: {registrations: [WATCH]}}],
      'textDocument/definition': [{id: 'unreg',
        method: 'client/unregisterCapability',
        params: {unregisterations: [
          {id: 'w1', method: WATCH.method}]}}],
    },
  }, ['int one;']))

  LspHover
  assert_true(t.WaitFor(() =>
    t.Trace()->copy()
    ->filter((_, m) => string(m->get('id', '')) == "'reg'")
    ->len() == 1),
  'the registration should be answered')

  # This one is not watched, so writing it reports nothing.
  write
  execute 'edit ' .. fnameescape(HEADER)
  setline(1, '// a header')
  write
  assert_true(t.WaitFor(() =>
    !t.Sent('workspace/didChangeWatchedFiles')->empty()),
  'writing a watched file should be reported')
  var sent = t.Sent('workspace/didChangeWatchedFiles')
  assert_equal(1, len(sent), 'only the watched one should be reported')
  assert_match('Xsrc\.h$', sent[0].params.changes[0].uri)
  assert_equal(1, sent[0].params.changes[0].type, 'the file was created')

  # Once the watch is given up there is nothing left to report.
  LspDefinition
  assert_true(t.WaitFor(() => !t.Sent('textDocument/definition')->empty()),
    'the server should be asked')
  sleep 100m
  write
  sleep 100m
  assert_equal(1, len(t.Sent('workspace/didChangeWatchedFiles')),
    'a watch that was given up should report nothing')
enddef

def g:Test_folds_come_from_the_server()
  defer execute('unlet! g:lsp_client_config.folding')
  const RANGES = [
    {startLine: 0, endLine: 4},
    {startLine: 1, endLine: 2},
  ]
  assert_true(t.StartServer({
    capabilities: Offering({foldingRangeProvider: true}),
    replies: {'textDocument/foldingRange': RANGES},
  }, ['one', 'two', 'three', 'four', 'five']))

  # Off to start with: the buffer keeps whatever folding it had.
  assert_equal('manual', &foldmethod)

  LspFolding
  assert_true(t.WaitFor(() => &foldmethod == 'expr'),
    'folding should be handed over')
  assert_equal('lsp#FoldExpr(v:lnum)', &foldexpr)
  # The inner range sits inside the outer one, so those lines are deeper.
  # A line a range starts on carries ">".
  assert_equal(['>1', '>2', '2', '1', '1'],
    range(1, 5)->mapnew((_, l) => lsp#FoldExpr(l)))

  # The folds close, so that what turning them off leaves behind shows.
  normal! zM
  assert_equal(1, foldclosed(2))

  LspFolding
  assert_equal('manual', &foldmethod, 'what was there should come back')
  assert_false(g:lsp_client_config.folding)
  # Vim keeps the folds when the method goes over to "manual"; the ones the
  # server gave must not be among them.
  assert_equal(0, foldlevel(2))
  assert_equal(-1, foldclosed(2))
enddef

# Two ranges that meet are two folds: an "if" block right after another one
# would otherwise be folded away with it.
def g:Test_folds_that_meet_stay_apart()
  defer execute('unlet! g:lsp_client_config.folding')
  assert_true(t.StartServer({
    capabilities: Offering({foldingRangeProvider: true}),
    replies: {'textDocument/foldingRange': [
      {startLine: 0, endLine: 2},
      {startLine: 3, endLine: 5},
    ]},
  }, ['if a', '  x', 'endif', 'if b', '  y', 'endif']))

  LspFolding
  assert_true(t.WaitFor(() => lsp#FoldExpr(4) == '>1'),
    'the ranges should be in')
  normal! zM
  assert_equal([1, 3], [foldclosed(1), foldclosedend(1)])
  assert_equal([4, 6], [foldclosed(4), foldclosedend(4)])
enddef

def g:Test_who_calls_this()
  const ITEM = {name: 'callee', kind: 12, uri: 'file://' .. t.SRC,
    range: {start: {line: 0, character: 0},
      end: {line: 0, character: 6}},
    selectionRange: {start: {line: 0, character: 0},
      end: {line: 0, character: 6}}}
  const CALLS = [{
    from: {name: 'caller', kind: 12, uri: 'file://' .. t.SRC,
      range: {start: {line: 2, character: 0},
        end: {line: 2, character: 6}},
      selectionRange: {start: {line: 2, character: 0},
        end: {line: 2, character: 6}}},
    fromRanges: [{start: {line: 2, character: 4},
      end: {line: 2, character: 10}}],
  }]
  assert_true(t.StartServer({
    capabilities: Offering({callHierarchyProvider: true}),
    replies: {'textDocument/prepareCallHierarchy': [ITEM],
      'callHierarchy/incomingCalls': CALLS},
  }, ['callee();', '', '    callee();']))

  cursor(1, 1)
  LspIncomingCalls
  assert_true(t.WaitFor(() => len(getqflist()) == 1),
    'the call should be listed')
  var item = getqflist()[0]
  # The place the call is written, named after the function it sits in.
  assert_equal([3, 5, '[Function] caller'],
    [item.lnum, item.col, item.text])
  cclose

  # What was asked about is what prepare answered with.
  var sent = t.Sent('callHierarchy/incomingCalls')[0].params
  assert_equal('callee', sent.item.name)
enddef

def g:Test_what_this_calls()
  const ITEM = {name: 'caller', kind: 12, uri: 'file://' .. t.SRC,
    range: {start: {line: 0, character: 0},
      end: {line: 0, character: 6}},
    selectionRange: {start: {line: 0, character: 0},
      end: {line: 0, character: 6}}}
  const CALLS = [{
    to: {name: 'callee', kind: 12, uri: 'file:///elsewhere.c',
      range: {start: {line: 9, character: 0},
        end: {line: 9, character: 6}},
      selectionRange: {start: {line: 9, character: 0},
        end: {line: 9, character: 6}}},
    fromRanges: [{start: {line: 1, character: 4},
      end: {line: 1, character: 10}}],
  }]
  assert_true(t.StartServer({
    capabilities: Offering({callHierarchyProvider: true}),
    replies: {'textDocument/prepareCallHierarchy': [ITEM],
      'callHierarchy/outgoingCalls': CALLS},
  }, ['caller();', '    callee();']))

  cursor(1, 1)
  LspOutgoingCalls
  assert_true(t.WaitFor(() => len(getqflist()) == 1))
  var item = getqflist()[0]
  # An outgoing call is written here, whatever file the callee lives in.
  assert_equal([2, 5, '[Function] callee'],
    [item.lnum, item.col, item.text])
  assert_match('Xsrc\.c$', bufname(item.bufnr))
  cclose
enddef

def g:Test_what_a_type_is_derived_from()
  const ITEM = {name: 'Derived', kind: 23, uri: 'file://' .. t.SRC,
    range: {start: {line: 2, character: 0},
      end: {line: 2, character: 7}},
    selectionRange: {start: {line: 2, character: 7},
      end: {line: 2, character: 14}}}
  const SUPER = [{name: 'Middle', kind: 23, uri: 'file://' .. t.SRC,
    range: {start: {line: 1, character: 0},
      end: {line: 1, character: 40}},
    selectionRange: {start: {line: 1, character: 7},
      end: {line: 1, character: 13}}}]
  assert_true(t.StartServer({
    capabilities: Offering({typeHierarchyProvider: true}),
    replies: {'textDocument/prepareTypeHierarchy': [ITEM],
      'typeHierarchy/supertypes': SUPER},
  }, ['struct Base {};', 'struct Middle : Base {};',
    'struct Derived : Middle {};']))

  cursor(3, 8)
  LspSuperTypes
  assert_true(t.WaitFor(() => len(getqflist()) == 1),
    'the type above should be listed')
  var item = getqflist()[0]
  # The name is where one wants to land, not the start of the line.
  assert_equal([2, 8, '[Struct] Middle'], [item.lnum, item.col, item.text])
  cclose

  # What was asked about is what prepare answered with.
  var sent = t.Sent('typeHierarchy/supertypes')[0].params
  assert_equal('Derived', sent.item.name)
enddef

def g:Test_a_part_the_server_turns_down()
  # A server can offer something and still turn down a part of it, as clangd
  # does with outgoing calls.  That should not read like a fault here.
  const ITEM = {name: 'f', kind: 12, uri: 'file://' .. t.SRC,
    range: {start: {line: 0, character: 0},
      end: {line: 0, character: 1}},
    selectionRange: {start: {line: 0, character: 0},
      end: {line: 0, character: 1}}}
  assert_true(t.StartServer({
    capabilities: Offering({callHierarchyProvider: true}),
    replies: {'textDocument/prepareCallHierarchy': [ITEM]},
    errors: {'callHierarchy/outgoingCalls':
      {code: -32601, message: 'method not found'}},
  }, ['f();']))

  cursor(1, 1)
  LspOutgoingCalls
  assert_true(t.WaitFor(() =>
    execute('messages') =~ 'does not answer'),
  'the turn-down should be reported')
  assert_match('the server does not answer callHierarchy/outgoingCalls',
    execute('messages'))
enddef

def g:Test_the_format_a_hover_is_asked_for()
  assert_true(t.StartServer({capabilities: Offering({})}, ['int x;']))
  var caps = t.Sent('initialize')[0].params.capabilities
  assert_equal(['plaintext', 'markdown'],
    caps.textDocument.hover.contentFormat)

  t.StopServer()
  g:lsp_client_config.hover_format = 'markdown'
  defer execute('unlet g:lsp_client_config.hover_format')
  assert_true(t.StartServer({capabilities: Offering({})}, ['int x;']))
  caps = t.Sent('initialize')[0].params.capabilities
  # Both are named either way, only the order turns around.
  assert_equal(['markdown', 'plaintext'],
    caps.textDocument.hover.contentFormat)
enddef

def g:Test_a_hover_is_drawn_in_the_filetype_the_server_named()
  defer popup_clear()
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    sequence: {'textDocument/hover': [
      {contents: {kind: 'markdown', value: '# heading'}},
      {contents: {language: 'c', value: 'int x;'}},
      {contents: {language: 'not a filetype', value: 'x'}},
      {contents: {kind: 'plaintext', value: 'x'}},
    ]},
  }, ['int x;']))

  def Filetype(): string
    return popup_list()->empty()
      ? ''
      : getbufvar(winbufnr(popup_list()[0]), '&filetype')
  enddef

  LspHover
  assert_true(t.WaitFor(() => Filetype() == 'markdown'),
    'a MarkupContent that names markdown')
  popup_clear()

  LspHover
  assert_true(t.WaitFor(() => Filetype() == 'c'),
    'the language of a MarkedString')
  popup_clear()

  # A server names the filetype, so what is not one is turned down.
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()))
  assert_equal('', Filetype())
  popup_clear()

  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()))
  assert_equal('', Filetype())
enddef

# The events are what a buffer-local setting hangs off, so each has to reach
# the buffer it is about.
def g:Test_the_events_a_buffer_gaining_and_losing_a_server_fires()
  g:seen = []
  augroup lsp_test_events
    autocmd!
    autocmd User LspAttached add(g:seen, ['attached', bufnr('%')])
    autocmd User LspDetached add(g:seen, ['detached', bufnr('%')])
  augroup END
  defer execute('autocmd! lsp_test_events')
  defer execute('unlet g:seen')

  assert_true(t.StartServer({capabilities: SYNC}, ['int x;']))
  var bufnr = bufnr('%')
  assert_equal([['attached', bufnr]], g:seen)

  # A server stopped by hand lets go of its buffers, which are still there.
  t.StopServer()
  assert_equal([['attached', bufnr], ['detached', bufnr]], g:seen)
  assert_equal('', getbufvar(bufnr, 'lsp_client_key'))
  assert_equal(0, getbufvar(bufnr, 'lsp_listener'))

  g:seen = []
  assert_true(t.StartServer({capabilities: SYNC}, ['int x;']))
  var again = bufnr('%')
  assert_equal([['attached', again]], g:seen)
  execute 'bwipe!' again
  assert_equal([['attached', again], ['detached', again]], g:seen)
enddef

# The events for a buffer taken on while the server starts come once it is
# up, when the buffer may be shown only in another tab page or nowhere.
def g:Test_the_events_reach_a_buffer_that_is_not_in_the_current_window()
  g:seen = []
  augroup lsp_test_events
    autocmd!
    autocmd User LspAttached add(g:seen, ['attached', bufnr('%')])
    autocmd User LspDetached add(g:seen, ['detached', bufnr('%')])
  augroup END
  defer execute('autocmd! lsp_test_events')
  defer execute('unlet g:seen')
  defer execute('tabonly!')
  defer execute('set ' .. (&hidden ? '' : 'no') .. 'hidden')
  set hidden

  const OTHER = t.SRC->substitute('\.c$', '_tab.c', '')
  const HIDDEN = t.SRC->substitute('\.c$', '_hidden.c', '')
  const UNSEEN = t.SRC->substitute('\.c$', '_unseen.c', '')
  for file in [OTHER, HIDDEN, UNSEEN]
    writefile(['int x;'], file)
  endfor
  defer delete(OTHER)
  defer delete(HIDDEN)
  defer delete(UNSEEN)
  const SCENARIO = t.SRC->substitute('\.c$', '_scenario.json', '')
  const TRACE = t.SRC->substitute('\.c$', '_trace.jsonl', '')
  writefile([json_encode({capabilities: SYNC})], SCENARIO)
  defer delete(SCENARIO)
  defer delete(TRACE)

  var saved = get(g:, 'lsp_server_list', [])
  defer execute('g:lsp_server_list = ' .. string(saved))
  g:lsp_server_list = [{filetypes: ['c'], name: 'fake',
    cmd: t.CMD + [SCENARIO, TRACE], rootPatterns: ['.git']}]
  writefile(['int x;'], t.SRC)
  execute 'edit! ' .. fnameescape(t.SRC)
  setfiletype c
  var first = bufnr('%')
  var hidden = bufadd(HIDDEN)
  bufload(hidden)
  setbufvar(hidden, '&filetype', 'c')
  var unseen = bufadd(UNSEEN)
  bufload(unseen)
  setbufvar(unseen, '&filetype', 'c')
  execute 'tabedit ' .. fnameescape(OTHER)
  setfiletype c
  var other = bufnr('%')
  assert_equal([], g:seen, 'nothing before the server is up')

  assert_true(t.WaitFor(() => execute('LspStatus') =~ 'ready', 30000))
  assert_equal([['attached', first], ['attached', other]], g:seen)

  # A hidden buffer gets LspAttached when a window first shows it.
  g:seen = []
  execute 'buffer' hidden
  assert_equal([['attached', hidden]], g:seen)
  execute 'buffer' other
  execute 'buffer' hidden
  assert_equal([['attached', hidden]], g:seen, 'and only then')

  # No LspDetached for a buffer that never got LspAttached.
  g:seen = []
  execute 'bwipe!' unseen
  assert_equal([], g:seen)

  # LspDetached reaches the buffer in the other tab page, not a hidden one.
  LspStop
  assert_equal(sort([['detached', first], ['detached', hidden]]),
    g:seen->sort())
enddef

# b:lsp_diag_count follows the reports, the status line is drawn again with
# it, and LspDiagChanged tells of each change; the variable goes with the
# server.
def g:Test_the_diagnostic_count_follows_the_reports()
  g:changed = 0
  augroup lsp_test_events
    autocmd!
    autocmd User LspDiagChanged g:changed += 1
  augroup END
  defer execute('autocmd! lsp_test_events')
  defer execute('unlet g:changed')
  g:drawn = []
  def g:DrawnErrors(): string
    g:drawn->add(get(b:, 'lsp_diag_count', {})->get('error', -1))
    return ''
  enddef
  set laststatus=2 statusline=%!g:DrawnErrors()
  defer execute('set laststatus& statusline&')
  defer execute('delfunction g:DrawnErrors')
  defer execute('unlet g:drawn')
  var warning = ErrorAt(1, 'unused')
  warning.severity = 2
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC,
        diagnostics: [ErrorAt(0, 'one'), ErrorAt(1, 'two'), warning]}}],
    ask: {'textDocument/didChange': [{notify: true,
      method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: []}}]},
  }, ['int one;', 'int two;']))
  assert_true(t.WaitFor(() => exists('b:lsp_diag_count')),
    'the count should be set')
  assert_equal([{error: 2, warning: 1, info: 0, hint: 0}, 1, 2],
    [b:lsp_diag_count, g:changed, g:drawn[-1]])

  setline(1, 'int three;')
  listener_flush()
  assert_true(t.WaitFor(() => g:changed == 2), 'the event should come')
  assert_equal([{error: 0, warning: 0, info: 0, hint: 0}, 0],
    [b:lsp_diag_count, g:drawn[-1]])

  LspStop
  assert_equal([0, 3], [exists('b:lsp_diag_count'), g:changed])
enddef

# A buffer no window shows gets the count of what the server reports on it,
# and LspDiagChanged once a window shows it: when it is shown, or when it gets
# its server after that.
def g:Test_the_diagnostic_count_of_a_buffer_not_shown()
  g:seen = []
  augroup lsp_test_events
    autocmd!
    autocmd User LspAttached add(g:seen, ['attached', bufnr('%')])
    autocmd User LspDiagChanged add(g:seen, ['changed', bufnr('%')])
  augroup END
  defer execute('autocmd! lsp_test_events')
  defer execute('unlet g:seen')
  const SHOWN = t.SRC->substitute('\.c$', '_shown.c', '')
  const LATER = t.SRC->substitute('\.c$', '_later.c', '')
  var bufnrs: list<number> = []
  for file in [SHOWN, LATER]
    writefile(['int x;'], file)
    defer delete(file)
    bufnrs->add(bufadd(file))
    defer execute('bwipe! ' .. bufnrs[-1])
  endfor
  var [shown, later] = bufnrs

  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [SHOWN, LATER]->mapnew((_, file) => ({
      method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. file, diagnostics: [ErrorAt(0, 'there')]}})),
  }, ['int one;']))
  assert_true(t.WaitFor(() =>
    !getbufvar(later, 'lsp_diag_count', {})->empty()),
    'the count should be set')
  assert_equal([0, {error: 1, warning: 0, info: 0, hint: 0}],
    [bufloaded(shown), getbufvar(shown, 'lsp_diag_count')])
  assert_equal([['attached', bufnr('%')]], g:seen)

  g:seen = []
  execute 'buffer' shown
  assert_equal([['attached', shown], ['changed', shown]], g:seen)

  g:seen = []
  execute 'noautocmd buffer' later
  setfiletype c
  assert_equal([['attached', later], ['changed', later]], g:seen)
enddef

def g:Test_the_character_references_in_a_hover()
  defer popup_clear()
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    sequence: {'textDocument/hover': [
      {contents: {kind: 'markdown',
        value: 'a&nbsp;b &lt;T&gt; &quot;q&quot; &amp;amp; &#39;'
          .. ' &#x41; &unknown; &42;'}},
      {contents: {kind: 'plaintext', value: 'a&nbsp;b'}},
      {contents: {language: 'c', value: 'a&nbsp;b'}},
      {contents: 'a&nbsp;b'},
    ]},
  }, ['int x;']))

  def Text(): string
    return popup_list()->empty()
      ? ''
      : getbufline(winbufnr(popup_list()[0]), 1)->get(0, '')
  enddef

  # What is left out of the table, and a number that is none, stay as they are.
  LspHover
  assert_true(t.WaitFor(() =>
    Text() == 'a b <T> "q" &amp; '' A &unknown; &42;'),
  'the references markdown is written with')
  popup_clear()

  # Plaintext and code are the characters they hold.
  LspHover
  assert_true(t.WaitFor(() => Text() == 'a&nbsp;b'), 'plaintext is left alone')
  popup_clear()

  LspHover
  assert_true(t.WaitFor(() => Text() == 'a&nbsp;b'), 'code is left alone')
  popup_clear()

  # A MarkedString that is a plain string is markdown.
  LspHover
  assert_true(t.WaitFor(() => Text() == 'a b'), 'a string of its own')
enddef

# More in the popup than fits, so that there is something to scroll to.
def g:Test_the_hover_popup_scrolls_from_the_keyboard()
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    replies: {'textDocument/hover': {contents:
      range(1, 200)->mapnew((_, n) => printf('line %d', n))->join("\n")}},
  }, ['int x;']))
  defer popup_clear()

  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the server should answer with a popup')
  var id = popup_list()[0]
  var height = popup_getpos(id).core_height
  assert_true(height > 2, 'the popup should be taller than a page step')
  assert_equal(1, popup_getpos(id).firstline)

  # The letter keys are fed unsimplified, so that Shift is kept.
  feedkeys("\<C-S-Down>", 'xt')
  assert_equal(2, popup_getpos(id).firstline, 'a line down')
  feedkeys("\<*C-S-N>", 'xt')
  assert_equal(3, popup_getpos(id).firstline, 'a line down with CTRL-SHIFT-N')
  feedkeys("\<C-S-Up>", 'xt')
  assert_equal(2, popup_getpos(id).firstline, 'a line back up')
  feedkeys("\<*C-S-P>", 'xt')
  assert_equal(1, popup_getpos(id).firstline, 'a line up with CTRL-SHIFT-P')

  # A page is a windowful less the two lines that carry over.
  feedkeys("\<C-S-PageDown>", 'xt')
  assert_equal(height - 1, popup_getpos(id).firstline, 'a page down')
  feedkeys("\<C-S-PageUp>", 'xt')
  assert_equal(1, popup_getpos(id).firstline, 'a page back up')

  # The cursor stays where it is, so the popup stays up.
  assert_equal(1, line('.'))
  assert_false(popup_getpos(id)->empty(), 'the popup should still be there')
enddef

# A key the popup does not take stays Vim's own while the popup is up.
def g:Test_the_hover_popup_leaves_other_keys_alone()
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    replies: {'textDocument/hover': {contents: 'x'}},
  }, ['int x;']->repeat(200)))
  defer popup_clear()

  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the server should answer with a popup')

  var first = line('w0')
  feedkeys("\<C-F>", 'xt')
  assert_true(line('w0') > first, 'CTRL-F should still scroll the window')

  # A plain CTRL-N is not CTRL-SHIFT-N: it moves the cursor.
  popup_clear()
  cursor(1, 1)
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()))
  feedkeys("\<C-N>", 'xt')
  assert_equal(2, line('.'), 'CTRL-N should still move the cursor')
enddef

# Asking again where the cursor has moved to, before the popup that is up has
# been closed by the move.
def g:Test_a_hover_popup_makes_way_for_the_next_one()
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    replies: {'textDocument/hover': {contents: 'x'}},
  }, ['int x;']->repeat(20)))
  defer popup_clear()

  cursor(1, 1)
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()))
  var first = popup_list()[0]

  cursor(5, 1)
  LspHover
  assert_true(t.WaitFor(() =>
    popup_list()->len() == 1 && popup_list()[0] != first),
  'the popup that was up should have made way for the new one')
enddef

# A mode is entered where the cursor stands, so what closes the popup on a
# move does not reach it.
def g:Test_a_hover_popup_closes_on_the_way_into_another_mode()
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    replies: {'textDocument/hover': {contents: 'x'}},
  }, ['int x;']))
  defer popup_clear()

  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()))
  feedkeys("i\<Esc>", 'xt')
  assert_true(popup_list()->empty(), 'Insert mode should close it')

  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()))
  feedkeys("V\<Esc>", 'xt')
  assert_true(popup_list()->empty(), 'Visual mode should close it')

  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()))
  feedkeys("\<Esc>", 'xt')
  assert_true(popup_list()->empty(), '<Esc> should close it where it stands')

  # While the command line is up, nothing else would redraw what it was over.
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()))
  redraw
  var pos = popup_getpos(popup_list()[0])
  assert_equal('x', screenstring(pos.core_line, pos.core_col))
  g:seen = ''
  g:Seen = () => {
    g:seen = screenstring(pos.core_line, pos.core_col)
  }
  defer execute('unlet g:seen g:Seen')
  augroup lsp_test_cmdline
    autocmd!
    autocmd ModeChanged * ++once g:Seen()
  augroup END
  defer execute('autocmd! lsp_test_cmdline')

  feedkeys(":\<Esc>", 'xt')
  assert_true(popup_list()->empty(), 'the command line should close it')
  assert_notequal('x', g:seen, 'and take it off the screen')

  # A split does not move the cursor either.
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()))
  split
  defer execute('close')
  assert_true(popup_list()->empty(), 'a split should close it')
enddef

# "ascii" rather than a box-drawing style, so that what is drawn does not
# turn on 'encoding' and 'ambiwidth'.
def g:Test_a_popup_is_drawn_the_way_it_was_asked_for()
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    replies: {'textDocument/hover': {contents: 'x'}},
  }, ['int x;']))
  defer popup_clear()

  g:lsp_client_config.hover_popup = {
    opt: 'border:ascii,opacity:80',
    highlights: 'PopupBorder:ErrorMsg',
  }
  defer execute('unlet g:lsp_client_config.hover_popup')

  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the server should answer with a popup')
  var opts = popup_getoptions(popup_list()[0])
  assert_equal(['-', '|', '-', '|', '+', '+', '+', '+'], opts.borderchars)
  assert_equal(80, opts.opacity)
  assert_equal('PopupBorder:ErrorMsg', opts.highlights)
enddef

# A popup nothing was named for takes the border 'pumopt' names, and keeps
# the one it has always had where 'pumopt' names none.
def g:Test_a_popup_with_nothing_said_follows_pumopt()
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    replies: {'textDocument/hover': {contents: 'x'}},
  }, ['int x;']))
  defer popup_clear()
  defer execute('set pumopt=')

  set pumopt=border:ascii
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the server should answer with a popup')
  assert_equal(['-', '|', '-', '|', '+', '+', '+', '+'],
    popup_getoptions(popup_list()[0]).borderchars)

  popup_clear()
  set pumopt=
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'and answer a second time')
  var opts = popup_getoptions(popup_list()[0])
  assert_true(opts->has_key('border'),
    'the border it has always had, where "pumopt" names none')
  assert_false(opts->has_key('borderchars'),
    'and the characters Vim draws a border with')

  # Only naming none takes it away.
  popup_clear()
  g:lsp_client_config.hover_popup = {opt: ''}
  defer execute('unlet g:lsp_client_config.hover_popup')
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'and answer a third time')
  assert_false(popup_getoptions(popup_list()[0])->has_key('border'),
    'no border where the popup was asked for without one')
enddef

def g:Test_a_popup_asked_for_in_a_way_that_cannot_be_read()
  # Reported as the buffer is taken on, without waiting for the popup itself.
  g:lsp_client_config.signature_popup = {opt: 'popup:round'}
  messages clear
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    replies: {'textDocument/hover': {contents: 'x'}},
  }, ['int x;']))
  defer popup_clear()
  assert_match('g:lsp_client_config.signature_popup: cannot read "popup:round"',
    execute('messages'))
  # And kept, since what a server reports as it starts washes it away.
  assert_match('g:lsp_client_config.signature_popup: cannot read "popup:round"',
    execute('LspStatus'))
  # :LspConfigCheck comes out the same however often it is asked.
  for _ in [1, 2]
    assert_match('g:lsp_client_config.signature_popup: cannot read "popup:round"',
      execute('LspConfigCheck'))
  endfor
  unlet g:lsp_client_config.signature_popup
  assert_match('the configuration is good', execute('LspConfigCheck'))

  # The whole of what is configured, not the popups alone.
  var saved = g:lsp_server_list
  defer execute('g:lsp_server_list = ' .. string(saved))
  g:lsp_client_config.hilight_delay = 100
  defer execute('unlet g:lsp_client_config.hilight_delay')
  g:lsp_client_config.omnifunc = 'yes'
  defer execute('g:lsp_client_config.omnifunc = true')
  g:lsp_server_list = [{filetypes: [], name: 1}]
  var text = execute('LspConfigCheck')
  assert_match('has no such key as "hilight_delay"', text)
  assert_match('"omnifunc" takes true or false', text)
  assert_match('g:lsp_server_list\[0\]: has no "cmd"', text)
  assert_match('g:lsp_server_list\[0\]: "name" takes a String', text)
  assert_match('g:lsp_server_list\[0\]: "filetypes" is empty', text)

  # "popup:" is no key of 'pumopt' and "height:" is one a popup has no use
  # for; both are reported, and the rest of the string is read all the same.
  messages clear
  g:lsp_client_config.hover_popup = {opt: 'popup:round,height:9,opacity:60'}
  defer execute('unlet! g:lsp_client_config.hover_popup')
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the server should answer with a popup')
  assert_match('cannot read "popup:round"', execute('messages'))
  assert_match('"height:9" is for the completion menu alone',
    execute('messages'))
  assert_equal(60, popup_getoptions(popup_list()[0]).opacity)

  # The same keys in 'pumopt' are the menu's own, so borrowing them reports
  # nothing.
  popup_clear()
  unlet g:lsp_client_config.hover_popup
  messages clear
  set pumopt=height:9,margin,border:ascii
  defer execute('set pumopt=')
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'and answer a second time')
  assert_notmatch('height', execute('messages'))
  assert_notmatch('margin', execute('messages'))
enddef

def g:Test_hover_needs_the_server_to_offer_it()
  assert_true(t.StartServer({capabilities: SYNC}, ['int x;']))

  LspHover
  sleep 100m
  assert_true(t.Sent('textDocument/hover')->empty(),
    'nothing should be asked of a server that cannot answer')
  assert_match('no server here offers hover', execute('messages'))
enddef

# Two servers named for the same 'filetype' both hold the buffer: a server
# answers from the copy it was given, so each of them is told about the text.
def g:Test_every_server_named_for_a_filetype_holds_the_buffer()
  assert_true(t.StartServers([
    {scenario: {capabilities: SYNC}},
    {scenario: {capabilities: SYNC}},
  ], ['int one;']))

  # Being ready is the answer to "initialize"; the buffer goes out right
  # after it, so this waits rather than reads the trace as it stands.
  for i in [0, 1]
    assert_true(t.WaitFor(() =>
      len(t.SentTo(i, 'textDocument/didOpen')) == 1),
      printf('server %d should have been told the buffer is open', i))
  endfor

  setline(1, 'int two;')
  listener_flush()
  for i in [0, 1]
    assert_true(t.WaitFor(() =>
      !t.SentTo(i, 'textDocument/didChange')->empty()),
      printf('server %d should have been told about the change', i))
  endfor
enddef

# What each of them is asked: the first one that offers it, so a server that
# does a few things is named before the general purpose one.
def g:Test_the_first_server_offering_something_answers_for_it()
  assert_true(t.StartServers([
    {scenario: {
      capabilities: Offering({documentFormattingProvider: true}),
      replies: {'textDocument/formatting': []},
    }},
    {scenario: {
      capabilities: Offering({documentFormattingProvider: true,
        hoverProvider: true}),
      replies: {'textDocument/hover': {contents: 'from the second'}},
    }},
  ], ['int one;']))

  # Both offer formatting, so the one named first has it.
  LspFormat
  assert_true(t.WaitFor(() =>
    !t.SentTo(0, 'textDocument/formatting')->empty()),
    'the first server should be the one formatting')
  assert_equal([], t.SentTo(1, 'textDocument/formatting'))

  # Only the second offers hover, so it is asked although it is not first.
  LspHover
  assert_true(t.WaitFor(() => !t.SentTo(1, 'textDocument/hover')->empty()),
    'the second server should be the one answering a hover')
  assert_equal([], t.SentTo(0, 'textDocument/hover'))
  popup_clear()
enddef

# Reports are the exception: what one server found does not replace what the
# other found, both are shown.
def g:Test_what_every_server_reports_is_shown_together()
  var FIRST = {
    range: {start: {line: 0, character: 4}, end: {line: 0, character: 7}},
    severity: 1,
    message: 'the first server found this',
  }
  var SECOND = {
    range: {start: {line: 1, character: 4}, end: {line: 1, character: 7}},
    severity: 2,
    message: 'the second server found this',
  }
  assert_true(t.StartServers([
    {scenario: {capabilities: SYNC, notify: [{
      method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [FIRST]}}]}},
    {scenario: {capabilities: SYNC, notify: [{
      method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [SECOND]}}]}},
  ], ['int one;', 'int two;']))

  assert_true(t.WaitFor(() =>
    len(prop_list(1)) == 1 && len(prop_list(2)) == 1),
    'both reports should be drawn')
  assert_equal('LspDiagErrorText', prop_list(1)[0].type)
  assert_equal('LspDiagWarningText', prop_list(2)[0].type)

  # And both are in the list, whoever reported them.
  LspDiag
  var items = getqflist()
  assert_equal(2, len(items))
  assert_equal(['the first server found this', 'the second server found this'],
    items->mapnew((_, item) => item.text->substitute('^\[.\{-}\] ', '', '')))
  cclose
enddef

# A new report puts the marks again only on the lines where they change.
def g:Test_a_new_report_changes_only_the_lines_it_changes()
  def Report(line: number, from: number, to: number): dict<any>
    return {
      range: {start: {line: line, character: from},
        end: {line: line, character: to}},
      severity: 4,
      message: 'reported',
    }
  enddef
  assert_true(t.StartServer({
    capabilities: Offering({hoverProvider: true}),
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC,
        diagnostics: [Report(0, 4, 7), Report(2, 4, 7)]}}],
    ask: {'textDocument/hover': [{notify: true,
      method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC,
        diagnostics: [Report(0, 4, 7), Report(1, 0, 3)]}}]},
  }, ['int one;', 'int two;', 'int six;']))
  assert_true(t.WaitFor(() =>
    len(prop_list(1)) == 1 && len(prop_list(3)) == 1),
    'the first report should be drawn')

  # The same mark with an ID shows whether line 1 was left alone.
  prop_remove({type: 'LspDiagHintText', all: true}, 1)
  prop_add(1, 5, {length: 3, type: 'LspDiagHintText', id: 7})

  LspHover
  assert_true(t.WaitFor(() => len(prop_list(2)) == 1),
    'the second report should be drawn')
  popup_clear()
  assert_equal([7], prop_list(1)->mapnew((_, p) => p.id))
  assert_equal([[1, 3]], prop_list(2)->mapnew((_, p) => [p.col, p.length]))
  assert_equal([], prop_list(3))
enddef

# "use" names what a server is used for, so a feature it offers can be left to
# the one named after it.
def g:Test_use_hands_a_feature_to_the_next_server()
  assert_true(t.StartServers([
    {scenario: {
      capabilities: Offering({documentFormattingProvider: true,
        hoverProvider: true}),
      replies: {'textDocument/formatting': []},
    },
    server: {use: {hover: false}}},
    {scenario: {
      capabilities: Offering({hoverProvider: true}),
      replies: {'textDocument/hover': {contents: 'from the second'}},
    }},
  ], ['int one;']))

  # The first offers hover but is not used for it, so the second answers.
  LspHover
  assert_true(t.WaitFor(() => !t.SentTo(1, 'textDocument/hover')->empty()),
    'the server that is used for hover should be asked')
  assert_equal([], t.SentTo(0, 'textDocument/hover'))
  popup_clear()

  # What it is still used for is asked of it.
  LspFormat
  assert_true(t.WaitFor(() =>
    !t.SentTo(0, 'textDocument/formatting')->empty()),
    'the first server should still be the one formatting')
enddef

# A server told not to report is left out of what is shown, and goes on
# answering for the rest.
def g:Test_use_leaves_out_what_a_server_reports()
  var REPORT = {
    range: {start: {line: 0, character: 4}, end: {line: 0, character: 7}},
    severity: 1,
    message: 'not to be shown',
  }
  assert_true(t.StartServers([
    {scenario: {capabilities: SYNC, notify: [{
      method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. t.SRC, diagnostics: [REPORT]}}]},
    server: {use: {diagnostics: false}}},
    {scenario: {capabilities: Offering({hoverProvider: true}),
      replies: {'textDocument/hover': {contents: 'x'}}}},
  ], ['int one;']))

  # The hover is the wait: it is answered after the report was turned away.
  LspHover
  assert_true(t.WaitFor(() => !popup_list()->empty()),
    'the second server should answer the hover')
  assert_equal([], prop_list(1))
  popup_clear()
enddef

# What "use" holds is read as the rest of an entry is.
def g:Test_use_is_reported_where_it_cannot_be_read()
  var saved = g:lsp_server_list
  defer execute('g:lsp_server_list = ' .. string(saved))
  g:lsp_server_list = [{filetypes: ['c'], name: 'fake', cmd: ['x'],
    use: {nosuchthing: true, hover: 'yes'}}]
  var text = execute('LspConfigCheck')
  assert_match('"use" names no such feature as "nosuchthing"', text)
  assert_match('"use.hover" takes true or false', text)
enddef

# Which server answers what is asked for with a "!", and left out without it.
def g:Test_the_status_names_what_answers_for_the_buffer()
  g:lsp_client_config.signature_help = false
  defer execute('unlet g:lsp_client_config.signature_help')
  assert_true(t.StartServers([
    {scenario: {capabilities: Offering({documentFormattingProvider: true})}},
    {scenario: {capabilities: Offering({hoverProvider: true,
      signatureHelpProvider: {}})}},
  ], ['int one;']))

  assert_notmatch('current buffer:', execute('LspStatus'))

  var text = execute('LspStatus!')
  assert_match('\n\ncurrent buffer: ' .. escape(fnamemodify(t.SRC, ':~:.'), '\.~')
    .. '\n  feature \+answered by\n', text)
  assert_match('\n  formatting \+fake0\n', text)
  assert_match('\n  hover \+fake1\n', text)
  # A setting that keeps what the server offers from being used is named.
  assert_match('\n  signatureHelp \+fake1  (off: signature_help)$', text)
enddef

# The root of a server is named the way :ls names a file, not in full.
def g:Test_the_status_shortens_the_root()
  assert_true(t.StartServer({capabilities: SYNC}, ['int one;']))

  var line = execute('LspStatus')->split("\n")
    ->filter((_, l) => l =~ '^fake@')->get(0, '')
  var root = fnamemodify(t.SRC, ':h:h')
  assert_equal('fake@' .. fnamemodify(root, ':~:.'), line->matchstr('^\S\+'))
  assert_match('  1 buffer  0 diagnostics$', line)
enddef

# The reports of a server are counted over every buffer, not only this one.
def g:Test_the_status_counts_every_report_of_a_server()
  def Report(line: number): dict<any>
    return {range: {start: {line: line, character: 0},
      end: {line: line, character: 1}}, message: 'fault'}
  enddef
  const OTHER = fnamemodify(t.SRC, ':h') .. '/Xother.c'
  execute 'badd ' .. fnameescape(OTHER)
  assert_true(t.StartServer({
    capabilities: SYNC,
    notify: [
      {method: 'textDocument/publishDiagnostics',
        params: {uri: 'file://' .. t.SRC, diagnostics: [Report(0)]}},
      {method: 'textDocument/publishDiagnostics',
        params: {uri: 'file://' .. OTHER, diagnostics: [Report(0), Report(1)]}},
    ],
  }, ['int one;', 'int two;']))
  assert_true(t.WaitFor(() => execute('LspStatus') =~ ' 3 diagnostics'),
    'the reports on both buffers should be counted')
  execute 'bwipe! ' .. fnameescape(OTHER)
enddef

# A server that went away without being told to is not taken for one that is
# still starting.
def g:Test_the_status_names_a_server_that_exited()
  assert_true(t.StartServer({capabilities: Offering({hoverProvider: true}),
    die: ['textDocument/hover']}, ['int one;']))
  silent! LspHover
  assert_true(t.WaitFor(() => execute('LspStatus') =~ 'exited'),
    'the status should tell the server exited')
  assert_notmatch('starting', execute('LspStatus'))
enddef

# What a server reported on a buffer it never had goes with the server, and
# is not taken for what the next one under the same name reported.
def g:Test_the_reports_of_a_server_go_with_it()
  def Report(line: number): dict<any>
    return {range: {start: {line: line, character: 0},
      end: {line: line, character: 1}}, message: 'fault'}
  enddef
  const OTHER = fnamemodify(t.SRC, ':h') .. '/Xother.c'
  writefile(['int a;', 'int b;'], OTHER)
  defer delete(OTHER)
  const REPORTING = {
    capabilities: Offering({hoverProvider: true}),
    die: ['textDocument/hover'],
    notify: [{method: 'textDocument/publishDiagnostics',
      params: {uri: 'file://' .. OTHER, diagnostics: [Report(0), Report(1)]}}],
  }

  for how in ['LspStop', 'exit']
    execute 'badd ' .. fnameescape(OTHER)
    assert_true(t.StartServer(REPORTING, ['int one;']))
    assert_true(t.WaitFor(() => execute('LspStatus') =~ ' 2 diagnostics'))
    if how == 'LspStop'
      LspStop
    else
      silent! LspHover
      assert_true(t.WaitFor(() => execute('LspStatus') =~ 'exited'))
    endif

    # The next one reports nothing.
    assert_true(t.StartServer({capabilities: SYNC}, ['int one;']))
    assert_match(' 0 diagnostics', execute('LspStatus'), how)
    execute 'buffer ' .. bufnr(OTHER)
    setqflist([], 'f')
    silent! LspDiag
    assert_equal([], getqflist(), how)
    cclose
    # Wiped out while a server runs, so that the buffer coming into the window
    # does not start one that outlives the test.
    execute 'bwipe! ' .. fnameescape(OTHER)
    LspStop
  endfor
enddef

# Another server is started in place of one that went away, with ":LspStart"
# or when the buffer is opened again.
def g:Test_a_server_that_exited_is_started_again()
  def ServerLines(): list<string>
    return execute('LspStatus')->split("\n")->filter((_, l) => l =~ '^fake@')
  enddef
  assert_true(t.StartServer({capabilities: Offering({hoverProvider: true}),
    die: ['textDocument/hover']}, ['int one;']))

  silent! LspHover
  assert_true(t.WaitFor(() => execute('LspStatus') =~ 'exited'))
  LspStart
  assert_true(t.WaitFor(() => execute('LspStatus') =~ 'ready'),
    ':LspStart should start the server again')
  assert_equal(1, len(ServerLines()))
  assert_match('  1 buffer  ', ServerLines()[0])

  silent! LspHover
  assert_true(t.WaitFor(() => execute('LspStatus') =~ 'exited'))
  edit!
  assert_true(t.WaitFor(() => execute('LspStatus') =~ 'ready'),
    'opening the buffer again should start the server again')
  assert_equal(1, len(ServerLines()))
  assert_match('  1 buffer  ', ServerLines()[0])
enddef

def g:Test_the_status_names_the_server_version()
  assert_true(t.StartServer({capabilities: SYNC,
    serverInfo: {name: 'fakels', version: '1.2.3'}}, ['int one;']))
  var line = execute('LspStatus')->split("\n")
    ->filter((_, l) => l =~ '^fake@')->get(0, '')
  assert_match('diagnostics  (fakels 1\.2\.3)$', line)

  LspStop
  assert_true(t.StartServer({capabilities: SYNC,
    serverInfo: {name: 'fakels'}}, ['int one;']))
  line = execute('LspStatus')->split("\n")
    ->filter((_, l) => l =~ '^fake@')->get(0, '')
  assert_match('diagnostics  (fakels)$', line)

  # The name the line starts with is not repeated.
  LspStop
  assert_true(t.StartServer({capabilities: SYNC,
    serverInfo: {name: 'fake', version: '1.2.3'}}, ['int one;']))
  line = execute('LspStatus')->split("\n")
    ->filter((_, l) => l =~ '^fake@')->get(0, '')
  assert_match('diagnostics  (1\.2\.3)$', line)

  LspStop
  assert_true(t.StartServer({capabilities: SYNC,
    serverInfo: {name: 'fake'}}, ['int one;']))
  line = execute('LspStatus')->split("\n")
    ->filter((_, l) => l =~ '^fake@')->get(0, '')
  assert_match('diagnostics$', line)

  # Only the number of a long version, unless asked for with a "!".
  LspStop
  assert_true(t.StartServer({capabilities: SYNC,
    serverInfo: {name: 'fake', version: 'Some fake version 18.1.3 (x86_64)'}},
    ['int one;']))
  line = execute('LspStatus')->split("\n")
    ->filter((_, l) => l =~ '^fake@')->get(0, '')
  assert_match('diagnostics  (18\.1\.3)$', line)
  line = execute('LspStatus!')->split("\n")
    ->filter((_, l) => l =~ '^fake@')->get(0, '')
  assert_match('diagnostics  (Some fake version 18\.1\.3 (x86_64))$', line)
enddef

# The text of the popups that show what a server is busy with.
def ProgressShown(): list<string>
  return popup_list()->mapnew((_, id) => getbufline(winbufnr(id), 1, '$'))
    ->flattennew()->filter((_, l) => l =~ '^fake:')
enddef

# While the server reads the workspace the list is opened as it is, empty
# at first, and filled in when the server is through; a list put in its
# place meanwhile is left alone.
def g:Test_the_workspace_list_is_filled_in_at_the_end()
  const HEADER = t.SRC->substitute('\.c$', '.h', '')
  defer delete(HEADER)
  writefile(['int two;'], HEADER)
  const THERE = {uri: 'file://' .. HEADER, kind: 'full',
    items: [{range: {start: {line: 0, character: 4},
      end: {line: 0, character: 7}},
    severity: 2, source: 'test', message: 'a fault there'}]}
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: true, workspaceDiagnostics: true}}),
    hold: ['workspace/diagnostic'],
    ask: {
      'workspace/diagnostic': [{notify: true, before: true,
        method: '$/progress', params: {token: '$workDoneToken',
          value: {kind: 'begin', title: 'Reading', percentage: 0}}}],
      'textDocument/didChange': [
        {notify: true, method: '$/progress',
          params: {token: '$partialResultToken', value: {items: [THERE]}}},
        {notify: true, method: '$/progress',
          params: {token: '$workDoneToken', value: {kind: 'end'}}}],
    },
  }, ['int one;']))
  defer setqflist([], 'f')

  LspWorkspaceDiag
  assert_equal('LSP workspace diagnostics', getqflist({title: 0}).title)
  assert_equal([], getqflist())
  assert_true(t.WaitFor(() => !ProgressShown()->empty()),
    'the server should have begun')
  # Drawing the window that was opened takes the message with it.
  set cmdheight=1
  wincmd p
  redraw
  LspWorkspaceDiag
  assert_match('^lsp: reading the workspace', MessageLine())
  wincmd p

  setline(1, 'int three;')
  listener_flush()
  assert_true(t.WaitFor(() => getqflist()
      ->filter((_, e) => e.text =~ 'a fault there')->len() == 1),
    'the list should be filled in')
  assert_equal('', MessageLine())
  cclose

  # Another list is left alone when the end comes again.
  setqflist([], ' ', {title: 'other', items: []})
  setline(1, 'int four;')
  listener_flush()
  assert_true(t.WaitFor(() => len(t.Sent('textDocument/didChange')) >= 2),
    'the second change should be sent')
  sleep 300m
  assert_equal(['other', 0], [getqflist({title: 0}).title, len(getqflist())])
enddef

# The entry selected in the list stays selected when the list is filled in.
def g:Test_the_workspace_list_keeps_the_selected_entry()
  const HEADER = t.SRC->substitute('\.c$', '.h', '')
  defer delete(HEADER)
  writefile(['int two;', 'int three;'], HEADER)
  var Fault = (line: number, message: string) => ({
    range: {start: {line: line, character: 0},
      end: {line: line, character: 3}},
    severity: 2, source: 'test', message: message})
  const BEFORE = {uri: 'file://' .. HEADER, kind: 'full',
    items: [Fault(0, 'first'), Fault(1, 'second')]}
  const AFTER = {uri: 'file://' .. HEADER, kind: 'full',
    items: [Fault(0, 'first'), Fault(0, 'new'), Fault(1, 'second')]}
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: true, workspaceDiagnostics: true}}),
    hold: ['workspace/diagnostic'],
    ask: {
      'workspace/diagnostic': [
        {notify: true, before: true, method: '$/progress',
          params: {token: '$workDoneToken',
            value: {kind: 'begin', title: 'Reading', percentage: 0}}},
        {notify: true, before: true, method: '$/progress',
          params: {token: '$partialResultToken', value: {items: [BEFORE]}}}],
      'textDocument/didChange': [
        {notify: true, method: '$/progress',
          params: {token: '$partialResultToken', value: {items: [AFTER]}}},
        {notify: true, method: '$/progress',
          params: {token: '$workDoneToken', value: {kind: 'end'}}}],
    },
  }, ['int one;']))
  defer setqflist([], 'f')

  # The list is opened from the buffer the server has, not from itself.
  assert_true(t.WaitFor(() => {
    LspWorkspaceDiag
    cclose
    return len(getqflist()) == 2
  }), 'the first reports should be listed')
  # Selected without opening the file, which would make it a document of its
  # own that the workspace no longer reports on.
  setqflist([], 'a', {idx: 2})

  setline(1, 'int four;')
  listener_flush()
  assert_true(t.WaitFor(() => len(getqflist()) == 3),
    'the list should be filled in')
  var at = getqflist({idx: 0}).idx
  assert_match('second', getqflist()[at - 1].text)
enddef

# Once the server is through reading the workspace, the list follows what it
# reports while another list is the current one; :LspWorkspaceDiag again takes
# it up rather than putting another one on the stack, and it is left empty
# when the server stops.
def g:Test_the_workspace_list_follows_the_reports()
  const HEADER = t.SRC->substitute('\.c$', '.h', '')
  defer delete(HEADER)
  writefile(['int two;', 'int three;'], HEADER)
  var Report = (message: string) => ({uri: 'file://' .. HEADER, kind: 'full',
    items: [ErrorAt(0, message)]})
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: true, workspaceDiagnostics: true}}),
    hold: ['workspace/diagnostic'],
    ask: {
      'workspace/diagnostic': [
        {notify: true, before: true, method: '$/progress',
          params: {token: '$partialResultToken',
            value: {items: [Report('before')]}}}],
      'textDocument/didChange': [
        {notify: true, method: '$/progress',
          params: {token: '$partialResultToken',
            value: {items: [Report('after')]}}}],
    },
  }, ['int one;']))
  defer setqflist([], 'f')
  setqflist([], 'f')

  assert_true(t.WaitFor(() => {
    LspWorkspaceDiag
    cclose
    return ListTexts(0) == ['before']
  }), 'the first report should be listed')
  var id = getqflist({id: 0}).id
  setqflist([], ' ', {title: 'other'})

  setline(1, 'int four;')
  listener_flush()
  assert_true(t.WaitFor(() => ListTexts(id) == ['after']),
    'the list should follow: ' .. string(ListTexts(id)))

  var lists = getqflist({nr: '$'}).nr
  LspWorkspaceDiag
  cclose
  assert_equal([lists, id], [getqflist({nr: '$'}).nr, getqflist({id: 0}).id])

  LspStop
  assert_equal([], ListTexts(id))
enddef

# The first :LspWorkspaceDiag makes a list of its own, whatever list is the
# current one.
def g:Test_the_first_workspace_list_is_a_new_one()
  assert_true(t.StartServer({
    capabilities: Offering({diagnosticProvider:
      {interFileDependencies: false, workspaceDiagnostics: true}}),
    hold: ['workspace/diagnostic'],
  }, ['int one;']))
  defer setqflist([], 'f')
  setqflist([], 'f')
  setqflist([], ' ', {title: 'other'})

  silent LspWorkspaceDiag
  cclose
  assert_equal([2, 'LSP workspace diagnostics'],
    [getqflist({nr: '$'}).nr, getqflist({title: 0}).title])
  colder
  assert_equal('other', getqflist({title: 0}).title)
enddef

# What a server is busy with goes to a popup at the bottom right, the
# percentage as a bar and a number, and goes away at the end.
def g:Test_progress_is_shown_in_a_popup()
  assert_true(t.StartServer({
    notify: [
      {method: '$/progress', params: {token: 'work',
        value: {kind: 'begin', title: 'Indexing', percentage: 0}}},
      {method: '$/progress', params: {token: 'work',
        value: {kind: 'report', message: '4/10', percentage: 40}}}],
    ask: {'textDocument/didChange': [{notify: true, method: '$/progress',
      params: {token: 'work', value: {kind: 'end'}}}]},
  }, ['int one;']))
  assert_true(t.WaitFor(() => ProgressShown() ==
      ['fake: Indexing 4/10 [####------]  40%']),
    'the progress should be shown: ' .. string(ProgressShown()))
  # With a border, as the other popups have where nothing else is asked.
  assert_true(popup_list()->filter((_, i) =>
      getbufline(winbufnr(i), 1)[0] =~ '^fake:')
    ->mapnew((_, i) => popup_getoptions(i))[0]->has_key('border'),
    'the popup should have a border')

  # A key typed while the work goes on leaves the popup be.
  feedkeys("\<Esc>", 'xt')
  assert_equal(['fake: Indexing 4/10 [####------]  40%'], ProgressShown())

  # At the end it stays, as done, until a key is typed.
  setline(1, 'int two;')
  listener_flush()
  assert_true(t.WaitFor(() => ProgressShown()
      == ['fake: Indexing [##########] done']),
    'the work should be shown as done: ' .. string(ProgressShown()))
  feedkeys("\<Esc>", 'xt')
  assert_equal([], ProgressShown())
enddef

# Work that is over within a second is not shown at all.
def g:Test_short_work_is_not_shown()
  assert_true(t.StartServer({
    notify: [{method: '$/progress', params: {token: 'quick',
      value: {kind: 'begin', title: 'Quick'}}}],
    ask: {'textDocument/didChange': [{notify: true, method: '$/progress',
      params: {token: 'quick', value: {kind: 'end'}}}]},
  }, ['int one;']))
  sleep 300m
  assert_equal([], ProgressShown(), 'not shown yet')
  setline(1, 'int two;')
  listener_flush()
  assert_true(t.WaitFor(() => !t.Sent('textDocument/didChange')->empty()),
    'the change should be sent')
  sleep 1200m
  assert_equal([], ProgressShown(), 'not shown after its end either')
enddef

# A server that is stopped while it is busy leaves no popup behind.
def g:Test_progress_goes_with_the_server()
  assert_true(t.StartServer({
    notify: [{method: '$/progress', params: {token: 7,
      value: {kind: 'begin', title: 'Loading'}}}],
  }, ['int one;']))
  assert_true(t.WaitFor(() => ProgressShown() == ['fake: Loading']),
    'the progress should be shown: ' .. string(ProgressShown()))
  LspStop
  assert_true(t.WaitFor(() => ProgressShown()->empty()),
    'the popup should go with the server')
enddef

# The popup of the work a server is busy with is drawn as "progress_popup"
# asks, the way the other popups are.
def g:Test_the_progress_popup_is_drawn_as_asked()
  g:lsp_client_config = get(g:, 'lsp_client_config', {})
  g:lsp_client_config.progress_popup = {opt: 'border:ascii',
    highlights: 'Normal:ErrorMsg'}
  defer execute('unlet g:lsp_client_config.progress_popup')
  assert_true(t.StartServer({
    notify: [{method: '$/progress', params: {token: 'work',
      value: {kind: 'begin', title: 'Indexing'}}}],
  }, ['int one;']))
  assert_true(t.WaitFor(() => ProgressShown() == ['fake: Indexing']),
    'the progress should be shown: ' .. string(ProgressShown()))
  var id = popup_list()->filter((_, i) =>
    getbufline(winbufnr(i), 1)[0] =~ '^fake:')[0]
  var opts = popup_getoptions(id)
  assert_equal(['-', '|', '-', '|', '+', '+', '+', '+'], opts.borderchars)
  assert_equal('Normal:ErrorMsg', opts.highlights)
enddef

# With more than one piece of work, the bars and numbers end in the same
# column, what the server does on the left of each.
def g:Test_progress_lines_are_lined_up()
  assert_true(t.StartServer({
    notify: [
      {method: '$/progress', params: {token: 'a',
        value: {kind: 'begin', title: 'Indexing', percentage: 40}}},
      {method: '$/progress', params: {token: 'b',
        value: {kind: 'begin', title: 'Reading the workspace',
          percentage: 10}}},
      {method: '$/progress', params: {token: 'c',
        value: {kind: 'begin', title: 'Loading'}}}],
  }, ['int one;']))
  assert_true(t.WaitFor(() => len(ProgressShown()) == 3),
    'the progress should be shown: ' .. string(ProgressShown()))
  assert_equal([
    'fake: Indexing              [####------]  40%',
    'fake: Reading the workspace [#---------]  10%',
    'fake: Loading'], ProgressShown())
enddef

# vim: ts=2 sw=0 et
