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

import std/[monotimes, options, os, strutils]
from std/times import inMilliseconds
when not defined(moe.embedded):
  import child_process

when defined(posix):
  from std/posix import nil
  import posix_wait

import pkg/[results, chronos]
from pkg/celina/core/mouse_logic import MouseButton

import
  celina_backend as celina,
  editor,
  editor_window_layout,
  editor_window_state,
  key_bindings,
  modes,
  buffer,
  logger,
  types,
  motion,
  page_scroll,
  quick_run_utils,
  build,
  render_utils,
  tab_line,
  clipboard_backend,
  signal_watcher,
  terminal_command,
  git_cache,
  cursor_util,
  background_process,
  key_router,
  path_key,
  macro_recording,
  visible_rows,
  viewer_mode,
  frontend_input,
  hover_popup,
  fold_open,
  encoding,
  unicode_utils,
  editor_mode,
  editor_lsp_rename,
  editor_file_jobs,
  editor_command_output,
  editor_frame,
  job_lanes,
  highlight,
  visual_selection,
  insert_record,
  pending_input

when not defined(moe.embedded):
  import terminal_mode
import
  command_handlers/[
    handler_manager, command_mode_handler, search_mode_handler, picker_handler,
    result_processor, command_passthrough, theme_preview,
  ]
import prompt_line, hit_enter
from command_handlers/insert_commands import openTypingSession
export command_mode_handler, search_mode_handler, cursor_util, frontend_input

proc addRunningProcess*(e: Editor, p: BackgroundProcess, label = "", path = "") =
  e.runningBackgroundProcesses.add RunningCommand(
    process: p, label: label, path: path, startedAt: getMonoTime()
  )

proc removeRunningProcess*(e: Editor, p: BackgroundProcess) =
  for i, running in e.runningBackgroundProcesses:
    if running.process == p:
      e.runningBackgroundProcesses.delete(i)
      return

proc cleanupBackgroundProcesses*(e: Editor) =
  ## Kill every background command (call on editor exit), along with what one
  ## that has exited left running in its group.
  e.jobLanes.close()
  for running in e.runningBackgroundProcesses:
    running.process.kill()
  e.runningBackgroundProcesses = @[]

proc addRunningQuickRun*(e: Editor, p: QuickRunProcess) =
  e.runningQuickRunProcesses.add(p)

proc removeRunningQuickRun*(e: Editor, p: QuickRunProcess) =
  let idx = e.runningQuickRunProcesses.find(p)
  if idx >= 0:
    e.runningQuickRunProcesses.delete(idx)

proc cleanupQuickRunProcesses*(e: Editor) =
  ## Kill any in-flight QuickRun processes and remove their temporary files
  ## (temp source + build artifacts). Call on editor exit/crash so QuickRun
  ## never orphans a process or leaves temp files behind. Mirrors the git diff
  ## shutdown cleanup (`clearGitCache`).
  for p in e.runningQuickRunProcesses:
    abandonQuickRunProcess(p)
  e.runningQuickRunProcesses = @[]

proc releaseExternalResources*(e: Editor) =
  ## Tear down every OS resource the editor owns (background/QuickRun processes,
  ## terminal PTYs, git diff subprocesses, LSP servers), then flush persist data.
  ## Shared by the normal quit path and the crash path. Idempotent. On Linux and
  ## macOS it reaps the children it ends; those handed to `reapLeft` (a wl-copy
  ## or xdg-open still running) are reaped only if they have exited.
  e.cleanupBackgroundProcesses()
  e.cleanupQuickRunProcesses()
  when not defined(moe.embedded):
    e.cleanupAllTerminals()

  # Swallow so a git cache failure cannot block the rest of the sequence.
  try:
    e.state.git.clearGitCache()
  except CatchableError as ex:
    logError("moe", "clearGitCache failed: " & ex.msg)

  e.shutdown()
  e.savePersistData()

  # What was killed above but not reaped, as a job whose release would need
  # the event loop to turn again. Not embedded: the thread's children may be
  # another editor's, and the host's loop turns on. Otherwise a process holds
  # one editor; a test making several ends the others' children here too.
  when not defined(moe.embedded):
    abandonChildren(500.milliseconds)
  when defined(posix):
    discard reapLeft()

proc handleRenameModeKeyCombo(e: Editor, keyCombo: KeyCombo): bool =
  ## Handle a KeyCombo in Rename mode - for LSP rename symbol input. It ends
  ## and edits as the command line does (prompt_line), as Vim's input():
  ## Enter, and an Esc a mapping or a register puts in, run the rename; a
  ## typed Esc and Ctrl-C cancel it. An erase on an empty line does not, as
  ## the prompt has words of its own.
  ##
  ## Returns: true (event handled)
  case e.state.input.line.takeKey(keyCombo, e.state.keyTyped, e.state.interrupted)
  of pkLeave:
    e.state.exitOverlay(okRename)
    e.setMode(e.state.mode) # Sync window mode
    e.state.statusMessage = "Rename cancelled"
  of pkEnter, pkRun:
    let newName = e.state.input.line.text
    e.state.exitOverlay(okRename)
    e.setMode(e.state.mode) # Sync window mode
    if newName.len == 0:
      e.state.statusMessage = "Rename cancelled: empty name"
    elif newName == e.state.renameState.originalWord:
      e.state.statusMessage = "Rename cancelled: same name"
    else:
      # Execute the LSP rename asynchronously
      asyncSpawn e.requestLspRename(newName)
  of pkOther, pkArgument:
    # No history of its own yet: Up and Down beep, as on an empty one.
    if e.state.editPrompt(e.activeBuffer, keyCombo, @[]) == leBeep:
      e.state.beep()
  true

proc handleRecentFileModeKeyCombo(e: Editor, keyCombo: KeyCombo): bool =
  ## Handle a KeyCombo in Recent File mode.
  # Get viewport height for the recent file list
  # Reserve: status line + 1 line for title
  let viewportHeight =
    max(0, e.viewport.height - e.steadyReservedLines(e.activeWindow) - 1)

  let activeWin = e.activeWindow
  if activeWin.modeState.kind != mskRecentFile:
    return true

  let r = e.handlerManager.handleRecentFileMode(
    activeWin.modeState.recentFile, viewportHeight, keyCombo
  )

  case r.kind
  of hrRecentFileQuit:
    return e.processResult(r, e.activeBuffer())
  of hrRecentFileOpenFile:
    let filePath = r.recentFilePath
    if not fileExists(filePath):
      logError("handler", "File not found: " & filePath)
      e.state.statusMessage = "File not found: " & filePath
      return true
    discard e.leaveViewerModeForJump(mskRecentFile)
    # Open the file in the now-active window
    let editResult = e.editFile(filePath)
    if editResult.isErr:
      logError("handler", "Failed to open file: " & editResult.error)
      e.state.statusMessage = "Error: " & editResult.error
    else:
      e.state.statusMessage = "Opened: " & filePath
    return true
  of hrHandled, hrUnhandled:
    discard # Fall through to overlay/mode transition handling
  of hrError:
    e.state.statusMessage = r.errorMessage
  of hrQuit, hrCloseWindow, hrGotoLine, hrVSplit, hrHSplit, hrNew, hrVnew, hrEnew,
      hrEdit, hrSetBoolOption, hrSetIntOption, hrSetFloatOption, hrSetChoiceOption,
      hrToggleBoolOption, hrShowOption, hrClearSearchHighlight, hrSave, hrSaveAll,
      hrSaveAndQuit, hrSaveAllAndQuit, hrBufferNext, hrBufferPrev, hrBufferFirst,
      hrBufferLast, hrBuffer, hrJumpToBuffer, hrBufferDelete, hrStripWhitespace,
      hrFilerOpenFile, hrFilerOpenFileVSplit, hrFilerOpenFileHSplit, hrFilerDeleteFile,
      hrFilerShowInfo, hrFilerQuit, hrEnterFiler, hrLogViewerQuit, hrLogViewerRefresh,
      hrEnterLogViewer, hrViewerQuit, hrHelpViewerQuit, hrEnterHelpViewer, hrQuickRun,
      hrBufferManagerSelectBuffer, hrBufferManagerDeleteBuffer, hrBufferManagerQuit,
      hrEnterBufferManager, hrBookmarkManagerJump, hrBookmarkManagerDelete,
      hrBookmarkManagerQuit, hrEnterBookmarkManager, hrBackupManagerRestore,
      hrBackupManagerDelete, hrBackupManagerOpenDiff, hrBackupManagerRefresh,
      hrBackupManagerQuit, hrEnterBackupManager, hrRecoveryManagerRestore,
      hrRecoveryManagerToggleReviewed, hrRecoveryManagerDiscard,
      hrRecoveryManagerRefresh, hrRecoveryManagerQuit, hrEnterRecoveryManager,
      hrDiffViewerQuit, hrDiffViewerToggleView, hrDiffViewerToggleWord, hrRecentFile,
      hrNextWindow, hrPrevWindow, hrMoveWindowLeft, hrMoveWindowDown, hrMoveWindowUp,
      hrMoveWindowRight, hrMaximizeWindowHeight, hrIncreaseWindowHeight,
      hrDecreaseWindowHeight, hrIncreaseWindowWidth, hrDecreaseWindowWidth,
      hrEqualizeWindows, hrSwapWindow, hrLspGotoDefinition, hrLspGotoDeclaration,
      hrLspFindReferences, hrLspDocumentSymbol, hrLspCodeLensExecute,
      hrLspCallHierarchyIncoming, hrLspCallHierarchyOutgoing, hrLspTypeDefinition,
      hrLspImplementation, hrLspHover, hrLspRename, hrLspSelectionRange,
      hrLspDocumentLink, hrShellCommand, hrFilter, hrBackground, hrJumpList, hrChanges,
      hrRegisters, hrVersion, hrChangeDir, hrPrintWorkingDir, hrBuild, hrDebug,
      hrDebugViewerQuit, hrConfig, hrConfigQuit, hrConfigSaveConfig, hrPutConfigFile,
      hrTheme, hrLspLog, hrLspFormat, hrLspRestart, hrLspFold, hrLspExecuteCommand,
      hrSubstitute, hrSubstituteNoMatch, hrDeleteLines, hrMan, hrReferencesQuit,
      hrReferencesJumpTo, hrDocumentSymbolQuit, hrDocumentSymbolJumpTo,
      hrCallHierarchyQuit, hrCallHierarchyJumpTo, hrCallHierarchyRequestIncoming,
      hrCallHierarchyRequestOutgoing, hrEnterTerminal, hrSwitchTerminal, hrTerminalQuit,
      hrExecCommand, hrOnlyWindow, hrTabNew, hrTabPage, hrEnterFileTree,
      hrFileTreeOpenFile, hrFileTreeQuit, hrOpenUri, hrCquit, hrConflictNext,
      hrConflictPrev, hrMapAdd, hrMapRemove, hrMapClear, hrMapList, hrPlaybackMacro,
      hrRepeatInsert, hrUndo, hrRedo, hrJobs, hrPickerEnter, hrPickerOpen,
      hrSetSyntaxLanguage:
    discard # Not expected from RecentFile mode handler

  # Route overlay/mode transitions through processResult so a viewer target
  # gets its real entry replayed, not a bare setMode. Only hrHandled carries
  # either transition.
  if r.kind == hrHandled:
    return e.processResult(r, e.activeBuffer())

  return true

