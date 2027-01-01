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

## Pure layout/geometry calculations for editor windows.
## These procs are side-effect-free helpers used by both the window
## management layer and the rendering layer.

import std/options

import types/editor_types, render_utils, buffer/core, visible_rows
import diff_viewer, filetree, types/diff_viewer_types, pending_input, key_router

proc windowStatus*(e: Editor): WindowStatus =
  ## Which windows draw a status line.
  if not e.showStatusLine:
    wsNone
  elif e.multiStatusLine:
    wsEveryWindow
  else:
    wsBottomWindows

proc windowArea*(e: Editor): WindowArea =
  ## Where the windows tile on the screen now.
  windowArea(e.screenSize.width, e.screenSize.height, e.showTabLine)

proc steadyReservedLines*(e: Editor, isBottomWindow: bool): int =
  ## Rows of the viewport without text, stable against transient command-line
  ## growth (wrapped input, multi-line messages).
  ## The viewport scroll and the screen-cursor clamp must share this; clamping
  ## with the dynamic reserve instead flings a bottom-row cursor to (0, 0).
  windowStatusRows(e.windowStatus, isBottomWindow)

proc isBottomWindow(e: Editor, window: EditorWindow): bool =
  ## Whether `window` is at the bottom of its own tab page. A hidden one keeps
  ## the size it was last laid out at.
  let page = e.tabPageOf(window)
  (if page.isNil: e.windowManager else: page).windows.reachesBottom(window)

proc steadyReservedLines*(e: Editor, window: EditorWindow): int =
  ## `steadyReservedLines` of `window` where it sits in its tab page.
  e.steadyReservedLines(e.isBottomWindow(window))

proc textRows*(e: Editor, window: EditorWindow): int =
  ## Rows `window` scrolls its text in, stable as `steadyReservedLines` is.
  max(1, window.viewport.height - e.steadyReservedLines(window))

proc updateViewportReservedLines*(e: Editor) =
  ## Recompute the reserve motions scroll with from the current status line
  ## configuration and window layout. Steady: motion scrolling is persistent
  ## geometry and must match the scroll authority and screen cursor, not flap
  ## with a transient status message.
  let
    hasWindows =
      e.windowManager.windows.len > 0 and
      e.windowManager.activeWindowIndex < e.windowManager.windows.len
    reservedLines =
      if hasWindows:
        e.steadyReservedLines(e.activeWindow)
      else:
        e.steadyReservedLines(true)
  e.state.windowDisplay.viewportReservedLines = reservedLines

proc commandLineAreaHeight*(e: Editor, width: int): int =
  ## Rows of the command-line area as drawn: the question the next key answers
  ## takes one, whatever message it covers.
  if not e.state.hasOverlay and e.keyRouter.registry.question.len > 0:
    CommandRowHeight
  else:
    e.state.commandLineAreaHeight(width)

proc bottomAreaHeight*(e: Editor, width: int): int =
  ## Rows from the bottom of the screen a popup has to stay above: the
  ## command-line area and the status line right above it.
  e.commandLineAreaHeight(width) + (if e.state.showStatusLine: 1 else: 0)

proc calculateReservedLines*(e: Editor, isBottomWindow: bool = true): int =
  ## Rows of the viewport without text: `steadyReservedLines` plus, for a bottom
  ## window, what a grown command-line area (wrapped overlay input, multi-line
  ## status messages) overlaps.
  result = e.steadyReservedLines(isBottomWindow)
  if isBottomWindow:
    result += e.commandLineAreaHeight(e.screenSize.width) - CommandRowHeight

proc terminalContentRows*(e: Editor, window: EditorWindow, isBottomWindow: bool): int =
  ## Rows available for a terminal grid in a window. Shared by renderTerminal
  ## and calculateTerminalAreaDimensions so the rendered grid and the PTY size
  ## can never diverge.
  ## Deliberately steady, not dynamic: PTY resize sends SIGWINCH to the
  ## shell, so transient command-line growth must not flap the PTY size.
  window.viewport.height - e.steadyReservedLines(isBottomWindow)

proc calculateTerminalAreaDimensions*(
    e: Editor, window: EditorWindow
): tuple[cols, rows: int] =
  ## Compute the correct PTY cols/rows for a terminal in the given window.
  let isBottomWindow = e.isBottomWindow(window)
  result = (
    cols: window.viewport.width,
    rows: max(1, e.terminalContentRows(window, isBottomWindow)),
  )

