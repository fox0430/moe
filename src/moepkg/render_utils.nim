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

## Rendering helper functions and utilities
##
## This module contains pure functions and utilities for rendering operations
## that don't depend heavily on Editor state. Extracted from editor.nim to
## improve modularity and prepare for additional rendering features.

import std/[options, strutils, unicode]
import celina_backend as celina

import types, buffer/core, unicode_utils, color, modes, sidebar
import types/window_manager_types

# Rendering constants
const
  TAB_CHAR* = 0x09.Rune ## Tab character constant
  FULLWIDTH_SPACE* = 0x3000.Rune ## Full-width space character (U+3000)

  TabLineHeight* = 1 ## Height of tab line
  StatusLineReserve* = 1
  CommandRowHeight* = 1 ## Steady height of the command line, below every window

  # Line number display constants
  LineNumberBase* = 1 # Convert 0-based index to 1-based display
  LineNumberSpacer* = 1 # Space after line number
  LineNumberPadding* = 1 # Padding for alignment
  LineNumberWidthExtra* = 2 # Extra width for line number area (number + spaces)

  InputWrapTabStop* = 1
    ## Tab stop used on the command-line input wrap grid. The row count, the
    ## cursor cell and the wrapped rendering must all use this same value.

# Rendering style getters - dynamically retrieve from theme

proc normalStyle*(): Style =
  ## Get default text style from theme
  getThemeStyle(EditorColorPairIndex.default)

proc withDefaultColors*(style, base: Style): Style =
  ## `style` with its default fg and bg taken from `base`, the theme's `default`
  ## entry. Only the colors: the program sets its own modifiers, as in Vim's
  ## terminal, which does not add Normal's either.
  result = style
  if result.fg.kind == Default:
    result.fg = base.fg
  if result.bg.kind == Default:
    result.bg = base.bg

proc visualStyle*(): Style =
  ## Get visual selection style from theme
  getThemeStyle(EditorColorPairIndex.selectArea)

proc searchHighlightStyle*(): Style =
  ## Get search result highlight style from theme
  getThemeStyle(EditorColorPairIndex.searchResult)

proc gitConflictStyle*(): Style =
  ## One-color fallback for git conflict highlighting (used when the
  ## two-color config is disabled).
  getThemeStyle(EditorColorPairIndex.gitConflict)

proc gitConflictMarkerStyle*(): Style =
  ## Style for the marker lines (`<<<<<<<` / `|||||||` / `=======` / `>>>>>>>`).
  getThemeStyle(EditorColorPairIndex.gitConflictMarker)

proc gitConflictOursStyle*(): Style =
  ## Style for the "ours" side of a merge conflict.
  getThemeStyle(EditorColorPairIndex.gitConflictOurs)

proc gitConflictBaseStyle*(): Style =
  ## Style for the base (merged common ancestor) side of a diff3 conflict.
  getThemeStyle(EditorColorPairIndex.gitConflictBase)

proc gitConflictTheirsStyle*(): Style =
  ## Style for the "theirs" side of a merge conflict.
  getThemeStyle(EditorColorPairIndex.gitConflictTheirs)

proc conflictStyleFor*(kind: ConflictMarkerKind, useTwoColor: bool): Style =
  ## Resolve the background style for a conflict line kind.
  if not useTwoColor:
    return gitConflictStyle()
  case kind
  of cmkStartMarker, cmkBaseMarker, cmkSeparator, cmkEndMarker:
    gitConflictMarkerStyle()
  of cmkOurs:
    gitConflictOursStyle()
  of cmkBase:
    gitConflictBaseStyle()
  of cmkTheirs:
    gitConflictTheirsStyle()
  of cmkNone:
    normalStyle()

proc lineNumStyle*(): Style =
  ## Get line number style from theme
  getThemeStyle(EditorColorPairIndex.lineNum)

proc currentLineStyle*(): Style =
  ## Get current line number style from theme (with bold)
  getThemeStyle(EditorColorPairIndex.currentLineNum, {StyleModifier.Bold})

proc withoutItalic*(style: Style): Style =
  ## For frames and rules drawn with a text entry's colors: slanted
  ## box-drawing characters do not join up.
  result = style
  result.modifiers.excl StyleModifier.Italic

proc separatorStyle*(): Style =
  ## Get separator style (uses line number colors)
  getThemeStyle(EditorColorPairIndex.lineNum).withoutItalic

proc commandStyle*(): Style =
  ## Get command line style from theme (with bold)
  getThemeStyle(EditorColorPairIndex.commandLine, {StyleModifier.Bold})

