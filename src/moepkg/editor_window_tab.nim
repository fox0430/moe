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
#  GNU General Public License for more details.                                 #
#                                                                              #
#  You should have received a copy of the GNU General Public License           #
#  along with this program.  If not, see <https://www.gnu.org/licenses/>.      #
#                                                                              #
#[############################################################################]#

## What a window's tab makes it show and how it moves between tabs.
##
## `moveWindowToTab` is the single procedure that repoints a window at another
## tab and rebuilds the mode state the old tab owned. `deriveTabMode` rebuilds
## only the mode, for a window whose tab is already in place: a new split, or a
## viewer resuming after its tab moved underneath it. `syncTabView` derives what
## the window then shows. A window comes back to the line it left a tab on.

import std/[algorithm, options, sequtils, tables]

import pkg/results

import
  types/editor_types,
  editor_mode,
  editor_window_layout,
  editor_window_state,
  logger,
  modes,
  visible_rows

from config_mode import endKeyInput, isEditing

when not defined(moe.embedded):
  import commands

when not defined(moe.embedded):
  proc syncTerminalView*(e: Editor, win: EditorWindow) =
    ## What a Terminal window shows and its mode, derived from the session's
    ## sub-mode. The only place that decides them, so they cannot drift apart.
    if win.modeState.kind != mskTerminal:
      return
    let text = e.tabBuffer(win)
    # While the job runs the view is only for the status line and the tab
    # line: `renderTerminal` draws the grid.
    win.setView(text)
    case win.modeState.terminalSubMode
    of tsmNormal:
      if win.mode == EditorMode.Terminal:
        # The session left the job under this window: start at the end of its
        # text, where the job's screen was.
        win.setMode(EditorMode.Normal)
        win.cursor = BufferPosition(line: max(0, text.len - 1), column: 0)
        win.viewport.resetViewportTop(max(0, text.len - win.viewport.height))
        win.viewport.leftCell = 0
    of tsmInput:
      # A Visual area left is saved in the text.
      if win.mode != EditorMode.Terminal:
        win.setMode(EditorMode.Terminal)
        win.cursor = BufferPosition(line: 0, column: 0)
        win.viewport.resetViewportTop()
        win.viewport.leftCell = 0
    if win == e.activeWindow:
      e.motionController.bindToWindow(win)

  proc syncTerminalWindows*(e: Editor, session: TerminalState) =
    ## Follow a sub-mode change of `session` in every window that shows it.
    ## Covered ones follow when their viewer ends.
    for win in e.allWindows:
      if win.modeState.kind == mskTerminal and win.modeState.terminal == session:
        e.syncTerminalView(win)

proc syncTabView*(e: Editor, win: EditorWindow) =
  ## Show what `win`'s tab and `modeState` make it show when no viewer covers
  ## it: a Terminal's view, or else the tab's buffer. A viewer resumes through
  ## this rather than keeping what it covered.
  if win.modeState.kind == mskTerminal:
    when defined(moe.embedded):
      win.setView(e.tabBuffer(win))
    else:
      e.syncTerminalView(win)
  else:
    win.setView(e.tabBuffer(win))

proc applyTabMode(e: Editor, win: EditorWindow, tabId: BufferId) =
  when not defined(moe.embedded):
    let session = e.terminalStates.getOrDefault(tabId)
    if session != nil:
      # The sub-mode is the session's: arriving in Terminal-Normal browses
      # its text from where `placeInTab` put the cursor.
      if win.modeState.kind != mskTerminal or win.modeState.terminal != session:
        win.modeState = ModeState(kind: mskTerminal, terminal: session)
      win.mode = if win.isBrowsingTerminal: EditorMode.Normal else: EditorMode.Terminal
      e.syncTerminalView(win)
      return
  if win.modeState.kind == mskTerminal:
    win.modeState = ModeState(kind: mskNone)
    win.mode = EditorMode.Normal

proc deriveTabMode*(e: Editor, win: EditorWindow) =
  ## Terminal exactly when the tab is a session. Call only when no viewer
  ## holds the window.
  e.applyTabMode(win, win.tabBufferId)