proc handleDebugModeKeyCombo(e: Editor, keyCombo: KeyCombo): bool =
  ## Handle a KeyCombo in Debug mode.
  # Get viewport height for the debug viewer
  # Reserve: status line + 1 line for title
  let viewportHeight =
    max(0, e.viewport.height - e.steadyReservedLines(e.activeWindow) - 1)

  let activeWin = e.activeWindow
  if activeWin.modeState.kind != mskDebug:
    e.state.statusMessage = "Debug viewer state not initialized"
    return true

  let r = handleDebugModeKey(activeWin.modeState.debug, viewportHeight, keyCombo)

  case r.kind
  of dvrQuit:
    return e.processResult(HandlerResult(kind: hrDebugViewerQuit), e.activeBuffer())
  of dvrEnterCommand:
    e.state.enterCommandOverlay()
    return true
  of dvrHandled, dvrUnhandled, dvrError:
    return true

when not defined(moe.embedded):
  proc pasteIntoTerminal(e: Editor, text: string): Result[void, string] =
    ## Send a paste to the child process. The caller reports the error, since
    ## the Terminal and its overlays do not share a place to show a message.
    let activeWin = e.activeWindow
    if activeWin.modeState.kind != mskTerminal or
        activeWin.modeState.terminalSubMode != tsmInput:
      return err("Paste not supported in this mode")
    activeWin.modeState.terminal.pasteInput(text.sanitizeInvalidUtf8())

type PasteSink = enum
  ## Where a paste goes. One precedence list for both paste paths.
  psOverlay ## The prompt's line, which owns the keys while it is up
  psTerminal ## The child process of a Terminal window
  psBuffer ## The window's text buffer

proc pasteSinkOf(e: Editor, window: EditorWindow): PasteSink =
  ## Where a paste into `window` would go. `window` need not hold the keys yet:
  ## a click resolves its target before it moves the focus there.
  if e.state.hasOverlay:
    return psOverlay
  when not defined(moe.embedded):
    if window.modeState.kind == mskTerminal:
      return psTerminal
  psBuffer

proc resolvePasteSink(e: Editor): PasteSink =
  ## The sink for the window that has the keys.
  e.pasteSinkOf(e.activeWindow)

proc insertPastedTextInPrompt(e: Editor, text: string) =
  ## A paste into the open prompt's line, which the prompt then follows.
  if e.state.isCommandOverlay:
    e.insertPastedTextInCommand(text)
  elif e.state.isSearchOverlay:
    e.insertPastedTextInSearch(text)
  elif e.state.isPickerOverlay:
    e.insertPastedTextInPicker(text)
  else:
    discard e.state.input.line.insertPasted(text)

proc letHeldKeysGoFirst(e: Editor): bool =
  ## Let go of the keys held for a mapping before an input that is not a key
  ## acts, so it does not run ahead of them: Vim reads it after them from its
  ## typeahead. A quit they run is noted, and the frontend's tick ends the
  ## session. True if a Ctrl-C stopped them, which drops the input too.
  let (outcome, stopped) = e.handlerManager.letHeldKeysGo(e)
  if outcome == roQuit:
    e.beginQuit()
  stopped

proc morePromptTakes(e: Editor, pages = false): bool =
  ## The more-prompt is up and reads the input that is not a key, as Vim's
  ## reads the terminal: a left click pages on as `f` does (`pages`), and
  ## anything else is gone. The typeahead waits behind it either way.
  if not e.showsMorePrompt:
    return false
  if pages and e.handlerManager.pageMorePrompt(e) == roQuit:
    e.beginQuit()
  true

proc startNonKeyInput(e: Editor, ended: bool): bool =
  ## Start an input that is not a key as a command of its own, after the keys
  ## held for a mapping ran: Insert may resume after it. True if it ended a
  ## wait for keys, which a recording must show: the held keys (`ended`), or
  ## Ctrl-o's.
  e.activeWindow.forgetFilerEscape()
  e.state.pendingInput.macroState.endRead()
  result = ended or e.state.insertResume.stage == irWaiting
  e.state.armInsertResume()

proc beginNonKeyInput(e: Editor): tuple[stop, ended: bool] =
  ## Start a click or a scroll (see `startNonKeyInput`): the keys held for a
  ## mapping run first, as Vim reads it after them from its typeahead. `stop`
  ## if it is to do nothing: the held keys quit, a Ctrl-C stopped them, or they
  ## brought up the more-prompt, which then reads it.
  let holding = e.keyRouter.isHoldingKeys
  if e.letHeldKeysGoFirst() or e.state.quitDecided:
    result.stop = true
    return
  if e.showsMorePrompt:
    # Gone, as it was aimed at what the prompt now covers, but it ended the
    # held keys.
    e.state.pendingInput.macroState.recordBreak()
    result.stop = true
    return
  result.ended = e.startNonKeyInput(holding)

proc endReadAtMouse(e: Editor) =
  ## A click or a scroll ends the read of the keys before it, even one that
  ## then does nothing. Not one the more-prompt takes, nor while keys are held
  ## for a mapping, whose read goes on unless the input lets them go.
  if e.config.standard.mouse and not e.showsMorePrompt and not e.keyRouter.isHoldingKeys:
    e.state.pendingInput.macroState.endRead()

proc waitsForTarget(e: Editor): bool =
  ## The command being built waits for a motion or an operand.
  e.state.pendingInput.pendingOperator.isSome or
    e.state.pendingInput.waitsForOperand(e.keyRouter.registry)

proc endViewerKeys(e: Editor): bool =
  ## Forget the half-typed keys of the active viewer. True if it waited after
  ## a `g`.
  result = e.activeWindow.waitsForG
  e.activeWindow.clearKeySequence()

proc endCommandForPaste(e: Editor, ended: bool): bool =
  ## A paste, bracketed or by a middle click, started (`ended` as
  ## `startNonKeyInput` gives it), ends the command being built (an operator,
  ## a count, a register) or the `g` of a viewer, or under an overlay, the wait
  ## of the prompt's Ctrl-R or Ctrl-V or of a picker's `d`, `c` or `g`. True if
  ## nothing is to be pasted: the command waited for a motion or an operand,
  ## which the paste then takes the place of, as Vim's clearopbeep. Insert and
  ## Replace have only the first keys of a mapping to a command, which are
  ## typed already.
  var cancelled = false
  if e.state.hasOverlay:
    result = e.state.cancelPickerPending()
    cancelled = e.state.input.line.endWait() or result
  else:
    result =
      e.state.mode notin {EditorMode.Insert, EditorMode.Replace} and e.waitsForTarget
    cancelled = e.state.pendingInput.cancelAll(e.keyRouter.registry)
    if e.endViewerKeys():
      cancelled = true
  if ended or cancelled:
    e.state.pendingInput.macroState.recordBreak()
  if result:
    e.state.beep()

proc handlePasteText(e: Editor, text: sink string, letsHeldGo = false): bool =
  ## Insert pasted text without triggering auto-indentation: a paste taken
  ## from the typeahead, after the keys before it. `letsHeldGo` if it ended
  ## keys held for a mapping.
  if e.endCommandForPaste(e.startNonKeyInput(letsHeldGo)):
    return true
  e.state.endTypingWait()
  case e.resolvePasteSink()
  of psOverlay:
    # Single-line character fields, so normalize unconditionally.
    let overlayText = text.sanitizeInvalidUtf8().normalizeNewlines()
    if overlayText.len == 0:
      return true
    e.insertPastedTextInPrompt(overlayText)
    return true
  of psTerminal:
    when not defined(moe.embedded):
      # A paste belongs to the child process, not the buffer.
      let pasteResult = e.pasteIntoTerminal(text)
      if pasteResult.isErr:
        e.state.statusMessage = pasteResult.error
    return true
  of psBuffer:
    discard

  let activeBuffer = e.activeBuffer()

  # Sanitize paste for `b`; skipped for raw buffers.
  let pastedText = activeBuffer.preparePastedText(move text)
  if pastedText.len == 0:
    return true

  # Handle paste differently based on mode
  case e.state.mode
  of EditorMode.Insert:
    # In Insert mode: Insert text directly without auto-indentation, in the
    # typing session, which a move ended and the first input that types starts
    # again, as Vim's stop_arrow.
    let opened = activeBuffer.openTypingSession(e.state)
    if opened.len > 0:
      e.state.statusMessage = "Paste failed: " & opened
      return true

    e.state.noteOutsideChange()
    let pos = e.cursor
    let moved = activeBuffer.takeReindentedWord(e.state)
    e.state.anchorEdits(activeBuffer)
    let insertResult = activeBuffer.insertTextEnd(pos, pastedText, foldJoin = fjPasted)
    if insertResult.isErr:
      activeBuffer.dropEditAnchor()
      e.state.statusMessage = "Paste failed: " & insertResult.error
      return true

    e.activeWindow.cursor = insertResult.get.cursor
    e.state.openFoldsOfEdits(activeBuffer)
    # Record it as typed, so `.` types the pasted text.
    e.state.noteTypedText(pastedText, pos, fjPasted)
    if moved.isSome and '\n' notin pastedText:
      # Pasted onto a block word, it may be one no more.
      activeBuffer.keepReindentedWord(e.state, moved)
      let reindented = activeBuffer.reindentTyped(e.state)
      if reindented.isErr:
        e.state.statusMessage = reindented.error
      e.state.noteReindent()
      e.state.settleTyping()
  else:
    # For other modes, just show a message
    e.state.statusMessage = "Paste not supported in this mode"

  return true

proc screenToTextHit(
    vp: ViewPort,
    buffer: TextBuffer,
    mouseX, mouseY: int,
    gutterWidth, reservedLines: int,
    lineWrap: bool,
    tabStop: int = 4,
    wrapWidth: int = 1,
    wrapCache: WrapCountCache = nil,
): Option[TextHit] =
  ## What the cell at screen coordinates is on.
  ## Returns none if click is outside the text area.
  ## Handles line wrap mode with display-width-based segment calculation.
  ##
  ## gutterWidth: sidebar + line number width the text starts after
  ## (`Editor.gutterWidth`); wrapWidth: the width the renderer wrapped at
  ## (`Editor.wrapWidth`, only consulted when `lineWrap`). Both come from the
  ## derivation the renderer used, so a click maps to the character drawn there.
  let
    screenY = mouseY - vp.y
    screenX = mouseX - vp.x - gutterWidth

  # Check if click is within the text area
  if screenY < 0 or screenY >= vp.height - reservedLines:
    return none(TextHit)
  if screenX < 0:
    return none(TextHit)

  let rl = initRowLayout(buffer, wrapCache, lineWrap, wrapWidth, tabStop)
  some(rl.hitAt(vp, screenY, screenX))