proc cursorLineHighlightStyle*(): Style =
  ## Get current line background highlight style from theme
  getThemeStyle(EditorColorPairIndex.currentLineBg)

proc cursorColumnHighlightStyle*(): Style =
  ## Get current column background highlight style from theme
  getThemeStyle(EditorColorPairIndex.currentColumnBg)

proc findCharMatchStyle*(): Style =
  ## Get find character match highlight style from theme (f/F/t/T)
  getThemeStyle(EditorColorPairIndex.findCharMatch)

proc indentationLineStyle*(): Style =
  ## Get indentation guide style from theme
  getThemeStyle(EditorColorPairIndex.indentationLine)

proc invalidByteStyle*(): Style =
  ## Get the style for an undecodable byte (drawn as `<e3>`)
  getThemeStyle(EditorColorPairIndex.invalidByte)

proc foldStyle*(): Style =
  ## Get folding line style from theme
  getThemeStyle(EditorColorPairIndex.foldingLine)

proc scrollbarThumbStyle*(): Style =
  ## Get scrollbar thumb (handle) style from theme — solid block
  getThemeStyle(EditorColorPairIndex.scrollBarThumb)

proc scrollbarTrackStyle*(): Style =
  ## Get scrollbar track (background) style from theme
  getThemeStyle(EditorColorPairIndex.scrollBarTrack)

proc fullWidthSpaceStyle*(): Style =
  ## Get full-width space highlight style from theme
  getThemeStyle(EditorColorPairIndex.highlightFullWidthSpace)

proc trailingSpacesStyle*(): Style =
  ## Get trailing spaces highlight style from theme
  getThemeStyle(EditorColorPairIndex.highlightTrailingSpaces)

proc parenPairStyle*(): Style =
  ## Get matching parenthesis pair highlight style from theme
  getThemeStyle(EditorColorPairIndex.parenPair)

proc replaceTextStyle*(): Style =
  ## Style of the text a substitute preview wrote
  getThemeStyle(EditorColorPairIndex.replaceText)

proc currentWordStyle*(): Style =
  ## Get current word highlight style from theme
  getThemeStyle(EditorColorPairIndex.currentWord)

proc snippetTabStopStyle*(): Style =
  ## Get active snippet tabstop placeholder style from theme
  getThemeStyle(EditorColorPairIndex.snippetTabStop)

# Document Highlight styles (LSP textDocument/documentHighlight)
proc documentHighlightTextStyle*(): Style =
  ## Style for generic text occurrence (DocumentHighlightKind.Text)
  getThemeStyle(EditorColorPairIndex.documentHighlightText)

proc documentHighlightReadStyle*(): Style =
  ## Style for read-access of a symbol (DocumentHighlightKind.Read)
  getThemeStyle(EditorColorPairIndex.documentHighlightRead)

proc documentHighlightWriteStyle*(): Style =
  ## Style for write-access of a symbol (DocumentHighlightKind.Write)
  getThemeStyle(EditorColorPairIndex.documentHighlightWrite)

# Pure utility functions

proc formatLineNumber*(lineIndex: int, width: int): string =
  ## Format a line number string with proper alignment
  align($(lineIndex + LineNumberBase), width - LineNumberPadding) & " "

proc formatRelativeLineNumber*(lineIndex: int, cursorLine: int, width: int): string =
  ## Format a relative line number string. Current line shows absolute number.
  let num =
    if lineIndex == cursorLine:
      lineIndex + LineNumberBase
    else:
      abs(lineIndex - cursorLine)
  align($num, width - LineNumberPadding) & " "

func tabAdvance*(currentWidth, tabStop: int): int {.inline.} =
  ## Spaces a tab character occupies when placed at column `currentWidth`,
  ## i.e. the distance to the next tab stop. `tabStop <= 0` is coerced to 1
  ## to prevent division by zero; the single place encoding that guard.
  let safeTabStop = if tabStop > 0: tabStop else: 1
  safeTabStop - (currentWidth mod safeTabStop)

proc runeCells*(rune: Rune, cell, tabStop: int): int {.inline.} =
  ## The cells `rune` takes when it starts at `cell`. Inline so walks in other
  ## modules skip the call.
  if rune == TAB_CHAR:
    tabAdvance(cell, tabStop)
  else:
    charWidth(rune)

func startsNewWrapSegment*(segmentWidth, runeWidth, maxWidth: int): bool {.inline.} =
  ## Canonical wrap-boundary rule shared by every wrap walker
  ## (calculateWrapCount, cursorWrapPosition, displayWidthSubstrFromByte,
  ## wrappedCells):
  ## a rune starts a new segment when the current segment is non-empty and
  ## the rune does not fit. Keeping a single definition guarantees the
  ## reserved height, the cursor cell and the drawn segments stay on the
  ## same grid.
  segmentWidth > 0 and segmentWidth + runeWidth > maxWidth

