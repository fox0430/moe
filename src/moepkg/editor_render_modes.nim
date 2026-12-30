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

## Special mode rendering procedures (config mode, terminal mode)

import std/[options, strutils]

import pkg/results

import celina_backend as celina

import
  types/editor_types,
  color,
  colorcode,
  render_utils,
  config_mode,
  popup_limits,
  popup_render,
  unicode_utils,
  editor_window_layout

when not defined(moe.embedded):
  import terminal_mode, terminal/ansi_parser

proc enumPopupRows(
    e: Editor, window: EditorWindow, isBottomWindow: bool, screenHeight: int
): int =
  ## How many values the enum popup of a Config window shows.
  const BorderSize = 2
  let
    configState = window.modeState.config
    listHeight = window.viewport.height - e.steadyReservedLines(isBottomWindow)
    selectedRow = configState.selectedIndex - window.viewport.topLine
    # The rows of the larger side of the selected item.
    room = max(selectedRow, listHeight - selectedRow - 1) - BorderSize
    count = configState.getEnumPopupInfo().options.len
    wanted = e.config.configMenuLimits.maxHeight.orElse(cellSize(count))
  min(count, menuRows(wanted, screenHeight, room))

proc fitEnumPopup*(
    e: Editor, window: EditorWindow, isBottomWindow: bool, screenHeight: int
) =
  ## Set how many values the enum popup of a Config window shows and scroll it
  ## to its selection. Run each frame before the draw, after the window's own
  ## scroll.
  let configState = window.modeState.config
  if configState.isEnumPopupOpen:
    let (options, selected) = configState.getEnumPopupInfo()
    configState.enumPopupRows = e.enumPopupRows(window, isBottomWindow, screenHeight)
    configState.enumPopupScroll = menuScroll(
      configState.enumPopupScroll, selected, configState.enumPopupRows, options.len
    )

