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

import std/[algorithm, unittest, options, sequtils, tables]

import pkg/parsetoml

import
  ../src/moepkg/[
    buffer, config, config_loader, editor, editor_display, editor_init, editor_redraw,
    handler, help_viewer, key_bindings, key_router, registers, status_line,
    macro_recording, message_log, modes, pending_input, types,
  ]
import ../src/moepkg/command_handlers/[handler_result, result_processor]
import ../src/moepkg/config_loader/keymapping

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
  discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
  require e.activeWindow.showsListing
  require e.state.mode == EditorMode.Normal

proc showsHelp(e: Editor): bool =
  e.activeWindow.modeState.kind == mskHelp

proc showsLog(e: Editor): bool =
  e.activeWindow.modeState.kind == mskLogViewer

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

suite "The help in Normal mode":
  setup:
    let e = editorOnText()
    e.openHelp()

  test "} and { go by section, with a count, to the first column":
    let
      help = e.activeWindow.modeState.help
      second = help.nextSection(0, 1)
      third = help.nextSection(0, 2)
    e.press("l l }")
    check e.cursor == BufferPosition(line: second, column: 0)
    e.press("}")
    check e.cursor.line == third
    e.press("2 {")
    check e.cursor.line == 0
    e.press("{")
    check e.cursor.line == 0
    e.press("G }")
    check e.cursor.line == e.activeBuffer.len - 1

  test "} and { with no section left fail and stop a register":
    let last = e.activeWindow.modeState.help.nextSection(0, int.high)
    e.state.pendingInput.macroState.registers['a'] = @["}", "j"]
    e.state.pendingInput.macroState.registers['b'] = @["{", "j"]
    e.press("{")
    check e.state.statusMessage == "No previous section"
    e.press("@ b")
    check e.cursor.line == 0
    e.cursor = BufferPosition(line: last, column: 0)
    e.press("}")
    check e.state.statusMessage == "No next section"
    e.press("@ a")
    check e.cursor.line == last

  test "a section move is a jump":
    e.press("j } C-o")
    check e.cursor.line == 1
    check e.showsHelp

  test "in Visual mode and after an operator } is the paragraph's":
    e.press("v }")
    check e.state.mode == EditorMode.Visual
    check e.cursor.line == 1
    e.press("Escape g g y }")
    check e.showsHelp
    check e.cursor.line == 0

  test "Normal's keys move, select and yank":
    e.press("w")
    check e.cursor.column > 0
    e.press("G")
    check e.cursor.line == e.activeBuffer.len - 1
    e.press("g g V j y")
    check e.showsHelp
    check e.state.mode == EditorMode.Normal
    check e.state.registers.getNoNamedRegister().getLines.len == 2

  test "nothing changes the text":
    let before = e.activeBuffer.contentVersion
    for keys in ["d d", "x", "i", "R", "p", "u", "o", "J", "> >", "r x", "~", "."]:
      checkpoint keys
      e.press(keys)
      check e.state.mode == EditorMode.Normal
      check e.activeBuffer.contentVersion == before
    check e.showsHelp

  test "a search moves the cursor, and n goes on":
    e.press("/")
    for c in "mode":
      discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: $c))
    e.press("Enter")
    let first = e.cursor
    check first.line > 0
    e.press("n")
    check e.cursor != first
    check e.showsHelp
    e.press("Escape")
    check not e.state.input.search.hlsearchTempDisabled
    e.press("Escape")
    check e.state.input.search.hlsearchTempDisabled
    check e.showsHelp

  test "the status line names it HELP, and Visual mode in it VISUAL":
    check e.statusModeLabel == "HELP"
    e.press("v")
    check e.statusModeLabel == "VISUAL"
    e.press("Escape")
    check e.statusModeLabel == "HELP"
    check e.activeWindow.windowName == "[HELP]"

  test "a frame of it is not that of a file in Normal mode":
    let key = e.frameKey
    e.press("q")
    check e.frameKey.windows.len < key.windows.len
    check key.windows.anyIt(it.view == mskHelp.ord)

  test "the section commands fail outside it":
    e.press("q")
    e.map("x", "help-section-next")
    e.press("x")
    check e.state.statusMessage == "Not in the help"

