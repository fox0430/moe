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

import std/[options, atomics, sequtils, strutils, unittest]

import ../src/moepkg/[page_seq, types]

var given: Atomic[int]

proc countGiven() {.nimcall, gcsafe, raises: [].} =
  discard given.fetchAdd(1)

proc item(key: string): PickerEntry =
  PickerEntry(key: key, target: PickerTarget(kind: ptkFile, path: key))

proc keys(items: PickerItems): seq[string] =
  for i in 0 ..< items.len:
    result.add items.key(i)

suite "picker: the items":
  test "clampedInt32 cuts a value to the range of int32 at both ends":
    check clampedInt32(5) == 5
    check clampedInt32(int(int32.high) + 1) == int32.high
    check clampedInt32(int(int32.low) - 1) == int32.low

  test "Items stay where they are while more are added":
    var items: PickerItems
    items.add item("0")
    let first = items[0].addr
    var places: seq[pointer]
    # Over several blocks.
    for i in 1 ..< 40000:
      items.add item($i)
      if i mod 10000 == 0:
        places.add items[i].addr
    check items.len == 40000
    check items[0].addr == first
    check items[10000].addr == places[0]
    check items[30000].addr == places[2]
    check items.key(0) == "0"
    check items.key(39999) == "39999"

  when not defined(windows):
    test "The first item maps a block and a page of text, given back to the OS":
      setPagesBackHook(countGiven)
      given.store(0)
      let held = pagesHeld()
      let maps = pagesMapped()
      block:
        var items: PickerItems
        items.add item("0")
        check pagesMapped() == maps + 2
        check given.load == 0
      check given.load == 2
      check pagesHeld() == held + 2
      var spare: PageBuffer
      settlePages(spare, keep = false)
      check pagesHeld() == held
      setPagesBackHook(nil)

  test "Read in the order they were added":
    let list = (0 ..< 2500).mapIt(item($it))
    let items = list.toPickerItems
    check items.len == 2500
    check items.keys == list.mapIt(it.key)
    var indices: seq[int]
    for i, item in items:
      check items.textOf(item.key) == $i
      indices.add i
    check indices == toSeq(0 ..< 2500)

  test "An item can be changed in place":
    var items = @[item("a"), item("b")].toPickerItems
    items[1].keyAt = 3
    check items[1].keyAt == 3
    check items.keys == @["a", "b"]
    let taken = move(items[0])
    check items.textOf(taken.key) == "a"

  test "An item takes 64 bytes, as a source may list millions":
    check sizeof(PickerItem) == 64

  test "The rest is kept with the key but is no part of it":
    var items: PickerItems
    items.add("a:foo  ", PickerItemTarget(kind: ptkFile), rest = some(2))
    items.add("b", PickerItemTarget(kind: ptkFile), rest = some(0))
    items.add("c", PickerItemTarget(kind: ptkFile))
    check items.keys == @["a:foo", "b", "c"]
    check items.rest(0) == "  "
    check items.rest(1) == ""
    check items[1].seeks
    check not items[2].seeks
    items[0].endSeek()
    check not items[0].seeks

  test "An index past the items is refused":
    var items = @[item("a")].toPickerItems
    expect IndexDefect:
      discard items[1]
    expect IndexDefect:
      discard items[-1]
    let none = PickerItems()
    check none.len == 0
    expect IndexDefect:
      discard none[0]

suite "picker: the items' text":
  test "The text read before stays where it is as more is added":
    var items: PickerItems
    let long = repeat('x', 3000)
    items.add(long, PickerItemTarget(kind: ptkFile))
    let first = items.chars(items[0].key)[0].unsafeAddr
    for i in 0 ..< 1000:
      items.add(long & $i, PickerItemTarget(kind: ptkFile))
    check items.chars(items[0].key)[0].unsafeAddr == first
    check items.key(0) == long
    check items.key(1000) == long & "999"

  test "A key longer than a page, or empty, is kept whole":
    var items: PickerItems
    let huge = repeat('y', 3 shl 20)
    items.add("a", PickerItemTarget(kind: ptkFile))
    items.add(huge, PickerItemTarget(kind: ptkFile))
    items.add("", PickerItemTarget(kind: ptkFile))
    items.add("b", PickerItemTarget(kind: ptkFile))
    check items.keys == @["a", huge, "", "b"]
    check items.chars(items[2].key).len == 0

  test "What shows is the display, else the key":
    var items: PickerItems
    items.add(PickerEntry(key: "k", display: "1 k", keyAt: 2))
    items.add(PickerEntry(key: "j"))
    check items.shown(0) == "1 k"
    check items[0].keyAt == 2
    check items.shown(1) == "j"

  test "A display that is the key is not kept twice":
    var items: PickerItems
    items.add(PickerEntry(key: "a/b", display: "a/b"))
    check items[0].display.len == 0
    check items.shown(0) == "a/b"

  test "A view reads the items' text as it was":
    var items = @[item("a"), item("bc")].toPickerItems
    let view = items.view
    let hold = items.hold
    items = PickerItems()
    check view.count == 2
    check @(view.keyAt(1)) == @['b', 'c']
    discard hold

  test "Keys compare as strings do":
    for (a, b) in [("", ""), ("", "a"), ("a", "b"), ("ab", "a"), ("b", "ab")]:
      check cmpChars(a, b) == cmp(a, b)
