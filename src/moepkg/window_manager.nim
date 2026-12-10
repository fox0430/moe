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

## Window management for split window functionality

import std/[options, algorithm, sequtils]

import pkg/results

import logger, modes, render_utils, types
import buffer/core

import types/window_manager_types
export window_manager_types

const
  WindowSeparatorWidth* = 1 ## Width of separator between vertically split windows
  WindowSeparatorHeight* = 1 ## Height of separator between horizontally split windows
  MinWindowWidth* = 1 ## Narrowest window a vertical split leaves, as Vim's 'winminwidth'
  NotEnoughRoom* = "E36: Not enough room"

proc newEditorWindowManager*(): EditorWindowManager =
  ## Create a new window manager
  EditorWindowManager(windows: @[], activeWindowIndex: 0)

proc activeBuffer*(wm: EditorWindowManager): Option[TextBuffer] =
  ## Get the buffer of the active window
  if wm.windows.len > 0 and wm.activeWindowIndex < wm.windows.len:
    return some(wm.windows[wm.activeWindowIndex].buffer)

proc deactivateAllWindows*(wm: EditorWindowManager) =
  ## Deactivate all windows
  for window in wm.windows.mitems:
    window.active = false

proc activateWindow*(wm: EditorWindowManager, index: int) =
  ## Activate a specific window by index and update activeWindowIndex
  if index >= 0 and index < wm.windows.len:
    if index != wm.activeWindowIndex and wm.activeWindowIndex < wm.windows.len:
      wm.previousWindow = wm.windows[wm.activeWindowIndex]
    wm.deactivateAllWindows()
    wm.windows[index].active = true
    wm.activeWindowIndex = index

proc prunePreviousWindow*(wm: EditorWindowManager) =
  ## Forget `previousWindow` when it no longer refers to a live window other
  ## than the active one.
  if wm.previousWindow == nil:
    return

  if wm.activeWindowIndex < wm.windows.len and
      wm.windows[wm.activeWindowIndex] == wm.previousWindow:
    wm.previousWindow = nil
    return

  for window in wm.windows:
    if window == wm.previousWindow:
      return

  wm.previousWindow = nil

proc switchToNextWindow*(wm: EditorWindowManager) =
  ## Switch to the next window (Ctrl-w w)
  if wm.windows.len <= 1:
    return

  let nextIndex = (wm.activeWindowIndex + 1) mod wm.windows.len
  wm.activateWindow(nextIndex)

proc switchToPrevWindow*(wm: EditorWindowManager) =
  ## Switch to the last accessed window (Ctrl-w p). Like Vim, this does nothing
  ## when there is no such window left, rather than falling back to a neighbour.
  if wm.windows.len <= 1 or wm.previousWindow == nil:
    return

  for i, window in wm.windows:
    if window == wm.previousWindow:
      wm.activateWindow(i)
      return

proc moveToWindowDirection*(wm: EditorWindowManager, direction: WindowDirection): bool =
  ## Move the focus to the nearest window in `direction` (Ctrl-w h/j/k/l).
  ## Returns true when the focus moved.
  if wm.windows.len <= 1 or wm.activeWindowIndex >= wm.windows.len:
    return false

  let
    activeWindow = wm.windows[wm.activeWindowIndex]
    active = activeWindow.viewport
    # Vim moves to the window holding the cursor on the perpendicular axis.
    # `screenCursor` is only set while rendering, so clamp it into the active
    # viewport to stay meaningful before the first frame.
    cursorY = clamp(activeWindow.screenCursor.y, active.y, active.y + active.height - 1)
    cursorX = clamp(activeWindow.screenCursor.x, active.x, active.x + active.width - 1)
  var
    bestIndex = -1
    bestDistance = 0
    bestOverlap = 0
    bestHasCursor = false

  for i in 0 ..< wm.windows.len:
    if i == wm.activeWindowIndex:
      continue

    let v = wm.windows[i].viewport
    var
      distance = -1
      overlap = 0

    case direction
    of wdLeft:
      if v.x + v.width <= active.x:
        distance = active.x - (v.x + v.width)
    of wdRight:
      if v.x >= active.x + active.width:
        distance = v.x - (active.x + active.width)
    of wdUp:
      if v.y + v.height <= active.y:
        distance = active.y - (v.y + v.height)
    of wdDown:
      if v.y >= active.y + active.height:
        distance = v.y - (active.y + active.height)

    if distance < 0:
      continue

    # Overlap on the perpendicular axis: the window must actually share an
    # edge with the active one, and among those prefer the largest overlap.
    overlap =
      case direction
      of wdLeft, wdRight:
        min(active.y + active.height, v.y + v.height) - max(active.y, v.y)
      of wdUp, wdDown:
        min(active.x + active.width, v.x + v.width) - max(active.x, v.x)

    if overlap <= 0:
      continue

    # Among equally near candidates prefer the one the cursor points into,
    # and only then the largest overlap.
    let hasCursor =
      case direction
      of wdLeft, wdRight:
        v.y <= cursorY and cursorY < v.y + v.height
      of wdUp, wdDown:
        v.x <= cursorX and cursorX < v.x + v.width

    let better =
      if bestIndex < 0 or distance < bestDistance:
        true
      elif distance > bestDistance:
        false
      elif hasCursor != bestHasCursor:
        hasCursor
      else:
        overlap > bestOverlap

    if better:
      bestIndex = i
      bestDistance = distance
      bestOverlap = overlap
      bestHasCursor = hasCursor

  if bestIndex < 0:
    return false

  wm.activateWindow(bestIndex)
  return true

proc groupWindowsByY*(wm: EditorWindowManager): seq[seq[int]] =
  ## Group windows by their Y coordinate (horizontal groups)
  var groups: seq[seq[int]] = @[]
  for i in 0 ..< wm.windows.len:
    var foundGroup = false
    for group in groups.mitems:
      if group.len > 0 and wm.windows[group[0]].viewport.y == wm.windows[i].viewport.y:
        group.add(i)
        foundGroup = true
        break
    if not foundGroup:
      groups.add(@[i])
  return groups

proc groupAdjacentWindowsHorizontally*(wm: EditorWindowManager): seq[seq[int]] =
  ## Group windows that are horizontally adjacent (same y and height, side by side)
  var groups: seq[seq[int]] = @[]
  for i in 0 ..< wm.windows.len:
    var foundGroup = false
    for group in groups.mitems:
      if group.len > 0:
        let
          groupFirst = wm.windows[group[0]]
          currentWin = wm.windows[i]
        if groupFirst.viewport.y == currentWin.viewport.y and
            groupFirst.viewport.height == currentWin.viewport.height:
          let
            lastIdx = group[^1]
            lastWin = wm.windows[lastIdx]
            lastEndX = lastWin.viewport.x + lastWin.viewport.width
          if abs(currentWin.viewport.x - lastEndX) <= 1:
            group.add(i)
            foundGroup = true
            break
    if not foundGroup:
      groups.add(@[i])
  return groups

proc groupAdjacentWindowsVertically*(wm: EditorWindowManager): seq[seq[int]] =
  ## Group windows that are vertically adjacent (same x and width, stacked)
  var groups: seq[seq[int]] = @[]
  for i in 0 ..< wm.windows.len:
    var foundGroup = false
    for group in groups.mitems:
      if group.len > 0:
        let
          groupFirst = wm.windows[group[0]]
          currentWin = wm.windows[i]
        if groupFirst.viewport.x == currentWin.viewport.x and
            groupFirst.viewport.width == currentWin.viewport.width:
          let
            lastIdx = group[^1]
            lastWin = wm.windows[lastIdx]
            lastEndY = lastWin.viewport.y + lastWin.viewport.height
          if abs(currentWin.viewport.y - lastEndY) <= 1:
            group.add(i)
            foundGroup = true
            break
    if not foundGroup:
      groups.add(@[i])
  return groups

proc groupWindowsByXAndWidth*(wm: EditorWindowManager): seq[seq[int]] =
  ## Group windows by their X coordinate and width (vertical groups)
  var groups: seq[seq[int]] = @[]
  for i in 0 ..< wm.windows.len:
    var foundGroup = false
    for group in groups.mitems:
      if group.len > 0 and wm.windows[group[0]].viewport.x == wm.windows[i].viewport.x and
          wm.windows[group[0]].viewport.width == wm.windows[i].viewport.width:
        group.add(i)
        foundGroup = true
        break
    if not foundGroup:
      groups.add(@[i])
  return groups