proc stepPlainCells(cell, rows: var int, n, maxWidth: int) =
  ## Lays `n` one-cell characters from `cell` on in rows `maxWidth` cells wide
  ## by `startsNewWrapSegment`, counting the rows started in `rows`.
  var left = n
  while left > 0:
    if startsNewWrapSegment(cell, 1, maxWidth):
      rows.inc
      cell = 0
    let take = min(left, max(maxWidth - cell, 1))
    cell += take
    left -= take

proc displayWidthSubstrWithTabs*(
    text: string, startChar: int, maxWidth: int, tabStop: int
): (int, int) =
  ## Calculate how many characters from startChar fit within maxWidth display columns,
  ## accounting for tab characters expanded relative to the segment start.
  ## Returns (charCount, actualDisplayWidth)
  var
    currentChar = 0
    currentWidth = 0
    charCount = 0

  for (rune, _) in text.chars:
    if currentChar < startChar:
      currentChar += 1
      continue

    let w =
      if rune == TAB_CHAR:
        tabAdvance(currentWidth, tabStop)
      else:
        charWidth(rune)

    if currentWidth + w > maxWidth:
      break

    currentWidth += w
    charCount += 1
    currentChar += 1

  return (charCount, currentWidth)

template charCellsAt(text: string, pos, cell, tabStop: int): (int, int) =
  ## The byte size and cell width of the character at `pos` starting at
  ## `cell`. Non-tab ASCII skips decoding.
  block:
    let b = text[pos]
    if b.uint8 < 0x80'u8 and b != '\t':
      (1, 1)
    else:
      let (rune, size) = text.charAtByte(pos)
      (size, rune.runeCells(cell, tabStop))

proc displayWidthSubstrFromByte*(
    text: string, startByte: int, maxWidth: int, tabStop: int
): (int, int, int) =
  ## Calculate segment boundary starting from a byte position.
  ## Returns (charCount, actualDisplayWidth, endBytePosition).
  ## Unlike displayWidthSubstrWithTabs, this starts directly from startByte
  ## instead of scanning from the beginning, avoiding O(startChar) skip overhead.
  var
    bytePos = startByte
    currentWidth = 0
    charCount = 0

  while bytePos < text.len:
    # ASCII steps one byte; the rest is decoded with `charAtByte`, so the
    # segment end never runs past the text and `charCount` counts the same
    # characters the buffer does.
    let (runeBytes, w) = text.charCellsAt(bytePos, currentWidth, tabStop)

    if startsNewWrapSegment(currentWidth, w, maxWidth):
      # Character doesn't fit — return without including it
      return (charCount, currentWidth, bytePos)

    currentWidth += w
    charCount += 1
    bytePos += runeBytes

  return (charCount, currentWidth, bytePos)

proc skipWrapRows*(
    text: string, startByte, rows, maxWidth, tabStop: int
): tuple[endByte, chars, skipped: int] =
  ## Steps over up to `rows` wrap rows from `startByte`, wrapping like
  ## `displayWidthSubstrFromByte`: the next row's start byte, the characters
  ## and rows stepped over. The last row ends at the text end.
  var
    pos = startByte
    cell = 0
  if rows <= 0 or pos >= text.len:
    return (pos, 0, 0)
  while pos < text.len:
    if text[pos].isPlainAscii:
      # One byte, one character, one cell each: fill rows a run at a time.
      var left = text.plainAsciiRun(pos, text.len)
      while left > 0:
        if startsNewWrapSegment(cell, 1, maxWidth):
          result.skipped.inc
          if result.skipped == rows:
            result.endByte = pos
            return
          cell = 0
        let take = min(left, max(maxWidth - cell, 1))
        cell += take
        pos += take
        result.chars += take
        left -= take
      continue
    var (size, width) = text.charCellsAt(pos, cell, tabStop)
    if startsNewWrapSegment(cell, width, maxWidth):
      result.skipped.inc
      if result.skipped == rows:
        result.endByte = pos
        return
      cell = 0
      # A tab's width depends on the cell it starts at.
      width = text.charCellsAt(pos, 0, tabStop)[1]
    cell += width
    pos += size
    result.chars.inc
  result.endByte = text.len
  result.skipped.inc