proc scrollTargetIndex(e: Editor, input: ScrollInput): int =
  ## Resolve the window under a cell-coordinate scroll, falling back to active.
  if e.windowManager.windows.len == 0:
    return -1

  result = clamp(e.windowManager.activeWindowIndex, 0, e.windowManager.windows.high)
  if e.windowManager.windows.len > 1:
    for i, window in e.windowManager.windows:
      let vp = window.viewport
      if input.column >= vp.x and input.column < vp.x + vp.width and input.row >= vp.y and
          input.row < vp.y + vp.height:
        return i

proc scrollRegion(e: Editor, window: EditorWindow): GridRegion =
  ## Grid rows belonging to scrollable window content. Tab and bottom/status
  ## rows are deliberately excluded so a GUI bridge can leave them stationary.
  let
    vp = window.viewport
    reservedLines =
      e.calculateReservedLines(e.windowManager.windows.reachesBottom(window))
  initGridRegion(vp.y, vp.x, vp.height - reservedLines, vp.width)

proc scrollTextViewport(e: Editor, window: EditorWindow, deltaPhysicalRows: int): int =
  ## Move a text viewport by rendered rows, including wrapped segments and folds.
  let layout = e.rowLayoutFor(
    window.buffer,
    window.viewport.width,
    e.viewportOffsetFor(window),
    window.wrapCountCache,
  )
  var
    topLine = window.viewport.topLine
    topWrapOffset = window.viewport.topWrapOffset
  var remaining = deltaPhysicalRows
  while remaining > 0:
    let next = layout.rowAt(topLine, topWrapOffset, 1)
    if next.isNone:
      break
    topLine = next.get.line
    topWrapOffset = next.get.wrapSeg
    inc result
    dec remaining
  while remaining < 0:
    let previous = layout.walkBackRows(topLine, topWrapOffset, 1)
    if previous == (line: topLine, offset: topWrapOffset):
      break
    topLine = previous.line
    topWrapOffset = previous.offset
    dec result
    inc remaining

  if result != 0:
    window.viewport.restoreViewportTop(topLine, topWrapOffset)
    let isActive = window == e.activeWindow
    # A prompt keeps the cursor it opened on, which `.` and C-r C-w read.
    if e.config.standard.mouseScrollMovesCursor and window.mode.isFileEditMode and
        not (isActive and e.state.hasOverlay):
      # The cursor goes along, as Ctrl-E and Ctrl-Y take it and as Vim's wheel
      # scrolls the window under the pointer. A list in a mode of its own keeps
      # its selection.
      let before = window.cursor
      layout.keepCursorInWindow(
        window, window.viewport, e.textRows(window), layout.tabStop
      )
      if isActive and window.cursor != before:
        # A popup left open would replace from its trigger to the new cursor.
        e.handlerManager.insertHandler.closeInsertPopups()
        if e.state.mode == EditorMode.Replace:
          # Backspace must not go back past the move to restore text there.
          e.state.editState.replaceHistory = @[]
    else:
      # The cursor stays, off-screen if need be, until a key moves it.
      window.viewport.detachedFromCursor = true

proc cancelKeysAtMouse(e: Editor, ended: bool) =
  ## Cancel the keys of an unfinished command at a mouse input, as Vim does.
  ## A prompt keeps its operator for Enter (`d/foo`). `ended` if the input
  ## already ended a wait for keys.
  var cancelled = false
  if not e.state.hasOverlay and
      (e.state.mode == EditorMode.Normal or e.state.mode.isVisualAllMode):
    cancelled = e.state.pendingInput.cancelAll(e.keyRouter.registry)
  elif not e.state.hasOverlay:
    cancelled = e.endViewerKeys()
  if ended or cancelled:
    e.state.pendingInput.macroState.recordBreak()

proc cancelPickerKeysAtMouse(e: Editor) =
  ## A mouse input over a picker ends the `d`, `c` or `g` its Normal mode
  ## waits on, as one on the windows ends the keys of their command.
  if e.state.cancelPickerPending():
    e.state.pendingInput.macroState.recordBreak()

proc handleScrollInputCore(e: Editor, input: ScrollInput): ScrollOutcome =
  ## Apply a frontend-neutral physical-line scroll and describe the affected
  ## rendered region for GUI repainting.
  result.requestedRows = input.deltaPhysicalRows
  # A picker covers the windows, which keep still under it.
  if not e.config.standard.mouse or e.morePromptTakes():
    return
  if e.state.isPickerOverlay:
    e.cancelPickerKeysAtMouse()
    return
  if input.deltaPhysicalRows == 0:
    return
  if e.windowManager.windows.len == 0:
    return
  let begun = e.beginNonKeyInput()
  if begun.stop:
    return
  e.cancelKeysAtMouse(begun.ended)

  # Handle Filer mode scroll.
  if e.state.mode == EditorMode.Filer and e.activeWindow.modeState.kind == mskFiler:
    let window = e.activeWindow
    let filerState = e.activeWindow.modeState.filer
    let previousIndex = filerState.selectedIndex
    let previousTopLine = window.viewport.topLine
    if filerState.entries.len > 0:
      filerState.selectedIndex = clamp(
        filerState.selectedIndex + input.deltaPhysicalRows, 0, filerState.entries.high
      )
    result.handled = true
    result.region = e.scrollRegion(window)
    result.appliedRows = filerState.selectedIndex - previousIndex
    result.viewportPhysicalRowsMoved = window.viewport.topLine - previousTopLine
    return

  # Handle text editing modes.
  if e.state.mode in {
    EditorMode.Normal, EditorMode.Insert, EditorMode.Visual, EditorMode.VisualLine,
    EditorMode.VisualBlock, EditorMode.Replace,
  }:
    let targetIdx = e.scrollTargetIndex(input)
    let window = e.windowManager.windows[targetIdx]
    result.handled = true
    result.region = e.scrollRegion(window)
    result.appliedRows = e.scrollTextViewport(window, input.deltaPhysicalRows)
    result.viewportPhysicalRowsMoved = result.appliedRows
    return

type PointerTextHit = object
  windowIndex: int
  text: TextHit

proc pointerTabPress(e: Editor, input: PointerInput): bool =
  ## Show the buffer of the tab a primary press hit in the active window, as
  ## `:b N`: a jump, refused in the FileTree sidebar. The focus stays, as no
  ## window owns the tab line. A press on a tab page number goes to that tab
  ## page, as `Ngt`. Drags and releases never switch tabs.
  let page = e.tabLinePageAt(input.row, input.column)
  if page.isSome:
    e.goToTabPage(page.get)
    return true
  let tab = e.tabLineTabAt(input.row, input.column)
  if tab.isNone:
    return false
  let shown = e.tryActivateBuffer(tab.get)
  if shown.isErr:
    e.state.statusMessage = shown.error
  true

proc pointerHitInWindow(
    e: Editor, input: PointerInput, windowIndex: int
): Option[TextHit] =
  if windowIndex < 0 or windowIndex >= e.windowManager.windows.len:
    return none(TextHit)

  let
    window = e.windowManager.windows[windowIndex]
    vp = window.viewport
  if input.column < vp.x or input.column >= vp.x + vp.width:
    return none(TextHit)

  if e.windowManager.windows.len > 1 and
      (input.row < vp.y or input.row >= vp.y + vp.height):
    return none(TextHit)

  # The scrollbar, right of the text, is on its row's last cell, and a listing's
  # marks, left of it, on the first.
  let
    gutterWidth = e.gutterWidth(window)
    textX = vp.x + gutterWidth
    lastColumn = textX + e.wrapWidth(window) - 1
    firstColumn = if window.modeState.kind in RowMarkKinds: textX else: vp.x

  screenToTextHit(
    vp,
    window.buffer,
    clamp(input.column, firstColumn, lastColumn),
    input.row,
    gutterWidth,
    e.steadyReservedLines(window),
    e.lineWrap,
    e.state.tabStop(window.buffer),
    e.wrapWidth(window),
    window.wrapCountCache,
  )

proc pointerTextHit(e: Editor, input: PointerInput): Option[PointerTextHit] =
  for i in 0 ..< e.windowManager.windows.len:
    let text = e.pointerHitInWindow(input, i)
    if text.isSome:
      return some(PointerTextHit(windowIndex: i, text: text.get))
  none(PointerTextHit)

proc windowIndexAtCell(e: Editor, row, col: int): int =
  ## Index of the window whose text area contains this screen cell, or -1 for
  ## the tab line, the command line, or a gap between windows. Geometry only:
  ## a Terminal window draws its grid, not its buffer, so
  ## `screenToTextHit` would miss it.
  let maxBottomY = findMaxBottomY(e.windowManager.windows)
  for i, window in e.windowManager.windows:
    let vp = window.viewport
    if col < vp.x or col >= vp.x + vp.width:
      continue
    # Same text area as pointerHitInWindow: the status line is not the
    # window's text.
    let reservedLines = e.steadyReservedLines(vp.y + vp.height == maxBottomY)
    if row < vp.y or row >= vp.y + vp.height - reservedLines:
      continue
    return i
  -1

