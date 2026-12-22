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

## Tests for replace_handler.nim

import std/[unittest, options, tables]
from std/strutils import contains

import
  ../src/moepkg/
    [buffer, types, key_bindings, modes, motion, command_registry, registers, config]
import ../src/moepkg/types/editor_types
import ../src/moepkg/command_handlers/replace_handler

proc createTestState(): EditorState =
  ## Create a minimal EditorState for testing
  let window = EditorWindow(
    cursor: BufferPosition(line: 0, column: 0),
    mode: EditorMode.Replace,
    previousMode: EditorMode.Normal,
    screenCursor: CursorPosition(x: 0, y: 0),
  )
  EditorState(
    activeWindow: window,
    config: newEditorConfig(),
    editState: EditState(replaceHistory: @[]),
    windowDisplay: WindowDisplayState(viewportReservedLines: 2),
    pendingInput: PendingInputState(
      macroState: MacroState(
        registers: initTable[char, seq[string]](),
        lastRegister: none(char),
        playbackDepth: 0,
      )
    ),
    registers: initRegisters(),
  )

proc createTestViewport(): ViewPort =
  ## Create a minimal viewport for testing
  ViewPort(topLine: 0, leftCell: 0, width: 80, height: 24, x: 0, y: 0)

proc createTestHandler(buf: TextBuffer): ReplaceModeHandler =
  ## Create a ReplaceModeHandler for testing
  let keyBindingRegistry = newKeyBindingRegistry()
  setupDefaultBindings(keyBindingRegistry)

  let commandRegistry = newCommandRegistry()
  registerBuiltinCommands(commandRegistry)

  let motionController =
    newMotionController(buf, createTestState(), createTestViewport())

  newReplaceModeHandler(keyBindingRegistry, motionController, commandRegistry)

suite "ReplaceModeHandler - Constructor":
  test "Create ReplaceModeHandler":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)

    check handler != nil
    check handler.motionController != nil
    check handler.keyBindingRegistry != nil
    check handler.commandRegistry != nil

suite "ReplaceModeHandler - Character Replacement":
  test "Replace single character":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleCharacterReplacement(buf, state, "x")

    check result.kind == rmrHandled
    check result.modeTransition.isNone
    check buf.getLine(0) == "xello"
    check state.cursor.column == 1
    check state.editState.replaceHistory.len == 1
    check state.editState.replaceHistory[0].originalChar == "h"

  test "Replacing a character in a raw buffer is refused":
    # "one character" is decided by decoding as UTF-8, which raw bytes are not.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    buf.keepRaw = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleCharacterReplacement(buf, state, "x")

    check result.kind == rmrError
    check result.errorMessage.contains("raw undecodable bytes")
    check buf.getLine(0) == "hello"

  test "Appending past the end of a raw line is still allowed":
    # Only what the user typed is inserted, so no byte is reinterpreted.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hi")
    buf.keepRaw = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    let result = handler.handleCharacterReplacement(buf, state, "x")

    check result.kind == rmrHandled
    check buf.getLine(0) == "hix"

  test "Replace character in middle of line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    let result = handler.handleCharacterReplacement(buf, state, "X")

    check result.kind == rmrHandled
    check buf.getLine(0) == "heXlo"
    check state.cursor.column == 3
    check state.editState.replaceHistory[0].originalChar == "l"

  test "Insert at end of line (append)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    let result = handler.handleCharacterReplacement(buf, state, "!")

    check result.kind == rmrHandled
    check buf.getLine(0) == "hello!"
    check state.cursor.column == 6
    check state.editState.replaceHistory[0].originalChar == ""

  test "Replace next to a lead byte left short of its bytes":
    # The replaced character is gone by the time the cursor moves, so the
    # column has to come from the line as it now stands: "\xF0ab" -> "\xF0Zb".
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\xF0ab")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 1)
    check buf.getLine(0).charLen == 3

    let result = handler.handleCharacterReplacement(buf, state, "Z")

    check result.kind == rmrHandled
    check buf.getLine(0) == "\xF0Zb"
    check buf.getLine(0).charLen == 3
    check state.cursor.column == 2

  test "Replace with multibyte character":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleCharacterReplacement(buf, state, "あ")

    check result.kind == rmrHandled
    check buf.getLine(0) == "あello"
    check state.cursor.column == 1

  test "Replace multibyte character":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "あいう")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 1)

    let result = handler.handleCharacterReplacement(buf, state, "x")

    check result.kind == rmrHandled
    check buf.getLine(0) == "あxう"
    check state.cursor.column == 2
    check state.editState.replaceHistory[0].originalChar == "い"

