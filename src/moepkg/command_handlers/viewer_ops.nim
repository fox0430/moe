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

## Viewer quit / jump / refresh side effects, split out of result_processor.nim
## so viewer teardown and selection jumps live next to viewer_mode.nim.

import std/[options, os, strutils]

import pkg/results

import
  ../[
    buffer, buffer_listings, buffer_manager, bookmark_manager, editor,
    editor_callhierarchy, editor_window_layout, editor_window_state, help_viewer,
    log_viewer, logger, lsp_service, message_log, path_key, types, viewer_mode,
  ]
import ../[backup, backup_manager, diff_viewer, recovery_index, recovery_manager]

import editor_ops, handler_result

proc freshRecoveryIndex(e: Editor): RecoveryIndex =
  ## The editor's index, re-read: opening the list is where the user asks what
  ## is there now, and another editor may have preserved or discarded since.
  if e.recovery.isNone:
    return newRecoveryIndex("")
  result = e.recovery.get
  result.refresh()

proc staysInListing(e: Editor, kind: ModeStateKind): bool =
  ## Whether the active window shows the listing `kind` already, which opening it
  ## again leaves as it is: its rows follow the buffers (`syncBufferListings`).
  let win = e.activeWindow
  result =
    win.viewerEntry.isSome and win.viewerEntry.get.kind == kind and
    win.modeState.kind == kind
  if result:
    win.dropSelection()

proc tellNoBookmarks(e: Editor) =
  ## The bookmark manager shows nothing when it is empty.
  if bookmarkEntries(e.buffers).len == 0:
    e.state.statusMessage = "No bookmarks"

proc viewerQuit*(win: EditorWindow): Option[HandlerResult] =
  ## What leaving the viewer in `win` takes, its `q`; none without a viewer.
  if win.viewerEntry.isNone and not win.isSidebar:
    return none(HandlerResult)
  case win.modeState.kind
  of mskFiler:
    some(HandlerResult(kind: hrFilerQuit))
  of mskFileTree:
    some(HandlerResult(kind: hrFileTreeQuit))
  of mskLogViewer:
    some(HandlerResult(kind: hrLogViewerQuit))
  of mskHelp:
    some(HandlerResult(kind: hrHelpViewerQuit))
  of mskBufferManager:
    some(HandlerResult(kind: hrBufferManagerQuit))
  of mskBookmarkManager:
    some(HandlerResult(kind: hrBookmarkManagerQuit))
  of mskBackupManager:
    some(HandlerResult(kind: hrBackupManagerQuit))
  of mskRecoveryManager:
    some(HandlerResult(kind: hrRecoveryManagerQuit))
  of mskDiffViewer:
    some(HandlerResult(kind: hrDiffViewerQuit))
  of mskDebug:
    some(HandlerResult(kind: hrDebugViewerQuit))
  of mskConfig:
    some(HandlerResult(kind: hrConfigQuit))
  of mskReferences:
    some(HandlerResult(kind: hrReferencesQuit))
  of mskDocumentSymbol:
    some(HandlerResult(kind: hrDocumentSymbolQuit))
  of mskCallHierarchy:
    some(HandlerResult(kind: hrCallHierarchyQuit))
  of mskRecentFile:
    some(HandlerResult(kind: hrRecentFileQuit))
  of mskNone, mskTerminal:
    none(HandlerResult)