proc charAtScreenX*(
    text: string, startChar: int, targetDisplayX: int, tabStop: int
): tuple[offset: int, onStart: bool] =
  ## Return the character offset (from startChar) corresponding to targetDisplayX
  ## display columns within a wrap segment starting at startChar, and whether
  ## the character starts there.
  ## For multi-column characters (tabs, wide chars), clicking anywhere within the
  ## character's display width selects that character.
  var
    currentChar = 0
    currentWidth = 0
    charOffset = 0

  for (rune, _) in text.chars:
    if currentChar < startChar:
      currentChar += 1
      continue

    let w =
      if rune == TAB_CHAR:
        tabAdvance(currentWidth, tabStop)
      else:
        charWidth(rune)

    # If targetDisplayX falls within this character's range, stop here
    if currentWidth + w > targetDisplayX:
      return (charOffset, currentWidth == targetDisplayX)

    currentWidth += w
    charOffset += 1
    currentChar += 1

  return (charOffset, false)

proc screenXToCharIndex*(
    text: string, startChar: int, targetDisplayX: int, tabStop: int
): int =
  ## The character offset of `charAtScreenX`.
  charAtScreenX(text, startChar, targetDisplayX, tabStop).offset

proc calculateWrapCount*(text: string, maxWidth: int, tabStop: int): int =
  ## Calculate how many screen lines a logical line will take when wrapped.
  ## Uses display width (accounting for tabs and wide characters).
  ## Single-pass O(n) implementation — iterates runes once without re-scanning.
  if text.len == 0:
    return 1
  result = 1
  var segmentWidth = 0

  var pos = 0
  while pos < text.len:
    if text[pos].isPlainAscii:
      let n = text.plainAsciiRun(pos, text.len)
      stepPlainCells(segmentWidth, result, n, maxWidth)
      pos += n
      continue
    let (size, w) = text.charCellsAt(pos, segmentWidth, tabStop)

    if startsNewWrapSegment(segmentWidth, w, maxWidth):
      result += 1
      # Recalculate width in new segment context (tab width depends on position)
      segmentWidth = text.charCellsAt(pos, 0, tabStop)[1]
    else:
      segmentWidth += w
    pos += size

iterator wrappedCells*(
    text: string, maxWidth, tabStop: int
): tuple[column, row, cell, width, lineCell, lineWidth: int] =
  ## Each character of `text` as rows `maxWidth` cells wide hold it, by the
  ## rule of `calculateWrapCount`: its column, its row, the cell of the row it
  ## starts at and how many it takes there, and the same two counted from the
  ## line start (a tab's width can differ).
  var column, row, cell, lineCell = 0
  for (rune, _) in text.chars:
    let lineWidth = rune.runeCells(lineCell, tabStop)
    var width = rune.runeCells(cell, tabStop)
    if startsNewWrapSegment(cell, width, maxWidth):
      row.inc
      cell = 0
      width = rune.runeCells(0, tabStop)
    yield (column, row, cell, width, lineCell, lineWidth)
    cell += width
    lineCell += lineWidth
    column.inc

proc ensureFresh*(
    cache: WrapCountCache, buffer: TextBuffer, maxWidth: int, tabStop: int
) =
  ## Validate the cache key against the current frame's
  ## `(buffer, maxWidth, tabStop)` and bump the generation if anything
  ## changed. Hot loops should call this once before entering the loop,
  ## then call `cachedWrapCount` per line.
  if cache.bufferId != buffer.id or cache.bufferContentVersion != buffer.contentVersion or
      cache.viewportWidth != maxWidth or cache.tabStop != tabStop:
    if cache.bufferId != buffer.id:
      # All gens become stale on the gen bump below, so drop the storage
      # entirely instead of keeping shrunk-but-poisoned entries.
      cache.counts.setLen(0)
      cache.gens.setLen(0)
    cache.currentGen.inc
    cache.bufferId = buffer.id
    cache.bufferContentVersion = buffer.contentVersion
    cache.viewportWidth = maxWidth
    cache.tabStop = tabStop

proc cachedWrapCount*(cache: WrapCountCache, buffer: TextBuffer, line: int): int =
  ## Per-line lookup. Caller must have invoked `ensureFresh` first with
  ## the frame's `(maxWidth, tabStop)`; this proc uses the cached values.
  if line >= cache.gens.len:
    let needed = line + 1
    cache.counts.setLen(needed)
    cache.gens.setLen(needed)
  if cache.gens[line] != cache.currentGen:
    cache.counts[line] = calculateWrapCount(
      buffer.sharedLine(line).text, cache.viewportWidth, cache.tabStop
    )
    cache.gens[line] = cache.currentGen
  cache.counts[line]

