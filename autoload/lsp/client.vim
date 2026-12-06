vim9script

# LSP client for Vim - one server process and the JSON-RPC traffic to it
# Maintainer: Hirohito Higashi <h.east.727@gmail.com>
# Latest Change: 2026 Aug 21
#
# Vim itself frames the messages and matches responses to requests when the
# channel is opened in "lsp" mode, see |language-server-protocol|.  What is
# left for this file is the handshake, the request bookkeeping and turning
# server messages into calls into the rest of the plugin.

import autoload './util.vim'

# Server requests this plugin answers.  Anything else gets a "method not
# found" error, which servers are required to cope with.
const METHOD_NOT_FOUND = -32601

# A request the buffer moved on from, or one the server dropped to get on with
# something else.  Neither is a fault: what asks again will ask again.
const CONTENT_MODIFIED = -32801
const SERVER_CANCELLED = -32802

# Set by lsp.vim, which owns what happens with a notification.
var NotifyHandler: func(dict<any>, string, any)

export def SetNotifyHandler(Handler: func(dict<any>, string, any))
  NotifyHandler = Handler
enddef

# Returns whether it dealt with the request; what it did not is turned down
# here.
var RequestHandler: func(dict<any>, string, any, func(any)): bool

export def SetRequestHandler(
    Handler: func(dict<any>, string, any, func(any)): bool)
  RequestHandler = Handler
enddef

# Told when a server has gone, whether it was stopped or it died.
var ExitHandler: func(dict<any>)

export def SetExitHandler(Handler: func(dict<any>))
  ExitHandler = Handler
enddef