proc processViewerResult*(e: Editor, r: HandlerResult): bool =
  ## Handle viewer quit / jump / refresh kinds. Returns true to continue.
  case r.kind
  of hrLogViewerQuit:
    e.leaveViewerMode(mskLogViewer)
    return true
  of hrFilerQuit:
    e.leaveViewerMode(mskFiler)
    return true
  of hrLogViewerRefresh:
    let activeWin = e.activeWindow
    if activeWin.modeState.kind == mskLogViewer:
      let logLines =
        case activeWin.modeState.logViewer.contentKind
        of lckEditor:
          getMessageLog()
        of lckLsp:
          getLspMessageLog()
      let logContent =
        if logLines.len > 0:
          logLines.join("\n")
        else:
          ""
      e.redrawListing(activeWin, newListingBuffer(logContent))
      e.updateViewportForCursor(activeWin.cursor)
      e.state.statusMessage = "Log refreshed"
    else:
      e.state.failCommand("Not in the log viewer")
    return true
  of hrHelpViewerQuit:
    e.leaveViewerMode(mskHelp)
    return true
  of hrReferencesQuit:
    e.leaveViewerMode(mskReferences)
    return true
  of hrReferencesJumpTo:
    # The path is LSP-server-sourced; refuse obviously invalid values even
    # though the items are already validated when the viewer is built.
    if r.jumpToPath.len == 0 or '\0' in r.jumpToPath:
      e.state.failCommand("Invalid reference target path")
      return true
    let win = e.activeWindow
    let openWindow =
      win.modeState.kind == mskReferences and win.modeState.references.openWindowOnJump
    discard e.leaveViewerModeForJump(mskReferences)
    if not e.jumpToLspPosition(r.jumpToPath, r.jumpToLine, r.jumpToColumn, openWindow):
      e.state.beep()
    return true
  of hrDocumentSymbolQuit:
    e.leaveViewerMode(mskDocumentSymbol)
    return true
  of hrDocumentSymbolJumpTo:
    let activeWin = e.activeWindow
    let filePath =
      if activeWin.modeState.kind == mskDocumentSymbol:
        activeWin.modeState.documentSymbol.filePath
      else:
        ""
    discard e.leaveViewerModeForJump(mskDocumentSymbol)
    if filePath.len > 0 and
        not e.jumpToLspPosition(filePath, r.symbolLine, r.symbolColumn):
      e.state.beep()
    return true
  of hrCallHierarchyQuit:
    e.leaveViewerMode(mskCallHierarchy)
    return true
  of hrCallHierarchyJumpTo:
    # The URI is LSP-server-sourced: only a well-formed local file URI may
    # open a buffer, so anything else is refused here.
    let pathRes = lsp_service.validateLocalFileUri(r.callHierarchyJumpUri)
    if pathRes.isErr:
      e.state.failCommand("Cannot jump to non-file location: " & pathRes.error)
      return true
    let path = pathRes.get
    discard e.leaveViewerModeForJump(mskCallHierarchy)
    if not e.jumpToLspPosition(path, r.callHierarchyJumpLine, r.callHierarchyJumpColumn):
      e.state.beep()
    return true
  of hrCallHierarchyRequestIncoming:
    # Request incoming calls for selected item
    discard e.requestCallHierarchyIncomingForItem(r.callHierarchyIncomingItem)
    return true
  of hrCallHierarchyRequestOutgoing:
    # Request outgoing calls for selected item
    discard e.requestCallHierarchyOutgoingForItem(r.callHierarchyOutgoingItem)
    return true
  of hrBufferManagerQuit:
    e.leaveViewerMode(mskBufferManager)
    return true
  of hrBufferManagerSelectBuffer:
    # Select the buffer and switch to it (stable id survives list mutations)
    discard e.leaveViewerModeForJump(mskBufferManager)
    let activated = e.tryActivateBuffer(r.selectBufferId)
    if activated.isErr:
      e.state.failCommand(activated.error)
    return true
  of hrBufferManagerDeleteBuffer:
    # closeBuffer refuses a modified buffer or a running job as :bd does, and
    # tears down the PTY of a Terminal session that has ended.
    let deleteId = r.deleteBufferId
    if e.buffers.len > 1:
      # Can only delete if there's more than one buffer
      if e.bufferIndexById(deleteId) >= 0:
        let deleteResult = e.closeBuffer(deleteId)
        if deleteResult.isErr:
          # There is no `!` here to add; name the command that has one.
          let force = ":bd! " & $deleteId.int
          e.state.failCommand(
            if e.isJobRunning(deleteId):
              "Job still running (use " & force & " to end it)"
            elif e.bufferById(deleteId).get.isModified:
              "No write since last change (use " & force & " to override)"
            else:
              deleteResult.error
          )
    else:
      # Cannot delete the only buffer
      e.state.failCommand("Cannot delete the last buffer")
    return true
  of hrBookmarkManagerQuit:
    e.leaveViewerMode(mskBookmarkManager)
    return true
  of hrBookmarkManagerJump:
    # Resolve BufferId at jump time to survive buffer-list mutations.
    let jumpLine = r.bookmarkJumpLine
    discard e.leaveViewerModeForJump(mskBookmarkManager)
    let landing = e.resolveBuffer(r.bookmarkJumpBufferId)
    if landing.isErr:
      e.state.failCommand(landing.error)
      return true
    # As a mark in Vim, a bookmark is a jump in the same buffer too.
    e.addToJumpList(e.state.jumpHere)
    e.land(landing.get, some(TargetPosition(line: jumpLine, column: 0)))
    e.activeWindow.viewport.resetViewportTop(max(0, e.activeWindow.cursor.line - 5))
    return true
  of hrBookmarkManagerDelete:
    # The listings follow the buffers (`syncBufferListings`).
    let owner = e.bufferById(r.bookmarkDeleteBufferId)
    # Toggling one already gone would add it back.
    if owner.isSome and owner.get.hasBookmark(r.bookmarkDeleteLine):
      owner.get.toggleBookmark(r.bookmarkDeleteLine)
    e.tellNoBookmarks()
    return true
  of hrBackupManagerQuit:
    e.leaveViewerMode(mskBackupManager)
    return true
  of hrRecoveryManagerQuit:
    e.leaveViewerMode(mskRecoveryManager)
    return true
  of hrRecentFileQuit:
    e.leaveViewerMode(mskRecentFile)
    e.state.statusMessage = ""
    return true
  of hrDiffViewerQuit:
    # Resume the backup manager the diff came from; syncSelectionCursor
    # re-places the cursor on the next render.
    let activeWin = e.activeWindow
    if activeWin.modeState.kind != mskDiffViewer:
      return true
    let bkState = activeWin.modeState.diffReturn
    activeWin.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)
    activeWin.switchListing(bkState.createBackupManagerTextBuffer())
    e.setMode(EditorMode.BackupManager)
    # Reset to the top so a stale off-screen viewport can't survive the swap.
    activeWin.cursor = BufferPosition(line: 0, column: 0)
    activeWin.viewport.resetViewportTop()
    activeWin.viewport.leftCell = 0
    return true
  of hrDiffViewerToggleView, hrDiffViewerToggleWord:
    # The state was already toggled in handleDiffViewerModeKey; only repaint.
    let activeWin = e.activeWindow
    if activeWin.modeState.kind == mskDiffViewer:
      let dvState = activeWin.modeState.diffViewer
      # Size by the text area (gutters excluded) so the right column is not
      # clipped. refreshDiffTextBuffer clamps the selection to the rows it
      # produced, covering the narrow-window fallback to unified.
      let textWidth = e.diffViewerTextWidth(activeWin, dvState)
      activeWin.showDiffView(dvState, textWidth)
      activeWin.cursor = BufferPosition(line: dvState.selectedIndex, column: 0)
      if r.kind == hrDiffViewerToggleView:
        if dvState.renderedSideBySide:
          e.state.statusMessage = "Diff: side-by-side"
        elif dvState.isSideBySide:
          # Name both widths so the shortfall is visible.
          e.state.statusMessage =
            "Diff: unified (side-by-side needs " & $SideBySideMinWidth &
            " columns, have " & $textWidth & ")"
        else:
          e.state.statusMessage = "Diff: unified"
      else:
        e.state.statusMessage =
          if dvState.wordHighlight:
            "Diff: word highlight on"
          else:
            "Diff: word highlight off"
    return true
  of hrEnterFiler:
    proc startPath(tab: TextBuffer): string =
      if r.enterFilerPath.isSome:
        r.enterFilerPath.get
      elif tab.fullPath.isSome:
        parentDir($tab.fullPath.get)
      else:
        currentDir()

    # Refused before the focus moves or a viewer closes.
    if not e.checkDirKnown(startPath(e.commandTab())):
      return true
    # Resolve startPath in the window the filer will cover, not the sidebar.
    let routed = e.leaveSidebar()
    if routed.isErr:
      e.state.failCommand("Failed to open filer: " & routed.error)
      return true
    # Tear down the viewer so startPath resolves from the underlying file.
    e.closeLiveViewer(veMakeWay)
    # The tab, not the view: the focus may land on a neighbour still running a
    # viewer, whose covered buffer may since have been deleted.
    let originBuffer = e.tabBuffer(e.activeWindow)
    e.enterFilerInActiveWindow(startPath(originBuffer))
    return true
  of hrEnterFileTree:
    let activeBufLocal = e.activeBuffer()
    e.toggleFileTree(r.enterFileTreePath, activeBufLocal)
    return true
  of hrRecentFile:
    if e.focusExistingViewerWindow(mskRecentFile):
      return true
    let loadResult = e.enterRecentFileMode()
    if loadResult.isErr:
      logError("handler", "Failed to enter Recent File mode: " & loadResult.error)
      e.state.failCommand("Error: " & loadResult.error)
    else:
      e.state.statusMessage = ""
    return true
  of hrEnterLogViewer:
    if e.focusExistingViewerWindow(mskLogViewer):
      return true
    let logLines = getMessageLog()
    let logContent =
      if logLines.len > 0:
        logLines.join("\n")
      else:
        ""
    let logBuffer = newListingBuffer(logContent)
    let enterResult = e.enterViewerMode(
      mskLogViewer,
      ModeState(kind: mskLogViewer, logViewer: newLogViewerState(lckEditor)),
      logBuffer,
      vpHSplit,
    )
    if enterResult.isErr:
      e.state.failCommand("Failed to open log: " & enterResult.error)
    return true
  of hrLspLog:
    if e.focusExistingViewerWindow(mskLogViewer):
      return true
    let logLines = getLspMessageLog()
    let logContent =
      if logLines.len > 0:
        logLines.join("\n")
      else:
        ""
    let logBuffer = newListingBuffer(logContent)
    let enterResult = e.enterViewerMode(
      mskLogViewer,
      ModeState(kind: mskLogViewer, logViewer: newLogViewerState(lckLsp)),
      logBuffer,
      vpHSplit,
    )
    if enterResult.isErr:
      e.state.failCommand("Failed to open LSP log: " & enterResult.error)
    return true
  of hrEnterHelpViewer:
    if e.focusExistingViewerWindow(mskHelp):
      return true
    let helpState = newHelpViewerState()
    let enterResult = e.enterViewerMode(
      mskHelp,
      ModeState(kind: mskHelp, help: helpState),
      helpState.createHelpTextBuffer(),
      vpHSplit,
    )
    if enterResult.isErr:
      e.state.failCommand("Failed to open help: " & enterResult.error)
    return true
  of hrEnterBufferManager:
    # First, so the list shown in the window it goes to is left as it is too.
    let routed = e.leaveSidebar()
    if routed.isErr:
      e.state.failCommand("Failed to open buffer manager: " & routed.error)
      return true
    if e.staysInListing(mskBufferManager):
      return true
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    let entered = e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    if entered.isErr:
      e.state.failCommand("Failed to open buffer manager: " & entered.error)
    else:
      e.cursor = BufferPosition(line: bmState.activeRow, column: 0)
      e.updateViewportForCursor(e.cursor)
    return true
  of hrEnterBookmarkManager:
    let routed = e.leaveSidebar()
    if routed.isErr:
      e.state.failCommand("Failed to open bookmark manager: " & routed.error)
      return true
    if e.staysInListing(mskBookmarkManager):
      e.tellNoBookmarks()
      return true
    let bkmState = newBookmarkManagerState()
    bkmState.updateEntries(e.buffers)
    let entered = e.enterViewerMode(
      mskBookmarkManager,
      ModeState(kind: mskBookmarkManager, bookmarkManager: bkmState),
      bkmState.createBookmarkManagerTextBuffer(),
      vpInPlace,
    )
    if entered.isErr:
      e.state.failCommand("Failed to open bookmark manager: " & entered.error)
    else:
      e.tellNoBookmarks()
    return true
  of hrEnterBackupManager:
    if e.focusExistingViewerWindow(mskBackupManager):
      return true
    let baseBackupDir = e.config.autoBackup.getBaseBackupDir()
    # The tab, not the view: typed inside a viewer, it is about the file below.
    let source = e.commandTab()
    let bkState = initBackupManagerState(baseBackupDir, source.fullPath)
    let enterResult = e.enterViewerMode(
      mskBackupManager,
      ModeState(kind: mskBackupManager, backupManager: bkState),
      bkState.createBackupManagerTextBuffer(),
      vpVSplit,
    )
    if enterResult.isErr:
      e.state.failCommand("Failed to open backup manager: " & enterResult.error)
    return true
  of hrEnterRecoveryManager:
    # An unnamed buffer has no file to ask about, so the list widens to every
    # preserved copy. `:recover!` widens it the same way from a named buffer,
    # the only way to reach a copy whose origin was unnamed.
    #
    # The scope comes from the window the command was typed in, before any
    # focus change. A `:recover` issued in the viewer itself means "refresh".
    let fromRecoveryViewer =
      e.activeWindow.viewerEntry.isSome and
      e.activeWindow.viewerEntry.get.kind == mskRecoveryManager
    # The tab, not the view, as for `:backup`.
    let source = e.commandTab()
    var sourceFilePath = ""
    if not r.allRecovery and not fromRecoveryViewer and source.fullPath.isSome:
      sourceFilePath = $source.fullPath.get
    if e.focusExistingViewerWindow(mskRecoveryManager):
      # Re-scope, not just focus: focusing alone would make `:recover!` a
      # no-op, leaving the unnamed copies it exists to reach unreachable.
      let win = e.activeWindow
      let rescope = r.allRecovery or not fromRecoveryViewer
      if win.modeState.kind == mskRecoveryManager:
        # Without a re-scope, re-read under the scope it already has: another
        # editor may have discarded a session since the list was built.
        let shown = win.modeState.recoveryManager.sourceFilePath
        let scope = if rescope: sourceFilePath else: shown
        let openState =
          initRecoveryManagerState(e.freshRecoveryIndex(), scope, e.buffers)
        win.modeState = ModeState(kind: mskRecoveryManager, recoveryManager: openState)
        let view = openState.createRecoveryManagerTextBuffer()
        if scope == shown:
          discard win.redrawRows(view)
        else:
          # Another file's copies: another listing.
          win.switchListing(view)
        win.cursor.line = min(1, win.buffer.len - 1)
        win.cursor.column = 0
      return true
    let rcState =
      initRecoveryManagerState(e.freshRecoveryIndex(), sourceFilePath, e.buffers)
    let enterResult = e.enterViewerMode(
      mskRecoveryManager,
      ModeState(kind: mskRecoveryManager, recoveryManager: rcState),
      rcState.createRecoveryManagerTextBuffer(),
      vpVSplit,
    )
    if enterResult.isErr:
      e.state.failCommand("Failed to open recovery manager: " & enterResult.error)
    return true
  of hrEnterTerminal:
    # Capture previousMode before teardown.
    e.state.previousMode = e.state.mode
    # Drain viewers so the terminal takeover leaves no dangling viewer state.
    while e.activeWindow.viewerEntry.isSome:
      e.closeLiveViewer(veMakeWay)
    e.enterTerminalInActiveWindow(r.enterTerminalCommand)
    return true
  else:
    return true # Not a viewer kind; caller misrouted (defensive)
