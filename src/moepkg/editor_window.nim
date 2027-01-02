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

## Window split and buffer management procedures

import std/[options, sequtils]

import pkg/results

import
  types/editor_types,
  logger,
  render_utils,
  editorconfig_helper,
  highlight_config,
  buffer_load_config,
  editor_config_reload,
  editor_window_layout,
  editor_window_tab,
  editor_mode,
  editor_window_state,
  editor_lsp,
  editor_hover,
  editor_codelens,
  editor_hooks,
  editor_persist,
  git_cache,
  git_conflict,
  window_manager,
  motion,
  wanted_column,
  buffer

# Window state management procedures

proc saveActiveWindowState*(e: Editor) =
  ## Save mode state to the active window before switching
  ## Note: cursor and mode are already stored directly in EditorWindow (single source of truth)
  ## Viewport is shared by reference, so no field copying is needed
  ## For overlay modes (Command, Search, Rename), save the base mode instead
  ## This preserves the "real" mode (Normal, Config, etc.) when splitting from command line
  if e.windowManager.windows.len > 0 and
      e.windowManager.activeWindowIndex < e.windowManager.windows.len:
    # For overlay modes, save the base mode to the window
    if e.state.hasOverlay:
      e.activeWindow.mode = e.state.baseMode

proc checkWindowCursor*(e: Editor, win: EditorWindow) =
  ## Bring the cursor of `win` back onto its text after an edit from elsewhere
  ## may have left it past the end of its line, as Vim's win_enter checks a
  ## window just entered. With Insert to resume after Ctrl-o it may rest just
  ## past the end, as Vim's restart_edit lets it.
  if win.modeState.kind == mskNone and not win.buffer.isNil:
    let clamped = e.motionController.cursorManager.clampPosition(
      CursorPosition(x: win.cursor.column, y: win.cursor.line),
      win.buffer,
      some(if e.state.resumesInsert: EditorMode.Insert else: win.mode),
    )
    win.moveCursorKeepingWanted(BufferPosition(line: clamped.y, column: clamped.x))

proc syncActiveWindow*(e: Editor, checkCursor = true) =
  ## Refresh editor-level caches after the active window changes.
  ## The per-window buffer/viewport/wrapCountCache that the executor caches are
  ## re-aliased in a single place via `bindToWindow`, so split / navigation /
  ## close / resize paths only have to call this hook. Without `checkCursor`,
  ## the cursor of a window entered is taken as it is, as one split off has
  ## the cursor of the window split.
  let left = e.state.activeWindow
  if left != nil and left != e.activeWindow:
    # Insert and Replace live only in the focused window, as Vim's mode is the
    # editor's: they wait in the editor for the window entered to take them.
    # A move that ended the mode first (`finalizeModeForFocusMove`) left
    # nothing to do.
    e.parkTyping()
    # Visual lives only in the focused window, as in Vim: nothing would move
    # the anchor of a window left behind when another one edits its text.
    e.state.settleLeftWindow(left)
    if left.modeState.kind == mskNone:
      left.keepAim(e.state.tabStop)
    e.endConfigEdit(left)
    left.clearKeySequence()
  e.state.activeWindow = e.activeWindow
  if left != e.activeWindow:
    # Only a move lands typing: a window that comes to take it while the focus
    # stays does not start typing on its own.
    e.landTyping()
    if checkCursor:
      e.checkWindowCursor(e.activeWindow)
  e.motionController.bindToWindow(e.activeWindow)
  if left != nil and left != e.activeWindow:
    # An edit a mapping made has had no key loop to apply it. Last, as applying
    # may change the mode of the window entered.
    e.applyPendingConfigEdit(left)

proc setActiveWindowScreenCursor*(e: Editor, window: EditorWindow) =
  ## Calculate and set screen cursor position for the active window
  let
    scrollbarWidth = e.calculateScrollbarWidth(window)
    # Steady reserve so the clamp agrees with the scroll (see steadyReservedLines).
    reservedLines = e.steadyReservedLines(window)

  let cursorPos = e.calculateWindowCursor(
    window.buffer,
    window.viewport,
    window.cursor,
    e.gutterWidth(window),
    reservedLines,
    scrollbarWidth,
    window.wrapCountCache,
    window.cursorOnTabEnd,
  )
  e.state.screenCursor = cursorPos
  # Note: cursorVisible is set by each mode's render function

