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

## HandlerResult processor: applies editor-level side effects from a handler
## result. A pure dispatch delegating each kind group to a per-feature ops
## module; trailing overlay/mode transitions live in `processResultEpilogue`.

import std/[options, deques, sequtils]
when not defined(moe.embedded):
  import std/tables

import pkg/[results, chronos]

import
  ../[
    editor, modes, buffer, logger, types, primitives, syntax_checker,
    command_completion, key_bindings, key_router, command_registry, command_line,
    editor_window_state, pending_input, macro_recording, insert_record, wanted_column,
    search_ops, editor_open, editor_mode, prompt_line, editor_window_layout,
    config_sources, hit_enter,
  ]
import
  backup_ops, config_ops, debug_ops, editor_ops, file_ops, handler_result,
  handler_manager, list_ops, lsp_ops, misc_ops, option_ops, picker_ops, recovery_ops,
  tab_page_ops, theme_preview, typeahead, viewer_ops, visual_commands, window_ops
when not defined(moe.embedded):
  import ../terminal_mode

export
  ReplayOutcome, showsMorePrompt, TypeaheadFlush, flushTypeahead,
  UninterruptibleReplayDepth, MaxQueuedInputs

type LayerHook* = proc(e: Editor, keyCombo: KeyCombo): Option[ReplayOutcome] {.closure.}
  ## A layer a key meets on its way to the mode handlers. `none` = it does
  ## not take the key; `some` = it took it, with its outcome. Wired from
  ## handler.nim to avoid an import cycle (the layers' handlers import here).

const ModesNeedingContext =
  {EditorMode.References, EditorMode.DocumentSymbol, EditorMode.CallHierarchy}
  ## Modes that need a payload (an LSP response); `mode_switch`
  ## to one of these is rejected rather than entered with no listing.

var promptLayerHook*: LayerHook = nil
  ## The LSP popups, which read a key before the mappings.
var frontLayerHook*: LayerHook = nil
  ## The layers in front of the mode handlers that run a key as it is: the
  ## command line, Search, Rename, Debug, a viewer's Ctrl-W and Recent File.
var pasteHook*:
  proc(e: Editor, text: sink string, letsHeldGo: bool): ReplayOutcome {.closure.} = nil
  ## Runs a paste taken from the typeahead (see `QueuedKey.letsHeldGo`). Wired
  ## from handler.nim, which pastes.
var interruptHook*: proc(e: Editor, recorded: KeyCombo): KeyInput {.closure.} = nil
  ## Takes a Ctrl-C a long drain found typed: drops the input queued,
  ## records `recorded` and gives the Ctrl-C to run. Wired from handler.nim, as a typed one is.

proc executeCommandOverlay*(
  e: Editor, commandText: string, args: seq[string] = @[]
): ReplayOutcome

proc processResultEpilogue(
  e: Editor, r: HandlerResult, activeBuffer: TextBuffer, hostHandled: var bool
): bool

proc processResultWithHost(
  e: Editor, r: HandlerResult, activeBuffer: TextBuffer, hostHandled: var bool
): bool

proc processResult*(e: Editor, r: HandlerResult, activeBuffer: TextBuffer): bool =
  ## Apply a result unless the host takes ownership of it. Host-handled results
  ## keep the editor running and skip Moe's effects and mode transitions.
  var hostHandled: bool
  e.processResultWithHost(r, activeBuffer, hostHandled)

proc modeSwitchEntry(mode: EditorMode): Option[HandlerResult] =
  ## Entry result for `mode_switch`-able modes that build a listing on entry;
  ## flipping `EditorWindow.mode` alone leaves a dispatcher with no state.
  case mode
  of EditorMode.Filer:
    some(HandlerResult(kind: hrEnterFiler, enterFilerPath: none(string)))
  of EditorMode.RecoveryManager:
    some(HandlerResult(kind: hrEnterRecoveryManager))
  of EditorMode.RecentFile:
    some(HandlerResult(kind: hrRecentFile))
  of EditorMode.Debug:
    some(HandlerResult(kind: hrDebug))
  of EditorMode.Config:
    some(HandlerResult(kind: hrConfig))
  of EditorMode.Terminal:
    some(HandlerResult(kind: hrEnterTerminal, enterTerminalCommand: ""))
  of EditorMode.FileTree:
    some(HandlerResult(kind: hrEnterFileTree, enterFileTreePath: none(string)))
  else:
    none(HandlerResult)

proc closeInsertGroup(e: Editor, buffer: TextBuffer): Result[void, string] =
  ## Turn the open Insert typing group into an undo entry; Insert goes on.
  if not buffer.inTransaction:
    return ok()
  if e.state.editState.visualBlockInsertContext.isSome:
    let ending = if e.state.mode == EditorMode.Insert: bieTyping else: bieLeave
    let finalizeResult = finalizeInsertExit(buffer, e.state, ending)
    if finalizeResult.isErr:
      return err(finalizeResult.error)
    return ok()
  commitInsertModeBoundary(buffer, e.state)

proc reopenInsertGroup(e: Editor, buffer: TextBuffer) =
  ## Start the typing group `closeInsertGroup` ended, Insert or Replace still
  ## going on.
  let error = buffer.openTypingSession(e.state)
  if error.len > 0:
    e.state.statusMessage = error

proc processHistoryResult(e: Editor, r: HandlerResult, activeBuffer: TextBuffer): bool =
  ## Execute undo/redo at a committed Insert boundary. Buffer history rejects
  ## open transactions, so commands such as forced-Insert `Ctrl-o :undo` first
  ## turn the current typing group into an ordinary undo entry.
  let resumeInsert = e.state.mode == EditorMode.Insert
  let boundaryResult = e.closeInsertGroup(activeBuffer)

  if boundaryResult.isErr:
    e.state.failCommand(boundaryResult.error)
  else:
    let ctx = CommandContext(
      buffer: activeBuffer,
      state: e.state,
      viewport: e.viewport,
      motionController: e.motionController,
      keyBindingRegistry: e.keyBindingRegistry,
    )
    let commandId =
      if r.kind == hrUndo:
        builtin(bcEditUndo)
      else:
        builtin(bcEditRedo)
    let historyResult = e.commandRegistry.execute(ctx, commandId)
    if historyResult.isErr:
      e.state.failCommand(historyResult.error)

  if resumeInsert:
    e.reopenInsertGroup(activeBuffer)

  true

proc applyCloseVerdict(
    e: Editor,
    verdict: CloseVerdict,
    force: bool,
    activeBuffer: TextBuffer,
    hostHandled: var bool,
    discardChanges = false,
): bool =
  ## A close that ends the session is the editor's quit, which a host owning
  ## results sees as such. `discardChanges` is `:q!`'s (`applyClose`).
  case verdict.kind
  of cvRefuse:
    e.refuseQuit(verdict, discardChanges)
    true
  of cvEndSession:
    # The verdict has checked the jobs, sparing the one `!` ends.
    e.processResultWithHost(
      HandlerResult(kind: hrQuit, endJobs: true), activeBuffer, hostHandled
    )
  of cvClose:
    e.applyClose(force, discardChanges)

proc processCloseWindow(
    e: Editor, r: HandlerResult, activeBuffer: TextBuffer, hostHandled: var bool
): bool =
  ## Vim's `:quit` or `:close`, whose `!` changes nothing.
  let force = r.forceClose and r.asQuit
  e.applyCloseVerdict(
    e.closeVerdict(force, r.asQuit),
    force,
    activeBuffer,
    hostHandled,
    discardChanges = force,
  )

proc processSaveAndQuit(
    e: Editor, r: HandlerResult, activeBuffer: TextBuffer, hostHandled: var bool
): bool =
  ## As Vim's :wq, the write then :quit, which ends the session only from the
  ## last window and makes its own checks there.
  let typingMode = e.state.mode
  let win = e.activeWindow
  proc reopen() =
    # Only where Insert or Replace still goes on in `activeBuffer`: showing a
    # job the refusal names takes the window or the focus elsewhere.
    if typingMode in {EditorMode.Insert, EditorMode.Replace} and e.activeWindow == win and
        e.state.mode == typingMode and e.activeBuffer == activeBuffer:
      e.reopenInsertGroup(activeBuffer)

  if e.refuseQuitBeforeWrite(r):
    return true
  # As Vim's Ctrl-o, the command is typed from out of the typing, whatever
  # comes of it: an indent nothing was typed after goes, and a Visual-block
  # insert ends, so the write has what it copies.
  if typingMode == EditorMode.Insert:
    clearAutoIndentIfUnedited(activeBuffer, e.state)
  let closed = e.closeInsertGroup(activeBuffer)
  if closed.isErr:
    e.state.failCommand(closed.error)
    return true
  let written = e.writeForQuit(r)
  if written.isNone:
    reopen()
    return true
  # `!` forces the write, not the end of a job the window shows.
  let force = r.forceQuitAfterSave and not e.showsRunningJob(win)
  let close =
    if e.state.mode == EditorMode.Config:
      # As `:q` there, the viewer's own quit, wherever the viewer sits.
      HandlerResult(kind: hrConfigQuit)
    else:
      HandlerResult(kind: hrCloseWindow, forceClose: force, asQuit: true)
  var closeTaken = false
  if close.kind == hrCloseWindow and e.interceptHostResult(close):
    closeTaken = true
    result = true
  elif close.kind == hrCloseWindow:
    let verdict = e.closeVerdict(force, asQuit = true)
    if verdict.kind == cvRefuse:
      # As Vim, the write stands and the :quit after it fails. Unlike Vim,
      # which unloads the written buffer on going to the change, moe keeps it.
      e.reportRefusedQuitWrite(written.get, verdict)
      reopen()
      return true
    result = e.applyCloseVerdict(verdict, force, activeBuffer, closeTaken)
  else:
    result = e.processResultWithHost(close, activeBuffer, closeTaken)
  hostHandled = hostHandled or closeTaken
  if not result:
    # The session ends with the write, so stderr is where these are read.
    for warning in written.get.warnings:
      e.state.exitReports.add warning
    if written.get.wrote.len > 0:
      logInfo("handler", "Wrote before quitting: " & written.get.wrote)
    logInfo("handler", "Quitting editor")
    return
  e.reportQuitWrite(written.get)
  reopen()

