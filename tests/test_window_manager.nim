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

## Tests for window_manager.nim

import std/[unittest, options, os, strutils]
import pkg/results
import ../src/moepkg/window_manager {.all.}
import ../src/moepkg/[types, buffer, render_utils, logger]

proc createTestWindow(x, y, width, height: int, active = false): EditorWindow =
  ## Create a test window with specified viewport
  let buf = newTextBuffer()
  discard buf.insertText(BufferPosition(line: 0, column: 0), "Test content")
  EditorWindow(
    viewBuffer: buf,
    tabBufferId: buf.id,
    bufferIds: @[buf.id],
    viewport:
      ViewPort(topLine: 0, leftCell: 0, width: width, height: height, x: x, y: y),
    cursor: BufferPosition(line: 0, column: 0),
    active: active,
  )

proc createSingleWindowManager(width = 80, height = 24): EditorWindowManager =
  ## Create a window manager with a single window
  let wm = newEditorWindowManager()
  wm.windows.add(createTestWindow(0, 0, width, height, active = true))
  wm.activeWindowIndex = 0
  wm

proc resizeScreen(
    wm: EditorWindowManager,
    newWidth, newHeight, oldWidth, oldHeight: int,
    status: WindowStatus,
) =
  ## Scale windows laid out for an `oldWidth` x `oldHeight` screen with no tab
  ## line onto a `newWidth` x `newHeight` one.
  wm.area = windowArea(oldWidth, oldHeight, false)
  wm.resizeWindows(windowArea(newWidth, newHeight, false), status)

proc viewportsOverlap(a, b: ViewPort): bool =
  ## Independent overlap check: two axis-aligned rectangles overlap when
  ## both the x and y intervals intersect. Kept independent of the
  ## implementation's predicate so tests cannot mask an off-by-one.
  max(a.x, b.x) < min(a.x + a.width, b.x + b.width) and
    max(a.y, b.y) < min(a.y + a.height, b.y + b.height)

proc checkNoOverlappingWindows(wm: EditorWindowManager, allowTiny: bool = false) =
  ## Assert no pair of windows overlaps. allowTiny tolerates overlaps
  ## involving a 1-cell window (expected degradation on tiny screens).
  for i in 0 ..< wm.windows.len:
    for j in i + 1 ..< wm.windows.len:
      let
        a = wm.windows[i].viewport
        b = wm.windows[j].viewport
      let fullySized = a.width > 1 and a.height > 1 and b.width > 1 and b.height > 1
      check not (viewportsOverlap(a, b) and (not allowTiny or fullySized))

suite "EditorWindowManager - Constructor":
  test "newEditorWindowManager creates empty manager":
    let wm = newEditorWindowManager()

    check wm.windows.len == 0
    check wm.activeWindowIndex == 0

suite "EditorWindowManager - activeBuffer":
  test "activeBuffer returns buffer of active window":
    let wm = createSingleWindowManager()

    let buf = wm.activeBuffer()

    check buf.isSome
    check buf.get.len > 0

  test "activeBuffer returns none when no windows":
    let wm = newEditorWindowManager()

    let buf = wm.activeBuffer()

    check buf.isNone

  test "activeBuffer returns correct buffer with multiple windows":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = false))
    wm.windows.add(createTestWindow(41, 0, 39, 24, active = true))
    wm.activeWindowIndex = 1

    let buf = wm.activeBuffer()

    check buf.isSome
    check buf.get == wm.windows[1].buffer

suite "EditorWindowManager - Window Switching":
  test "switchToNextWindow with single window does nothing":
    let wm = createSingleWindowManager()

    wm.switchToNextWindow()

    check wm.activeWindowIndex == 0
    check wm.windows[0].active == true

  test "switchToNextWindow cycles through windows":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 24, active = false))
    wm.activeWindowIndex = 0

    wm.switchToNextWindow()

    check wm.activeWindowIndex == 1
    check wm.windows[0].active == false
    check wm.windows[1].active == true

  test "switchToNextWindow wraps around":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = false))
    wm.windows.add(createTestWindow(41, 0, 39, 24, active = true))
    wm.activeWindowIndex = 1

    wm.switchToNextWindow()

    check wm.activeWindowIndex == 0
    check wm.windows[0].active == true
    check wm.windows[1].active == false

  test "switchToPrevWindow with single window does nothing":
    let wm = createSingleWindowManager()

    wm.switchToPrevWindow()

    check wm.activeWindowIndex == 0
    check wm.windows[0].active == true

  test "switchToPrevWindow without a last accessed window does nothing":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = false))
    wm.windows.add(createTestWindow(41, 0, 39, 24, active = true))
    wm.activeWindowIndex = 1

    wm.switchToPrevWindow()

    check wm.activeWindowIndex == 1
    check wm.windows[1].active == true

  test "switchToPrevWindow returns to the last accessed window":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 26, 24, active = true))
    wm.windows.add(createTestWindow(27, 0, 26, 24))
    wm.windows.add(createTestWindow(54, 0, 26, 24))
    wm.activateWindow(0)
    wm.activateWindow(2)

    wm.switchToPrevWindow()

    check wm.activeWindowIndex == 0
    check wm.windows[0].active == true

  test "switchToPrevWindow toggles between the two last windows":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 26, 24, active = true))
    wm.windows.add(createTestWindow(27, 0, 26, 24))
    wm.windows.add(createTestWindow(54, 0, 26, 24))
    wm.activateWindow(0)
    wm.activateWindow(2)

    wm.switchToPrevWindow()
    wm.switchToPrevWindow()

    check wm.activeWindowIndex == 2

  test "switchToPrevWindow follows the window, not its index, after a swap":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 24))
    wm.activateWindow(0)
    let previous = wm.windows[0]
    wm.activateWindow(1)

    wm.swapWindows()
    wm.switchToPrevWindow()

    check wm.windows[wm.activeWindowIndex] == previous

  test "switchToPrevWindow does nothing after the last accessed window is gone":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 26, 24, active = true))
    wm.windows.add(createTestWindow(27, 0, 26, 24))
    wm.windows.add(createTestWindow(54, 0, 26, 24))
    wm.activateWindow(0)
    wm.activateWindow(2)

    # A window can be dropped without going through closeWindow (the file tree
    # pane does this), and the stale reference must not activate its successor.
    wm.windows.delete(0)
    wm.activeWindowIndex = 1

    wm.switchToPrevWindow()

    check wm.activeWindowIndex == 1

suite "EditorWindowManager - Directional Window Movement":
  proc createGridManager(): EditorWindowManager =
    ## 2x2 grid: 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 12, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 12))
    wm.windows.add(createTestWindow(0, 13, 40, 11))
    wm.windows.add(createTestWindow(41, 13, 39, 11))
    wm.activeWindowIndex = 0
    wm

  test "moveToWindowDirection with single window does nothing":
    let wm = createSingleWindowManager()

    check not wm.moveToWindowDirection(wdRight)
    check wm.activeWindowIndex == 0

  test "moveToWindowDirection moves right and left":
    let wm = createGridManager()

    check wm.moveToWindowDirection(wdRight)
    check wm.activeWindowIndex == 1
    check wm.windows[1].active

    check wm.moveToWindowDirection(wdLeft)
    check wm.activeWindowIndex == 0
    check wm.windows[0].active

  test "moveToWindowDirection moves down and up":
    let wm = createGridManager()

    check wm.moveToWindowDirection(wdDown)
    check wm.activeWindowIndex == 2

    check wm.moveToWindowDirection(wdUp)
    check wm.activeWindowIndex == 0

  test "moveToWindowDirection stays when there is no window in the direction":
    let wm = createGridManager()

    check not wm.moveToWindowDirection(wdLeft)
    check not wm.moveToWindowDirection(wdUp)
    check wm.activeWindowIndex == 0

  test "moveToWindowDirection keeps the column when moving vertically":
    let wm = createGridManager()
    wm.activateWindow(1)

    check wm.moveToWindowDirection(wdDown)
    check wm.activeWindowIndex == 3

  test "moveToWindowDirection picks the neighbour holding the cursor row":
    # Full-height window on the left, two stacked windows on the right.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 16))
    wm.windows.add(createTestWindow(41, 17, 39, 7))
    wm.activeWindowIndex = 0
    wm.windows[0].screenCursor = CursorPosition(x: 0, y: 20)

    check wm.moveToWindowDirection(wdRight)
    check wm.activeWindowIndex == 2

  test "moveToWindowDirection falls back to the largest overlap without a cursor row":
    # Cursor row 12 sits in no right window's rows (they start at 14).
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = true))
    wm.windows.add(createTestWindow(41, 14, 39, 4))
    wm.windows.add(createTestWindow(41, 19, 39, 5))
    wm.activeWindowIndex = 0
    wm.windows[0].screenCursor = CursorPosition(x: 0, y: 12)

    check wm.moveToWindowDirection(wdRight)
    check wm.activeWindowIndex == 2

  test "moveToWindowDirection stays when the candidate shares no rows":
    # Top-right and bottom-left windows only touch diagonally.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(41, 0, 39, 12, active = true))
    wm.windows.add(createTestWindow(0, 13, 40, 11))
    wm.activeWindowIndex = 0

    check not wm.moveToWindowDirection(wdLeft)
    check wm.activeWindowIndex == 0

  test "moveToWindowDirection picks the nearest window in the direction":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 20, 24))
    wm.windows.add(createTestWindow(21, 0, 20, 24))
    wm.windows.add(createTestWindow(42, 0, 20, 24, active = true))
    wm.activeWindowIndex = 2

    check wm.moveToWindowDirection(wdLeft)
    check wm.activeWindowIndex == 1

suite "EditorWindowManager - maximizeWindowHeight":
  proc createColumnManager(): EditorWindowManager =
    ## Three windows stacked in one column, single status line layout
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 7, active = true))
    wm.windows.add(createTestWindow(0, 8, 80, 7))
    wm.windows.add(createTestWindow(0, 16, 80, 8))
    wm.activeWindowIndex = 0
    wm

  test "maximizeWindowHeight with single window does nothing":
    let wm = createSingleWindowManager()

    wm.maximizeWindowHeight(wsBottomWindows)

    check wm.windows[0].viewport.height == 24

  test "maximizeWindowHeight grows the active window and shrinks the others":
    let wm = createColumnManager()
    let bottomEdge = wm.windows[^1].viewport.y + wm.windows[^1].viewport.height

    wm.maximizeWindowHeight(wsBottomWindows)

    # Non-active windows keep only their minimum (one content row plus the
    # status line the bottom window carries).
    check wm.windows[1].viewport.height == 1
    check wm.windows[2].viewport.height == 1 + StatusLineReserve
    check wm.windows[0].viewport.height > 7
    check wm.windows[0].viewport.y == 0
    check wm.windows[^1].viewport.y + wm.windows[^1].viewport.height == bottomEdge
    checkNoOverlappingWindows(wm)

  test "maximizeWindowHeight works for the bottom window":
    let wm = createColumnManager()
    wm.activateWindow(2)
    let bottomEdge = wm.windows[^1].viewport.y + wm.windows[^1].viewport.height

    wm.maximizeWindowHeight(wsBottomWindows)

    check wm.windows[0].viewport.height == 1
    check wm.windows[1].viewport.height == 1
    check wm.windows[2].viewport.height > 8
    check wm.windows[^1].viewport.y + wm.windows[^1].viewport.height == bottomEdge
    checkNoOverlappingWindows(wm)

  test "maximizeWindowHeight does not reserve bottom chrome above the screen bottom":
    # Left column stops well above the bottom; the full height right window
    # is the only one carrying the status and command line area.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 7, active = true))
    wm.windows.add(createTestWindow(0, 8, 40, 7))
    wm.windows.add(createTestWindow(41, 0, 39, 24))
    wm.activeWindowIndex = 0
    let bottomEdge = wm.windows[1].viewport.y + wm.windows[1].viewport.height

    wm.maximizeWindowHeight(wsBottomWindows)

    check wm.windows[1].viewport.height == 1
    check wm.windows[0].viewport.height == bottomEdge - 1 - WindowSeparatorHeight
    check wm.windows[1].viewport.y + wm.windows[1].viewport.height == bottomEdge
    checkNoOverlappingWindows(wm)

  test "maximizeWindowHeight reserves no status line when it is hidden":
    let wm = createColumnManager()

    wm.maximizeWindowHeight(wsNone)

    check wm.windows[1].viewport.height == 1
    check wm.windows[2].viewport.height == 1
    checkNoOverlappingWindows(wm)

  test "maximizeWindowHeight ignores windows outside the vertical group":
    # Side by side windows have no vertical group to redistribute.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 24))
    wm.activeWindowIndex = 0

    wm.maximizeWindowHeight(wsBottomWindows)

    check wm.windows[0].viewport.height == 24
    check wm.windows[1].viewport.height == 24

suite "EditorWindowManager - closeWindow":
  test "closeWindow returns true for last window":
    let wm = createSingleWindowManager()

    let shouldQuit = wm.closeWindow(wsBottomWindows)

    check shouldQuit == true
    check wm.windows.len == 1 # Window is NOT removed

  test "closeWindow removes window and returns false":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 24, active = false))
    wm.activeWindowIndex = 0

    let shouldQuit = wm.closeWindow(wsBottomWindows)

    check shouldQuit == false
    check wm.windows.len == 1

  test "closeWindow adjusts activeWindowIndex when closing last window":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = false))
    wm.windows.add(createTestWindow(41, 0, 39, 24, active = true))
    wm.activeWindowIndex = 1

    discard wm.closeWindow(wsBottomWindows)

    check wm.activeWindowIndex == 0

  test "closeWindow activates remaining window":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 24, active = false))
    wm.activeWindowIndex = 0

    discard wm.closeWindow(wsBottomWindows)

    check wm.windows.len == 1
    check wm.windows[0].active == true