proc equalizeWidthsInGroup*(
    wm: EditorWindowManager, group: seq[int], totalWidth: int, startX: int
) =
  ## Equalize widths of windows in a horizontal group.
  ## Windows with fixedWidth are allocated their fixed size first;
  ## remaining space is distributed equally among flexible windows.
  if group.len <= 1:
    return

  var sortedGroup = group
  sortedGroup.sort(
    proc(a, b: int): int =
      cmp(wm.windows[a].viewport.x, wm.windows[b].viewport.x)
  )

  let numSeparators = sortedGroup.len - 1

  # Calculate fixed width consumption
  var fixedWidthTotal = 0
  var flexCount = 0
  for idx in sortedGroup:
    if wm.windows[idx].fixedWidth.isSome:
      fixedWidthTotal += wm.windows[idx].fixedWidth.get
    else:
      flexCount += 1

  let
    availableWidth = totalWidth - numSeparators * WindowSeparatorWidth
    flexWidth =
      if flexCount > 0:
        max(1, (availableWidth - fixedWidthTotal) div flexCount)
      else:
        0

  var currentX = startX
  for i, idx in sortedGroup:
    wm.windows[idx].viewport.x = currentX
    if i == sortedGroup.len - 1:
      # Last window gets remaining width; cap fixedWidth at the remaining
      # space and clamp positive so overflow cannot go negative (warn-log).
      let remaining = (startX + totalWidth) - currentX
      if remaining < 1:
        logWarn(
          "window_manager",
          "last window does not fit in the group: totalWidth=" & $totalWidth & " startX=" &
            $startX & " currentX=" & $currentX,
        )
      let width =
        if wm.windows[idx].fixedWidth.isSome:
          # Cap fixedWidth at the remaining space to stay inside the group.
          max(1, min(wm.windows[idx].fixedWidth.get, remaining))
        else:
          max(1, remaining)
      wm.windows[idx].viewport.width = width
      # Pull x back so the window ends at the group's right end.
      wm.windows[idx].viewport.x = min(currentX, startX + totalWidth - width)
    else:
      let w =
        if wm.windows[idx].fixedWidth.isSome:
          wm.windows[idx].fixedWidth.get
        else:
          flexWidth
      wm.windows[idx].viewport.width = w
      currentX += w + WindowSeparatorWidth

proc hasSideNeighbor(wm: EditorWindowManager, idx: int): bool =
  ## Whether another window shares rows with the window at `idx`.
  let v = wm.windows[idx].viewport
  for i, other in wm.windows:
    if i != idx and other.viewport.y < v.y + max(1, v.height) and
        v.y < other.viewport.y + max(1, other.viewport.height):
      return true

proc equalizeWidthsForResize*(wm: EditorWindowManager, group: seq[int], newWidth: int) =
  ## Equalize widths during window resize (handles single window case).
  ## Windows with fixedWidth keep their size beside another window; alone in
  ## their rows they fill the width like any window. Remaining space is distributed.
  if group.len == 1:
    let idx = group[0]
    if wm.windows[idx].fixedWidth.isSome and wm.hasSideNeighbor(idx):
      wm.windows[idx].viewport.width = wm.windows[idx].fixedWidth.get
    else:
      # A single-element horizontal group can still have vertically-overlapping
      # right neighbors (grouper requires matching y AND height); stop at them.
      let
        win = wm.windows[idx]
        minX = win.viewport.x
        winTop = win.viewport.y
        # A zero-height window bounds as one row so it cannot swallow the width.
        winBottom = win.viewport.y + max(1, win.viewport.height)
      var
        rightBoundary = newWidth
        # A scaled x inside a left neighbor (e.g. wide fixed-width sidebar)
        # would overlap it; shift right of it.
        leftLimit = minX
      for i in 0 ..< wm.windows.len:
        if i == idx:
          continue
        let
          other = wm.windows[i]
          otherTop = other.viewport.y
          # A zero-height neighbor still bounds the width as one row.
          otherBottom = other.viewport.y + max(1, other.viewport.height)
        # Only a window sharing rows is a side neighbor: one stacked right
        # above (touching, as without separator rows) is not.
        if otherTop < winBottom and winTop < otherBottom:
          if other.viewport.x > minX and other.viewport.x < rightBoundary:
            rightBoundary = other.viewport.x
          elif other.viewport.x <= minX and
              minX < other.viewport.x + other.viewport.width and
              other.viewport.x + other.viewport.width > leftLimit:
            # An x coinciding with the left neighbor is still an overlap.
            leftLimit = other.viewport.x + other.viewport.width
      if leftLimit > minX:
        # A squeezed gap would push the window past the right boundary; pull it back.
        let
          rightLimit =
            if rightBoundary < newWidth:
              rightBoundary - WindowSeparatorWidth
            else:
              newWidth
          width = max(1, rightLimit - (leftLimit + WindowSeparatorWidth))
        wm.windows[idx].viewport.x =
          min(leftLimit + WindowSeparatorWidth, rightBoundary - width)
        wm.windows[idx].viewport.width = width
      else:
        let width =
          if rightBoundary < newWidth:
            rightBoundary - WindowSeparatorWidth - minX
          else:
            newWidth - minX
        wm.windows[idx].viewport.width = max(1, width)
    return

  var sortedGroup = group
  sortedGroup.sort(
    proc(a, b: int): int =
      cmp(wm.windows[a].viewport.x, wm.windows[b].viewport.x)
  )

  let
    firstWindow = wm.windows[sortedGroup[0]]
    firstTop = firstWindow.viewport.y
    # A zero-height window bounds as one row so the cover test still works.
    firstBottom = firstWindow.viewport.y + max(1, firstWindow.viewport.height)
  # A scaled group x may land inside a left neighbor (e.g. a fixed-width
  # sidebar wider than the new screen); shift right of it, and stop the
  # extension at a differently-sized right neighbor (T-junction) so the
  # last window is not drawn over it.
  var
    minX = firstWindow.viewport.x
    rightBoundary = newWidth
  for i in 0 ..< wm.windows.len:
    if sortedGroup.contains(i):
      continue
    let other = wm.windows[i]
    # Only a window sharing rows bounds the group; one stacked right above
    # (touching, as without separator rows) does not.
    if firstTop < other.viewport.y + max(1, other.viewport.height) and
        other.viewport.y < firstBottom:
      if other.viewport.x < minX and minX < other.viewport.x + other.viewport.width:
        minX = max(minX, other.viewport.x + other.viewport.width + WindowSeparatorWidth)
      elif other.viewport.x > minX and other.viewport.x < rightBoundary:
        rightBoundary = other.viewport.x
  let
    availableWidth =
      if rightBoundary < newWidth:
        rightBoundary - WindowSeparatorWidth - minX
      else:
        newWidth - minX
    numSeparators = sortedGroup.len - 1

  # Calculate fixed width consumption
  var fixedWidthTotal = 0
  var flexCount = 0
  for idx in sortedGroup:
    if wm.windows[idx].fixedWidth.isSome:
      fixedWidthTotal += wm.windows[idx].fixedWidth.get
    else:
      flexCount += 1

  let
    totalFlexWidth =
      availableWidth - numSeparators * WindowSeparatorWidth - fixedWidthTotal
    windowWidth =
      if flexCount > 0:
        max(1, totalFlexWidth div flexCount)
      else:
        0

  var currentX = minX
  for i, idx in sortedGroup:
    if i == sortedGroup.len - 1:
      # Last window: clamp positive so a fixed-width overflow cannot go
      # negative (warn-log).
      let remaining = (minX + availableWidth) - currentX
      if remaining < 1:
        logWarn(
          "window_manager",
          "last window does not fit in the group: availableWidth=" & $availableWidth &
            " minX=" & $minX & " currentX=" & $currentX,
        )
      let width =
        if wm.windows[idx].fixedWidth.isSome:
          max(wm.windows[idx].fixedWidth.get, remaining)
        else:
          max(1, remaining)
      wm.windows[idx].viewport.width = width
      # An overflow past the right boundary would cover a group member;
      # slide the window left to the rightmost free column.
      if currentX + width > rightBoundary:
        var newX = rightBoundary - width
        var slid = false
        while newX > minX:
          var blocked = false
          for k in 0 ..< sortedGroup.len - 1:
            let member = wm.windows[sortedGroup[k]]
            if newX < member.viewport.x + member.viewport.width and
                member.viewport.x < newX + width:
              blocked = true
              break
          if not blocked:
            slid = true
            break
          dec newX
        if slid:
          wm.windows[idx].viewport.x = newX
        else:
          # No free position: shrink the window into the gap after the
          # previous member.
          let prevRight =
            wm.windows[sortedGroup[^2]].viewport.x +
            wm.windows[sortedGroup[^2]].viewport.width
          let gapX =
            min(prevRight + WindowSeparatorWidth, rightBoundary - WindowSeparatorWidth)
          wm.windows[idx].viewport.x = gapX
          wm.windows[idx].viewport.width =
            max(1, rightBoundary - WindowSeparatorWidth - gapX)
      else:
        wm.windows[idx].viewport.x = currentX
    else:
      # Cap fixedWidth members at the space left for the remaining windows.
      let space = (minX + availableWidth) - currentX
      let maxAllowed = space - 2 * (sortedGroup.len - 1 - i)
      let w =
        if wm.windows[idx].fixedWidth.isSome:
          max(1, min(wm.windows[idx].fixedWidth.get, maxAllowed))
        else:
          windowWidth
      wm.windows[idx].viewport.x = currentX
      wm.windows[idx].viewport.width = w
      currentX += w + WindowSeparatorWidth

proc equalizeAllHorizontalGroups*(wm: EditorWindowManager) =
  ## Equalize widths across all horizontal window groups, respecting fixedWidth.
  let windowGroups = wm.groupWindowsByY()
  for group in windowGroups:
    if group.len > 1:
      var sortedGroup = group
      sortedGroup.sort(
        proc(a, b: int): int =
          cmp(wm.windows[a].viewport.x, wm.windows[b].viewport.x)
      )
      let
        firstWindow = wm.windows[sortedGroup[0]]
        lastWindow = wm.windows[sortedGroup[^1]]
        totalWidth =
          (lastWindow.viewport.x + lastWindow.viewport.width) - firstWindow.viewport.x
        startX = firstWindow.viewport.x
      wm.equalizeWidthsInGroup(sortedGroup, totalWidth, startX)

func windowSeparatorRows*(status: WindowStatus): int =
  ## Rows between stacked windows: none when each ends in its own status line.
  if status == wsEveryWindow: 0 else: WindowSeparatorHeight

