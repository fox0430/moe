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

## The mappings of one listing shown in Normal mode, ahead of Normal's, as Vim's
## `<buffer>` ones.

import std/[unittest, options, tables]

import
  ../src/moepkg/[
    buffer, config, config_loader, editor, editor_init, handler, key_bindings,
    key_router, macro_recording, modes, pending_input, types,
  ]
import ../src/moepkg/command_handlers/[handler_result, result_processor]

proc press(e: Editor, keys: string) =
  for key in parseKeyString(keys):
    discard e.handleKeyCombo(key)

proc editorOnText(): Editor =
  let config = newEditorConfig()
  config.clipboard.enable = false
  result = newEditor(config, newValidationResult())
  discard result.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "one two")
  result.cursor = BufferPosition(line: 0, column: 0)

proc openHelp(e: Editor) =
  ## The help listing in Normal mode.
  discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
  e.setMode(EditorMode.Normal)
  require e.activeWindow.showsListing

proc showsHelp(e: Editor): bool =
  e.activeWindow.modeState.kind == mskHelp

template map(e: Editor, lhs, command: string, listing = mskNone) =
  ## A template, as a failed `check` in a proc does not fail the test.
  check e.keyRouter.registry.addRuntimeMapping(
    EditorMode.Normal, lhs, command, view = listing
  ) == ""

template mapKeys(e: Editor, lhs, keys: string, noremap: bool, listing = mskNone) =
  ## `q` alone would name the `:` command.
  check e.keyRouter.registry.addRuntimeMapping(
    EditorMode.Normal, lhs, keys, noremap, asKeys = true, view = listing
  ) == ""

suite "Keys of a listing in Normal mode":
  setup:
    let e = editorOnText()
    e.openHelp()

  test "a built-in key hides the Normal mode one, and the others are Normal's":
    e.press("j j")
    check e.cursor.line == 2
    e.press("q")
    check not e.showsHelp
    check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "a count before it does not reach Normal's key":
    e.press("3 q")
    check not e.showsHelp
    check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "a 0 in a count is not mapped":
    e.map("0", "viewer-quit", mskHelp)
    e.press("1 0 j")
    check e.showsHelp
    check e.cursor.line == 10
    e.press("0")
    check not e.showsHelp

  test "a 0 in a count is not mapped by Normal mode either":
    e.mapKeys("0", "j", noremap = true)
    e.press("1 0 j")
    check e.cursor.line == 10
    e.press("0")
    check e.cursor.line == 11

  test "it wins over a mapping of Normal mode":
    e.mapKeys("q", "j", noremap = true)
    e.press("q")
    check not e.showsHelp

  test "the user's mapping wins over it, until cleared":
    e.map("q", "move-down", mskHelp)
    e.press("3 q")
    check e.showsHelp
    check e.cursor.line == 3
    e.keyRouter.registry.clearViewMappings()
    e.press("q")
    check not e.showsHelp

  test "a listing's own noremap mapping reaches it":
    e.mapKeys("x", "q", noremap = true, listing = mskHelp)
    e.press("x")
    check not e.showsHelp

  test "a listing's own mapping to itself does not recur":
    e.mapKeys("q", "q j", noremap = false, listing = mskHelp)
    e.press("q")
    check not e.showsHelp

  test "a noremap mapping of Normal mode does not reach it":
    e.mapKeys("x", "q", noremap = true)
    e.press("x")
    check e.showsHelp
    # Normal's `q` waits for its register.
    e.press("Escape")

  test "a remap mapping of Normal mode reaches it":
    e.mapKeys("x", "q", noremap = false)
    e.press("x")
    check not e.showsHelp

  test "an operator takes Normal's motion":
    e.map("l", "viewer-quit", mskHelp)
    e.press("y l")
    check e.showsHelp
    check e.state.pendingInput.pendingOperator.isNone
    e.press("l")
    check not e.showsHelp

  test "the key after f is not mapped":
    e.press("f q")
    check e.showsHelp

  test "a command that takes a key waits for it":
    e.map("x", "mark-set", mskHelp)
    e.press("j x a g g")
    check e.cursor.line == 0
    e.press("' a")
    check e.cursor.line == 1

  test "a longer mapping holds the built-in key until the timeout":
    e.map("q j", "move-down", mskHelp)
    e.press("q")
    check e.showsHelp
    check e.keyMappingTimeoutMs > 0
    check e.handleKeyMappingTimeout()
    check not e.showsHelp

  test "a longer command mapping of Normal mode holds the built-in key":
    e.map("q q", "move-down")
    e.press("q")
    check e.showsHelp
    e.press("q")
    check e.showsHelp
    check e.cursor.line == 1
    e.press("2 q q")
    check e.cursor.line == 3
    e.press("q")
    check e.handleKeyMappingTimeout()
    check not e.showsHelp

  test "a mapping for a listing in another mode is an error":
    let registry = e.keyRouter.registry
    check registry.addRuntimeMapping(
      EditorMode.Visual, "x", "viewer-quit", view = mskHelp
    ) != ""
    check registry.addRuntimeMapping(
      EditorMode.Visual, "x", "j", asKeys = true, view = mskHelp
    ) != ""
    check registry.viewMappings[mskHelp].len == 0

  test "a config reload clears the listings' mappings":
    e.map("q", "move-down", mskHelp)
    var vr = newValidationResult()
    e.keyRouter.registry.reapplyKeyMappings(KeyMappingConfig(), vr)
    e.press("q")
    check not e.showsHelp

  test "Visual mode has Normal's keys only":
    e.map("l", "viewer-quit", mskHelp)
    e.press("v l")
    check e.showsHelp
    check e.state.mode == EditorMode.Visual

  test "a mapping of Ctrl-C is a key, not an interrupt":
    e.map("C-c", "viewer-quit", mskHelp)
    check e.keyRouter.startsMapping(EditorMode.Normal, CtrlC, mskHelp)
    check not e.keyRouter.startsMapping(EditorMode.Normal, CtrlC)
    e.press("C-c")
    check not e.showsHelp

