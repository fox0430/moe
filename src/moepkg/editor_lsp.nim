#[###################### GNU General Public License 3.0 ######################]#
#                                                                              #
#  Copyright (C) 2017─2026 Shuhei Nogawa                                       #
#                                                                              #
#  This program is free software: you can redistribute it and/or modify        #
#  it under the terms of the GNU General Public License as published by        #
#  the Free Software Foundation, either version 3 of the License, or           #
#  (at your option) any later version.                                         #
#                                                                              #
#  This program is distributed in the hope that it will be useful,             #
#  but WITHOUT ANY WARRANTY; without even the implied warranty of              #
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the               #
#  GNU General Public License for more details.                                #
#                                                                              #
#  You should have received a copy of the GNU General Public License           #
#  along with this program.  If not, see <https://www.gnu.org/licenses/>.      #
#                                                                              #
#[############################################################################]#

## LSP-related procedures for the editor

import std/[options, json, algorithm, strutils, tables]

import pkg/[chronos, results]

import
  types/editor_types,
  lsp_integration,
  motion,
  editor_codelens,
  lsp_request_context,
  path_key
import command_handlers/[handler_manager, insert_handler]
import buffer/[undo, file_io]
import logger, message_log, completion

export lsp_request_context

const MaxRenamePathDisplayCount* = MaxEditPathDisplayCount
  ## Alias for shared constant; canonical definition is
  ## lsp_integration.MaxEditPathDisplayCount (kept for compatibility).

const MaxRenamePathListChars* = MaxEditPathListChars
  ## Alias for shared constant; canonical definition is
  ## lsp_integration.MaxEditPathListChars (kept for compatibility).

proc sanitizeForLog*(s: string): string =
  ## Alias for lsp_integration.sanitizeEditPath to keep a single implementation.
  ## Canonical: lsp_integration.sanitizeEditPath.
  sanitizeEditPath(s)

proc formatPathList*(paths: seq[string]): string =
  ## Alias for lsp_integration.formatEditPathList to keep a single implementation.
  ## Canonical: lsp_integration.formatEditPathList.
  formatEditPathList(paths)

proc buildModifiedPathSuffix*(e: Editor, res: WorkspaceEditResult): string =
  ## Modified buffer paths from a WorkspaceEditResult, truncated and sanitized.
  if res.modifiedBufferIndexes.len == 0:
    return ""
  var allPaths: seq[string] = @[]
  for idx in res.modifiedBufferIndexes:
    if idx >= 0 and idx < e.buffers.len and e.buffers[idx].fullPath.isSome:
      allPaths.add(e.buffers[idx].bufferName.get)
  let pathList = formatPathList(allPaths)
  if pathList.len > 0:
    result = ": " & pathList

proc launchAffectingFields(
    c: LanguageServerConfig
): (string, seq[string], string, seq[string]) =
  (c.command, c.args, c.initializationOptions, c.clientCommands.sorted)

proc toWorkerTrace(t: LspTraceLevel): LspTrace =
  ## Translate the config-layer enum to the worker-layer enum. Two enums exist
  ## so config.nim can stay independent of the LSP thread/chronos deps; the
  ## variants are 1:1 by string value.
  case t
  of ltOff: traceOff
  of ltMessages: traceMessages
  of ltVerbose: traceVerbose

