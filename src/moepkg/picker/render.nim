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

## What an open picker shows (`pickerView`, `pickerPreviewView`), and the
## drawing of it, which reads nothing else.

import std/options

import ../celina_backend as celina

import ../types/editor_types
import
  ../[
    types, color, unicode_utils, popup_render, render_utils, editor_render_window,
    wanted_column,
  ]
import session, layout, preview

export preview

type
  PickerRowView* = object
    text*: string
    matched*: seq[int] ## The characters of `text` the query matched
    searched*: ColumnRange ## Those to light for the search typed at the prompt
    selected*: bool

  PickerView* = object
    title*: string
    query*: string ## As the prompt shows it
    cursor*: int ## The character of `query` the cursor is on
    count*: string ## Matched / all, and `+` while more may come or more were left
    message*: string ## Why the source has no items
    note*: string ## How the listing went, when not plainly
    rows*: seq[PickerRowView]
      ## In the list's order; the first on the top row, or the bottom one with `bottomUp`
    bottomUp*: bool ## The rows go up from the list's bottom row

proc pickerCount*(s: PickerSession): string =
  ## Matched / all, `+` after while either may still change or the listing
  ## stopped short, also when a later search that did not start says how it
  ## goes.
  result = $s.rowCount & "/" & $s.items.len
  let cut = not s.run.isNil and s.run.ended in {preStopped, preDropped}
  if cut or s.listStatus.state == pssRunning or not s.matchedAll:
    result.add '+'

proc pickerView*(state: EditorState, height: int): PickerView =
  let s = state.picker
  if s.isNil:
    return
  result.title = s.title
  (result.query, result.cursor) = state.input.line.shownPromptLine
  result.count = s.pickerCount
  let status = s.listStatus
  result.message = status.message
  result.note = status.note
  result.bottomUp = state.config.picker.sortOrder == psoDescending
  let selected = s.selectedRow
  var
    scratch: FuzzyMatcher
    positions: seq[int]
  for row in s.topIndex ..< min(s.rowCount, s.topIndex + height):
    let index = s.rowItem(row)
    let (key, keyAt) = (s.items[index].key, s.items[index].keyAt)
    var view = PickerRowView(text: s.items.shown(index), selected: row == selected)
    if not s.matches.pattern.isEmpty:
      positions.setLen 0
      if scratch.fuzzyMatchPos(s.matches.pattern, s.items.chars(key), positions).isSome:
        for column in fuzzyRuneColumns(s.items.chars(key), positions):
          if column >= 0:
            view.matched.add int(keyAt) + column
    elif not s.live.isNil:
      let (first, last) = (int(s.items[index].matchStart), int(s.items[index].matchEnd))
      if first < last:
        # A hit shows its key.
        let start = view.text.charLen(0, first)
        view.searched =
          ColumnRange(startCol: start, endCol: start + view.text.charLen(first, last))
    result.rows.add view

proc pickerCountWidth(s: PickerSession): int =
  ## The count's width with its `+` whether shown or not, so the prompt does
  ## not shift as the `+` comes and goes.
  ($s.rowCount & "/" & $s.items.len).len + 1

proc pickerScreenLayout*(state: EditorState, width, height: int): PickerLayout =
  let s = state.picker
  pickerLayout(
    width,
    height,
    state.bottomAreaHeight(width),
    countWidth = (if s.isNil: 0 else: s.pickerCountWidth),
    preview = state.showsPickerPreview,
  )

proc drawText(
    buffer: var Buffer,
    x, y, limitX: int,
    text: string,
    style: Style,
    skip = 0,
    marked: seq[int] = @[],
    markedRange = ColumnRange(),
    markStyle = style,
) =
  ## `text` from `x` up to `limitX`, its first `skip` cells left out and the
  ## characters `marked` and those of `markedRange` in `markStyle`.
  if y < 0 or y >= buffer.area.height:
    return
  let limitX = min(limitX, buffer.area.width)
  var
    cellX = x - skip
    column = 0
  for r in text.toCharRunes:
    let w = charWidth(sanitizeCellRune(r))
    if cellX + w > limitX:
      break
    if cellX >= x:
      let isMarked =
        column in markedRange.startCol ..< markedRange.endCol or column in marked
      let s = if isMarked: markStyle else: style
      cellX += buffer.setRuneCell(cellX, y, r, s)
    else:
      cellX += w
    inc column

