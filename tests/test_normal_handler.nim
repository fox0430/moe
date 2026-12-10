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

## Tests for normal_handler.nim
## This module tests the Normal mode command handler functionality.

import std/[unittest, options, strutils, tables]

import pkg/results

import
  ../src/moepkg/[
    buffer, types, key_bindings, modes, motion, command_registry, config, registers,
    macro_recording,
  ]
import ../src/moepkg/command_handlers/[command_passthrough, handler_result]
import ../src/moepkg/command_handlers/normal_handler {.all.}
import ../src/moepkg/types/editor_types except Command

proc createTestState(): EditorState =
  ## Create a minimal EditorState for testing
  let window = EditorWindow(
    cursor: BufferPosition(line: 0, column: 0),
    mode: EditorMode.Normal,
    previousMode: EditorMode.Normal,
    screenCursor: CursorPosition(x: 0, y: 0),
  )
  EditorState(
    activeWindow: window,
    config: newEditorConfig(),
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

proc typeKeys(
    handler: NormalModeHandler,
    buf: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    keys: varargs[string],
): NormalModeResult =
  ## Feed typed keys as `handleKeyCombo` does: run each one, then record it if
  ## a recording was on before it.
  for key in keys:
    let combo = parseKeyCombo(key).get
    let recording = state.pendingInput.macroState.isRecording
    result = handler.handleNormalModeKey(buf, state, viewport, combo)
    if recording:
      state.pendingInput.macroState.recordTypedKeys([combo])

proc createTestHandler(buf: TextBuffer): NormalModeHandler =
  ## Create a NormalModeHandler for testing
  let keyBindingRegistry = newKeyBindingRegistry()
  setupDefaultBindings(keyBindingRegistry)

  let commandRegistry = newCommandRegistry()
  registerBuiltinCommands(commandRegistry)

  let motionController =
    newMotionController(buf, createTestState(), createTestViewport())

  newNormalModeHandler(motionController, keyBindingRegistry, commandRegistry)

suite "NormalModeHandler - Constructor":
  test "Create NormalModeHandler":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)

    check handler != nil
    check handler.motionController != nil
    check handler.keyBindingRegistry != nil
    check handler.commandRegistry != nil

suite "NormalModeHandler - Mode Switching":
  test "Switch to Insert mode":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.Insert, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Insert

  test "Switch to Command overlay":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitchToOverlay(okCommand, state)

    check result.kind == nmrHandled
    check result.overlayTransition.isSome
    check result.overlayTransition.get == okCommand
    check state.input.line.text == ""
    check state.input.line.cursor == 0

  test "Switch to Search overlay (forward)":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 5, column: 10)

    let result = handler.typeKeys(buf, state, createTestViewport(), "/")

    check result.kind == nmrHandled
    check state.isSearchOverlay
    check state.input.line.text == ""
    check state.input.search.direction == Forward
    check state.input.search.startPos.line == 5
    check state.input.search.startPos.column == 10

  test "Switch to Search overlay (backward)":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 3, column: 5)

    let result = handler.typeKeys(buf, state, createTestViewport(), "?")

    check result.kind == nmrHandled
    check state.isSearchOverlay
    check state.input.search.direction == Backward

  test "Switch to Visual mode":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.Visual, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Visual

  test "Switch to VisualLine mode":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.VisualLine, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.VisualLine

  test "Switch to VisualBlock mode":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.VisualBlock, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.VisualBlock

  test "Switch to Replace mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.Replace, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Replace

  test "Switch to Normal mode (already in normal)":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.Normal, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isNone

suite "NormalModeHandler - Insert Mode Entry":
  # Each entry puts the cursor where typing goes and starts what `.` repeats.
  for (key, line, column, wanted, entry) in [
    ("i", "Hello World", 5, 5, ieInsert),
    ("a", "Hello World", 5, 6, ieAppend),
    ("A", "Hello World", 0, 11, ieAppendEnd),
    ("I", "   Hello World", 10, 3, ieInsertNonBlank),
    ("I", "   ", 1, 3, ieInsertNonBlank),
  ]:
    test key & " on " & line.escape & " from column " & $column:
      let buf = newTextBuffer(line)
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.cursor = BufferPosition(line: 0, column: column)

      discard handler.typeKeys(buf, state, createTestViewport(), key)

      check state.mode == EditorMode.Insert
      check state.cursor.column == wanted
      check state.editState.insertRecord.entry.kind == entry
      check state.editState.lastEditCommand.get.kind == lecInsert

  for (key, entry, typedLine) in [("o", ieOpenBelow, 1), ("O", ieOpenAbove, 0)]:
    test key & " opens a line to type on":
      let buf = newTextBuffer("Hello")
      let handler = createTestHandler(buf)
      let state = createTestState()

      discard handler.typeKeys(buf, state, createTestViewport(), key)

      check state.mode == EditorMode.Insert
      check buf.len == 2
      check state.cursor == BufferPosition(line: typedLine, column: 0)
      check state.editState.insertRecord.entry.kind == entry

  test "a count is what the typing is repeated by":
    let buf = newTextBuffer("Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()

    discard handler.typeKeys(buf, state, createTestViewport(), "3", "A")

    check state.editState.insertRecord.count == 3
    check state.editState.typing.repeatsLeft == 2

  test "Insert resumed after Ctrl-o starts no record":
    let buf = newTextBuffer("Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.editState.lastEditCommand =
      some(LastEditCommand(kind: lecDeleteChar, deleteCount: 1, deleteForward: true))

    let result = handler.resumeInsert(buf, state, append = true)

    check result.modeTransition == some(EditorMode.Insert)
    check state.cursor.column == 1
    check state.editState.lastEditCommand.get.kind == lecDeleteChar

suite "NormalModeHandler - Insert Mode Entry readOnly guard":
  ## A read-only buffer (log viewer, quick-run output, etc.) must reject every
  ## insert-entry command (o, O, a, A, I, i) before Insert mode is reached,
  ## otherwise the follow-up typed characters slip past command_registry's
  ## readOnly gate straight into buffer.insertText.
  for key in ["i", "a", "A", "I", "o", "O"]:
    test "'" & key & "' is blocked on a read-only buffer":
      let buf = newTextBuffer("Hello")
      buf.readOnly = true
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.cursor = BufferPosition(line: 0, column: 0)

      discard handler.typeKeys(buf, state, createTestViewport(), key)

      check state.mode == EditorMode.Normal
      check state.statusMessage == "Buffer is read-only"
      check buf[0] == "Hello" # open-below/open-above must not modify buffer

  test "handleModeSwitch to Insert is blocked on a read-only buffer":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    buf.readOnly = true
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.Insert, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isNone
    check state.statusMessage == "Buffer is read-only"

suite "NormalModeHandler - getOverlayTransition":
  test "getOverlayTransition returns overlay for handled with overlay transition":
    let result = NormalModeResult(
      kind: nmrHandled,
      modeTransition: none(EditorMode),
      overlayTransition: some(okCommand),
    )
    let transition = result.getOverlayTransition
    check transition.isSome
    check transition.get == okCommand

  test "getOverlayTransition returns search overlay":
    let result = NormalModeResult(
      kind: nmrHandled,
      modeTransition: none(EditorMode),
      overlayTransition: some(okSearch),
    )
    let transition = result.getOverlayTransition
    check transition.isSome
    check transition.get == okSearch

  test "getOverlayTransition returns none for handled without overlay transition":
    let result =
      NormalModeResult(kind: nmrHandled, modeTransition: some(EditorMode.Insert))
    let transition = result.getOverlayTransition
    check transition.isNone

  test "getOverlayTransition returns none for error results":
    let result = NormalModeResult(kind: nmrError, errorMessage: "error")
    let transition = result.getOverlayTransition
    check transition.isNone

  test "getOverlayTransition returns none for unhandled results":
    let result = NormalModeResult(kind: nmrUnhandled)
    let transition = result.getOverlayTransition
    check transition.isNone

suite "NormalModeHandler - Macro Recording State":
  test "Start macro recording (q) waits for the register":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let r = handler.typeKeys(buf, state, viewport, "q")

    check r.kind == nmrHandled
    check handler.keyBindingRegistry.isWaitingForChar()
    check not state.pendingInput.macroState.isRecording

  test "Register selection after q":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let r = handler.typeKeys(buf, state, viewport, "q", "a")

    check r.kind == nmrHandled
    check state.pendingInput.macroState.recordingRegister == some('a')
    check not handler.keyBindingRegistry.isWaitingForChar()

  test "Invalid register shows error":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let r = handler.typeKeys(buf, state, viewport, "q", "1")

    check r.kind == nmrError
    check r.errorMessage == "Invalid register (use a-z)"
    check not state.pendingInput.macroState.isRecording
    check not handler.keyBindingRegistry.isWaitingForChar()

  test "Stop recording (q while recording)":
    let buf = newTextBuffer("a\nb\nc")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let r = handler.typeKeys(buf, state, viewport, "q", "a", "j", "j", "q")

    check r.kind == nmrHandled
    check not state.pendingInput.macroState.isRecording
    check state.pendingInput.macroState.registers['a'] == @["j", "j"]

  test "Do not stop recording when q is f's target char":
    let buf = newTextBuffer("hello q world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    discard handler.typeKeys(buf, state, viewport, "q", "a", "f")
    check handler.keyBindingRegistry.isWaitingForChar()

    let r = handler.typeKeys(buf, state, viewport, "q")

    check r.kind == nmrHandled
    check state.pendingInput.macroState.isRecording
    check not handler.keyBindingRegistry.isWaitingForChar()

suite "NormalModeHandler - Macro Playback State":
  test "Start playback (@) consumed by key binding system":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Simulate pressing '@' - key binding system handles it as ctOperatorPending
    # waiting for character (register name)
    let keyCombo = KeyCombo(isSpecial: false, char: "@", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled

suite "NormalModeHandler - Register Selection":
  test "Start register selection (\")":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press '"' to start register selection - key binding system handles it
    # as ctOperatorPending waiting for character (register name)
    let keyCombo = KeyCombo(isSpecial: false, char: "\"", modifiers: {})
    let result = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check result.kind == nmrHandled

  test "Register selection with valid register (via key binding)":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press '"' then 'a' to select register (two-key sequence via key binding)
    let quoteKey = KeyCombo(isSpecial: false, char: "\"", modifiers: {})
    discard handler.handleNormalModeKey(buf, state, viewport, quoteKey)

    let aKey = KeyCombo(isSpecial: false, char: "a", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, aKey)

    check r.kind == nmrHandled
    # The router holds it until the next command, which takes it.
    check handler.keyBindingRegistry.sequenceState.register == some('a')
    let lKey = KeyCombo(isSpecial: false, char: "l", modifiers: {})
    discard handler.handleNormalModeKey(buf, state, viewport, lKey)
    check handler.keyBindingRegistry.sequenceState.register.isNone

  test "Register selection cancelled on invalid register":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press '"' then '!' (invalid register)
    let quoteKey = KeyCombo(isSpecial: false, char: "\"", modifiers: {})
    discard handler.handleNormalModeKey(buf, state, viewport, quoteKey)

    let bangKey = KeyCombo(isSpecial: false, char: "!", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, bangKey)

    check r.kind == nmrHandled
    check state.statusMessage == "Invalid register"
    check handler.keyBindingRegistry.sequenceState.register.isNone

  test "Register selection cancelled on special key":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press '"' then Escape
    let quoteKey = KeyCombo(isSpecial: false, char: "\"", modifiers: {})
    discard handler.handleNormalModeKey(buf, state, viewport, quoteKey)

    let escKey = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, escKey)

    check r.kind == nmrHandled
    check not handler.keyBindingRegistry.hasActiveSequence()

suite "NormalModeHandler - Special Results":
  test "nmrPassthrough(ptSaveAndQuit) result":
    let result = NormalModeResult(kind: nmrPassthrough, passthroughKind: ptSaveAndQuit)
    check result.kind == nmrPassthrough
    check result.passthroughKind == ptSaveAndQuit

  test "nmrPassthrough(ptQuitForce) result":
    let result = NormalModeResult(kind: nmrPassthrough, passthroughKind: ptQuitForce)
    check result.kind == nmrPassthrough
    check result.passthroughKind == ptQuitForce

  test "nmrPassthrough(ptCloseWindow) result":
    let result = NormalModeResult(kind: nmrPassthrough, passthroughKind: ptCloseWindow)
    check result.kind == nmrPassthrough
    check result.passthroughKind == ptCloseWindow

  test "nmrPlaybackMacro result":
    let result =
      NormalModeResult(kind: nmrPlaybackMacro, macroKeys: @["d", "d"], macroCount: 3)
    check result.kind == nmrPlaybackMacro
    check result.macroKeys == @["d", "d"]
    check result.macroCount == 3

  test "nmrPassthrough(ptLspGotoDefinition) result":
    let result =
      NormalModeResult(kind: nmrPassthrough, passthroughKind: ptLspGotoDefinition)
    check result.kind == nmrPassthrough
    check result.passthroughKind == ptLspGotoDefinition

  test "nmrPassthrough(ptLspRename) result":
    let result = NormalModeResult(kind: nmrPassthrough, passthroughKind: ptLspRename)
    check result.kind == nmrPassthrough
    check result.passthroughKind == ptLspRename

  test "nmrJumpToBuffer result":
    let result = NormalModeResult(
      kind: nmrJumpToBuffer,
      nmrJumpBufferId: BufferId(2),
      nmrJumpLine: 10,
      nmrJumpColumn: 5,
    )
    check result.kind == nmrJumpToBuffer
    check result.nmrJumpBufferId == BufferId(2)
    check result.nmrJumpLine == 10
    check result.nmrJumpColumn == 5

  test "nmrPassthrough(ptNewFile) result":
    let result = NormalModeResult(kind: nmrPassthrough, passthroughKind: ptNewFile)
    check result.kind == nmrPassthrough
    check result.passthroughKind == ptNewFile

  test "nmrPassthrough(ptEnterFiler) result":
    let result = NormalModeResult(kind: nmrPassthrough, passthroughKind: ptEnterFiler)
    check result.kind == nmrPassthrough
    check result.passthroughKind == ptEnterFiler

suite "NormalModeHandler - All Mode Switches":
  test "Switch to Filer mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.Filer, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Filer

  test "Switch to LogViewer mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.LogViewer, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.LogViewer

  test "Switch to Help mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.Help, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Help

  test "Switch to BufferManager mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.BufferManager, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.BufferManager

  test "Switch to BackupManager mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.BackupManager, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.BackupManager

  test "Switch to DiffViewer mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.DiffViewer, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.DiffViewer

  test "Switch to RecentFile mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.RecentFile, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.RecentFile

  test "Switch to Debug mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.Debug, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Debug

  test "Switch to Config mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.Config, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Config

  test "Switch to References mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.References, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.References

  test "Switch to DocumentSymbol mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.DocumentSymbol, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.DocumentSymbol

  test "Switch to Rename overlay (no transition)":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitchToOverlay(okRename, state)

    check result.kind == nmrHandled
    check result.overlayTransition.isNone
      # Rename is entered through LSP, not mode switch

  test "Switch to CallHierarchy mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    let result = handler.handleModeSwitch(EditorMode.CallHierarchy, state, buf)

    check result.kind == nmrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.CallHierarchy

suite "NormalModeHandler - Motion Commands":
  test "Execute left motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    let result = handler.executeCommand(buf, state, createTestViewport(), "motion.left")

    check result.kind == nmrHandled
    check state.cursor.column == 4

  test "Execute right motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result =
      handler.executeCommand(buf, state, createTestViewport(), "motion.right")

    check result.kind == nmrHandled
    check state.cursor.column == 1

  test "Execute motion with count":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    let ctx = handler.newContext(buf, state, createTestViewport())
    ctx.count = 3

    check handler.commandRegistry.execute(ctx, "motion.left").isOk
    check state.cursor.column == 2

  test "Execute down motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1")
    discard buf.insertText(BufferPosition(line: 0, column: 6), "\nLine 2")
    discard buf.insertText(BufferPosition(line: 1, column: 6), "\nLine 3")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.executeCommand(buf, state, createTestViewport(), "motion.down")

    check result.kind == nmrHandled
    check state.cursor.line == 1

  test "Execute up motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1")
    discard buf.insertText(BufferPosition(line: 0, column: 6), "\nLine 2")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)

    let result = handler.executeCommand(buf, state, createTestViewport(), "motion.up")

    check result.kind == nmrHandled
    check state.cursor.line == 0