proc equalizeHeightsInGroup*(
    wm: EditorWindowManager,
    group: seq[int],
    totalHeight: int,
    startY: int,
    status: WindowStatus,
) =
  ## Equalize heights of windows in a vertical group, top to bottom, windows
  ## starting on the same row in window order.
  if group.len <= 1:
    return

  var sortedGroup = group
  sortedGroup.sort(
    proc(a, b: int): int =
      cmp((wm.windows[a].viewport.y, a), (wm.windows[b].viewport.y, b))
  )

  let
    lowest = wm.windows[sortedGroup[^1]].viewport
    noWindowBelow = wm.windows.firstRowBelow(lowest, startY + totalHeight - 1).isNone
    lastStatusRows = windowStatusRows(status, noWindowBelow)
    numSeparators = (sortedGroup.len - 1) * windowSeparatorRows(status)
    numStatusLines =
      (sortedGroup.len - 1) * windowStatusRows(status, false) + lastStatusRows
    totalContentHeight = totalHeight - numSeparators - numStatusLines
    # Clamp positive: a tiny totalHeight used to give non-last windows height 0.
    windowContentHeight = max(1, totalContentHeight div sortedGroup.len)
    separatorOffset = windowSeparatorRows(status)

  # Draw a separator only while the last window's text row still fits below
  # it; otherwise it would push the last window past the box end.
  let separatorBudget = max(
    0, totalHeight - 1 - lastStatusRows - (sortedGroup.len - 1) * windowContentHeight
  )
  var separatorsDrawn = 0

  var currentY = startY
  for i, idx in sortedGroup:
    wm.windows[idx].viewport.y = currentY
    if i == sortedGroup.len - 1:
      # Last window: remaining height incl. status line, clamped positive
      # (warn-log).
      let remaining = (startY + totalHeight) - currentY
      if remaining < 1:
        logWarn(
          "window_manager",
          "last window does not fit in the group: totalHeight=" & $totalHeight &
            " startY=" & $startY & " currentY=" & $currentY,
        )
      wm.windows[idx].viewport.height = max(1, remaining)
    else:
      # Non-last windows
      # Cap the height so the last window's 1-row floor still fits below.
      let maxFit = max(1, (totalHeight - 1) div (sortedGroup.len - 1))
      wm.windows[idx].viewport.height =
        min(windowContentHeight + windowStatusRows(status, false), maxFit)
      currentY += wm.windows[idx].viewport.height
      if separatorOffset > 0 and separatorsDrawn < separatorBudget:
        currentY += separatorOffset
        inc separatorsDrawn

proc columnBottomLimit(
    wm: EditorWindowManager, lowest: ViewPort, areaHeight, separator: int
): int =
  ## Where a vertical group whose lowest window is `lowest` ends: the bottom of
  ## the window area, or above the nearest window below it. A group is not
  ## necessarily alone in its column: a wider window, or a gap past the
  ## adjacency tolerance, can leave another window below.
  let below = wm.windows.firstRowBelow(lowest, lowest.y)
  if below.isSome:
    min(areaHeight, below.get - separator)
  else:
    areaHeight

proc equalizeHeightsForResize*(
    wm: EditorWindowManager, group: seq[int], status: WindowStatus
) =
  ## Fill the column of `group` down to where it ends in `wm.area`.
  var sortedGroup = group
  sortedGroup.sort(
    proc(a, b: int): int =
      cmp(wm.windows[a].viewport.y, wm.windows[b].viewport.y)
  )
  let
    startY = wm.windows[sortedGroup[0]].viewport.y
    bottomLimit = wm.columnBottomLimit(
      wm.windows[sortedGroup[^1]].viewport, wm.area.bottom, windowSeparatorRows(status)
    )
  if sortedGroup.len == 1:
    wm.windows[sortedGroup[0]].viewport.height = max(1, bottomLimit - startY)
  else:
    wm.equalizeHeightsInGroup(sortedGroup, bottomLimit - startY, startY, status)

proc validateViewportInvariants*(wm: EditorWindowManager) =
  ## Check viewport invariants: positive dimensions, no pairwise overlap,
  ## and placement within `wm.area` once it is set. Violations assert in
  ## non-release builds and are warn-logged (logWarn only writes when file
  ## logging is enabled).
  ## The within-area check is a warning only: a fixed-width sidebar may
  ## exceed a narrower screen.
  let area = wm.area
  for i in 0 ..< wm.windows.len:
    let v = wm.windows[i].viewport
    if v.width <= 0 or v.height <= 0:
      let msg =
        "window " & $i & " has non-positive dimensions: width=" & $v.width & " height=" &
        $v.height
      logWarn("window_manager", msg)

      when not defined(release):
        assert false, msg

    for j in i + 1 ..< wm.windows.len:
      let o = wm.windows[j].viewport
      if v.x < o.x + o.width and o.x < v.x + v.width and v.y < o.y + o.height and
          o.y < v.y + v.height:
        let msg = "windows " & $i & " and " & $j & " overlap"
        logWarn("window_manager", msg)

        # An overlap involving a 1-cell-floor window is the expected
        # degradation on a tiny terminal; only fully-sized overlaps assert.
        when not defined(release):
          if v.width > 1 and v.height > 1 and o.width > 1 and o.height > 1:
            assert false, msg

    if area.width <= 0:
      continue
    if v.x < 0 or v.x + v.width > area.width:
      logWarn(
        "window_manager",
        "window " & $i & " is outside the window area: x=" & $v.x & " width=" & $v.width &
          " area width=" & $area.width,
      )
    if v.y < area.top or v.y + v.height > area.bottom:
      logWarn(
        "window_manager",
        "window " & $i & " is outside the window area: y=" & $v.y & " height=" &
          $v.height & " area rows=" & $area.top & ".." & $area.bottom,
      )

type Sibling = object
  ## The windows along one side of a closed window that cover that side
  ## exactly: what Vim's win_altframe gives the space to.
  vertical: bool ## Above or below the closed window, else left or right.
  previous: bool ## Above or left of it.
  windows: seq[int]

func span(v: ViewPort, vertical: bool): (int, int) =
  ## The extent of `v` across a `vertical` stack, else across a row.
  if vertical:
    (v.x, v.x + v.width)
  else:
    (v.y, v.y + v.height)

proc sideOf(
    wm: EditorWindowManager, closed: ViewPort, vertical, previous: bool
): Option[Sibling] =
  ## The windows touching the `previous` (above or left) or the next side of
  ## `closed`, when together they cover that side and stay within it.
  let (lo, hi) = closed.span(vertical)
  var
    edge = 0
    found: seq[int]
  for i, win in wm.windows:
    let v = win.viewport
    let (a, b) = v.span(vertical)
    if b <= lo or a >= hi:
      continue
    # How far the window is from the closed one, on its side only.
    let gap =
      if vertical:
        if previous:
          closed.y - (v.y + v.height)
        else:
          v.y - (closed.y + closed.height)
      else:
        if previous:
          closed.x - (v.x + v.width)
        else:
          v.x - (closed.x + closed.width)
    if gap < 0:
      continue
    if found.len == 0 or gap < edge:
      edge = gap
      found = @[i]
    elif gap == edge:
      found.add i
  if found.len == 0:
    return none(Sibling)
  var a = high(int)
  var b = low(int)
  for i in found:
    let (x, y) = wm.windows[i].viewport.span(vertical)
    a = min(a, x)
    b = max(b, y)
  if a != lo or b != hi:
    return none(Sibling)
  some(Sibling(vertical: vertical, previous: previous, windows: found))

func hasFixedWidth(wm: EditorWindowManager, s: Sibling): bool =
  ## Vim's frame_fixed_width for a column of windows: any one is fixed. A row
  ## nested in the side needs all fixed in Vim, which takes the frame tree.
  for i in s.windows:
    if wm.windows[i].fixedWidth.isSome:
      return true

proc siblingOf(
    wm: EditorWindowManager, closed: ViewPort, splitRight, splitBelow: bool
): Option[Sibling] =
  ## Which side of `closed` takes its space, as Vim's win_altframe: the next
  ## side (below or right), the previous one with `splitBelow` / `splitRight`,
  ## else the other; not a fixed-width one when the other side is not. A stack
  ## is tried before a row, as the group re-tile does, for a grid could be
  ## either; Vim picks by the frame tree, so a grid split row by row differs.
  for vertical in [true, false]:
    let
      preferPrevious = if vertical: splitBelow else: splitRight
      target = wm.sideOf(closed, vertical, preferPrevious)
      other = wm.sideOf(closed, vertical, not preferPrevious)
    if target.isNone:
      if other.isSome:
        return other
      continue
    if not vertical and other.isSome and wm.hasFixedWidth(target.get) and
        not wm.hasFixedWidth(other.get):
      return other
    return target
  none(Sibling)

func topLeft(wm: EditorWindowManager, windows: seq[int]): int =
  ## The top-left of `windows`, the one Vim focuses in a frame.
  result = windows[0]
  for i in windows:
    let
      v = wm.windows[i].viewport
      r = wm.windows[result].viewport
    if (v.y, v.x) < (r.y, r.x):
      result = i

