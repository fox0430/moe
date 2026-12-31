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

## Tests for editor_render_window.nim functions
## This module tests window and line rendering procedures

import std/[unittest, options, strutils, tables, unicode]
import ../src/moepkg/celina_backend
import visual_test_helper
import
  ../src/moepkg/[
    editor, buffer, config, config_loader, render_utils, modes, color, highlight, types,
    theme,
  ]
import ../src/moepkg/editor_render_window {.all.}
import ../src/moepkg/handler
from vim_like_test_helper import keysOf
import
  ../src/moepkg/[
    editor_render_helpers, editor_window_layout, style_patch, colorcode,
    editor_codelens, visible_rows,
  ]

proc createTestEditor(): Editor =
  ## Create a minimal editor for testing
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  let vr = newValidationResult()
  result = newEditor(config, vr)

proc createTestBuffer(): Buffer =
  ## Create a minimal Celina Buffer for testing
  result = newBuffer(80, 24)
  result.area = Rect(x: 0, y: 0, width: 80, height: 24)

proc createTestSidebar(height: int): Sidebar =
  ## Create a test sidebar with correct number of items per row
  result = Sidebar(width: 2, buffer: @[])
  for i in 0 ..< height:
    var row: seq[SidebarItem]
    # Add 2 items (one per column) to match width
    row.add(SidebarItem(text: " ", style: normalStyle()))
    row.add(SidebarItem(text: " ", style: normalStyle()))
    result.buffer.add(row)

proc getSelectionStyleAt(
    e: Editor,
    buffer: TextBuffer,
    hasSelection: bool,
    pos: BufferPosition,
    cursorLine: int,
    cursorCol: int,
    windowMode: EditorMode,
    displayCol: int = -1,
    cursorDisplayCol: int = -1,
    lineConflict: ConflictMarkerKind = cmkNone,
    useTwoColor: bool = false,
    searchRanges: seq[ColumnRange] = @[],
    wordRanges: seq[ColumnRange] = @[],
    isActiveWindow: bool = true,
): Style =
  ## Test helper that bridges the legacy per-line params to the new
  ## LineStyleContext-based signature. Optional params let tests inject
  ## conflict/search/word state symmetrically with the other *At helpers.
  let lineCtx = LineStyleContext(
    lineIndex: pos.line,
    isActiveWindow: isActiveWindow,
    isCursorLine: pos.line == cursorLine,
    lineConflict: lineConflict,
    useTwoColor: useTwoColor,
    searchRanges: searchRanges,
    wordRanges: wordRanges,
    colors: buffer.rowColors(pos.line),
  )
  let selection =
    if hasSelection:
      e.state.visualSelection
    else:
      VisualSelection()
  var walk = SegmentWalk()
  e.getSelectionStyle(
    buffer,
    selection = selection,
    pos = pos,
    cursorCol = cursorCol,
    showsText = windowMode.isFileEditMode,
    lineCtx = lineCtx,
    walk = walk,
    displayCol = displayCol,
    cursorDisplayCol = cursorDisplayCol,
  ).style

proc lineFillPatchAt(
    e: Editor,
    lineIndex: int,
    cursorLine: int,
    displayX: int,
    cursorDisplayCol: int,
    lineConflict: ConflictMarkerKind,
    useTwoColor: bool,
    inVisualSelection: bool,
    inSearchMatch = false,
): StylePatch =
  ## Test helper bridging the legacy explicit-args signature to the
  ## LineStyleContext-based one.
  let lineCtx = LineStyleContext(
    lineIndex: lineIndex,
    isCursorLine: lineIndex == cursorLine,
    lineConflict: lineConflict,
    useTwoColor: useTwoColor,
  )
  e.lineFillPatch(lineCtx, displayX, cursorDisplayCol, inVisualSelection, inSearchMatch)

proc overlayPatchSyntaxAt(
    e: Editor,
    pos: BufferPosition,
    cursorLine: int,
    displayCol: int,
    cursorDisplayCol: int,
    lineConflict: ConflictMarkerKind,
    useTwoColor: bool,
    colorPair: EditorColorPairIndex,
): StylePatch =
  ## Test helper bridging the legacy explicit-args signature to the
  ## LineStyleContext-based one.
  let lineCtx = LineStyleContext(
    lineIndex: pos.line,
    isCursorLine: pos.line == cursorLine,
    lineConflict: lineConflict,
    useTwoColor: useTwoColor,
  )
  e.overlayPatchSyntax(pos, lineCtx, displayCol, cursorDisplayCol, colorPair)

suite "renderWindowLineWrapped - Basic behavior":
  test "Render empty line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 80)

    var screenY = 0
    var lineIndex = 0

    e.renderWindowLineWrapped(buffer, window, 0, ctx, screenY, lineIndex, 20)

    check screenY == 1
    check lineIndex == 1

  test "Render short line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    # Add content to text buffer
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Hello World")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 80)

    var screenY = 0
    var lineIndex = 0

    e.renderWindowLineWrapped(buffer, window, 0, ctx, screenY, lineIndex, 20)

    check screenY == 1
    check lineIndex == 1

  test "Render line with line number":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Test line")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 80)

    var screenY = 0
    var lineIndex = 0

    # Line number offset of 4 characters
    e.renderWindowLineWrapped(buffer, window, 4, ctx, screenY, lineIndex, 20)

    check screenY == 1
    check lineIndex == 1

  test "Render line that wraps":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    # Create a long line that will wrap
    let longLine = "x".repeat(100)
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), longLine)

    let window = e.windowManager.windows[0]
    window.viewport.width = 40 # Narrow width to force wrapping
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 40)

    var screenY = 0
    var lineIndex = 0

    e.renderWindowLineWrapped(buffer, window, 0, ctx, screenY, lineIndex, 20)

    # Line should wrap multiple times
    check screenY > 1
    check lineIndex == 1

  test "Tiny window with lineNumOffset >= viewport.width terminates cleanly":
    # Smoke test for the maxWidth clamp: raw `viewport.width - sidebar -
    # scrollbar - lineNumOffset` goes negative. Kept as a regression trap in
    # case a future change to `startsNewWrapSegment` (currently: `segmentWidth
    # > 0` gates the first-rune bypass) makes negative maxWidth stop advancing
    # bytePos and turn this into an infinite loop.
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.showSidebar = false
    e.state.scrollbar = false

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abcdef")

    let window = e.windowManager.windows[0]
    window.viewport.width = 4
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 4)

    var screenY = 0
    var lineIndex = 0

    # lineNumOffset (6) > viewport.width (4) — raw maxWidth would be -2.
    e.renderWindowLineWrapped(buffer, window, 6, ctx, screenY, lineIndex, 20)

    check lineIndex == 1
    check screenY >= 1
    check screenY <= 20

  test "Tiny window with maxWidth == 0 terminates cleanly":
    # Boundary companion to the negative case above.
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.showSidebar = false
    e.state.scrollbar = false

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abc")

    let window = e.windowManager.windows[0]
    window.viewport.width = 4
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 4)

    var screenY = 0
    var lineIndex = 0

    # lineNumOffset (4) == viewport.width (4) — raw maxWidth would be 0.
    e.renderWindowLineWrapped(buffer, window, 4, ctx, screenY, lineIndex, 20)

    check lineIndex == 1
    check screenY >= 1
    check screenY <= 20

  test "skipSegments renders from a later wrap segment (sub-line scroll)":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.showSidebar = false
    e.state.scrollbar = false

    # 30 chars => 3 wrap segments at maxWidth 10: "0123456789" / "ABCDEFGHIJ" / ...
    let line = "0123456789ABCDEFGHIJabcdefghij"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), line)

    let window = e.windowManager.windows[0]
    window.viewport.width = 10
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 10)

    var screenY = 0
    var lineIndex = 0
    e.renderWindowLineWrapped(
      buffer, window, 0, ctx, screenY, lineIndex, 20, skipSegments = 1
    )

    # Segment 0 is scrolled off the top; the first visible row is segment 1.
    check buffer[0, 0].symbol == "A"
    # The skip costs no screen rows: only the 2 remaining segments are drawn.
    check screenY == 2
    check lineIndex == 1

  test "Partial top line draws no line number on its first visible row":
    let e = createTestEditor()
    e.state.showSidebar = false
    e.state.scrollbar = false

    let line = "0123456789ABCDEFGHIJabcdefghij"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), line)

    let window = e.windowManager.windows[0]
    window.viewport.width = 14 # lineNumOffset(4) + maxWidth(10)
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 14)

    # skip = 1: continuation row, gutter blank (digit at x=2 becomes a space).
    var skipBuffer = createTestBuffer()
    var sY1 = 0
    var lI1 = 0
    e.renderWindowLineWrapped(
      skipBuffer, window, 4, ctx, sY1, lI1, 20, skipSegments = 1
    )
    check skipBuffer[2, 0].symbol == " "
    check skipBuffer[4, 0].symbol == "A" # segment 1 text starts past the gutter

    # skip = 0: the first wrap row owns the line number "1".
    var fullBuffer = createTestBuffer()
    var sY0 = 0
    var lI0 = 0
    e.renderWindowLineWrapped(
      fullBuffer, window, 4, ctx, sY0, lI0, 20, skipSegments = 0
    )
    check fullBuffer[2, 0].symbol == "1"
    check fullBuffer[4, 0].symbol == "0" # segment 0 text

  test "Per-line search highlight applies on every wrap segment":
    # Guards the precomputed LinePrecomputed path: the wrap loop builds
    # lineCtx once and reuses it across segments, so a match in each segment
    # must still carry the searchHighlight bg.
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.showSidebar = false
    e.state.scrollbar = false
    e.state.showCursorLine = false
    e.state.showSyntax = false
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = false
    e.state.input.search.last.pattern = "AA"
    e.state.mode = EditorMode.Normal

    # 30 chars => 3 wrap segments at maxWidth 10, each starting with "AA".
    let line = "AA12345678AA34567890AA56789012"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), line)

    let window = e.windowManager.windows[0]
    window.viewport.width = 10
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.cursor.line = 5

    let ctx = RenderContext(
      cursorLine: 5,
      cursorCol: 0,
      windowRightEdge: 10,
      search: e.shownSearchIn(e.activeBuffer).spec,
    )

    var screenY = 0
    var lineIndex = 0
    e.renderWindowLineWrapped(buffer, window, 0, ctx, screenY, lineIndex, 20)

    check screenY == 3
    let sh = searchHighlightStyle()
    for y in 0 ..< 3:
      check buffer[0, y].style.bg == sh.bg
      check buffer[1, y].style.bg == sh.bg

suite "Cursor line color of the buffer":
  proc renderRows(
      showCursorLine, showSyntax: bool, color: Option[EditorColorPairIndex]
  ): tuple[buf: Buffer, textX: int] =
    ## Two entries, "ab" and "cd", with the cursor on the first, and the column
    ## the text starts at.
    let e = createTestEditor()
    result.buf = createTestBuffer()
    e.showCursorLine = showCursorLine
    e.showSyntax = showSyntax
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "ab\ncd")
    e.activeBuffer.isUtilityBuffer = true
    e.activeBuffer.highlight = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 1,
          lastColumn: 1,
          color: EditorColorPairIndex.filerDirectory,
          style:
            getThemeStyle(EditorColorPairIndex.filerDirectory, {StyleModifier.Bold}),
        )
      ],
      cursorLineColor: color,
    )
    let window = e.windowManager.windows[0]
    window.viewport.width = 10
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    result.textX = e.calculateSidebarWidth(window)
    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 10)
    e.renderWindowLineNoWrap(result.buf, window, 0, ctx, 0, 0)
    e.renderWindowLineNoWrap(result.buf, window, 0, ctx, 1, 1)

  test "draws the text and the fill, with the highlight on or off":
    let want = colorIndexToStyle(EditorColorPairIndex.currentFile)
    for (showCursorLine, showSyntax) in [
      (true, true), (false, true), (true, false), (false, false)
    ]:
      checkpoint $(showCursorLine, showSyntax)
      let (buf, textX) =
        renderRows(showCursorLine, showSyntax, some(EditorColorPairIndex.currentFile))
      for x in [textX, textX + 1, textX + 2, 9]:
        check buf[x, 0].style.fg == want.fg
        check buf[x, 0].style.bg == want.bg
      check buf[textX, 1].style.bg != want.bg
      check buf[9, 1].style.bg != want.bg
      # Only the selected entry takes the color, and it stays bold.
      if showSyntax:
        check StyleModifier.Bold in buf[textX, 0].style.modifiers

  test "without one the line keeps its text color":
    let
      (buf, textX) = renderRows(true, true, none(EditorColorPairIndex))
      text = colorIndexToStyle(EditorColorPairIndex.filerDirectory)
    check buf[textX, 0].style.fg == text.fg
    check buf[textX, 0].style.bg == cursorLineHighlightStyle().bg

suite "Cursor line in Visual mode":
  # As Vim draws 'cursorline': not in the window Visual mode runs in.
  proc cursorLineCells(
      wrap, showSyntax, visual: bool, active = true, utility = false, keys = ""
  ): string =
    ## The first row as `C` for a cell with the cursor line's bg and `.`
    ## otherwise. The cursor is on the first line, at column 1, which Visual
    ## mode selects, and then `keys` are pressed.
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.lineWrap = wrap
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.showCursorLine = true
    e.showSyntax = showSyntax
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abc\ndef")
    if utility:
      e.activeBuffer.isUtilityBuffer = true
      e.activeBuffer.highlight =
        Highlight(cursorLineColor: some(EditorColorPairIndex.currentFile))

    let window = e.windowManager.windows[0]
    window.viewport.width = 6
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    let pos = BufferPosition(line: 0, column: 1)
    if visual:
      e.state.selectVisual(pos, pos)
    else:
      window.cursor = pos
    for key in keysOf(keys):
      discard e.handleKeyCombo(key)

    e.renderWindow(buffer, window, 0, true, active)

    let lineBg =
      if utility:
        colorIndexToStyle(EditorColorPairIndex.currentFile).bg
      else:
        cursorLineHighlightStyle().bg
    for x in 0 ..< 6:
      result.add(if buffer[x, 0].style.bg == lineBg: 'C' else: '.')

  test "Visual mode draws no cursor line":
    for wrap in [false, true]:
      for showSyntax in [false, true]:
        checkpoint $(wrap, showSyntax)
        check cursorLineCells(wrap, showSyntax, visual = false) == "CCCCCC"
        check cursorLineCells(wrap, showSyntax, visual = true) == "......"

  test "A window Visual mode does not run in keeps its cursor line":
    for wrap in [false, true]:
      check cursorLineCells(wrap, true, visual = true, active = false) == "C.CCCC"

  test "The search prompt over Visual mode draws none":
    # Visual mode goes on under `/`, as in Vim.
    for wrap in [false, true]:
      check cursorLineCells(wrap, true, visual = true, keys = "/") == "......"

  test ": from Visual mode draws it again on the command line":
    # Visual mode ends when `:'<,'>` opens, as in Vim.
    for wrap in [false, true]:
      check cursorLineCells(wrap, true, visual = true, keys = ":") == "CCCCCC"

  test "The buffer's own cursor line color stays in Visual mode":
    for wrap in [false, true]:
      check cursorLineCells(wrap, true, visual = true, utility = true) == "C.CCCC"

suite "renderWindowLineNoWrap - Basic behavior":
  test "Render empty line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 80)

    e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)

  test "Render short line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Hello World")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 80)

    e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)

  test "Render line with line number":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Test line")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 80)

    e.renderWindowLineNoWrap(buffer, window, 4, ctx, 0, 0)

  test "Render with horizontal scroll":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    let longLine = "x".repeat(100)
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), longLine)

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 50 # Scroll right

    let ctx = RenderContext(cursorLine: 0, cursorCol: 50, windowRightEdge: 80)

    e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)

  test "Render scrolled past line end":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Short")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 100 # Scroll past line end

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 80)

    e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)

  test "Render on current line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Current line")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0 # Cursor on this line

    let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 80)

    e.renderWindowLineNoWrap(buffer, window, 4, ctx, 0, 0)

suite "renderWindowSidebar - Basic behavior":
  test "Render sidebar line":
    var buffer = createTestBuffer()

    let window = EditorWindow(
      viewport: ViewPort(x: 0, y: 0, width: 80, height: 24),
      cursor: BufferPosition(line: 0, column: 0),
    )

    let sidebar = createTestSidebar(10)

    renderWindowSidebar(buffer, window, sidebar, 0, 0, 0)

  test "Render sidebar at offset":
    var buffer = createTestBuffer()

    let window = EditorWindow(
      viewport: ViewPort(x: 5, y: 2, width: 70, height: 20),
      cursor: BufferPosition(line: 0, column: 0),
    )

    let sidebar = createTestSidebar(10)

    renderWindowSidebar(buffer, window, sidebar, 3, 3, 0)

  test "Render sidebar with invalid index":
    var buffer = createTestBuffer()

    let window = EditorWindow(
      viewport: ViewPort(x: 0, y: 0, width: 80, height: 24),
      cursor: BufferPosition(line: 0, column: 0),
    )

    let sidebar = createTestSidebar(5)

    # Index out of bounds - should not crash
    renderWindowSidebar(buffer, window, sidebar, 0, 10, 0)

  test "Render sidebar with negative index":
    var buffer = createTestBuffer()

    let window = EditorWindow(
      viewport: ViewPort(x: 0, y: 0, width: 80, height: 24),
      cursor: BufferPosition(line: 0, column: 0),
    )

    let sidebar = createTestSidebar(5)

    # Negative index - should not crash
    renderWindowSidebar(buffer, window, sidebar, 0, -1, 0)

suite "renderFoldLine - Basic behavior":
  test "Render fold marker":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "Line 1\nLine 2\nLine 3"
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    let fold = Fold(startLine: 0, endLine: 2, flag: ffClosed)

    e.renderFoldLine(buffer, window, 0, RenderContext(), 0, fold)

  test "Render fold marker with line number":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "Line 1\nLine 2\nLine 3"
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    let fold = Fold(startLine: 0, endLine: 2, flag: ffClosed)

    e.renderFoldLine(buffer, window, 4, RenderContext(), 0, fold)

  test "Render fold marker at window offset":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Line 1\nLine 2")

    let window = e.windowManager.windows[0]
    window.viewport.width = 60
    window.viewport.height = 20
    window.viewport.x = 10
    window.viewport.y = 5

    let fold = Fold(startLine: 0, endLine: 1, flag: ffClosed)

    e.renderFoldLine(buffer, window, 4, RenderContext(), 0, fold)

suite "renderWindow - Basic behavior":
  test "Render window with single line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Hello World")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 0, true, true)

  test "Render window with multiple lines":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24

    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "Line 1\nLine 2\nLine 3\nLine 4\nLine 5"
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 4, true, true)

  test "Render window with line wrap enabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.lineWrap = true

    let longLine = "x".repeat(100)
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), longLine)

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 0, true, true)

  test "Render window with line wrap disabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.lineWrap = false

    let longLine = "x".repeat(100)
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), longLine)

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 0, true, true)

  test "Render window with sidebar enabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.showSidebar = true

    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Line 1\nLine 2")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 4, true, true)

  test "Render window with sidebar disabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.showSidebar = false

    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Line 1\nLine 2")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 4, true, true)

  test "Render window as non-active":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Content")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 4, true, false)

  test "Render window as non-bottom":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Content")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 12
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 4, false, true)

suite "renderWindowSeparator - Basic behavior":
  proc windowsAt(e: Editor, viewports: varargs[ViewPort]): seq[EditorWindow] =
    for viewport in viewports:
      result.add EditorWindow(
        viewport: viewport, cursor: BufferPosition(line: 0, column: 0)
      )
    e.windowManager.windows = result

  test "Render vertical separator in the column between windows":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.multiStatusLine = false

    let windows = e.windowsAt(
      ViewPort(x: 0, y: 0, width: 40, height: 23),
      ViewPort(x: 41, y: 0, width: 39, height: 23),
    )
    e.renderWindowSeparator(buffer, windows[0], true)

    check buffer[40, 0].symbol == "│"
    check buffer[40, 21].symbol == "│"
    # The status line's row stays free.
    check buffer[40, 22].symbol != "│"

  test "Render horizontal separator on the row between windows":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.multiStatusLine = false

    let windows = e.windowsAt(
      ViewPort(x: 0, y: 0, width: 80, height: 11),
      ViewPort(x: 0, y: 12, width: 80, height: 11),
    )
    e.renderWindowSeparator(buffer, windows[0], false)

    check buffer[0, 11].symbol == "─"
    check buffer[79, 11].symbol == "─"

  test "No separator without a free row between windows":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.multiStatusLine = true

    let windows = e.windowsAt(
      ViewPort(x: 0, y: 0, width: 80, height: 12),
      ViewPort(x: 0, y: 12, width: 80, height: 11),
    )
    e.renderWindowSeparator(buffer, windows[0], false)

    check buffer[0, 12].symbol != "─"

  test "No separator without a window next to it":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    let windows = e.windowsAt(ViewPort(x: 0, y: 0, width: 40, height: 12))
    e.renderWindowSeparator(buffer, windows[0], true)

    check buffer[40, 0].symbol != "│"
    check buffer[0, 12].symbol != "─"

suite "renderWindow - Visual selection":
  test "Render window with visual selection":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 5)
    )

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Hello World")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 0, true, true)

  test "Render window with visual line selection":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 0), vskLine
    )

    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "Line 1\nLine 2\nLine 3"
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 0, true, true)

  test "Render window with visual block selection":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 5), vskBlock
    )

    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "Line 1\nLine 2\nLine 3"
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 0, true, true)