proc getWrapCount*(
    cache: WrapCountCache, buffer: TextBuffer, line: int, maxWidth: int, tabStop: int
): int =
  ## Single-shot memoized `calculateWrapCount`. For tight loops that hit
  ## the same `(maxWidth, tabStop)` repeatedly, prefer
  ## `ensureFresh` + `cachedWrapCount` to skip the per-call key compare.
  cache.ensureFresh(buffer, maxWidth, tabStop)
  cache.cachedWrapCount(buffer, line)

proc clearBuffer*(buffer: var Buffer) =
  ## Clear the entire buffer to prevent rendering artifacts
  ## Uses the theme's default background color for consistent appearance
  buffer.clear(cell(" ", normalStyle()))

# Layout calculation functions

proc lineNumberOffsetFor*(lineCount: int, showLineNumber: bool = true): int =
  ## Line-number gutter width for a buffer with `lineCount` lines, without
  ## requiring the buffer itself. 0 when line numbers are hidden or empty.
  if not showLineNumber or lineCount <= 0:
    0
  else:
    len($lineCount) + LineNumberSpacer

proc calculateLineNumOffset*(buffer: TextBuffer, showLineNumber: bool = true): int =
  ## Calculate line number display offset based on buffer size
  ## If showLineNumber is false, returns 0 (line numbers hidden)
  ## Utility buffers (filer, buffer manager, etc.) never show line numbers
  if buffer.isUtilityBuffer:
    return 0
  lineNumberOffsetFor(buffer.len, showLineNumber)

proc sidebarWidthFor*(mode: EditorMode, showSidebar: bool): int {.inline.} =
  ## Mode-gated sidebar width. Sidebar only renders in file-edit modes.
  if mode.isFileEditMode and showSidebar: DefaultSidebarWidth else: 0

proc scrollbarWidthFor*(
    mode: EditorMode, scrollbar: bool, scrollbarWidth: int
): int {.inline.} =
  ## Mode-gated scrollbar width. Scrollbar only renders in file-edit modes.
  if mode.isFileEditMode and scrollbar and scrollbarWidth > 0: scrollbarWidth else: 0

const RowMarkKinds* = {mskFiler, mskBufferManager}
  ## Listings whose rows hold only their entries' names, with the rest of each
  ## entry drawn as a mark in the sidebar column.

proc rowMarkWidth*(window: EditorWindow): int =
  ## Width of the marks column of a listing in `RowMarkKinds`, else 0. Also 0
  ## when the marks would leave the names no room, so the names show instead.
  let width =
    case window.modeState.kind
    of mskFiler: window.modeState.filer.markWidth
    of mskBufferManager: window.modeState.bufferManager.markWidth
    else: 0
  if width < window.viewport.width: width else: 0

proc rowMark*(window: EditorWindow, line: int): string =
  ## The mark drawn left of buffer row `line`, or "" when it has none or the
  ## column is hidden (`rowMarkWidth` 0).
  if window.rowMarkWidth == 0:
    return ""
  template pick(marks: seq[string]): string =
    if line in 0 ..< marks.len:
      marks[line]
    else:
      ""

  case window.modeState.kind
  of mskFiler:
    pick(window.modeState.filer.marks)
  of mskBufferManager:
    window.modeState.bufferManager.mark(line)
  else:
    ""

proc sidebarWidthFor*(window: EditorWindow, showSidebar: bool): int =
  ## Sidebar width for a window. Suppressed while the window holds a special
  ## mode state (Filer, Help, ...) even if its transient mode is Visual. A
  ## listing in `RowMarkKinds` uses the column for its entries' marks instead.
  if window.modeState.kind in RowMarkKinds:
    window.rowMarkWidth
  elif window.modeState.kind != mskNone:
    0
  else:
    sidebarWidthFor(window.mode, showSidebar)

proc scrollbarWidthFor*(
    window: EditorWindow, scrollbar: bool, scrollbarWidth: int
): int =
  ## Scrollbar width for a window, gated like `sidebarWidthFor`.
  if window.modeState.kind != mskNone:
    0
  else:
    scrollbarWidthFor(window.mode, scrollbar, scrollbarWidth)

proc viewportOffsetFor*(
    buffer: TextBuffer,
    window: EditorWindow,
    showLineNumbers, showSidebar: bool,
    scrollbar: bool,
    scrollbarWidth: int,
): int =
  ## Single derivation of a window's non-text width: line number + sidebar +
  ## scrollbar.
  calculateLineNumOffset(buffer, showLineNumbers) + sidebarWidthFor(window, showSidebar) +
    scrollbarWidthFor(window, scrollbar, scrollbarWidth)