suite "Keys of a listing while recording":
  setup:
    let e = editorOnText()
    e.press("q a")
    e.openHelp()

  test "q ends the recording, and closes the listing once it has":
    e.press("q")
    check e.showsHelp
    check not e.state.pendingInput.macroState.isRecording
    e.press("q")
    check not e.showsHelp

  test "another key that closes it leaves the recording on":
    e.map("x", "viewer-quit", mskHelp)
    e.press("x")
    check not e.showsHelp
    check e.state.pendingInput.macroState.isRecording

  test "q mapped to other keys closes the listing, as it cannot end the recording":
    e.mapKeys("q", "j", noremap = true)
    e.press("q")
    check not e.showsHelp
    check e.state.pendingInput.macroState.isRecording

  test "a listing's own noremap mapping reaches its q and leaves the recording on":
    e.mapKeys("x", "q", noremap = true, listing = mskHelp)
    e.press("x")
    check not e.showsHelp
    check e.state.pendingInput.macroState.isRecording

  test "q that starts a longer command mapping closes it at the timeout":
    e.map("q q", "move-down")
    e.press("q")
    check e.handleKeyMappingTimeout()
    check not e.showsHelp
    check e.state.pendingInput.macroState.isRecording

  test "a register's q closes the listing and leaves the recording on":
    e.state.pendingInput.macroState.registers['b'] = @["j", "q"]
    e.press("@ b")
    check not e.showsHelp
    check e.state.pendingInput.macroState.isRecording

suite "viewer-quit":
  test "it fails in a window with no viewer":
    let e = editorOnText()
    e.map("x", "viewer-quit")
    e.press("x")
    check e.state.statusMessage == "Not in a viewer"
    check e.windowManager.windows.len == 1

  test "it closes a viewer that is a mode of its own":
    let e = editorOnText()
    check e.keyRouter.registry.addRuntimeMapping(EditorMode.Filer, "x", "viewer-quit") ==
      ""
    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer)
    require e.state.mode == EditorMode.Filer
    e.press("x")
    check e.state.mode == EditorMode.Normal
    check not e.activeWindow.showsListing

  test "a listing's keys do nothing in a file's window":
    let e = editorOnText()
    e.map("l", "viewer-quit", mskHelp)
    e.press("l")
    check e.cursor.column == 1
