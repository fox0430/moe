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

## View rendering procedures (split view, single view, bottom lines)

import std/[options, strutils, unicode]

import celina_backend as celina

import
  editor_display,
  editor_window_tab,
  types/editor_types,
  editor_window,
  editor_window_layout,
  editor_render_window,
  editor_render_modes,
  config_mode,
  render_utils,
  visible_rows,
  status_line,
  macro_recording,
  tab_line,
  buffer/core,
  buffer_listings,
  unicode_utils,
  command_completion,
  diff_viewer,
  filetree,
  color,
  window_manager,
  popup_render,
  recovery_notice,
  hit_enter
import picker/[layout, render, session]

type WindowLayout = object
  ## Per-frame layout metrics for a window. A pure, idempotent projection of
  ## window + display state, independent of `viewport.topLine`, so it yields the
  ## same result whether computed before or after the viewport adjustment.
  lineNumOffset: int
  isBottomWindow: bool
  isActiveWindow: bool
  reservedLines: int
  adjustHeight: int
  textAreaWidth: int
  effectiveLineWrap: bool
  renderMode: EditorMode

proc updateViewportSize*(e: Editor, area: Rect): bool =
  ## Update screen size from the frame's area and return true if resized.
  ## Uses e.screenSize (not e.viewport) to avoid overwriting the active
  ## window's viewport dimensions in split mode.
  ## Stores previous dimensions in prevWidth/prevHeight for resize calculations.
  e.screenSize.prevWidth = e.screenSize.width
  e.screenSize.prevHeight = e.screenSize.height

  e.screenSize.width = area.width
  e.screenSize.height = area.height

  (e.screenSize.prevWidth != e.screenSize.width) or
    (e.screenSize.prevHeight != e.screenSize.height)

proc updateViewportSize*(e: Editor, buffer: Buffer): bool =
  ## `updateViewportSize` for the area of `buffer`.
  e.updateViewportSize(buffer.area)

proc cursorIsInViewport(e: Editor, window: EditorWindow, layout: WindowLayout): bool =
  if window.buffer.isNil or window.buffer.len == 0:
    return
  let
    rowLayout = e.rowLayoutFor(
      window.buffer,
      window.viewport.width,
      e.viewportOffsetFor(window),
      window.wrapCountCache,
    )
    cursorLine = max(0, min(window.cursor.line, window.buffer.len - 1))
    (cursorSegment, cursorX) = rowLayout.cursorCell(
      cursorLine, window.cursor.column, window.viewport.leftCell, window.cursorOnTabEnd
    )
  # A wrapped row does not scroll sideways, and puts the cursor past a row it
  # fills just after it.
  if not rowLayout.lineWrap and cursorX notin 0 ..< rowLayout.maxWidth:
    return
  if wrapPosAbove(
    cursorLine, cursorSegment, window.viewport.topLine, window.viewport.topWrapOffset
  ):
    return
  let cursorRow =
    rowLayout.rowOfLine(
      window.viewport.topLine, window.viewport.topWrapOffset, cursorLine,
      layout.adjustHeight,
    ) + cursorSegment
  cursorRow in 0 ..< layout.adjustHeight

proc clampDetachedViewport(e: Editor, window: EditorWindow, layout: WindowLayout) =
  ## Preserve detached scrolling while keeping its top position valid after
  ## buffer edits, wrap changes, or window resizing.
  let textBuffer = window.buffer
  if textBuffer.isNil or textBuffer.len == 0:
    window.viewport.topLine = 0
    window.viewport.topWrapOffset = 0
    return

  window.viewport.topLine = clamp(window.viewport.topLine, 0, textBuffer.len - 1)
  if layout.effectiveLineWrap:
    let rowLayout = initRowLayout(
      textBuffer, window.wrapCountCache, true, layout.textAreaWidth, e.tabStop
    )
    window.viewport.topWrapOffset = clamp(
      window.viewport.topWrapOffset, 0, rowLayout.lineRows(window.viewport.topLine) - 1
    )
  else:
    window.viewport.topWrapOffset = 0

