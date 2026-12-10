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
  render_utils,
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
    case win.modeState.terminalSubMode
    of tsmNormal:
      let snapshot = win.modeState.terminal.lastSnapshot
      let wasLive = win.mode == EditorMode.Terminal
      win.setView(snapshot)
      if wasLive:
        # The session left the job under this window: start at the end of the
        # copy, where the job's screen was.
        win.setMode(EditorMode.Normal)
        win.cursor = BufferPosition(line: max(0, snapshot.len - 1), column: 0)
        win.viewport.resetViewportTop(max(0, snapshot.len - win.viewport.height))
        win.viewport.leftCell = 0
    of tsmInput:
      # Left on the copy: a Visual area there is saved in it.
      if win.mode != EditorMode.Terminal:
        win.setMode(EditorMode.Terminal)
        win.cursor = BufferPosition(line: 0, column: 0)
        win.viewport.resetViewportTop()
        win.viewport.leftCell = 0
      # View is only for the status line/tab list; `renderTerminal` draws the grid.
      win.setView(e.tabBuffer(win))
    if win == e.activeWindow:
      e.motionController.bindToWindow(win)

  proc syncTerminalWindows*(e: Editor, session: TerminalState) =
    ## Follow a sub-mode change of `session` in every window that shows it.
    ## Covered ones follow when their viewer ends.
    for win in e.windowManager.windows:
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
      # its copy from where `placeInTab` put the cursor.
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
  wvTabSnapshot ## A frozen view of the tab's terminal scrollback (Terminal-Normal).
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
  ## and gives back. A split viewer only copied its origin's tab, and the
  ## FileTree sidebar has none.
  if win.buffer == buf:
    return true
  if win.tabBufferId != buf.id:
    return false
  case e.windowViewOf(win)
  of wvTabView, wvTabSnapshot:
    true
  of wvViewer:
    let entry = win.viewerEntry.get
    entry.placement == vpInPlace and entry.returnTab == buf.id and
      entry.returnState.kind in {mskNone, mskTerminal}
  of wvForeignMode:
    false

proc holderCount*(e: Editor, buf: TextBuffer): int =
  ## How many windows hold `buf`. See `holds`.
  for win in e.windowManager.windows:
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

proc spotInTab(
    win: EditorWindow, covered: Option[ViewerEntry]
): Option[tuple[text: BufferId, position: BufferPosition]] =
  ## Where `win` stands in its tab, with the text that position is in: the tab
  ## itself, or a session's Terminal-Normal copy. `covered` is the viewer over
  ## that tab, if any. Other views hold no position of the tab, nor does a
  ## viewer's own split: it only copied the window it split from.
  if covered.isSome and covered.get.returnTab == win.tabBufferId and
      covered.get.placement == vpInPlace:
    let text =
      if covered.get.returnState.kind == mskTerminal:
        covered.get.originView
      else:
        win.tabBufferId
    return some((text, covered.get.originCursor))
  var inTab = win.buffer.id == win.tabBufferId
  when not defined(moe.embedded):
    inTab = inTab or win.isBrowsingTerminal
  if inTab:
    some((win.buffer.id, win.cursor))
  else:
    none(tuple[text: BufferId, position: BufferPosition])

proc cursorInTab(
    win: EditorWindow, covered: Option[ViewerEntry]
): Option[BufferPosition] =
  ## Where `win` stands in the tab's own text.
  let spot = win.spotInTab(covered)
  if spot.isSome and spot.get.text == win.tabBufferId:
    some(spot.get.position)
  else:
    none(BufferPosition)

proc leaveTabLine(e: Editor, win: EditorWindow, covered: Option[ViewerEntry]) =
  ## Remember where `win` stands in its tab, keyed by the text the line is in
  ## so a later copy of a session does not take it. A deleted tab has no line
  ## left to come back to.
  if e.bufferIndexById(win.tabBufferId) < 0:
    return
  let spot = win.spotInTab(covered)
  if spot.isNone:
    return
  let text = spot.get.text
  when not defined(moe.embedded):
    # A copy the session has replaced is in none shown again.
    if text != win.tabBufferId:
      let session = e.terminalStates.getOrDefault(win.tabBufferId)
      if session == nil or not session.inTerminalNormal or session.lastSnapshot == nil or
          session.lastSnapshot.id != text:
        return
  e.state.tabLines.keepItIf(not (it.window == win and it.bufferId == text))
  e.state.tabLines.insert(
    TabLine(
      window: win,
      bufferId: text,
      line: spot.get.position.line,
      column: spot.get.position.column,
    ),
    0,
  )