type WindowView* = enum
  ## What a window is currently drawing, in terms of the tab it belongs to.
  ## Naming each case makes a new view kind an exhaustiveness question
  ## instead of a silent extra branch.
  wvTabView ## The tab's own content: a text buffer, or a live terminal grid.
  wvTabSnapshot ## The tab's terminal scrollback as it was on entering Terminal-Normal.
  wvViewer ## A viewer's listing covering the tab's view.
  wvForeignMode ## A mode's own state with no viewer entry: the FileTree sidebar.

proc windowViewOf(e: Editor, win: EditorWindow): WindowView =
  ## Derive what `win` draws, from `viewerEntry`, `modeState` and
  ## `terminalStates`. The only place that reads those fields together.
  if win.viewerEntry.isSome:
    return wvViewer
  when defined(moe.embedded):
    if win.modeState.kind == mskNone: wvTabView else: wvForeignMode
  else:
    if e.terminalStates.hasKey(win.tabBufferId):
      if win.modeState.kind != mskTerminal:
        wvForeignMode
      elif win.modeState.terminalSubMode == tsmNormal:
        wvTabSnapshot
      else:
        wvTabView
    elif win.modeState.kind == mskNone:
      wvTabView
    else:
      wvForeignMode

proc isShowingTab*(e: Editor, win: EditorWindow, tabId: BufferId): bool =
  ## True when `win` already presents `tabId` itself, so a tab switch would
  ## only discard its position. The shared "already there" predicate for
  ## `moveWindowToTab` and the :b/:bfirst/:blast guards.
  if win.tabBufferId != tabId:
    return false
  case e.windowViewOf(win)
  of wvTabView, wvTabSnapshot: true
  of wvViewer, wvForeignMode: false

proc holds*(e: Editor, win: EditorWindow, buf: TextBuffer): bool =
  ## Whether `win` holds `buf` as a Vim window holds its buffer, for what a
  ## close loses: it draws it, or `buf` is the tab an in-place viewer covers
  ## and gives back. That is the tab now, not the one the viewer opened over,
  ## which `:bd` may have moved it from. A split viewer only copied its
  ## origin's tab, and the FileTree sidebar has none.
  if win.buffer == buf:
    return true
  if win.tabBufferId != buf.id:
    return false
  case e.windowViewOf(win)
  of wvTabView, wvTabSnapshot:
    true
  of wvViewer:
    win.viewerEntry.get.placement == vpInPlace
  of wvForeignMode:
    false

proc holderCount*(e: Editor, buf: TextBuffer): int =
  ## How many windows hold `buf`. See `holds`.
  for win in e.allWindows:
    if e.holds(win, buf):
      inc result

proc heldBuffers*(e: Editor, win: EditorWindow): seq[TextBuffer] =
  ## The buffers `win` holds: what it draws, and the tab an in-place viewer
  ## covers. See `holds`.
  result.add win.buffer
  let tab = e.bufferById(win.tabBufferId)
  if tab.isSome and tab.get != win.buffer and e.holds(win, tab.get):
    result.add tab.get

proc listedBuffers*(e: Editor): seq[TextBuffer] =
  ## Every buffer of the list, by buffer number: what `:bnext` walks and the
  ## tab line shows.
  result = e.buffers
  result.sort(
    proc(x, y: TextBuffer): int =
      cmp(x.id.int, y.id.int)
  )

proc checkTabSwitch*(win: EditorWindow): Result[void, string] =
  ## Whether `win` may show another tab. The FileTree sidebar keeps its
  ## listing, as Vim's 'winfixbuf' window keeps its buffer. Commands check it
  ## before they load or create what they would show.
  if win.isSidebar:
    return err("E1513: Cannot switch buffer in the file tree")
  ok()

type TabMove* = enum
  ## How `moveWindowToTab` ended.
  tabMoved ## The window now shows the tab.
  tabAlreadyShown ## It already did; nothing changed.
  tabSwitchRefused ## The window keeps its own tab; nothing changed.