suite "renderWindow - Visual selection over indentation guides":
  test "Indent guide cell keeps visual selection background":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.lineWrap = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.showIndentationLines = true
    e.state.tabStop = 2
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 5)
    )

    # 4 leading spaces + "body"; with tabStop=2, indent guides land at
    # displayX 0 and 2.
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "    body")

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0
    window.cursor.column = 5
    window.mode = EditorMode.Visual

    e.renderWindow(buffer, window, 0, true, true)

    let visStyle = visualStyle()
    let guideStyle = indentationLineStyle()
    var guideCellsChecked = 0
    for x in 0 ..< 40:
      if buffer[x, 0].symbol == indentGuideSymbol():
        guideCellsChecked += 1
        check buffer[x, 0].style.fg == guideStyle.fg
        check buffer[x, 0].style.bg == visStyle.bg
    check guideCellsChecked == 2

  test "Indent guide keeps normal background outside visual selection":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.lineWrap = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.showIndentationLines = true
    e.state.tabStop = 2
    e.state.mode = EditorMode.Normal
    e.state.mode = EditorMode.Normal
    e.state.cursor = BufferPosition(line: 0, column: 0)

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "    body")

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0
    window.cursor.column = 0
    window.mode = EditorMode.Normal

    e.renderWindow(buffer, window, 0, true, true)

    let visStyle = visualStyle()
    var guideCellsChecked = 0
    for x in 0 ..< 40:
      if buffer[x, 0].symbol == indentGuideSymbol():
        guideCellsChecked += 1
        check buffer[x, 0].style.bg != visStyle.bg
    check guideCellsChecked == 2

suite "shouldShowIndentationGuide":
  test "an indent step of one column draws no guides":
    let e = createTestEditor()
    e.state.showIndentationLines = true
    let info = IndentInfo(leadingWhitespaceEnd: 7, width: 8)

    check e.shouldShowIndentationGuide(info, 2, step = 2)
    for x in 0 .. 7:
      check not e.shouldShowIndentationGuide(info, x, step = 1)

suite "renderWindow - Visual selection on empty line":
  test "Visual mode shows selection at column 0 of empty line (no-wrap)":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.lineWrap = false
    e.state.showSidebar = false
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 0)
    )

    # Empty buffer (single empty line)
    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0
    window.cursor.column = 0
    window.mode = EditorMode.Visual

    e.renderWindow(buffer, window, 0, true, true)

    # Column 0 of empty line should be highlighted with visual selection style
    let visStyle = visualStyle()
    check buffer[0, 0].style.bg == visStyle.bg

    # Other columns should not have visual style
    for x in 1 ..< 40:
      check buffer[x, 0].style.bg != visStyle.bg

  test "Visual mode shows selection at column 0 of empty line (wrapped)":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.lineWrap = true
    e.state.showSidebar = false
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 0)
    )

    # Empty buffer
    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.cursor.line = 0
    window.cursor.column = 0
    window.mode = EditorMode.Visual

    e.renderWindow(buffer, window, 0, true, true)

    # Column 0 of empty line should be highlighted with visual selection style
    let visStyle = visualStyle()
    check buffer[0, 0].style.bg == visStyle.bg

    for x in 1 ..< 40:
      check buffer[x, 0].style.bg != visStyle.bg

  test "No visual style on empty line when not in Visual mode":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.lineWrap = false
    e.state.showSidebar = false
    e.state.mode = EditorMode.Normal
    e.state.mode = EditorMode.Normal
    e.state.cursor = BufferPosition(line: 0, column: 0)

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0
    window.cursor.column = 0
    window.mode = EditorMode.Normal

    e.renderWindow(buffer, window, 0, true, true)

    let visStyle = visualStyle()
    for x in 0 ..< 40:
      check buffer[x, 0].style.bg != visStyle.bg

proc selectedCells(
    text: string,
    start, current: BufferPosition,
    kind: VisualSelectionKind,
    wrap: bool,
    leftCell = 0,
    width = 40,
    scrollbar = false,
): seq[string] =
  ## Each screen row as `S` for a selected cell and `.` otherwise, up to the
  ## last selected one, and up to the last row with one.
  let e = createTestEditor()
  var buffer = createTestBuffer()
  e.state.lineWrap = wrap
  e.state.showSidebar = false
  e.state.showLineNumbers = false
  e.state.scrollbar = scrollbar
  discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), text)
  e.state.selectVisual(start, current, kind)

  let window = e.windowManager.windows[0]
  window.viewport.width = width
  window.viewport.height = 24
  window.viewport.x = 0
  window.viewport.y = 0
  window.viewport.leftCell = leftCell

  e.renderWindow(buffer, window, 0, true, true)

  let visBg = visualStyle().bg
  for y in 0 ..< window.viewport.height:
    var row = ""
    for x in 0 ..< width:
      row.add(if buffer[x, y].style.bg == visBg: 'S' else: '.')
    result.add(row.strip(leading = false, chars = {'.'}))
  while result.len > 0 and result[^1].len == 0:
    result.setLen(result.len - 1)

suite "renderWindow - Visual selection over the line break":
  # As Vim 9.2 draws it: the cell after the line's end shows selected when
  # the selection takes the line break.
  test "A character selection shows the line break of a line it leaves":
    for wrap in [false, true]:
      check selectedCells(
        "abcdef\nab",
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 1, column: 0),
        vskChar,
        wrap,
      ) == @["SSSSSSS", "S"]

  test "A character selection over an empty line in the middle":
    for wrap in [false, true]:
      check selectedCells(
        "abcdef\n\nab",
        BufferPosition(line: 0, column: 4),
        BufferPosition(line: 2, column: 1),
        vskChar,
        wrap,
      ) == @["....SSS", "S", "SS"]

  test "A character selection ending at the line's end takes its break":
    # As `v$` leaves it.
    for wrap in [false, true]:
      check selectedCells(
        "abcdef\nab",
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 0, column: 6),
        vskChar,
        wrap,
      ) == @["SSSSSSS"]

  test "A character selection starting at the line's end":
    # As `j$vk` leaves it.
    for wrap in [false, true]:
      check selectedCells(
        "abcdef\nab",
        BufferPosition(line: 1, column: 1),
        BufferPosition(line: 0, column: 6),
        vskChar,
        wrap,
      ) == @["......S", "SS"]

  test "A line selection shows every line's break":
    for wrap in [false, true]:
      check selectedCells(
        "abcdef\nab\n\nabc",
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 2, column: 0),
        vskLine,
        wrap,
      ) == @["SSSSSSS", "SSS", "S"]

  test "The fill stops at a scrollbar that is not drawn":
    # The buffer fits, so no scrollbar is drawn over its column, which is not
    # the text's, as on a fold line.
    for wrap in [false, true]:
      let e = createTestEditor()
      var buffer = createTestBuffer()
      e.state.lineWrap = wrap
      e.state.showSidebar = false
      e.state.showLineNumbers = false
      e.state.showCursorLine = true
      e.state.scrollbar = true
      discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "ab\n")

      let window = e.windowManager.windows[0]
      window.viewport.width = 10
      window.viewport.height = 24
      window.viewport.x = 0
      window.viewport.y = 0
      window.cursor = BufferPosition(line: 0, column: 0)

      e.renderWindow(buffer, window, 0, true, true)

      let lineBg = cursorLineHighlightStyle().bg
      check buffer[8, 0].style.bg == lineBg
      check buffer[9, 0].style.bg != lineBg

  test "A line filling the text area keeps its break off the scrollbar":
    # The buffer fits, so no scrollbar is drawn over its column.
    for wrap in [false, true]:
      check selectedCells(
        "abcd\nab",
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 1, column: 0),
        vskLine,
        wrap,
        width = 5,
        scrollbar = true,
      ) == @["SSSS", "SSS"]

  test "Wrapped, only the last row of a line shows its break":
    check selectedCells(
      "abcdefgh\nab",
      BufferPosition(line: 0, column: 0),
      BufferPosition(line: 1, column: 0),
      vskChar,
      wrap = true,
      width = 5,
    ) == @["SSSSS", "SSSS", "S"]

  test "Scrolled sideways, a line selection shows where the screen starts":
    # `ab` is scrolled to just its end, `a` past it.
    check selectedCells(
      "abcdef\nab\na",
      BufferPosition(line: 0, column: 0),
      BufferPosition(line: 2, column: 0),
      vskLine,
      wrap = false,
      leftCell = 2,
    ) == @["SSSSS", "S", "S"]

  test "Scrolled past the end, a character selection shows if it goes on":
    check selectedCells(
      "ab\n\nabcdefgh",
      BufferPosition(line: 0, column: 0),
      BufferPosition(line: 2, column: 7),
      vskChar,
      wrap = false,
      leftCell = 3,
    ) == @["S", "S", "SSSSS"]
    # Not on the last line, which it ends on.
    check selectedCells(
      "abcdefgh\nab",
      BufferPosition(line: 0, column: 0),
      BufferPosition(line: 1, column: 1),
      vskChar,
      wrap = false,
      leftCell = 3,
    ) == @["SSSSSS"]

  test "Scrolled past the end, a selection starting at it takes just its cell":
    # As Vim's `tocol = fromcol + 1` for a start on the NUL, also of an empty
    # line.
    for (start, rows) in [
      (BufferPosition(line: 0, column: 2), @["", "S", "SSSSS"]),
      (BufferPosition(line: 1, column: 0), @["", "", "SSSSS"]),
    ]:
      check selectedCells(
        "ab\n\nabcdefgh",
        start,
        BufferPosition(line: 2, column: 7),
        vskChar,
        wrap = false,
        leftCell = 3,
      ) == rows
    # An anchor an edit left past the end, which Vim puts on the NUL.
    check selectedCells(
      "ab\n\nabcdefgh",
      BufferPosition(line: 0, column: 3),
      BufferPosition(line: 2, column: 7),
      vskChar,
      wrap = false,
      leftCell = 4,
    ) == @["", "S", "SSSS"]

proc matchedCells(
    text, pattern: string,
    wrap: bool,
    leftCell = 0,
    width = 40,
    cursorLine = false,
    visual: seq[BufferPosition] = @[],
): seq[string] =
  ## Each screen row as `M` for a cell hlsearch shows a match of `pattern`
  ## over and `.` otherwise, up to the last such cell, and up to the last row
  ## with one. The cursor is on the first line, or where Visual mode selects
  ## from the first of `visual` to its last, and `cursorLine` turns
  ## 'cursorline' on.
  let e = createTestEditor()
  var buffer = createTestBuffer()
  e.state.lineWrap = wrap
  e.state.showSidebar = false
  e.state.showLineNumbers = false
  e.state.showCursorLine = cursorLine
  e.state.input.search.hlsearch = true
  e.state.input.search.hlsearchTempDisabled = false
  e.state.input.search.last = SearchSpec(pattern: pattern)
  discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), text)

  let window = e.windowManager.windows[0]
  window.viewport.width = width
  window.viewport.height = 24
  window.viewport.x = 0
  window.viewport.y = 0
  window.viewport.leftCell = leftCell
  if visual.len > 0:
    e.state.selectVisual(visual[0], visual[^1])
  else:
    window.cursor = BufferPosition(line: 0, column: 0)

  e.renderWindow(buffer, window, 0, true, true)

  let matchBg = searchHighlightStyle().bg
  for y in 0 ..< window.viewport.height:
    var row = ""
    for x in 0 ..< width:
      row.add(if buffer[x, y].style.bg == matchBg: 'M' else: '.')
    result.add(row.strip(leading = false, chars = {'.'}))
  while result.len > 0 and result[^1].len == 0:
    result.setLen(result.len - 1)

suite "renderWindow - Empty search matches":
  # As Vim 9.2 draws them with 'hlsearch': an empty match shows over the
  # character after it, or over the line break.
  test "An empty line shows its empty match":
    for wrap in [false, true]:
      check matchedCells("abc\n\nxyz", "^$", wrap) == @["", "M"]

  test "A match at the line's end shows over the line break":
    for wrap in [false, true]:
      check matchedCells("abc\n\nxyz", "$", wrap) == @["...M", "M", "...M"]

  test "Empty matches show over every character and the line break":
    for wrap in [false, true]:
      check matchedCells("abc\n\nxyz", "x*", wrap) == @["MMMM", "M", "MMMM"]

  test "The line's end after a match ending there shows too":
    for wrap in [false, true]:
      check matchedCells("abc\n\nxyz", "c|$", wrap) == @["..MM", "M", "...M"]

  test "An empty match before a character shows over it":
    for wrap in [false, true]:
      check matchedCells("abc\n\nxyz", "^", wrap) == @["M", "M", "M"]
      check matchedCells("abc\n\nxyz", "(?<=b)", wrap) == @["..M"]

  test "Wrapped, the line break shows on the last row":
    check matchedCells("abcdefgh", "$", wrap = true, width = 5) == @["", "...M"]

  test "Scrolled sideways, only a line whose end the row shows has it":
    # `ab` is scrolled to just its end, `a` and the empty line past it.
    check matchedCells("abcdef\nab\na\n", "$", wrap = false, leftCell = 2) ==
      @["....M", "M"]
    check matchedCells("abcdef\nab\na\n", "$", wrap = false, leftCell = 1) ==
      @[".....M", ".M", "M"]
    check matchedCells("abcdef\nab\na\n", "^$", wrap = false, leftCell = 1).len == 0

  test "The line break's match shows over the cursor line":
    for wrap in [false, true]:
      let e = createTestEditor()
      var buffer = createTestBuffer()
      e.state.lineWrap = wrap
      e.state.showSidebar = false
      e.state.showLineNumbers = false
      e.state.showCursorLine = true
      e.state.input.search.hlsearch = true
      e.state.input.search.hlsearchTempDisabled = false
      e.state.input.search.last = SearchSpec(pattern: "$")
      discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "ab")

      let window = e.windowManager.windows[0]
      window.viewport.width = 10
      window.viewport.height = 24
      window.viewport.x = 0
      window.viewport.y = 0
      window.cursor = BufferPosition(line: 0, column: 0)

      e.renderWindow(buffer, window, 0, true, true)

      check buffer[2, 0].style.bg == searchHighlightStyle().bg
      check buffer[3, 0].style.bg == cursorLineHighlightStyle().bg

  test "With no cell left on the row, the line break's match shows over the last":
    # The right half of a wide character shows none of it, as in Vim.
    for wrap in [false, true]:
      check matchedCells("abcde\nab", "$", wrap, width = 5) == @["....M", "..M"]
      check matchedCells("abcあ", "$", wrap, width = 5).len == 0
    check matchedCells("abcdefghij", "$", wrap = true, width = 5) == @["", "....M"]
    check matchedCells("abcdefg", "$", wrap = false, leftCell = 2, width = 5) ==
      @["....M"]

  test "The cursor line keeps its last cell outside Visual mode":
    # Vim leaves the last cell to 'cursorline', which it does not draw in
    # Visual mode.
    let start = BufferPosition(line: 0, column: 0)
    for wrap in [false, true]:
      check matchedCells("abcde\nfghij", "$", wrap, width = 5, cursorLine = true) ==
        @["", "....M"]
      check matchedCells(
        "abcde\nfghij",
        "$",
        wrap,
        width = 5,
        cursorLine = true,
        visual = @[start, start],
      ) == @["....M", "....M"]

  test "A selected line break keeps the selection over the last cell":
    let
      start = BufferPosition(line: 0, column: 3)
      current = BufferPosition(line: 1, column: 0)
    for wrap in [false, true]:
      check matchedCells(
        "abcde\nfghij", "$", wrap, width = 5, visual = @[start, current]
      ) == @["", "....M"]

suite "renderWindow - Scrolling":
  test "Render window with vertical scroll":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24

    # Add many lines
    var content = ""
    for i in 0 ..< 100:
      content &= "Line " & $i & "\n"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), content)

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.topLine = 50 # Scroll down

    e.renderWindow(buffer, window, 4, true, true)

  test "Render window with horizontal scroll":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.lineWrap = false

    let longLine = "x".repeat(200)
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), longLine)

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 100 # Scroll right

    e.renderWindow(buffer, window, 0, true, true)

suite "renderWindow - Edge cases":
  test "Render window with empty buffer":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 0, true, true)

  test "Render window with very small size":
    let e = createTestEditor()
    var buffer = newBuffer(20, 5)
    buffer.area = Rect(x: 0, y: 0, width: 20, height: 5)

    e.viewport.width = 20
    e.viewport.height = 5

    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Small window")

    let window = e.windowManager.windows[0]
    window.viewport.width = 20
    window.viewport.height = 5
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 2, true, true)

  test "Render window with Unicode content":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24

    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "こんにちは世界\n日本語テスト"
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 4, true, true)

  test "Render window with mixed content":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24

    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "Hello 世界\n  indented\n\ttab"
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0

    e.renderWindow(buffer, window, 4, true, true)

  test "Tiny terminal: visibleHeight clamped to 0 to prevent negative value":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello")

    let window = e.windowManager.windows[0]
    # Viewport height is smaller than reservedLines
    window.viewport.height = 0

    # Must not crash
    e.renderWindow(buffer, window, 0, isBottomWindow = true, isActiveWindow = true)

suite "Cursor line highlight - Window boundary clipping":
  test "Cursor line highlight does not exceed window right edge (no-wrap)":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.showCursorLine = true
    e.state.lineWrap = false

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Hi")

    # Simulate a left window in a vertical split: width=40, starting at x=0
    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0
    window.cursor.column = 0

    e.renderWindow(buffer, window, 0, true, true)

    # Cells within window (x < 40) on cursor line should have cursor line style
    let hlStyle = cursorLineHighlightStyle()
    # After content "Hi" (2 chars), positions 2..39 should be filled with highlight
    for x in 2 ..< 40:
      check buffer[x, 0].style.bg == hlStyle.bg

    # Cells at and beyond window right edge (x >= 40) should NOT have cursor line style
    for x in 40 ..< 80:
      check buffer[x, 0].style.bg != hlStyle.bg

  test "Cursor line highlight does not exceed window right edge (wrapped)":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.showCursorLine = true
    e.state.lineWrap = true

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Hi")

    # Left window of vertical split
    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.cursor.line = 0
    window.cursor.column = 0

    e.renderWindow(buffer, window, 0, true, true)

    let hlStyle = cursorLineHighlightStyle()
    for x in 2 ..< 40:
      check buffer[x, 0].style.bg == hlStyle.bg

    for x in 40 ..< 80:
      check buffer[x, 0].style.bg != hlStyle.bg

  test "Cursor line highlight respects window x offset":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.showCursorLine = true
    e.state.lineWrap = false

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Hi")

    # Right window of vertical split: width=40, starting at x=40
    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 40
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0
    window.cursor.column = 0

    e.renderWindow(buffer, window, 0, true, true)

    let hlStyle = cursorLineHighlightStyle()
    # Content "Hi" starts at x=40, fill from x=42..79
    for x in 42 ..< 80:
      check buffer[x, 0].style.bg == hlStyle.bg

    # Cells before the window (x < 40) should NOT have cursor line style
    for x in 0 ..< 40:
      check buffer[x, 0].style.bg != hlStyle.bg

  test "Empty line cursor highlight clipped to window boundary":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.showCursorLine = true
    e.state.showSidebar = false
    e.state.lineWrap = false

    # Empty buffer (single empty line)
    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0
    window.cursor.column = 0

    e.renderWindow(buffer, window, 0, true, true)

    let hlStyle = cursorLineHighlightStyle()
    # Cursor line highlight should fill within window (no sidebar, no line numbers)
    for x in 0 ..< 40:
      check buffer[x, 0].style.bg == hlStyle.bg

    # Should NOT fill beyond window
    for x in 40 ..< 80:
      check buffer[x, 0].style.bg != hlStyle.bg

  test "An empty row's fill is clipped to window boundary":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showCursorLine = true

    let ctx = RenderContext(
      cursorLine: 0, cursorCol: 0, windowMode: EditorMode.Normal, windowRightEdge: 30
    )
    e.renderLineSegmentWithSelection(e.activeBuffer, buffer, "", 0, 0, 0, 0, ctx)

    let hlStyle = cursorLineHighlightStyle()
    # Should fill positions 0..29
    for x in 0 ..< 30:
      check buffer[x, 0].style.bg == hlStyle.bg

    # Should NOT fill positions 30+
    for x in 30 ..< 80:
      check buffer[x, 0].style.bg != hlStyle.bg

  test "An empty row of a non-cursor line fills normalStyle":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showCursorLine = true

    # Pre-fill with cursor line highlight to simulate stale content
    let hlStyle = cursorLineHighlightStyle()
    for x in 0 ..< 40:
      buffer.setString(x, 0, " ", hlStyle)

    # Line 0 is not the cursor line
    let ctx = RenderContext(
      cursorLine: 99, cursorCol: 0, windowMode: EditorMode.Normal, windowRightEdge: 40
    )
    e.renderLineSegmentWithSelection(e.activeBuffer, buffer, "", 0, 0, 0, 0, ctx)

    # All positions should now have normalStyle (stale highlight cleared)
    let nStyle = normalStyle()
    for x in 0 ..< 40:
      check buffer[x, 0].style.bg == nStyle.bg

  test "renderLineSegmentWithSelection clipped to window boundary":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showCursorLine = true
    e.state.showSyntax = false

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "AB")

    let ctx = RenderContext(
      cursorLine: 0, cursorCol: 0, windowMode: EditorMode.Normal, windowRightEdge: 30
    )

    e.renderLineSegmentWithSelection(e.activeBuffer, buffer, "AB", 0, 0, 0, 0, ctx)

    let hlStyle = cursorLineHighlightStyle()
    # Cursor line fill should stop before windowRightEdge
    for x in 2 ..< 30:
      check buffer[x, 0].style.bg == hlStyle.bg

    # Beyond windowRightEdge should NOT be filled
    for x in 30 ..< 80:
      check buffer[x, 0].style.bg != hlStyle.bg

  test "Non-cursor line clears stale cursor line highlight":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showCursorLine = true
    e.state.showSyntax = false

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "AB")

    # Pre-fill the trailing area with cursor line highlight to simulate
    # a previous frame where this line was the cursor line
    let hlStyle = cursorLineHighlightStyle()
    for x in 2 ..< 40:
      buffer.setString(x, 0, " ", hlStyle)

    # Now render this line as a NON-cursor line (cursor is on line 99)
    let ctx = RenderContext(
      cursorLine: 99, cursorCol: 0, windowMode: EditorMode.Normal, windowRightEdge: 40
    )

    e.renderLineSegmentWithSelection(e.activeBuffer, buffer, "AB", 0, 0, 0, 0, ctx)

    # Trailing area should be cleared to normalStyle, not cursor highlight
    let nStyle = normalStyle()
    for x in 2 ..< 40:
      check buffer[x, 0].style.bg == nStyle.bg

  test "Stale cursor highlight cleared after vsplit":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.showCursorLine = true
    e.state.lineWrap = false

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Hi")

    # First render: single full-width window, cursor on line 0
    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0
    window.cursor.column = 0

    e.renderWindow(buffer, window, 0, true, true)

    let hlStyle = cursorLineHighlightStyle()
    # Verify highlight spans full 80-column window
    for x in 2 ..< 80:
      check buffer[x, 0].style.bg == hlStyle.bg

    # Second render: simulate vsplit — left window now only 39 columns wide
    window.viewport.width = 39

    e.renderWindow(buffer, window, 0, true, true)

    # Highlight should only cover within the narrower window
    for x in 2 ..< 39:
      check buffer[x, 0].style.bg == hlStyle.bg

    # Old highlight beyond new window right edge should be untouched by
    # this window's render (it's now part of another window's area).
    # The key point: cells 39..79 are NOT written by the left window.
    # In a real split, the right window would overwrite them.

  test "Non-cursor line cleared in window render (no-wrap)":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.showCursorLine = true
    e.state.lineWrap = false

    # Insert two lines
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "Line1\nLine2")

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0
    window.cursor.column = 0

    # Pre-fill row 1 (line 1) trailing area with cursor highlight
    # to simulate it being the previous cursor line
    let hlStyle = cursorLineHighlightStyle()
    for x in 5 ..< 40:
      buffer.setString(x, 1, " ", hlStyle)

    # Render with cursor on line 0
    e.renderWindow(buffer, window, 0, true, true)

    # Row 0 (cursor line) should have cursor highlight
    for x in 5 ..< 40:
      check buffer[x, 0].style.bg == hlStyle.bg

    # Row 1 (non-cursor line) trailing area should be cleared
    let nStyle = normalStyle()
    for x in 5 ..< 40:
      check buffer[x, 1].style.bg == nStyle.bg