def ClientCapabilities(snippet: bool, hover_format: list<string>): dict<any>
  return {
    general: {
      # UTF-8 first: that is what Vim counts in anyway, so a position needs
      # no working out at all.  UTF-16 is what a server must take.
      positionEncodings: ['utf-8', 'utf-16', 'utf-32'],
    },
    textDocument: {
      synchronization: {
        didSave: true,
        willSave: true,
        # A server that wants to put the file right on the way to disk is
        # waited for; see |lsp-configuration| for turning that off.
        willSaveWaitUntil: true,
        dynamicRegistration: false,
      },
      completion: {
        dynamicRegistration: false,
        contextSupport: true,
        completionItem: {
          # Off unless it was asked for: what a snippet puts in needs the
          # mappings of |lsp-snippet| to be of use.
          snippetSupport: snippet,
          documentationFormat: ['plaintext', 'markdown'],
        # Not asking for labelDetailsSupport on purpose: a server that has it
        # leaves a bare name in "label", while the menu reads better with the
        # signature in there too.
        },
      },
      hover: {
        # The order is the preference; "hover_format" in |lsp-configuration|
        # turns it around.
        contentFormat: hover_format,
        dynamicRegistration: false,
      },
      signatureHelp: {
        dynamicRegistration: false,
        signatureInformation: {
          documentationFormat: ['plaintext', 'markdown'],
          activeParameterSupport: true,
          # Offsets into the signature rather than text to search for, so the
          # active parameter is found without guessing which occurrence is meant.
          parameterInformation: {labelOffsetSupport: true},
        },
      },
      definition: {
        linkSupport: false,
        dynamicRegistration: false,
      },
      declaration: {
        linkSupport: false,
        dynamicRegistration: false,
      },
      typeDefinition: {
        linkSupport: false,
        dynamicRegistration: false,
      },
      implementation: {
        linkSupport: false,
        dynamicRegistration: false,
      },
      documentHighlight: {
        dynamicRegistration: false,
      },
      inlayHint: {
        dynamicRegistration: false,
        # A hint may be handed over as the text to show and nothing else, with
        # the rest of it worked out only when it is acted on.
        resolveSupport: {properties: ['tooltip', 'textEdits']},
      },
      callHierarchy: {
        dynamicRegistration: false,
      },
      foldingRange: {
        dynamicRegistration: false,
        lineFoldingOnly: true,
      },
      documentSymbol: {
        dynamicRegistration: false,
        # The flat list a server may send instead is read as well.
        hierarchicalDocumentSymbolSupport: true,
      },
      codeAction: {
        dynamicRegistration: false,
        # A server may hand over an action without the edit it stands for and
        # fill that in only for the one that is picked.
        dataSupport: true,
        resolveSupport: {properties: ['edit']},
        # Without this a server answers with Commands, which it has to be asked
        # to run; a CodeAction carries the edit itself.  The empty string is
        # what lets a kind this client never heard of come through.
        codeActionLiteralSupport: {
          codeActionKind: {
            valueSet: ['', 'quickfix', 'refactor', 'refactor.extract',
              'refactor.inline', 'refactor.rewrite', 'source',
              'source.organizeImports'],
          },
        },
      },
      rename: {
        dynamicRegistration: false,
        # Ask before renaming: it reports whether there is anything to rename
        # here, and what the name to start from is.
        prepareSupport: true,
      },
      onTypeFormatting: {
        dynamicRegistration: false,
      },
      publishDiagnostics: {
        relatedInformation: true,
      },
      diagnostic: {
        # A server that would rather register this once it has read the
        # settings, pyright among them, offers nothing at startup without it.
        dynamicRegistration: true,
        # Only the file that was asked about is read out of a report, so a
        # server has no reason to work out what it holds for other files.
        relatedDocumentSupport: false,
      },
      semanticTokens: {
        dynamicRegistration: false,
        requests: {range: true, full: {delta: true}},
        # What this client has a highlight group for; a server is free to name
        # others in its legend and they are left to the syntax highlighting.
        tokenTypes: ['namespace', 'type', 'class', 'enum', 'interface',
          'struct', 'typeParameter', 'parameter', 'variable',
          'property', 'enumMember', 'event', 'function', 'method',
          'macro', 'keyword', 'modifier', 'comment', 'string',
          'number', 'regexp', 'operator', 'decorator'],
        # The bits in a token are read against this list, so a server needs it
        # to know what it can send.
        tokenModifiers: ['declaration', 'definition', 'readonly', 'static',
          'deprecated', 'abstract', 'async', 'modification',
          'documentation', 'defaultLibrary'],
        formats: ['relative'],
        overlappingTokenSupport: false,
        multilineTokenSupport: false,
        # Vim keeps highlighting the file the way it always did, and what the
        # server reports is put on top of that.
        augmentsSyntaxTokens: true,
      },
    },
    workspace: {
      # More than one root can be handed to one server, and it is told when
      # another one is added.
      workspaceFolders: true,
      # Answered from "settings" in the g:lsp_server_list entry.
      configuration: true,
      # |:LspConfigReload| is what sends it.
      didChangeConfiguration: {dynamicRegistration: false},
      symbol: {
        dynamicRegistration: false,
        # A symbol may come with the file it is in but not the place in it.
        resolveSupport: {properties: ['location.range']},
      },
      # A server that works a change out on its side hands it over this way,
      # which is how an action it runs itself comes back.
      applyEdit: true,
      # A server that finds its report is out of date can ask for it to be
      # asked for again.
      semanticTokens: {refreshSupport: true},
      codeLens: {refreshSupport: true},
      inlayHint: {refreshSupport: true},
      foldingRange: {refreshSupport: true},
      diagnostics: {refreshSupport: true},
      fileOperations: {
        dynamicRegistration: false,
        willCreate: true,
        didCreate: true,
        willRename: true,
        didRename: true,
        # Nothing here removes a file, so a server would never hear of one.
        willDelete: false,
        didDelete: false,
      },
      didChangeWatchedFiles: {
        # The only thing a server is asked to register at run time; the rest
        # of this dictionary holds what it can count on from the start.
        dynamicRegistration: true,
        # A watcher may name a base of its own to match against.
        relativePatternSupport: true,
      },
    },
    window: {
      # A server only reports what it is busy with when told someone listens.
      workDoneProgress: true,
      # A message may come with answers to pick from.
      showMessage: {messageActionItem: {additionalPropertiesSupport: true}},
      # A server may ask for a file to be looked at, or for a URI to be
      # handed to whatever the system opens it with.
      showDocument: {support: true},
    },
    # Beyond the protocol; see |lsp-cmdline-completion|.
    experimental: {cmdlineCompletion: true},
  }
enddef

def OnExit(client: dict<any>, job: job, status: number)
  client.running = false
  client.initialized = false
  if status != 0 && !client.stopping
    util.ErrorMsg(printf('server "%s" exited with status %d, see :LspLog',
      client.name, status))
  endif
  if ExitHandler != null_function
    ExitHandler(client)
  endif
enddef

def OnStderr(client: dict<any>, ch: channel, msg: string)
  # Kept out of the way; :LspLog is where it can be looked at.
  add(client.stderr, msg)
  if len(client.stderr) > 200
    remove(client.stderr, 0, len(client.stderr) - 201)
  endif
enddef

def Respond(client: dict<any>, id: any, result: any)
  ch_sendexpr(client.channel, {id: id, result: result})
enddef

def RespondError(client: dict<any>, id: any, code: number, message: string)
  ch_sendexpr(client.channel, {id: id, error: {code: code, message: message}})
enddef

