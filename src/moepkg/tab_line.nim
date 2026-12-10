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

## The tab line: one row above every window listing every buffer by buffer
## number, as Vim's tabline and bufferline.nvim. A click shows the buffer in
## the active window, as `:b N`.

import std/[options, strutils]

import celina_backend as celina

import
  types/editor_types,
  buffer/core,
  color,
  unicode_utils,
  render_utils,
  editor_window,
  editor_window_state,
  editor_window_tab

type TabLineLayout* = object
  ## Where the tabs that fit go, by `tabLineLayout`. Positions are cells from
  ## the start of the line.
  first*, last*: int ## The tabs shown, `first .. last`; none when `last < first`.
  xs*: seq[int] ## Where each tab shown starts.
  leftHidden*, rightHidden*: int
    ## How many tabs each end hides, as its marker says; 0 when it draws none.
  rightMarkerX*: int ## Where the right marker starts, just past the last tab.

proc getTabStyle(): Style =
  ## Get the tab style from theme
  getThemeStyle(EditorColorPairIndex.tab, {StyleModifier.Bold})

proc getCurrentTabStyle(): Style =
  ## Get the current (active) tab style from theme
  getThemeStyle(EditorColorPairIndex.currentTab)

proc buildTabText(buf: TextBuffer): string =
  ## Build the display text for a single tab
  ## Format: " filename[+] " where [+] indicates modified.
  ## Buffers with `displayName` set (e.g. Terminal) use that label instead
  ## of the filename, and never show the modified mark.

  let
    name = sanitizeForDisplay(buf.canonicalLabel(baseNameOnly = true))
    modMark =
      if buf.displayName.isSome:
        ""
      elif buf.isModified:
        "[+]"
      else:
        ""

  return sanitizeForDisplay(" " & name & modMark & " ")

func leftMarker(hidden: int): string =
  ## What the left end draws for `hidden` tabs past it.
  if hidden > 0:
    "<" & $hidden & " "
  else:
    ""

func rightMarker(hidden: int): string =
  ## What the right end draws for `hidden` tabs past it.
  if hidden > 0:
    " " & $hidden & ">"
  else:
    ""

func tabLineLayout*(widths: openArray[int], center, width: int): TabLineLayout =
  ## Which tabs of `widths` fit in `width` cells, as bufferline.nvim truncates:
  ## the `center` one stays, and the longer side of it loses its outermost tab
  ## until the rest fits beside markers counting what each end hides. Nothing
  ## fits when the center alone does not. When the markers leave no room for
  ## the center, it is shown alone without them. With no center (-1), the tabs
  ## fill from the left.
  result = TabLineLayout(first: 0, last: -1)
  let centerWidth =
    if center >= 0:
      widths[center]
    else:
      0
  if centerWidth > width:
    return

  var
    lo = 0 # The tabs `lo ..< hi` stay.
    hi = widths.len
    before = 0
    after = 0
  for i, w in widths:
    if i < center:
      before += w
    elif i > center:
      after += w
  while true:
    if before + centerWidth + after + leftMarker(lo).len +
        rightMarker(widths.len - hi).len <= width:
      result.leftHidden = lo
      result.rightHidden = widths.len - hi
      break
    let
      beforeEmpty = lo >= max(center, 0)
      afterEmpty = hi <= center + 1
    if beforeEmpty and afterEmpty:
      # Only the center fits, and no marker beside it: a neighbor kept here
      # would hide the others with no count.
      lo = max(center, 0)
      hi = center + 1
      break
    if not beforeEmpty and (afterEmpty or before >= after):
      before -= widths[lo]
      inc lo
    else:
      dec hi
      after -= widths[hi]

  var x = leftMarker(result.leftHidden).len
  for i in lo ..< hi:
    result.xs.add x
    x += widths[i]
  result.first = lo
  result.last = hi - 1
  result.rightMarkerX = x

proc tabWidths(texts: seq[string]): seq[int] =
  ## The cells each of `texts` takes.
  for text in texts:
    result.add displayWidth(text)