proc overlaid(surface: Style, index: EditorColorPairIndex): Style =
  ## `index` drawn on the picker's `surface`: its foreground and modifiers,
  ## the surface's background, so the box stays one color whatever a theme
  ## gives the entry.
  result = getThemeStyle(index)
  result.bg = surface.bg

proc onSurface(buffer: var Buffer, left, right, y: int, under, surface: ColorValue) =
  ## Puts `surface` under the cells of row `y` drawn on `under`, the editor's
  ## background, as Neovim draws a group with no background on the window's
  ## Normal. A background of the line's own, such as a code block's, stays.
  if under == surface:
    return
  for x in left ..< right:
    var cell = buffer[x, y]
    if cell.style.bg == under:
      cell.style.bg = surface
      buffer[x, y] = cell

proc rule(left, right: string, width: int): string =
  result = left
  for _ in 0 ..< width - 2:
    result.add "─"
  result.add right

proc renderPicker*(
    buffer: var Buffer, layout: PickerLayout, view: PickerView, previewTitle = ""
) =
  let
    frame = layout.frame
    normal = getThemeStyle(EditorColorPairIndex.picker)
    border = normal.overlaid(EditorColorPairIndex.pickerBorder)
    title = normal.overlaid(EditorColorPairIndex.pickerTitle)
    current = getThemeStyle(EditorColorPairIndex.pickerSelection)
    match = getThemeStyle(EditorColorPairIndex.pickerMatch)
    matchSel = getThemeStyle(EditorColorPairIndex.pickerMatchSel)
    detail = normal.overlaid(EditorColorPairIndex.pickerDetail)
    right = frame.x + frame.width - 1
  if not layout.shown:
    return
  for y in frame.y ..< frame.y + frame.height:
    if y >= 0 and y < buffer.area.height:
      discard buffer.fillCells(frame.x, y, frame.x + frame.width, normal)
  let preview = layout.preview
  # Where the list's side of the box ends: at the rule before the preview.
  let listRight =
    if layout.previewBeside:
      preview.x - 1
    else:
      right
  buffer.drawBorder(frame.x, frame.y, frame.width, frame.height, border)
  if view.title.len > 0:
    buffer.drawText(frame.x + 2, frame.y, listRight - 1, " " & view.title & " ", title)
  if view.note.len > 0:
    buffer.drawText(
      frame.x + 2,
      frame.y + frame.height - 1,
      listRight - 1,
      " " & view.note & " ",
      detail,
    )

  let promptY = layout.prompt.y
  buffer.drawText(frame.x + 1, promptY, layout.prompt.x, PromptMark, detail)
  let (skip, _) = promptScroll(view.query, view.cursor, layout.prompt.width)
  buffer.drawText(
    layout.prompt.x,
    promptY,
    layout.prompt.x + layout.prompt.width,
    view.query,
    normal,
    skip = skip,
  )
  buffer.drawText(layout.countX, promptY, right, view.count, detail)

  if layout.separatorY < frame.y + frame.height - 1:
    buffer.drawText(
      frame.x,
      layout.separatorY,
      listRight + 1,
      rule("├", "┤", listRight - frame.x + 1),
      border,
    )
  if preview.height > 0:
    if layout.previewBeside:
      let bottom = frame.y + frame.height - 1
      buffer.drawText(listRight, frame.y, listRight + 1, "┬", border)
      buffer.drawText(listRight, bottom, listRight + 1, "┴", border)
      for y in frame.y + 1 ..< bottom:
        if y != layout.separatorY:
          buffer.drawText(listRight, y, listRight + 1, "│", border)
      if previewTitle.len > 0:
        buffer.drawText(
          listRight + 2, frame.y, right - 1, " " & previewTitle & " ", title
        )
    else:
      let y = preview.y - 1
      buffer.drawText(frame.x, y, right + 1, rule("├", "┤", frame.width), border)
      if previewTitle.len > 0:
        buffer.drawText(frame.x + 2, y, right - 1, " " & previewTitle & " ", title)

  let list = layout.list
  template rowY(i: int): int =
    if view.bottomUp:
      list.y + list.height - 1 - i
    else:
      list.y + i

  if view.rows.len == 0 and view.message.len > 0 and list.height > 0:
    buffer.drawText(list.x + 1, rowY(0), list.x + list.width, view.message, detail)
  for i, row in view.rows:
    if i >= list.height:
      break
    let
      y = rowY(i)
      style = if row.selected: current else: normal
      matchStyle = if row.selected: matchSel else: match
    # Take the match's foreground and modifiers, as Neovim lays PmenuMatch over
    # Pmenu; the row keeps its background whatever one a theme gives the match.
    var mark = style
    mark.fg = matchStyle.fg
    mark.modifiers = mark.modifiers + matchStyle.modifiers
    discard buffer.fillCells(list.x, y, list.x + list.width, style)
    buffer.drawText(
      list.x + 1,
      y,
      list.x + list.width,
      row.text,
      style,
      marked = row.matched,
      markedRange = row.searched,
      markStyle = mark,
    )