proc lineAround(
    wm: EditorWindowManager, closed: ViewPort, before: seq[ViewPort], vertical: bool
): seq[int] =
  ## The windows of the closed one's stack (`vertical`) or row that run on
  ## from it with nothing between, by their viewports `before` the close.
  let (lo, hi) = closed.span(vertical)
  var line: seq[(int, int)] # (position, index)
  for i, v in before:
    if v.span(vertical) == (lo, hi):
      line.add ((if vertical: v.y else: v.x), i)
  line.sort()
  let pos = if vertical: closed.y else: closed.x
  func between(a, b: int): bool =
    ## Whether some other window lies between positions `a` and `b`.
    for v in before:
      let
        (s, e) = v.span(vertical)
        p = if vertical: v.y else: v.x
      if e > lo and s < hi and p > a and p < b and v.span(vertical) != (lo, hi):
        return true
  var at = 0
  while at < line.len and line[at][0] < pos:
    at.inc
  # Walk out both ways from the closed window's place.
  var prev = pos
  for k in countdown(at - 1, 0):
    if between(line[k][0], prev):
      break
    result.add line[k][1]
    prev = line[k][0]
  prev = pos
  for k in at ..< line.len:
    if between(prev, line[k][0]):
      break
    result.add line[k][1]
    prev = line[k][0]

proc takeSpace(
    wm: EditorWindowManager,
    closed: ViewPort,
    sibling: Sibling,
    before: seq[ViewPort],
    status: WindowStatus,
) =
  ## Stretch the `sibling` windows over `closed`, then share the space out
  ## evenly among the windows of its stack or row that run on from it. Vim's
  ## 'equalalways' evens out more: every window that way.
  for i in sibling.windows:
    let v = wm.windows[i].viewport
    if sibling.vertical:
      if sibling.previous:
        v.height = closed.y + closed.height - v.y
      else:
        v.height += v.y - closed.y
        v.y = closed.y
    else:
      if sibling.previous:
        v.width = closed.x + closed.width - v.x
      else:
        v.width += v.x - closed.x
        v.x = closed.x
  let line = wm.lineAround(closed, before, sibling.vertical)
  if line.len < 2:
    return
  var
    a = high(int)
    b = low(int)
  for i in line:
    let v = wm.windows[i].viewport
    if sibling.vertical:
      a = min(a, v.y)
      b = max(b, v.y + v.height)
    else:
      a = min(a, v.x)
      b = max(b, v.x + v.width)
  if sibling.vertical:
    wm.equalizeHeightsInGroup(line, b - a, a, status)
  else:
    wm.equalizeWidthsInGroup(line, b - a, a)

proc retileAfterClose(wm: EditorWindowManager, closed: ViewPort, status: WindowStatus) =
  ## The space of `closed` when no side of it fits (`siblingOf`): re-equalize
  ## the group it belonged to, or re-tile the bounding box.
  # Redistribute the closed window's space by re-equalizing the group it belonged to.
  # This correctly handles 3+ windows where the old per-window approach would cause
  # multiple windows to absorb the same space, resulting in overlapping viewports.

  # Check for horizontal split group (same x and width, stacked vertically)
  var hSplitGroup: seq[int] = @[]
  for i in 0 ..< wm.windows.len:
    if wm.windows[i].viewport.x == closed.x and
        wm.windows[i].viewport.width == closed.width:
      hSplitGroup.add(i)

  # Check for vertical split group (same y and height, side by side)
  var vSplitGroup: seq[int] = @[]
  for i in 0 ..< wm.windows.len:
    if wm.windows[i].viewport.y == closed.y and
        wm.windows[i].viewport.height == closed.height:
      vSplitGroup.add(i)

  if hSplitGroup.len > 0:
    # Horizontal split: re-equalize heights in the group
    var sortedGroup = hSplitGroup
    sortedGroup.sort(
      proc(a, b: int): int =
        cmp(wm.windows[a].viewport.y, wm.windows[b].viewport.y)
    )
    let
      firstY = min(wm.windows[sortedGroup[0]].viewport.y, closed.y)
      lastWin = wm.windows[sortedGroup[^1]]
      lastEnd =
        max(lastWin.viewport.y + lastWin.viewport.height, closed.y + closed.height)
      totalHeight = lastEnd - firstY
    if sortedGroup.len > 1:
      wm.equalizeHeightsInGroup(sortedGroup, totalHeight, firstY, status)
    else:
      # Single remaining window: expand to cover the closed window's space
      wm.windows[sortedGroup[0]].viewport.y = firstY
      # Clamp positive: degenerate neighbors could yield a zero totalHeight.
      wm.windows[sortedGroup[0]].viewport.height = max(1, totalHeight)
  elif vSplitGroup.len > 0:
    # Vertical split: re-equalize widths in the group
    var sortedGroup = vSplitGroup
    sortedGroup.sort(
      proc(a, b: int): int =
        cmp(wm.windows[a].viewport.x, wm.windows[b].viewport.x)
    )
    let
      firstX = min(wm.windows[sortedGroup[0]].viewport.x, closed.x)
      lastWin = wm.windows[sortedGroup[^1]]
      lastEnd =
        max(lastWin.viewport.x + lastWin.viewport.width, closed.x + closed.width)
      totalWidth = lastEnd - firstX
    if sortedGroup.len > 1:
      wm.equalizeWidthsInGroup(sortedGroup, totalWidth, firstX)
    else:
      # Single remaining window: expand to cover the closed window's space
      wm.windows[sortedGroup[0]].viewport.x = firstX
      # Clamp positive: degenerate neighbors could yield a zero totalWidth.
      wm.windows[sortedGroup[0]].viewport.width = max(1, totalWidth)
  else:
    # No group matched: re-tile the remaining windows over the bounding box
    # that also covers the closed window so its space is reclaimed.
    var
      boxX = closed.x
      boxY = closed.y
      boxRight = closed.x + closed.width
      boxBottom = closed.y + closed.height
    for window in wm.windows:
      boxX = min(boxX, window.viewport.x)
      boxY = min(boxY, window.viewport.y)
      boxRight = max(boxRight, window.viewport.x + window.viewport.width)
      boxBottom = max(boxBottom, window.viewport.y + window.viewport.height)
    let
      boxWidth = boxRight - boxX
      boxHeight = boxBottom - boxY

    if wm.windows.len == 1:
      # Single remaining window: expand to the full bounding box.
      wm.windows[0].viewport.x = boxX
      wm.windows[0].viewport.y = boxY
      # Clamp positive: degenerate neighbors could yield a zero box.
      wm.windows[0].viewport.width = max(1, boxWidth)
      wm.windows[0].viewport.height = max(1, boxHeight)
    else:
      # A single column of remaining windows (all share x and width):
      # expand to the full box width and re-equalize heights. The width
      # override ignores fixedWidth: no window keeps its fixed slot here.
      let columns = wm.groupWindowsByXAndWidth()
      if columns.len == 1 and columns[0].len == wm.windows.len:
        for idx in columns[0]:
          wm.windows[idx].viewport.x = boxX
          wm.windows[idx].viewport.width = boxWidth
        wm.equalizeHeightsInGroup(columns[0], boxHeight, boxY, status)
      else:
        # A single row (all share y and height): expand to the box height
        # and re-equalize widths.
        let rows = wm.groupAdjacentWindowsHorizontally()
        if rows.len == 1 and rows[0].len == wm.windows.len:
          for idx in rows[0]:
            wm.windows[idx].viewport.y = boxY
            wm.windows[idx].viewport.height = boxHeight
          wm.equalizeWidthsInGroup(rows[0], boxWidth, boxX)
        else:
          # Complex layout: stack all remaining windows vertically over the box.
          var allIdx: seq[int] = @[]
          for i in 0 ..< wm.windows.len:
            allIdx.add(i)
          for idx in allIdx:
            wm.windows[idx].viewport.x = boxX
            wm.windows[idx].viewport.width = boxWidth
          wm.equalizeHeightsInGroup(allIdx, boxHeight, boxY, status)

proc closeWindowAt*(
    wm: EditorWindowManager,
    index: int,
    status: WindowStatus,
    splitRight = false,
    splitBelow = false,
): bool =
  ## Close the window at `index` and redistribute space to remaining windows.
  ## Returns true if this was the last window (editor should quit).
  ## Note: The last window is never actually deleted - only the quit flag is returned
  ## The space goes to the windows on one side (`siblingOf`). Closing the
  ## active window moves the focus there too; closing another one keeps it, as
  ## Vim's win_close.

  # If only one window left, indicate should quit but don't delete the window
  # This ensures windows.len >= 1 invariant is maintained
  if wm.windows.len <= 1:
    return true

  # Store the viewport of the window being closed
  let
    closingActive = index == wm.activeWindowIndex
    keep =
      if closingActive or wm.activeWindowIndex >= wm.windows.len:
        nil
      else:
        wm.windows[wm.activeWindowIndex]
    closedWindow = wm.windows[index]
    closedX = closedWindow.viewport.x
    closedY = closedWindow.viewport.y
    closedWidth = closedWindow.viewport.width
    closedHeight = closedWindow.viewport.height

  wm.windows.delete(index)

  # Adjust active index if needed
  if keep != nil:
    wm.activeWindowIndex = wm.windows.find(keep)
  elif wm.activeWindowIndex >= wm.windows.len:
    wm.activeWindowIndex = wm.windows.len - 1

  # Copies: the re-layout changes the viewports in place.
  let before = wm.windows.mapIt(
    ViewPort(
      x: it.viewport.x,
      y: it.viewport.y,
      width: it.viewport.width,
      height: it.viewport.height,
    )
  )

  let closed =
    ViewPort(x: closedX, y: closedY, width: closedWidth, height: closedHeight)
  let sibling = wm.siblingOf(closed, splitRight, splitBelow)
  if sibling.isSome:
    wm.takeSpace(closed, sibling.get, before, status)
    if keep == nil:
      wm.activeWindowIndex = wm.topLeft(sibling.get.windows)
  else:
    wm.retileAfterClose(closed, status)

  # Only now: the window the clamped index pointed at may stay the previous one.
  wm.prunePreviousWindow()

  # Activate the new active window
  if wm.windows.len > 0:
    wm.activateWindow(wm.activeWindowIndex)

  # Normalize degenerate dimensions so the redistribution cannot violate
  # the positive-dimension invariant.
  for win in wm.windows:
    win.viewport.width = max(1, win.viewport.width)
    win.viewport.height = max(1, win.viewport.height)

  wm.validateViewportInvariants()

  return false # Not the last window, don't quit

