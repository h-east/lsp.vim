vim9script

# LSP client for Vim - server registry, document synchronization, features
# Maintainer: Hirohito Higashi <h.east.727@gmail.com>
# Latest Change: 2026 Aug 21

import autoload './lsp/client.vim' as lspclient
import autoload './lsp/diag.vim'
import autoload './lsp/fold.vim'
import autoload './lsp/hl.vim'
import autoload './lsp/inlay.vim'
import autoload './lsp/lens.vim'
import autoload './lsp/link.vim'
import autoload './lsp/select.vim'
import autoload './lsp/semtok.vim'
import autoload './lsp/util.vim'

const VERSION = '0.2.072'

# Values of the "textDocumentSync" server capability.
const SYNC_NONE = 0
const SYNC_FULL = 1
const SYNC_INCREMENTAL = 2

# How a hover reply is shown.
const POPUP_OPTIONS = {
  moved: 'any',
  padding: [0, 1, 0, 1],
  maxwidth: 78,
}

# How a list to pick from is shown.  Kept out of the function that uses it
# because a dictionary written inside a lambda block is not accepted there.
const MENU_OPTIONS = {
  title: ' code action ',
  padding: [0, 1, 0, 1],
  maxwidth: 78,
}

# The characters each 'pumopt' border style is drawn with, in the order
# |popup_create-arguments| takes them: top, right, bottom, left, and the four
# corners.
const BORDER_STYLES = {
  single: ['─', '│', '─', '│', '┌', '┐', '┘', '└'],
  double: ['═', '║', '═', '║', '╔', '╗', '╝', '╚'],
  round:  ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
  ascii:  ['-', '|', '-', '|', '+', '+', '+', '+'],
}

# What can be asked for in g:lsp_client_config, and what it is when it is not.
const DEFAULTS = {
  # Completion, and how long a request is waited for.
  omnifunc: true,
  completion_timeout: 2000,
  tagjump_timeout: 2000,
  format_timeout: 5000,
  # Features a server can offer.
  document_highlight: true,
  highlight_delay: 300,
  signature_help: true,
  snippet: false,
  inlay_hint: false,
  code_lens: false,
  document_link: false,
  folding: false,
  semantic_tokens: false,
  on_type_formatting: false,
  # Diagnostics.
  workspace_diagnostics: false,
  diagnostics_in_insert: false,
  # Writing the file.
  will_save: true,
  # How what comes back is shown.
  location_list: false,
  hover_format: 'plaintext',
  hover_popup: {},
  menu_popup: {},
  signature_popup: {},
  progress_popup: {},
}

# The popups the plugin puts up.
const POPUPS = ['hover_popup', 'menu_popup', 'signature_popup',
  'progress_popup']

# What a popup takes, and what a g:lsp_server_list entry takes.
const POPUP_KEYS = {opt: v:t_string, highlights: v:t_string}
const SERVER_KEYS = {
  name: v:t_string,
  cmd: v:t_list,
  filetypes: v:t_list,
  rootPatterns: v:t_list,
  initializationOptions: v:t_dict,
  settings: v:t_dict,
  use: v:t_dict,
}
const SERVER_NEEDED = ['name', 'cmd', 'filetypes']

# What each capability is called in "use".  "formatting" covers both of the
# requests the protocol has for it, and "diagnostics" stands for both of the
# ways a server reports.
const FEATURE_OF = {
  callHierarchyProvider: 'callHierarchy',
  codeActionProvider: 'codeAction',
  codeLensProvider: 'codeLens',
  completionProvider: 'completion',
  declarationProvider: 'declaration',
  definitionProvider: 'definition',
  diagnosticProvider: 'diagnostics',
  documentFormattingProvider: 'formatting',
  documentHighlightProvider: 'documentHighlight',
  documentLinkProvider: 'documentLink',
  documentOnTypeFormattingProvider: 'onTypeFormatting',
  documentRangeFormattingProvider: 'formatting',
  documentSymbolProvider: 'documentSymbol',
  foldingRangeProvider: 'foldingRange',
  hoverProvider: 'hover',
  implementationProvider: 'implementation',
  inlayHintProvider: 'inlayHint',
  referencesProvider: 'references',
  renameProvider: 'rename',
  selectionRangeProvider: 'selectionRange',
  semanticTokensProvider: 'semanticTokens',
  signatureHelpProvider: 'signatureHelp',
  typeDefinitionProvider: 'typeDefinition',
  typeHierarchyProvider: 'typeHierarchy',
  workspaceSymbolProvider: 'workspaceSymbol',
}

# The key of |g:lsp_client_config| that turns a feature off for every server.
# It comes first: what is off there is asked of no server at all.
const SETTING_OF = {
  codeLens: 'code_lens',
  completion: 'omnifunc',
  documentHighlight: 'document_highlight',
  documentLink: 'document_link',
  foldingRange: 'folding',
  inlayHint: 'inlay_hint',
  onTypeFormatting: 'on_type_formatting',
  semanticTokens: 'semantic_tokens',
  signatureHelp: 'signature_help',
}

# What "hover_format" takes.
const HOVER_FORMATS = ['plaintext', 'markdown']

def Setting(name: string): any
  return get(g:, 'lsp_client_config', {})->get(name, DEFAULTS[name])
enddef

# The characters a 'pumopt' border style names.  Empty for a style there is
# no such thing as.
def BorderChars(style: string): list<string>
  if style =~ '^custom:'
    var chars = split(style[7 : ], ';', true)
    return len(chars) == 8 ? chars : []
  endif
  if !BORDER_STYLES->has_key(style)
    return []
  endif
  # Box-drawing asks the same of 'encoding' and 'ambiwidth' that 'pumopt'
  # asks; without it there is still "ascii" to draw with.
  if style != 'ascii' && !(&encoding == 'utf-8' && &ambiwidth == 'single')
    return BORDER_STYLES.ascii
  endif
  return BORDER_STYLES[style]
enddef

# What 'pumopt' takes that has no meaning for a popup.
const PUMOPT_MENU_ONLY = ['height:', 'width:', 'maxwidth:', 'shadow', 'margin']

# A popup goes up over and over, so a setting is complained about once rather
# than every time.
var complained: dict<bool> = {}

def Complain(name: string, msg: string)
  var text = name .. ': ' .. msg
  if !complained->has_key(text)
    complained[text] = true
    util.WarningMsg(text)
  endif
enddef

# What one of the popups is to look like; see |lsp-popup|.  What is written
# in "opt" is held to meaning something, while 'pumopt', borrowed where
# nothing was written, is read for what a popup can use.
def PopupStyle(name: string): dict<any>
  var where = 'g:lsp_client_config.' .. name
  var conf: dict<any> = Setting(name)
  var named = conf->has_key('opt')
  var opts: dict<any> = {}
  for token in split(named ? conf.opt : &pumopt, ',')
    if token =~ '^border:'
      var chars = BorderChars(token[7 : ])
      if chars->empty()
        Complain(where, printf('cannot read "%s"', token))
      else
        opts.border = []
        opts.borderchars = chars
      endif
    elseif token =~ '^opacity:'
      var percent = str2nr(token[8 : ])
      if token[8 : ] !~ '^\d\+$' || percent > 100
        Complain(where, printf('cannot read "%s"', token))
      else
        opts.opacity = percent
      endif
    elseif !named
    # The menu's own, borrowed with the rest of 'pumopt'.
    elseif index(PUMOPT_MENU_ONLY, matchstr(token, '^\a\+:\=')) >= 0
      Complain(where, printf('"%s" is for the completion menu alone', token))
    else
      Complain(where, printf('cannot read "%s"', token))
    endif
  endfor
  # A border of its own where nobody named one, so that leaving both this and
  # 'pumopt' alone leaves the popups as they were.
  if !named && !opts->has_key('border')
    opts.border = []
  endif
  var highlights = conf->get('highlights', '')
  if !highlights->empty()
    opts.highlights = highlights
    # The border is drawn from the global |hl-PopupBorder|, which
    # 'winhighlight' does not reach, so what is named for it is handed to
    # popup_create() as the border highlight instead.
    var border = highlights->split(',')
      ->filter((_, s) => s =~ '^PopupBorder:')
    if !border->empty()
      opts.borderhighlight = [border[-1]->matchstr(':\zs.*')]
    endif
  endif
  return opts
enddef

def SetSetting(name: string, value: any)
  if !exists('g:lsp_client_config')
    g:lsp_client_config = {}
  endif
  g:lsp_client_config[name] = value
enddef

# Keyed by "<name>@<root>": one server per workspace, not one per buffer.
var clients: dict<dict<any>> = {}

var pending_open: dict<list<number>> = {}

def ClientKey(name: string, root: string): string
  return name .. '@' .. root
enddef

# Which client took a root on that it did not start with, so that a buffer
# under it finds the same one again.
var adopted: dict<string> = {}

def Folder(root: string): dict<string>
  return {uri: util.PathToUri(root), name: fnamemodify(root, ':t')}
enddef

# Both halves are needed: without the second, a folder added after the
# server started would go unnoticed.
def TakesFolders(cl: dict<any>): bool
  var space = cl.capabilities->get('workspace', {})
  if type(space) != v:t_dict
    return false
  endif
  var folders = space->get('workspaceFolders', {})
  return type(folders) == v:t_dict && folders->get('supported', false)
    && !folders->get('changeNotifications', false)->empty()
enddef

# The client that covers this root: the one started for it, one that took it
# on before, or one running under the same name that can take it on now.
def ClientFor(name: string, root: string): string
  var key = ClientKey(name, root)
  if HasExited(key)
    DropExited(key)
  endif
  if clients->has_key(key)
    return key
  endif
  key = adopted->get(root, '')
  if HasExited(key)
    DropExited(key)
  endif
  if clients->has_key(key)
    return key
  endif
  for [at, cl] in clients->items()
    if cl.name == name && cl.running && cl.initialized && TakesFolders(cl)
      cl.folders->add(root)
      adopted[root] = at
      lspclient.Notify(cl, 'workspace/didChangeWorkspaceFolders',
        {event: {added: [Folder(root)], removed: []}})
      return at
    endif
  endfor
  return ''
enddef

# Whether the server of "key" went away without having been stopped.
def HasExited(key: string): bool
  return clients->has_key(key) && !clients[key].running
enddef

# A server that went away is let go of with the buffers it had, so that
# another can be started in its place.
def DropExited(key: string)
  var cl = clients[key]
  var bufnrs = cl.documents->values()->mapnew((_, doc) => doc.bufnr)
    + pending_open->get(key, [])
  for bufnr in bufnrs->filter((_, nr) => bufexists(nr))
    Detach(bufnr)
  endfor
  diag.Forget(key)->foreach((_, nr) => DiagChanged(nr))
  StopWorkspacePull(cl)
  clients->remove(key)
  adopted->filter((_, at) => at != key)
  # What it reported goes from the list with it.
  if cl.workspace_list != 0
    RefreshWorkspaceList(cl.workspace_list)
  endif
  if pending_open->has_key(key)
    remove(pending_open, key)
  endif
enddef

# A path as the server may have written it: on its own, and from each of the
# folders it is under.
def RelativeTo(cl: dict<any>, path: string): list<string>
  var out = [path]
  for folder in cl.folders
    var base = folder .. '/'
    if strpart(path, 0, strlen(base)) == base
      out->add(strpart(path, strlen(base)))
    endif
  endfor
  return out
enddef

# Every server named for this 'filetype', in the order they are named.
def ServersFor(ft: string): list<dict<any>>
  var out: list<dict<any>> = []
  for config in get(g:, 'lsp_server_list', [])
    if index(config->get('filetypes', []), ft) >= 0
      out->add(config)
    endif
  endfor
  return out
enddef

# The servers holding this buffer, in the order they were named.  One that has
# been stopped since is left out.
def BufClients(bufnr: number): list<dict<any>>
  var out: list<dict<any>> = []
  var keys: list<string> = getbufvar(bufnr, 'lsp_client_keys', [])
  for key in keys
    if clients->has_key(key)
      out->add(clients[key])
    endif
  endfor
  return out
enddef

# Whether a server is used for a feature: every one it offers, unless "use"
# in the entry that named it turns that one off.
def Uses(cl: dict<any>, feature: string): bool
  return !cl.config->get('use', {})->get(feature, true)->empty()
enddef

# The one of them that answers for "provider": the first that offers it and is
# used for it.  What a server registered for later counts as well, hence
# Capability(), which gives a number for what is offered nowhere.
def ClientOffering(bufnr: number, provider: string): dict<any>
  var feature = FEATURE_OF->get(provider, '')
  for cl in BufClients(bufnr)
    if cl.initialized && Uses(cl, feature)
        && type(Capability(cl, provider)) != v:t_number
      return cl
    endif
  endfor
  return {}
enddef

def BufText(bufnr: number): string
  return getbufline(bufnr, 1, '$')->join("\n") .. "\n"
enddef

# A filetype plugin has usually set 'omnifunc' by now, to a function working
# from tags.  A server knows more, so it takes over and the old value is put
# back when the buffer is detached.
def SetBufferOptions(cl: dict<any>, bufnr: number)
  if !cl.capabilities->has_key('completionProvider')
      || !Setting('omnifunc')
      || type(getbufvar(bufnr, 'lsp_omnifunc_save', v:null)) == v:t_string
    return
  endif
  setbufvar(bufnr, 'lsp_omnifunc_save', getbufvar(bufnr, '&omnifunc'))
  setbufvar(bufnr, '&omnifunc', 'lsp#OmniFunc')
enddef

# Buffers whose LspAttached or LspDiagChanged wait for a window to show them
# in.
var pending_attached: dict<bool> = {}
var pending_changed: dict<bool> = {}

# Fired for the buffer it is about, so a buffer-local setting lands on it.
# For one no window shows, LspAttached and LspDiagChanged wait until a window
# does, and LspDetached is not fired.
def BufEvent(name: string, bufnr: number)
  if bufnr == bufnr('%')
    execute 'silent doautocmd <nomodeline> User' name
    return
  endif
  var winids = win_findbuf(bufnr)
  if !winids->empty()
    win_execute(winids[0], 'silent doautocmd <nomodeline> User ' .. name)
  elseif name == 'LspAttached'
    pending_attached[bufnr] = true
  elseif name == 'LspDiagChanged'
    pending_changed[bufnr] = true
  endif
enddef

def FirePending(bufnr: number)
  if pending_attached->has_key(bufnr)
    pending_attached->remove(bufnr)
    BufEvent('LspAttached', bufnr)
  endif
  if pending_changed->has_key(bufnr)
    pending_changed->remove(bufnr)
    BufEvent('LspDiagChanged', bufnr)
  endif
enddef

# A status line may show b:lsp_diag_count, and Vim does not draw it again
# when a variable changes.
def DiagChanged(bufnr: number)
  if !bufexists(bufnr)
    return
  endif
  if win_findbuf(bufnr)->indexof((_, w) => win_id2win(w) > 0) >= 0
    redrawstatus!
  endif
  if bufnr == bufnr('%') && util.NoteShown('diagnostic')
    diag.EchoAtCursor()
  endif
  BufEvent('LspDiagChanged', bufnr)
enddef

def DidOpen(cl: dict<any>, bufnr: number)
  var uri = util.PathToUri(bufname(bufnr))
  if cl.documents->has_key(uri)
    return
  endif
  SetBufferOptions(cl, bufnr)
  cl.documents[uri] = {version: 1, bufnr: bufnr}
  lspclient.Notify(cl, 'textDocument/didOpen', {
    textDocument: {
      uri: uri,
      languageId: getbufvar(bufnr, '&filetype'),
      version: 1,
      text: BufText(bufnr),
    },
  })
  # The first moment there is a server to ask; without this nothing appears
  # until the cursor moves.  Asked again as each further server comes up,
  # which is what fetches whatever only that one offers.
  if bufnr == bufnr('%')
    InlayHints()
    CodeLenses()
    DocumentLinks()
    FoldingRanges()
    SemanticTokens()
    PullDiagnostics()
  endif
  BufEvent('LspAttached', bufnr)
  # A buffer shown before it got its server has no BufWinEnter to come.
  if !win_findbuf(bufnr)->empty()
    FirePending(bufnr)
  endif
enddef

def SendChange(cl: dict<any>, bufnr: number, changes: list<dict<any>>)
  var uri = util.PathToUri(bufname(bufnr))
  var doc = cl.documents->get(uri, {})
  if doc->empty()
    return
  endif
  doc.version += 1
  lspclient.Notify(cl, 'textDocument/didChange', {
    textDocument: {uri: uri, version: doc.version},
    contentChanges: changes,
  })
enddef

# Either a plain number or inside a Dict.
def SyncKind(cl: dict<any>): number
  var sync = cl.capabilities->get('textDocumentSync', SYNC_FULL)
  if type(sync) == v:t_dict
    return sync->get('change', SYNC_FULL)
  endif
  return type(sync) == v:t_number ? sync : SYNC_FULL
enddef

# What a server asks for around a save; a plain number asks for nothing.
def Sync(cl: dict<any>, what: string): bool
  var sync = cl.capabilities->get('textDocumentSync', 0)
  return type(sync) == v:t_dict && sync->get(what, false)
enddef

# Vim writes a file because it was told to, which is the only reason the
# protocol has a number for that fits.
const SAVE_MANUAL = 1

# How long a write waits for the server to name what to change first.  A save
# that hangs is worse than one the server did not get to touch.
const WILL_SAVE_TIMEOUT = 1000

# A server may want to put a file right on the way to disk: sort the includes,
# run the formatter.  Vim is about to write, so this is the one request that
# has to be answered before anything else can happen.
def WillSave(bufnr: number)
  if !Setting('will_save')
    return
  endif
  var params = {textDocument: {uri: util.PathToUri(bufname(bufnr))},
    reason: SAVE_MANUAL}
  for cl in BufClients(bufnr)
    if !cl.initialized
        || (!Sync(cl, 'willSave') && !Sync(cl, 'willSaveWaitUntil'))
      continue
    endif
    # Again for each of them, so that one asked after another sees what the
    # one before it put in the file.
    listener_flush(bufnr)
    if Sync(cl, 'willSave')
      lspclient.Notify(cl, 'textDocument/willSave', params)
    endif
    if !Sync(cl, 'willSaveWaitUntil')
      continue
    endif
    var edits = lspclient.RequestSync(cl, 'textDocument/willSaveWaitUntil',
      params, WILL_SAVE_TIMEOUT)
    if type(edits) == v:t_list && !edits->empty()
      ApplyTextEdits(bufnr, edits, cl.encoding)
    endif
  endfor
enddef

# A listener change means: replace the lines "lnum" up to but not including
# "end" with "text".  The document as the server has it always ends in a
# newline, so line "end - 1" exists even when "end" is one past the last line.
def ChangeToLsp(change: dict<any>): dict<any>
  var text = change->get('text', [])
  return {
    range: {
      start: {line: change.lnum - 1, character: 0},
      end: {line: change.end - 1, character: 0},
    },
    text: text->empty() ? '' : text->join("\n") .. "\n",
  }
enddef

# Vim hands a listener five arguments.  The three in the middle repeat what
# each item of the change list already holds, so they are taken and dropped.
def OnChange(bufnr: number, _: number, _: number, _: number,
    changes: list<dict<any>>)
  var here = BufClients(bufnr)->filter((_, cl) => cl.initialized)
  if here->empty()
    return
  endif
  var ranges = changes->mapnew((_, c) => ChangeToLsp(c))
  # The whole text is worked out only where a server asks for it.
  var whole: list<dict<any>> = []
  for cl in here
    var kind = SyncKind(cl)
    if kind == SYNC_NONE
      continue
    endif
    if kind == SYNC_FULL
      if whole->empty()
        whole = [{text: BufText(bufnr)}]
      endif
      SendChange(cl, bufnr, whole)
    else
      SendChange(cl, bufnr, ranges)
    endif
  endfor
enddef