proc viewportOffsetFor*(buffer: TextBuffer, state: EditorState): int =
  ## Convenience wrapper: pulls every display field the offset needs from
  ## `state`, for the active window.
  viewportOffsetFor(
    buffer, state.activeWindow, state.showLineNumbers, state.showSidebar,
    state.scrollbar, state.scrollbarWidth,
  )

proc textAreaWidthFor*(viewportWidth, viewportOffset: int): int =
  ## Cells a window leaves for text once the gutters are removed.
  max(0, viewportWidth - viewportOffset)

proc wrapWidthFor*(viewportWidth, viewportOffset: int): int =
  ## `textAreaWidthFor` clamped to at least one cell. This is the
  ## `WrapCountCache` key: renderer, screen-cursor, mouse hit-test and viewport
  ## scroll must all key with the same value or the cache serves counts
  ## computed for a different width.
  max(1, textAreaWidthFor(viewportWidth, viewportOffset))

proc findMaxBottomY*(windows: seq[EditorWindow]): int =
  ## Find the maximum bottom Y coordinate among all windows
  result = 0
  for window in windows:
    let bottomY = window.viewport.y + window.viewport.height
    if bottomY > result:
      result = bottomY

proc reachesBottom*(windows: seq[EditorWindow], window: EditorWindow): bool =
  ## Whether `window` ends on the last row any window ends on.
  window.viewport.y + window.viewport.height == findMaxBottomY(windows)

proc firstRowBelow*(
    windows: seq[EditorWindow], viewport: ViewPort, fromY: int
): Option[int] =
  ## Top row of the nearest window past `fromY` in the columns of `viewport`.
  for window in windows:
    let other = window.viewport
    if other.y > fromY and viewport.x < other.x + other.width and
        other.x < viewport.x + viewport.width:
      if result.isNone or other.y < result.get:
        result = some(other.y)

proc firstColumnRight*(windows: seq[EditorWindow], viewport: ViewPort): Option[int] =
  ## Left column of the nearest window right of `viewport` in its rows.
  for window in windows:
    let other = window.viewport
    if other.x >= viewport.x + viewport.width and viewport.y < other.y + other.height and
        other.y < viewport.y + viewport.height:
      if result.isNone or other.x < result.get:
        result = some(other.x)

func bottomStatusLineY*(windowBottomY, reservedLines: int): int =
  ## Row of the status line of a window: right below its text, which
  ## `reservedLines` (`calculateReservedLines`) ends.
  windowBottomY - reservedLines

# Display width calculation with tab support

proc displayWidthUpToWithTabs*(text: string, charPos: int, tabStop: int): int =
  ## Calculate the display width from start to charPos, accounting for tab characters
  ## charPos is a character index (not byte position)
  ## Tab characters expand to the next tab stop position
  ##
  ## Note: If tabStop <= 0, it defaults to 1 to prevent division by zero.
  ##       If charPos < 0, returns 0.

  # Guard against invalid inputs without crashing
  if charPos < 0:
    return 0

  result = 0
  var currentChar = 0

  for (rune, _) in text.chars:
    if currentChar >= charPos:
      break

    if rune == TAB_CHAR:
      result += tabAdvance(result, tabStop)
    else:
      result += charWidth(rune)

    currentChar += 1

proc cellSpotOf*(
    text: string, column: int, lineWrap: bool, maxWidth, tabStop: int
): CellSpot =
  ## The `CellSpot` of character `column` of `text`, in rows `maxWidth` cells
  ## wide as `wrappedCells` lays them out with `lineWrap`, else in one row. A
  ## zero-width mark covers the cell after the character before it, past the
  ## right edge of a full wrapped row too, and a tab in a wrapped row ends at
  ## that edge. A negative column is the line start.
  if column < 0:
    return CellSpot()
  var at, row, cell, pos = 0
  while pos < text.len:
    if at < column and text[pos].isPlainAscii:
      # Plain ASCII before the column, a run at a time; the column's own
      # character takes the step below.
      let n = text.plainAsciiRun(pos, pos + min(column - at, text.len - pos))
      if lineWrap:
        stepPlainCells(cell, row, n, maxWidth)
      else:
        cell += n
      at += n
      pos += n
      continue
    let (rune, size) = text.charAtByte(pos)
    var width = rune.runeCells(cell, tabStop)
    if lineWrap and startsNewWrapSegment(cell, width, maxWidth):
      row.inc
      cell = 0
      width = rune.runeCells(0, tabStop)
    if at == column:
      let ends = cell + max(width, 1)
      return CellSpot(
        row: row,
        first: cell,
        last: max(cell, (if lineWrap: min(ends, maxWidth) else: ends) - 1),
        tab: rune == TAB_CHAR,
      )
    cell += width
    at.inc
    pos += size
  CellSpot(row: row, first: cell, last: cell)