proc processResultWithHost(
    e: Editor, r: HandlerResult, activeBuffer: TextBuffer, hostHandled: var bool
): bool =
  ## Apply the editor-level side effects implied by `r`. Returns true to
  ## continue the main loop, false to quit.

  # The handler has no editor to tell which moerc.toml is in use; the host
  # sees the path as before.
  var r = r
  if r.kind == hrEdit and r.editConfigFile:
    r.editFilename = some(e.state.timing.configSources.configFilePath)

  # A viewer is what the window shows, so `:bd` ends it and leaves the tab it
  # covers alone. A host owning results sees the quit, not a delete of a buffer
  # nobody is looking at.
  if r.kind == hrBufferDelete and r.deleteBufferArg.len == 0:
    let quit = e.activeWindow.viewerQuit()
    if quit.isSome:
      return e.processResultWithHost(quit.get, activeBuffer, hostHandled)

  # A host sees the quit of the viewer it is.
  if r.kind == hrViewerQuit:
    let quit = e.activeWindow.viewerQuit()
    if quit.isNone:
      e.state.failCommand("Not in a viewer")
      return true
    return e.processResultWithHost(quit.get, activeBuffer, hostHandled)

  # As `:q` and `:close` there, `<C-w>q` and `<C-w>c` end the Config viewer,
  # wherever it sits, and a host sees that quit.
  if r.kind == hrCloseWindow and e.state.mode == EditorMode.Config:
    return e.processResultWithHost(
      HandlerResult(kind: hrConfigQuit), activeBuffer, hostHandled
    )

  # A mapping's next key runs with no frame in between.
  defer:
    e.syncBufferListings()
    # Terminal views follow the session's sub-mode the dispatcher set, also
    # when the host takes the result.
    when not defined(moe.embedded):
      if e.activeWindow.modeState.kind == mskTerminal:
        e.syncTerminalWindows(e.activeWindow.modeState.terminal)

  # Before the host: one with no way to start moe again must not take
  # `:restart` for a quit.
  if r.kind == hrQuit and r.restart:
    let blocker =
      if e.state.restartBlocker.isNil:
        "E319: Sorry, the command is not available in this version"
      else:
        let reason = e.state.restartBlocker()
        if reason.len > 0:
          "Cannot restart: " & reason
        else:
          ""
    if blocker.len > 0:
      e.state.failCommand(blocker)
      return true

  if e.interceptHostResult(r):
    hostHandled = true
    return true

  # Process the result
  case r.kind
  of hrQuit:
    if not r.endJobs and
        e.refuseQuitForRunningJob(
          show = true, endKeys = (if r.restart: ":restart!" else: ":qa!")
        ):
      return true
    e.state.restartRequested = r.restart
    return false # Signal app should quit
  of hrCquit:
    e.state.exitCode = 1
    return false # Signal app should quit with non-zero exit code
  of hrSaveAndQuit:
    return e.processSaveAndQuit(r, activeBuffer, hostHandled)
  of hrCloseWindow:
    return e.processCloseWindow(r, activeBuffer, hostHandled)
  of hrSaveAllAndQuit:
    return e.processSaveAllAndQuitResult(r)
  of hrGotoLine:
    e.processGotoLineResult(r, activeBuffer)
    return true # Skip the epilogue's status-line overwrite, like ops-moved kinds
  of hrJumpToBuffer, hrBufferNext, hrBufferPrev, hrBufferFirst, hrBufferLast, hrBuffer,
      hrNextWindow, hrPrevWindow, hrMoveWindowLeft, hrMoveWindowDown, hrMoveWindowUp,
      hrMoveWindowRight, hrMaximizeWindowHeight, hrIncreaseWindowHeight,
      hrDecreaseWindowHeight, hrIncreaseWindowWidth, hrDecreaseWindowWidth,
      hrEqualizeWindows, hrSwapWindow, hrOnlyWindow, hrBufferDelete, hrTerminalQuit,
      hrFileTreeQuit:
    return e.processWindowResult(r, activeBuffer)
  of hrFilerOpenFile, hrFilerOpenFileVSplit, hrFilerOpenFileHSplit, hrFileTreeOpenFile,
      hrFilerDeleteFile, hrOpenUri, hrQuickRun, hrVSplit, hrHSplit, hrNew, hrVnew,
      hrTabNew, hrEdit, hrEnew:
    return e.processFileResult(r, activeBuffer)
  of hrTabPage:
    return e.processTabPageResult(r)
  of hrSwitchTerminal:
    if r.terminalSwitch == tsToggle and not e.hasTerminal:
      return e.processResultWithHost(
        HandlerResult(kind: hrEnterTerminal, enterTerminalCommand: ""),
        activeBuffer,
        hostHandled,
      )
    return e.processWindowResult(r, activeBuffer)
  of hrFilerShowInfo:
    # Show file information in status line
    e.state.statusMessage = r.filerFileInfo
    return true
  of hrLogViewerQuit, hrLogViewerRefresh, hrHelpViewerQuit, hrReferencesQuit,
      hrReferencesJumpTo, hrDocumentSymbolQuit, hrDocumentSymbolJumpTo,
      hrCallHierarchyQuit, hrCallHierarchyJumpTo, hrCallHierarchyRequestIncoming,
      hrCallHierarchyRequestOutgoing, hrBufferManagerQuit, hrBufferManagerSelectBuffer,
      hrBufferManagerDeleteBuffer, hrBookmarkManagerQuit, hrBookmarkManagerJump,
      hrBookmarkManagerDelete, hrBackupManagerQuit, hrRecoveryManagerQuit,
      hrDiffViewerQuit, hrDiffViewerToggleView, hrDiffViewerToggleWord, hrFilerQuit,
      hrRecentFileQuit, hrLspLog:
    return e.processViewerResult(r)
  of hrConfigQuit, hrConfigSaveConfig, hrPutConfigFile:
    return e.processConfigResult(r)
  of hrBackupManagerRefresh, hrBackupManagerRestore, hrBackupManagerDelete,
      hrBackupManagerOpenDiff:
    return e.processBackupResult(r)
  of hrRecoveryManagerRefresh, hrRecoveryManagerRestore,
      hrRecoveryManagerToggleReviewed, hrRecoveryManagerDiscard:
    return e.processRecoveryResult(r)
  of hrLspGotoDefinition, hrLspGotoDeclaration, hrLspFindReferences,
      hrLspDocumentSymbol, hrLspCodeLensExecute, hrLspCallHierarchyIncoming,
      hrLspCallHierarchyOutgoing, hrLspTypeDefinition, hrLspImplementation, hrLspHover,
      hrLspRename, hrLspSelectionRange, hrLspDocumentLink, hrLspFormat, hrLspRestart,
      hrLspFold, hrLspExecuteCommand:
    return e.processLspResult(r, activeBuffer)
  of hrHandled, hrUnhandled, hrSubstituteNoMatch:
    discard # Fall through to post-processing
  of hrError:
    e.state.statusMessage = r.errorMessage
  of hrEnterFiler, hrEnterFileTree, hrRecentFile, hrEnterLogViewer, hrEnterHelpViewer,
      hrEnterBufferManager, hrEnterBookmarkManager, hrEnterBackupManager,
      hrEnterRecoveryManager, hrEnterTerminal:
    return e.processViewerResult(r)
  of hrSave:
    e.processSaveResult(r, activeBuffer)
    return true # Unified: ops-moved kinds keep their own status message
  of hrSaveAll:
    e.processSaveAllResult(r)
    return true # Unified: ops-moved kinds keep their own status message
  of hrSetBoolOption, hrSetIntOption, hrSetFloatOption, hrSetChoiceOption,
      hrToggleBoolOption, hrShowOption, hrSetSyntaxLanguage:
    return e.processSetOptionResult(r, activeBuffer)
  of hrUndo, hrRedo:
    return e.processHistoryResult(r, activeBuffer)
  of hrClearSearchHighlight, hrStripWhitespace, hrShellCommand, hrBackground, hrMan,
      hrSubstitute, hrDeleteLines, hrBuild, hrFilter, hrJobs, hrChangeDir,
      hrPrintWorkingDir:
    return e.processMiscResult(r, activeBuffer)
  of hrDebug:
    return e.processDebugResult(r)
  of hrConfig:
    return e.processConfigResult(r)
  of hrTheme:
    return e.processMiscResult(r, activeBuffer)
  of hrJumpList:
    return e.processJumpResult(r)
  of hrChanges:
    return e.processChangeResult(r)
  of hrRegisters:
    e.showRegisters(r.hrRegisterNames)
    return true
  of hrVersion:
    e.showVersion()
    return true
  of hrConflictNext:
    return e.processConflictJumpResult(r)
  of hrConflictPrev:
    return e.processConflictJumpResult(r)
  of hrDebugViewerQuit:
    return e.processDebugResult(r)
  of hrRecentFileOpenFile:
    logWarn(
      "result_processor",
      "unreachable kind reached processResult: " & $r.kind &
        " (handled by handler.handleRecentFileModeKeyCombo)",
    )
    discard # Handled by handler.handleRecentFileModeKeyCombo; unreachable here.
  of hrMapAdd, hrMapRemove, hrMapClear, hrMapList:
    logWarn(
      "result_processor",
      "unreachable kind reached processResult: " & $r.kind &
        " (folded by handleCommandMode)",
    )
    discard # Folded to hrHandled/hrError by handleCommandMode; unreachable here.
  of hrPickerEnter:
    return e.processPickerEnter(r)
  of hrPickerOpen:
    let target = r.pickerTarget
    case target.kind
    of ptkFile:
      return e.processPickerOpen(r, JumpSubject(isBuffer: false, path: target.path))
    of ptkBuffer:
      return e.processPickerOpen(r, JumpSubject(isBuffer: true, id: target.buffer))
    of ptkLocation:
      return e.processPickerOpen(
        r,
        JumpSubject(isBuffer: false, path: target.locPath),
        some(
          TargetPosition(line: target.locLine, column: target.locColumn, unit: cuByte)
        ),
      )
    of ptkExCommand:
      let queued = e.hostResultRequestCount
      case e.executeCommandOverlay(":" & target.command)
      of roQuit:
        return false
      of roAbort:
        # A failed command beeps, as an item that fails to open does; one a
        # host took did not fail.
        if e.hostResultRequestCount == queued:
          e.state.beep()
      of roContinue:
        discard
      return true
  of hrViewerQuit:
    discard # Replaced above by the quit of the viewer in the window.
  of hrPlaybackMacro, hrExecCommand, hrRepeatInsert:
    logWarn(
      "result_processor",
      "unreachable kind reached processResult: " & $r.kind &
        " (intercepted by processReplayedResult)",
    )
    discard # Consumed by processReplayedResult; only reaches here defensively.

  return e.processResultEpilogue(r, activeBuffer, hostHandled)

