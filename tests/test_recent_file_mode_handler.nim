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

## Tests for recent_file_mode_handler.nim
## This module tests the Recent File mode command handler functionality.

import std/[unittest, options, strutils]

import ../src/moepkg/[key_bindings, modes, recent_file_mode]
import ../src/moepkg/command_handlers/recent_file_mode_handler

const TestViewportHeight = 24

proc charKey(c: string, mods: set[KeyModifier] = {}): KeyCombo =
  ## Helper to create a character key combo
  KeyCombo(isSpecial: false, char: c, modifiers: mods)

proc specialKey(sk: SpecialKey, mods: set[KeyModifier] = {}): KeyCombo =
  ## Helper to create a special key combo
  KeyCombo(isSpecial: true, special: sk, fnNum: 0, modifiers: mods)

proc createTestState(): RecentFileModeState =
  ## Create a state with test files
  let state = newRecentFileModeState()
  for i in 0 ..< 30:
    state.items.add RecentFileEntry(path: "/file" & $i & ".txt")
  state

suite "recent_file_mode_handler: RecentFileModeState":
  test "fresh RecentFileModeState has waitingForG reset":
    let state = newRecentFileModeState()
    check state.waitingForG == false

suite "recent_file_mode_handler: handleRecentFileModeKey - Movement keys":
  test "j key moves down":
    let state = createTestState()
    check state.selectedIndex == 0

    let result = handleRecentFileModeKey(state, TestViewportHeight, charKey("j"))

    check result.kind == rfmrHandled
    check state.selectedIndex == 1

suite "recent_file_mode_handler: handleRecentFileModeKey - Keys after g":
  test "no-op keys after g cancel gg without moving":
    for key in [charKey("h"), charKey("h", {kmCtrl}), specialKey(skLeft)]:
      let state = createTestState()
      state.selectedIndex = 5
      discard handleRecentFileModeKey(state, TestViewportHeight, charKey("g"))
      check state.waitingForG
      let result = handleRecentFileModeKey(state, TestViewportHeight, key)
      check result.kind == rfmrHandled
      check not state.waitingForG
      check state.selectedIndex == 5

suite "recent_file_mode_handler: handleRecentFileModeKey - No-op keys":
  test "h key is handled but does not move":
    let state = createTestState()
    state.selectedIndex = 5

    let result = handleRecentFileModeKey(state, TestViewportHeight, charKey("h"))

    check result.kind == rfmrHandled
    check state.selectedIndex == 5

  test "modified h and l fall through":
    let state = createTestState()
    for m in [{kmAlt}, {kmCtrl, kmAlt}]:
      for ch in ["h", "l"]:
        let result = handleRecentFileModeKey(
          state, TestViewportHeight, KeyCombo(isSpecial: false, char: ch, modifiers: m)
        )
        check result.kind == rfmrUnhandled

  test "Ctrl-h is <BS>, a no-op as Backspace is":
    let state = createTestState()
    state.selectedIndex = 5
    let result =
      handleRecentFileModeKey(state, TestViewportHeight, charKey("h", {kmCtrl}))
    check result.kind == rfmrHandled
    check state.selectedIndex == 5

  test "Ctrl-l falls through":
    let state = createTestState()
    let result =
      handleRecentFileModeKey(state, TestViewportHeight, charKey("l", {kmCtrl}))
    check result.kind == rfmrUnhandled

  test "l key is handled but does not move":
    let state = createTestState()
    state.selectedIndex = 5

    let result = handleRecentFileModeKey(state, TestViewportHeight, charKey("l"))

    check result.kind == rfmrHandled
    check state.selectedIndex == 5

  test "Left arrow is handled but does not move":
    let state = createTestState()
    state.selectedIndex = 5

    let result = handleRecentFileModeKey(state, TestViewportHeight, specialKey(skLeft))

    check result.kind == rfmrHandled
    check state.selectedIndex == 5

  test "Right arrow is handled but does not move":
    let state = createTestState()
    state.selectedIndex = 5

    let result = handleRecentFileModeKey(state, TestViewportHeight, specialKey(skRight))

    check result.kind == rfmrHandled
    check state.selectedIndex == 5

  test "Backspace is handled but does not move":
    let state = createTestState()
    state.selectedIndex = 5

    let result =
      handleRecentFileModeKey(state, TestViewportHeight, specialKey(skBackspace))

    check result.kind == rfmrHandled
    check state.selectedIndex == 5

suite "recent_file_mode_handler: handleRecentFileModeKey - Mode transitions":
  test "Escape is unhandled (quit handled at higher level)":
    let state = createTestState()

    let result =
      handleRecentFileModeKey(state, TestViewportHeight, specialKey(skEscape))

    check result.kind == rfmrUnhandled

  test ": enters command mode":
    let state = createTestState()

    let result = handleRecentFileModeKey(state, TestViewportHeight, charKey(":"))

    check result.kind == rfmrEnterCommand
    check result.overlayTransition.isSome
    check result.overlayTransition.get == okCommand

suite "recent_file_mode_handler: handleRecentFileModeKey - File opening":
  test "Enter opens selected file":
    let state = createTestState()
    state.selectedIndex = 5

    let result = handleRecentFileModeKey(state, TestViewportHeight, specialKey(skEnter))

    check result.kind == rfmrOpenFile
    check result.filePath == "/file5.txt"
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Normal

  test "Enter returns error when no file selected (empty state)":
    let state = newRecentFileModeState() # Empty state

    let result = handleRecentFileModeKey(state, TestViewportHeight, specialKey(skEnter))

    check result.kind == rfmrError
    check "No file selected" in result.errorMessage

suite "recent_file_mode_handler: handleRecentFileModeKey - Unhandled keys":
  test "Unbound key returns unhandled":
    let state = createTestState()

    let result = handleRecentFileModeKey(state, TestViewportHeight, charKey("z"))

    check result.kind == rfmrUnhandled

suite "recent_file_mode_handler: handleRecentFileModeKey - Boundary conditions":
  test "Out of range selectedIndex returns error on Enter":
    let state = newRecentFileModeState()
    state.items.add RecentFileEntry(path: "/file.txt")
    state.selectedIndex = 100 # Out of range

    let result = handleRecentFileModeKey(state, TestViewportHeight, specialKey(skEnter))

    check result.kind == rfmrError
    check "No file selected" in result.errorMessage