proc renderConfig*(
    e: Editor,
    buffer: var Buffer,
    window: EditorWindow,
    isBottomWindow: bool,
    isActiveWindow: bool,
) =
  ## Render the configuration mode view within a window's viewport
  if window.modeState.kind != mskConfig:
    return

  # Steady value: a transiently grown command-line area overdraws the view,
  # exactly like multi-line status messages do.
  let reservedBottom = e.steadyReservedLines(isBottomWindow)

  let
    configState = window.modeState.config
    listStartY = window.viewport.y
    listEndY = window.viewport.y + window.viewport.height - reservedBottom
    width = window.viewport.width
    startX = window.viewport.x

  # Calculate max name width for alignment
  let maxNameWidth = calcMaxNameWidth(configState.items, width)

  # Render config entries
  # (viewport.topLine is clamped to keep configState.selectedIndex visible in
  # advanceLayoutForFrame, so we can render straight from it.)
  var screenY = listStartY
  let isEditMode = configState.isEditing()
  let editInfo = configState.getEditInfo()

  # Cursor column, measured off the line drawn below. -1 while no row is edited.
  var editCursorX = -1

  # Effective search query: live text 'incsearch' shows at this window's search
  # prompt, otherwise the committed query. Display is gated by the same global
  # hlsearch/hlsearchTempDisabled flags as buffer search, so a highlight
  # clear (double-Escape, :noh) in any window/mode hides Config matches too.
  let
    typedQuery = if isActiveWindow: e.state.incrementalSearchLine else: ""
    searchQuery =
      if not e.state.input.search.hlsearch:
        ""
      elif typedQuery.len > 0:
        typedQuery
      elif e.state.input.search.hlsearchTempDisabled:
        ""
      else:
        configState.searchQuery

  for i in window.viewport.topLine ..< configState.items.len:
    if screenY >= listEndY:
      break

    let
      item = configState.items[i]
      isSelected = i == configState.selectedIndex
      # `editMode` is only set by `startEdit`, so the edited row is the selected one.
      isBeingEdited = isSelected and isEditMode

    # Build display line
    var displayLine: string
    if isBeingEdited:
      # Scroll the edit buffer horizontally to keep the cursor in the pane.
      let
        prefix = itemNamePrefix(item, maxNameWidth)
        prefixWidth = charDisplayWidth(prefix)
        valueWidth = max(1, width - prefixWidth)
        cursorWidth = editInfo.buffer.displayWidthUpTo(editInfo.cursor)
        # Scrolling by character position can skip more width than asked for.
        (scrollChar, scrollWidth) =
          editInfo.buffer.charStartAtWidth(max(0, cursorWidth - (valueWidth - 1)))
      displayLine = prefix & editInfo.buffer.charSubStr(scrollChar)
      # Clamped to the pane since the line is truncated below.
      editCursorX =
        startX + min(prefixWidth + cursorWidth - scrollWidth, max(0, width - 1))
    else:
      displayLine = formatItemForDisplay(item, configState.config, maxNameWidth)

    # Truncate in display columns (width <= 0 safe). No ellipsis while editing:
    # those columns are live text the cursor can sit on.
    if charDisplayWidth(displayLine) > width:
      displayLine =
        displayLine.truncateToWidthWithSuffix(width, if isBeingEdited: "" else: "...")
    # Pad off the drawn width: truncation stops a column short when a wide
    # character straddles the cut.
    let drawnWidth = charDisplayWidth(displayLine)
    if drawnWidth < width:
      displayLine = displayLine & ' '.repeat(width - drawnWidth)

    # Apply style (use theme background color to match clearBuffer)
    let style =
      if isBeingEdited:
        # Edit mode style - yellow background
        getThemeStyle(EditorColorPairIndex.configModeEditMode)
      elif isSelected:
        getThemeStyle(EditorColorPairIndex.viewerSelectedLine)
      elif item.kind == cvkSection:
        getThemeStyle(EditorColorPairIndex.configModeSection, {StyleModifier.Bold})
      else:
        normalStyle()

    discard buffer.setCharString(startX, screenY, displayLine, style)

    # Overlay the search highlight on just the matched characters (like buffer
    # search), instead of repainting the whole line. Skip while editing — the
    # edit style owns that line.
    if searchQuery.len > 0 and not isBeingEdited:
      let
        hlStyle = searchHighlightStyle().shownOver(style.bg)
        lineLower = displayLine.toLowerAscii
        queryLower = searchQuery.toLowerAscii
      var searchPos = 0
      while true:
        let idx = lineLower.find(queryLower, searchPos)
        if idx < 0:
          break
        let charIdx = displayLine.byteToCharPos(idx)
        let screenX = startX + displayLine.displayWidthUpTo(charIdx)
        discard buffer.setCharString(
          screenX, screenY, displayLine[idx ..< idx + queryLower.len], hlStyle
        )
        searchPos = idx + queryLower.len

    # Highlight the hex value with its actual color, the same way normal mode
    # renders inline color codes (color as background, contrasting foreground).
    # Skipped while editing and for "termDefault" (no concrete color).
    if item.kind == cvkColor and not isBeingEdited:
      let colorValue = item.colorValue
      let parsed = parseThemeColor(colorValue)
      if parsed.isOk and not parsed.get.isTermDefaultColor:
        # Column from the drawn width, not byte len, so a multibyte displayName
        # can't shift the highlight.
        let
          valueWidth = charDisplayWidth(colorValue)
          valueX = startX + charDisplayWidth(itemNamePrefix(item, maxNameWidth))
        if valueX + valueWidth <= startX + width:
          discard buffer.setCharString(
            valueX, screenY, colorValue, colorCodeStyle(parsed.get)
          )

    inc screenY

  # Clear remaining lines (when sections are collapsed)
  let emptyLine = ' '.repeat(max(0, width))
  while screenY < listEndY:
    buffer.setString(startX, screenY, emptyLine, normalStyle())
    inc screenY

  # Render enum popup if open
  let isEnumPopupOpen = configState.isEnumPopupOpen()
  if isEnumPopupOpen:
    let enumInfo = configState.getEnumPopupInfo()
    if enumInfo.options.len > 0:
      # Calculate popup dimensions
      const BorderSize = 2
      var optionWidth = 0
      for opt in enumInfo.options:
        optionWidth = max(optionWidth, opt.charDisplayWidth)
      let
        selectedY = listStartY + (configState.selectedIndex - window.viewport.topLine)
        roomWidth = max(1, width - BorderSize)
        widthLimits = menuWidthLimits(
          e.config.configMenuLimits,
          MenuWidthLimits(min: 1, max: roomWidth),
          buffer.area.width,
          BorderSize,
        )
        contentWidth =
          min(roomWidth, clamp(optionWidth + 2, widthLimits.min, widthLimits.max))
        popupWidth = contentWidth + BorderSize
        optionCount = enumInfo.options.len
        shownOptions = configState.enumPopupRows
        firstOption = configState.enumPopupScroll
        popupHeight = shownOptions + BorderSize

      # Calculate popup position (near the value display position)
      let selectedItem = configState.getSelectedItem()
      var valueX = maxNameWidth + 5 # indent + name + " : "
      if selectedItem.isSome:
        valueX =
          selectedItem.get.depth * 2 + maxNameWidth - selectedItem.get.depth * 2 + 3

      var popupX = valueX
      var popupY = selectedY + 1
      # Adjust if popup goes off screen
      if popupX + popupWidth > width:
        popupX = max(0, width - popupWidth)
      if popupY + popupHeight > listEndY:
        popupY = max(listStartY, selectedY - popupHeight)
      if popupX < 0:
        popupX = 0

      let
        borderStyle =
          getThemeStyle(EditorColorPairIndex.configModePopupBg).withoutItalic
        popupNormalStyle = getThemeStyle(EditorColorPairIndex.configModePopupBg)
        selectedStyle = getThemeStyle(
          EditorColorPairIndex.configModePopupSelected, {StyleModifier.Bold}
        )

      # Draw top border, its corner telling of options scrolled off
      let topBorder =
        "┌" & "─".repeat(contentWidth) & (if firstOption > 0: "▲" else: "┐")
      buffer.setString(startX + popupX, popupY, topBorder, borderStyle)

      # Draw options
      for i in 0 ..< shownOptions:
        let
          y = popupY + 1 + i
          isSelected = firstOption + i == enumInfo.selectedIndex
          opt = enumInfo.options[firstOption + i].truncateToWidthWithSuffix(
            contentWidth - 2, "…"
          )
          style = if isSelected: selectedStyle else: popupNormalStyle
          content =
            " " & opt & " ".repeat(max(0, contentWidth - 1 - opt.charDisplayWidth))
        # Draw the side borders separately with the border style so the frame
        # stays consistent even on the highlighted (selected) row.
        buffer.setString(startX + popupX, y, "│", borderStyle)
        buffer.setString(startX + popupX + 1, y, content, style)
        buffer.setString(startX + popupX + popupWidth - 1, y, "│", borderStyle)

      # Draw bottom border
      let bottomBorder =
        "└" & "─".repeat(contentWidth) &
        (if firstOption + shownOptions < optionCount: "▼" else: "┘")
      buffer.setString(
        startX + popupX, popupY + popupHeight - 1, bottomBorder, borderStyle
      )

  # Set cursor position and visibility - only visible in edit mode.
  # Note: Config positions its own screen cursor here, inline with its
  # specialized draw, rather than in advanceLayoutForFrame. This is an idempotent
  # draw-side exception. The screen-cursor write is gated on no overlay/temp
  # message being active, since those own the cursor and are placed earlier in
  # advanceLayoutForFrame (preserving the former draw-order precedence). Only the
  # active window may write the global cursor state.
  if isActiveWindow:
    if isEditMode and editCursorX >= 0:
      if not e.state.hasOverlay and e.state.ui.tempMessages.len == 0:
        e.state.screenCursor.x = editCursorX
        e.state.screenCursor.y =
          listStartY + (configState.selectedIndex - window.viewport.topLine)
      e.state.cursorVisible = true
    else:
      # Not editing, or the edited row is outside the drawn range. An active
      # overlay (command/search) owns the cursor instead.
      e.state.cursorVisible = e.state.hasOverlay