proc middleClickPaste(e: Editor, row, col: int) =
  ## Paste the PRIMARY selection for a middle-click at this screen cell.
  if e.morePromptTakes():
    return
  # Wherever the click landed and whatever it would paste, as in Vim.
  let begun = e.beginNonKeyInput()
  if begun.stop or e.endCommandForPaste(begun.ended) or not e.config.clipboard.enable:
    return

  # An overlay owns the keys wherever the click landed, so it keeps the focus.
  # Otherwise the click picks the target window, not the focused one.
  let overlayHasKeys = e.resolvePasteSink() == psOverlay
  var windowIndex = -1
  if not overlayHasKeys:
    windowIndex = e.windowIndexAtCell(row, col)
    if windowIndex < 0:
      return

  # The sink is resolved before the focus moves: taking the focus finalizes the
  # old window's Insert session, so nothing below may bail out after that.
  let
    targetWindow =
      if overlayHasKeys:
        e.activeWindow
      else:
        e.windowManager.windows[windowIndex]
    sink = e.pasteSinkOf(targetWindow)

  if sink == psBuffer:
    # Before the read, so a rejected paste costs no clipboard round trip.
    if targetWindow.buffer.readOnly:
      e.notify("Buffer is read-only", nlError)
      return
    if targetWindow.mode notin {
      EditorMode.Normal, EditorMode.Insert, EditorMode.Replace
    }:
      return

  # Before any mode change, so a failure leaves no stray Insert state.
  let readResult = readFromPrimarySelectionSync(e.config.clipboard.tool)
  if readResult.isErr:
    if sink == psOverlay:
      # The overlay draws over the status row, so the message must go to the popup.
      e.notifyPopup("Paste failed: " & readResult.error, nlError)
    else:
      e.notify("Paste failed: " & readResult.error, nlError)
    return
  # A click that pastes nothing (no tool, empty PRIMARY) does not move the
  # focus.
  if readResult.get().len == 0:
    return

  if not overlayHasKeys:
    e.focusWindow(windowIndex)
    # The move ended a selection that Insert or Replace waited on.
    e.settleInsertResume()

  case sink
  of psOverlay:
    # Normalize for a single-line field.
    let pastedText = readResult.get().normalizeNewlines()
    if pastedText.len == 0:
      return
    e.insertPastedTextInPrompt(pastedText)
    return
  of psTerminal:
    when not defined(moe.embedded):
      let pasteResult = e.pasteIntoTerminal(readResult.get())
      if pasteResult.isErr:
        e.notify(pasteResult.error, nlWarning)
    return
  of psBuffer:
    discard

  let activeBuffer = e.activeBuffer()

  # Sanitize paste; skipped for raw buffers.
  let pastedText = activeBuffer.preparePastedText(readResult.get())
  if pastedText.len == 0:
    return

  let enteringInsertFromNormal = e.state.mode == EditorMode.Normal

  if enteringInsertFromNormal:
    let insertTransaction = activeBuffer.beginTransaction(
      "Insert mode edit", cursorPos = some(e.activeWindow.cursor)
    )
    if insertTransaction.isErr:
      e.notify("Paste failed: " & insertTransaction.error, nlError)
      return
    activeBuffer.beginTyping()
    e.setMode(EditorMode.Insert)
  else:
    # Into the typing session, which a move ended and the first input that
    # types starts again, as Vim's stop_arrow.
    let opened = activeBuffer.openTypingSession(e.state)
    if opened.len > 0:
      e.notify("Paste failed: " & opened, nlError)
      return

  if e.state.mode == EditorMode.Replace:
    let error = e.handlerManager.replaceWithText(e, pastedText)
    if error.len > 0:
      e.notify("Paste failed: " & error, nlError)
    e.activeWindow.viewport.detachedFromCursor = false
    return

  e.state.noteOutsideChange()
  let pos = e.cursor
  let foldJoin = if enteringInsertFromNormal: fjNone else: fjTyped
  e.state.anchorEdits(activeBuffer)
  let insertResult = activeBuffer.insertTextEnd(pos, pastedText, foldJoin = foldJoin)
  if insertResult.isErr:
    activeBuffer.dropEditAnchor()
    var msg = "Paste failed: " & insertResult.error
    # Roll back the transaction we opened; a joined session transaction is
    # left untouched for the mode's own commit path.
    if enteringInsertFromNormal:
      let rollbackResult = activeBuffer.rollbackTransaction()
      if rollbackResult.isErr:
        logError "handler",
          "Failed to rollback paste transaction: " & rollbackResult.error
        msg &= " (rollback failed: " & rollbackResult.error & ")"
      # The Insert session never started: return to Normal mode.
      e.setMode(EditorMode.Normal)
    e.notify(msg, nlError)
    return

  e.activeWindow.cursor = insertResult.get.cursor
  e.state.openFoldsOfEdits(activeBuffer)
  e.state.noteTypedText(pastedText, pos, foldJoin)
  # The click chose this window, so re-attach its viewport: one a smooth
  # scroll still holds, or a wheel scroll with mouseScrollMovesCursor off left,
  # would otherwise keep the cursor off-screen after the insert.
  e.activeWindow.viewport.detachedFromCursor = false

const PointerSelectModes = {
  EditorMode.Normal, EditorMode.Insert, EditorMode.Visual, EditorMode.VisualLine,
  EditorMode.VisualBlock, EditorMode.Replace,
} ## The modes the mouse can select text in.

func clickOfCycle(input: PointerInput): range[1 .. 4] =
  ## A fifth click starts over as a single one, as in Vim.
  (max(1, input.clickCount) - 1) mod 4 + 1

func pointerGranularity(
    input: PointerInput, selection: VisualSelection
): PointerSelectionGranularity =
  case input.clickOfCycle
  of 2:
    psgWord
  of 3:
    psgLine
  of 4:
    psgBlock
  else:
    if kmShift in input.modifiers and selection.active:
      case selection.kind
      of vskChar: psgCharacter
      of vskBlock: psgBlock
      of vskLine: psgLine
    else:
      psgCharacter

proc pointerRange(
    buffer: TextBuffer,
    position: BufferPosition,
    granularity: PointerSelectionGranularity,
): tuple[first, last: BufferPosition] =
  ## The word at `position`, or just the place itself: a line selection covers
  ## its lines whole wherever its ends are, as in Vim.
  result = (position, position)
  # The line break is no word, as in Vim. On an empty last line `iw` would reach
  # back over the one before.
  if granularity == psgWord and position.line in 0 ..< buffer.len and
      position.column < buffer.lineCharsNoNl(position.line):
    let word = buffer.currentWord(position, 1, toWord, tomInner, EditorMode.Normal)
    if word.found and word.start <= word.cursor:
      result = (word.start, word.cursor)

func visualMode(granularity: PointerSelectionGranularity): EditorMode =
  case granularity
  of psgLine: EditorMode.VisualLine
  of psgBlock: EditorMode.VisualBlock
  of psgCharacter, psgWord: EditorMode.Visual

proc enterPointerVisualMode(e: Editor, granularity: PointerSelectionGranularity) =
  if not e.state.mode.isVisualAllMode:
    e.suspendTypingForSelection()
  # The press left what Insert waited for, which would take the next key.
  e.state.pendingInput.cancelAll(e.keyRouter.registry)
  e.setMode(granularity.visualMode)

proc clampedToLine(buffer: TextBuffer, position: BufferPosition): BufferPosition =
  BufferPosition(
    line: position.line, column: min(position.column, buffer.getLineLen(position.line))
  )

proc updatePointerSelection(e: Editor, position: BufferPosition) =
  var position = position
  if not e.state.pointerSelection.selectionStarted:
    e.enterPointerVisualMode(e.state.pointerSelection.granularity)
    e.state.pendingInput.macroState.recordSelection()
    # Leaving Insert may have taken an auto-indent off the line.
    template gesture(): untyped =
      e.state.pointerSelection

    gesture.selectionStarted = true
    gesture.anchorFirst = e.activeBuffer.clampedToLine(gesture.anchorFirst)
    gesture.anchorLast = e.activeBuffer.clampedToLine(gesture.anchorLast)
    position = e.activeBuffer.clampedToLine(position)

  let
    gesture = e.state.pointerSelection
    target = e.activeBuffer.pointerRange(position, gesture.granularity)
  var
    anchor = gesture.anchorFirst
    focus = target.last

  if gesture.granularity == psgWord:
    if gesture.extendMode:
      if target.first <= gesture.anchorFirst and gesture.anchorFirst <= target.last:
        anchor = target.first
        focus = target.last
      elif target.first >= gesture.anchorFirst:
        focus = target.last
      else:
        focus = target.first
    else:
      if target.last < gesture.anchorFirst:
        anchor = gesture.anchorLast
        focus = target.first
      elif target.first <= gesture.anchorLast:
        focus = gesture.anchorLast

  e.state.selectVisualRange(anchor, focus)
  e.activeWindow.viewport.detachedFromCursor = false

proc operateUpToClick(e: Editor, hit: TextHit) =
  ## A click with an operator waiting is its motion, as in Vim. It acts on the
  ## press, so a drag that follows selects nothing.
  e.updateViewportReservedLines()
  let operated = e.operateUpToCell(hit.row, hit.cell)
  e.activeWindow.viewport.detachedFromCursor = false
  e.state.pendingInput.cancelAll(e.keyRouter.registry)
  if operated:
    e.state.pendingInput.macroState.recordClick(hit.row, hit.cell)
  else:
    e.state.pendingInput.macroState.recordBreak()

proc textRight(e: Editor, window: EditorWindow): int =
  ## The column after the window's text, where its scrollbar starts.
  window.viewport.x + e.gutterWidth(window) + e.textAreaWidth(window)

proc operatorClickHit(e: Editor, input: PointerInput): Option[TextHit] =
  ## Where a waiting operator goes up to at this press. A press on the gutter
  ## is on its row's first cell; one on the scrollbar is on no text.
  if kmShift in input.modifiers or input.clickOfCycle > 1 or not e.operatorTakesClick:
    return none(TextHit)
  let vp = e.activeWindow.viewport
  if input.column < vp.x:
    return none(TextHit)
  let textX = vp.x + e.gutterWidth(e.activeWindow)
  if input.column >= e.textRight(e.activeWindow):
    return none(TextHit)
  var onText = input
  onText.column = max(input.column, textX)
  e.pointerHitInWindow(onText, e.windowManager.activeWindowIndex)

proc restingPosition(e: Editor, hit: TextHit, mode: EditorMode): BufferPosition =
  ## Where the cursor goes for `hit` in `mode`: right of a line's end, as far as
  ## the mode lets it rest, as in Vim.
  result = hit.position
  # The line may have lost an auto-indent since the hit.
  let last = maxCursorColumn(e.activeBuffer.getLineLen(result.line), mode)
  result.column =
    if hit.pastEol:
      last
    else:
      min(result.column, last)

proc beginPointerSelection(e: Editor, input: PointerInput, hit: PointerTextHit) =
  e.focusWindow(hit.windowIndex)

  let
    oldCursor = e.cursor
    oldSelection = e.activeWindow.visualSelection
    # A press on the scrollbar only moves the cursor, as does one that moves the
    # focus to a window with keys of its own (a terminal, the file tree).
    selects =
      input.column < e.textRight(e.activeWindow) and e.state.mode in PointerSelectModes
    extendSelection = kmShift in input.modifiers and selects
    granularity =
      if selects:
        input.pointerGranularity(oldSelection)
      else:
        psgCharacter

  if not extendSelection:
    e.state.leaveVisual()

  let
    # A dropped selection leaves Normal, which the policy may not rest in.
    pressMode =
      if extendSelection:
        EditorMode.Visual
      elif e.state.resumesInsert:
        EditorMode.Insert
      else:
        e.effectiveMode(e.state.mode)
    pressed = e.restingPosition(hit.text, pressMode)
    pressedRange = e.activeBuffer.pointerRange(pressed, granularity)
    anchor =
      if extendSelection:
        if oldSelection.active: oldSelection.start else: oldCursor
      else:
        pressedRange.first

  e.state.pointerSelection = PointerSelectionGesture(
    active: selects,
    row: input.row,
    column: input.column,
    window: e.activeWindow,
    bufferId: e.activeBuffer.id,
    anchorFirst: anchor,
    anchorLast: if extendSelection: anchor else: pressedRange.last,
    granularity: granularity,
    extendMode: extendSelection,
  )

  if extendSelection or granularity != psgCharacter:
    e.updatePointerSelection(pressed)
  else:
    e.cursor = pressed
    e.activeWindow.viewport.detachedFromCursor = false