# What a server asks under "save" decides whether the text goes along: asking
# for it means it would rather not read the file itself.
def DidSave(bufnr: number)
  var uri = util.PathToUri(bufname(bufnr))
  for cl in BufClients(bufnr)
    if !cl.initialized || !cl.documents->has_key(uri)
      continue
    endif
    var params: dict<any> = {textDocument: {uri: uri}}
    var sync = cl.capabilities->get('textDocumentSync', {})
    if type(sync) == v:t_dict
      var save = sync->get('save', false)
      if type(save) == v:t_dict && save->get('includeText', false)
        params.text = BufText(bufnr)
      endif
    endif
    lspclient.Notify(cl, 'textDocument/didSave', params)
  endfor
enddef

def DidClose(bufnr: number)
  var uri = util.PathToUri(bufname(bufnr))
  for cl in BufClients(bufnr)
    if !cl.documents->has_key(uri)
      continue
    endif
    remove(cl.documents, uri)
    lspclient.Notify(cl, 'textDocument/didClose', {textDocument: {uri: uri}})
  endfor
enddef

def OnReady(cl: dict<any>)
  var key = ClientKey(cl.name, cl.root)
  for bufnr in pending_open->get(key, [])
    if bufexists(bufnr)
      DidOpen(cl, bufnr)
    endif
  endfor
  if pending_open->has_key(key)
    remove(pending_open, key)
  endif
  PullWorkspace(cl)
enddef

# The "type" of a window message, from most to least serious.
const MSG_ERROR = 1
const MSG_WARNING = 2

def ShowMessage(type: number, message: string)
  var text = message->substitute('\n', ' ', 'g')
  if type == MSG_ERROR
    util.ErrorMsg(text)
  elseif type == MSG_WARNING
    util.WarningMsg(text)
  else
    echomsg 'lsp: ' .. text
  endif
enddef

# What the servers are busy with, by server and the token it named:
# {client, title, message, percentage, began, shown, done}.  Only the first
# message of a run carries the title; a report may leave out the message or
# the percentage, which then stay as they were.  Work is shown once it has
# gone on for PROGRESS_DELAY msec, so that what is over at once does not
# flash by; what was shown stays after its end, as done, until a key is
# typed.
var progress: dict<dict<any>> = {}
var progress_popup = 0
var progress_timer = -1
const PROGRESS_DELAY = 1000

# Keys that nobody typed, which leave the popup alone.
const NOT_TYPED = ["\<Ignore>", "\<CursorHold>", "\<FocusGained>",
  "\<FocusLost>", "\<MouseMove>"]

# How many cells the bar of a percentage has.
const PROGRESS_CELLS = 10

# What to do with a part of an answer, by the token the request named.
var partial_cb: dict<func(any)> = {}

export def AwaitPartial(token: string, Cb: func(any))
  partial_cb[token] = Cb
enddef

export def ForgetPartial(token: string)
  if partial_cb->has_key(token)
    remove(partial_cb, token)
  endif
enddef

# A "$/progress" notification carries either a part of an answer or a report
# of how a job is coming along; the token is what tells them apart.
def TookPartial(params: any): bool
  if type(params) != v:t_dict
    return false
  endif
  # The protocol lets a token be a string or a number; string() would put
  # quotes around the one that is already a string.
  var raw = params->get('token', '')
  var token = type(raw) == v:t_string ? raw : string(raw)
  if !partial_cb->has_key(token)
    return false
  endif
  partial_cb[token](params->get('value', {}))
  return true
enddef

# One piece of work as [left, right]: the server and what it does, and how
# far it has got as a bar and a number when it tells, "done" at its end.
def ProgressParts(p: dict<any>): list<string>
  var left = [p.client.name .. ':', p.title, p.done ? '' : p.message]
    ->filter((_, s) => !s->empty())->join(' ')
  if p.percentage < 0
    return [left, p.done ? 'done' : '']
  endif
  var filled = (p.done ? 100 : min([p.percentage, 100])) * PROGRESS_CELLS / 100
  return [left, '[' .. repeat('#', filled)
    .. repeat('-', PROGRESS_CELLS - filled) .. '] '
    .. (p.done ? 'done' : printf('%3d%%', p.percentage))]
enddef

# The pieces of work "keys" as lines, what is on the right of each ending in
# the same column.
def ProgressLines(keys: list<string>): list<string>
  var parts = keys->mapnew((_, key) => ProgressParts(progress[key]))
  var width = 0
  for [left, right] in parts
    width = max([width, strdisplaywidth(left)
      + (right->empty() ? 0 : 1 + strdisplaywidth(right))])
  endfor
  return parts->mapnew((_, lr) => lr[1]->empty() ? lr[0]
    : lr[0] .. repeat(' ', width - strdisplaywidth(lr[0])
      - strdisplaywidth(lr[1])) .. lr[1])
enddef

# A key typed once all that is shown is done closes the popup, and goes on
# to do what it does.
def ProgressKey(id: number, key: string): bool
  if index(NOT_TYPED, key) < 0 && progress->values()
      ->filter((_, p) => p.shown && !p.done)->empty()
    popup_close(id)
  endif
  return false
enddef

# The popup is gone, and what was done with it.
def ProgressClosed(id: number, _result: any)
  if id == progress_popup
    progress_popup = 0
  endif
  filter(progress, (_, p) => !p.done)
enddef

# Shows what the servers are busy with in a popup at the bottom right, one
# line each, so that the command line is left alone; without popups on the
# command line, cut to fit so that it does not ask for Enter.
def DrawProgress()
  # What has gone on for long enough is shown from now on; the rest is looked
  # at again when the first of it is due.
  var due = -1
  for p in progress->values()
    if !p.shown
      var left = PROGRESS_DELAY
        - float2nr(reltimefloat(reltime(p.began)) * 1000)
      if left <= 0
        p.shown = true
      elseif due < 0 || left < due
        due = left
      endif
    endif
  endfor
  if due >= 0 && progress_timer < 0
    progress_timer = timer_start(due, (_) => {
      progress_timer = -1
      DrawProgress()
    })
  endif
  var lines = ProgressLines(progress->keys()->sort()
    ->filter((_, key) => progress[key].shown))
  if !has('popupwin')
    # Nothing waits for a key on the command line.
    filter(progress, (_, p) => !p.done)
    lines = progress->keys()->sort()
      ->filter((_, key) => progress[key].shown)
      ->mapnew((_, key) => ProgressParts(progress[key])
        ->filter((_, s) => !s->empty())->join(' '))
    echo lines->empty() ? ''
      : util.ForEcho('lsp: ' .. lines[-1])
    return
  endif
  if lines->empty()
    if progress_popup > 0
      popup_close(progress_popup)
      progress_popup = 0
    endif
    return
  endif
  if progress_popup > 0 && !popup_getpos(progress_popup)->empty()
    popup_settext(progress_popup, lines)
    return
  endif
  progress_popup = popup_create(lines, {
    line: &lines - &cmdheight - 1,
    col: &columns,
    pos: 'botright',
    maxwidth: &columns - 2,
    wrap: true,
    padding: [0, 1, 0, 1],
    zindex: 300,
    tabpage: -1,
    filter: ProgressKey,
    callback: ProgressClosed,
  }->extend(PopupStyle('progress_popup')))
enddef

def ShowProgress(cl: dict<any>, params: any)
  if type(params) != v:t_dict
    return
  endif
  var raw = params->get('token', '')
  var token = type(raw) == v:t_string ? raw : string(raw)
  var key = ClientKey(cl.name, cl.root) .. "\n" .. token
  var value = params->get('value', {})
  if type(value) != v:t_dict
    return
  endif
  var kind = value->get('kind', '')
  if !cl.workspace_work->empty() && token == cl.workspace_work
    cl.workspace_reading = kind == 'end' ? -1
      : value->get('percentage', max([cl.workspace_reading, 0]))
    if kind == 'end'
      WorkspaceRead(cl)
    endif
  endif
  if kind == 'end'
    if progress->has_key(key)
      if progress[key].shown
        progress[key].done = true
      else
        remove(progress, key)
      endif
    endif
  elseif kind == 'begin' || progress->has_key(key)
    if kind == 'begin'
      progress[key] = {client: cl, title: value->get('title', ''),
        message: '', percentage: -1, began: reltime(), shown: false,
        done: false}
    endif
    var p = progress[key]
    p.message = value->get('message', p.message)
    p.percentage = value->get('percentage', p.percentage)
  else
    return
  endif
  DrawProgress()
enddef

# A server that has gone is busy with nothing.
def ForgetProgress(cl: dict<any>)
  var before = len(progress)
  filter(progress, (_, p) => p.client isnot cl)
  if len(progress) != before
    DrawProgress()
  endif
enddef

def OnNotify(cl: dict<any>, method: string, params: any)
  if method == 'textDocument/publishDiagnostics'
    var uri = params->get('uri', '')
    var items = params->get('diagnostics', [])
    cl.diagnostics[uri] = items
    WorkspaceChanged(cl)
    # A server may report on a file that is not open here.
    var bufnr = bufnr(util.UriToPath(uri))
    if bufnr > 0 && Uses(cl, 'diagnostics')
      diag.Update(bufnr, ClientKey(cl.name, cl.root), items, cl.encoding)
      DiagChanged(bufnr)
    endif
  elseif method == 'window/showMessage'
    ShowMessage(params->get('type', 0), params->get('message', ''))
  elseif method == 'window/logMessage'
    # For the record, and there can be a lot of it.
    cl.log->add(params->get('message', ''))
    if len(cl.log) > 200
      remove(cl.log, 0, len(cl.log) - 201)
    endif
  elseif method == '$/progress'
    if !TookPartial(params)
      ShowProgress(cl, params)
    endif
  endif
enddef

# Per buffer, and only once a buffer really has a server: watching every
# buffer would pull this script in even when no server is ever used.
var global_hooked = false

def HookBuffer()
  b:lsp_listener = listener_add(OnChange, bufnr('%'), {text: true})
  augroup lsp_buf
    autocmd! * <buffer>
    autocmd BufUnload <buffer> Detach(expand('<abuf>')->str2nr())
    autocmd BufFilePre <buffer> BeforeRename(expand('<abuf>')->str2nr())
    autocmd BufFilePost <buffer> AfterRename(expand('<abuf>')->str2nr())
    autocmd BufWinEnter <buffer> FirePending(expand('<abuf>')->str2nr())
    autocmd BufWritePre <buffer> WillSave(expand('<abuf>')->str2nr())
    autocmd BufWritePost <buffer> DidSave(expand('<abuf>')->str2nr())
    autocmd CompleteChanged <buffer> OnCompleteChanged()
    autocmd CompleteDone <buffer> OnCompleteDone()
    autocmd CursorMoved <buffer> diag.EchoAtCursor()
    autocmd CursorMoved <buffer> hl.Clear(bufnr('%'))
    autocmd CursorMoved <buffer> HighlightLater()
    autocmd InsertEnter <buffer> StopHighlight()
    autocmd InsertEnter <buffer> RememberLineCount()
    # The marks are about the symbol as it was: an edit leaves them behind,
    # and a text property grows with what is typed inside it.
    autocmd InsertEnter,TextChanged <buffer> hl.Clear(bufnr('%'))
    autocmd TextChangedI <buffer> OnTypeFormat()
    autocmd TextChanged,BufEnter <buffer> InlayHints()
    autocmd TextChanged,BufEnter <buffer> CodeLenses()
    autocmd TextChanged,BufEnter <buffer> DocumentLinks()
    autocmd TextChanged,BufEnter <buffer> FoldingRanges()
    autocmd TextChanged,TextChangedI,TextChangedP,BufEnter <buffer> {
      SemanticLater()
    }
    autocmd TextChanged,InsertLeave,BufEnter <buffer> PullLater()
    autocmd TextChangedI,TextChangedP <buffer> {
      if Setting('diagnostics_in_insert')
        PullLater()
      endif
    }
    autocmd TextChangedI,TextChangedP <buffer> OnTextChanged()
    autocmd CursorMovedI <buffer> OnCursorMovedI()
    autocmd InsertLeave <buffer> CloseSignature()
  augroup END
  if !global_hooked
    # WinScrolled matches on the window ID, so it cannot be per buffer.  Both
    # of these do nothing until there is a client to ask.
    augroup lsp_global
      autocmd!
      autocmd VimLeavePre * Stop()
      autocmd WinScrolled * InlayLater()
      autocmd WinScrolled * SemanticLater()
      autocmd BufWritePre * BeforeWrite(expand('<afile>:p'))
      autocmd BufWritePost * AfterWrite(expand('<afile>:p'))
      autocmd FileChangedShellPost * {
        FileChanged(expand('<afile>:p'), WATCH_CHANGE, FILE_CHANGED)
      }
    augroup END
    global_hooked = true
  endif
enddef

# A name Vim itself takes for a URL: letters and dashes, then "://" or ":\\".
const URL_NAME = '^\a[[:alpha:]-]*:\%(//\|\\\\\)'

# Connect the current buffer to the server for its 'filetype', starting the
# server when this is the first buffer for that workspace.
export def Attach(loud: bool = false)
  # Read here as well as where a popup goes up, so that what cannot be read
  # is reported as the buffer is taken on.
  for popup in POPUPS
    PopupStyle(popup)
  endfor
  var bufnr = bufnr('%')
  var held: list<string> = getbufvar(bufnr, 'lsp_client_keys', [])
  if held->copy()->filter((_, key) => HasExited(key))->len() > 0
    # Taken on again, so that a server is started in place of the one gone.
    Detach(bufnr)
  elseif !held->empty()
    if loud
      echomsg 'lsp: this buffer already has a server'
    endif
    return
  endif
  var name = bufname(bufnr)
  if name->empty() || &buftype != ''
    if loud
      util.WarningMsg('this buffer is not a file')
    endif
    return
  endif
  if name =~ URL_NAME
    if loud
      util.WarningMsg('this buffer is not a local file')
    endif
    return
  endif
  var configs = ServersFor(&filetype)
  if configs->empty()
    if loud
      util.WarningMsg(printf('no server is set up for "%s"', &filetype))
    endif
    return
  endif

  # Every one of them is given the buffer: a server answers from the copy it
  # was handed, so one that is not told about the text cannot answer for it.
  var keys: list<string> = []
  for config in configs
    var root = util.FindRoot(name, config->get('rootPatterns', ['.git']))
    var rooted = !root->empty()
    if !rooted
      root = fnamemodify(name, ':p:h')
    endif
    var key = ClientFor(config.name, root)
    if key->empty()
      key = ClientKey(config.name, root)
      var fresh = lspclient.Start(config, root, OnReady,
        Setting('snippet'), HoverFormat())
      if fresh->empty()
        continue
      endif
      fresh.rooted = rooted
      clients[key] = fresh
    endif
    if index(keys, key) < 0
      keys->add(key)
    endif
  endfor
  if keys->empty()
    return
  endif
  b:lsp_client_keys = keys
  HookBuffer()

  for key in keys
    if clients[key].initialized
      DidOpen(clients[key], bufnr)
    else
      pending_open[key] = pending_open->get(key, []) + [bufnr]
    endif
  endfor
  if loud
    for key in keys
      echomsg printf('lsp: %s has this buffer, rooted at %s',
        clients[key].name, clients[key].root)
    endfor
  endif
enddef

export def Detach(bufnr: number = bufnr('%'))
  # A buffer may be let go of more than once, since the autocommand that
  # leads here stays with it; only the time it had a server is an event.
  var was_served = !getbufvar(bufnr, 'lsp_client_keys', [])->empty()
  # LspAttached never came for it, so neither does LspDetached.
  if pending_attached->has_key(bufnr)
    pending_attached->remove(bufnr)
    was_served = false
  endif
  var listener = getbufvar(bufnr, 'lsp_listener', 0)
  if listener > 0
    listener_remove(listener)
  endif
  DidClose(bufnr)
  if diag.Clear(bufnr)
    DiagChanged(bufnr)
  endif
  ForgetDiagnosticId(bufnr)
  ClearSnippet(bufnr)
  hl.Clear(bufnr)
  StopHighlight()
  inlay.Clear(bufnr)
  inlay.Forget(bufnr)
  lens.Clear(bufnr)
  link.Clear(bufnr)
  semtok.Clear(bufnr)
  semtok.Forget(bufnr)
  ForgetSemanticAsked(bufnr)
  UnsetFolding(bufnr)
  if bufexists(bufnr)
    var saved = getbufvar(bufnr, 'lsp_omnifunc_save', v:null)
    if type(saved) == v:t_string
      setbufvar(bufnr, '&omnifunc', saved)
      setbufvar(bufnr, 'lsp_omnifunc_save', v:null)
    endif
    setbufvar(bufnr, 'lsp_listener', 0)
    setbufvar(bufnr, 'lsp_client_keys', [])
    if was_served
      BufEvent('LspDetached', bufnr)
    endif
  endif
enddef

# Buffers with a server that ":file" or ":saveas" is renaming.
var renamed: dict<bool> = {}

# A server knows a document by its name, so the old one is closed and the
# buffer is taken on again under the new one.
def BeforeRename(bufnr: number)
  if !getbufvar(bufnr, 'lsp_client_keys', [])->empty()
    renamed[bufnr] = true
    Detach(bufnr)
  endif
enddef

def AfterRename(bufnr: number)
  if renamed->has_key(bufnr)
    renamed->remove(bufnr)
    Attach()
  endif
enddef

export def Stop(loud: bool = false)
  var running = len(clients)
  var lists = clients->values()->mapnew((_, cl) => cl.workspace_list)
    ->filter((_, id) => id != 0)->sort()->uniq()
  for [key, cl] in clients->items()
    # The buffers go back to what they were before the server took them on,
    # while it is still there to be told they are closed.
    for doc in cl.documents->values()
      Detach(doc.bufnr)
    endfor
    diag.Forget(key)->foreach((_, nr) => DiagChanged(nr))
    StopWorkspacePull(cl)
    lspclient.Stop(cl)
  endfor
  clients = {}
  adopted = {}
  pending_open = {}
  # What they reported goes from the lists with them.
  for id in lists
    RefreshWorkspaceList(id)
  endfor
  if loud
    echomsg running == 0 ? 'lsp: no server was running'
      : printf('lsp: %d server%s stopped', running,
        running == 1 ? '' : 's')
  endif
enddef

def TypeName(want: number): string
  return {[v:t_string]: 'a String', [v:t_number]: 'a Number',
    [v:t_bool]: 'true or false', [v:t_list]: 'a List',
    [v:t_dict]: 'a Dictionary'}->get(want, 'something else')
enddef

# True when "value" is of the type "want", with a Number taken where true or
# false is wanted.
def IsType(value: any, want: number): bool
  return type(value) == want
    || (want == v:t_bool && type(value) == v:t_number)
enddef

def CheckList(where: string, key: string, value: list<any>, needed: bool)
  if needed && value->empty()
    Complain(where, printf('"%s" is empty', key))
  endif
  for item in value
    if type(item) != v:t_string
      Complain(where, printf('"%s" holds what is not a String', key))
      break
    endif
  endfor
enddef

# What "use" holds: a feature this plugin knows, answered with true or false.
def CheckUse(where: string, use: dict<any>)
  var features = FEATURE_OF->values()
  for [feature, value] in use->items()
    if index(features, feature) < 0
      Complain(where, printf('"use" names no such feature as "%s"', feature))
    elseif type(value) != v:t_bool
      Complain(where, printf('"use.%s" takes true or false', feature))
    endif
  endfor
enddef

def CheckClientConfig()
  const WHERE = 'g:lsp_client_config'
  var conf = get(g:, 'lsp_client_config', {})
  if type(conf) != v:t_dict
    Complain(WHERE, 'is not a Dictionary')
    return
  endif
  for [key, value] in conf->items()
    if !DEFAULTS->has_key(key)
      Complain(WHERE, printf('has no such key as "%s"', key))
    elseif !IsType(value, type(DEFAULTS[key]))
      Complain(WHERE, printf('"%s" takes %s', key,
        TypeName(type(DEFAULTS[key]))))
    elseif key == 'hover_format' && index(HOVER_FORMATS, value) < 0
      Complain(WHERE, printf('"hover_format" takes "%s"',
        HOVER_FORMATS->join('" or "')))
    endif
  endfor
  for name in POPUPS
    var popup = conf->get(name, {})
    if type(popup) != v:t_dict
      continue          # reported already
    endif
    for [key, value] in popup->items()
      if !POPUP_KEYS->has_key(key)
        Complain(WHERE .. '.' .. name,
          printf('has no such key as "%s"', key))
      elseif type(value) != POPUP_KEYS[key]
        Complain(WHERE .. '.' .. name, printf('"%s" takes %s', key,
          TypeName(POPUP_KEYS[key])))
      endif
    endfor
    # And what "opt" holds.
    if type(popup->get('opt', '')) == v:t_string
      PopupStyle(name)
    endif
  endfor
