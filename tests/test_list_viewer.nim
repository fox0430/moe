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

import std/[unittest, options]

import ../src/moepkg/[list_viewer, key_bindings, buffer]

proc newView(count: int): ListViewer[string] =
  var items: seq[string]
  for i in 0 ..< count:
    items.add("item" & $i)
  ListViewer[string](items: items, selectedIndex: 0, title: "Test")

proc charKey(ch: string): KeyCombo =
  KeyCombo(isSpecial: false, char: ch, modifiers: {})

proc ctrlKey(ch: string): KeyCombo =
  KeyCombo(isSpecial: false, char: ch, modifiers: {kmCtrl})

proc altKey(ch: string): KeyCombo =
  KeyCombo(isSpecial: false, char: ch, modifiers: {kmAlt})

proc specialKey(key: SpecialKey, mods: set[KeyModifier] = {}): KeyCombo =
  KeyCombo(isSpecial: true, special: key, modifiers: mods)

suite "ListViewer navigation":
  test "itemCount / getItem / getSelectedItem":
    let v = newView(3)
    check v.itemCount == 3
    check v.getItem(1) == some("item1")
    check v.getItem(-1).isNone
    check v.getItem(3).isNone
    check v.getSelectedItem == some("item0")

  test "getSelectedItem is none on an empty list or an index out of range":
    check newView(0).getSelectedItem.isNone
    let v = newView(3)
    for index in [-1, 3]:
      v.selectedIndex = index
      check v.getSelectedItem.isNone

  test "moveDown stops at the last item":
    let v = newView(3)
    v.moveDown()
    check v.selectedIndex == 1
    v.moveDown()
    v.moveDown() # already at the end
    check v.selectedIndex == 2

  test "moveUp stops at the first item":
    let v = newView(3)
    v.selectedIndex = 2
    v.moveUp()
    check v.selectedIndex == 1
    v.moveUp()
    v.moveUp() # already at the start
    check v.selectedIndex == 0

  test "moveToFirst / moveToLast":
    let v = newView(5)
    v.moveToLast()
    check v.selectedIndex == 4
    v.moveToFirst()
    check v.selectedIndex == 0

  test "pageDown / pageUp clamp to bounds":
    let v = newView(20)
    v.pageDown(10) # 0 -> 9
    check v.selectedIndex == 9
    v.pageDown(10) # 9 -> 18
    v.pageDown(10) # 18 -> 19 (clamped)
    check v.selectedIndex == 19
    v.pageUp(10) # 19 -> 10
    check v.selectedIndex == 10

  test "halfPageDown / halfPageUp clamp to bounds":
    let v = newView(20)
    v.halfPageDown(10) # 0 -> 5
    check v.selectedIndex == 5
    v.halfPageDown(10) # 5 -> 10
    v.halfPageDown(10) # 10 -> 15
    v.halfPageDown(10) # 15 -> 19 (clamped, would be 20)
    check v.selectedIndex == 19
    v.halfPageUp(10) # 19 -> 14
    check v.selectedIndex == 14

  test "each movement proc on an empty list keeps the index at zero":
    template checkStaysAtZero(move: untyped) =
      block:
        let v {.inject.} = newView(0)
        move
        check v.selectedIndex == 0

    checkStaysAtZero(v.moveUp())
    checkStaysAtZero(v.moveDown())
    checkStaysAtZero(v.moveToFirst())
    checkStaysAtZero(v.moveToLast())
    checkStaysAtZero(v.halfPageUp(10))
    checkStaysAtZero(v.halfPageDown(10))
    checkStaysAtZero(v.pageUp(10))
    checkStaysAtZero(v.pageDown(10))

  test "half page movement with a degenerate viewport does not move":
    for height in [0, 1]: # height div 2 == 0
      let v = newView(10)
      v.selectedIndex = 5
      v.halfPageDown(height)
      check v.selectedIndex == 5
      v.halfPageUp(height)
      check v.selectedIndex == 5

  test "page movement with a degenerate viewport moves by one":
    for height in [0, 1, 2]: # max(1, height - 1) == 1
      let v = newView(10)
      v.selectedIndex = 5
      v.pageDown(height)
      check v.selectedIndex == 6
      v.pageUp(height)
      check v.selectedIndex == 5