proc applyStartUpScreenSize*(e: Editor, termWidth, termHeight: int) =
  ## Apply the real terminal size before the startup files open, and again on
  ## first render. Until then the layout has the default screen size.
  let area = windowArea(termWidth, termHeight, e.showTabLine)
  if e.windowManager.windows.len > 1:
    # Rescale the whole split layout, same as a runtime terminal resize.
    e.windowManager.resizeWindows(area, e.windowStatus)
  else:
    # The window takes the whole area, rather than its scaled size.
    let win = e.activeWindow
    win.viewport.x = 0
    win.viewport.y = area.top
    win.viewport.width = area.width
    win.viewport.height = area.height
    e.windowManager.area = area

  # So the first frame finds the windows already fit.
  e.screenSize.width = termWidth
  e.screenSize.height = termHeight

# Window split procedures

proc initLoadedBuffer*(e: Editor, buf: TextBuffer, origin: ReadOrigin) =
  ## Per-buffer initialisation shared by every freshly loaded file regardless of
  ## how it is opened: `:e`, the FileTree opener and no-split startup go through
  ## `loadOrCreateBuffer`, while `:vsplit file`/`:split file` and auto-split
  ## startup go through `registerSplitBuffer`. Restore persisted bookmarks, seed
  ## the git-diff gutter, scan conflict markers and announce the document to the
  ## language server so a file looks identical whichever path reaches it.
  ## The first window to show the file takes its recorded cursor position.
  ## `origin` says why the file was read; `noteBufferRead` decides what that
  ## means for `BufReadPost`. An LSP rename's background copy, for one, is
  ## read for the editor rather than the user.
  e.restoreBookmarks(buf)
  e.restoreCursorPosition(buf)
  if buf.fullPath.isSome and e.showGitDiff:
    e.state.git.requestGitRefresh(buf)
  # Scan conflict markers regardless of the highlight config (like loadFile) so
  # conflict-navigation works as soon as this buffer becomes active.
  buf.refreshConflicts()
  # Announce the new document to the language server.
  e.openBufferWithLsp(buf)
  e.noteBufferRead(buf, origin)

proc registerSplitBuffer(
    e: Editor, newBuffer: TextBuffer, applyConfig: bool, context: string
) =
  ## Add a newly split buffer to the global buffer list if it isn't already
  ## tracked, then initialize syntax highlighting (and EditorConfig settings
  ## when requested) on it. `context` only labels the debug log.
  if newBuffer in e.buffers:
    return

  e.addBuffer(newBuffer)
  # Apply config-derived highlight settings to the new buffer
  applyHighlightConfig(newBuffer, e.config)
  # Apply EditorConfig settings to the new buffer
  if applyConfig:
    applyEditorConfigToBuffer(newBuffer, e.config)
    # A freshly loaded split file: give it the same per-buffer setup
    # (bookmarks, git diff, conflict markers, LSP didOpen) as loadOrCreateBuffer
    # so split-opened files — including the auto-split multi-file startup path —
    # look identical to no-split startup. WithBuffer splits (applyConfig = false)
    # show an existing or synthetic buffer and must not re-initialise it.
    e.initLoadedBuffer(newBuffer, roUser)
  logDebug("editor", context & ": buffer added, buffers.len: " & $e.buffers.len)

proc vsplitWithBuffer*(
  e: Editor, buffer: TextBuffer, checkRoom = true, right: bool
): Result[(), string]

proc hsplitWithBuffer*(
  e: Editor, buffer: TextBuffer, focus = true, checkRoom = true, below: bool
): Result[(), string]

proc loadSplitBuffer(e: Editor, path: string): Result[TextBuffer, string] =
  ## Buffer for a split on `path`: reuse the holder if open, else load a new one.
  let existing = bufferHoldingPath(e.buffers, path)
  if existing.isSome:
    return ok(existing.get)

  let buf = newTextBuffer()
  buf.loadWithConfig(e.config):
    e.addBuffer(buf)
    let loadResult = buf.loadFile(path)
    if loadResult.isErr:
      e.unregisterBufferNoLsp(buf)
      return err(loadResult.error)
  e.initLoadedBuffer(buf, roUser)
  ok(buf)

proc viewerOrigin*(
    e: Editor, entry: ViewerEntry, buf: TextBuffer, mode: EditorMode
): tuple[cursor: BufferPosition, topLine: int] =
  ## The view `entry` covered, moved inside `buf` for `mode`: `buf` may have
  ## shrunk while the viewer was up.
  let clamped = e.motionController.cursorManager.clampPosition(
    CursorPosition(x: entry.originCursor.column, y: entry.originCursor.line),
    buf,
    some(mode),
  )
  (
    BufferPosition(line: clamped.y, column: clamped.x),
    min(entry.originTopLine, max(0, buf.len - 1)),
  )