enddef

def CheckServerList()
  var list = get(g:, 'lsp_server_list', [])
  if type(list) != v:t_list
    Complain('g:lsp_server_list', 'is not a List')
    return
  endif
  for i in range(len(list))
    var where = printf('g:lsp_server_list[%d]', i)
    var config = list[i]
    if type(config) != v:t_dict
      Complain(where, 'is not a Dictionary')
      continue
    endif
    for key in SERVER_NEEDED
      if !config->has_key(key)
        Complain(where, printf('has no "%s"', key))
      endif
    endfor
    for [key, value] in config->items()
      if !SERVER_KEYS->has_key(key)
        Complain(where, printf('has no such key as "%s"', key))
      elseif key == 'cmd' && type(value) == v:t_func
        # Called when the server starts.
        continue
      elseif type(value) != SERVER_KEYS[key]
        Complain(where, printf('"%s" takes %s', key,
          key == 'cmd' ? 'a List or a Funcref' : TypeName(SERVER_KEYS[key])))
      elseif SERVER_KEYS[key] == v:t_list
        CheckList(where, key, value, key != 'rootPatterns')
      elseif key == 'use'
        CheckUse(where, value)
      endif
    endfor
  endfor
enddef

# What is asked of the plugin, read again and reported in full.  The record
# of what has been reported is emptied first, so that this comes out the same
# every time it is asked.
export def ConfigCheck()
  complained = {}
  CheckClientConfig()
  CheckServerList()
  if complained->empty()
    echo 'lsp: the configuration is good'
  endif
enddef

# The entry a running server was started from, as g:lsp_server_list holds it
# now.  Empty where it has been taken out since.
def ServerNamed(name: string): dict<any>
  for config in get(g:, 'lsp_server_list', [])
    if config->get('name', '') == name
      return config
    endif
  endfor
  return {}
enddef

# A server that asks for its settings asks again when it hears this, so the
# notification carries nothing; what it comes back for is answered from the
# entry as it stands now.
export def ConfigReload()
  var told = 0
  for cl in clients->values()
    var config = ServerNamed(cl.name)
    if !config->empty()
      cl.config = config
    endif
    lspclient.Notify(cl, 'workspace/didChangeConfiguration',
      {settings: v:null})
    told += 1
  endfor
  echomsg told == 0 ? 'lsp: no server is running'
    : printf('lsp: %d server%s told', told,
      told == 1 ? '' : 's')
enddef

# Which server answers each feature of the current buffer: the order they were
# named in, what each of them offers and "use" come out together here.  Long
# enough that it is asked for rather than always shown.
def ShowAnswering()
  var bufnr = bufnr('%')
  var providers: dict<list<string>> = {}
  for [provider, feature] in FEATURE_OF->items()
    providers[feature] = providers->get(feature, []) + [provider]
  endfor
  var lines: list<string> = []
  for feature in providers->keys()->sort()
    var names: list<string> = []
    if feature == 'diagnostics'
      # Every server reports for itself; the reports are shown together.
      names = BufClients(bufnr)
        ->filter((_, cl) => cl.initialized && Uses(cl, feature))
        ->mapnew((_, cl) => cl.name)
    else
      for provider in providers[feature]
        var cl = ClientOffering(bufnr, provider)
        if !cl->empty() && index(names, cl.name) < 0
          names->add(cl.name)
        endif
      endfor
    endif
    if names->empty()
      continue
    endif
    var off = SETTING_OF->has_key(feature) && !Setting(SETTING_OF[feature])
    lines->add(printf('  %-18s %s%s', feature, names->join(', '),
      off ? printf('  (off: %s)', SETTING_OF[feature]) : ''))
  endfor
  if lines->empty()
    return
  endif
  var name = bufname(bufnr)
  # Not indented, so that it is not taken for a part of the last server.
  echo "\ncurrent buffer: "
    .. (name->empty() ? '[No Name]' : util.ShortPath(name))
  echo printf('  %-18s %s', 'feature', 'answered by')
  for line in lines
    echo line
  endfor
enddef

export def Status(answering: bool = false)
  var [editor, long] = exists('v:viai_versionlong')
    ? ['ViAI', eval('v:viai_versionlong')] : ['Vim', v:versionlong]
  echo printf('lsp.vim %s  (%s %d.%d.%04d)', VERSION, editor,
    long / 1000000, long / 10000 % 100, long % 10000)
  # A word about a setting is easily lost among what a server reports as it
  # starts.
  for text in complained->keys()->sort()
    echo 'lsp: ' .. text
  endfor
  if clients->empty()
    echo 'lsp: no server running'
    return
  endif
  for [key, cl] in clients->items()
    var buffers = len(cl.documents)
    var diagnostics = diag.CountFor(key)
    echo printf('%s@%s  %s  %d buffer%s  %d diagnostic%s%s', cl.name,
      util.ShortPath(cl.root),
      !cl.running ? 'exited' : cl.initialized ? 'ready' : 'starting',
      buffers, buffers == 1 ? '' : 's',
      diagnostics, diagnostics == 1 ? '' : 's', ServerVersion(cl, answering))
    # The root is named above already, so one folder is worth no list.
    if len(cl.folders) > 1
      for i in range(len(cl.folders))
        echo printf('%s%s', i == 0 ? '  folders: ' : '           ',
          util.ShortPath(cl.folders[i]))
      endfor
    endif
  endfor
  if answering
    ShowAnswering()
  endif
enddef

# What a server calls itself and its version, for the end of its line in
# ":LspStatus".  Unless "full" is set, the version is cut down to its number,
# as clangd puts its whole "--version" there.
def ServerVersion(cl: dict<any>, full: bool): string
  var name = cl.serverInfo->get('name', '')
  if type(name) == v:t_string && name == cl.name
    name = ''
  endif
  var version = cl.serverInfo->get('version', '')
  if !full && type(version) == v:t_string
    var number = version->matchstr('\d\+\%(\.\d\+\)\+')
    if !number->empty()
      version = number
    endif
  endif
  var words = [name, version]
    ->filter((_, w) => type(w) == v:t_string && !w->empty())
  return words->empty() ? '' : printf('  (%s)', words->join(' '))
enddef

# What ":LspWorkspaceFolderRemove" can be given: not the root it started on.
export def RemovableFolders(): list<string>
  var cl = FolderClient()
  if cl->empty()
    return []
  endif
  return copy(cl.folders)->filter((_, folder) => folder != cl.root)
enddef

# A folder joins the project of the current buffer, so that is the server it
# is added to or taken from.
def FolderClient(): dict<any>
  var here = BufClients(bufnr('%'))->filter((_, cl) => cl.initialized)
  if here->empty()
    util.WarningMsg('this buffer has no server')
    return {}
  endif
  for cl in here
    if TakesFolders(cl)
      return cl
    endif
  endfor
  util.WarningMsg(printf('%s does not take workspace folders', here[0].name))
  return {}
enddef

# A path as the folders are held: absolute, and without the trailing slash
# that would keep it from matching.
def AsFolder(path: string): string
  # ":p" ends a directory with a separator, a backslash on Windows.  What is
  # left has to be the folder itself: its tail is the name sent to a server.
  return fnamemodify(path, ':p')
    ->substitute(has('win32') ? '[\\/]\+$' : '/\+$', '', '')
enddef

export def WorkspaceFolderAdd(path: string)
  var cl = FolderClient()
  if cl->empty()
    return
  endif
  var dir = AsFolder(path->empty() ? getcwd() : path)
  if !isdirectory(dir)
    util.WarningMsg(dir .. ' is not a directory')
    return
  endif
  if index(cl.folders, dir) >= 0
    util.WarningMsg(dir .. ' is there already')
    return
  endif
  cl.folders->add(dir)
  # A file under it that is opened later finds this server again.
  adopted[dir] = ClientKey(cl.name, cl.root)
  lspclient.Notify(cl, 'workspace/didChangeWorkspaceFolders',
    {event: {added: [Folder(dir)], removed: []}})
  echomsg printf('lsp: %s now covers %s', cl.name, dir)
enddef

export def WorkspaceFolderRemove(path: string)
  var cl = FolderClient()
  if cl->empty()
    return
  endif
  var dir = AsFolder(path)
  # The root is in the client's key and in the "rootUri" the server was
  # given, so it stays for as long as the server does.
  if dir == cl.root
    util.WarningMsg(dir .. ' is what the server started on')
    return
  endif
  var at = index(cl.folders, dir)
  if at < 0
    util.WarningMsg(dir .. ' is not one of its folders')
    return
  endif
  remove(cl.folders, at)
  if adopted->get(dir, '') == ClientKey(cl.name, cl.root)
    remove(adopted, dir)
  endif
  lspclient.Notify(cl, 'workspace/didChangeWorkspaceFolders',
    {event: {added: [], removed: [Folder(dir)]}})
  echomsg printf('lsp: %s no longer covers %s', cl.name, dir)
enddef

def OfferedCommands(cl: dict<any>): list<string>
  var provider = Capability(cl, 'executeCommandProvider')
  var commands = type(provider) == v:t_dict ? provider->get('commands', []) : []
  return type(commands) == v:t_list
    ? commands->copy()->filter((_, c) => type(c) == v:t_string) : []
enddef

# What ":LspExecuteCommand" can be given.
export def ServerCommands(): list<string>
  var names: list<string> = []
  for cl in BufClients(bufnr('%'))->filter((_, cl) => cl.initialized)
    names += OfferedCommands(cl)
  endfor
  return names->sort()->uniq()
enddef

var executed = 0

export def ExecuteCommand(name: string)
  var here = BufClients(bufnr('%'))->filter((_, cl) => cl.initialized
    && index(OfferedCommands(cl), name) >= 0)
  if here->empty()
    util.WarningMsg(printf('no server for this buffer offers "%s"', name))
    return
  endif
  executed += 1
  # The work the command reports goes to the progress popup.
  lspclient.Request(here[0], 'workspace/executeCommand',
    {command: name, workDoneToken: 'lsp-execute-' .. executed}, (_) => {
      echomsg printf('lsp: %s is done', name)
    })
enddef

# The formats to name, the one "hover_format" asks for first: the protocol
# takes what the client can show, in the order it prefers.
def HoverFormat(): list<string>
  var first = Setting('hover_format')
  if index(HOVER_FORMATS, first) < 0
    first = HOVER_FORMATS[0]
  endif
  return [first] + HOVER_FORMATS->copy()->filter((_, f) => f != first)
enddef

# The filetype to draw a hover in: "markdown" for a MarkupContent that names
# it, the language of a MarkedString, empty otherwise.  A server names it, so
# anything but a filetype name is turned down.
def HoverFiletype(contents: any): string
  if type(contents) != v:t_dict
    return ''
  endif
  var ft = contents->get('kind', '') == 'markdown'
    ? 'markdown'
    : contents->get('language', '')
  return type(ft) == v:t_string && ft =~ '^\a[[:alnum:]._-]*$' ? ft : ''
enddef

# Take the popup away with <Esc>, or scroll it with the keys the completion
# info popup takes; every other key is left to Vim.
def HoverFilter(id: number, key: string): bool
  var name = keytrans(key)
  if name == '<Esc>'
    CloseHoverPopup()
    return true
  endif
  var keys = ''
  if name == '<C-S-Down>' || name == '<C-S-N>'
    keys = "\<C-E>"
  elseif name == '<C-S-Up>' || name == '<C-S-P>'
    keys = "\<C-Y>"
  elseif name == '<C-S-PageDown>'
    keys = "\<C-F>"
  elseif name == '<C-S-PageUp>'
    keys = "\<C-B>"
  else
    return false
  endif
  # A window scrolls past its last line to write there; a popup is only read.
  if keys == "\<C-E>" || keys == "\<C-F>"
    var pos = popup_getpos(id)
    if pos->get('lastline', 0) >= getbufinfo(winbufnr(id))[0].linecount
      return true
    endif
  endif
  win_execute(id, 'normal! ' .. keys)
  return true
enddef

# The popup the last hover, hint or link went into, there being one at a time.
var hover_popup = 0

# Close it, if it is still up.  The screen is put right here, since what takes
# the popup away does not always redraw.
def CloseHoverPopup()
  if !popup_getpos(hover_popup)->empty()
    popup_close(hover_popup)
    redraw
  endif
enddef

# A server may end what it writes with blank lines; they would be empty rows
# at the foot of the popup.
def Trimmed(lines: list<string>): list<string>
  var out = copy(lines)
  while !out->empty() && out[-1] =~ '^\s*$'
    remove(out, -1)
  endwhile
  return out
enddef

# The popup a hover, a hint or a link is shown in, drawn in the filetype the
# server named.  One still up from an earlier ask makes way for it, and what
# leaves the place it is about behind takes it away.
def HoverPopup(raw: list<string>, contents: any)
  var lines = Trimmed(raw)
  CloseHoverPopup()
  var options = POPUP_OPTIONS->extendnew(PopupStyle('hover_popup'))
  options.filter = HoverFilter
  options.filtermode = 'n'
  hover_popup = popup_atcursor(lines, options)
  augroup lsp_hover_popup
    autocmd!
    autocmd ModeChanged,WinLeave,WinScrolled,BufLeave,VimResized * ++once {
      CloseHoverPopup()
    }
  augroup END
  var ft = HoverFiletype(contents)
  if !ft->empty()
    win_execute(hover_popup, 'setlocal filetype=' .. ft)
  endif
enddef

# The character references markdown is written with, as the characters they
# name.
const ENTITIES = {
  amp: '&',
  apos: "'",
  gt: '>',
  lt: '<',
  nbsp: ' ',
  quot: '"',
}

def EntityChar(whole: string, name: string): string
  if name[0] == '#'
    var nr = name[1] ==? 'x' ? str2nr(name[2 : ], 16) : str2nr(name[1 : ])
    return nr > 0 ? nr2char(nr) : whole
  endif
  return ENTITIES->get(name, whole)
enddef

def Decoded(text: string): string
  return text->substitute('&\(#\d\+\|#[xX]\x\+\|\a\+\);',
    '\=EntityChar(submatch(0), submatch(1))', 'g')
enddef

# The "contents" of a hover reply is a string, a Dict, or a List of either.
# A string of its own is markdown, as is a MarkupContent that names it; a
# MarkedString with a language is code, and plaintext is the text itself.
def HoverText(contents: any): list<string>
  if type(contents) == v:t_string
    return Decoded(contents)->split("\n")
  endif
  if type(contents) == v:t_list
    var out: list<string> = []
    for item in contents
      out += HoverText(item)
    endfor
    return out
  endif
  if type(contents) == v:t_dict
    var text = contents->get('value', '')
    return (contents->get('kind', '') == 'markdown' ? Decoded(text) : text)
      ->split("\n")
  endif
  return []
enddef

def ReadyClient(provider: string, what: string): dict<any>
  var here = BufClients(bufnr('%'))->filter((_, cl) => cl.initialized)
  if here->empty()
    util.WarningMsg('no server for this buffer')
    return {}
  endif
  var cl = ClientOffering(bufnr('%'), provider)
  if cl->empty()
    util.WarningMsg('no server here offers ' .. what)
    return {}
  endif
  # Pending changes are normally sent just before the screen is updated, which
  # is after this request would go out.  Ask about the buffer the user sees.
  listener_flush(bufnr('%'))
  return cl
enddef

def CursorParams(encoding: string): dict<any>
  return {
    textDocument: {uri: util.PathToUri(bufname('%'))},
    position: util.CursorPosToLsp(encoding),
  }
enddef

export def Hover()
  var cl = ReadyClient('hoverProvider', 'hover')
  if cl->empty()
    return
  endif
  lspclient.Request(cl, 'textDocument/hover', CursorParams(cl.encoding),
    (result: any) => {
      if type(result) != v:t_dict
        util.WarningMsg('no information')
        return
      endif
      var lines = HoverText(result->get('contents', ''))
      if lines->empty()
        util.WarningMsg('no information')
        return
      endif
      HoverPopup(lines, result->get('contents', ''))
    })
enddef

# Kept and updated rather than made anew, since it stays up while the call is
# being typed.
var signature_popup = 0

# The completion menu is drawn at zindex 100, see |popup-menu|.  A signature
# is asked for while completing, so it has to sit above the menu.
const SIGNATURE_ZINDEX = 101

# Only the answer to the last question asked is still worth showing; see also
# "resolve_seq".
var signature_seq = 0

# One edit is seen twice when the menu opens right after it, as TextChangedI
# and again as TextChangedP, and the two keep separate marks of
# |b:changedtick|; so what was asked about is remembered here instead.
var signature_asked: list<any> = []

def CloseSignature()
  signature_seq += 1
  signature_asked = []
  if signature_popup > 0
    popup_close(signature_popup)
    signature_popup = 0
  endif
enddef

# Whether the signature popup is up.  One closed from outside, by
# popup_clear() among other ways, is let go of here.
def SignatureUp(): bool
  if signature_popup > 0 && popup_getpos(signature_popup)->empty()
    signature_popup = 0
  endif
  return signature_popup > 0
enddef

def DefineSignatureProp()
  if prop_type_get('LspSignatureActive')->empty()
    highlight default link LspSignatureActive PmenuSel
    prop_type_add('LspSignatureActive', {highlight: 'LspSignatureActive'})
  endif
enddef

# A parameter's "label" is either a substring of the signature or a pair of
# offsets into it, counted in "encoding" as the positions are.
def ActiveRange(signature: dict<any>, index: number,
    encoding: string): list<number>
  var params = signature->get('parameters', [])
  if index < 0 || index >= len(params)
    return []
  endif
  var label = signature->get('label', '')
  var plabel = params[index]->get('label', '')
  if type(plabel) == v:t_list && len(plabel) == 2
    var from = util.ColFromLsp(label, plabel[0], encoding) - 1
    var to = util.ColFromLsp(label, plabel[1], encoding) - 1
    return [from, to - from]
  endif
  if type(plabel) == v:t_string && !plabel->empty()
    var from = stridx(label, plabel)
    return from < 0 ? [] : [from, strlen(plabel)]
  endif
  return []
enddef

# The signature goes on the side of the cursor the completion menu is not
# using.  The menu opens below where there is room, so the signature goes
# above; with nothing above, right after "zt", under the menu is the one
# place left.

# What the popup costs beyond its text: a space either side, and a border all
# round where one was asked for.
const SIGNATURE_PADDING = [0, 1, 0, 1]  # top, right, bottom, left

def SignatureBorder(): number
  return PopupStyle('signature_popup')->has_key('border') ? 1 : 0
enddef

def BorderRows(): number
  return SignatureBorder() * 2 + SIGNATURE_PADDING[0] + SIGNATURE_PADDING[2]
enddef

def BorderCols(): number
  return SignatureBorder() * 2 + SIGNATURE_PADDING[1] + SIGNATURE_PADDING[3]
enddef

# The screen row the cursor was on when the signature was asked for.
# screenrow() answers about the menu rather than the cursor when called from
# CompleteChanged, so it is read once, here, and remembered.
var signature_row = 0
# The screen row of the line the call being typed opens on: the cursor's
# row, unless the "(" is on a line above.  The popup keeps clear of the
# whole call, not only of the cursor line.
var call_row = 0

# The position of the "(" that opens the call being typed, [lnum, col], or
# [0, 0] when there is none.
def CallOpen(): list<number>
  return searchpairpos('(', '', ')', 'bnW')
enddef

