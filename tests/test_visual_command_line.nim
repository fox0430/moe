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

## Tests for `:` and `!` in Visual mode, which open the command line on the
## selected lines.

import std/[options, strutils, unittest]

import pkg/chronos

import visual_test_helper
from vim_like_test_helper import keysOf, lines

import
  ../src/moepkg/[
    buffer, config, editor, key_bindings, keybind_config, modes, registers, types,
    unicode_utils,
  ]
import ../src/moepkg/handler {.all.}

const TenLines =
  "  one line\n  two line\n  three line\n  four line\n  five line\n  six line\n" &
  "  seven line\n  eight line\n  nine line\n  ten line"

proc newTestEditor(content = TenLines): Editor =
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  result = newEditor(config)
  let buf = newTextBuffer(content)
  buf.markSaved()
  result.addBuffer(buf)
  result.activeWindow.setTab(buf)
  result.activeWindow.viewport =
    ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
  result.motionController.viewportManager.viewport = result.viewport
  result.motionController.bindToWindow(result.activeWindow)
  result.state.mode = EditorMode.Normal
  result.state.registers = initRegisters()
  result.state.input.commandState.history = @[]

proc press(e: Editor, spec: string) =
  for key in keysOf(spec):
    discard e.handleKeyCombo(key)

proc at(line, column: int): BufferPosition =
  BufferPosition(line: line, column: column)

proc settle(e: Editor): Future[void] {.async.} =
  ## Let the filter Enter queued land.
  let version = e.activeBuffer.contentVersion
  await e.handlePendingAsyncOperations(FrontendHooks())
  for _ in 0 ..< 200:
    if e.activeBuffer.contentVersion != version:
      break
    await sleepAsync(25.milliseconds)

template checkPrompt(e: Editor, typed: string, pos: BufferPosition) =
  check e.state.isCommandOverlay
  check e.state.input.line.text == typed
  check e.state.input.line.cursor == typed.charLen
  check e.state.mode == EditorMode.Normal
  check e.state.cursor == pos

suite "Visual : and ! - the line and the cursor, as in Vim":
  const Cases = [
    ("2G5|Vjj", at(1, 0)), # A linewise selection made downwards: the first column
    ("4G7|Vkk", at(1, 6)), # Upwards: where the cursor is
    ("4GVkk$", at(1, 9)), # On the last character, not past it
    ("2G5|vjj", at(1, 4)), # A charwise one: its start
    ("4G7|vkkh", at(1, 5)),
    ("2G3|<C-v>jjll", at(1, 2)), # A block: its top left
    ("4G5|<C-v>kkhh", at(1, 2)),
    ("2G5|<C-v>jjhh", at(1, 2)),
  ]

  for (keys, pos) in Cases:
    test ":" & " after " & keys:
      let e = newTestEditor()
      e.press(keys & ":")
      e.checkPrompt("'<,'>", pos)

    test "!" & " after " & keys:
      let e = newTestEditor()
      e.press(keys & "!")
      e.checkPrompt("'<,'>!", pos)

  test "A count is dropped":
    for (key, line) in {":": "'<,'>", "!": "'<,'>!"}:
      let e = newTestEditor()
      e.press("2GVj3" & key)
      e.checkPrompt(line, at(1, 0))

  test "Normal : starts empty":
    let e = newTestEditor()
    e.press("2GVj<Esc>:")
    e.checkPrompt("", at(2, 2))

  test "A key mapped to switch-to-command does the same":
    let e = newTestEditor()
    check e.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Visual, "x", "switch-to-command"
    ).len == 0
    e.press("2Gvjx")
    e.checkPrompt("'<,'>", at(1, 2))

  test "visual-filter bound in Normal says it needs a selection":
    let e = newTestEditor()
    check e.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Normal, "!", "visual-filter"
    ).len == 0
    e.press("2G!")
    check not e.state.isCommandOverlay
    check e.state.mode == EditorMode.Normal
    check e.state.statusMessage == "visual-filter needs a Visual selection"