suite "The log viewer in Normal mode":
  setup:
    clearMessageLog()
    for i in 0 .. 3:
      addMessageLog("entry " & $i & " of the log")
    let e = editorOnText()
    let first = e.activeBuffer
    discard e.processResult(HandlerResult(kind: hrEnterLogViewer), first)
    require e.showsLog
    require e.state.mode == EditorMode.Normal

  test "Normal's keys move with a count, select and yank":
    e.press("2 j w")
    check e.cursor.line == 2
    check e.cursor.column > 0
    e.press("0 V k y")
    check e.showsLog
    check e.state.mode == EditorMode.Normal
    check e.state.registers.getNoNamedRegister().getLines.len == 2

  test "nothing changes the text":
    let before = e.activeBuffer.contentVersion
    for keys in ["d d", "x", "i", "R", "p", "u", "o", "J"]:
      checkpoint keys
      e.press(keys)
      check e.state.mode == EditorMode.Normal
      check e.activeBuffer.contentVersion == before
    check e.showsLog

  test "Ctrl-n, Ctrl-p and Ctrl-h move as j, k and Backspace":
    e.press("C-n C-n")
    check e.cursor.line == 2
    e.press("C-p")
    check e.cursor == BufferPosition(line: 1, column: 0)
    e.press("C-h")
    check e.cursor == BufferPosition(line: 0, column: e.activeBuffer.getLineLen(0) - 1)

  test "r reads the log again in the same buffer, the cursor kept":
    let
      listing = e.activeBuffer
      lines = listing.len
    e.press("2 j")
    addMessageLog("one more")
    e.press("r")
    check e.state.statusMessage == "Log refreshed"
    check e.activeBuffer == listing
    check listing.len == lines + 1
    check e.cursor.line == 2

  test "r on a log grown shorter leaves the cursor on a character of it":
    e.press("G $")
    clearMessageLog()
    addMessageLog("x")
    e.press("r")
    check e.cursor.line == e.activeBuffer.len - 1
    check e.cursor.column < e.activeBuffer.getLineLen(e.cursor.line)

  test "r is Visual mode's and an operator's own":
    let shown = e.activeBuffer.len
    addMessageLog("one more")
    e.press("v r x")
    check e.activeBuffer.len == shown
    check e.showsLog

  test "q closes it, to the file":
    e.press("q")
    check not e.showsLog
    check e.activeBuffer == first

  test "the status line names it LOG, and Visual mode in it VISUAL":
    check e.statusModeLabel == "LOG"
    e.press("v")
    check e.statusModeLabel == "VISUAL"
    e.press("Escape")
    check e.statusModeLabel == "LOG"

  test "log-refresh fails outside it":
    e.press("q")
    e.map("x", "log-refresh")
    let beeps = e.state.beepCount
    e.press("x")
    check e.state.statusMessage == "Not in the log viewer"
    check e.state.beepCount > beeps
    check first.getLine(0) == "one two"

suite "[KeyMapping.Help]":
  proc editorWith(toml: string): Editor =
    var vr = newValidationResult()
    let config = newEditorConfig()
    config.clipboard.enable = false
    loadKeyMappingConfig(parseString(toml).getTable(), config.keyMapping, vr)
    doAssert not vr.hasErrors
    result = newEditor(config, vr)
    doAssert not vr.hasErrors
    discard
      result.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "one two")
    result.cursor = BufferPosition(line: 0, column: 0)

  test "it maps keys in the help only, to its built-in ones too":
    let e = editorWith(
      "[Help]\n\"C-c\" = \"q\"\nx = \"help-section-next\"\nz = { keys = \"j\" }\n"
    )
    e.press("x")
    check e.activeBuffer.getLine(0) == "ne two"
    e.openHelp()
    e.press("x")
    check e.cursor.line == e.activeWindow.modeState.help.nextSection(0, 1)
    let line = e.cursor.line
    e.press("z")
    check e.cursor.line == line + 1

  test "a mapping of All does not hide a built-in key of it":
    let e = editorWith("[All]\nq = { keys = \"j\" }\nx = { keys = \"j\" }\n")
    e.openHelp()
    e.press("x")
    check e.cursor.line == 1
    e.press("q")
    check not e.showsHelp

  test "a refused one is reported under its section":
    var vr = newValidationResult()
    let
      config = newEditorConfig()
      registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    config.keyMapping.perView[mskHelp]["x"] =
      KeyMappingEntry(rhs: "no-such-command", rhsForm: rfCommand, noremap: true)
    registry.applyKeyMappings(config.keyMapping, vr)
    check vr.errors.len == 1
    check vr.errors[0].name == "Help.x"
    check registry.viewMappings[mskHelp].len == 0

  test "that of the log viewer is its own":
    let e = editorWith("[LogViewer]\nx = \"viewer-quit\"\n")
    e.openHelp()
    e.press("x")
    check e.showsHelp
    e.press("q")
    discard e.processResult(HandlerResult(kind: hrEnterLogViewer), e.activeBuffer)
    require e.showsLog
    e.press("x")
    check not e.showsLog

  test "mode_switch logviewer goes to the log already shown":
    let e = editorWith("[Normal]\n\"C-g\" = \"mode_switch logviewer\"\n")
    e.press("C-g")
    require e.showsLog
    let shown = e.windowManager.windows.len
    e.press("C-g")
    check e.showsLog
    check e.windowManager.windows.len == shown

  test "mode_switch to a listing opens it, from the other modes too":
    for (mode, view) in product(
      @[@["Normal", "Insert", "Replace", "Visual"], @["help", "logviewer"]]
    )
        .mapIt((it[0], it[1])):
      checkpoint mode & " " & view
      let e = editorWith("[" & mode & "]\n\"C-g\" = \"mode_switch " & view & "\"\n")
      # It does not go through the `:help` name, which can be redefined.
      e.commandLineParser.aliases.del "help"
      e.commandLineParser.aliases.del "log"
      let file = e.activeBuffer
      if mode == "Insert":
        e.press("3 i x")
      elif mode == "Replace":
        e.press("R x")
      elif mode == "Visual":
        e.press("v")
      e.press("C-g")
      check (if view == "help": e.showsHelp else: e.showsLog)
      check e.state.mode == EditorMode.Normal
      check not file.inTransaction
      e.press("q")
      check e.activeBuffer == file
      check e.state.mode == EditorMode.Normal
      check file.getLine(0) == (
        case mode
        of "Insert": "xone two"
        of "Replace": "xne two"
        else: "one two"
      )