suite "ListViewer shared key handling":
  test "j / k move and keep selection visible":
    let v = newView(5)
    check v.handleListNavKey(10, charKey("j")) == lvaConsumed
    check v.selectedIndex == 1
    check v.handleListNavKey(10, charKey("k")) == lvaConsumed
    check v.selectedIndex == 0

  test "arrow keys move":
    let v = newView(5)
    check v.handleListNavKey(10, specialKey(skDown)) == lvaConsumed
    check v.selectedIndex == 1
    check v.handleListNavKey(10, specialKey(skUp)) == lvaConsumed
    check v.selectedIndex == 0

  test "arrow keys ignore the Shift modifier":
    let v = newView(5)
    v.selectedIndex = 2
    check v.handleListNavKey(10, specialKey(skDown, {kmShift})) == lvaConsumed
    check v.selectedIndex == 3
    check v.handleListNavKey(10, specialKey(skUp, {kmShift})) == lvaConsumed
    check v.selectedIndex == 2

  test "G jumps to last, gg jumps to first":
    let v = newView(5)
    check v.handleListNavKey(10, charKey("G")) == lvaConsumed
    check v.selectedIndex == 4
    # first 'g' arms, second 'g' jumps
    check v.handleListNavKey(10, charKey("g")) == lvaConsumed
    check v.waitingForG
    check v.handleListNavKey(10, charKey("g")) == lvaConsumed
    check v.selectedIndex == 0
    check not v.waitingForG

  test "Shift+G is G, as in Vim":
    # A terminal-typed uppercase G has empty modifiers (shift is baked into the
    # char); an explicit kmShift is still the same key.
    let v = newView(5)
    let shiftG = KeyCombo(isSpecial: false, char: "G", modifiers: {kmShift})
    check v.handleListNavKey(10, shiftG) == lvaConsumed
    check v.selectedIndex == 4

  test "g followed by a non-g cancels and re-dispatches":
    let v = newView(5)
    discard v.handleListNavKey(10, charKey("g"))
    check v.waitingForG
    # 'j' clears waitingForG and still moves down
    check v.handleListNavKey(10, charKey("j")) == lvaConsumed
    check not v.waitingForG
    check v.selectedIndex == 1

  test "g followed by a special key cancels and handles it":
    let v = newView(5)
    discard v.handleListNavKey(10, charKey("g"))
    check v.waitingForG
    check v.handleListNavKey(10, specialKey(skDown)) == lvaConsumed
    check not v.waitingForG
    check v.selectedIndex == 1

  test "g followed by : cancels and enters command mode":
    let v = newView(5)
    discard v.handleListNavKey(10, charKey("g"))
    check v.handleListNavKey(10, charKey(":")) == lvaEnterCommand
    check not v.waitingForG

  test "g followed by an unhandled key cancels gg":
    let v = newView(5)
    v.selectedIndex = 3
    discard v.handleListNavKey(10, charKey("g"))
    check v.waitingForG
    check v.handleListNavKey(10, charKey("z")) == lvaUnhandled
    check not v.waitingForG
    check v.selectedIndex == 3

    # A special key the shared handler does not take clears it the same way.
    discard v.handleListNavKey(10, charKey("g"))
    check v.waitingForG
    check v.handleListNavKey(10, specialKey(skDelete)) == lvaUnhandled
    check not v.waitingForG
    check v.selectedIndex == 3

  test "g followed by q, Escape or Enter cancels gg and keeps its action":
    for (key, action) in [
      (charKey("q"), lvaQuitKey),
      (specialKey(skEscape), lvaEscape),
      (specialKey(skEnter), lvaSelect),
    ]:
      let v = newView(5)
      v.selectedIndex = 3
      discard v.handleListNavKey(10, charKey("g"))
      check v.waitingForG
      check v.handleListNavKey(10, key) == action
      check not v.waitingForG
      check v.selectedIndex == 3

  test "g followed by G cancels gg and jumps to the last item":
    let v = newView(5)
    v.selectedIndex = 2
    discard v.handleListNavKey(10, charKey("g"))
    check v.handleListNavKey(10, charKey("G")) == lvaConsumed
    check not v.waitingForG
    check v.selectedIndex == 4

  test "a pending g belongs to its own viewer":
    let armed = newView(5)
    let other = newView(5)
    other.selectedIndex = 3
    discard armed.handleListNavKey(10, charKey("g"))
    check armed.waitingForG
    check not other.waitingForG
    # The other viewer's first g only arms it, and leaves the first one armed.
    check other.handleListNavKey(10, charKey("g")) == lvaConsumed
    check other.selectedIndex == 3
    check armed.waitingForG
    armed.selectedIndex = 2
    check armed.handleListNavKey(10, charKey("g")) == lvaConsumed
    check armed.selectedIndex == 0
    check other.waitingForG
    check other.selectedIndex == 3

  test "g followed by a modified g is not a second g":
    let v = newView(5)
    v.selectedIndex = 3
    discard v.handleListNavKey(10, charKey("g"))
    check v.waitingForG
    check v.handleListNavKey(10, ctrlKey("g")) == lvaUnhandled
    check not v.waitingForG
    check v.selectedIndex == 3

    discard v.handleListNavKey(10, charKey("g"))
    check v.waitingForG
    check v.handleListNavKey(10, altKey("g")) == lvaUnhandled
    check not v.waitingForG
    check v.selectedIndex == 3

  test "Ctrl-d / Ctrl-u half page":
    let v = newView(40)
    check v.handleListNavKey(10, ctrlKey("d")) == lvaConsumed
    check v.selectedIndex == 5
    check v.handleListNavKey(10, ctrlKey("u")) == lvaConsumed
    check v.selectedIndex == 0

  test "Home / End jump to the first / last item":
    let v = newView(20)
    check v.handleListNavKey(10, specialKey(skEnd)) == lvaConsumed
    check v.selectedIndex == 19
    check v.handleListNavKey(10, specialKey(skHome)) == lvaConsumed
    check v.selectedIndex == 0

  test "PageDown / PageUp move a full page":
    let v = newView(40)
    check v.handleListNavKey(10, specialKey(skPageDown)) == lvaConsumed
    check v.selectedIndex == 9
    check v.handleListNavKey(10, specialKey(skPageUp)) == lvaConsumed
    check v.selectedIndex == 0

  test "q and Escape are distinct, : enters command":
    let v = newView(5)
    check v.handleListNavKey(10, charKey("q")) == lvaQuitKey
    check v.handleListNavKey(10, specialKey(skEscape)) == lvaEscape
    check v.handleListNavKey(10, charKey(":")) == lvaEnterCommand

  test "Enter selects":
    let v = newView(5)
    check v.handleListNavKey(10, specialKey(skEnter)) == lvaSelect

  test "unknown keys are unhandled":
    let v = newView(5)
    check v.handleListNavKey(10, charKey("z")) == lvaUnhandled
    check v.handleListNavKey(10, specialKey(skTab)) == lvaUnhandled

  test "modified char keys other than Ctrl-d/u fall through":
    let v = newView(5)
    # C-q (and other modified letter combos) must not be swallowed here so
    # user bindings like `C-q = quit-force` still reach the router.
    check v.handleListNavKey(10, ctrlKey("q")) == lvaUnhandled
    check v.handleListNavKey(10, altKey("j")) == lvaUnhandled
    check v.selectedIndex == 0
    # Ctrl-k is the window key, not an alias of k, and Ctrl-G is not G.
    v.selectedIndex = 2
    check v.handleListNavKey(10, ctrlKey("k")) == lvaUnhandled
    check v.handleListNavKey(10, ctrlKey("G")) == lvaUnhandled
    check v.selectedIndex == 2

  test "Ctrl-Alt-d / Ctrl-Alt-u are not Ctrl-d / Ctrl-u":
    let v = newView(40)
    let ctrlAlt = proc(ch: string): KeyCombo =
      KeyCombo(isSpecial: false, char: ch, modifiers: {kmCtrl, kmAlt})
    check v.handleListNavKey(10, ctrlAlt("d")) == lvaUnhandled
    check v.handleListNavKey(10, ctrlAlt("u")) == lvaUnhandled
    check v.selectedIndex == 0

  test "Ctrl-j and Ctrl-n move down, Ctrl-p up, as in Vim":
    let v = newView(5)
    check v.handleListNavKey(10, ctrlKey("j")) == lvaConsumed
    check v.selectedIndex == 1
    check v.handleListNavKey(10, ctrlKey("n")) == lvaConsumed
    check v.selectedIndex == 2
    check v.handleListNavKey(10, ctrlKey("p")) == lvaConsumed
    check v.selectedIndex == 1

  test "g then Ctrl-j cancels gg and moves down":
    let v = newView(5)
    v.selectedIndex = 2
    discard v.handleListNavKey(10, charKey("g"))
    check v.handleListNavKey(10, ctrlKey("j")) == lvaConsumed
    check not v.waitingForG
    check v.selectedIndex == 3

suite "ListViewer rendering":
  test "toListTextBuffer renders header + formatted items, read-only":
    let v = newView(2)
    let buf = v.toListTextBuffer(
      "-- HEAD --",
      proc(s: string): string =
        ">" & s,
    )
    check buf.readOnly
    check buf.len == 3 # header + 2 items
    check buf[0] == "-- HEAD --"
    check buf[1] == ">item0"
    check buf[2] == ">item1"

  test "toListTextBuffer on empty list renders header only":
    let v = newView(0)
    let buf = v.toListTextBuffer(
      "-- EMPTY --",
      proc(s: string): string =
        s,
    )
    check buf.len == 1
    check buf[0] == "-- EMPTY --"
