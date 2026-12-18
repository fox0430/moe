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

import std/[algorithm, options, os, random, sequtils, strutils, times, unittest]

import ../src/moepkg/types
import ../src/moepkg/picker/[session, matching, picker_run]

proc item(key: string): PickerEntry =
  PickerEntry(key: key, display: key, target: PickerTarget(kind: ptkFile, path: key))

proc sessionOf(keys: varargs[string]): PickerSession =
  result = PickerSession()
  for key in keys:
    result.items.add item(key)

proc rows(s: PickerSession): seq[string] =
  for row in 0 ..< s.rowCount:
    result.add s.items.key(s.rowItem(row))

proc vimOrder(keys: seq[string], query: string): seq[string] =
  ## What matchfuzzy() gives, as the matcher's own tests check.
  for rank in fuzzyFilter(initFuzzyPattern(query), keys):
    result.add keys[rank.index]

proc selectedKey(s: PickerSession): string =
  let row = s.selectedRow
  if row >= 0:
    s.items.key(s.rowItem(row))
  else:
    ""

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

  test "With a budget, the list shown is none or the whole one":
    var keys: seq[string]
    for i in 0 ..< 5000:
      keys.add "file" & $i & ".nim"
    let whole = sessionOf(keys)
    whole.advancePicker("f9", fuzzy = true)
    let s = sessionOf(keys)
    while true:
      s.advancePicker("f9", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      if s.matches.valid:
        check s.rows == whole.rows
      if s.matchedAll:
        break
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
    check s.selectedTarget.isNone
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
      proc(items: PickerItems, i: int): bool =
        let key = items.key(i)
        key notin gone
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

  test "Dropped while matched, the list is made again over the rest":
    var keys: seq[string]
    for i in 0 ..< 5000:
      keys.add "file" & $i & ".nim"
    let s = sessionOf(keys)
    s.advancePicker("f9", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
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
    s.order = poKey
    s.advancePicker("main", fuzzy = true)
    check s.rows == @["a/main", "b/main"]

  test "Without it, ties go by the order the source gave":
    let s = sessionOf("b/main", "c", "a/main")
    s.advancePicker("main", fuzzy = true)
    check s.rows == @["b/main", "a/main"]

  test "An empty query lists every item by its key":
    let s = sessionOf("c", "a", "b")
    s.order = poKey
    s.advancePicker("", fuzzy = true)
    check s.rows == @["a", "b", "c"]

  test "An item that comes later goes in among the rows, the selection on its item":
    let s = sessionOf("c", "a")
    s.order = poKey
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
    s.order = poKey
    while not s.matchedAll:
      s.advancePicker("f9", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    let whole = sessionOf(keys)
    whole.order = poKey
    whole.advancePicker("f9", fuzzy = true)
    check s.rows == whole.rows

  test "An empty query over many items comes whole, by the keys":
    var keys: seq[string]
    for i in countdown(19999, 0):
      keys.add "f" & $i
    let s = sessionOf(keys)
    s.order = poKey
    while not s.matchedAll:
      s.advancePicker("", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    check s.rows == keys.sorted

  test "A budget long enough ranks all at once":
    var keys: seq[string]
    for i in countdown(19999, 0):
      keys.add "f" & $i
    let s = sessionOf(keys)
    s.order = poKey
    s.advancePicker("", fuzzy = true, budget = some(initDuration(seconds = 10)))
    check s.matchedAll
    check s.rows == keys.sorted

  test "The selection keeps its row among many items":
    var keys: seq[string]
    for i in countdown(999, 0):
      keys.add "f" & $i
    let s = sessionOf(keys)
    s.order = poKey
    s.advancePicker("", fuzzy = true)
    s.selected = some(keys.find("f500"))
    check s.rows[s.selectedRow] == "f500"

suite "picker: the places of the keys an empty query found":
  proc keyOrdered(keys: varargs[string]): PickerSession =
    result = sessionOf(keys)
    result.order = poKey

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
      proc(items: PickerItems, i: int): bool =
        let key = items.key(i)
        key != "b"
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

suite "picker: the matching thread":
  proc manyKeys(): seq[string] =
    for i in 0 ..< 20000:
      result.add "dir" & $(i mod 97) & "/file" & $i & ".nim"

  test "A query after another ends with its own list, and none older comes after":
    let keys = manyKeys()
    let s = sessionOf(keys)
    s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    s.advancePicker("d9 f2", fuzzy = true)
    check s.rows == vimOrder(keys, "d9 f2")
    sleep(50)
    s.advancePicker("d9 f2", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    check s.matchedAll
    check s.rows == vimOrder(keys, "d9 f2")

  test "Stopped, the thread lets go of the session":
    let s = sessionOf(manyKeys())
    holdMatching(true)
    s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    var waited = 0
    while not matchingFor(s.matchState) and waited < 2000:
      sleep(1)
      inc waited
    check matchingFor(s.matchState)
    stopMatching(s.matchState)
    check not matchingFor(s.matchState)
    holdMatching(false)
    s.advancePicker("f1", fuzzy = true)
    check s.matchedAll

  test "A session dropped while matched leaves the thread its items":
    holdMatching(true)
    block:
      let s = sessionOf(manyKeys())
      s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      var waited = 0
      while not matchingFor(s.matchState) and waited < 2000:
        sleep(1)
        inc waited
    # Freed items would be read here, the session gone.
    holdMatching(false)
    let s = sessionOf(manyKeys())
    s.advancePicker("f2", fuzzy = true)
    check s.rows == vimOrder(manyKeys(), "f2")

  test "On a lone CPU it waits while the main thread is busy, not while it waits for the list":
    let keys = manyKeys()
    let s = sessionOf(keys)
    pauseForMain(true)
    setMainBusy(true)
    s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    sleep(50)
    s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    check not s.matchedAll
    s.advancePicker("f1", fuzzy = true)
    check s.matchedAll
    check s.rows == vimOrder(keys, "f1")
    setMainBusy(false)
    pauseForMain(false)

  test "Nested, the main thread is busy until the outer work ends":
    let keys = manyKeys()
    let s = sessionOf(keys)
    pauseForMain(true)
    setMainBusy(true)
    setMainBusy(true)
    setMainBusy(false)
    s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    sleep(50)
    s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    check not s.matchedAll
    setMainBusy(false)
    s.advancePicker("f1", fuzzy = true)
    check s.rows == vimOrder(keys, "f1")
    pauseForMain(false)

  test "Each failure is kept to be told, its list empty, and the next query matched":
    let keys = manyKeys()
    let s = sessionOf(keys)
    failMerges(true)
    try:
      s.advancePicker("f1", fuzzy = true)
      check s.matchedAll
      check s.rowCount == 0
      let failures = s.takeMatchFailures()
      check failures.len == 1 and "a merge failed for a test" in failures[0]
      s.advancePicker("f2", fuzzy = true)
      check s.matchedAll
      check s.takeMatchFailures().len == 1
    finally:
      failMerges(false)
    s.advancePicker("f3", fuzzy = true)
    check s.rows == vimOrder(keys, "f3")
    check s.takeMatchFailures().len == 0

  proc waitMadeOf(s: PickerSession): bool =
    ## Whether the list of the last request was made, not taken.
    var waited = 0
    while madeGen(s.matchState) != s.asked.gen and waited < 10_000:
      sleep(1)
      inc waited
    madeGen(s.matchState) == s.asked.gen

  test "Erasing, a longer query's list made late is not shown for the shorter one":
    let keys = manyKeys()
    let s = sessionOf(keys)
    s.advancePicker("f1", fuzzy = true)
    s.moveSelection(3)
    let selected = s.selectedKey
    s.askPicker("f12", fuzzy = true)
    check s.waitMadeOf()
    holdMatching(true)
    try:
      s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      check s.rows == vimOrder(keys, "f1")
      check s.selectedKey == selected
    finally:
      holdMatching(false)
    s.advancePicker("f1", fuzzy = true)
    check s.rows == vimOrder(keys, "f1")
    check s.selectedKey == selected

  test "A shorter query's list made late stands in for a longer one":
    let keys = manyKeys()
    let s = sessionOf(keys)
    s.advancePicker("f", fuzzy = true)
    s.askPicker("f1", fuzzy = true)
    check s.waitMadeOf()
    holdMatching(true)
    try:
      s.advancePicker("f12", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      check s.rows == vimOrder(keys, "f1")
    finally:
      holdMatching(false)
    s.advancePicker("f12", fuzzy = true)
    check s.rows == vimOrder(keys, "f12")

  test "A list made late for the other kind of matching is not shown":
    let keys = manyKeys()
    let s = sessionOf(keys)
    s.advancePicker("f", fuzzy = true)
    s.askPicker("f1", fuzzy = false)
    check s.waitMadeOf()
    holdMatching(true)
    try:
      s.advancePicker("f12", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      check s.rows == vimOrder(keys, "f")
    finally:
      holdMatching(false)
    s.advancePicker("f12", fuzzy = true)
    check s.rows == vimOrder(keys, "f12")

  test "Erasing again, a list made late nearer than the shown one is shown":
    let keys = manyKeys()
    let s = sessionOf(keys)
    s.advancePicker("f123", fuzzy = true)
    s.askPicker("f12", fuzzy = true)
    check s.waitMadeOf()
    holdMatching(true)
    try:
      s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      check s.rows == vimOrder(keys, "f12")
    finally:
      holdMatching(false)
    s.advancePicker("f1", fuzzy = true)
    check s.rows == vimOrder(keys, "f1")

  test "Erasing and typing again, a shorter query's list made late does not replace the asked one's":
    let keys = manyKeys()
    let s = sessionOf(keys)
    s.advancePicker("f1", fuzzy = true)
    s.moveSelection(3)
    let selected = s.selectedKey
    s.askPicker("f", fuzzy = true)
    check s.waitMadeOf()
    holdMatching(true)
    try:
      s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      check s.rows == vimOrder(keys, "f1")
      check s.selectedKey == selected
    finally:
      holdMatching(false)
    s.advancePicker("f1", fuzzy = true)
    check s.rows == vimOrder(keys, "f1")
    check s.selectedKey == selected

  test "With no list shown yet, a shorter query's list made late is shown":
    let keys = manyKeys()
    let s = sessionOf(keys)
    s.askPicker("f", fuzzy = true)
    check s.waitMadeOf()
    holdMatching(true)
    try:
      s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      check s.rows == vimOrder(keys, "f")
    finally:
      holdMatching(false)
    s.advancePicker("f1", fuzzy = true)
    check s.rows == vimOrder(keys, "f1")

  test "With no list shown yet, a longer query's list made late is not shown":
    let keys = manyKeys()
    let s = sessionOf(keys)
    s.askPicker("f12", fuzzy = true)
    check s.waitMadeOf()
    holdMatching(true)
    try:
      s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      check s.rows.len == 0
    finally:
      holdMatching(false)
    s.advancePicker("f1", fuzzy = true)
    check s.rows == vimOrder(keys, "f1")

  test "A list made late for a query differing in blanks stands in":
    let keys = manyKeys()
    let s = sessionOf(keys)
    s.advancePicker("f", fuzzy = true)
    s.askPicker(" f1 ", fuzzy = true)
    check s.waitMadeOf()
    holdMatching(true)
    try:
      s.advancePicker("f1", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      check s.rows == vimOrder(keys, "f1")
    finally:
      holdMatching(false)
    s.advancePicker("f1", fuzzy = true)
    check s.rows == vimOrder(keys, "f1")

  test "A failed list made late does not stand in":
    let keys = manyKeys()
    let s = sessionOf(keys)
    s.advancePicker("f", fuzzy = true)
    failMerges(true)
    try:
      s.askPicker("f1", fuzzy = true)
      check s.waitMadeOf()
    finally:
      failMerges(false)
    holdMatching(true)
    try:
      s.advancePicker("f12", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
      check s.rows == vimOrder(keys, "f")
    finally:
      holdMatching(false)
    s.advancePicker("f12", fuzzy = true)
    check s.rows == vimOrder(keys, "f12")
    check s.takeMatchFailures().len == 1

  test "A failure is kept though a newer list came before it was taken":
    let keys = manyKeys()
    let s = sessionOf(keys)
    failMerges(true)
    try:
      s.askPicker("f1", fuzzy = true)
      check s.waitMadeOf()
    finally:
      failMerges(false)
    s.askPicker("f2", fuzzy = true)
    check s.waitMadeOf()
    s.advancePicker("f2", fuzzy = true)
    check s.rows == vimOrder(keys, "f2")
    check s.takeMatchFailures().len == 1

  test "A merge failed half done, the list is matched again over every item":
    var keys = manyKeys()
    let s = sessionOf(keys)
    s.advancePicker("f1", fuzzy = true)
    # Items added, fewer than a chunk: the list made goes into a merge with
    # theirs.
    for i in 0 ..< 500:
      keys.add "more/file1" & $i & ".nim"
      s.items.add item(keys[^1])
    failMerges(true)
    try:
      s.advancePicker("f1", fuzzy = true)
    finally:
      failMerges(false)
    check s.takeMatchFailures().len == 1
    keys.add "last/file1.nim"
    s.items.add item(keys[^1])
    s.advancePicker("f1", fuzzy = true)
    check s.rows == vimOrder(keys, "f1")

  test "Dropped, the lists keep their order without matching again":
    let s = sessionOf("foo", "fob", "afo", "fo")
    s.advancePicker("fo", fuzzy = true)
    let gen = s.matches.gen
    s.dropItems(
      proc(items: PickerItems, i: int): bool =
        let key = items.key(i)
        key != "fob"
    )
    check s.matches.gen == gen
    check s.rows == vimOrder(@["foo", "afo", "fo"], "fo")
    s.advancePicker("fo", fuzzy = true)
    check s.rows == vimOrder(@["foo", "afo", "fo"], "fo")

suite "picker: the lists against a plain sort":
  proc reference(s: PickerSession, query: string, fuzzy: bool): seq[string] =
    ## Every item matched at once and sorted, as the lists must end.
    let pattern = initFuzzyPattern(query, fuzzy)
    var matcher: FuzzyMatcher
    var ranks: seq[FuzzyRank]
    for i, item in s.items:
      if pattern.isEmpty:
        ranks.add FuzzyRank(index: i)
      else:
        let rank = matcher.fuzzyRank(pattern, s.items.chars(item.key), i)
        if rank.isSome:
          ranks.add rank.get
    let keyOrder = s.order == poKey
    ranks.sort(
      proc(a, b: FuzzyRank): int =
        if keyOrder and a.score == b.score and a.exact == b.exact:
          result = cmp(s.items.key(a.index), s.items.key(b.index))
          if result != 0:
            return
        result = cmpFuzzyRank(a, b)
    )
    for rank in ranks:
      result.add s.items.key(rank.index)

  proc randomRun(seed: int, keyOrder: bool) =
    var r = initRand(seed)
    const Letters = "abcf/._"
    proc randomKey(r: var Rand): string =
      for _ in 0 ..< r.rand(1 .. 12):
        result.add Letters[r.rand(Letters.high)]

    let s = PickerSession(order: (if keyOrder: poKey else: poArrival))
    for _ in 0 ..< r.rand(0 .. 3000):
      s.items.add item(r.randomKey)
    var query = ""
    var fuzzy = true
    for _ in 0 ..< 60:
      case r.rand(0 .. 9)
      of 0 .. 3:
        query.add (if r.rand(0 .. 5) == 0: ' '
        else: Letters[r.rand(Letters.high)])
      of 4 .. 5:
        if query.len > 0:
          query.setLen query.len - 1
      of 6:
        fuzzy = not fuzzy
      of 7 .. 8:
        for _ in 0 ..< r.rand(1 .. 2000):
          s.items.add item(r.randomKey)
      else:
        let gone = r.rand(Letters.high)
        s.dropItems(
          proc(items: PickerItems, i: int): bool =
            let key = items.key(i)
            key[0] != Letters[gone] or key.len > 3
        )
      if r.rand(0 .. 2) == 0:
        s.advancePicker(query, fuzzy)
        check s.matchedAll
        check s.rows == s.reference(query, fuzzy)
      else:
        s.advancePicker(query, fuzzy, budget = some(initDuration(nanoseconds = 1)))
    s.advancePicker(query, fuzzy)
    check s.rows == s.reference(query, fuzzy)
    stopMatching(s.matchState)

  test "Typed, erased, switched and with items coming and going":
    for seed in 1 .. 20:
      randomRun(seed, keyOrder = false)

  test "The same in the order of the keys":
    for seed in 21 .. 40:
      randomRun(seed, keyOrder = true)

  test "A long list with a few items coming at a time":
    # Few keys, so ranks tie and the keys and indexes break the ties.
    const Letters = "abf/"
    var r = initRand(41)
    proc randomKey(r: var Rand): string =
      for _ in 0 ..< r.rand(1 .. 6):
        result.add Letters[r.rand(Letters.high)]

    let inserts = fewInserts()
    for keyOrder in [false, true]:
      for query in ["", "a", "b/f"]:
        let s = PickerSession(order: (if keyOrder: poKey else: poArrival))
        for _ in 0 ..< 20000:
          s.items.add item(r.randomKey)
        s.advancePicker(query, fuzzy = true)
        for _ in 0 ..< 20:
          for _ in 0 ..< r.rand(1 .. 800):
            s.items.add item(r.randomKey)
          s.advancePicker(query, fuzzy = true)
          check s.rows == s.reference(query, fuzzy = true)
        stopMatching(s.matchState)
    check fewInserts() > inserts

  test "A newer request stops an insert of the few":
    if not matchingThreaded():
      skip()
    else:
      var r = initRand(42)
      proc randomKey(r: var Rand): string =
        for _ in 0 ..< r.rand(1 .. 6):
          result.add "abf/"[r.rand(3)]

      let s = PickerSession()
      for _ in 0 ..< 200_000:
        s.items.add item("f" & r.randomKey)
      s.advancePicker("f", fuzzy = true)
      for _ in 0 ..< 100:
        s.items.add item("f" & r.randomKey)
      holdInserts(true)
      try:
        s.askPicker("f", fuzzy = true)
        var waited = 0
        while not heldInInsert() and waited < 10_000:
          sleep(1)
          inc waited
        check heldInInsert()
        s.askPicker("fa", fuzzy = true)
      finally:
        holdInserts(false)
      s.advancePicker("fa", fuzzy = true)
      check s.rows == s.reference("fa", fuzzy = true)
      s.advancePicker("f", fuzzy = true)
      check s.rows == s.reference("f", fuzzy = true)
      stopMatching(s.matchState)

suite "picker: the lists' memory":
  proc mappedKeys(count = 60000): seq[string] =
    # Enough ranks for a list of mapped pages.
    for i in 0 ..< count:
      result.add "f" & $i

  test "The list shown is the thread's, not a copy":
    let s = sessionOf(mappedKeys())
    s.advancePicker("f", fuzzy = true)
    check s.matches.ranks.len == 60000
    check s.matches.ranks.dataOf == s.matchState.ranks.dataOf
    stopMatching(s.matchState)

  test "Dropping items keeps the two lists one":
    let s = sessionOf(mappedKeys())
    s.advancePicker("f", fuzzy = true)
    let p = s.matches.ranks.dataOf
    s.dropItems(
      proc(items: PickerItems, i: int): bool =
        let key = items.key(i)
        key != "f1"
    )
    check s.matches.ranks.len == 59999
    check s.matches.ranks.dataOf == s.matchState.ranks.dataOf
    check s.matches.ranks.dataOf == p
    stopMatching(s.matchState)

  when not defined(windows):
    test "Lists given back while none grows are unmapped":
      if not matchingThreaded():
        skip()
      else:
        let s = sessionOf(mappedKeys())
        s.advancePicker("f", fuzzy = true)
        # The list of "f" goes from both threads.
        s.advancePicker("f1", fuzzy = true)
        var waited = 0
        while pagesHeld() > 0 and waited < 2000:
          sleep(1)
          inc waited
        check pagesHeld() == 0
        stopMatching(s.matchState)

    proc request(s: PickerSession, gen: int, query: string, growing: bool) =
      if s.matchState.isNil:
        s.matchState = PickerMatchState()
      askMatching(s.matchState, gen, query, fuzzy = true, s.order, s.items, growing)

    proc waitList(s: PickerSession): Made =
      ## The list made of every item there is.
      var waited = 0
      while waited < 10_000:
        let made = takeMade(s.matchState)
        if made.isSome and made.get.covered == s.items.len:
          return made.get
        sleep(1)
        inc waited

    proc heldIs(n: int): bool =
      ## Whether `n` buffers are held before long.
      var waited = 0
      while pagesHeld() != n and waited < 2000:
        sleep(1)
        inc waited
      pagesHeld() == n

    proc growingSession(gen: int, count = 60000): PickerSession =
      ## A list made twice as the items grow: the first one's buffer is kept.
      result = sessionOf(mappedKeys(count))
      for _ in 0 ..< 2:
        result.items.add item("f")
        result.request(gen, "f", growing = true)
        doAssert result.waitList.ranks.len == result.items.len
      doAssert heldIs(1)

    test "The spare kept while the items grow goes once they grow no more":
      if not matchingThreaded():
        skip()
      else:
        let s = growingSession(nextGen())
        endGrowing()
        check heldIs(0)
        stopMatching(s.matchState)

    test "The list asked for as the items end is made in the spare":
      if not matchingThreaded():
        skip()
      else:
        let gen = nextGen()
        let s = growingSession(gen)
        let maps = pagesMapped()
        s.items.add item("f")
        s.request(gen, "f", growing = false)
        endGrowing()
        check s.waitList.ranks.len == s.items.len
        check pagesMapped() == maps
        # The list it replaced goes, as the items grow no more.
        check heldIs(0)
        stopMatching(s.matchState)

    test "The last list is made in the spare when asked for during a step":
      if not matchingThreaded():
        skip()
      else:
        let gen = nextGen()
        # Long enough for an insert to look for a newer request.
        let s = growingSession(gen, 200_000)
        let maps = pagesMapped()
        holdInserts(true)
        try:
          s.items.add item("f")
          s.request(gen, "f", growing = true)
          var waited = 0
          while not heldInInsert() and waited < 10_000:
            sleep(1)
            inc waited
          check heldInInsert()
          s.items.add item("f")
          s.request(gen, "f", growing = false)
        finally:
          holdInserts(false)
        check s.waitList.ranks.len == s.items.len
        check pagesMapped() == maps
        check heldIs(0)
        stopMatching(s.matchState)

    test "A query matching nothing keeps no spare of the last one's":
      if not matchingThreaded():
        skip()
      else:
        let s = growingSession(nextGen())
        s.request(nextGen(), "fz", growing = true)
        check s.waitList.ranks.len == 0
        check heldIs(0)
        stopMatching(s.matchState)

    test "An emptied query keeps no spare while the items grow":
      if not matchingThreaded():
        skip()
      else:
        let s = growingSession(nextGen())
        s.run = PickerRun(kind: prkFiles) # Not ended
        s.askPicker("", fuzzy = true)
        check heldIs(0)
        stopMatching(s.matchState)

    test "A stop keeps no spare while the items grow":
      if not matchingThreaded():
        skip()
      else:
        let s = growingSession(nextGen())
        stopMatching(s.matchState)
        check heldIs(0)