proc applyLspServerConfigs*(e: Editor) =
  ## Rebuild the LSP service config table from built-in defaults plus the
  ## per-language [Lsp.<lang>] entries in e.config. Called from newEditor and
  ## from applyConfigSettings so live reload picks up server-command /
  ## trace / rust-analyzer edits including deletions and toggle-offs.
  ## Already-running workers keep their old command until they restart; when
  ## the change affects a running worker, hint the user to `:lspRestart`.
  var runningSnapshot: Table[string, LanguageServerConfig]
  for langId in e.lsp.service.liveWorkerLangIds:
    let cfgOpt = e.lsp.service.getConfig(langId)
    if cfgOpt.isSome:
      runningSnapshot[langId] = cfgOpt.get

  e.lsp.service.resetConfigsToDefaults()
  for langId, serverCfg in e.config.lsp.servers:
    let existing = e.lsp.service.getConfig(langId)
    if existing.isSome:
      var c = existing.get
      if serverCfg.command.len > 0:
        c.command = serverCfg.command
        c.args = @[]
      if serverCfg.extensions.len > 0:
        c.extensions = serverCfg.extensions
      c.traceLevel = toWorkerTrace(serverCfg.trace)
      c.settings = serverCfg.settings
      c.clientCommands = serverCfg.clientCommands
      e.lsp.service.setConfig(langId, c)
    elif serverCfg.command.len > 0:
      e.lsp.service.setConfig(
        langId,
        LanguageServerConfig(
          command: serverCfg.command,
          args: @[],
          extensions: serverCfg.extensions,
          enabled: true,
          traceLevel: toWorkerTrace(serverCfg.trace),
          settings: serverCfg.settings,
          clientCommands: serverCfg.clientCommands,
        ),
      )

  var changed: seq[string]
  for langId, oldCfg in runningSnapshot:
    let newCfgOpt = e.lsp.service.getConfig(langId)
    if newCfgOpt.isNone or
        newCfgOpt.get.launchAffectingFields != oldCfg.launchAffectingFields:
      changed.add(langId)
  if changed.len > 0:
    changed.sort()
    e.state.statusMessage =
      "LSP server config changed for " & changed.join(", ") &
      "; run :lspRestart to apply"

proc applyDiagnosticsForUri*(
    e: Editor, langId: string, uri: string, diags: seq[Diagnostic], version: Option[int]
) =
  ## Route publishDiagnostics to target buffer; drop stale or raw-buffer frames,
  ## and frames from a server that does not serve the buffer or about a
  ## document it left.
  # Made full as a buffer's name is, so it compares with the key sent.
  let full = fullName(uriToPath(uri), "")
  if full.isNone:
    return
  let path = $full.get
  for buf in e.buffers.buffersHoldingFile(path):
    if e.lsp.requireLangId(buf) != some(langId) or not e.lsp.publishIsFor(buf, path):
      continue
    if not e.lspFeatureEnabled(buf, diagnostics):
      return
    # Version is the didOpen key (the full name), not the publish URI.
    # A server that names the real path still compares against the holder.
    if version.isSome:
      let sent = e.lsp.sentDocumentVersion(buf.fullPath.get)
      if sent.isSome and version.get < sent.get:
        return
      # Skip reports made before unsent edits.
      if e.lsp.hasUnsentEdits(buf):
        return
    # Raw buffer has no version; drop diagnostics computed from decoded text.
    if not buf.isLspEligible:
      return
    applyDiagnosticsToBuffer(buf, langId, diags)
    return
  # No matching open buffer: drop. The server only publishes for documents
  # we opened (didOpen), so this is the closed-in-the-meantime case.

proc clearDisabledLspState*(e: Editor) =
  ## Drop what each buffer holds for the LSP features now off for it, and
  ## cancel requests sent for them. Used on a config reload: the gates stop any
  ## refill, but what was already applied or sent stays until removed here.
  ## Features still on are left alone.
  for buf in e.buffers:
    let owner = buf.diagnostics[dsrcLsp].owner
    # A server no longer serving the buffer sends no publish to replace its own.
    if not e.lspFeatureEnabled(buf, diagnostics) or
        (owner.len > 0 and e.lsp.requireLangId(buf) != some(owner)):
      buf.clearDiagnostics({dsrcLsp})
    let scope = some(buf.id)
    if not e.lspFeatureEnabled(buf, semanticTokens):
      invalidateSemanticTokensCache(e.lsp, e.state.lspCache, scope)
      if not buf.highlight.isNil and buf.highlight.semantic.len > 0:
        buf.highlight.semantic.clear()
        buf.highlight.semanticContentVersion = -1
    if not e.lspFeatureEnabled(buf, inlayHint):
      invalidateInlayHintCache(e.lsp, e.state.lspCache, scope)
    if not e.lspFeatureEnabled(buf, documentHighlight):
      invalidateDocumentHighlightCache(e.lsp, e.state.lspCache, scope)
    if not e.lspFeatureEnabled(buf, codeLens):
      invalidateCodeLensCache(e.lsp, e.state.lspCache, scope)

  var disabled: seq[LspRequestFeature]
  for feature, ctx in e.state.lspCache.pending:
    let owner = e.bufferById(ctx.bufferId)
    if owner.isSome and not e.lsp.lspRequestEnabled(e.config.lsp, owner.get, feature):
      disabled.add feature
  for feature in disabled:
    e.cancelIfPending(feature)

  # Completion keeps its request id outside `pending`.
  if not e.handlerManager.isNil:
    let completionManager = e.handlerManager.insertHandler.completionManager
    let owner = e.bufferById(completionManager.lspRequestBufferId)
    if owner.isSome and not e.lspFeatureEnabled(owner.get, completion):
      completionManager.clearLspRequestPending()