proc clampedToText(e: Editor, input: PointerInput, window: EditorWindow): PointerInput =
  ## `input` on the nearest cell of the window's text area.
  let vp = window.viewport
  result = input
  result.row = clamp(input.row, vp.y, vp.y + e.textRows(window) - 1)
  let textX = vp.x + e.gutterWidth(window)
  result.column = clamp(input.column, textX, max(textX, e.textRight(window) - 1))

proc updatePointerGesture(e: Editor, input: PointerInput): bool =
  if not e.state.pointerSelection.active:
    return false

  let gesture = e.state.pointerSelection
  # An overlay may have opened since the press without a key, or something
  # ended the selection.
  if e.state.hasOverlay or gesture.window != e.activeWindow or
      e.activeBuffer.id != gesture.bufferId or
      (gesture.selectionStarted and not e.state.mode.isVisualAllMode):
    e.state.pointerSelection.reset()
    return false

  # An event on the cell of the last one, as a click's release, must not select
  # or extend anything, even if the press scrolled other text under it.
  if input.row == gesture.row and input.column == gesture.column:
    return true
  e.state.pointerSelection.row = input.row
  e.state.pointerSelection.column = input.column

  let hit = e.pointerHitInWindow(
    e.clampedToText(input, e.activeWindow), e.windowManager.activeWindowIndex
  )
  if hit.isSome:
    if not gesture.selectionStarted:
      # A drag keeps the message, which would cover the mode message.
      e.state.statusMessage = ""
    e.updatePointerSelection(e.restingPosition(hit.get, EditorMode.Visual))
  true

func forgetCount(clicks: var PointerClicks) =
  ## The next press counts as the first.
  clicks.count = 0
  clicks.view = ClickedView()

proc endPointerGesture(e: Editor) =
  ## End the drag going on and the clicks counted so far, for any key, paste or
  ## other input that comes between.
  e.state.pointerSelection.reset()
  e.state.pointerClicks.forgetCount()

proc handlePointerInputCore(e: Editor, input: PointerInput): bool =
  ## Apply a frontend-neutral pointer event expressed in rendered grid cells.
  ## A picker covers the windows, so a click there does nothing to them.
  if not e.config.standard.mouse:
    return false
  let presses = input.button == pbPrimary and input.action == paPress
  if e.morePromptTakes(pages = presses):
    e.state.pointerClicks.forgetCount()
    return presses
  if input.button != pbPrimary:
    return false
  if e.state.isPickerOverlay:
    if presses:
      e.cancelPickerKeysAtMouse()
    return false

  if input.action in {paDrag, paRelease}:
    result = e.updatePointerGesture(input)
    if input.action == paRelease:
      e.state.pointerSelection.reset()
    return
  if input.action != paPress:
    return false

  let begun = e.beginNonKeyInput()
  e.state.pointerSelection.reset()
  if begun.stop:
    return true

  let operatorHit = e.operatorClickHit(input)
  if operatorHit.isSome:
    e.operateUpToClick(operatorHit.get)
    return true
  e.cancelKeysAtMouse(begun.ended)
  # A prompt takes the mouse from the windows, as in Vim.
  if e.state.hasOverlay:
    return false

  # Above every window, so whatever the active one shows.
  if e.pointerTabPress(input):
    return true

  # Handle pointer selection in text editing modes.
  if e.state.mode in PointerSelectModes:
    let hit = e.pointerTextHit(input)
    if hit.isNone:
      return false
    e.beginPointerSelection(input, hit.get)
    return true

  # Handle mouse click in Filer mode
  if e.state.mode == EditorMode.Filer and e.activeWindow.modeState.kind == mskFiler:
    let filerState = e.activeWindow.modeState.filer
    let
      vp = e.activeWindow.viewport
      # Same reserve the renderer uses, so the hit test maps to the drawn row.
      reservedLines = e.steadyReservedLines(e.activeWindow)
      screenY = input.row - vp.y

    # Ignore clicks above the window or on its status line
    if screenY >= 0 and screenY < vp.height - reservedLines:
      let
        layout = e.rowLayoutFor(
          e.activeWindow.buffer,
          vp.width,
          e.viewportOffsetFor(e.activeWindow),
          e.activeWindow.wrapCountCache,
        )
        row = layout.rowAt(vp.topLine, vp.topWrapOffset, screenY)
      if row.isSome and row.get.line < filerState.entries.len:
        filerState.selectedIndex = row.get.line
        return true

  return false

proc handleWindowCommand(e: Editor, keyCombo: KeyCombo): Option[bool] =
  ## Handle Ctrl-W window command second key. Runs the same result as the file
  ## edit modes (see `WindowSecondKeyCommands`), so closing a viewer window
  ## tears the viewer down too.
  ## Returns some(true) if handled, some(false) if last window closed (quit),
  ## none if not a window command key.
  if e.state.pendingInput.pendingCommand == PendingWindowCmd:
    e.state.pendingInput.pendingCommand = PendingNone
    if keyCombo == KeyCombo(isSpecial: false, char: "g"):
      e.state.pendingInput.pendingCommand = PendingWindowGCmd
      return some(true)
    let r = windowSecondKeyToHandlerResult(keyCombo)
    if r.isSome:
      return some(e.processResult(r.get, e.activeBuffer()))
    return some(true) # Unknown window command, cancel

  if e.state.pendingInput.pendingCommand == PendingWindowGCmd:
    e.state.pendingInput.pendingCommand = PendingNone
    let r = windowGKeyToHandlerResult(keyCombo)
    if r.isSome:
      return some(e.processResult(r.get, e.activeBuffer()))
    return some(true)

  # As in the file edit modes. A Terminal job reads them itself, as in Vim.
  if e.state.mode != EditorMode.Terminal:
    let r = tabPageKeyToHandlerResult(keyCombo)
    if r.isSome:
      return some(e.processResult(r.get, e.activeBuffer()))

  # Check for Ctrl-w to enter window command mode
  if not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and keyCombo.char == "w":
    e.state.pendingInput.pendingCommand = PendingWindowCmd
    return some(true)

  return none(bool)

proc beginInput(e: Editor, keepMessage = false) =
  ## Clear stale status, keep the mode policy and refresh the input time.

  # Clear status message from previous event cycle:
  # messages persist for one render frame, then clear on next input)
  # One under a question has not been seen yet: it shows once that is answered.
  if not keepMessage and e.keyRouter.registry.question.len == 0:
    e.state.statusMessage = ""
  e.enforceModePolicy()

  # Update last input time for auto backup idle detection
  e.updateInputTime()

proc settleWindowForInput(e: Editor, isKeyInput: bool) =
  ## A key runs where a smooth page scroll ends and resumes cursor-following;
  ## other input acts on what the window shows.
  if isKeyInput:
    e.state.windowDisplay.scrollAnimation.finishPageScroll()
    if e.windowManager.windows.len > 0:
      e.activeWindow.viewport.detachedFromCursor = false
  else:
    e.state.windowDisplay.scrollAnimation.stopPageScroll()

proc prepareForInput(e: Editor, isKeyInput: bool, keepMessage = false) =
  ## Per-input setup: clear stale status, refresh input timestamp, end any
  ## smooth page scroll on its way. `keepMessage` for the drag and release that
  ## follow a press, whose message stays.
  e.beginInput(keepMessage)
  e.settleWindowForInput(isKeyInput)

proc prepareForKeyCombo(e: Editor) =
  ## Per-input setup for frontend-neutral key handling.
  e.prepareForInput(true)
  e.endPointerGesture()

proc noteWaitAtPrompt(e: Editor) =
  ## The editor now waits for the user. A `:` line or a picker open then
  ## counts as typed, even if the next key runs a mapping, as Vim's getcmdline
  ## takes it when nothing but the user's keys is left to read; input() reads
  ## its line there too. Keys held for a mapping are still to be read.
  if (e.state.isCommandOverlay or e.state.isPickerOverlay) and
      not e.keyRouter.isHoldingKeys:
    e.state.input.line.typed = true

proc followThemePreview(e: Editor) =
  ## The editor now waits for the user: draw the theme a `:theme` line names.
  ## Keys a mapping or macro runs leave no preview of their own.
  if e.state.isCommandOverlay and not e.keyRouter.isHoldingKeys:
    e.updateThemePreview()

proc noteQuit(e: Editor, goesOn: bool): bool =
  ## Every quit reaches the frontend through here, so it is noted once.
  ## Background work stops, except what the quit is owed.
  if not goesOn:
    e.beginQuit()
  goesOn

proc settleMode(e: Editor, commandEnds: bool) =
  ## Go on in the mode to rest in between inputs: the Insert or Replace whose
  ## command is done (`settleInsertResume`), or forced Insert. Forced Insert
  ## waits for no typed command, so there one that ran none, such as `<Nop>`, is
  ## done too.
  if e.forceInsertMode and e.state.insertResume.stage == irWaiting:
    e.state.armInsertResume()
  e.settleInsertResume(commandEnds)
  e.enforceModePolicy()

settleModeHook = proc(e: Editor) =
  e.settleMode(commandEnds = false)

template asInput(e: Editor, body: untyped) =
  ## Run a public input entry as one command (`asCommand`). Whichever way the
  ## input went (a mode, an overlay, the pointer, a mapping timeout), Insert
  ## then resumes if it ended the command Ctrl-o waits for, with the column
  ## vertical moves want as the command leaves it. Only the inputs that are
  ## commands start one (armInsertResume), so the others leave the wait alone.
  ## What ran since the last input, such as a reload, may have ended the command
  ## too, so Insert also resumes before the input if no frame came between.
  e.settleMode(commandEnds = false)
  e.asCommand:
    body
  e.settleMode(commandEnds = true)
  e.noteWaitAtPrompt()
  e.followThemePreview()

proc dispatchPaste(e: Editor, text: sink string): bool =
  ## Run a typed paste from the end of the typeahead, unless the more-prompt
  ## takes it. False when the editor decided to quit.
  if e.morePromptTakes():
    e.state.ui.listMorePromptKeys()
    return true
  if e.windowManager.windows.len > 0:
    e.activeWindow.viewport.detachedFromCursor = false
  e.handlerManager.runPasteAndTypeahead(e, move text) != roQuit

proc handlePaste*(e: Editor, text: sink string): bool =
  ## Handle pasted text supplied by any frontend. False when the editor
  ## decided to quit.
  e.prepareForInput(false)
  e.endPointerGesture()
  e.asInput:
    result = e.noteQuit(e.dispatchPaste(move text))

proc handlePasteEvent*(e: Editor, event: Event): bool =
  ## Compatibility adapter for Celina bracketed-paste events.
  if event.kind != EventKind.Paste:
    return true
  e.handlePaste(event.pastedText)