proc cursorInTab(
    win: EditorWindow, covered: Option[ViewerEntry]
): Option[BufferPosition] =
  ## Where `win` stands in its tab. `covered` is the viewer over that tab, if
  ## any. Other views hold no position of the tab, nor does a viewer's own
  ## split: it only copied the window it split from. Over a running job, the
  ## line Vim keeps its cursor on.
  if covered.isSome and covered.get.returnTab == win.tabBufferId and
      covered.get.placement == vpInPlace:
    when not defined(moe.embedded):
      let state = covered.get.returnState
      if state.kind == mskTerminal and covered.get.returnMode == EditorMode.Terminal:
        return some(BufferPosition(line: state.terminal.jobLine))
    return some(covered.get.originCursor)
  if win.buffer.id != win.tabBufferId:
    return none(BufferPosition)
  when not defined(moe.embedded):
    if win.modeState.kind == mskTerminal and not win.isBrowsingTerminal:
      return some(BufferPosition(line: win.modeState.terminal.jobLine))
  some(win.cursor)

proc viewInTab(win: EditorWindow, covered: Option[ViewerEntry]): ViewState =
  ## What `win` shows of its tab, where `cursorInTab` finds it standing there.
  if covered.isSome:
    let entry = covered.get
    (entry.originTopLine, entry.originTopWrapOffset, entry.originLeftCell)
  else:
    win.viewport.viewState

proc leaveTabLine(e: Editor, win: EditorWindow, covered: Option[ViewerEntry]) =
  ## Remember where `win` stands in its tab. A deleted tab has no line left to
  ## come back to.
  if e.bufferIndexById(win.tabBufferId) < 0:
    return
  let spot = win.cursorInTab(covered)
  if spot.isNone:
    return
  let tab = win.tabBufferId
  e.state.tabLines.keepItIf(not (it.window == win and it.bufferId == tab))
  e.state.tabLines.insert(
    TabLine(
      window: win,
      bufferId: tab,
      line: spot.get.line,
      column: spot.get.column,
      view: some(win.viewInTab(covered)),
      detached: covered.isNone and win.viewport.detachedFromCursor,
    ),
    0,
  )

proc lastCursorIn*(e: Editor, buf: TextBuffer): Option[BufferPosition] =
  ## Where the cursor stands in `buf`: in the nearest window on it (see
  ## `allWindows`), else where a window last left it. None if never shown.
  for win in e.allWindows:
    if win.tabBufferId == buf.id:
      result = win.cursorInTab(win.viewerEntry)
      if result.isSome:
        return
  for spot in e.state.tabLines:
    if spot.bufferId == buf.id:
      return some(BufferPosition(line: spot.line, column: spot.column))

proc keptInside*(position: BufferPosition, buf: TextBuffer): BufferPosition =
  ## `position` moved to the nearest place `buf` has.
  result.line = clamp(position.line, 0, max(0, buf.len - 1))
  if result.line < buf.len:
    result.column = clamp(position.column, 0, max(0, buf.getLineLen(result.line) - 1))

proc isTerminalBuffer*(e: Editor, id: BufferId): bool =
  ## Whether `id` names a live Terminal session rather than editable text.
  ## Its buffer is empty or holds the text last refreshed for Terminal-Normal,
  ## so the session table is the only record.
  when defined(moe.embedded):
    false
  else:
    id in e.terminalStates

proc lastLeftIn*(e: Editor, win: EditorWindow, terminal: bool): Option[BufferId] =
  ## The tab `win` left last among the Terminal sessions or among the others.
  for id in win.leftTabs:
    if e.bufferIndexById(id) >= 0 and e.isTerminalBuffer(id) == terminal:
      return some(id)

proc inheritLeftTabs*(e: Editor, win, origin: EditorWindow) =
  ## Start `win`, split off `origin`, with the files `origin` shows and left.
  win.leftTabs = (@[origin.tabBufferId] & origin.leftTabs).deduplicate().filterIt(
      e.bufferIndexById(it) >= 0 and not e.isTerminalBuffer(it)
    )

proc tabLineFor(e: Editor, win: EditorWindow, buf: TextBuffer): Option[TabLine] =
  ## Where `win` left `buf`, else where any window last did (Vim's find_wininfo).
  for spot in e.state.tabLines:
    if spot.bufferId == buf.id:
      if spot.window == win:
        return some(spot)
      if result.isNone:
        result = some(spot)

proc noteUse(e: Editor, buf: TextBuffer) =
  ## Make `buf` the most recently used.
  inc e.bufferUse.clock
  e.bufferUse.shown[buf.id] = e.bufferUse.clock

