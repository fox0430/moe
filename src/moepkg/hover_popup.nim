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

## LSP Hover Popup display
##
## This module provides hover popup functionality for Normal mode.
## It displays hover information in a scrollable popup window
## when triggered by the K keybinding.

import std/[strutils, unicode]

import celina_backend as celina

import popup_render, unicode_utils, color
import types/popup_size

import types/hover_popup_types
export hover_popup_types

type HoverPopupPosition* = object
  x*, y*: int
  width*, height*: int

const
  DefaultMaxVisibleLines* = 10
  MinPopupWidth* = 20
  PopupPadding* = 2

proc newHoverPopupManager*(): HoverPopupManager =
  ## Create a new hover popup manager
  HoverPopupManager(
    state: hpsIdle,
    display: HoverPopupDisplay(
      lines: @[],
      scrollOffset: 0,
      horizontalOffset: 0,
      maxVisibleLines: DefaultMaxVisibleLines,
      maxVisibleWidth: 0,
      cachedMaxLineWidth: 0,
    ),
    triggerLine: 0,
    triggerCol: 0,
  )

proc isActive*(mgr: HoverPopupManager): bool =
  ## Check if hover popup is active
  mgr.state == hpsActive

proc setLines(display: var HoverPopupDisplay, lines: seq[string]) =
  display.lines = lines
  display.cachedMaxLineWidth = 0
  for line in lines:
    display.cachedMaxLineWidth = max(display.cachedMaxLineWidth, line.displayWidth)

proc show*(mgr: HoverPopupManager, hoverText: string, line, col: int) =
  ## Show hover popup with the given text
  if hoverText.len == 0:
    mgr.state = hpsIdle
    return

  mgr.display.text = hoverText.splitLines()
  mgr.display.setLines(mgr.display.text)
  mgr.display.scrollOffset = 0
  mgr.display.horizontalOffset = 0
  mgr.triggerLine = line
  mgr.triggerCol = col
  mgr.isAutoHover = false
  mgr.state = hpsActive

proc hide*(mgr: HoverPopupManager) =
  ## Hide hover popup
  mgr.state = hpsIdle
  mgr.display.text = @[]
  mgr.display.lines = @[]
  mgr.display.scrollOffset = 0
  mgr.display.horizontalOffset = 0
  mgr.display.cachedMaxLineWidth = 0

proc scrollDown*(mgr: HoverPopupManager) =
  ## Scroll popup content down (show more lines below)
  if mgr.state != hpsActive:
    return

  let maxOffset = max(0, mgr.display.lines.len - mgr.display.maxVisibleLines)
  if mgr.display.scrollOffset < maxOffset:
    inc mgr.display.scrollOffset

proc scrollUp*(mgr: HoverPopupManager) =
  ## Scroll popup content up (show more lines above)
  if mgr.state != hpsActive:
    return

  if mgr.display.scrollOffset > 0:
    dec mgr.display.scrollOffset

proc visibleLineCount*(mgr: HoverPopupManager): int =
  ## Get the number of visible lines in the popup
  min(mgr.display.lines.len, mgr.display.maxVisibleLines)

proc canScrollDown*(mgr: HoverPopupManager): bool =
  ## Check if popup can scroll down
  mgr.display.scrollOffset < max(0, mgr.display.lines.len - mgr.display.maxVisibleLines)

proc canScrollUp*(mgr: HoverPopupManager): bool =
  ## Check if popup can scroll up
  mgr.display.scrollOffset > 0

proc maxLineWidth*(mgr: HoverPopupManager): int =
  ## Get the maximum line width in the content (cached)
  mgr.display.cachedMaxLineWidth

proc scrollRight*(mgr: HoverPopupManager, amount: int = 4) =
  ## Scroll popup content right (show more content to the right)
  if mgr.state != hpsActive:
    return

  let maxOffset = max(0, mgr.maxLineWidth() - mgr.display.maxVisibleWidth)
  mgr.display.horizontalOffset = min(mgr.display.horizontalOffset + amount, maxOffset)

proc scrollLeft*(mgr: HoverPopupManager, amount: int = 4) =
  ## Scroll popup content left (show more content to the left)
  if mgr.state != hpsActive:
    return

  mgr.display.horizontalOffset = max(0, mgr.display.horizontalOffset - amount)

proc canScrollRight*(mgr: HoverPopupManager): bool =
  ## Check if popup can scroll right
  mgr.display.horizontalOffset < max(
    0, mgr.maxLineWidth() - mgr.display.maxVisibleWidth
  )