proc adjustViewportForCursor(
    viewport: ViewPort,
    cursor: BufferPosition,
    visibleHeight, textAreaWidth: int,
    lineWrap: bool,
    textBuffer: TextBuffer,
    tabStop: int,
    wrapCache: WrapCountCache,
    onTabEnd: bool,
) =
  ## Adjust viewport to keep cursor visible (scroll if cursor is off-screen),
  ## by the shared rule in `visible_rows`.
  if textBuffer.isNil:
    # No buffer to consult for folds: fall back to raw line arithmetic.
    viewport.topWrapOffset = 0
    if cursor.line >= viewport.topLine + visibleHeight:
      viewport.topLine = max(0, cursor.line - visibleHeight + 1)
    elif cursor.line < viewport.topLine:
      viewport.topLine = cursor.line
  else:
    initRowLayout(textBuffer, wrapCache, lineWrap, textAreaWidth, tabStop)
      .scrollViewportToCursor(
        viewport, cursor.line, cursor.column, visibleHeight, onTabEnd
      )

proc syncSelectionCursor(window: EditorWindow) =
  ## Mirror a selection-list mode's selected index onto the window cursor so
  ## `renderWindow` highlights the right row. Modes that render a header at
  ## line 0 (BookmarkManager, BackupManager, ...) offset the index by 1; flat
  ## lists (Filer, FileTree, Help, DiffViewer, Debug, BufferManager) map 1:1. A no-op for any
  ## other modeState kind (mskNone/Config/Terminal/...), so it is safe to call
  ## unconditionally before `renderWindow`.
  case window.modeState.kind
  of mskFiler:
    window.cursor.line = window.modeState.filer.selectedIndex
  of mskFileTree:
    window.cursor.line = window.modeState.fileTree.selectedIndex
  of mskHelp:
    window.cursor.line = window.modeState.help.selectedIndex
  of mskDiffViewer:
    window.cursor.line = window.modeState.diffViewer.selectedIndex
  of mskDebug:
    window.cursor.line = window.modeState.debug.selectedIndex
  of mskBufferManager:
    window.cursor.line = window.modeState.bufferManager.selectedIndex
  of mskBookmarkManager:
    window.cursor.line = window.modeState.bookmarkManager.selectedIndex + 1
  of mskBackupManager:
    window.cursor.line = window.modeState.backupManager.selectedIndex + 1
  of mskRecoveryManager:
    window.cursor.line = window.modeState.recoveryManager.selectedIndex + 1
  of mskReferences:
    window.cursor.line = window.modeState.references.selectedIndex + 1
  of mskDocumentSymbol:
    window.cursor.line = window.modeState.documentSymbol.selectedIndex + 1
  of mskCallHierarchy:
    window.cursor.line = window.modeState.callHierarchy.selectedIndex + 1
  of mskRecentFile:
    window.cursor.line = window.modeState.recentFile.selectedIndex + 1
  else:
    return
  window.cursor.column = 0

proc computeWindowLayout(
    e: Editor, window: EditorWindow, i, maxBottomY, tabLineOffset: int
): WindowLayout =
  ## Compute a window's layout metrics. Shared by `advanceLayoutForFrame` (to
  ## feed the viewport pass) and `renderSplitView` (to paint); calling it in both
  ## phases is cheap and produces identical results.
  let
    lineNumOffset = calculateLineNumOffset(window.buffer, e.showLineNumbers)
    windowBottomY = window.viewport.y + window.viewport.height
    isBottomWindow = (windowBottomY == maxBottomY)
    isActiveWindow = (i == e.windowManager.activeWindowIndex)
    reservedLines = e.calculateReservedLines(isBottomWindow)
    # Persistent scroll (topLine) uses the steady reserve so a transiently grown
    # command-line area does not ratchet the view up; the screen-cursor clamp
    # shares the same reserve (see steadyReservedLines) so the two agree.
    adjustHeight = max(
      1, window.viewport.height - e.steadyReservedLines(isBottomWindow) - tabLineOffset
    )
    textAreaWidth = e.textAreaWidth(window, lineNumOffset)
    # Utility windows (Filer / Help / BufferManager / ...) render in no-wrap mode
    # regardless of the global lineWrap setting.
    effectiveLineWrap = effectiveLineWrap(e.lineWrap, window.mode)
    # For overlay modes (Command, Search, Rename) over the active window, paint
    # the underlying base mode as background.
    renderMode =
      if isActiveWindow and e.state.hasOverlay: e.state.baseMode else: window.mode
  WindowLayout(
    lineNumOffset: lineNumOffset,
    isBottomWindow: isBottomWindow,
    isActiveWindow: isActiveWindow,
    reservedLines: reservedLines,
    adjustHeight: adjustHeight,
    textAreaWidth: textAreaWidth,
    effectiveLineWrap: effectiveLineWrap,
    renderMode: renderMode,
  )