suite "EditorWindowManager - closeWindow focus":
  proc row(): EditorWindowManager =
    ## Three windows side by side, the middle one active.
    result = newEditorWindowManager()
    result.windows.add(createTestWindow(0, 0, 26, 24))
    result.windows.add(createTestWindow(27, 0, 26, 24, active = true))
    result.windows.add(createTestWindow(54, 0, 26, 24))
    result.activeWindowIndex = 1

  proc column(): EditorWindowManager =
    ## Three stacked windows, the middle one active.
    result = newEditorWindowManager()
    result.windows.add(createTestWindow(0, 0, 80, 7))
    result.windows.add(createTestWindow(0, 8, 80, 7, active = true))
    result.windows.add(createTestWindow(0, 16, 80, 7))
    result.activeWindowIndex = 1

  test "the next window by default":
    for wm in [row(), column()]:
      let next = wm.windows[2]
      discard wm.closeWindow(wsBottomWindows)
      check wm.windows[wm.activeWindowIndex] == next
      check next.active

  test "the previous window with splitRight / splitBelow":
    let r = row()
    let left = r.windows[0]
    discard r.closeWindow(wsBottomWindows, splitRight = true)
    check r.windows[r.activeWindowIndex] == left

    let c = column()
    let above = c.windows[0]
    discard c.closeWindow(wsBottomWindows, splitBelow = true)
    check c.windows[c.activeWindowIndex] == above

  test "each way reads only its own setting, as in Vim":
    let r = row()
    let right = r.windows[2]
    discard r.closeWindow(wsBottomWindows, splitBelow = true)
    check r.windows[r.activeWindowIndex] == right

    let c = column()
    let below = c.windows[2]
    discard c.closeWindow(wsBottomWindows, splitRight = true)
    check c.windows[c.activeWindowIndex] == below

  test "the other side when there is none on that side":
    let wm = row()
    wm.activeWindowIndex = 0
    let next = wm.windows[1]
    discard wm.closeWindow(wsBottomWindows, splitRight = true)
    check wm.windows[wm.activeWindowIndex] == next

  test "a fixed-width sidebar does not take the space nor the focus":
    # Vim's win_altframe skips a 'winfixwidth' frame.
    let wm = newEditorWindowManager()
    let side = createTestWindow(0, 0, 20, 24)
    side.fixedWidth = some(20)
    wm.windows.add(side)
    wm.windows.add(createTestWindow(21, 0, 29, 24, active = true))
    wm.windows.add(createTestWindow(51, 0, 29, 24))
    wm.activeWindowIndex = 1
    let right = wm.windows[2]
    discard wm.closeWindow(wsBottomWindows, splitRight = true)
    check wm.windows[wm.activeWindowIndex] == right
    check side.viewport.width == 20

  test "a column beside it: its top window, as Vim does":
    for splitRight in [false, true]:
      let wm = newEditorWindowManager()
      wm.windows.add(createTestWindow(0, 0, 40, 24, active = true))
      wm.windows.add(createTestWindow(41, 0, 39, 12))
      wm.windows.add(createTestWindow(41, 13, 39, 11))
      wm.activeWindowIndex = 0
      wm.previousWindow = wm.windows[2]
      let top = wm.windows[1]
      discard wm.closeWindow(wsBottomWindows, splitRight = splitRight)
      check wm.windows[wm.activeWindowIndex] == top

  test "the window that took the space, not a same-width one elsewhere":
    # N | T over N2 | B: the space of N goes down to N2, so the focus does too.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 11, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 11))
    wm.windows.add(createTestWindow(0, 12, 40, 12))
    wm.windows.add(createTestWindow(41, 12, 39, 12))
    wm.activeWindowIndex = 0
    let below = wm.windows[2]
    discard wm.closeWindow(wsBottomWindows)
    check wm.windows[wm.activeWindowIndex] == below
    check below.viewport.y == 0

  test "the previous window stays when the focus goes elsewhere":
    # A | B | C, C -> B, close B with splitRight: the focus goes to A and
    # Ctrl-w p still goes to C, as in Vim.
    let wm = row()
    let
      left = wm.windows[0]
      right = wm.windows[2]
    wm.previousWindow = right
    discard wm.closeWindow(wsBottomWindows, splitRight = true)
    check wm.windows[wm.activeWindowIndex] == left
    check wm.previousWindow == right

  test "a long row: the next window, though it hardly moves":
    let wm = newEditorWindowManager()
    for k in 0 ..< 10:
      wm.windows.add(createTestWindow(k * 8, 0, 7, 24))
    wm.activeWindowIndex = 8
    wm.windows[8].active = true
    let next = wm.windows[9]
    discard wm.closeWindow(wsBottomWindows)
    check wm.windows[wm.activeWindowIndex] == next

  test "a column beside it takes the space without covering others":
    # C | A1/A2 | B, close B: A1 and A2 take it, C stays put.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 26, 24))
    wm.windows.add(createTestWindow(27, 0, 26, 12))
    wm.windows.add(createTestWindow(27, 13, 26, 11))
    wm.windows.add(createTestWindow(54, 0, 26, 24, active = true))
    wm.activeWindowIndex = 3
    let
      c = wm.windows[0]
      a1 = wm.windows[1]
      a2 = wm.windows[2]
    discard wm.closeWindow(wsBottomWindows)
    check wm.windows[wm.activeWindowIndex] == a1
    check c.viewport.x == 0 and c.viewport.width == 26
    check a1.viewport.x == 27 and a1.viewport.x + a1.viewport.width == 80
    check a2.viewport.x == 27 and a2.viewport.x + a2.viewport.width == 80

  test "a row below takes the space of the window above":
    # T over L | R over B, close T: L and R grow up, B stays put.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 7, active = true))
    wm.windows.add(createTestWindow(0, 8, 40, 7))
    wm.windows.add(createTestWindow(41, 8, 39, 7))
    wm.windows.add(createTestWindow(0, 16, 80, 7))
    wm.activeWindowIndex = 0
    let
      l = wm.windows[1]
      r = wm.windows[2]
      bottom = wm.windows[3]
    discard wm.closeWindow(wsBottomWindows)
    check wm.windows[wm.activeWindowIndex] == l
    check l.viewport.y == 0 and r.viewport.y == 0
    check bottom.viewport.y == 16 and bottom.viewport.height == 7

  test "the window order does not decide it":
    # The list keeps the windows out of their screen order.
    let wm = row()
    let left = wm.windows[0]
    wm.windows = @[wm.windows[2], wm.windows[1], left]
    discard wm.closeWindow(wsBottomWindows, splitRight = true)
    check wm.windows[wm.activeWindowIndex] == left

suite "EditorWindowManager - Window Grouping":
  test "groupWindowsByY groups windows with same Y":
    let wm = newEditorWindowManager()
    # Two windows at y=0
    wm.windows.add(createTestWindow(0, 0, 40, 12))
    wm.windows.add(createTestWindow(41, 0, 39, 12))
    # One window at y=13
    wm.windows.add(createTestWindow(0, 13, 80, 11))

    let groups = wm.groupWindowsByY()

    check groups.len == 2
    # First group has windows at y=0
    check groups[0].len == 2
    # Second group has window at y=13
    check groups[1].len == 1

  test "groupWindowsByXAndWidth groups windows with same X and width":
    let wm = newEditorWindowManager()
    # Two windows at x=0, width=80
    wm.windows.add(createTestWindow(0, 0, 80, 12))
    wm.windows.add(createTestWindow(0, 13, 80, 11))

    let groups = wm.groupWindowsByXAndWidth()

    check groups.len == 1
    check groups[0].len == 2

  test "groupAdjacentWindowsHorizontally groups side-by-side windows":
    let wm = newEditorWindowManager()
    # Two horizontally adjacent windows
    wm.windows.add(createTestWindow(0, 0, 40, 24))
    wm.windows.add(createTestWindow(41, 0, 39, 24))

    let groups = wm.groupAdjacentWindowsHorizontally()

    check groups.len == 1
    check groups[0].len == 2

  test "groupAdjacentWindowsVertically groups stacked windows":
    let wm = newEditorWindowManager()
    # Two vertically adjacent windows
    wm.windows.add(createTestWindow(0, 0, 80, 12))
    wm.windows.add(createTestWindow(0, 13, 80, 11))

    let groups = wm.groupAdjacentWindowsVertically()

    check groups.len == 1
    check groups[0].len == 2

suite "EditorWindowManager - Equalize":
  test "equalizeWidthsInGroup with single window does nothing":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 24))

    wm.equalizeWidthsInGroup(@[0], 80, 0)

    check wm.windows[0].viewport.width == 80

  test "equalizeWidthsInGroup distributes width evenly":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows.add(createTestWindow(31, 0, 49, 24))

    wm.equalizeWidthsInGroup(@[0, 1], 80, 0)

    # With separator width of 1, total available = 80 - 1 = 79
    # Each window gets 79 / 2 = 39
    check wm.windows[0].viewport.width == 39
    # Last window gets remaining
    check wm.windows[1].viewport.width == 80 - 39 - 1

  test "equalizeHeightsInGroup with single window does nothing":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 24))

    wm.equalizeHeightsInGroup(@[0], 24, 0, wsBottomWindows)

    check wm.windows[0].viewport.height == 24

  test "equalizeHeightsInGroup distributes height evenly":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 10))
    wm.windows.add(createTestWindow(0, 11, 80, 13))

    wm.equalizeHeightsInGroup(@[0, 1], 24, 0, wsBottomWindows)

    # Heights should be roughly equal after equalization
    check wm.windows[0].viewport.y == 0
    check wm.windows[1].viewport.y > 0

suite "EditorWindowManager - Vertical Split":
  test "vsplit creates two side-by-side windows":
    let wm = createSingleWindowManager(80, 24)

    let result = wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )

    check result.isOk
    check wm.windows.len == 2
    check wm.activeWindowIndex == 0 # New window is active (inserted before original)

    # Windows should be side by side
    check wm.windows[0].viewport.x == 0
    check wm.windows[1].viewport.x > wm.windows[0].viewport.width

  test "vsplit without filename shares buffer":
    let wm = createSingleWindowManager()
    let originalBuffer = wm.windows[0].buffer

    let result = wm.vsplit(
      originalBuffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )

    check result.isOk
    check result.get == originalBuffer
    check wm.windows[1].buffer == originalBuffer

  test "vsplit deactivates original window":
    let wm = createSingleWindowManager()
    check wm.windows[0].active == true

    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )

    check wm.windows[0].active == true # New window (left) is active
    check wm.windows[1].active == false # Original window (right) is inactive

suite "EditorWindowManager - Horizontal Split":
  test "hsplit creates two stacked windows":
    let wm = createSingleWindowManager(80, 24)

    let result = wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )

    check result.isOk
    check wm.windows.len == 2
    check wm.activeWindowIndex == 0 # New window is active (inserted before original)

    # Windows should be stacked
    check wm.windows[0].viewport.y == 0
    check wm.windows[1].viewport.y > wm.windows[0].viewport.height

  test "hsplit without filename shares buffer":
    let wm = createSingleWindowManager()
    let originalBuffer = wm.windows[0].buffer

    let result = wm.hsplit(
      originalBuffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )

    check result.isOk
    check result.get == originalBuffer

  test "hsplit deactivates original window":
    let wm = createSingleWindowManager()
    check wm.windows[0].active == true

    discard wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )

    check wm.windows[0].active == true # New window (top) is active
    check wm.windows[1].active == false # Original window (bottom) is inactive

  test "hsplit with multiStatusLine":
    let wm = createSingleWindowManager(80, 24)

    let result = wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsEveryWindow,
    )

    check result.isOk
    check wm.windows.len == 2

  test "hsplit with extremely small terminal height (single status line)":
    let wm = createSingleWindowManager(80, 2)
    let result = wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )
    check result.isOk
    check wm.windows.len == 2
    for i, win in wm.windows:
      check win.viewport.height >= 0

  test "hsplit with extremely small terminal height (multi status line)":
    let wm = createSingleWindowManager(80, 3)
    let result = wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsEveryWindow,
    )
    check result.isOk
    check wm.windows.len == 2
    for i, win in wm.windows:
      check win.viewport.height >= 0

suite "EditorWindowManager - vsplitWithBuffer":
  test "vsplitWithBuffer uses provided buffer":
    let wm = createSingleWindowManager()
    let newBuf = newTextBuffer()
    discard newBuf.insertText(BufferPosition(line: 0, column: 0), "New buffer content")

    let result = wm.vsplitWithBuffer(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      newBuf,
    )

    check result.isOk
    check result.get == newBuf
    check wm.windows[0].buffer == newBuf

  test "right opens the window right of the active one":
    let wm = createSingleWindowManager()
    let
      old = wm.windows[0]
      newBuf = newTextBuffer()

    check wm.vsplitWithBuffer(
      old.buffer, old.viewport, BufferPosition(line: 0, column: 0), newBuf, right = true
    ).isOk

    check wm.windows[0] == old
    check wm.windows[1].buffer == newBuf
    check wm.activeWindowIndex == 1
    check wm.windows[1].active
    check not old.active
    check old.viewport.x == 0
    check old.viewport.x + old.viewport.width < wm.windows[1].viewport.x

suite "EditorWindowManager - rows between stacked windows":
  proc splitGap(status: WindowStatus): int =
    let wm = createSingleWindowManager(80, 23)
    check wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      status,
    ).isOk
    let top = wm.windows[0].viewport
    wm.windows[1].viewport.y - (top.y + top.height)

  test "a separator row without a status line per window":
    check splitGap(wsBottomWindows) == WindowSeparatorHeight
    check splitGap(wsNone) == WindowSeparatorHeight

  test "no separator when each window ends in its own status line":
    check splitGap(wsEveryWindow) == 0

  test "resize evens a group that stops above a wider window":
    # Neither window of the group has a status row: only C reaches the bottom.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 10))
    wm.windows.add(createTestWindow(0, 11, 40, 10))
    wm.windows.add(createTestWindow(41, 0, 39, 21))
    wm.windows.add(createTestWindow(0, 22, 80, 1))
    wm.area = windowArea(80, 24, false)
    wm.equalizeHeightsForResize(@[0, 1], wsBottomWindows)
    check wm.windows[0].viewport.height == wm.windows[1].viewport.height

suite "EditorWindowManager - resizeWindows scales the window area":
  test "a window at the end of the area stays off the command row":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 21))
    wm.windows.add(createTestWindow(0, 22, 80, 1))
    wm.resizeScreen(80, 12, 80, 24, wsBottomWindows)
    for window in wm.windows:
      check window.viewport.y + window.viewport.height <=
        windowArea(80, 12, false).bottom

  test "a window narrower than the group below it keeps out of the command row":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 21))
    wm.windows.add(createTestWindow(41, 0, 39, 21))
    wm.windows.add(createTestWindow(0, 22, 80, 1))
    wm.resizeScreen(80, 12, 80, 24, wsBottomWindows)
    for window in wm.windows:
      check window.viewport.y + window.viewport.height <=
        windowArea(80, 12, false).bottom