proc freshPosition*(e: Editor, buf: TextBuffer): BufferPosition =
  ## Where a window starts in `buf` with no line to come back to: the top, or
  ## in a session's Terminal-Normal the end of its text, where the job's
  ## screen was, as Ctrl-\ Ctrl-n does.
  when not defined(moe.embedded):
    let session = e.terminalStates.getOrDefault(buf.id)
    if session != nil and session.inTerminalNormal:
      return BufferPosition(line: max(0, buf.len - 1), column: 0)
  BufferPosition(line: 0, column: 0)

proc sessionLeftCovered*(entry: ViewerEntry): bool =
  ## Whether the session `entry`'s viewer covers left the job, or went back
  ## to it, since the viewer took the window: its position is from the other.
  when defined(moe.embedded):
    false
  else:
    entry.returnState.kind == mskTerminal and
      (entry.returnMode == EditorMode.Terminal) ==
      entry.returnState.terminal.inTerminalNormal

proc placeCursorInTab*(e: Editor, win: EditorWindow, buf: TextBuffer) =
  ## Put `win`'s cursor where it left `buf`'s tab. The column does not come
  ## back, as with Vim's 'startofline', unless the file was just read: the
  ## first window takes that position, and no other does.
  let spot = e.tabLineFor(win, buf)
  var position = e.freshPosition(buf)
  when not defined(moe.embedded):
    # Over a running job the cursor is the job's: the line left there comes
    # back on entering Terminal-Normal.
    let session = e.terminalStates.getOrDefault(buf.id)
    if session != nil and not session.inTerminalNormal:
      win.cursor = BufferPosition(line: 0, column: 0)
      win.viewport.resetViewportTop()
      win.viewport.leftCell = 0
      return
  if spot.isSome:
    position = BufferPosition(
      line: spot.get.line, column: if spot.get.saved: spot.get.column else: 0
    ).keptInside(buf)
    if spot.get.saved:
      e.state.tabLines.keepItIf(not (it.saved and it.bufferId == buf.id))
  win.cursor = position
  win.viewport.resetViewportTop()
  win.viewport.leftCell = 0

proc placeInTab*(e: Editor, win: EditorWindow, buf: TextBuffer) =
  ## Put `win`, new on `buf`'s tab, where it left the tab. `buf` becomes the
  ## most recently used, as Vim's enter_buffer stamps b_last_used.
  e.noteUse(buf)
  e.placeCursorInTab(win, buf)

proc releaseTabLines*(e: Editor, win: EditorWindow) =
  ## `win` closes: its lines stay for the other windows, as Vim's close_buffer
  ## leaves the buffer's wininfo. They replace older lines of closed windows,
  ## which nothing would read again. Newer ones stay: unlike Vim's win_free,
  ## the session's last position in a file is read from here.
  e.leaveTabLine(win, win.viewerEntry)
  var kept: seq[TabLine]
  var left: seq[BufferId]
  for spot in e.state.tabLines:
    if spot.window == win:
      left.add spot.bufferId
      kept.add TabLine(
        bufferId: spot.bufferId, line: spot.line, column: spot.column, saved: spot.saved
      )
    elif not (spot.window.isNil and spot.bufferId in left):
      kept.add spot
  e.state.tabLines = kept

proc scrollToCursor(e: Editor, win: EditorWindow, centered: bool) =
  initRowLayout(
    win.buffer,
    win.wrapCountCache,
    e.lineWrap,
    e.textAreaWidth(win),
    e.state.tabStop(win.buffer),
  )
    .scrollViewportToCursor(
      win.viewport,
      win.cursor.line,
      win.cursor.column,
      e.textRows(win),
      win.cursorOnTabEnd,
      centered = centered,
    )

proc centerCursorLine*(e: Editor, win: EditorWindow) =
  ## Put the line `win` came back to in the middle of the window, as Vim's
  ## enter_buffer does. A window at the top of its tab stays there.
  if win.cursor.line == 0:
    return
  e.scrollToCursor(win, centered = true)

proc restoreLeftView*(e: Editor, win: EditorWindow) =
  ## Put `win`, just back on its tab, on the column and the view it left there
  ## too, which `moveWindowToTab` does not. Nothing to do on a tab it never left.
  let buf = win.buffer
  for spot in e.state.tabLines:
    if spot.window != win or spot.bufferId != buf.id:
      continue
    # A reload may have left the text shorter.
    if spot.line >= buf.len or spot.view.isNone or spot.view.get.topLine >= buf.len:
      return
    let last = maxCursorColumn(buf.getLineLen(spot.line), win.mode)
    win.cursor =
      BufferPosition(line: spot.line, column: clamp(spot.column, 0, max(0, last)))
    win.viewport.restoreViewState(spot.view.get)
    if spot.detached:
      win.viewport.detachedFromCursor = true
    else:
      e.scrollToCursor(win, centered = false)
    return

