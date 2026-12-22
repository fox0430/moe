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
## the active window, as `:b N`. With more than one tab page, their numbers are
## at the right end, as bufferline.nvim's; a click goes to that one, as `Ngt`.

import std/[options, strutils]

import celina_backend as celina

import
  types/[editor_types, window_manager_types],
  buffer/core,
  color,
  unicode_utils,
  render_utils,
  editor_window,
  editor_window_state,
  editor_window_tab

const MinCutTabWidth = 9
  ## The fewest cells a tab is cut to for the markers beside it: a letter, wide
  ## or not, with the leading blank, "..." and "[+]".

type TabLineLayout* = object
  ## Where the tabs that fit go, by `tabLineLayout`. Positions are cells from
  ## the start of the line.
  first*, last*: int ## The tabs shown, `first .. last`; none when `last < first`.
  xs*: seq[int] ## Where each tab shown starts.
  widths*: seq[int] ## The cells each tab shown takes, fewer than its own if cut.
  leftHidden*, rightHidden*: int
    ## How many tabs each end hides, as its marker says; 0 when it draws none.
  rightMarkerX*: int ## Where the right marker starts, just past the last tab.

proc getTabStyle(): Style =
  ## Get the tab style from theme
  getThemeStyle(EditorColorPairIndex.tab, {StyleModifier.Bold})

proc getCurrentTabStyle(): Style =
  ## Get the current (active) tab style from theme
  getThemeStyle(EditorColorPairIndex.currentTab)

proc buildTabText(buf: TextBuffer, width = int.high): string =
  ## Build the display text for a single tab, its name cut with "..." to fit
  ## `width` cells. The modified mark stays, or the buffer would look saved.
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

  let text = sanitizeForDisplay(" " & name & modMark)
  result = text & " "
  if displayWidth(result) > width:
    if displayWidth(text) <= width:
      # Only the trailing blank does not fit.
      return text
    let suffix = "..." & modMark
    result =
      if suffix.len <= width:
        truncateToWidth(" " & name, width - suffix.len) & suffix
      elif modMark.len > 0:
        truncateToWidth(modMark, width)
      else:
        truncateToWidth(suffix, width)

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
  ## until the rest fits beside markers counting what each end hides. A center
  ## too wide is cut to fit beside them. When they leave it fewer than
  ## `MinCutTabWidth` cells, it is shown alone without them, cut to the line.
  ## With no center (-1), the tabs fill from the left.
  result = TabLineLayout(first: 0, last: -1)
  if width <= 0:
    return
  var centerWidth =
    if center >= 0:
      min(widths[center], width)
    else:
      0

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
      # The center alone, cut for the markers if enough of it stays: a
      # neighbor kept here would hide the others with no count.
      lo = max(center, 0)
      hi = center + 1
      let room = width - leftMarker(lo).len - rightMarker(widths.len - hi).len
      if center >= 0 and room >= MinCutTabWidth:
        centerWidth = room
        result.leftHidden = lo
        result.rightHidden = widths.len - hi
      break
    if not beforeEmpty and (afterEmpty or before >= after):
      before -= widths[lo]
      inc lo
    else:
      dec hi
      after -= widths[hi]

  var x = leftMarker(result.leftHidden).len
  for i in lo ..< hi:
    let shown =
      if i == center:
        centerWidth
      else:
        widths[i]
    result.xs.add x
    result.widths.add shown
    x += shown
  result.first = lo
  result.last = hi - 1
  result.rightMarkerX = x

proc tabWidths(texts: seq[string]): seq[int] =
  ## The cells each of `texts` takes.
  for text in texts:
    result.add displayWidth(text)

proc tabTexts(
    buffers: seq[TextBuffer], center: Option[BufferId]
): tuple[texts: seq[string], center: int] =
  ## The text of each tab, and the index of `center` among them, or -1.
  result.center = -1
  for i, buf in buffers:
    result.texts.add buildTabText(buf)
    if center == some(buf.id):
      result.center = i

proc drawTabs(
    texts: seq[string],
    current: int,
    layout: TabLineLayout,
    displayBuffer: var Buffer,
    y, x: int,
) =
  ## Draw the tabs and markers of `layout` from `x`, `current` as the current
  ## one. `texts` are already cut to the widths of `layout`.
  let
    tabStyle = getTabStyle()
    currentTabStyle = getCurrentTabStyle()
  if layout.leftHidden > 0:
    displayBuffer.setString(x, y, leftMarker(layout.leftHidden), tabStyle)
  for i in layout.first .. layout.last:
    let
      style = if i == current: currentTabStyle else: tabStyle
      shown = layout.widths[i - layout.first]
      # Padded, as a cut before a wide character leaves a cell.
      text = texts[i] & " ".repeat(max(0, shown - displayWidth(texts[i])))
    displayBuffer.setString(x + layout.xs[i - layout.first], y, text, style)
  if layout.rightHidden > 0:
    displayBuffer.setString(
      x + layout.rightMarkerX, y, rightMarker(layout.rightHidden), tabStyle
    )