suite "EditorWindowManager - fitArea":
  test "showing the tab line moves stacked windows below it, the bottom one giving the row":
    # Two windows, 11 and 12 rows with the separator, over a 24-row screen.
    let wm = newEditorWindowManager()
    wm.area = windowArea(80, 24, false)
    wm.windows.add(createTestWindow(0, 0, 80, 11, active = true))
    wm.windows.add(createTestWindow(0, 12, 80, 11))
    wm.fitArea(windowArea(80, 24, true), wsBottomWindows)
    check wm.area == windowArea(80, 24, true)
    check wm.windows[0].viewport.y == 1
    check wm.windows[0].viewport.height == 11
    check wm.windows[1].viewport.y == 13
    check wm.windows[1].viewport.height == 10
    checkNoOverlappingWindows(wm)

  test "hiding the tab line gives the row back to the bottom windows":
    let wm = newEditorWindowManager()
    wm.area = windowArea(80, 24, true)
    wm.windows.add(createTestWindow(0, 1, 40, 22, active = true))
    wm.windows.add(createTestWindow(41, 1, 39, 10))
    wm.windows.add(createTestWindow(41, 12, 39, 11))
    wm.fitArea(windowArea(80, 24, false), wsBottomWindows)
    check wm.windows[0].viewport.y == 0
    check wm.windows[0].viewport.height == 23
    check wm.windows[1].viewport.y == 0
    check wm.windows[1].viewport.height == 10
    check wm.windows[2].viewport.y == 11
    check wm.windows[2].viewport.height == 12
    checkNoOverlappingWindows(wm)

  test "a bottom window at its minimum height has the column scaled instead":
    let wm = newEditorWindowManager()
    wm.area = windowArea(80, 24, false)
    wm.windows.add(createTestWindow(0, 0, 80, 20, active = true))
    wm.windows.add(createTestWindow(0, 21, 80, 2))
    wm.fitArea(windowArea(80, 24, true), wsBottomWindows)
    check wm.windows[0].viewport.y == 1
    check wm.windows[1].viewport.height >= 2
    check findMaxBottomY(wm.windows) == wm.area.bottom
    checkNoOverlappingWindows(wm)

  test "a resize keeps the windows below the tab line":
    let wm = newEditorWindowManager()
    wm.area = windowArea(80, 24, true)
    wm.windows.add(createTestWindow(0, 1, 80, 10, active = true))
    wm.windows.add(createTestWindow(0, 12, 80, 11))
    wm.fitArea(windowArea(100, 40, true), wsBottomWindows)
    check wm.windows[0].viewport.y == 1
    check findMaxBottomY(wm.windows) == windowArea(100, 40, true).bottom
    checkNoOverlappingWindows(wm)

  test "windows that tile nothing yet take the area as it is":
    let wm = createSingleWindowManager(80, 23)
    wm.fitArea(windowArea(100, 40, false), wsBottomWindows)
    check wm.area == windowArea(100, 40, false)
    check wm.windows[0].viewport.width == 80

suite "EditorWindowManager - a split stays in its column":
  proc splitActive(wm: EditorWindowManager, status: WindowStatus) =
    let active = wm.windows[wm.activeWindowIndex]
    check wm.hsplit(active.buffer, active.viewport, active.cursor, status).isOk

  for status in [wsBottomWindows, wsEveryWindow]:
    test "splitting a one-row window keeps off the command row, " & $status:
      let wm = newEditorWindowManager()
      wm.windows.add(createTestWindow(0, 0, 80, 22))
      wm.windows.add(createTestWindow(0, 22, 80, 1, active = true))
      wm.activeWindowIndex = 1
      wm.splitActive(status)
      check findMaxBottomY(wm.windows) == 23

  test "room for a split counts each window's status line":
    let wm = createSingleWindowManager(80, 3)
    check wm.roomForHsplit(wsEveryWindow).isErr
    check wm.roomForHsplit(wsBottomWindows).isOk
    wm.windows[0].viewport.height = 4
    check wm.roomForHsplit(wsEveryWindow).isOk

  test "room for a split counts the windows already in the column":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 2))
    wm.windows.add(createTestWindow(0, 2, 80, 2, active = true))
    wm.activeWindowIndex = 1
    check wm.roomForHsplit(wsEveryWindow).isErr
    wm.windows[1].viewport.height = 4
    check wm.roomForHsplit(wsEveryWindow).isOk

  test "the separator gives way to the bottom window's text row":
    let wm = createSingleWindowManager(80, 3)
    wm.splitActive(wsBottomWindows)
    check wm.windows[0].viewport.height == 1
    check wm.windows[1].viewport.y == 1
    check wm.windows[1].viewport.height == 2

suite "EditorWindowManager - height changes keep a text row":
  proc stacked(topHeight, bottomHeight: int): EditorWindowManager =
    result = newEditorWindowManager()
    result.windows.add(createTestWindow(0, 0, 80, topHeight, active = true))
    result.windows.add(createTestWindow(0, topHeight, 80, bottomHeight))

  test "growing stops at the neighbour's status row":
    let wm = stacked(21, 2)
    wm.increaseWindowHeight(wsEveryWindow)
    check wm.windows[1].viewport.height == 2

  test "shrinking stops at the active window's status row":
    let wm = stacked(2, 21)
    wm.decreaseWindowHeight(wsEveryWindow)
    check wm.windows[0].viewport.height == 2

suite "EditorWindowManager - hsplitWithBuffer":
  test "hsplitWithBuffer uses provided buffer":
    let wm = createSingleWindowManager()
    let newBuf = newTextBuffer()
    discard newBuf.insertText(BufferPosition(line: 0, column: 0), "New buffer content")

    let result = wm.hsplitWithBuffer(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      newBuf,
      wsBottomWindows,
    )

    check result.isOk
    check result.get == newBuf
    check wm.windows[0].buffer == newBuf

  test "below opens the window below the active one":
    let wm = createSingleWindowManager()
    let
      old = wm.windows[0]
      top = old.viewport.y
      newBuf = newTextBuffer()

    check wm.hsplitWithBuffer(
      old.buffer,
      old.viewport,
      BufferPosition(line: 0, column: 0),
      newBuf,
      wsBottomWindows,
      below = true,
    ).isOk

    check wm.windows[0] == old
    check wm.windows[1].buffer == newBuf
    check wm.activeWindowIndex == 1
    check wm.windows[1].active
    check old.viewport.y == top
    check old.viewport.y + old.viewport.height <= wm.windows[1].viewport.y

  test "hsplitWithBuffer with extremely small terminal height (single status line)":
    let wm = createSingleWindowManager(80, 2)
    let newBuf = newTextBuffer()
    let result = wm.hsplitWithBuffer(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      newBuf,
      wsBottomWindows,
    )
    check result.isOk
    check wm.windows.len == 2
    for i, win in wm.windows:
      check win.viewport.height >= 0

  test "hsplitWithBuffer with extremely small terminal height (multi status line)":
    let wm = createSingleWindowManager(80, 3)
    let newBuf = newTextBuffer()
    let result = wm.hsplitWithBuffer(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      newBuf,
      wsEveryWindow,
    )
    check result.isOk
    check wm.windows.len == 2
    for i, win in wm.windows:
      check win.viewport.height >= 0

suite "EditorWindowManager - resizeWindows":
  test "resizeWindows with invalid dimensions does nothing":
    let wm = createSingleWindowManager(80, 24)
    let originalWidth = wm.windows[0].viewport.width

    wm.resizeScreen(0, 0, 80, 24, wsBottomWindows)

    check wm.windows[0].viewport.width == originalWidth

  test "resizeWindows scales single window":
    let wm = createSingleWindowManager(80, 24)

    wm.resizeScreen(160, 48, 80, 24, wsBottomWindows)

    # Window should be scaled proportionally
    check wm.windows[0].viewport.width > 80
    check wm.windows[0].viewport.height > 24

  test "resizeWindows shrinks windows":
    let wm = createSingleWindowManager(80, 24)

    wm.resizeScreen(40, 12, 80, 24, wsBottomWindows)

    # Window should be scaled down
    check wm.windows[0].viewport.width <= 80
    check wm.windows[0].viewport.height <= 24

  test "resizeWindows handles multiple windows":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 24, active = false))

    wm.resizeScreen(160, 48, 80, 24, wsBottomWindows)

    # Both windows should be resized
    check wm.windows[0].viewport.width > 0
    check wm.windows[1].viewport.width > 0

  test "resizeWindows clamps topLine to buffer size":
    let wm = createSingleWindowManager(80, 24)
    wm.windows[0].viewport.topLine = 100 # Beyond buffer size

    wm.resizeScreen(80, 24, 80, 24, wsBottomWindows)

    check wm.windows[0].viewport.topLine < wm.windows[0].buffer.len

  test "vsplit layout survives large upscale without overlap":
    # Regression test: integer truncation during ratio-scaling used to
    # widen the separator gap beyond the ±1 adjacency tolerance, so the
    # windows were no longer grouped and each was stretched to the full
    # screen width (visible when startup splits from `moe file1 file2`
    # were rescaled from the default 80x20 to the real terminal size).
    let wm = newEditorWindowManager()
    # Geometry produced by vsplit at the default 80x20 screen size
    wm.windows.add(createTestWindow(0, 0, 39, 20))
    wm.windows.add(createTestWindow(40, 0, 40, 20, active = true))
    wm.activeWindowIndex = 1

    wm.resizeScreen(180, 45, 80, 20, wsBottomWindows)

    let
      left = wm.windows[0]
      right = wm.windows[1]
    # No overlap and full-width tiling
    check left.viewport.x == 0
    check right.viewport.x >= left.viewport.x + left.viewport.width
    check right.viewport.x + right.viewport.width == 180
    # Roughly equal widths
    check abs(left.viewport.width - right.viewport.width) <= WindowSeparatorWidth + 1
    # Both span the full height above the command line
    for win in [left, right]:
      check win.viewport.y == 0
      check win.viewport.height == 45 - StatusLineReserve

  test "hsplit layout survives large upscale without overlap":
    let wm = newEditorWindowManager()
    # Geometry produced by hsplit at the default 80x20 screen size
    wm.windows.add(createTestWindow(0, 0, 80, 9, active = true))
    wm.windows.add(createTestWindow(0, 10, 80, 10))
    wm.activeWindowIndex = 0

    wm.resizeScreen(180, 45, 80, 20, wsBottomWindows)

    let
      top = wm.windows[0]
      bottom = wm.windows[1]
    # No overlap and full-height tiling above the command line row
    check top.viewport.y == 0
    check bottom.viewport.y >= top.viewport.y + top.viewport.height
    check bottom.viewport.y + bottom.viewport.height == 45 - StatusLineReserve
    # Both span the full width
    for win in [top, bottom]:
      check win.viewport.x == 0
      check win.viewport.width == 180

  test "downscale keeps vsplit windows tiled":
    let wm = newEditorWindowManager()
    # Even tiling at 180x45
    wm.windows.add(createTestWindow(0, 0, 89, 44))
    wm.windows.add(createTestWindow(90, 0, 90, 44, active = true))
    wm.activeWindowIndex = 1

    wm.resizeScreen(100, 30, 180, 45, wsBottomWindows)

    let
      left = wm.windows[0]
      right = wm.windows[1]
    check left.viewport.x == 0
    check right.viewport.x >= left.viewport.x + left.viewport.width
    check right.viewport.x + right.viewport.width == 100
    for win in [left, right]:
      check win.viewport.y == 0
      check win.viewport.height == 30 - StatusLineReserve

  test "tall-left + stacked-right upscale keeps neighbors visible":
    # Regression: equalizeWidthsForResize used to stretch single-element
    # groups to newWidth, overlapping mismatched-height right neighbors.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 20, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 10))
    wm.windows.add(createTestWindow(41, 11, 39, 9))
    wm.activeWindowIndex = 0

    wm.resizeScreen(180, 45, 80, 20, wsBottomWindows)

    let
      tall = wm.windows[0]
      top = wm.windows[1]
      bot = wm.windows[2]
    check tall.viewport.x == 0
    check tall.viewport.x + tall.viewport.width <= top.viewport.x
    check tall.viewport.x + tall.viewport.width <= bot.viewport.x
    check top.viewport.x + top.viewport.width == 180
    check bot.viewport.x + bot.viewport.width == 180

