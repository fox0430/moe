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

## Entry/exit for the read-only listing modes (Filer, BufferManager,
## BookmarkManager, References, DocumentSymbol, CallHierarchy, Help, LogViewer,
## BackupManager, RecoveryManager, Debug, Config, RecentFile). Entry records
## placement, the covered mode and the displaced cursor/viewport in
## `EditorWindow.viewerEntry`; exit replays it.
##
## Not covered: Terminal (owned by `Editor.terminalStates`), FileTree (toggled
## sidebar) and DiffViewer (opened over the backup manager, which it holds in
## its own variant).

import std/options

import pkg/results

import
  types/editor_types,
  editor_window,
  editor_window_state,
  editor_window_tab,
  editor_mode,
  editor_config_reload,
  buffer,
  window_manager

proc keepsSession*(e: Editor, win: EditorWindow): bool =
  ## Whether `win` keeps the session going. Help does not unless the active
  ## window shows Help too, as help windows in Vim's only_one_window(). Nor
  ## does the FileTree sidebar, unlike netrw in Vim: a moe choice. Other
  ## viewers do, as quickfix windows do in Vim. The active window always
  ## counts.
  if win == e.activeWindow:
    return true
  let inHelp = e.activeWindow.modeState.kind == mskHelp
  not (win.isSidebar or (win.modeState.kind == mskHelp and not inHelp))

proc isLastSessionWindow*(e: Editor): bool =
  ## Whether closing the active window ends the session, as Vim's
  ## only_one_window: never while another tab page stands
  ## (`otherTabPageStays`). See `keepsSession`.
  if e.otherTabPageStays:
    return false
  var count = 0
  for win in e.windowManager.windows:
    if e.keepsSession(win):
      inc count
  count <= 1

proc sidebarTab*(e: Editor): Option[TextBuffer] =
  ## The tab the FileTree sidebar serves: that of the window `leaveSidebar`
  ## goes to, or what one opened beside a lone sidebar shows.
  let target = e.sidebarTarget()
  if target >= 0:
    return some(e.tabBuffer(e.windowManager.windows[target]))
  e.tabBesideLoneSidebar()

proc commandTab*(e: Editor): TextBuffer =
  ## The tab a command typed in the active window is about. The FileTree
  ## sidebar has none; from it, the tab it serves.
  let win = e.activeWindow
  if not win.isSidebar:
    return e.tabBuffer(win)
  e.sidebarTab().get(e.tabBuffer(win))

proc leaveSidebar*(e: Editor): Result[bool, string] =
  ## A viewer covers a tab, which the FileTree sidebar does not have. From the
  ## sidebar, move to the window it opens files in, or open one beside it when
  ## it is alone; true when it opened one. No-op elsewhere.
  if not e.activeWindow.isSidebar:
    return ok(false)
  let target = e.sidebarTarget()
  if target >= 0:
    e.windowManager.activateWindow(target)
    e.syncActiveWindow()
    return ok(false)
  let tab = e.tabBesideLoneSidebar()
  if tab.isNone:
    return err("no buffer to open a window on")
  ?e.openWindowBesideSidebar(tab.get)
  ok(true)

proc restoreSidebarFocus*(e: Editor, side, previous: EditorWindow) =
  ## Return focus to the sidebar after a failed command, and `previous` as the
  ## window `<C-w>p` goes to, so the failure does not strand the cursor in the
  ## target window.
  for i, win in e.windowManager.windows:
    if win == side:
      e.windowManager.activateWindow(i)
      e.windowManager.previousWindow = previous
      e.syncActiveWindow()
      return

proc roomForSplit(e: Editor, placement: ViewerPlacement): Result[(), string] =
  ## E36 unless the active window has room for a `placement` split.
  case placement
  of vpVSplit:
    e.roomForVsplit()
  of vpHSplit:
    e.roomForHsplit()
  of vpInPlace:
    ok(())

proc resetViewerViewport(win: EditorWindow) =
  win.cursor = BufferPosition(line: 0, column: 0)
  win.viewport.resetViewportTop()
  win.viewport.leftCell = 0