suite "ReplaceModeHandler - Backspace":
  test "Backspace restores original character":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "xello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 1)
    state.editState.replaceHistory.add(
      ReplaceHistoryEntry(
        kind: rheReplace, pos: BufferPosition(line: 0, column: 0), originalChar: "h"
      )
    )

    let result = handler.handleBackspace(buf, state)

    check result.kind == rmrHandled
    check buf.getLine(0) == "hello"
    check state.cursor.column == 0
    check state.editState.replaceHistory.len == 0

  test "Backspace with no history moves cursor back":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let result = handler.handleBackspace(buf, state)

    check result.kind == rmrHandled
    check buf.getLine(0) == "hello"
    check state.cursor.column == 2

  test "Backspace at start of line with no history":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "first")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\nsecond")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)

    let result = handler.handleBackspace(buf, state)

    check result.kind == rmrHandled
    check state.cursor.line == 0
    check state.cursor.column == 5

  test "Backspace at very beginning does nothing":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleBackspace(buf, state)

    check result.kind == rmrHandled
    check state.cursor.line == 0
    check state.cursor.column == 0

  test "Backspace deletes inserted character (at end of line)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello!")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    state.editState.replaceHistory.add(
      ReplaceHistoryEntry(
        kind: rheReplace, pos: BufferPosition(line: 0, column: 5), originalChar: ""
      )
    )

    let result = handler.handleBackspace(buf, state)

    check result.kind == rmrHandled
    check buf.getLine(0) == "hello"
    check state.cursor.column == 5

suite "ReplaceModeHandler - Newline":
  test "Insert newline":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    let result = handler.handleNewline(buf, state)

    check result.kind == rmrHandled
    check state.cursor.line == 1
    check state.cursor.column == 0
    check buf.len == 2

  test "Insert newline at end of line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    let result = handler.handleNewline(buf, state)

    check result.kind == rmrHandled
    check state.cursor.line == 1
    check state.cursor.column == 0

suite "ReplaceModeHandler - Motion":
  test "Handle left motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let result = handler.handleMotion(buf, state, Motion.Left)

    check result.kind == rmrHandled
    check state.cursor.column == 2

  test "Handle right motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleMotion(buf, state, Motion.Right)

    check result.kind == rmrHandled
    check state.cursor.column == 1

  test "Handle up motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\nline2")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)

    let result = handler.handleMotion(buf, state, Motion.Up)

    check result.kind == rmrHandled
    check state.cursor.line == 0

  test "Handle down motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\nline2")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleMotion(buf, state, Motion.Down)

    check result.kind == rmrHandled
    check state.cursor.line == 1

suite "ReplaceModeHandler - Mode Switch":
  test "Switch to Normal mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)

    let result = handler.handleModeSwitch(EditorMode.Normal)

    check result.kind == rmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Normal

  test "Switch to Insert mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)

    let result = handler.handleModeSwitch(EditorMode.Insert)

    check result.kind == rmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Insert