proc splitOrigin(
    e: Editor, win: EditorWindow
): tuple[viewport: ViewPort, cursor: BufferPosition, fresh: bool] =
  ## Where a split of the tab of `win` starts. A viewer's own position
  ## is in its listing; the tab's is in its entry while the window is still on
  ## that tab. `fresh` when it has none and comes to the tab anew.
  if win.viewerEntry.isNone:
    return (win.viewport, win.cursor, false)
  let entry = win.viewerEntry.get
  let tab = e.tabBuffer(win)
  if win.tabBufferId != entry.returnTab or entry.sessionLeftCovered:
    # The tab changed under the viewer, or the session left the job or went
    # back to it.
    return (ViewPort(), e.freshPosition(tab), true)
  # A split starts in Normal.
  let origin = e.viewerOrigin(entry, tab, EditorMode.Normal)
  (
    ViewPort(
      topLine: origin.topLine,
      topWrapOffset: entry.originTopWrapOffset,
      leftCell: entry.originLeftCell,
    ),
    origin.cursor,
    false,
  )

proc markSplitJump*(e: Editor, origin: EditorWindow, here: JumpPosition) =
  ## Record `here`, where `origin` stood, as a jump in the new active window, as
  ## Vim's do_exedit for `:split file` and `:new`. A listing `origin` shows is
  ## not the new window's.
  let win = e.activeWindow
  win.jumps.addJump(here)
  win.retireListing(origin)

proc splitOntoFile*(origin: EditorWindow, buf: TextBuffer) =
  ## Make the file a split of `origin` opened its alternate, as Vim's do_exedit.
  if buf.id != origin.tabBufferId:
    origin.alternateBufferId = buf.id

proc startSplitWindow(e: Editor, newWindow, origin: EditorWindow, fresh: bool) =
  ## Bring up the window a split of `origin` made: in the mode its tab derives,
  ## and on the same buffer wanting the column `origin` wants, as Vim's
  ## win_init copies curswant. `fresh` centers it as any arrival on a tab.
  if newWindow.buffer == origin.buffer:
    newWindow.takeWantedColumn(origin)
  # As Vim's win_init copies the jump list. A listing `origin` shows is not the
  # new window's: `splitViewer` gives it back when the copy shows it too.
  newWindow.jumps = origin.jumps
  newWindow.retireListing(origin)
  newWindow.alternateBufferId = e.alternateFor(origin, newWindow.tabBufferId)
  e.inheritLeftTabs(newWindow, origin)
  let anotherTab = newWindow.tabBufferId != origin.tabBufferId
  if anotherTab:
    e.placeInTab(newWindow, e.tabBuffer(newWindow))
  # The tab's mode first, so typing lands only where it can go on.
  e.deriveTabMode(newWindow)
  e.syncActiveWindow(checkCursor = false)
  newWindow.previousMode = EditorMode.Normal
  if anotherTab or fresh:
    e.centerCursorLine(newWindow)
  # Update cursor position immediately to avoid visual glitch
  if e.windowManager.activeWindowIndex < e.windowManager.windows.len:
    e.setActiveWindowScreenCursor(e.activeWindow)

const MinNewWindowWidth* = 10
  ## Minimum width (in columns) required when spawning a new split window.

proc sidebarTarget*(e: Editor): int =
  ## Index of the window the FileTree sidebar opens files in: the one last
  ## focused, as Vim's `wincmd p`, else the first other one; -1 when the sidebar
  ## is alone.
  let prev = e.windowManager.previousWindow
  if prev != nil and not prev.isSidebar:
    let i = e.windowManager.windows.find(prev)
    if i >= 0:
      return i
  for i, win in e.windowManager.windows:
    if not win.isSidebar:
      return i
  -1

proc roomBesideSidebar*(e: Editor): Result[int, string] =
  ## Width of a window opened right of the active sidebar. Measured from its
  ## fixed width to the screen's edge, as a lone sidebar fills the screen and
  ## shrinks back to its fixed width when a window opens beside it.
  let side = e.activeWindow
  if not side.isSidebar:
    return err("active window is not the FileTree sidebar")
  let width =
    e.screenSize.width - side.viewport.x - side.fixedWidth.get - WindowSeparatorWidth
  if width < MinNewWindowWidth:
    return err("not enough space to open a new window")
  ok(width)

proc tabBesideLoneSidebar*(e: Editor): Option[TextBuffer] =
  ## What a window opened beside a lone sidebar, or in its place, shows: the
  ## last opened buffer.
  if e.buffers.len > 0:
    some(e.buffers[^1])
  else:
    none(TextBuffer)

proc tabWindow(buf: TextBuffer, viewport: ViewPort): EditorWindow =
  ## A window on `buf`'s tab, in Normal mode.
  EditorWindow(
    viewBuffer: buf,
    tabBufferId: buf.id,
    viewport: viewport,
    mode: EditorMode.Normal,
    wrapCountCache: WrapCountCache(),
  )