proc closeWindow*(
    wm: EditorWindowManager,
    status: WindowStatus,
    splitRight = false,
    splitBelow = false,
): bool =
  ## Close the active window (`closeWindowAt`).
  wm.closeWindowAt(wm.activeWindowIndex, status, splitRight, splitBelow)

proc onlyWindow*(wm: EditorWindowManager) =
  ## Close all windows except the active one and resize it to fill `wm.area`.

  if wm.windows.len <= 1:
    return

  let activeWin = wm.windows[wm.activeWindowIndex]

  # Keep only the active window
  wm.windows = @[activeWin]
  wm.activeWindowIndex = 0
  wm.activateWindow(0)
  wm.prunePreviousWindow()

  activeWin.viewport.x = 0
  activeWin.viewport.y = wm.area.top
  activeWin.viewport.width = wm.area.width
  activeWin.viewport.height = wm.area.height

proc vsplitWithBuffer*(
    wm: EditorWindowManager,
    currentBuffer: TextBuffer,
    currentViewport: ViewPort,
    cursorPosition: BufferPosition,
    newBuffer: TextBuffer,
    right = false,
): Result[TextBuffer, string] =
  ## Create a vertical split window with a specific buffer, left of the active
  ## window, or right of it with `right` (Vim's 'splitright').
  ## Returns the new buffer that should be used

  let
    # Save original viewport dimensions before modification (ViewPort is ref object)
    origWidth = wm.windows[wm.activeWindowIndex].viewport.width
    origHeight = wm.windows[wm.activeWindowIndex].viewport.height
    origX = wm.windows[wm.activeWindowIndex].viewport.x
    origY = wm.windows[wm.activeWindowIndex].viewport.y

    # Calculate new dimensions - split the active window's width
    splitWidth = origWidth div 2

  # The active window keeps the other half.
  let
    keptWidth = origWidth - splitWidth - WindowSeparatorWidth
    newX =
      if right:
        origX + keptWidth + WindowSeparatorWidth
      else:
        origX
  wm.windows[wm.activeWindowIndex].viewport.width = keptWidth
  if not right:
    wm.windows[wm.activeWindowIndex].viewport.x =
      origX + splitWidth + WindowSeparatorWidth
  wm.deactivateAllWindows()

  # When opening the same buffer, inherit cursor position and viewport scroll
  let isSameBuffer = newBuffer == currentBuffer
  let newCursor =
    if isSameBuffer:
      cursorPosition
    else:
      BufferPosition(line: 0, column: 0)
  let newTopLine = if isSameBuffer: currentViewport.topLine else: 0
  let newLeftCell = if isSameBuffer: currentViewport.leftCell else: 0

  let newWindow = EditorWindow(
    viewBuffer: newBuffer,
    tabBufferId: newBuffer.id,
    bufferIds: @[newBuffer.id], # Per-window tabs start with the provided buffer only
    viewport: ViewPort(
      topLine: newTopLine,
      leftCell: newLeftCell,
      width: splitWidth,
      height: origHeight,
      x: newX,
      y: origY,
    ),
    cursor: newCursor,
    active: true,
    mode: EditorMode.Normal, # New windows start in Normal mode
    wrapCountCache: WrapCountCache(),
  )

  # Keep the window order the layout order: before the active window, or after.
  wm.previousWindow = wm.windows[wm.activeWindowIndex]
  if right:
    wm.activeWindowIndex.inc
  wm.windows.insert(newWindow, wm.activeWindowIndex)

  # Equalize widths of all windows at the same vertical position
  let windowGroups = wm.groupWindowsByY()
  for group in windowGroups:
    if group.len > 1:
      var sortedGroup = group
      sortedGroup.sort(
        proc(a, b: int): int =
          cmp(wm.windows[a].viewport.x, wm.windows[b].viewport.x)
      )
      let
        firstWindow = wm.windows[sortedGroup[0]]
        lastWindow = wm.windows[sortedGroup[^1]]
        totalWidth =
          (lastWindow.viewport.x + lastWindow.viewport.width) - firstWindow.viewport.x
        startX = firstWindow.viewport.x
      wm.equalizeWidthsInGroup(sortedGroup, totalWidth, startX)

  return ok(newBuffer)

proc vsplit*(
    wm: EditorWindowManager,
    currentBuffer: TextBuffer,
    currentViewport: ViewPort,
    cursorPosition: BufferPosition,
    right = false,
): Result[TextBuffer, string] =
  ## Create a vertical split window (side by side) showing the current buffer.
  ## Returns the buffer the new window shows.
  ##
  ## Opening a *file* in a split goes through `vsplitWithBuffer` with a buffer
  ## the editor has already created, registered and loaded; reading a file is
  ## not the window manager's job.
  wm.vsplitWithBuffer(
    currentBuffer, currentViewport, cursorPosition, currentBuffer, right
  )

func minWindowHeight(status: WindowStatus, isBottomWindow: bool): int =
  ## One content row plus the window's status line.
  1 + windowStatusRows(status, isBottomWindow)

proc roomForHsplit*(wm: EditorWindowManager, status: WindowStatus): Result[(), string] =
  ## E36 unless the active window's column still fits one more window, each at
  ## its minimum height. Separators give way on a tiny column.
  for group in wm.groupWindowsByXAndWidth():
    if wm.activeWindowIndex notin group:
      continue
    var
      top = high(int)
      bottom = 0
      bottomWindow = wm.windows[group[0]]
    for idx in group:
      let v = wm.windows[idx].viewport
      top = min(top, v.y)
      if v.y + v.height > bottom:
        bottom = v.y + v.height
        bottomWindow = wm.windows[idx]
    let needed =
      group.len * minWindowHeight(status, false) +
      minWindowHeight(status, wm.windows.reachesBottom(bottomWindow))
    if bottom - top < needed:
      return err(NotEnoughRoom)
  ok(())

proc roomForVsplit*(wm: EditorWindowManager): Result[(), string] =
  ## E36 unless the active window's row still fits one more window, each
  ## flexible one at least `MinWindowWidth` wide beside its separator.
  ## Fixed-width windows keep their width.
  for group in wm.groupWindowsByY():
    if wm.activeWindowIndex notin group:
      continue
    var
      left = high(int)
      right = 0
      needed = group.len * WindowSeparatorWidth + MinWindowWidth
    for idx in group:
      let win = wm.windows[idx]
      left = min(left, win.viewport.x)
      right = max(right, win.viewport.x + win.viewport.width)
      needed += win.fixedWidth.get(MinWindowWidth)
    if right - left < needed:
      return err(NotEnoughRoom)
  ok(())

proc hsplitWithBuffer*(
    wm: EditorWindowManager,
    currentBuffer: TextBuffer,
    currentViewport: ViewPort,
    cursorPosition: BufferPosition,
    newBuffer: TextBuffer,
    status: WindowStatus,
    below = false,
): Result[TextBuffer, string] =
  ## Create a horizontal split window with a specific buffer, above the active
  ## window, or below it with `below` (Vim's 'splitbelow').
  ## Returns the new buffer that should be used

  let active = wm.windows[wm.activeWindowIndex]

  wm.deactivateAllWindows()

  # When opening the same buffer, inherit cursor position and viewport scroll
  let isSameBuffer = newBuffer == currentBuffer
  let newCursor =
    if isSameBuffer:
      cursorPosition
    else:
      BufferPosition(line: 0, column: 0)
  let newTopLine = if isSameBuffer: currentViewport.topLine else: 0
  let newLeftCell = if isSameBuffer: currentViewport.leftCell else: 0

  # The new window starts on the active window's rows: re-tiling the column
  # below gives each its rows, ties in window order.
  let newWindow = EditorWindow(
    viewBuffer: newBuffer,
    tabBufferId: newBuffer.id,
    bufferIds: @[newBuffer.id], # Per-window tabs start with the provided buffer only
    viewport: ViewPort(
      topLine: newTopLine,
      leftCell: newLeftCell,
      width: active.viewport.width,
      height: active.viewport.height,
      x: active.viewport.x,
      y: active.viewport.y,
    ),
    cursor: newCursor,
    active: true,
    mode: EditorMode.Normal, # New windows start in Normal mode
    wrapCountCache: WrapCountCache(),
  )

  # Insert the new window before the active window (above), or after (below).
  wm.previousWindow = wm.windows[wm.activeWindowIndex]
  if below:
    wm.activeWindowIndex.inc
  wm.windows.insert(newWindow, wm.activeWindowIndex)

  # Equalize heights of all windows at the same horizontal position
  let windowGroups = wm.groupWindowsByXAndWidth()
  for group in windowGroups:
    if group.len > 1:
      var
        startY = high(int)
        endY = 0
      for idx in group:
        let v = wm.windows[idx].viewport
        startY = min(startY, v.y)
        endY = max(endY, v.y + v.height)
      wm.equalizeHeightsInGroup(group, endY - startY, startY, status)

  return ok(newBuffer)