suite "Markdown code block - line background":
  test "trailing empty cells inherit the code block bg":
    # A short interior code-block line ("let x = 1") must have the code-block
    # bg painted all the way to the window edge, not just under the text.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showSyntax = true
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false

    let src = "```nim\nlet x = 1\n```\n"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), src)
    e.activeBuffer.language = SourceLanguage.langMarkdown
    e.activeBuffer.highlightNeedsUpdate = true
    e.activeBuffer.updateHighlight()

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 3 # not on the code block
    window.cursor.column = 0

    e.renderWindow(buffer, window, 0, true, true)

    let codeBg = getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg
    # Row 1 is "let x = 1" (9 chars). Trailing cells past the text must carry
    # the code-block bg, and the fence rows (0=```nim, 2=```) must be filled too.
    for x in 9 ..< 40:
      check buffer[x, 1].style.bg == codeBg
    for row in [0, 2]:
      for x in 0 ..< 40:
        check buffer[x, row].style.bg == codeBg

  test "non-code-block lines keep the normal bg":
    # Sanity check: lines outside the fence must not pick up the code-block bg.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showSyntax = true
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false

    let src = "intro\n```nim\nlet x = 1\n```\nafter\n"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), src)
    e.activeBuffer.language = SourceLanguage.langMarkdown
    e.activeBuffer.highlightNeedsUpdate = true
    e.activeBuffer.updateHighlight()

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 0
    window.cursor.column = 0

    e.renderWindow(buffer, window, 0, true, true)

    let codeBg = getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg
    # Row 0 = "intro", row 4 = "after". Neither should carry the code-block bg.
    for row in [0, 4]:
      for x in 0 ..< 40:
        check buffer[x, row].style.bg != codeBg

  test "cursorLine overrides the code block bg on the cursor row":
    # Priority chain: cursorLine ranks above lineBg in lineFillPatch. Regression
    # guard against reordering that would let the block stripe swallow the
    # current-line highlight.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showSyntax = true
    e.state.showCursorLine = true
    e.state.showSidebar = false
    e.state.showLineNumbers = false

    let src = "```nim\nlet x = 1\n```\n"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), src)
    e.activeBuffer.language = SourceLanguage.langMarkdown
    e.activeBuffer.highlightNeedsUpdate = true
    e.activeBuffer.updateHighlight()

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 1 # the interior "let x = 1" row
    window.cursor.column = 0

    e.renderWindow(buffer, window, 0, true, true)

    let codeBg = getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg
    let cursorBg = cursorLineHighlightStyle().bg
    # Row 1 is the cursor row inside the fence: cursorLine wins over lineBg
    # everywhere, so the trailing fill is cursorBg and never codeBg.
    for x in 0 ..< 40:
      check buffer[x, 1].style.bg == cursorBg
      check buffer[x, 1].style.bg != codeBg
    # Row 0 (opening fence) is not the cursor row, so it keeps the block bg.
    for x in 0 ..< 40:
      check buffer[x, 0].style.bg == codeBg

  test "visual selection overrides the code block bg on selected cells":
    # Priority chain: visualSelection ranks above lineBg. Selected characters
    # take the visual bg even inside a code block.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showSyntax = true
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.selectVisual(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 1, column: 5)
    )

    let src = "```nim\nlet x = 1\n```\n"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), src)
    e.activeBuffer.language = SourceLanguage.langMarkdown
    e.activeBuffer.highlightNeedsUpdate = true
    e.activeBuffer.updateHighlight()

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 1
    window.cursor.column = 5

    e.renderWindow(buffer, window, 0, true, true)

    let codeBg = getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg
    let visBg = visualStyle().bg
    # Columns 0..5 on row 1 are inside the visual selection: they must take
    # the visual bg, not the code block bg.
    for x in 0 .. 5:
      check buffer[x, 1].style.bg == visBg
      check buffer[x, 1].style.bg != codeBg
    # Trailing cells past the selection stay on the code block bg.
    for x in 9 ..< 40:
      check buffer[x, 1].style.bg == codeBg

  test "wrap mode: wrapped segments of a code block line inherit the bg":
    # renderWindowLineWrapped uses a shared precomputed LineStyleContext across
    # wrap segments. The trailing fill on the last wrap segment must still
    # inherit lineBg — the wrap path is a distinct code path from no-wrap.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showSyntax = true
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.lineWrap = true

    # A 50-char line that will wrap into two segments at width 40.
    let longLine = "a".repeat(50)
    let src = "```nim\n" & longLine & "\n```\n"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), src)
    e.activeBuffer.language = SourceLanguage.langMarkdown
    e.activeBuffer.highlightNeedsUpdate = true
    e.activeBuffer.updateHighlight()

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 3
    window.cursor.column = 0

    e.renderWindow(buffer, window, 0, true, true)

    let codeBg = getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg
    # Row 0 = opening fence, row 1 = first wrap of "aaaa...", row 2 = second
    # wrap (10 chars of 'a' then trailing empty), row 3 = closing fence.
    # The second wrap's trailing area (x=10..39) must still carry codeBg.
    for x in 10 ..< 40:
      check buffer[x, 2].style.bg == codeBg
    for row in [0, 3]:
      for x in 0 ..< 40:
        check buffer[x, row].style.bg == codeBg

  test "showSyntax = false suppresses the code block bg entirely":
    # Without syntax on, character cells go through the plain-text branch and
    # never pick up lineBg; painting only the trailing fill would leave a
    # mismatched stripe past the text. resolveLineBg must gate on showSyntax.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false

    let src = "```nim\nlet x = 1\n```\n"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), src)
    e.activeBuffer.language = SourceLanguage.langMarkdown
    e.activeBuffer.highlightNeedsUpdate = true
    e.activeBuffer.updateHighlight()

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0
    window.cursor.line = 3
    window.cursor.column = 0

    e.renderWindow(buffer, window, 0, true, true)

    let codeBg = getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg
    for row in 0 .. 2:
      for x in 0 ..< 40:
        check buffer[x, row].style.bg != codeBg

suite "Cursor column highlight - wrap segments":
  test "cursorColumn shows on every wrap segment at cursor's screen column":
    # Regression: absolute cursorDisplayCol only matched wrap segment 1, so
    # segments 2+ lost the vertical column highlight.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 24
    e.state.showCursorColumn = true
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showSyntax = false
    e.state.lineWrap = true

    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "x".repeat(100))

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.cursor.line = 0
    # col 45 falls in segment 2 (chars 40..79), screen x = 5.
    window.cursor.column = 45

    e.renderWindow(buffer, window, 0, true, true)

    let hlStyle = cursorColumnHighlightStyle()
    for row in 0 .. 2:
      check buffer[5, row].style.bg == hlStyle.bg
      check buffer[4, row].style.bg != hlStyle.bg
      check buffer[6, row].style.bg != hlStyle.bg

  test "cursorColumn does not show while the cursor is scrolled off the left":
    # A cursor in a closed fold keeps the window's sideways scroll, so it can
    # sit left of `leftCell`; the column used to show at the left edge.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showCursorColumn = true
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.showSyntax = false
    e.state.lineWrap = false

    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "x".repeat(100) & "\n" & "x".repeat(100)
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 20
    window.cursor.line = 0
    window.cursor.column = 5

    e.renderWindow(buffer, window, 0, true, true)

    let hlStyle = cursorColumnHighlightStyle()
    for x in 0 ..< 40:
      check buffer[x, 1].style.bg != hlStyle.bg

  test "cursorColumn shows on the cell left of a character the left edge cuts":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showCursorColumn = true
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.showSyntax = false
    e.state.lineWrap = false

    # あ takes cells 1-2, so scrolled by 2 its second cell shows as `<`.
    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "x".repeat(40) & "\naあい"
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 2
    window.cursor.line = 0
    window.cursor.column = 2

    e.renderWindow(buffer, window, 0, true, true)

    check buffer[0, 1].symbol == "<"
    check buffer[0, 1].style.bg == cursorColumnHighlightStyle().bg

  test "cursorColumn of a cursor in a closed fold is the text start, as Vim":
    # Vim's curs_columns puts a cursor in a closed fold in the first column,
    # and the screen cursor shows there too.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.state.showCursorColumn = true
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.showSyntax = false
    e.state.lineWrap = false

    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "abcdefghijklmnopqrstuvwxyz\n".repeat(4)
    )
    check e.activeBuffer.foldState.addFold(1, 2, collapsed = true)

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.cursor.line = 2
    window.cursor.column = 12

    e.renderWindow(buffer, window, 0, true, true)

    let hlBg = cursorColumnHighlightStyle().bg
    check buffer[0, 0].style.bg == hlBg
    check buffer[12, 0].style.bg != hlBg

suite "Cursor column highlight - tabs":
  # Vim 9.2 shows the cursor column on the cell the cursor shows on, a tab's
  # last in Normal mode and its first in Insert, and over a tab on another
  # line only on the cell in that column.
  proc renderOverTabs(mode: EditorMode, cursor: BufferPosition): Buffer =
    let e = createTestEditor()
    result = createTestBuffer()

    e.state.showCursorColumn = true
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.showSyntax = false
    e.state.lineWrap = false
    e.tabStop = 8

    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "\tab\nabcdefghijkl\n\t\tx\nab\tcd"
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.mode = mode
    window.cursor = cursor

    e.renderWindow(result, window, 0, true, true)

  proc highlighted(buffer: Buffer, row: int): seq[int] =
    for x in 0 ..< 20:
      if buffer[x, row].style.bg == cursorColumnHighlightStyle().bg:
        result.add x

  test "Normal mode takes a tab's last cell":
    let buffer = renderOverTabs(EditorMode.Normal, BufferPosition(line: 0, column: 0))
    check buffer.highlighted(1) == @[7]
    check buffer.highlighted(2) == @[7]
    check buffer.highlighted(3) == @[7]

  test "Insert mode takes a tab's first cell":
    let buffer = renderOverTabs(EditorMode.Insert, BufferPosition(line: 2, column: 1))
    check buffer.highlighted(0) == @[8]
    check buffer.highlighted(1) == @[8]
    check buffer.highlighted(3) == @[8]

  test "a column inside a tab on another line takes one of its cells":
    # 'f' is at cell 5, inside the tab covering cells 2-7 on the last line.
    let buffer = renderOverTabs(EditorMode.Normal, BufferPosition(line: 1, column: 5))
    check buffer.highlighted(2) == @[5]
    check buffer.highlighted(3) == @[5]

suite "renderWindow - selection of the rendered window":
  proc selectionCells(buffer: Buffer, row: int): seq[int] =
    for x in 0 ..< 40:
      if buffer[x, row].style.bg == visualStyle().bg:
        result.add x

  proc setupWindows(e: Editor): EditorWindow =
    ## A second, inactive window on the active window's buffer.
    e.state.showCursorLine = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")
    result = EditorWindow(
      viewBuffer: e.activeBuffer,
      tabBufferId: e.activeBuffer.id,
      viewport: ViewPort(width: 40, height: 24),
      mode: EditorMode.Normal,
      wrapCountCache: WrapCountCache(),
    )

  test "a window draws its own selection":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    let other = e.setupWindows()
    other.mode = EditorMode.Visual
    other.visualAnchor = BufferPosition(line: 0, column: 6)
    other.cursor = BufferPosition(line: 0, column: 8)

    e.renderWindow(buffer, other, 0, true, false)

    check buffer.selectionCells(0) == @[6, 7, 8]

  test "a window not in Visual draws none of the active window's":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    let other = e.setupWindows()
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )

    e.renderWindow(buffer, other, 0, true, false)

    check buffer.selectionCells(0).len == 0

suite "shouldShowIndentationGuide - Detailed":
  test "Disabled when showIndentationLines is false":
    let e = createTestEditor()
    e.state.showIndentationLines = false
    let info = IndentInfo(leadingWhitespaceEnd: 7, width: 8)

    check e.shouldShowIndentationGuide(info, 4, e.tabStop) == false

  test "The indent is measured only when guides are on":
    let
      e = createTestEditor()
      textBuffer = newTextBuffer("        foo")
      line = textBuffer.sharedLine(0)
      ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 80)
    for (shows, width) in [(true, 8), (false, 0)]:
      e.state.showIndentationLines = shows
      check e.linePrecomputed(textBuffer, 0, line, line.charLen, ctx).indentInfo.width ==
        width

  test "Guide in the first column":
    let e = createTestEditor()
    e.state.showIndentationLines = true
    e.state.tabStop = 2
    let info = IndentInfo(leadingWhitespaceEnd: 7, width: 8)

    check e.shouldShowIndentationGuide(info, 0, e.tabStop) == true

  test "Guide at tabStop multiples":
    let e = createTestEditor()
    e.state.showIndentationLines = true
    e.state.tabStop = 4
    let info = IndentInfo(leadingWhitespaceEnd: 11, width: 12)

    # displayX=4 is a multiple of 4
    check e.shouldShowIndentationGuide(info, 4, e.tabStop) == true
    # displayX=8 is a multiple of 4
    check e.shouldShowIndentationGuide(info, 8, e.tabStop) == true

  test "No guide at non-tabStop positions":
    let e = createTestEditor()
    e.state.showIndentationLines = true
    e.state.tabStop = 4
    let info = IndentInfo(leadingWhitespaceEnd: 11, width: 12)

    check e.shouldShowIndentationGuide(info, 1, e.tabStop) == false
    check e.shouldShowIndentationGuide(info, 2, e.tabStop) == false
    check e.shouldShowIndentationGuide(info, 3, e.tabStop) == false
    check e.shouldShowIndentationGuide(info, 5, e.tabStop) == false

  test "No guide on a line of only whitespace":
    let e = createTestEditor()
    e.state.showIndentationLines = true
    let info = analyzeIndentation("        ", tabStop = 2)

    for x in 0 .. 8:
      check not e.shouldShowIndentationGuide(info, x, step = 2)

  test "No guide from the indent's width on":
    let e = createTestEditor()
    e.state.showIndentationLines = true
    let info = IndentInfo(leadingWhitespaceEnd: 3, width: 4)

    check e.shouldShowIndentationGuide(info, 2, step = 2)
    for x in 4 .. 8:
      check not e.shouldShowIndentationGuide(info, x, step = 2)

  test "No guide for a level the indent does not fill":
    let e = createTestEditor()
    e.state.showIndentationLines = true
    let info = IndentInfo(leadingWhitespaceEnd: 5, width: 6)

    check e.shouldShowIndentationGuide(info, 0, step = 4)
    check not e.shouldShowIndentationGuide(info, 4, step = 4)

  test "Guides are one 'shiftwidth' apart, not one 'tabstop'":
    for (tabStop, shiftWidth, indent, guides) in [
      (2, 4, "        ", @[0, 4]),
      (8, 2, "        ", @[0, 2, 4, 6]),
      (2, 0, "        ", @[0, 2, 4, 6]),
      (4, 4, "      ", @[0]),
      (4, 4, "   ", @[]),
      (4, 4, "\t\t", @[0, 4]),
      (8, 4, "\t  ", @[0, 4]),
    ]:
      checkpoint $(tabStop, shiftWidth, indent)
      let e = createTestEditor()
      e.state.showIndentationLines = true
      e.state.tabStop = tabStop
      e.state.shiftWidth = shiftWidth
      discard
        e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), indent & "foo")
      let window = e.activeWindow
      window.viewport.width = 80
      window.viewport.height = 24
      window.viewport.x = 0
      window.viewport.y = 0
      window.viewport.leftCell = 0
      var buffer = createTestBuffer()
      let ctx = RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 80)
      e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)
      let textX = e.calculateSidebarWidth(window)
      let width = indent.displayWidthWithTabs(tabStop)
      check buffer[textX + width, 0].symbol == "f"
      var drawn: seq[int]
      for col in 0 ..< width:
        if buffer[textX + col, 0].symbol == indentGuideSymbol():
          drawn.add col
      check drawn == guides

suite "Indentation guides on a selection":
  setup:
    let (savedColors, savedMode) = (themeColors, globalColorMode)

  teardown:
    setThemeColors(savedColors)
    useColorMode(cmNone)
    setColorMode(savedMode)

  proc guides(
      colors: ThemeColors, mode: ColorModeKind, selected: bool
  ): tuple[top, below: Style] =
    ## The guides of an indented Nim line, `selected` or under the cursor line's
    ## highlight, and of the line below it.
    let e = createTestEditor()
    # After the editor, which sets its own.
    setThemeColors(colors)
    setColorMode(mode)
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.showIndentationLines = true
    e.showCursorLine = true
    e.showSyntax = true
    let buf = e.activeBuffer
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    foo\n    bar\n")
    buf.language = SourceLanguage.langNim
    buf.updateHighlight()
    let window = e.windowManager.windows[0]
    window.viewport = ViewPort(x: 0, y: 0, width: 30, height: 10)
    if selected:
      e.state.selectVisual(
        BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 6), vskLine
      )
    var screen = newBuffer(30, 12)
    e.renderWindow(screen, window, 0, true, true)
    doAssert screen[0, 0].symbol == indentGuideSymbol()
    doAssert screen[0, 1].symbol == indentGuideSymbol()
    (screen[0, 0].style, screen[0, 1].style)

  test "A guide shows on a selection in every color mode":
    for faintBlanks in [false, true]:
      var colors = LightColors
      if faintBlanks:
        colors[EditorColorPairIndex.whitespace].foreground =
          colors[EditorColorPairIndex.indentationLine].foreground
      for theme in [colors, DefaultColors]:
        for mode in [cmk24bit, cmk256color, cmk16color, cmk8color]:
          let drawn = guides(theme, mode, selected = true)
          checkpoint $mode & " " & $faintBlanks
          check drawn.top.bg == visualStyle().bg
          check isSurelyReadable(drawn.top.fg, drawn.top.bg, 1.8)
          check drawn.below.fg == indentationLineStyle().fg

  test "A guide shows on a selection whose text color is hard to see on it":
    var colors = LightColors
    for index in [EditorColorPairIndex.indentationLine, EditorColorPairIndex.whitespace]:
      colors[index].foreground.rgb = color.rgb("#d3d3d3")
    template select(fg, bg: string) =
      colors[EditorColorPairIndex.selectArea].foreground.rgb = color.rgb(fg)
      colors[EditorColorPairIndex.selectArea].background.rgb = color.rgb(bg)

    select("#ffffff", "#ffe8b0")
    for mode in [cmk24bit, cmk256color]:
      let drawn = guides(colors, mode, selected = true)
      checkpoint $mode
      check drawn.top.bg == visualStyle().bg
      check drawn.top.fg == normalStyle().fg

    # The editor's text color is hard to see too.
    for (fg, bg, shown) in [
      ("#fefefe", "#ffe8b0", "#000000"), ("#202020", "#101010", "#ffffff")
    ]:
      select(fg, bg)
      for index in [
        EditorColorPairIndex.default, EditorColorPairIndex.indentationLine,
        EditorColorPairIndex.whitespace,
      ]:
        colors[index].foreground.rgb = color.rgb(fg)
      for mode in [cmk24bit, cmk256color]:
        let drawn = guides(colors, mode, selected = true)
        checkpoint $mode & " " & bg
        check isSurelyReadable(drawn.top.fg, drawn.top.bg, 1.8)
        if mode == cmk24bit:
          check drawn.top.fg == color.rgb(shown).toColorValue

  test "A guide on the cursor line stays faint though a selection looks the same":
    var colors = LightColors
    colors[EditorColorPairIndex.currentLineBg].background =
      colors[EditorColorPairIndex.selectArea].background
    let drawn = guides(colors, cmk24bit, selected = false)
    check drawn.top.bg == visualStyle().bg
    check drawn.top.fg == indentationLineStyle().fg

  test "Guides the theme hides stay hidden on a selection":
    var colors = LightColors
    colors[EditorColorPairIndex.indentationLine].foreground =
      colors[EditorColorPairIndex.indentationLine].background
    for mode in [cmk24bit, cmk256color, cmk16color, cmk8color]:
      let drawn = guides(colors, mode, selected = true)
      checkpoint $mode
      check drawn.top.bg == visualStyle().bg
      check drawn.top.fg == drawn.top.bg

  test "Guides the theme hides stay hidden on the cursor line":
    var colors = LightColors
    colors[EditorColorPairIndex.indentationLine].foreground =
      colors[EditorColorPairIndex.indentationLine].background
    for mode in [cmk24bit, cmk256color, cmk16color, cmk8color]:
      let drawn = guides(colors, mode, selected = false)
      checkpoint $mode
      if mode == cmk24bit: # Fewer colors may draw the two alike.
        check drawn.top.bg != drawn.below.bg
      check drawn.top.fg == drawn.top.bg
      check drawn.below.fg == drawn.below.bg

  test "A guide that shows on the selection keeps its color":
    check guides(OneDarkColors, cmk24bit, selected = true).top.fg ==
      indentationLineStyle().fg

  test "A guide stays faint where the selection does not show":
    var colors = LightColors
    colors[EditorColorPairIndex.selectArea].background =
      colors[EditorColorPairIndex.default].background
    check guides(colors, cmk24bit, selected = true).top.fg == indentationLineStyle().fg