proc handlePointerInput*(e: Editor, input: PointerInput): bool =
  ## Handle a pointer event whose coordinates are cells in the rendered grid.
  ## Middle-click paste is intentionally a host policy: GUI frontends should
  ## obtain the selection text and pass it to `handlePaste`.
  e.prepareForInput(false, keepMessage = input.action != paPress)
  e.asInput:
    if input.action == paPress:
      e.endReadAtMouse()
    result = e.handlePointerInputCore(input)

proc handleScrollInput*(e: Editor, input: ScrollInput): ScrollOutcome =
  ## Handle a vertical scroll expressed as a signed number of physical lines
  ## and return the movement/region metadata needed for GUI repainting.
  e.prepareForInput(false)
  e.asInput:
    if input.deltaPhysicalRows != 0:
      e.endReadAtMouse()
    result = e.handleScrollInputCore(input)

proc celinaMouseModifiers(
    modifiers: set[celina.KeyModifier]
): set[key_bindings.KeyModifier] =
  if celina.KeyModifier.Ctrl in modifiers:
    result.incl(kmCtrl)
  if celina.KeyModifier.Alt in modifiers:
    result.incl(kmAlt)
  if celina.KeyModifier.Shift in modifiers:
    result.incl(kmShift)

const MultiClickMs = 500
  ## The longest time between the presses of a double click, as Vim's 'mousetime'.

proc clickedView(e: Editor, row, column: int): ClickedView =
  let index = e.windowIndexAtCell(row, column)
  if index >= 0:
    let window = e.windowManager.windows[index]
    result = ClickedView(
      window: window,
      topLine: window.viewport.topLine,
      topWrapOffset: window.viewport.topWrapOffset,
      leftCell: window.viewport.leftCell,
    )

proc countPress(
    e: Editor, row, column: int, modifiers: set[key_bindings.KeyModifier]
): Natural =
  ## Count a primary-button press on this cell. A terminal does not. One after
  ## the text scrolled is on other text, so it starts over, as in Vim. So does
  ## one with other modifiers.
  let
    now = getMonoTime()
    view = e.clickedView(row, column)
  template clicks(): untyped =
    e.state.pointerClicks

  if clicks.count > 0 and clicks.row == row and clicks.column == column and
      clicks.modifiers == modifiers and clicks.view == view and
      (now - clicks.at).inMilliseconds < MultiClickMs:
    inc clicks.count
  else:
    clicks.count = 1
  clicks.row = row
  clicks.column = column
  clicks.modifiers = modifiers
  clicks.view = view
  clicks.at = now
  clicks.count

func noteMove(clicks: var PointerClicks, row, column: int) =
  ## A drag or a release came on this cell. The next press starts over if it is
  ## not the one pressed.
  if clicks.row != row or clicks.column != column:
    clicks.forgetCount()

proc handleMouseEventCore(e: Editor, event: Event): bool =
  e.prepareForInput(
    false,
    keepMessage =
      event.kind == EventKind.Mouse and event.mouse.kind != celina.MouseEventKind.Press,
  )
  if event.kind != EventKind.Mouse:
    return false

  let mouse = event.mouse
  let modifiers = celinaMouseModifiers(mouse.modifiers)
  if mouse.kind != celina.MouseEventKind.Press:
    if mouse.button != mouse_logic.MouseButton.Left:
      return false
    let action =
      case mouse.kind
      of celina.MouseEventKind.Drag:
        paDrag
      of celina.MouseEventKind.Release:
        paRelease
      else:
        return false
    e.state.pointerClicks.noteMove(mouse.y, mouse.x)
    result = e.handlePointerInputCore(
      initPointerInput(mouse.y, mouse.x, action = action, modifiers = modifiers)
    )
    return

  e.endReadAtMouse()
  if mouse.button != mouse_logic.MouseButton.Left:
    e.state.pointerClicks.forgetCount()
  case mouse.button
  of mouse_logic.MouseButton.WheelUp:
    result =
      e.handleScrollInputCore(initScrollInput(mouse.y, mouse.x, -3, modifiers)).handled
  of mouse_logic.MouseButton.WheelDown:
    result =
      e.handleScrollInputCore(initScrollInput(mouse.y, mouse.x, 3, modifiers)).handled
  of mouse_logic.MouseButton.Left:
    result = e.handlePointerInputCore(
      initPointerInput(
        mouse.y,
        mouse.x,
        clickCount = e.countPress(mouse.y, mouse.x, modifiers),
        modifiers = modifiers,
      )
    )
  else:
    result = false

proc handleMouseEvent*(e: Editor, event: Event): bool =
  ## Compatibility adapter from Celina mouse events to Moe input values.
  e.asInput:
    result = e.handleMouseEventCore(event)

proc handleOverlayKeyCombo(e: Editor, keyCombo: KeyCombo): Option[bool] =
  ## Dispatch the Rename overlay and Debug mode. Returns some(result) if
  ## handled, none otherwise.
  if e.state.isRenameOverlay:
    return some(e.handleRenameModeKeyCombo(keyCombo))
  if e.state.mode == EditorMode.Debug:
    return some(e.handleDebugModeKeyCombo(keyCombo))
  return none(bool)

proc handlePopupKeyCombo(e: Editor, keyCombo: KeyCombo): Option[bool] =
  ## Dispatch LSP popups (CodeLens picker, Hover popup). Returns some(true)
  ## when the event was consumed; returns none when no popup is active, or
  ## when a popup was closed and the event should fall through to normal
  ## key processing (e.g. auto-hover popup will reappear on next render).

  # Handle CodeLens picker input when active
  if e.state.lspCache.codeLensPicker.isActive:
    # Escape or Ctrl-C - cancel picker, as a Vim popup menu
    if keyCombo.isEscOrCtrlC:
      e.state.lspCache.hideCodeLensPicker()
      e.state.statusMessage = ""
      return some(true)

    # Enter - confirm selection
    if keyCombo.isSpecial and keyCombo.special == skEnter:
      asyncSpawn e.codeLensPickerConfirm()
      return some(true)

    # j or Down - next item
    if not keyCombo.isSpecial:
      if keyCombo.char == "j":
        e.codeLensPickerSelectNext()
        return some(true)
      # k or Up - previous item
      if keyCombo.char == "k":
        e.codeLensPickerSelectPrev()
        return some(true)
      # Number keys 1-9 - direct selection
      let digit = keyCombo.char.asciiChar
      if digit.isSome and digit.get in '1' .. '9':
        let num = ord(digit.get) - ord('0')
        asyncSpawn e.codeLensPickerSelectByNumber(num)
        return some(true)

    if keyCombo.isSpecial:
      if keyCombo.special == skDown:
        e.codeLensPickerSelectNext()
        return some(true)
      if keyCombo.special == skUp:
        e.codeLensPickerSelectPrev()
        return some(true)

    # Any other key closes picker
    e.state.lspCache.hideCodeLensPicker()
    e.state.statusMessage = ""
    # Don't return - let the key be processed normally

  # Handle Hover popup input when active
  if e.state.lspCache.hoverPopup.isActive():
    # Escape always closes the popup
    if keyCombo.isSpecial and keyCombo.special == skEscape:
      e.state.lspCache.hideHoverPopup()
      return some(true)

    # Manual hover (K key): allow j/k/h/l and arrow keys for scrolling
    if not e.state.lspCache.hoverPopup.isAutoHover:
      # Ctrl-C closes it as Esc does, as a Vim popup with a filter. An
      # automatic one takes no keys, so Ctrl-C goes on as any other key.
      if keyCombo.isCtrlC:
        e.state.lspCache.hideHoverPopup()
        return some(true)
      if not keyCombo.isSpecial:
        if keyCombo.char == "j":
          e.state.lspCache.hoverPopupScrollDown()
          return some(true)
        if keyCombo.char == "k":
          e.state.lspCache.hoverPopupScrollUp()
          return some(true)
        if keyCombo.char == "l":
          e.state.lspCache.hoverPopupScrollRight()
          return some(true)
        if keyCombo.char == "h":
          e.state.lspCache.hoverPopupScrollLeft()
          return some(true)

      if keyCombo.isSpecial:
        if keyCombo.special == skDown:
          e.state.lspCache.hoverPopupScrollDown()
          return some(true)
        if keyCombo.special == skUp:
          e.state.lspCache.hoverPopupScrollUp()
          return some(true)
        if keyCombo.special == skRight:
          e.state.lspCache.hoverPopupScrollRight()
          return some(true)
        if keyCombo.special == skLeft:
          e.state.lspCache.hoverPopupScrollLeft()
          return some(true)

    # Close popup and fall through to normal key processing.
    # Auto-hover popup will reappear if cursor is still on a diagnostic.
    e.state.lspCache.hideHoverPopup()
    # Don't return - let the key be processed normally

  return none(bool)

proc handleSpecialModeWindowCommandKeyCombo(
    e: Editor, keyCombo: KeyCombo
): Option[bool] =
  ## Ctrl-W window commands and the tab page keys for special/viewer modes
  ## (those outside the file-edit mode set). Returns some(result) if handled, none otherwise.
  if e.state.mode in {
    EditorMode.Normal, EditorMode.Insert, EditorMode.Visual, EditorMode.VisualBlock,
    EditorMode.VisualLine, EditorMode.Replace,
  }:
    return none(bool)

  # Cancel window command mode on Escape
  if e.state.pendingInput.pendingCommand in {PendingWindowCmd, PendingWindowGCmd} and
      keyCombo.isSpecial and keyCombo.special == skEscape:
    e.state.pendingInput.pendingCommand = PendingNone
    return some(true)

  let window = e.activeWindow
  # `gt` and the like: the viewer has read the `g`.
  let tabPageResult =
    if window.waitsForG:
      windowGKeyToHandlerResult(keyCombo)
    else:
      none(HandlerResult)
  # These keys never reach the viewer's handler, which clears the sequence.
  if tabPageResult.isSome:
    window.clearKeySequence()
    return some(e.processResult(tabPageResult.get, e.activeBuffer()))
  result = e.handleWindowCommand(keyCombo)
  if result.isSome:
    window.clearKeySequence()

proc syncCompletionOtherBuffers(e: Editor, activeBuffer: TextBuffer) =
  ## Populate completion manager's `otherBuffers` with the buffers
  ## whose text shows in a window of any tab page, except the active one.
  var otherBufs: seq[TextBuffer] = @[]
  for win in e.allWindows:
    if win.showsText and win.buffer != activeBuffer and not win.buffer.isUtilityBuffer:
      otherBufs.add(win.buffer)
  e.handlerManager.insertHandler.completionManager.otherBuffers = otherBufs

proc dispatchPrompts(e: Editor, keyCombo: KeyCombo): Option[ReplayOutcome] =
  ## The LSP popups, which read a key before the mappings as Vim's popup menus
  ## do. `none` when none takes the key; one that only closes a popup goes on
  ## to the mappings. A popup belongs to the window, and an overlay is a line
  ## typed over it, so the popup takes no keys from the overlay.
  if e.state.hasOverlay:
    return none(ReplayOutcome)
  let queued = e.hostResultRequestCount
  if e.handlePopupKeyCombo(keyCombo).isNone:
    return none(ReplayOutcome)
  some(if e.hostResultRequestCount > queued: roAbort else: roContinue)