proc processResultEpilogue(
    e: Editor, r: HandlerResult, activeBuffer: TextBuffer, hostHandled: var bool
): bool =
  ## Post-processing for falling-through arms (hrHandled / hrUnhandled /
  ## hrError / hrSubstituteNoMatch): overlay and mode transitions, viewer buffer
  ## regeneration, status messages. Returns true to continue the main loop.
  #
  # Handle overlay transitions
  let overlayTransition = r.getOverlayTransition()
  if overlayTransition.isSome:
    case overlayTransition.get
    of okCommand:
      openCommandLine(e.activeBuffer, e.state)
    of okSearch:
      # Most handlers open the search themselves, with its count.
      if not e.state.isSearchOverlay:
        e.state.enterSearchOverlay(e.state.input.search.direction)
    of okRename:
      e.state.enterRenameOverlay(
        e.state.renameState.originalWord, e.state.renameState.cursorLine,
        e.state.renameState.cursorColumn,
      )
    of okPicker:
      discard # Only `:picker` opens one, with its source

  # Handle mode transitions
  let modeTransition = r.getModeTransition()
  if modeTransition.isSome:
    let oldMode = e.state.mode
    let newMode = e.effectiveMode(modeTransition.get)

    # Replay a `mode_switch`-named viewer's real entry result so it never
    # goes live without its state — but only if not already live (Escape back
    # into a shown viewer just flips the mode). viewerEntry is the source of
    # truth; modeState.kind could have been reset behind its back.
    let alreadyLive =
      e.activeWindow.viewerEntry.isSome and
      e.activeWindow.viewerEntry.get.kind == modeStateKind(newMode)

    if not alreadyLive and newMode in ModesNeedingContext:
      e.state.failCommand("Cannot switch to " & $newMode & " mode directly")
      return true

    # Switching between Visual kinds keeps where Visual was entered from.
    if not (oldMode.isVisualAllMode and newMode.isVisualAllMode):
      e.state.previousMode = oldMode

    # FileTree toggles, so replaying its entry would close the open sidebar;
    # focus it instead.
    let focused = newMode == EditorMode.FileTree and e.focusFileTreeWindow()

    let entry =
      if alreadyLive or focused:
        none(HandlerResult)
      else:
        modeSwitchEntry(newMode)
    if entry.isSome:
      if not e.processResultWithHost(entry.get, activeBuffer, hostHandled):
        return false
      if hostHandled:
        return true
    elif not focused:
      e.setMode(newMode)
      if newMode == EditorMode.Replace or newMode.isVisualAllMode:
        # As in Vim, the mode message replaces what a mapping showed before it.
        # Insert does so in `enterInsert`.
        e.state.statusMessage = ""

      # Adjust cursor when transitioning from Insert or Replace to Normal mode
      # Ctrl-o has placed the cursor itself (leaveInsertForCtrlO)
      if oldMode in {EditorMode.Insert, EditorMode.Replace} and
          newMode == EditorMode.Normal and not e.state.resumesInsert:
        let oldColumn = e.activeWindow.cursor.column

        logDebug(
          "handler",
          $oldMode & "→Normal transition: line=" & $e.activeWindow.cursor.line &
            " oldColumn=" & $oldColumn,
        )

        e.activeWindow.adjustCursorAfterInsertExit()

        if oldColumn != e.activeWindow.cursor.column:
          logDebug(
            "handler",
            "Cursor adjusted: " & $oldColumn & " → " & $e.activeWindow.cursor.column,
          )

  # Filer buffer regeneration after state changes (e.g. enterDirectory, toggleHidden)
  if e.state.mode == EditorMode.Filer:
    e.refreshFilerBuffer(e.activeWindow)

  # FileTree buffer regeneration after state changes (check all windows since
  # the file tree sidebar may not be the active window)
  for win in e.windowManager.windows:
    if win.isSidebar and win.modeState.kind == mskFileTree and
        win.modeState.fileTree.needsBufferRefresh:
      e.showFileTree(win)

  # Set status message if any
  let statusMsg = r.getStatusMessage()
  if statusMsg.len > 0:
    e.state.statusMessage = statusMsg

  # Show syntax check message for current cursor line (if no other status message)
  if statusMsg.len == 0:
    let syntaxMsg = e.activeBuffer().syntaxCheckMessage(e.activeWindow.cursor.line)
    if syntaxMsg.isSome:
      e.state.statusMessage = syntaxMsg.get

  return true # Continue running

proc armInsertResume*(state: EditorState) =
  ## A command input starts: a key, typed or replayed, a paste, a pointer press,
  ## a scroll or Ctrl-C. Once it is done, it ends the wait Ctrl-o set before
  ## it, but not one it sets itself (Vim's CA_COMMAND_BUSY). A Normal command
  ## that starts with no wait ends the hold of a Visual mapping, as Vim's
  ## normal_cmd clears old_mapped_len when restart_edit is 0.
  if state.insertResume.stage == irWaiting:
    state.insertResume.stage = irArmed
  elif not state.resumesInsert and
      (state.mode == EditorMode.Normal or state.mode.isVisualAllMode):
    state.insertResumeHeld = false