# Where the signature fits without covering the call or the menu.  Above the
# call is tried first, since that is where a call being typed is read from.
# Empty when neither side has room.
def ClearOfMenu(pum: dict<any>, need: number): dict<any>
  var last = &lines - &cmdheight
  var row = signature_row
  # The rows the menu covers.  pum_getpos() counts them from zero and
  # everything here counts from one; zero stands for "no menu".
  var mtop = pum->empty() ? 0 : pum.row + 1
  var mbot = pum->empty() ? 0 : pum.row + pum.height

  # Above: rows 1 to "bottom", which stops short of the menu when it is up
  # there too.
  var bottom = min([call_row - 1, mbot > 0 && mbot < row ? mtop - 1 : row - 1])
  if bottom >= need
    return {line: bottom, col: 'cursor', pos: 'botleft',
      maxheight: bottom - BorderRows()}
  endif
  # Below: "top" to the last row, starting past the menu when it is there.
  var top = mtop > row ? mbot + 1 : row + 1
  if last - top + 1 >= need
    return {line: top, col: 'cursor', pos: 'topleft',
      maxheight: last - top + 1 - BorderRows()}
  endif
  return {}
enddef

# How tall the popup will be: the text wrapped at the width it gets, plus the
# border.
def SignatureRows(text: string): number
  var width = SignatureWidth()
  return (strdisplaywidth(text) + width - 1) / width + BorderRows()
enddef

def SignatureWidth(): number
  # Never nothing, however narrow the window is.
  return max([1, &columns - BorderCols()])
enddef

# Above the call or below the cursor, with the room that side has.
def Side(up: bool, above: number, below: number): dict<any>
  return up
    ? {line: call_row - 1, col: 'cursor', pos: 'botleft',
      maxheight: max([1, above - BorderRows()])}
    : {line: 'cursor+1', col: 'cursor', pos: 'topleft',
      maxheight: max([1, below - BorderRows()])}
enddef

# The screen column to start the popup at, so that the name in the signature
# stands over the name of the call being typed.  Zero where there is no name
# to line up with, leaving the cursor to mark where it goes.
def SignatureCol(): number
  var open = CallOpen()
  if open[0] == 0
    return 0
  endif
  var name = matchstr(strpart(getline(open[0]), 0, open[1] - 1), '\k*$')
  if name->empty()
    return 0
  endif
  var pos = screenpos(win_getid(), open[0], open[1] - strlen(name))
  if pos->get('col', 0) == 0
    return 0
  endif
  # The text starts past what the popup is drawn with, so the popup starts
  # that much further left.
  return max([1, pos.col - SignatureBorder() - SIGNATURE_PADDING[3]])
enddef

# Both ways of placing it leave the column to this, so that the popup stands
# over the call however it got there.
def AtCall(where: dict<any>): dict<any>
  var col = SignatureCol()
  return where->empty() || col <= 0 ? where : where->extendnew({col: col})
enddef

def SignatureWhere(text: string): dict<any>
  signature_row = screenrow()
  var open = CallOpen()
  var open_row = open[0] == 0 ? 0
    : screenpos(win_getid(), open[0], open[1])->get('row', 0)
  call_row = open_row > 0 ? open_row : signature_row
  var need = SignatureRows(text)
  var above = call_row - 1
  var below = &lines - &cmdheight - signature_row

  var where: dict<any>
  var pum = pum_getpos()
  if !pum->empty()
    where = ClearOfMenu(pum, need)
    # An empty answer means the menu leaves room for none of it.  Part of it
    # beats none while the call is being typed, and MoveSignature() takes it
    # away once the menu is touched.
  endif
  if where->empty()
    # Above when the whole of it fits there, below when it fits there
    # instead, and the roomier side when neither does.  Where the menu will
    # open is not worth guessing at; MoveSignature() moves out of its way
    # once it is up.
    where = Side(above >= need || (below < need && above >= below),
      above, below)
  endif
  return AtCall(where)
enddef

# The menu may open after the signature is up.  Moving out of its way needs
# only the menu's own position, so this is safe from CompleteChanged.
def MoveSignature()
  if !SignatureUp()
    return
  endif
  var pum = pum_getpos()
  if pum->empty()
    return
  endif
  # Always placed again rather than only when it looks like an overlap: the
  # menu has just moved or grown, and where it ends up is what decides.
  var text = getbufline(winbufnr(signature_popup), 1)->get(0, '')
  var where = AtCall(ClearOfMenu(pum, SignatureRows(text)))
  if where->empty()
    # Nowhere left: the menu is the one being typed into.
    CloseSignature()
  else
    popup_move(signature_popup, where)
  endif
enddef

def ShowSignature(help: any, encoding: string)
  if type(help) != v:t_dict
    CloseSignature()
    return
  endif
  var signatures = help->get('signatures', [])
  if signatures->empty()
    CloseSignature()
    return
  endif
  var index = help->get('activeSignature', 0)
  var signature = signatures[index >= 0 && index < len(signatures) ? index : 0]
  var label = signature->get('label', '')
  if label->empty()
    CloseSignature()
    return
  endif

  # A signature may name the active parameter itself.
  var active = signature->get('activeParameter',
    help->get('activeParameter', -1))
  var range = ActiveRange(signature, active, encoding)
  var text: any = label
  if !range->empty()
    DefineSignatureProp()
    text = {text: label, props: [{col: range[0] + 1, length: range[1],
      type: 'LspSignatureActive'}]}
  endif

  var where = SignatureWhere(label)
  if where->empty()
    CloseSignature()
    return
  endif
  if SignatureUp()
    popup_settext(signature_popup, [text])
    popup_move(signature_popup, where)
  else
    signature_popup = popup_atcursor([text], {
      line: where.line,
      col: where.col,
      pos: where.pos,
      maxheight: where.maxheight,
      moved: [0, 0, 0],
      zindex: SIGNATURE_ZINDEX,
      padding: SIGNATURE_PADDING,
      maxwidth: SignatureWidth(),
    }->extend(PopupStyle('signature_popup')))
  endif
enddef

export def Signature()
  var cl = ReadyClient('signatureHelpProvider', 'signature help')
  if cl->empty()
    return
  endif
  signature_seq += 1
  var seq = signature_seq
  lspclient.Request(cl, 'textDocument/signatureHelp',
    CursorParams(cl.encoding), (result: any) => {
      if seq == signature_seq
        ShowSignature(result, cl.encoding)
      endif
    })
enddef

# Asked for after a character the server named as a trigger, and again on
# every change while the popup is up: what ends the call is the server
# answering with no signature at all.  TextChangedP is there because this has
# to work while the menu is up.
def OnTextChanged()
  if !Setting('signature_help')
    return
  endif
  var cl = ClientOffering(bufnr('%'), 'signatureHelpProvider')
  if cl->empty()
    return
  endif
  var provider = cl.capabilities->get('signatureHelpProvider', {})
  if type(provider) != v:t_dict
    return
  endif
  if !SignatureUp()
    var typed = strpart(getline('.'), 0, col('.') - 1)->slice(-1)
    if index(provider->get('triggerCharacters', []), typed) < 0
      return
    endif
  endif
  var here = [bufnr('%'), line('.'), col('.'), getline('.')]
  if here != signature_asked
    signature_asked = here
    Signature()
  endif
enddef

# The cursor can be taken out of the call without the text changing, and the
# popup is asked not to close on its own so that it lives through an argument
# being typed.
def OnCursorMovedI()
  if SignatureUp()
    OnTextChanged()
  endif
enddef

# A Location names its file in "uri" and a LocationLink in "targetUri".
def LocationUri(loc: dict<any>): string
  return loc->get('uri', loc->get('targetUri', ''))
enddef

def LocationRange(loc: dict<any>): dict<any>
  return loc->get('range', loc->get('targetSelectionRange',
    loc->get('targetRange', {})))
enddef

# A definition reply is a Location, a list of them, or a list of LocationLink.
def FirstLocation(result: any): dict<any>
  var item = type(result) == v:t_list ? result->get(0, {}) : result
  if type(item) != v:t_dict || item->empty()
    return {}
  endif
  return {uri: LocationUri(item), range: LocationRange(item)}
enddef

# Each file is read once however many locations fall in it, since the line is
# what places the column.  A "text" of its own overrides that line.
def LocationItems(result: any, encoding: string): list<dict<any>>
  var locs = type(result) == v:t_list ? result : [result]
  var lines: dict<list<string>> = {}
  var items: list<dict<any>> = []
  for loc in locs
    if type(loc) != v:t_dict
      continue
    endif
    var uri = LocationUri(loc)
    if uri->empty()
      continue
    endif
    var path = util.UriToPath(uri)
    if !lines->has_key(path)
      lines[path] = util.FileLines(path)
    endif
    var start = LocationRange(loc)->get('start', {})
    var lnum = start->get('line', 0) + 1
    var text = lines[path]->get(lnum - 1, '')
    items->add({
      filename: util.OpenName(path),
      lnum: lnum,
      col: util.ColFromLsp(text, start->get('character', 0), encoding),
      text: loc->get('text', text->trim()),
    })
  endfor
  return items
enddef

# The command modifiers that ask for a window of the jump's own.
const SPLIT_MODS = '\<\(aboveleft\|belowright\|botright\|horizontal'
  .. '\|leftabove\|rightbelow\|tab\|topleft\|vertical\)\>'

# Where a request is made from; by the time the answer comes the cursor may
# have moved.
def TagFrom(): dict<any>
  return {winid: win_getid(), item: {tagname: expand('<cword>'),
    from: [bufnr('%'), line('.'), col('.'), 0]}}
enddef

# So that CTRL-T leads back to where "from" was taken.
def PushTag(from: dict<any>)
  if win_id2win(from.winid) > 0
    settagstack(from.winid, {items: [from.item]}, 't')
  endif
enddef

# An entry gone to with <CR> leads back, with CTRL-T, to where the list was
# asked for: one step of the tag stack, which picking another entry reuses the
# way :tnext does.  A <CR> the quickfix window has mapped already is left
# alone.
def OpenTaggedList()
  copen
  var cr = maparg('<CR>', 'n', false, true)
  if cr->empty() || !cr.buffer
    nnoremap <buffer> <CR> <ScriptCmd>TaggedListEnter()<CR>
  endif
enddef

def TaggedListEnter()
  var ctx = getqflist({context: 0}).context
  execute $':{line('.')}cc'
  if type(ctx) != v:t_dict || !ctx->has_key('lsp_tag')
    return
  endif
  var item = ctx.lsp_tag
  var win = win_getid()
  var stack = gettagstack(win)
  var below = stack.curidx - 2
  var reuse = below >= 0 && stack.items[below].tagname == item.tagname
    && stack.items[below].from == item.from
  settagstack(win, {curidx: reuse ? below + 1 : stack.curidx,
    items: [item]}, 't')
enddef

# Whether ":edit" of another file is refused in the current window.
def EditRefused(): bool
  if &winfixbuf
    return true
  endif
  var info = getbufinfo('%')[0]
  return info.changed != 0 && len(info.windows) == 1
    && !(&bufhidden == 'hide' || &bufhidden->empty() && &hidden)
    && !&autowriteall && !&confirm
enddef

# Edit "path" in the current window.  Reports the error and returns false when
# that is refused.
def EditFile(path: string, mods: string = ''): bool
  if util.SamePath(path, bufname('%'))
    return true
  endif
  var cmd = mods .. ' edit ' .. fnameescape(util.OpenName(path))
  if !EditRefused()
    # Inside :try the message about a swap file would abort the command.
    execute cmd
    return true
  endif
  try
    execute cmd
  catch
    util.ErrorMsg(v:exception->substitute('^Vim(\a\+):', '', ''))
    return false
  endtry
  return true
enddef

# Four requests have this shape: what comes back is a place to go to.
def JumpTo(method: string, provider: string, what: string, mods: string)
  var cl = ReadyClient(provider, what)
  if cl->empty()
    return
  endif
  var from = TagFrom()
  lspclient.Request(cl, method, CursorParams(cl.encoding), (result: any) => {
    var loc = FirstLocation(result)
    if loc->empty()
      util.WarningMsg(what .. ' not found')
      return
    endif
    PushTag(from)
    # CTRL-O leads back too, where the jump stays in the file.
    normal! m'
    var path = util.UriToPath(loc.uri)
    if mods =~ SPLIT_MODS
      execute mods 'split' fnameescape(util.OpenName(path))
    elseif !EditFile(path, mods)
      return
    endif
    var [lnum, col] = util.PosFromLsp(bufnr('%'),
      loc->get('range', {})->get('start', {}), cl.encoding)
    cursor(lnum, col)
    normal! zv
    # A callback that moves the cursor leaves the status line as it was.
    redrawstatus
  })
enddef

export def Definition(mods: string = '')
  JumpTo('textDocument/definition', 'definitionProvider', 'the definition',
    mods)
enddef

export def Declaration(mods: string = '')
  JumpTo('textDocument/declaration', 'declarationProvider',
    'the declaration', mods)
enddef

export def TypeDefinition(mods: string = '')
  JumpTo('textDocument/typeDefinition', 'typeDefinitionProvider',
    'the type definition', mods)
enddef

export def Implementation(mods: string = '')
  JumpTo('textDocument/implementation', 'implementationProvider',
    'the implementation', mods)
enddef

# With no tags file to look in, v:null would only make Vim report that there
# is none; an empty list has it say the tag was not found instead.
def NoTags(): any
  return tagfiles()->empty() ? [] : v:null
enddef

# For 'tagfunc', which wants the list on the spot, hence RequestSync().  Only
# a jump from the cursor is answered; see |lsp-tagfunc|.
export def TagFunc(pattern: string, flags: string, _info: dict<any>): any
  # Completion comes with "c" as well, and "i" on top of it.
  if flags !~ 'c' || flags =~ 'i'
    return NoTags()
  endif
  var cl = ClientOffering(bufnr('%'), 'definitionProvider')
  if cl->empty()
    return NoTags()
  endif
  listener_flush(bufnr('%'))
  var result = lspclient.RequestSync(cl, 'textDocument/definition',
    CursorParams(cl.encoding), Setting('tagjump_timeout'))
  var items = LocationItems(result, cl.encoding)
  if items->empty()
    return NoTags()
  endif
  # A line number on its own would stop in the first column.
  return items->mapnew((_, it) => ({
    name: pattern,
    filename: it.filename,
    cmd: printf('call cursor(%d, %d)', it.lnum, it.col),
  }))
enddef

def BufLineCount(bufnr: number): number
  return getbufinfo(bufnr)->get(0, {})->get('linecount', 0)
enddef

# Edits are in the coordinates of the document before any are applied, so the
# later ones go first.  The protocol forbids them from overlapping.
def SortedEdits(edits: list<any>): list<any>
  return edits->copy()
    ->filter((_, e) => type(e) == v:t_dict)
    ->sort((a, b) => {
      var pa = a->get('range', {})->get('start', {})
      var pb = b->get('range', {})->get('start', {})
      var la = pa->get('line', 0)
      var lb = pb->get('line', 0)
      return la == lb ? pb->get('character', 0) - pa->get('character', 0)
        : lb - la
    })
enddef

# A range covers whole lines only by accident, so what is before it on its
# first line and after it on its last stays.
def EditLines(lines: list<string>, edit: dict<any>,
    encoding: string): list<string>
  var range = edit->get('range', {})
  var start = range->get('start', {})
  var last = range->get('end', {})
  var sl = start->get('line', 0)
  if sl < 0 || sl >= len(lines)
    return lines
  endif
  # An end past the last line means "to the end of the document".
  var el = last->get('line', 0)
  if el >= len(lines)
    el = len(lines) - 1
  endif
  if el < sl
    el = sl
  endif
  var head = strpart(lines[sl], 0,
    util.ColFromLsp(lines[sl], start->get('character', 0), encoding) - 1)
  var tail = strpart(lines[el],
    util.ColFromLsp(lines[el], last->get('character', 0), encoding) - 1)
  var before = sl > 0 ? lines[0 : sl - 1] : []
  var after = el + 1 < len(lines) ? lines[el + 1 : ] : []
  return before + split(head .. edit->get('newText', '') .. tail, "\n", true)
    + after
enddef

# How many lines the edits above "lnum" put in, less what they take out.
def LinesAdded(edits: list<any>, lnum: number): number
  var added = 0
  for edit in edits
    var range = edit->get('range', {})
    var sl = range->get('start', {})->get('line', 0)
    var el = range->get('end', {})->get('line', sl)
    if el < lnum - 1
      added += count(edit->get('newText', ''), "\n") - (el - sl)
    endif
  endfor
  return added
enddef

# Worked out on a copy and put back in one go, so a single undo takes all of
# it back.  The cursor goes along with the line it is on.
def ApplyTextEdits(bufnr: number, edits: list<any>, encoding: string)
  var lines = getbufline(bufnr, 1, '$')
  var sorted = SortedEdits(edits)
  for edit in sorted
    lines = EditLines(lines, edit, encoding)
  endfor
  # Read before the lines change, or the column is lost to whatever line ends
  # up in its place.
  var pos = bufnr == bufnr('%') ? getcurpos() : []
  var added = pos->empty() ? 0 : LinesAdded(sorted, pos[1])
  var was = BufLineCount(bufnr)
  setbufline(bufnr, 1, lines)
  if was > len(lines)
    deletebufline(bufnr, len(lines) + 1, was)
  endif
  if added != 0
    pos[1] += added
    setpos('.', pos)
  endif
enddef

# The line count at the last change, so that a line having been added tells
# the character typed was a newline.
var typed_lines: dict<number> = {}

def RememberLineCount()
  var bufnr = bufnr('%')
  typed_lines[string(bufnr)] = BufLineCount(bufnr)
enddef

def OnTypeFormat()
  var bufnr = bufnr('%')
  var lines = BufLineCount(bufnr)
  var grew = lines > typed_lines->get(string(bufnr), lines)
  typed_lines[string(bufnr)] = lines
  if !Setting('on_type_formatting')
    return
  endif
  var cl = ClientOffering(bufnr, 'documentOnTypeFormattingProvider')
  if cl->empty()
    return
  endif
  var provider = cl.capabilities->get('documentOnTypeFormattingProvider', {})
  if type(provider) != v:t_dict
    return
  endif
  # Text before the cursor was typed after the newline, so it is that which
  # was typed last; naming the newline here would send a position past it.
  var before = strpart(getline('.'), 0, col('.') - 1)
  var ch = grew && before =~ '^\s*$' ? "\n" : before->slice(-1)
  if ch->empty()
    return
  endif
  var triggers = [provider->get('firstTriggerCharacter', '')]
    + provider->get('moreTriggerCharacter', [])
  if index(triggers, ch) < 0
    return
  endif
  # The reply describes the buffer as it was asked about.
  var tick = getbufvar(bufnr, 'changedtick')
  var params = {
    textDocument: {uri: util.PathToUri(bufname(bufnr))},
    position: util.PosToLsp(bufnr, line('.'), col('.'), cl.encoding),
    ch: ch,
    options: {tabSize: shiftwidth(), insertSpaces: &expandtab ? true : false},
  }
  listener_flush(bufnr)
  lspclient.Request(cl, 'textDocument/onTypeFormatting', params, (result: any) => {
    if type(result) != v:t_list || result->empty()
        || getbufvar(bufnr, 'changedtick') != tick
        || bufnr != bufnr('%')
      return
    endif
    # An edit reaching the indent moves the text the cursor sits before, so
    # the cursor goes back in front of it rather than to its old column.
    var tail = strpart(getline('.'), col('.') - 1)
    ApplyTextEdits(bufnr, result, cl.encoding)
    var now = getline('.')
    var keep = strlen(now) - strlen(tail)
    if keep >= 0 && strpart(now, keep) == tail
      cursor(line('.'), keep + 1)
    endif
  })
enddef

export def Format(first: number, last: number)
  var bufnr = bufnr('%')
  # Asking about every line is what the whole buffer request is for; a server
  # may offer only one of the two.
  var whole = first <= 1 && last >= BufLineCount(bufnr)
  var cl = ReadyClient(whole ? 'documentFormattingProvider'
    : 'documentRangeFormattingProvider',
    whole ? 'formatting' : 'formatting a range')
  if cl->empty()
    return
  endif
  # The reply describes the buffer as it was asked about.
  var tick = getbufvar(bufnr, 'changedtick')
  var params: dict<any> = {
    textDocument: {uri: util.PathToUri(bufname(bufnr))},
    options: {tabSize: shiftwidth(), insertSpaces: &expandtab ? true : false},
  }
  if !whole
    params.range = {
      start: util.PosToLsp(bufnr, first, 1, cl.encoding),
      end: util.PosToLsp(bufnr, last, getline(last)->strlen() + 1,
        cl.encoding),
    }
  endif
  var method = whole ? 'textDocument/formatting'
    : 'textDocument/rangeFormatting'
  listener_flush(bufnr)
  # Waited for, so that a BufWritePre autocommand writes the result.
  var result = lspclient.RequestSync(cl, method, params,
    Setting('format_timeout'))
  # No edits is the answer for a buffer that is formatted already.
  if type(result) != v:t_list || result->empty()
    return
  endif
  if getbufvar(bufnr, 'changedtick') != tick
    util.WarningMsg('the buffer changed while formatting, nothing applied')
    return
  endif
  ApplyTextEdits(bufnr, result, cl.encoding)