proc startFreshWindow(e: Editor, win: EditorWindow, buf: TextBuffer) =
  ## Bring up `win`, the active window, on `buf`'s tab as the split of no other:
  ## a lone sidebar has no jumps or alternate to hand on.
  e.placeInTab(win, buf)
  # Placed in what the tab shows, which may not be `buf`: a Terminal-Normal copy.
  # The tab's mode first, so typing lands only where it can go on.
  e.deriveTabMode(win)
  e.syncActiveWindow(checkCursor = false)
  e.centerCursorLine(win)
  e.state.previousMode = EditorMode.Normal
  e.setActiveWindowScreenCursor(win)

proc openWindowBesideSidebar*(e: Editor, buf: TextBuffer): Result[void, string] =
  ## Open a window on `buf`'s tab right of the active sidebar and focus it, for
  ## when the sidebar is the only window.
  let width = ?e.roomBesideSidebar()
  let side = e.activeWindow
  let sideWidth = side.fixedWidth.get
  side.viewport.width = sideWidth

  let win = tabWindow(
    buf,
    ViewPort(
      width: width,
      height: side.viewport.height,
      x: side.viewport.x + sideWidth + WindowSeparatorWidth,
      y: side.viewport.y,
    ),
  )
  let sideIndex = e.windowManager.activeWindowIndex
  e.windowManager.previousWindow = side
  e.windowManager.windows.insert(win, sideIndex + 1)
  e.windowManager.activeWindowIndex = sideIndex + 1

  e.startFreshWindow(win, buf)
  ok()

proc roomForVsplit*(e: Editor): Result[(), string] =
  ## E36 unless the active window's row fits one more window.
  e.windowManager.roomForVsplit()

proc vsplitFile*(e: Editor, path: string, right: bool): Result[TextBuffer, string] =
  ## Open `path` in a vertical split, left of the active window or right of it
  ## with `right`, and return its buffer. Not a jump, as Vim's win_split and
  ## do_ecmd for `-O`.
  # Check the room first so a refused open registers nothing.
  discard ?e.roomForVsplit()
  let loaded = ?e.loadSplitBuffer(path)
  discard ?e.vsplitWithBuffer(loaded, checkRoom = false, right = right)
  ok(loaded)

proc vsplit*(
    e: Editor, filename: Option[string] = none(string), right: bool
): Result[(), string] =
  ## Create a vertical split window, showing `filename` when one is given and
  ## the current buffer otherwise. It opens left of the active window, or right
  ## of it with `right`. A file is a jump, as Vim's `:vsplit file`.
  if filename.isSome:
    let origin = e.activeWindow
    let here = origin.jumpHere
    let loaded = ?e.vsplitFile(filename.get, right)
    e.markSplitJump(origin, here)
    origin.splitOntoFile(loaded)
    return ok(())

  # Split the tab, not a mode-swapped view.
  e.vsplitWithBuffer(e.tabBuffer(e.activeWindow), right = right)

proc vsplit*(e: Editor, filename: Option[string] = none(string)): Result[(), string] =
  ## `vsplit` on the side `splitRight` picks.
  e.vsplit(filename, right = e.config.standard.splitRight)

proc vsplitWithBuffer*(
    e: Editor, buffer: TextBuffer, checkRoom = true, right: bool
): Result[(), string] =
  ## Create a vertical split window with a specific buffer, left of the active
  ## window or right of it with `right`.
  if checkRoom:
    discard ?e.roomForVsplit()

  # Save current window state before splitting
  e.saveActiveWindowState()

  let
    origin = e.splitOrigin(e.activeWindow)
    originWindow = e.activeWindow
  let bufferResult = e.windowManager.vsplitWithBuffer(
    e.tabBuffer(e.activeWindow), origin.viewport, origin.cursor, buffer, right
  )
  if bufferResult.isErr:
    return err(bufferResult.error)

  let newBuffer = bufferResult.get

  # Add the new buffer to the buffer list if it's not already there
  e.registerSplitBuffer(newBuffer, applyConfig = false, context = "vsplitWithBuffer")

  e.startSplitWindow(e.activeWindow, originWindow, origin.fresh)

  ok(())

proc vsplitWithBuffer*(
    e: Editor, buffer: TextBuffer, checkRoom = true
): Result[(), string] =
  ## `vsplitWithBuffer` on the side `splitRight` picks.
  e.vsplitWithBuffer(buffer, checkRoom, right = e.config.standard.splitRight)

proc roomForHsplit*(e: Editor): Result[(), string] =
  ## E36 unless the active window's column fits one more window.
  e.windowManager.roomForHsplit(e.windowStatus)