proc settleInsertResume*(e: Editor, commandEnds = true) =
  ## Vim checks restart_edit at the end of each Normal command; this runs at
  ## the end of each input, typed or replayed. A command is done once it
  ## returns: one that sends an LSP request does not wait for the response,
  ## so no later key runs as a Normal command. Once the command Ctrl-o waits
  ## for is done, Insert or Replace resumes from Normal mode, Visual mode keeps
  ## waiting, and any other mode ends the wait. Nothing resumes once the editor
  ## has decided to quit. Without `commandEnds`, between inputs, a window that
  ## took the focus on its own and cannot take typing leaves the mode waiting for
  ## one that can (`parkedTyping`), as it does when it takes the focus from
  ## Insert or Replace.
  let state = e.state
  if not state.resumesInsert:
    return
  # Vim's edit() clears restart_edit, so Insert or Replace entered anyhow, in
  # a held mapping or a macro too, ends the wait.
  if state.mode in {EditorMode.Insert, EditorMode.Replace}:
    state.insertResume = InsertResume()
    return
  # The CodeLens picker the command opens takes keys, so the command goes on
  # until it closes.
  if state.insertResume.stage != irArmed or state.insertResumeHeld or state.quitDecided or
      state.hasOverlay or hasPendingBuiltinInput(e) or e.keyRouter.isHoldingKeys or
      state.mode.isVisualAllMode or state.lspCache.codeLensPicker.isActive:
    return
  # Vim resumes Insert silently in a buffer it cannot change, so the command's
  # message stays; Insert cannot hold such a buffer here.
  if state.mode != EditorMode.Normal or e.activeBuffer.readOnly:
    if not commandEnds:
      let
        resume = state.insertResume
        window = if resume.left.isNil: state.activeWindow else: resume.left
      state.parkedTyping = some(
        ParkedTyping(
          mode: resume.mode,
          insertStart: InsertStart(at: window.cursor, stop: window.cursor),
          window: window,
        )
      )
    state.giveUpInsertResume()
    return
  let resume = state.insertResume
  state.insertResume = InsertResume()
  # Vim resumes past the end of the line if the cursor is on its last character
  # and either Ctrl-o left that line there (ins_at_eol) or the column vertical
  # moves want is right of it, as Insert shows it: a tab on its first cell. It
  # keeps that column (arrow_used).
  let
    wanted = state.wanted
    line = e.activeBuffer.getLine(state.cursor.line)
    lastColumn = line.charLen - 1
    append =
      state.cursor.column == lastColumn and (
        resume.lineEnd == some(state.cursor.line) or
        wanted.cell >
        line.cursorCell(state.cursor.column, state.tabStop, onTabEnd = false)
      )
    message = state.statusMessage
    resumedAt = state.cursor
  discard e.processResult(
    e.handlerManager.runInsertCommand(e, append, resume.mode), e.activeBuffer
  )
  # Vim notes where typing starts before stepping past the end of the line, and
  # takes the resume for a cursor move (arrow_used).
  if state.mode == resume.mode:
    state.resumeTyping(resumedAt)
  state.wanted = wanted
  # The command's message stays, as in Vim, over the syntax check's.
  if message.len > 0:
    state.statusMessage = message

const MaxMapDepth* = 1000
  ## How many mappings may expand with no input run between them, as Vim's
  ## 'maxmapdepth'.

proc putRepeatInTypeahead(e: Editor, r: HandlerResult): ReplayOutcome

proc drainTypeahead(
  manager: HandlerManager,
  e: Editor,
  outcome: ReplayOutcome,
  ends = false,
  letsHeldGo = false,
  onStop: proc() = nil,
): ReplayOutcome

template withTypeahead(
    manager: HandlerManager, e: Editor, body: untyped
): ReplayOutcome =
  ## `body`, then the typeahead, but for what waits behind the more-prompt.
  e.drainingTypeahead:
    manager.drainTypeahead(e, body)

proc processReplayedResult*(
    e: Editor, r: HandlerResult, activeBuffer: TextBuffer
): ReplayOutcome =
  ## Processor for the result of a key run from the typeahead or by `runKey`.
  ## Applies full side effects via `processResult` — no kind is silently
  ## dropped — and returns whether the drain should keep going.
  ## `hrPlaybackMacro`, `hrRepeatInsert` and `@:`'s `hrExecCommand` put their
  ## inputs in front of the typeahead, so a failure stops the rest and the
  ## keys after them.
  if r.kind == hrExecCommand:
    # A `:` line runs from Normal mode: a mapping in Insert or Replace leaves
    # it first, as the <Esc> of `<Esc>:w<CR>` does, and runs after the
    # count's repeats leaving puts in front of the typeahead, as in Vim.
    let queued = e.keyRouter.typeahead.len
    let left =
      case e.state.mode
      of EditorMode.Insert:
        processReplayedResult(e, e.handlerManager.leaveInsert(e), activeBuffer)
      of EditorMode.Replace:
        processReplayedResult(e, e.leaveReplace(), activeBuffer)
      else:
        roContinue
    if left != roContinue:
      return left
    let putIn = e.keyRouter.typeahead.len - queued
    if putIn == 0:
      if e.interceptHostResult(r):
        return roAbort
      if not r.execAsRegister:
        return e.executeCommandOverlay(":" & r.execLine.text, r.execLine.args)
    var front: seq[QueuedKey]
    for _ in 0 ..< putIn:
      front.add e.keyRouter.typeahead.popFirst()
    # Vim stuffs the command line count times, after the Insert Ctrl-o waits
    # for. A host asked after the repeats are typed takes it then.
    if r.execAsRegister:
      e.setInsertResumeAside()
    e.keyRouter.typeahead.addFirst QueuedKey(
      kind: qkExecLine,
      line: r.execLine,
      lineTimes: if r.execAsRegister: r.execCommandCount else: 1,
      lineTyped: e.state.keyTyped,
      lineAsRegister: r.execAsRegister,
      lineAsksHost: putIn > 0,
      depths: e.replayDepths,
    )
    e.keyRouter.putInTypeahead(front)
    return roContinue
  if r.kind == hrRepeatInsert:
    # `<C-o>.` resumes Insert once the keys are typed and Insert is left.
    e.setInsertResumeAside()
    return e.putRepeatInTypeahead(r)
  if r.kind == hrPlaybackMacro:
    # Vim queues the Insert that Ctrl-o waits for after the register's keys, so
    # the whole macro runs before it resumes.
    e.setInsertResumeAside()
    e.putRegisterInTypeahead(r.playbackMacroKeys, r.playbackMacroCount)
    return roContinue
  let queued = e.hostResultRequestCount
  let shouldContinue = e.processResult(r, activeBuffer)
  if e.hostResultRequestCount > queued or r.kind == hrError:
    return roAbort
  if not shouldContinue:
    return roQuit
  roContinue

proc putReplayInTypeahead(
    e: Editor, combos: seq[KeyCombo], remapFrom: int, meetsViewKeys: bool
): ReplayOutcome =
  ## Put `combos`, a mapping's right-hand side, in front of the typeahead to
  ## run one replay deeper, as Vim puts it in place of the left-hand side.
  ## Mappings take the keys from `remapFrom` on. `meetsViewKeys` is as in `KeyInput`.
  if combos.len == 0:
    return roContinue
  var depths = e.replayDepths
  # Past 'maxmapdepth', so mappings that expand with no input run still end
  # with E223 first.
  if e.stopsTooDeep(depths.playback, MaxMapDepth):
    return roAbort
  var keys = newSeq[KeyInput](combos.len)
  for i, k in combos:
    keys[i] = KeyInput(
      combo: k, remap: i >= remapFrom, meetsViewKeys: meetsViewKeys, typed: false
    )
  depths.playback += 1
  e.keyRouter.putInTypeahead(keys, depths)
  roContinue

proc endPromptWaits(e: Editor) =
  ## End the key the prompt waits for after a Ctrl-R or a Ctrl-V, or a picker
  ## after its `d`, `c` or `g`.
  discard e.state.input.line.endWait()
  discard e.state.cancelPickerPending()

proc playbackBreak(e: Editor): ReplayOutcome =
  ## End what the keys before a `BreakMark` began, as the input recorded there
  ## did: it was a command of its own, so Insert may resume after it.
  result = roContinue
  e.asCommand:
    e.state.armInsertResume()
    if e.state.hasOverlay:
      e.endPromptWaits()
    else:
      e.state.pendingInput.cancelAll(e.keyRouter.registry)
  if result != roQuit:
    e.settleInsertResume()

proc playbackClick(e: Editor, row, cell: int): ReplayOutcome =
  ## End the waiting operator as the click recorded there did. The playback
  ## stops if it cannot, as the keys after a change are its text.
  result = roContinue
  e.asCommand:
    e.state.armInsertResume()
    if not e.operatorTakesClick:
      result = roAbort
    else:
      e.updateViewportReservedLines()
      # As for `.`, the cell is one of the window that shows the cursor.
      e.updateViewportForCursor(e.cursor)
      if not e.operateUpToCell(row, cell):
        result = roAbort
    e.state.pendingInput.cancelAll(e.keyRouter.registry)
  if result != roQuit:
    e.settleInsertResume()

proc playbackSelection(e: Editor): ReplayOutcome =
  ## Stop the playback in Normal mode. What comes next is typed by a user who
  ## has not seen the selection, so Insert or Replace does not resume.
  e.state.statusMessage = ""
  if not e.state.hasOverlay:
    e.suspendTypingForSelection()
  e.state.giveUpInsertResume()
  if e.state.statusMessage.len == 0:
    e.state.statusMessage = "Cannot replay a mouse selection in a macro"
  roAbort

proc runExecLine(e: Editor, queued: QueuedKey): ReplayOutcome =
  ## Run `@:`'s line, with its repeats after it, unless the host takes it.
  if queued.lineAsksHost and
      e.interceptHostResult(
        HandlerResult(
          kind: hrExecCommand,
          execLine: queued.line,
          execCommandCount: queued.lineTimes,
          execAsRegister: queued.lineAsRegister,
        )
      ):
    return roAbort
  if queued.lineTimes > 1:
    var rest = queued
    rest.lineTimes -= 1
    rest.lineAsksHost = false
    e.keyRouter.typeahead.addFirst rest
  let wasTyped = e.state.keyTyped
  e.state.keyTyped = queued.lineTyped
  try:
    e.asCommand:
      result = e.executeCommandOverlay(":" & queued.line.text, queued.line.args)
  finally:
    e.state.keyTyped = wasTyped

