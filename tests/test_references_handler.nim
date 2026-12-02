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

import std/unittest
import ../src/moepkg/references_viewer
import ../src/moepkg/command_handlers/references_handler
import ../src/moepkg/key_bindings

suite "references_handler: Handler creation":
  test "fresh ReferencesViewerState has waitingForG reset":
    let items = @[
      ReferenceItem(path: "/a.nim", line: 0, column: 0, text: ""),
      ReferenceItem(path: "/b.nim", line: 0, column: 0, text: ""),
      ReferenceItem(path: "/c.nim", line: 0, column: 0, text: ""),
    ]
    let state = newReferencesViewerState(items)

    check state.waitingForG == false

suite "references_handler: Navigation keys":
  test "j key moves down":
    let items = @[
      ReferenceItem(path: "/a.nim", line: 0, column: 0, text: ""),
      ReferenceItem(path: "/b.nim", line: 0, column: 0, text: ""),
      ReferenceItem(path: "/c.nim", line: 0, column: 0, text: ""),
    ]
    let state = newReferencesViewerState(items)
    let keyCombo = toKeyCombo('j')

    let result = handleReferencesModeKey(state, 10, keyCombo)

    check result.kind == rvrHandled
    check state.selectedIndex == 1

suite "references_handler: Quit commands":
  test "q key returns quit result":
    let items = @[ReferenceItem(path: "/file.nim", line: 0, column: 0, text: "")]
    let state = newReferencesViewerState(items)
    let keyCombo = toKeyCombo('q')

    let result = handleReferencesModeKey(state, 10, keyCombo)

    check result.kind == rvrQuit

  test "Escape key returns quit result":
    let items = @[ReferenceItem(path: "/file.nim", line: 0, column: 0, text: "")]
    let state = newReferencesViewerState(items)
    let keyCombo = toSpecialKeyCombo(skEscape)

    let result = handleReferencesModeKey(state, 10, keyCombo)

    check result.kind == rvrQuit

suite "references_handler: Enter command mode":
  test ": key returns enter command result":
    let items = @[ReferenceItem(path: "/file.nim", line: 0, column: 0, text: "")]
    let state = newReferencesViewerState(items)
    let keyCombo = toKeyCombo(':')

    let result = handleReferencesModeKey(state, 10, keyCombo)

    check result.kind == rvrEnterCommand

suite "references_handler: Jump to reference":
  test "Enter key returns jump result with selected item":
    let items = @[
      ReferenceItem(path: "/first.nim", line: 10, column: 5, text: "first"),
      ReferenceItem(path: "/second.nim", line: 20, column: 10, text: "second"),
    ]
    let state = newReferencesViewerState(items)
    state.selectedIndex = 1
    let keyCombo = toSpecialKeyCombo(skEnter)

    let result = handleReferencesModeKey(state, 10, keyCombo)

    check result.kind == rvrJumpToReference
    check result.targetItem.path == "/second.nim"
    check result.targetItem.line == 20
    check result.targetItem.column == 10
    check result.targetItem.text == "second"

  test "Enter key on empty state returns error":
    let state = newReferencesViewerState(@[])
    let keyCombo = toSpecialKeyCombo(skEnter)

    let result = handleReferencesModeKey(state, 10, keyCombo)

    check result.kind == rvrError
    check result.errorMessage == "No reference selected"

suite "references_handler: Unhandled keys":
  test "unhandled key returns unhandled result":
    let items = @[ReferenceItem(path: "/file.nim", line: 0, column: 0, text: "")]
    let state = newReferencesViewerState(items)
    let keyCombo = toKeyCombo('x') # x is not a handled key

    let result = handleReferencesModeKey(state, 10, keyCombo)

    check result.kind == rvrUnhandled