proc restoreViewerPosition(e: Editor, win: EditorWindow, entry: ViewerEntry) =
  ## Clamped for the resumed mode since the buffer may have shrunk (external
  ## reload, `:e!` from inside the viewer).
  let origin = e.viewerOrigin(entry, win.buffer, e.state.mode)
  win.cursor = origin.cursor
  win.viewport.restoreViewportTop(origin.topLine, entry.originTopWrapOffset)
  win.viewport.leftCell = entry.originLeftCell

proc resumeCoveredMode(
    e: Editor, win: EditorWindow, entry: ViewerEntry, textMode: Option[EditorMode]
) =
  ## Put back the (mode, modeState) the viewer covered, the view they show, then
  ## its position. Once the tab has moved (`:bd`, the shell exiting) nothing is
  ## left to put back, so derive from the new tab instead.
  if win.tabBufferId != entry.returnTab:
    win.modeState = ModeState(kind: mskNone)
    e.setMode(EditorMode.Normal)
    # Placed before the mode: it reads the tab, not the view.
    e.placeInTab(win, e.tabBuffer(win))
    e.deriveTabMode(win)
    e.syncTabView(win)
    e.landTyping()
    e.centerCursorLine(win)
    return

  win.modeState = entry.returnState
  e.setMode(
    if textMode.isSome and entry.returnState.kind == mskNone:
      textMode.get
    else:
      entry.returnMode
  )
  e.syncTabView(win)
  # Before the position, which rests past the end of the line in Insert.
  e.landTyping()
  # A session that left the job, or went back to it, under the viewer placed
  # the window as it does every window on it.
  if not entry.sessionLeftCovered:
    e.restoreViewerPosition(win, entry)

type ViewerExit* = enum
  ## Why a viewer goes.
  veQuit ## The user closes it. Alone in its tab page, a split closes that too.
  veMakeWay
    ## Something else is about to be shown in this tab page: a split alone in
    ## it keeps its window.

proc undoViewer(
    e: Editor,
    win: EditorWindow,
    entry: ViewerEntry,
    textMode: Option[EditorMode],
    exit: ViewerExit,
) =
  ## Shared exit once the entry is taken. A split placement closes the window it
  ## opened unless it is the last one (`exit` says of what); the covered mode
  ## resumes only if the window survived — a closed split leaves a neighbour
  ## that was never in the viewer mode.
  # An edit a mapping made has had no key loop to apply it yet.
  e.applyPendingConfigEdit(win)
  # The window's state is the viewer's while its entry is live, the DiffViewer
  # opened over it included.
  win.dropModeState()
  let othersStay =
    case exit
    of veQuit:
      e.othersStand(win)
    of veMakeWay:
      e.windowManager.standsWithout(win)
  if entry.placement != vpInPlace and othersStay:
    discard e.closeWindow()
  if e.activeWindow == win:
    e.resumeCoveredMode(win, entry, textMode)
    # The view is the tab's again.
    e.syncActiveWindow()

proc closeLiveViewer*(e: Editor, exit = veQuit) =
  ## Tear down whichever viewer is live in the active window (no-op if none)
  ## and resume what it covered. A split placement closes the active window, so
  ## callers must re-read `Editor.activeWindow` afterwards.
  let win = e.activeWindow
  let entry = win.takeViewerEntry()
  if entry.isSome:
    e.undoViewer(win, entry.get, none(EditorMode), exit)