proc cachedCellSpot*(
    cache: WrapCountCache,
    buffer: TextBuffer,
    line, column: int,
    lineWrap: bool,
    maxWidth, tabStop: int,
): CellSpot =
  ## `cellSpotOf` for `column` of `line`, memoized until the text or the
  ## layout changes.
  let key = CellSpotKey(
    bufferId: buffer.id,
    contentVersion: buffer.contentVersion,
    line: line,
    column: column,
    maxWidth: (if lineWrap: maxWidth else: 0), # rows are cut only with wrap
    tabStop: tabStop,
    lineWrap: lineWrap,
  )
  if cache.spotKey != some(key):
    cache.spot =
      buffer.sharedLine(line).text.cellSpotOf(column, lineWrap, maxWidth, tabStop)
    cache.spotKey = some(key)
  cache.spot

proc displayWidthWithTabs*(text: string, tabStop: int): int =
  ## Calculate the display width of a string, accounting for tab characters
  ## Tab characters expand to the next tab stop position
  ##
  ## Note: If tabStop <= 0, it defaults to 1 to prevent division by zero.

  result = 0
  for (rune, _) in text.chars:
    result += rune.runeCells(result, tabStop)

proc cursorWrapPosition*(
    text: string, cursorChar: int, maxWidth: int, tabStop: int
): (int, int) =
  ## Calculate which wrap segment the cursor falls in and its display column
  ## within that segment. Returns (wrapLineIndex, displayColumnInSegment).
  ## Single-pass O(n) implementation — iterates runes once without re-scanning.
  if text.len == 0 or cursorChar <= 0:
    return (0, 0)

  var
    segmentWidth = 0
    wrapLine = 0
    charIndex = 0

  for (rune, _) in text.chars:
    let w =
      if rune == TAB_CHAR:
        tabAdvance(segmentWidth, tabStop)
      else:
        charWidth(rune)

    if startsNewWrapSegment(segmentWidth, w, maxWidth):
      wrapLine += 1
      let newW =
        if rune == TAB_CHAR:
          tabAdvance(0, tabStop)
        else:
          w

      # Check if cursor is at (or past) this character
      if charIndex >= cursorChar:
        return (wrapLine, 0)

      segmentWidth = newW
    else:
      # Check if cursor is at (or past) this character
      if charIndex >= cursorChar:
        return (wrapLine, segmentWidth)

      segmentWidth += w

    charIndex += 1

  # Cursor is at or past end of text — return current segment position
  return (wrapLine, segmentWidth)

# Dynamic command-line area height

type WindowStatus* = enum
  ## Which windows give a row of their viewport to a status line.
  wsNone
  wsBottomWindows
  wsEveryWindow

func windowArea*(screenWidth, screenHeight: int, showTabLine: bool): WindowArea =
  ## Where the windows tile on a screen of this size: below the tab line, as
  ## Vim's tabline is outside every window, and above the command row. A
  ## viewport never includes the command row; a transiently grown command-line
  ## area overlaps the bottom windows and is never baked into their geometry.
  ## At least one row, so a window keeps a positive height on a tiny screen.
  let top = if showTabLine: TabLineHeight else: 0
  WindowArea(
    top: top, bottom: max(top + 1, screenHeight - CommandRowHeight), width: screenWidth
  )

func windowStatusRows*(status: WindowStatus, isBottomWindow: bool): int =
  ## Rows of a window's own viewport taken by a status line.
  case status
  of wsNone:
    0
  of wsBottomWindows:
    if isBottomWindow: StatusLineReserve else: 0
  of wsEveryWindow:
    StatusLineReserve

func effectiveLineWrap*(lineWrap: bool, mode: EditorMode): bool {.inline.} =
  ## Actual wrap for a window. Utility windows never wrap.
  lineWrap and mode.isFileEditMode

proc effectiveLineWrap*(state: EditorState): bool {.inline.} =
  ## Actual wrap for active window (overlay keeps base mode).
  effectiveLineWrap(state.lineWrap, state.mode)

func motionReservedLines*(state: EditorState): int {.inline.} =
  ## Reserved rows for viewport. Handles `-1` sentinel; `0` is valid.
  if state.windowDisplay.viewportReservedLines >= 0:
    state.windowDisplay.viewportReservedLines
  else:
    StatusLineReserve