suite "EditorWindowManager - Layout invariants (S10)":
  test "equalizeWidthsInGroup keeps widths positive when fixed widths overflow":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 49, 24))
    wm.activeWindowIndex = 1

    # fixedWidth + separator exceeds totalWidth: the flex window must stay positive
    wm.equalizeWidthsInGroup(@[0, 1], 30, 0)

    check wm.windows[1].viewport.width >= 1
    # The clamped 1-cell window must not stick out past the group's right end
    check wm.windows[1].viewport.x + wm.windows[1].viewport.width <= 30

  test "equalizeWidthsForResize keeps widths positive when fixed widths overflow":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 49, 24))
    wm.activeWindowIndex = 1

    wm.equalizeWidthsForResize(@[0, 1], 30)

    check wm.windows[1].viewport.width >= 1

  test "resize shifts flex windows right of an oversized fixed-width window":
    # FileTree + split right column at 60 cols: the right column's scaled x
    # lands inside the FileTree span; shift the flex windows right of it.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24, active = true))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 49, 12))
    wm.windows.add(createTestWindow(31, 13, 49, 11))
    wm.activeWindowIndex = 0

    wm.resizeScreen(60, 24, 80, 24, wsBottomWindows)

    # The fixed window keeps its width; both flex windows move right of it
    check wm.windows[0].viewport.width == 30
    check wm.windows[1].viewport.x >= 31
    check wm.windows[2].viewport.x >= 31
    check wm.windows[1].viewport.x + wm.windows[1].viewport.width <= 60
    check wm.windows[2].viewport.x + wm.windows[2].viewport.width <= 60
    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
    checkNoOverlappingWindows(wm)

  for (oldWidth, newWidth) in [(80, 120), (80, 60), (80, 20)]:
    test "resize fills " & $newWidth & " columns with a lone fixed-width window":
      let wm = newEditorWindowManager()
      wm.windows.add(createTestWindow(0, 0, oldWidth, 24, active = true))
      wm.windows[0].fixedWidth = some(30)
      wm.activeWindowIndex = 0

      wm.resizeScreen(newWidth, 24, oldWidth, 24, wsBottomWindows)

      check wm.windows[0].viewport.x == 0
      check wm.windows[0].viewport.width == newWidth

  for status in [wsBottomWindows, wsEveryWindow]:
    for fixedOnTop in [true, false]:
      test "resize fills the width with a fixed-width window stacked with another, " &
        $status & (if fixedOnTop: ", fixed on top" else: ", fixed below"):
        let
          below = 11 + windowSeparatorRows(status)
          wm = newEditorWindowManager()
        wm.windows.add(createTestWindow(0, 0, 100, 11, active = true))
        wm.windows.add(createTestWindow(0, below, 100, 11))
        let fixed = if fixedOnTop: 0 else: 1
        wm.windows[fixed].fixedWidth = some(30)
        wm.activeWindowIndex = 0

        wm.resizeScreen(120, 24, 100, 24, status)

        for win in wm.windows:
          check win.viewport.x == 0
          check win.viewport.width == 120
        checkNoOverlappingWindows(wm)

  for newWidth in [120, 80]:
    test "resize keeps a full-width window under a split row, wsEveryWindow, " &
      $newWidth & " columns":
      # :sp then :vs: the bottom window touches both top windows.
      let wm = newEditorWindowManager()
      wm.windows.add(createTestWindow(0, 0, 50, 11, active = true))
      wm.windows.add(createTestWindow(51, 0, 49, 11))
      wm.windows.add(createTestWindow(0, 11, 100, 12))
      wm.activeWindowIndex = 0

      wm.resizeScreen(newWidth, 24, 100, 24, wsEveryWindow)

      check wm.windows[2].viewport.x == 0
      check wm.windows[2].viewport.width == newWidth
      check wm.windows[0].viewport.y + wm.windows[0].viewport.height ==
        wm.windows[2].viewport.y
      check wm.windows[1].viewport.x + wm.windows[1].viewport.width == newWidth
      checkNoOverlappingWindows(wm)

    test "resize keeps a split row under a full-width window, wsEveryWindow, " &
      $newWidth & " columns":
      # The left window of the row below touches the full-width window.
      let wm = newEditorWindowManager()
      wm.windows.add(createTestWindow(0, 0, 100, 11, active = true))
      wm.windows.add(createTestWindow(0, 11, 50, 12))
      wm.windows.add(createTestWindow(51, 11, 49, 6))
      wm.windows.add(createTestWindow(51, 17, 49, 6))
      wm.activeWindowIndex = 0

      wm.resizeScreen(newWidth, 24, 100, 24, wsEveryWindow)

      check wm.windows[0].viewport.width == newWidth
      check wm.windows[1].viewport.x == 0
      check wm.windows[1].viewport.width > 1
      for i in [2, 3]:
        check wm.windows[i].viewport.x ==
          wm.windows[1].viewport.x + wm.windows[1].viewport.width + 1
        check wm.windows[i].viewport.x + wm.windows[i].viewport.width == newWidth
      checkNoOverlappingWindows(wm)

  for newWidth in [200, 120]:
    test "resize leaves no gap right of a fixed-width column, " & $newWidth & " columns":
      # Sidebar over an output window, an editor window right of them: the
      # editor takes the room the fixed-width column kept, as Vim.
      let wm = newEditorWindowManager()
      wm.windows.add(createTestWindow(0, 0, 30, 11))
      wm.windows[0].fixedWidth = some(30)
      wm.windows.add(createTestWindow(0, 12, 30, 11))
      wm.windows.add(createTestWindow(31, 0, 69, 23, active = true))
      wm.activeWindowIndex = 2

      wm.resizeScreen(newWidth, 24, 100, 24, wsBottomWindows)

      for i in [0, 1]:
        check wm.windows[i].viewport.x == 0
        check wm.windows[i].viewport.width == 30
      check wm.windows[2].viewport.x == 31
      check wm.windows[2].viewport.width == newWidth - 31
      checkNoOverlappingWindows(wm)

  test "growing and shrinking back restores a sidebar over an output window":
    # At 100 columns the editor's scaled x lands inside the fixed column.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 11))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(0, 12, 30, 11))
    wm.windows.add(createTestWindow(31, 0, 69, 23, active = true))
    wm.activeWindowIndex = 2

    wm.resizeScreen(200, 24, 100, 24, wsBottomWindows)
    wm.resizeScreen(100, 24, 200, 24, wsBottomWindows)

    for i in [0, 1]:
      check wm.windows[i].viewport.x == 0
      check wm.windows[i].viewport.width == 30
    check wm.windows[2].viewport.x == 31
    check wm.windows[2].viewport.width == 69
    checkNoOverlappingWindows(wm)

  test "growing and shrinking back keeps a window beside a fixed column at the edge":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 23))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 69, 11, active = true))
    wm.windows.add(createTestWindow(31, 12, 69, 11))
    wm.activeWindowIndex = 1

    wm.resizeScreen(200, 24, 100, 24, wsBottomWindows)
    wm.resizeScreen(100, 24, 200, 24, wsBottomWindows)

    for i in [1, 2]:
      check wm.windows[i].viewport.x == 31
      check wm.windows[i].viewport.width == 69
    checkNoOverlappingWindows(wm)

  test "resize moves a fixed-width column without growing it":
    # The fixed column right of another fixed window keeps its width; the
    # editor after it takes the room.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 20, 23))
    wm.windows[0].fixedWidth = some(20)
    wm.windows.add(createTestWindow(21, 0, 20, 11))
    wm.windows[1].fixedWidth = some(20)
    wm.windows.add(createTestWindow(21, 12, 20, 11))
    wm.windows.add(createTestWindow(42, 0, 58, 23, active = true))
    wm.activeWindowIndex = 3

    wm.resizeScreen(200, 24, 100, 24, wsBottomWindows)

    check wm.windows[0].viewport.width == 20
    for i in [1, 2]:
      check wm.windows[i].viewport.x == 21
      check wm.windows[i].viewport.width == 20
    check wm.windows[3].viewport.x == 42
    check wm.windows[3].viewport.width == 158
    checkNoOverlappingWindows(wm)

  for newWidth in [200, 120]:
    test "resize keeps a row split across two columns in its columns, " & $newWidth &
      " columns":
      # Rows 14..18 hold three windows of the same height: two in the left
      # column, one in the right. Spread as one row, the right one would
      # cross the column edge and overlap the left ones.
      let wm = newEditorWindowManager()
      wm.windows.add(createTestWindow(0, 0, 23, 3, active = true))
      wm.windows.add(createTestWindow(0, 3, 23, 11))
      wm.windows.add(createTestWindow(0, 14, 4, 5))
      wm.windows.add(createTestWindow(5, 14, 18, 5))
      wm.windows.add(createTestWindow(24, 0, 3, 11))
      wm.windows.add(createTestWindow(28, 0, 72, 11))
      wm.windows.add(createTestWindow(24, 11, 76, 3))
      wm.windows.add(createTestWindow(24, 14, 76, 5))
      wm.windows.add(createTestWindow(0, 19, 100, 4))
      wm.activeWindowIndex = 0

      wm.resizeScreen(newWidth, 24, 100, 24, wsEveryWindow)

      let columnEdge = wm.windows[1].viewport.x + wm.windows[1].viewport.width
      check wm.windows[3].viewport.x + wm.windows[3].viewport.width == columnEdge
      for i in [6, 7]:
        check wm.windows[i].viewport.x == columnEdge + 1
        check wm.windows[i].viewport.x + wm.windows[i].viewport.width == newWidth
      checkNoOverlappingWindows(wm)

  test "shrinking the height keeps a window clear of its right neighbor":
    # Scaled to 12 rows, window 6 lands in the gap between two windows of
    # the right column; the height pass then moves one of them into its rows.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 6, 2, active = true))
    wm.windows.add(createTestWindow(0, 3, 6, 6))
    wm.windows.add(createTestWindow(0, 10, 6, 2))
    wm.windows.add(createTestWindow(0, 13, 6, 10))
    wm.windows.add(createTestWindow(7, 0, 44, 9))
    wm.windows.add(createTestWindow(52, 0, 39, 9))
    wm.windows.add(createTestWindow(7, 10, 84, 4))
    wm.windows.add(createTestWindow(7, 15, 84, 8))
    wm.windows.add(createTestWindow(92, 0, 8, 3))
    wm.windows.add(createTestWindow(92, 4, 8, 6))
    wm.windows.add(createTestWindow(92, 11, 8, 12))
    wm.activeWindowIndex = 0

    wm.resizeScreen(100, 12, 100, 24, wsBottomWindows)

    for i in [6, 7]:
      check wm.windows[i].viewport.x == 7
      check wm.windows[i].viewport.width == 84
    checkNoOverlappingWindows(wm)

  for newWidth in [42, 50, 80]:
    test "shrinking shares the room right of a sidebar between its columns, " & $newWidth &
      " columns":
      let wm = newEditorWindowManager()
      wm.windows.add(createTestWindow(0, 0, 30, 23))
      wm.windows[0].fixedWidth = some(30)
      wm.windows.add(createTestWindow(31, 0, 34, 11, active = true))
      wm.windows.add(createTestWindow(31, 11, 34, 12))
      wm.windows.add(createTestWindow(66, 0, 34, 11))
      wm.windows.add(createTestWindow(66, 11, 34, 12))
      wm.activeWindowIndex = 1

      wm.resizeScreen(newWidth, 24, 100, 24, wsEveryWindow)

      let half = (newWidth - 30 - 2) div 2
      check wm.windows[0].viewport.width == 30
      for i in [1, 2]:
        check wm.windows[i].viewport.x == 31
        check wm.windows[i].viewport.width == half
      for i in [3, 4]:
        check wm.windows[i].viewport.x == 32 + half
        check wm.windows[i].viewport.x + wm.windows[i].viewport.width == newWidth
      checkNoOverlappingWindows(wm)

  test "growing leaves no gap right of a fixed window over a split row":
    # The row under the fixed window keeps the fixed column's width, as
    # Vim keeps a column frame holding a fixed-width window.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 34, 11))
    wm.windows.add(createTestWindow(0, 11, 34, 12))
    wm.windows.add(createTestWindow(35, 0, 30, 11))
    wm.windows[2].fixedWidth = some(30)
    wm.windows.add(createTestWindow(35, 11, 14, 12))
    wm.windows.add(createTestWindow(50, 11, 15, 12))
    wm.windows.add(createTestWindow(66, 0, 34, 23, active = true))
    wm.activeWindowIndex = 5

    wm.resizeScreen(200, 24, 100, 24, wsEveryWindow)

    let columnX = wm.windows[2].viewport.x
    check wm.windows[2].viewport.width == 30
    check wm.windows[3].viewport.x == columnX
    check wm.windows[4].viewport.x + wm.windows[4].viewport.width == columnX + 30
    check wm.windows[5].viewport.x == columnX + 31
    check wm.windows[5].viewport.x + wm.windows[5].viewport.width == 200
    checkNoOverlappingWindows(wm)

  test "shrinking and growing back separates a row squeezed onto one column":
    # At 51 columns windows 2 and 3 share x=50; the window above them must
    # not read as a column line between them.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 49, 10))
    wm.windows[0].fixedWidth = some(49)
    wm.windows.add(createTestWindow(50, 0, 50, 4, active = true))
    wm.windows.add(createTestWindow(50, 5, 24, 5))
    wm.windows.add(createTestWindow(75, 5, 25, 5))
    wm.windows.add(createTestWindow(0, 11, 100, 12))
    wm.activeWindowIndex = 1

    wm.resizeScreen(51, 24, 100, 24, wsBottomWindows)
    wm.resizeScreen(100, 24, 51, 24, wsBottomWindows)

    check wm.windows[2].viewport.x == 50
    check wm.windows[3].viewport.x ==
      wm.windows[2].viewport.x + wm.windows[2].viewport.width + 1
    check wm.windows[3].viewport.x + wm.windows[3].viewport.width == 100
    checkNoOverlappingWindows(wm)

  test "growing widens a column at the right edge stacked with a fixed window":
    # Window 4 matches the fixed window 5 below it but has nothing to its
    # right to take the room.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 24, 23, active = true))
    wm.windows.add(createTestWindow(25, 0, 24, 23))
    wm.windows[1].fixedWidth = some(24)
    wm.windows.add(createTestWindow(50, 0, 24, 11))
    wm.windows.add(createTestWindow(75, 0, 25, 11))
    wm.windows.add(createTestWindow(66, 11, 34, 6))
    wm.windows.add(createTestWindow(66, 17, 34, 6))
    wm.windows[5].fixedWidth = some(34)
    wm.activeWindowIndex = 0

    wm.resizeScreen(176, 42, 100, 24, wsEveryWindow)

    for i in [3, 4, 5]:
      check wm.windows[i].viewport.x + wm.windows[i].viewport.width == 176
    checkNoOverlappingWindows(wm)

  for newWidth in [120, 100]:
    test "resize leaves no gap right of a fixed column at the right edge, " & $newWidth &
      " columns":
      # The editor left of the column takes the room, as Vim gives it to a
      # window without a fixed width.
      let wm = newEditorWindowManager()
      wm.windows.add(createTestWindow(0, 0, 64, 23, active = true))
      wm.windows.add(createTestWindow(65, 0, 35, 11))
      wm.windows[1].fixedWidth = some(30)
      wm.windows.add(createTestWindow(65, 12, 35, 11))
      wm.activeWindowIndex = 0

      wm.resizeScreen(newWidth, 24, 100, 24, wsBottomWindows)

      check wm.windows[0].viewport.x == 0
      check wm.windows[0].viewport.width == newWidth - 31
      for i in [1, 2]:
        check wm.windows[i].viewport.x == newWidth - 30
        check wm.windows[i].viewport.width == 30
      checkNoOverlappingWindows(wm)

  test "shrinking below a sidebar's width and growing back restores it":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 49, 12, active = true))
    wm.windows.add(createTestWindow(31, 13, 49, 11))
    wm.activeWindowIndex = 1

    wm.resizeScreen(20, 24, 80, 24, wsBottomWindows)
    # The sidebar is cut back to leave the editor column one cell.
    check wm.windows[0].viewport.width == 18
    for i in [1, 2]:
      check wm.windows[i].viewport.x == 19
      check wm.windows[i].viewport.width == 1

    wm.resizeScreen(80, 24, 20, 24, wsBottomWindows)
    check wm.windows[0].viewport.width == 30
    for i in [1, 2]:
      check wm.windows[i].viewport.x == 31
      check wm.windows[i].viewport.width == 49
    checkNoOverlappingWindows(wm)

  test "resize shifts a flex group right of an oversized fixed-width window":
    # Same with a two-window flex group under the fixed window: the whole
    # group starts right of it.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24, active = true))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 25, 12))
    wm.windows.add(createTestWindow(57, 0, 23, 12))
    wm.activeWindowIndex = 0

    wm.resizeScreen(60, 24, 80, 24, wsBottomWindows)

    check wm.windows[1].viewport.x >= 31
    check wm.windows[2].viewport.x >= 31
    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
    checkNoOverlappingWindows(wm)

  test "resize keeps a nested T-junction column on screen":
    # A T-junction: the left column (one group) must stop at the right
    # column's differing height, or it extends over it and shoves it
    # off the screen edge.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 26, 12))
    wm.windows.add(createTestWindow(27, 0, 26, 12))
    wm.windows.add(createTestWindow(54, 0, 26, 4))
    wm.windows.add(createTestWindow(54, 5, 26, 7))
    wm.activeWindowIndex = 0

    wm.resizeScreen(60, 12, 80, 12, wsBottomWindows)

    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
      check win.viewport.x >= 0
      check win.viewport.x + win.viewport.width <= 60
    checkNoOverlappingWindows(wm)

  test "closing a unique-dimension column re-tiles with multi status lines":
    # The closeWindow fallback must keep the invariants on the
    # multiStatusLine path too (its height arithmetic differs).
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 50, 24, active = true))
    wm.windows.add(createTestWindow(51, 0, 49, 12))
    wm.windows.add(createTestWindow(51, 13, 49, 11))
    wm.activeWindowIndex = 0

    discard wm.closeWindow(wsEveryWindow)

    check wm.windows.len == 2
    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
      check win.viewport.x >= 0
      check win.viewport.y >= 0
    checkNoOverlappingWindows(wm)

  test "equalizeHeightsForResize keeps heights positive on tiny screens":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 10, active = true))
    wm.windows.add(createTestWindow(0, 11, 80, 10))
    wm.activeWindowIndex = 0

    # 2 rows on a 2-row screen: total content must not go negative
    wm.area = windowArea(80, 2, false)
    wm.equalizeHeightsForResize(@[0, 1], wsBottomWindows)

    for win in wm.windows:
      check win.viewport.height >= 1

  test "equalizeHeightsForResize stops a single window at a lower neighbor":
    # A single-element vertical group (gap exceeds the ±1 tolerance) must
    # stop at the lower neighbor instead of the screen bottom.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 10, active = true))
    wm.windows.add(createTestWindow(0, 12, 80, 10))
    wm.activeWindowIndex = 0

    wm.area = windowArea(80, 24, false)
    wm.equalizeHeightsForResize(@[0], wsBottomWindows)

    # Stops above the separator over the lower neighbor, not at the window area's
    # bottom: 12 (neighbor top) - 1 (separator)
    check wm.windows[0].viewport.height == 11

  test "closing a unique-dimension column re-tiles the rest (nested layout)":
    # :vsplit → right :split → left :q: the full-height left column matches
    # no remaining window; the fallback must reclaim its space.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 50, 24, active = true))
    wm.windows.add(createTestWindow(51, 0, 49, 12))
    wm.windows.add(createTestWindow(51, 13, 49, 11))
    wm.activeWindowIndex = 0

    discard wm.closeWindow(wsBottomWindows)

    check wm.windows.len == 2
    # Remaining windows span the full width: no dead space on the left
    check wm.windows[0].viewport.x == 0
    check wm.windows[1].viewport.x == 0
    check wm.windows[0].viewport.x + wm.windows[0].viewport.width == 100
    check wm.windows[1].viewport.x + wm.windows[1].viewport.width == 100
    # Stacked without overlap
    check wm.windows[0].viewport.y + wm.windows[0].viewport.height <=
      wm.windows[1].viewport.y

  test "closing a unique-dimension row re-tiles the rest (nested layout)":
    # :hsplit → bottom :vsplit → top :q: the full-width top row matches no
    # remaining window; the fallback reclaims its space.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 100, 12, active = true))
    wm.windows.add(createTestWindow(0, 13, 50, 11))
    wm.windows.add(createTestWindow(51, 13, 49, 11))
    wm.activeWindowIndex = 0

    discard wm.closeWindow(wsBottomWindows)

    check wm.windows.len == 2
    # Remaining windows span the full height: no dead space on top
    check wm.windows[0].viewport.y == 0
    check wm.windows[1].viewport.y == 0
    check wm.windows[0].viewport.y + wm.windows[0].viewport.height == 24
    check wm.windows[1].viewport.y + wm.windows[1].viewport.height == 24
    # Side by side without overlap
    check wm.windows[0].viewport.x + wm.windows[0].viewport.width <=
      wm.windows[1].viewport.x

  test "zero-height window still detects the right neighbor boundary":
    # A 0-height window must not swallow the right column; it bounds as one row tall.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 5, 40, 0, active = true))
    wm.windows.add(createTestWindow(41, 5, 39, 10))
    wm.activeWindowIndex = 0

    wm.equalizeWidthsForResize(@[0], 100)

    # Stops at the right column: 41 - 1 (separator) - 0 = 40
    check wm.windows[0].viewport.width == 40

  test "multi-window group with a zero-height head still bounds its width":
    # A group with a 0-row head must still detect the right neighbor in its band.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 0))
    wm.windows.add(createTestWindow(41, 0, 39, 12))
    wm.windows.add(createTestWindow(30, 0, 40, 10))
    wm.activeWindowIndex = 0

    wm.equalizeWidthsForResize(@[0, 1], 100)

    # Right boundary = 30: the group must not extend over the neighbor
    check wm.windows[0].viewport.x + wm.windows[0].viewport.width <= 30
    check wm.windows[1].viewport.x + wm.windows[1].viewport.width <= 30
    for win in wm.windows:
      check win.viewport.width >= 1

  test "a window stacked right above does not bound a group":
    # Without separator rows a window above touches the group's top; it
    # shares no row, so the group still fills the width.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 5, 40, 10))
    wm.windows.add(createTestWindow(41, 5, 39, 10))
    wm.windows.add(createTestWindow(30, 0, 20, 5))
    wm.activeWindowIndex = 0

    wm.equalizeWidthsForResize(@[0, 1], 100)

    check wm.windows[0].viewport.x == 0
    check wm.windows[1].viewport.x + wm.windows[1].viewport.width == 100

  test "continuous downscale keeps windows positive and non-overlapping":
    # Regression: ratio-scaling truncated a height-1 window to 0, which then
    # expanded to full width and overlapped the right column.
    let wm = newEditorWindowManager()
    # Tall-left + stacked-right (mismatched heights → single-element groups)
    wm.windows.add(createTestWindow(0, 0, 40, 20, active = true))
    wm.windows.add(createTestWindow(41, 0, 39, 10))
    wm.windows.add(createTestWindow(41, 11, 39, 9))
    wm.activeWindowIndex = 0

    var
      oldWidth = 80
      oldHeight = 20
    for newHeight in countdown(19, 3):
      wm.resizeScreen(60, newHeight, oldWidth, oldHeight, wsBottomWindows)
      oldWidth = 60
      oldHeight = newHeight
      for win in wm.windows:
        check win.viewport.width >= 1
        check win.viewport.height >= 1
      checkNoOverlappingWindows(wm)

  test "closing a window in a complex nested layout stacks the rest (last resort)":
    # No two windows share x/width or y/height and the closed window's dims
    # match none of them: only the vertical-stack fallback can re-tile the box.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 5))
    wm.windows.add(createTestWindow(31, 6, 25, 5))
    wm.windows.add(createTestWindow(57, 12, 20, 5))
    wm.windows.add(createTestWindow(0, 18, 77, 1, active = true))
    wm.activeWindowIndex = 3

    discard wm.closeWindow(wsBottomWindows)

    check wm.windows.len == 3
    # All windows stacked over the full bounding box (0,0)-(77,19)
    for win in wm.windows:
      check win.viewport.x == 0
      check win.viewport.width == 77
      check win.viewport.height >= 1
      check win.viewport.y >= 0
      check win.viewport.y + win.viewport.height <= 19
    # Stacked without overlap
    checkNoOverlappingWindows(wm)

  test "validateViewportInvariants detects non-positive dimensions":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 24))
    wm.windows.add(createTestWindow(0, 25, 0, 24))
    when defined(release):
      skip()
    else:
      expect AssertionDefect:
        wm.validateViewportInvariants()

  test "validateViewportInvariants detects overlapping windows":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24))
    wm.windows.add(createTestWindow(30, 0, 40, 24))
    when defined(release):
      skip()
    else:
      expect AssertionDefect:
        wm.validateViewportInvariants()

  test "validateViewportInvariants warns on windows outside the screen":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(-10, 0, 80, 24))
    let oldLogger = getGlobalLogger()
    let oldDir = getCurrentDir()
    # Per-process temp dir so the test cannot clobber a real ./moe-debug.log
    # or collide with parallel test processes.
    let logDir = getTempDir() / "moe-window-manager-log-" & $getCurrentProcessId()
    let logPath = logDir / "moe-debug.log"
    createDir(logDir)
    setCurrentDir(logDir)
    let newLogger = initLogger(LogLevel.Warn, enabled = true, clearOnStart = true)
    defer:
      # Close the logger first so its fd is not leaked.
      close(newLogger)
      setGlobalLogger(oldLogger)
      setCurrentDir(oldDir)
      removeFile(logPath)
      removeDir(logDir)
    setGlobalLogger(newLogger)
    # Area-bound violations are warn-only: no crash, but a log entry
    wm.area = windowArea(80, 24, false)
    wm.validateViewportInvariants()
    check fileExists(logPath)
    check readFile(logPath).contains("outside the window area")

  test "tiny screen keeps the last window out of the next band":
    # Regression: the non-last windows' 1-cell floor plus a separator row
    # used to push the last window into the band below; the separator row
    # must be dropped instead.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 8))
    wm.windows.add(createTestWindow(0, 9, 30, 8))
    wm.windows.add(createTestWindow(0, 16, 15, 8))
    wm.windows.add(createTestWindow(16, 16, 14, 8))
    wm.windows.add(createTestWindow(31, 0, 49, 24))
    wm.activeWindowIndex = 0

    wm.resizeScreen(80, 3, 80, 24, wsBottomWindows)

    # Windows 0..1 fit in rows 0..2 without a separator instead of shoving
    # window 1 into the band below at y == 2
    check wm.windows[1].viewport.y == 1
    check wm.windows[1].viewport.height == 1
    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
    checkNoOverlappingWindows(wm)

  test "resize keeps windows positive and non-overlapping with multi status lines":
    # Per-window status-line arithmetic must keep the same invariants on a tiny screen.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 10, active = true))
    wm.windows.add(createTestWindow(0, 11, 80, 10))
    wm.activeWindowIndex = 0

    wm.resizeScreen(80, 3, 80, 24, wsEveryWindow)

    check wm.windows[1].viewport.y + wm.windows[1].viewport.height <= 3
    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
    checkNoOverlappingWindows(wm)

  test "resize keeps the last flex window off the right column (group overflow)":
    # FileTree(30) | X | C/D: on a narrow screen the group overflows the
    # space before the right column, so the last flex window slides left
    # instead of being drawn over it.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 30, 24))
    wm.windows.add(createTestWindow(61, 0, 30, 12))
    wm.windows.add(createTestWindow(61, 13, 30, 11))
    wm.activeWindowIndex = 0

    wm.resizeScreen(47, 24, 90, 24, wsBottomWindows)

    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
      check win.viewport.x >= 0
      check win.viewport.x + win.viewport.width <= 47
    checkNoOverlappingWindows(wm)

  test "resize keeps a squeezed single window off its neighbors":
    # A squeezed single window: its scaled x lands inside the left neighbor
    # and the gap to the right column is too narrow, so it is pulled back
    # to the boundary.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 30, 12))
    wm.windows.add(createTestWindow(31, 13, 30, 11))
    wm.windows.add(createTestWindow(61, 0, 30, 24))
    wm.activeWindowIndex = 0

    wm.resizeScreen(47, 24, 90, 24, wsBottomWindows)

    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
      check win.viewport.x >= 0
      check win.viewport.x + win.viewport.width <= 47
    checkNoOverlappingWindows(wm)

  test "resize clamps a fixed-width member wider than the available space":
    # A fixed-width window wider than the screen must shrink so nothing
    # overlaps the right column.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 30, 24))
    wm.windows.add(createTestWindow(61, 0, 30, 12))
    wm.windows.add(createTestWindow(61, 13, 30, 11))
    wm.activeWindowIndex = 0

    wm.resizeScreen(30, 24, 90, 24, wsBottomWindows)

    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
      check win.viewport.x >= 0
      check win.viewport.x + win.viewport.width <= 30
    checkNoOverlappingWindows(wm)

  test "closing a unique-dimension column re-tiles a 2-row box":
    # The column fallback must drop the separator on a box too small to
    # hold it, so the last window stays inside the box.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 50, 2, active = true))
    wm.windows.add(createTestWindow(51, 0, 49, 1))
    wm.windows.add(createTestWindow(51, 1, 49, 1))
    wm.activeWindowIndex = 0

    discard wm.closeWindow(wsBottomWindows)

    check wm.windows.len == 2
    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
      check win.viewport.x == 0
      check win.viewport.width == 100
      check win.viewport.y >= 0
      check win.viewport.y + win.viewport.height <= 2
    checkNoOverlappingWindows(wm)

  test "closing a unique-dimension column re-tiles a 2-row box with multi status lines":
    # The multiStatusLine column fallback keeps the invariants on a box too
    # small for per-window status lines.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 50, 2, active = true))
    wm.windows.add(createTestWindow(51, 0, 49, 1))
    wm.windows.add(createTestWindow(51, 1, 49, 1))
    wm.activeWindowIndex = 0

    discard wm.closeWindow(wsEveryWindow)

    check wm.windows.len == 2
    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
      check win.viewport.x == 0
      check win.viewport.width == 100
      check win.viewport.y >= 0
      # Regression: an uncapped (content + status) height pushed the last
      # window below the 2-row box.
      check win.viewport.y + win.viewport.height <= 2
    checkNoOverlappingWindows(wm)

  test "resize keeps a vertical column from widening over a shorter row":
    # Regression: re-alignment copied the top member's width onto every
    # column member, widening a lower-left member over its row-mates.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 12))
    wm.windows.add(createTestWindow(41, 0, 39, 12))
    wm.windows.add(createTestWindow(0, 13, 40, 11))
    wm.windows.add(createTestWindow(41, 13, 19, 11))
    wm.windows.add(createTestWindow(61, 13, 19, 11))
    wm.activeWindowIndex = 0

    wm.resizeScreen(100, 24, 80, 24, wsBottomWindows)

    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
      check win.viewport.x >= 0
      check win.viewport.x + win.viewport.width <= 100
    # The lower-left member must stay inside its own 3-member row.
    check wm.windows[2].viewport.x + wm.windows[2].viewport.width <=
      wm.windows[3].viewport.x
    checkNoOverlappingWindows(wm)

  test "multiStatusLine keeps the last window inside a tiny box":
    # Regression: uncapped (content + status) rows pushed the last window's
    # 1-row floor below the box end.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 24))
    wm.windows.add(createTestWindow(0, 25, 80, 24))
    wm.activeWindowIndex = 0

    wm.equalizeHeightsInGroup(@[0, 1], 2, 0, wsEveryWindow)

    for win in wm.windows:
      check win.viewport.height >= 1
      check win.viewport.y >= 0
      check win.viewport.y + win.viewport.height <= 2

  test "equalizeHeightsForResize keeps the last window in a tiny box with multi status lines":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 10))
    wm.windows.add(createTestWindow(0, 11, 80, 10))
    wm.activeWindowIndex = 0

    wm.area = windowArea(80, 2, false)
    wm.equalizeHeightsForResize(@[0, 1], wsEveryWindow)

    for win in wm.windows:
      check win.viewport.height >= 1
      check win.viewport.y >= 0
      check win.viewport.y + win.viewport.height <= 2

  test "resize on a tiny screen keeps the bottom window on-screen with multi status lines":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 10, active = true))
    wm.windows.add(createTestWindow(0, 11, 80, 10))
    wm.activeWindowIndex = 0

    wm.resizeScreen(80, 2, 80, 24, wsEveryWindow)

    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
      check win.viewport.y >= 0
      check win.viewport.y + win.viewport.height <= 2
    checkNoOverlappingWindows(wm)