proc syncBufferAfterEdit*(e: Editor, buf: TextBuffer) =
  ## Sync after edit; failures report themselves.
  e.lsp.syncBuffer(buf)

proc resyncBufferAfterReload*(e: Editor, buf: TextBuffer) =
  ## Re-publish diagnostics after a reload. A plain didChange is skipped when
  ## the reloaded text equals the server's shadow, so re-open the document
  ## (didClose + didOpen) to force a fresh publish.
  if not e.lsp.enabled or buf.fullPath.isNone:
    return
  e.lsp.onBufferClose(buf) # re-opened next regardless
  discard e.lsp.onBufferOpen(buf) # onBufferOpen reports its own failure

proc openBufferWithLsp*(e: Editor, buf: TextBuffer) =
  ## didOpen a freshly registered buffer and record its synced contentVersion so
  ## the next didChange delta is computed against the right baseline. No-op when LSP
  ## is disabled or the buffer has no path (onBufferOpen guards both). Callers
  ## that register a buffer without going through `loadFile` (loadOrCreateBuffer)
  ## must call this, otherwise the server never learns about the document.
  if not e.lsp.enabled:
    return
  discard e.lsp.onBufferOpen(buf) # onBufferOpen reports its own failure

proc clampAllWindowCursors*(e: Editor) =
  ## Re-clamp every window's cursor to its buffer's bounds. A server-initiated
  ## workspace edit can rewrite — and shrink — a buffer shown in an inactive
  ## window, leaving its cursor past the new end. Clamping an in-bounds cursor
  ## is a no-op, so this is safe to call broadly.
  for window in e.allWindows:
    let clamped = e.motionController.cursorManager.clampPosition(
      CursorPosition(x: window.cursor.column, y: window.cursor.line),
      window.buffer,
      some(window.mode),
    )
    window.cursor = BufferPosition(line: clamped.y, column: clamped.x)

proc recoverFromFailedWorkspaceEdit*(
    e: Editor, edit: WorkspaceEdit, applyError: string
) =
  ## Clean up after `applyWorkspaceEdit` failed partway through.
  ##
  ## It commits each buffer as it goes, so a failure can leave earlier targets
  ## already modified. Re-sync every target buffer (best effort) so those
  ## changes don't diverge from the server's copy; a rolled-back buffer just
  ## resends identical text. A *failed* rollback is skipped instead: partially
  ## reverted text must not become the server's baseline.
  ##
  ## A partial apply may also have shrunk a buffer, so cursors are re-clamped.
  if BufferStateInconsistentSuffix notin applyError:
    for path in collectWorkspaceEditPaths(edit):
      # Match by file, as the apply path does, so an alias is resynced too.
      for buf in e.buffers.buffersHoldingFile(path):
        e.syncBufferAfterEdit(buf)
  e.clampAllWindowCursors()

proc editsPreviewedBuffer(e: Editor, edit: WorkspaceEdit): bool =
  ## Whether `edit` writes into the buffer a live `:s` preview writes.
  if not e.state.ui.substitutePreview.isActive:
    return false
  let previewed = e.state.ui.substitutePreview.buffer
  for path in collectWorkspaceEditPaths(edit):
    if previewed.bufferHoldsFile(path):
      return true
  false