suite "Visual : and ! - what runs":
  test "! sorts the selected lines":
    for keys in ["2GVjj!", "4GVkk!", "2Gvjj!", "2G<C-v>jj!"]:
      let e = newTestEditor("z\nc\nb\na\ny")
      e.press(keys & "sort<Enter>")
      check not e.state.hasOverlay
      waitFor e.settle()
      check e.lines == @["z", "a", "b", "c", "y"]
      check e.state.input.commandState.history == @["'<,'>!sort"]

  test "gv selects the same lines after a filter that keeps their number":
    let e = newTestEditor("z\nc\nb\na\ny")
    e.press("2GVjj!sort<Enter>")
    waitFor e.settle()
    e.press("gv")
    check e.state.mode == EditorMode.VisualLine
    check e.state.visualSelection.start.line == 1
    check e.state.visualSelection.current.line == 3

  test ": runs a delete and a substitute on the lines, and keeps the line typed":
    let e = newTestEditor("a\na\na\na")
    e.press("2GVj:s/a/b/<Enter>")
    check e.lines == @["a", "b", "b", "a"]
    check e.state.input.commandState.history == @["'<,'>s/a/b/"]
    e.press("2GVj:d<Enter>")
    check e.lines == @["a", "a"]

  test ":'<,'> alone goes to the last line selected":
    let e = newTestEditor()
    e.press("4GVkk:<Enter>")
    check e.state.cursor.line == 3

  test "An unset or unknown mark says so":
    for (cmd, message) in {
      ":'<,'>d": "Mark not set: <",
      ":'cd": "Mark not set: c",
      ":'A": "E78: Unknown mark: A",
    }:
      let e = newTestEditor()
      e.press(cmd & "<Enter>")
      check message in e.state.statusMessage
      check e.lines.len == 10

  test "Escape leaves the cursor, and gv selects the lines again":
    for (keys, start, current) in [("2GVjj:", 1, 3), ("4GVkk:", 3, 1)]:
      let e = newTestEditor()
      e.press(keys & "<Esc>")
      check not e.state.hasOverlay
      check e.state.mode == EditorMode.Normal
      check e.state.cursor.line == 1
      check e.state.input.commandState.history.len == 0
      e.press("gv")
      check e.state.visualSelection.start.line == start
      check e.state.visualSelection.current.line == current

  test "A read-only buffer opens it and refuses when it runs":
    for (keys, rest) in {":": "d", "!": "sort"}:
      let e = newTestEditor()
      e.activeBuffer.readOnly = true
      e.press("2GVj" & keys)
      check e.state.isCommandOverlay
      e.press(rest & "<Enter>")
      check "read-only" in e.state.statusMessage
      check e.lines.len == 10

  test "A substitute preview keeps to the lines":
    let e = newTestEditor("a\na\na\na")
    e.press("2GVj:s/a/b/")
    check e.lines == @["a", "b", "b", "a"]
    e.press("<Esc>")
    check e.lines == @["a", "a", "a", "a"]

  test "A mapping's keys go through Visual :, as in Vim":
    let e = newTestEditor("a\nb\nc\nd")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Visual, "x", ": d Enter").len ==
      0
    e.press("2Gvjx")
    check e.lines == @["a", "d"]
    # A mapping typed the whole line, so it is no history.
    check e.state.input.commandState.history.len == 0
    let cleared = newTestEditor("a\nb\nc\nd")
    check cleared.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Visual, "X", ": C-u d Enter"
    ).len == 0
    cleared.press("2GvjX")
    check cleared.lines == @["a", "c", "d"]

  test "Ctrl-o in Insert resumes Insert after the line":
    let e = newTestEditor("a\nb\nc\nd")
    e.press("i<C-o>V:d<Enter>")
    check e.lines == @["b", "c", "d"]
    check e.state.mode == EditorMode.Insert
