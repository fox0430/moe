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
import
  ../[
    backup, backup_manager, diff_viewer, recent_file_mode, recovery_index,
    recovery_manager, unicode_utils,
  ]

import backup_ops, editor_ops, handler_result, recovery_ops

proc freshRecoveryIndex(e: Editor): RecoveryIndex =
  ## The editor's index, re-read: opening the list is where the user asks what
  ## is there now, and another editor may have preserved or discarded since.
  if e.recovery.isNone:
    return newRecoveryIndex("")
  result = e.recovery.get
  result.refresh()

proc staysInListing(e: Editor, kind: ModeStateKind): bool =
  ## Whether the active window shows the listing `kind` already, to be left as it
  ## is. Any selection in it ends.
  let win = e.activeWindow
  result =
    win.viewerEntry.isSome and win.viewerEntry.get.kind == kind and
    win.modeState.kind == kind
  if result:
    win.dropSelection()

proc goToListing(e: Editor, kind: ModeStateKind, name: string): bool =
  ## Go from the sidebar to the window the listing `kind`, `name` to the user,
  ## opens in. True when there is nothing to open: that window shows it already,
  ## or there is none, which is reported.
  let routed = e.leaveSidebar()
  if routed.isErr:
    e.state.failCommand("Failed to open " & name & ": " & routed.error)
    return true
  e.staysInListing(kind)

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
  of hrRecentFileOpenFile:
    let
      path = r.recentFilePath
      shown = sanitizeForDisplay(path)
    if not fileExists(path):
      logError("handler", "File not found: " & path)
      e.state.failCommand("File not found: " & shown)
      return true
    discard e.leaveViewerModeForJump(mskRecentFile)
    # Into the window now active.
    let opened = e.editFile(path)
    if opened.isErr:
      logError("handler", "Failed to open file: " & opened.error)
      e.state.failCommand("Error: " & opened.error)
    else:
      e.state.statusMessage = "Opened: " & shown
    return true
  of hrDiffViewerQuit:
    # Resume the backup manager the diff came from, on the row it was opened on.
    let activeWin = e.activeWindow
    if activeWin.modeState.kind != mskDiffViewer:
      return true
    let
      bkState = activeWin.modeState.diffReturn
      cursor = activeWin.modeState.diffReturnCursor
    activeWin.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)
    activeWin.switchListing(bkState.createBackupManagerTextBuffer())
    # Reset to the top so a stale off-screen viewport can't survive the swap.
    activeWin.cursor = cursor
    activeWin.viewport.resetViewportTop()
    activeWin.viewport.leftCell = 0
    e.syncActiveWindow()
    return true
  of hrDiffViewerToggleView, hrDiffViewerToggleWord:
    let activeWin = e.activeWindow
    if activeWin.modeState.kind == mskDiffViewer:
      let dvState = activeWin.modeState.diffViewer
      if r.kind == hrDiffViewerToggleView:
        dvState.toggleViewMode()
      else:
        dvState.toggleWordHighlight()
      # Size by the text area (gutters excluded) so the right column is not
      # clipped.
      let textWidth = e.diffViewerTextWidth(activeWin, dvState)
      e.showDiffView(activeWin, dvState, textWidth)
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
  of hrEnterFiler, hrShowFiler:
    proc startPath(tab: TextBuffer): string =
      if r.enterFilerPath.isSome:
        r.enterFilerPath.get
      elif tab.fullPath.isSome:
        parentDir($tab.fullPath.get)
      else:
        currentDir()

    # Left as it is, it needs no directory.
    if r.kind == hrShowFiler and e.staysInListing(mskFiler):
      return true
    # Refused before the focus moves or a viewer closes.
    if not e.checkDirKnown(startPath(e.commandTab())):
      return true
    # Resolve startPath in the window the filer will cover, not the sidebar.
    let routed = e.leaveSidebar()
    if routed.isErr:
      e.state.failCommand("Failed to open filer: " & routed.error)
      return true
    # The window the sidebar gave the focus to may show it too.
    if r.kind == hrShowFiler and e.staysInListing(mskFiler):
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
    let state = newRecentFileModeState()
    var opened = state.loadRecentFiles()
    if opened.isOk:
      opened = e.enterViewerMode(
        mskRecentFile,
        ModeState(kind: mskRecentFile, recentFile: state),
        state.createRecentFileTextBuffer(),
        vpVSplit,
      )
    if opened.isErr:
      logError("handler", "Failed to open the recent files: " & opened.error)
      e.state.failCommand("Error: " & opened.error)
    else:
      # The list shows nothing when it is empty.
      e.state.statusMessage = if state.items.len == 0: "No recent files" else: ""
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
    if e.goToListing(mskBufferManager, "buffer manager"):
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
    if e.goToListing(mskBookmarkManager, "bookmark manager"):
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
    return true
  of hrEnterBackupManager:
    if e.focusExistingViewerWindow(mskBackupManager):
      e.refreshBackups()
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
    else:
      e.tellNoBackups()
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
          e.redrawListing(win, view)
        else:
          # Another file's copies: another listing.
          e.showOtherListing(win, view, BufferPosition(line: 0, column: 0))
          win.viewport.resetViewportTop()
          win.viewport.leftCell = 0
        e.tellRecoveryList()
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
    else:
      e.tellRecoveryList()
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