proc renderPickerPreview*(
    e: Editor, buffer: var Buffer, rect: PickerRect, view: PickerPreviewView
) =
  ## The preview's rows: the lines from `view.topLine` as a window not the
  ## active one draws them, with no cursor line and no line numbers, on the
  ## `pickerPreview` background, the hit's line on `pickerPreviewLine`'s, or
  ## why the item shows none.
  if rect.width <= 0 or rect.height <= 0:
    return
  let
    right = rect.x + rect.width
    surface = getThemeStyle(EditorColorPairIndex.pickerPreview)
  if view.buffer.isNil:
    for y in rect.y ..< rect.y + rect.height:
      discard buffer.fillCells(rect.x, y, right, surface)
    if view.message.len > 0:
      buffer.drawText(
        rect.x + 1,
        rect.y,
        right,
        view.message,
        surface.overlaid(EditorColorPairIndex.pickerDetail),
      )
    return
  let
    lines = view.buffer
    editorBg = getThemeStyle(EditorColorPairIndex.default).bg
    # One search's matches lit, not two: whose a match is would not show.
    search =
      if view.ofSearch:
        ShownSearch()
      else:
        e.shownSearchIn(lines)
    ctx = RenderContext(
      cursorLine: -1,
      cursorCol: -1,
      cursorDisplayCol: -1,
      windowMode: EditorMode.Normal,
      windowRightEdge: right,
      isActiveWindow: false,
      search: search.spec,
      searchLines: search.lines,
      searchColor:
        if view.ofSearch:
          EditorColorPairIndex.pickerPreviewMatch
        else:
          EditorColorPairIndex.searchResult,
      searchOnTop: view.ofSearch,
      hasNoCursor: true,
    )
  let
    tabStop = e.state.tabStop(view.buffer)
    leftCell = view.previewLeftCell(rect.width - 1, rect.height, tabStop)
  # None until they are found, rather than those of another screen.
  var matches: PreviewMatches
  if view.search.isSome and
      e.state.picker.preview.matches.key ==
      view.previewMatchKey(rect.width - 1, rect.height, tabStop):
    matches = e.state.picker.preview.matches
  let mark = getThemeStyle(EditorColorPairIndex.pickerPreviewLine).bg
  for i in 0 ..< rect.height:
    let
      y = rect.y + i
      line = view.topLine + i
    if y < 0 or y >= buffer.area.height:
      continue
    # A column of margin after the border, as the list has.
    discard buffer.fillCells(rect.x, y, min(right, rect.x + 1), surface)
    if line < lines.len and rect.width > 1:
      # Only the cells the row shows are styled one by one, as a window's are:
      # a minified file's line is long. The line's style context still scans
      # all of it, as a window's does.
      let shared = lines.sharedLine(line)
      template text(): untyped =
        shared.text

      let
        shown = text.shownFrom(leftCell, rect.width - 1, tabStop)
        lineEnd = shared.charLen
      var precomputed = e.linePrecomputed(
        lines,
        line,
        shared,
        lineEnd,
        ctx,
        showsLine = shown.startByte < shown.endByte or shown.column == lineEnd,
      )
      if i < matches.rows.len:
        precomputed.lineCtx.searchRanges = matches.rows[i]
      e.renderLineSegmentWithSelection(
        lines,
        buffer,
        text[shown.startByte ..< shown.endByte],
        rect.x + 1,
        y,
        line,
        shown.column,
        ctx,
        precomputed,
        startCell = shown.cell,
        leftCell = leftCell,
      )
      buffer.onSurface(rect.x + 1, right, y, editorBg, surface.bg)
      if view.markLine == some(line):
        # Over the surface only: a search's or a code block's background stays.
        for x in rect.x + 1 ..< min(right, buffer.area.width):
          var cell = buffer[x, y]
          if cell.style.bg == surface.bg:
            cell.style.bg = mark
            buffer[x, y] = cell
    else:
      discard buffer.fillCells(rect.x, y, right, surface)