proc syncDiffViewerBuffer(e: Editor, window: EditorWindow) =
  ## Rebuild a diff viewer buffer when the theme changed, or when a resize
  ## gave it a text width that actually changes what is drawn. The unified
  ## buffer is width-independent and re-running the whole diff is expensive.
  let dvState = window.modeState.diffViewer
  let textWidth = e.diffViewerTextWidth(window, dvState)
  if dvState.needsRebuild(textWidth):
    window.setView(dvState.refreshDiffTextBuffer(textWidth))
  else:
    dvState.renderedWidth = textWidth

proc syncFileTreeBuffer(e: Editor, window: EditorWindow) =
  ## Cut names at the window's current width, so a tree widened by `:only` or a
  ## resize uses the room it has.
  let ftState = window.modeState.fileTree
  if ftState.width != window.viewport.width:
    ftState.width = window.viewport.width
    window.setView(ftState.createFileTreeTextBuffer(e.config.filer.showIcons))
    ftState.needsBufferRefresh = false

proc commandAreaTopY(area: Rect, e: Editor): int =
  ## Top row of the command-line area, grown or not.
  area.y + area.height - min(e.state.commandLineAreaHeight(area.width), area.height)

proc advanceLayoutForFrame*(e: Editor, area: Rect, wasResized: bool) =
  ## Advance per-frame window-layout state so the draw pass can be a read-only
  ## projection: rebuild the layout on resize, sync selection-list cursors,
  ## adjust each viewport to follow its cursor, and set the screen cursor and
  ## visibility. Config positions its own cursor inline with its specialized
  ## draw (see renderConfig), so it is skipped here.

  # If terminal was resized, rebuild window layout.
  if wasResized and e.screenSize.prevWidth > 0 and e.screenSize.prevHeight > 0 and
      e.screenSize.width > 0 and e.screenSize.height > 0:
    e.windowManager.resizeWindows(
      e.screenSize.width, e.screenSize.height, e.screenSize.prevWidth,
      e.screenSize.prevHeight, e.windowStatus,
    )

  e.syncBufferListings()

  let
    maxBottomY = findMaxBottomY(e.windowManager.windows)
    tabLineOffset = if e.showTabLine: TabLineHeight else: 0
  var activeCursorInViewport = true

  for i, window in e.windowManager.windows:
    if window.modeState.kind == mskDiffViewer:
      e.syncDiffViewerBuffer(window)
    elif window.modeState.kind == mskFileTree:
      e.syncFileTreeBuffer(window)
    let layout = e.computeWindowLayout(window, i, maxBottomY, tabLineOffset)
    # Mirror a selection-list mode's selected index onto the cursor *before* the
    # viewport pass so the viewport tracks the selection on the same frame
    # (e.g. resuming a long backup list after closing a diff). No-op for modes
    # whose modeState isn't a selection list.
    window.syncSelectionCursor()
    if window.modeState.kind == mskConfig:
      # Config has no TextBuffer; scroll the shared viewport directly.
      # Refresh rows for live values; a dropped edit is left to the key path.
      discard window.modeState.config.refreshItems(e.state)
      let
        visible = max(
          1,
          window.viewport.height - e.steadyReservedLines(layout.isBottomWindow) -
            tabLineOffset,
        )
        selected = window.modeState.config.selectedIndex
      if selected < window.viewport.topLine:
        window.viewport.topLine = selected
      elif selected >= window.viewport.topLine + visible:
        window.viewport.topLine = selected - visible + 1
      if window.viewport.topLine < 0:
        window.viewport.topLine = 0
    elif window.viewport.detachedFromCursor:
      e.clampDetachedViewport(window, layout)
      if layout.isActiveWindow:
        activeCursorInViewport = e.cursorIsInViewport(window, layout)
    else:
      adjustViewportForCursor(
        window.viewport, window.cursor, layout.adjustHeight, layout.textAreaWidth,
        layout.effectiveLineWrap, window.buffer, e.tabStop, window.wrapCountCache,
        window.cursorOnTabEnd,
      )

  # Set screen cursor to active window position.
  if e.windowManager.activeWindowIndex < e.windowManager.windows.len:
    # Terminal-Input takes its screen cursor from the grid, below; Config
    # positions it at the edit field during the draw. Skip the standard
    # buffer-cursor calculation that would overwrite them.
    let
      isTerminalInput =
        when defined(moe.embedded):
          false
        else:
          e.activeWindow.mode == EditorMode.Terminal
      isConfig = e.activeWindow.mode == EditorMode.Config

    if not isTerminalInput and not isConfig:
      e.setActiveWindowScreenCursor(e.activeWindow)

    # Set cursor visibility based on mode. Terminal sets cursorVisible from the
    # grid below; Config in its render function (the draw-side exception).
    case e.activeWindow.mode
    of EditorMode.Filer:
      e.state.cursorVisible = e.state.hasOverlay
    of EditorMode.Config:
      discard
    of EditorMode.BufferManager, EditorMode.BookmarkManager, EditorMode.Help,
        EditorMode.BackupManager, EditorMode.RecoveryManager, EditorMode.DiffViewer,
        EditorMode.Debug, EditorMode.References, EditorMode.DocumentSymbol,
        EditorMode.CallHierarchy, EditorMode.RecentFile, EditorMode.FileTree:
      # Show cursor when an overlay (command/search/rename) is active
      e.state.cursorVisible = e.state.hasOverlay
    of EditorMode.Terminal:
      discard
    else:
      # Normal, Insert, Visual, etc. - cursor should be visible
      e.state.cursorVisible = e.state.hasOverlay or activeCursorInViewport

  # Screen-cursor override. Higher-priority owners set the cursor last, so the
  # final precedence is tempMessage > picker > overlay > window (matching the former
  # draw-order of renderWrappedInput / renderTempMessages). Config (in its
  # render proc) and Terminal (below) defer to these.
  let width = area.width
  if e.state.isPickerOverlay:
    # In the picker's prompt, which its list keeps the selection shown under;
    # hidden with the picker on a screen with no room for it.
    let layout = e.state.pickerScreenLayout(width, area.height)
    e.state.picker.keepSelectionVisible(layout.list.height)
    if layout.shown:
      let (query, cursor) = e.state.input.line.shownPromptLine
      e.state.screenCursor.x =
        layout.prompt.x + promptScroll(query, cursor, layout.prompt.width).cursorX
      e.state.screenCursor.y = layout.prompt.y
    else:
      e.state.cursorVisible = false
  elif e.state.hasOverlay:
    let
      areaTopY = area.commandAreaTopY(e)
      areaH = area.y + area.height - areaTopY
      (text, cursorChar) = e.state.overlayInput()
      (totalRows, cRow, cCol) = wrappedInputGrid(text, cursorChar, width)
      firstRow = max(0, min(cRow, totalRows - areaH))
    e.state.screenCursor.x = area.x + cCol
    e.state.screenCursor.y = areaTopY + (cRow - firstRow)

  if e.state.ui.tempMessages.len > 0:
    # After the prompt, as Vim places it.
    let
      lineCount = e.state.ui.tempMessages.len
      rows = tempMessageRows(area.height)
      top = clamp(e.state.ui.tempMessagesTop, 0, lastTempMessageTop(lineCount, rows))
    e.state.screenCursor.x =
      min(tempMessagePrompt(top, lineCount, rows).len, max(0, width - 1))
    e.state.screenCursor.y = area.height - 1

  # Last, as when the draw placed it: the grid's cursor defers to the overlay
  # and the temp messages placed above.
  when not defined(moe.embedded):
    let active = e.windowManager.activeWindowIndex
    if active < e.windowManager.windows.len:
      let
        window = e.windowManager.windows[active]
        layout = e.computeWindowLayout(window, active, maxBottomY, tabLineOffset)
      if layout.renderMode == EditorMode.Terminal:
        e.placeTerminalCursor(window, layout.isBottomWindow, tabLineOffset)