# What "section" names in "settings", a dot stepping into a nested Dictionary.
# Null where there is nothing there; the protocol reads that as leaving the
# setting alone.
def SettingAt(settings: dict<any>, section: any): any
  if type(section) != v:t_string
    return settings
  endif
  if section->empty()
    return settings
  endif
  var value: any = settings
  for key in split(section, '\.')
    if type(value) != v:t_dict || !value->has_key(key)
      return v:null
    endif
    value = value[key]
  endfor
  return value
enddef

# A message that is not a reply to one of our requests: a notification, or a
# request that wants an answer.
def OnMessage(client: dict<any>, ch: channel, msg: dict<any>)
  var method = msg->get('method', '')
  if method->empty()
    return
  endif
  if msg->has_key('id')
    if method == 'workspace/configuration'
      var settings = client.config->get('settings', {})
      var items = msg->get('params', {})->get('items', [])
      var answer = items->mapnew(
        (_, item) => SettingAt(settings, item->get('section', '')))
      Respond(client, msg.id, answer)
    elseif RequestHandler == null_function
        || !RequestHandler(client, method, msg->get('params', {}),
          (result) => Respond(client, msg.id, result))
      RespondError(client, msg.id, METHOD_NOT_FOUND,
        'method not supported: ' .. method)
    endif
  elseif NotifyHandler != null_function
    NotifyHandler(client, method, msg->get('params', {}))
  endif
enddef

export def Notify(client: dict<any>, method: string, params: any = {})
  if !client.running
    return
  endif
  ch_sendexpr(client.channel, {method: method, params: params})
enddef

# "Cb" is called with the "result" of the reply; an error is reported and Cb
# is not called.  A request that has something of its own to do about an
# error hands over "OnError", which is called with the code instead of any of
# that.  Returns the request id, for Cancel().
export def Request(client: dict<any>, method: string, params: any,
    Cb: func(any),
    OnError: func(number) = null_function): number
  if !client.running
    return -1
  endif
  var status = ch_sendexpr(client.channel, {method: method, params: params},
    {callback: (ch: channel, reply: dict<any>) => {
      if reply->has_key('error')
        var err = reply.error
        var code = err->get('code', 0)
        if OnError != null_function
          OnError(code)
          return
        endif
        if code == CONTENT_MODIFIED || code == SERVER_CANCELLED
          return
        endif
        # A server may offer something and still turn down a part of it.
        # "method not found" reads like a fault at this end.
        if code == METHOD_NOT_FOUND
          util.WarningMsg(printf('the server does not answer %s', method))
        else
          util.ErrorMsg(printf('%s: %s', method, err->get('message', '')))
        endif
        client.declined[method] = true
        return
      endif
      Cb(reply->get('result', v:null))
    }})
  return status->get('id', -1)
enddef

# For Vim's completion functions, which have to answer on the spot; everything
# else should use Request().  Returns v:null on an error or a timeout.
export def RequestSync(client: dict<any>, method: string, params: any,
    timeout: number): any
  if !client.running
    return v:null
  endif
  var reply = ch_evalexpr(client.channel, {method: method, params: params},
    {timeout: timeout})
  if type(reply) != v:t_dict || reply->empty()
    # An empty reply is what running out of time looks like; without a word
    # the user is left guessing.
    util.WarningMsg(printf('%s: no answer within %dms', method, timeout))
    return v:null
  endif
  if reply->has_key('error')
    if reply.error->get('code', 0) == METHOD_NOT_FOUND
      util.WarningMsg(printf('the server does not answer %s', method))
    else
      util.ErrorMsg(printf('%s: %s', method,
        reply.error->get('message', '')))
    endif
    return v:null
  endif
  return reply->get('result', v:null)
enddef

# Whether the server turned this request down before.  One that offers
# something and then refuses it is not worth asking with every change.
export def Declined(client: dict<any>, method: string): bool
  return client.declined->get(method, false)
enddef

# For a request that takes its own errors: it decides what counts as a
# refusal, and puts the method down as one here.
export def Decline(client: dict<any>, method: string)
  client.declined[method] = true
enddef

# The code a server answers a request it dropped with, which the one that
# asked may want to ask again after.
export const CANCELLED = SERVER_CANCELLED

export def Cancel(client: dict<any>, id: number)
  if id > 0
    Notify(client, '$/cancelRequest', {id: id})
  endif
enddef