proc minimumTerminalAreaDimensions*(
    e: Editor, id: BufferId
): Option[tuple[cols, rows: int]] =
  ## The smallest grid every window of the current tab page showing the session
  ## parked on `id` can display, or none when none there shows it: a session
  ## shown only in another tab page is in the background, as a hidden one.
  ##
  ## Several windows can show one session (`:b N`, `:bd` successor). The
  ## minimum fits them all; the largest size would clip prompts in smaller
  ## windows.
  ##
  ## Browsing windows (Terminal-Normal) vote too, so entering and leaving the
  ## scrollback does not resize the PTY under the child. A window a viewer has
  ## covered does not, as it no longer shows the grid.
  var found = false
  var cols, rows: int
  for window in e.windowManager.windows:
    if window.modeState.kind == mskTerminal and window.tabBufferId == id:
      let (windowCols, windowRows) = e.calculateTerminalAreaDimensions(window)
      if found:
        cols = min(cols, windowCols)
        rows = min(rows, windowRows)
      else:
        cols = windowCols
        rows = windowRows
        found = true

  if found:
    some((cols: cols, rows: rows))
  else:
    none(tuple[cols, rows: int])

proc calculateSidebarWidth*(e: Editor, window: EditorWindow): int =
  ## Calculate the width occupied by the sidebar (0 if disabled).
  sidebarWidthFor(window, e.showSidebar)

proc calculateScrollbarWidth*(e: Editor, window: EditorWindow): int =
  ## Calculate the width occupied by the scrollbar (0 if disabled or non-edit mode)
  scrollbarWidthFor(window, e.scrollbar, e.scrollbarWidth)

proc gutterWidth*(e: Editor, window: EditorWindow): int =
  ## Sidebar + line-number width: the X offset of the text area's first column.
  e.calculateSidebarWidth(window) +
    calculateLineNumOffset(window.buffer, e.showLineNumbers)

proc viewportOffsetFor*(e: Editor, window: EditorWindow, lineNumOffset: int): int =
  ## Everything in the window that is not text: line number + sidebar +
  ## scrollbar. Takes the line-number width the caller is drawing with.
  lineNumOffset + e.calculateSidebarWidth(window) + e.calculateScrollbarWidth(window)

proc viewportOffsetFor*(e: Editor, window: EditorWindow): int =
  ## `viewportOffsetFor` with the window's own line-number width.
  viewportOffsetFor(
    window.buffer, window, e.showLineNumbers, e.showSidebar, e.scrollbar,
    e.scrollbarWidth,
  )

proc textAreaWidth*(e: Editor, window: EditorWindow, lineNumOffset: int): int =
  ## Cells the window leaves for text. Single source for the renderer, the
  ## screen-cursor pass and the mouse hit-test.
  textAreaWidthFor(window.viewport.width, e.viewportOffsetFor(window, lineNumOffset))

proc textAreaWidth*(e: Editor, window: EditorWindow): int =
  ## `textAreaWidth` with the window's own line-number width.
  textAreaWidthFor(window.viewport.width, e.viewportOffsetFor(window))

proc textAreaWidthForRows*(
    e: Editor, window: EditorWindow, lineCount: int, isUtilityBuffer: bool = false
): int =
  ## Text width a buffer with `lineCount` lines would get in `window`, so a
  ## generated buffer can be sized before it exists. `isUtilityBuffer` mirrors
  ## `calculateLineNumOffset`: utility buffers get no line-number gutter.
  let lineNumOffset =
    if isUtilityBuffer:
      0
    else:
      lineNumberOffsetFor(lineCount, e.showLineNumbers)
  textAreaWidthFor(window.viewport.width, e.viewportOffsetFor(window, lineNumOffset))

proc diffViewerTextWidth*(
    e: Editor, window: EditorWindow, state: DiffViewerState
): int =
  ## Text width for the diff viewer's effective presentation. The gutter
  ## depends on the row count, and the side-by-side buffer has fewer rows than
  ## the unified one: measuring the wrong count leaves the rightmost column
  ## outside the buffer. The lazy rows must be materialized for the same
  ## reason, or the first side-by-side frame measures an empty `sideRows`.
  if state.viewMode == dvmSideBySide:
    state.ensureSideRows()
    let sideBySideWidth = e.textAreaWidthForRows(window, max(1, state.sideRows.len))
    if sideBySideWidth >= SideBySideMinWidth:
      return sideBySideWidth
  e.textAreaWidthForRows(window, max(1, state.items.len))