proc advanceLayoutForFrame*(e: Editor, buffer: Buffer, wasResized: bool) =
  ## `advanceLayoutForFrame` for the area of `buffer`.
  e.advanceLayoutForFrame(buffer.area, wasResized)

proc statusBuffers*(e: Editor, window: EditorWindow): StatusBuffers =
  ## What the status line of `window` reads. It stands for the tab it shows,
  ## since Terminal-Normal's copy has no name or path of its own, else for what
  ## it draws (a viewer, the FileTree sidebar).
  let
    tab = e.tabBuffer(window)
    showsTab = e.isShowingTab(window, tab.id)
  # Only Terminal-Normal draws a copy of its tab; a text tab is drawn itself.
  assert not showsTab or window.buffer == tab or window.modeState.kind == mskTerminal
  StatusBuffers(view: window.buffer, shown: if showsTab: tab else: window.buffer)

proc renderSplitView*(e: Editor, buffer: var Buffer) =
  ## Paint the split window view. Read-only: viewport scrolling, selection-list
  ## cursor sync, and screen cursor/visibility are advanced beforehand in
  ## `advanceLayoutForFrame`; this proc only draws.

  let
    maxBottomY = findMaxBottomY(e.windowManager.windows)
    tabLineOffset = if e.showTabLine: TabLineHeight else: 0
    recording = e.state.pendingInput.macroState.recordingLabel

  for i, window in e.windowManager.windows:
    let layout = e.computeWindowLayout(window, i, maxBottomY, tabLineOffset)

    # Render tab line for this window if enabled.
    # Resolve the window's per-window tab list (BufferIds) to TextBuffer refs.
    # Stale ids (deleted buffers) are skipped silently.
    if e.showTabLine:
      let buffersToShow = e.drawnTabs(window)
      # A swapped-in view (Terminal-Normal's snapshot) is unregistered, so the
      # tab to mark current is not `window.buffer`. A viewer's window shows no
      # tab at all, so none is current.
      let current =
        if window.viewerEntry.isSome:
          none(BufferId)
        else:
          some(e.tabBuffer(window).id)
      renderWindowTabLine(
        buffersToShow, current, window.mode, buffer, window.viewport.y,
        window.viewport.x, window.viewport.width, e.showTabLine, layout.isActiveWindow,
      )

    # Render based on mode - some special modes support per-window rendering.
    # Selection-list modes (Filer/Help/managers/viewers) share one path and
    # render normally; their cursor was already synced from the selected index
    # in advanceLayoutForFrame. Config and Terminal-Input are the only modes
    # that need a dedicated render proc.
    case layout.renderMode
    of EditorMode.Filer, EditorMode.FileTree, EditorMode.Help, EditorMode.BufferManager,
        EditorMode.BookmarkManager, EditorMode.BackupManager,
        EditorMode.RecoveryManager, EditorMode.DiffViewer, EditorMode.Debug,
        EditorMode.References, EditorMode.DocumentSymbol, EditorMode.CallHierarchy,
        EditorMode.RecentFile:
      e.renderWindow(
        buffer, window, layout.lineNumOffset, layout.isBottomWindow,
        layout.isActiveWindow, tabLineOffset,
      )
    of EditorMode.Config:
      # Config supports per-window rendering
      e.renderConfig(
        buffer, window, layout.isBottomWindow, layout.isActiveWindow, tabLineOffset
      )
    of EditorMode.Terminal:
      when defined(moe.embedded):
        e.renderWindow(
          buffer, window, layout.lineNumOffset, layout.isBottomWindow,
          layout.isActiveWindow, tabLineOffset,
        )
      else:
        e.renderTerminal(buffer, window, layout.isBottomWindow, tabLineOffset)
    else:
      # Normal buffer rendering (Normal, Insert, Visual, Command, Search, etc.)
      e.renderWindow(
        buffer, window, layout.lineNumOffset, layout.isBottomWindow,
        layout.isActiveWindow, tabLineOffset,
      )

    if e.windowStatus == wsEveryWindow:
      let statusLineY = max(
        window.viewport.y,
        bottomStatusLineY(
          window.viewport.y + window.viewport.height, layout.reservedLines
        ),
      )
      let statusBuffers = e.statusBuffers(window)
      e.state.renderWindowStatusLine(
        statusBuffers,
        buffer,
        statusLineY,
        window.viewport.x,
        window.viewport.width,
        layout.isActiveWindow,
        window.shownMode,
        window.cursor,
        e.config.statusLine,
        e.owesPreservedWork(statusBuffers.shown),
        recording,
      )

    e.renderWindowSeparator(buffer, window, layout.isBottomWindow)