proc applyWorkspaceEditFromServer*(
    e: Editor, edit: WorkspaceEdit
): ApplyWorkspaceEditResult {.gcsafe.} =
  ## Apply a server-initiated workspace/applyEdit (e.g. a rust-analyzer refactor
  ## delivered through executeCommand). Mirrors the rename flow: reject stale
  ## edits, apply to every affected buffer, then sync each modified buffer back
  ## to the server so it does not go stale. The server blocks on the response,
  ## so every path returns an `applied` verdict.
  ##
  ## After any buffer is rewritten, every window's cursor is re-clamped here (not
  ## by the caller), so a clamp failure can never flip the already-committed
  ## edit's verdict, and a shrinking edit cannot leave a cursor — including in an
  ## inactive split — dangling past the new buffer end.
  ##
  ## cast(gcsafe): applyWorkspaceEdit reaches the undo/redo transaction code,
  ## whose mutual recursion defeats the compiler's gcsafe inference. This runs
  ## only on the main thread (it is a poll()-time callback), so the cast is safe
  ## — the same reasoning the rename flow relies on.
  {.cast(gcsafe).}:
    if not e.lsp.enabled:
      return (applied: false, failureReason: some("LSP is disabled"))

    # A live `:s` preview takes back its lines by the rows it wrote, which an
    # edit under it would move; discard the edit.
    if e.editsPreviewedBuffer(edit):
      e.state.statusMessage = "Substitute preview showing; server edit discarded"
      return (applied: false, failureReason: some("a substitute preview is showing"))

    # Reject the edit if any targeted open buffer has local changes the server
    # has not seen: it positioned its edit against the text it knows, so
    # applying it onto newer text would corrupt the buffer.
    if hasStaleServerEditTarget(e.lsp, e.buffers, edit):
      e.state.statusMessage = "Buffer changed since last sync; server edit discarded"
      return
        (applied: false, failureReason: some("buffer changed since last didChange"))

    # A server-initiated edit must not touch a file the user has not opened,
    # which is the default refusal of unopened targets.
    let applyResult = applyWorkspaceEdit(e.buffers, edit, "LSP Edit")
    if applyResult.isErr:
      e.recoverFromFailedWorkspaceEdit(edit, applyResult.error)
      let sanitizedErr = sanitizeForLog(applyResult.error)
      let failMsg = "Failed to apply server edit: " & sanitizedErr
      e.state.statusMessage = failMsg
      logInfo("lsp", failMsg)
      addLspMessageLog(failMsg)
      return (applied: false, failureReason: some(sanitizedErr))

    # Sync the server with every buffer we just rewrote.
    for bufferIdx in applyResult.get.modifiedBufferIndexes:
      e.syncBufferAfterEdit(e.buffers[bufferIdx])

    e.clampAllWindowCursors()
    let modifiedCount = applyResult.get.modifiedCount
    var serverMsg =
      "Applied server edit (" & $modifiedCount & " file" &
      (if modifiedCount == 1: "" else: "s") & " modified)"
    serverMsg &= e.buildModifiedPathSuffix(applyResult.get)
    logInfo("lsp", serverMsg)
    addLspMessageLog(serverMsg)
    e.state.statusMessage = serverMsg
    return (applied: true, failureReason: none(string))

proc maybeUpdateLsp*(e: Editor) =
  ## Sync the active buffer once per frame.
  e.lsp.syncBuffer(e.activeBuffer())

proc pollLspCompletion*(e: Editor) =
  ## Poll for pending LSP completion responses
  ## This should be called from the main event loop
  if not e.lsp.enabled:
    return

  if e.state.mode != EditorMode.Insert:
    return

  # Call the insert handler's poll function
  e.handlerManager.insertHandler.pollLspCompletion(e.state)
  e.handlerManager.insertHandler.pollLspResolve(e.state)

proc requestLspFormat*(e: Editor): Future[bool] {.async: (raises: [CancelledError]).} =
  ## Request LSP document formatting and apply edits
  ## Returns true if successful
  {.cast(gcsafe).}:
    try:
      if not e.lsp.enabled:
        e.state.statusMessage = "LSP not enabled"
        return false

      if not e.lspFeatureEnabled(e.activeBuffer(), documentFormatting):
        e.state.statusMessage = "LSP document formatting is disabled"
        return false

      let activeBuffer = e.activeBuffer()
      if not e.lsp.hasFormattingSupport(activeBuffer):
        e.state.statusMessage = "LSP document formatting is not supported"
        return false

      # Snapshot the buffer state before awaiting: the server's edits are
      # positioned against this state and must not be applied if the user
      # typed while the request was in flight
      let versionBeforeRequest = activeBuffer.contentVersion

      # Get formatting result from LSP
      let formatResult = await e.lsp.requestFormatting(
        activeBuffer,
        tabSize = e.state.effectiveShiftWidth(activeBuffer),
        insertSpaces = e.state.expandTab(activeBuffer),
        trigger = lrtUserAction,
      )
      if formatResult.isErr:
        e.state.statusMessage =
          "LSP format failed: " & sanitizeForLog(formatResult.error)
        return false

      let edits = formatResult.get
      if edits.len == 0:
        e.state.statusMessage = "No formatting changes"
        return true

      if activeBuffer.contentVersion != versionBeforeRequest:
        e.state.statusMessage = "Buffer changed during format; edits discarded"
        return false

      # Apply the text edits to the buffer
      let applyResult = applyTextEdits(activeBuffer, edits)
      if applyResult.isErr:
        e.state.statusMessage =
          "Failed to apply edits: " & sanitizeForLog(applyResult.error)
        return false

      e.state.statusMessage =
        "Formatted (" & $edits.len & " edit" & (if edits.len > 1: "s" else: "") & ")"
      return true
    except CancelledError as err:
      raise err
    except TransactionRollbackError as err:
      logError "lsp", "Format aborted, buffer state untrustworthy: " & err.msg
      e.state.statusMessage = "LSP format error: buffer state may be inconsistent"
      return false
    except Exception as err:
      e.state.statusMessage = "LSP format error: " & sanitizeForLog(err.msg)
      return false