suite "EditorWindowManager - Integration":
  test "Multiple vsplits create equal width windows":
    let wm = createSingleWindowManager(80, 24)

    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )

    check wm.windows.len == 2

    # Both windows should have roughly equal widths
    let totalWidth =
      wm.windows[0].viewport.width + wm.windows[1].viewport.width + WindowSeparatorWidth
    check totalWidth == 80

  test "Multiple hsplits create stacked windows":
    let wm = createSingleWindowManager(80, 24)

    discard wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )

    check wm.windows.len == 2
    check wm.windows[0].viewport.y < wm.windows[1].viewport.y

  test "Close all but one window":
    let wm = createSingleWindowManager(80, 24)

    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )
    discard wm.vsplit(
      wm.windows[1].buffer, wm.windows[1].viewport, BufferPosition(line: 0, column: 0)
    )

    check wm.windows.len == 3

    # Close windows until one remains
    discard wm.closeWindow(wsBottomWindows)
    check wm.windows.len == 2

    discard wm.closeWindow(wsBottomWindows)
    check wm.windows.len == 1

    # Last window should return true (quit)
    let shouldQuit = wm.closeWindow(wsBottomWindows)
    check shouldQuit == true
    check wm.windows.len == 1 # Still 1, not removed

  test "Close middle window of 3 hsplits re-equalizes without overlap":
    let wm = createSingleWindowManager(80, 30)

    # Create 3 horizontal splits
    discard wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )
    discard wm.hsplit(
      wm.windows[1].buffer,
      wm.windows[1].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )
    check wm.windows.len == 3

    # Close the middle window
    wm.deactivateAllWindows()
    wm.activateWindow(1)
    discard wm.closeWindow(wsBottomWindows)
    check wm.windows.len == 2

    # Verify no overlapping: window 0's bottom should not exceed window 1's top
    let
      w0End = wm.windows[0].viewport.y + wm.windows[0].viewport.height
      w1Start = wm.windows[1].viewport.y
    check w0End <= w1Start

    # Verify total coverage: windows span the full height
    check wm.windows[0].viewport.y == 0
    check wm.windows[1].viewport.y + wm.windows[1].viewport.height == 30

  test "Close middle window of 3 vsplits re-equalizes without overlap":
    let wm = createSingleWindowManager(80, 24)

    # Create 3 vertical splits
    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )
    discard wm.vsplit(
      wm.windows[1].buffer, wm.windows[1].viewport, BufferPosition(line: 0, column: 0)
    )
    check wm.windows.len == 3

    # Close the middle window
    wm.deactivateAllWindows()
    wm.activateWindow(1)
    discard wm.closeWindow(wsBottomWindows)
    check wm.windows.len == 2

    # Verify no overlapping
    let
      w0End = wm.windows[0].viewport.x + wm.windows[0].viewport.width
      w1Start = wm.windows[1].viewport.x
    check w0End < w1Start # gap for separator

    # Verify total coverage
    check wm.windows[0].viewport.x == 0
    check wm.windows[1].viewport.x + wm.windows[1].viewport.width == 80

  test "Switch through all windows":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 26, 24, active = true))
    wm.windows.add(createTestWindow(27, 0, 26, 24, active = false))
    wm.windows.add(createTestWindow(54, 0, 26, 24, active = false))
    wm.activeWindowIndex = 0

    wm.switchToNextWindow()
    check wm.activeWindowIndex == 1

    wm.switchToNextWindow()
    check wm.activeWindowIndex == 2

    wm.switchToNextWindow()
    check wm.activeWindowIndex == 0 # Wrapped around

    wm.switchToPrevWindow()
    check wm.activeWindowIndex == 2 # Wrapped back