proc renderWrappedInput(
    buffer: var Buffer,
    areaTopY, areaH, width: int,
    text: string,
    grid: tuple[totalRows, cursorRow, cursorCol: int],
) =
  ## Render overlay input text wrapped across the command-line area. When the
  ## input exceeds the area (height cap), scrolls within the wrap grid keeping
  ## the cursor row visible, biased to the tail like Vim. Read-only: the screen
  ## cursor is placed in advanceLayoutForFrame from the same wrap grid.
  let
    style = commandStyle()
    (totalRows, cRow, _) = grid
    firstRow = max(0, min(cRow, totalRows - areaH))

  # Walk the wrap segments once and draw the visible ones. Same grid as
  # wrappedInputRowCount/wrappedInputCursor: shared boundary rule
  # (startsNewWrapSegment inside displayWidthSubstrFromByte) and tab stop.
  var
    bytePos = 0
    row = 0
  while bytePos < text.len and row < firstRow + areaH:
    let (_, _, endByte) =
      displayWidthSubstrFromByte(text, bytePos, width, InputWrapTabStop)
    if row >= firstRow:
      buffer.setString(
        buffer.area.x, areaTopY + (row - firstRow), text[bytePos ..< endByte], style
      )
    bytePos = endByte
    row.inc

const
  PendingKeysWidth = 10 ## Columns the pending keys take, as Vim's SHOWCMD_COLS
  PendingKeysArea = PendingKeysWidth + 1 ## With the last column, left blank