proc dispatchFrontLayers(e: Editor, keyCombo: KeyCombo): Option[ReplayOutcome] =
  ## The layers in front of the mode handlers, which run a key the mappings
  ## have had: the overlays, Debug mode, a viewer's Ctrl-W and Recent File
  ## mode. `none` falls through to the mode handlers.
  # The command and search lines and a picker report how their Enter went
  # themselves.
  let line =
    if e.state.isCommandOverlay:
      some(e.handleCommandModeKeyCombo(keyCombo))
    elif e.state.isSearchOverlay:
      some(e.handleSearchModeKeyCombo(keyCombo))
    elif e.state.isPickerOverlay:
      some(e.handlePickerKeyCombo(keyCombo))
    else:
      none(ReplayOutcome)
  if line.isSome:
    e.enforceModePolicy()
    return line

  let queued = e.hostResultRequestCount
  # Handle the Rename overlay + Debug mode
  var handled = e.handleOverlayKeyCombo(keyCombo)
  if handled.isSome:
    e.enforceModePolicy()
  if handled.isNone:
    # Ctrl-W window commands for special/viewer modes
    handled = e.handleSpecialModeWindowCommandKeyCombo(keyCombo)
  if handled.isNone and e.state.mode == EditorMode.RecentFile:
    # Handle Recent File mode input (after Ctrl-W window commands)
    handled = some(e.handleRecentFileModeKeyCombo(keyCombo))
  if handled.isNone:
    return none(ReplayOutcome)
  if not handled.get:
    some(roQuit)
  elif e.hostResultRequestCount > queued:
    some(roAbort)
  else:
    some(roContinue)

promptLayerHook = proc(e: Editor, keyCombo: KeyCombo): Option[ReplayOutcome] =
  e.dispatchPrompts(keyCombo)

frontLayerHook = proc(e: Editor, keyCombo: KeyCombo): Option[ReplayOutcome] =
  e.dispatchFrontLayers(keyCombo)

pasteHook = proc(e: Editor, text: sink string, letsHeldGo: bool): ReplayOutcome =
  e.asCommand:
    discard e.handlePasteText(move text, letsHeldGo)
  e.settleInsertResume()
  roContinue

proc flushInput(e: Editor) =
  ## Drop the input queued before an interrupt, as Vim's FLUSH_INPUT: the
  ## typeahead, which holds keys held for a mapping or what a running replay
  ## left, and the pastes and replayed keys the active terminal has yet to
  ## send.
  e.flushTypeahead(tfAll)
  when not defined(moe.embedded):
    # An overlay over Terminal or the hit-enter prompt takes the Ctrl-C; the
    # session's pastes stay.
    let win = e.activeWindow
    if win.modeState.kind == mskTerminal and not e.state.hasOverlay and
        e.state.ui.tempMessages.len == 0:
      win.modeState.terminal.cancelQueuedInput()

proc interruptWith(e: Editor, key: var KeyInput, recorded: KeyCombo) =
  ## Make typed `key` the key that interrupts, after the input it drops, and
  ## `recorded` what a recording gets for it.
  e.flushInput()
  # Recorded as it is read, whatever then takes it, as Vim records it.
  e.state.pendingInput.macroState.recordTypedKeys([recorded])
  key.records = false
  key.interrupts = true

proc beforeTypedKey(e: Editor, keyCombo: KeyCombo, interrupts: bool) =
  ## What every typed key needs before it runs, after `beginInput`, the
  ## interrupting Ctrl-C a drain finds included.

  # Like input that is not a key, an interrupt leaves the window as it shows:
  # a smooth page scroll stops there.
  e.settleWindowForInput(isKeyInput = not interrupts)
  e.endPointerGesture()
  e.state.armInsertResume()

  when not defined(moe.embedded):
    # Before any dispatch, so a key the editor consumes never leaves a Ctrl-\
    # held past the keystroke it was pressed for, and a window the key closes
    # still gets it.
    for win in e.allWindows:
      if win.modeState.kind == mskTerminal:
        win.modeState.terminal.releaseHeldQuitForKey(keyCombo)

  e.updateViewportReservedLines()
  e.syncCompletionOtherBuffers(e.activeBuffer)

interruptHook = proc(e: Editor, recorded: KeyCombo): KeyInput =
  # A Ctrl-C a long drain found, which no mapping takes, as Vim's got_int
  # while busy. The input it starts runs where the drain is.
  e.beginInput()
  e.beforeTypedKey(CtrlC, interrupts = true)
  result = typedKey(CtrlC)
  result.remap = false
  e.interruptWith(result, recorded)

proc dispatchKeyCombo(e: Editor, keyCombo: KeyCombo): bool =
  ## Handle one frontend-neutral key combination, without noting a quit.
  ## Public entry points (`handleKeyCombo`, `handleTextInput`, `handleEvent`)
  ## record the result through `noteQuit`. The more-prompt reads the key
  ## first, before the typeahead it holds. Otherwise a typed Ctrl-C no mapping
  ## of the mode it meets takes is also an interrupt, as Vim's got_int.
  e.beginInput()
  let more = e.showsMorePrompt
  let interrupts =
    not more and keyCombo.isCtrlC and (
      e.readsKeyUnmapped(keyCombo) or
      not e.keyRouter.startsMapping(
        e.routerMode, keyCombo, e.routerView(keyCombo.typedKey)
      )
    )
  e.beforeTypedKey(keyCombo, interrupts)

  # The one place a key enters as typed, so every mode records it alike.
  # Replayed keys come from the typeahead and are never recorded.
  var key = typedKey(keyCombo)
  if interrupts:
    e.interruptWith(key, key.combo)
  let outcome =
    if more:
      e.handlerManager.answerMorePrompt(e, key)
    else:
      e.handlerManager.runKeyAndTypeahead(e, key)

  # In Config mode, sync display state only when a value was actually mutated.
  # Plain cursor movement leaves pendingApply false, avoiding a theme reread and
  # a full re-highlight of every buffer on each keystroke.
  if e.currentMode == EditorMode.Config:
    e.applyPendingConfigEdit(e.activeWindow)

  return outcome != roQuit

proc dispatchTextInput(e: Editor, text: string): bool =
  ## Handle committed text from a GUI text-input protocol, without noting a quit.
  ##
  ## This is distinct from a physical key event so frontends can preserve IME,
  ## dead-key, and composed Unicode input. Special keys and modified shortcuts
  ## should still be sent through `handleKeyCombo`. `text` may contain more than
  ## one rune, but paste operations should use `handlePaste`.
  if text.len == 0:
    return true
  e.dispatchKeyCombo(KeyCombo(isSpecial: false, char: text, modifiers: {}))

proc dispatchEvent(e: Editor, event: Event): bool =
  ## Main event handler using the new handler manager system
  if event.kind == EventKind.Key:
    let keyComboOpt = eventToKeyCombo(event)
    if keyComboOpt.isNone:
      e.prepareForKeyCombo()
      return true
    return e.dispatchKeyCombo(keyComboOpt.get)

  # A terminal's Ctrl-C comes as celina's Quit event.
  if event.kind == EventKind.Quit:
    return e.dispatchKeyCombo(CtrlC)

  # Handle mouse events first
  if event.kind == EventKind.Mouse:
    # Middle-click paste works regardless of mouse config since mouseCapture
    # is always enabled and would otherwise block the terminal's native paste.
    if event.mouse.button == mouse_logic.MouseButton.Middle and
        event.mouse.kind == celina.MouseEventKind.Press:
      e.prepareForInput(false)
      e.endPointerGesture()
      e.middleClickPaste(event.mouse.y, event.mouse.x)
      return true
    discard e.handleMouseEvent(event)
    return true # Always continue running after mouse events

  # Handle paste events (Bracketed Paste Mode)
  if event.kind == EventKind.Paste:
    return e.handlePasteEvent(event)

  e.prepareForInput(false)
  return true

type
  FrontendSuspendHook* = proc(): Future[void]
  FrontendHooks* = object
    ## Optional frontend callbacks for operations that need the host UI.
    suspend*: FrontendSuspendHook
    resume*: FrontendSuspendHook

template withFrontendSuspend(frontend: FrontendHooks, e: Editor, body: untyped) =
  ## Suspend the owning frontend around synchronous terminal interaction.
  ## `body` blocks the event loop, so it must return soon after a deadly signal
  ## (see `runInTerminal`, `waitForEnter`). Ctrl-C there is dropped.
  if frontend.suspend.isNil or frontend.resume.isNil:
    e.state.statusMessage = "This frontend does not support terminal commands"
  elif takenSignal() != 0:
    logInfo("handler", "Terminal not handed over: a deadly signal is being answered")
  else:
    withTerminalHandedOver:
      await frontend.suspend()
      try:
        body
      finally:
        # Still in the background (after `kill %1`), the loop answers without
        # the terminal: taking it would stop moe.
        stayStoppedInBackground()
        if not inBackground():
          await frontend.resume()

proc runQuickRunJob(
    editor: Editor, info: QuickRunInfo
): Future[void] {.async: (raises: []).} =
  ## Run QuickRun process in background and display output when complete
  {.cast(gcsafe).}:
    try:
      let prepared = QuickRunPrepareResult(
        command: info.command, filePath: info.filePath, workDir: info.workDir
      )
      let quickRunResult = startBackgroundQuickRun(prepared)
      if quickRunResult.isErr:
        editor.notify("QuickRun error: " & quickRunResult.error, nlError)
      else:
        let qrProcess = quickRunResult.get
        # Track the full QuickRunProcess (not just its BackgroundProcess) so
        # editor exit/crash can also remove its temp files, not only kill the
        # process. See cleanupQuickRunProcesses.
        editor.addRunningQuickRun(qrProcess)
        # In a `finally`, as with the syntax check; a stale entry would also
        # keep the temporary file alive.
        let outputResult =
          try:
            await qrProcess.waitForResultAsync(
              timeoutFromSeconds(editor.config.quickRun.timeout)
            )
          finally:
            editor.removeRunningQuickRun(qrProcess)
        if outputResult.isErr:
          editor.notify("QuickRun error: " & outputResult.error, nlError)
        else:
          let shown = editor.showCommandOutput(outputResult.get, keepFocus = false)
          if shown and editor.config.notification.screenNotifications and
              editor.config.notification.quickRunScreenNotify:
            editor.notify("QuickRun completed: " & qrProcess.filePath)
    except Exception as ex:
      editor.notify("QuickRun error: " & ex.msg, nlError)