suite "ReplaceModeHandler - Key Handling":
  test "Handle Escape key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()

    let keyCombo = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check r.modeTransition.isSome
    check r.modeTransition.get == EditorMode.Normal

  test "Handle Backspace key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "xello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 1)
    state.editState.replaceHistory.add(
      ReplaceHistoryEntry(
        kind: rheReplace, pos: BufferPosition(line: 0, column: 0), originalChar: "h"
      )
    )

    let keyCombo =
      KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check buf.getLine(0) == "hello"

  test "Handle Enter key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    let keyCombo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check state.cursor.line == 1

  test "Handle Left arrow key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let keyCombo = KeyCombo(isSpecial: true, special: skLeft, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check state.cursor.column == 2

  test "Handle Right arrow key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: true, special: skRight, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check state.cursor.column == 1

  test "Handle Up arrow key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\nline2")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)

    let keyCombo = KeyCombo(isSpecial: true, special: skUp, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check state.cursor.line == 0

  test "Handle Down arrow key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\nline2")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: true, special: skDown, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check state.cursor.line == 1

  test "Handle Home key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let keyCombo = KeyCombo(isSpecial: true, special: skHome, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check state.cursor.column == 0

  test "Handle End key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: true, special: skEnd, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    # In Replace mode End lands at end of line (one past the last character)
    check state.cursor.column == 5

  test "Handle regular character":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "x", modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check buf.getLine(0) == "xello"

  test "Handle multi-rune text":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "xyz")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "aあ", modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check buf.getLine(0) == "aあz"
    check state.cursor == BufferPosition(line: 0, column: 2)
    check state.editState.replaceHistory.len == 2
    check state.editState.replaceHistory[0].originalChar == "x"
    check state.editState.replaceHistory[1].originalChar == "y"

  test "Handle text with a line break":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "xyz")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "a\nb", modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check buf.len == 2
    check buf.getLine(0) == "a"
    check buf.getLine(1) == "bz"
    check state.cursor == BufferPosition(line: 1, column: 1)
    check state.editState.replaceHistory.len == 3
    check state.editState.replaceHistory[0].kind == rheReplace
    check state.editState.replaceHistory[0].pos == BufferPosition(line: 0, column: 0)
    check state.editState.replaceHistory[0].originalChar == "x"
    check state.editState.replaceHistory[1].kind == rheNewline
    check state.editState.replaceHistory[1].pos == BufferPosition(line: 0, column: 1)
    check state.editState.replaceHistory[2].kind == rheReplace
    check state.editState.replaceHistory[2].pos == BufferPosition(line: 1, column: 0)
    check state.editState.replaceHistory[2].originalChar == "y"

    check handler.handleBackspace(buf, state).kind == rmrHandled
    check buf.getLine(1) == "yz"
    check handler.handleBackspace(buf, state).kind == rmrHandled
    check buf.getLine(0) == "ayz"
    check handler.handleBackspace(buf, state).kind == rmrHandled
    check buf.getLine(0) == "xyz"
    check state.cursor == BufferPosition(line: 0, column: 0)

  test "Handle PageUp key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    for i in 1 .. 30:
      discard buf.insertText(BufferPosition(line: i - 1, column: 5), "\nline" & $i)
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.config.smoothScroll.enable = false
    let viewport = handler.motionController.viewportManager.viewport
    viewport.topLine = 9
    state.cursor = BufferPosition(line: 20, column: 0)

    let keyCombo = KeyCombo(isSpecial: true, special: skPageUp, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    # A page up, onto the last line it shows, as Vim's ins_pageup.
    check r.kind == rmrHandled
    check viewport.topLine == 0
    check state.cursor.line == 21

  test "Handle PageDown key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    for i in 1 .. 30:
      discard buf.insertText(BufferPosition(line: i - 1, column: 5), "\nline" & $i)
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.config.smoothScroll.enable = false
    state.cursor = BufferPosition(line: 5, column: 0)

    let keyCombo =
      KeyCombo(isSpecial: true, special: skPageDown, fnNum: 0, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    # A page down, onto its top line, as Vim's ins_pagedown.
    check r.kind == rmrHandled
    check handler.motionController.viewportManager.viewport.topLine == 20
    check state.cursor.line == 20

suite "ReplaceModeHandler - Unhandled Keys":
  test "Unknown special key returns unhandled":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()

    # Function key (F1) - not typically handled in replace mode
    let keyCombo =
      KeyCombo(isSpecial: true, special: skFunction, fnNum: 1, modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrUnhandled

  test "Character with modifier returns unhandled":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()

    # Ctrl+X - not a standard binding in replace mode
    let keyCombo = KeyCombo(isSpecial: false, char: "x", modifiers: {kmCtrl})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrUnhandled

suite "ReplaceModeHandler - Macro Recording":
  test "Handler does not record macro keys (recording is unified at handleKeyCombo)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.pendingInput.macroState.recording = some(MacroRecording(register: 'a'))
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "x", modifiers: {})
    discard handler.handleReplaceModeKey(buf, state, keyCombo)

    check state.pendingInput.macroState.recording.get.keys.len == 0

suite "ReplaceModeHandler - Key Binding Motions":
  test "Handle h key replaces character (not motion in Replace mode)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let keyCombo = KeyCombo(isSpecial: false, char: "h", modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    # In Replace mode, h replaces the character (not motion like Normal mode)
    check r.kind == rmrHandled
    check buf.getLine(0) == "helho"
    check state.cursor.column == 4

  test "Handle j key replaces character (not motion in Replace mode)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check buf.getLine(0) == "jine1"

  test "Handle k key replaces character (not motion in Replace mode)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "k", modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check buf.getLine(0) == "kine1"

  test "Handle l key replaces character (not motion in Replace mode)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "l", modifiers: {})
    let r = handler.handleReplaceModeKey(buf, state, keyCombo)

    check r.kind == rmrHandled
    check buf.getLine(0) == "lello"

suite "ReplaceModeHandler - Empty Buffer":
  test "Replace in empty buffer inserts character":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleCharacterReplacement(buf, state, "x")

    check result.kind == rmrHandled
    check buf.getLine(0) == "x"
    check state.cursor.column == 1

  test "Backspace in empty buffer at start":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleBackspace(buf, state)

    check result.kind == rmrHandled
    check state.cursor.column == 0
    check state.cursor.line == 0

suite "ReplaceModeHandler - Newline Edge Cases":
  test "Newline in middle of line splits correctly":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "helloworld")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    let result = handler.handleNewline(buf, state)

    check result.kind == rmrHandled
    check buf.getLine(0) == "hello"
    check buf.getLine(1) == "world"
    check state.cursor.line == 1
    check state.cursor.column == 0

  test "Newline at start of line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleNewline(buf, state)

    check result.kind == rmrHandled
    check buf.getLine(0) == ""
    check buf.getLine(1) == "hello"

suite "ReplaceModeHandler - Unicode Edge Cases":
  test "Replace in middle of unicode string":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "日本語テスト")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    let result = handler.handleCharacterReplacement(buf, state, "X")

    check result.kind == rmrHandled
    check buf.getLine(0) == "日本Xテスト"
    check state.editState.replaceHistory[0].originalChar == "語"

  test "Replace with emoji":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleCharacterReplacement(buf, state, "😀")

    check result.kind == rmrHandled
    check buf.getLine(0) == "😀ello"

  test "Backspace restores unicode character":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "日X語")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)
    state.editState.replaceHistory.add(
      ReplaceHistoryEntry(
        kind: rheReplace, pos: BufferPosition(line: 0, column: 1), originalChar: "本"
      )
    )

    let result = handler.handleBackspace(buf, state)

    check result.kind == rmrHandled
    check buf.getLine(0) == "日本語"