proc showFileTree*(e: Editor, window: EditorWindow) =
  ## Draw the tree in `window` again. Another root is another listing.
  let
    tree = window.modeState.fileTree
    moved = tree.drawnRoot != tree.rootPath
    view = tree.createFileTreeTextBuffer(e.config.filer.showIcons)
  if moved:
    window.switchListing(view)
  else:
    discard window.redrawRows(view)
  tree.needsBufferRefresh = false

proc wrapWidth*(e: Editor, window: EditorWindow, lineNumOffset: int): int =
  ## `textAreaWidth` clamped to at least one cell: the `WrapCountCache` key.
  wrapWidthFor(window.viewport.width, e.viewportOffsetFor(window, lineNumOffset))

proc wrapWidth*(e: Editor, window: EditorWindow): int =
  ## `wrapWidth` with the window's own line-number width.
  wrapWidthFor(window.viewport.width, e.viewportOffsetFor(window))

proc renderedCellPos*(
    e: Editor, window: EditorWindow, lineText: string, column: int, onTabEnd = false
): tuple[row, cellX: int] =
  ## Row and display column where `column` of `lineText` is drawn, relative to
  ## the text area start, negative when scrolled off the left. `row` is the wrap
  ## segment index (always 0 without `lineWrap`). With wrap, tabs are expanded
  ## from the row's start, so two columns' `cellX` are only comparable when
  ## their `row` matches. With `onTabEnd`, a tab's last cell.
  let (wrapSeg, cellX) = textCell(
    lineText,
    column,
    e.lineWrap,
    e.wrapWidth(window),
    e.state.tabStop(window.buffer),
    window.viewport.leftCell,
    onTabEnd,
  )
  (row: wrapSeg, cellX: cellX)

proc rowLayoutFor*(
    e: Editor,
    buffer: TextBuffer,
    viewportWidth, gutterAndScrollbar: int,
    wrapCache: WrapCountCache,
): RowLayout =
  ## `RowLayout` for a window whose text area starts after `gutterAndScrollbar`
  ## cells, using the same wrap width the renderer wrapped at.
  initRowLayout(
    buffer,
    wrapCache,
    e.lineWrap,
    wrapWidthFor(viewportWidth, gutterAndScrollbar),
    e.state.tabStop(buffer),
  )

proc calculateWindowCursor*(
    e: Editor,
    buffer: TextBuffer,
    viewport: ViewPort,
    cursor: BufferPosition,
    gutterWidth: int,
    reservedLines: int,
    scrollbarWidth: int = 0,
    wrapCache: WrapCountCache = nil,
    onTabEnd = false,
): CursorPosition =
  ## Calculate screen cursor position for a window
  ## Returns the absolute screen coordinates
  ## `gutterWidth` is the sidebar + line-number width the text starts after.
  ## With `onTabEnd`, a cursor on a tab shows on its last cell.

  # Validate cursor is within buffer bounds
  if cursor.line < 0 or cursor.line >= buffer.len:
    return CursorPosition(x: viewport.x, y: viewport.y)

  # Cursor is above visible area
  if cursor.line < viewport.topLine:
    return CursorPosition(x: viewport.x, y: viewport.y)

  let
    rl = e.rowLayoutFor(buffer, viewport.width, gutterWidth + scrollbarWidth, wrapCache)
    visibleRows = viewport.height - reservedLines
    (wrapSeg, cellX) =
      rl.cursorCell(cursor.line, cursor.column, viewport.leftCell, onTabEnd)
    # `rowOfLine` stops once the walk passes the last visible row, so a cursor
    # far below the viewport costs O(visibleRows), not O(lines).
    screenY =
      rl.rowOfLine(viewport.topLine, viewport.topWrapOffset, cursor.line, visibleRows) +
      wrapSeg

  # Guard the lower bound too: with topWrapOffset > 0 a cursor on a segment
  # above the visible top computes a negative screenY.
  if screenY < 0 or screenY >= visibleRows:
    return CursorPosition(x: viewport.x, y: viewport.y)

  # A viewport not yet scrolled to the cursor shows it at the text start.
  CursorPosition(x: viewport.x + gutterWidth + max(0, cellX), y: viewport.y + screenY)