proc shownPromptLine*(line: PromptLine): tuple[text: string, cursor: int] =
  ## `line` as a prompt shows it: a control character as `^M` or `<9b>`, and at
  ## the cursor the `"` of a waiting Ctrl-R or the `^` of a Ctrl-V, with the
  ## rest of the line after it.
  proc shown(text: string): string =
    var i = 0
    while i < text.len:
      let c = text[i]
      if c == '\n':
        result.add "^@" # Vim keeps a NUL as a line feed
      elif c < ' ' or c == '\x7f':
        result.add '^'
        result.add chr(ord(c) xor 0x40)
      elif c == '\xC2' and i + 1 < text.len and text[i + 1] in '\x80' .. '\x9F':
        inc i
        result.add "<" & text[i].ord.toHex(2).toLowerAscii & ">"
      else:
        result.add c
      inc i

  let
    at = charToBytePos(line.text, line.cursor)
    before = shown(line.text[0 ..< at])
    mark =
      case line.wait
      of pwNone: ""
      of pwRegister, pwRegisterLiterally: "\""
      of pwLiteral: "^"
  (before & mark & shown(line.text[at ..^ 1]), before.charLen)

proc overlayInput*(state: EditorState): tuple[text: string, cursorChar: int] =
  ## Full display text and character-index cursor position for the active
  ## overlay: its line after the prompt's `:`, `/`, `?` or "Rename: ".
  let prompt =
    if state.isCommandOverlay:
      ":"
    elif state.isSearchOverlay:
      if state.input.search.direction == Forward: "/" else: "?"
    elif state.isRenameOverlay:
      "Rename: "
    else:
      return ("", 0)
  let (text, cursor) = state.input.line.shownPromptLine
  (prompt & text, prompt.charLen + cursor)

proc wrappedInputCursor*(
    text: string, cursorChar: int, width: int
): tuple[row, col: int] =
  ## Cursor cell on the wrap grid of an input line. Like Vim, when the cursor
  ## sits exactly at the right edge it overflows to column 0 of the next row.
  let
    safeWidth = max(1, width)
    (row, col) = cursorWrapPosition(text, cursorChar, safeWidth, InputWrapTabStop)
  if col >= safeWidth:
    (row + 1, 0)
  else:
    (row, col)

proc wrappedInputGrid*(
    text: string, cursorChar: int, width: int
): tuple[totalRows, cursorRow, cursorCol: int] =
  ## The full input wrap grid: total rows (including the row holding the
  ## cursor cell, which may extend one row past the text itself) plus the
  ## cursor cell. Compute once and share between the height and the
  ## rendering instead of re-walking the text per consumer.
  let
    safeWidth = max(1, width)
    (row, col) = wrappedInputCursor(text, cursorChar, safeWidth)
    totalRows = max(calculateWrapCount(text, safeWidth, InputWrapTabStop), row + 1)
  (totalRows, row, col)

proc wrappedInputRowCount*(text: string, cursorChar: int, width: int): int =
  ## Number of rows the wrapped input occupies, including the row holding the
  ## cursor cell (which may extend one row past the text itself).
  wrappedInputGrid(text, cursorChar, width).totalRows

proc commandLineAreaHeight*(state: EditorState, width: int): int =
  ## Single source of truth for the dynamic command-line area height
  ## (content rows, excluding the status line):
  ## - command/search/rename overlay: wrapped rows of the input
  ## - otherwise: status message line count
  ## Capped at MaxStatusMessageLines, floor 1 (the bottom row always exists).
  if width <= 0:
    # Uninitialized viewport (e.g. synthetic test editors before first render)
    return CommandRowHeight
  if state.hasOverlay:
    let (text, cursorChar) = state.overlayInput()
    min(MaxStatusMessageLines, wrappedInputRowCount(text, cursorChar, width))
  else:
    max(1, state.statusMessageLineCount())

proc bottomAreaHeight*(state: EditorState, width: int): int =
  ## Rows from the bottom of the screen a popup has to stay above: the
  ## command-line area and the status line right above it.
  state.commandLineAreaHeight(width) + (if state.showStatusLine: 1 else: 0)

proc findTrailingSpaceStart*(text: string, lineEnd: int): int =
  ## The column where the trailing whitespace (space, tab, U+3000) of `text`
  ## starts, given `lineEnd`, its `charLen`: `lineEnd` when there is none and
  ## 0 when the whole line is whitespace.
  # Scan back from the end so a long line costs only its trailing run. Safe:
  # ASCII and the U+3000 sequence `E3 80 80` are never the tail of an earlier
  # character.
  var
    i = text.len
    spaces = 0
  while i > 0:
    if text[i - 1] in {' ', '\t'}:
      dec i
    elif i >= 3 and text[i - 3] == '\xE3' and text[i - 2] == '\x80' and
        text[i - 1] == '\x80':
      i -= 3
    else:
      break
    inc spaces
  lineEnd - spaces