proc refreshLspFolds*(e: Editor): Future[void] {.async: (raises: []).} =
  ## Request LSP folding ranges and fold the buffer (LSP "fold all").
  ## Manual folds are preserved. When folding is disabled or unsupported the
  ## existing folds are left untouched. A cursor inside a freshly collapsed
  ## fold stays on its line, as in Vim.
  try:
    if not e.lsp.enabled:
      e.state.statusMessage = "LSP not enabled"
      return
    if not e.lspFeatureEnabled(e.activeBuffer(), foldingRange):
      e.state.statusMessage = "LSP folding range is disabled"
      return

    let activeBuffer = e.activeBuffer()
    template refuseForFoldMethod() =
      if activeBuffer.foldMethod != fmManual:
        e.state.statusMessage =
          "LSP fold is not available with foldmethod=" & $activeBuffer.foldMethod
        return

    refuseForFoldMethod()

    # hasFoldingRangeSupport indexes the capability table; guard the lookup so
    # this raises-[] proc stays exception-free.
    let supported =
      try:
        e.lsp.hasFoldingRangeSupport(activeBuffer)
      except KeyError:
        false
    if not supported:
      e.state.statusMessage = "Folding range is not supported by the language server"
      return

    # Add the LSP ranges collapsed (fold-all); manual folds are kept.
    let foldResult = await lsp_integration.refreshLspFolds(
      e.lsp, activeBuffer, startCollapsed = true, trigger = lrtUserAction
    )
    if foldResult.isErr:
      e.state.statusMessage = "LSP fold failed: " & sanitizeForLog(foldResult.error)
      return
    # 'foldmethod' may have changed while the server answered.
    refuseForFoldMethod()

    let count = foldResult.get
    e.state.statusMessage =
      if count > 0:
        "Folded " & $count & " region(s)"
      else:
        "No foldable regions"
  except TransactionRollbackError as err:
    # This proc is asyncSpawned with raises: [], so an unhandled exception
    # would surface only as an unobserved future failure: surface the failed
    # rollback (untrustworthy buffer) as a status message instead.
    logError "lsp", "Folds aborted, buffer state untrustworthy: " & err.msg
    e.state.statusMessage = "LSP fold error: buffer state may be inconsistent"
  except CancelledError:
    discard

proc renotifyOpenBuffers(e: Editor, langId: string): int =
  ## (Re-)send didOpen for every open buffer whose language is `langId` and
  ## return how many failed. Used both by an explicit `:lspRestart` and by the
  ## automatic crash-recovery path: a freshly (re)started server has no open
  ## documents, so without this its diagnostics/completion stay dead.
  for buf in e.buffers:
    if buf.fullPath.isSome:
      let bufLangIdOpt = e.lsp.service.getLanguageIdFromPath($buf.fullPath.get)
      if bufLangIdOpt.isSome and bufLangIdOpt.get == langId:
        # Old baseline would cause staleness guard to reject future edits.
        if e.lsp.onBufferOpen(buf, serverIsFresh = true).isErr:
          inc result

proc onLspServerRestart*(e: Editor, langId: string) =
  ## Crash-recovery hook: a language server re-initialized after crashing, so
  ## the documents it knew about were lost. Re-open them automatically. Without
  ## this the user would have to run `:lspRestart` by hand to get LSP features
  ## back for the affected buffers.
  let failures = e.renotifyOpenBuffers(langId)
  if failures > 0:
    e.state.statusMessage =
      "LSP server for " & langId & " restarted (" & $failures &
      " buffer(s) failed to re-open; see LSP log)"
  else:
    e.state.statusMessage = "LSP server for " & langId & " restarted automatically"