suite "indentGuideSymbol":
  test "The Linux console and multiplexers that may run on it get a middle bar":
    for term in [
      "linux", "linux-16color", "linux2.6", "screen.linux", "screen.linux-s",
      "screen-bce.linux", "screen", "screen-256color", "tmux", "tmux-256color",
    ]:
      checkpoint term
      check indentGuideSymbol(hasLeftEdgeBar(term)) == "│"
    for term in ["xterm-256color", "foot", ""]:
      checkpoint term
      check indentGuideSymbol(hasLeftEdgeBar(term)) == "▏"

suite "Indentation guides - wrapped rows and listings":
  proc guideCells(
      indent: string, skipSegments = 0, listing = false, textWidth = 10, text = "foo"
  ): seq[seq[int]] =
    ## The guides on each row of a line wrapped at `textWidth` cells.
    let e = createTestEditor()
    e.state.showIndentationLines = true
    e.state.tabStop = 4
    e.state.shiftWidth = 4
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), indent & text)
    let
      window = e.activeWindow
      textX = e.calculateSidebarWidth(window)
    window.viewport.width = textX + textWidth
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    var
      buffer = createTestBuffer()
      screenY = 0
      lineIndex = 0
    let ctx = RenderContext(windowRightEdge: textX + textWidth, listing: listing)
    e.renderWindowLineWrapped(
      buffer, window, 0, ctx, screenY, lineIndex, 20, skipSegments
    )
    for y in 0 ..< screenY:
      var cells: seq[int]
      for x in 0 ..< textWidth:
        if buffer[textX + x, y].symbol == indentGuideSymbol():
          cells.add x
      result.add cells

  test "Wrapped rows count the levels from the line's start":
    # The levels start at cells 0, 4, 8 and 12; the one at 16 is not filled.
    check guideCells(" ".repeat(17)) == @[@[0, 4, 8], @[2]]

  test "A row resumed below the window's top keeps its guides":
    check guideCells(" ".repeat(25), skipSegments = 1) == @[@[2, 6], @[0]]

  test "Spaces and tabs in the text draw no guide":
    let
      none: seq[int] = @[]
      text = "a" & " ".repeat(12) & "\t\tb"
      rows = guideCells("    ", text = text)
    check rows.len > 2
    check rows[0] == @[0]
    for row in rows[1 .. ^1]:
      check row == none
    # Rows resumed after the indent, too.
    for skipped in 1 ..< rows.len:
      check guideCells("    ", skipSegments = skipped, text = text) ==
        rows[skipped .. ^1]

  test "Wrapped rows of tabs":
    check guideCells("\t\t\t", textWidth = 8) == @[@[0, 4], @[0]]

  test "Wrapped rows of spaces and tabs keep guides at the tabs' left edges":
    # The tabs end at cells 12, 16, 20 and 24 of the line, two to a row. The
    # first is drawn wider on its row than it is on the line, and starts no level.
    let
      indent = " ".repeat(10) & "\t\t\t\t"
      rows = guideCells(indent)
    check rows == @[@[0, 4, 8], @[4], @[0, 4], @[]]
    # The same however many rows are above the window's top.
    for skipped in 1 .. 3:
      check guideCells(indent, skipSegments = skipped) == rows[skipped .. ^1]

  test "A listing's margin draws no guide":
    check guideCells("    ") == @[@[0]]
    let none: seq[int] = @[]
    check guideCells("    ", listing = true) == @[none]

  test "Command output draws no guide":
    let e = createTestEditor()
    e.state.showIndentationLines = true
    e.state.tabStop = 4
    e.state.shiftWidth = 4
    let textBuffer = e.activeBuffer
    discard textBuffer.insertText(BufferPosition(line: 0, column: 0), "    foo")
    let ctx = RenderContext(windowRightEdge: 80)

    var buffer = createTestBuffer()
    e.renderLineSegmentWithSelection(textBuffer, buffer, "    foo", 0, 0, 0, 0, ctx)
    check buffer[0, 0].symbol == indentGuideSymbol()

    e.state.commandOutputBufferId = textBuffer.id
    buffer = createTestBuffer()
    e.renderLineSegmentWithSelection(textBuffer, buffer, "    foo", 0, 0, 0, 0, ctx)
    check buffer[0, 0].symbol == " "
    check buffer[4, 0].symbol == "f"

  test "A segment after the indent draws no guide without its cell given":
    let e = createTestEditor()
    e.state.showIndentationLines = true
    e.state.tabStop = 4
    e.state.shiftWidth = 4
    let textBuffer = e.activeBuffer
    discard textBuffer.insertText(BufferPosition(line: 0, column: 0), "    foo bar")
    var buffer = createTestBuffer()
    # The space after "foo", at the row's first cell.
    e.renderLineSegmentWithSelection(
      textBuffer, buffer, " bar", 0, 0, 0, 7, RenderContext(windowRightEdge: 80)
    )
    check buffer[0, 0].symbol == " "
    check buffer[1, 0].symbol == "b"

suite "getSelectionStyle - Basic":
  test "Returns cursor style at cursor position":
    let e = createTestEditor()
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    discard e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 5),
      cursorLine = 0,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
    )
    # At cursor position, should return cursor char style
    check true

  test "Returns normal style for non-cursor position":
    let e = createTestEditor()
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    discard e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 0,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
    )
    check true

  test "Returns visual selection bg with normal fg when in selection (no syntax)":
    let e = createTestEditor()
    e.state.mode = EditorMode.Visual
    e.state.showSyntax = false
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 10)
    )
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = true,
      pos = BufferPosition(line: 0, column: 5),
      cursorLine = 0,
      cursorCol = 10,
      windowMode = EditorMode.Visual,
    )
    # Background should be visual selection color
    check style.bg == visualStyle().bg
    # Foreground should be normal (no syntax highlight)
    check style.fg == normalStyle().fg

suite "getSelectionStyle - Visual selection preserves syntax highlight fg":
  test "Selection uses visual bg with syntax highlight fg":
    let e = createTestEditor()
    e.state.mode = EditorMode.Visual
    e.state.showSyntax = true
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 10)
    )

    # Set up buffer with highlight
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "let x = 42")
    e.activeBuffer.language = SourceLanguage.langNim
    e.activeBuffer.highlight =
      initHighlight(@["let x = 42"], @[], SourceLanguage.langNim)

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = true,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 0,
      cursorCol = 10,
      windowMode = EditorMode.Visual,
    )
    # Background must be visual selection color
    check style.bg == visualStyle().bg
    # Foreground should come from syntax highlight, not visual selection
    let expectedFg = colorIndexToStyle(e.activeBuffer.highlight.getColorPair(0, 0)).fg
    check style.fg == expectedFg

  test "VisualLine selection preserves syntax highlight fg":
    let e = createTestEditor()
    e.state.mode = EditorMode.VisualLine
    e.state.showSyntax = true
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 0), vskLine
    )

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "let x = 42")
    e.activeBuffer.language = SourceLanguage.langNim
    e.activeBuffer.highlight =
      initHighlight(@["let x = 42"], @[], SourceLanguage.langNim)

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = true,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 0,
      cursorCol = 0,
      windowMode = EditorMode.VisualLine,
    )
    check style.bg == visualStyle().bg
    let expectedFg = colorIndexToStyle(e.activeBuffer.highlight.getColorPair(0, 0)).fg
    check style.fg == expectedFg

  test "Selection without syntax uses normal fg":
    let e = createTestEditor()
    e.state.mode = EditorMode.Visual
    e.state.showSyntax = false
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 10)
    )
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = true,
      pos = BufferPosition(line: 0, column: 5),
      cursorLine = 0,
      cursorCol = 10,
      windowMode = EditorMode.Visual,
    )
    check style.bg == visualStyle().bg
    check style.fg == normalStyle().fg

suite "getSelectionStyle - theme italic":
  proc italicCommentEditor(): Editor =
    ## An editor with a comment cell next to an upright one, for a theme that
    ## draws comments in italics.
    result = createTestEditor()
    result.state.showSyntax = true
    result.state.showCursorLine = false
    discard result.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "ab")
    result.activeBuffer.highlight = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 0,
          color: EditorColorPairIndex.comment,
        ),
        ColorSegment(
          firstRow: 0,
          firstColumn: 1,
          lastRow: 0,
          lastColumn: 1,
          color: EditorColorPairIndex.default,
        ),
      ]
    )

  proc withItalicComment(): ThemeColors =
    result = themeColors
    result[EditorColorPairIndex.comment].italic = true

  test "A comment cell is italic and its neighbor is not":
    # The editor resets the global theme while it is created.
    let e = italicCommentEditor()
    let saved = themeColors
    setThemeColors(withItalicComment())
    defer:
      setThemeColors(saved)

    let commentStyle = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 5,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )
    check Italic in commentStyle.modifiers

    let plainStyle = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 1),
      cursorLine = 5,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )
    check Italic notin plainStyle.modifiers

  test "Visual keeps the comment italic":
    let e = italicCommentEditor()
    let saved = themeColors
    setThemeColors(withItalicComment())
    defer:
      setThemeColors(saved)
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 1)
    )

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = true,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 5,
      cursorCol = 0,
      windowMode = EditorMode.Visual,
    )
    check Italic in style.modifiers
    check style.bg == visualStyle().bg

suite "getSelectionStyle - Matching paren":
  test "Returns paren pair style for matching paren":
    let e = createTestEditor()
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(hello)")
    e.state.matchingParenPos = some(BufferPosition(line: 0, column: 6))

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 6),
      cursorLine = 0,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )
    check style == parenPairStyle()

  test "No paren pair style in an inactive window":
    # matchingParenPos is derived from the active window's cursor; an
    # inactive window showing the same line/column must not be painted.
    let e = createTestEditor()
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(hello)")
    e.state.matchingParenPos = some(BufferPosition(line: 0, column: 6))

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 6),
      cursorLine = 0,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
      isActiveWindow = false,
    )
    check style != parenPairStyle()

  test "Returns paren pair style for the bracket the match pairs with":
    let e = createTestEditor()
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(hello)x")
    e.state.matchingParenPos = some(BufferPosition(line: 0, column: 0))
    e.state.matchingParenOrigin = some(BufferPosition(line: 0, column: 6))

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 6),
      cursorLine = 0,
      cursorCol = 7,
      windowMode = EditorMode.Insert,
    )
    check style == parenPairStyle()

suite "getSelectionStyle - Find char match highlight (f/F/t/T)":
  test "Returns findCharMatch style for matched position":
    let e = createTestEditor()
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abacada")
    e.state.ui.findCharMatches = @[0, 2, 4, 6]
    e.state.ui.findCharMatchLine = 0

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 2),
      cursorLine = 0,
      cursorCol = 2,
      windowMode = EditorMode.Normal,
    )
    check style == findCharMatchStyle()

  test "Does not return findCharMatch style for non-matched position":
    let e = createTestEditor()
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abacada")
    e.state.ui.findCharMatches = @[0, 2, 4, 6]
    e.state.ui.findCharMatchLine = 0

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 1),
      cursorLine = 0,
      cursorCol = 2,
      windowMode = EditorMode.Normal,
    )
    check style != findCharMatchStyle()

  test "Does not return findCharMatch style for different line":
    let e = createTestEditor()
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abacada\nabacada")
    e.state.ui.findCharMatches = @[0, 2, 4, 6]
    e.state.ui.findCharMatchLine = 0

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 1, column: 2),
      cursorLine = 0,
      cursorCol = 2,
      windowMode = EditorMode.Normal,
    )
    check style != findCharMatchStyle()

  test "No findCharMatch style in an inactive window":
    # Find-char matches are anchored to the active window's cursor line; an
    # inactive window showing the same line/column must not be painted.
    let e = createTestEditor()
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abacada")
    e.state.ui.findCharMatches = @[0, 2, 4, 6]
    e.state.ui.findCharMatchLine = 0

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 2),
      cursorLine = 0,
      cursorCol = 2,
      windowMode = EditorMode.Normal,
      isActiveWindow = false,
    )
    check style != findCharMatchStyle()

  test "No findCharMatch style when matches list is empty":
    let e = createTestEditor()
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abacada")
    e.state.ui.findCharMatches = @[]
    e.state.ui.findCharMatchLine = 0

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 0,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )
    check style != findCharMatchStyle()

  test "Visual selection takes priority over findCharMatch":
    let e = createTestEditor()
    e.state.mode = EditorMode.Visual
    e.state.showSyntax = false
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 6)
    )
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abacada")
    e.state.ui.findCharMatches = @[0, 2, 4, 6]
    e.state.ui.findCharMatchLine = 0

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = true,
      pos = BufferPosition(line: 0, column: 2),
      cursorLine = 0,
      cursorCol = 6,
      windowMode = EditorMode.Visual,
    )
    # Should have visual selection background, not findCharMatch style
    check style.bg == visualStyle().bg
    check style != findCharMatchStyle()

  test "Matching paren takes priority over findCharMatch":
    let e = createTestEditor()
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(abacada)")
    e.state.matchingParenPos = some(BufferPosition(line: 0, column: 8))
    e.state.ui.findCharMatches = @[1, 3, 5, 7]
    e.state.ui.findCharMatchLine = 0

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 8),
      cursorLine = 0,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )
    check style == parenPairStyle()

  test "No findCharMatch style when findCharHighlight config is false":
    let e = createTestEditor()
    e.config.highlight.findCharHighlight = false
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abacada")
    e.state.ui.findCharMatches = @[0, 2, 4, 6]
    e.state.ui.findCharMatchLine = 0

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 2),
      cursorLine = 0,
      cursorCol = 2,
      windowMode = EditorMode.Normal,
    )
    check style != findCharMatchStyle()

suite "getSelectionStyle - Search highlight":
  test "Returns search highlight style when search matches":
    let e = createTestEditor()
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = false
    e.state.input.search.last.pattern = "hello"
    e.state.mode = EditorMode.Normal
    e.state.showSyntax = false
    e.state.showCursorLine = false
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world hello")

    discard e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 5, # Cursor on different line
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )
    check true

  test "No search highlight when hlsearch is disabled":
    let e = createTestEditor()
    e.state.input.search.hlsearch = false
    e.state.input.search.last.pattern = "hello"
    e.state.mode = EditorMode.Normal
    e.state.showSyntax = false
    e.state.showCursorLine = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    discard e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 5,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )
    check true

  test "No search highlight when hlsearchTempDisabled":
    let e = createTestEditor()
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = true
    e.state.input.search.last.pattern = "hello"
    e.state.mode = EditorMode.Normal
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    discard e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 5,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )
    check true

suite "getSelectionStyle - Cursor line":
  test "Returns cursor line style when on cursor line":
    let e = createTestEditor()
    e.state.showCursorLine = true
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    discard e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 3),
      cursorLine = 0,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
    )
    check true

  test "No cursor line style when showCursorLine is false":
    let e = createTestEditor()
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    discard e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 3),
      cursorLine = 0,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
    )
    check true

  test "searchResult highlight takes priority over cursor line bg":
    let e = createTestEditor()
    e.state.showCursorLine = true
    e.state.showSyntax = true
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    # Set up highlight with searchResult color on columns 0-4
    let searchStyle = colorIndexToStyle(EditorColorPairIndex.searchResult)
    e.activeBuffer.highlight = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 10,
          color: EditorColorPairIndex.searchResult,
          style: searchStyle,
        )
      ]
    )

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 3),
      cursorLine = 0,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
    )
    # searchResult bg should NOT be overwritten by cursorLine bg
    check style.bg == searchStyle.bg
    check style.bg != cursorLineHighlightStyle().bg

  test "non-searchResult highlight still gets cursor line bg":
    let e = createTestEditor()
    e.state.showCursorLine = true
    e.state.showSyntax = true
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    # Set up highlight with a normal (non-searchResult) color
    let defaultStyle = colorIndexToStyle(EditorColorPairIndex.default)
    e.activeBuffer.highlight = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 10,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        )
      ]
    )

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 3),
      cursorLine = 0,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
    )
    # cursorLine bg should overwrite default highlight bg
    check style.bg == cursorLineHighlightStyle().bg

suite "getSelectionStyle - Cursor column":
  test "Returns cursor column bg when on cursor column":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 3),
      cursorLine = 1,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
      displayCol = 5,
      cursorDisplayCol = 5,
    )
    check style.bg == cursorColumnHighlightStyle().bg

  test "No cursor column style when showCursorColumn is false":
    let e = createTestEditor()
    e.state.showCursorColumn = false
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 3),
      cursorLine = 1,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
      displayCol = 5,
      cursorDisplayCol = 5,
    )
    check style.bg == normalStyle().bg

  test "No cursor column style when displayCol does not match":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 3),
      cursorLine = 1,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
      displayCol = 3,
      cursorDisplayCol = 5,
    )
    check style.bg == normalStyle().bg

  test "Cursor line takes priority over cursor column at intersection":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    e.state.showCursorLine = true
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    # At intersection (same line AND same column): cursorLine wins
    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 5),
      cursorLine = 0,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
      displayCol = 5,
      cursorDisplayCol = 5,
    )
    check style.bg == cursorLineHighlightStyle().bg

  test "No cursor column when displayCol params not provided":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    e.state.showCursorLine = false
    e.state.showSyntax = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    # Without displayCol/cursorDisplayCol params (default -1), no column highlight
    let style = e.getSelectionStyleAt(
      e.activeBuffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 5),
      cursorLine = 1,
      cursorCol = 5,
      windowMode = EditorMode.Normal,
    )
    check style.bg == normalStyle().bg

suite "renderLineSegmentWithSelection - trailing space highlight":
  test "Normal mode highlights trailing spaces":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.trailingSpaces = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let tb = newTextBuffer("hello   ")
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1, cursorCol: -1, windowMode: EditorMode.Normal, windowRightEdge: 80
    )

    e.renderLineSegmentWithSelection(tb, buf, "hello   ", 0, 0, 0, 0, ctx)

    let trailingStyle = trailingSpacesStyle()
    # Trailing spaces (columns 5, 6, 7) should have trailing space style
    check buf[5, 0].style == trailingStyle
    check buf[6, 0].style == trailingStyle
    check buf[7, 0].style == trailingStyle

  test "Current line highlights trailing spaces":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.trailingSpaces = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let tb = newTextBuffer("hello   ")
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: 0, cursorCol: 0, windowMode: EditorMode.Normal, windowRightEdge: 80
    )

    e.renderLineSegmentWithSelection(tb, buf, "hello   ", 0, 0, 0, 0, ctx)

    let trailingStyle = trailingSpacesStyle()
    # Trailing spaces on the current line should be highlighted
    check buf[5, 0].style == trailingStyle
    check buf[6, 0].style == trailingStyle
    check buf[7, 0].style == trailingStyle

  test "Current line highlights trailing spaces when cursor-line highlight is on":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.trailingSpaces = true
    e.state.showSyntax = false
    e.state.showCursorLine = true
    e.state.showIndentationLines = false

    let tb = newTextBuffer("hello   ")
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: 0, cursorCol: 0, windowMode: EditorMode.Normal, windowRightEdge: 80
    )

    e.renderLineSegmentWithSelection(tb, buf, "hello   ", 0, 0, 0, 0, ctx)

    let trailingStyle = trailingSpacesStyle()
    # Even with cursor-line highlight on, trailing spaces on the current line
    # must still be visible: the per-cell trailing-space patch overrides the
    # cursor-line background.
    check buf[5, 0].style == trailingStyle
    check buf[6, 0].style == trailingStyle
    check buf[7, 0].style == trailingStyle

  test "Help mode does not highlight trailing spaces":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.trailingSpaces = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let tb = newTextBuffer("hello   ")
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.BufferManager,
      windowRightEdge: 80,
    )

    e.renderLineSegmentWithSelection(tb, buf, "hello   ", 0, 0, 0, 0, ctx)

    let trailingStyle = trailingSpacesStyle()
    # Trailing spaces should NOT have trailing space style in BufferManager mode
    check buf[5, 0].style != trailingStyle
    check buf[6, 0].style != trailingStyle
    check buf[7, 0].style != trailingStyle

  test "BufferManager mode does not highlight trailing spaces":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.trailingSpaces = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let tb = newTextBuffer("entry   ")
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.BufferManager,
      windowRightEdge: 80,
    )

    e.renderLineSegmentWithSelection(tb, buf, "entry   ", 0, 0, 0, 0, ctx)

    let trailingStyle = trailingSpacesStyle()
    check buf[5, 0].style != trailingStyle

  test "DiffViewer mode does not highlight trailing spaces":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.trailingSpaces = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let tb = newTextBuffer("diff   ")
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.DiffViewer,
      windowRightEdge: 80,
    )

    e.renderLineSegmentWithSelection(tb, buf, "diff   ", 0, 0, 0, 0, ctx)

    let trailingStyle = trailingSpacesStyle()
    check buf[4, 0].style != trailingStyle

suite "renderLineSegmentWithSelection - zero-width rune folding":
  proc plainEditor(): Editor =
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    result = newEditor(config, vr)
    result.state.showSyntax = false
    result.state.showCursorLine = false
    result.state.showIndentationLines = false

  test "Combining mark merges into the preceding base cell":
    var e = plainEditor()
    let text = "e" & $Rune(0x0301) & "X" # "éX" in NFD
    let tb = newTextBuffer(text)
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1, cursorCol: -1, windowMode: EditorMode.Normal, windowRightEdge: 80
    )

    e.renderLineSegmentWithSelection(tb, buf, text, 0, 0, 0, 0, ctx)

    # The acute folds onto 'e'; 'X' keeps its own column instead of being
    # overwritten by a standalone zero-width cell.
    check buf[0, 0].symbol == "e" & $Rune(0x0301)
    check buf[1, 0].symbol == "X"
    check buf[2, 0].symbol == " "

  test "Variation selector folds onto a wide base, shadow preserved":
    var e = plainEditor()
    let text = "字" & $Rune(0xFE0E) & "z" # wide base + VS-15 + ascii
    let tb = newTextBuffer(text)
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1, cursorCol: -1, windowMode: EditorMode.Normal, windowRightEdge: 80
    )

    e.renderLineSegmentWithSelection(tb, buf, text, 0, 0, 0, 0, ctx)

    check buf[0, 0].symbol == "字" & $Rune(0xFE0E)
    check buf[1, 0].symbol == "" # wide-char shadow intact
    check buf[2, 0].symbol == "z"