proc enterViewerMode*(
    e: Editor,
    kind: ModeStateKind,
    modeState: ModeState,
    buffer: TextBuffer,
    placement: ViewerPlacement,
): Result[void, string] =
  ## Show `buffer` as the listing of `kind` over the active window's tab, snapshotting
  ## the displaced cursor. A split placement first opens a window on the same
  ## tab, as `:split` does, and covers that one. The listing is never registered
  ## as a buffer. Opening it is a jump, as `:e` in place and `:split file` in a
  ## split. Re-entering the same viewer (CallHierarchy incoming/outgoing) keeps
  ## the original snapshot; a *different* in-place viewer is torn down first.
  ## From the FileTree sidebar, it goes to a main window (`leaveSidebar`).
  ## Fails only when no window can be made for it.
  var placement = placement
  let
    side = e.activeWindow
    previous = e.windowManager.previousWindow
  if ?e.leaveSidebar():
    # That window is new already: cover it rather than split it again.
    placement = vpInPlace
  # Refused before anything changes, the focus back on the sidebar.
  let room = e.roomForSplit(placement)
  if room.isErr:
    e.restoreSidebarFocus(side, previous)
    return err(room.error)
  # A viewer replaces what the window shows, so Visual ends as on `:b`.
  e.state.settleLeftWindow(e.activeWindow)
  let originMode = e.state.mode
  var reentering = false
  if placement == vpInPlace:
    # Peel any foreign viewer off the active window first. A split-placed
    # teardown may shift focus to a survivor also running a viewer, so loop.
    while true:
      let active = e.activeWindow
      if active.viewerEntry.isNone:
        break
      if active.viewerEntry.get.kind == kind and active.modeState.kind == kind:
        reentering = true
        break
      e.closeLiveViewer(veMakeWay)
  else:
    let origin = e.activeWindow
    let here = origin.jumpHere
    let splitResult =
      if placement == vpVSplit:
        e.vsplit()
      else:
        e.hsplit()
    if splitResult.isErr:
      return err(splitResult.error)
    e.markSplitJump(origin, here)

  let win = e.activeWindow
  # A viewer cannot take typing: Insert or Replace waits in the editor for a
  # window that can, so the viewer never returns to it.
  e.parkTyping()
  if not reentering:
    if placement == vpInPlace:
      # Showing the listing in the window is a jump, as `:e` of another buffer
      # (`:Explore`, say).
      win.jumps.addJump(win.jumpHere)
    win.viewerEntry = some(
      ViewerEntry(
        kind: kind,
        placement: placement,
        returnMode: win.mode,
        returnState: win.modeState,
        returnTab: win.tabBufferId,
        originCursor: win.cursor,
        originTopLine: win.viewport.topLine,
        originTopWrapOffset: win.viewport.topWrapOffset,
        originLeftCell: win.viewport.leftCell,
        listing: buffer.id,
      )
    )
  # A split starts in its tab's mode; what the user left is the origin's.
  e.state.previousMode =
    if placement == vpInPlace: win.viewerEntry.get.returnMode else: originMode
  if reentering:
    # Opened again over itself, with what it lists now: Vim would load another
    # buffer, as `:help` from a help window does.
    win.switchListing(buffer)
  else:
    win.setView(buffer)
  win.resetViewerViewport()
  win.modeState = modeState
  e.setMode(kind.viewerMode)
  e.syncActiveWindow()
  ok()

proc splitCopy[T: ref](x: T): T =
  if x != nil:
    new(result)
    result[] = x[]

proc splitCopy(s: ModeState): ModeState =
  ## Another window's own copy of a viewer's state: Vim gives each window on a
  ## buffer its own cursor.
  case s.kind
  of mskFiler:
    ModeState(kind: mskFiler, filer: s.filer.splitCopy)
  of mskLogViewer:
    ModeState(kind: mskLogViewer, logViewer: s.logViewer.splitCopy)
  of mskHelp:
    ModeState(kind: mskHelp, help: s.help.splitCopy)
  of mskBufferManager:
    ModeState(kind: mskBufferManager, bufferManager: s.bufferManager.splitCopy)
  of mskBookmarkManager:
    ModeState(kind: mskBookmarkManager, bookmarkManager: s.bookmarkManager.splitCopy)
  of mskBackupManager:
    ModeState(kind: mskBackupManager, backupManager: s.backupManager.splitCopy)
  of mskRecoveryManager:
    ModeState(kind: mskRecoveryManager, recoveryManager: s.recoveryManager.splitCopy)
  of mskDiffViewer:
    ModeState(
      kind: mskDiffViewer,
      diffViewer: s.diffViewer.splitCopy,
      diffReturn: s.diffReturn.splitCopy,
      diffReturnCursor: s.diffReturnCursor,
    )
  of mskConfig:
    ModeState(kind: mskConfig, config: s.config.splitCopy)
  of mskReferences:
    ModeState(kind: mskReferences, references: s.references.splitCopy)
  of mskDocumentSymbol:
    ModeState(kind: mskDocumentSymbol, documentSymbol: s.documentSymbol.splitCopy)
  of mskCallHierarchy:
    ModeState(kind: mskCallHierarchy, callHierarchy: s.callHierarchy.splitCopy)
  of mskRecentFile:
    ModeState(kind: mskRecentFile, recentFile: s.recentFile.splitCopy)
  of mskNone, mskFileTree, mskDebug, mskTerminal:
    # Not a viewer's state, or nothing of its own.
    s