proc hsplitFile*(e: Editor, path: string, below: bool): Result[TextBuffer, string] =
  ## Open `path` in a horizontal split, above the active window or below it
  ## with `below`, and return its buffer. Not a jump, as Vim's win_split and
  ## do_ecmd for `-o`.
  # Check the room first so a refused open registers nothing.
  discard ?e.roomForHsplit()
  let loaded = ?e.loadSplitBuffer(path)
  discard ?e.hsplitWithBuffer(loaded, checkRoom = false, below = below)
  ok(loaded)

proc hsplit*(
    e: Editor, filename: Option[string] = none(string), below: bool
): Result[(), string] =
  ## Create a horizontal split window (top and bottom), showing `filename` when
  ## one is given and the current buffer otherwise. It opens above the active
  ## window, or below it with `below`. A file is a jump, as Vim's `:split file`.
  if filename.isSome:
    let origin = e.activeWindow
    let here = origin.jumpHere
    let loaded = ?e.hsplitFile(filename.get, below)
    e.markSplitJump(origin, here)
    origin.splitOntoFile(loaded)
    return ok(())

  # Split the tab, not a mode-swapped view.
  e.hsplitWithBuffer(e.tabBuffer(e.activeWindow), below = below)

proc hsplit*(e: Editor, filename: Option[string] = none(string)): Result[(), string] =
  ## `hsplit` on the side `splitBelow` picks.
  e.hsplit(filename, below = e.config.standard.splitBelow)

proc hsplitWithBuffer*(
    e: Editor, buffer: TextBuffer, focus = true, checkRoom = true, below: bool
): Result[(), string] =
  ## Create a horizontal split window with a specific buffer, above the active
  ## window or below it with `below`. Without `focus` the active window keeps
  ## the focus and its mode.
  if checkRoom:
    discard ?e.roomForHsplit()

  # Save current window state before splitting
  e.saveActiveWindowState()

  let
    origin = e.splitOrigin(e.activeWindow)
    originWindow = e.activeWindow
    previousWindow = e.windowManager.previousWindow
  let bufferResult = e.windowManager.hsplitWithBuffer(
    e.tabBuffer(e.activeWindow),
    origin.viewport,
    origin.cursor,
    buffer,
    e.windowStatus,
    below,
  )
  if bufferResult.isErr:
    return err(bufferResult.error)

  logDebug(
    "editor",
    "hsplitWithBuffer: after wm.hsplitWithBuffer, activeWindowIndex=" &
      $e.windowManager.activeWindowIndex & " windows.len=" & $e.windowManager.windows.len,
  )

  let newBuffer = bufferResult.get

  # Add the new buffer to the buffer list if it's not already there
  e.registerSplitBuffer(newBuffer, applyConfig = false, context = "hsplitWithBuffer")

  let newWindow = e.activeWindow
  if not focus:
    # The new window was never visited, so it is not the previous one either.
    e.windowManager.activateWindow(e.windowManager.windows.find(originWindow))
    e.windowManager.previousWindow = previousWindow

  e.startSplitWindow(newWindow, originWindow, origin.fresh)

  ok(())

proc hsplitWithBuffer*(
    e: Editor, buffer: TextBuffer, focus = true, checkRoom = true
): Result[(), string] =
  ## `hsplitWithBuffer` on the side `splitBelow` picks.
  e.hsplitWithBuffer(buffer, focus, checkRoom, below = e.config.standard.splitBelow)

proc addEmptyBuffer*(e: Editor): TextBuffer =
  ## A new empty buffer in the global buffer list, with config-derived
  ## highlight settings applied.
  result = newTextBuffer()
  e.addBuffer(result)
  applyHighlightConfig(result, e.config)

proc newBesideSidebar*(e: Editor): Result[(), string] =
  ## `:new` / `:vnew` from a lone sidebar: the window opened beside it is the
  ## split.
  # Check the room first so a refused open registers nothing.
  discard ?e.roomBesideSidebar()
  ?e.openWindowBesideSidebar(e.addEmptyBuffer())
  ok(())

proc new*(e: Editor): Result[(), string] =
  ## Create a new empty buffer in a horizontal split (like :new in Vim)
  let origin = e.activeWindow
  let here = origin.jumpHere
  discard ?e.hsplitWithBuffer(newTextBuffer())
  e.markSplitJump(origin, here)
  ok(())

proc vnew*(e: Editor): Result[(), string] =
  ## Create a new empty buffer in a vertical split (like :vnew in Vim)
  let origin = e.activeWindow
  let here = origin.jumpHere
  discard ?e.vsplitWithBuffer(newTextBuffer())
  e.markSplitJump(origin, here)
  ok(())

# Window navigation procedures

proc focusWindow*(e: Editor, index: int) =
  ## Hand the focus to the window at `index`, ending the mode of the window
  ## left behind. Insert or Replace goes on in the window entered, as Vim's
  ## mode outlives a move.
  if index == e.windowManager.activeWindowIndex or index < 0 or
      index >= e.windowManager.windows.len:
    return

  e.finalizeModeForFocusMove()
  e.saveActiveWindowState()
  e.windowManager.activateWindow(index)
  e.syncActiveWindow()
  e.setActiveWindowScreenCursor(e.activeWindow)