suite "NormalModeHandler - Command Execution":
  test "Execute command via registry":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 5)

    # Execute motion.left command
    let result = handler.executeCommand(buf, state, viewport, "motion.left")

    check result.kind == nmrHandled
    check state.cursor.column == 4

  test "Execute non-existent command returns error":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = handler.executeCommand(buf, state, viewport, "nonexistent.command")

    check result.kind == nmrError

suite "NormalModeHandler - Jump List":
  test "Jump back with empty list returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.jumpList = initJumpList()

    # Simulate Ctrl-o
    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrError
    check r.errorMessage == "Jump list is empty"

  test "Jump forward without prior jump returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.jumpList = initJumpList()

    # Simulate Ctrl-i
    let keyCombo = KeyCombo(isSpecial: false, char: "i", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrError
    check r.errorMessage == "No newer jump position"

  test "Jump back with valid list":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1")
    discard buf.insertText(BufferPosition(line: 0, column: 6), "\nLine 2")
    discard buf.insertText(BufferPosition(line: 1, column: 6), "\nLine 3")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Set up jump list with positions in the same buffer
    state.jumpList = initJumpList(
      @[
        JumpPosition(bufferId: BufferId(0), line: 0, column: 0),
        JumpPosition(bufferId: BufferId(0), line: 2, column: 0),
      ]
    )
    state.cursor = BufferPosition(line: 1, column: 0)

    # Simulate Ctrl-o
    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled

  test "A count steps that many jumps, as Vim's 3<C-o>":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "0\n1\n2\n3\n4")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    let id = state.activeWindow.shownBufferId
    state.jumpList = initJumpList(
      @[
        JumpPosition(bufferId: id, line: 0),
        JumpPosition(bufferId: id, line: 1),
        JumpPosition(bufferId: id, line: 2),
        JumpPosition(bufferId: id, line: 3),
      ]
    )
    state.cursor = BufferPosition(line: 4, column: 0)

    proc press(keys: varargs[KeyCombo]): NormalModeResult =
      for key in keys:
        result = handler.handleNormalModeKey(buf, state, viewport, key)

    let
      ctrlO = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
      ctrlI = KeyCombo(isSpecial: false, char: "i", modifiers: {kmCtrl})
    check press(KeyCombo(isSpecial: false, char: "3"), ctrlO).kind == nmrHandled
    check state.cursor.line == 1
    check press(KeyCombo(isSpecial: false, char: "2"), ctrlI).kind == nmrHandled
    check state.cursor.line == 3

  test "Jump to different buffer":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Set up jump list with position in a different buffer
    state.jumpList =
      initJumpList(@[JumpPosition(bufferId: BufferId(1), line: 5, column: 10)])
    state.cursor = BufferPosition(line: 0, column: 0)

    # Simulate Ctrl-o
    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrJumpToBuffer
    check r.nmrJumpBufferId == BufferId(1)
    check r.nmrJumpLine == 5
    check r.nmrJumpColumn == 10

suite "NormalModeHandler - Text Object Pending State":
  test "Pending text object cancelled on special key":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomInner, count: 1))

    # Press Escape to cancel
    let keyCombo = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    discard handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check state.pendingInput.pendingTextObject.isNone

suite "NormalModeHandler - LSP Results":
  test "All LSP passthrough kinds":
    # Test all LSP passthrough variants
    template chk(pk: PassthroughKind) =
      let r = NormalModeResult(kind: nmrPassthrough, passthroughKind: pk)
      check r.kind == nmrPassthrough
      check r.passthroughKind == pk

    chk(ptLspGotoDefinition)
    chk(ptLspGotoDeclaration)
    chk(ptLspFindReferences)
    chk(ptLspCodeLensExecute)
    chk(ptLspCallHierarchyIncoming)
    chk(ptLspCallHierarchyOutgoing)
    chk(ptLspTypeDefinition)
    chk(ptLspImplementation)
    chk(ptLspHover)
    chk(ptLspSelectionRange)
    chk(ptLspDocumentLink)
    chk(ptLspDocumentSymbol)

  test "lsp.document.symbol routes to hrLspDocumentSymbol request":
    # The command must fire the document symbol request (via the passthrough
    # table), NOT switch mode directly. The viewer mode is entered later by
    # pollLspDocumentSymbols once the response arrives.
    let pk = lookupPassthrough("lsp.document.symbol")
    check pk.isSome
    check pk.get == ptLspDocumentSymbol
    check toHandlerResult(ptLspDocumentSymbol).kind == hrLspDocumentSymbol

suite "NormalModeHandler - Macro Key Recording":
  test "Handler does not record macro keys (recording is unified at handleKeyCombo)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.pendingInput.macroState.recording = some(MacroRecording(register: 'a'))

    let keyCombo = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    discard handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check state.pendingInput.macroState.recording.get.keys.len == 0