# Document synchronization only starts once the reply is in, so "OnReady" is
# called from there.
def Initialize(client: dict<any>, OnReady: func(dict<any>))
  var params = {
    processId: getpid(),
    clientInfo: {name: 'Vim', version: v:versionlong->string()},
    rootUri: util.PathToUri(client.root),
    workspaceFolders: client.folders->mapnew((_, folder) =>
      ({uri: util.PathToUri(folder),
        name: fnamemodify(folder, ':t')})),
    capabilities: ClientCapabilities(client.snippet, client.hover_format),
    trace: 'off',
  }
  # The shape of this is up to the server, so it goes out as written.  Left
  # out when it is not there: a server tells that from an empty Dictionary.
  var options = client.config->get('initializationOptions', null)
  if options != null
    params.initializationOptions = options
  endif
  Request(client, 'initialize', params, (result: any) => {
    if type(result) != v:t_dict
      util.ErrorMsg('server "' .. client.name .. '" sent no capabilities')
      return
    endif
    client.capabilities = result->get('capabilities', {})
    var info = result->get('serverInfo', {})
    client.serverInfo = type(info) == v:t_dict ? info : {}
    # clangd answers under a name of its own, next to the capabilities
    # rather than in them, so both places are read.
    var encoding = client.capabilities->get('positionEncoding',
      result->get('offsetEncoding', 'utf-16'))
    client.encoding = type(encoding) == v:t_string && !encoding->empty()
      ? encoding : 'utf-16'
    Notify(client, 'initialized', {})
    client.initialized = true
    OnReady(client)
  })
enddef

# Returns an empty Dict when the server could not be started.
export def Start(config: dict<any>, root: string,
    OnReady: func(dict<any>), snippet: bool = false,
    hover_format: list<string> = ['plaintext']): dict<any>
  var cmd = config.cmd
  if type(cmd) == v:t_func
    # Built by another plugin at this point, so that plugin does not have
    # to be there when the vimrc is read.
    try
      cmd = call(cmd, [])
    catch
      util.ErrorMsg('server "' .. config.name .. '": ' .. v:exception)
      return {}
    endtry
    if type(cmd) != v:t_list || cmd->empty()
      util.ErrorMsg('server "' .. config.name .. '": "cmd" gave no List')
      return {}
    endif
  endif
  if !executable(cmd[0])
    util.ErrorMsg('cannot execute "' .. cmd[0] .. '"')
    return {}
  endif
  # What |job_start()| takes as "cwd", where it fails with an error of its own.
  if !isdirectory(root)
    util.ErrorMsg('server "' .. config.name .. '": "' .. root
      .. '" is not a directory')
    return {}
  endif

  var client: dict<any> = {
    name: config.name,
    config: config,
    snippet: snippet,
    hover_format: hover_format,
    root: root,
    running: false,
    stopping: false,
    initialized: false,
    capabilities: {},
    # The "serverInfo" it answered "initialize" with.
    serverInfo: {},
    stderr: [],
    log: [],
    documents: {},
    diagnostics: {},
    # The roots this one covers; a server that takes workspace folders can be
    # given more than the one it started with.
    folders: [root],
    # False when no "rootPatterns" was found: the file is in no project.
    rooted: true,
    # How the server counts a position, which it picks at startup.
    encoding: 'utf-16',
    # What the server asked to be told about at run time, and what that comes
    # to; see |lsp-watched-files|.
    registrations: {},
    watchers: [],
    # The requests the server turned down.  What is asked on its own, over and
    # over, looks here first; what the user asks for is tried every time.
    declined: {},
    # The workspace pull this server is answering: what it was sent under,
    # and the "resultId" of each file.  See |lsp-workspace-diagnostics|.
    workspace_pull: -1,
    workspace_token: '',
    workspace_ids: {},
    workspace_wanted: false,
    workspace_work: '',
    workspace_reading: -1,
    # The id of the quickfix list |:LspWorkspaceDiag| put what this server
    # reported in, kept the same as "diagnostics"; zero when there is none.
    workspace_list: 0,
  }

  var job = job_start(cmd, {
    in_mode: 'lsp',
    out_mode: 'lsp',
    err_mode: 'nl',
    cwd: root,
    noblock: true,
    out_cb: (ch, msg) => OnMessage(client, ch, msg),
    err_cb: (ch, msg) => OnStderr(client, ch, msg),
    exit_cb: (j, status) => OnExit(client, j, status),
  })
  if job_status(job) != 'run'
    util.ErrorMsg('failed to start "' .. config.name .. '"')
    return {}
  endif

  client.job = job
  client.channel = job_getchannel(job)
  client.running = true
  Initialize(client, OnReady)
  return client
enddef

# What the protocol asks for: "shutdown", then "exit".  The job is stopped as
# a fallback for a server that does not leave on its own.
export def Stop(client: dict<any>)
  if !client->get('running', false)
    return
  endif
  client.stopping = true
  Request(client, 'shutdown', v:null, (_) => {
    Notify(client, 'exit')
  })
enddef

# test/run sets this to have every :def compiled as the script is read.
if $LSP_COMPILE_CHECK != ''
  defcompile
endif

# vim: ts=2 sw=0 et