proc switchToNextWindow*(e: Editor) =
  ## Switch to the next window (Ctrl-w, w)
  e.focusWindow(e.windowManager.nextWindowIndex)

proc switchToPrevWindow*(e: Editor) =
  ## Switch to the last accessed window (Ctrl-w, p)
  e.focusWindow(e.windowManager.prevWindowIndex)

proc moveToWindowDirection*(e: Editor, direction: WindowDirection) =
  ## Move the focus to the nearest window in `direction` (Ctrl-w h/j/k/l)
  e.focusWindow(e.windowManager.windowIndexInDirection(direction))

proc increaseWindowWidth*(e: Editor) =
  ## Increase the active window's width
  e.windowManager.increaseWindowWidth()
  e.syncActiveWindow()

proc decreaseWindowWidth*(e: Editor) =
  ## Decrease the active window's width
  e.windowManager.decreaseWindowWidth()
  e.syncActiveWindow()

proc increaseWindowHeight*(e: Editor) =
  ## Increase the active window's height
  e.windowManager.increaseWindowHeight(e.windowStatus)
  e.syncActiveWindow()

proc decreaseWindowHeight*(e: Editor) =
  ## Decrease the active window's height
  e.windowManager.decreaseWindowHeight(e.windowStatus)
  e.syncActiveWindow()

proc maximizeWindowHeight*(e: Editor) =
  ## Maximize the active window's height within its vertical group
  e.windowManager.maximizeWindowHeight(e.windowStatus)
  e.syncActiveWindow()

proc equalizeWindowSizes*(e: Editor) =
  ## Equalize all window sizes
  e.windowManager.equalizeAllWindows(e.windowStatus)
  e.syncActiveWindow()

proc swapWindow*(e: Editor) =
  ## Swap the active window with the next window
  e.windowManager.swapWindows()
  e.syncActiveWindow()

proc showTabPage(e: Editor, page: EditorWindowManager) =
  ## Make `page` the current one; the caller syncs its active window. Its
  ## windows are fitted to the screen at once, or the cursor would scroll by
  ## heights from before a resize. The tab page left is the one `g<Tab>` goes
  ## back to. If it closed, that stays as it was, or is none when it is `page`.
  ## The LSP popups belong to the window left, so they close.
  if e.currentTabPage in e.tabPages:
    e.lastTabPage = e.currentTabPage
  elif e.lastTabPage == page:
    e.lastTabPage = nil
  e.currentTabPage = page
  e.leaveHover()
  e.state.lspCache.hideCodeLensPicker()
  if e.screenSize.width > 0 and e.screenSize.height > 0:
    page.fitArea(e.windowArea, e.windowStatus)

proc enterTabPage(e: Editor, page: EditorWindowManager) =
  ## Show `page` and hand the focus to its active window.
  e.showTabPage(page)
  e.syncActiveWindow()
  e.setActiveWindowScreenCursor(e.activeWindow)

proc goToTabPage*(e: Editor, page: EditorWindowManager) =
  ## Go to `page`, ending the mode of the window left behind.
  if page == e.currentTabPage:
    return
  e.finalizeModeForFocusMove()
  e.saveActiveWindowState()
  e.enterTabPage(page)

proc goToWindow*(e: Editor, win: EditorWindow): bool =
  ## Hand the focus to `win`, going to its tab page first, as Vim's
  ## goto_tabpage_win. Whether `win` is in any tab page.
  let page = e.tabPageOf(win)
  if page.isNil:
    return false
  let index = page.windows.find(win)
  if page == e.windowManager:
    e.focusWindow(index)
    return true
  page.activateWindow(index)
  e.goToTabPage(page)
  true

proc standsWithout*(page: EditorWindowManager, win: EditorWindow): bool =
  ## Whether `page` keeps a window besides `win` and the FileTree sidebar,
  ## which cannot keep a tab page alone.
  page.windows.anyIt(it != win and not it.isSidebar)

proc otherTabPageStands(e: Editor, page: EditorWindowManager): bool =
  ## Whether a tab page besides `page` stands, so that closing the last window
  ## of `page` does not end the session. One holding the FileTree sidebar alone
  ## does not count, though the focus may go to it: `removeTabPage` goes to the
  ## neighbour, whatever it holds.
  e.tabPages.anyIt(it != page and it.standsWithout(nil))

proc otherTabPageStays*(e: Editor): bool =
  ## Whether a tab page besides the current one stands. See
  ## `otherTabPageStands`.
  e.otherTabPageStands(e.currentTabPage)