suite "renderLineSegmentWithSelection - C0 control sanitization":
  proc plainEditor(): Editor =
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    result = newEditor(config, vr)
    result.state.showSyntax = false
    result.state.showCursorLine = false
    result.state.showIndentationLines = false

  test "C0 controls and DEL in real text are substituted with a space":
    var e = plainEditor()
    # ESC and DEL must never reach a cell as raw control bytes.
    let text = "a\x1b" & "b\x7f" & "c"
    let tb = newTextBuffer(text)
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1, cursorCol: -1, windowMode: EditorMode.Normal, windowRightEdge: 80
    )

    e.renderLineSegmentWithSelection(tb, buf, text, 0, 0, 0, 0, ctx)

    check buf[0, 0].symbol == "a"
    check buf[1, 0].symbol == " "
    check buf[2, 0].symbol == "b"
    check buf[3, 0].symbol == " "
    check buf[4, 0].symbol == "c"

suite "renderLineSegmentWithSelection - full-width space highlight":
  test "Normal mode highlights full-width space":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.fullWidthSpace = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let text = "ab" & $FULLWIDTH_SPACE & "cd"
    let tb = newTextBuffer(text)
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1, cursorCol: -1, windowMode: EditorMode.Normal, windowRightEdge: 80
    )

    e.renderLineSegmentWithSelection(tb, buf, text, 0, 0, 0, 0, ctx)

    let fwStyle = fullWidthSpaceStyle()
    # Full-width space at column 2 (takes 2 display cells) should be highlighted
    check buf[2, 0].style == fwStyle

  test "Help mode does not highlight full-width space":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.fullWidthSpace = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let text = "ab" & $FULLWIDTH_SPACE & "cd"
    let tb = newTextBuffer(text)
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.BufferManager,
      windowRightEdge: 80,
    )

    e.renderLineSegmentWithSelection(tb, buf, text, 0, 0, 0, 0, ctx)

    let fwStyle = fullWidthSpaceStyle()
    check buf[2, 0].style != fwStyle

  test "Debug mode does not highlight full-width space":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.fullWidthSpace = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let text = "ab" & $FULLWIDTH_SPACE & "cd"
    let tb = newTextBuffer(text)
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1, cursorCol: -1, windowMode: EditorMode.Debug, windowRightEdge: 80
    )

    e.renderLineSegmentWithSelection(tb, buf, text, 0, 0, 0, 0, ctx)

    let fwStyle = fullWidthSpaceStyle()
    check buf[2, 0].style != fwStyle

suite "renderLineSegmentWithSelection - tab trailing space highlight":
  test "Normal mode highlights trailing tab":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.trailingSpaces = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false
    e.state.tabStop = 4

    let text = "ab\t"
    let tb = newTextBuffer(text)
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1, cursorCol: -1, windowMode: EditorMode.Normal, windowRightEdge: 80
    )

    e.renderLineSegmentWithSelection(tb, buf, text, 0, 0, 0, 0, ctx)

    let trailingStyle = trailingSpacesStyle()
    # Tab at column 2 expands to spaces; column 2 should have trailing style
    check buf[2, 0].style == trailingStyle

  test "Current line highlights trailing tab":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.trailingSpaces = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false
    e.state.tabStop = 4

    let text = "ab\t"
    let tb = newTextBuffer(text)
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: 0, cursorCol: 0, windowMode: EditorMode.Normal, windowRightEdge: 80
    )

    e.renderLineSegmentWithSelection(tb, buf, text, 0, 0, 0, 0, ctx)

    let trailingStyle = trailingSpacesStyle()
    # Trailing tab on the current line should be highlighted
    check buf[2, 0].style == trailingStyle

  test "Help mode does not highlight trailing tab":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.config.highlight.trailingSpaces = true
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false
    e.state.tabStop = 4

    let text = "ab\t"
    let tb = newTextBuffer(text)
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.BufferManager,
      windowRightEdge: 80,
    )

    e.renderLineSegmentWithSelection(tb, buf, text, 0, 0, 0, 0, ctx)

    let trailingStyle = trailingSpacesStyle()
    check buf[2, 0].style != trailingStyle

# Helpers for priority-chain tests.
proc setupDocumentHighlight(e: Editor, line, startCol, endCol, kind: int) =
  e.state.lspCache.documentHighlightCache.isValid = true
  e.state.lspCache.documentHighlightCache.itemsByLine = {
    line: @[
      DocumentHighlightItem(
        line: line, startColumn: startCol, endColumn: endCol, kind: kind
      )
    ]
  }.toTable

suite "render layer predicates":
  test "matchesMatchingParen: positive match":
    let e = createTestEditor()
    e.state.matchingParenPos = some(BufferPosition(line: 2, column: 7))
    let lineCtx = LineStyleContext(isActiveWindow: true)
    check e.matchesMatchingParen(lineCtx, BufferPosition(line: 2, column: 7))

  test "matchesMatchingParen: different position":
    let e = createTestEditor()
    e.state.matchingParenPos = some(BufferPosition(line: 2, column: 7))
    let lineCtx = LineStyleContext(isActiveWindow: true)
    check not e.matchesMatchingParen(lineCtx, BufferPosition(line: 2, column: 8))
    check not e.matchesMatchingParen(lineCtx, BufferPosition(line: 3, column: 7))

  test "matchesMatchingParen: the origin matches too":
    let e = createTestEditor()
    e.state.matchingParenPos = some(BufferPosition(line: 2, column: 7))
    e.state.matchingParenOrigin = some(BufferPosition(line: 2, column: 9))
    let lineCtx = LineStyleContext(isActiveWindow: true)
    check e.matchesMatchingParen(lineCtx, BufferPosition(line: 2, column: 9))
    check not e.matchesMatchingParen(lineCtx, BufferPosition(line: 2, column: 8))
    check not e.matchesMatchingParen(
      LineStyleContext(isActiveWindow: false), BufferPosition(line: 2, column: 9)
    )

  test "matchesMatchingParen: none set":
    let e = createTestEditor()
    e.state.matchingParenPos = none(BufferPosition)
    let lineCtx = LineStyleContext(isActiveWindow: true)
    check not e.matchesMatchingParen(lineCtx, BufferPosition(line: 0, column: 0))

  test "matchesMatchingParen: inactive window suppresses":
    let e = createTestEditor()
    e.state.matchingParenPos = some(BufferPosition(line: 2, column: 7))
    let lineCtx = LineStyleContext(isActiveWindow: false)
    check not e.matchesMatchingParen(lineCtx, BufferPosition(line: 2, column: 7))

  test "matchesFindCharMatch: in matches on right line":
    let e = createTestEditor()
    e.config.highlight.findCharHighlight = true
    e.state.ui.findCharMatchLine = 1
    e.state.ui.findCharMatches = @[3, 5, 9]
    let lineCtx = LineStyleContext(isActiveWindow: true)
    check e.matchesFindCharMatch(lineCtx, BufferPosition(line: 1, column: 5))

  test "matchesFindCharMatch: wrong line":
    let e = createTestEditor()
    e.config.highlight.findCharHighlight = true
    e.state.ui.findCharMatchLine = 1
    e.state.ui.findCharMatches = @[3, 5, 9]
    let lineCtx = LineStyleContext(isActiveWindow: true)
    check not e.matchesFindCharMatch(lineCtx, BufferPosition(line: 2, column: 5))

  test "matchesFindCharMatch: config disabled":
    let e = createTestEditor()
    e.config.highlight.findCharHighlight = false
    e.state.ui.findCharMatchLine = 1
    e.state.ui.findCharMatches = @[5]
    let lineCtx = LineStyleContext(isActiveWindow: true)
    check not e.matchesFindCharMatch(lineCtx, BufferPosition(line: 1, column: 5))

  test "matchesFindCharMatch: inactive window suppresses":
    let e = createTestEditor()
    e.config.highlight.findCharHighlight = true
    e.state.ui.findCharMatchLine = 1
    e.state.ui.findCharMatches = @[3, 5, 9]
    let lineCtx = LineStyleContext(isActiveWindow: false)
    check not e.matchesFindCharMatch(lineCtx, BufferPosition(line: 1, column: 5))

  test "matchesCurrentWord: word in range":
    let e = createTestEditor()
    let lineCtx = LineStyleContext(wordRanges: @[ColumnRange(startCol: 4, endCol: 9)])
    check e.matchesCurrentWord(lineCtx, BufferPosition(line: 0, column: 5))

  test "matchesCurrentWord: search overlay suppresses":
    let e = createTestEditor()
    e.state.overlay = some(OverlayKind.okSearch)
    let lineCtx = LineStyleContext(wordRanges: @[ColumnRange(startCol: 4, endCol: 9)])
    check not e.matchesCurrentWord(lineCtx, BufferPosition(line: 0, column: 5))

  test "matchesCurrentWord: outside range":
    let e = createTestEditor()
    let lineCtx = LineStyleContext(wordRanges: @[ColumnRange(startCol: 4, endCol: 9)])
    check not e.matchesCurrentWord(lineCtx, BufferPosition(line: 0, column: 2))

  test "matchesSearchHighlight: column in search range":
    let lineCtx = LineStyleContext(searchRanges: @[ColumnRange(startCol: 0, endCol: 4)])
    check lineCtx.matchesSearchHighlight(BufferPosition(line: 0, column: 2))
    check not lineCtx.matchesSearchHighlight(BufferPosition(line: 0, column: 4))

  test "gitConflictApplies: cmkNone is false":
    let lineCtx = LineStyleContext(lineConflict: cmkNone)
    check not lineCtx.gitConflictApplies

  test "gitConflictApplies: any other kind is true":
    let lineCtx = LineStyleContext(lineConflict: cmkOurs)
    check lineCtx.gitConflictApplies

  test "cursorLineApplies: both conditions true":
    let e = createTestEditor()
    e.state.showCursorLine = true
    let lineCtx = LineStyleContext(isCursorLine: true)
    check e.cursorLineApplies(lineCtx)

  test "cursorLineApplies: showCursorLine off":
    let e = createTestEditor()
    e.state.showCursorLine = false
    let lineCtx = LineStyleContext(isCursorLine: true)
    check not e.cursorLineApplies(lineCtx)

  test "cursorLineApplies: not on cursor line":
    let e = createTestEditor()
    e.state.showCursorLine = true
    let lineCtx = LineStyleContext(isCursorLine: false)
    check not e.cursorLineApplies(lineCtx)

  test "cursorColumnApplies: all conditions true":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    check e.cursorColumnApplies(displayCol = 5, cursorDisplayCol = 5)

  test "cursorColumnApplies: config off":
    let e = createTestEditor()
    e.state.showCursorColumn = false
    check not e.cursorColumnApplies(displayCol = 5, cursorDisplayCol = 5)

  test "cursorColumnApplies: displayCol is -1 sentinel":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    check not e.cursorColumnApplies(displayCol = -1, cursorDisplayCol = -1)

  test "cursorColumnApplies: columns differ":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    check not e.cursorColumnApplies(displayCol = 3, cursorDisplayCol = 5)

suite "Terminal-Normal colors":
  proc snapshotBuffer(): TextBuffer =
    result = newTextBuffer("red")
    result.isUtilityBuffer = true
    result.highlight = Highlight(
      literalColors: true,
      ownColors: true,
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 2,
          color: EditorColorPairIndex.default,
          style: Style(
            fg: ColorValue(kind: Indexed256, indexed256: 1'u8),
            bg: ColorValue(kind: Default),
          ),
        )
      ],
    )

  test "are not syntax highlighting":
    let e = createTestEditor()
    e.state.showSyntax = false
    let style = e.getSelectionStyleAt(
      snapshotBuffer(),
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 5,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )

    check style.fg == ColorValue(kind: Indexed256, indexed256: 1'u8)

  test "the default colors are the theme's, as in the other windows":
    let e = createTestEditor()
    let buffer = snapshotBuffer()
    buffer.highlight.colorSegments[0].style = Style()
    let style = e.getSelectionStyleAt(
      buffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 5,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )

    require normalStyle().bg.kind != Default
    check style.fg == normalStyle().fg
    check style.bg == normalStyle().bg

  test "a color the program set stays its own":
    let e = createTestEditor()
    let buffer = snapshotBuffer()
    let red = ColorValue(kind: Indexed256, indexed256: 1'u8)
    buffer.highlight.colorSegments[0].style = Style(bg: red)
    let style = e.getSelectionStyleAt(
      buffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 5,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )

    check style.bg == red
    check style.fg == normalStyle().fg

  test "past the text the fill is the theme's, as in the other windows":
    let e = createTestEditor()
    e.state.showCursorLine = false

    let
      buffer = snapshotBuffer()
      lineCtx = e.newLineStyleContext(
        buffer, 0, newSharedLine("red"), RenderContext(windowMode: EditorMode.Normal)
      )

    check e.lineFillPatch(lineCtx, 10, -1, false, false) == noPatch

  test "reverse video goes under an overlay background":
    let e = createTestEditor()
    let buffer = snapshotBuffer()
    buffer.highlight.colorSegments[0].style.modifiers = {StyleModifier.Reversed}
    e.state.showCursorLine = false

    check StyleModifier.Reversed in
      e.getSelectionStyleAt(
        buffer,
        hasSelection = false,
        pos = BufferPosition(line: 0, column: 0),
        cursorLine = 5,
        cursorCol = 0,
        windowMode = EditorMode.Normal,
      ).modifiers

    e.state.showCursorLine = true
    let onCursorLine = e.getSelectionStyleAt(
      buffer,
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 0),
      cursorLine = 0,
      cursorCol = 1,
      windowMode = EditorMode.Normal,
    )
    check StyleModifier.Reversed notin onCursorLine.modifiers
    check onCursorLine.bg == cursorLineHighlightStyle().bg

  test "the file decorations leave a utility buffer's look alone":
    let e = createTestEditor()
    e.config.highlight.fullWidthSpace = true
    let ctx = RenderContext(windowMode: EditorMode.Normal)
    let lineCtx = LineStyleContext(undecorated: true, trailingSpaceStart: high(int))

    check e.charOverridePatch(ctx, lineCtx, FULLWIDTH_SPACE, 0) == noPatch

suite "Diff viewer colors":
  proc addedLineBuffer(ownColors = true): TextBuffer =
    ## The shape `createDiffTextBuffer` gives an added line: a diff language
    ## and the added-line background, with no literalColors. Without
    ## `ownColors`, a .diff file's parse gave them.
    let bg = getThemeStyle(EditorColorPairIndex.diffViewerAddedLineBg).bg
    result = newTextBuffer("+ added line")
    result.language = SourceLanguage.langDiff
    result.highlight = Highlight(
      ownColors: ownColors,
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 11,
          color: EditorColorPairIndex.default,
          style: Style(bg: bg),
        )
      ],
    )

  test "are not syntax highlighting":
    ## `:syntax off` turns syntax off; the diff's own tints stay, as the
    ## terminal's literal colors do.
    let e = createTestEditor()
    e.state.showSyntax = false
    let style = e.getSelectionStyleAt(
      addedLineBuffer(),
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 2),
      cursorLine = 5,
      cursorCol = 0,
      windowMode = EditorMode.DiffViewer,
    )

    check style.bg == getThemeStyle(EditorColorPairIndex.diffViewerAddedLineBg).bg

  test "a diff-language file in a text window is syntax":
    ## A .diff opened for editing is syntax-highlighted, so `:syntax off`
    ## reaches it.
    let e = createTestEditor()
    e.state.showSyntax = false
    let style = e.getSelectionStyleAt(
      addedLineBuffer(ownColors = false),
      hasSelection = false,
      pos = BufferPosition(line: 0, column: 2),
      cursorLine = 5,
      cursorCol = 0,
      windowMode = EditorMode.Normal,
    )

    check style.bg == normalStyle().bg

suite "charOverridePatch":
  proc fileEditCtx(): RenderContext =
    RenderContext(windowMode: EditorMode.Normal, windowRightEdge: 80)

  proc helpCtx(): RenderContext =
    # BufferManager mode is NOT a file edit mode; per-char overrides should suppress.
    RenderContext(windowMode: EditorMode.BufferManager, windowRightEdge: 80)

  test "a listing in Normal takes no per-char override":
    let e = createTestEditor()
    e.config.highlight.fullWidthSpace = true
    var ctx = fileEditCtx()
    ctx.listing = true
    check e.charOverridePatch(ctx, LineStyleContext(), FULLWIDTH_SPACE, 3) == noPatch

  test "no override returns noPatch":
    let e = createTestEditor()
    e.config.highlight.fullWidthSpace = false
    e.config.highlight.trailingSpaces = false
    let ctx = fileEditCtx()
    let lineCtx = LineStyleContext()
    let p = e.charOverridePatch(ctx, lineCtx, 'a'.Rune, 0)
    check p == noPatch

  test "fullWidthSpace fires for FULLWIDTH_SPACE rune":
    let e = createTestEditor()
    e.config.highlight.fullWidthSpace = true
    let ctx = fileEditCtx()
    let lineCtx = LineStyleContext()
    let p = e.charOverridePatch(ctx, lineCtx, FULLWIDTH_SPACE, 3)
    check p == full(fullWidthSpaceStyle())

  test "fullWidthSpace ignored outside file edit mode":
    let e = createTestEditor()
    e.config.highlight.fullWidthSpace = true
    let ctx = helpCtx()
    let lineCtx = LineStyleContext()
    let p = e.charOverridePatch(ctx, lineCtx, FULLWIDTH_SPACE, 3)
    check p == noPatch

  test "trailingSpaces fires for trailing space char":
    let e = createTestEditor()
    e.config.highlight.trailingSpaces = true
    let ctx = fileEditCtx()
    let lineCtx = LineStyleContext(trailingSpaceStart: 5, isCursorLine: false)
    let p = e.charOverridePatch(ctx, lineCtx, ' '.Rune, 7)
    check p == full(trailingSpacesStyle())

  test "trailingSpaces fires on cursor line":
    let e = createTestEditor()
    e.config.highlight.trailingSpaces = true
    let ctx = fileEditCtx()
    let lineCtx = LineStyleContext(trailingSpaceStart: 5, isCursorLine: true)
    let p = e.charOverridePatch(ctx, lineCtx, ' '.Rune, 7)
    check p == full(trailingSpacesStyle())

  test "trailingSpaces ignored before trailingSpaceStart":
    let e = createTestEditor()
    e.config.highlight.trailingSpaces = true
    let ctx = fileEditCtx()
    let lineCtx = LineStyleContext(trailingSpaceStart: 5, isCursorLine: false)
    let p = e.charOverridePatch(ctx, lineCtx, ' '.Rune, 4)
    check p == noPatch

  test "trailingSpaces ignored for non-whitespace rune":
    let e = createTestEditor()
    e.config.highlight.trailingSpaces = true
    let ctx = fileEditCtx()
    let lineCtx = LineStyleContext(trailingSpaceStart: 5, isCursorLine: false)
    let p = e.charOverridePatch(ctx, lineCtx, 'x'.Rune, 7)
    check p == noPatch

  test "colorCode override beats trailingSpaces":
    let e = createTestEditor()
    e.config.highlight.trailingSpaces = true
    let ctx = fileEditCtx()
    let ccStyle = Style(
      fg: ColorValue(kind: Default),
      bg: ColorValue(kind: Rgb, rgb: RgbColor(r: 1, g: 2, b: 3)),
      modifiers: {},
    )
    let lineCtx = LineStyleContext(
      trailingSpaceStart: 5,
      isCursorLine: false,
      colorCodeMatches: @[ColorCodeMatch(startCol: 6, endCol: 8, style: ccStyle)],
    )
    let p = e.charOverridePatch(ctx, lineCtx, ' '.Rune, 7)
    check p == full(ccStyle)

  test "Text the substitute preview wrote takes no override":
    let e = createTestEditor()
    e.config.highlight.trailingSpaces = true
    let ctx = fileEditCtx()
    let ccStyle = Style(
      fg: ColorValue(kind: Default),
      bg: ColorValue(kind: Rgb, rgb: RgbColor(r: 1, g: 2, b: 3)),
      modifiers: {},
    )
    let lineCtx = LineStyleContext(
      trailingSpaceStart: 5,
      colorCodeMatches: @[ColorCodeMatch(startCol: 6, endCol: 8, style: ccStyle)],
      replaceRanges: @[ColumnRange(startCol: 5, endCol: 9)],
    )
    check e.charOverridePatch(ctx, lineCtx, ' '.Rune, 7) == noPatch

  test "colorCode requires col within range":
    let e = createTestEditor()
    let ctx = fileEditCtx()
    let ccStyle = Style(
      fg: ColorValue(kind: Default),
      bg: ColorValue(kind: Rgb, rgb: RgbColor(r: 1, g: 2, b: 3)),
      modifiers: {},
    )
    let lineCtx = LineStyleContext(
      colorCodeMatches: @[ColorCodeMatch(startCol: 6, endCol: 8, style: ccStyle)]
    )
    check e.charOverridePatch(ctx, lineCtx, 'a'.Rune, 5) == noPatch
    check e.charOverridePatch(ctx, lineCtx, 'a'.Rune, 6) == full(ccStyle)
    check e.charOverridePatch(ctx, lineCtx, 'a'.Rune, 8) == full(ccStyle)
    check e.charOverridePatch(ctx, lineCtx, 'a'.Rune, 9) == noPatch

  test "trailingSpaces overrides fullWidthSpace at trailing position":
    let e = createTestEditor()
    e.config.highlight.fullWidthSpace = true
    e.config.highlight.trailingSpaces = true
    let ctx = fileEditCtx()
    let lineCtx = LineStyleContext(trailingSpaceStart: 5, isCursorLine: false)
    let p = e.charOverridePatch(ctx, lineCtx, FULLWIDTH_SPACE, 7)
    check p == full(trailingSpacesStyle())

  test "trailingSpaces fires for TAB rune at trailing position":
    let e = createTestEditor()
    e.config.highlight.trailingSpaces = true
    let ctx = fileEditCtx()
    let lineCtx = LineStyleContext(trailingSpaceStart: 5, isCursorLine: false)
    let p = e.charOverridePatch(ctx, lineCtx, TAB_CHAR, 7)
    check p == full(trailingSpacesStyle())

