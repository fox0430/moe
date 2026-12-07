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

import std/[sequtils, unittest]

import ../src/moepkg/types

proc item(key: string): PickerItem =
  PickerItem(key: key, target: PickerTarget(kind: ptkFile, path: key))

proc keys(items: PickerItems): seq[string] =
  for item in items:
    result.add item.key

suite "picker: the items":
  test "Items stay where they are while more are added":
    var items: PickerItems
    items.add item("0")
    let first = items[0].addr
    var places: seq[pointer]
    for i in 1 ..< 3000:
      items.add item($i)
      if i mod 1000 == 0:
        places.add items[i].addr
    check items.len == 3000
    check items[0].addr == first
    check items[1000].addr == places[0]
    check items[2000].addr == places[1]
    check items[0].key == "0"
    check items[2999].key == "2999"

  test "Read in the order they were added":
    let list = (0 ..< 2500).mapIt(item($it))
    let items = list.toPickerItems
    check items.len == 2500
    check items.keys == list.mapIt(it.key)
    var indices: seq[int]
    for i, item in items:
      check item.key == $i
      indices.add i
    check indices == toSeq(0 ..< 2500)

  test "An item can be changed in place":
    var items = @[item("a"), item("b")].toPickerItems
    items[1].key = "c"
    check items.keys == @["a", "c"]
    let taken = move(items[0])
    check taken.key == "a"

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