proc othersStand*(e: Editor, win: EditorWindow): bool =
  ## Whether a window besides `win` and the FileTree sidebar stands, in its
  ## tab page or another, as Vim's `!ONE_WINDOW || first_tabpage->tp_next`
  ## with the sidebar not counted: what `:bd` and a split viewer may close.
  let page = e.tabPageOf(win)
  page.isNil or page.standsWithout(win) or e.otherTabPageStands(page)

proc removeTabPage*(e: Editor, page: EditorWindowManager) =
  ## Drop `page`, not the only one, with its windows. From the current one, go
  ## to the tab page on its right, else on its left, as Vim does when one
  ## closes; as for `closeWindowOf`, the caller ends the mode first.
  let index = e.tabPages.find(page)
  for win in page.windows:
    e.releaseTabLines(win)
  e.tabPages.delete(index)
  if page == e.lastTabPage:
    e.lastTabPage = nil
  if page == e.currentTabPage:
    e.enterTabPage(e.tabPages[min(index, e.tabPages.high)])

proc closeInTabPage*(e: Editor, win: EditorWindow): bool =
  ## Close `win`, in any tab page, and never the tab page: for taking back a
  ## window opened for something that failed. `closeWindowOf` is the user's
  ## close. Returns true, with `win` kept, if it is the last window there.
  let page = e.tabPageOf(win)
  if page.isNil:
    return false
  let index = page.windows.find(win)

  logDebug(
    "editor",
    "closeInTabPage called: windows.len=" & $page.windows.len & " activeWindowIndex=" &
      $page.activeWindowIndex & " index=" & $index,
  )

  e.releaseTabLines(win)
  let isLast = page.closeWindowAt(
    index,
    e.windowStatus,
    splitRight = e.config.standard.splitRight,
    splitBelow = e.config.standard.splitBelow,
  )

  if isLast:
    return true
  if page != e.windowManager:
    return false

  # Sync to the new active window (includes mode/cursor sync)
  e.syncActiveWindow()

  # Update cursor position immediately to avoid visual glitch
  if e.windowManager.activeWindowIndex < e.windowManager.windows.len:
    e.setActiveWindowScreenCursor(e.activeWindow)

  return false

proc closeWindowOf*(e: Editor, win: EditorWindow): bool =
  ## Close `win`, in any tab page. The focus moves only when `win` is the
  ## active window, as Vim's win_close, to another tab page if this one
  ## closes; the mode of `win` does not end, so the caller ends it first
  ## (`finalizeModeForFocusMove`). Closing the last window of a tab page
  ## closes the tab page, unless it is the only one; so does leaving the
  ## FileTree sidebar alone, which cannot be: a focused sidebar goes with
  ## `win`, and the focus to another tab page. Returns true if the editor
  ## should quit: `win` is the last window of the last tab page.
  let page = e.tabPageOf(win)
  if page.isNil:
    return false
  if e.tabPages.len > 1 and not page.standsWithout(win):
    e.removeTabPage(page)
    return false
  e.closeInTabPage(win)

proc closeWindow*(e: Editor): bool =
  ## Close the active window
  ## Returns true if editor should quit (last window closed)
  e.closeWindowOf(e.activeWindow)

proc closeOtherWindows*(e: Editor) =
  ## Close every window of the tab page but the active one, as Vim's `:only`.
  for win in e.windowManager.windows:
    if win != e.activeWindow:
      e.releaseTabLines(win)
  e.windowManager.onlyWindow()
  e.syncActiveWindow()
  e.setActiveWindowScreenCursor(e.activeWindow)

proc addTabPage(e: Editor, win: EditorWindow, index: int) =
  ## Insert a tab page of `win` alone, filling the area, at `index` and show it.
  ## The caller syncs `win`, once its mode is settled.
  let area = e.windowManager.area
  if area.width > 0 and area.height > 0:
    win.viewport.x = 0
    win.viewport.y = area.top
    win.viewport.width = area.width
    win.viewport.height = area.height
  let page = EditorWindowManager(windows: @[win], area: area)
  e.tabPages.insert(page, index)
  e.showTabPage(page)

proc splitSource(e: Editor): Option[EditorWindow] =
  ## The window a new tab page is split off: the active one, or from the
  ## FileTree sidebar the one it serves; none when the sidebar is alone.
  if not e.activeWindow.isSidebar:
    return some(e.activeWindow)
  let served = e.sidebarTarget()
  if served >= 0:
    some(e.windowManager.windows[served])
  else:
    none(EditorWindow)