enddef

# A rename reaches files the user never opened.
def LoadedBufnr(path: string): number
  var bufnr = bufadd(util.OpenName(path))
  if !bufloaded(bufnr)
    # Before loading, so that an autocommand can still take it off the list.
    setbufvar(bufnr, '&buflisted', true)
    bufload(bufnr)
  endif
  return bufnr
enddef

# Changes come as "documentChanges", which can also ask for files to be
# created, renamed or deleted, or as the older plain "changes".  Only changes
# to the text are understood; anything else gives up rather than applying half.
def WorkspaceEditFiles(edit: dict<any>): list<dict<any>>
  var out: list<dict<any>> = []
  var changes = edit->get('documentChanges', [])
  if type(changes) == v:t_list && !changes->empty()
    for change in changes
      if type(change) != v:t_dict || !change->has_key('edits')
        util.WarningMsg('the server wants to create or remove files, '
          .. 'which is not supported')
        return []
      endif
      out->add({uri: change->get('textDocument', {})->get('uri', ''),
        edits: change.edits})
    endfor
    return out
  endif
  for [uri, edits] in edit->get('changes', {})->items()
    out->add({uri: uri, edits: edits})
  endfor
  return out
enddef

# Returns how many files were touched.  Nothing is written; the buffers are
# left for the user to look at and save.
def ApplyWorkspaceEdit(edit: dict<any>, encoding: string): number
  var files = WorkspaceEditFiles(edit)
  var done = 0
  for file in files
    if file.uri->empty() || type(file.edits) != v:t_list || file.edits->empty()
      continue
    endif
    ApplyTextEdits(LoadedBufnr(util.UriToPath(file.uri)), file.edits, encoding)
    done += 1
  endfor
  return done
enddef

# The text a range covers, for a range that stays on one line, which is what
# a name is.
def TextInRange(bufnr: number, range: dict<any>, encoding: string): string
  var [lnum, col] = util.PosFromLsp(bufnr, range->get('start', {}), encoding)
  var [end_lnum, end_col] = util.PosFromLsp(bufnr, range->get('end', {}),
    encoding)
  if lnum != end_lnum || end_col <= col
    return ''
  endif
  return getbufline(bufnr, lnum)->get(0, '')->strpart(col - 1, end_col - col)
enddef

# What a "prepareRename" answer gives as the name: a placeholder of its own,
# the range it covers, or nothing at all, which means work it out here.
def Placeholder(result: any, encoding: string): string
  if type(result) != v:t_dict
    return ''
  endif
  var placeholder = result->get('placeholder', '')
  if type(placeholder) == v:t_string && !placeholder->empty()
    return placeholder
  endif
  var range = result->get('range', result)
  if type(range) == v:t_dict && range->has_key('start')
    return TextInRange(bufnr('%'), range, encoding)
  endif
  return ''
enddef

def AskAndRename(cl: dict<any>, newname: string, placeholder: string,
    params: dict<any>)
  var name = newname
  if name->empty()
    name = input('lsp: new name: ', placeholder)
    if name->empty()
      return
    endif
  endif
  params.newName = name
  lspclient.Request(cl, 'textDocument/rename', params, (result: any) => {
    if type(result) != v:t_dict || result->empty()
      util.WarningMsg('the server renamed nothing')
      return
    endif
    var done = ApplyWorkspaceEdit(result, cl.encoding)
    if done > 0
      echomsg printf('lsp: renamed to %s in %d file%s, not written yet',
        name, done, done == 1 ? '' : 's')
    endif
  })
enddef

# A server that offers "prepareProvider" is asked first: it answers with
# nothing where there is no name to rename, and otherwise names the text to
# start from, which beats |<cword>| where 'iskeyword' and the language part.
export def Rename(newname: string)
  var cl = ReadyClient('renameProvider', 'rename')
  if cl->empty()
    return
  endif
  # Where the cursor is now is what the rename is about, whatever it does
  # while the server is being asked.
  var params = CursorParams(cl.encoding)
  var provider = cl.capabilities.renameProvider
  if type(provider) != v:t_dict || !provider->get('prepareProvider', false)
    AskAndRename(cl, newname, expand('<cword>'), params)
    return
  endif
  lspclient.Request(cl, 'textDocument/prepareRename', params->copy(),
    (result: any) => {
      if result == v:null
        util.WarningMsg('there is no name to rename here')
        return
      endif
      var placeholder = Placeholder(result, cl.encoding)
      AskAndRename(cl, newname,
        placeholder->empty() ? expand('<cword>') : placeholder,
        params)
    })
enddef

# A reply holds Commands, CodeActions, or a mix.  A Command is run by the
# server; a CodeAction usually carries the edit it stands for.
def ActionTitle(action: dict<any>): string
  var title = action->get('title', '')
  if type(title) == v:t_string && !title->empty()
    return title
  endif
  # Falling back on the name of what it runs, which a CodeAction keeps in a
  # Dict of its own and a bare Command at the top level.
  var cmd = action->get('command', '')
  return type(cmd) == v:t_dict ? cmd->get('command', '')
    : type(cmd) == v:t_string ? cmd : ''
enddef

# Whether the server fills the rest of an item in when it is handed back.
# A code action announces it with "resolveSupport", the others with a flag.
def Resolves(cl: dict<any>, provider: string): bool
  var options = cl.capabilities->get(provider, {})
  if type(options) != v:t_dict
    return false
  endif
  return options->get('resolveProvider', false)
    || type(options->get('resolveSupport', 0)) == v:t_dict
enddef

def DoAction(cl: dict<any>, action: dict<any>)
  if action->has_key('edit')
    var done = ApplyWorkspaceEdit(action.edit, cl.encoding)
    if done > 0
      echomsg printf('lsp: %s, %d file%s changed and not written yet',
        ActionTitle(action), done, done == 1 ? '' : 's')
    endif
    return
  endif
  # A bare Command has the name at the top level, a CodeAction wrapping one
  # keeps it in "command".
  var cmd = action->get('command', {})
  var wrapped = type(cmd) == v:t_dict
  var name = wrapped ? cmd->get('command', '') : cmd
  if type(name) != v:t_string || name->empty()
    util.WarningMsg('the action holds neither a change nor a command')
    return
  endif
  # The changes come back through "workspace/applyEdit", which is what
  # OnRequest() is there for.
  lspclient.Request(cl, 'workspace/executeCommand', {
    command: name,
    arguments: wrapped ? cmd->get('arguments', [])
      : action->get('arguments', []),
  }, (_) => {
    echomsg printf('lsp: %s', ActionTitle(action))
  })
enddef

# An action may be handed over without the edit it stands for, worked out
# only for the one that is picked.  A bare Command has nothing to fill in.
def RunAction(cl: dict<any>, action: dict<any>)
  if type(action->get('command', {})) == v:t_string
      || action->has_key('edit') || !Resolves(cl, 'codeActionProvider')
    DoAction(cl, action)
    return
  endif
  lspclient.Request(cl, 'codeAction/resolve', action, (result: any) =>
    DoAction(cl, type(result) == v:t_dict && !result->empty()
    ? result : action))
enddef

export def CodeAction(first: number, last: number)
  var cl = ReadyClient('codeActionProvider', 'code actions')
  if cl->empty()
    return
  endif
  var bufnr = bufnr('%')
  var params = {
    textDocument: {uri: util.PathToUri(bufname(bufnr))},
    range: {
      start: util.PosToLsp(bufnr, first, 1, cl.encoding),
      end: util.PosToLsp(bufnr, last, getline(last)->strlen() + 1,
        cl.encoding),
    },
    context: {diagnostics: diag.ForRange(bufnr,
      ClientKey(cl.name, cl.root), first, last)},
  }
  lspclient.Request(cl, 'textDocument/codeAction', params, (result: any) => {
    var actions = type(result) == v:t_list
      ? result->copy()->filter((_, a) => type(a) == v:t_dict) : []
    if actions->empty()
      util.WarningMsg('the server offers nothing here')
      return
    endif
    # The reply arrives whenever the server is done, which is no moment to
    # wait for an answer on the command line.
    var options = MENU_OPTIONS->extendnew(PopupStyle('menu_popup'))
    options.callback = (_, idx) => {
      if idx > 0 && idx <= len(actions)
        RunAction(cl, actions[idx - 1])
      endif
    }
    popup_menu(actions->mapnew((_, a) => ActionTitle(a)), options)
  })
enddef

# Only the part of the file on screen.  Off by default: this puts text in the
# window that the file does not hold.
def InlayHints()
  if !Setting('inlay_hint')
    return
  endif
  var cl = ClientOffering(bufnr('%'), 'inlayHintProvider')
  if cl->empty() || lspclient.Declined(cl, 'textDocument/inlayHint')
    return
  endif
  var bufnr = bufnr('%')
  var last = line('w$')
  var params = {
    textDocument: {uri: util.PathToUri(bufname(bufnr))},
    range: {
      start: util.PosToLsp(bufnr, line('w0'), 1, cl.encoding),
      end: util.PosToLsp(bufnr, last, getline(last)->strlen() + 1,
        cl.encoding),
    },
  }
  listener_flush(bufnr)
  lspclient.Request(cl, 'textDocument/inlayHint', params, (result: any) => {
    if bufnr != bufnr('%')
      return
    endif
    inlay.Update(bufnr, type(result) == v:t_list ? result : [], cl.encoding)
  })
enddef

# Once scrolling has come to rest: holding down CTRL-E fires WinScrolled
# every few milliseconds, and only where it stops is worth asking about.
const INLAY_DELAY = 100

var inlay_timer = -1

def InlayLater()
  if inlay_timer != -1
    timer_stop(inlay_timer)
    inlay_timer = -1
  endif
  if !Setting('inlay_hint')
    return
  endif
  inlay_timer = timer_start(INLAY_DELAY, (_) => InlayHints())
enddef

# What the server worked out about the text, painted over the syntax
# highlighting.  Off by default: this recolors the buffer rather than adding
# to a corner of it.  The whole buffer is asked about where the server offers
# that, the part on screen where it does not, and an answer with a "resultId"
# is followed by a delta.

# The |b:changedtick| a full answer was asked for, by buffer: without it a
# buffer would be asked about again every time it is entered or scrolled.
var semantic_asked: dict<number> = {}

def ForgetSemanticAsked(bufnr: number)
  var key = string(bufnr)
  if semantic_asked->has_key(key)
    remove(semantic_asked, key)
  endif
enddef

# A server offers a request either with "true" or with a dictionary of what it
# can do about it.
def Offers(what: any): bool
  return type(what) == v:t_dict || (type(what) == v:t_bool && what)
enddef

def SemanticTokens()
  if !Setting('semantic_tokens')
    return
  endif
  var cl = ClientOffering(bufnr('%'), 'semanticTokensProvider')
  if cl->empty()
    return
  endif
  var provider = cl.capabilities->get('semanticTokensProvider', {})
  if type(provider) != v:t_dict
    return
  endif
  var bufnr = bufnr('%')
  var params: dict<any> = {textDocument: {uri: util.PathToUri(bufname(bufnr))}}
  var method: string
  var full = provider->get('full', false)
  if Offers(full)
    var tick = getbufvar(bufnr, 'changedtick', 0)
    if semantic_asked->get(string(bufnr), -1) == tick
      return
    endif
    semantic_asked[string(bufnr)] = tick
    var previous = semtok.ResultId(bufnr)
    if type(full) == v:t_dict && full->get('delta', false)
        && !previous->empty()
      method = 'textDocument/semanticTokens/full/delta'
      params.previousResultId = previous
    else
      method = 'textDocument/semanticTokens/full'
    endif
  elseif Offers(provider->get('range', false))
    var last = line('w$')
    params.range = {
      start: util.PosToLsp(bufnr, line('w0'), 1, cl.encoding),
      end: util.PosToLsp(bufnr, last, getline(last)->strlen() + 1,
        cl.encoding),
    }
    method = 'textDocument/semanticTokens/range'
  else
    return
  endif
  if lspclient.Declined(cl, method)
    return
  endif
  var legend = provider->get('legend', {})
  listener_flush(bufnr)
  lspclient.Request(cl, method, params, (result: any) => {
    if bufnr != bufnr('%')
      return
    endif
    if !semtok.Update(bufnr, legend, result, cl.encoding)
      # Nothing was painted, so the next thing that happens should ask again.
      ForgetSemanticAsked(bufnr)
    endif
  })
enddef

# Longer than the wait for the inlay hints: a whole buffer is being asked
# about, and a change made in Insert mode counts, so this is what keeps a
# line from being asked about once per keystroke.
const SEMANTIC_DELAY = 200

var semantic_timer = -1

def SemanticLater()
  if semantic_timer != -1
    timer_stop(semantic_timer)
    semantic_timer = -1
  endif
  if !Setting('semantic_tokens')
    return
  endif
  semantic_timer = timer_start(SEMANTIC_DELAY, (_) => SemanticTokens())
enddef

export def ToggleSemanticTokens()
  var on = !Setting('semantic_tokens')
  SetSetting('semantic_tokens', on)
  if on
    SemanticTokens()
  else
    # Every buffer, not just this one: they were painted while it was on.
    for info in getbufinfo({bufloaded: 1})
      semtok.Clear(info.bufnr)
      semtok.Forget(info.bufnr)
    endfor
    semantic_asked = {}
  endif
  echo 'lsp: semantic tokens ' .. (on ? 'on' : 'off')
enddef

# 'foldmethod' and 'foldexpr' are likely set to something already, so what was
# there is put back on the way out.
def SetFolding(bufnr: number)
  if !getbufvar(bufnr, 'lsp_fold_save', {})->empty()
    return
  endif
  setbufvar(bufnr, 'lsp_fold_save', {
    foldmethod: getbufvar(bufnr, '&foldmethod'),
    foldexpr: getbufvar(bufnr, '&foldexpr'),
  })
  setbufvar(bufnr, '&foldexpr', 'lsp#FoldExpr(v:lnum)')
  setbufvar(bufnr, '&foldmethod', 'expr')
enddef

def UnsetFolding(bufnr: number)
  fold.Clear(bufnr)
  if !bufexists(bufnr)
    return
  endif
  var saved = getbufvar(bufnr, 'lsp_fold_save', {})
  if type(saved) != v:t_dict || saved->empty()
    return
  endif
  setbufvar(bufnr, '&foldexpr', saved.foldexpr)
  setbufvar(bufnr, '&foldmethod', saved.foldmethod)
  setbufvar(bufnr, 'lsp_fold_save', {})
  # Going over to "manual" keeps the folds that are there, so the server's
  # would stay; a fold lives in a window, hence the walk.  Nothing of the
  # user's is lost: folds made by hand went when the method became "expr".
  if saved.foldmethod == 'manual'
    for winid in win_findbuf(bufnr)
      win_execute(winid, 'normal! zE')
    endfor
  endif
enddef

def FoldingRanges()
  if !Setting('folding')
    return
  endif
  var cl = ClientOffering(bufnr('%'), 'foldingRangeProvider')
  if cl->empty() || lspclient.Declined(cl, 'textDocument/foldingRange')
    return
  endif
  var bufnr = bufnr('%')
  listener_flush(bufnr)
  lspclient.Request(cl, 'textDocument/foldingRange',
    {textDocument: {uri: util.PathToUri(bufname(bufnr))}},
    (result: any) => {
      fold.Update(bufnr, type(result) == v:t_list ? result : [])
      SetFolding(bufnr)
      # The levels changed under 'foldexpr', which Vim does not know to ask
      # about again.
      if bufnr == bufnr('%')
        setbufvar(bufnr, '&foldmethod', 'expr')
      endif
    })
enddef

export def ToggleFolding()
  var on = !Setting('folding')
  SetSetting('folding', on)
  if on
    FoldingRanges()
  else
    for info in getbufinfo({bufloaded: 1})
      UnsetFolding(info.bufnr)
    endfor
  endif
  echo 'lsp: folding ' .. (on ? 'on' : 'off')
enddef

export def FoldExpr(lnum: number): string
  return fold.Expr(lnum)
enddef

# A hint carries more than the text it shows: a note about it, and the change
# that puts the hint into the file.  A server may leave those
# out until the hint is acted on, which is what "inlayHint/resolve" is for.
def WithHint(want: string, Use: func(dict<any>, string))
  var cl = ReadyClient('inlayHintProvider', 'inlay hints')
  if cl->empty()
    return
  endif
  if !Setting('inlay_hint')
    util.WarningMsg('the inlay hints are off')
    return
  endif
  var hint = inlay.At(bufnr('%'), line('.'), col('.'))
  if hint->empty()
    util.WarningMsg('no inlay hint on this line')
    return
  endif
  if hint->has_key(want) || !Resolves(cl, 'inlayHintProvider')
    Use(hint, cl.encoding)
    return
  endif
  lspclient.Request(cl, 'inlayHint/resolve', hint, (result: any) =>
    Use(type(result) == v:t_dict && !result->empty() ? result : hint,
      cl.encoding))
enddef

export def InlayHintApply()
  WithHint('textEdits', (hint: dict<any>, encoding: string) => {
    var edits = hint->get('textEdits', [])
    if type(edits) != v:t_list || edits->empty()
      util.WarningMsg('the hint has nothing to put in the file')
      return
    endif
    ApplyTextEdits(bufnr('%'), edits, encoding)
  })
enddef

export def InlayHintInfo()
  WithHint('tooltip', (hint: dict<any>, _: string) => {
    var lines = HoverText(hint->get('tooltip', ''))
    if lines->empty()
      util.WarningMsg('the hint holds nothing more')
      return
    endif
    HoverPopup(lines, hint->get('tooltip', ''))
  })
enddef

export def ToggleInlayHints()
  var on = !Setting('inlay_hint')
  SetSetting('inlay_hint', on)
  if on
    InlayHints()
  else
    # Every buffer, not just this one: they were put there while it was on.
    for info in getbufinfo({bufloaded: 1})
      inlay.Clear(info.bufnr)
      inlay.Forget(info.bufnr)
    endfor
  endif
  echo 'lsp: inlay hints ' .. (on ? 'on' : 'off')
enddef

# What the server reports about a line, shown above it.  Off by default:
# this puts text in the window that the file does not hold.
def CodeLenses()
  if !Setting('code_lens')
    return
  endif
  var cl = ClientOffering(bufnr('%'), 'codeLensProvider')
  if cl->empty() || lspclient.Declined(cl, 'textDocument/codeLens')
    return
  endif
  var bufnr = bufnr('%')
  listener_flush(bufnr)
  lspclient.Request(cl, 'textDocument/codeLens',
    {textDocument: {uri: util.PathToUri(bufname(bufnr))}}, (result: any) => {
      if bufnr != bufnr('%')
        return
      endif
      var lenses = type(result) == v:t_list ? result : []
      lens.Update(bufnr, lenses, cl.encoding)

      # A lens may arrive without the command it stands for, which is both its
      # text and what it runs, so the rest of it is asked for.
      if !Resolves(cl, 'codeLensProvider')
        return
      endif
      var left = 0
      for item in lenses
        if type(item) == v:t_dict && !item->has_key('command')
          left += 1
        endif
      endfor
      for i in range(len(lenses))
        if type(lenses[i]) != v:t_dict || lenses[i]->has_key('command')
          continue
        endif
        var at = i
        lspclient.Request(cl, 'codeLens/resolve', lenses[at], (full: any) => {
          if type(full) == v:t_dict && full->has_key('command')
            lenses[at] = full
          endif
          left -= 1
          if left == 0 && bufexists(bufnr)
            lens.Update(bufnr, lenses, cl.encoding)
          endif
        })
      endfor
    })
enddef