proc hsplit*(
    wm: EditorWindowManager,
    currentBuffer: TextBuffer,
    currentViewport: ViewPort,
    cursorPosition: BufferPosition,
    status: WindowStatus,
    below = false,
): Result[TextBuffer, string] =
  ## Create a horizontal split window (top and bottom) showing the current
  ## buffer. Returns the buffer the new window shows.
  ##
  ## Opening a *file* in a split goes through `hsplitWithBuffer`; see `vsplit`.
  wm.hsplitWithBuffer(
    currentBuffer, currentViewport, cursorPosition, currentBuffer, status, below
  )

proc syncFixedWidth(wm: EditorWindowManager, indexes: varargs[int]) =
  ## Keep fixedWidth in sync after a manual resize so relayouts do not revert it.
  for idx in indexes:
    if wm.windows[idx].fixedWidth.isSome:
      wm.windows[idx].fixedWidth = some(wm.windows[idx].viewport.width)

proc increaseWindowWidth*(wm: EditorWindowManager, delta: int = 1) =
  ## Increase active window width by delta, shrinking adjacent window
  if wm.windows.len <= 1:
    return

  let activeIdx = wm.activeWindowIndex

  # Find horizontal group (same y and height)
  let groups = wm.groupAdjacentWindowsHorizontally()
  var myGroup: seq[int] = @[]
  for group in groups:
    for idx in group:
      if idx == activeIdx:
        myGroup = group
        break
    if myGroup.len > 0:
      break

  if myGroup.len <= 1:
    return

  # Sort by x position
  var sortedGroup = myGroup
  sortedGroup.sort(
    proc(a, b: int): int =
      cmp(wm.windows[a].viewport.x, wm.windows[b].viewport.x)
  )

  # Find position of active window in sorted group
  var activePos = -1
  for i, idx in sortedGroup:
    if idx == activeIdx:
      activePos = i
      break

  # Find neighbor to steal space from (prefer right, fallback to left)
  var neighborPos = -1
  if activePos < sortedGroup.len - 1:
    neighborPos = activePos + 1
  elif activePos > 0:
    neighborPos = activePos - 1

  if neighborPos < 0:
    return

  let neighborIdx = sortedGroup[neighborPos]

  # Check minimum width constraint
  if wm.windows[neighborIdx].viewport.width <= delta:
    return

  # Adjust widths
  wm.windows[activeIdx].viewport.width += delta
  wm.windows[neighborIdx].viewport.width -= delta

  # Adjust x positions for all windows to the right of the change
  if neighborPos > activePos:
    # Neighbor is to the right, shift it right
    wm.windows[neighborIdx].viewport.x += delta
  else:
    # Neighbor is to the left, shift active left
    wm.windows[activeIdx].viewport.x -= delta

  wm.syncFixedWidth(activeIdx, neighborIdx)

proc decreaseWindowWidth*(wm: EditorWindowManager, delta: int = 1) =
  ## Decrease active window width by delta, expanding adjacent window
  if wm.windows.len <= 1:
    return

  let activeIdx = wm.activeWindowIndex
  let activeWin = wm.windows[activeIdx]

  # Check minimum width constraint for active window
  if activeWin.viewport.width <= delta:
    return

  # Find horizontal group (same y and height)
  let groups = wm.groupAdjacentWindowsHorizontally()
  var myGroup: seq[int] = @[]
  for group in groups:
    for idx in group:
      if idx == activeIdx:
        myGroup = group
        break
    if myGroup.len > 0:
      break

  if myGroup.len <= 1:
    return

  # Sort by x position
  var sortedGroup = myGroup
  sortedGroup.sort(
    proc(a, b: int): int =
      cmp(wm.windows[a].viewport.x, wm.windows[b].viewport.x)
  )

  # Find position of active window in sorted group
  var activePos = -1
  for i, idx in sortedGroup:
    if idx == activeIdx:
      activePos = i
      break

  # Find neighbor to give space to (prefer right, fallback to left)
  var neighborPos = -1
  if activePos < sortedGroup.len - 1:
    neighborPos = activePos + 1
  elif activePos > 0:
    neighborPos = activePos - 1

  if neighborPos < 0:
    return

  let neighborIdx = sortedGroup[neighborPos]

  # Adjust widths
  wm.windows[activeIdx].viewport.width -= delta
  wm.windows[neighborIdx].viewport.width += delta

  # Adjust x positions
  if neighborPos > activePos:
    # Neighbor is to the right, shift it left
    wm.windows[neighborIdx].viewport.x -= delta
  else:
    # Neighbor is to the left, shift active right
    wm.windows[activeIdx].viewport.x += delta

  wm.syncFixedWidth(activeIdx, neighborIdx)

proc canGiveRows(
    wm: EditorWindowManager, idx: int, status: WindowStatus, delta: int
): bool =
  ## Whether the window at `idx` keeps its minimum height after losing `delta`.
  let window = wm.windows[idx]
  window.viewport.height - delta >=
    minWindowHeight(status, wm.windows.reachesBottom(window))

proc increaseWindowHeight*(
    wm: EditorWindowManager, status: WindowStatus, delta: int = 1
) =
  ## Increase active window height by delta, shrinking adjacent window
  if wm.windows.len <= 1:
    return

  let activeIdx = wm.activeWindowIndex

  # Find vertical group (same x and width, stacked vertically)
  let groups = wm.groupAdjacentWindowsVertically()
  var myGroup: seq[int] = @[]
  for group in groups:
    for idx in group:
      if idx == activeIdx:
        myGroup = group
        break
    if myGroup.len > 0:
      break

  if myGroup.len <= 1:
    return

  # Sort by y position
  var sortedGroup = myGroup
  sortedGroup.sort(
    proc(a, b: int): int =
      cmp(wm.windows[a].viewport.y, wm.windows[b].viewport.y)
  )

  # Find position of active window in sorted group
  var activePos = -1
  for i, idx in sortedGroup:
    if idx == activeIdx:
      activePos = i
      break

  # Find neighbor to steal space from (prefer below, fallback to above)
  var neighborPos = -1
  if activePos < sortedGroup.len - 1:
    neighborPos = activePos + 1
  elif activePos > 0:
    neighborPos = activePos - 1

  if neighborPos < 0:
    return

  let neighborIdx = sortedGroup[neighborPos]

  # Check minimum height constraint
  if not wm.canGiveRows(neighborIdx, status, delta):
    return

  # Adjust heights
  wm.windows[activeIdx].viewport.height += delta
  wm.windows[neighborIdx].viewport.height -= delta

  # Adjust y positions
  if neighborPos > activePos:
    # Neighbor is below, shift it down
    wm.windows[neighborIdx].viewport.y += delta
  else:
    # Neighbor is above, shift active up
    wm.windows[activeIdx].viewport.y -= delta

proc decreaseWindowHeight*(
    wm: EditorWindowManager, status: WindowStatus, delta: int = 1
) =
  ## Decrease active window height by delta, expanding adjacent window
  if wm.windows.len <= 1:
    return

  let activeIdx = wm.activeWindowIndex

  # Check minimum height constraint for active window
  if not wm.canGiveRows(activeIdx, status, delta):
    return

  # Find vertical group (same x and width, stacked vertically)
  let groups = wm.groupAdjacentWindowsVertically()
  var myGroup: seq[int] = @[]
  for group in groups:
    for idx in group:
      if idx == activeIdx:
        myGroup = group
        break
    if myGroup.len > 0:
      break

  if myGroup.len <= 1:
    return

  # Sort by y position
  var sortedGroup = myGroup
  sortedGroup.sort(
    proc(a, b: int): int =
      cmp(wm.windows[a].viewport.y, wm.windows[b].viewport.y)
  )

  # Find position of active window in sorted group
  var activePos = -1
  for i, idx in sortedGroup:
    if idx == activeIdx:
      activePos = i
      break

  # Find neighbor to give space to (prefer below, fallback to above)
  var neighborPos = -1
  if activePos < sortedGroup.len - 1:
    neighborPos = activePos + 1
  elif activePos > 0:
    neighborPos = activePos - 1

  if neighborPos < 0:
    return

  let neighborIdx = sortedGroup[neighborPos]

  # Adjust heights
  wm.windows[activeIdx].viewport.height -= delta
  wm.windows[neighborIdx].viewport.height += delta

  # Adjust y positions
  if neighborPos > activePos:
    # Neighbor is below, shift it up
    wm.windows[neighborIdx].viewport.y -= delta
  else:
    # Neighbor is above, shift active down
    wm.windows[activeIdx].viewport.y += delta

proc maximizeWindowHeight*(wm: EditorWindowManager, status: WindowStatus) =
  ## Give the active window as much height as its vertical group allows,
  ## shrinking the other windows in the group to their minimum (Ctrl-w _).
  if wm.windows.len <= 1:
    return

  let activeIdx = wm.activeWindowIndex

  let groups = wm.groupAdjacentWindowsVertically()
  var myGroup: seq[int] = @[]
  for group in groups:
    for idx in group:
      if idx == activeIdx:
        myGroup = group
        break
    if myGroup.len > 0:
      break

  if myGroup.len <= 1:
    return

  var sortedGroup = myGroup
  sortedGroup.sort(
    proc(a, b: int): int =
      cmp(wm.windows[a].viewport.y, wm.windows[b].viewport.y)
  )

  let
    firstWindow = wm.windows[sortedGroup[0]]
    lastWindow = wm.windows[sortedGroup[^1]]
    startY = firstWindow.viewport.y
    totalHeight = (lastWindow.viewport.y + lastWindow.viewport.height) - startY
    separatorOffset = windowSeparatorRows(status)

  # The last window of a vertical group only carries the bottom chrome when the
  # group actually reaches the bottom of the screen (side-by-side splits don't).
  let groupReachesBottom = wm.windows.reachesBottom(lastWindow)

  proc minHeight(i: int): int =
    minWindowHeight(status, groupReachesBottom and i == sortedGroup.len - 1)

  var othersHeight = (sortedGroup.len - 1) * separatorOffset
  for i, idx in sortedGroup:
    if idx != activeIdx:
      othersHeight += minHeight(i)

  let activeHeight = totalHeight - othersHeight
  var activePos = -1
  for i, idx in sortedGroup:
    if idx == activeIdx:
      activePos = i
      break

  if activeHeight < minHeight(activePos):
    # No room to grow without pushing a window out of the group.
    return

  var currentY = startY
  for i, idx in sortedGroup:
    wm.windows[idx].viewport.y = currentY
    wm.windows[idx].viewport.height =
      if idx == activeIdx:
        activeHeight
      else:
        minHeight(i)
    currentY += wm.windows[idx].viewport.height + separatorOffset