proc putRepeatInTypeahead(e: Editor, r: HandlerResult): ReplayOutcome =
  ## Put an Insert record in front of the typeahead to type again (`.`,
  ## Ctrl-A, the count of `3ifoo`), its keys unmapped, and to leave Insert
  ## after if asked, as Vim stuffs it. The count's repeats type what is
  ## recorded, so the record does not take them again. A repeat that stops for
  ## its depth still leaves Insert, as its Escape was to.
  if e.stopsTooDeep(e.state.pendingInput.macroState.playbackDepth):
    if r.repeatLeave and e.state.mode == EditorMode.Insert:
      let message = e.state.statusMessage
      discard processReplayedResult(e, e.handlerManager.leaveInsert(e), e.activeBuffer)
      e.state.statusMessage = message
    return roAbort
  let repeated = RepeatedInsert(
    typed: r.repeatTyped,
    newLine: r.repeatNewLine,
    leave: r.repeatLeave,
    outer: e.replayDepths,
  )
  let hasSteps = r.repeatTyped.len > 0 or r.repeatNewLine.isSome
  let rounds = if hasSteps: r.repeatTimes else: 0
  if rounds > 0:
    var depths = repeated.outer
    depths.playback += 1
    depths.repeating = depths.repeating or not r.repeatAsTyping
    e.keyRouter.typeahead.addFirst QueuedKey(
      kind: qkRepeatInsert, repeated: repeated, repeatRounds: rounds, depths: depths
    )
  elif repeated.leave:
    e.keyRouter.typeahead.addFirst QueuedKey(
      kind: qkRepeatInsert, repeated: repeated, depths: repeated.outer
    )
  roContinue

proc typeAgain(e: Editor, queued: QueuedKey): ReplayOutcome =
  ## Type the next step of an Insert record again, with the steps after it
  ## behind it, until Insert is left. After the last round, leave Insert if
  ## asked.
  let repeated = queued.repeated
  if queued.repeatRounds == 0:
    if repeated.leave and e.state.mode == EditorMode.Insert:
      return processReplayedResult(e, e.handlerManager.leaveInsert(e), e.activeBuffer)
    return roContinue
  if e.state.mode != EditorMode.Insert:
    return roContinue
  let newLine = ord(repeated.newLine.isSome)
  var rest = queued
  rest.repeatStep += 1
  if rest.repeatStep == repeated.typed.len + newLine:
    rest.repeatStep = 0
    rest.repeatRounds -= 1
    if rest.repeatRounds == 0:
      rest.depths = repeated.outer
  if rest.repeatRounds > 0 or repeated.leave:
    e.keyRouter.typeahead.addFirst rest
  let step = queued.repeatStep - newLine
  let typed =
    if step < 0:
      # Enter at the end of what o or O typed, on the line above the last
      # lines it leaves as they are. A pair closed as typed leaves the cursor
      # short of it.
      let buffer = e.activeBuffer
      let line = clamp(buffer.len - 1 - repeated.newLine.get, 0, buffer.len - 1)
      e.state.cursor = BufferPosition(line: line, column: buffer.getLine(line).charLen)
      TypedInput(kind: tiKey, key: KeyCombo(isSpecial: true, special: skEnter))
    else:
      repeated.typed[step]
  if typed.kind != tiKey:
    # As every input that types; a key does so where it runs.
    let error = e.activeBuffer.openTypingSession(e.state)
    if error.len > 0:
      e.state.statusMessage = error
      return roAbort
  case typed.kind
  of tiKey:
    e.keyRouter.typeahead.addFirst QueuedKey(
      kind: qkKey,
      input: KeyInput(combo: typed.key, remap: false, typed: false),
      depths: queued.depths,
      stuffed: true,
    )
    roContinue
  of tiText:
    processReplayedResult(e, e.handlerManager.typeText(e, typed), e.activeBuffer)
  of tiRight:
    processReplayedResult(e, e.handlerManager.typeRight(e), e.activeBuffer)
  of tiReindent:
    processReplayedResult(e, e.handlerManager.typeReindent(e), e.activeBuffer)

proc stopRecursiveMapping(editor: Editor): ReplayOutcome =
  ## End a mapping that keeps expanding, as Vim's E223 does.
  editor.keyRouter.mapExpandDepth = 0
  editor.state.statusMessage = "recursive mapping (max " & $MaxMapDepth & ")"
  roAbort

proc replayMappingKeys(editor: Editor, mapping: RuntimeKeyMapping): ReplayOutcome =
  ## `:noremap` keys run unmapped; `:map` keys meet the mappings again, all
  ## but the first when they start with the left-hand side, so `:map a ab`
  ## does not recur, as in Vim. Either way only the keys themselves: a
  ## register they run is mapped as when typed, as in Vim. Mappings that keep
  ## expanding with no input run end at `MaxMapDepth`, as Vim's E223; ones
  ## that run a key each time go on until a key fails or a Ctrl-C stops them.
  let router = editor.keyRouter
  router.mapExpandDepth += 1
  if router.mapExpandDepth >= MaxMapDepth:
    return editor.stopRecursiveMapping()
  let targetKeys = mapping.targetKeys
  let remapFrom =
    if mapping.noremap:
      targetKeys.len
    elif targetKeys.startsWith(mapping.triggerKeys):
      1
    else:
      0
  editor.putReplayInTypeahead(targetKeys, remapFrom, mapping.ofView)

proc forgetFilerEscape*(win: EditorWindow) =
  ## Input the Filer handler never sees comes between two Escapes.
  if win.modeState.kind == mskFiler:
    win.modeState.filer.lastKeyWasEscape = false

proc forgetEscape(editor: Editor) =
  ## A key no handler gets comes between two Escapes, which then do not hide the
  ## search matches.
  editor.state.lastKeyWasEscape = false
  let win = editor.activeWindow
  case win.modeState.kind
  of mskFiler:
    win.modeState.filer.lastKeyWasEscape = false
  of mskFileTree:
    win.modeState.fileTree.lastKeyWasEscape = false
  of mskConfig:
    win.modeState.config.lastKeyWasEscape = false
  else:
    discard

proc replayRuntimeKeySequence(
    editor: Editor, mapping: RuntimeKeyMapping, lhsKeys: seq[KeyInput]
): ReplayOutcome =
  ## Put the RHS of a fired runtime key-sequence mapping, whose left-hand side
  ## took `lhsKeys`, in front of the typeahead. Vim resumes the Insert Ctrl-o
  ## waits for in the middle of a mapping, but not of one typed in Visual mode
  ## (old_mapped_len): its keys after the one that leaves Visual are still
  ## Normal mode commands, so Insert does not resume while replayed input is
  ## left, after a Ctrl-o in it too. It is held only if nothing replayed was
  ## in the typeahead when its keys were read (mapped_len == 0).
  let state = editor.state
  let holds =
    state.resumesInsert and state.mode.isVisualAllMode and lhsKeys.allIt(it.typed) and
    editor.holdsOnlyTyped
  # Recorded as they are read, whatever comes of them, as in Vim. The next read
  # goes on with this one.
  state.pendingInput.macroState.fetchTypedKeys(lhsKeys.recorded, expands = true)
  result = editor.replayMappingKeys(mapping)
  if holds and not editor.holdsOnlyTyped:
    state.insertResumeHeld = true
  if mapping.targetKeys.len == 0:
    # `<Nop>` sends the handler no key.
    editor.forgetEscape()
    if state.insertResume.stage == irArmed and state.mode == EditorMode.Normal:
      # It runs no command either, so Ctrl-o still waits for one, as in Vim. In
      # Visual mode that one has started.
      state.insertResume.stage = irWaiting

proc runRuntimeCommand(
    editor: Editor, mapping: RuntimeKeyMapping, lhsKeys: seq[KeyInput]
): Option[ReplayOutcome] =
  ## Run the command an `rmkCommand` mapping holds, with the arguments it gives,
  ## once its left-hand side `lhsKeys` is read. `none` when it holds none that
  ## can run here, which runs nothing and puts the keys back unread.
  editor.activeWindow.forgetFilerEscape()
  let recorded = lhsKeys.recorded
  editor.state.pendingInput.macroState.fetchTypedKeys(recorded)
  let cmdResult = executeCommandDirect(mapping.command)
  if cmdResult.isNone:
    editor.state.pendingInput.macroState.unfetchTypedKeys(recorded.len)
    return none(ReplayOutcome)
  some(processReplayedResult(editor, cmdResult.get, editor.activeBuffer))

proc runViewCommand(
    manager: HandlerManager,
    editor: Editor,
    mapping: RuntimeKeyMapping,
    lhsKeys: seq[KeyInput],
): ReplayOutcome =
  ## Run the command `lhsKeys` are mapped to in a listing, as a key bound to it
  ## in Normal mode runs it. A listing's built-in Escape first ends a count or a
  ## register name, as Normal mode's does; the user's mapping takes it.
  let combos = lhsKeys.combos
  editor.state.pendingInput.macroState.fetchTypedKeys(lhsKeys.recorded)
  if not mapping.ofView and combos == @[KeyCombo(isSpecial: true, special: skEscape)] and
      editor.state.cancelPendingCommand(editor.keyRouter.registry):
    editor.state.lastKeyWasEscape = false
    return roContinue
  let r = manager.runMappedCommand(editor, mapping.command, combos)
  result = processReplayedResult(editor, r, editor.activeBuffer)
  editor.enforceModePolicy()