proc drawTabLine*(
    buffers: seq[TextBuffer],
    current, center: Option[BufferId],
    displayBuffer: var Buffer,
    y, x, width: int,
) =
  ## Draw `buffers` as tabs on row `y`, from `x` for `width` cells, laid out
  ## around `center` (`tabLineLayout`). `current` is drawn as the current tab;
  ## none while the active window shows no tab (a viewer's listing), as Vim
  ## marks no listed buffer current over an unlisted one.
  var texts: seq[string]
  var centerIndex = -1
  for i, buf in buffers:
    texts.add buildTabText(buf)
    if center == some(buf.id):
      centerIndex = i
  let
    layout = tabLineLayout(texts.tabWidths, centerIndex, width)
    tabStyle = getTabStyle()
    currentTabStyle = getCurrentTabStyle()

  displayBuffer.setString(x, y, " ".repeat(max(0, width)), tabStyle)
  if layout.leftHidden > 0:
    displayBuffer.setString(x, y, leftMarker(layout.leftHidden), tabStyle)
  for i in layout.first .. layout.last:
    let style = if current == some(buffers[i].id): currentTabStyle else: tabStyle
    displayBuffer.setString(x + layout.xs[i - layout.first], y, texts[i], style)
  if layout.rightHidden > 0:
    displayBuffer.setString(
      x + layout.rightMarkerX, y, rightMarker(layout.rightHidden), tabStyle
    )

proc hitTestTabLine*(
    buffers: seq[TextBuffer], center: Option[BufferId], x, width, mouseX: int
): int =
  ## The index in `buffers` of the tab `drawTabLine` draws on column `mouseX`,
  ## or -1 for a marker or the empty rest of the line.
  var texts: seq[string]
  var centerIndex = -1
  for i, buf in buffers:
    texts.add buildTabText(buf)
    if center == some(buf.id):
      centerIndex = i
  let
    widths = texts.tabWidths
    layout = tabLineLayout(widths, centerIndex, width)
  for i in layout.first .. layout.last:
    let tabX = x + layout.xs[i - layout.first]
    if mouseX >= tabX and mouseX < tabX + widths[i]:
      return i
  -1

proc tabLineCenter(e: Editor): Option[BufferId] =
  ## The tab the line keeps in view: the active window's, a viewer's or not,
  ## so opening help does not scroll the line; from the FileTree sidebar that
  ## of the window it serves.
  var win = e.activeWindow
  if win.isSidebar:
    let target = e.sidebarTarget()
    if target < 0:
      return none(BufferId)
    win = e.windowManager.windows[target]
  some(win.tabBufferId)

proc tabLineCurrent(e: Editor): Option[BufferId] =
  ## The tab drawn as current: the active window's, while it shows it. Not
  ## another window's, as bufferline.nvim marks only the current buffer.
  let win = e.activeWindow
  if e.isShowingTab(win, win.tabBufferId):
    some(win.tabBufferId)
  else:
    none(BufferId)

func shownTabLine(e: Editor): bool =
  ## Whether the tab line is on and the windows leave it its row above them:
  ## the row drawn and clicked, in the cells the windows use.
  e.showTabLine and e.windowManager.area.top >= TabLineHeight

proc renderTabLine*(e: Editor, displayBuffer: var Buffer) =
  ## Draw the tab line above the windows, across their width, when shown.
  if not e.shownTabLine:
    return
  drawTabLine(
    e.listedBuffers, e.tabLineCurrent, e.tabLineCenter, displayBuffer, 0, 0,
    e.windowManager.area.width,
  )

proc tabLineTabAt*(e: Editor, row, column: int): Option[BufferId] =
  ## The buffer whose tab the tab line draws on this screen cell, if any.
  if not e.shownTabLine or row < 0 or row >= TabLineHeight:
    return none(BufferId)
  let
    tabs = e.listedBuffers
    index = hitTestTabLine(tabs, e.tabLineCenter, 0, e.windowManager.area.width, column)
  if index < 0:
    none(BufferId)
  else:
    some(tabs[index].id)
