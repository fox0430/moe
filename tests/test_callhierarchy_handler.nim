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

import ../src/moepkg/lsp/protocol/types as lspTypes
import ../src/moepkg/callhierarchy_viewer
import ../src/moepkg/command_handlers/callhierarchy_handler
import ../src/moepkg/key_bindings

proc makeCallHierarchyItem(
    name: string,
    uri: string,
    line: int,
    col: int,
    detail: Option[string] = none(string),
): lspTypes.CallHierarchyItem =
  ## Helper to create a CallHierarchyItem for testing
  result.name = name
  result.kind = skFunction
  result.uri = uri
  result.range = lspTypes.Range(
    start: lspTypes.Position(line: line, character: col),
    `end`: lspTypes.Position(line: line, character: col + name.len),
  )
  result.selectionRange = result.range
  result.detail = detail

proc makeTestState(): CallHierarchyViewerState =
  ## Create a test state with multiple items
  let items = @[
    makeCallHierarchyItem("foo", "file:///test.nim", 0, 0),
    makeCallHierarchyItem("bar", "file:///test.nim", 10, 0),
    makeCallHierarchyItem("baz", "file:///test.nim", 20, 0),
  ]
  newCallHierarchyViewerState(items, chvkPrepare)

proc makeEmptyTestState(): CallHierarchyViewerState =
  ## Create a test state with no items
  let items: seq[lspTypes.CallHierarchyItem] = @[]
  newCallHierarchyViewerState(items, chvkPrepare)

suite "CallHierarchyViewerState - waitingForG reset":
  test "fresh CallHierarchyViewerState has waitingForG reset":
    let state = makeTestState()

    check state.waitingForG == false

suite "callhierarchy_handler: handleCallHierarchyModeKey - Escape":
  test "Escape key returns chvrQuit":
    let state = makeTestState()
    let keyCombo = toSpecialKeyCombo(skEscape)

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrQuit

suite "callhierarchy_handler: handleCallHierarchyModeKey - q":
  test "q key returns chvrQuit":
    let state = makeTestState()
    let keyCombo = toKeyCombo('q')

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrQuit

suite "callhierarchy_handler: handleCallHierarchyModeKey - colon":
  test "Colon key returns chvrEnterCommand":
    let state = makeTestState()
    let keyCombo = toKeyCombo(':')

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrEnterCommand

suite "callhierarchy_handler: handleCallHierarchyModeKey - j":
  test "j key moves down":
    let state = makeTestState()
    let keyCombo = toKeyCombo('j')

    check state.selectedIndex == 0

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrHandled
    check state.selectedIndex == 1

suite "callhierarchy_handler: handleCallHierarchyModeKey - Enter":
  test "Enter key returns chvrJumpToItem with selected item":
    let state = makeTestState()
    state.selectedIndex = 1
    let keyCombo = toSpecialKeyCombo(skEnter)

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrJumpToItem
    check result.targetItem.name == "bar"

  test "Enter key with empty state returns chvrError":
    let state = makeEmptyTestState()
    let keyCombo = toSpecialKeyCombo(skEnter)

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrError
    check result.errorMessage == "No item selected"

suite "callhierarchy_handler: handleCallHierarchyModeKey - i":
  test "i key returns chvrRequestIncoming with selected item":
    let state = makeTestState()
    state.selectedIndex = 1
    let keyCombo = toKeyCombo('i')

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrRequestIncoming
    check result.targetItem.name == "bar"

  test "i key with empty state returns chvrError":
    let state = makeEmptyTestState()
    let keyCombo = toKeyCombo('i')

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrError
    check result.errorMessage == "No item selected"

suite "callhierarchy_handler: handleCallHierarchyModeKey - o":
  test "o key returns chvrRequestOutgoing with selected item":
    let state = makeTestState()
    state.selectedIndex = 2
    let keyCombo = toKeyCombo('o')

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrRequestOutgoing
    check result.targetItem.name == "baz"

  test "modified i and o fall through instead of requesting calls":
    let state = makeTestState()
    state.selectedIndex = 2
    for m in [{kmCtrl}, {kmAlt}]:
      for ch in ["i", "o"]:
        let result = handleCallHierarchyModeKey(
          state, 10, KeyCombo(isSpecial: false, char: ch, modifiers: m)
        )
        check result.kind == chvrUnhandled

  test "o key with empty state returns chvrError":
    let state = makeEmptyTestState()
    let keyCombo = toKeyCombo('o')

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrError
    check result.errorMessage == "No item selected"

suite "callhierarchy_handler: handleCallHierarchyModeKey - keys after g":
  test "i and o after g cancel gg and still request calls":
    let state = makeTestState()
    state.selectedIndex = 1

    discard handleCallHierarchyModeKey(state, 10, toKeyCombo('g'))
    let incoming = handleCallHierarchyModeKey(state, 10, toKeyCombo('i'))
    check not state.waitingForG
    check incoming.kind == chvrRequestIncoming
    check incoming.targetItem.name == "bar"

    discard handleCallHierarchyModeKey(state, 10, toKeyCombo('g'))
    let outgoing = handleCallHierarchyModeKey(state, 10, toKeyCombo('o'))
    check not state.waitingForG
    check outgoing.kind == chvrRequestOutgoing
    check outgoing.targetItem.name == "bar"

suite "callhierarchy_handler: handleCallHierarchyModeKey - unhandled":
  test "Unhandled key returns chvrUnhandled":
    let state = makeTestState()
    let keyCombo = toKeyCombo('x')

    let result = handleCallHierarchyModeKey(state, 10, keyCombo)

    check result.kind == chvrUnhandled