suite "EditorWindowManager - bufferIds in splits":
  test "vsplit initializes new window with single buffer in bufferIds":
    let wm = createSingleWindowManager(80, 24)

    let splitResult = wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )

    check splitResult.isOk
    check wm.windows.len == 2
    # New window (index 0) should have bufferIds with only the split buffer's id
    check wm.windows[0].bufferIds.len == 1
    check wm.windows[0].bufferIds[0] == wm.windows[0].buffer.id

  test "hsplit initializes new window with single buffer in bufferIds":
    let wm = createSingleWindowManager(80, 24)

    let splitResult = wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )

    check splitResult.isOk
    check wm.windows.len == 2
    check wm.windows[0].bufferIds.len == 1
    check wm.windows[0].bufferIds[0] == wm.windows[0].buffer.id

  test "vsplitWithBuffer initializes new window with provided buffer in bufferIds":
    let wm = createSingleWindowManager(80, 24)
    let newBuffer = newTextBuffer()
    discard
      newBuffer.insertText(BufferPosition(line: 0, column: 0), "New buffer content")

    let splitResult = wm.vsplitWithBuffer(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      newBuffer,
    )

    check splitResult.isOk
    check wm.windows.len == 2
    check wm.windows[0].buffer == newBuffer
    check wm.windows[0].bufferIds.len == 1
    check wm.windows[0].bufferIds[0] == newBuffer.id

  test "hsplitWithBuffer initializes new window with provided buffer in bufferIds":
    let wm = createSingleWindowManager(80, 24)
    let newBuffer = newTextBuffer()
    discard
      newBuffer.insertText(BufferPosition(line: 0, column: 0), "New buffer content")

    let splitResult = wm.hsplitWithBuffer(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      newBuffer,
      wsBottomWindows,
    )

    check splitResult.isOk
    check wm.windows.len == 2
    check wm.windows[0].buffer == newBuffer
    check wm.windows[0].bufferIds.len == 1
    check wm.windows[0].bufferIds[0] == newBuffer.id

  test "Original window bufferIds unchanged after split":
    let wm = createSingleWindowManager(80, 24)
    let originalLen = wm.windows[0].bufferIds.len

    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )

    # Original window (now at index 1) bufferIds should be unchanged
    check wm.windows[1].bufferIds.len == originalLen

suite "EditorWindowManager - Split Size Proportions":
  # vsplit size checks

  test "2 vsplits produce equal widths totalling original":
    let wm = createSingleWindowManager(80, 24)

    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )

    check wm.windows.len == 2
    # availableWidth = 80 - 1(sep) = 79, each = 79 div 2 = 39, last = 80 - 40 = 40
    check wm.windows[0].viewport.x == 0
    check wm.windows[0].viewport.width == 39
    check wm.windows[1].viewport.x == 40
    check wm.windows[1].viewport.width == 40
    check wm.windows[0].viewport.width + WindowSeparatorWidth +
      wm.windows[1].viewport.width == 80

  test "3 vsplits produce equal widths totalling original":
    let wm = createSingleWindowManager(80, 24)

    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )
    discard wm.vsplit(
      wm.windows[1].buffer, wm.windows[1].viewport, BufferPosition(line: 0, column: 0)
    )

    check wm.windows.len == 3
    # availableWidth = 80 - 2(sep) = 78, each = 78 div 3 = 26, last = 80 - 54 = 26
    check wm.windows[0].viewport.x == 0
    check wm.windows[0].viewport.width == 26
    check wm.windows[1].viewport.x == 27
    check wm.windows[1].viewport.width == 26
    check wm.windows[2].viewport.x == 54
    check wm.windows[2].viewport.width == 26
    check wm.windows[0].viewport.width + WindowSeparatorWidth +
      wm.windows[1].viewport.width + WindowSeparatorWidth + wm.windows[2].viewport.width ==
      80

  # hsplit size checks (single status line)

  test "2 hsplits produce correct heights (single status line)":
    let wm = createSingleWindowManager(80, 24)

    discard wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )

    check wm.windows.len == 2
    # totalContent = 24 - 1(sep) - 1(status) = 22, each = 11
    # Window 0: height=11 (content only), Window 1: height = 24 - 12 = 12
    check wm.windows[0].viewport.y == 0
    check wm.windows[0].viewport.height == 11
    check wm.windows[1].viewport.y == 12
    check wm.windows[1].viewport.height == 12
    check wm.windows[0].viewport.height + WindowSeparatorHeight +
      wm.windows[1].viewport.height == 24

  test "3 hsplits produce correct heights (single status line)":
    let wm = createSingleWindowManager(80, 24)

    discard wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )
    discard wm.hsplit(
      wm.windows[1].buffer,
      wm.windows[1].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )

    check wm.windows.len == 3
    # totalContent = 24 - 2(sep) - 1(status) = 21, each = 7
    # W0: h=7, W1: h=7, W2: h = 24 - 16 = 8
    check wm.windows[0].viewport.y == 0
    check wm.windows[0].viewport.height == 7
    check wm.windows[1].viewport.y == 8
    check wm.windows[1].viewport.height == 7
    check wm.windows[2].viewport.y == 16
    check wm.windows[2].viewport.height == 8
    check wm.windows[0].viewport.height + WindowSeparatorHeight +
      wm.windows[1].viewport.height + WindowSeparatorHeight +
      wm.windows[2].viewport.height == 24

  # hsplit size checks (multi status line)

  test "2 hsplits produce correct heights (multi status line)":
    let wm = createSingleWindowManager(80, 24)

    discard wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsEveryWindow,
    )

    check wm.windows.len == 2
    # totalContent = 24 - 0(sep) - 2(status) = 22, each = 11
    # W0: h = 11 + 1(status) = 12, W1: h = 24 - 12 = 12
    check wm.windows[0].viewport.y == 0
    check wm.windows[0].viewport.height == 12
    check wm.windows[1].viewport.y == 12
    check wm.windows[1].viewport.height == 12
    check wm.windows[0].viewport.height + wm.windows[1].viewport.height == 24

  test "3 hsplits produce correct heights (multi status line)":
    let wm = createSingleWindowManager(80, 24)

    discard wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsEveryWindow,
    )
    discard wm.hsplit(
      wm.windows[1].buffer,
      wm.windows[1].viewport,
      BufferPosition(line: 0, column: 0),
      wsEveryWindow,
    )

    check wm.windows.len == 3
    # totalContent = 24 - 0(sep) - 3(status) = 21, each = 7
    # W0: h = 7 + 1 = 8, W1: h = 7 + 1 = 8, W2: h = 24 - 16 = 8
    check wm.windows[0].viewport.y == 0
    check wm.windows[0].viewport.height == 8
    check wm.windows[1].viewport.y == 8
    check wm.windows[1].viewport.height == 8
    check wm.windows[2].viewport.y == 16
    check wm.windows[2].viewport.height == 8
    check wm.windows[0].viewport.height + wm.windows[1].viewport.height +
      wm.windows[2].viewport.height == 24

  # close + re-equalize size checks

  test "Close middle of 3 vsplits produces same sizes as fresh 2 vsplit":
    let wm = createSingleWindowManager(80, 24)

    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )
    discard wm.vsplit(
      wm.windows[1].buffer, wm.windows[1].viewport, BufferPosition(line: 0, column: 0)
    )
    check wm.windows.len == 3

    wm.deactivateAllWindows()
    wm.activateWindow(1)
    discard wm.closeWindow(wsBottomWindows)
    check wm.windows.len == 2

    # Should match a fresh 2-vsplit layout
    check wm.windows[0].viewport.x == 0
    check wm.windows[0].viewport.width == 39
    check wm.windows[1].viewport.x == 40
    check wm.windows[1].viewport.width == 40

  test "Close middle of 3 hsplits produces same sizes as fresh 2 hsplit":
    let wm = createSingleWindowManager(80, 24)

    discard wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )
    discard wm.hsplit(
      wm.windows[1].buffer,
      wm.windows[1].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )
    check wm.windows.len == 3

    wm.deactivateAllWindows()
    wm.activateWindow(1)
    discard wm.closeWindow(wsBottomWindows)
    check wm.windows.len == 2

    # Should match a fresh 2-hsplit layout
    check wm.windows[0].viewport.y == 0
    check wm.windows[0].viewport.height == 11
    check wm.windows[1].viewport.y == 12
    check wm.windows[1].viewport.height == 12

suite "EditorWindowManager - Split inherits cursor position for same buffer":
  test "vsplit same buffer inherits cursor position":
    let wm = createSingleWindowManager(80, 24)
    wm.windows[0].cursor = BufferPosition(line: 5, column: 10)
    wm.windows[0].viewport.topLine = 3
    wm.windows[0].viewport.leftCell = 2

    let result = wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 5, column: 10)
    )

    check result.isOk
    check wm.windows[0].cursor.line == 5
    check wm.windows[0].cursor.column == 10
    check wm.windows[0].viewport.topLine == 3
    check wm.windows[0].viewport.leftCell == 2

  test "vsplit different file starts at position 0":
    let wm = createSingleWindowManager(80, 24)
    wm.windows[0].cursor = BufferPosition(line: 5, column: 10)
    wm.windows[0].viewport.topLine = 3
    wm.windows[0].viewport.leftCell = 2

    let newBuf = newTextBuffer()
    discard newBuf.insertText(BufferPosition(line: 0, column: 0), "New content")

    let result = wm.vsplitWithBuffer(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 5, column: 10),
      newBuf,
    )

    check result.isOk
    check wm.windows[0].cursor.line == 0
    check wm.windows[0].cursor.column == 0
    check wm.windows[0].viewport.topLine == 0
    check wm.windows[0].viewport.leftCell == 0

  test "hsplit same buffer inherits cursor position":
    let wm = createSingleWindowManager(80, 24)
    wm.windows[0].cursor = BufferPosition(line: 5, column: 10)
    wm.windows[0].viewport.topLine = 3
    wm.windows[0].viewport.leftCell = 2

    let result = wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 5, column: 10),
      wsBottomWindows,
    )

    check result.isOk
    check wm.windows[0].cursor.line == 5
    check wm.windows[0].cursor.column == 10
    check wm.windows[0].viewport.topLine == 3
    check wm.windows[0].viewport.leftCell == 2

  test "hsplit different file starts at position 0":
    let wm = createSingleWindowManager(80, 24)
    wm.windows[0].cursor = BufferPosition(line: 5, column: 10)
    wm.windows[0].viewport.topLine = 3
    wm.windows[0].viewport.leftCell = 2

    let newBuf = newTextBuffer()
    discard newBuf.insertText(BufferPosition(line: 0, column: 0), "New content")

    let result = wm.hsplitWithBuffer(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 5, column: 10),
      newBuf,
      wsBottomWindows,
    )

    check result.isOk
    check wm.windows[0].cursor.line == 0
    check wm.windows[0].cursor.column == 0
    check wm.windows[0].viewport.topLine == 0
    check wm.windows[0].viewport.leftCell == 0

  test "vsplitWithBuffer same buffer inherits cursor position":
    let wm = createSingleWindowManager(80, 24)
    let originalBuffer = wm.windows[0].buffer
    wm.windows[0].cursor = BufferPosition(line: 5, column: 10)
    wm.windows[0].viewport.topLine = 3
    wm.windows[0].viewport.leftCell = 2

    let result = wm.vsplitWithBuffer(
      originalBuffer,
      wm.windows[0].viewport,
      BufferPosition(line: 5, column: 10),
      originalBuffer,
    )

    check result.isOk
    check wm.windows[0].cursor.line == 5
    check wm.windows[0].cursor.column == 10
    check wm.windows[0].viewport.topLine == 3
    check wm.windows[0].viewport.leftCell == 2

  test "hsplitWithBuffer same buffer inherits cursor position":
    let wm = createSingleWindowManager(80, 24)
    let originalBuffer = wm.windows[0].buffer
    wm.windows[0].cursor = BufferPosition(line: 5, column: 10)
    wm.windows[0].viewport.topLine = 3
    wm.windows[0].viewport.leftCell = 2

    let result = wm.hsplitWithBuffer(
      originalBuffer,
      wm.windows[0].viewport,
      BufferPosition(line: 5, column: 10),
      originalBuffer,
      wsBottomWindows,
    )

    check result.isOk
    check wm.windows[0].cursor.line == 5
    check wm.windows[0].cursor.column == 10
    check wm.windows[0].viewport.topLine == 3
    check wm.windows[0].viewport.leftCell == 2