export def ToggleCodeLens()
  var on = !Setting('code_lens')
  SetSetting('code_lens', on)
  if on
    CodeLenses()
  else
    # Every buffer, not just this one: they were put there while it was on.
    for info in getbufinfo({bufloaded: 1})
      lens.Clear(info.bufnr)
    endfor
  endif
  echo 'lsp: code lens ' .. (on ? 'on' : 'off')
enddef

# Where a file leads somewhere else, marked so it can be gone to.  Off by
# default: the whole file is asked about, the way the code lenses are.
def DocumentLinks()
  if !Setting('document_link')
    return
  endif
  var cl = ClientOffering(bufnr('%'), 'documentLinkProvider')
  if cl->empty() || lspclient.Declined(cl, 'textDocument/documentLink')
    return
  endif
  var bufnr = bufnr('%')
  listener_flush(bufnr)
  lspclient.Request(cl, 'textDocument/documentLink',
    {textDocument: {uri: util.PathToUri(bufname(bufnr))}}, (result: any) => {
      if bufnr == bufnr('%')
        link.Update(bufnr, type(result) == v:t_list ? result : [], cl.encoding)
      endif
    })
enddef

export def ToggleDocumentLink()
  var on = !Setting('document_link')
  SetSetting('document_link', on)
  if on
    DocumentLinks()
  else
    # Every buffer, not just this one: they were marked while it was on.
    for info in getbufinfo({bufloaded: 1})
      link.Clear(info.bufnr)
    endfor
  endif
  echo 'lsp: document links ' .. (on ? 'on' : 'off')
enddef

# The link under the cursor, with what the server left out asked for first.
def WithLink(want: string, Use: func(dict<any>))
  var cl = ReadyClient('documentLinkProvider', 'document links')
  if cl->empty()
    return
  endif
  if !Setting('document_link')
    util.WarningMsg('the document links are off')
    return
  endif
  var bufnr = bufnr('%')
  var found = link.At(bufnr, line('.'), col('.'))
  if found->empty()
    util.WarningMsg('nothing here leads anywhere')
    return
  endif
  if found->has_key(want) || !Resolves(cl, 'documentLinkProvider')
    Use(found)
    return
  endif
  lspclient.Request(cl, 'documentLink/resolve', found, (result: any) => {
    var full = type(result) == v:t_dict && !result->empty() ? result : found
    link.Resolved(bufnr, found, full)
    Use(full)
  })
enddef

# A target is a URI: a file is opened here, anything else is left to
# |:URLOpen|.
export def OpenDocumentLink()
  WithLink('target', (found: dict<any>) => {
    var target = found->get('target', '')
    if target->empty()
      util.WarningMsg('the server did not report where this leads')
      return
    endif
    if target =~? '^file://'
      EditFile(util.UriToPath(target))
    else
      execute 'URLOpen ' .. target
    endif
  })
enddef

export def DocumentLinkInfo()
  WithLink('tooltip', (found: dict<any>) => {
    var lines = HoverText(found->get('tooltip', ''))
    if lines->empty()
      util.WarningMsg('the link holds nothing more')
      return
    endif
    HoverPopup(lines, found->get('tooltip', ''))
  })
enddef

# The ranges the file is built from, innermost first, so a selection can be
# grown to the next one out.  The chain is asked for once and stepped through
# from there; see |lsp-selection|.
var selection_asked = false

def SelectionStep(by: number)
  if select.Step(by) || selection_asked
    return
  endif
  if by < 0
    util.WarningMsg('there is nothing narrower')
    return
  endif
  var cl = ReadyClient('selectionRangeProvider', 'selection ranges')
  if cl->empty() || !cl.capabilities->get('selectionRangeProvider', false)
    return
  endif
  var bufnr = bufnr('%')
  var params = CursorParams(cl.encoding)
  selection_asked = true
  lspclient.Request(cl, 'textDocument/selectionRange',
    {textDocument: params.textDocument, positions: [params.position]},
    (result: any) => {
      selection_asked = false
      if bufnr != bufnr('%')
        return
      endif
      select.Remember(bufnr,
        type(result) == v:t_list ? result->get(0, {}) : {}, cl.encoding)
      if !select.Start()
        util.WarningMsg('the server found nothing to select here')
      endif
    })
enddef

export def SelectionExpand()
  SelectionStep(1)
enddef

export def SelectionShrink()
  SelectionStep(-1)
enddef

# A lens carries the command it stands for, so running it is running that.
export def RunCodeLens()
  var cl = ReadyClient('codeLensProvider', 'code lenses')
  if cl->empty()
    return
  endif
  var found = lens.ForLine(bufnr('%'), line('.'))
  if found->empty()
    util.WarningMsg('there is nothing on this line')
    return
  endif
  if len(found) == 1
    RunAction(cl, found[0])
    return
  endif
  var options = MENU_OPTIONS->extendnew(PopupStyle('menu_popup'))
  options.title = ' code lens '
  options.callback = (_, idx) => {
    if idx > 0 && idx <= len(found)
      RunAction(cl, found[idx - 1])
    endif
  }
  popup_menu(found->mapnew((_, l) =>
    l->get('command', {})->get('title', '')), options)
enddef

# Once the cursor has come to rest.  A timer of this plugin decides when that
# is, rather than 'updatetime': that one also drives the swap file, so it is
# not free to be set to what suits marking a symbol.
var highlight_timer = -1

def StopHighlight()
  if highlight_timer != -1
    timer_stop(highlight_timer)
    highlight_timer = -1
  endif
enddef

def HighlightLater()
  StopHighlight()
  if !Setting('document_highlight')
    return
  endif
  highlight_timer = timer_start(Setting('highlight_delay'),
    (_) => HighlightSymbol())
enddef

def HighlightSymbol()
  if !Setting('document_highlight')
    return
  endif
  var cl = ClientOffering(bufnr('%'), 'documentHighlightProvider')
  if cl->empty() || lspclient.Declined(cl, 'textDocument/documentHighlight')
    return
  endif
  var at = [bufnr('%'), line('.'), col('.')]
  lspclient.Request(cl, 'textDocument/documentHighlight',
    CursorParams(cl.encoding), (result: any) => {
      # The answer is about where the cursor was.
      if at != [bufnr('%'), line('.'), col('.')]
        return
      endif
      hl.Update(at[0], type(result) == v:t_list ? result : [], cl.encoding)
    })
enddef

export def References()
  var cl = ReadyClient('referencesProvider', 'references')
  if cl->empty()
    return
  endif
  var params = CursorParams(cl.encoding)
  # The declaration is a mention as well, so it belongs in the list.
  params.context = {includeDeclaration: true}
  var from = TagFrom()
  lspclient.Request(cl, 'textDocument/references', params, (result: any) => {
    var items = LocationItems(result, cl.encoding)
    if items->empty()
      util.WarningMsg('no references found')
      return
    endif
    setqflist([], ' ', {title: 'LSP references', items: items,
      quickfixtextfunc: util.ListText, context: {lsp_tag: from.item}})
    OpenTaggedList()
  })
enddef

# A SymbolInformation carries its place in "location"; a WorkspaceSymbol may
# give only the file.
def SymbolLocation(sym: dict<any>): dict<any>
  var loc = sym->get('location', {})
  if type(loc) != v:t_dict
    return {}
  endif
  var range = loc->get('range', {})
  if range->empty()
    range = {start: {line: 0, character: 0}}
  endif
  return {uri: loc->get('uri', ''), range: range}
enddef

# A SymbolKind is a number from 1 to 26, named the way the protocol names it.
#                    1         2         3         4         5         6
const SYMBOL_KINDS = ['File', 'Module', 'Namespace', 'Package', 'Class',
  'Method', 'Property', 'Field', 'Constructor', 'Enum', 'Interface',
  'Function', 'Variable', 'Constant', 'String', 'Number', 'Boolean',
  'Array', 'Object', 'Key', 'Null', 'EnumMember', 'Struct', 'Event',
  'Operator', 'TypeParameter']

# Worth more than the line the symbol sits on.
def SymbolText(sym: dict<any>): string
  var kind = sym->get('kind', 0)
  var name = kind >= 1 && kind <= len(SYMBOL_KINDS)
    ? SYMBOL_KINDS[kind - 1] : ''
  var container = sym->get('containerName', '')
  return (name->empty() ? '' : '[' .. name .. '] ')
    .. (container->empty() ? '' : container .. '::')
    .. sym->get('name', '')
enddef

# A reply about one file is a flat list of SymbolInformation or a tree of
# DocumentSymbol.  Both end up as one list, the depth showing as indent.
def FlattenSymbols(syms: any, depth: number, uri: string,
    out: list<dict<any>>)
  if type(syms) != v:t_list
    return
  endif
  for sym in syms
    if type(sym) != v:t_dict
      continue
    endif
    var where = sym->has_key('location') ? SymbolLocation(sym)
      : {uri: uri, range: sym->get('selectionRange', sym->get('range', {}))}
    if !where->get('uri', '')->empty()
      out->add(extend(where, {text: repeat('  ', depth) .. SymbolText(sym)}))
    endif
    FlattenSymbols(sym->get('children', []), depth + 1, uri, out)
  endfor
enddef

export def Outline()
  var cl = ReadyClient('documentSymbolProvider', 'symbols for a file')
  if cl->empty()
    return
  endif
  var uri = util.PathToUri(bufname('%'))
  lspclient.Request(cl, 'textDocument/documentSymbol',
    {textDocument: {uri: uri}}, (result: any) => {
      var locs: list<dict<any>> = []
      FlattenSymbols(result, 0, uri, locs)
      var items = LocationItems(locs, cl.encoding)
      if items->empty()
        util.WarningMsg('the server found no symbols here')
        return
      endif
      util.ShowList(Setting('location_list'), 'LSP symbols in this file',
        items)
    })
enddef

# What comes back holds the function at the other end and the places the call
# is written.  Those places are what one wants to go to, named after the
# function they sit in.
def CallLocations(calls: any, incoming: bool, here: string): list<dict<any>>
  var locs: list<dict<any>> = []
  for call in (type(calls) == v:t_list ? calls : [])
    if type(call) != v:t_dict
      continue
    endif
    var other = call->get(incoming ? 'from' : 'to', {})
    if type(other) != v:t_dict
      continue
    endif
    # An incoming call is written in the caller's file, an outgoing one in
    # this file.
    var uri = incoming ? other->get('uri', '') : here
    var text = SymbolText(other)
    for range in call->get('fromRanges', [])
      if type(range) == v:t_dict
        locs->add({uri: uri, range: range, text: text})
      endif
    endfor
  endfor
  return locs
enddef

def CallHierarchy(incoming: bool)
  var cl = ReadyClient('callHierarchyProvider', 'a call hierarchy')
  if cl->empty()
    return
  endif
  var here = util.PathToUri(bufname('%'))
  var from = TagFrom()
  lspclient.Request(cl, 'textDocument/prepareCallHierarchy',
    CursorParams(cl.encoding), (result: any) => {

      var items = type(result) == v:t_list ? result : []
      if items->empty() || type(items[0]) != v:t_dict
        util.WarningMsg('there is no call hierarchy here')
        return
      endif
      var what = incoming ? 'incoming' : 'outgoing'
      lspclient.Request(cl, 'callHierarchy/' .. what .. 'Calls',
        {item: items[0]}, (calls: any) => {

          var qf = LocationItems(CallLocations(calls, incoming, here),
            cl.encoding)
          if qf->empty()
            util.WarningMsg(incoming ? 'nothing calls this'
              : 'this calls nothing')
            return
          endif
          setqflist([], ' ', {title: 'LSP ' .. what .. ' calls: '
            .. items[0]->get('name', ''), items: qf,
            quickfixtextfunc: util.ListText, context: {lsp_tag: from.item}})
          OpenTaggedList()
        })
    })
enddef

export def IncomingCalls()
  CallHierarchy(true)
enddef

export def OutgoingCalls()
  CallHierarchy(false)
enddef

# An item names a type and where it is written; the name is the place
# worth going to.
def TypeLocations(types: any): list<dict<any>>
  var locs: list<dict<any>> = []
  for item in (type(types) == v:t_list ? types : [])
    if type(item) != v:t_dict
      continue
    endif
    var range = item->get('selectionRange', item->get('range', {}))
    if type(range) == v:t_dict && !range->empty()
      locs->add({uri: item->get('uri', ''), range: range,
        text: SymbolText(item)})
    endif
  endfor
  return locs
enddef

# One step at a time: what comes back are the types directly above or below
# the one asked about, so a further step means asking again from there.
def TypeHierarchy(up: bool)
  var cl = ReadyClient('typeHierarchyProvider', 'a type hierarchy')
  if cl->empty()
    return
  endif
  var from = TagFrom()
  lspclient.Request(cl, 'textDocument/prepareTypeHierarchy',
    CursorParams(cl.encoding), (result: any) => {
      var items = type(result) == v:t_list ? result : []
      if items->empty() || type(items[0]) != v:t_dict
        util.WarningMsg('there is no type hierarchy here')
        return
      endif
      var what = up ? 'supertypes' : 'subtypes'
      lspclient.Request(cl, 'typeHierarchy/' .. what, {item: items[0]},
        (types: any) => {
          var qf = LocationItems(TypeLocations(types), cl.encoding)
          if qf->empty()
            var msg = up ? 'nothing is above this one'
              : 'nothing is below this one'
            util.WarningMsg(msg)
            return
          endif
          setqflist([], ' ', {title: 'LSP ' .. what .. ': '
            .. items[0]->get('name', ''), items: qf,
            quickfixtextfunc: util.ListText, context: {lsp_tag: from.item}})
          OpenTaggedList()
        })
    })
enddef

export def SuperTypes()
  TypeHierarchy(true)
enddef

export def SubTypes()
  TypeHierarchy(false)
enddef

def NeedsRange(sym: any): bool
  if type(sym) != v:t_dict
    return false
  endif
  var loc = sym->get('location', {})
  return type(loc) == v:t_dict && type(loc->get('range', 0)) != v:t_dict
enddef

def ShowSymbols(query: string, syms: list<any>, encoding: string)
  var items = LocationItems(syms->mapnew((_, s) =>
    extend(SymbolLocation(s), {text: SymbolText(s)})), encoding)
  if items->empty()
    util.WarningMsg('no symbol matches ' .. query)
    return
  endif
  setqflist([], ' ', {title: 'LSP symbols: ' .. query, items: items,
    quickfixtextfunc: util.ListText})
  copen
enddef

export def Symbol(query: string)
  var cl = ReadyClient('workspaceSymbolProvider', 'workspace symbols')
  if cl->empty()
    return
  endif
  # An empty query means "everything" to the protocol.
  if query->empty()
    util.WarningMsg('a query is needed')
    return
  endif
  lspclient.Request(cl, 'workspace/symbol', {query: query}, (result: any) => {
    var syms = type(result) == v:t_list ? result : []

    # A symbol may arrive with the file it is in but not the place in it, so
    # that the server only works that out for what is looked at.  Without the
    # range there is nowhere to jump to, so the rest of it is asked for.
    var left = 0
    if Resolves(cl, 'workspaceSymbolProvider')
      for sym in syms
        if NeedsRange(sym)
          left += 1
        endif
      endfor
    endif
    if left == 0
      ShowSymbols(query, syms, cl.encoding)
      return
    endif
    for i in range(len(syms))
      if !NeedsRange(syms[i])
        continue
      endif
      var at = i
      lspclient.Request(cl, 'workspaceSymbol/resolve', syms[at],
        (full: any) => {
          if type(full) == v:t_dict && !NeedsRange(full)
            syms[at] = full
          endif
          left -= 1
          if left == 0
            ShowSymbols(query, syms, cl.encoding)
          endif
        })
    endfor
  })
enddef

# A CompletionItemKind is a number from 1 to 25 and "kind" is a single letter,
# so the letters are indexed by that number.
#                     1234567890123456789012345
const KIND_LETTERS = ' tfffmvcimpuvekSCFrDEdsVoT'
const KIND_VALUE = 12

def ItemKind(item: dict<any>): string
  var kind = item->get('kind', 0)
  return kind > 0 && kind < strlen(KIND_LETTERS) ? KIND_LETTERS[kind] : ''
enddef

def IsSnippet(item: dict<any>): bool
  return item->get('insertTextFormat', 1) == 2
enddef

# Omni completion can only replace the word before the cursor, so only the
# "newText" of a "textEdit" is taken.
def ItemText(item: dict<any>): string
  var edit = item->get('textEdit', {})
  if type(edit) == v:t_dict && edit->has_key('newText')
    return edit.newText
  endif
  return item->get('insertText', item->get('label', ''))
enddef

# What a tab stop looks like, and what an escaped character looks like.
const STOP_PAT = '\\[$}\\]\|\${\d\+:[^}]*}\|\${\d\+|[^|]*|}\|\${\d\+}\|\$\d\+'

# A snippet is text with tab stops in it: "$1", "${2:a name}" and "$0", where
# the cursor ends up last of all.  Returns the text, with what the stops
# stand for left in it, and the stops in the order they are stepped through.
def ExpandSnippet(snippet: string): list<any>
  var out = ''
  var at = 0
  var stops: list<dict<number>> = []
  while true
    var [found, from, to] = matchstrpos(snippet, STOP_PAT, at)
    if from < 0
      out ..= strpart(snippet, at)
      break
    endif
    out ..= strpart(snippet, at, from - at)
    at = to
    if found[0] == '\'
      out ..= found[1]
      continue
    endif
    var start = strlen(out)
    if found =~ '^\${\d\+:'
      out ..= matchstr(found, '^\${\d\+:\zs.*\ze}$')
    elseif found =~ '^\${\d\+|'
      # One of several, with no way to pick: the first is as good as any.
      out ..= matchstr(found, '^\${\d\+|\zs[^,|]*')
    endif
    # The order to step through them in: by number, with "$0" last of all.
    # Two under the same number keep the order they were written in; they are
    # not tied to one another.
    var nr = str2nr(matchstr(found, '\d\+'))
    stops->add({at: start, len: strlen(out) - start,
      key: (nr == 0 ? 100000 : nr) * 1000 + len(stops)})
  endwhile
  return [out, stops->sort((a, b) => a.key - b.key)]
enddef

def ItemWord(item: dict<any>): string
  var text = ItemText(item)
  if IsSnippet(item)
    # The menu can only put in one line; the rest follows once it is taken.
    text = split(ExpandSnippet(text)[0], "\n", true)[0]
  endif
  # For an edit taking in text before the word, "<b" becoming "<buffer>",
  # only what follows that text: Vim narrows the menu down by the word.
  var lead = EditLead(item)
  if lead != '' && strpart(text, 0, strlen(lead)) == lead
    return strpart(text, strlen(lead))
  endif
  return text
enddef

def ItemInfo(item: dict<any>): string
  var lines = HoverText(item->get('documentation', ''))
  var detail = item->get('detail', '')
  if !detail->empty()
    lines = [detail] + (lines->empty() ? [] : ['']) + lines
  endif
  return lines->join("\n")
enddef

# The whole item is kept in "user_data" for "completionItem/resolve", which
# needs back the item it produced.  Vim makes the info popup only for an item
# that has info, so one that a server would fill in later gets a blank to
# begin with.
def ToCompleteItem(item: dict<any>, resolvable: bool): dict<any>
  var info = ItemInfo(item)
  return {
    word: ItemWord(item),
    # A server may pad the label; clangd puts a space where a return type
    # would go, which shifts every entry in the menu.
    abbr: item->get('label', '')->trim(),
    kind: ItemKind(item),
    menu: item->get('detail', '')->substitute("\n", ' ', 'g'),
    info: info->empty() && resolvable ? ' ' : info,
    dup: 1,
    user_data: item,
  }
enddef

# The server is given the position and not the word, so the word still has to
# be honoured here, fuzzily with "fuzzy" in 'completeopt'.  An edit starting
# before the word is also matched with the text typed from its start.
def ItemMatches(item: dict<any>, base: string): bool
  if base->empty()
    return true
  endif
  var against = item->get('filterText', item->get('label', ''))
  var typed = EditLead(item) .. base
  if &completeopt =~ '\<fuzzy\>'
    return !matchfuzzy([against], base)->empty()
      || !matchfuzzy([against], typed)->empty()
  endif
  against = against->tolower()
  return against->stridx(base->tolower()) == 0
    || against->stridx(typed->tolower()) == 0