proc lastColumns(text: string, width: int): string =
  ## The end of `text`, `width` columns at most.
  var
    start = text.len
    used = 0
  while start > 0:
    let
      (r, size) = lastRune(text, start - 1)
      w = r.charWidth
    if used + w > width:
      break
    used += w
    start -= size
  text[start ..^ 1]

proc renderPendingKeys(buffer: var Buffer, y: int, keys: string) =
  ## The end of `keys` at the right of the command line, as Vim's showcmd, over
  ## what the row shows and a blank column before them.
  let
    room = min(PendingKeysWidth, buffer.area.width - 1)
    x = buffer.area.x + max(0, buffer.area.width - PendingKeysArea)
  buffer.fill(
    Rect(x: x - 1, y: y, width: PendingKeysArea + 1, height: 1),
    cell(" ", commandStyle()),
  )
  buffer.setString(x, y, sanitizeForDisplay(keys).lastColumns(room), commandStyle())

proc renderBottomLines*(e: Editor, buffer: var Buffer) =
  ## Render status line and the command-line area at the bottom of the screen.
  ## The area sits below the windows, a single row in the steady state. Wrapped
  ## overlay input and multi-line status messages grow it upward over the bottom
  ## windows, pushing the status line up with it.
  let
    width = buffer.area.width
    screenBottomY = buffer.area.y + buffer.area.height - 1
    areaTopY = buffer.area.commandAreaTopY(e)
    areaH = screenBottomY - areaTopY + 1
    recording = e.state.pendingInput.macroState.recordingLabel
    pendingKeys = e.pendingKeys

  # Per-window status lines are rendered in renderSplitView instead.
  if e.windowStatus == wsBottomWindows:
    let statusY = bottomStatusLineY(
      findMaxBottomY(e.windowManager.windows), e.calculateReservedLines(true)
    )
    if statusY >= buffer.area.y:
      let statusBuffers = e.statusBuffers(e.activeWindow)
      e.state.renderStatusLine(
        statusBuffers,
        buffer,
        statusY,
        e.config.statusLine,
        e.owesPreservedWork(statusBuffers.shown),
        recording,
      )

  # The whole area in one style, whatever fills it
  buffer.fill(
    Rect(x: buffer.area.x, y: areaTopY, width: width, height: areaH),
    cell(" ", commandStyle()),
  )

  if e.state.ui.waitNotice.len > 0:
    # Over the `:w` that started the wait, which stays open while it runs.
    buffer.setString(
      buffer.area.x,
      screenBottomY,
      sanitizeForDisplay(e.state.ui.waitNotice),
      commandStyle(),
    )
  elif e.state.hasOverlay:
    let
      (text, cursorChar) = e.state.overlayInput()
      grid = wrappedInputGrid(text, cursorChar, width)
    renderWrappedInput(buffer, areaTopY, areaH, width, text, grid)

    # Render command completion popup if active
    if e.state.isCommandOverlay and e.state.commandCompletionManager.isActive() and
        not e.hostPopupMenus:
      let popupPos = calculateCommandPopupPosition(
        cursorChar - 1, # Past the `:`
        buffer.area.width,
        buffer.area.height,
        e.state.commandCompletionManager.menu.entries,
        e.state.commandCompletionManager.menu.maxVisible,
        e.state.commandCompletionManager.argStartX,
        bottomAreaRows = e.state.bottomAreaHeight(width),
      )
      renderCommandCompletionPopup(
        buffer, e.state.commandCompletionManager.menu, popupPos
      )
    if pendingKeys.len > 0:
      buffer.renderPendingKeys(screenBottomY, pendingKeys)
  else:
    let lineCount = e.state.statusMessageLineCount()
    if lineCount == 1:
      buffer.setString(
        buffer.area.x,
        screenBottomY,
        sanitizeForDisplay(e.state.statusMessage),
        commandStyle(),
      )
    elif lineCount > 1:
      # Multi-line: render the last areaH message lines into the grown area
      let
        allLines = e.state.statusMessage.split('\n')
        lines =
          if allLines.len > areaH:
            allLines[allLines.len - areaH .. ^1]
          else:
            allLines
      for i, line in lines:
        buffer.setString(
          buffer.area.x, areaTopY + i, sanitizeForDisplay(line), commandStyle()
        )
    elif not e.showStatusLine and recording.len > 0 and
        charDisplayWidth(recording) <= width:
      # With no status line to carry it, it takes the command line as in Vim
      buffer.setString(buffer.area.x, screenBottomY, recording, commandStyle())
    if pendingKeys.len > 0:
      buffer.renderPendingKeys(screenBottomY, pendingKeys)