proc runFilterAsync(
    editor: Editor, info: FilterInfo
): Future[void] {.async: (raises: []).} =
  ## Run a command as a text filter and put its output back into the buffer.
  {.cast(gcsafe).}:
    try:
      let before = editor.bufferById(info.bufferId)
      if before.isNone:
        editor.notify("Filter error: the buffer is gone", nlError)
        return
      if before.get.contentVersion != info.contentVersion:
        editor.notify("Filter: the buffer changed before the command ran", nlError)
        return

      # Filters expect every line newline-terminated, the last one included.
      # Read here rather than copied into the op: the version gate protects it.
      var input = ""
      for i in info.first .. info.last:
        input.add before.get.getLine(i)
        input.add '\n'

      let startResult = startFilterProcess(
        BackgroundProcessCommand(
          cmd: "sh", args: @["-c", info.command], workingDir: currentDir()
        )
      )
      if startResult.isErr:
        editor.notify("Filter error: " & startResult.error, nlError)
        return

      let bp = startResult.get
      # Labelled but pathless: a filter rewrites the buffer, not a file, so it
      # claims no job and only has to show up in `:jobs`.
      editor.addRunningProcess(bp, "Filter")
      let filtered = await bp.filterOutput(
        move input,
        timeoutFromSeconds(editor.config.filter.timeout),
        editor.config.filter.maxOutputSize,
      )
      editor.removeRunningProcess(bp)
      if filtered.isErr:
        editor.notify("Filter error: " & filtered.error.message, nlError)
        return

      let buf = editor.bufferById(info.bufferId)
      if buf.isNone:
        editor.notify("Filter error: the buffer is gone", nlError)
        return
      let buffer = buf.get
      if buffer.contentVersion != info.contentVersion:
        # The output describes lines that are no longer there.
        editor.notify("Filter: the buffer changed while the command ran", nlError)
        return
      if not buffer.allowsTextTransforms:
        editor.notify("Filter error: " & rawBytesRejection("filter"), nlError)
        return

      # Use the output whatever the exit status, as `!` in vim does: `grep`
      # with no match exits 1 having correctly produced nothing. The status
      # only goes in the message. A trailing newline closes the last line
      # rather than opening an empty one, and outside text is sanitized like
      # a paste.
      var produced: seq[string]
      if filtered.get.output.len > 0:
        let body =
          if filtered.get.output.endsWith("\n"):
            filtered.get.output[0 ..^ 2]
          else:
            filtered.get.output
        for line in body.split('\n'):
          produced.add line.sanitizeInvalidUtf8()

      # Replace the span rather than diffing a rebuilt buffer: the cost follows
      # the range, and no line outside it can be rewritten. The range is
      # rewritten wholesale, leaving bookmarks on it nothing to point at; the
      # marks and folds move as Vim's filter moves them. Nothing in place of
      # every line leaves one empty line, which takes no mark, as in Vim.
      let
        replaced = info.last - info.first + 1
        applied =
          if produced.len == 0 and replaced == buffer.len:
            buffer.deleteAllLines()
          else:
            buffer.replaceLines(info.first, replaced, produced, rows = rrFilter)
      if applied.isErr:
        editor.notify("Filter error: " & applied.error, nlError)
        return

      # Only the window the command was typed in jumps to the start of the
      # range, as in vim, and it may be gone or showing something else by now.
      # The rest are re-clamped: a filter can leave the buffer shorter.
      if not editor.tabPageOf(info.window).isNil and
          info.window.buffer.id == info.bufferId:
        info.window.cursor = BufferPosition(line: info.first, column: 0)
      editor.clampAllWindowCursors()

      # One report: separate notifications overwrite each other on the status
      # line.
      let
        status = filtered.get.exitCode
        ranCleanly = status.isSome and status.get == 0
        howItEnded =
          if status.isNone:
            " (exit status unknown)"
          elif ranCleanly:
            ""
          else:
            " (exit " & $status.get & ")"
      var report = @[
        $replaced & " line" & (if replaced == 1: "" else: "s") & " filtered through " &
          info.command & howItEnded
      ]
      for line in filtered.get.diagnostics:
        # stderr goes straight to the status line, so strip escape sequences
        # (a byte-bounded read can also cut one in half).
        report.add line.forDisplay
      if filtered.get.diagnosticsTruncated:
        report.add "... the rest of what it wrote on stderr was dropped"
      # stderr output is not failure; only the exit status decides.
      editor.notifyAll(report, if ranCleanly: nlInfo else: nlError)
    except Exception as ex:
      editor.notify("Filter error: " & ex.msg, nlError)

proc runQuickRunAsync(
    editor: Editor, info: QuickRunInfo, epoch: uint64
): Future[void] {.async: (raises: []).} =
  ## `epoch` is what the op carried when queued, so an earlier `:jobs!` stops
  ## the run rather than letting it start late.
  if editor.commandsStoppedSince(epoch):
    removeQuickRunWorkDir(info.workDir)
    return
  await runQuickRunJob(editor, info)

proc handlePendingAsyncOperationsImpl(
    e: Editor, frontend: FrontendHooks
): Future[void] {.async: (raises: [Exception]).} =
  ## Drain the pending async op queue in FIFO order. Called from the main event
  ## loop on every tick. Ops queued while draining run on the next tick.

  {.cast(gcsafe).}:
    let ops = move(e.state.pending)
    e.state.pending.setLen(0)
    if ops.len > 0:
      e.state.redraw.request(rrPendingOps)

    for index, op in ops:
      try:
        case op.kind
        of paoTerminalCommand:
          e.enterTerminalInActiveWindow(op.command)
        of paoShellCommand:
          # withFrontendSuspend wraps the body in try/finally so the TUI always
          # resumes, even if the command or the prompt raises (a missed resume
          # leaves the terminal in raw mode and destroys the screen).
          withFrontendSuspend(frontend, e):
            stdout.write("\e[H\e[2J") # Clear screen
            stdout.flushFile()
            let exitCode = runInTerminal(op.command)
            withTerminalOutput:
              stdout.write("\n\nShell returned " & $exitCode & "\n")
              stdout.write("Press Enter to continue...")
              stdout.flushFile()
            waitForEnter()
        of paoManPage:
          withFrontendSuspend(frontend, e):
            stdout.write("\e[H\e[2J") # Clear screen
            stdout.flushFile()
            let exitCode = runInTerminal("man " & quoteShell(op.command))
            # Past 127: killed. -1: did not run or was lost.
            withTerminalOutput:
              if exitCode in 1 .. 127:
                stdout.write("man: " & op.command & " not found\n")
              stdout.write("\nPress Enter to continue...")
              stdout.flushFile()
            waitForEnter()
        of paoBackground:
          # SIGTSTP to self so the shell registers moe as a proper stopped job
          # (visible in `jobs`, resumable via `fg`). Falls back to a blocking
          # readLine where SIGTSTP is unavailable.
          withFrontendSuspend(frontend, e):
            when defined(posix):
              discard posix.kill(posix.Pid(posix.getpid()), posix.SIGTSTP)
            else:
              stdout.write("\e[H\e[2J")
              stdout.write("moe suspended. Press Enter to return to moe...")
              stdout.flushFile()
              discard stdin.readLine()
        of paoQuickRun:
          asyncSpawn runQuickRunAsync(e, op.quickRun, op.epoch)
        of paoFilter:
          asyncSpawn runFilterAsync(e, op.filter)
      except Exception as ex:
        logError("moe", "Pending async operation " & $op.kind & " failed: " & ex.msg)
        e.notify("Pending operation failed (" & $op.kind & "): " & ex.msg, nlError)

        # Do not lose work queued behind a failed operation.
        if index + 1 < ops.len:
          e.state.pending = ops[index + 1 .. ^1] & e.state.pending
        break

proc handlePendingAsyncOperations*(
    e: Editor, frontend: FrontendHooks
): Future[void] {.async: (raises: []).} =
  ## Wrapper for handlePendingAsyncOperationsImpl. Swallows and logs any
  ## exception so a pending-op failure does not trip editorCallback's
  ## emergency-save-and-quit path (drain is called from every tick).
  {.cast(gcsafe).}:
    try:
      await handlePendingAsyncOperationsImpl(e, frontend)
    except Exception as ex:
      logError("moe", "handlePendingAsyncOperations failed: " & ex.msg)

proc dispatchKeyMappingTimeout(e: Editor): bool =
  ## Called when the key mapping timeout fires: see `timeOutHeldKeys`. The
  ## plan runs as a typed key's would. Returns true to continue running, false
  ## to quit.
  e.handlerManager.timeOutHeldKeys(e) != roQuit

proc handleKeyCombo*(e: Editor, keyCombo: KeyCombo): bool =
  ## Handle one frontend-neutral key combination. False when the editor decided
  ## to quit.
  ##
  ## GUI frontends can call this directly after translating their native key
  ## input into Moe's `KeyCombo` type. Terminal-specific events such as Quit,
  ## paste, and mouse input remain handled by `handleEvent`.
  e.asInput:
    result = e.noteQuit(e.dispatchKeyCombo(keyCombo.canonicalKey))

proc handleInterrupt*(e: Editor): bool =
  ## Handle a frontend interrupt request, such as Ctrl-C in a terminal: the
  ## typed Ctrl-C key, which interrupts unless a mapping takes it. False when
  ## the editor decided to quit.
  e.handleKeyCombo(CtrlC)

proc handleTextInput*(e: Editor, text: string): bool =
  ## Handle committed text from a GUI text-input protocol. False when the
  ## editor decided to quit.
  e.asInput:
    result = e.noteQuit(e.dispatchTextInput(text))

proc handleEvent*(e: Editor, event: Event): bool =
  ## Handle `event`. False when the editor decided to quit.
  # A mouse moving with no button down does nothing, nor counts as input: it
  # neither stops a page scroll nor cuts a frame's highlight short.
  if event.kind == EventKind.Mouse and event.mouse.kind == celina.MouseEventKind.Move:
    return true
  e.asInput:
    result = e.noteQuit(e.dispatchEvent(event))

proc keyMappingTimeoutMs*(e: Editor): int =
  ## How long the frontend waits for a key before it calls
  ## `handleKeyMappingTimeout`. Zero for no timeout.
  # An unbound key ends the command being built or the one Ctrl-o waits for,
  # and doubles an operator (`gUU`).
  var alwaysRuns = e.hasPendingBuiltinInput or e.state.resumesInsert
  when not defined(moe.embedded):
    # Visual's `A` goes back to the job with no binding.
    alwaysRuns =
      alwaysRuns or (e.state.mode.isVisualAllMode and e.activeWindow.hasTerminalJob)
  if not e.keyRouter.isHoldingKeys:
    return 0
  let head = e.keyRouter.typeahead.peekFirst.input
  e.keyRouter.nextTimeoutMs(e.routerMode, alwaysRuns, e.routerView(head))

proc handleKeyMappingTimeout*(e: Editor): bool =
  ## Handle the key mapping timeout. False when the editor decided to quit.
  # Keys ran, but no input came for the frontend to draw after.
  e.state.redraw.request(rrKeyTimeout)
  # Their result is shown as a typed key's is, by a frame with the shorter time.
  e.updateInputTime()
  e.asInput:
    result = e.noteQuit(e.dispatchKeyMappingTimeout())