suite "EditorWindowManager - Window Resize":
  test "increaseWindowWidth with single window does nothing":
    let wm = createSingleWindowManager(80, 24)
    let origWidth = wm.windows[0].viewport.width
    wm.increaseWindowWidth()
    check wm.windows[0].viewport.width == origWidth

  test "decreaseWindowWidth with single window does nothing":
    let wm = createSingleWindowManager(80, 24)
    let origWidth = wm.windows[0].viewport.width
    wm.decreaseWindowWidth()
    check wm.windows[0].viewport.width == origWidth

  test "increaseWindowHeight with single window does nothing":
    let wm = createSingleWindowManager(80, 24)
    let origHeight = wm.windows[0].viewport.height
    wm.increaseWindowHeight(wsBottomWindows)
    check wm.windows[0].viewport.height == origHeight

  test "decreaseWindowHeight with single window does nothing":
    let wm = createSingleWindowManager(80, 24)
    let origHeight = wm.windows[0].viewport.height
    wm.decreaseWindowHeight(wsBottomWindows)
    check wm.windows[0].viewport.height == origHeight

  test "increaseWindowWidth with two horizontal windows":
    let wm = newEditorWindowManager()
    # Left window: active
    wm.windows.add(createTestWindow(0, 0, 39, 24, active = true))
    # Right window
    wm.windows.add(createTestWindow(40, 0, 40, 24, active = false))
    wm.activeWindowIndex = 0

    wm.increaseWindowWidth()

    check wm.windows[0].viewport.width == 40
    check wm.windows[1].viewport.width == 39
    check wm.windows[1].viewport.x == 41

  test "decreaseWindowWidth with two horizontal windows":
    let wm = newEditorWindowManager()
    # Left window: active
    wm.windows.add(createTestWindow(0, 0, 39, 24, active = true))
    # Right window
    wm.windows.add(createTestWindow(40, 0, 40, 24, active = false))
    wm.activeWindowIndex = 0

    wm.decreaseWindowWidth()

    check wm.windows[0].viewport.width == 38
    check wm.windows[1].viewport.width == 41
    check wm.windows[1].viewport.x == 39

  test "increaseWindowHeight with two vertical windows":
    let wm = newEditorWindowManager()
    # Top window: active
    wm.windows.add(createTestWindow(0, 0, 80, 11, active = true))
    # Bottom window
    wm.windows.add(createTestWindow(0, 12, 80, 12, active = false))
    wm.activeWindowIndex = 0

    wm.increaseWindowHeight(wsBottomWindows)

    check wm.windows[0].viewport.height == 12
    check wm.windows[1].viewport.height == 11
    check wm.windows[1].viewport.y == 13

  test "decreaseWindowHeight with two vertical windows":
    let wm = newEditorWindowManager()
    # Top window: active
    wm.windows.add(createTestWindow(0, 0, 80, 11, active = true))
    # Bottom window
    wm.windows.add(createTestWindow(0, 12, 80, 12, active = false))
    wm.activeWindowIndex = 0

    wm.decreaseWindowHeight(wsBottomWindows)

    check wm.windows[0].viewport.height == 10
    check wm.windows[1].viewport.height == 13
    check wm.windows[1].viewport.y == 11

  test "increaseWindowWidth respects minimum width":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 78, 24, active = true))
    wm.windows.add(createTestWindow(79, 0, 1, 24, active = false))
    wm.activeWindowIndex = 0

    # Neighbor has width 1, cannot shrink further
    wm.increaseWindowWidth()
    check wm.windows[0].viewport.width == 78
    check wm.windows[1].viewport.width == 1

  test "decreaseWindowWidth respects minimum width":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 1, 24, active = true))
    wm.windows.add(createTestWindow(2, 0, 78, 24, active = false))
    wm.activeWindowIndex = 0

    # Active window has width 1, cannot shrink further
    wm.decreaseWindowWidth()
    check wm.windows[0].viewport.width == 1
    check wm.windows[1].viewport.width == 78

  test "increaseWindowHeight respects minimum height":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 22, active = true))
    wm.windows.add(createTestWindow(0, 23, 80, 1, active = false))
    wm.activeWindowIndex = 0

    # Neighbor has height 1, cannot shrink further
    wm.increaseWindowHeight(wsBottomWindows)
    check wm.windows[0].viewport.height == 22
    check wm.windows[1].viewport.height == 1

  test "decreaseWindowHeight respects minimum height":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 1, active = true))
    wm.windows.add(createTestWindow(0, 2, 80, 22, active = false))
    wm.activeWindowIndex = 0

    # Active window has height 1, cannot shrink further
    wm.decreaseWindowHeight(wsBottomWindows)
    check wm.windows[0].viewport.height == 1
    check wm.windows[1].viewport.height == 22

  test "equalizeAllWindows with two horizontal windows":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 20, 24, active = true))
    wm.windows.add(createTestWindow(21, 0, 59, 24, active = false))
    wm.activeWindowIndex = 0

    wm.equalizeAllWindows(wsBottomWindows)

    # Both windows should have roughly equal widths
    # Total width = 80, separator = 1, available = 79, each = 39 or 40
    check wm.windows[0].viewport.width >= 39
    check wm.windows[0].viewport.width <= 40
    check wm.windows[1].viewport.width >= 39
    check wm.windows[1].viewport.width <= 40

  test "equalizeAllWindows restores a 2x2 grid after maximizeWindowHeight":
    proc grid(): EditorWindowManager =
      result = newEditorWindowManager()
      result.windows.add(createTestWindow(0, 0, 39, 12, active = true))
      result.windows.add(createTestWindow(40, 0, 40, 12))
      result.windows.add(createTestWindow(0, 13, 39, 11))
      result.windows.add(createTestWindow(40, 13, 40, 11))
      result.activeWindowIndex = 0

    let baseline = grid()
    baseline.equalizeAllWindows(wsBottomWindows)

    let wm = grid()
    wm.maximizeWindowHeight(wsBottomWindows)
    wm.equalizeAllWindows(wsBottomWindows)

    for i in 0 ..< wm.windows.len:
      check wm.windows[i].viewport == baseline.windows[i].viewport

  test "increaseWindowWidth updates fixedWidth so relayout keeps the new width":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 20, 24, active = false))
    wm.windows.add(createTestWindow(21, 0, 59, 24, active = true))
    wm.windows[0].fixedWidth = some(20)
    wm.activeWindowIndex = 0
    wm.windows[0].active = true
    wm.windows[1].active = false

    wm.increaseWindowWidth(5)

    check wm.windows[0].viewport.width == 25
    check wm.windows[0].fixedWidth == some(25)

    wm.decreaseWindowWidth(3)

    check wm.windows[0].viewport.width == 22
    check wm.windows[0].fixedWidth == some(22)

suite "EditorWindowManager - Only Window":
  test "onlyWindow with single window does nothing":
    let wm = createSingleWindowManager(80, 24)
    wm.area = windowArea(80, 24, false)
    wm.onlyWindow()

    check wm.windows.len == 1
    check wm.activeWindowIndex == 0
    check wm.windows[0].viewport.width == 80
    check wm.windows[0].viewport.height == 24

  test "onlyWindow closes all other windows after vsplit":
    let wm = createSingleWindowManager(80, 24)
    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )
    check wm.windows.len == 2

    wm.area = windowArea(80, 24, false)
    wm.onlyWindow()

    check wm.windows.len == 1
    check wm.activeWindowIndex == 0
    check wm.windows[0].active == true
    check wm.windows[0].viewport.x == 0
    check wm.windows[0].viewport.y == 0
    check wm.windows[0].viewport.width == 80
    check wm.windows[0].viewport.height == 23 # screenHeight - StatusLineReserve

  test "onlyWindow closes all other windows after hsplit":
    let wm = createSingleWindowManager(80, 24)
    discard wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsBottomWindows,
    )
    check wm.windows.len == 2

    wm.area = windowArea(80, 24, false)
    wm.onlyWindow()

    check wm.windows.len == 1
    check wm.activeWindowIndex == 0
    check wm.windows[0].viewport.width == 80
    check wm.windows[0].viewport.height == 23 # screenHeight - StatusLineReserve

  test "onlyWindow keeps the active window":
    let wm = createSingleWindowManager(80, 24)
    let origBuffer = wm.windows[0].buffer

    # Create a second window with a different buffer
    discard
      wm.vsplit(origBuffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0))

    # Switch to the second window (right side, index 1)
    wm.activateWindow(1)
    wm.activeWindowIndex = 1
    let activeBuffer = wm.windows[1].buffer

    wm.area = windowArea(80, 24, false)
    wm.onlyWindow()

    check wm.windows.len == 1
    check wm.windows[0].buffer == activeBuffer

  test "onlyWindow fills the area below the tab line":
    let wm = createSingleWindowManager(80, 24)
    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )

    wm.area = windowArea(80, 24, true)
    wm.onlyWindow()

    check wm.windows[0].viewport.y == 1
    check wm.windows[0].viewport.height == 22 # Less the tab line and command row

  test "onlyWindow with multiple splits":
    let wm = createSingleWindowManager(80, 24)
    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )
    discard wm.vsplit(
      wm.windows[0].buffer, wm.windows[0].viewport, BufferPosition(line: 0, column: 0)
    )
    check wm.windows.len == 3

    wm.area = windowArea(80, 24, false)
    wm.onlyWindow()

    check wm.windows.len == 1
    check wm.windows[0].viewport.x == 0
    check wm.windows[0].viewport.y == 0
    check wm.windows[0].viewport.width == 80
    check wm.windows[0].viewport.height == 23 # screenHeight - StatusLineReserve

  test "equalizeAllWindows with single window does nothing":
    let wm = createSingleWindowManager(80, 24)
    let origWidth = wm.windows[0].viewport.width
    let origHeight = wm.windows[0].viewport.height
    wm.equalizeAllWindows(wsBottomWindows)
    check wm.windows[0].viewport.width == origWidth
    check wm.windows[0].viewport.height == origHeight

suite "EditorWindowManager - swapWindows":
  test "swapWindows with single window does nothing":
    let wm = createSingleWindowManager(80, 24)
    let origBuffer = wm.windows[0].buffer

    wm.swapWindows()

    check wm.windows.len == 1
    check wm.activeWindowIndex == 0
    check wm.windows[0].buffer == origBuffer

  test "swapWindows swaps two vsplit windows":
    let wm = newEditorWindowManager()
    let buf0 = newTextBuffer()
    discard buf0.insertText(BufferPosition(line: 0, column: 0), "Buffer 0")
    let buf1 = newTextBuffer()
    discard buf1.insertText(BufferPosition(line: 0, column: 0), "Buffer 1")

    wm.windows.add(
      EditorWindow(
        viewBuffer: buf0,
        tabBufferId: buf0.id,
        viewport: ViewPort(x: 0, y: 0, width: 39, height: 24, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 3),
        active: true,
      )
    )
    wm.windows.add(
      EditorWindow(
        viewBuffer: buf1,
        tabBufferId: buf1.id,
        viewport: ViewPort(x: 40, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 5),
        active: false,
      )
    )
    wm.activeWindowIndex = 0

    wm.swapWindows()

    # Active window (buf0) should now be at index 1 with the right viewport position
    check wm.activeWindowIndex == 1
    check wm.windows[1].buffer == buf0
    check wm.windows[1].viewport.x == 40
    check wm.windows[1].viewport.width == 40
    check wm.windows[1].cursor.column == 3

    # The other window (buf1) should be at index 0 with the left viewport position
    check wm.windows[0].buffer == buf1
    check wm.windows[0].viewport.x == 0
    check wm.windows[0].viewport.width == 39
    check wm.windows[0].cursor.column == 5

  test "swapWindows swaps two hsplit windows":
    let wm = newEditorWindowManager()
    let buf0 = newTextBuffer()
    discard buf0.insertText(BufferPosition(line: 0, column: 0), "Top buffer")
    let buf1 = newTextBuffer()
    discard buf1.insertText(BufferPosition(line: 0, column: 0), "Bottom buffer")

    wm.windows.add(
      EditorWindow(
        viewBuffer: buf0,
        tabBufferId: buf0.id,
        viewport: ViewPort(x: 0, y: 0, width: 80, height: 11, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 0),
        active: true,
      )
    )
    wm.windows.add(
      EditorWindow(
        viewBuffer: buf1,
        tabBufferId: buf1.id,
        viewport: ViewPort(x: 0, y: 12, width: 80, height: 12, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 0),
        active: false,
      )
    )
    wm.activeWindowIndex = 0

    wm.swapWindows()

    # buf0 moved to bottom position (index 1)
    check wm.activeWindowIndex == 1
    check wm.windows[1].buffer == buf0
    check wm.windows[1].viewport.y == 12
    check wm.windows[1].viewport.height == 12

    # buf1 moved to top position (index 0)
    check wm.windows[0].buffer == buf1
    check wm.windows[0].viewport.y == 0
    check wm.windows[0].viewport.height == 11

  test "swapWindows wraps around from last window":
    let wm = newEditorWindowManager()
    let buf0 = newTextBuffer()
    let buf1 = newTextBuffer()
    let buf2 = newTextBuffer()

    wm.windows.add(
      EditorWindow(
        viewBuffer: buf0,
        tabBufferId: buf0.id,
        viewport: ViewPort(x: 0, y: 0, width: 26, height: 24, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 0),
        active: false,
      )
    )
    wm.windows.add(
      EditorWindow(
        viewBuffer: buf1,
        tabBufferId: buf1.id,
        viewport: ViewPort(x: 27, y: 0, width: 26, height: 24, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 0),
        active: false,
      )
    )
    wm.windows.add(
      EditorWindow(
        viewBuffer: buf2,
        tabBufferId: buf2.id,
        viewport: ViewPort(x: 54, y: 0, width: 26, height: 24, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 0),
        active: true,
      )
    )
    wm.activeWindowIndex = 2

    wm.swapWindows()

    # Last window (buf2) swaps with first window (buf0)
    check wm.activeWindowIndex == 0
    check wm.windows[0].buffer == buf2
    check wm.windows[0].viewport.x == 0
    check wm.windows[0].viewport.width == 26

    check wm.windows[2].buffer == buf0
    check wm.windows[2].viewport.x == 54
    check wm.windows[2].viewport.width == 26

    # Middle window unchanged
    check wm.windows[1].buffer == buf1

  test "swapWindows preserves cursor and scroll state":
    let wm = newEditorWindowManager()
    let buf0 = newTextBuffer()
    discard buf0.insertText(BufferPosition(line: 0, column: 0), "line1\nline2\nline3")
    let buf1 = newTextBuffer()
    discard buf1.insertText(BufferPosition(line: 0, column: 0), "other content")

    wm.windows.add(
      EditorWindow(
        viewBuffer: buf0,
        tabBufferId: buf0.id,
        viewport: ViewPort(x: 0, y: 0, width: 39, height: 24, topLine: 2, leftCell: 3),
        cursor: BufferPosition(line: 2, column: 4),
        active: true,
      )
    )
    wm.windows.add(
      EditorWindow(
        viewBuffer: buf1,
        tabBufferId: buf1.id,
        viewport: ViewPort(x: 40, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 7),
        active: false,
      )
    )
    wm.activeWindowIndex = 0

    wm.swapWindows()

    # buf0's cursor/scroll state should be preserved
    check wm.windows[1].buffer == buf0
    check wm.windows[1].cursor.line == 2
    check wm.windows[1].cursor.column == 4
    check wm.windows[1].viewport.topLine == 2
    check wm.windows[1].viewport.leftCell == 3

    # buf1's cursor/scroll state should be preserved
    check wm.windows[0].buffer == buf1
    check wm.windows[0].cursor.line == 0
    check wm.windows[0].cursor.column == 7

  test "swapWindows twice returns to original layout":
    let wm = newEditorWindowManager()
    let buf0 = newTextBuffer()
    let buf1 = newTextBuffer()

    wm.windows.add(
      EditorWindow(
        viewBuffer: buf0,
        tabBufferId: buf0.id,
        viewport: ViewPort(x: 0, y: 0, width: 39, height: 24, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 0),
        active: true,
      )
    )
    wm.windows.add(
      EditorWindow(
        viewBuffer: buf1,
        tabBufferId: buf1.id,
        viewport: ViewPort(x: 40, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 0),
        active: false,
      )
    )
    wm.activeWindowIndex = 0

    wm.swapWindows()
    wm.swapWindows()

    # Should be back to original: buf0 at index 0 (left), buf1 at index 1 (right)
    check wm.windows[0].buffer == buf0
    check wm.windows[0].viewport.x == 0
    check wm.windows[0].viewport.width == 39
    check wm.windows[1].buffer == buf1
    check wm.windows[1].viewport.x == 40
    check wm.windows[1].viewport.width == 40
    check wm.activeWindowIndex == 0