proc renderTempMessages*(e: Editor, buffer: var Buffer) =
  ## Render temporary messages at the bottom of screen (like Vim's :jumps output)
  ## Overwrites the buffer content from bottom up, with a border at top
  if e.state.ui.tempMessages.len == 0:
    return

  let
    messages = e.state.ui.tempMessages
    rows = tempMessageRows(buffer.area.height)
    top = clamp(e.state.ui.tempMessagesTop, 0, lastTempMessageTop(messages.len, rows))
    shown = min(messages.len, rows)
    # +2 for the border line and the prompt
    startY = max(0, buffer.area.height - (shown + 2))
    borderLine = " ".repeat(max(0, buffer.area.width))
    whiteBorderStyle = getThemeStyle(EditorColorPairIndex.tempMessageBorder)
    theNormalStyle = normalStyle()

  # Clear the area where messages will be displayed
  for y in startY ..< buffer.area.height:
    buffer.setString(
      buffer.area.x, y, " ".repeat(max(0, buffer.area.width)), theNormalStyle
    )

  # Render border line at top (white background)
  buffer.setString(buffer.area.x, startY, borderLine, whiteBorderStyle)

  # Render each message line
  for i in 0 ..< shown:
    let y = startY + 1 + i # +1 to skip border
    buffer.setString(
      buffer.area.x, y, sanitizeForDisplay(messages[top + i]), theNormalStyle
    )

  # Render the prompt on the last line
  let
    promptY = buffer.area.height - 1
    prompt = tempMessagePrompt(top, messages.len, rows)
  buffer.setString(buffer.area.x, promptY, prompt, commandStyle())
  # Read-only: the screen cursor for this prompt is placed in
  # advanceLayoutForFrame.