proc canScrollLeft*(mgr: HoverPopupManager): bool =
  ## Check if popup can scroll left
  mgr.display.horizontalOffset > 0

# Popup rendering

# Styles are derived from the current theme on each call so that theme changes
# (and the theme being loaded after this module is initialized) are reflected.
proc hoverPopupNormalStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindow)

proc hoverPopupBorderStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindowBorder)

proc hoverPopupScrollIndicatorStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindowScrollBar)

proc fitHoverPopup*(
    mgr: HoverPopupManager,
    cursorY: int,
    termWidth, termHeight: int,
    bottomReserve: int = 2,
    limits: PopupLimits = PopupLimits(),
) =
  ## Size the popup's visible area for the screen: the lines it shows and its
  ## content width. Run each frame before the draw, which places the popup by
  ## this size; scrolling reads it too. The popup is as tall as it needs to
  ## be, or as tall as the room above or below the cursor line allows when it
  ## has to scroll, within `limits`. `bottomReserve` = rows at the bottom the
  ## popup must not cross. An auto hover wraps its text: its keys go to the
  ## editor, so it cannot scroll.

  # Content width from the widest line (CJK-aware).
  var maxLineLen = 0
  for line in mgr.display.text:
    maxLineLen = max(maxLineLen, line.displayWidth)

  let widthLimits = menuWidthLimits(
    limits,
    MenuWidthLimits(min: MinPopupWidth, max: termWidth - 2),
    termWidth,
    borderSize = 2,
  )
  let contentWidth = clamp(maxLineLen + PopupPadding, widthLimits.min, widthLimits.max)

  if mgr.isAutoHover:
    var rows: seq[string]
    for line in mgr.display.text:
      rows.add line.wrapLine(contentWidth)
    mgr.display.setLines(rows)

  let spaceAbove = cursorY
  let spaceBelow = max(0, termHeight - bottomReserve - cursorY - 1)

  # Determine optimal visible lines: maximize if scrolling would be needed
  let totalLines = mgr.display.lines.len
  var optimalVisibleLines: int

  if limits.maxHeight.isSet:
    let room = max(spaceAbove, spaceBelow) - 2 # -2 for border
    optimalVisibleLines = min(totalLines, menuRows(limits.maxHeight, termHeight, room))
  elif totalLines <= DefaultMaxVisibleLines:
    # No scrolling needed, use actual line count
    optimalVisibleLines = totalLines
  else:
    # Scrolling needed - maximize popup size
    # Use whichever space (above or below) can show more lines
    let maxAbove = spaceAbove - 2 # -2 for border
    let maxBelow = spaceBelow - 2 # -2 for border
    let maxAvailable = max(maxAbove, maxBelow)
    # Use as much space as possible, but cap at total lines
    optimalVisibleLines = min(totalLines, max(maxAvailable, DefaultMaxVisibleLines))

  mgr.display.maxVisibleLines = optimalVisibleLines
  mgr.display.maxVisibleWidth = contentWidth
  # A popup that grew leaves no blank rows or columns past the text.
  mgr.display.scrollOffset =
    clamp(mgr.display.scrollOffset, 0, max(0, totalLines - optimalVisibleLines))
  mgr.display.horizontalOffset =
    clamp(mgr.display.horizontalOffset, 0, max(0, mgr.maxLineWidth - contentWidth))

proc calculateHoverPopupPosition*(
    cursorX, cursorY: int,
    termWidth, termHeight: int,
    mgr: HoverPopupManager,
    bottomReserve: int = 2,
): HoverPopupPosition =
  ## Where the popup goes for the size `fitHoverPopup` gave it: above the
  ## cursor line if possible. Read-only.
  let rect = placeAboveCursor(
    cursorX,
    cursorY,
    mgr.display.maxVisibleWidth + 2, # +2 for border
    mgr.display.maxVisibleLines + 2,
    initScreen(termWidth, termHeight, bottomReserve),
  )
  HoverPopupPosition(x: rect.x, y: rect.y, width: rect.width, height: rect.height)