proc swapWindows*(wm: EditorWindowManager) =
  ## Swap the active window with the next window (Ctrl-w x)
  ## Swaps viewport positions while keeping buffer/cursor state with each window.
  if wm.windows.len <= 1:
    return

  let
    activeIdx = wm.activeWindowIndex
    nextIdx = (activeIdx + 1) mod wm.windows.len

  # Swap viewports between the two windows
  let tempViewport = ViewPort(
    x: wm.windows[activeIdx].viewport.x,
    y: wm.windows[activeIdx].viewport.y,
    width: wm.windows[activeIdx].viewport.width,
    height: wm.windows[activeIdx].viewport.height,
    topLine: wm.windows[activeIdx].viewport.topLine,
    leftCell: wm.windows[activeIdx].viewport.leftCell,
  )

  wm.windows[activeIdx].viewport.x = wm.windows[nextIdx].viewport.x
  wm.windows[activeIdx].viewport.y = wm.windows[nextIdx].viewport.y
  wm.windows[activeIdx].viewport.width = wm.windows[nextIdx].viewport.width
  wm.windows[activeIdx].viewport.height = wm.windows[nextIdx].viewport.height

  wm.windows[nextIdx].viewport.x = tempViewport.x
  wm.windows[nextIdx].viewport.y = tempViewport.y
  wm.windows[nextIdx].viewport.width = tempViewport.width
  wm.windows[nextIdx].viewport.height = tempViewport.height

  # Swap positions in the sequence so index order matches screen order
  swap(wm.windows[activeIdx], wm.windows[nextIdx])

  # Update active index to follow the active window
  wm.activeWindowIndex = nextIdx

proc equalizeAllWindows*(wm: EditorWindowManager, status: WindowStatus) =
  ## Equalize all window sizes
  if wm.windows.len <= 1:
    return

  # Equalize heights first: the width pass groups by exact y, so the split rows
  # moved by `C-w _`/`+`/`-` have to line up again before it runs.
  let vGroups = wm.groupWindowsByXAndWidth()
  for group in vGroups:
    if group.len > 1:
      var sortedGroup = group
      sortedGroup.sort(
        proc(a, b: int): int =
          cmp(wm.windows[a].viewport.y, wm.windows[b].viewport.y)
      )
      let
        firstWindow = wm.windows[sortedGroup[0]]
        lastWindow = wm.windows[sortedGroup[^1]]
        totalHeight =
          (lastWindow.viewport.y + lastWindow.viewport.height) - firstWindow.viewport.y
        startY = firstWindow.viewport.y
      wm.equalizeHeightsInGroup(sortedGroup, totalHeight, startY, status)

  # Equalize widths in horizontal groups
  let hGroups = wm.groupWindowsByY()
  for group in hGroups:
    if group.len > 1:
      var sortedGroup = group
      sortedGroup.sort(
        proc(a, b: int): int =
          cmp(wm.windows[a].viewport.x, wm.windows[b].viewport.x)
      )
      let
        firstWindow = wm.windows[sortedGroup[0]]
        lastWindow = wm.windows[sortedGroup[^1]]
        totalWidth =
          (lastWindow.viewport.x + lastWindow.viewport.width) - firstWindow.viewport.x
        startX = firstWindow.viewport.x
      wm.equalizeWidthsInGroup(sortedGroup, totalWidth, startX)

proc keptWidths(wm: EditorWindowManager): seq[bool] =
  ## The fixed-width windows beside another window, and the windows stacked
  ## in their columns: the gap passes move these without resizing them.
  result = newSeq[bool](wm.windows.len)
  for i, win in wm.windows:
    for j, other in wm.windows:
      if other.fixedWidth.isSome and other.viewport.x == win.viewport.x and
          other.viewport.width == win.viewport.width and wm.hasSideNeighbor(j):
        result[i] = true

proc closeLeftGaps(wm: EditorWindowManager, keepsWidth: seq[bool]) =
  ## Pull each window's left edge to its nearest left neighbor sharing rows
  ## (or the screen edge), as Vim gives the room a fixed-width window kept
  ## to the window beside it. A window already over its neighbor (a squeezed
  ## screen) stays. A fixed-width column moves without growing, left to
  ## right, so the window after it takes the room; at the right edge it
  ## grows.
  var order = toSeq(0 ..< wm.windows.len)
  order.sort(
    proc(a, b: int): int =
      cmp(wm.windows[a].viewport.x, wm.windows[b].viewport.x)
  )
  for i in order:
    let v = wm.windows[i].viewport
    var
      leftEdge = 0
      hasRight = false
    for j, other in wm.windows:
      let o = other.viewport
      if j != i and o.y < v.y + max(1, v.height) and v.y < o.y + max(1, o.height):
        if o.x < v.x:
          leftEdge = max(leftEdge, o.x + o.width + WindowSeparatorWidth)
        elif o.x > v.x:
          hasRight = true
    if v.x > leftEdge:
      # With nothing to its right to take the room, the column grows.
      if not keepsWidth[i] or not hasRight:
        wm.windows[i].viewport.width = v.width + v.x - leftEdge
      wm.windows[i].viewport.x = leftEdge

proc closeRightGaps(wm: EditorWindowManager, keepsWidth: seq[bool], newWidth: int) =
  ## Push each window's right edge to its nearest right neighbor sharing
  ## rows (or the screen edge), right to left. A fixed-width column with a
  ## resizable window to its left moves right instead, so that window takes
  ## the room, as Vim gives it to a window without a fixed width.
  var order = toSeq(0 ..< wm.windows.len)
  order.sort(
    proc(a, b: int): int =
      cmp(wm.windows[b].viewport.x, wm.windows[a].viewport.x)
  )
  for i in order:
    let v = wm.windows[i].viewport
    var
      rightEdge = newWidth
      hasFlexLeft = false
    for j, other in wm.windows:
      let o = other.viewport
      if j != i and o.y < v.y + max(1, v.height) and v.y < o.y + max(1, o.height):
        if o.x > v.x:
          rightEdge = min(rightEdge, o.x - WindowSeparatorWidth)
        elif o.x < v.x and not keepsWidth[j]:
          hasFlexLeft = true
    if v.x + v.width < rightEdge:
      if keepsWidth[i] and hasFlexLeft:
        wm.windows[i].viewport.x = rightEdge - v.width
      else:
        wm.windows[i].viewport.width = rightEdge - v.x

proc clipRightOverlaps(wm: EditorWindowManager) =
  ## Cut each window back to its nearest right neighbor sharing rows. The
  ## width pass sees the scaled rows, which can fall in the gap between two
  ## windows of the next column that the height pass then closes.
  for i in 0 ..< wm.windows.len:
    let v = wm.windows[i].viewport
    var rightEdge = v.x + v.width
    for j, other in wm.windows:
      let o = other.viewport
      if j != i and o.x > v.x and o.y < v.y + max(1, v.height) and
          v.y < o.y + max(1, o.height):
        rightEdge = min(rightEdge, o.x - WindowSeparatorWidth)
    if rightEdge < v.x + v.width and rightEdge > v.x:
      wm.windows[i].viewport.width = rightEdge - v.x

proc splitAtColumnLines(wm: EditorWindowManager, groups: seq[seq[int]]): seq[seq[int]] =
  ## Split each horizontal group where its separator continues past the
  ## group's rows: the windows on either side then belong to different
  ## columns, and spreading the group evenly would cross a column edge.
  for group in groups:
    var sortedGroup = group
    sortedGroup.sort(
      proc(a, b: int): int =
        cmp(wm.windows[a].viewport.x, wm.windows[b].viewport.x)
    )
    let
      top = wm.windows[sortedGroup[0]].viewport.y
      bottom = top + wm.windows[sortedGroup[0]].viewport.height
    var current = @[sortedGroup[0]]
    for k in 1 ..< sortedGroup.len:
      let
        left = wm.windows[sortedGroup[k - 1]].viewport
        right = wm.windows[sortedGroup[k]].viewport
      var continues = false
      for i, other in wm.windows:
        let o = other.viewport
        # Windows squeezed onto each other (a narrow screen) have no
        # separator between them to continue.
        if right.x > left.x + left.width and not group.contains(i) and
            (abs(o.y + o.height - top) <= 1 or abs(o.y - bottom) <= 1) and
            (o.x + o.width == left.x + left.width or o.x == right.x):
          continues = true
          break
      if continues:
        result.add current
        current = @[]
      current.add sortedGroup[k]
    result.add current