proc renderCodeLensPicker*(e: Editor, buffer: var Buffer) =
  ## Render CodeLens picker popup when multiple items are available
  if not e.state.lspCache.codeLensPicker.isActive or
      e.state.lspCache.codeLensPicker.items.len == 0:
    return

  let
    items = e.state.lspCache.codeLensPicker.items
    selectedIdx = e.state.lspCache.codeLensPicker.selectedIndex
    scrollOffset = e.state.lspCache.codeLensPicker.scrollOffset
    maxVisibleItems = e.state.lspCache.codeLensPicker.maxVisibleItems

  # Calculate how many items to actually show
  let visibleCount = min(maxVisibleItems, items.len - scrollOffset)

  # Check if scroll indicators are needed
  let hasMoreAbove = scrollOffset > 0
  let hasMoreBelow = scrollOffset + visibleCount < items.len

  # Calculate popup dimensions using display width for multi-byte characters
  var maxDisplayWidth = 0
  for item in items:
    let w = displayWidth(item.title)
    if w > maxDisplayWidth:
      maxDisplayWidth = w
  # Add padding (2 chars each side) + number prefix (3 chars: "N. ") and limit to screen width
  let contentWidth = max(1, min(maxDisplayWidth + 2 + 3, buffer.area.width - 6))
  let popupWidth = contentWidth + 2 # +2 for border

  let popupHeight = visibleCount + 2 # +2 for border

  let bottomReserve = e.state.bottomAreaHeight(buffer.area.width)

  let popupRect = placeBelowCursor(
    e.state.screenCursor.x,
    e.state.screenCursor.y,
    popupWidth,
    popupHeight,
    initScreen(buffer.area.width, buffer.area.height, bottomReserve),
  )
  let popupX = popupRect.x
  let popupY = popupRect.y

  # Define styles (derived from the current theme)
  let
    borderStyle = getThemeStyle(EditorColorPairIndex.popupWindowBorder)
    popupNormalStyle = getThemeStyle(EditorColorPairIndex.popupWindow)
    selectedStyle = getThemeStyle(EditorColorPairIndex.popupWinCurrentLine)
    scrollIndicatorStyle = getThemeStyle(EditorColorPairIndex.popupWindowScrollBar)

  # Draw top border with scroll indicator if needed
  if popupY >= 0 and popupY < buffer.area.height:
    buffer.setString(popupX, popupY, "┌", borderStyle)
    for x in 1 ..< popupWidth - 1:
      if popupX + x < buffer.area.width:
        buffer.setString(popupX + x, popupY, "─", borderStyle)
    # Show scroll up indicator in top-right corner
    if hasMoreAbove and popupX + popupWidth - 2 < buffer.area.width:
      buffer.setString(popupX + popupWidth - 2, popupY, "▲", scrollIndicatorStyle)
    if popupX + popupWidth - 1 < buffer.area.width:
      buffer.setString(popupX + popupWidth - 1, popupY, "┐", borderStyle)

  # Draw visible items (based on scroll offset)
  for displayIdx in 0 ..< visibleCount:
    let itemIdx = scrollOffset + displayIdx
    if itemIdx >= items.len:
      break

    let item = items[itemIdx]
    let y = popupY + 1 + displayIdx
    if y >= buffer.area.height - 1:
      break

    let style = if itemIdx == selectedIdx: selectedStyle else: popupNormalStyle

    # Left border
    buffer.setString(popupX, y, "│", borderStyle)

    # Fill background first
    for x in 1 ..< popupWidth - 1:
      if popupX + x < buffer.area.width:
        buffer.setString(popupX + x, y, " ", style)

    # Draw number prefix for items 1-9
    var textX = popupX + 2
    if itemIdx < 9:
      let numStr = $(itemIdx + 1) & "."
      var numStyle = getThemeStyle(EditorColorPairIndex.popupWindowScrollBar)
      numStyle.bg = style.bg
      numStyle.modifiers = numStyle.modifiers + style.modifiers
      buffer.setString(textX, y, numStr, numStyle)
      textX += 2
      buffer.setString(textX, y, " ", style)
      textX += 1

    # Draw item text with proper multi-byte character handling
    let maxTextX = popupX + popupWidth - 2
    var currentWidth = 0
    # Adjust maxContentWidth for number prefix (3 chars: "N. ")
    let prefixWidth = if itemIdx < 9: 3 else: 0
    let maxContentWidth = contentWidth - 2 - prefixWidth
      # Leave space for padding and prefix

    for rune in item.title.runes:
      # Never write C0/C1 control characters to a terminal cell raw; the
      # substitution preserves display width.
      let cellRune = sanitizeCellRune(rune)
      let runeW = runeWidth(cellRune)
      # Check if we need to truncate (leave space for ellipsis)
      if currentWidth + runeW > maxContentWidth - 1 and
          currentWidth + runeW < displayWidth(item.title):
        # Add ellipsis and stop
        if textX < maxTextX and textX < buffer.area.width:
          buffer.setString(textX, y, "…", style)
        break

      if textX + runeW <= maxTextX and textX < buffer.area.width:
        buffer.setString(textX, y, $cellRune, style)
        textX += runeW
        currentWidth += runeW
      else:
        break

    # Right border
    if popupX + popupWidth - 1 < buffer.area.width:
      buffer.setString(popupX + popupWidth - 1, y, "│", borderStyle)

  # Draw bottom border with scroll indicator if needed
  let bottomY = popupY + visibleCount + 1
  if bottomY < buffer.area.height:
    buffer.setString(popupX, bottomY, "└", borderStyle)
    for x in 1 ..< popupWidth - 1:
      if popupX + x < buffer.area.width:
        buffer.setString(popupX + x, bottomY, "─", borderStyle)
    # Show scroll down indicator in bottom-right corner
    if hasMoreBelow and popupX + popupWidth - 2 < buffer.area.width:
      buffer.setString(popupX + popupWidth - 2, bottomY, "▼", scrollIndicatorStyle)
    if popupX + popupWidth - 1 < buffer.area.width:
      buffer.setString(popupX + popupWidth - 1, bottomY, "┘", borderStyle)