proc alternateFor*(e: Editor, win: EditorWindow, tab: BufferId): BufferId =
  ## The alternate buffer once `win`, or a window split off it, shows `tab`. A
  ## tab that was deleted underneath `win` is not one to go back to.
  if tab != win.tabBufferId and e.bufferById(win.tabBufferId).isSome:
    win.tabBufferId
  elif win.alternateBufferId == tab:
    BufferId(0)
  else:
    win.alternateBufferId

proc noteTabLeft(e: Editor, win: EditorWindow, next: BufferId) =
  ## Remember the tab `win` leaves for `next`.
  win.alternateBufferId = e.alternateFor(win, next)
  let left = win.tabBufferId
  if left != next:
    win.leftTabs.keepItIf(it != left and e.bufferIndexById(it) >= 0)
    if e.bufferIndexById(left) >= 0:
      win.leftTabs.insert(left, 0)

proc endConfigEdit*(e: Editor, win: EditorWindow) =
  ## End the keys the Config view of `win` was taking as the window leaves it,
  ## telling of an edit that goes with them.
  if win.modeState.kind != mskConfig:
    return
  if win.modeState.config.isEditing():
    e.state.statusMessage = "Left the Config window; the edit was cancelled"
  win.modeState.config.endKeyInput()

proc moveWindowToTab*(e: Editor, win: EditorWindow, buf: TextBuffer): TabMove =
  ## Move `win` onto `buf`'s tab and rebuild state owned by the old tab
  ## (Insert session, buffer-swap modes, view position, derived mode).
  ##
  ## Callers pass `checkTabSwitch` before they load or create what they would
  ## show, so a refusal here means a caller skipped it.
  if win.checkTabSwitch().isErr:
    logError("editor", "Tab switch reached a window that keeps its tab")
    return tabSwitchRefused
  if e.isShowingTab(win, buf.id):
    return tabAlreadyShown

  let isActiveWindow = win == e.activeWindow
  # Only the state's window holds Insert or Replace. Its session ends, and the
  # mode goes on in the buffer moved to if it can take it.
  let holdsMode = win == e.state.activeWindow
  if holdsMode:
    e.parkTyping()
  # The selection is in the old tab's text; Vim leaves Visual on `:b` too, and
  # saves it for `gv` as setMode does.
  if win.mode.isVisualAllMode:
    win.setMode(EditorMode.Normal)
    win.previousMode = EditorMode.Normal

  e.endConfigEdit(win)
  # Terminal state stays in `e.terminalStates`; never `cleanup()` it here.
  e.leaveTabLine(win, win.takeViewerEntry())
  let wasSpecialMode =
    when defined(moe.embedded):
      win.modeState.kind != mskNone
    else:
      win.modeState.kind != mskNone and win.modeState.kind != mskTerminal
  if wasSpecialMode:
    win.dropModeState()

  e.noteTabLeft(win, buf.id)
  win.setTab(buf)
  e.placeInTab(win, buf)

  e.applyTabMode(win, buf.id)
  if wasSpecialMode and win.mode != EditorMode.Terminal:
    # `clearModeState` leaves `win.mode` alone; reset `win` directly so a
    # background window doesn't stick in a special mode.
    win.mode = EditorMode.Normal
  if holdsMode and isActiveWindow:
    e.landTyping()

  # Re-apply forceInsertMode for the active window only.
  if isActiveWindow:
    e.enforceModePolicy()

  e.centerCursorLine(win)

  tabMoved

proc moveTabUnder*(e: Editor, win: EditorWindow, buf: TextBuffer) =
  ## Move `win` onto `buf`'s tab when its tab goes away. A viewer keeps its view
  ## and resumes onto `buf` when it ends; any other window takes the shared
  ## transition.
  if win.viewerEntry.isSome:
    e.noteTabLeft(win, buf.id)
    win.retabTo(buf)
  else:
    discard e.moveWindowToTab(win, buf)