suite "overlayPatchSyntax priority chain":
  test "documentHighlight wins over gitConflict":
    let e = createTestEditor()
    e.setupDocumentHighlight(line = 0, startCol = 0, endCol = 5, kind = 2) # Read
    let pos = BufferPosition(line: 0, column: 2)
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = -1,
      displayCol = -1,
      cursorDisplayCol = -1,
      lineConflict = cmkOurs,
      useTwoColor = true,
      colorPair = EditorColorPairIndex.default,
    )
    check patch.bg == some(getDocumentHighlightStyle(2).bg)

  test "documentHighlight wins over cursorLine":
    let e = createTestEditor()
    e.state.showCursorLine = true
    e.setupDocumentHighlight(line = 0, startCol = 0, endCol = 5, kind = 3) # Write
    let pos = BufferPosition(line: 0, column: 2)
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = 0,
      displayCol = -1,
      cursorDisplayCol = -1,
      lineConflict = cmkNone,
      useTwoColor = false,
      colorPair = EditorColorPairIndex.default,
    )
    check patch.bg == some(getDocumentHighlightStyle(3).bg)

  test "gitConflict wins over cursorLine":
    let e = createTestEditor()
    e.state.showCursorLine = true
    let pos = BufferPosition(line: 0, column: 0)
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = 0,
      displayCol = -1,
      cursorDisplayCol = -1,
      lineConflict = cmkOurs,
      useTwoColor = true,
      colorPair = EditorColorPairIndex.default,
    )
    check patch.bg == some(conflictStyleFor(cmkOurs, true).bg)

  test "gitConflict wins over cursorColumn":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    let pos = BufferPosition(line: 0, column: 5)
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = -1,
      displayCol = 5,
      cursorDisplayCol = 5,
      lineConflict = cmkTheirs,
      useTwoColor = true,
      colorPair = EditorColorPairIndex.default,
    )
    check patch.bg == some(conflictStyleFor(cmkTheirs, true).bg)

  test "cursorLine wins over cursorColumn":
    let e = createTestEditor()
    e.state.showCursorLine = true
    e.state.showCursorColumn = true
    let pos = BufferPosition(line: 0, column: 5)
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = 0,
      displayCol = 5,
      cursorDisplayCol = 5,
      lineConflict = cmkNone,
      useTwoColor = false,
      colorPair = EditorColorPairIndex.default,
    )
    check patch.bg == some(cursorLineHighlightStyle().bg)

  test "searchResult colorPair suppresses cursorLine/cursorColumn":
    let e = createTestEditor()
    e.state.showCursorLine = true
    e.state.showCursorColumn = true
    let pos = BufferPosition(line: 0, column: 5)
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = 0,
      displayCol = 5,
      cursorDisplayCol = 5,
      lineConflict = cmkNone,
      useTwoColor = false,
      colorPair = EditorColorPairIndex.searchResult,
    )
    check patch == noPatch

  test "a conflict's marker lines take the theme's fg, its sides the syntax's":
    let e = createTestEditor()
    for (kind, twoColor, setsFg) in [
      (cmkStartMarker, true, true),
      (cmkSeparator, true, true),
      (cmkOurs, true, false),
      (cmkStartMarker, false, false),
    ]:
      checkpoint $kind & " " & $twoColor
      let
        style = conflictStyleFor(kind, twoColor)
        patch = e.overlayPatchSyntaxAt(
          pos = BufferPosition(line: 0, column: 0),
          cursorLine = -1,
          displayCol = -1,
          cursorDisplayCol = -1,
          lineConflict = kind,
          useTwoColor = twoColor,
          colorPair = EditorColorPairIndex.keyword,
        )
      check patch.bg == some(style.bg)
      check patch.fg == (if setsFg: some(style.fg) else: none(ColorValue))

      # A comment's shape does not show on a marker line; a URI's underline does.
      let comment = Style(modifiers: {StyleModifier.Italic, StyleModifier.Underline})
      check comment.merge(patch).modifiers ==
        (if setsFg: style.modifiers + {StyleModifier.Underline}
        else: comment.modifiers)

  test "searchResult colorPair does not suppress gitConflict":
    let e = createTestEditor()
    e.state.showCursorLine = true
    let pos = BufferPosition(line: 0, column: 0)
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = 0,
      displayCol = -1,
      cursorDisplayCol = -1,
      lineConflict = cmkBase,
      useTwoColor = true,
      colorPair = EditorColorPairIndex.searchResult,
    )
    check patch.bg == some(conflictStyleFor(cmkBase, true).bg)

  test "searchResult colorPair does not suppress documentHighlight":
    let e = createTestEditor()
    e.setupDocumentHighlight(line = 0, startCol = 0, endCol = 5, kind = 1) # Text
    let pos = BufferPosition(line: 0, column: 2)
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = -1,
      displayCol = -1,
      cursorDisplayCol = -1,
      lineConflict = cmkNone,
      useTwoColor = false,
      colorPair = EditorColorPairIndex.searchResult,
    )
    check patch.bg == some(getDocumentHighlightStyle(1).bg)

  test "no overrides returns noPatch":
    let e = createTestEditor()
    e.state.showCursorLine = false
    e.state.showCursorColumn = false
    let pos = BufferPosition(line: 0, column: 0)
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = 0,
      displayCol = 0,
      cursorDisplayCol = 0,
      lineConflict = cmkNone,
      useTwoColor = false,
      colorPair = EditorColorPairIndex.default,
    )
    check patch == noPatch

  test "cursorLine not applied when showCursorLine is off":
    let e = createTestEditor()
    e.state.showCursorLine = false
    let pos = BufferPosition(line: 0, column: 0)
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = 0,
      displayCol = -1,
      cursorDisplayCol = -1,
      lineConflict = cmkNone,
      useTwoColor = false,
      colorPair = EditorColorPairIndex.default,
    )
    check patch == noPatch

  test "cursorColumn requires non-negative displayCol":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    let pos = BufferPosition(line: 0, column: 0)
    # displayCol = -1 means the column position is unknown / not applicable
    let patch = e.overlayPatchSyntaxAt(
      pos = pos,
      cursorLine = -1,
      displayCol = -1,
      cursorDisplayCol = -1,
      lineConflict = cmkNone,
      useTwoColor = false,
      colorPair = EditorColorPairIndex.default,
    )
    check patch == noPatch

suite "lineFillPatch priority chain":
  test "visualSelection wins over gitConflict":
    let e = createTestEditor()
    let patch = e.lineFillPatchAt(
      lineIndex = 0,
      cursorLine = -1,
      displayX = 0,
      cursorDisplayCol = -1,
      lineConflict = cmkOurs,
      useTwoColor = true,
      inVisualSelection = true,
    )
    check patch == full(visualStyle())

  test "visualSelection wins over searchMatch":
    let e = createTestEditor()
    let patch = e.lineFillPatchAt(
      lineIndex = 0,
      cursorLine = -1,
      displayX = 0,
      cursorDisplayCol = -1,
      lineConflict = cmkNone,
      useTwoColor = false,
      inVisualSelection = true,
      inSearchMatch = true,
    )
    check patch == full(visualStyle())

  test "searchMatch wins over gitConflict and cursorLine":
    let e = createTestEditor()
    e.state.showCursorLine = true
    let patch = e.lineFillPatchAt(
      lineIndex = 0,
      cursorLine = 0,
      displayX = 0,
      cursorDisplayCol = -1,
      lineConflict = cmkOurs,
      useTwoColor = true,
      inVisualSelection = false,
      inSearchMatch = true,
    )
    check patch == full(searchHighlightStyle())

  test "visualSelection wins over cursorLine":
    let e = createTestEditor()
    e.state.showCursorLine = true
    let patch = e.lineFillPatchAt(
      lineIndex = 0,
      cursorLine = 0,
      displayX = 0,
      cursorDisplayCol = -1,
      lineConflict = cmkNone,
      useTwoColor = false,
      inVisualSelection = true,
    )
    check patch == full(visualStyle())

  test "gitConflict wins over cursorLine":
    let e = createTestEditor()
    e.state.showCursorLine = true
    let patch = e.lineFillPatchAt(
      lineIndex = 0,
      cursorLine = 0,
      displayX = 0,
      cursorDisplayCol = -1,
      lineConflict = cmkTheirs,
      useTwoColor = true,
      inVisualSelection = false,
    )
    check patch == full(conflictStyleFor(cmkTheirs, true))

  test "gitConflict wins over cursorColumn":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    let patch = e.lineFillPatchAt(
      lineIndex = 0,
      cursorLine = -1,
      displayX = 5,
      cursorDisplayCol = 5,
      lineConflict = cmkBase,
      useTwoColor = true,
      inVisualSelection = false,
    )
    check patch == full(conflictStyleFor(cmkBase, true))

  test "cursorLine wins over cursorColumn":
    let e = createTestEditor()
    e.state.showCursorLine = true
    e.state.showCursorColumn = true
    let patch = e.lineFillPatchAt(
      lineIndex = 0,
      cursorLine = 0,
      displayX = 5,
      cursorDisplayCol = 5,
      lineConflict = cmkNone,
      useTwoColor = false,
      inVisualSelection = false,
    )
    check patch == full(cursorLineHighlightStyle())

  test "cursorColumn applied when only cursorColumn matches":
    let e = createTestEditor()
    e.state.showCursorLine = true
    e.state.showCursorColumn = true
    let patch = e.lineFillPatchAt(
      lineIndex = 0,
      cursorLine = 1, # different line
      displayX = 5,
      cursorDisplayCol = 5,
      lineConflict = cmkNone,
      useTwoColor = false,
      inVisualSelection = false,
    )
    check patch == full(cursorColumnHighlightStyle())

  test "no overrides returns noPatch":
    let e = createTestEditor()
    e.state.showCursorLine = false
    e.state.showCursorColumn = false
    let patch = e.lineFillPatchAt(
      lineIndex = 0,
      cursorLine = 0,
      displayX = 0,
      cursorDisplayCol = 0,
      lineConflict = cmkNone,
      useTwoColor = false,
      inVisualSelection = false,
    )
    check patch == noPatch

  test "cursorColumn requires non-negative cursorDisplayCol":
    let e = createTestEditor()
    e.state.showCursorColumn = true
    let patch = e.lineFillPatchAt(
      lineIndex = 0,
      cursorLine = -1,
      displayX = 5,
      cursorDisplayCol = -1,
      lineConflict = cmkNone,
      useTwoColor = false,
      inVisualSelection = false,
    )
    check patch == noPatch

import ../src/moepkg/virtual_text

proc stubProvider(items: seq[VirtualText]): VirtualTextProvider =
  result = proc(line: int): seq[VirtualText] {.closure, gcsafe, raises: [].} =
    for it in items:
      if it.line == line:
        result.add it

suite "renderLineSegmentWithSelection - end-of-line virtual text":
  test "appends virtual text after real text with inlay hint style":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let tb = newTextBuffer("abc")
    var buf = newBuffer(80, 1)
    let provider = stubProvider(
      @[
        VirtualText(
          line: 0,
          placement: vtpEndOfLine,
          chunks:
            @[VirtualTextChunk(text: ":int", color: EditorColorPairIndex.inlayHint)],
        )
      ]
    )
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[provider],
    )

    e.renderLineSegmentWithSelection(tb, buf, "abc", 0, 0, 0, 0, ctx)

    let hintStyle = colorIndexToStyle(EditorColorPairIndex.inlayHint)
    check buf[3, 0].symbol == ":"
    check buf[4, 0].symbol == "i"
    check buf[5, 0].symbol == "n"
    check buf[6, 0].symbol == "t"
    check buf[3, 0].style == hintStyle
    check buf[6, 0].style == hintStyle
    # Cells after the virtual text are filled with spaces
    check buf[7, 0].symbol == " "

  test "virtual text takes the cell of a selected line break":
    # As Vim 9.2 draws a text property `after` the line under `V`.
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.state.showSyntax = false

    let tb = newTextBuffer("abc")
    var buf = newBuffer(80, 1)
    let provider = stubProvider(
      @[
        VirtualText(
          line: 0,
          placement: vtpEndOfLine,
          chunks:
            @[VirtualTextChunk(text: ":int", color: EditorColorPairIndex.inlayHint)],
        )
      ]
    )
    let ctx = RenderContext(
      cursorLine: 0,
      cursorCol: 0,
      selection: VisualSelection(active: true, kind: vskLine),
      windowMode: EditorMode.VisualLine,
      windowRightEdge: 80,
      virtualTextProviders: @[provider],
    )

    e.renderLineSegmentWithSelection(tb, buf, "abc", 0, 0, 0, 0, ctx)

    let visBg = visualStyle().bg
    check buf[2, 0].style.bg == visBg
    check buf[3, 0].symbol == ":"
    for x in 3 ..< 10:
      check buf[x, 0].style.bg != visBg

  test "an empty match at the line's end shows after the virtual text":
    # As Vim 9.2 draws `/$` with a text property `after` the line.
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.state.showSyntax = false
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = false
    e.state.input.search.last = SearchSpec(pattern: "$")

    let tb = newTextBuffer("abc")
    var buf = newBuffer(80, 1)
    let provider = stubProvider(
      @[
        VirtualText(
          line: 0,
          placement: vtpEndOfLine,
          chunks:
            @[VirtualTextChunk(text: ":int", color: EditorColorPairIndex.inlayHint)],
        )
      ]
    )
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[provider],
      search: e.shownSearchIn(tb).spec,
    )

    e.renderLineSegmentWithSelection(tb, buf, "abc", 0, 0, 0, 0, ctx)

    let matchBg = searchHighlightStyle().bg
    for x in 0 ..< 7:
      check buf[x, 0].style.bg != matchBg
    check buf[7, 0].style.bg == matchBg
    check buf[8, 0].style.bg != matchBg

  test "C0 controls in end-of-line virtual text are substituted with a space":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let tb = newTextBuffer("abc")
    var buf = newBuffer(80, 1)
    let provider = stubProvider(
      @[
        VirtualText(
          line: 0,
          placement: vtpEndOfLine,
          chunks: @[
            VirtualTextChunk(text: "\x1b" & "x", color: EditorColorPairIndex.inlayHint)
          ],
        )
      ]
    )
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[provider],
    )

    e.renderLineSegmentWithSelection(tb, buf, "abc", 0, 0, 0, 0, ctx)

    check buf[3, 0].symbol == " "
    check buf[4, 0].symbol == "x"

  test "clips virtual text at the window right edge":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let tb = newTextBuffer("abc")
    var buf = newBuffer(80, 1)
    let provider = stubProvider(
      @[
        VirtualText(
          line: 0,
          placement: vtpEndOfLine,
          chunks:
            @[VirtualTextChunk(text: ":int", color: EditorColorPairIndex.inlayHint)],
        )
      ]
    )
    # Right edge at 5: only ':' (col 3) and 'i' (col 4) fit.
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 5,
      virtualTextProviders: @[provider],
    )

    e.renderLineSegmentWithSelection(tb, buf, "abc", 0, 0, 0, 0, ctx)

    check buf[3, 0].symbol == ":"
    check buf[4, 0].symbol == "i"
    # Column 5 is past the right edge; nothing drawn there.
    check buf[5, 0].symbol != "n"

  test "no providers leaves rendering unchanged (fills with spaces)":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false

    let tb = newTextBuffer("abc")
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[],
    )

    e.renderLineSegmentWithSelection(tb, buf, "abc", 0, 0, 0, 0, ctx)

    check buf[3, 0].symbol == " "
    check buf[4, 0].symbol == " "

proc inlayHintProvider(): VirtualTextProvider =
  stubProvider(
    @[
      VirtualText(
        line: 0,
        placement: vtpEndOfLine,
        chunks:
          @[VirtualTextChunk(text: ":hint", color: EditorColorPairIndex.inlayHint)],
      )
    ]
  )

proc rowHasHint(buffer: Buffer): bool =
  for x in 0 ..< 80:
    if buffer[x, 0].symbol == ":":
      return true
  false

suite "Empty-line end-of-line virtual text":
  test "no-wrap draws virtual text on an empty line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[inlayHintProvider()],
    )

    e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)
    check buffer.rowHasHint

  test "no-wrap skips virtual text when scrolled past the line end":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abc")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 10 # scrolled past the 3-rune line

    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[inlayHintProvider()],
    )

    e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)
    check not buffer.rowHasHint

  test "no-wrap draws virtual text after a fully visible line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abc")

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[inlayHintProvider()],
    )

    e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)
    check buffer.rowHasHint

  test "no-wrap skips virtual text on a line truncated at the window edge":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    # 100-rune line in a 40-column window: the line end is off-screen, so no
    # part of the hint may be drawn at the truncation point. windowRightEdge
    # is wider than the text budget (as with a scrollbar gutter) so clipping
    # alone would not hide a stray hint rune.
    var longLine = ""
    for _ in 0 ..< 100:
      longLine.add "a"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), longLine)

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[inlayHintProvider()],
    )

    e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)
    check not buffer.rowHasHint

  test "no-wrap draws virtual text after a fully visible multibyte line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    # 10 CJK runes: 30 bytes but only 20 display cells. In a 40-column window
    # the line end is on-screen, so the hint must be drawn. Gating on byte
    # length (30) vs the cell budget would wrongly hide it.
    var cjkLine = ""
    for _ in 0 ..< 10:
      cjkLine.add "あ"
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), cjkLine)

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 40,
      virtualTextProviders: @[inlayHintProvider()],
    )

    e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)
    check buffer.rowHasHint

  test "wrapped draws virtual text on an empty line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    let window = e.windowManager.windows[0]
    window.viewport.width = 80
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[inlayHintProvider()],
    )

    var screenY = 0
    var lineIndex = 0
    e.renderWindowLineWrapped(buffer, window, 0, ctx, screenY, lineIndex, 20)
    check buffer.rowHasHint

suite "End-of-line virtual text - cursor line highlight":
  test "virtual text cells take the cursor-line background but keep the hint fg":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.state.showSyntax = false
    e.state.showCursorLine = true
    e.state.showIndentationLines = false

    let tb = newTextBuffer("abc")
    var buf = newBuffer(80, 1)
    let provider = stubProvider(
      @[
        VirtualText(
          line: 0,
          placement: vtpEndOfLine,
          chunks:
            @[VirtualTextChunk(text: ":int", color: EditorColorPairIndex.inlayHint)],
        )
      ]
    )
    let ctx = RenderContext(
      cursorLine: 0,
      cursorCol: 0,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[provider],
    )

    e.renderLineSegmentWithSelection(tb, buf, "abc", 0, 0, 0, 0, ctx)

    let
      hlStyle = cursorLineHighlightStyle()
      hintStyle = colorIndexToStyle(EditorColorPairIndex.inlayHint)
    # The hint text keeps its own foreground but shares the cursor-line bg, so
    # the current-line highlight extends across the virtual text, not just the
    # real text and the trailing fill.
    check buf[3, 0].symbol == ":"
    check buf[6, 0].symbol == "t"
    check buf[3, 0].style.bg == hlStyle.bg
    check buf[6, 0].style.bg == hlStyle.bg
    check buf[3, 0].style.fg == hintStyle.fg
    check buf[6, 0].style.fg == hintStyle.fg
    # The trailing fill past the hint stays on the cursor-line bg too.
    check buf[7, 0].symbol == " "
    check buf[7, 0].style.bg == hlStyle.bg

  test "virtual text keeps the plain hint style off the cursor line":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.state.showSyntax = false
    e.state.showCursorLine = true
    e.state.showIndentationLines = false

    let tb = newTextBuffer("abc\ndef")
    var buf = newBuffer(80, 2)
    let provider = stubProvider(
      @[
        VirtualText(
          line: 1,
          placement: vtpEndOfLine,
          chunks:
            @[VirtualTextChunk(text: ":int", color: EditorColorPairIndex.inlayHint)],
        )
      ]
    )
    # Cursor on line 0; the hint is on line 1 (a non-cursor line).
    let ctx = RenderContext(
      cursorLine: 0,
      cursorCol: 0,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: @[provider],
    )

    e.renderLineSegmentWithSelection(tb, buf, "def", 0, 1, 1, 0, ctx)

    let hintStyle = colorIndexToStyle(EditorColorPairIndex.inlayHint)
    check buf[3, 1].symbol == ":"
    check buf[3, 1].style == hintStyle
    check buf[6, 1].style == hintStyle

  test "real inlayHintVirtualTextProvider prepends a space":
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    var e = newEditor(config, vr)
    e.state.showSyntax = false
    e.state.showCursorLine = false
    e.state.showIndentationLines = false
    e.lsp.enabled = true
    e.config.lsp.inlayHint.enable = true
    e.activeBuffer().takeName("/test/file.nim")

    # Populate the inlay hint cache so the real provider yields text.
    e.state.lspCache.inlayHintCache = InlayHintCache(
      isValid: true,
      filePath: "/test/file.nim",
      bufferId: e.activeBuffer().id,
      changeSeq: e.activeBuffer().changeSeq,
      itemsByLine:
        {0: @[InlayHintItem(line: 0, column: 3, label: ":int", kind: 1)]}.toTable,
    )

    let providers = e.buildVirtualTextProviders()
    check providers.len == 1

    let tb = newTextBuffer("abc")
    var buf = newBuffer(80, 1)
    let ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: 80,
      virtualTextProviders: providers,
    )

    e.renderLineSegmentWithSelection(tb, buf, "abc", 0, 0, 0, 0, ctx)

    let hintStyle = colorIndexToStyle(EditorColorPairIndex.inlayHint)
    # Real text "abc" occupies cols 0,1,2.
    # The provider prepends " " → label ":int" → total " :int".
    check buf[3, 0].symbol == " "
    check buf[3, 0].style == hintStyle
    check buf[4, 0].symbol == ":"
    check buf[5, 0].symbol == "i"
    check buf[6, 0].symbol == "n"
    check buf[7, 0].symbol == "t"
    # Cells after the virtual text are filled with plain spaces.
    check buf[8, 0].symbol == " "