suite "ReplaceModeHandler - Multiple Replacements":
  test "Replace multiple characters sequentially":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    discard handler.handleCharacterReplacement(buf, state, "a")
    discard handler.handleCharacterReplacement(buf, state, "b")
    discard handler.handleCharacterReplacement(buf, state, "c")

    check buf.getLine(0) == "abclo"
    check state.cursor.column == 3
    check state.editState.replaceHistory.len == 3
    check state.editState.replaceHistory[0].originalChar == "h"
    check state.editState.replaceHistory[1].originalChar == "e"
    check state.editState.replaceHistory[2].originalChar == "l"

  test "Undo multiple replacements with backspace":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    # Replace 3 characters
    discard handler.handleCharacterReplacement(buf, state, "a")
    discard handler.handleCharacterReplacement(buf, state, "b")
    discard handler.handleCharacterReplacement(buf, state, "c")

    check buf.getLine(0) == "abclo"

    # Undo with backspace
    discard handler.handleBackspace(buf, state)
    check buf.getLine(0) == "abllo"

    discard handler.handleBackspace(buf, state)
    check buf.getLine(0) == "aello"

    discard handler.handleBackspace(buf, state)
    check buf.getLine(0) == "hello"

    check state.editState.replaceHistory.len == 0

suite "ReplaceModeHandler - Newline history (Enter + Backspace)":
  test "handleNewline pushes rheNewline marker at split position":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let result = handler.handleNewline(buf, state)

    check result.kind == rmrHandled
    check state.editState.replaceHistory.len == 1
    check state.editState.replaceHistory[0].kind == rheNewline
    check state.editState.replaceHistory[0].pos.line == 0
    check state.editState.replaceHistory[0].pos.column == 3

  test "Backspace after Enter joins the split lines back":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "helloworld")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    discard handler.handleNewline(buf, state)
    check buf.len == 2
    check buf.getLine(0) == "hello"
    check buf.getLine(1) == "world"

    let result = handler.handleBackspace(buf, state)

    check result.kind == rmrHandled
    check buf.len == 1
    check buf.getLine(0) == "helloworld"
    check state.cursor.line == 0
    check state.cursor.column == 5
    check state.editState.replaceHistory.len == 0

  test "Backspace after Enter moves marks by the join column, as Vim does":
    let buf = newTextBuffer("abcdef")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 1)
    discard handler.handleNewline(buf, state)
    buf.namedMarks['a'] = some(BufferPosition(line: 1, column: 2))
    buf.lastVisual = some(
      VisualArea(
        start: BufferPosition(line: 1, column: 1),
        cursor: BufferPosition(line: 1, column: 3),
        kind: vskChar,
      )
    )

    check handler.handleBackspace(buf, state).kind == rmrHandled

    check buf.getLine(0) == "abcdef"
    check buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 3))
    check buf.lastVisual.get.start == BufferPosition(line: 0, column: 2)
    check buf.lastVisual.get.cursor == BufferPosition(line: 0, column: 4)

  test "Backspace after Enter preserves prior replacements":
    # Regression: previously Enter left no marker, so Backspace popped the
    # pre-Enter char-replace entry, reverted an unrelated character, and left
    # the split intact.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    discard handler.handleCharacterReplacement(buf, state, "A")
    check buf.getLine(0) == "Aello"

    discard handler.handleNewline(buf, state)
    check buf.len == 2
    check buf.getLine(0) == "A"
    check buf.getLine(1) == "ello"

    let result = handler.handleBackspace(buf, state)
    check result.kind == rmrHandled
    check buf.len == 1
    check buf.getLine(0) == "Aello"
    # Cursor lands on the split point (where Enter was pressed).
    check state.cursor.line == 0
    check state.cursor.column == 1
    check state.editState.replaceHistory.len == 1
    check state.editState.replaceHistory[0].kind == rheReplace
    check state.editState.replaceHistory[0].originalChar == "h"

  test "Backspace after Enter at end of line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    discard handler.handleNewline(buf, state)
    check buf.len == 2
    check buf.getLine(0) == "hello"
    check buf.getLine(1) == ""

    let result = handler.handleBackspace(buf, state)
    check result.kind == rmrHandled
    check buf.len == 1
    check buf.getLine(0) == "hello"
    check state.cursor.line == 0
    check state.cursor.column == 5

  test "Backspace after Enter at start of line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    discard handler.handleNewline(buf, state)
    check buf.len == 2
    check buf.getLine(0) == ""
    check buf.getLine(1) == "hello"

    let result = handler.handleBackspace(buf, state)
    check result.kind == rmrHandled
    check buf.len == 1
    check buf.getLine(0) == "hello"
    check state.cursor.line == 0
    check state.cursor.column == 0

  test "Enter then char-replace then two Backspaces walks history correctly":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    discard handler.handleNewline(buf, state)
    check buf.getLine(0) == "hel"
    check buf.getLine(1) == "lo"
    check state.cursor.line == 1
    check state.cursor.column == 0

    discard handler.handleCharacterReplacement(buf, state, "L")
    check buf.getLine(1) == "Lo"

    discard handler.handleBackspace(buf, state)
    check buf.getLine(1) == "lo"
    check state.cursor.line == 1
    check state.cursor.column == 0

    discard handler.handleBackspace(buf, state)
    check buf.len == 1
    check buf.getLine(0) == "hello"
    check state.cursor.line == 0
    check state.cursor.column == 3
    check state.editState.replaceHistory.len == 0

suite "ReplaceModeHandler - A mapping to a : command":
  test "gives the command line, as Insert does":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    check handler.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Replace, "C-s", "bdelete"
    ) == ""

    let r = handler.handleReplaceModeKey(
      buf, createTestState(), KeyCombo(isSpecial: false, char: "s", modifiers: {kmCtrl})
    )

    check r.kind == rmrExecCommand
    check r.execLine.text == "bdelete"