enddef

def CompletionTrigger(cl: dict<any>, typed: string): bool
  var provider = cl.capabilities->get('completionProvider', {})
  return type(provider) == v:t_dict
    && index(provider->get('triggerCharacters', []), typed) >= 0
enddef

# 'omnifunc' for a buffer with a server, see |complete-functions|.
# Whether the last answer was cut short.
var completion_incomplete = false

# Why the server is being asked, as the protocol counts it.
const TRIGGER_INVOKED = 1
const TRIGGER_CHARACTER = 2
const TRIGGER_INCOMPLETE = 3

def CompletionContext(cl: dict<any>, before: string): dict<any>
  if completion_incomplete
    return {triggerKind: TRIGGER_INCOMPLETE}
  endif
  var typed = before->slice(-1)
  if complete_info(['auto']).auto && CompletionTrigger(cl, typed)
    return {triggerKind: TRIGGER_CHARACTER, triggerCharacter: typed}
  endif
  return {triggerKind: TRIGGER_INVOKED}
enddef

# What Vim completes "before" to on the command line, for a server that asks
# for it; see |lsp-cmdline-completion|.  Vim may replace more than the word,
# "src/ma" with "src/main.c" for one, and only what follows the word goes in.
def CmdlineItems(before: string): list<dict<any>>
  # Too slow there to do as the user types.
  if (has('win32') || has('win32unix') || exists('$WSLENV'))
      && getcompletiontype(before) == 'shellcmd'
    return []
  endif
  var save_wildoptions = &wildoptions
  # "fuzzy" would have the matches not start with what was typed.
  &wildoptions = ''
  var found: list<string> = []
  try
    found = getcompletion(before, 'cmdline')
  catch
  finally
    &wildoptions = save_wildoptions
  endtry
  var chunk = strlen(matchstr(strpart(before, 0, started.word), '\S*$'))
  var items: list<dict<any>> = []
  for match in found
    for from in range(started.word - chunk, started.word)
      if stridx(match, strpart(before, from)) == 0
        # Marked as a Value, so as not to look like a word of the buffer.
        items->add({word: strpart(match, started.word - from), abbr: match,
          kind: KIND_LETTERS[KIND_VALUE], dup: 1})
        break
      endif
    endfor
  endfor
  return items
enddef

export def OmniFunc(findstart: number, base: string): any
  var cl = ClientOffering(bufnr('%'), 'completionProvider')
  if cl->empty()
    return findstart ? -3 : []
  endif

  if findstart
    # For FixWiderEdit(), once the item is taken.
    started = {
      lnum: line('.'),
      line: getline('.'),
      cursor: col('.') - 1,
      encoding: cl.encoding,
    }
    var before = strpart(started.line, 0, started.cursor)
    started.word = strlen(before) - strlen(matchstr(before, '\k*$'))
    # Where Vim asked on its own, a word to go on or a character the server
    # named as a trigger is what makes it a place to complete.
    if complete_info(['auto']).auto && started.word == started.cursor
        && !CompletionTrigger(cl, before->slice(-1))
      completion_incomplete = false
      return -3
    endif
    return started.word
  endif

  listener_flush(bufnr('%'))
  var timeout = Setting('completion_timeout')
  var before = strpart(started->get('line', ''), 0, started->get('cursor', 0))
  var params = CursorParams(cl.encoding)
  params.context = CompletionContext(cl, before)
  var result = lspclient.RequestSync(cl, 'textDocument/completion',
    params, timeout)
  var items: list<any> = []
  var incomplete = false
  if type(result) == v:t_dict
      && result->get('cmdlineCompletion', false) == true
    completion_incomplete = false
    return CmdlineItems(before)
  endif
  if type(result) == v:t_dict
    items = result->get('items', [])
    incomplete = result->get('isIncomplete', false)
  elseif type(result) == v:t_list
    items = result
  endif
  completion_incomplete = incomplete
  var words = items->filter((_, it) => type(it) == v:t_dict
    && ItemMatches(it, base))
    ->mapnew((_, it) => ToCompleteItem(it, ResolveProvider(cl)))
  # What was cut short is asked for again as the word grows.
  return incomplete ? {words: words, refresh: 'always'} : words
enddef

# A server may leave the documentation out and produce it only for the item
# looked at, so the info popup is filled in as the answers arrive; see
# |complete-popuphidden|.  The counter drops a reply for an item no longer
# selected.
var resolve_seq = 0

def ResolveProvider(cl: dict<any>): bool
  var provider = cl.capabilities->get('completionProvider', {})
  return type(provider) == v:t_dict
    && provider->get('resolveProvider', false)
enddef

def ShowInfo(text: string)
  var id = popup_findinfo()
  if id <= 0
    return
  endif
  popup_settext(id, text->split("\n"))
  popup_show(id)
enddef

def OnCompleteChanged()
  diag.Redraw(bufnr('%'), line('.'))
  MoveSignature()
  resolve_seq += 1
  var item = v:event->get('completed_item', {})->get('user_data', {})
  if type(item) != v:t_dict || item->empty()
    return
  endif

  # Shown at once, so the popup is never empty while the round trip is in
  # flight.
  var known = ItemInfo(item)
  if !known->empty()
    ShowInfo(known)
  endif

  var cl = ClientOffering(bufnr('%'), 'completionProvider')
  if cl->empty() || !ResolveProvider(cl) || item->has_key('documentation')
    return
  endif
  var seq = resolve_seq
  lspclient.Request(cl, 'completionItem/resolve', item, (result: any) => {
    if type(result) != v:t_dict || seq != resolve_seq
      return
    endif
    var info = ItemInfo(result)
    if !info->empty()
      ShowInfo(info)
    elseif popup_findinfo() > 0
      # Nothing came for the blank that was put there.
      popup_hide(popup_findinfo())
    endif
  })
enddef

# Where the running completion started from: the line as it was, the cursor in
# it, and the byte the word begins at.
var started: dict<any> = {}

# The stops of the snippet that was last put in are marked in the buffer, so
# that they move along with what is typed over them.
const STOP_TYPE = 'LspSnippetStop'

var stop_type_added = false

def AddStopType()
  if !stop_type_added
    if prop_type_get(STOP_TYPE)->empty()
      prop_type_add(STOP_TYPE, {})
    endif
    stop_type_added = true
  endif
enddef

export def ClearSnippet(bufnr: number = bufnr('%'))
  if stop_type_added && bufexists(bufnr)
    prop_remove({bufnr: bufnr, type: STOP_TYPE, all: true})
  endif
enddef

# The keys that step to the next stop of the snippet that was put in, or back
# to the one before.  What a stop stands for is selected, so that it is typed
# over.  An empty string means there was nowhere to go, which lets a mapping
# fall back on what its key does otherwise: >vim
#       inoremap <expr> <Tab> lsp.SnippetKeys(1) ?? "\<Tab>"
export def SnippetKeys(dir: number = 1): string
  if !stop_type_added
    return ''
  endif
  var found = prop_list(1, {bufnr: bufnr('%'), end_lnum: line('$'),
    types: [STOP_TYPE]})
  var at = get(b:, 'lsp_snippet_at', 0)
  var next: dict<any> = {}
  for stop in found
    if (dir > 0 ? stop.id > at : stop.id < at)
        && (next->empty()
        || (dir > 0 ? stop.id < next.id : stop.id > next.id))
      next = stop
    endif
  endfor
  if next->empty()
    return ''
  endif
  b:lsp_snippet_at = next.id
  # Normal mode first, so that the column is the one that was worked out and
  # not what leaving Insert mode makes of it.
  var keys = printf("\<C-\>\<C-n>:call cursor(%d, %d)\<CR>",
    next.lnum, next.col)
  if next.length <= 0
    # cursor() cannot go past the last byte, so the far end needs "a".
    return keys .. (next.col > strlen(getline(next.lnum)) ? 'a' : 'i')
  endif
  var over = strpart(getline(next.lnum), next.col - 1, next.length)
    ->strchars()
  return keys .. 'v' .. (over > 1 ? printf('%dl', over - 1) : '') .. "\<C-g>"
enddef

# Where a byte of the text ends up once it has been put in at "lnum" and
# "from"; "head" is what stays in front of it on that line.
def TextPos(lnum: number, head: string, text: string, at: number): list<number>
  var before = head .. strpart(text, 0, at)
  var nl = strridx(before, "\n")
  return [lnum + count(before, "\n"),
    nl < 0 ? strlen(before) + 1 : strlen(before) - nl]
enddef

# Puts "text" in place of the bytes from "from" to "to" of line "lnum", marks
# the stops, and leaves the cursor on the first of them.  The change belongs
# to the keystroke that took the item, hence the |:undojoin|.
def PutText(lnum: number, from: number, to: number, text: string,
    stops: list<dict<number>> = [])
  var line = getline(lnum)
  var head = strpart(line, 0, from)
  var tail = strpart(line, to)
  var lines = split(text, "\n", true)
  lines[0] = head .. lines[0]
  lines[-1] = lines[-1] .. tail
  try
    undojoin
  catch
  endtry
  setline(lnum, lines[0])
  if len(lines) > 1
    append(lnum, lines[1 : ])
  endif

  ClearSnippet()
  # The stops of the one before are gone, and so is how far it was stepped.
  b:lsp_snippet_at = 0
  if !stops->empty()
    AddStopType()
  endif
  var id = 0
  for stop in stops
    id += 1
    var [at_lnum, at_col] = TextPos(lnum, head, text, stop.at)
    try
      prop_add(at_lnum, at_col, {type: STOP_TYPE, id: id, length: stop.len})
    catch /E96[4-6]/
    endtry
  endfor
  var [to_lnum, to_col] = TextPos(lnum, head, text,
    stops->empty() ? strlen(text) : stops[0].at)
  cursor(to_lnum, to_col)
enddef

# Where the edit of "item" starts in the line completion started on, when that
# is before the word; -1 otherwise.
def EditFrom(item: dict<any>): number
  var edit = item->get('textEdit', {})
  if started->empty() || type(edit) != v:t_dict || !edit->has_key('range')
    return -1
  endif
  var first = edit.range->get('start', {})
  if first->get('line', -1) != started.lnum - 1
    return -1
  endif
  var from = util.ColFromLsp(started.line, first->get('character', 0),
    started->get('encoding', 'utf-16')) - 1
  return from < started.word ? from : -1
enddef

# The text an edit takes in before the word, "" for one that does not.
def EditLead(item: dict<any>): string
  var from = EditFrom(item)
  return from < 0 ? '' : strpart(started.line, from, started.word - from)
enddef

# A server answers against the line as it was when it was asked, and the
# request goes out from the column completion starts at.  So an edit starting
# there is the word and no more; one starting before it reaches further back
# than completion can, "obj->fie" becoming "obj.field" for instance.
def FixWiderEdit(item: dict<any>): bool
  var from = EditFrom(item)
  if from < 0 || line('.') != started.lnum
    return false
  endif

  var raw = ItemText(item)
  var [text, stops] = IsSnippet(item) ? ExpandSnippet(raw) : [raw, []]
  try
    undojoin
  catch
  endtry
  # The line as it was, so that what completion put in goes with the word.
  setline(started.lnum, started.line)
  PutText(started.lnum, from, started.cursor, text, stops)
  return true
enddef

# The menu put in the first line of the snippet; the rest of it goes in here,
# and the cursor goes where the first stop was.
def FinishSnippet(item: dict<any>, word: string)
  var lnum = line('.')
  var to = col('.') - 1
  var from = to - strlen(word)
  # Only what the menu is known to have put in is replaced.
  if word->empty() || from < 0
      || strpart(getline(lnum), from, strlen(word)) != word
    return
  endif
  var [text, stops] = ExpandSnippet(ItemText(item))
  PutText(lnum, from, to, text, stops)
enddef

def OnCompleteDone()
  diag.Redraw(bufnr('%'), line('.'))
  resolve_seq += 1
  # The next completion is its own, whatever the server returned for this one.
  completion_incomplete = false

  # An item may come with edits elsewhere in the file, usually an include to
  # add.  Omni completion puts in the word and knows nothing of the rest.
  var item = v:completed_item->get('user_data', {})
  if type(item) != v:t_dict
    started = {}
    return
  endif
  FixWiderEdit(item)
  # Read before the state is dropped: the edits below are counted the way
  # the server they came from counts.
  var started_encoding = started->get('encoding', 'utf-16')
  started = {}
  if IsSnippet(item)
    FinishSnippet(item, v:completed_item->get('word', ''))
  endif

  var edits = item->get('additionalTextEdits', [])
  if type(edits) != v:t_list || edits->empty()
    return
  endif
  # They never overlap what completion touched, so they apply as they are.
  # After the event, to stay out of whatever the completion is still doing.
  var bufnr = bufnr('%')
  timer_start(0, (_) => {
    ApplyTextEdits(bufnr, edits, started_encoding)
    # An import put in above the call moves it, so the signature was asked
    # about where the call no longer is.
    if !signature_asked->empty()
      signature_asked = []
      Signature()
    endif
  })
enddef

# A watcher names which changes it wants to hear about; without a "kind" it
# wants all of them.
const WATCH_CREATE = 1
const WATCH_CHANGE = 2
const WATCH_DELETE = 4
const WATCH_ALL = WATCH_CREATE + WATCH_CHANGE + WATCH_DELETE

# What a file did, as the protocol numbers it.
const FILE_CREATED = 1
const FILE_CHANGED = 2

# Everything a server may ask to be told about at run time is declared as not
# registerable, apart from the watched files, so this is where those end up.
# The rest is kept only so that it can be given back.
def Watchers(cl: dict<any>): list<dict<any>>
  var out: list<dict<any>> = []
  for item in cl.registrations->values()
    if item->get('method', '') != 'workspace/didChangeWatchedFiles'
      continue
    endif
    for watcher in item->get('registerOptions', {})->get('watchers', [])
      if type(watcher) != v:t_dict
        continue
      endif
      var pattern = watcher->get('globPattern', '')
      var base = cl.root
      # A pattern may come with a base of its own, either a folder or a bare
      # URI.
      if type(pattern) == v:t_dict
        var uri = pattern->get('baseUri', '')
        base = util.UriToPath(type(uri) == v:t_dict ? uri->get('uri', '') : uri)
        pattern = pattern->get('pattern', '')
      endif
      if type(pattern) != v:t_string || pattern->empty()
        continue
      endif
      out->add({base: base, pat: glob2regpat(pattern),
        kind: watcher->get('kind', WATCH_ALL)})
    endfor
  endfor
  return out
enddef

# The capability a registered method stands for.
const REGISTERED_AS = {
  'textDocument/diagnostic': 'diagnosticProvider',
}

# What a server offers.  A registration is the later word than what was named
# at startup: pyright registers the same method again with another answer
# once it has read the settings.
export def Capability(cl: dict<any>, name: string): any
  for item in cl.registrations->values()
    if REGISTERED_AS->get(item->get('method', ''), '') == name
      return item->get('registerOptions', {})
    endif
  endfor
  return cl.capabilities->get(name, 0)
enddef

def Register(cl: dict<any>, params: any)
  if type(params) != v:t_dict
    return
  endif
  for item in params->get('registrations', [])
    if type(item) != v:t_dict || item->get('id', '')->empty()
      continue
    endif
    # A server changes its mind by registering the method again under
    # another id, basedpyright among them, so the one before it goes.
    var method = item->get('method', '')
    if REGISTERED_AS->has_key(method)
      for [id, was] in cl.registrations->items()
        if was->get('method', '') == method
          remove(cl.registrations, id)
        endif
      endfor
    endif
    cl.registrations[item.id] = item
  endfor
  cl.watchers = Watchers(cl)
  # This may be the first word that the server answers a pull at all, so the
  # buffer is asked about again; another one waits until it is entered.
  PullDiagnostics()
  PullWorkspace(cl)
enddef

def Unregister(cl: dict<any>, params: any)
  if type(params) != v:t_dict
    return
  endif
  # The protocol spells it "unregisterations"; a server that spells it the
  # other way is understood as well.
  for item in params->get('unregisterations',
      params->get('unregistrations', []))
    if type(item) == v:t_dict && cl.registrations->has_key(item->get('id', ''))
      remove(cl.registrations, item.id)
    endif
  endfor
  cl.watchers = Watchers(cl)
enddef

# A pattern is written against the root it was registered under, so the name
# is tried both ways: what is under the root as a relative name, and anything
# else as it stands.
def Watched(cl: dict<any>, path: string, kind: number): bool
  for watcher in cl.watchers
    if and(watcher.kind, kind) == 0
      continue
    endif
    if path =~ watcher.pat
      return true
    endif
    var base = watcher.base .. '/'
    if strpart(path, 0, strlen(base)) == base
        && strpart(path, strlen(base)) =~ watcher.pat
      return true
    endif
    for name in RelativeTo(cl, path)
      if name =~ watcher.pat
        return true
      endif
    endfor
  endfor
  return false
enddef

# Vim has no way of watching a directory, so what a server hears about is what
# Vim itself came across: a file it wrote, and a file it noticed had changed
# underneath it.
def FileChanged(path: string, kind: number, event: number)
  if path->empty()
    return
  endif
  var full = fnamemodify(path, ':p')
  for cl in clients->values()
    if cl.running && cl.initialized && Watched(cl, full, kind)
      lspclient.Notify(cl, 'workspace/didChangeWatchedFiles',
        {changes: [{uri: util.PathToUri(full), type: event}]})
    endif
  endfor
enddef

# Whether the file was there before it was written, which is what tells a
# change from a file coming into being.
var write_existed = false

# A server may want a hand in what happens to a file as a whole: what refers
# to it when it is renamed, what goes in a new one.  The filters name which
# files it cares about.
def FileOpFilters(cl: dict<any>, op: string): list<any>
  var space = cl.capabilities->get('workspace', {})
  if type(space) != v:t_dict
    return []
  endif
  var ops = space->get('fileOperations', {})
  if type(ops) != v:t_dict
    return []
  endif
  var options = ops->get(op, {})
  return type(options) == v:t_dict ? options->get('filters', []) : []
enddef

def WantsFileOp(cl: dict<any>, op: string, path: string): bool
  for filter in FileOpFilters(cl, op)
    if type(filter) != v:t_dict
      continue
    endif
    var pattern = filter->get('pattern', {})
    if type(pattern) != v:t_dict
        || pattern->get('matches', 'file') != 'file'
      continue
    endif
    var glob = pattern->get('glob', '')
    if type(glob) != v:t_string || glob->empty()
      continue
    endif
    # Written against the root it was registered under, so the name is tried
    # both ways, the same as a watcher's pattern is.
    var pat = glob2regpat(glob)
    for name in RelativeTo(cl, path)
      if name =~ pat
        return true
      endif
    endfor
  endfor
  return false
enddef

# How long the file waits for the server to name what else has to change.
const FILE_OP_TIMEOUT = 1000

def FileOpEdits(cl: dict<any>, method: string, files: list<any>)
  var edit = lspclient.RequestSync(cl, method, {files: files},
    FILE_OP_TIMEOUT)
  if type(edit) == v:t_dict && !edit->empty()
    ApplyWorkspaceEdit(edit, cl.encoding)
  endif
enddef

def BeforeWrite(path: string)
  write_existed = filereadable(path)
  if write_existed
    return
  endif
  var full = fnamemodify(path, ':p')
  for cl in clients->values()
    if cl.running && cl.initialized && WantsFileOp(cl, 'willCreate', full)
      FileOpEdits(cl, 'workspace/willCreateFiles',
        [{uri: util.PathToUri(full)}])
    endif
  endfor
enddef

def AfterWrite(path: string)
  var full = fnamemodify(path, ':p')
  if !write_existed
    for cl in clients->values()
      if cl.running && cl.initialized && WantsFileOp(cl, 'didCreate', full)
        lspclient.Notify(cl, 'workspace/didCreateFiles',
          {files: [{uri: util.PathToUri(full)}]})
      endif
    endfor
  endif
  FileChanged(path, write_existed ? WATCH_CHANGE : WATCH_CREATE,
    write_existed ? FILE_CHANGED : FILE_CREATED)
enddef