suite "NormalModeHandler - Undo/Redo":
  test "Undo command executes":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = handler.executeCommand(buf, state, viewport, "edit.undo")

    check result.kind == nmrHandled

  test "Redo command executes":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = handler.executeCommand(buf, state, viewport, "edit.redo")

    check result.kind == nmrError

  test "Undo clamps cursor to valid buffer range":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "short")
    # Record a change at a position beyond the current line length
    # by inserting text that makes the line longer, then undoing it
    discard buf.insertText(BufferPosition(line: 0, column: 5), " extra text here")
    check buf.getLine(0) == "short extra text here"

    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 15)

    let result = handler.executeCommand(buf, state, viewport, "edit.undo")
    check result.kind == nmrHandled
    check buf.getLine(0) == "short"
    # Cursor should be clamped to max valid column (4 = charLen - 1)
    check state.cursor.column <= 4

  test "Undo with transaction cursorPos returns original position":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")

    # Simulate 'o' command: begin transaction with cursor at column 5
    discard buf.beginTransaction(
      "Insert mode edit", cursorPos = some(BufferPosition(line: 0, column: 5))
    )
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nnew line")
    discard buf.commitTransaction()

    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 1, column: 8)

    let result = handler.executeCommand(buf, state, viewport, "edit.undo")
    check result.kind == nmrHandled
    check state.cursor.line == 0
    check state.cursor.column == 5 # Original cursor position from transaction

  test "Undo on empty buffer sets cursor to 0,0":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "text")

    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = handler.executeCommand(buf, state, viewport, "edit.undo")
    check result.kind == nmrHandled
    check buf.getLine(0) == ""
    check state.cursor.line == 0
    check state.cursor.column == 0

  test "Undo and redo after a shift put the cursor where the shifted text started, as Vim":
    # Each row was checked against Vim 9.2 with `vim -u NONE`: `>>` goes to the
    # first non-blank first ('startofline'), `2>>` and `>k` keep the column.
    # Redo puts the cursor where undo did.
    type Case =
      tuple[
        start: BufferPosition,
        keys: seq[string],
        after: seq[string],
        want: BufferPosition,
      ]

    const
      Before = @["line1", "    abcdefghij", "    klmnopqrst", "line4"]
      cases: seq[Case] = @[
        (
          BufferPosition(line: 1, column: 8),
          @[">", ">"],
          @["line1", "\tabcdefghij", "    klmnopqrst", "line4"],
          BufferPosition(line: 1, column: 4),
        ),
        (
          BufferPosition(line: 1, column: 8),
          @["2", ">", ">"],
          @["line1", "\tabcdefghij", "\tklmnopqrst", "line4"],
          BufferPosition(line: 1, column: 8),
        ),
        (
          BufferPosition(line: 2, column: 8),
          @[">", "k"],
          @["line1", "\tabcdefghij", "\tklmnopqrst", "line4"],
          BufferPosition(line: 1, column: 8),
        ),
        (
          BufferPosition(line: 1, column: 8),
          @["<", "<"],
          @["line1", "abcdefghij", "    klmnopqrst", "line4"],
          BufferPosition(line: 1, column: 4),
        ),
      ]
    proc lines(buf: TextBuffer): seq[string] =
      for i in 0 ..< buf.len:
        result.add buf.getLine(i)

    for c in cases:
      checkpoint $c
      let buf = newTextBuffer(Before.join("\n"))
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.tabStop = 8
      state.shiftWidth = 4
      state.expandTab = false
      let viewport = createTestViewport()
      state.cursor = c.start

      discard handler.typeKeys(buf, state, viewport, c.keys)
      check buf.lines == c.after

      discard handler.typeKeys(buf, state, viewport, "u")
      check buf.lines == Before
      check state.cursor == c.want

      discard handler.typeKeys(buf, state, viewport, "C-r")
      check buf.lines == c.after
      check state.cursor == c.want

  test "2u undoes two changes and 2C-r redoes them":
    let buf = newTextBuffer("abc")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 0)

    discard handler.typeKeys(buf, state, viewport, "x", "x")
    check buf.getLine(0) == "c"

    check handler.typeKeys(buf, state, viewport, "2", "u").kind == nmrHandled
    check buf.getLine(0) == "abc"

    check handler.typeKeys(buf, state, viewport, "2", "C-r").kind == nmrHandled
    check buf.getLine(0) == "c"

suite "NormalModeHandler - Text Object Handling":
  test "Text object word (w) with pending operator":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 0)

    # Set up pending text object state
    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomInner, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    # Press 'w' for word text object
    let keyCombo = KeyCombo(isSpecial: false, char: "w", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == " world"
    check state.cursor == BufferPosition(line: 0, column: 0)

  test "Text object wide word (W) with pending operator":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello-world test")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomAround, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpYank,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "W", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == "hello-world test"
    check state.cursor == BufferPosition(line: 0, column: 0)
    check state.registers.getNoNamedRegister().getContent() == "hello-world "

  test "Text object double quote with pending operator":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "say \"hello\" world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 5)

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomInner, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpChange,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "\"", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == "say \"\" world"
    check state.cursor == BufferPosition(line: 0, column: 5)
    check state.activeWindow.mode == EditorMode.Insert

  test "Text object single quote":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "say 'hello' world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 5)

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomInner, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "'", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == "say '' world"
    check state.cursor == BufferPosition(line: 0, column: 5)

  test "Text object parenthesis":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "func(arg1, arg2)")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 6)

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomInner, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "(", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == "func()"
    check state.cursor == BufferPosition(line: 0, column: 5)

  test "Text object bracket":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "arr[0, 1, 2]")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 5)

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomAround, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpYank,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "[", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == "arr[0, 1, 2]"
    # Vim leaves the cursor where the yanked text starts
    check state.cursor == BufferPosition(line: 0, column: 3)
    check state.registers.getNoNamedRegister().getContent() == "[0, 1, 2]"

  test "Text object brace":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "obj{a: 1, b: 2}")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 5)

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomInner, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "{", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == "obj{}"
    check state.cursor == BufferPosition(line: 0, column: 4)

  test "Text object brace via B (iB)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "obj{a: 1, b: 2}")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 5)

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomInner, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "B", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == "obj{}"
    check state.cursor == BufferPosition(line: 0, column: 4)

  test "Text object brace via B (aB)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "obj{a: 1, b: 2}")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 5)

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomAround, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "B", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == "obj"

  test "Text object angle bracket":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "<tag>content</tag>")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 1)

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomInner, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpYank,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "<", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == "<tag>content</tag>"
    check state.cursor == BufferPosition(line: 0, column: 1)
    check state.registers.getNoNamedRegister().getContent() == "tag"

  test "Text object backtick":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "say `hello` world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 5)

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomInner, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "`", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check buf.getLine(0) == "say `` world"
    check state.cursor == BufferPosition(line: 0, column: 5)

  test "Unknown text object key cancels pending state":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.pendingInput.pendingTextObject =
      some(PendingTextObject(modifier: tomInner, count: 1))
    state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: BufferPosition(line: 0, column: 0),
      )
    )

    # Press 'z' which is not a valid text object
    let keyCombo = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check state.pendingInput.pendingTextObject.isNone
    check state.pendingInput.pendingOperator.isNone

suite "NormalModeHandler - Jump List Edge Cases":
  test "Jump forward at newest position":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.jumpList =
      initJumpList(@[JumpPosition(bufferId: BufferId(0), line: 0, column: 0)], 0)
      # Already at end

    # Simulate Ctrl-i
    let keyCombo = KeyCombo(isSpecial: false, char: "i", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrError
    check r.errorMessage == "Already at newest jump position"

  test "Jump back at oldest position":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1\nLine 2")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.jumpList = initJumpList(
      @[
        JumpPosition(bufferId: BufferId(0), line: 0, column: 0),
        JumpPosition(bufferId: BufferId(0), line: 1, column: 0),
      ],
      0,
    )
    state.cursor = BufferPosition(line: 1, column: 3)

    # Simulate Ctrl-o
    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrError
    check r.errorMessage == "Already at oldest jump position"
    check state.jumpList.index == 0
    check state.cursor == BufferPosition(line: 1, column: 3)

  test "Ctrl-o drops an older jump to the line it left before moving again":
    # As Vim's movemark: [A0, B0] + Ctrl-o on A0 lands on B0, and the next
    # Ctrl-o finds [B0, A0], nothing older.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.jumpList = initJumpList(
      @[
        JumpPosition(bufferId: BufferId(0), line: 0, column: 0),
        JumpPosition(bufferId: BufferId(1), line: 0, column: 0),
      ]
    )
    state.cursor = BufferPosition(line: 0, column: 2)

    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)
    check r.kind == nmrJumpToBuffer
    check r.nmrJumpBufferId == BufferId(1)

    let again = handler.handleNormalModeKey(buf, state, viewport, keyCombo)
    check again.kind == nmrError
    check again.errorMessage == "Already at oldest jump position"
    check state.jumpList.list ==
      @[
        JumpPosition(bufferId: BufferId(1), line: 0, column: 0),
        JumpPosition(bufferId: BufferId(0), line: 0, column: 2),
      ]
    check state.jumpList.index == 0

  test "Ctrl-i drops the duplicates too, keeping the jump it is on":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1\nLine 2")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.jumpList = initJumpList(
      @[
        JumpPosition(bufferId: BufferId(0), line: 1, column: 0),
        JumpPosition(bufferId: BufferId(0), line: 0, column: 0),
        JumpPosition(bufferId: BufferId(0), line: 1, column: 3),
      ],
      1,
    )

    let keyCombo = KeyCombo(isSpecial: false, char: "i", modifiers: {kmCtrl})
    discard handler.handleNormalModeKey(buf, state, viewport, keyCombo)
    check state.jumpList.list.len == 2
    check state.jumpList.index == 1
    check state.cursor == BufferPosition(line: 1, column: 3)

  test "Jump back updates index correctly":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1")
    discard buf.insertText(BufferPosition(line: 0, column: 6), "\nLine 2")
    discard buf.insertText(BufferPosition(line: 1, column: 6), "\nLine 3")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.jumpList = initJumpList(
      @[
        JumpPosition(bufferId: BufferId(0), line: 0, column: 0),
        JumpPosition(bufferId: BufferId(0), line: 1, column: 0),
      ],
      1,
    )
    state.cursor = BufferPosition(line: 2, column: 0)

    # Simulate Ctrl-o
    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check state.jumpList.index == 0

  test "Jump forward to different buffer":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.jumpList = initJumpList(
      @[
        JumpPosition(bufferId: BufferId(0), line: 0, column: 0),
        JumpPosition(bufferId: BufferId(1), line: 5, column: 3),
      ],
      0,
    )

    # Simulate Ctrl-i
    let keyCombo = KeyCombo(isSpecial: false, char: "i", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrJumpToBuffer
    check r.nmrJumpBufferId == BufferId(1)
    check r.nmrJumpLine == 5
    check r.nmrJumpColumn == 3

suite "NormalModeHandler - Macro Edge Cases":
  test "Empty char in key combo during macro register selection":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    discard handler.typeKeys(buf, state, viewport, "q")
    let keyCombo = KeyCombo(isSpecial: false, char: "", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrError
    check r.errorMessage == "Invalid register (use a-z)"

  test "Macro recording with special key cancels register wait":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    discard handler.typeKeys(buf, state, viewport, "q")
    let keyCombo = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check not handler.keyBindingRegistry.isWaitingForChar()
    check not state.pendingInput.macroState.isRecording

suite "NormalModeHandler - Command mode command alias dispatch (#2597)":
  test "K mapped to bdelete dispatches via exec.cmdline.* bridge":
    # Issue #2597 follow-up: a key mapped to `bdelete` must reach the
    # command-line parser (which performs the modified-buffer safety check)
    # rather than being parsed as a key sequence.
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    discard
      handler.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "K", "bdelete")

    let state = createTestState()
    let viewport = createTestViewport()
    let keyCombo = KeyCombo(isSpecial: false, char: "K", modifiers: {})

    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrExecCommand
    check r.execLine.text == "bdelete"
    check r.execCommandCount == 1

  test "D mapped to bd dispatches the short alias verbatim":
    # `bd` is a single short alias (no pre-existing Command shadow), so the
    # bridge must forward "bd" — not "b" or "bdelete" — to the command-line
    # parser.
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    discard handler.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "D", "bd")

    let state = createTestState()
    let viewport = createTestViewport()
    let keyCombo = KeyCombo(isSpecial: false, char: "D", modifiers: {})

    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrExecCommand
    check r.execLine.text == "bd"