func tabAt(layout: TabLineLayout, column: int): int =
  ## The index of the tab `layout` has on `column`, or -1.
  for i in layout.first .. layout.last:
    let tabX = layout.xs[i - layout.first]
    if column >= tabX and column < tabX + layout.widths[i - layout.first]:
      return i
  -1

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
  var (texts, centerIndex) = tabTexts(buffers, center)
  let layout = tabLineLayout(texts.tabWidths, centerIndex, width)
  if centerIndex in layout.first .. layout.last:
    # The only one a layout cuts.
    texts[centerIndex] =
      buildTabText(buffers[centerIndex], layout.widths[centerIndex - layout.first])
  var currentIndex = -1
  for i, buf in buffers:
    if current == some(buf.id):
      currentIndex = i
  displayBuffer.setString(x, y, " ".repeat(max(0, width)), getTabStyle())
  texts.drawTabs(currentIndex, layout, displayBuffer, y, x)

proc hitTestTabLine*(
    buffers: seq[TextBuffer], center: Option[BufferId], x, width, mouseX: int
): int =
  ## The index in `buffers` of the tab `drawTabLine` draws on column `mouseX`,
  ## or -1 for a marker or the empty rest of the line.
  let (texts, centerIndex) = tabTexts(buffers, center)
  tabLineLayout(texts.tabWidths, centerIndex, width).tabAt(mouseX - x)

type TabPageNumbers = object ## The tab page numbers at the right end of the line.
  texts*: seq[string]
  layout*: TabLineLayout
  x*: int ## Where they start.
  buffersWidth*: int
    ## The cells before them for the buffers, less a blank one between, or the
    ## current tab and number would read as one.

proc tabPageNumbers(count, current, width: int): TabPageNumbers =
  ## The numbers of `count` tab pages on a line of `width` cells, none for only
  ## one. They take at most half of the line, `current` staying in view, so
  ## the buffers keep the rest; more only for `current` and the markers beside
  ## it, as it alone would read as the only one. None when those do not fit.
  result = TabPageNumbers(
    layout: TabLineLayout(first: 0, last: -1), x: width, buffersWidth: width
  )
  if count < 2:
    return
  for i in 1 .. count:
    result.texts.add " " & $i & " "
  let
    widths = result.texts.tabWidths
    needed =
      leftMarker(current).len + widths[current] + rightMarker(count - current - 1).len
  if needed > width:
    return
  result.layout = tabLineLayout(widths, current, max(width div 2, needed))
  result.x =
    width - result.layout.rightMarkerX - rightMarker(result.layout.rightHidden).len
  result.buffersWidth = max(0, result.x - 1)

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

proc tabPageNumbers(e: Editor): TabPageNumbers =
  tabPageNumbers(e.tabPages.len, e.tabPageIndex, e.windowManager.area.width)

proc renderTabLine*(e: Editor, displayBuffer: var Buffer) =
  ## Draw the tab line above the windows, across their width, when shown.
  if not e.shownTabLine:
    return
  let numbers = e.tabPageNumbers
  drawTabLine(
    e.listedBuffers, e.tabLineCurrent, e.tabLineCenter, displayBuffer, 0, 0,
    numbers.buffersWidth,
  )
  displayBuffer.setString(
    numbers.buffersWidth, 0, " ".repeat(numbers.x - numbers.buffersWidth), getTabStyle()
  )
  numbers.texts.drawTabs(e.tabPageIndex, numbers.layout, displayBuffer, 0, numbers.x)

func onTabLine(e: Editor, row: int): bool =
  e.shownTabLine and row >= 0 and row < TabLineHeight

proc tabLineTabAt*(e: Editor, row, column: int): Option[BufferId] =
  ## The buffer whose tab the tab line draws on this screen cell, if any.
  if not e.onTabLine(row):
    return none(BufferId)
  let
    tabs = e.listedBuffers
    index =
      hitTestTabLine(tabs, e.tabLineCenter, 0, e.tabPageNumbers.buffersWidth, column)
  if index < 0:
    none(BufferId)
  else:
    some(tabs[index].id)

proc tabLinePageAt*(e: Editor, row, column: int): Option[EditorWindowManager] =
  ## The tab page whose number the tab line draws on this screen cell, if any.
  if not e.onTabLine(row):
    return none(EditorWindowManager)
  let
    numbers = e.tabPageNumbers
    index = numbers.layout.tabAt(column - numbers.x)
  if index < 0:
    none(EditorWindowManager)
  else:
    some(e.tabPages[index])