proc splitViewer*(e: Editor, placement: ViewerPlacement): Result[void, string] =
  ## `:split` / `:vsplit` in a viewer window: show the same viewer in a split
  ## too, as Vim shows the window's buffer in both. The copy keeps its own
  ## selection and position, and closing it closes the split.
  let win = e.activeWindow
  if win.viewerEntry.isNone:
    return err("No viewer in the active window")
  # A refused split keeps the selection.
  discard ?e.roomForSplit(placement)
  # The copy shows the listing, not a selection on it.
  win.dropSelection()
  let
    kind = win.viewerEntry.get.kind
    state = win.modeState.splitCopy
    cursor = win.cursor
    topLine = win.viewport.topLine
    topWrapOffset = win.viewport.topWrapOffset
    leftCell = win.viewport.leftCell
    cursorLeftBehind = win.viewport.cursorLeftBehind
    # Its own, as its state is: each is redrawn from the state of its window.
    listing = win.buffer.copyListing
  ?e.enterViewerMode(kind, state, listing, placement)
  let copy = e.activeWindow
  # With the jumps into the listing, as Vim's win_init copies the jump list.
  copy.jumps = win.jumps
  copy.jumps.retargetJumps(win.viewerEntry.get.listing, listing.id)
  copy.cursor = cursor
  copy.viewport.restoreViewportTop(topLine, topWrapOffset)
  copy.viewport.leftCell = leftCell
  copy.viewport.cursorLeftBehind = cursorLeftBehind
  e.syncActiveWindow()
  ok()

proc focusExistingViewerWindow*(e: Editor, kind: ModeStateKind): bool =
  ## Activate an already-open viewer window of `kind`; false when none exists.
  ## Used by split viewers to focus instead of stacking a duplicate.
  for i, win in e.windowManager.windows:
    if win.viewerEntry.isSome and win.viewerEntry.get.kind == kind:
      e.windowManager.activateWindow(i)
      e.syncActiveWindow()
      return true
  false

proc tearDownViewer(
    e: Editor, kind: ModeStateKind, textMode: Option[EditorMode], exit: ViewerExit
): Option[ViewerEntry] =
  ## Shared exit. The record is taken only when it is of `kind` so an
  ## unrelated caller cannot consume it (no mode switch either in that case).
  let win = e.activeWindow
  result = win.takeViewerEntry(kind)
  if result.isNone:
    # The state is another viewer's while its entry is live.
    if win.viewerEntry.isNone:
      win.clearModeState(kind)
    return
  e.undoViewer(win, result.get, textMode, exit)

proc leaveViewerMode*(e: Editor, kind: ModeStateKind) =
  ## Quit the viewer, resuming what it covered.
  discard e.tearDownViewer(kind, none(EditorMode), veQuit)

proc leaveViewerModeForJump*(e: Editor, kind: ModeStateKind): Option[ViewerEntry] =
  ## Exit before a jump: a text mode lands in Normal, or goes on in the typing
  ## that waits or forced Insert (`landTyping`). The origin position is restored
  ## so the jump list anchors there. Returns the entry, none when no viewer
  ## of `kind` was open.
  e.tearDownViewer(kind, some(EditorMode.Normal), veMakeWay)

proc leaveLiveViewerForJump*(e: Editor) =
  ## `leaveViewerModeForJump` for whichever viewer is live, the DiffViewer over
  ## its backup manager included. A no-op with none.
  let win = e.activeWindow
  if win.viewerEntry.isSome:
    discard e.leaveViewerModeForJump(win.viewerEntry.get.kind)