suite "NormalModeHandler - updateCursorToJumpPosition":
  test "Jump to buffer with single empty line":
    let buf = newTextBuffer()
    # newTextBuffer creates a buffer with one empty line by default
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    state.jumpList =
      initJumpList(@[JumpPosition(bufferId: BufferId(0), line: 5, column: 10)])
    state.cursor = BufferPosition(line: 0, column: 0)

    # Jump to position - cursor should be clamped
    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    # Either handled (cursor clamped) or error
    check r.kind == nmrHandled or r.kind == nmrError

  test "Jump position clamped to buffer bounds":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "short")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Jump to position beyond buffer bounds
    state.jumpList =
      initJumpList(@[JumpPosition(bufferId: BufferId(0), line: 100, column: 100)])
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    # Cursor should be clamped to valid position
    check state.cursor.line <= buf.len - 1

  test "Jump to empty line sets column to 0":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\n") # Empty line
    discard buf.insertText(BufferPosition(line: 1, column: 0), "\nline3")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Jump to empty line with column > 0
    state.jumpList =
      initJumpList(@[JumpPosition(bufferId: BufferId(0), line: 1, column: 10)])
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled
    check state.cursor.column == 0

suite "NormalModeHandler - Command Types":
  test "Key returns none when building sequence":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press '2' to start numeric prefix
    let keyCombo = KeyCombo(isSpecial: false, char: "2", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrHandled

  test "Motion.Up at first line stays and beeps":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.executeCommand(buf, state, createTestViewport(), "motion.up")

    check result.kind == nmrHandled
    check state.cursor.line == 0
    check state.beepCount == 1

suite "NormalModeHandler - File operation commands":
  test "file-new returns ptNewFile":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Map a key to the file-new command
    let err =
      handler.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "file-new")
    check err == ""

    let keyCombo = KeyCombo(isSpecial: false, char: "Q")
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)
    check r.kind == nmrPassthrough
    check r.passthroughKind == ptNewFile

  test "file-close returns ptBufferDelete":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let err =
      handler.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "file-close")
    check err == ""

    let keyCombo = KeyCombo(isSpecial: false, char: "Q")
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)
    check r.kind == nmrPassthrough
    check r.passthroughKind == ptBufferDelete

  test "file-open returns ptEnterFiler":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let err =
      handler.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "file-open")
    check err == ""

    let keyCombo = KeyCombo(isSpecial: false, char: "Q")
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)
    check r.kind == nmrPassthrough
    check r.passthroughKind == ptEnterFiler

  test "filer-open returns ptEnterFiler":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let err =
      handler.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "filer-open")
    check err == ""

    let keyCombo = KeyCombo(isSpecial: false, char: "Q")
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)
    check r.kind == nmrPassthrough
    check r.passthroughKind == ptEnterFiler

suite "NormalModeHandler - Macro/Register/Window commands":
  test "macro-record (q) waits for a register name":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let keyCombo = KeyCombo(isSpecial: false, char: "q")
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)
    check r.kind == nmrHandled
    check handler.keyBindingRegistry.isWaitingForChar()

  test "macro-play (@a) returns nmrPlaybackMacro":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Pre-populate a macro in register 'a'
    state.pendingInput.macroState.registers['a'] = @["j"]

    # Press @
    let atKey = KeyCombo(isSpecial: false, char: "@")
    let r1 = handler.handleNormalModeKey(buf, state, viewport, atKey)
    check r1.kind == nmrHandled # waiting for char

    # Press 'a' (register name)
    let aKey = KeyCombo(isSpecial: false, char: "a")
    let r2 = handler.handleNormalModeKey(buf, state, viewport, aKey)
    check r2.kind == nmrPlaybackMacro

  test "register-select (\"a) names the register of the next command":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press "
    let quoteKey = KeyCombo(isSpecial: false, char: "\"")
    let r1 = handler.handleNormalModeKey(buf, state, viewport, quoteKey)
    check r1.kind == nmrHandled # waiting for char

    # Press 'a' (register name)
    let aKey = KeyCombo(isSpecial: false, char: "a")
    let r2 = handler.handleNormalModeKey(buf, state, viewport, aKey)
    check r2.kind == nmrHandled
    check handler.keyBindingRegistry.sequenceState.register == some('a')

    let xKey = KeyCombo(isSpecial: false, char: "x")
    discard handler.handleNormalModeKey(buf, state, viewport, xKey)
    check state.registers.getNamedRegister('a').getContent() == "H"
    check not handler.keyBindingRegistry.hasActiveSequence()

  test "macro recording rejects a multi-character register name":
    # "ab" must not be read as register 'a' via its first byte.
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    discard handler.typeKeys(buf, state, viewport, "q")
    let keyCombo = KeyCombo(isSpecial: false, char: "ab", modifiers: {})
    let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)

    check r.kind == nmrError
    check not state.pendingInput.macroState.isRecording
    check r.errorMessage == "Invalid register (use a-z)"

  test "macro-play (@) rejects a multi-character register name":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press @
    let atKey = KeyCombo(isSpecial: false, char: "@")
    discard handler.handleNormalModeKey(buf, state, viewport, atKey)

    # Press "ab" (not register 'a' followed by junk)
    let abKey = KeyCombo(isSpecial: false, char: "ab")
    let r2 = handler.handleNormalModeKey(buf, state, viewport, abKey)
    check r2.kind == nmrHandled
    check state.statusMessage == "Invalid register (use a-z, @, or :)"

  test "register-select (\") rejects a multi-character register name":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press "
    let quoteKey = KeyCombo(isSpecial: false, char: "\"")
    discard handler.handleNormalModeKey(buf, state, viewport, quoteKey)

    # Press "ab" (not register 'a' followed by junk)
    let abKey = KeyCombo(isSpecial: false, char: "ab")
    let r2 = handler.handleNormalModeKey(buf, state, viewport, abKey)
    check r2.kind == nmrHandled
    check handler.keyBindingRegistry.sequenceState.register.isNone

  test "macro recording rejects single multibyte and empty register names":
    for ch in @["あ", "é", ""]:
      let buf = newTextBuffer()
      let handler = createTestHandler(buf)
      let state = createTestState()
      let viewport = createTestViewport()
      discard handler.typeKeys(buf, state, viewport, "q")
      let keyCombo = KeyCombo(isSpecial: false, char: ch, modifiers: {})
      let r = handler.handleNormalModeKey(buf, state, viewport, keyCombo)
      check r.kind == nmrError
      check not state.pendingInput.macroState.isRecording
      check r.errorMessage == "Invalid register (use a-z)"

  test "macro-play (@) rejects single multibyte and empty register names":
    for ch in @["あ", "é", ""]:
      let buf = newTextBuffer()
      discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
      let handler = createTestHandler(buf)
      let state = createTestState()
      let viewport = createTestViewport()
      let atKey = KeyCombo(isSpecial: false, char: "@")
      discard handler.handleNormalModeKey(buf, state, viewport, atKey)
      let key = KeyCombo(isSpecial: false, char: ch)
      let r2 = handler.handleNormalModeKey(buf, state, viewport, key)
      check r2.kind == nmrHandled
      check state.statusMessage == "Invalid register (use a-z, @, or :)"

  test "register-select (\") rejects single multibyte and empty register names":
    for ch in @["あ", "é", ""]:
      let buf = newTextBuffer()
      discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
      let handler = createTestHandler(buf)
      let state = createTestState()
      let viewport = createTestViewport()
      let quoteKey = KeyCombo(isSpecial: false, char: "\"")
      discard handler.handleNormalModeKey(buf, state, viewport, quoteKey)
      let key = KeyCombo(isSpecial: false, char: ch)
      let r2 = handler.handleNormalModeKey(buf, state, viewport, key)
      check r2.kind == nmrHandled
      check handler.keyBindingRegistry.sequenceState.register.isNone

  test "quickrun (\\r) returns ptQuickRun":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "echo hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press \ (sequence prefix)
    let backslashKey = KeyCombo(isSpecial: false, char: "\\")
    let r1 = handler.handleNormalModeKey(buf, state, viewport, backslashKey)
    check r1.kind == nmrHandled # consumed as sequence prefix

    # Press r
    let rKey = KeyCombo(isSpecial: false, char: "r")
    let r2 = handler.handleNormalModeKey(buf, state, viewport, rKey)
    check r2.kind == nmrPassthrough
    check r2.passthroughKind == ptQuickRun

  test "background (C-z) returns ptBackground":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let czKey = KeyCombo(isSpecial: false, char: "z", modifiers: {kmCtrl})
    let r = handler.handleNormalModeKey(buf, state, viewport, czKey)
    check r.kind == nmrPassthrough
    check r.passthroughKind == ptBackground

  test "window-next (C-w w) returns ptNextWindow":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press C-w
    let cwKey = KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl})
    let r1 = handler.handleNormalModeKey(buf, state, viewport, cwKey)
    check r1.kind == nmrHandled # consumed as sequence prefix

    # Press w
    let wKey = KeyCombo(isSpecial: false, char: "w")
    let r2 = handler.handleNormalModeKey(buf, state, viewport, wKey)
    check r2.kind == nmrPassthrough
    check r2.passthroughKind == ptNextWindow

  test "window-prev (C-w p) returns ptPrevWindow":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Press C-w
    let cwKey = KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl})
    let r1 = handler.handleNormalModeKey(buf, state, viewport, cwKey)
    check r1.kind == nmrHandled # consumed as sequence prefix

    # Press p
    let pKey = KeyCombo(isSpecial: false, char: "p")
    let r2 = handler.handleNormalModeKey(buf, state, viewport, pKey)
    check r2.kind == nmrPassthrough
    check r2.passthroughKind == ptPrevWindow

  test "window-new (C-w n) returns ptNewWindow":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let cwKey = KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl})
    let r1 = handler.handleNormalModeKey(buf, state, viewport, cwKey)
    check r1.kind == nmrHandled

    let nKey = KeyCombo(isSpecial: false, char: "n")
    let r2 = handler.handleNormalModeKey(buf, state, viewport, nKey)
    check r2.kind == nmrPassthrough
    check r2.passthroughKind == ptNewWindow

  test "macro recording stops on q":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let r = handler.typeKeys(buf, state, viewport, "q", "a", "j", "q")

    check r.kind == nmrHandled
    check not state.pendingInput.macroState.isRecording
    check state.pendingInput.macroState.registers['a'] == @["j"]

  test "remapped macro-record key stops recording":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let err = handler.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q", "macro-record"
    )
    check err == ""

    discard handler.typeKeys(buf, state, viewport, "Q", "b")
    check state.pendingInput.macroState.recordingRegister == some('b')

    let r = handler.typeKeys(buf, state, viewport, "j", "Q")

    check r.kind == nmrHandled
    check not state.pendingInput.macroState.isRecording
    check state.pendingInput.macroState.registers['b'] == @["j"]

  test "repeat last macro @@ via key binding":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    # Pre-populate a macro and set lastRegister
    state.pendingInput.macroState.registers['a'] = @["j", "k"]
    state.pendingInput.macroState.lastRegister = some('a')

    # Press @ (first key - key binding enters waitingForChar)
    let atKey = KeyCombo(isSpecial: false, char: "@")
    let r1 = handler.handleNormalModeKey(buf, state, viewport, atKey)
    check r1.kind == nmrHandled

    # Press @ again (second key - @@ = repeat last macro)
    let r2 = handler.handleNormalModeKey(buf, state, viewport, atKey)
    check r2.kind == nmrPlaybackMacro
    check r2.macroKeys == @["j", "k"]

