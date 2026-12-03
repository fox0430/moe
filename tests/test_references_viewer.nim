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
import ../src/moepkg/references_viewer

suite "ReferencesViewer - State creation":
  test "newReferencesViewerState creates state with items":
    let items = @[
      ReferenceItem(path: "/path/to/file.nim", line: 10, column: 5, text: ""),
      ReferenceItem(path: "/path/to/other.nim", line: 20, column: 0, text: ""),
    ]
    let state = newReferencesViewerState(items)

    check state.items.len == 2
    check state.selectedIndex == 0
    check state.title == "References"

  test "newReferencesViewerState creates empty state":
    let state = newReferencesViewerState(@[])

    check state.items.len == 0
    check state.selectedIndex == 0

  test "newReferencesViewerState with custom title":
    let items = @[ReferenceItem(path: "/file.nim", line: 0, column: 0, text: "")]
    let state = newReferencesViewerState(items, "Definitions")

    check state.title == "Definitions"

suite "ReferencesViewer - Formatting":
  test "formatLine formats item correctly":
    let item = ReferenceItem(path: "/path/to/file.nim", line: 9, column: 4, text: "")

    let formatted = item.formatLine
    check formatted == "/path/to/file.nim 10 Line 5 Col"

  test "formatLine uses 1-indexed line and column":
    let item = ReferenceItem(path: "/file.nim", line: 0, column: 0, text: "")

    let formatted = item.formatLine
    check formatted == "/file.nim 1 Line 1 Col"

  test "getItem + formatLine returns formatted line at index":
    let items = @[
      ReferenceItem(path: "/a.nim", line: 5, column: 10, text: ""),
      ReferenceItem(path: "/b.nim", line: 15, column: 20, text: ""),
    ]
    let state = newReferencesViewerState(items)

    check state.getItem(0).get.formatLine == "/a.nim 6 Line 11 Col"
    check state.getItem(1).get.formatLine == "/b.nim 16 Line 21 Col"
