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

## Tests for buffer_manager_handler.nim

import std/[unittest, options]

import ../src/moepkg/[buffer, buffer_manager, key_bindings]
import ../src/moepkg/command_handlers/buffer_manager_handler

proc createTestBufferManagerState(): BufferManagerState =
  ## Create a BufferManagerState with test entries
  let state = newBufferManagerState()
  # Non-consecutive numbers so a result carrying a list position instead of a
  # buffer id cannot pass by accident.
  let bufferInfos = @[
    BufferInfo(
      number: 3, filePath: some("/file1.nim"), isModified: false, isActive: true
    ),
    BufferInfo(
      number: 5, filePath: some("/file2.nim"), isModified: true, isActive: false
    ),
    BufferInfo(
      number: 8, filePath: some("/file3.nim"), isModified: false, isActive: false
    ),
  ]
  state.updateEntries(bufferInfos)
  result = state

suite "buffer_manager_handler: Constructor":
  test "fresh BufferManagerState has waitingForG reset":
    let bmState = newBufferManagerState()

    check bmState != nil
    check bmState.waitingForG == false

suite "buffer_manager_handler: Result Types":
  test "bmrHandled result":
    let result = BufferManagerResult(kind: bmrHandled)
    check result.kind == bmrHandled

  test "bmrSelectBuffer result":
    let result = BufferManagerResult(kind: bmrSelectBuffer, bufferNumber: BufferId(2))
    check result.kind == bmrSelectBuffer
    check result.bufferNumber == BufferId(2)

  test "bmrDeleteBuffer result":
    let result =
      BufferManagerResult(kind: bmrDeleteBuffer, deleteBufferNumber: BufferId(1))
    check result.kind == bmrDeleteBuffer
    check result.deleteBufferNumber == BufferId(1)

  test "bmrEnterCommand result":
    let result = BufferManagerResult(kind: bmrEnterCommand)
    check result.kind == bmrEnterCommand

  test "bmrQuit result":
    let result = BufferManagerResult(kind: bmrQuit)
    check result.kind == bmrQuit

  test "bmrUnhandled result":
    let result = BufferManagerResult(kind: bmrUnhandled)
    check result.kind == bmrUnhandled

  test "bmrError result with message":
    let result = BufferManagerResult(kind: bmrError, errorMessage: "test error")
    check result.kind == bmrError
    check result.errorMessage == "test error"

suite "buffer_manager_handler: Navigation":
  test "Move down with j":
    let bmState = createTestBufferManagerState()
    bmState.selectedIndex = 0

    let keyCombo = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrHandled
    check bmState.selectedIndex == 1

suite "buffer_manager_handler: Buffer Selection":
  test "Select buffer with Enter":
    let bmState = createTestBufferManagerState()
    bmState.selectedIndex = 1

    let keyCombo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrSelectBuffer
    check result.bufferNumber == BufferId(5)

  test "Open buffer with o":
    let bmState = createTestBufferManagerState()
    bmState.selectedIndex = 2

    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrSelectBuffer
    check result.bufferNumber == BufferId(8)

  test "Select buffer with empty entries returns handled":
    let bmState = newBufferManagerState()
    # Empty state

    let keyCombo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrHandled

  test "Open buffer with o on empty entries returns handled":
    let bmState = newBufferManagerState()
    # Empty state

    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrHandled

suite "buffer_manager_handler: Buffer Deletion":
  test "Delete buffer with D":
    let bmState = createTestBufferManagerState()
    bmState.selectedIndex = 1

    let keyCombo = KeyCombo(isSpecial: false, char: "D", modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrDeleteBuffer
    check result.deleteBufferNumber == BufferId(5)

  test "modified o and D fall through instead of acting":
    let bmState = createTestBufferManagerState()
    bmState.selectedIndex = 1
    for m in [{kmAlt}, {kmCtrl, kmAlt}]:
      for ch in ["o", "D"]:
        let result = handleBufferManagerModeKey(
          bmState, 24, KeyCombo(isSpecial: false, char: ch, modifiers: m)
        )
        check result.kind == bmrUnhandled

  test "Delete buffer with D on empty entries returns handled":
    let bmState = newBufferManagerState()
    # Empty state

    let keyCombo = KeyCombo(isSpecial: false, char: "D", modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrHandled

  test "o and D after g cancel gg and still act":
    let bmState = createTestBufferManagerState()
    bmState.selectedIndex = 1
    let g = KeyCombo(isSpecial: false, char: "g", modifiers: {})

    discard handleBufferManagerModeKey(bmState, 24, g)
    let open = handleBufferManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "o", modifiers: {})
    )
    check not bmState.waitingForG
    check open.kind == bmrSelectBuffer
    check open.bufferNumber == BufferId(5)

    discard handleBufferManagerModeKey(bmState, 24, g)
    let delete = handleBufferManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "D", modifiers: {})
    )
    check not bmState.waitingForG
    check delete.kind == bmrDeleteBuffer
    check delete.deleteBufferNumber == BufferId(5)

  test "Enter, o and D act on the first entry":
    for key in [
      KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {}),
      KeyCombo(isSpecial: false, char: "o", modifiers: {}),
    ]:
      let bmState = createTestBufferManagerState()
      let result = handleBufferManagerModeKey(bmState, 24, key)
      check result.kind == bmrSelectBuffer
      check result.bufferNumber == BufferId(3)

    let bmState = createTestBufferManagerState()
    let delete = handleBufferManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "D", modifiers: {})
    )
    check delete.kind == bmrDeleteBuffer
    check delete.deleteBufferNumber == BufferId(3)

  test "Enter and D act on the entry the keys moved to":
    let bmState = createTestBufferManagerState()

    discard handleBufferManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "j", modifiers: {})
    )
    let select = handleBufferManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    )
    check select.kind == bmrSelectBuffer
    check select.bufferNumber == BufferId(5)

    discard handleBufferManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "G", modifiers: {})
    )
    let delete = handleBufferManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "D", modifiers: {})
    )
    check delete.kind == bmrDeleteBuffer
    check delete.deleteBufferNumber == BufferId(8)

suite "buffer_manager_handler: Mode Transitions":
  test "Quit with Escape":
    let bmState = createTestBufferManagerState()

    let keyCombo = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrQuit

  test "Quit with q":
    let bmState = createTestBufferManagerState()

    let keyCombo = KeyCombo(isSpecial: false, char: "q", modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrQuit

  test "Enter command mode with :":
    let bmState = createTestBufferManagerState()

    let keyCombo = KeyCombo(isSpecial: false, char: ":", modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrEnterCommand

suite "buffer_manager_handler: Window Navigation (Unhandled)":
  test "Ctrl+k returns unhandled":
    let bmState = createTestBufferManagerState()

    let keyCombo = KeyCombo(isSpecial: false, char: "k", modifiers: {kmCtrl})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrUnhandled

  test "Ctrl+j moves down as j does":
    let bmState = createTestBufferManagerState()
    bmState.selectedIndex = 0

    let keyCombo = KeyCombo(isSpecial: false, char: "j", modifiers: {kmCtrl})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrHandled
    check bmState.selectedIndex == 1

suite "buffer_manager_handler: Waiting for G State":
  test "Waiting for G cancelled when Ctrl-k passes through":
    let bmState = createTestBufferManagerState()
    bmState.selectedIndex = 2

    # First 'g' starts waiting
    discard handleBufferManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "g", modifiers: {})
    )
    check bmState.waitingForG == true

    # Ctrl-k is passed through for window switching; the pending 'gg' must clear.
    let result = handleBufferManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "k", modifiers: {kmCtrl})
    )
    check result.kind == bmrUnhandled
    check bmState.waitingForG == false
    check bmState.selectedIndex == 2

    # A later lone 'g' only re-arms gg; it must not jump to the first buffer.
    let result2 = handleBufferManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "g", modifiers: {})
    )
    check result2.kind == bmrHandled
    check bmState.waitingForG == true
    check bmState.selectedIndex == 2

suite "buffer_manager_handler: Unhandled Keys":
  test "Unhandled character key returns bmrUnhandled":
    let bmState = createTestBufferManagerState()

    # 'z' is not handled
    let keyCombo = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    let result = handleBufferManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bmrUnhandled