proc openTabPage(e: Editor, buf: TextBuffer, asJump: bool) =
  ## Show `buf` in a new tab page right of the current one, in a window made as
  ## a split of `splitSource`, if any. With `asJump`, Ctrl-o comes back from it.
  e.finalizeModeForFocusMove()
  e.saveActiveWindowState()
  let
    splitOff = e.splitSource()
    size = e.activeWindow.viewport
    win = tabWindow(
      buf, ViewPort(x: size.x, y: size.y, width: size.width, height: size.height)
    )
  if splitOff.isNone:
    e.registerSplitBuffer(buf, applyConfig = false, context = "openTabPage")
    e.addTabPage(win, e.tabPageIndex + 1)
    e.startFreshWindow(win, buf)
    return
  let
    source = splitOff.get
    here = source.jumpHere
    origin = e.splitOrigin(source)
  if buf.id == source.tabBufferId:
    win.cursor = origin.cursor
    win.viewport.restoreViewState(origin.viewport.viewState)
  e.registerSplitBuffer(buf, applyConfig = false, context = "openTabPage")
  e.addTabPage(win, e.tabPageIndex + 1)
  e.startSplitWindow(win, source, origin.fresh)
  if asJump:
    e.markSplitJump(source, here)

proc newTabPage*(e: Editor, path = none(string)): Result[(), string] =
  ## Open `path`, or a new empty buffer, in a new tab page, as Vim's `:tabnew`.
  ## Unlike a split's, the window left keeps its alternate, as in Vim.
  let buf =
    if path.isSome:
      ?e.loadSplitBuffer(path.get)
    else:
      newTextBuffer()
  e.openTabPage(buf, asJump = true)
  ok(())

proc splitToTabPage*(e: Editor) =
  ## Show the tab of `splitSource` in a new tab page as well, for a viewer to
  ## cover. A lone FileTree sidebar has none: the last opened buffer then.
  let
    source = e.splitSource()
    beside = e.tabBesideLoneSidebar()
  # Not `beside.get(newTextBuffer())`, which would use up a buffer number.
  let buf =
    if source.isSome:
      e.tabBuffer(source.get)
    elif beside.isSome:
      beside.get
    else:
      newTextBuffer()
  e.openTabPage(buf, asJump = false)

proc moveWindowToTabPage*(e: Editor, number = 0): Result[(), string] =
  ## Move the active window to a new tab page, as Vim's CTRL-W T: right of the
  ## current one, or the one `number` counts, from 1. The window stays the
  ## same, with its jump list, alternate and viewer.
  let
    page = e.windowManager
    win = e.activeWindow
  if win.isSidebar:
    return err("Cannot move the file tree to another tab page")
  # The FileTree sidebar cannot be left alone.
  if not page.standsWithout(win):
    # Vim says so with no error.
    e.state.statusMessage = "Already only one window"
    return ok(())
  e.finalizeModeForFocusMove()
  e.saveActiveWindowState()
  discard page.closeWindowAt(
    page.activeWindowIndex,
    e.windowStatus,
    splitRight = e.config.standard.splitRight,
    splitBelow = e.config.standard.splitBelow,
  )
  let index =
    if number > 0:
      min(number - 1, e.tabPages.len)
    else:
      e.tabPageIndex + 1
  e.addTabPage(win, index)
  e.syncActiveWindow()
  e.setActiveWindowScreenCursor(win)
  ok(())

proc moveTabPage*(e: Editor, index: int) =
  ## Put the current tab page at `index` among the others.
  e.tabPages.delete(e.tabPageIndex)
  e.tabPages.insert(e.currentTabPage, clamp(index, 0, e.tabPages.len))

proc closeFileTree*(e: Editor) =
  ## Close the FileTree sidebar, the active window. Alone in its tab page, it
  ## closes the tab page if another stands (`othersStand`), as `:bd` does. Else
  ## a window on the last opened buffer takes its place, as Vim's `:bd` shows
  ## another buffer rather than a new one.
  let side = e.activeWindow
  side.clearModeState(mskFileTree)
  if e.othersStand(side):
    discard e.closeWindowOf(side)
    return
  if not e.closeInTabPage(side):
    return
  # Replace the sidebar rather than turn it into a file window, which would
  # keep its width and the FileTree listing as its tab.
  let tab = e.tabBesideLoneSidebar()
  let buf =
    if tab.isSome:
      tab.get
    else:
      e.addEmptyBuffer()
  let win = tabWindow(buf, ViewPort())
  e.windowManager.windows.add(win)
  e.windowManager.activateWindow(e.windowManager.windows.high)
  e.windowManager.onlyWindow()
  e.placeInTab(win, buf)
  # Placed in what the tab shows, which may not be `buf`: a Terminal-Normal copy.
  # The tab's mode first, so typing lands only where it can go on.
  e.deriveTabMode(win)
  e.syncActiveWindow(checkCursor = false)
  e.centerCursorLine(win)
  e.setActiveWindowScreenCursor(win)