proc runMapping(
    manager: HandlerManager,
    editor: Editor,
    mapping: RuntimeKeyMapping,
    lhsKeys: seq[KeyInput],
): Option[ReplayOutcome] =
  ## Run `mapping`, whose left-hand side took `lhsKeys`. `none` when it names a
  ## command that cannot run here.
  case mapping.kind
  of rmkCommand:
    if editor.state.mode == EditorMode.Normal and not editor.state.hasOverlay:
      # A listing's, or one of Normal mode that goes on from a listing's. The
      # others of Normal mode are in its bindings.
      some(manager.runViewCommand(editor, mapping, lhsKeys))
    else:
      editor.runRuntimeCommand(mapping, lhsKeys)
  of rmkKeySequence:
    some(editor.replayRuntimeKeySequence(mapping, lhsKeys))

proc routerMode*(e: Editor): EditorMode =
  ## The mode whose mappings a key meets: the command line's in the Command,
  ## Search, Rename and Picker overlays, as Vim maps `:`, `/` and `input()`
  ## alike, else the window's.
  if e.state.hasOverlay: EditorMode.Command else: e.state.mode

proc endsRecording(e: Editor, key: KeyInput): bool =
  ## True when `key`, run by Normal mode, would end the recording: a register
  ## being run cannot, nor can a key mapped to others, one that starts a longer
  ## sequence, or one a listing's own mapping sends to the listing.
  if not e.state.pendingInput.macroState.isRecording or
      e.state.pendingInput.macroState.executingDepth > 0 or
      (key.meetsViewKeys and not key.remap):
    return false
  let
    registry = e.keyRouter.registry
    bound = registry.findSingleBinding(EditorMode.Normal, key.combo)
  if bound.isNone or bound.get.name != "macro-record":
    return false
  if key.remap:
    for m in registry.getRuntimeKeySeqMappings(EditorMode.Normal):
      if m.triggerKeys == @[key.combo]:
        return false
  not registry.startsSequence(EditorMode.Normal, key.combo)

proc routerView*(e: Editor, key: KeyInput): ModeStateKind =
  ## The listing whose own mappings `key` meets ahead of Normal mode's, or
  ## `mskNone`. An operator takes Normal's motions, as Vim's nmap leaves it to
  ## omap. The key that would end a recording does that instead.
  let win = e.activeWindow
  if e.routerMode != EditorMode.Normal or not win.showsListing or
      e.state.pendingInput.pendingOperator.isSome or e.endsRecording(key):
    return mskNone
  win.modeState.kind

proc timeOutHeldKeys*(manager: HandlerManager, editor: Editor): ReplayOutcome =
  ## Decide on the keys the router holds once the timeout fires, as if no key
  ## came after them, against the mappings of the mode it fires in, as Vim
  ## reads its typeahead in the mode it is in then, and run the typeahead.
  if not editor.keyRouter.isHoldingKeys:
    return roContinue
  editor.drainingTypeahead:
    manager.drainTypeahead(editor, roContinue, ends = true)

proc letHeldKeysGo*(
    manager: HandlerManager, editor: Editor
): tuple[outcome: ReplayOutcome, stopped: bool] =
  ## Let go of the keys held for a mapping before an input that is not a key,
  ## as the timeout does, until none are held: a key let go can be held again
  ## as the start of another mapping. Each time takes keys off the
  ## typeahead, but a mapping can put them back, so this is one drain, which
  ## a Ctrl-C ends. `stopped` if one did, or what the event loop is to answer:
  ## the input came before it, so it is dropped too.
  if not editor.keyRouter.isHoldingKeys:
    return (roContinue, false)
  var stopped = false
  result.outcome = editor.drainingTypeahead:
    manager.drainTypeahead(
      editor,
      roContinue,
      letsHeldGo = true,
      onStop = proc() =
        stopped = true,
    )
  result.stopped = stopped

proc cancelEndsCommand(e: Editor, keyCombo: KeyCombo): bool =
  ## Escape and Ctrl-C end an operator before a Normal mode mapping can take
  ## them: Vim maps an operator's motion with omap, which moe has none of.
  ## After a count or a register name, a mapping takes them, but for a listing's
  ## built-in Escape (`runViewCommand`).
  keyCombo.isEscOrCtrlC and e.state.mode == EditorMode.Normal and
    e.state.pendingInput.pendingOperator.isSome

proc readsKeyUnmapped*(e: Editor, keyCombo: KeyCombo): bool =
  ## The command being built reads `keyCombo` as it is, before the mappings
  ## while none hold keys: an operand, a `0` of its count, or what cancels
  ## the command. A picker's Normal mode reads every key so, as telescope's
  ## does: mappings made for the buffer's modes would break its keys.
  if e.state.isPickerOverlay and e.state.picker.normal:
    true
  elif e.routerMode == EditorMode.Command:
    e.state.input.line.wait != pwNone
  else:
    e.state.pendingInput.waitsForOperand(e.keyRouter.registry) or
      e.keyRouter.registry.continuesCount(keyCombo) or e.cancelEndsCommand(keyCombo) or
      (not e.state.hasOverlay and e.activeWindow.waitsForG)

proc answerTypedKey(e: Editor, keyCombo: KeyCombo): bool =
  ## Answer the prompt under the temporary messages with a typed key. True
  ## when that uses the key up. Vim puts the keys its prompt does not take back
  ## to run, so `:` starts a command line, or types itself in Insert mode.
  let answer =
    e.state.ui.answerPromptKey(keyCombo, tempMessageRows(e.screenSize.height))
  case answer.kind
  of paScroll:
    e.state.ui.scrollTempMessages(answer.top, answer.more)
  of paIgnore:
    discard
  of paListKeys:
    e.state.ui.listMorePromptKeys()
  of paDismiss, paRunKey:
    e.state.ui.clearTempMessages()
  answer.kind != paRunKey

proc answerHitEnter(e: Editor, key: KeyInput): bool =
  ## Answer the hit-enter prompt with the key at the head of the typeahead, as
  ## Vim's reads its typeahead. A key a mapping or a register brings dismisses
  ## the messages and runs, as Vim's prompt does not wait while typeahead is
  ## left. Typed keys meet the more-prompt before the typeahead instead
  ## (`answerMorePrompt`).
  if e.state.ui.tempMessages.len == 0:
    return false
  if not key.typed:
    e.state.ui.clearTempMessages()
    return false
  e.answerTypedKey(key.combo)

proc runAsItself(manager: HandlerManager, e: Editor, key: KeyInput): ReplayOutcome =
  ## Run `key` with no mapping applied: a layer in front of the mode handlers
  ## takes it if one is up, else the mode handler.
  let window = e.activeWindow
  let front =
    if frontLayerHook.isNil:
      none(ReplayOutcome)
    else:
      frontLayerHook(e, key.combo)
  if front.isSome:
    window.forgetFilerEscape()
    return front.get
  # A Ctrl-C found while busy is no mapping's, and those to commands are in the
  # effective tables. One typed while waiting meets them.
  let registry = e.keyRouter.registry
  var r: HandlerResult
  try:
    registry.defaultsOnly = key.interrupts and not key.remap
    r = manager.handleKeyCombo(e, key.combo)
  finally:
    registry.defaultsOnly = false
  result = processReplayedResult(e, r, e.activeBuffer)
  e.enforceModePolicy()

proc promptReadsHead(e: Editor, left: var int): Option[ReplayOutcome] =
  ## Let a prompt read the key at the head of the typeahead before the
  ## mappings, as Vim reads a hit-enter prompt's or a popup menu's. `none`
  ## when it leaves the key where it is.
  let router = e.keyRouter
  let head = router.typeahead.popFirst()
  left = router.typeahead.len
  let key = head.input
  if e.answerHitEnter(key):
    # Vim reads it with the recording off, and the read it came up in, after a
    # mapping to <Nop>, goes on, as at the more-prompt.
    e.activeWindow.forgetFilerEscape()
    return some(roContinue)
  if not promptLayerHook.isNil:
    let recorded = [key].recorded
    e.state.pendingInput.macroState.fetchTypedKeys(recorded)
    let prompted = promptLayerHook(e, key.combo)
    if prompted.isSome:
      return prompted
    e.state.pendingInput.macroState.unfetchTypedKeys(recorded.len)
  router.typeahead.addFirst head

proc runHeadKey(
    manager: HandlerManager, e: Editor, ends: bool, left: var int
): ReplayOutcome =
  ## Run the key at the head of the typeahead: a prompt reads it first, then
  ## the router, then the layers and the mode handler that run it as it is.
  ## Keys the router holds meet the prompt once they are let go. `left` is how
  ## long the typeahead is once the keys that run are off it.
  let router = e.keyRouter
  let held = router.isHoldingKeys
  let headInput = router.typeahead.peekFirst.input
  e.replayDepths = router.typeahead.peekFirst.depths
  e.state.keyTyped = headInput.typed
  e.state.interrupted = headInput.interrupts
  if not held:
    let prompted = e.promptReadsHead(left)
    if prompted.isSome:
      return prompted.get
  let route = router.routeHead(
    e.routerMode, e.readsKeyUnmapped(headInput.combo), ends, e.routerView(headInput)
  )
  left = router.typeahead.len
  case route.kind
  of rrRunMapping:
    e.replayDepths = route.depths
    e.state.keyTyped = route.lhsKeys[^1].typed
    let ran = manager.runMapping(e, route.mapping, route.lhsKeys)
    if ran.isSome:
      return ran.get
    # A command that cannot run here counts as no mapping, so its keys run
    # unmapped instead of being lost.
    var back = route.lhsKeys
    back[0].remap = false
    router.putInTypeahead(back, route.depths)
    roContinue
  of rrUnhandled:
    if held:
      let prompted = e.promptReadsHead(left)
      if prompted.isSome:
        return prompted.get
    let key = router.typeahead.popFirst().input
    left = router.typeahead.len
    e.state.pendingInput.macroState.fetchTypedKeys([key].recorded)
    manager.runAsItself(e, key)
  of rrWaiting, rrCancelled, rrCommand:
    # rrCancelled and rrCommand come only from `resolveBuiltin`.
    roContinue