when not defined(moe.embedded):
  proc placeTerminalCursor*(e: Editor, window: EditorWindow, isBottomWindow: bool) =
    ## Put the screen cursor where the grid of the active Terminal window has
    ## it, unless an overlay or a temp message owns it, and show or hide it as
    ## the grid does.
    if window.modeState.kind != mskTerminal:
      return
    let
      grid = window.modeState.terminal.grid
      # Same bounds as `renderTerminal` draws the grid in.
      maxRows = e.terminalContentRows(window, isBottomWindow)
      maxCols = window.viewport.width
    if grid.cursorVisible and grid.cursorRow < maxRows and grid.cursorCol < maxCols:
      if not e.state.hasOverlay and e.state.ui.tempMessages.len == 0:
        e.state.screenCursor.x = window.viewport.x + grid.cursorCol
        e.state.screenCursor.y = window.viewport.y + grid.cursorRow
      e.state.cursorVisible = true
    else:
      e.state.cursorVisible = false

  proc renderTerminal*(
      e: Editor, buffer: var Buffer, window: EditorWindow, isBottomWindow: bool
  ) =
    ## Render the terminal emulator grid within a window's viewport. The screen
    ## cursor comes from `placeTerminalCursor`.
    if window.modeState.kind != mskTerminal:
      return

    let
      termState = window.modeState.terminal
      grid = termState.grid
      startX = window.viewport.x
      startY = window.viewport.y
      # Same formula as the PTY sizing in calculateTerminalAreaDimensions, so
      # the rendered grid and the PTY size cannot diverge.
      maxRows = e.terminalContentRows(window, isBottomWindow)
      maxCols = window.viewport.width

    # Render live terminal grid directly to celina buffer
    let normal = normalStyle()
    for row in 0 ..< min(grid.rows, maxRows):
      for col in 0 ..< min(grid.cols, maxCols):
        let cell = grid.cells[row][col]
        if cell.widePadding:
          continue # celina's setString handles wide char's second column
        let style = terminalCellToStyle(cell).withDefaultColors(normal)
        let ch = if cell.ch.len > 0: cell.ch else: " "
        buffer.setString(startX + col, startY + row, ch, style)
      # Clear remaining columns if grid is narrower than viewport
      if grid.cols < maxCols:
        let emptyStr = " ".repeat(maxCols - grid.cols)
        buffer.setString(startX + grid.cols, startY + row, emptyStr, normal)

    # Clear remaining rows
    if grid.rows < maxRows:
      let emptyLine = " ".repeat(maxCols)
      for row in grid.rows ..< maxRows:
        buffer.setString(startX, startY + row, emptyLine, normal)