# Renaming a file is not something Vim does on its own, so it is a command of
# its own; the point of it is what the server changes elsewhere.
export def RenameFile(newname: string)
  var bufnr = bufnr('%')
  var old = expand('%:p')
  if old->empty() || &buftype != ''
    util.WarningMsg('this buffer is not a file')
    return
  endif
  var name = newname
  if name->empty()
    name = input('lsp: rename the file to: ', old, 'file')
    if name->empty()
      return
    endif
  endif
  var new = fnamemodify(name, ':p')
  if new == old
    return
  endif
  if filereadable(new)
    util.WarningMsg(new .. ' is there already')
    return
  endif

  var here = BufClients(bufnr)->filter((_, cl) => cl.initialized)
  var files = [{oldUri: util.PathToUri(old), newUri: util.PathToUri(new)}]
  var told = !here->empty()
  for cl in here
    if WantsFileOp(cl, 'willRename', old)
      # What refers to the file is put right while it is still where the
      # server last saw it.
      FileOpEdits(cl, 'workspace/willRenameFiles', files)
    endif
  endfor
  if told
    Detach(bufnr)
  endif
  # No "!": what it would override is what stops a file that is there from
  # being written over, which is the whole of the protection here.
  try
    execute 'saveas ' .. fnameescape(new)
  catch
    util.ErrorMsg(v:exception->substitute('^Vim(\a\+):', '', ''))
    if told
      Attach()
    endif
    return
  endtry
  if delete(old) != 0
    util.WarningMsg('could not remove ' .. old)
  endif
  var heard = false
  if told
    Attach()
    for cl in BufClients(bufnr('%'))
      if WantsFileOp(cl, 'didRename', new)
        lspclient.Notify(cl, 'workspace/didRenameFiles', {files: files})
        heard = true
      endif
    endfor
  endif
  echomsg printf('lsp: %s is now %s%s', fnamemodify(old, ':t'),
    fnamemodify(new, ':t'),
    heard ? ', the server was told' : '')
enddef

# A server may report on its own with "textDocument/publishDiagnostics", or
# wait to be asked with "textDocument/diagnostic"; "diagnosticProvider"
# announces which.  Both end up in the same place.

# The "resultId" of the last report, by buffer: handing it back is what lets a
# server answer "unchanged" instead of listing everything again.
var diagnostic_ids: dict<string> = {}

def ForgetDiagnosticId(bufnr: number)
  var key = string(bufnr)
  if diagnostic_ids->has_key(key)
    remove(diagnostic_ids, key)
  endif
enddef

def PullDiagnostics()
  var cl = ClientOffering(bufnr('%'), 'diagnosticProvider')
  if cl->empty()
    return
  endif
  var provider = Capability(cl, 'diagnosticProvider')
  if type(provider) != v:t_dict
      || lspclient.Declined(cl, 'textDocument/diagnostic')
    return
  endif
  var bufnr = bufnr('%')
  var uri = util.PathToUri(bufname(bufnr))
  var params: dict<any> = {textDocument: {uri: uri}}
  # A server that answers under a name wants it back, since it may report on
  # the same file under more than one.
  var identifier = provider->get('identifier', '')
  if !identifier->empty()
    params.identifier = identifier
  endif
  var previous = diagnostic_ids->get(string(bufnr), '')
  if !previous->empty()
    params.previousResultId = previous
  endif
  listener_flush(bufnr)
  lspclient.Request(cl, 'textDocument/diagnostic', params, (result: any) => {
    if type(result) != v:t_dict
      return
    endif
    var id = result->get('resultId', '')
    if id->empty()
      ForgetDiagnosticId(bufnr)
    else
      diagnostic_ids[string(bufnr)] = id
    endif
    # "unchanged" means the last report still stands.
    if result->get('kind', 'full') == 'full'
      var items = result->get('items', [])
      cl.diagnostics[uri] = items
      WorkspaceChanged(cl)
      if bufexists(bufnr)
        diag.Update(bufnr, ClientKey(cl.name, cl.root), items, cl.encoding)
        DiagChanged(bufnr)
      endif
    endif
  })
enddef

# Each request has a token of its own, so that a part of an answer that was
# given up on does not land in the next one.
var workspace_asked = 0

# Take away the message about reading the workspace once no server is at it.
def ClearReading()
  if clients->values()->indexof((_, cl) => cl.workspace_reading >= 0) < 0
    util.ClearNote('workspace')
  endif
enddef

def ForgetWorkspacePull(cl: dict<any>)
  if !cl.workspace_token->empty()
    ForgetPartial(cl.workspace_token)
  endif
  cl.workspace_pull = -1
  cl.workspace_token = ''
  cl.workspace_work = ''
  cl.workspace_reading = -1
  ClearReading()
enddef

def StopWorkspacePull(cl: dict<any>)
  if cl.workspace_pull > 0
    lspclient.Cancel(cl, cl.workspace_pull)
  endif
  ForgetWorkspacePull(cl)
enddef

# A report about a file with a buffer is left to the document pull, which the
# protocol has win over this one.
def TakeWorkspaceReport(cl: dict<any>, report: any)
  if type(report) != v:t_dict
    return
  endif
  var uri = report->get('uri', '')
  if uri->empty()
    return
  endif
  var id = report->get('resultId', '')
  if id->empty()
    if cl.workspace_ids->get(uri, '') != ''
      remove(cl.workspace_ids, uri)
    endif
  else
    cl.workspace_ids[uri] = id
  endif
  # "unchanged" means what was reported before still stands.
  if report->get('kind', 'full') != 'full'
    return
  endif
  var bufnr = bufnr(util.OpenName(util.UriToPath(uri)))
  if bufnr > 0 && cl.documents->has_key(uri)
    return
  endif
  var items = report->get('items', [])
  cl.diagnostics[uri] = items
  WorkspaceChanged(cl)
  if bufnr > 0 && Uses(cl, 'diagnostics')
    diag.Update(bufnr, ClientKey(cl.name, cl.root), items, cl.encoding)
    DiagChanged(bufnr)
  endif
enddef

def PullWorkspace(cl: dict<any>)
  if cl.workspace_pull > 0 || !cl.running || cl.stopping
      || !((Setting('workspace_diagnostics') && cl.rooted)
        || cl.workspace_wanted)
    return
  endif
  var provider = Capability(cl, 'diagnosticProvider')
  if type(provider) != v:t_dict || !provider->get('workspaceDiagnostics', false)
      || lspclient.Declined(cl, 'workspace/diagnostic')
    return
  endif
  workspace_asked += 1
  cl.workspace_token = 'lsp-workspace-diagnostic-' .. workspace_asked
  # A server that tells how far it has got with the request does so under
  # this one, which :LspWorkspaceDiag reports.
  cl.workspace_work = 'lsp-workspace-work-' .. workspace_asked
  var params: dict<any> = {
    previousResultIds: cl.workspace_ids->items()
      ->mapnew((_, kv) => ({uri: kv[0], value: kv[1]})),
    partialResultToken: cl.workspace_token,
    workDoneToken: cl.workspace_work,
  }
  var identifier = provider->get('identifier', '')
  if !identifier->empty()
    params.identifier = identifier
  endif
  # The server keeps this open, so each part is acted on as it arrives.
  AwaitPartial(cl.workspace_token, (value: any) => {
    if type(value) == v:t_dict
      for report in value->get('items', [])
        TakeWorkspaceReport(cl, report)
      endfor
    endif
  })
  cl.workspace_pull = lspclient.Request(cl, 'workspace/diagnostic', params,
    (result: any) => {
      if type(result) == v:t_dict
        for report in result->get('items', [])
          TakeWorkspaceReport(cl, report)
        endfor
      endif
      # The server closed it, so it is asked again.
      ForgetWorkspacePull(cl)
      PullWorkspace(cl)
    },
    (code: number) => {
      ForgetWorkspacePull(cl)
      # Anything else is the server declining to answer at all.
      if code == lspclient.CANCELLED
        PullWorkspace(cl)
      else
        lspclient.Decline(cl, 'workspace/diagnostic')
      endif
    })
enddef

# Long enough that a burst of typing is answered once.
const DIAGNOSTIC_DELAY = 200

var diagnostic_timer = -1

def PullLater()
  if diagnostic_timer != -1
    timer_stop(diagnostic_timer)
    diagnostic_timer = -1
  endif
  diagnostic_timer = timer_start(DIAGNOSTIC_DELAY, (_) => PullDiagnostics())
enddef

export def Diagnostics()
  # "No server" and "nothing to report" look the same in an empty list.
  if BufClients(bufnr('%'))->filter((_, cl) => cl.initialized)->empty()
    util.WarningMsg('no server for this buffer')
    return
  endif
  diag.ToList(bufnr('%'), Setting('location_list'))
enddef

# |:LspDiagPrev| and |:LspDiagNext|, and the mappings for them.  "level" is
# the least severe kind to stop at, all of them when empty; the start of its
# name is enough.
export def DiagMove(forward: bool, count: number, level: string = '')
  var severity = level->empty() ? len(diag.LEVELS)
    : diag.LEVELS->indexof((_, l) => l->stridx(level) == 0) + 1
  if severity == 0
    util.ErrorMsg('not a severity: ' .. level)
  elseif !diag.Move(forward, count, severity)
    util.WarningMsg('no ' .. (forward ? 'later' : 'earlier') .. ' diagnostic')
  endif
enddef

# What |:LspDiagPrev| and |:LspDiagNext| can be given.
export def DiagLevels(): list<string>
  return diag.LEVELS->copy()
enddef

# The workspace pull runs on its own; this is what shows what it has
# reported, an open buffer included.
const WORKSPACE_TITLE = 'LSP workspace diagnostics'

# What "servers" have reported about the workspace, as quickfix entries.
def WorkspaceEntries(servers: list<dict<any>>): list<dict<any>>
  var entries: list<dict<any>> = []
  for cl in servers
    for uri in cl.diagnostics->keys()->sort()
      entries += diag.Entries(util.UriToPath(uri), cl.diagnostics->get(uri),
        cl.encoding)
    endfor
  endfor
  return entries
enddef

# The list :LspWorkspaceDiag made under "id" is filled in with what its
# servers that are still there have reported.  Returns the entries, none when
# the list is gone.
def RefreshWorkspaceList(id: number): list<dict<any>>
  var where = {loclist: false, winid: 0, id: id}
  if !util.ListAlive(where)
    for cl in clients->values()
      if cl.workspace_list == id
        cl.workspace_list = 0
      endif
    endfor
    return []
  endif
  var entries = WorkspaceEntries(getqflist({id: id, context: 0}).context
    ->get('lsp_workspace', [])
    ->filter((_, key) => clients->has_key(key))
    ->mapnew((_, key) => clients[key]))
  util.FillList(where, entries)
  return entries
enddef

# What a server reports while it reads the workspace is put in the list once
# it is through, all at once.  After that the list follows the reports a
# moment after they come, once for all that came in the meantime.
var workspace_refresh = 0

def WorkspaceChanged(cl: dict<any>)
  if cl.workspace_list == 0 || cl.workspace_reading >= 0
      || workspace_refresh > 0
    return
  endif
  workspace_refresh = timer_start(0, (_) => {
    workspace_refresh = 0
    for id in clients->values()->mapnew((_, c) => c.workspace_list)
        ->filter((_, i) => i != 0)->sort()->uniq()
      RefreshWorkspaceList(id)
    endfor
  })
enddef

def WorkspaceRead(cl: dict<any>)
  ClearReading()
  if cl.workspace_list == 0
    return
  endif
  var entries = RefreshWorkspaceList(cl.workspace_list)
  # An empty list looks the same while the server reads and once it is
  # through.
  if entries->empty() && getqflist({id: 0}).id == cl.workspace_list
    echomsg 'lsp: the server has reported nothing for the workspace'
  endif
enddef

export def WorkspaceDiagnostics()
  var here = BufClients(bufnr('%'))->filter((_, cl) => cl.initialized)
  if here->empty()
    util.WarningMsg('no server for this buffer')
    return
  endif
  var began = false
  for cl in here
    # Asked for once, the workspace is followed from then on, as it is from
    # the start with "workspace_diagnostics" set.
    var idle = cl.workspace_pull <= 0
    cl.workspace_wanted = true
    PullWorkspace(cl)
    began = began || (idle && cl.workspace_pull > 0)
  endfor
  var entries = WorkspaceEntries(here)
  # The list may lack what has not come yet: tell so, on one line, which
  # asks for no Enter.
  var reading = here->mapnew((_, cl) => cl.workspace_reading)
    ->filter((_, p) => p >= 0)
  var note = !reading->empty()
    ? printf('lsp: reading the workspace, %d%% so far', min(reading))
    : began ? 'lsp: reading the workspace so far' : ''
  if entries->empty() && note->empty()
    echo 'lsp: the server has reported nothing for the workspace'
    return
  endif
  var keys = here->mapnew((_, cl) => ClientKey(cl.name, cl.root))
  var where = {loclist: false, winid: 0, id: here[0].workspace_list}
  # Asked again for the same servers, it goes back to the list made before
  # rather than putting another one on the stack.
  if here->indexof((_, cl) => cl.workspace_list != where.id) < 0
      && util.ListAlive(where)
      && getqflist({id: where.id, context: 0}).context
        ->get('lsp_workspace', [])->sort() == keys->copy()->sort()
    util.FillList(where, entries)
    util.ReopenList(where)
  else
    # While the servers read, the list is filled in when they are through,
    # an empty one included.
    setqflist([], ' ', {title: WORKSPACE_TITLE, items: entries,
      quickfixtextfunc: util.ListText, context: {lsp_workspace: keys}})
    var id = getqflist({id: 0}).id
    for cl in here
      cl.workspace_list = id
    endfor
    copen
  endif
  if !note->empty()
    util.EchoNote('workspace', util.ForEcho(note))
  endif
enddef

export def Log()
  var here = BufClients(bufnr('%'))
  if here->empty()
    util.WarningMsg('no server for this buffer')
    return
  endif
  # A server logs in two places; both belong here, told apart by a heading
  # rather than mixed into one stream.
  var lines: list<string> = []
  for cl in here
    var one: list<string> = []
    if !cl.log->empty()
      one += ['--- window/logMessage ---'] + cl.log
    endif
    if !cl.stderr->empty()
      one += (one->empty() ? [] : ['']) + ['--- stderr ---'] + cl.stderr
    endif
    if one->empty()
      continue
    endif
    lines += (lines->empty() ? [] : ['']) + (len(here) > 1
      ? ['=== ' .. cl.name .. ' ==='] : []) + one
  endfor
  if lines->empty()
    echo 'lsp: the server has logged nothing'
    return
  endif
  new
  setline(1, lines)
  setlocal buftype=nofile bufhidden=wipe noswapfile nomodified
enddef

# A message with answers to pick from.  Picking nothing is an answer of its
# own, which is what a server gets when the menu is closed.
def ShowMessageRequest(params: any, Answer: func(any))
  if type(params) != v:t_dict
    Answer(v:null)
    return
  endif
  var actions = params->get('actions', [])
  if type(actions) != v:t_list || actions->empty()
    ShowMessage(params->get('type', 0), params->get('message', ''))
    Answer(v:null)
    return
  endif
  var options = MENU_OPTIONS->extendnew(PopupStyle('menu_popup'))
  options.title = ' ' .. params->get('message', '')
    ->substitute('\n', ' ', 'g') .. ' '
  options.callback = (_, idx) =>
    Answer(idx > 0 && idx <= len(actions) ? actions[idx - 1] : v:null)
  popup_menu(actions->mapnew((_, action) =>
    type(action) == v:t_dict ? action->get('title', '') : ''), options)
enddef

# |:URLOpen| hands it to whatever the system opens such a thing with, and
# does not expand |cmdline-special|, which a URI is free to hold.
def OpenExternal(uri: string): bool
  if !exists(':URLOpen')
    util.WarningMsg('nothing to open ' .. uri .. ' with')
    return false
  endif
  execute 'URLOpen ' .. uri
  return true
enddef

# A file the server would like looked at, at a place in it if it names one.
def ShowDocument(params: any, encoding: string): bool
  if type(params) != v:t_dict
    return false
  endif
  var uri = params->get('uri', '')
  if type(uri) != v:t_string || uri->empty()
    return false
  endif
  if params->get('external', false)
    return OpenExternal(uri)
  endif
  var path = util.UriToPath(uri)
  if path == uri
    # Not a file, so there is no window to put it in.
    return OpenExternal(uri)
  endif
  if !EditFile(path)
    return false
  endif
  var where = params->get('selection', {})
  if type(where) == v:t_dict && type(where->get('start', 0)) == v:t_dict
    cursor(util.PosFromLsp(bufnr('%'), where.start, encoding))
  endif
  return true
enddef

# What a server asks of the editor.  Anything not answered here is turned
# down by the caller.
def OnRequest(cl: dict<any>, method: string, params: any,
    Answer: func(any)): bool
  if method == 'window/workDoneProgress/create'
    Answer(v:null)
    return true
  endif
  if method == 'workspace/workspaceFolders'
    Answer(cl.folders->mapnew((_, root) => Folder(root)))
    return true
  endif
  # What the server told us has gone out of date, usually because a file it
  # depends on changed, so it is asked for again.  The answer goes first: the
  # server is waiting on it while the asking is done.
  if method == 'workspace/semanticTokens/refresh'
    Answer(v:null)
    semantic_asked = {}
    SemanticTokens()
    return true
  endif
  if method == 'workspace/codeLens/refresh'
    Answer(v:null)
    CodeLenses()
    return true
  endif
  if method == 'workspace/inlayHint/refresh'
    Answer(v:null)
    InlayHints()
    return true
  endif
  if method == 'workspace/foldingRange/refresh'
    Answer(v:null)
    FoldingRanges()
    return true
  endif
  if method == 'workspace/diagnostic/refresh'
    Answer(v:null)
    # What was reported before no longer stands, so no "unchanged" answer.
    diagnostic_ids = {}
    cl.workspace_ids = {}
    PullDiagnostics()
    StopWorkspacePull(cl)
    PullWorkspace(cl)
    return true
  endif
  if method == 'window/showMessageRequest'
    ShowMessageRequest(params, Answer)
    return true
  endif
  if method == 'window/showDocument'
    Answer({success: ShowDocument(params, cl.encoding)})
    return true
  endif
  if method == 'client/registerCapability'
      || method == 'client/unregisterCapability'
    if method == 'client/registerCapability'
      Register(cl, params)
    else
      Unregister(cl, params)
    endif
    Answer(v:null)
    return true
  endif
  if method != 'workspace/applyEdit'
    return false
  endif
  var edit = type(params) == v:t_dict ? params->get('edit', {}) : {}
  if type(edit) != v:t_dict || edit->empty()
    Answer({applied: false, failureReason: 'nothing to apply'})
    return true
  endif
  var done = ApplyWorkspaceEdit(edit, cl.encoding)
  if done > 0
    echomsg printf('lsp: the server changed %d file%s, not written yet',
      done, done == 1 ? '' : 's')
  endif
  Answer({applied: done > 0})
  return true
enddef

# What a server that exited without having been stopped has shown is taken
# away.  The server itself is kept, for |:LspLog| to tell what happened.
def OnExit(cl: dict<any>)
  ForgetProgress(cl)
  var key = ClientKey(cl.name, cl.root)
  if cl.stopping || clients->get(key, {}) isnot cl
    return
  endif
  cl.diagnostics = {}
  ForgetWorkspacePull(cl)
  diag.Forget(key)->foreach((_, nr) => DiagChanged(nr))
  if cl.workspace_list != 0
    RefreshWorkspaceList(cl.workspace_list)
  endif
  for doc in cl.documents->values()
    hl.Clear(doc.bufnr)
    inlay.Clear(doc.bufnr)
    lens.Clear(doc.bufnr)
    link.Clear(doc.bufnr)
    semtok.Clear(doc.bufnr)
  endfor
enddef

lspclient.SetNotifyHandler(OnNotify)
lspclient.SetRequestHandler(OnRequest)
lspclient.SetExitHandler(OnExit)

# test/run sets this to have every :def compiled as the script is read.
if $LSP_COMPILE_CHECK != ''
  defcompile
endif

# vim: ts=2 sw=0 et
