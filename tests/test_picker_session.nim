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

import std/[algorithm, options, sequtils, times, unittest]

import ../src/moepkg/types
import ../src/moepkg/picker/session

proc item(key: string): PickerItem =
  PickerItem(key: key, display: key, target: PickerTarget(kind: ptkFile, path: key))

proc sessionOf(keys: varargs[string]): PickerSession =
  result = PickerSession()
  for key in keys:
    result.items.add item(key)

proc rows(s: PickerSession): seq[string] =
  for row in 0 ..< s.rowCount:
    result.add s.items[s.rowItem(row)].key

proc vimOrder(keys: seq[string], query: string): seq[string] =
  ## What matchfuzzy() gives, as the matcher's own tests check.
  for rank in fuzzyFilter(initFuzzyPattern(query), keys):
    result.add keys[rank.index]

proc selectedKey(s: PickerSession): string =
  let item = s.selectedItem
  if item.isSome: item.get.key else: ""

suite "picker: the list":
  test "An empty query lists every item in the source's order":
    let s = sessionOf("b", "a", "c")
    s.advancePicker("", fuzzy = true)
    check s.rows == @["b", "a", "c"]

  test "A blank query is an empty one":
    let s = sessionOf("b", "a")
    s.advancePicker("  ", fuzzy = true)
    check s.rows == @["b", "a"]

  test "The items the query matches, best first, as matchfuzzy() ranks them":
    let s = sessionOf("xfxoxo", "foo", "bar", "fo_o")
    s.advancePicker("foo", fuzzy = true)
    check s.rows == vimOrder(@["xfxoxo", "foo", "bar", "fo_o"], "foo")
    check s.rows[0] == "foo"
    check "bar" notin s.rows

  test "A query that adds to the last one matches as one from the start does":
    let keys = @["src/main.nim", "src/moe.nim", "tests/test_main.nim", "README.md"]
    let s = sessionOf(keys)
    s.advancePicker("m", fuzzy = true)
    s.advancePicker("ma", fuzzy = true)
    s.advancePicker("ma n", fuzzy = true)
    let fresh = sessionOf(keys)
    fresh.advancePicker("ma n", fuzzy = true)
    check s.rows == fresh.rows

  test "Erasing goes back to every item the shorter query matches":
    let s = sessionOf("abc", "abd", "xyz")
    s.advancePicker("abc", fuzzy = true)
    check s.rows == @["abc"]
    s.advancePicker("ab", fuzzy = true)
    check s.rows.len == 2

  test "A budget matches a slice per call, to the same list":
    var keys: seq[string]
    for i in 0 ..< 5000:
      keys.add "file" & $i & ".nim"
    let s = sessionOf(keys)
    var calls = 0
    while true:
      s.advancePicker("f9", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      inc calls
      if s.matchedAll:
        break
    check calls > 1
    let whole = sessionOf(keys)
    whole.advancePicker("f9", fuzzy = true)
    check s.rows == whole.rows

  test "Items added later are matched too":
    let s = sessionOf("foo")
    s.advancePicker("fo", fuzzy = true)
    s.items.add item("afo")
    check not s.matchedAll
    s.advancePicker("fo", fuzzy = true)
    check s.rows.len == 2

suite "picker: without fuzzy":
  test "Only the items with each word unbroken, in the source's order":
    let s = sessionOf("xfxoxo", "src/foo", "foo", "bar")
    s.advancePicker("foo", fuzzy = false)
    check s.rows == @["src/foo", "foo"]

  test "Turning fuzzy matching off or on matches again":
    let s = sessionOf("xfxoxo", "foo")
    s.advancePicker("foo", fuzzy = true)
    check s.rows.len == 2
    s.advancePicker("foo", fuzzy = false)
    check s.rows == @["foo"]
    s.advancePicker("foo", fuzzy = true)
    check s.rows.len == 2

  test "A query that adds to the last one matches as one from the start does":
    let keys = @["src/main.nim", "src/moe.nim", "tests/test_main.nim", "mxa"]
    let s = sessionOf(keys)
    s.advancePicker("m", fuzzy = false)
    s.advancePicker("ma", fuzzy = false)
    s.advancePicker("ma n", fuzzy = false)
    let fresh = sessionOf(keys)
    fresh.advancePicker("ma n", fuzzy = false)
    check s.rows == fresh.rows
    check s.rows == @["src/main.nim", "tests/test_main.nim"]

suite "picker: the selection":
  test "Unmoved, it follows the best":
    let s = sessionOf("bfoo", "foo")
    s.advancePicker("foo", fuzzy = true)
    check s.selectedKey == "foo"
    check s.selectedRow == 0

  test "Moved, it stays on its item as the ranks change":
    let s = sessionOf("foo", "xfoo")
    s.advancePicker("foo", fuzzy = true)
    s.moveSelection(1)
    check s.selectedKey == "xfoo"
    s.items.add item("fooo")
    s.advancePicker("foo", fuzzy = true)
    check s.selectedKey == "xfoo"

  test "Unmoved, a better item added takes it":
    let s = sessionOf("xfoo")
    s.advancePicker("foo", fuzzy = true)
    s.items.add item("foo")
    s.advancePicker("foo", fuzzy = true)
    check s.selectedKey == "foo"

  test "A new query puts it back on the best":
    let s = sessionOf("ab", "abc")
    s.advancePicker("ab", fuzzy = true)
    s.moveSelection(1)
    check s.selectedKey == "abc"
    s.advancePicker("a", fuzzy = true)
    check s.selected.isNone
    check s.selectedRow == 0

  test "It stops at either end of the list":
    let s = sessionOf("a", "b", "c")
    s.advancePicker("", fuzzy = true)
    s.moveSelection(-1)
    check s.selectedKey == "a"
    s.moveSelection(10)
    check s.selectedKey == "c"

  test "Wrapping, it goes on from the other end":
    let s = sessionOf("a", "b", "c")
    s.advancePicker("", fuzzy = true)
    s.moveSelection(-1, wrap = true)
    check s.selectedKey == "c"
    s.moveSelection(1, wrap = true)
    check s.selectedKey == "a"
    s.moveSelection(4, wrap = true)
    check s.selectedKey == "b"

  test "No rows, nothing selected":
    let s = sessionOf("a")
    s.advancePicker("zz", fuzzy = true)
    check s.selectedRow == -1
    check s.selectedItem.isNone
    s.moveSelection(1)
    check s.selected.isNone
    s.moveSelection(1, wrap = true)
    check s.selected.isNone

  test "The list scrolls to keep the selection shown":
    let s = sessionOf("a", "b", "c", "d", "e")
    s.advancePicker("", fuzzy = true)
    s.moveSelection(4)
    s.keepSelectionVisible(2)
    check s.topIndex == 3
    s.moveSelection(-4)
    s.keepSelectionVisible(2)
    check s.topIndex == 0

  test "A taller list shows the rows above the selection it now has room for":
    let s = sessionOf("a", "b", "c", "d", "e")
    s.advancePicker("", fuzzy = true)
    s.moveSelection(4)
    s.keepSelectionVisible(2)
    check s.topIndex == 3
    s.keepSelectionVisible(4)
    check s.topIndex == 1
    s.keepSelectionVisible(10)
    check s.topIndex == 0

suite "picker: dropping items":
  proc dropKeys(s: PickerSession, gone: varargs[string]) =
    let gone = @gone
    s.dropItems(
      proc(item: PickerItem): bool =
        item.key notin gone
    )

  test "The list keeps its order without them":
    let s = sessionOf("foo", "fob", "bar", "fo_o")
    s.advancePicker("fo", fuzzy = true)
    let before = s.rows
    s.dropKeys("fob")
    check "fob" in before
    check s.rows == before.filterIt(it != "fob")
    check s.matchedAll

  test "A query that adds to the last one matches only the items left":
    let s = sessionOf("foo", "fob", "bar", "fo_o")
    s.advancePicker("f", fuzzy = true)
    s.dropKeys("fob")
    s.advancePicker("fo", fuzzy = true)
    let fresh = sessionOf("foo", "bar", "fo_o")
    fresh.advancePicker("fo", fuzzy = true)
    check s.rows == fresh.rows

  test "Partly matched, the rest is matched after":
    var keys: seq[string]
    for i in 0 ..< 5000:
      keys.add "file" & $i & ".nim"
    let s = sessionOf(keys)
    s.advancePicker("f9", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    require not s.matchedAll
    s.dropKeys("file9.nim", "file4999.nim")
    s.advancePicker("f9", fuzzy = true)
    let whole = sessionOf(keys)
    whole.dropKeys("file9.nim", "file4999.nim")
    whole.advancePicker("f9", fuzzy = true)
    check s.rows == whole.rows

  test "The selection stays on its item":
    let s = sessionOf("a", "b", "c", "d")
    s.advancePicker("", fuzzy = true)
    s.moveSelection(2)
    s.dropKeys("a")
    s.advancePicker("", fuzzy = true)
    check s.selectedKey == "c"

  test "With its item gone, the selection follows the best":
    let s = sessionOf("a", "b", "c")
    s.advancePicker("", fuzzy = true)
    s.moveSelection(1)
    s.dropKeys("b")
    check s.selected.isNone
    check s.selectedKey == "a"

  test "The rows on screen stay when rows above them go":
    let s = sessionOf("a", "b", "c", "d", "e", "f")
    s.advancePicker("", fuzzy = true)
    s.topIndex = 3
    s.dropKeys("a", "b", "e")
    check s.rows[s.topIndex] == "d"

suite "picker: items in the order of their keys":
  test "Ties go by the key, not the order the items came in":
    let s = sessionOf("b/main", "c", "a/main")
    s.keyOrder = true
    s.advancePicker("main", fuzzy = true)
    check s.rows == @["a/main", "b/main"]

  test "Without it, ties go by the order the source gave":
    let s = sessionOf("b/main", "c", "a/main")
    s.advancePicker("main", fuzzy = true)
    check s.rows == @["b/main", "a/main"]

  test "An empty query lists every item by its key":
    let s = sessionOf("c", "a", "b")
    s.keyOrder = true
    s.advancePicker("", fuzzy = true)
    check s.rows == @["a", "b", "c"]

  test "An item that comes later goes in among the rows, the selection on its item":
    let s = sessionOf("c", "a")
    s.keyOrder = true
    s.advancePicker("", fuzzy = true)
    s.moveSelection(1)
    require s.selectedKey == "c"
    s.items.add item("b")
    s.advancePicker("", fuzzy = true)
    check s.rows == @["a", "b", "c"]
    check s.selectedKey == "c"

  test "Matched a slice at a time, the list is the one matched at once":
    var keys: seq[string]
    for i in countdown(4999, 0):
      keys.add "file" & $i & ".nim"
    let s = sessionOf(keys)
    s.keyOrder = true
    while not s.matchedAll:
      s.advancePicker("f9", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    let whole = sessionOf(keys)
    whole.keyOrder = true
    whole.advancePicker("f9", fuzzy = true)
    check s.rows == whole.rows

  test "An empty query over many items is ranked a slice at a time":
    var keys: seq[string]
    for i in countdown(19999, 0):
      keys.add "f" & $i
    let s = sessionOf(keys)
    s.keyOrder = true
    s.advancePicker("", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    check not s.matchedAll
    while not s.matchedAll:
      s.advancePicker("", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    check s.rows == keys.sorted

  test "A budget long enough ranks all at once":
    var keys: seq[string]
    for i in countdown(19999, 0):
      keys.add "f" & $i
    let s = sessionOf(keys)
    s.keyOrder = true
    s.advancePicker("", fuzzy = true, budget = some(initDuration(seconds = 10)))
    check s.matchedAll
    check s.rows == keys.sorted

  test "The selection keeps its row among many items":
    var keys: seq[string]
    for i in countdown(999, 0):
      keys.add "f" & $i
    let s = sessionOf(keys)
    s.keyOrder = true
    s.advancePicker("", fuzzy = true)
    s.selected = some(keys.find("f500"))
    check s.rows[s.selectedRow] == "f500"

suite "picker: the places of the keys an empty query found":
  proc keyOrdered(keys: varargs[string]): PickerSession =
    result = sessionOf(keys)
    result.keyOrder = true

  test "An empty query again lists the items by their keys":
    let s = keyOrdered("c", "a", "d", "b")
    s.advancePicker("", fuzzy = true)
    s.advancePicker("x", fuzzy = true)
    s.advancePicker("", fuzzy = true)
    check s.matchedAll
    check s.rows == @["a", "b", "c", "d"]

  test "Ties of a query go by the key":
    let s = keyOrdered("b/main", "c", "a/main", "d/main")
    s.advancePicker("", fuzzy = true)
    s.advancePicker("main", fuzzy = true)
    check s.rows == @["a/main", "b/main", "d/main"]

  test "Items that came after go in among them by their keys":
    let s = keyOrdered("d/main", "b/main")
    s.advancePicker("", fuzzy = true)
    s.items.add item("c/main")
    s.items.add item("a/main")
    s.advancePicker("main", fuzzy = true)
    check s.rows == @["a/main", "b/main", "c/main", "d/main"]
    s.advancePicker("", fuzzy = true)
    check s.rows == @["a/main", "b/main", "c/main", "d/main"]

  test "Items dropped, the rest keep the order of their keys":
    let s = keyOrdered("d", "b", "c", "a")
    s.advancePicker("", fuzzy = true)
    s.dropItems(
      proc(it: PickerItem): bool =
        it.key != "b"
    )
    s.items.add item("bb")
    s.advancePicker("x", fuzzy = true)
    s.advancePicker("", fuzzy = true)
    check s.rows == @["a", "bb", "c", "d"]

  test "A query of blanks narrowing an empty one lists each item once":
    let s = keyOrdered("c", "a", "b")
    s.advancePicker("", fuzzy = true)
    s.advancePicker(" ", fuzzy = true)
    s.advancePicker("  ", fuzzy = true)
    check s.rows == @["a", "b", "c"]

suite "picker: a slice at a time":
  test "Matched a slice at a time, the order is matchfuzzy()'s":
    var keys: seq[string]
    for i in 0 ..< 3000:
      keys.add "file" & $((i * 7919) mod 3000) & ".nim"
    let s = sessionOf(keys)
    while not s.matchedAll:
      s.advancePicker("f9", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    check s.rows == vimOrder(keys, "f9")