proc lastCursorIn*(e: Editor, buf: TextBuffer): Option[BufferPosition] =
  ## Where the cursor stands in `buf`: the active window first, then any other
  ## window on it, then where a window last left it. None if never shown.
  let active = e.activeWindow
  if active.tabBufferId == buf.id:
    result = active.cursorInTab(active.viewerEntry)
    if result.isSome:
      return
  for win in e.windowManager.windows:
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
    result.column =
      clamp(position.column, 0, max(0, buf.getLine(result.line).charLen - 1))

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

proc tabText*(e: Editor, buf: TextBuffer): TextBuffer =
  ## What a window on `buf`'s tab moves in: a session's Terminal-Normal copy,
  ## or else `buf`.
  when not defined(moe.embedded):
    let session = e.terminalStates.getOrDefault(buf.id)
    if session != nil and session.inTerminalNormal:
      return session.lastSnapshot
  buf

proc freshPosition*(text, tab: TextBuffer): BufferPosition =
  ## Where a window starts in `text` with no line to come back to: the top of
  ## a tab, the end of a Terminal-Normal copy, where the job's screen was, as
  ## Ctrl-\ Ctrl-n does.
  if text == tab:
    BufferPosition(line: 0, column: 0)
  else:
    BufferPosition(line: max(0, text.len - 1), column: 0)

proc placeCursorInTab*(e: Editor, win: EditorWindow, buf: TextBuffer) =
  ## Put `win`'s cursor where it left `buf`'s tab. The column does not come
  ## back, as with Vim's 'startofline', unless the file was just read: the
  ## first window takes that position, and no other does.
  let text = e.tabText(buf)
  let spot = e.tabLineFor(win, text)
  var position = text.freshPosition(buf)
  if spot.isSome:
    position = BufferPosition(
      line: spot.get.line, column: if spot.get.saved: spot.get.column else: 0
    ).keptInside(text)
    if spot.get.saved:
      e.state.tabLines.keepItIf(not (it.saved and it.bufferId == text.id))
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

proc centerCursorLine*(e: Editor, win: EditorWindow) =
  ## Put the line `win` came back to in the middle of the window, as Vim's
  ## enter_buffer does. A window at the top of its tab stays there.
  if win.cursor.line == 0:
    return
  initRowLayout(
    win.buffer,
    win.wrapCountCache,
    effectiveLineWrap(e.lineWrap, win.mode),
    e.textAreaWidth(win),
    e.tabStop,
  )
    .scrollViewportToCursor(
      win.viewport,
      win.cursor.line,
      win.cursor.column,
      e.textRows(win),
      win.cursorOnTabEnd,
      centered = true,
    )

proc alternateFor*(e: Editor, win: EditorWindow, tab: BufferId): BufferId =
  ## The alternate buffer once `win`, or a window split off it, shows `tab`. A
  ## tab that was deleted underneath `win` is not one to go back to.
  if tab != win.tabBufferId and e.bufferById(win.tabBufferId).isSome:
    win.tabBufferId
  elif win.alternateBufferId == tab:
    BufferId(0)
  else:
    win.alternateBufferId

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
  # Only the active window owns the global Insert session.
  if isActiveWindow:
    e.finalizeInsertSessionForBufferSwitch(win.buffer)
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

  win.alternateBufferId = e.alternateFor(win, buf.id)
  win.setTab(buf)
  e.placeInTab(win, buf)

  e.applyTabMode(win, buf.id)
  if wasSpecialMode and win.mode != EditorMode.Terminal:
    # `clearModeState` leaves `win.mode` alone; reset `win` directly so a
    # background window doesn't stick in a special mode.
    win.mode = EditorMode.Normal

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
    win.alternateBufferId = e.alternateFor(win, buf.id)
    win.retabTo(buf)
  else:
    discard e.moveWindowToTab(win, buf)