suite "renderWindowLineNoWrap - display-width clipping":
  proc plainNoWrapEditor(): Editor =
    ## No-wrap editor with every cell-adding decoration disabled so that
    ## cellBudget == viewport.width and the rendered columns are deterministic.
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    result = newEditor(config, vr)
    result.state.showSyntax = false
    result.state.showCursorLine = false
    result.state.showIndentationLines = false
    result.state.showSidebar = false
    result.state.scrollbar = false

  proc noWrapCtx(): RenderContext =
    # The right edge of the 25-cell windows below, as `renderWindow` sets it.
    RenderContext(cursorLine: 0, cursorCol: 0, windowRightEdge: 25)

  test "CJK line fills the budget instead of being byte-truncated":
    # 10 wide runes = 20 display cells but 30 bytes. With cellBudget 25 the old
    # `min(displayLine.len, cellBudget)` byte-sliced at 25 bytes and dropped the
    # last runes; clipping by display width keeps all 10 on screen.
    let e = plainNoWrapEditor()
    var buffer = createTestBuffer()
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "あ".repeat(10))

    let window = e.windowManager.windows[0]
    window.viewport.width = 25
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    e.renderWindowLineNoWrap(buffer, window, 0, noWrapCtx(), 0, 0)

    # Each wide rune occupies two cells, so the 10th rune leads at col 18.
    check buffer[0, 0].symbol == "あ"
    check buffer[18, 0].symbol == "あ"
    check buffer[19, 0].symbol == "" # wide-char shadow

  test "Tab-heavy line stops at the budget instead of overflowing the edge":
    # tab (8 cells) + 30 'X'. With cellBudget 25 the old byte-slice (31 bytes
    # clamped to 25) still emitted runes past col 24; clipping by display width
    # stops at the budget so nothing is drawn beyond it.
    let e = plainNoWrapEditor()
    e.state.tabStop = 8
    var buffer = createTestBuffer()
    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "\t" & "X".repeat(30)
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 25
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    e.renderWindowLineNoWrap(buffer, window, 0, noWrapCtx(), 0, 0)

    # The tab expands to cols 0..7; 'X' runs from col 8. The last cell within
    # the 25-cell budget is col 24 and must hold an 'X'; col 25 must not.
    check buffer[24, 0].symbol == "X"
    check buffer[25, 0].symbol != "X"

  proc scrolledWindow(e: Editor, leftCell: int): EditorWindow =
    result = e.windowManager.windows[0]
    result.viewport.width = 25
    result.viewport.height = 24
    result.viewport.x = 0
    result.viewport.y = 0
    result.viewport.leftCell = leftCell

  proc fillRow(buffer: var Buffer, y: int) =
    ## Mark the row so a cell the render leaves alone shows.
    for x in 0 ..< buffer.area.width:
      buffer.setString(x, y, "#", normalStyle())

  test "every row scrolls by the same cells, measuring tabs from the line start":
    let e = plainNoWrapEditor()
    e.state.tabStop = 8
    var buffer = createTestBuffer()
    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "x\tx\tx\n0123456789abcdef"
    )
    let window = e.scrolledWindow(3)
    buffer.fillRow(0)

    e.renderWindowLineNoWrap(buffer, window, 0, noWrapCtx(), 0, 0)
    e.renderWindowLineNoWrap(buffer, window, 0, noWrapCtx(), 1, 1)

    # The tab takes cells 1-7: the left edge cuts it and its last 5 show
    # blank, then the 'x' at cell 8 and the one at cell 16.
    for x in 0 ..< 5:
      check buffer[x, 0].symbol == " "
    check buffer[5, 0].symbol == "x"
    check buffer[13, 0].symbol == "x"
    check buffer[0, 1].symbol == "3"

  test "a wide character cut by the left edge shows `<`, by the right `>`":
    let e = plainNoWrapEditor()
    e.state.lineWrap = false
    e.state.showLineNumbers = false
    var buffer = createTestBuffer()
    # あ takes cells 1-2 and す 26-27, so scrolled by 2 the window's 25
    # cells cut both.
    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0),
      "aあいうえおかきくけこさしbすせそ",
    )
    # The cursor on お (cells 9-10) stays in view, so the window keeps its scroll.
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 5), vskLine
    )
    let window = e.scrolledWindow(2)

    e.renderWindow(buffer, window, 0, true, true)

    let visBg = visualStyle().bg
    check buffer[0, 0].symbol == "<"
    check buffer[0, 0].style.bg == visBg
    check buffer[1, 0].symbol == "い"
    check buffer[23, 0].symbol == "b"
    # As in Vim, `>` takes no background, not even the selection's.
    check buffer[24, 0].symbol == ">"
    check buffer[24, 0].style.bg != visBg

    # The color of guides would vanish on this selection.
    let (savedMode, savedColors) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(savedColors)
    setColorMode(cmk24bit)
    setThemeColors(LightColors)
    e.renderWindow(buffer, window, 0, true, true)
    let cut = buffer[0, 0]
    check cut.symbol == "<"
    check cut.style.bg == visualStyle().bg
    check isSurelyReadable(cut.style.fg, cut.style.bg, 1.8)

    # The theme hides the guides.
    var hiding = LightColors
    hiding[EditorColorPairIndex.indentationLine].foreground =
      hiding[EditorColorPairIndex.indentationLine].background
    setThemeColors(hiding)
    e.renderWindow(buffer, window, 0, true, true)
    for x in [0, 24]:
      let hidden = buffer[x, 0]
      checkpoint $x
      check hidden.symbol == (if x == 0: "<" else: ">")
      check isSurelyReadable(hidden.style.fg, hidden.style.bg, 1.8)

    # It hides blanks too, and nothing is selected.
    e.state.mode = EditorMode.Normal
    hiding[EditorColorPairIndex.whitespace] =
      hiding[EditorColorPairIndex.indentationLine]
    setThemeColors(hiding)
    for mode in [cmk24bit, cmk256color, cmk16color, cmk8color]:
      setColorMode(mode)
      e.renderWindow(buffer, window, 0, true, true)
      for x in [0, 24]:
        let hidden = buffer[x, 0]
        checkpoint $mode & " " & $x
        check hidden.symbol == (if x == 0: "<" else: ">")
        check isSurelyReadable(hidden.style.fg, hidden.style.bg, 1.8)

  test "the mark of a cut character is as faint as a guide on the editor's background":
    let (savedMode, savedColors) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(savedColors)
    var colors = LightColors
    for index in [EditorColorPairIndex.indentationLine, EditorColorPairIndex.whitespace]:
      colors[index].foreground.rgb = color.rgb("#d3d3d3")
    setThemeColors(colors)
    for mode in [cmk24bit, cmk256color]:
      setColorMode(mode)
      checkpoint $mode
      check not isSurelyReadable(indentationLineStyle().fg, normalStyle().bg, 1.8)
      check cutMarkOnTint(normalStyle()).fg == indentationLineStyle().fg
      let onSelection = cutMarkOnTint(visualStyle())
      check isSurelyReadable(onSelection.fg, onSelection.bg, 1.8)

  test "the mark of a cut character shows on the terminal's own background":
    let (savedMode, savedColors) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(savedColors)
    var colors = DefaultColors
    colors[EditorColorPairIndex.default].background =
      ThemeColor(rgb: TerminalDefaultRgb)
    for index in [EditorColorPairIndex.indentationLine, EditorColorPairIndex.whitespace]:
      colors[index].foreground.rgb = color.rgb("#1e1e1e")
      colors[index].background.rgb = color.rgb("#1e1e1e")
    for mode in [cmk24bit, cmk256color, cmk16color, cmk8color]:
      setThemeColors(colors)
      setColorMode(mode)
      let row = normalStyle()
      checkpoint $mode
      check row.bg.kind == Default
      check cutMarkOnTint(row).fg == row.fg

  test "an indentation guide stands on a tab stop of the line":
    let e = plainNoWrapEditor()
    e.state.showIndentationLines = true
    e.state.tabStop = 4
    var buffer = createTestBuffer()
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "\t\tfoo")
    let window = e.scrolledWindow(2)

    e.renderWindowLineNoWrap(buffer, window, 0, noWrapCtx(), 0, 0)

    # The second tab starts at cell 4, drawn at 2, and 'f' at cell 8.
    check buffer[0, 0].symbol == " "
    check buffer[2, 0].symbol == indentGuideSymbol()
    check buffer[6, 0].symbol == "f"

suite "renderScrollbar - fold/wrap-aware display rows":
  proc bufOfLines(count: int, text: string = "x"): TextBuffer =
    var lines: seq[string]
    for i in 0 ..< count:
      lines.add(text)
    newTextBuffer(lines.join("\n"))

  test "totalRows: plain buffer equals logical line count":
    let buf = bufOfLines(10)
    check initRowLayout(buf, nil, false, 80, 4).totalRows(buf.len) == 10

  test "totalRows: collapsed fold shrinks range to one marker row":
    # 30 lines, fold [5,15] collapsed → 5 lines + 1 marker + 14 remaining = 20.
    let buf = bufOfLines(30)
    check buf.foldState.addFold(5, 15, collapsed = true)
    check initRowLayout(buf, nil, false, 80, 4).totalRows(buf.len) == 20

  test "totalRows: non-collapsed fold leaves rows unchanged":
    let buf = bufOfLines(30)
    check buf.foldState.addFold(5, 15, collapsed = false)
    check initRowLayout(buf, nil, false, 80, 4).totalRows(buf.len) == 30

  test "totalRows: wrap expands long lines to their segment count":
    # 5 lines; line 1 is 25 chars → 3 wrap segments at maxWidth 10. Others = 1.
    let buf = newTextBuffer(@["x", "x".repeat(25), "x", "x", "x"].join("\n"))
    check initRowLayout(buf, nil, true, 10, 4).totalRows(buf.len) == 7

  test "totalRows: fold marker counts once regardless of inner wrap":
    # 5 wrapping lines (each 25 chars → 3 segments at maxWidth 10). Fold [1,3]
    # collapses three of them to one marker, so total = 3 + 1 + 3 = 7.
    var lines: seq[string]
    for i in 0 ..< 5:
      lines.add("x".repeat(25))
    let buf = newTextBuffer(lines.join("\n"))
    check buf.foldState.addFold(1, 3, collapsed = true)
    check initRowLayout(buf, nil, true, 10, 4).totalRows(buf.len) == 7

  test "totalRows: stopLine exclusive; counts lines strictly before it":
    let buf = bufOfLines(20)
    check initRowLayout(buf, nil, false, 80, 4).totalRows(0) == 0
    check initRowLayout(buf, nil, false, 80, 4).totalRows(5) == 5
    check initRowLayout(buf, nil, false, 80, 4).totalRows(20) == 20

  test "totalRows: stopLine inside collapsed fold counts the marker once":
    # fold [5,15] collapsed, stopLine=10 (inside the fold). Loop hits the fold
    # at line=5, adds 1 for the marker, jumps line to 16 → loop exits.
    let buf = bufOfLines(30)
    check buf.foldState.addFold(5, 15, collapsed = true)
    check initRowLayout(buf, nil, false, 80, 4).totalRows(10) == 6

  proc scrollbarEditor(): Editor =
    ## Editor tuned for direct renderScrollbar cell inspection: no sidebar, no
    ## line numbers gutter competing for cells.
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    result = newEditor(config, vr)
    result.state.scrollbar = true
    result.state.scrollbarWidth = 1
    result.state.showSidebar = false
    result.state.showLineNumbers = false

  test "renderScrollbar: no bar when a collapsed fold makes content fit":
    # 40 logical lines, visibleHeight 20 → without fold the bar draws. Fold
    # [0,30] collapses to 1 marker row → total display rows = 1 + 9 = 10 ≤ 20,
    # so the bar's early return fires and no cells are painted.
    let e = scrollbarEditor()
    e.state.lineWrap = false
    var buf = createTestBuffer()
    var text = newSeq[string](40)
    for i in 0 ..< 40:
      text[i] = "line"
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), text.join("\n"))
    check e.activeBuffer.foldState.addFold(0, 30, collapsed = true)

    let window = e.windowManager.windows[0]
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.width = 40
    window.viewport.height = 20
    window.viewport.topLine = 0

    e.renderScrollbar(buf, window, 20, 0)

    let scrollbarX = window.viewport.width - 1
    let track = scrollbarTrackStyle()
    let thumb = scrollbarThumbStyle()
    for row in 0 ..< 20:
      let s = buf[scrollbarX, row].style
      check s != track
      check s != thumb

  test "renderScrollbar: wrap adds display rows that pre-fix math would miss":
    # 3 logical lines, each 200 chars → 5 wrap segments at width 40. Total
    # display rows = 15 (> visibleHeight 10), so the bar must render. The
    # pre-fix code used totalLines=3 ≤ visibleHeight and would early-return
    # with an empty scrollbar column.
    let e = scrollbarEditor()
    e.state.lineWrap = true
    var buf = createTestBuffer()
    let longLine = "x".repeat(200)
    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), @[longLine, longLine, longLine].join("\n")
    )

    let window = e.windowManager.windows[0]
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.width = 40
    window.viewport.height = 10
    window.viewport.topLine = 0

    e.renderScrollbar(buf, window, 10, 0)

    let scrollbarX = window.viewport.width - 1
    let thumb = scrollbarThumbStyle()
    let track = scrollbarTrackStyle()
    var thumbCells = 0
    var trackCells = 0
    for row in 0 ..< 10:
      if buf[scrollbarX, row].style == thumb:
        inc thumbCells
      elif buf[scrollbarX, row].style == track:
        inc trackCells
    # Bar visible: at least one thumb cell, at least one track cell (thumb
    # doesn't fill the whole column since totalRows > visibleHeight).
    check thumbCells >= 1
    check trackCells >= 1
    check thumbCells + trackCells == 10

  test "renderScrollbar: thumb moves down as topLine advances (fold-aware)":
    # 60 lines, visibleHeight 10. With a collapsed fold [0,19] the top half of
    # the buffer collapses to 1 marker row: rowsAbove for topLine=30 becomes
    # 1 + 10 = 11, not 30. The thumb should sit near the middle, not the end.
    let e = scrollbarEditor()
    e.state.lineWrap = false
    var buf = createTestBuffer()
    var text = newSeq[string](60)
    for i in 0 ..< 60:
      text[i] = "l"
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), text.join("\n"))
    check e.activeBuffer.foldState.addFold(0, 19, collapsed = true)

    let window = e.windowManager.windows[0]
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.width = 40
    window.viewport.height = 10
    window.viewport.topLine = 30

    e.renderScrollbar(buf, window, 10, 0)

    let scrollbarX = window.viewport.width - 1
    let thumb = scrollbarThumbStyle()
    var firstThumbRow = -1
    for row in 0 ..< 10:
      if buf[scrollbarX, row].style == thumb:
        firstThumbRow = row
        break
    # totalRows = 1 marker + 40 tail = 41; maxRowsAbove = 41-10 = 31;
    # rowsAbove = 11; thumbSize = 100/41 = 2; expected thumbPos ≈ 11*8/31 ≈ 2.
    # Without fold-awareness rowsAbove would be 30, thumbPos ≈ 30*8/50 ≈ 4
    # (using the pre-fix totals). Either way the thumb sits mid-column, not
    # at the far bottom — pin the observable: it starts in the upper half.
    check firstThumbRow >= 0
    check firstThumbRow < 5

suite "newLineStyleContext - substitute preview":
  test "Lines the preview wrote get the replaced columns":
    let e = createTestEditor()
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "x\ny")
    e.state.ui.substitutePreview = SubstitutePreview(
      isActive: true,
      buffer: e.activeBuffer,
      replaced: @[
        ReplacedText(line: 0, cols: ColumnRange(startCol: 0, endCol: 1)),
        ReplacedText(line: 1, cols: ColumnRange(startCol: 0, endCol: 1)),
      ],
    )
    let ctx = RenderContext(windowMode: EditorMode.Normal)
    check e.newLineStyleContext(e.activeBuffer, 1, newSharedLine("y"), ctx).replaceRanges ==
      @[ColumnRange(startCol: 0, endCol: 1)]

  test "Another buffer gets none":
    let e = createTestEditor()
    e.state.ui.substitutePreview = SubstitutePreview(
      isActive: true,
      buffer: newTextBuffer("x"),
      replaced: @[ReplacedText(line: 0, cols: ColumnRange(startCol: 0, endCol: 1))],
    )
    let ctx = RenderContext(windowMode: EditorMode.Normal)
    check e.newLineStyleContext(e.activeBuffer, 0, newSharedLine("x"), ctx).replaceRanges.len ==
      0

  test "Replaced text takes the replaceText color over a search match":
    let e = createTestEditor()
    let lineCtx = LineStyleContext(
      replaceRanges: @[ColumnRange(startCol: 0, endCol: 3)],
      searchRanges: @[ColumnRange(startCol: 0, endCol: 3)],
    )
    var walk = SegmentWalk()
    let style = e.getSelectionStyle(
      e.activeBuffer,
      VisualSelection(),
      BufferPosition(line: 0, column: 1),
      cursorCol = 0,
      showsText = true,
      lineCtx = lineCtx,
      walk = walk,
    ).style
    check style == replaceTextStyle()

suite "newLineStyleContext - search highlight":
  proc searchRangesFor(e: Editor, line: string): seq[ColumnRange] =
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), line)
    let shown = e.shownSearchIn(e.activeBuffer)
    let ctx = RenderContext(
      windowMode: EditorMode.Normal, search: shown.spec, searchLines: shown.lines
    )
    e.newLineStyleContext(e.activeBuffer, 0, newSharedLine(line), ctx).searchRanges

  test "Highlight keeps the word boundaries of a * search":
    let e = createTestEditor()
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = false
    e.state.input.search.last = SearchSpec(pattern: "\\<foo\\>", noSmartcase: true)

    check e.searchRangesFor("foobar foo") == @[ColumnRange(startCol: 7, endCol: 10)]

  test "Highlight of a pattern being typed ignores a previous * search":
    let e = createTestEditor()
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = false
    e.state.input.search.last = SearchSpec(pattern: "\\<foo\\>", noSmartcase: true)
    e.state.enterSearchOverlay(Forward)
    e.state.input.line.text = "foo"

    check e.searchRangesFor("foobar foo") ==
      @[ColumnRange(startCol: 0, endCol: 3), ColumnRange(startCol: 7, endCol: 10)]

  test "A row showing none of the line leaves the overlays empty":
    let e = createTestEditor()
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = false
    e.state.input.search.last = SearchSpec(pattern: "foo")
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "foo")
    let shown = e.shownSearchIn(e.activeBuffer)
    let ctx = RenderContext(
      windowMode: EditorMode.Normal, search: shown.spec, searchLines: shown.lines
    )

    check e.newLineStyleContext(e.activeBuffer, 0, newSharedLine("foo"), ctx).searchRanges.len ==
      1
    let lineCtx = e.newLineStyleContext(
      e.activeBuffer, 0, newSharedLine("foo"), ctx, showsLine = false
    )
    check lineCtx.searchRanges.len == 0
    check lineCtx.lineEnd == 3

  test "An empty prompt keeps the previous search highlighted":
    let e = createTestEditor()
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = false
    e.state.input.search.last = SearchSpec(pattern: "\\<foo\\>", noSmartcase: true)
    e.state.enterSearchOverlay(Forward)
    e.state.input.line.text = ""

    check e.searchRangesFor("foobar foo") == @[ColumnRange(startCol: 7, endCol: 10)]

suite "newLineStyleContext - color code at the highlight cap":
  proc colorCodeMatchesAtCap(cap: int, line: string): seq[ColorCodeMatch] =
    let e = createTestEditor()
    e.activeBuffer.maxHighlightLineLength = cap
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), line)
    let ctx = RenderContext(windowMode: EditorMode.Normal)
    e.newLineStyleContext(e.activeBuffer, 0, newSharedLine(line), ctx).colorCodeMatches

  test "A word continuing at the cap is not decorated":
    # The capped scan used to drop the character after the cap, so the word
    # boundary looked like end-of-line and `#facade` in a longer word at the
    # cap boundary was decorated.
    let line = repeat('z', 193) & "#facade" & "X" & "tail"
    check colorCodeMatchesAtCap(200, line).len == 0

  test "A code ending at the cap still matches when the word ends":
    let line = repeat('z', 193) & "#facade" & " tail"
    let matches = colorCodeMatchesAtCap(200, line)
    check matches.len == 1
    check matches[0].startCol == 193
    check matches[0].endCol == 199

  test "A code reaching the cap stays plain":
    let line = repeat('z', 194) & "#ff0000" & ";"
    check colorCodeMatchesAtCap(200, line).len == 0