proc mappedX(columnMap: seq[int], x: int): int =
  ## A window's new x: right of its separator's new column.
  if x == 0:
    0
  else:
    columnMap[x - WindowSeparatorWidth] + WindowSeparatorWidth

proc fixedColumnMap(wm: EditorWindowManager, oldWidth, newWidth: int): seq[int] =
  ## Map each old column boundary to its new column, as a frame layout
  ## would: the spans of fixed-width windows (from the separator before to
  ## the one after) keep their length, the rest scales. Empty when nothing
  ## is fixed or the fixed spans do not fit.
  var spans: seq[(int, int, int)] # start, end, growth to fixedWidth
  for i, win in wm.windows:
    let v = win.viewport
    if win.fixedWidth.isSome and wm.hasSideNeighbor(i) and v.x + v.width <= oldWidth:
      spans.add (
        max(0, v.x - WindowSeparatorWidth),
        v.x + v.width,
        max(0, win.fixedWidth.get - v.width),
      )
  if spans.len == 0:
    return
  spans.sort()

  var merged: seq[(int, int, int)]
  for s in spans:
    if merged.len > 0 and s[0] <= merged[^1][1]:
      merged[^1][1] = max(merged[^1][1], s[1])
      merged[^1][2] = max(merged[^1][2], s[2])
    else:
      merged.add s

  var oldFixed, newFixed = 0
  for s in merged:
    oldFixed += s[1] - s[0]
    newFixed += s[1] - s[0] + s[2]
  let
    oldFlex = oldWidth - oldFixed
    newFlex = newWidth - newFixed
  if oldFlex <= 0 or newFlex <= 0:
    return

  result = newSeq[int](oldWidth + 1)
  var k, fixedBefore, newFixedBefore = 0
  for b in 0 .. oldWidth:
    while k < merged.len and b > merged[k][1]:
      fixedBefore += merged[k][1] - merged[k][0]
      newFixedBefore += merged[k][1] - merged[k][0] + merged[k][2]
      inc k
    let
      inSpan = k < merged.len and b >= merged[k][0]
      flexBefore = (if inSpan: merged[k][0] else: b) - fixedBefore
      base = newFixedBefore + flexBefore * newFlex div oldFlex
    if inSpan:
      let growth =
        if b == merged[k][1]:
          merged[k][2]
        else:
          0
      result[b] = base + b - merged[k][0] + growth
    else:
      result[b] = base

  # A flex window squeezed to nothing would collide with its neighbors;
  # scaling everything degrades better.
  for win in wm.windows:
    let v = win.viewport
    if v.x + v.width <= oldWidth:
      if result[v.x + v.width] - mappedX(result, v.x) < 1:
        return @[]

proc keepCursorsInView(wm: EditorWindowManager, status: WindowStatus) =
  ## Scroll each window to its cursor after its height changed.
  let maxBottomY = findMaxBottomY(wm.windows)
  for window in wm.windows.mitems:
    let
      windowBottomY = window.viewport.y + window.viewport.height
      isBottomWindow = (windowBottomY == maxBottomY)
      # Deliberately steady: transient command-line growth (wrapped input,
      # multi-line messages) is excluded from persistent geometry, matching
      # the steady reserve adjustViewportForCursor scrolls with.
      reservedLines = windowStatusRows(status, isBottomWindow)
      visibleHeight = max(1, window.viewport.height - reservedLines)
    if window.cursor.line >= window.viewport.topLine + visibleHeight:
      window.viewport.resetViewportTop(max(0, window.cursor.line - visibleHeight + 1))
    elif window.cursor.line < window.viewport.topLine:
      window.viewport.resetViewportTop(window.cursor.line)

proc resizeWindows*(wm: EditorWindowManager, area: WindowArea, status: WindowStatus) =
  ## Scale the windows from `wm.area` onto `area`, as when the terminal is
  ## resized, and even the heights in each column.
  let old = wm.area
  if old.width <= 0 or old.height <= 0 or area.width <= 0 or area.height <= 0:
    return
  let
    oldWidth = old.width
    newWidth = area.width

  # Compute adjacency groups BEFORE scaling: the pre-resize layout tiles
  # exactly, while integer truncation during ratio-scaling can widen the
  # gaps between windows beyond the ±1 adjacency tolerance (e.g. scaling
  # the startup 80x20 layout up to the real terminal size), which would
  # split each window into its own group and make them overlap.
  let
    horizontalGroups = wm.splitAtColumnLines(wm.groupAdjacentWindowsHorizontally())
    verticalGroups = wm.groupAdjacentWindowsVertically()

  let
    widthRatio = newWidth.float / oldWidth.float
    heightRatio = area.height.float / old.height.float
  # The passes below fill the new area.
  wm.area = area

  let columnMap = wm.fixedColumnMap(oldWidth, newWidth)

  # Scale all windows proportionally, keeping fixed-width columns
  for window in wm.windows.mitems:
    let
      oldX = window.viewport.x
      oldEnd = oldX + window.viewport.width
    if columnMap.len > 0 and oldEnd <= oldWidth:
      window.viewport.x = mappedX(columnMap, oldX)
      window.viewport.width = max(1, columnMap[oldEnd] - window.viewport.x)
    else:
      window.viewport.width = int(window.viewport.width.float * widthRatio)
      window.viewport.x = int(window.viewport.x.float * widthRatio)
    window.viewport.height = int(window.viewport.height.float * heightRatio)
    # A window placed by hand above the area starts at its top.
    window.viewport.y =
      area.top + int(max(0, window.viewport.y - old.top).float * heightRatio)

    # Clamp viewport scroll positions
    if window.viewport.topLine >= window.buffer.len:
      window.viewport.resetViewportTop(max(0, window.buffer.len - 1))
    if window.cursor.line < window.viewport.topLine:
      window.viewport.resetViewportTop(window.cursor.line)

  # Horizontal groups (same y coordinate AND height, horizontally adjacent).
  # A kept fixed width goes first, then right to left: a window stops at its
  # right neighbor's final x, not a scaled x inside a fixed-width column.
  proc keepsFixedWidth(group: seq[int]): bool =
    group.len == 1 and wm.windows[group[0]].fixedWidth.isSome and
      wm.hasSideNeighbor(group[0])

  proc groupX(group: seq[int]): int =
    group.mapIt(wm.windows[it].viewport.x).min

  var orderedGroups = horizontalGroups
  orderedGroups.sort(
    proc(a, b: seq[int]): int =
      result = cmp(keepsFixedWidth(b), keepsFixedWidth(a))
      if result == 0:
        result = cmp(groupX(b), groupX(a))
  )
  for group in orderedGroups:
    wm.equalizeWidthsForResize(group, newWidth)

  # The horizontal pass can shift one member of a column (T-junction
  # corner): re-align each vertical group to its topmost member so the
  # vertical pass re-tiles a straight column.
  for group in verticalGroups:
    if group.len > 1:
      var sortedGroup = group
      sortedGroup.sort(
        proc(a, b: int): int =
          cmp(wm.windows[a].viewport.y, wm.windows[b].viewport.y)
      )
      let head = wm.windows[sortedGroup[0]]
      for idx in sortedGroup:
        let member = wm.windows[idx]
        let rightEdge = member.viewport.x + member.viewport.width
        wm.windows[idx].viewport.x = head.viewport.x
        # Align width to the head's, but never past the member's own row's
        # right edge: a row split further than the head's cannot spare the
        # head's width without covering its row-mates.
        wm.windows[idx].viewport.width =
          max(1, min(head.viewport.width, rightEdge - head.viewport.x))

  # Vertical groups (same x and width, vertically adjacent)
  for group in verticalGroups:
    wm.equalizeHeightsForResize(group, status)

  # After the heights: scaled rows can miss the neighbor they will share.
  wm.clipRightOverlaps()
  let keepsWidth = wm.keptWidths()
  wm.closeLeftGaps(keepsWidth)
  wm.closeRightGaps(keepsWidth, newWidth)
  # A column moved right whose left neighbor could not follow comes back.
  wm.closeLeftGaps(keepsWidth)

  # After the heights changed.
  wm.keepCursorsInView(status)
  wm.validateViewportInvariants()

proc moveAreaTop(wm: EditorWindowManager, top: int, status: WindowStatus): bool =
  ## Move the windows to start on row `top`, the bottom row unchanged: each
  ## window at the bottom of the area takes the difference, as Vim gives the
  ## tabline's row to or takes it from the last window of each column. False,
  ## moving nothing, when one would drop below its minimum height.
  let
    delta = top - wm.area.top
    bottom = wm.area.bottom
  for window in wm.windows:
    let v = window.viewport
    if v.y + v.height >= bottom and v.height - delta < minWindowHeight(status, true):
      return false
  for window in wm.windows:
    if window.viewport.y + window.viewport.height >= bottom:
      window.viewport.height -= delta
    window.viewport.y += delta
  wm.area.top = top
  true

proc fitArea*(wm: EditorWindowManager, area: WindowArea, status: WindowStatus) =
  ## Fit the windows to `area` when they tile another. A new top alone (the
  ## tab line shown or hidden) moves them and keeps their heights but at the
  ## bottom; any other change scales them (`resizeWindows`). With no area set
  ## yet, the windows are taken to tile `area` already.
  if area == wm.area:
    return
  if wm.area.width <= 0 or wm.area.height <= 0:
    wm.area = area
    return
  if area.width == wm.area.width and area.bottom == wm.area.bottom and
      wm.moveAreaTop(area.top, status):
    wm.keepCursorsInView(status)
    wm.validateViewportInvariants()
    return
  wm.resizeWindows(area, status)