suite "NormalModeHandler - Change List Navigation":
  proc pressGSemicolon(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    ## Simulate g; key sequence
    let gKey = KeyCombo(isSpecial: false, char: "g")
    discard handler.handleNormalModeKey(buf, state, viewport, gKey)
    let semiKey = KeyCombo(isSpecial: false, char: ";")
    handler.handleNormalModeKey(buf, state, viewport, semiKey)

  proc pressGComma(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    ## Simulate g, key sequence
    let gKey = KeyCombo(isSpecial: false, char: "g")
    discard handler.handleNormalModeKey(buf, state, viewport, gKey)
    let commaKey = KeyCombo(isSpecial: false, char: ",")
    handler.handleNormalModeKey(buf, state, viewport, commaKey)

  test "g; with empty change list returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    buf.changeList = @[]
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = pressGSemicolon(handler, buf, state, viewport)
    check result.kind == nmrError
    check result.errorMessage == "E664: Changelist is empty"

  test "g, with empty change list returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    buf.changeList = @[]
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = pressGComma(handler, buf, state, viewport)
    check result.kind == nmrError
    check result.errorMessage == "E664: Changelist is empty"

  proc threeChanges(): (NormalModeHandler, TextBuffer, EditorState, ViewPort) =
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1\nLine 2\nLine 3")
    buf.changeList = @[
      BufferPosition(line: 0, column: 0),
      BufferPosition(line: 1, column: 3),
      BufferPosition(line: 2, column: 5),
    ]
    buf.changeListPos = 3
    let state = createTestState()
    (createTestHandler(buf), buf, state, createTestViewport())

  test "g; goes to the newest change, then each older one":
    let (handler, buf, state, viewport) = threeChanges()

    check pressGSemicolon(handler, buf, state, viewport).kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (2, 5)
    check pressGSemicolon(handler, buf, state, viewport).kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (1, 3)
    check pressGSemicolon(handler, buf, state, viewport).kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (0, 0)
    check buf.changeListPos == 0

  test "g; at the oldest change errs and stays, as Vim's E662":
    let (handler, buf, state, viewport) = threeChanges()
    for _ in 0 ..< 3:
      discard pressGSemicolon(handler, buf, state, viewport)

    let result = pressGSemicolon(handler, buf, state, viewport)

    check result.kind == nmrError
    check result.errorMessage == "E662: At start of changelist"
    check buf.changeListPos == 0

  test "g, at the newest change errs, as Vim's E663":
    let (handler, buf, state, viewport) = threeChanges()
    discard pressGSemicolon(handler, buf, state, viewport)

    let result = pressGComma(handler, buf, state, viewport)

    check result.kind == nmrError
    check result.errorMessage == "E663: At end of changelist"
    check buf.changeListPos == 2

  test "g, goes back the way g; came":
    let (handler, buf, state, viewport) = threeChanges()
    for _ in 0 ..< 3:
      discard pressGSemicolon(handler, buf, state, viewport)

    check pressGComma(handler, buf, state, viewport).kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (1, 3)
    check pressGComma(handler, buf, state, viewport).kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (2, 5)

  test "g, at the end goes to the newest change, as Vim's get_changelist":
    let (handler, buf, state, viewport) = threeChanges()

    check pressGComma(handler, buf, state, viewport).kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (2, 5)
    check buf.changeListPos == 2

  test "a count moves g; and g, that many changes, stopping at the ends":
    let (handler, buf, state, viewport) = threeChanges()
    proc counted(keys: string): NormalModeResult =
      for k in keys:
        result = handler.handleNormalModeKey(
          buf, state, viewport, KeyCombo(isSpecial: false, char: $k)
        )

    check counted("2g;").kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (1, 3)
    check counted("5g;").kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (0, 0)
    check counted("5g,").kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (2, 5)
    check counted("2g,").kind == nmrError

  test "g; and g, leave the changelist an edit adds to":
    let (handler, buf, state, viewport) = threeChanges()
    for _ in 0 ..< 3:
      discard pressGSemicolon(handler, buf, state, viewport)

    check buf.insertText(BufferPosition(line: 1, column: 0), "x").isOk

    check buf.changeList.len == 4
    check buf.changeListPos == 4

  test "g; after undo goes to the undone change, as Vim":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1\nLine 2")
    buf.changeList = @[]
    check buf.insertText(BufferPosition(line: 0, column: 0), "a").isOk
    check buf.insertText(BufferPosition(line: 1, column: 0), "b").isOk
    check buf.undo().isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    check pressGSemicolon(handler, buf, state, viewport).kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (1, 0)
    check pressGComma(handler, buf, state, viewport).kind == nmrError

  test "g; after every change is undone goes where the last undo was, as Vim":
    let buf = newTextBuffer("Line 1\nLine 2")
    check buf.insertText(BufferPosition(line: 0, column: 3), "a").isOk
    check buf.insertText(BufferPosition(line: 1, column: 2), "b").isOk
    check buf.undo().isOk
    check buf.undo().isOk
    check buf.changeList ==
      @[BufferPosition(line: 0, column: 3), BufferPosition(line: 0, column: 0)]
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 1)
    let viewport = createTestViewport()

    check pressGSemicolon(handler, buf, state, viewport).kind == nmrHandled
    check (state.cursor.line, state.cursor.column) == (0, 0)

    check buf.redo().isOk
    check buf.redo().isOk
    check buf.changeList ==
      @[BufferPosition(line: 0, column: 3), BufferPosition(line: 1, column: 0)]
    check buf.changeListPos == 2

    check buf.insertText(BufferPosition(line: 0, column: 0), "c").isOk
    check buf.changeList.len == 3

  test "g; with single change jumps to that position":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    buf.changeList = @[BufferPosition(line: 0, column: 5)]
    buf.changeListPos = 1

    let result = pressGSemicolon(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check state.cursor.line == 0
    check state.cursor.column == 5

suite "NormalModeHandler - Bookmark Navigation":
  proc pressGMM(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    ## Simulate g m m key sequence (bookmark toggle)
    discard handler.handleNormalModeKey(
      buf, state, viewport, KeyCombo(isSpecial: false, char: "g")
    )
    let mKey = KeyCombo(isSpecial: false, char: "m")
    discard handler.handleNormalModeKey(buf, state, viewport, mKey)
    handler.handleNormalModeKey(buf, state, viewport, mKey)

  proc pressGMN(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    ## Simulate g m n key sequence (bookmark next)
    discard handler.handleNormalModeKey(
      buf, state, viewport, KeyCombo(isSpecial: false, char: "g")
    )
    let mKey = KeyCombo(isSpecial: false, char: "m")
    discard handler.handleNormalModeKey(buf, state, viewport, mKey)
    let nKey = KeyCombo(isSpecial: false, char: "n")
    handler.handleNormalModeKey(buf, state, viewport, nKey)

  proc pressGMP(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    ## Simulate g m p key sequence (bookmark prev)
    discard handler.handleNormalModeKey(
      buf, state, viewport, KeyCombo(isSpecial: false, char: "g")
    )
    let mKey = KeyCombo(isSpecial: false, char: "m")
    discard handler.handleNormalModeKey(buf, state, viewport, mKey)
    let pKey = KeyCombo(isSpecial: false, char: "p")
    handler.handleNormalModeKey(buf, state, viewport, pKey)

  proc pressGMC(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    ## Simulate g m c key sequence (bookmark clear)
    discard handler.handleNormalModeKey(
      buf, state, viewport, KeyCombo(isSpecial: false, char: "g")
    )
    let mKey = KeyCombo(isSpecial: false, char: "m")
    discard handler.handleNormalModeKey(buf, state, viewport, mKey)
    let cKey = KeyCombo(isSpecial: false, char: "c")
    handler.handleNormalModeKey(buf, state, viewport, cKey)

  test "gmm toggles bookmark on current line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor.line = 1

    let result = pressGMM(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check buf.hasBookmark(1) == true

  test "gmm toggles off existing bookmark":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor.line = 1

    buf.toggleBookmark(1)
    check buf.hasBookmark(1) == true

    let result = pressGMM(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check buf.hasBookmark(1) == false

  test "gmn with no bookmarks returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = pressGMN(handler, buf, state, viewport)
    check result.kind == nmrError
    check result.errorMessage == "No bookmarks"
    check state.jumpList.len == 0

  test "gmn jumps to next bookmark":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\ne")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    buf.toggleBookmark(2)
    buf.toggleBookmark(4)

    let result = pressGMN(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check state.cursor.line == 2
    # A jump, as Vim's `]'`: Ctrl-o comes back.
    check state.jumpList.list == @[JumpPosition(bufferId: BufferId(0), line: 0)]

  test "gmp with no bookmarks returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = pressGMP(handler, buf, state, viewport)
    check result.kind == nmrError
    check result.errorMessage == "No bookmarks"

  test "gmp jumps to previous bookmark":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\ne")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor.line = 4

    buf.toggleBookmark(1)
    buf.toggleBookmark(3)

    let result = pressGMP(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check state.cursor.line == 3
    # A jump, as Vim's `['`.
    check state.jumpList.list == @[JumpPosition(bufferId: BufferId(0), line: 4)]

  test "gmc clears all bookmarks":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    buf.toggleBookmark(0)
    buf.toggleBookmark(2)
    buf.toggleBookmark(3)
    check buf.bookmarks.len == 3

    let result = pressGMC(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check buf.bookmarks.len == 0

suite "NormalModeHandler - gn (search next select)":
  proc pressGn(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    let gKey = KeyCombo(isSpecial: false, char: "g")
    discard handler.handleNormalModeKey(buf, state, viewport, gKey)
    let nKey = KeyCombo(isSpecial: false, char: "n")
    handler.handleNormalModeKey(buf, state, viewport, nKey)

  test "gn with no previous search returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrError

  test "gn selects next match":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "hello"
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition == some(EditorMode.Visual)
    check state.activeWindow.visualAnchor == BufferPosition(line: 0, column: 0)
    check state.cursor == BufferPosition(line: 0, column: 4)

  test "gn selects match at cursor":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "world"
    state.cursor = BufferPosition(line: 0, column: 7)

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition == some(EditorMode.Visual)
    check state.activeWindow.visualAnchor == BufferPosition(line: 0, column: 6)
    check state.cursor == BufferPosition(line: 0, column: 10)

  test "gn with no match returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "xyz"

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrError

  test "gn with an invalid regex reports it":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "foo foo(")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "foo("

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrError
    check result.errorMessage == "Invalid regex: foo("

  test "gn selects match on different line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "aaa\nbbb\nccc")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "ccc"
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition == some(EditorMode.Visual)
    check state.activeWindow.visualAnchor == BufferPosition(line: 2, column: 0)
    check state.cursor == BufferPosition(line: 2, column: 2)

  test "gn wraps around to beginning":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "hello"
    state.cursor = BufferPosition(line: 0, column: 8)

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition == some(EditorMode.Visual)
    check state.activeWindow.visualAnchor == BufferPosition(line: 0, column: 0)
    check state.cursor == BufferPosition(line: 0, column: 4)

  test "gn selects match when cursor at match start":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "world"
    state.cursor = BufferPosition(line: 0, column: 6)

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check state.activeWindow.visualAnchor == BufferPosition(line: 0, column: 6)
    check state.cursor == BufferPosition(line: 0, column: 10)

  test "gn selects match when cursor at match end":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "world"
    state.cursor = BufferPosition(line: 0, column: 10)

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check state.activeWindow.visualAnchor == BufferPosition(line: 0, column: 6)
    check state.cursor == BufferPosition(line: 0, column: 10)

  test "gn with unicode text":
    let buf = newTextBuffer()
    discard
      buf.insertText(BufferPosition(line: 0, column: 0), "あいう abc あいう")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "あいう"
    state.cursor = BufferPosition(line: 0, column: 4)

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition == some(EditorMode.Visual)
    check state.activeWindow.visualAnchor == BufferPosition(line: 0, column: 8)
    check state.cursor == BufferPosition(line: 0, column: 10)

  test "gn re-enables hlsearch":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "hello"
    state.input.search.hlsearchTempDisabled = true

    let result = pressGn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check state.input.search.hlsearchTempDisabled == false

suite "NormalModeHandler - gN (search prev select)":
  proc pressGN(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    let gKey = KeyCombo(isSpecial: false, char: "g")
    discard handler.handleNormalModeKey(buf, state, viewport, gKey)
    let nKey = KeyCombo(isSpecial: false, char: "N")
    handler.handleNormalModeKey(buf, state, viewport, nKey)

  test "gN with no previous search returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = pressGN(handler, buf, state, viewport)
    check result.kind == nmrError

  test "gN selects previous match":
    # As Vim, the cursor ends at the start of the match.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "hello"
    state.cursor = BufferPosition(line: 0, column: 16)

    let result = pressGN(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition == some(EditorMode.Visual)
    check state.activeWindow.visualAnchor == BufferPosition(line: 0, column: 16)
    check state.cursor == BufferPosition(line: 0, column: 12)

  test "gN selects match at cursor":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "world"
    state.cursor = BufferPosition(line: 0, column: 8)

    let result = pressGN(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition == some(EditorMode.Visual)
    check state.activeWindow.visualAnchor == BufferPosition(line: 0, column: 10)
    check state.cursor == BufferPosition(line: 0, column: 6)

  test "gN with no match returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "xyz"

    let result = pressGN(handler, buf, state, viewport)
    check result.kind == nmrError

  test "gN selects match on different line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "aaa\nbbb\nccc")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "aaa"
    state.cursor = BufferPosition(line: 2, column: 0)

    let result = pressGN(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition == some(EditorMode.Visual)
    check state.activeWindow.visualAnchor == BufferPosition(line: 0, column: 2)
    check state.cursor == BufferPosition(line: 0, column: 0)

  test "gN wraps around to end":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "aaa bbb")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "bbb"
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = pressGN(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition == some(EditorMode.Visual)
    check state.activeWindow.visualAnchor == BufferPosition(line: 0, column: 6)
    check state.cursor == BufferPosition(line: 0, column: 4)

suite "NormalModeHandler - dgn (delete search match forward)":
  proc pressDgn(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    let dKey = KeyCombo(isSpecial: false, char: "d")
    discard handler.handleNormalModeKey(buf, state, viewport, dKey)
    let gKey = KeyCombo(isSpecial: false, char: "g")
    discard handler.handleNormalModeKey(buf, state, viewport, gKey)
    let nKey = KeyCombo(isSpecial: false, char: "n")
    handler.handleNormalModeKey(buf, state, viewport, nKey)

  test "dgn with no previous search returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = pressDgn(handler, buf, state, viewport)
    check result.kind == nmrError

  test "dgn deletes next match":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "hello"
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = pressDgn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition.isNone or result.modeTransition.get == EditorMode.Normal
    check buf.getLine(0) == " world hello"

  test "dgn deletes match at cursor":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "world"
    state.cursor = BufferPosition(line: 0, column: 8)

    let result = pressDgn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check buf.getLine(0) == "hello  hello"

  test "dgn with no match returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "xyz"

    let result = pressDgn(handler, buf, state, viewport)
    check result.kind == nmrError

  test "dgn stores deleted text in register":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "world"
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = pressDgn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check state.registers.getNoNamedRegister().getContent() == "world"

  test "dgn keeps the registers on a read-only buffer":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello")
    buf.readOnly = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "world"
    state.cursor = BufferPosition(line: 0, column: 0)
    state.registers.storeDeleted(none(char), "SEED", false)

    discard pressDgn(handler, buf, state, viewport)
    check state.registers.getSmallDeleteRegister().getContent() == "SEED"
    check buf.getLine(0) == "hello world hello"
    check state.pendingInput.pendingOperator.isNone

  test "dgn stays in Normal mode":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "hello"
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = pressDgn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check result.modeTransition.isNone or result.modeTransition.get == EditorMode.Normal

suite "NormalModeHandler - dgN (delete search match backward)":
  proc pressDgN(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    let dKey = KeyCombo(isSpecial: false, char: "d")
    discard handler.handleNormalModeKey(buf, state, viewport, dKey)
    let gKey = KeyCombo(isSpecial: false, char: "g")
    discard handler.handleNormalModeKey(buf, state, viewport, gKey)
    let nKey = KeyCombo(isSpecial: false, char: "N")
    handler.handleNormalModeKey(buf, state, viewport, nKey)

  test "dgN deletes previous match":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "hello"
    state.cursor = BufferPosition(line: 0, column: 16)

    let result = pressDgN(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check buf.getLine(0) == "hello world "

suite "NormalModeHandler - cgn (change search match forward)":
  proc pressCgn(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
  ): NormalModeResult =
    let cKey = KeyCombo(isSpecial: false, char: "c")
    discard handler.handleNormalModeKey(buf, state, viewport, cKey)
    let gKey = KeyCombo(isSpecial: false, char: "g")
    discard handler.handleNormalModeKey(buf, state, viewport, gKey)
    let nKey = KeyCombo(isSpecial: false, char: "n")
    handler.handleNormalModeKey(buf, state, viewport, nKey)

  test "cgn deletes match and enters Insert mode":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.input.search.last.pattern = "world"
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = pressCgn(handler, buf, state, viewport)
    check result.kind == nmrHandled
    check state.mode == EditorMode.Insert
    check buf.getLine(0) == "hello  hello"

suite "NormalModeHandler - dn and cn on the only match":
  test "dn deletes nothing and cn inserts at the match":
    for (op, mode) in [("d", EditorMode.Normal), ("c", EditorMode.Insert)]:
      let buf = newTextBuffer()
      discard buf.insertText(BufferPosition(line: 0, column: 0), "foo bar\nbaz")
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.input.search.last.pattern = "foo"

      discard handler.typeKeys(buf, state, createTestViewport(), op, "n")
      check buf.getLine(0) == "foo bar"
      check state.cursor == BufferPosition(line: 0, column: 0)
      check state.mode == mode

suite "NormalModeHandler - Ctrl-L":
  test "Ctrl-L asks the frontend to repaint and changes nothing else":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello\nWorld")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 2)

    let r = handler.handleNormalModeKey(
      buf,
      state,
      createTestViewport(),
      KeyCombo(isSpecial: false, char: "l", modifiers: {kmCtrl}),
    )

    check r.kind == nmrHandled
    check state.mode == EditorMode.Normal
    check state.cursor == BufferPosition(line: 1, column: 2)
    check state.takeRepaintRequest()
    check not state.takeRepaintRequest()

suite "NormalModeHandler - guu / gUU (case operator on lines)":
  proc pressKeys(
      handler: NormalModeHandler,
      buf: TextBuffer,
      state: EditorState,
      viewport: ViewPort,
      keys: seq[string],
  ): NormalModeResult =
    for key in keys:
      result = handler.handleNormalModeKey(
        buf, state, viewport, KeyCombo(isSpecial: false, char: key)
      )

  proc setupTwoLines(): (TextBuffer, NormalModeHandler, EditorState, ViewPort) =
    let buf = newTextBuffer()
    discard
      buf.insertText(BufferPosition(line: 0, column: 0), "Hello World\nSecond Line")
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)
    (buf, createTestHandler(buf), state, createTestViewport())

  test "guu lowercases the current line":
    let (buf, handler, state, viewport) = setupTwoLines()

    check pressKeys(handler, buf, state, viewport, @["g", "u", "u"]).kind == nmrHandled
    check buf.getLine(0) == "hello world"
    check buf.getLine(1) == "Second Line"
    check state.pendingInput.pendingOperator.isNone

  test "gugu lowercases the current line":
    let (buf, handler, state, viewport) = setupTwoLines()

    check pressKeys(handler, buf, state, viewport, @["g", "u", "g", "u"]).kind ==
      nmrHandled
    check buf.getLine(0) == "hello world"

  test "gUU uppercases the current line":
    let (buf, handler, state, viewport) = setupTwoLines()

    check pressKeys(handler, buf, state, viewport, @["g", "U", "U"]).kind == nmrHandled
    check buf.getLine(0) == "HELLO WORLD"
    check buf.getLine(1) == "Second Line"

  test "gUgU uppercases the current line":
    let (buf, handler, state, viewport) = setupTwoLines()

    check pressKeys(handler, buf, state, viewport, @["g", "U", "g", "U"]).kind ==
      nmrHandled
    check buf.getLine(0) == "HELLO WORLD"

  test "2guu lowercases two lines":
    let (buf, handler, state, viewport) = setupTwoLines()

    check pressKeys(handler, buf, state, viewport, @["2", "g", "u", "u"]).kind ==
      nmrHandled
    check buf.getLine(0) == "hello world"
    check buf.getLine(1) == "second line"

  test "gu2u lowercases two lines":
    let (buf, handler, state, viewport) = setupTwoLines()

    check pressKeys(handler, buf, state, viewport, @["g", "u", "2", "u"]).kind ==
      nmrHandled
    check buf.getLine(0) == "hello world"
    check buf.getLine(1) == "second line"

  test "guu is repeatable with .":
    let (buf, handler, state, viewport) = setupTwoLines()

    discard pressKeys(handler, buf, state, viewport, @["g", "u", "u"])
    state.cursor = BufferPosition(line: 1, column: 0)
    check pressKeys(handler, buf, state, viewport, @["."]).kind == nmrHandled
    check buf.getLine(1) == "second line"

  test "gUU is repeatable with .":
    let (buf, handler, state, viewport) = setupTwoLines()

    discard pressKeys(handler, buf, state, viewport, @["g", "U", "U"])
    state.cursor = BufferPosition(line: 1, column: 0)
    check pressKeys(handler, buf, state, viewport, @["."]).kind == nmrHandled
    check buf.getLine(1) == "SECOND LINE"

  test ". repeats the line count of 2guu":
    let buf = newTextBuffer()
    discard
      buf.insertText(BufferPosition(line: 0, column: 0), "One\nTwo\nThree\nFour\nFive")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 0)

    discard pressKeys(handler, buf, state, viewport, @["2", "g", "u", "u"])
    state.cursor = BufferPosition(line: 2, column: 0)
    discard pressKeys(handler, buf, state, viewport, @["."])
    check buf.getLine(0) == "one"
    check buf.getLine(1) == "two"
    check buf.getLine(2) == "three"
    check buf.getLine(3) == "four"
    check buf.getLine(4) == "Five"

  test ">> is repeatable with .":
    let (buf, handler, state, viewport) = setupTwoLines()

    discard pressKeys(handler, buf, state, viewport, @[">", ">"])
    let indent = buf.getLine(0)[0 ..< buf.getLine(0).len - "Hello World".len]
    check indent.len > 0

    state.cursor = BufferPosition(line: 1, column: 0)
    check pressKeys(handler, buf, state, viewport, @["."]).kind == nmrHandled
    check buf.getLine(1) == indent & "Second Line"

  test "<< is repeatable with .":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\tone\n\ttwo")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 0)

    discard pressKeys(handler, buf, state, viewport, @["<", "<"])
    check buf.getLine(0) == "one"

    state.cursor = BufferPosition(line: 1, column: 0)
    discard pressKeys(handler, buf, state, viewport, @["."])
    check buf.getLine(1) == "two"

  test "du cancels the operator without undoing (only gu/gU consume u)":
    # Undo is no motion, so `u` cancels `d` and does not run, as in Vim.
    let (buf, handler, state, viewport) = setupTwoLines()

    discard pressKeys(handler, buf, state, viewport, @["d", "u"])
    check buf.getLine(0) == "Hello World"
    check state.pendingInput.pendingOperator.isNone

  test "gugu does not leave a stale g in the router":
    # Regression: the intermediate `g` was retained; the next `g` fired `gg`.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "One\nTwo\nThree")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 2, column: 0)

    discard pressKeys(handler, buf, state, viewport, @["g", "u", "g", "u"])
    discard pressKeys(handler, buf, state, viewport, @["g"])
    check state.cursor.line == 2

  test "gUgU does not leave a stale g in the router":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "One\nTwo\nThree")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 2, column: 0)

    discard pressKeys(handler, buf, state, viewport, @["g", "U", "g", "U"])
    discard pressKeys(handler, buf, state, viewport, @["g"])
    check state.cursor.line == 2

  test ">2> indents two lines (counts multiply)":
    let (buf, handler, state, viewport) = setupTwoLines()

    discard pressKeys(handler, buf, state, viewport, @[">", "2", ">"])
    check buf.getLine(0).endsWith("Hello World")
    check buf.getLine(0).len > "Hello World".len
    check buf.getLine(1).endsWith("Second Line")
    check buf.getLine(1).len > "Second Line".len

  test "<2< outdents two lines (counts multiply)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\tone\n\ttwo")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 0)

    discard pressKeys(handler, buf, state, viewport, @["<", "2", "<"])
    check buf.getLine(0) == "one"
    check buf.getLine(1) == "two"

  test "guu lands cursor on first non-blank":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "  Hello World")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 5)

    discard pressKeys(handler, buf, state, viewport, @["g", "u", "u"])
    check buf.getLine(0) == "  hello world"
    check state.cursor.column == 2

  test "gUU lands cursor on first non-blank":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\t\thello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 4)

    discard pressKeys(handler, buf, state, viewport, @["g", "U", "U"])
    check buf.getLine(0) == "\t\tHELLO"
    check state.cursor.column == 2

  test "guu in the indent leaves the cursor where it is, as Vim's nv_lineop":
    # The operator starts at the nearer of the cursor and the first non-blank.
    for content in ["   ", "    Hello"]:
      let buf = newTextBuffer()
      discard buf.insertText(BufferPosition(line: 0, column: 0), content)
      let handler = createTestHandler(buf)
      let state = createTestState()
      let viewport = createTestViewport()
      state.cursor = BufferPosition(line: 0, column: 1)

      discard pressKeys(handler, buf, state, viewport, @["g", "u", "u"])
      checkpoint(content)
      check state.cursor.column == 1

  test "each operator doubled by its own key names an operator command":
    # A name missing from the bindings would raise only when the key is typed.
    let registry = newKeyBindingRegistry()
    setupDefaultBindings(registry)
    for (operatorType, key, name) in DoubledByOwnKey:
      checkpoint(name)
      check name in registry.commandRegistry
      check registry.commandRegistry.getOrDefault(name).kind == ctOperator

  test "g~~ toggles the current line instead of one character":
    let (buf, handler, state, viewport) = setupTwoLines()

    check pressKeys(handler, buf, state, viewport, @["g", "~", "~"]).kind == nmrHandled
    check buf.getLine(0) == "hELLO wORLD"
    check buf.getLine(1) == "Second Line"
    check state.pendingInput.pendingOperator.isNone

  test "g~2~ toggles two lines and takes the count with it":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "One\nTwo\nThree\nFour")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 0)

    discard pressKeys(handler, buf, state, viewport, @["g", "~", "2", "~"])
    check buf.getLine(0) == "oNE"
    check buf.getLine(1) == "tWO"
    check buf.getLine(2) == "Three"

    # A count left behind would take `j` past the next line
    discard pressKeys(handler, buf, state, viewport, @["j"])
    check state.cursor.line == 1

  test ">> on a blank-only line keeps the cursor inside the line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), " ")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 0)

    discard pressKeys(handler, buf, state, viewport, @[">", ">"])
    check state.cursor.column == buf.getLine(0).charLen - 1

block namedMarks:
  proc press(
      handler: NormalModeHandler, buf: TextBuffer, state: EditorState, keys: string
  ): NormalModeResult =
    for key in keys:
      result = handler.handleNormalModeKey(
        buf, state, createTestViewport(), KeyCombo(isSpecial: false, char: $key)
      )

  for name in 'a' .. 'z':
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "one\n  two\nthree\nfour").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)
    doAssert press(handler, buf, state, "m" & $name).kind == nmrHandled
    state.cursor = BufferPosition()
    doAssert press(handler, buf, state, "'" & $name).kind == nmrHandled
    doAssert state.cursor == BufferPosition(line: 1, column: 2),
      $name & " " & $state.cursor & " " & $buf.namedMarks[name]
    doAssert press(handler, buf, state, "`" & $name).kind == nmrHandled
    doAssert state.cursor == BufferPosition(line: 1, column: 3)

  for backwards in [false, true]:
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "one\ntwo\nthree\nfour").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor.line = if backwards: 0 else: 2
    discard press(handler, buf, state, "ma")
    state.cursor.line = if backwards: 2 else: 0
    doAssert press(handler, buf, state, "d'a").kind == nmrHandled
    doAssert buf.len == 1
    doAssert buf.getLine(0) == "four"
    doAssert state.pendingInput.pendingOperator.isNone

  block exactDelete:
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "aé中def").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor.column = 3
    discard press(handler, buf, state, "ma")
    state.cursor.column = 1
    doAssert press(handler, buf, state, "d`a").kind == nmrHandled
    doAssert buf.getLine(0) == "adef"

  block unsetAndInvalid:
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "one\ntwo").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    doAssert press(handler, buf, state, "d'a").kind == nmrError
    doAssert state.pendingInput.pendingOperator.isNone
    doAssert buf.len == 2
    doAssert press(handler, buf, state, "m1").kind == nmrError
    doAssert press(handler, buf, state, "j").kind == nmrHandled
    doAssert state.cursor.line == 1

  block markCommandsConsumeRegister:
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "one\ntwo").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor.line = 1
    doAssert press(handler, buf, state, "\"amb").kind == nmrHandled
    doAssert not handler.keyBindingRegistry.hasActiveSequence()
    state.cursor.line = 0
    doAssert press(handler, buf, state, "\"c'b").kind == nmrHandled
    doAssert not handler.keyBindingRegistry.hasActiveSequence()
    doAssert state.cursor.line == 1
    doAssert press(handler, buf, state, "\"c'z").kind == nmrError
    doAssert not handler.keyBindingRegistry.hasActiveSequence()

  block markOperatorsUseRegister:
    for operator in ["d", "y", "c"]:
      for motion in ["'", "`"]:
        let buf = newTextBuffer("one\ntwo\nthree")
        let handler = createTestHandler(buf)
        let state = createTestState()
        state.registers = initRegisters()
        state.cursor = BufferPosition(line: 1, column: 2)
        doAssert press(handler, buf, state, "ma").kind == nmrHandled
        state.cursor = BufferPosition()
        doAssert press(handler, buf, state, "\"q" & operator & motion & "a").kind ==
          nmrHandled
        let expected = if motion == "'": "one\ntwo\n" else: "one\ntw"
        doAssert state.registers.getNamedRegister('q').getContent() == expected,
          operator & motion & repr(state.registers.getNamedRegister('q').getContent())
        doAssert state.registers.isRegisterLinewise('q') == (motion == "'")
        doAssert not handler.keyBindingRegistry.hasActiveSequence()
        doAssert state.pendingInput.pendingOperator.isNone

  block failedMarkOperatorsConsumeRegister:
    for motion in ["'", "`"]:
      for name in ["z", "1"]:
        let buf = newTextBuffer("one\ntwo")
        let handler = createTestHandler(buf)
        let state = createTestState()
        doAssert press(handler, buf, state, "\"qd" & motion & name).kind == nmrError
        doAssert not handler.keyBindingRegistry.hasActiveSequence()
        doAssert state.pendingInput.pendingOperator.isNone
        doAssert buf.getLine(0) == "one"
        doAssert buf.len == 2

  block followsEdits:
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "one\ntwo\nthree").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 2, column: 2)
    discard press(handler, buf, state, "ma")
    doAssert buf.insertText(BufferPosition(), "new\n").isOk
    discard press(handler, buf, state, "`a")
    doAssert state.cursor == BufferPosition(line: 3, column: 2)
    doAssert buf.insertText(BufferPosition(line: 3), "x").isOk
    discard press(handler, buf, state, "`a")
    doAssert state.cursor == BufferPosition(line: 3, column: 3)

  block followsDeleteRangeColumns:
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "alpha beta gamma").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor.column = 11
    discard press(handler, buf, state, "ma")
    state.cursor.column = 0
    doAssert press(handler, buf, state, "dw").kind == nmrHandled
    doAssert buf.namedMarks['a'] == some(BufferPosition(column: 5))

    let multi = newTextBuffer()
    doAssert multi.insertText(BufferPosition(), "abcdef\nuvwxyz\nend").isOk
    multi.namedMarks['a'] = some(BufferPosition(line: 0, column: 4))
    multi.namedMarks['b'] = some(BufferPosition(line: 0, column: 1))
    doAssert multi.deleteRange(
      BufferPosition(line: 0, column: 3), BufferPosition(line: 1, column: 2)
    ).isOk
    # Vim leaves a mark on the first line where it was.
    doAssert multi.namedMarks['a'] == some(BufferPosition(line: 0, column: 4))
    doAssert multi.namedMarks['b'] == some(BufferPosition(line: 0, column: 1))

  block followsJoinsLikeVim:
    # Vim moves a mark on the joined line by the join column, even over text
    # deleted from that line, and drops one on a line deleted whole.
    let buf = newTextBuffer("abcd\nefgh\nijkl\nmnop")
    buf.namedMarks['a'] = some(BufferPosition(line: 1, column: 2))
    buf.namedMarks['b'] = some(BufferPosition(line: 2, column: 0))
    buf.namedMarks['c'] = some(BufferPosition(line: 2, column: 3))
    buf.namedMarks['d'] = some(BufferPosition(line: 3, column: 1))
    doAssert buf.deleteRange(
      BufferPosition(line: 0, column: 1), BufferPosition(line: 2, column: 1)
    ).isOk
    doAssert buf.getLine(0) == "akl"
    doAssert buf.namedMarks['a'].isNone
    doAssert buf.namedMarks['b'] == some(BufferPosition(line: 0, column: 1))
    # Kept past the end of the line as in Vim; readers clamp.
    doAssert buf.namedMarks['c'] == some(BufferPosition(line: 0, column: 4))
    doAssert buf.namedMarks['d'] == some(BufferPosition(line: 1, column: 1))
    doAssert buf.undo().isOk
    doAssert buf.namedMarks['a'] == some(BufferPosition(line: 1, column: 2))
    doAssert buf.namedMarks['c'] == some(BufferPosition(line: 2, column: 3))

    let single = newTextBuffer("one\ntwo")
    single.namedMarks['a'] = some(BufferPosition(line: 1, column: 1))
    doAssert single.deleteRange(
      BufferPosition(line: 0, column: 2), BufferPosition(line: 0, column: 3)
    ).isOk
    doAssert single.getLine(0) == "ontwo"
    doAssert single.namedMarks['a'] == some(BufferPosition(line: 0, column: 3))

  block joinInTransactionKeepsColumn:
    # A join that a later edit in the same transaction undoes must not leave
    # the mark clamped to the shorter line in between.
    let buf = newTextBuffer("abcdefgh\nxyz")
    buf.namedMarks['a'] = some(BufferPosition(line: 0, column: 6))
    doAssert buf.beginTransaction("change").isOk
    doAssert buf.deleteRange(
      BufferPosition(line: 0, column: 2), BufferPosition(line: 1, column: 0)
    ).isOk
    doAssert buf.getLine(0) == "abyz"
    doAssert buf.insertText(BufferPosition(line: 0, column: 2), "cdefgh\nx").isOk
    doAssert buf.commitTransaction().isOk
    doAssert buf.getLine(0) == "abcdefgh"
    doAssert buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 6))

  block openLineBelowKeepsMarks:
    let buf = newTextBuffer("abc\nd")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)
    discard press(handler, buf, state, "ma")
    doAssert press(handler, buf, state, "o").kind == nmrHandled
    doAssert buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 2))

  block joinPreservesMarks:
    let buf = newTextBuffer("one  \n  two")
    buf.namedMarks['a'] = some(BufferPosition(line: 0, column: 1))
    buf.namedMarks['b'] = some(BufferPosition(line: 1, column: 3))
    doAssert buf.joinLines(0).isOk
    doAssert buf.getLine(0) == "one two"
    doAssert buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 1))
    doAssert buf.namedMarks['b'] == some(BufferPosition(line: 0, column: 5))
    doAssert buf.undo().isOk
    doAssert buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 1))
    doAssert buf.namedMarks['b'] == some(BufferPosition(line: 1, column: 3))
    doAssert buf.redo().isOk
    doAssert buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 1))
    doAssert buf.namedMarks['b'] == some(BufferPosition(line: 0, column: 5))

  block joinKeepsMarkPastLineEnd:
    # A join leaves a mark past the end of its line; Vim's J then keeps the
    # column of a mark on the first line.
    let buf = newTextBuffer("abcdefgh\nxy\nqwertyuiop")
    buf.namedMarks['a'] = some(BufferPosition(line: 0, column: 6))
    doAssert buf.deleteRange(
      BufferPosition(line: 0, column: 2), BufferPosition(line: 1, column: 1)
    ).isOk
    doAssert buf.getLine(0) == "ab"
    doAssert buf.joinLines(0).isOk
    doAssert buf.getLine(0) == "ab qwertyuiop"
    doAssert buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 6))

    # Unlike Vim, J trims trailing blanks; a mark in them goes to the join.
    let trimmed = newTextBuffer("one   \ntwo")
    trimmed.namedMarks['a'] = some(BufferPosition(line: 0, column: 5))
    doAssert trimmed.joinLines(0).isOk
    doAssert trimmed.getLine(0) == "one two"
    doAssert trimmed.namedMarks['a'] == some(BufferPosition(line: 0, column: 4))

    # Past the end of a line with trailing blanks: on the text Vim's J, which
    # keeps them, puts at that column.
    let pastTrimmed = newTextBuffer("ab   \nxyz")
    pastTrimmed.namedMarks['a'] = some(BufferPosition(line: 0, column: 5))
    pastTrimmed.namedMarks['b'] = some(BufferPosition(line: 0, column: 6))
    doAssert pastTrimmed.joinLines(0).isOk
    doAssert pastTrimmed.getLine(0) == "ab xyz"
    doAssert pastTrimmed.namedMarks['a'] == some(BufferPosition(line: 0, column: 3))
    doAssert pastTrimmed.namedMarks['b'] == some(BufferPosition(line: 0, column: 4))

  block sameLine:
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "one\ntwo").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    discard press(handler, buf, state, "ma")
    doAssert press(handler, buf, state, "d'a").kind == nmrHandled
    doAssert buf.getLine(0) == "two"

  block bufferLocal:
    let first = newTextBuffer()
    let second = newTextBuffer()
    let handler = createTestHandler(first)
    let state = createTestState()
    discard press(handler, first, state, "ma")
    doAssert press(handler, second, state, "'a").kind == nmrError

  for backend in [GapBuffer, SqrtDecomp, PieceTable]:
    block undoMarkDeletion:
      let buf = newTextBuffer(backend = backend)
      doAssert buf.insertText(BufferPosition(), "one\ntwo\nthree").isOk
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.cursor.line = 1
      discard press(handler, buf, state, "ma")
      state.cursor.line = 0
      doAssert press(handler, buf, state, "d'a").kind == nmrHandled
      doAssert buf.undo().isOk
      doAssert buf.namedMarks['a'] == some(BufferPosition(line: 1))
      doAssert buf.redo().isOk
      doAssert buf.namedMarks['a'].isNone

    block undoPreservesMarkSetAfterEdit:
      let buf = newTextBuffer(backend = backend)
      doAssert buf.insertText(BufferPosition(), "one\ntwo\nthree").isOk
      doAssert buf.insertText(BufferPosition(), "x").isOk
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.cursor = BufferPosition(line: 2, column: 2)
      discard press(handler, buf, state, "mz")
      doAssert buf.undo().isOk
      doAssert buf.namedMarks['z'] == some(BufferPosition(line: 2, column: 2))

    block redoPreservesMarkSetAfterUndo:
      let buf = newTextBuffer(backend = backend)
      doAssert buf.insertText(BufferPosition(), "one\ntwo\nthree").isOk
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.cursor = BufferPosition(line: 2, column: 1)
      discard press(handler, buf, state, "ma")
      doAssert buf.deleteChar(BufferPosition()).isOk
      doAssert buf.undo().isOk
      state.cursor = BufferPosition(line: 1, column: 1)
      discard press(handler, buf, state, "mb")
      doAssert buf.redo().isOk
      doAssert buf.namedMarks['a'] == some(BufferPosition(line: 2, column: 1))
      doAssert buf.namedMarks['b'] == some(BufferPosition(line: 1, column: 1))

  block yankAndRepeat:
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "one\ntwo\nthree").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor.line = 2
    discard press(handler, buf, state, "ma")
    state.cursor.line = 0
    doAssert press(handler, buf, state, "y'a").kind == nmrHandled
    doAssert buf.len == 3
    doAssert press(handler, buf, state, "gu'a").kind == nmrHandled
    doAssert buf.replaceLine(1, "TWO").isOk
    state.cursor.line = 1
    doAssert press(handler, buf, state, ".").kind == nmrHandled
    doAssert buf.getLine(1) == "two"

  block splitLine:
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "abcdef").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor.column = 4
    discard press(handler, buf, state, "ma")
    doAssert buf.insertText(BufferPosition(column: 2), "\nxx").isOk
    # As in Vim, the mark stays on its line.
    doAssert buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 4))

  block readOnly:
    let buf = newTextBuffer()
    doAssert buf.insertText(BufferPosition(), "one\ntwo").isOk
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor.line = 1
    discard press(handler, buf, state, "ma")
    state.cursor.line = 0
    buf.readOnly = true
    let refused = press(handler, buf, state, "d'a")
    doAssert refused.kind == nmrError and refused.errorMessage == "Buffer is read-only"
    doAssert state.pendingInput.pendingOperator.isNone
    doAssert buf.len == 2