proc renderHoverPopup*(
    termBuffer: var Buffer,
    mgr: HoverPopupManager,
    pos: HoverPopupPosition,
    showBorder: bool = true,
) =
  ## Render hover popup to terminal buffer
  if mgr.display.lines.len == 0:
    return

  # Calculate content area (inside border)
  let contentX =
    if showBorder:
      pos.x + 1
    else:
      pos.x
  let contentY =
    if showBorder:
      pos.y + 1
    else:
      pos.y
  let contentWidth =
    if showBorder:
      pos.width - 2
    else:
      pos.width
  let contentHeight = mgr.visibleLineCount()

  # Top border
  if showBorder:
    if pos.y >= 0 and pos.y < termBuffer.area.height:
      if pos.x >= 0 and pos.x < termBuffer.area.width:
        termBuffer[pos.x, pos.y] = cell("┌", hoverPopupBorderStyle())
      for x in pos.x + 1 ..< min(pos.x + pos.width - 1, termBuffer.area.width):
        if x >= 0:
          termBuffer[x, pos.y] = cell("─", hoverPopupBorderStyle())
      if pos.x + pos.width - 1 >= 0 and pos.x + pos.width - 1 < termBuffer.area.width:
        # Show scroll up indicator if scrollable
        if mgr.canScrollUp():
          termBuffer[pos.x + pos.width - 1, pos.y] =
            cell("▲", hoverPopupScrollIndicatorStyle())
        else:
          termBuffer[pos.x + pos.width - 1, pos.y] =
            cell("┐", hoverPopupBorderStyle())

  # Content lines (always rendered; side borders drawn only when showBorder)
  for i in 0 ..< contentHeight:
    let lineY = contentY + i
    if lineY < 0 or lineY >= termBuffer.area.height:
      continue

    let lineIdx = mgr.display.scrollOffset + i
    let lineText =
      if lineIdx < mgr.display.lines.len:
        mgr.display.lines[lineIdx]
      else:
        ""

    # Left border - show horizontal scroll left indicator if scrollable
    if showBorder and pos.x >= 0 and pos.x < termBuffer.area.width:
      if i == contentHeight div 2 and mgr.canScrollLeft():
        termBuffer[pos.x, lineY] = cell("◀", hoverPopupScrollIndicatorStyle())
      else:
        termBuffer[pos.x, lineY] = cell("│", hoverPopupBorderStyle())

    # Content - with horizontal scroll offset
    var x = contentX
    var skipped = 0
    var skipping = mgr.display.horizontalOffset > 0
    for r in lineText.runes:
      # Skip the columns before the horizontal offset. A wide character across
      # it leaves its second column blank.
      if skipped < mgr.display.horizontalOffset:
        skipped += runeWidth(r)
        if skipped > mgr.display.horizontalOffset:
          if x >= 0 and x < min(contentX + contentWidth, termBuffer.area.width):
            termBuffer[x, lineY] = cell(" ", hoverPopupNormalStyle())
          inc x
        continue
      # A mark of the last skipped character would land left of the text.
      if skipping and runeWidth(r) == 0:
        continue
      skipping = false

      if x >= contentX + contentWidth or x >= termBuffer.area.width:
        break
      if x >= 0:
        x += setRuneCell(termBuffer, x, lineY, r, hoverPopupNormalStyle())
      else:
        x += runeWidth(r)

    # Fill remaining space with background
    while x < contentX + contentWidth and x < termBuffer.area.width:
      if x >= 0:
        termBuffer[x, lineY] = cell(" ", hoverPopupNormalStyle())
      inc x

    # Right border - show horizontal scroll right indicator if scrollable
    if showBorder and pos.x + pos.width - 1 >= 0 and
        pos.x + pos.width - 1 < termBuffer.area.width:
      if i == contentHeight div 2 and mgr.canScrollRight():
        termBuffer[pos.x + pos.width - 1, lineY] =
          cell("▶", hoverPopupScrollIndicatorStyle())
      else:
        termBuffer[pos.x + pos.width - 1, lineY] = cell("│", hoverPopupBorderStyle())

  # Bottom border
  if showBorder:
    let bottomY = contentY + contentHeight
    if bottomY >= 0 and bottomY < termBuffer.area.height:
      if pos.x >= 0 and pos.x < termBuffer.area.width:
        termBuffer[pos.x, bottomY] = cell("└", hoverPopupBorderStyle())
      for x in pos.x + 1 ..< min(pos.x + pos.width - 1, termBuffer.area.width):
        if x >= 0:
          termBuffer[x, bottomY] = cell("─", hoverPopupBorderStyle())
      if pos.x + pos.width - 1 >= 0 and pos.x + pos.width - 1 < termBuffer.area.width:
        # Show scroll down indicator if scrollable
        if mgr.canScrollDown():
          termBuffer[pos.x + pos.width - 1, bottomY] =
            cell("▼", hoverPopupScrollIndicatorStyle())
        else:
          termBuffer[pos.x + pos.width - 1, bottomY] =
            cell("┘", hoverPopupBorderStyle())