proc stuffKeys(e: Editor, outcome: ReplayOutcome): ReplayOutcome =
  ## Put the keys the key before left to run next in front of the typeahead,
  ## unmapped, as Vim reads its stuff buffer first. Keys that keep stuffing
  ## keys (a register that puts in itself) go on until a Ctrl-C stops them, as
  ## in Vim.
  ## An Insert record to type again goes in front of them, the Insert Ctrl-o
  ## waits for behind them, as Vim's stuff buffer runs before its reedit.
  result = outcome
  let inserts = e.state.stuffedInserts
  e.state.stuffedInserts = 0
  if inserts > 0:
    e.setInsertResumeAside()
  if e.state.stuffedKeys.len > 0:
    var keys: seq[KeyInput]
    for (combo, typed) in e.state.stuffedKeys:
      keys.add KeyInput(combo: combo, remap: false, typed: typed)
    e.state.stuffedKeys = @[]
    var depths = e.replayDepths
    if e.stopsTooDeep(depths.stuffed):
      if result != roQuit:
        result = roAbort
    else:
      depths.stuffed += 1
      e.keyRouter.putInTypeahead(keys, depths, stuffed = true)
  if inserts > 0 and e.state.editState.lastInserted.isSome:
    let typed =
      if result != roContinue:
        # The stop flushes the typeahead, the record and the leave with it.
        result
      elif e.stopsTooDeep(e.state.pendingInput.macroState.playbackDepth):
        # Here, as the record is dropped below before Insert is left.
        roAbort
      else:
        e.putRepeatInTypeahead(
          HandlerResult(
            kind: hrRepeatInsert,
            repeatTyped: e.state.editState.lastInserted.get,
            repeatTimes: inserts,
            repeatAsTyping: true,
            repeatLeave: true,
          )
        )
    if typed != roContinue:
      # Nothing is typed, so Insert entered for it ends here.
      if e.state.mode == EditorMode.Insert:
        let message = e.state.statusMessage
        e.state.dropInsertRecord()
        discard
          processReplayedResult(e, e.handlerManager.leaveInsert(e), e.activeBuffer)
        if message.len > 0:
          e.state.statusMessage = message
      if result != roQuit:
        result = typed

proc runKey(manager: HandlerManager, e: Editor, ends: bool): ReplayOutcome

proc runQueued(
    manager: HandlerManager, e: Editor, queued: sink QueuedKey
): ReplayOutcome =
  ## Run an input taken from the typeahead, but for keys, which the router
  ## reads where they are, and the marks the drain reads.
  case queued.kind
  of qkKey:
    roContinue
  of qkBreak:
    e.playbackBreak()
  of qkClick:
    e.playbackClick(queued.row, queued.cell)
  of qkSelection:
    e.playbackSelection()
  of qkError:
    if queued.message.len > 0:
      e.state.statusMessage = queued.message
    roAbort
  of qkRegister:
    e.expandRegister(queued)
  of qkExecLine:
    e.runExecLine(queued)
  of qkPaste:
    if pasteHook.isNil:
      roContinue
    else:
      pasteHook(e, move queued.text, queued.letsHeldGo)
  of qkRepeatInsert:
    var outcome: ReplayOutcome
    e.asCommand:
      outcome = e.typeAgain(queued)
    outcome
  of qkResumeInsert:
    roContinue

proc drainTypeahead(
    manager: HandlerManager,
    e: Editor,
    outcome: ReplayOutcome,
    ends = false,
    letsHeldGo = false,
    onStop: proc() = nil,
): ReplayOutcome =
  ## See `typeahead.drainTypeahead`. `ends` decides on the keys held for a
  ## mapping first as if no key came after them, as the timeout does;
  ## `letsHeldGo` each time keys are held.
  var ends = ends
  e.drainTypeahead(
    outcome,
    proc(): ReplayOutcome =
      let router = e.keyRouter
      let expanded = router.mapExpandDepth
      # An error before this input may have dropped the wait to resume Insert.
      e.enforceModePolicy()
      result =
        if router.typeahead.peekFirst.kind == qkKey:
          let endsNow = ends or (letsHeldGo and router.isHoldingKeys)
          ends = false
          manager.runKey(e, endsNow)
        else:
          var queued = router.typeahead.popFirst()
          e.replayDepths = queued.depths
          manager.runQueued(e, move queued)
      # An input ran unless a mapping expanded or keys wait for more, as Vim's
      # mapdepth starts again for each character it gets.
      if router.mapExpandDepth == expanded and not router.isHoldingKeys:
        router.mapExpandDepth = 0
    ,
    proc() =
      e.settleInsertResume(),
    proc() =
      if interruptHook.isNil:
        e.flushTypeahead(tfAll)
      else:
        # What waits for a key in the middle of the replay would use the Ctrl-C
        # up: a Ctrl-V types it, the hit-enter prompt only goes, an `f` in
        # Visual mode leaves the mode on.
        e.endPromptWaits()
        let registry = e.keyRouter.registry
        if not e.state.hasOverlay and e.state.pendingInput.waitsForOperand(registry):
          e.state.pendingInput.cancelAll(registry)
        e.state.ui.clearTempMessages()
        when not defined(moe.embedded):
          # The replay may have left the terminal it sent keys to, or opened an
          # overlay over it. Before the typed Ctrl-C, which would send a Ctrl-\
          # the replay left held.
          for term in e.terminalStates.values:
            term.cancelReplayedKeys()
        # Whatever reads the key decides what a Ctrl-C does there. In Insert
        # and on the command line a recording gets the <Esc> Vim's vgetorpeek
        # turns got_int into in the middle of a replay. The rename line gets
        # the Ctrl-C, as Vim's input() does: a replayed <Esc> would run the
        # rename. A picker's <Esc> is another command.
        let recordsEscape =
          e.holdsMapped and not e.state.isPickerOverlay and not e.state.isRenameOverlay and
          (
            e.state.hasOverlay or e.state.mode in {
              EditorMode.Insert, EditorMode.Replace
            }
          )
        let key = interruptHook(
          e,
          if recordsEscape:
            KeyCombo(isSpecial: true, special: skEscape)
          else:
            CtrlC,
        )
        e.keyRouter.typeahead.addLast QueuedKey(kind: qkKey, input: key)
    ,
    letsHeldGo,
    onStop,
  )

proc runKeyAndTypeahead*(
    manager: HandlerManager, e: Editor, key: KeyInput
): ReplayOutcome =
  ## Put `key` at the end of the typeahead, after the keys held for a mapping
  ## if any, and run the typeahead (see `runKey`) up to the more-prompt.
  manager.withTypeahead(e):
    e.keyRouter.typeahead.addLast QueuedKey(
      kind: qkKey, input: key, depths: e.replayDepths
    )
    roContinue

proc runPasteAndTypeahead*(
    manager: HandlerManager, e: Editor, text: sink string
): ReplayOutcome =
  ## Put a typed paste at the end of the typeahead and run it, as Vim reads
  ## its K_PS after the keys before it: the keys held for a mapping run first.
  manager.withTypeahead(e):
    e.keyRouter.typeahead.addLast QueuedKey(
      kind: qkPaste,
      text: move text,
      letsHeldGo: e.keyRouter.isHoldingKeys,
      depths: e.replayDepths,
    )
    roContinue

proc pageMorePrompt*(manager: HandlerManager, e: Editor): ReplayOutcome =
  ## Page the more-prompt on, as a left click does in Vim's (K_LEFTMOUSE, as
  ## `f`), and run the typeahead it held if that ends it.
  manager.withTypeahead(e):
    discard e.answerTypedKey(KeyCombo(isSpecial: false, char: "f", modifiers: {}))
    roContinue

proc answerMorePrompt*(
    manager: HandlerManager, e: Editor, key: KeyInput
): ReplayOutcome =
  ## Answer the more-prompt with typed `key`, which Vim's reads from the
  ## terminal, so the typeahead waits behind it. Closing it is no interrupt,
  ## and the typeahead runs on after (quit_more). A key it puts back to run
  ## goes in front of the typeahead (typeahead_noflush), where no mapping
  ## takes it, as in Vim 9.2.
  manager.withTypeahead(e):
    if e.answerTypedKey(key.combo):
      e.activeWindow.forgetFilerEscape()
    else:
      var putBack = key
      putBack.remap = false
      e.keyRouter.typeahead.addFirst QueuedKey(
        kind: qkKey, input: putBack, depths: e.replayDepths
      )
    roContinue