suite "EditorWindowManager - Layout invariants (tiny-resize roundtrip)":
  proc checkWindowManagerInvariants(wm: EditorWindowManager, allowTiny: bool = false) =
    ## Windows must stay positive-sized and fully-sized windows must not
    ## overlap; a 1-cell window is the expected degradation on tiny screens
    ## (matching validateViewportInvariants), so allowTiny tolerates it.
    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
    checkNoOverlappingWindows(wm, allowTiny)

  proc createVsplitHsplit(): EditorWindowManager =
    ## :vsplit then :hsplit on the right pane: full-height left column,
    ## split right column.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 24))
    wm.windows.add(createTestWindow(41, 0, 39, 12))
    wm.windows.add(createTestWindow(41, 13, 39, 11))
    wm.activeWindowIndex = 0
    wm

  test "vsplit+hsplit roundtrip through a 3-row terminal":
    # Regression: shrink to 3 rows and grow back used to overlap the right
    # column's bottom window with the left column.
    let wm = createVsplitHsplit()
    wm.resizeScreen(5, 3, 80, 24, wsEveryWindow)
    wm.resizeScreen(80, 24, 5, 3, wsEveryWindow)
    checkWindowManagerInvariants(wm)

  test "vsplit+hsplit roundtrip through a 3-row terminal to another size":
    let wm = createVsplitHsplit()
    wm.resizeScreen(5, 3, 80, 24, wsEveryWindow)
    wm.resizeScreen(60, 18, 5, 3, wsEveryWindow)
    checkWindowManagerInvariants(wm)

  test "vsplit+hsplit roundtrips at odd widths on a 3-row terminal":
    for w in [3, 7, 21, 39]:
      let wm = createVsplitHsplit()
      wm.resizeScreen(w, 3, 80, 24, wsEveryWindow)
      wm.resizeScreen(80, 24, w, 3, wsEveryWindow)
      checkWindowManagerInvariants(wm)

  test "hsplit+vsplit roundtrip through a 2-row terminal":
    # :hsplit then :vsplit on the bottom pane: full-width top window, bottom
    # row split into two windows.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 12))
    wm.windows.add(createTestWindow(0, 13, 40, 11))
    wm.windows.add(createTestWindow(41, 13, 39, 11))
    wm.activeWindowIndex = 0

    wm.resizeScreen(4, 2, 80, 24, wsEveryWindow)
    wm.resizeScreen(58, 27, 4, 2, wsEveryWindow)
    checkWindowManagerInvariants(wm)

  test "vsplit+hsplit multi-step chain with single status line":
    let wm = createVsplitHsplit()
    var
      oldWidth = 80
      oldHeight = 24
    for (newWidth, newHeight) in [(10, 4), (64, 13), (8, 2), (38, 15)]:
      wm.resizeScreen(newWidth, newHeight, oldWidth, oldHeight, wsBottomWindows)
      oldWidth = newWidth
      oldHeight = newHeight
    checkWindowManagerInvariants(wm)

  test "hsplit+vsplit roundtrip through a 2-row terminal with single status line":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 12))
    wm.windows.add(createTestWindow(0, 13, 40, 11))
    wm.windows.add(createTestWindow(41, 13, 39, 11))
    wm.activeWindowIndex = 0

    wm.resizeScreen(4, 2, 80, 24, wsBottomWindows)
    wm.resizeScreen(62, 19, 4, 2, wsBottomWindows)
    checkWindowManagerInvariants(wm)

  test "FileTree column stays clear of the fixed-width sidebar":
    # A sidebar wider than the screen must squeeze the right column away
    # from it instead of overlapping after a tiny-screen excursion.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 49, 12))
    wm.windows.add(createTestWindow(31, 13, 49, 11))
    wm.activeWindowIndex = 0

    var
      oldWidth = 80
      oldHeight = 24
    for (newWidth, newHeight) in [
      (68, 29), (8, 2), (34, 19), (6, 4), (44, 25), (4, 2), (30, 15)
    ]:
      wm.resizeScreen(newWidth, newHeight, oldWidth, oldHeight, wsEveryWindow)
      oldWidth = newWidth
      oldHeight = newHeight
    # 30 columns cannot fit the sidebar next to the right column: 1-cell
    # windows are the expected degradation.
    checkWindowManagerInvariants(wm, allowTiny = true)

  test "2x2 grid roundtrip through a tiny terminal":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 40, 12))
    wm.windows.add(createTestWindow(41, 0, 39, 12))
    wm.windows.add(createTestWindow(0, 13, 40, 11))
    wm.windows.add(createTestWindow(41, 13, 39, 11))
    wm.activeWindowIndex = 0

    wm.resizeScreen(3, 5, 80, 24, wsEveryWindow)
    wm.resizeScreen(80, 24, 3, 5, wsEveryWindow)
    checkWindowManagerInvariants(wm)

  test "zero-height right neighbor still bounds the left window":
    # A 0-height window at the left window's top must still bound its width.
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 10, 2))
    wm.windows.add(createTestWindow(10, 0, 9, 0))
    wm.windows.add(createTestWindow(10, 3, 9, 2))
    wm.activeWindowIndex = 0

    wm.resizeScreen(20, 6, 20, 6, wsBottomWindows)
    # A 20x6 end size can squeeze a window to 1 cell: expected degradation.
    checkWindowManagerInvariants(wm, allowTiny = true)

suite "EditorWindowManager - Layout invariant diagnostics":
  proc withCapturedWindowManagerLog(body: proc(logPath: string)) =
    let oldLogger = getGlobalLogger()
    let oldDir = getCurrentDir()
    let logDir = getTempDir() / "moe-window-manager-log-" & $getCurrentProcessId()
    let logPath = logDir / "moe-debug.log"
    createDir(logDir)
    setCurrentDir(logDir)
    let newLogger = initLogger(LogLevel.Warn, enabled = true, clearOnStart = true)
    setGlobalLogger(newLogger)
    try:
      body(logPath)
    finally:
      # Close the logger first so its fd is not leaked.
      close(newLogger)
      setGlobalLogger(oldLogger)
      setCurrentDir(oldDir)
      removeFile(logPath)
      removeDir(logDir)

  test "equalizeWidthsInGroup warns when the last window cannot fit":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 49, 24))
    withCapturedWindowManagerLog(
      proc(logPath: string) =
        # fixedWidth(30) + separator(1) exceeds totalWidth(30)
        wm.equalizeWidthsInGroup(@[0, 1], 30, 0)
        check readFile(logPath).contains("last window does not fit")
    )

  test "equalizeWidthsForResize warns when the last window cannot fit":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows.add(createTestWindow(31, 0, 30, 12))
    wm.windows.add(createTestWindow(31, 13, 30, 11))
    withCapturedWindowManagerLog(
      proc(logPath: string) =
        # Three windows need at least 5 columns (1+1+1+sep+sep) on a 3-wide box
        wm.equalizeWidthsForResize(@[0, 1, 2], 3)
        check readFile(logPath).contains("last window does not fit")
    )

  test "equalizeHeightsInGroup warns when the last window cannot fit":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 8))
    wm.windows.add(createTestWindow(0, 9, 30, 8))
    wm.windows.add(createTestWindow(0, 16, 30, 8))
    withCapturedWindowManagerLog(
      proc(logPath: string) =
        # Three windows need at least 3 rows (1+1+1) plus separators/status
        wm.equalizeHeightsInGroup(@[0, 1, 2], 2, 0, wsBottomWindows)
        check readFile(logPath).contains("last window does not fit")
    )

  test "equalizeHeightsForResize warns when the last window cannot fit":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 8))
    wm.windows.add(createTestWindow(0, 9, 30, 8))
    wm.windows.add(createTestWindow(0, 16, 30, 8))
    withCapturedWindowManagerLog(
      proc(logPath: string) =
        # Command-line reserve leaves a 1-row box for three windows
        wm.area = windowArea(80, 2, false)
        wm.equalizeHeightsForResize(@[0, 1, 2], wsBottomWindows)
        check readFile(logPath).contains("last window does not fit")
    )

  test "resizeWindows on a tiny screen keeps all windows positive and non-overlapping":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows.add(createTestWindow(31, 0, 49, 12))
    wm.windows.add(createTestWindow(31, 13, 49, 11))
    # A 2-column terminal cannot tile three windows side by side; the
    # endpoint must still normalize sizes and leave no overlaps.
    wm.resizeScreen(2, 24, 80, 24, wsBottomWindows)
    for win in wm.windows:
      check win.viewport.width >= 1
      check win.viewport.height >= 1
    checkNoOverlappingWindows(wm)

  test "resizeWindows warns about a fixed-width sidebar outside the screen":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 49, 12))
    wm.windows.add(createTestWindow(31, 13, 49, 11))
    withCapturedWindowManagerLog(
      proc(logPath: string) =
        # A 2-column screen has no room to cut the sidebar back to; it
        # exceeds the area, and the end-point check warns about it.
        wm.resizeScreen(2, 24, 80, 24, wsBottomWindows)
        check readFile(logPath).contains("outside the window area")
    )

  test "validateViewportInvariants warns on a window over the command row":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 80, 24))
    withCapturedWindowManagerLog(
      proc(logPath: string) =
        wm.area = windowArea(80, 24, false)
        wm.validateViewportInvariants()
        check readFile(logPath).contains("outside the window area")
    )

  test "closeWindow checks the windows against the area":
    let wm = newEditorWindowManager()
    wm.windows.add(createTestWindow(0, 0, 30, 24))
    wm.windows[0].fixedWidth = some(30)
    wm.windows.add(createTestWindow(31, 0, 49, 12))
    wm.windows.add(createTestWindow(31, 13, 49, 11))
    wm.activeWindowIndex = 1
    withCapturedWindowManagerLog(
      proc(logPath: string) =
        # Re-tiling after the close overflows the 20-column screen.
        wm.area = windowArea(20, 24, false)
        discard wm.closeWindow(wsBottomWindows)
        check readFile(logPath).contains("outside the window area")
    )

suite "EditorWindowManager - resizeWindows keeps the command row free":
  proc bottomAfter(wm: EditorWindowManager, fromH, toH: int): int =
    wm.resizeScreen(80, toH, 80, fromH, wsEveryWindow)
    findMaxBottomY(wm.windows)

  test "growing a single window":
    let wm = newEditorWindowManager()
    wm.windows.add createTestWindow(0, 0, 80, 23, active = true)
    check wm.bottomAfter(24, 40) == 39

  test "shrinking a single window":
    let wm = newEditorWindowManager()
    wm.windows.add createTestWindow(0, 0, 80, 23, active = true)
    check wm.bottomAfter(24, 20) == 19

  test "growing stacked windows":
    let wm = newEditorWindowManager()
    wm.windows.add createTestWindow(0, 0, 80, 12, active = true)
    wm.windows.add createTestWindow(0, 12, 80, 11)
    check wm.bottomAfter(24, 40) == 39

  test "growing side-by-side windows":
    let wm = newEditorWindowManager()
    wm.windows.add createTestWindow(0, 0, 40, 23, active = true)
    wm.windows.add createTestWindow(40, 0, 40, 23)
    check wm.bottomAfter(24, 40) == 39
    check wm.windows[0].viewport.height == wm.windows[1].viewport.height

  test "a group keeps the separator above a wider window":
    let wm = newEditorWindowManager()
    wm.windows.add createTestWindow(0, 0, 40, 5, active = true)
    wm.windows.add createTestWindow(0, 6, 40, 5)
    wm.windows.add createTestWindow(41, 0, 39, 11)
    wm.windows.add createTestWindow(0, 12, 80, 11)
    wm.resizeScreen(80, 48, 80, 24, wsBottomWindows)
    let upper = wm.windows[1].viewport
    check upper.y + upper.height + WindowSeparatorHeight == wm.windows[3].viewport.y

  test "a hidden status line takes no row from the last window":
    let wm = newEditorWindowManager()
    wm.windows.add createTestWindow(0, 0, 80, 23, active = true)
    discard wm.hsplit(
      wm.windows[0].buffer,
      wm.windows[0].viewport,
      BufferPosition(line: 0, column: 0),
      wsNone,
    )
    check wm.windows[0].viewport.height == 11
    check wm.windows[1].viewport.height == 11

  test "a hidden status line takes no row from the scroll":
    let wm = newEditorWindowManager()
    wm.windows.add createTestWindow(0, 0, 80, 23, active = true)
    wm.windows[0].cursor = BufferPosition(line: 22, column: 0)
    wm.resizeScreen(100, 24, 80, 24, wsNone)
    check wm.windows[0].viewport.topLine == 0

  test "a group above a wider window stops at that window":
    let wm = newEditorWindowManager()
    wm.windows.add createTestWindow(0, 0, 40, 6, active = true)
    wm.windows.add createTestWindow(0, 6, 40, 6)
    wm.windows.add createTestWindow(40, 0, 40, 12)
    wm.windows.add createTestWindow(0, 12, 80, 11)
    check wm.bottomAfter(24, 40) == 39
    let upper = wm.windows[1].viewport
    check upper.y + upper.height <= wm.windows[3].viewport.y