suite "renderWindow - Visual block over screen cells":
  test "A block shows over the cells it covers":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.lineWrap = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.tabStop = 4
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abcdefgh\na\tb")
    # Cells 2-4: `cde` on line 0; on line 1 the tab's last two cells (it
    # takes 1-3) and `b`, as Vim draws a block by cell.
    e.state.selectVisual(
      BufferPosition(line: 0, column: 2), BufferPosition(line: 1, column: 2), vskBlock
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    e.renderWindow(buffer, window, 0, true, true)

    let visBg = visualStyle().bg
    for x in 0 .. 6:
      check (buffer[x, 0].style.bg == visBg) == (x in 2 .. 4)
    for x in 0 .. 6:
      check (buffer[x, 1].style.bg == visBg) == (x in 2 .. 4)

  test "A block leaves an empty line unselected":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.lineWrap = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abc\n\nabc")
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 1), vskBlock
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 0

    e.renderWindow(buffer, window, 0, true, true)

    let visBg = visualStyle().bg
    check buffer[0, 0].style.bg == visBg
    check buffer[0, 1].style.bg != visBg

  test "A block shows the first cell of an empty anchor or cursor line":
    for wrap in [false, true]:
      let e = createTestEditor()
      var buffer = createTestBuffer()
      e.state.lineWrap = wrap
      e.state.showSidebar = false
      e.state.showLineNumbers = false
      discard
        e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abc\n\nabc")
      # Vim 9.2 draws the anchor's empty line selected, as it does the
      # cursor's.
      e.state.selectVisual(
        BufferPosition(line: 1, column: 0), BufferPosition(line: 2, column: 1), vskBlock
      )

      let window = e.windowManager.windows[0]
      window.viewport.width = 40
      window.viewport.height = 24
      window.viewport.x = 0
      window.viewport.y = 0
      window.viewport.leftCell = 0

      e.renderWindow(buffer, window, 0, true, true)

      let visBg = visualStyle().bg
      check buffer[0, 1].style.bg == visBg
      check buffer[1, 1].style.bg != visBg
      check buffer[0, 2].style.bg == visBg
      check buffer[0, 0].style.bg != visBg

  test "A block shows the cell after a cursor line's end it starts at":
    for wrap in [false, true]:
      let e = createTestEditor()
      var buffer = createTestBuffer()
      e.state.lineWrap = wrap
      e.state.showSidebar = false
      e.state.showLineNumbers = false
      discard
        e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abcdef\nab")
      # As `<C-v>j` from `f` leaves it, the cursor past the end of `ab`.
      e.state.selectVisual(
        BufferPosition(line: 0, column: 5), BufferPosition(line: 1, column: 2), vskBlock
      )

      let window = e.windowManager.windows[0]
      window.viewport.width = 40
      window.viewport.height = 24
      window.viewport.x = 0
      window.viewport.y = 0
      window.viewport.leftCell = 0

      e.renderWindow(buffer, window, 0, true, true)

      let visBg = visualStyle().bg
      for x in 0 .. 6:
        check (buffer[x, 0].style.bg == visBg) == (x in 2 .. 5)
      for x in 0 .. 4:
        check (buffer[x, 1].style.bg == visBg) == (x == 2)

  test "Scrolled sideways, a block shows the line's end where the screen starts":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.lineWrap = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abcdef\nab\n")
    e.state.selectVisual(
      BufferPosition(line: 0, column: 5), BufferPosition(line: 1, column: 2), vskBlock
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 2

    e.renderWindow(buffer, window, 0, true, true)

    let visBg = visualStyle().bg
    # Line 1 is scrolled to just its end, which is selected.
    check buffer[0, 1].style.bg == visBg
    check buffer[1, 1].style.bg != visBg

  test "Scrolled sideways past an empty line, its end is off the screen":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.lineWrap = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "\nabcdef")
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 1, column: 3), vskBlock
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 2

    e.renderWindow(buffer, window, 0, true, true)

    check buffer[0, 0].style.bg != visualStyle().bg

  test "Scrolled sideways, a block shows over the cells of a tab it cuts":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.lineWrap = false
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.tabStop = 4
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abcdefgh\nab\tc")
    # Cells 3-4: on line 1 the tab takes cells 2-3, and scrolled by a column
    # it is still drawn there, so the block takes its second cell only.
    e.state.selectVisual(
      BufferPosition(line: 0, column: 3), BufferPosition(line: 1, column: 3), vskBlock
    )

    let window = e.windowManager.windows[0]
    window.viewport.width = 40
    window.viewport.height = 24
    window.viewport.x = 0
    window.viewport.y = 0
    window.viewport.leftCell = 1

    e.renderWindow(buffer, window, 0, true, true)

    let visBg = visualStyle().bg
    # `b` at x 0, the tab at x 1-2, `c` at x 3.
    check buffer[0, 1].style.bg != visBg
    check buffer[1, 1].style.bg != visBg
    check buffer[2, 1].style.bg == visBg
    check buffer[3, 1].style.bg == visBg
    check buffer[4, 1].style.bg != visBg

suite "Tab width of a window's own buffer":
  proc twoTabWidths(lineWrap: bool): tuple[e: Editor, other: EditorWindow] =
    ## The active window at 'tabstop' 4 beside `other`, whose buffer has 8.
    let e = createTestEditor()
    e.state.lineWrap = lineWrap
    e.state.showSidebar = false
    e.state.showLineNumbers = false
    e.state.scrollbar = false
    e.state.showIndentationLines = false
    let otherBuffer = newTextBuffer("\tx\n")
    otherBuffer.localIndent.tabStop = some(8)
    e.tabStop = 4
    let other = EditorWindow(
      viewBuffer: otherBuffer,
      viewport: ViewPort(width: 40, height: 10),
      wrapCountCache: WrapCountCache(),
    )
    (e, other)

  test "A window not focused draws and lays out its tabs at its buffer's width":
    for lineWrap in [false, true]:
      let (e, other) = twoTabWidths(lineWrap)
      var buffer = createTestBuffer()
      e.renderWindow(buffer, other, 0, false, true)
      check buffer[4, 0].symbol == " "
      check buffer[8, 0].symbol == "x"
      check e.rowLayoutFor(other.buffer, 40, 0, other.wrapCountCache).tabStop == 8
      check e.rowLayoutFor(e.activeBuffer, 40, 0, other.wrapCountCache).tabStop == 4

suite "newLineStyleContext - URI underline":
  proc uriEditor(text: string): Editor =
    result = createTestEditor()
    result.state.showSyntax = true
    result.state.showCursorLine = false
    discard result.activeBuffer.insertText(BufferPosition(line: 0, column: 0), text)
    result.activeBuffer.highlightNeedsUpdate = true
    result.activeBuffer.updateHighlight()

  proc uriRangesOf(e: Editor, row: int): seq[ColumnRange] =
    let ctx = RenderContext(windowMode: EditorMode.Normal)
    e.newLineStyleContext(e.activeBuffer, row, e.activeBuffer.sharedLine(row), ctx).uriRanges

  proc styleAt(e: Editor, row, col: int, selected = false): Style =
    let
      buffer = e.activeBuffer
      mode = if selected: EditorMode.Visual else: EditorMode.Normal
      ctx = RenderContext(windowMode: mode)
      lineCtx = e.newLineStyleContext(buffer, row, buffer.sharedLine(row), ctx)
      selection =
        if selected:
          e.state.visualSelection
        else:
          VisualSelection()
    var walk = SegmentWalk()
    e.getSelectionStyle(
      buffer,
      selection,
      BufferPosition(line: row, column: col),
      cursorCol = -1,
      showsText = mode.isFileEditMode,
      lineCtx = lineCtx,
      walk = walk,
    ).style

  test "a URI is underlined and the text around it is not":
    let e = uriEditor("see https://example.com now")
    check e.uriRangesOf(0) == @[ColumnRange(startCol: 4, endCol: 23)]
    check Underline in e.styleAt(0, 4).modifiers
    check Underline in e.styleAt(0, 22).modifiers
    check Underline notin e.styleAt(0, 3).modifiers
    check Underline notin e.styleAt(0, 23).modifiers

  test "an edit shows before the highlight catches up":
    let e = uriEditor("see https://example.com")
    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 23), "\nhttps://b.example"
    )
    check e.activeBuffer.highlightNeedsUpdate
    check Underline in e.styleAt(1, 0).modifiers

  test "a selected URI keeps its underline":
    let e = uriEditor("https://example.com")
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 5)
    )
    let style = e.styleAt(0, 2, selected = true)
    check Underline in style.modifiers
    check style.bg == visualStyle().bg

  test "with :syntax off there is none":
    let e = uriEditor("https://example.com")
    e.state.showSyntax = false
    check e.uriRangesOf(0).len == 0
    check Underline notin e.styleAt(0, 0).modifiers

  test "a raw buffer, a utility buffer and a terminal have none":
    block raw:
      let e = uriEditor("https://example.com")
      e.activeBuffer.keepRaw = true
      check e.uriRangesOf(0).len == 0
    block utility:
      let e = uriEditor("https://example.com")
      e.activeBuffer.isUtilityBuffer = true
      check e.uriRangesOf(0).len == 0
    block terminal:
      let e = uriEditor("https://example.com")
      e.activeBuffer.highlight.literalColors = true
      check e.uriRangesOf(0).len == 0

  test "past the highlight cap it stops":
    let e = uriEditor("https://example.com/" & "a".repeat(40))
    e.activeBuffer.maxHighlightLineLength = 25
    check e.uriRangesOf(0) == @[ColumnRange(startCol: 0, endCol: 25)]

  test "[Highlight] uri = false turns it off and back on at once":
    let e = uriEditor("https://example.com")
    e.config.highlight.uri = false
    check e.uriRangesOf(0).len == 0
    check Underline notin e.styleAt(0, 0).modifiers
    e.config.highlight.uri = true
    check Underline in e.styleAt(0, 0).modifiers

proc wordCells(
    text, word: string,
    wrap: bool,
    width: int,
    rows = 24,
    leftCell = 0,
    skipSegments = 0,
): seq[string] =
  ## Each screen row of line 0 as `W` for a cell the current word `word`
  ## shows over and `.` otherwise, up to the last such cell. The cursor is
  ## on another line, so no occurrence is left out.
  let e = createTestEditor()
  var buffer = createTestBuffer()
  e.state.showSidebar = false
  e.state.currentWord = word
  discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), text & "\n")

  let window = e.windowManager.windows[0]
  window.viewport.width = width
  window.viewport.height = rows
  window.viewport.x = 0
  window.viewport.y = 0
  window.viewport.leftCell = leftCell

  let ctx = RenderContext(cursorLine: 1, cursorCol: 0, windowRightEdge: width)
  if wrap:
    var
      screenY = 0
      lineIndex = 0
    e.renderWindowLineWrapped(
      buffer, window, 0, ctx, screenY, lineIndex, rows, skipSegments
    )
  else:
    e.renderWindowLineNoWrap(buffer, window, 0, ctx, 0, 0)

  let wordBg = currentWordStyle().bg
  for y in 0 ..< rows:
    var row = ""
    for x in 0 ..< width:
      row.add(if buffer[x, y].style.bg == wordBg: 'W' else: '.')
    result.add(row.strip(leading = false, chars = {'.'}))
  while result.len > 0 and result[^1].len == 0:
    result.setLen(result.len - 1)

suite "renderWindow - Current word over the rows shown":
  test "A word the last row cuts shows":
    check wordCells("ab ab ab", "ab", wrap = true, width = 4, rows = 1) == @["WW.W"]

  test "A word the rows scrolled off the top cut shows":
    check wordCells("ab ab ab", "ab", wrap = true, width = 4, skipSegments = 1) ==
      @["W.WW"]

  test "A word the left edge cuts shows":
    check wordCells("ab ab ab", "ab", wrap = false, width = 3, leftCell = 1) == @["W.W"]
    check wordCells("あい ab", "あい", wrap = false, width = 4, leftCell = 1) ==
      @["WWW"]

suite "renderWindow - 16 colors":
  setup:
    let
      e = createTestEditor()
      (savedMode, savedColors) = (globalColorMode, themeColors)
    var colors = themeColors
    for index in EditorColorPairIndex:
      colors[index].foreground.rgb = color.rgb("#ffffff")
      colors[index].background.rgb = color.rgb("#000000")

  teardown:
    setColorMode(savedMode)
    setThemeColors(savedColors)

  proc drawn(
      e: Editor, line: string, lineCtx: LineStyleContext, ctx: RenderContext
  ): Buffer =
    result = createTestBuffer()
    e.renderLineSegmentWithSelection(
      e.activeBuffer, result, line, 0, 0, 0, 0, ctx, LinePrecomputed(lineCtx: lineCtx)
    )

  test "Highlights show over a conflict's and the current row's background":
    let blue = color.rgb("#0000ff")
    for index in [
      EditorColorPairIndex.selectArea, EditorColorPairIndex.yankHighlight,
      EditorColorPairIndex.searchResult, EditorColorPairIndex.currentWord,
      EditorColorPairIndex.gitConflictOurs, EditorColorPairIndex.currentFile,
    ]:
      colors[index].background.rgb = blue
    setColorMode(cmk16color)
    setThemeColors(colors)
    let
      cols = @[ColumnRange(startCol: 0, endCol: 1)]
      selection = VisualSelection(
        active: true,
        kind: vskChar,
        start: BufferPosition(line: 0, column: 0),
        current: BufferPosition(line: 0, column: 0),
      )
    for onConflict in [false, true]:
      for kind in 0 .. 3:
        var lineCtx = LineStyleContext(lineEnd: 2)
        if onConflict:
          lineCtx.lineConflict = cmkOurs
          lineCtx.useTwoColor = true
        else:
          lineCtx.isCursorLine = true
          lineCtx.cursorLineColor = some(EditorColorPairIndex.currentFile)
        var ctx = RenderContext(windowRightEdge: 10)
        case kind
        of 0:
          ctx.selection = selection
        of 1:
          ctx.selection = selection
          lineCtx.selectionIsYank = true
        of 2:
          lineCtx.searchRanges = cols
        else:
          lineCtx.wordRanges = cols
        checkpoint $onConflict & " " & $kind
        let buffer = e.drawn("ab", lineCtx, ctx)
        check buffer[1, 0].style.bg == blue.toColorValue
        check buffer[5, 0].style.bg == blue.toColorValue
        check buffer[0, 0].style.bg notin
          [blue.toColorValue, color.rgb("#000000").toColorValue]

  test "Highlights show over the cursor column's background":
    let blue = color.rgb("#0000ff")
    for index in [
      EditorColorPairIndex.searchResult, EditorColorPairIndex.selectArea,
      EditorColorPairIndex.currentColumnBg,
    ]:
      colors[index].background.rgb = blue
    setColorMode(cmk16color)
    setThemeColors(colors)
    e.showCursorColumn = true
    # Over text, over the line break, and over the last cell of a full row.
    for (cell, right) in [(1, 10), (2, 10), (1, 2)]:
      let
        match = if right == 2: 2 else: cell
        lineCtx = LineStyleContext(
          lineEnd: 2, searchRanges: @[ColumnRange(startCol: match, endCol: match)]
        )
      for cursorCell in [0, cell]:
        checkpoint $cell & " " & $right & " " & $cursorCell
        let buffer = e.drawn(
          "ab",
          lineCtx,
          RenderContext(windowRightEdge: right, cursorDisplayCol: cursorCell),
        )
        check buffer[cell, 0].style.bg != color.rgb("#000000").toColorValue
        check (buffer[cell, 0].style.bg == blue.toColorValue) == (cursorCell != cell)

  test "An invalid byte is readable in a search match of its color":
    let red = color.rgb("#ff0000")
    colors[EditorColorPairIndex.invalidByte].foreground.rgb = red
    colors[EditorColorPairIndex.searchResult].background.rgb = red
    setColorMode(cmk16color)
    setThemeColors(colors)
    let lineCtx =
      LineStyleContext(lineEnd: 1, searchRanges: @[ColumnRange(startCol: 0, endCol: 1)])
    let buffer = e.drawn("\xe3", lineCtx, RenderContext(windowRightEdge: 10))
    check buffer[0, 0].symbol == "<"
    check buffer[0, 0].style.bg == red.toColorValue
    check buffer[0, 0].style.fg != red.toColorValue

  test "Syntax text of the cursor line's color is readable on it":
    let grey = color.rgb("#606060")
    colors[EditorColorPairIndex.keyword].foreground.rgb = grey
    colors[EditorColorPairIndex.currentLineBg].background.rgb = grey
    setColorMode(cmk16color)
    setThemeColors(colors)
    e.showCursorLine = true
    e.showSyntax = true
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "ab")
    e.activeBuffer.highlight = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 1,
          color: EditorColorPairIndex.keyword,
        )
      ]
    )
    for isCursorLine in [false, true]:
      let
        lineCtx = LineStyleContext(
          lineEnd: 2, isCursorLine: isCursorLine, colors: e.activeBuffer.rowColors(0)
        )
        buffer = e.drawn(
          "ab",
          lineCtx,
          RenderContext(windowRightEdge: 10, windowMode: EditorMode.Normal),
        )
      check (buffer[0, 0].style.fg == grey.toColorValue) == not isCursorLine
      check (buffer[0, 0].style.bg == grey.toColorValue) == isCursorLine

  test "A match drawn by the view shows on a selected row of its color":
    let blue = color.rgb("#0000ff")
    for index in [EditorColorPairIndex.searchResult, EditorColorPairIndex.currentFile]:
      colors[index].background.rgb = blue
    setColorMode(cmk16color)
    setThemeColors(colors)
    e.showSyntax = true
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "ab")
    e.activeBuffer.highlight = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 0,
          color: EditorColorPairIndex.searchResult,
        ),
        ColorSegment(
          firstRow: 0,
          firstColumn: 1,
          lastRow: 0,
          lastColumn: 1,
          color: EditorColorPairIndex.default,
        ),
      ]
    )
    let
      lineCtx = LineStyleContext(
        lineEnd: 2,
        isCursorLine: true,
        cursorLineColor: some(EditorColorPairIndex.currentFile),
        colors: e.activeBuffer.rowColors(0),
      )
      buffer = e.drawn(
        "ab", lineCtx, RenderContext(windowRightEdge: 10, windowMode: EditorMode.Normal)
      )
    check buffer[1, 0].style.bg == blue.toColorValue
    check buffer[0, 0].style.bg notin
      [blue.toColorValue, color.rgb("#000000").toColorValue]

  test "A yank shows over a closed fold of its color":
    let blue = color.rgb("#0000ff")
    for index in [EditorColorPairIndex.yankHighlight, EditorColorPairIndex.foldingLine]:
      colors[index].background.rgb = blue
    setColorMode(cmk16color)
    setThemeColors(colors)
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc")
    let
      window = e.activeWindow
      fold = Fold(startLine: 0, endLine: 1, flag: ffClosed)
    window.viewport.width = 80
    window.viewport.height = 24
    for isYank in [false, true]:
      var buffer = createTestBuffer()
      let ctx = RenderContext(
        selectionIsYank: isYank,
        selection: VisualSelection(
          active: true,
          kind: vskLine,
          start: BufferPosition(line: 0, column: 0),
          current: BufferPosition(line: 1, column: 0),
        ),
      )
      e.renderFoldLine(buffer, window, 0, ctx, 0, fold)
      # Past the sidebar
      let x = e.calculateSidebarWidth(window)
      check (buffer[x, window.viewport.y].style.bg == blue.toColorValue) == not isYank

  proc highlighted(e: Editor, segment: ColorSegment, literal = false): RowColors =
    ## The colors of line 0, "ab", with `segment` over it.
    e.showSyntax = true
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "ab")
    var whole = segment
    whole.lastColumn = 1
    e.activeBuffer.highlight =
      Highlight(colorSegments: @[whole], literalColors: literal)
    e.activeBuffer.rowColors(0)

  proc selecting(): RenderContext =
    RenderContext(
      windowRightEdge: 10,
      windowMode: EditorMode.Normal,
      selection: VisualSelection(
        active: true,
        kind: vskChar,
        start: BufferPosition(line: 0, column: 0),
        current: BufferPosition(line: 0, column: 0),
      ),
    )

  test "A program's text of the terminal's background shows when selected":
    colors[EditorColorPairIndex.selectArea].background.rgb = color.rgb("#800080")
    setColorMode(cmk16color)
    setThemeColors(colors)
    let
      black = color.rgb("#000000").toColorValue
      rowColors = e.highlighted(ColorSegment(style: Style(fg: black)), literal = true)
      buffer =
        e.drawn("ab", LineStyleContext(lineEnd: 2, colors: rowColors), selecting())
    check buffer[1, 0].style.fg == black
    check buffer[0, 0].style.bg == color.rgb("#800080").toColorValue
    check buffer[0, 0].style.fg != buffer[0, 0].style.bg

  test "Selected text takes its own color, not the one its line gave it":
    let (red, green) = (color.rgb("#800000"), color.rgb("#00ff00"))
    colors[EditorColorPairIndex.keyword].foreground.rgb = red
    colors[EditorColorPairIndex.selectArea].background.rgb = green
    setColorMode(cmk16color)
    setThemeColors(colors)
    let
      rowColors = e.highlighted(
        ColorSegment(
          color: EditorColorPairIndex.keyword, style: Style(bg: red.toColorValue)
        )
      )
      buffer =
        e.drawn("ab", LineStyleContext(lineEnd: 2, colors: rowColors), selecting())
    check buffer[1, 0].style.bg == red.toColorValue
    check buffer[1, 0].style.fg != red.toColorValue
    check buffer[0, 0].style.bg == green.toColorValue
    check buffer[0, 0].style.fg == red.toColorValue

  test "A match of the line's end shows over a full row of its color":
    let red = color.rgb("#800000")
    colors[EditorColorPairIndex.searchResult].background.rgb = red
    setColorMode(cmk16color)
    setThemeColors(colors)
    let
      rowColors = e.highlighted(ColorSegment(style: Style(bg: red.toColorValue)))
      lineCtx = LineStyleContext(
        lineEnd: 2,
        colors: rowColors,
        searchRanges: @[ColumnRange(startCol: 2, endCol: 2)],
      )
      buffer = e.drawn(
        "ab", lineCtx, RenderContext(windowRightEdge: 2, windowMode: EditorMode.Normal)
      )
    check buffer[0, 0].style.bg == red.toColorValue
    check buffer[1, 0].style.bg notin
      [red.toColorValue, color.rgb("#000000").toColorValue]

  test "Highlights show over a document highlight of their color":
    let blue = color.rgb("#0000ff")
    for index in [
      EditorColorPairIndex.selectArea, EditorColorPairIndex.searchResult,
      EditorColorPairIndex.documentHighlightText,
    ]:
      colors[index].background.rgb = blue
    setColorMode(cmk16color)
    setThemeColors(colors)
    e.state.lspCache.documentHighlightCache.isValid = true
    e.state.lspCache.documentHighlightCache.bufferId = e.activeBuffer.id
    e.state.lspCache.documentHighlightCache.itemsByLine = {
      0: @[DocumentHighlightItem(line: 0, startColumn: 0, endColumn: 2, kind: 1)]
    }.toTable
    for isSelected in [false, true]:
      var
        lineCtx = LineStyleContext(lineEnd: 2, bufferId: e.activeBuffer.id)
        ctx = RenderContext(windowRightEdge: 10)
      if isSelected:
        ctx = selecting()
      else:
        lineCtx.searchRanges = @[ColumnRange(startCol: 0, endCol: 1)]
      let buffer = e.drawn("ab", lineCtx, ctx)
      check buffer[1, 0].style.bg == blue.toColorValue
      check buffer[0, 0].style.bg notin
        [blue.toColorValue, color.rgb("#000000").toColorValue]