proc runKey(manager: HandlerManager, e: Editor, ends: bool): ReplayOutcome =
  ## Run the key at the head of the typeahead (see `runHeadKey`), as every key
  ## runs, typed or replayed, so a replay meets what typing met and every
  ## kind's side effect fires exactly once. Each key may finish the command
  ## Ctrl-o waits for, so Insert may resume after it, in the middle of a
  ## mapping too, as in Vim. `remap` covers this key alone, not the keys of a
  ## register it runs. A key that beeps aborts like one that errs.
  # Before the command starts, so the jump is not counted as its move.
  e.completeScrollAnimation()
  e.state.armInsertResume()
  e.state.endTypingWait()
  let beeps = e.state.beepCount
  let wasTyped = e.state.keyTyped
  let wasInterrupted = e.state.interrupted
  var left = 0
  try:
    e.asCommand:
      result = manager.runHeadKey(e, ends, left)
  finally:
    e.state.keyTyped = wasTyped
    e.state.interrupted = wasInterrupted
  # A key a mapping takes puts keys in front of the typeahead: the command
  # Ctrl-o waits for is the first of them, as in Vim.
  let putIn = e.keyRouter.typeahead.len > left
  if result == roContinue and e.state.beepCount > beeps:
    result = roAbort
  result = e.stuffKeys(result)
  # Once the command has dropped the column vertical moves want, if it does,
  # so Insert resumes past the end only as Vim's would.
  if result != roQuit and not putIn:
    e.settleInsertResume()

proc outcomeToHandlerResult(e: Editor, outcome: ReplayOutcome): HandlerResult =
  ## Fold a ReplayOutcome into the HandlerResult shape test-facing wrappers
  ## return. `roAbort` pulls the diagnostic from `state.statusMessage`, which
  ## the abort site (a register's `qkError`, `replayRuntimeKeySequence`, or
  ## `processResult`'s hrError arm) has already populated. A host-owned
  ## result sets nothing, so `errorMessage` is stale.
  case outcome
  of roContinue:
    HandlerResult(kind: hrHandled, modeTransition: none(EditorMode), statusMessage: "")
  of roQuit:
    HandlerResult(kind: hrQuit)
  of roAbort:
    HandlerResult(kind: hrError, errorMessage: e.state.statusMessage)

proc playbackMacro*(editor: Editor, keys: seq[string]): HandlerResult =
  ## Test-facing wrapper. Real callers go through `hrPlaybackMacro` +
  ## `processReplayedResult`; this preserves a HandlerResult return for
  ## tests that inspect it directly. The returned HandlerResult is a status
  ## signal.
  let outcome = editor.handlerManager.withTypeahead(editor):
    editor.putRegisterInTypeahead(keys, 1)
    roContinue
  outcomeToHandlerResult(editor, outcome)

proc playbackKeyCombos*(
    editor: Editor, combos: seq[KeyCombo], remap = true
): HandlerResult =
  ## Test-facing wrapper for the pre-parsed variant. Used by tests that
  ## execute a `RuntimeKeyMapping.targetKeys` (now seq[KeyCombo]) directly.
  let remapFrom = if remap: 0 else: combos.len
  let outcome = editor.handlerManager.withTypeahead(editor):
    editor.putReplayInTypeahead(combos, remapFrom, meetsViewKeys = false)
  outcomeToHandlerResult(editor, outcome)

proc runKeyCombo*(
    manager: HandlerManager, e: Editor, keyCombo: KeyCombo, remap = true
): HandlerResult =
  ## HandlerResult-returning form of `runKeyAndTypeahead`, for tests that
  ## inspect kind/errorMessage. Full processResult side effects fire on every
  ## path (precheck, direct dispatch, hrPlaybackMacro expansion). The key runs
  ## as one a register or a mapping sends, not a typed one: an Esc runs the
  ## search or command line instead of leaving it. The
  ## returned HandlerResult is a status signal (hrHandled/hrQuit/hrError),
  ## not the raw dispatched result — inspect `state.mode`, `state.overlay`,
  ## and other mutations directly.
  outcomeToHandlerResult(
    e,
    runKeyAndTypeahead(
      manager, e, KeyInput(combo: keyCombo, remap: remap, typed: false)
    ),
  )

proc executeCommandOverlay*(
    e: Editor, commandText: string, args: seq[string] = @[]
): ReplayOutcome =
  ## Full lifecycle of a Command-overlay Enter: pre-teardown, dispatch,
  ## side effects via processResult, and teardown driven by `r.group`. The
  ## teardown closes only the command line, not a prompt the command opened.
  ## `args` go after the line's own arguments, each whole, as a mapping gives
  ## them.
  ## The command line history does not get it: the open command line adds a
  ## typed line once it ran.
  ## `roAbort` when the command fails, errs or beeps, or the host takes its
  ## result, so the keys and repeats after it stop as after any replayed key
  ## that does.
  let beeps = e.state.beepCount
  # 1. pre-teardown (kind-independent)
  # A command line runs outside Visual, as `:` leaves it in Vim; a Visual
  # mapping that runs one directly gets here without the overlay.
  e.state.leaveVisual()
  e.state.commandCompletionManager.cancelCompletion()
  # Before the dispatch, not with the overlay: `:s` runs on the text the
  # preview replaced.
  if e.state.ui.substitutePreview.isActive:
    e.cancelSubstitutePreview()
  # A `:theme` it runs replaces the theme from before the preview.
  endThemePreview()

  # 2. dispatch
  let activeBuffer = e.activeBuffer()
  let commandMode = e.currentMode
  let isShared = e.isBufferShared(activeBuffer)
  let otherModifiedCount = e.modifiedBufferCountExcept(activeBuffer)
  var r: HandlerResult
  if commandText.len <= 1:
    r = e.handlerManager.handleCommandMode(
      activeBuffer, commandText, isShared, e.activeWindow.cursor.line,
      otherModifiedCount,
    )
  else:
    var parsed = e.commandLineParser.parseCommandLine(commandText)
    parsed.args.add args
    if e.interceptHostCommand(parsed):
      r = HandlerResult(kind: hrHandled)
    else:
      let cmdResult = e.commandLineParser.execute(parsed)
      # As Vim's do_sub, a :s that can run makes its pattern the last search and
      # ends :noh, found or not.
      if cmdResult.kind == claSubstitute and
          activeBuffer.substituteLines(
            cmdResult.substituteRange, e.activeWindow.cursor.line,
            cmdResult.substituteFlags.countOnly,
          ).isOk:
        # As Vim's search_regcomp, only a typed pattern goes into the history.
        if not cmdResult.reusedPattern:
          e.state.addSearchHistory(cmdResult.pattern)
        e.state.setLastSearch(
          SearchSpec(
            pattern: cmdResult.pattern,
            noSmartcase: cmdResult.noSmartcase,
            direction: e.state.input.search.last.direction,
          )
        )
      # As Vim's setpcmark, where the command starts is a jump, which its edit
      # then moves. A command that fails, or a :s that finds nothing, takes it
      # back.
      var jumpsBefore = none(JumpListState)
      if cmdResult.kind in JumpActions:
        jumpsBefore = some(e.state.jumpList)
        e.addToJumpList(e.state.jumpHere)
      r = e.handlerManager.handleCommandMode(
        activeBuffer, cmdResult, isShared, e.activeWindow.cursor.line,
        otherModifiedCount,
      )
      if r.kind in {hrError, hrSubstituteNoMatch} and jumpsBefore.isSome:
        e.state.jumpList = jumpsBefore.get
  if commandMode == EditorMode.Config and r.kind == hrCloseWindow:
    r = e.activeWindow.viewerQuit().get(r)

  # 3. side effects
  let queued = e.hostResultRequestCount
  var hostHandled: bool
  let shouldContinue = e.processResultWithHost(r, activeBuffer, hostHandled)
  if not shouldContinue:
    return roQuit
  result =
    if e.hostResultRequestCount > queued or r.kind == hrError or
        e.state.beepCount > beeps: roAbort else: roContinue

  # 4. teardown
  e.state.exitOverlay(okCommand)
  if hostHandled:
    # A host-owned result must not quit or re-apply a synthesized mode switch
    # through the original result's group after its side effects were skipped.
    e.setMode(e.state.mode)
    return

  case r.group
  of hrgAppExit:
    # Only a quit a running Terminal job refused, or a refused `:restart`,
    # gets here.
    e.setMode(e.state.mode)
  of hrgExitToNormal:
    # Text-buffer commands: a viewer they are typed from keeps its own mode.
    if e.state.mode.isFileEditMode:
      e.setMode(EditorMode.Normal)
    else:
      e.setMode(e.state.mode)
  of hrgExitToNewMode:
    discard # processResult already set the target mode
  of hrgExitAndResync:
    e.setMode(e.state.mode)
  of hrgHandledGeneric:
    let t = r.getModeTransition()
    # `ModesNeedingContext` targets were refused by processResult; re-applying
    # the transition here would put the window in that mode with no state.
    if t.isSome and t.get notin ModesNeedingContext:
      e.setMode(t.get)
    else:
      e.setMode(e.state.mode)

  # 5. status message from HandlerResult payload
  let statusMsg = r.getStatusMessage()
  if statusMsg.len > 0:
    e.state.statusMessage = statusMsg