proc onLspServerLost*(e: Editor, langId: string) {.raises: [].} =
  ## A server that went away sends no publish to replace what it published.
  for buf in e.buffers:
    if buf.diagnostics[dsrcLsp].owner == langId:
      buf.clearDiagnostics({dsrcLsp})

proc restartLspServer*(e: Editor): bool =
  ## Restart LSP server for the current buffer's language
  ## This will start the server even if it was not running
  ## Returns true if successful
  if not e.lsp.enabled:
    e.state.statusMessage = "LSP is not enabled"
    return false

  let activeBuffer = e.activeBuffer()
  if activeBuffer.fullPath.isNone:
    e.state.statusMessage = "No file path for current buffer"
    return false

  let langIdOpt = e.lsp.service.getLanguageIdFromPath($activeBuffer.fullPath.get)
  if langIdOpt.isNone:
    e.state.statusMessage = "No LSP support for this file type"
    return false

  let langId = langIdOpt.get

  # Wipe pending request state BEFORE `stopWorker`: it clears the service-side
  # tables but editor-side `pendingXxxRequestId` fields would keep dangling ids,
  # freezing the feature until an unrelated edit invalidates.
  e.invalidateAllLspCaches()

  # Stop the worker if it exists. Stopping a not-yet-running server is benign,
  # so keep this quiet (LSP log only) rather than surfacing to the status line.
  let stopResult = e.lsp.service.stopWorker(langId)
  if stopResult.isErr:
    logLspDegraded("restart: stop " & langId, stopResult.error)

  # Start the worker
  let startResult = e.lsp.service.startWorker(langId)
  if startResult.isErr:
    e.state.statusMessage =
      "Failed to start LSP server: " & sanitizeForLog(startResult.error)
    return false

  # Re-notify about open buffers for this language. A re-open failure leaves that
  # buffer untracked by the server, so surface it: the user explicitly requested
  # the restart and otherwise has no way to know the feature silently degraded.
  let renotifyFailures = e.renotifyOpenBuffers(langId)

  if renotifyFailures > 0:
    e.state.statusMessage =
      "Restarted LSP server for " & langId & " (" & $renotifyFailures &
      " buffer(s) failed to re-open; see LSP log)"
  else:
    e.state.statusMessage = "Restarted LSP server for " & langId
  return true

proc requestLspExecuteCommand*(
    e: Editor, command: string, args: seq[string] = @[]
): Future[void] {.async: (raises: []).} =
  ## Execute an LSP workspace command
  {.cast(gcsafe).}:
    try:
      if not e.lsp.enabled:
        e.state.statusMessage = "LSP not enabled"
        return

      if not e.lspFeatureEnabled(e.activeBuffer(), executeCommand):
        e.state.statusMessage = "LSP execute command is disabled"
        return

      let activeBuffer = e.activeBuffer()

      # Check if execute command is supported
      if not e.lsp.hasExecuteCommandSupport(activeBuffer):
        e.state.statusMessage = "Execute command not supported by LSP server"
        return

      # Convert string arguments to JSON
      var jsonArgs: seq[JsonNode] = @[]
      for arg in args:
        jsonArgs.add(%arg)

      # Execute the command
      let execResult = await e.lsp.requestExecuteCommand(
        activeBuffer, command, jsonArgs, trigger = lrtUserAction
      )
      if execResult.isErr:
        e.state.statusMessage =
          "LSP executeCommand failed: " & sanitizeForLog(execResult.error)
        return

      let response = execResult.get
      if response.kind == JNull:
        e.state.statusMessage = "Executed: " & command
      else:
        e.state.statusMessage = "Executed: " & command & " -> " & $response
    except CancelledError:
      discard
    except TransactionRollbackError as err:
      logError "lsp", "Execute command aborted, buffer state untrustworthy: " & err.msg
      e.state.statusMessage =
        "LSP executeCommand error: buffer state may be inconsistent"
    except Exception as err:
      e.state.statusMessage = "LSP executeCommand error: " & sanitizeForLog(err.msg)

# LSP request-context helpers live in `lsp_request_context` (Phase A);
# re-exported above so existing callers keep working.
