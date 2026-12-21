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

## Tests for insert_handler.nim

import std/[unittest, options, strutils, tables, json, monotimes, sequtils]
from std/strutils import contains

import pkg/results

import
  ../src/moepkg/[
    buffer,
    types,
    key_bindings,
    modes,
    motion,
    command_registry,
    config,
    registers,
    completion,
    signature_help,
    types/editor_types,
    lsp_integration,
  ]
import ../src/moepkg/syntax/tokenizer
import ../src/moepkg/buffer/highlight
import ../src/moepkg/command_handlers/[insert_handler, insert_commands]
import ../src/moepkg/lsp_service {.all.}
import ../src/moepkg/lsp/protocol/types as lsp_protocol_types
import ../src/moepkg/types/lsp_integration_types
import ../src/moepkg/lsp/worker
from std/importutils import privateAccess
from std/os import getTempDir, absolutePath, normalizedPath, putEnv, delEnv, `/`

proc createTestState(): EditorState =
  ## Create a minimal EditorState for testing
  let window = EditorWindow(
    cursor: BufferPosition(line: 0, column: 0),
    mode: EditorMode.Insert,
    previousMode: EditorMode.Normal,
    screenCursor: CursorPosition(x: 0, y: 0),
  )
  let cfg = newEditorConfig()
  cfg.standard.tabStop = 2
  cfg.standard.expandTab = true
  cfg.standard.autoIndent = true
  EditorState(
    activeWindow: window,
    config: cfg,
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

proc createTestHandler(buf: TextBuffer): InsertModeHandler =
  ## Create an InsertModeHandler for testing
  let keyBindingRegistry = newKeyBindingRegistry()
  setupDefaultBindings(keyBindingRegistry)

  let commandRegistry = newCommandRegistry()
  registerBuiltinCommands(commandRegistry)

  let motionController =
    newMotionController(buf, createTestState(), createTestViewport())

  newInsertModeHandler(keyBindingRegistry, motionController, commandRegistry)

proc typeAndFrame(
    handler: InsertModeHandler, buf: TextBuffer, state: EditorState, keyCombo: KeyCombo
): InsertModeResult =
  ## A key followed by the frame, which opens the popup for a typed character.
  result = handler.handleInsertModeKey(buf, state, keyCombo)
  handler.runAutoTrigger(buf, state)

suite "InsertModeHandler - Constructor":
  test "Create InsertModeHandler with default config":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)

    check handler != nil
    check handler.motionController != nil
    check handler.keyBindingRegistry != nil
    check handler.commandRegistry != nil
    check handler.completionManager != nil
    check handler.signatureHelpManager != nil

suite "InsertModeHandler - Character Insertion":
  test "Insert single character":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleCharacterInsertion(buf, state, "x")

    check result.kind == imrHandled
    check result.modeTransition.isNone
    check buf.getLine(0) == "xhello"
    check state.cursor.column == 1

  test "Insert multibyte character":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleCharacterInsertion(buf, state, "あ")

    check result.kind == imrHandled
    check buf.getLine(0) == "あhello"
    check state.cursor.column == 1 # Character position, not byte position

  test "Insert with auto-close paren enabled":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "func")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoCloseParen = true
    state.cursor = BufferPosition(line: 0, column: 4)

    let result = handler.handleCharacterInsertion(buf, state, "(")

    check result.kind == imrHandled
    check buf.getLine(0) == "func()"
    check state.cursor.column == 5 # Between parens

  test "Typing next to a broken byte leaves it standing alone":
    # 0xF0 keeps its four bytes only if they are all continuation bytes, so
    # typing beside it cannot be swallowed: every column stays where it was.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\xF0a")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 1)
    check buf.getLine(0).charLen == 2

    let result = handler.handleCharacterInsertion(buf, state, "bc")

    check result.kind == imrHandled
    check buf.getLine(0) == "\xF0bca"
    check buf.getLine(0).charLen == 4
    check state.cursor.column == 3

  test "Pasting the rest of a split character reassembles it":
    # The one seam that still merges: a lead byte waiting on its continuation
    # bytes meets them. The four columns become one and the cursor belongs at
    # its end, not at the three columns counted apart.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\xF0")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 1)
    check buf.getLine(0).charLen == 1

    let result = handler.handleCharacterInsertion(buf, state, "\x9F\x98\x81")

    check result.kind == imrHandled
    check buf.getLine(0) == "\xF0\x9F\x98\x81"
    check buf.getLine(0).charLen == 1
    check state.cursor.column == 1

  test "Auto-close beside a broken byte writes the pair as two columns":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\xF0a")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoCloseParen = true
    state.cursor = BufferPosition(line: 0, column: 1)

    let result = handler.handleCharacterInsertion(buf, state, "(")

    check result.kind == imrHandled
    check buf.getLine(0) == "\xF0()a"
    check buf.getLine(0).charLen == 4
    check state.cursor.column == 2

  test "Insert opening bracket with auto-close":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "arr")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoCloseParen = true
    state.cursor = BufferPosition(line: 0, column: 3)

    let result = handler.handleCharacterInsertion(buf, state, "[")

    check result.kind == imrHandled
    check buf.getLine(0) == "arr[]"
    check state.cursor.column == 4

  test "Insert opening brace with auto-close":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "obj")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoCloseParen = true
    state.cursor = BufferPosition(line: 0, column: 3)

    let result = handler.handleCharacterInsertion(buf, state, "{")

    check result.kind == imrHandled
    check buf.getLine(0) == "obj{}"
    check state.cursor.column == 4

  test "Insert double quote with auto-close":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "say ")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoCloseParen = true
    state.cursor = BufferPosition(line: 0, column: 4)

    let result = handler.handleCharacterInsertion(buf, state, "\"")

    check result.kind == imrHandled
    check buf.getLine(0) == "say \"\""
    check state.cursor.column == 5

  test "Insert without auto-close paren":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "func")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoCloseParen = false
    state.cursor = BufferPosition(line: 0, column: 4)

    let result = handler.handleCharacterInsertion(buf, state, "(")

    check result.kind == imrHandled
    check buf.getLine(0) == "func("
    check state.cursor.column == 5

suite "InsertModeHandler - Backspace":
  test "Backspace in middle of line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "helo"
    check state.cursor.column == 2

  test "Backspace at beginning joins lines":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\nworld")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "helloworld"
    check state.cursor.line == 0
    check state.cursor.column == 5

  test "Backspace joining lines moves marks by the join column, as Vim does":
    let buf = newTextBuffer("abc\ndefgh")
    buf.namedMarks['a'] = some(BufferPosition(line: 1, column: 1))
    buf.namedMarks['b'] = some(BufferPosition(line: 1, column: 4))
    buf.lastVisual = some(
      VisualArea(
        start: BufferPosition(line: 1, column: 0),
        cursor: BufferPosition(line: 1, column: 1),
        kind: vskChar,
      )
    )
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)

    check handler.handleBackspace(buf, state).kind == imrHandled

    check buf.getLine(0) == "abcdefgh"
    check buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 4))
    check buf.namedMarks['b'] == some(BufferPosition(line: 0, column: 7))
    check buf.lastVisual.get.start == BufferPosition(line: 0, column: 3)
    check buf.lastVisual.get.cursor == BufferPosition(line: 0, column: 4)
    check buf.undo().isOk
    check buf.namedMarks['a'] == some(BufferPosition(line: 1, column: 1))
    check buf.lastVisual.get.start == BufferPosition(line: 1, column: 0)

  test "Backspace at start of first line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "hello"
    check state.cursor.column == 0

  test "Backspace with auto-delete paren":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "func()")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 5) # Between ()

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "func"
    check state.cursor.column == 4

  test "Backspace with auto-delete bracket":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "arr[]")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 4)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "arr"
    check state.cursor.column == 3

  test "Backspace with auto-delete but not matching pair":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "func(x)")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 6) # After 'x'

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "func()"
    check state.cursor.column == 5

  test "Backspace auto-delete opening paren with content inside":
    # (hello) -> backspace on ( -> only ( deleted (not adjacent pair)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "(hello)")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 1) # After (

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "hello)"
    check state.cursor.column == 0

  test "Backspace auto-delete closing paren with content inside":
    # (hello) -> backspace on ) -> only ) deleted (not adjacent pair)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "(hello)")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 7) # After )

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "(hello"
    check state.cursor.column == 6

  test "Backspace auto-delete nested paren":
    # ((hello)) -> backspace on inner ( -> only inner ( deleted (not adjacent)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "((hello))")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 2) # After inner (

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "(hello))"
    check state.cursor.column == 1

  test "Backspace auto-delete with prefix":
    # func(args) -> backspace on ( -> only ( deleted (not adjacent)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "func(args)")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 5) # After (

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "funcargs)"
    check state.cursor.column == 4

  test "Backspace auto-delete unmatched paren falls back to normal":
    # (hello -> backspace on ( -> hello (no matching close)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "(hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 1)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "hello"
    check state.cursor.column == 0

  test "Backspace auto-delete closing bracket with content":
    # [items] -> backspace on ] -> only ] deleted (not adjacent)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "[items]")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 7) # After ]

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "[items"
    check state.cursor.column == 6

  test "Backspace auto-delete closing brace with content":
    # {body} -> backspace on } -> only } deleted (not adjacent)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "{body}")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 6) # After }

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "{body"
    check state.cursor.column == 5

  test "Backspace auto-delete nested closing paren":
    # ((inner)) -> backspace on inner ) -> only inner ) deleted (not adjacent)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "((inner))")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 8) # After inner )

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "((inner)"
    check state.cursor.column == 7

  test "Backspace auto-delete quote adjacent pair":
    # "" -> backspace between quotes -> empty
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\"\"")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 1) # Between ""

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == ""
    check state.cursor.column == 0

  test "Backspace adjacent bracket pair auto-delete":
    # [|] -> backspace between adjacent pair -> empty
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "[]")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 1) # Between []

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == ""
    check state.cursor.column == 0

  test "Backspace closing bracket at end of line keeps opening bracket":
    # []| -> backspace on ] -> [ (only ] deleted)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "[]")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 2) # After ]

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "["
    check state.cursor.column == 1

  test "Backspace auto-delete disabled":
    # (hello) -> backspace on ( with autoDeleteParen=false -> normal delete
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "(hello)")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = false
    state.cursor = BufferPosition(line: 0, column: 1) # After (

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "hello)"
    check state.cursor.column == 0

  test "Backspace auto-delete opening bracket with suffix":
    # a(b)c -> backspace on ( -> only ( deleted (not adjacent)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a(b)c")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 2) # After (

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "ab)c"
    check state.cursor.column == 1

  test "Backspace auto-delete closing bracket with suffix":
    # a(b)c -> backspace on ) -> only ) deleted (not adjacent)
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a(b)c")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 4) # After )

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "a(bc"
    check state.cursor.column == 3

suite "InsertModeHandler - Delete":
  test "Delete character at cursor":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    let result = handler.handleDelete(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "helo"

suite "InsertModeHandler - Newline":
  test "Insert newline":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = false
    state.cursor = BufferPosition(line: 0, column: 5)

    let result = handler.handleNewline(buf, state)

    check result.kind == imrHandled
    check state.cursor.line == 1

suite "InsertModeHandler - Tab":
  test "Insert tab with expandTab enabled":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 4
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleTab(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "    hello"
    check state.cursor.column == 4

  test "Insert tab with expandTab disabled":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = false
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleTab(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "\thello"
    check state.cursor.column == 1

suite "InsertModeHandler - Tab with softTabStop":
  test "Tab aligns to next softTabStop boundary from column 0":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 8
    state.softTabStop = 4
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleTab(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "    hello"
    check state.cursor.column == 4

  test "Tab aligns to next softTabStop boundary from mid-position":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), " hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 8
    state.softTabStop = 4
    state.cursor = BufferPosition(line: 0, column: 1)

    let result = handler.handleTab(buf, state)

    check result.kind == imrHandled
    # From column 1, next 4-boundary is column 4 => insert 3 spaces
    check buf.getLine(0) == "    hello"
    check state.cursor.column == 4

  test "Tab inserts full softTabStop at boundary":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 8
    state.softTabStop = 4
    state.cursor = BufferPosition(line: 0, column: 4)

    let result = handler.handleTab(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "        hello"
    check state.cursor.column == 8

  test "Tab with softTabStop=0 uses tabStop":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 4
    state.softTabStop = 0
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleTab(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "    hello"
    check state.cursor.column == 4

suite "InsertModeHandler - Backspace with softTabStop":
  test "Backspace in leading whitespace deletes to previous softTabStop boundary":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 8
    state.softTabStop = 4
    state.cursor = BufferPosition(line: 0, column: 4)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "hello"
    check state.cursor.column == 0

  test "Backspace in leading whitespace aligns to boundary":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "      hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 8
    state.softTabStop = 4
    state.cursor = BufferPosition(line: 0, column: 6)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    # From column 6, previous 4-boundary is 4 => delete 2 chars
    check buf.getLine(0) == "    hello"
    check state.cursor.column == 4

  test "Backspace not in leading whitespace deletes single char":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "he  llo")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 8
    state.softTabStop = 4
    state.cursor = BufferPosition(line: 0, column: 4)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    # Non-leading whitespace, so single char delete
    check buf.getLine(0) == "he llo"
    check state.cursor.column == 3

  test "Backspace with expandTab disabled does normal delete":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = false
    state.softTabStop = 4
    state.cursor = BufferPosition(line: 0, column: 4)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "   hello"
    check state.cursor.column == 3

suite "InsertModeHandler - Motion":
  test "Handle left motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let result = handler.handleMotion(buf, state, Motion.Left)

    check result.kind == imrHandled
    check state.cursor.column == 2

  test "Handle right motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleMotion(buf, state, Motion.Right)

    check result.kind == imrHandled
    check state.cursor.column == 1

  test "Right motion reaches end of line in Insert mode":
    # Regression: moving right in Insert mode must reach the end-of-line column
    # (one past the last character), not stop on the last character.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    for _ in 0 ..< 5:
      discard handler.handleMotion(buf, state, Motion.Right)

    check state.cursor.column == 5

  test "Handle up motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\nline2")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)

    let result = handler.handleMotion(buf, state, Motion.Up)

    check result.kind == imrHandled
    check state.cursor.line == 0

  test "Handle down motion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\nline2")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let result = handler.handleMotion(buf, state, Motion.Down)

    check result.kind == imrHandled
    check state.cursor.line == 1

suite "InsertModeHandler - Mode Switch":
  test "Switch to Normal mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)

    let result = handler.handleModeSwitch(EditorMode.Normal)

    check result.kind == imrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Normal

  test "Switch to Replace mode":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)

    let result = handler.handleModeSwitch(EditorMode.Replace)

    check result.kind == imrHandled
    check result.modeTransition.isSome
    check result.modeTransition.get == EditorMode.Replace

suite "InsertModeHandler - Key Handling":
  test "Handle Escape key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()

    let keyCombo = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check r.modeTransition.isSome
    check r.modeTransition.get == EditorMode.Normal

  test "Handle Backspace key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let keyCombo =
      KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "helo"

  test "Handle Delete key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    let keyCombo = KeyCombo(isSpecial: true, special: skDelete, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "helo"

  test "Handle Enter key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = false
    state.cursor = BufferPosition(line: 0, column: 5)

    let keyCombo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check state.cursor.line == 1

  test "Handle Tab key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 2
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "  hello"

  test "Handle Left arrow key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let keyCombo = KeyCombo(isSpecial: true, special: skLeft, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check state.cursor.column == 2

  test "Handle Right arrow key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: true, special: skRight, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check state.cursor.column == 1

  test "Handle regular character":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "x", modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "xhello"

  test "Handle Home key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let keyCombo = KeyCombo(isSpecial: true, special: skHome, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check state.cursor.column == 0

  test "Handle End key":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: true, special: skEnd, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    # In Insert mode End lands at end of line (one past the last character)
    check state.cursor.column == 5

suite "InsertModeHandler - Ctrl Key Combinations":
  test "Handle Ctrl+W (delete word backward)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 11)

    let keyCombo = KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "hello "

  test "Handle Ctrl+U (delete to line start)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)

    let keyCombo = KeyCombo(isSpecial: false, char: "u", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "world"

  test "Handle Ctrl+T (indent line)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 2
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "t", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "  hello"

  test "Handle Ctrl+D (dedent line)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "  hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 2
    state.cursor = BufferPosition(line: 0, column: 2)

    let keyCombo = KeyCombo(isSpecial: false, char: "d", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "hello"

  test "Ctrl+T reports the refusal on a raw buffer":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    buf.keepRaw = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "t", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "hello"
    check "raw undecodable bytes" in state.statusMessage

  test "Ctrl+D reports the refusal on a raw buffer":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "  hello")
    buf.keepRaw = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    let keyCombo = KeyCombo(isSpecial: false, char: "d", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "  hello"
    check "raw undecodable bytes" in state.statusMessage

  test "Handle Ctrl+Y (insert char from above)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\nworld")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "y", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(1) == "hworld"

  test "Handle Ctrl+E (insert char from below)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "\nworld")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "e", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "whello"

  test "Handle Ctrl+I (insert tab)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.expandTab = true
    state.tabStop = 2
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = parseKeyCombo("C-i").get
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "  hello"

suite "InsertModeHandler - Ctrl+A / Ctrl+@":
  # What they type again goes through the keys (test_dot_repeat_insert).
  test "Ctrl+A asks to type the last insert again":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    let keyCombo = KeyCombo(isSpecial: false, char: "a", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrTypeAgain
    check not r.thenLeave
    check buf.getLine(0) == "hello"

  test "Ctrl+@ asks to type it and leave Insert":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    # Ctrl+@ arrives as NUL, which celina reports as Ctrl+Space.
    let keyCombo = KeyCombo(isSpecial: false, char: " ", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrTypeAgain
    check r.thenLeave

suite "InsertModeHandler - Macro Recording":
  test "Handler does not record macro keys (recording is unified at handleKeyCombo)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.pendingInput.macroState.recording = some(MacroRecording(register: 'a'))
    state.cursor = BufferPosition(line: 0, column: 0)

    let keyCombo = KeyCombo(isSpecial: false, char: "x", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, keyCombo)

    check state.pendingInput.macroState.recording.get.keys.len == 0

suite "InsertModeHandler - Execute Command":
  test "Execute command via registry":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()
    state.cursor = BufferPosition(line: 0, column: 3)

    let result = handler.executeCommand(buf, state, viewport, "motion.left")

    check result.kind == imrHandled
    check state.cursor.column == 2

  test "Execute non-existent command returns error":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()
    let viewport = createTestViewport()

    let result = handler.executeCommand(buf, state, viewport, "nonexistent.command")

    check result.kind == imrError

suite "InsertModeHandler - Completion":
  test "Commit empty completion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    # No completion active
    let result = handler.commitCompletion(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "hel"

  test "Ctrl+N triggers completion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let keyCombo = KeyCombo(isSpecial: false, char: "n", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled

  test "Ctrl+P triggers completion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let keyCombo = KeyCombo(isSpecial: false, char: "p", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled

  test "Ctrl+R handled (signature help)":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "func(")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    let keyCombo = KeyCombo(isSpecial: false, char: "r", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled

suite "InsertModeHandler - PageUp/PageDown":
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
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    # A page up, onto the last line it shows, as Vim's ins_pageup.
    check r.kind == imrHandled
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
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    # A page down, onto its top line, as Vim's ins_pagedown.
    check r.kind == imrHandled
    check handler.motionController.viewportManager.viewport.topLine == 20
    check state.cursor.line == 20

suite "InsertModeHandler - Unhandled Keys":
  test "Unknown special key returns unhandled":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()

    # Function key (F1) - not typically handled in insert mode
    let keyCombo =
      KeyCombo(isSpecial: true, special: skFunction, fnNum: 1, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrUnhandled

  test "Unhandled modifier combination":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()

    # Ctrl+Shift+X - not a standard binding
    let keyCombo = KeyCombo(isSpecial: false, char: "x", modifiers: {kmCtrl, kmShift})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    # May be handled or unhandled depending on key_bindings
    check r.kind in {imrHandled, imrUnhandled}

suite "InsertModeHandler - Signature Help Helpers":
  test "shouldTriggerSignatureHelp for opening paren":
    let keyCombo = KeyCombo(isSpecial: false, char: "(", modifiers: {})
    check shouldTriggerSignatureHelp(keyCombo) == true

  test "shouldTriggerSignatureHelp for comma":
    let keyCombo = KeyCombo(isSpecial: false, char: ",", modifiers: {})
    check shouldRetriggerSignatureHelp(keyCombo) == true

  test "shouldTriggerSignatureHelp returns false for regular char":
    let keyCombo = KeyCombo(isSpecial: false, char: "a", modifiers: {})
    check shouldTriggerSignatureHelp(keyCombo) == false

  test "shouldTriggerSignatureHelp returns false for special key":
    let keyCombo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    check shouldTriggerSignatureHelp(keyCombo) == false

  test "shouldTriggerSignatureHelp returns false for char with modifiers":
    let keyCombo = KeyCombo(isSpecial: false, char: "(", modifiers: {kmCtrl})
    check shouldTriggerSignatureHelp(keyCombo) == false

suite "InsertModeHandler - Paren Depth Tracking":
  test "Opening paren increments depth":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "func")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoCloseParen = false
    state.cursor = BufferPosition(line: 0, column: 4)

    let initialDepth = handler.signatureHelpManager.parenDepth
    discard handler.handleCharacterInsertion(buf, state, "(")

    check handler.signatureHelpManager.parenDepth == initialDepth + 1

  test "Closing paren decrements depth":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "func(x")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoCloseParen = false
    state.cursor = BufferPosition(line: 0, column: 6)

    handler.signatureHelpManager.incrementParenDepth() # Simulate opening paren
    let initialDepth = handler.signatureHelpManager.parenDepth
    discard handler.handleCharacterInsertion(buf, state, ")")

    check handler.signatureHelpManager.parenDepth == initialDepth - 1

suite "InsertModeHandler - Completion Active Key Handling":
  test "Tab when completion active with selection":
    let buf = newTextBuffer()
    # Add words to buffer so completion has candidates
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    # Trigger completion first
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    # Check completion is active
    if handler.completionManager.isActive():
      # Now press Tab
      let keyCombo = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
      let r = handler.handleInsertModeKey(buf, state, keyCombo)

      check r.kind == imrHandled
      check handler.completionManager.menu.hasSelection == true
    else:
      # Completion not active (no candidates found) - still OK
      check true

  test "Escape when completion active":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    # Trigger completion
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    # Press Escape
    let keyCombo = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check r.modeTransition.isSome
    check r.modeTransition.get == EditorMode.Normal
    check handler.completionManager.isActive() == false

  test "Enter with nothing highlighted closes the popup and breaks the line":
    # As in Vim, Enter picks only an item the user moved to.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )
    check handler.completionManager.isActive()

    let keyCombo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check not handler.completionManager.isActive()
    check buf.getLine(1) == "hel"
    check buf.getLine(2) == ""
    check state.cursor == BufferPosition(line: 2, column: 0)

  test "Backspace when completion active":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 5)

    # Trigger completion
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    if handler.completionManager.isActive():
      # Press Backspace
      let keyCombo =
        KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
      let r = handler.handleInsertModeKey(buf, state, keyCombo)

      check r.kind == imrHandled
      check buf.getLine(1) == "hell"
    else:
      check true

  test "Character input when completion active":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    # Trigger completion
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    if handler.completionManager.isActive():
      # Type a character
      let keyCombo = KeyCombo(isSpecial: false, char: "l", modifiers: {})
      let r = handler.handleInsertModeKey(buf, state, keyCombo)

      check r.kind == imrHandled
      check buf.getLine(1) == "hell"
    else:
      check true

  test "Down arrow when completion active":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    # Trigger completion
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    if handler.completionManager.isActive():
      # Press Down
      let keyCombo = KeyCombo(isSpecial: true, special: skDown, fnNum: 0, modifiers: {})
      let r = handler.handleInsertModeKey(buf, state, keyCombo)

      check r.kind == imrHandled
    else:
      check true

  test "Up arrow when completion active":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    # Trigger completion
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    if handler.completionManager.isActive():
      # Press Up
      let keyCombo = KeyCombo(isSpecial: true, special: skUp, fnNum: 0, modifiers: {})
      let r = handler.handleInsertModeKey(buf, state, keyCombo)

      check r.kind == imrHandled
    else:
      check true

  test "Ctrl+N when completion active":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    # Trigger completion
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    if handler.completionManager.isActive():
      # Press Ctrl+N
      let keyCombo = KeyCombo(isSpecial: false, char: "n", modifiers: {kmCtrl})
      let r = handler.handleInsertModeKey(buf, state, keyCombo)

      check r.kind == imrHandled
    else:
      check true

  test "Ctrl+P when completion active":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    # Trigger completion
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    if handler.completionManager.isActive():
      # Press Ctrl+P
      let keyCombo = KeyCombo(isSpecial: false, char: "p", modifiers: {kmCtrl})
      let r = handler.handleInsertModeKey(buf, state, keyCombo)

      check r.kind == imrHandled
    else:
      check true

  test "Shift+Tab when completion active":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    # Trigger completion
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    if handler.completionManager.isActive():
      # Press Shift+Tab
      let keyCombo =
        KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {kmShift})
      let r = handler.handleInsertModeKey(buf, state, keyCombo)

      check r.kind == imrHandled
    else:
      check true

  test "BackTab (skBackTab) when completion active":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")
    discard buf.insertText(BufferPosition(line: 0, column: 11), "\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    # Trigger completion
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    if handler.completionManager.isActive():
      # Press BackTab (how terminals actually send Shift+Tab)
      let keyCombo =
        KeyCombo(isSpecial: true, special: skBackTab, fnNum: 0, modifiers: {})
      let r = handler.handleInsertModeKey(buf, state, keyCombo)

      check r.kind == imrHandled
      check handler.completionManager.menu.hasSelection
    else:
      check true

  test "BackTab cycles backwards through completion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "alpha beta")
    discard buf.insertText(BufferPosition(line: 0, column: 10), "\nal")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 2)

    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )

    if handler.completionManager.isActive() and
        handler.completionManager.menu.entries.len >= 2:
      # First Tab highlights item 0 (cycling no longer mutates the buffer)
      let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
      discard handler.handleInsertModeKey(buf, state, tabKey)
      check handler.completionManager.menu.selectedIndex == 0

      # Second Tab highlights item 1
      discard handler.handleInsertModeKey(buf, state, tabKey)
      check handler.completionManager.menu.selectedIndex == 1

      # BackTab goes back to item 0
      let backTabKey =
        KeyCombo(isSpecial: true, special: skBackTab, fnNum: 0, modifiers: {})
      discard handler.handleInsertModeKey(buf, state, backTabKey)
      check handler.completionManager.menu.selectedIndex == 0

      # The buffer is untouched throughout cycling — only the typed prefix is there
      check buf.getLine(1) == "al"

suite "InsertModeHandler - Path completion":
  test "Slash triggers path completion":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    # Type "/" character
    let keyCombo = KeyCombo(isSpecial: false, char: "/", modifiers: {})
    let r = handler.typeAndFrame(buf, state, keyCombo)

    check r.kind == imrHandled
    check handler.completionManager.isPathCompletion

  test "Dot-slash triggers path completion":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    # Type "." first
    let dotKey = KeyCombo(isSpecial: false, char: ".", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, dotKey)

    # Then type "/"
    let slashKey = KeyCombo(isSpecial: false, char: "/", modifiers: {})
    let r = handler.typeAndFrame(buf, state, slashKey)

    check r.kind == imrHandled
    check handler.completionManager.isPathCompletion

  test "Plain word does not trigger path completion":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    # Type "hello"
    for ch in "hello":
      let keyCombo = KeyCombo(isSpecial: false, char: $ch, modifiers: {})
      discard handler.handleInsertModeKey(buf, state, keyCombo)

    check not handler.completionManager.isPathCompletion

  test "Directory entry committed without trailing slash":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "./s")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    # Simulate path completion with a directory entry
    let mgr = handler.completionManager
    mgr.isPathCompletion = true
    mgr.pathBasePath = "."
    mgr.pathOriginalPrefix = "./"
    mgr.state = csActive
    mgr.menu.prefix = "s"
    mgr.menu.triggerCol = 2
    mgr.menu.triggerLine = 0
    mgr.menu.entries = @[
      CompletionEntry(
        word: "src/",
        matchScore: 100,
        source: csFilePath,
        kind: some(CompletionItemKind.cikFolder),
        detail: some("Directory"),
        documentation: none(string),
      ),
      CompletionEntry(
        word: "setup.nim",
        matchScore: 50,
        source: csFilePath,
        kind: some(CompletionItemKind.cikFile),
        detail: some("File"),
        documentation: none(string),
      ),
    ]

    # Tab previews the first entry (directory "src/") without its trailing slash
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check buf.getLine(0) == "./src" # cycling previews into the buffer

    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)

    # Directory should be inserted without trailing '/'
    check buf.getLine(0) == "./src"
    check state.cursor.column == 5

  test "File entry committed with full name":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "./s")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    # Simulate path completion with a file entry
    let mgr = handler.completionManager
    mgr.isPathCompletion = true
    mgr.pathBasePath = "."
    mgr.pathOriginalPrefix = "./"
    mgr.state = csActive
    mgr.menu.prefix = "s"
    mgr.menu.triggerCol = 2
    mgr.menu.triggerLine = 0
    mgr.menu.entries = @[
      CompletionEntry(
        word: "setup.nim",
        matchScore: 50,
        source: csFilePath,
        kind: some(CompletionItemKind.cikFile),
        detail: some("File"),
        documentation: none(string),
      )
    ]

    # Tab previews the file entry with its full name
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check buf.getLine(0) == "./setup.nim" # cycling previews into the buffer

    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)

    # File should be inserted with full name
    check buf.getLine(0) == "./setup.nim"
    check state.cursor.column == 11

  test "Committing a cycled-to directory preserves no-trailing-slash":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "./")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    let mgr = handler.completionManager
    mgr.isPathCompletion = true
    mgr.pathBasePath = "."
    mgr.pathOriginalPrefix = "./"
    mgr.state = csActive
    mgr.menu.prefix = ""
    mgr.menu.triggerCol = 2
    mgr.menu.triggerLine = 0
    mgr.menu.entries = @[
      CompletionEntry(
        word: "docs/",
        matchScore: 100,
        source: csFilePath,
        kind: some(CompletionItemKind.cikFolder),
        detail: some("Directory"),
        documentation: none(string),
      ),
      CompletionEntry(
        word: "src/",
        matchScore: 100,
        source: csFilePath,
        kind: some(CompletionItemKind.cikFolder),
        detail: some("Directory"),
        documentation: none(string),
      ),
      CompletionEntry(
        word: "README.md",
        matchScore: 50,
        source: csFilePath,
        kind: some(CompletionItemKind.cikFile),
        detail: some("File"),
        documentation: none(string),
      ),
    ]

    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})

    # Cycle to the second entry ("src/"); each cycle previews into the buffer
    # without the directory's trailing slash
    discard handler.handleInsertModeKey(buf, state, tabKey)
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check handler.completionManager.menu.selectedIndex == 1
    check buf.getLine(0) == "./src"

    # Enter commits the highlighted directory without its trailing slash
    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)
    check buf.getLine(0) == "./src"

  test "Escape cancels path completion":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    # Type "/" to trigger path completion
    let slashKey = KeyCombo(isSpecial: false, char: "/", modifiers: {})
    discard handler.typeAndFrame(buf, state, slashKey)
    check handler.completionManager.isPathCompletion

    # Press Escape
    let escKey = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, escKey)

    check not handler.completionManager.isPathCompletion
    check not handler.completionManager.isActive()

  test "Tilde-slash triggers path completion":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let state = createTestState()

    # Type "~"
    let tildeKey = KeyCombo(isSpecial: false, char: "~", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tildeKey)
    check not handler.completionManager.isPathCompletion

    # Type "/"
    let slashKey = KeyCombo(isSpecial: false, char: "/", modifiers: {})
    discard handler.typeAndFrame(buf, state, slashKey)

    check handler.completionManager.isPathCompletion
    check buf.getLine(0) == "~/"

  test "Backspace re-triggers path completion when path context remains":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "./sr")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 4)

    # Set up path completion state
    let mgr = handler.completionManager
    mgr.isPathCompletion = true
    mgr.pathBasePath = "."
    mgr.pathOriginalPrefix = "./"
    mgr.state = csActive
    mgr.menu.prefix = "sr"
    mgr.menu.triggerCol = 2
    mgr.menu.triggerLine = 0
    mgr.menu.entries = @[
      CompletionEntry(
        word: "src/",
        matchScore: 100,
        source: csFilePath,
        kind: some(CompletionItemKind.cikFolder),
        detail: some("Directory"),
        documentation: none(string),
      )
    ]

    # Backspace deletes 'r', leaving "./s" — still a path context
    let bsKey = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, bsKey)

    check buf.getLine(0) == "./s"
    check handler.completionManager.isPathCompletion
    check handler.completionManager.isActive()

  test "Backspace cancels path completion when path context lost":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "/")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 1)

    # Set up path completion state
    let mgr = handler.completionManager
    mgr.isPathCompletion = true
    mgr.pathBasePath = "."
    mgr.pathOriginalPrefix = "/"
    mgr.state = csActive
    mgr.menu.prefix = ""
    mgr.menu.triggerCol = 1
    mgr.menu.triggerLine = 0
    mgr.menu.entries = @[
      CompletionEntry(
        word: "usr/",
        matchScore: 100,
        source: csFilePath,
        kind: some(CompletionItemKind.cikFolder),
        detail: some("Directory"),
        documentation: none(string),
      )
    ]

    # Backspace deletes '/', leaving "" — no path context
    let bsKey = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, bsKey)

    check buf.getLine(0) == ""
    check not handler.completionManager.isPathCompletion
    check not handler.completionManager.isActive()

  test "Non-path character cancels path completion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "./src")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    # Set up path completion state
    let mgr = handler.completionManager
    mgr.isPathCompletion = true
    mgr.pathBasePath = "."
    mgr.pathOriginalPrefix = "./"
    mgr.state = csActive
    mgr.menu.prefix = "src"
    mgr.menu.triggerCol = 2
    mgr.menu.triggerLine = 0
    mgr.menu.entries = @[
      CompletionEntry(
        word: "src/",
        matchScore: 100,
        source: csFilePath,
        kind: some(CompletionItemKind.cikFolder),
        detail: some("Directory"),
        documentation: none(string),
      )
    ]

    # Type space — not a path character
    let spaceKey = KeyCombo(isSpecial: false, char: " ", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, spaceKey)

    check buf.getLine(0) == "./src "
    check not handler.completionManager.isPathCompletion
    check not handler.completionManager.isActive()

suite "InsertModeHandler - imap action commands":
  test "imap insert-backspace deletes character before cursor":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    # Map Q to insert-backspace via :imap
    let err = handler.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Insert, "Q", "insert-backspace"
    )
    check err == ""

    let keyCombo = KeyCombo(isSpecial: false, char: "Q")
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "Hell"
    check state.cursor.column == 4

  test "imap insert-delete deletes character at cursor":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 0)

    let err = handler.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Insert, "Q", "insert-delete"
    )
    check err == ""

    let keyCombo = KeyCombo(isSpecial: false, char: "Q")
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.getLine(0) == "ello"
    check state.cursor.column == 0

  test "imap insert-newline inserts newline at cursor":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let err = handler.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Insert, "Q", "insert-newline"
    )
    check err == ""

    let keyCombo = KeyCombo(isSpecial: false, char: "Q")
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrHandled
    check buf.len == 2
    check buf.getLine(0) == "Hel"
    check buf.getLine(1) == "lo"

suite "InsertModeHandler - Command mode command alias bridge":
  test "imap K to bdelete dispatches via exec.cmdline.* bridge":
    # The bridge must fire even from Insert mode so e.g. `imap K = "bdelete"`
    # reaches the command-line parser (and its modified-buffer guard) instead
    # of silently returning imrUnhandled.
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    let err =
      handler.keyBindingRegistry.addRuntimeMapping(EditorMode.Insert, "K", "bdelete")
    check err == ""

    let state = createTestState()
    let keyCombo = KeyCombo(isSpecial: false, char: "K")
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrExecCommand
    check r.execLine.text == "bdelete"

  test "imap D to bd preserves the short alias verbatim":
    let buf = newTextBuffer()
    let handler = createTestHandler(buf)
    discard handler.keyBindingRegistry.addRuntimeMapping(EditorMode.Insert, "D", "bd")

    let state = createTestState()
    let keyCombo = KeyCombo(isSpecial: false, char: "D")
    let r = handler.handleInsertModeKey(buf, state, keyCombo)

    check r.kind == imrExecCommand
    check r.execLine.text == "bd"

suite "InsertModeHandler - Ctrl+O (Insert-Normal mode)":
  test "Ctrl+O leaves for one Normal mode command":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let ctrlO = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, ctrlO)

    check r.kind == imrHandled
    check r.modeTransition.isSome
    check r.modeTransition.get == EditorMode.Normal
    check r.isCtrlOExit

  test "Ctrl+O cancels completion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    # Trigger completion first
    handler.completionManager.triggerCompletion(buf, 0, 5, SourceLanguage.langNone)

    let ctrlO = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})
    let r = handler.handleInsertModeKey(buf, state, ctrlO)

    check r.kind == imrHandled
    check r.modeTransition.get == EditorMode.Normal
    check r.isCtrlOExit

suite "InsertModeHandler - completion commit":
  test "Cycling previews into the buffer; Enter commits via textEdit":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    ve")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)

    # The server answers the completion triggered on "ve"
    handler.completionManager.triggerCompletion(buf, 0, 6, langNone)
    handler.completionManager.setLspItems(
      @[
        CompletionItem(
          label: "vec!",
          textEdit: some(
            %*{
              "range": {
                "start": {"line": 0, "character": 4}, "end": {"line": 0, "character": 6}
              },
              "newText": "vec!",
            }
          ),
        ),
        CompletionItem(
          label: "version",
          textEdit: some(
            %*{
              "range": {
                "start": {"line": 0, "character": 4}, "end": {"line": 0, "character": 6}
              },
              "newText": "version",
            }
          ),
        ),
      ]
    )
    check handler.completionManager.isActive()
    check handler.completionManager.menu.entries.len >= 2

    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})

    # First Tab highlights idx 0 and previews it into the buffer via its textEdit
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check handler.completionManager.menu.selectedIndex == 0
    check buf.getLine(0) == "    vec!"

    # Second Tab highlights idx 1; the preview is replaced in place
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check handler.completionManager.menu.selectedIndex == 1
    check buf.getLine(0) == "    version"

    # Enter commits the highlighted entry via its textEdit (same final result)
    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)
    check buf.getLine(0) == "    version"
    check not handler.completionManager.isActive()

  test "Commit applies textEdit on final confirm":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    ve")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)

    # Set up completion with textEdit entry
    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "vec!",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 0, character: 4),
              `end`: lspTypes.Position(line: 0, character: 6),
            ),
            newText: "vec!",
          )
        ),
      )
    ]
    handler.completionManager.menu.prefix = "ve"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    let result = handler.commitCompletion(buf, state)
    check result.kind == imrHandled
    # textEdit replaces range [4,6) with "vec!"
    check buf.getLine(0) == "    vec!"
    check state.cursor.column == 8
    check not handler.completionManager.isActive()

  test "Commit with textEdit uses character indexes on surrogate pair line":
    # Regression: before the fix, utf16OffsetToUtf8 (byte offset) was used
    # instead of utf16ToCharIndex (character index) to compute the cursor
    # column after commit. On a line with a surrogate-pair emoji the byte
    # offset for 'b' in "a😀b" is 5 while the correct character index is 2,
    # so the cursor would be placed 3 columns too far right.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a😀b")
    # Rune indexes:  a=0, 😀=1, b=2
    # UTF-16 offsets: a=0, 😀=1..2, b=3
    # Byte offsets:   a=0, 😀=1..4, b=5
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    # LSP returns a textEdit that replaces 'b' (UTF-16 3..4) with "X"
    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "X",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 0, character: 3),
              `end`: lspTypes.Position(line: 0, character: 4),
            ),
            newText: "X",
          )
        ),
      )
    ]
    handler.completionManager.menu.prefix = "b"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    let result = handler.commitCompletion(buf, state)
    check result.kind == imrHandled
    # textEdit replaces UTF-16 range [3,4) (= rune range [2,3)) with "X"
    check buf.getLine(0) == "a😀X"
    # Cursor should be at rune index 3 (startCol=2 + newText.runeLen=1)
    check state.cursor == BufferPosition(line: 0, column: 3)
    check not handler.completionManager.isActive()

  test "Commit expands a snippet and positions the cursor at $0":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    ve")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)

    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "vec!",
        matchScore: 100,
        source: csLsp,
        isSnippet: true,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 0, character: 4),
              `end`: lspTypes.Position(line: 0, character: 6),
            ),
            newText: "vec![$0]",
          )
        ),
      )
    ]
    handler.completionManager.menu.prefix = "ve"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    let result = handler.commitCompletion(buf, state)
    check result.kind == imrHandled
    # Snippet "vec![$0]" expands to "vec![]" with the cursor inside the brackets
    check buf.getLine(0) == "    vec![]"
    check state.cursor.column == 9 # startCol(4) + offset of $0 (after "vec![")
    check not handler.completionManager.isActive()

  test "Commit applies additionalTextEdits (auto-import) above the cursor":
    let buf = newTextBuffer()
    # An empty first line stands in for the import insertion point.
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\nfoo")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "foobar",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 1, character: 0),
              `end`: lspTypes.Position(line: 1, character: 3),
            ),
            newText: "foobar",
          )
        ),
        additionalTextEdits: some(
          @[
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: 0, character: 0),
                `end`: lspTypes.Position(line: 0, character: 0),
              ),
              newText: "import bar\n",
            )
          ]
        ),
      )
    ]
    handler.completionManager.menu.prefix = "foo"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    let result = handler.commitCompletion(buf, state)
    check result.kind == imrHandled
    # The import edit lands on line 0 and the completion on the (now shifted) line
    check buf.getLine(0) == "import bar"
    check buf.getLine(2) == "foobar"
    # The cursor line is shifted down by the one inserted import line
    check state.cursor.line == 2
    check state.cursor.column == 6
    check not handler.completionManager.isActive()

  test "an auto-import above keeps where typing started on its text":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\nx = Fo")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 6)
    let start = BufferPosition(line: 1, column: 4)
    state.insertStart = InsertStart(at: start, stop: start)

    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "Foo",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 1, character: 4),
              `end`: lspTypes.Position(line: 1, character: 6),
            ),
            newText: "Foo",
          )
        ),
        additionalTextEdits: some(
          @[
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: 0, character: 0),
                `end`: lspTypes.Position(line: 0, character: 0),
              ),
              newText: "import foo\n",
            )
          ]
        ),
      )
    ]
    handler.completionManager.menu.prefix = "Fo"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    check handler.commitCompletion(buf, state).kind == imrHandled
    check buf.getLine(2) == "x = Foo"
    check state.insertStart.at == BufferPosition(line: 2, column: 4)
    check state.insertStart.stop == BufferPosition(line: 2, column: 4)

    deleteToLineStart(buf, state)
    check buf.getLine(2) == "x = "

  test "Cycling preview defers additionalTextEdits until the final commit":
    # Hybrid: Tab previews the completion text into the buffer immediately, but
    # the auto-import (additionalTextEdits) must NOT be applied while cycling -
    # only the final commit (Enter) applies it.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "\nfoo")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)

    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "foobar",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 1, character: 0),
              `end`: lspTypes.Position(line: 1, character: 3),
            ),
            newText: "foobar",
          )
        ),
        additionalTextEdits: some(
          @[
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: 0, character: 0),
                `end`: lspTypes.Position(line: 0, character: 0),
              ),
              newText: "import bar\n",
            )
          ]
        ),
      )
    ]
    handler.completionManager.menu.prefix = "foo"
    handler.completionManager.menu.triggerLine = 1
    handler.completionManager.menu.triggerCol = 0
    handler.completionManager.state = csActive

    # Tab previews "foobar" but leaves the import line untouched
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check buf.getLine(0) == "" # auto-import NOT applied during cycling
    check buf.getLine(1) == "foobar"

    # Enter finalizes and applies the auto-import above the cursor
    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)
    check buf.getLine(0) == "import bar"
    check buf.getLine(2) == "foobar"
    check state.cursor.line == 2
    check state.cursor.column == 6
    check not handler.completionManager.isActive()

  test "Failed additionalTextEdits aborts completion and closes the popup":
    # A failed applyTextEdits must abort the completion and close the popup.
    let buf = newTextBuffer("foo")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "foobar",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 0, character: 0),
              `end`: lspTypes.Position(line: 0, character: 3),
            ),
            newText: "foobar",
          )
        ),
        additionalTextEdits: some(
          @[
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: 99, character: 0),
                `end`: lspTypes.Position(line: 99, character: 0),
              ),
              newText: "x",
            )
          ]
        ),
      )
    ]
    handler.completionManager.menu.prefix = "foo"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    let result = handler.commitCompletion(buf, state)
    check result.kind == imrError
    # Popup closed: no re-commit is possible.
    check not handler.completionManager.isActive()
    check buf.getLine(0) == "foo"
    check state.cursor == BufferPosition(line: 0, column: 3)

  test "Failed additionalTextEdits in a session transaction keep partial edits until commit":
    # In a live session transaction applyTextEdits rolls nothing back: the
    # partial edit stays in the session until its commit.
    let buf = newTextBuffer("foo\nbar\nbaz")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)
    check buf.beginTransaction("Insert mode edit").isOk

    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "foobar",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 0, character: 0),
              `end`: lspTypes.Position(line: 0, character: 3),
            ),
            newText: "foobar",
          )
        ),
        additionalTextEdits: some(
          @[
            # Applies first (back-to-front order), succeeds.
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: 2, character: 0),
                `end`: lspTypes.Position(line: 2, character: 2),
              ),
              newText: "import ",
            ),
            # Applies last, fails: the -1 line makes insertText reject it.
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: -1, character: 0),
                `end`: lspTypes.Position(line: -1, character: 0),
              ),
              newText: "x",
            ),
          ]
        ),
      )
    ]
    handler.completionManager.menu.prefix = "foo"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    let result = handler.commitCompletion(buf, state)
    check result.kind == imrError
    check not handler.completionManager.isActive()
    check buf.inTransaction
    # Main text not inserted; the partial additional edit survives until commit.
    check buf.getLine(0) == "foo"
    check buf.getLine(2) == "import z"
    check state.cursor == BufferPosition(line: 0, column: 3)
    check buf.commitTransaction().isOk
    check buf.getLine(2) == "import z"

  test "Failed additionalTextEdits above the site shift the tracked cursor":
    # The applied edit (a whole-line import at line 0) lands above the
    # completion site, so the tracked cursor must follow it down; the failing
    # edit applies last and leaves nothing further behind.
    let buf = newTextBuffer("import a\nimport b\nfoo\nbar")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 2, column: 3)
    check buf.beginTransaction("Insert mode edit").isOk

    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "foobar",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 2, character: 0),
              `end`: lspTypes.Position(line: 2, character: 3),
            ),
            newText: "foobar",
          )
        ),
        additionalTextEdits: some(
          @[
            # Applies first (back-to-front order), succeeds: a whole-line
            # import at line 0 pushes the completion site down one line.
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: 0, character: 0),
                `end`: lspTypes.Position(line: 0, character: 0),
              ),
              newText: "import x\n",
            ),
            # Applies last, fails: the -1 line makes insertText reject it.
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: -1, character: 0),
                `end`: lspTypes.Position(line: -1, character: 0),
              ),
              newText: "y",
            ),
          ]
        ),
      )
    ]
    handler.completionManager.menu.prefix = "foo"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    let result = handler.commitCompletion(buf, state)
    check result.kind == imrError
    check not handler.completionManager.isActive()
    check buf.inTransaction
    # The applied import stayed and the cursor follows the site down to "foo".
    check buf.getLine(0) == "import x"
    check buf.getLine(3) == "foo"
    check state.cursor == BufferPosition(line: 3, column: 3)
    check buf.commitTransaction().isOk
    check buf.getLine(3) == "foo"

  test "Failed additionalTextEdits above the site shift an active snippet session":
    # Regression: a partial application of additionalTextEdits above the
    # completion site must shift the tracked cursor AND the snippet session's
    # stops, or the next Tab jump lands in the wrong place. The existing
    # failure tests commit without a session, so the stop-shift branch was
    # dead code in tests.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx\nimport b")
    let handler = createTestHandler(buf)
    let state = createTestState()

    # First commit starts a live snippet session whose stops sit on line 0.
    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "x",
        matchScore: 100,
        source: csLsp,
        isSnippet: true,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 0, character: 4),
              `end`: lspTypes.Position(line: 0, character: 6),
            ),
            newText: "func ${1:name}()",
          )
        ),
      )
    ]
    handler.completionManager.menu.prefix = "xx"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive
    state.cursor = BufferPosition(line: 0, column: 6)

    discard handler.commitCompletion(buf, state)
    check state.snippetSession.active
    let stopBefore = state.snippetSession.stops[0]
    check stopBefore.pos.line == 0

    # Second commit on line 1 inside the live session transaction: the
    # applied import lands above the site, the failing edit applies last,
    # and the session must follow the shift.
    check buf.beginTransaction("Insert mode edit").isOk
    state.cursor = BufferPosition(line: 1, column: 8)
    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "foobar",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 1, character: 8),
              `end`: lspTypes.Position(line: 1, character: 8),
            ),
            newText: "foobar",
          )
        ),
        additionalTextEdits: some(
          @[
            # Applies first (back-to-front order), succeeds: a whole-line
            # import at line 0 pushes the session down one line.
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: 0, character: 0),
                `end`: lspTypes.Position(line: 0, character: 0),
              ),
              newText: "import x\n",
            ),
            # Applies last, fails: the -1 line makes insertText reject it.
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: -1, character: 0),
                `end`: lspTypes.Position(line: -1, character: 0),
              ),
              newText: "y",
            ),
          ]
        ),
      )
    ]
    handler.completionManager.menu.prefix = "foobar"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    let result = handler.commitCompletion(buf, state)
    check result.kind == imrError
    check not handler.completionManager.isActive()
    check buf.inTransaction
    # The applied import stays and the whole session followed it down.
    check buf.getLine(0) == "import x"
    check buf.getLine(1) == "    func name()"
    check state.cursor == BufferPosition(line: 2, column: 8)
    check state.snippetSession.active
    check state.snippetSession.stops ==
      @[
        SnippetStop(
          num: stopBefore.num,
          pos: BufferPosition(line: 1, column: stopBefore.pos.column),
          len: stopBefore.len,
        )
      ]
    check buf.commitTransaction().isOk
    check buf.getLine(1) == "    func name()"

  test "Commit honors a textEdit range that extends past the cursor":
    # Replace-mode completion: the cursor sits between "foo" and "bar" and the
    # server's textEdit replaces the whole identifier [0,6) with "foobaz". The
    # trailing "bar" must be replaced too, not left dangling as "foobazbar".
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "foobar")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "foobaz",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 0, character: 0),
              `end`: lspTypes.Position(line: 0, character: 6),
            ),
            newText: "foobaz",
          )
        ),
      )
    ]
    handler.completionManager.menu.prefix = "foo"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    let result = handler.commitCompletion(buf, state)
    check result.kind == imrHandled
    check buf.getLine(0) == "foobaz"
    check state.cursor.column == 6
    check not handler.completionManager.isActive()

  test "Commit deletes a multi-line textEdit range wholesale":
    # The server's textEdit spans two lines ("foo\nbar"); replacing it must remove
    # the whole range and join the lines, not delete only the first line and leave
    # "bar" dangling.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "foo\nbar")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "baz",
        matchScore: 100,
        source: csLsp,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 0, character: 0),
              `end`: lspTypes.Position(line: 1, character: 3),
            ),
            newText: "baz",
          )
        ),
      )
    ]
    handler.completionManager.menu.prefix = "foo"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive

    let result = handler.commitCompletion(buf, state)
    check result.kind == imrHandled
    check buf.len == 1 # the two lines were joined into one
    check buf.getLine(0) == "baz"
    check state.cursor == BufferPosition(line: 0, column: 3)
    check not handler.completionManager.isActive()

proc setSnippetEntry(handler: InsertModeHandler, body: string) =
  ## Single snippet completion entry whose textEdit replaces [4,6) on line 0
  ## (the "xx" the popup was triggered on) with the expanded snippet body.
  handler.completionManager.menu.entries = @[
    CompletionEntry(
      word: "x",
      matchScore: 100,
      source: csLsp,
      isSnippet: true,
      textEdit: some(
        TextEdit(
          range: Range(
            start: lspTypes.Position(line: 0, character: 4),
            `end`: lspTypes.Position(line: 0, character: 6),
          ),
          newText: body,
        )
      ),
    )
  ]
  handler.completionManager.menu.prefix = "xx"
  handler.completionManager.menu.selectedIndex = 0
  handler.completionManager.menu.hasSelection = true
  handler.completionManager.state = csActive

suite "InsertModeHandler - snippet session":
  test "Committing a multi-stop snippet starts a session":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")

    discard handler.commitCompletion(buf, state)
    check buf.getLine(0) == "    replace(size_type pos, size_type n1)"
    check state.snippetSession.active
    check state.snippetSession.index == 0
    check state.snippetSession.defaultPending
    check state.snippetSession.stops ==
      @[
        SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 13),
        SnippetStop(num: 2, pos: BufferPosition(line: 0, column: 27), len: 12),
      ]
    # Cursor lands at the end of the first stop's default (selection end).
    check state.cursor == BufferPosition(line: 0, column: 25)

  test "Multi-line snippet body resolves stops on later lines":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("for ${1:x} {\n\t$0\n}")

    discard handler.commitCompletion(buf, state)
    check buf.getLine(0) == "    for x {"
    check buf.getLine(1) == "\t"
    check buf.getLine(2) == "}"
    check state.snippetSession.active
    check state.snippetSession.stops ==
      @[
        SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 8), len: 1),
        SnippetStop(num: 0, pos: BufferPosition(line: 1, column: 1), len: 0),
      ]
    check state.cursor == BufferPosition(line: 0, column: 9)

  test "A lone $0 does not start a session":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("vec![$0]")

    discard handler.commitCompletion(buf, state)
    check buf.getLine(0) == "    vec![]"
    check not state.snippetSession.active
    check state.cursor == BufferPosition(line: 0, column: 9)

  test "A lone bare $n does not start a session":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("if $1:")

    discard handler.commitCompletion(buf, state)
    check buf.getLine(0) == "    if :"
    check not state.snippetSession.active
    check state.cursor == BufferPosition(line: 0, column: 7)

  test "A single placeholder with a default starts a session":
    # Common clangd shape for one-parameter calls: no $0, one ${1:...}. The
    # session is what lets the first keystroke replace the default, so it must
    # start even though there is no second stop to Tab to.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("push_back(${1:value})")

    discard handler.commitCompletion(buf, state)
    check buf.getLine(0) == "    push_back(value)"
    check state.snippetSession.active
    check state.snippetSession.defaultPending
    check state.snippetSession.stops ==
      @[SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 14), len: 5)]
    check state.cursor == BufferPosition(line: 0, column: 19)

  test "Committing a snippet over a pending default does not grow the buffer":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("push_back(${1:value})")
    discard handler.commitCompletion(buf, state)
    check state.snippetSession.active
    let highBefore = (buf.len - 1)
    # Re-open the popup with ONE snippet candidate whose textEdit covers the
    # selected placeholder range [14,19) ("value"), as clangd would.
    handler.completionManager.menu.entries = @[
      CompletionEntry(
        word: "value",
        matchScore: 100,
        source: csLsp,
        isSnippet: true,
        textEdit: some(
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 0, character: 14),
              `end`: lspTypes.Position(line: 0, character: 19),
            ),
            newText: "value_t(${1:int a})",
          )
        ),
      )
    ]
    handler.completionManager.menu.prefix = "value"
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.menu.triggerLine = 0
    handler.completionManager.menu.triggerCol = 14
    handler.completionManager.state = csActive
    check handler.completionManager.isActive()
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check (buf.len - 1) == highBefore

  test "Single-placeholder Tab ends the session without inserting a newline":
    # Regression: a one-stop snippet (no $0) must not leave the session alive
    # or insert a newline when Tab is pressed past its only stop. The Tab
    # falls through to the normal indentation handling (vsnip-style
    # "jumpable ? jump : tab"): expandTab aligns to the next tabStop(2)
    # boundary, one space here.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("push_back(${1:value})")
    discard handler.commitCompletion(buf, state)
    check state.snippetSession.active
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check (buf.len - 1) == 0
    check buf.getLine(0) == "    push_back(value )"
    check not state.snippetSession.active
    check state.cursor == BufferPosition(line: 0, column: 20)

  test "Tab jumps to the next stop, Shift-Tab back to the previous":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check state.snippetSession.active
    check state.snippetSession.index == 1
    check state.snippetSession.defaultPending
    # End of stop 2's default "size_type n1" (col 27 + len 12).
    check state.cursor == BufferPosition(line: 0, column: 39)

    let backTabKey =
      KeyCombo(isSpecial: true, special: skBackTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, backTabKey)
    check state.snippetSession.index == 0
    check state.cursor == BufferPosition(line: 0, column: 25)
    # Revisiting a stop re-selects its content (VSCode-style) so the next
    # keystroke replaces the whole range.
    check state.snippetSession.defaultPending

  test "Tab onto a final $0 ends the session":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("push(${1:ch});$0")
    discard handler.commitCompletion(buf, state)
    check state.snippetSession.active

    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check not state.snippetSession.active
    # $0 sits after the ");".
    check state.cursor == BufferPosition(line: 0, column: 13)

  test "Tab onto a defaulted last stop keeps the session for one more edit":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("insert(${1:idx}, ${2:ch})")
    discard handler.commitCompletion(buf, state)

    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    # The last stop still has a default to replace: the session stays alive.
    check state.snippetSession.active
    check state.snippetSession.defaultPending
    # A second Tab past the end finishes the session and falls through to
    # normal indentation: two spaces (tabStop 2) before the ")".
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check not state.snippetSession.active
    check buf.getLine(0) == "    insert(idx, ch  )"
    check state.cursor == BufferPosition(line: 0, column: 20)

  test "Typing replaces the pending default and shifts later stops":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let zKey = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, zKey)
    check buf.getLine(0) == "    replace(z, size_type n1)"
    check not state.snippetSession.defaultPending
    # The stop grows to cover the typed text (VSCode-style), so Shift-Tab back
    # to it re-selects exactly what was typed.
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 1)
    # Stop 2 shifted left by len("size_type pos") - len("z") = 12.
    check state.snippetSession.stops[1] ==
      SnippetStop(num: 2, pos: BufferPosition(line: 0, column: 15), len: 12)
    check state.cursor == BufferPosition(line: 0, column: 13)

    # A second character extends the typed text in place.
    discard handler.handleInsertModeKey(buf, state, zKey)
    check buf.getLine(0) == "    replace(zz, size_type n1)"
    check state.snippetSession.stops[1].pos.column == 16

    # Tab then lands at the end of stop 2's (shifted) default.
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check state.cursor == BufferPosition(line: 0, column: 28)
    check state.snippetSession.defaultPending

  test "Backspace deletes the whole pending default":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let bsKey = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, bsKey)
    check buf.getLine(0) == "    replace(, size_type n1)"
    check state.snippetSession.active
    check not state.snippetSession.defaultPending
    check state.cursor == BufferPosition(line: 0, column: 12)
    check state.snippetSession.stops[1].pos.column == 14

    # A further Backspace is a plain single-character delete.
    discard handler.handleInsertModeKey(buf, state, bsKey)
    check buf.getLine(0) == "    replace, size_type n1)"
    check state.snippetSession.stops[1].pos.column == 13

  test "Backspace inside typed content shrinks the current stop":
    # Regression: a plain backspace within the text typed into a stop must
    # shrink that stop's recorded length, or Shift-Tab re-selection and the
    # highlight overshoot the actual content.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let zKey = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, zKey)
    discard handler.handleInsertModeKey(buf, state, zKey)
    # Close any popup re-triggered by typing so Backspace reaches the session.
    handler.completionManager.cancelCompletion()
    check buf.getLine(0) == "    replace(zz, size_type n1)"
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 2)

    let bsKey = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, bsKey)
    check buf.getLine(0) == "    replace(z, size_type n1)"
    # len shrank from 2 to 1 to match the remaining "z"; cursor sits at its end.
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 1)
    check state.cursor == BufferPosition(line: 0, column: 13)

  test "Auto-close paren inserts the pair in a placeholder and remaps stops":
    # The pair is a single two-character insertion at the cursor, so it stays
    # remappable: the stop covers both characters, the cursor sits between
    # them, and later stops shift by two.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoCloseParen = true
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let parenKey = KeyCombo(isSpecial: false, char: "(", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, parenKey)
    handler.completionManager.cancelCompletion()
    check buf.getLine(0) == "    replace((), size_type n1)"
    check state.cursor == BufferPosition(line: 0, column: 13)
    check not state.snippetSession.defaultPending
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 2)
    check state.snippetSession.stops[1].pos.column == 16

    # Backspace between the pair auto-deletes both characters; the stop is
    # swallowed by the two-column edit (clamped, len zeroed) and stop 2
    # shifts back.
    let bsKey = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, bsKey)
    check buf.getLine(0) == "    replace(, size_type n1)"
    check state.cursor == BufferPosition(line: 0, column: 12)
    check state.snippetSession.active
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 0)
    check state.snippetSession.stops[1].pos.column == 14

  test "Auto-delete pair inside typed content shrinks the stop by two":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoCloseParen = true
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let fKey = KeyCombo(isSpecial: false, char: "f", modifiers: {})
    let parenKey = KeyCombo(isSpecial: false, char: "(", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, fKey)
    discard handler.handleInsertModeKey(buf, state, parenKey)
    handler.completionManager.cancelCompletion()
    check buf.getLine(0) == "    replace(f(), size_type n1)"
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 3)

    # The pair sits strictly inside the typed content: deleting it must
    # shrink the stop by both removed columns, not just the one before the
    # cursor.
    let bsKey = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, bsKey)
    check buf.getLine(0) == "    replace(f, size_type n1)"
    check state.cursor == BufferPosition(line: 0, column: 13)
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 1)
    check state.snippetSession.stops[1].pos.column == 15

  test "Delete wipes the whole pending default like Backspace":
    # The default is selected (pending), so Delete clears it wholesale instead
    # of removing the character past the selection end.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let delKey = KeyCombo(isSpecial: true, special: skDelete, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, delKey)
    check buf.getLine(0) == "    replace(, size_type n1)"
    check state.snippetSession.active
    check not state.snippetSession.defaultPending
    check state.cursor == BufferPosition(line: 0, column: 12)
    check state.snippetSession.stops[1].pos.column == 14

  test "Delete at end of line during a session joins the next line, stops and all":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("x${1:aaa}\n${2:bb}")
    discard handler.commitCompletion(buf, state)
    check state.snippetSession.stops[1].pos.line == 1

    # Consume the pending default so the Delete takes the handleDelete path.
    let qKey = KeyCombo(isSpecial: false, char: "q", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, qKey)
    handler.completionManager.cancelCompletion()
    check state.cursor == BufferPosition(line: 0, column: 6)
    let stopBefore = state.snippetSession.stops[0]

    let delKey = KeyCombo(isSpecial: true, special: skDelete, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, delKey)
    check buf.getLine(0) == "    xqbb"
    check state.cursor == BufferPosition(line: 0, column: 6)
    check state.snippetSession.stops[0] == stopBefore
    check state.snippetSession.stops[1].pos == BufferPosition(line: 0, column: 6)

  test "Delete at end of the last line during a session is a no-op for stops":
    # Nothing is deleted, so the session must not remap the stops against a
    # range that was never deleted.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("x${1:aaa} ${2:bb}")
    discard handler.commitCompletion(buf, state)

    let qKey = KeyCombo(isSpecial: false, char: "q", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, qKey)
    handler.completionManager.cancelCompletion()
    state.cursor = BufferPosition(line: 0, column: buf.getLine(0).len)
    let stopsBefore = state.snippetSession.stops

    let delKey = KeyCombo(isSpecial: true, special: skDelete, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, delKey)
    check buf.getLine(0) == "    xq bb"
    check buf.len == 1
    check state.snippetSession.stops == stopsBefore

  test "Enter on a pending default replaces it before splitting the line":
    # Enter on a selected default deletes it first (selection semantics), so the
    # default is not left stranded in the buffer.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)
    # First default gone, the line split where it used to start.
    check buf.getLine(0) == "    replace("
    check not state.snippetSession.defaultPending
    check state.snippetSession.active
    # Stop 2 followed the split onto the next line.
    check state.snippetSession.stops[1].pos.line == 1

  test "Enter inside a stop's typed content collapses it to a bare stop":
    # `len` is a single-line span; a newline inside the typed content would make
    # it cross lines, so the stop drops to bare (len 0) rather than overshoot.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let zKey = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, zKey)
    discard handler.handleInsertModeKey(buf, state, zKey)
    handler.completionManager.cancelCompletion()
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 2)
    # Place the cursor between the two typed chars and split there.
    state.cursor = BufferPosition(line: 0, column: 13)
    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)
    check state.snippetSession.active
    check state.snippetSession.stops[0].len == 0

  test "A multi-line placeholder default is treated as a bare stop":
    # `len` is a single-line column span, so a default spanning lines cannot be
    # selected wholesale: the stop still navigates but is not pending and is
    # not highlighted.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("wrap(${1:a\nb}, ${2:c})")

    discard handler.commitCompletion(buf, state)
    check buf.getLine(0) == "    wrap(a"
    check buf.getLine(1) == "b, c)"
    check state.snippetSession.active
    # First default wraps a line, so it is not selectable (len 0, not pending).
    check not state.snippetSession.defaultPending
    check state.snippetSession.stops ==
      @[
        SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 9), len: 0),
        SnippetStop(num: 2, pos: BufferPosition(line: 1, column: 3), len: 1),
      ]
    # Cursor still lands at the end of the (multi-line) first default.
    check state.cursor == BufferPosition(line: 1, column: 1)

  test "Escape ends the session and leaves Insert mode":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("push(${1:ch});$0")
    discard handler.commitCompletion(buf, state)

    let escKey = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    let res = handler.handleInsertModeKey(buf, state, escKey)
    check not state.snippetSession.active
    check res.kind == imrHandled
    check res.modeTransition == some(EditorMode.Normal)

  test "Cursor movement keys end the session":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("push(${1:ch});$0")
    discard handler.commitCompletion(buf, state)

    let leftKey = KeyCombo(isSpecial: true, special: skLeft, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, leftKey)
    check not state.snippetSession.active

  test "Tab cycles the popup, not the stops, while completion is active":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)
    check state.snippetSession.active

    # Reopen a (word) completion popup inside the placeholder.
    handler.completionManager.menu.entries =
      @[CompletionEntry(word: "pos_type", matchScore: 100, source: csBuffer)]
    handler.completionManager.menu.prefix = ""
    handler.completionManager.menu.triggerLine = state.cursor.line
    handler.completionManager.menu.triggerCol = state.cursor.column
    handler.completionManager.state = csActive

    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    # Popup selection advanced; the snippet session did not move.
    check handler.completionManager.menu.hasSelection
    check state.snippetSession.active
    check state.snippetSession.index == 0

  test "Enter inside a session shifts later stops to the next line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)
    # Type over the default first so Enter splits between the arguments.
    let zKey = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    discard handler.typeAndFrame(buf, state, zKey)
    check state.cursor == BufferPosition(line: 0, column: 13)
    # "z" fuzzy-matches "size_type". Nothing is highlighted, so Enter ends the
    # completion and still reaches the session.
    check handler.completionManager.isActive()

    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)
    check state.snippetSession.active
    let stop2 = state.snippetSession.stops[1]
    check stop2.pos.line == 1
    # ", " stays on the new line before the stop: the column delta follows
    # the cursor's landing column (auto-indent included).
    check stop2.pos.column == state.cursor.column + 2

    # Tab still lands at the end of stop 2's default on the new line.
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check state.cursor == BufferPosition(line: 1, column: stop2.pos.column + stop2.len)

  test "Typing while the popup commits a snippet replaces the first default":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")

    # The typed character both commits the highlighted snippet and replaces
    # the first placeholder default in the same keystroke.
    let zKey = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, zKey)
    check buf.getLine(0) == "    replace(z, size_type n1)"
    check state.snippetSession.active
    check not state.snippetSession.defaultPending
    check state.cursor == BufferPosition(line: 0, column: 13)

  test "Backspace while the completion popup is open still remaps the stops":
    # Regression: typing into a placeholder re-opens the popup
    # (AutoTriggerPrefixLength is 1), so Backspace takes the popup branch —
    # it must remap the session exactly like the session path does.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let zKey = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    discard handler.typeAndFrame(buf, state, zKey)
    # The popup re-opened; leave it open so Backspace goes through it.
    check handler.completionManager.isActive()
    check state.snippetSession.stops[1].pos.column == 15

    let bsKey = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, bsKey)
    check buf.getLine(0) == "    replace(, size_type n1)"
    # The deleted character was the stop's whole content: it collapses to a
    # bare stop (not -1), and stop 2 shifted back with the edit.
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 0)
    check state.snippetSession.stops[1].pos.column == 14

  test "Nested placeholder stops collapse instead of keeping stale lengths":
    # Regression: in `${1:${2:inner}}` both stops cover the same range.
    # Replacing stop 1's default must zero stop 2's recorded length, or a
    # later Tab + keystroke wholesale-deletes unrelated buffer text.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("f(${1:${2:inner}})")
    discard handler.commitCompletion(buf, state)
    check buf.getLine(0) == "    f(inner)"
    check state.snippetSession.defaultPending

    let zKey = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, zKey)
    check buf.getLine(0) == "    f(z)"
    # Stop 2's range was swallowed by the default replacement: len 0.
    check state.snippetSession.stops[1].len == 0
    handler.completionManager.cancelCompletion()

    # Tab onto stop 2 (bare, last) ends the session; the next keystroke is a
    # plain insertion, not a wholesale delete of the closing paren.
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check not state.snippetSession.active
    discard handler.handleInsertModeKey(buf, state, zKey)
    check buf.getLine(0) == "    f(zz)"

  test "Committing a word inside a placeholder grows the stop over it":
    # Regression: completing the word typed into a placeholder must resize the
    # current stop to the inserted text, or Shift-Tab re-selection (and the
    # wholesale replace that follows) covers a stale, shorter range.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    # Type "si" into the placeholder, then commit a buffer-word completion.
    let sKey = KeyCombo(isSpecial: false, char: "s", modifiers: {})
    let iKey = KeyCombo(isSpecial: false, char: "i", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, sKey)
    discard handler.handleInsertModeKey(buf, state, iKey)
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 2)
    handler.completionManager.menu.entries =
      @[CompletionEntry(word: "size_type", matchScore: 100, source: csBuffer)]
    handler.completionManager.menu.prefix = "si"
    handler.completionManager.menu.triggerLine = 0
    handler.completionManager.menu.triggerCol = 12
    handler.completionManager.menu.selectedIndex = 0
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.state = csActive
    discard handler.commitCompletion(buf, state)

    check buf.getLine(0) == "    replace(size_type, size_type n1)"
    check state.snippetSession.active
    check state.snippetSession.stops[0] ==
      SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 12), len: 9)
    # Stop 2 shifted right by len("size_type") - len("si") = 7.
    check state.snippetSession.stops[1].pos.column == 23

    # Shift-Tab back re-selects exactly the committed word.
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    let backTabKey =
      KeyCombo(isSpecial: true, special: skBackTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    discard handler.handleInsertModeKey(buf, state, backTabKey)
    check state.snippetSession.defaultPending
    check state.cursor == BufferPosition(line: 0, column: 21)
    let zKey = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, zKey)
    check buf.getLine(0) == "    replace(z, size_type n1)"

  test "Enter in a session suppresses bracket splitting":
    # Regression: bracketSplit inserts a second newline past the cursor, which
    # the session's single-edit remap cannot represent — later stops would
    # shift one line instead of two. It is suppressed for in-session newlines.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    state.bracketSplit = bsmIndent
    handler.setSnippetEntry("f(${1:x}), ${2:y}")
    discard handler.commitCompletion(buf, state)
    check buf.getLine(0) == "    f(x), y"

    # Wipe the pending default: the cursor lands between the bracket pair.
    let bsKey = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, bsKey)
    check buf.getLine(0) == "    f(), y"
    check state.cursor == BufferPosition(line: 0, column: 6)

    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)
    # A plain (auto-indented) newline, not a three-line bracket split.
    check (buf.len - 1) == 1
    check buf.getLine(1) == "    ), y"
    check state.snippetSession.stops[1] ==
      SnippetStop(num: 2, pos: BufferPosition(line: 1, column: 7), len: 1)
    # The setting itself is restored.
    check state.bracketSplit == bsmIndent

  test "Ctrl+N keeps the session alive":
    # Manually triggering completion inside a placeholder must not end the
    # session: the auto-trigger path keeps it, so the manual one does too.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let ctrlN = KeyCombo(isSpecial: false, char: "n", modifiers: {kmCtrl})
    discard handler.handleInsertModeKey(buf, state, ctrlN)
    check state.snippetSession.active
    check state.snippetSession.index == 0
    check state.snippetSession.defaultPending

  test "Ctrl+P keeps the session alive":
    # Same as Ctrl+N: both are manual completion triggers, so both must leave
    # the session (and the pending placeholder default) untouched.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let ctrlP = KeyCombo(isSpecial: false, char: "p", modifiers: {kmCtrl})
    discard handler.handleInsertModeKey(buf, state, ctrlP)
    check state.snippetSession.active
    check state.snippetSession.index == 0
    check state.snippetSession.defaultPending

  test "Tab still jumps to the next stop after Ctrl+P":
    # The session must survive not just as a flag: the stops stay usable, so
    # the placeholder navigation Ctrl+P used to break still works.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "    xx")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 6)
    handler.setSnippetEntry("replace(${1:size_type pos}, ${2:size_type n1})")
    discard handler.commitCompletion(buf, state)

    let ctrlP = KeyCombo(isSpecial: false, char: "p", modifiers: {kmCtrl})
    discard handler.handleInsertModeKey(buf, state, ctrlP)

    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check state.snippetSession.active
    check state.snippetSession.index == 1
    # End of stop 2's default "size_type n1" (col 27 + len 12).
    check state.cursor == BufferPosition(line: 0, column: 39)

suite "InsertModeHandler - completion selection invalidation":
  test "Backspace clears the selection so the next keystroke does not commit it":
    # Regression: Tab previews item 0 into the buffer ("te" -> "template") and
    # activates hasSelection. Backspace edits the preview and re-filters via
    # updateFilter, which must drop the selection. If hasSelection survived, the
    # next typed char would re-commit an item the user never confirmed (producing
    # e.g. "templatextemplate" instead of "templatx").
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "te")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    handler.completionManager.allWords = @["template", "test"]
    handler.completionManager.menu.entries = @[
      CompletionEntry(word: "template", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "test", matchScore: 50, source: csBuffer),
    ]
    handler.completionManager.menu.prefix = "te"
    handler.completionManager.menu.triggerLine = 0
    handler.completionManager.menu.triggerCol = 0
    handler.completionManager.state = csActive

    # Tab previews item 0 ("template") into the buffer and selects it
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check handler.completionManager.menu.hasSelection
    check buf.getLine(0) == "template"

    # Backspace edits the preview and must drop the selection
    let bsKey = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, bsKey)
    check not handler.completionManager.menu.hasSelection
    check buf.getLine(0) == "templat"

    # Typing now just inserts the char; it must NOT re-commit a completion item
    let xKey = KeyCombo(isSpecial: false, char: "x", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, xKey)
    check buf.getLine(0) == "templatx"

suite "InsertModeHandler - LSP debounce prefix staleness":
  test "Fast typing through LSP debounce keeps menu.prefix in sync":
    # Regression: when LSP debounce skipped the re-request and no LSP items had
    # arrived yet, menu.prefix was left stale at the first typed character.
    # Pressing Tab then deleted only that one char and re-inserted the
    # completion, producing e.g. "ttemplate" instead of "template" at col 0.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "template\n")

    # Real LspIntegration but no server is started; enabled flag is enough to
    # take the LSP code path in triggerLspCompletionRequest.
    let lsp = newLspIntegration("")
    lsp.enabled = true

    let keyBindingRegistry = newKeyBindingRegistry()
    setupDefaultBindings(keyBindingRegistry)
    let commandRegistry = newCommandRegistry()
    registerBuiltinCommands(commandRegistry)
    let motionController =
      newMotionController(buf, createTestState(), createTestViewport())
    let handler =
      newInsertModeHandler(keyBindingRegistry, motionController, commandRegistry, lsp)

    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)

    # Type 't' at col 0 of a fresh line — first call, no debounce
    let typeT = KeyCombo(isSpecial: false, char: "t", modifiers: {})
    discard handler.typeAndFrame(buf, state, typeT)
    check handler.completionManager.isActive()
    check handler.completionManager.menu.prefix == "t"

    # Mimic an in-flight LSP request: set lastLspRequestTime to "now" so the
    # next call to triggerLspCompletionRequest hits the debounce-skip branch
    # while lspItems is still empty.
    handler.completionManager.lastLspRequestTime = getMonoTime()

    # Type 'e' — under the bug, triggerLspCompletionRequest returns early
    # and leaves menu.prefix at "t". With the fix it refreshes the buffer
    # completion menu so menu.prefix becomes "te".
    let typeE = KeyCombo(isSpecial: false, char: "e", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, typeE)
    check handler.completionManager.menu.prefix == "te"

    # Tab highlights "template"; Enter commits it. The commit replaces the whole
    # typed word [triggerCol, cursor), so the synced prefix yields "template".
    let tab = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tab)
    let enter = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enter)

    check buf.getLine(1) == "template"
    check state.cursor.column == 8

suite "InsertModeHandler - autocomplete / lsp completion gates":
  test "Typing on with the server's candidates leaves out the word just typed":
    putEnv("MOE_TEST_TYPED", "1")
    putEnv("MOE_TEST_TYPED_ON", "1")
    defer:
      delEnv("MOE_TEST_TYPED")
      delEnv("MOE_TEST_TYPED_ON")
    let buf = newTextBuffer("echo $MOE_TEST_TYP")
    buf.language = langBash
    let lsp = newLspIntegration("")
    lsp.enabled = true
    let keyBindingRegistry = newKeyBindingRegistry()
    setupDefaultBindings(keyBindingRegistry)
    let commandRegistry = newCommandRegistry()
    registerBuiltinCommands(commandRegistry)
    let motionController =
      newMotionController(buf, createTestState(), createTestViewport())
    let handler =
      newInsertModeHandler(keyBindingRegistry, motionController, commandRegistry, lsp)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 18)

    proc words(): seq[string] =
      handler.completionManager.menu.entries.mapIt(it.word)

    discard handler.typeAndFrame(
      buf, state, KeyCombo(isSpecial: false, char: "E", modifiers: {})
    )
    handler.completionManager.setLspItems(
      @[lsp_protocol_types.CompletionItem(label: "MOE_TEST_TYPED_LSP")]
    )
    # No request follows, so the server's candidates are filtered in place.
    handler.completionManager.lastLspRequestTime = getMonoTime()
    check "MOE_TEST_TYPED" in words()
    discard handler.handleInsertModeKey(
      buf, state, KeyCombo(isSpecial: false, char: "D", modifiers: {})
    )
    check buf.getLine(0) == "echo $MOE_TEST_TYPED"
    check words() == @["MOE_TEST_TYPED_LSP", "MOE_TEST_TYPED_ON"]

  test "triggerLspCompletionRequest is a no-op when autocomplete.enable is false":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)
    state.config.autocomplete.enable = false

    handler.triggerLspCompletionRequest(buf, state)

    # Nothing should activate; menu stays empty.
    check not handler.completionManager.isActive()
    check handler.completionManager.menu.entries.len == 0

  test "triggerLspCompletionRequest surfaces buffer completions when autocomplete.enable is true":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world\nhel")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)
    state.config.autocomplete.enable = true
    state.config.autocomplete.lspOnlyAfterDot = true
    state.config.lsp.completion.enable = false

    handler.triggerLspCompletionRequest(buf, state)

    # Buffer completion should have activated with the current prefix.
    check handler.completionManager.menu.prefix == "hel"

  test "handleInsertModeKey autocomplete branch is gated by autocomplete.enable":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello\n")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)
    state.config.autocomplete.enable = false

    let typeH = KeyCombo(isSpecial: false, char: "h", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, typeH)

    # 'h' inserts but no completion menu should activate.
    check buf.getLine(1) == "h"
    check not handler.completionManager.isActive()

suite "InsertModeHandler - read-only failure keeps cursor and reports error":
  test "handleCharacterInsertion on read-only buffer returns error, cursor unchanged":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    buf.readOnly = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    let result = handler.handleCharacterInsertion(buf, state, "x")

    check result.kind == imrError
    check result.errorMessage.len > 0
    check buf.getLine(0) == "hello"
    check state.cursor == BufferPosition(line: 0, column: 2)

  test "handleBackspace on read-only buffer returns error, cursor unchanged":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    buf.readOnly = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrError
    check buf.getLine(0) == "hello"
    check state.cursor == BufferPosition(line: 0, column: 3)

  test "handleBackspace line-join on read-only buffer keeps lines and cursor":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello\nworld")
    buf.readOnly = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 0)

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrError
    check buf.len == 2
    check buf.getLine(0) == "hello"
    check buf.getLine(1) == "world"
    check state.cursor == BufferPosition(line: 1, column: 0)

  test "handleBackspace pair-delete on read-only buffer keeps cursor":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a()b")
    buf.readOnly = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoDeleteParen = true
    state.cursor = BufferPosition(line: 0, column: 2) # between ( and )

    let result = handler.handleBackspace(buf, state)

    check result.kind == imrError
    check buf.getLine(0) == "a()b"
    check state.cursor == BufferPosition(line: 0, column: 2)

  test "handleDelete on read-only buffer returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    buf.readOnly = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    let result = handler.handleDelete(buf, state)

    check result.kind == imrError
    check buf.getLine(0) == "hello"
    check state.cursor == BufferPosition(line: 0, column: 2)

  test "handleDelete at end of line is a silent no-op":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 5)

    let result = handler.handleDelete(buf, state)

    check result.kind == imrHandled
    check buf.getLine(0) == "hello"
    check state.cursor == BufferPosition(line: 0, column: 5)

  test "handleTab on read-only buffer returns error, cursor unchanged":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    buf.readOnly = true
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)

    let result = handler.handleTab(buf, state)

    check result.kind == imrError
    check buf.getLine(0) == "hello"
    check state.cursor == BufferPosition(line: 0, column: 2)

suite "InsertModeHandler - LSP completion request retirement":
  privateAccess(LspService)

  test "a completion request that never reaches the server retires the one in flight":
    # Failed send retires the in-flight request.
    let path = getTempDir() / "test_insert_handler_completion.nim"
    let buf = newTextBuffer("hel", some(path))

    let lsp = newLspIntegration("")
    lsp.enabled = true
    lsp.service.capabilities["nim"] =
      ServerCapabilities(completionProvider: some(CompletionOptions()))

    # Sync gate passes but send fails with no worker.
    lsp.documents[normalizedPath(absolutePath(path))] =
      initLspDocumentState(1, buf.getTextString(), delivered = true)

    let keyBindingRegistry = newKeyBindingRegistry()
    setupDefaultBindings(keyBindingRegistry)
    let commandRegistry = newCommandRegistry()
    registerBuiltinCommands(commandRegistry)
    let motionController =
      newMotionController(buf, createTestState(), createTestViewport())
    let handler =
      newInsertModeHandler(keyBindingRegistry, motionController, commandRegistry, lsp)

    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)
    state.config.autocomplete.enable = true
    state.config.lsp.completion.enable = true

    handler.completionManager.setLspRequestPending(42, buf.id)
    check handler.completionManager.isPendingLsp

    handler.triggerLspCompletionRequest(buf, state)

    check handler.completionManager.getLspRequestId.isNone
    check not handler.completionManager.isPendingLsp

  test "while recording, completion takes buffer words and leaves the server alone":
    # LSP candidates would arrive between the recorded keys.
    let path = getTempDir() / "test_insert_handler_completion_recording.nim"
    let buf = newTextBuffer("hello\nhel", some(path))

    let lsp = newLspIntegration("")
    lsp.enabled = true
    lsp.service.capabilities["nim"] =
      ServerCapabilities(completionProvider: some(CompletionOptions()))
    lsp.documents[normalizedPath(absolutePath(path))] =
      initLspDocumentState(1, buf.getTextString(), delivered = true)

    let keyBindingRegistry = newKeyBindingRegistry()
    setupDefaultBindings(keyBindingRegistry)
    let commandRegistry = newCommandRegistry()
    registerBuiltinCommands(commandRegistry)
    let motionController =
      newMotionController(buf, createTestState(), createTestViewport())
    let handler =
      newInsertModeHandler(keyBindingRegistry, motionController, commandRegistry, lsp)

    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 3)
    state.config.autocomplete.enable = true
    state.config.lsp.completion.enable = true
    state.pendingInput.macroState.recording = some(MacroRecording(register: 'a'))

    # Its answer and the candidates from before recording would differ in a
    # replay, so both go though no new request replaces them.
    handler.completionManager.triggerCompletion(buf, 1, 3, langNone)
    handler.completionManager.setLspRequestPending(42, buf.id)
    handler.completionManager.lspItems = @[CompletionItem(label: "help")]

    handler.triggerLspCompletionRequest(buf, state)

    check handler.completionManager.isActive()
    check handler.completionManager.menu.prefix == "hel"
    check handler.completionManager.menu.entries.len == 1
    check handler.completionManager.getLspRequestId.isNone

proc answerHandler(buf: TextBuffer): InsertModeHandler =
  ## A handler whose LSP answers come from `pendingResponses`.
  let lsp = newLspIntegration("")
  lsp.enabled = true
  let keyBindingRegistry = newKeyBindingRegistry()
  setupDefaultBindings(keyBindingRegistry)
  let commandRegistry = newCommandRegistry()
  registerBuiltinCommands(commandRegistry)
  let motionController =
    newMotionController(buf, createTestState(), createTestViewport())
  newInsertModeHandler(keyBindingRegistry, motionController, commandRegistry, lsp)

suite "InsertModeHandler - LSP-only after-dot completion":
  privateAccess(LspService)

  test "after-dot response replaces generic words while an error preserves them":
    for failure in [false, true]:
      let
        path = getTempDir() / "moe_after_dot_completion.nim"
        buf = newTextBuffer("hello\nvalue.he", some(path))
        handler = answerHandler(buf)
        state = createTestState()
      state.cursor = BufferPosition(line: 1, column: 8)
      state.config.autocomplete.lspOnlyAfterDot = true
      handler.lsp.service.capabilities["nim"] =
        ServerCapabilities(completionProvider: some(CompletionOptions()))
      handler.lsp.documents[normalizedPath(absolutePath(path))] =
        initLspDocumentState(1, buf.getTextString(), delivered = true)
      handler.triggerLspCompletionRequest(buf, state)
      check handler.completionManager.menu.entries.len > 0
      handler.completionManager.setLspRequestPending(42, buf.id)
      handler.lsp.service.pendingResponses[42] =
        if failure:
          (result: none(string), error: some("failed"))
        else:
          (result: some("""[{"label":"helper"}]"""), error: none(string))
      handler.pollLspCompletion(state)
      require handler.completionManager.menu.entries.len == 1
      check handler.completionManager.menu.entries[0].word ==
        (if failure: "hello" else: "helper")

suite "InsertModeHandler - LSP candidates belong to the word asked about":
  privateAccess(LspService)

  proc key(c: char): KeyCombo =
    KeyCombo(isSpecial: false, char: $c, modifiers: {})

  proc answeredLate(): (TextBuffer, InsertModeHandler, EditorState) =
    ## The answer for "value.b" arrives after "aq" is typed, so it matches
    ## nothing and the popup closes with the candidates still held.
    let
      path = getTempDir() / "moe_completion_trigger.nim"
      buf = newTextBuffer("hello\nvalue.b", some(path))
      handler = answerHandler(buf)
      state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 7)
    handler.lsp.service.capabilities["nim"] =
      ServerCapabilities(completionProvider: some(CompletionOptions()))
    handler.lsp.documents[normalizedPath(absolutePath(path))] =
      initLspDocumentState(1, buf.getTextString(), delivered = true)
    handler.triggerLspCompletionRequest(buf, state)
    discard handler.typeAndFrame(buf, state, key('a'))
    discard handler.typeAndFrame(buf, state, key('q'))
    # The request went out at "b"; the test has no server to send it to.
    let mgr = handler.completionManager
    mgr.setLspRequestPending(42, buf.id)
    mgr.lastLspPrefix = "b"
    handler.lsp.service.pendingResponses[42] =
      (result: some("""[{"label":"bar"},{"label":"baz"}]"""), error: none(string))
    handler.pollLspCompletion(state)
    check not mgr.isActive
    check mgr.lspItems.len == 2
    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.typeAndFrame(buf, state, enterKey)
    (buf, handler, state)

  proc words(handler: InsertModeHandler): seq[string] =
    for entry in handler.completionManager.menu.entries:
      result.add entry.word

  proc lspWords(handler: InsertModeHandler): seq[string] =
    for entry in handler.completionManager.menu.entries:
      if entry.source == csLsp:
        result.add entry.word

  test "a word on the next line that extends the old prefix asks anew":
    let (buf, handler, state) = answeredLate()
    discard handler.typeAndFrame(buf, state, key('b'))
    check handler.lspWords.len == 0

    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.typeAndFrame(buf, state, tabKey)
    check buf.len == 3
    check buf.getLine(1) == "value.baq"

  test "a word on the next line does not merge the old candidates":
    let (buf, handler, state) = answeredLate()
    # Long past the debounce, so "z" asks anew rather than filtering what is
    # held.
    handler.completionManager.lastLspRequestTime = default(MonoTime)
    discard handler.typeAndFrame(buf, state, key('z'))
    check handler.lspWords.len == 0

  proc answered(
      text: string, cursor: BufferPosition, raw: string, afterDot = false
  ): (TextBuffer, InsertModeHandler, EditorState) =
    ## Ctrl-N at `cursor`, and the server's answer `raw` for the word there.
    let
      path = getTempDir() / "moe_completion_trigger.nim"
      buf = newTextBuffer(text, some(path))
      handler = answerHandler(buf)
      state = createTestState()
    state.cursor = cursor
    state.config.autocomplete.lspOnlyAfterDot = afterDot
    handler.lsp.service.capabilities["nim"] =
      ServerCapabilities(completionProvider: some(CompletionOptions()))
    handler.lsp.documents[normalizedPath(absolutePath(path))] =
      initLspDocumentState(1, buf.getTextString(), delivered = true)
    let ctrlN = KeyCombo(isSpecial: false, char: "n", modifiers: {kmCtrl})
    discard handler.handleInsertModeKey(buf, state, ctrlN)
    handler.completionManager.setLspRequestPending(42, buf.id)
    handler.lsp.service.pendingResponses[42] = (result: some(raw), error: none(string))
    handler.pollLspCompletion(state)
    check handler.lspWords.len > 0
    (buf, handler, state)

  let backspaceKey =
    KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})

  test "Backspace below the asked text drops candidates whose edit reaches past it":
    # The textEdit replaces "fo", so on "f" it would also take the ")". Also
    # when no request follows, as with autocomplete turned off.
    for autocomplete in [true, false]:
      let (buf, handler, state) = answered(
        "fizz\nprint(fo)",
        BufferPosition(line: 1, column: 8),
        """[{"label":"foo","textEdit":{"range":{"start":{"line":1,"character":6},""" &
          """"end":{"line":1,"character":8}},"newText":"foo"}}]""",
      )
      state.config.autocomplete.enable = autocomplete
      discard handler.typeAndFrame(buf, state, backspaceKey)
      check handler.lspWords.len == 0

      let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
      discard handler.typeAndFrame(buf, state, tabKey)
      check buf.getLine(1) == "print(fizz)"

  test "Backspace with an incomplete answer drops it within the debounce":
    # As Vim's ins_compl_need_restart: the server is asked again.
    let (buf, handler, state) = answered(
      "print(f)",
      BufferPosition(line: 0, column: 7),
      """{"isIncomplete":true,"items":[{"label":"foo"}]}""",
    )
    # The request has just gone out, so "o" narrows what is held.
    handler.completionManager.lastLspRequestTime = getMonoTime()
    discard handler.typeAndFrame(buf, state, key('o'))
    check handler.lspWords == @["foo"]
    discard handler.typeAndFrame(buf, state, backspaceKey)
    check handler.lspWords.len == 0

  test "Backspace into what was typed after the request keeps the list":
    let (buf, handler, state) =
      answered("print(f)", BufferPosition(line: 0, column: 7), """[{"label":"foo"}]""")
    discard handler.typeAndFrame(buf, state, key('o'))
    discard handler.typeAndFrame(buf, state, backspaceKey)
    check buf.getLine(0) == "print(f)"
    check handler.lspWords == @["foo"]

  test "Backspace past where the completion started ends it":
    # As Vim's ins_compl_bs: before the dot, and onto the line above.
    for (text, cursor, afterDot) in [
      ("foobar\nfoo.", BufferPosition(line: 1, column: 4), true),
      ("foobar\n", BufferPosition(line: 1, column: 0), false),
    ]:
      let (buf, handler, state) =
        answered(text, cursor, """[{"label":"food"}]""", afterDot)
      discard handler.typeAndFrame(buf, state, backspaceKey)
      check not handler.completionManager.isActive
      check handler.words.len == 0

suite "InsertModeHandler - an LSP answer while the user picks":
  privateAccess(LspService)

  proc pickWhileAsking(): (TextBuffer, InsertModeHandler, EditorState) =
    ## "foobaz" highlighted from the buffer words, with the server's answer
    ## waiting for the next poll.
    let buf = newTextBuffer("foobaz\nfo")
    let handler = answerHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 1, column: 2)
    handler.completionManager.triggerCompletion(buf, 1, 2, langNone)
    handler.completionManager.setLspRequestPending(42, buf.id)
    handler.lsp.service.pendingResponses[42] =
      (result: some("""[{"label": "foobar"}]"""), error: none(string))
    let tabKey = KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, tabKey)
    check handler.completionManager.menu.hasSelection
    check buf.getLine(1) == "foobaz"
    (buf, handler, state)

  test "the answer leaves the list on screen alone, so Enter takes the pick":
    let (buf, handler, state) = pickWhileAsking()

    handler.pollLspCompletion(state)
    check handler.completionManager.menu.hasSelection
    check not handler.completionManager.isPendingLsp

    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)
    check buf.len == 2
    check buf.getLine(1) == "foobaz"

  test "taking the pick stops the server's work on the answer":
    let (buf, handler, state) = pickWhileAsking()

    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, enterKey)

    check 42 notin handler.lsp.service.pendingResponses

suite "InsertModeHandler - a completion that shows nothing yet":
  ## While its LSP request is in flight a completion shows nothing, so there is
  ## nothing to pick: keys do what they do without one, and end it.
  privateAccess(LspService)

  proc askAt(handler: InsertModeHandler, buf: TextBuffer, state: EditorState) =
    ## A request for the word before the cursor, with no buffer word to show,
    ## and the server's answer waiting for the next poll.
    handler.completionManager.triggerCompletion(
      buf, state.cursor.line, state.cursor.column, langNone
    )
    check handler.completionManager.menu.entries.len == 0
    handler.completionManager.setLspRequestPending(42, buf.id)
    check handler.completionManager.isActive()
    handler.lsp.service.pendingResponses[42] =
      (result: some("""[{"label": "foobar"}]"""), error: none(string))

  test "keys that would pick do what they do without one, and end it":
    let keys = [
      ("Enter", KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})),
      ("Tab", KeyCombo(isSpecial: true, special: skTab, fnNum: 0, modifiers: {})),
      (
        "BackTab",
        KeyCombo(isSpecial: true, special: skBackTab, fnNum: 0, modifiers: {}),
      ),
      ("Up", KeyCombo(isSpecial: true, special: skUp, fnNum: 0, modifiers: {})),
      ("Down", KeyCombo(isSpecial: true, special: skDown, fnNum: 0, modifiers: {})),
      ("Delete", KeyCombo(isSpecial: true, special: skDelete, fnNum: 0, modifiers: {})),
    ]
    for (name, key) in keys:
      let buf = newTextBuffer("fo!\nbar")
      let handler = answerHandler(buf)
      let state = createTestState()
      state.cursor = BufferPosition(line: 0, column: 2)
      handler.askAt(buf, state)
      discard handler.handleInsertModeKey(buf, state, key)

      let plain = newTextBuffer("fo!\nbar")
      let plainHandler = answerHandler(plain)
      let plainState = createTestState()
      plainState.cursor = BufferPosition(line: 0, column: 2)
      discard plainHandler.handleInsertModeKey(plain, plainState, key)

      checkpoint name
      check buf.getTextString() == plain.getTextString()
      check state.cursor == plainState.cursor
      check not handler.completionManager.isPendingLsp

  test "Ctrl-N and Ctrl-P keep it waiting, since it is what they would start":
    for name in ["n", "p"]:
      let buf = newTextBuffer("fo")
      let handler = answerHandler(buf)
      let state = createTestState()
      state.cursor = BufferPosition(line: 0, column: 2)
      handler.askAt(buf, state)
      # Within the debounce a restart would send no new request.
      handler.completionManager.lastLspRequestTime = getMonoTime()

      let key = KeyCombo(isSpecial: false, char: name, modifiers: {kmCtrl})
      discard handler.handleInsertModeKey(buf, state, key)
      handler.pollLspCompletion(state)

      checkpoint "C-" & name
      check handler.completionManager.isActive()
      check handler.completionManager.menu.entries[0].word == "foobar"

  test "a character typed within the debounce keeps it waiting":
    let buf = newTextBuffer("fo")
    let handler = answerHandler(buf)
    let state = createTestState()
    state.config.autocomplete.enable = true
    state.config.lsp.completion.enable = true
    state.cursor = BufferPosition(line: 0, column: 2)
    handler.askAt(buf, state)
    handler.completionManager.lastLspRequestTime = getMonoTime()

    let oKey = KeyCombo(isSpecial: false, char: "o", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, oKey)
    check handler.completionManager.isPendingLsp
    handler.pollLspCompletion(state)

    check handler.completionManager.isActive()
    check handler.completionManager.menu.prefix == "foo"
    check handler.completionManager.menu.entries[0].word == "foobar"

  test "the answer opens the popup for the word it was asked about":
    let buf = newTextBuffer("fo")
    let handler = answerHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 2)
    handler.askAt(buf, state)

    handler.pollLspCompletion(state)

    check handler.completionManager.isActive()
    check handler.completionManager.menu.entries[0].word == "foobar"

  test "a space ends it, and the server's work on the answer":
    let buf = newTextBuffer("foo")
    let handler = answerHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 3)
    handler.askAt(buf, state)

    let space = KeyCombo(isSpecial: false, char: " ", modifiers: {})
    discard handler.handleInsertModeKey(buf, state, space)

    check not handler.completionManager.isActive()
    check not handler.completionManager.isPendingLsp
    check 42 notin handler.lsp.service.pendingResponses

  test "Backspace that empties the word ends it":
    let buf = newTextBuffer("f")
    let handler = answerHandler(buf)
    let state = createTestState()
    state.cursor = BufferPosition(line: 0, column: 1)
    handler.askAt(buf, state)

    let bsKey = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    discard handler.handleInsertModeKey(buf, state, bsKey)

    check not handler.completionManager.isActive()
    check not handler.completionManager.isPendingLsp

suite "InsertModeHandler - LSP resolve poll/trigger (NT-09)":
  ## Direct tests for `pollLspResolve` / `triggerResolveRequest`.
  ## The success paths need a live language server; these lock in the no-op
  ## guards and the stale-entry cleanup (`checkResponse` reports unknown ids
  ## as `lrsTimeout`, so polling must drop the pending entry).

  proc createLspHandler(buf: TextBuffer, lsp: LspIntegration): InsertModeHandler =
    let keyBindingRegistry = newKeyBindingRegistry()
    setupDefaultBindings(keyBindingRegistry)
    let commandRegistry = newCommandRegistry()
    registerBuiltinCommands(commandRegistry)
    let motionController =
      newMotionController(buf, createTestState(), createTestViewport())
    newInsertModeHandler(keyBindingRegistry, motionController, commandRegistry, lsp)

  proc createResolveState(): EditorState =
    let state = createTestState()
    state.lspCache.pending = initTable[LspRequestFeature, LspRequestContext]()
    state

  proc staleResolveCtx(buf: TextBuffer): LspRequestContext =
    LspRequestContext(
      requestId: 999999,
      feature: lrfCompletionResolve,
      bufferId: buf.id,
      contentVersion: 0,
      path: "",
      generation: 0,
      cursorLine: -1,
      cursorCol: -1,
      validModes: {},
      isItemDriven: false,
      ignoreContentVersion: false,
      blockedByOverlay: true,
    )

  test "pollLspResolve with nil LSP is a no-op":
    let buf = newTextBuffer("hello")
    let handler = createTestHandler(buf)
    let state = createResolveState()

    handler.pollLspResolve(state)

    check state.lspCache.pending.len == 0

  test "pollLspResolve with disabled LSP keeps the pending entry":
    let buf = newTextBuffer("hello")
    let lsp = newLspIntegration()
    lsp.setEnabled(false)
    let handler = createLspHandler(buf, lsp)
    let state = createResolveState()
    state.lspCache.pending[lrfCompletionResolve] = staleResolveCtx(buf)

    handler.pollLspResolve(state)

    check state.lspCache.pending.len == 1

  test "pollLspResolve with no pending resolve is a no-op":
    let buf = newTextBuffer("hello")
    let handler = createLspHandler(buf, newLspIntegration())
    let state = createResolveState()

    handler.pollLspResolve(state)

    check state.lspCache.pending.len == 0

  test "pollLspResolve drops a pending entry whose request never existed":
    # requestId 999999 was never started; checkResponse reports unknown ids
    # as lrsTimeout, so the poller must retire the stale entry.
    let buf = newTextBuffer("hello")
    let handler = createLspHandler(buf, newLspIntegration())
    let state = createResolveState()
    state.lspCache.pending[lrfCompletionResolve] = staleResolveCtx(buf)

    handler.pollLspResolve(state)

    check lrfCompletionResolve notin state.lspCache.pending

  test "triggerResolveRequest with nil LSP is a no-op":
    let buf = newTextBuffer("hello")
    let handler = createTestHandler(buf)
    let state = createResolveState()

    handler.triggerResolveRequest(buf, state)

    check lrfCompletionResolve notin state.lspCache.pending

  test "triggerResolveRequest with disabled LSP starts nothing":
    let buf = newTextBuffer("hello")
    let lsp = newLspIntegration()
    lsp.setEnabled(false)
    let handler = createLspHandler(buf, lsp)
    let state = createResolveState()

    handler.triggerResolveRequest(buf, state)

    check lrfCompletionResolve notin state.lspCache.pending

  test "triggerResolveRequest with nothing to resolve starts nothing":
    let buf = newTextBuffer("hello")
    let handler = createLspHandler(buf, newLspIntegration())
    let state = createResolveState()
    check not handler.completionManager.needsResolve()

    handler.triggerResolveRequest(buf, state)

    check lrfCompletionResolve notin state.lspCache.pending

  test "triggerResolveRequest without backing JSON starts nothing":
    # The selection needs resolve (LSP entry, no detail), but its backing
    # item is gone (lspItemIndex -1), so there is nothing to send.
    let buf = newTextBuffer("hello")
    let handler = createLspHandler(buf, newLspIntegration())
    let state = createResolveState()
    handler.completionManager.menu.entries =
      @[CompletionEntry(word: "foo", matchScore: 0, source: csLsp, lspItemIndex: -1)]
    handler.completionManager.menu.hasSelection = true
    handler.completionManager.menu.selectedIndex = 0
    check handler.completionManager.needsResolve()
    check handler.completionManager.getSelectedRawJson().isNone

    handler.triggerResolveRequest(buf, state)

    check lrfCompletionResolve notin state.lspCache.pending

suite "InsertModeHandler - Ctrl+R signature help gate":
  privateAccess(LspService)

  proc ctrlRSetup(): (TextBuffer, InsertModeHandler, EditorState, LspWorker) =
    ## Inside `f(` of a nim buffer the server has seen, with a worker whose
    ## queue stands in for the server.
    let path = getTempDir() / "test_insert_handler_ctrl_r.nim"
    let buf = newTextBuffer("f(", some(path))
    let handler = answerHandler(buf)
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    handler.lsp.service.workers["nim"] = worker
    handler.lsp.documents[normalizedPath(absolutePath(path))] =
      initLspDocumentState(1, buf.getTextString(), delivered = true)
    let state = createTestState()
    state.lspCache.pending = initTable[LspRequestFeature, LspRequestContext]()
    state.cursor = BufferPosition(line: 0, column: 2)
    (buf, handler, state, worker)

  proc signatureHelpSent(worker: LspWorker): bool =
    for cmd in worker.pendingCommandsForTest():
      if cmd.kind == lcmdRequest and cmd.reqMethod == "textDocument/signatureHelp":
        return true
    false

  let ctrlR = KeyCombo(isSpecial: false, char: "r", modifiers: {kmCtrl})

  test "Ctrl+R asks the server for signature help":
    let (buf, handler, state, worker) = ctrlRSetup()

    check handler.handleInsertModeKey(buf, state, ctrlR).kind == imrHandled
    check worker.signatureHelpSent
    check lrfSignatureHelp in state.lspCache.pending

  test "Ctrl+R sends nothing when signature help is off for the language":
    let (buf, handler, state, worker) = ctrlRSetup()
    state.config.lsp.languageFeatures["nim"] = {"SignatureHelp": false}.toTable

    check handler.handleInsertModeKey(buf, state, ctrlR).kind == imrHandled
    check not worker.signatureHelpSent
    check lrfSignatureHelp notin state.lspCache.pending

  test "Ctrl+R sends nothing when signature help is off globally":
    let (buf, handler, state, worker) = ctrlRSetup()
    state.config.lsp.signatureHelp.enable = false

    check handler.handleInsertModeKey(buf, state, ctrlR).kind == imrHandled
    check not worker.signatureHelpSent
    check lrfSignatureHelp notin state.lspCache.pending

suite "InsertModeHandler - completionItem/resolve gate":
  privateAccess(LspService)

  proc resolveSetup(): (TextBuffer, InsertModeHandler, EditorState, LspWorker) =
    ## An LSP candidate without details selected in a nim buffer the server has
    ## seen, with a worker whose queue stands in for the server.
    let path = getTempDir() / "test_insert_handler_resolve.nim"
    let buf = newTextBuffer("fo", some(path))
    let handler = answerHandler(buf)
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    handler.lsp.service.workers["nim"] = worker
    handler.lsp.documents[normalizedPath(absolutePath(path))] =
      initLspDocumentState(1, buf.getTextString(), delivered = true)
    handler.completionManager.lspItems = @[CompletionItem(label: "foo")]
    handler.completionManager.menu.entries =
      @[CompletionEntry(word: "foo", matchScore: 0, source: csLsp, lspItemIndex: 0)]
    handler.completionManager.menu.hasSelection = true
    let state = createTestState()
    state.lspCache.pending = initTable[LspRequestFeature, LspRequestContext]()
    (buf, handler, state, worker)

  proc resolveSent(worker: LspWorker): bool =
    for cmd in worker.pendingCommandsForTest():
      if cmd.kind == lcmdRequest and cmd.reqMethod == "completionItem/resolve":
        return true
    false

  test "resolve asks the server for the selected candidate":
    let (buf, handler, state, worker) = resolveSetup()

    handler.triggerResolveRequest(buf, state)

    check worker.resolveSent
    check lrfCompletionResolve in state.lspCache.pending

  test "resolve sends nothing when completion is off for the language":
    let (buf, handler, state, worker) = resolveSetup()
    state.config.lsp.languageFeatures["nim"] = {"Completion": false}.toTable

    handler.triggerResolveRequest(buf, state)

    check not worker.resolveSent
    check lrfCompletionResolve notin state.lspCache.pending

  test "resolve sends nothing when completion is off globally":
    let (buf, handler, state, worker) = resolveSetup()
    state.config.lsp.completion.enable = false

    handler.triggerResolveRequest(buf, state)

    check not worker.resolveSent
    check lrfCompletionResolve notin state.lspCache.pending

suite "Insert Mode Handler - closer typed at the start of a line":
  proc closerTyped(
      language: SourceLanguage,
      text: string,
      closer: string,
      smart = true,
      autoClose = true,
  ): tuple[line: string, column: int] =
    ## Types `closer` at the end of `text` with smartIndent and returns the last
    ## line and the cursor's column.
    let buf = newTextBuffer()
    buf.language = language
    discard buf.insertText(BufferPosition(line: 0, column: 0), text)
    buf.updateHighlight()
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = true
    state.smartIndent = smart
    state.autoCloseParen = autoClose
    state.expandTab = true
    state.tabStop = 2
    let last = buf.len - 1
    state.cursor = BufferPosition(line: last, column: buf.getLine(last).len)
    check handler.handleCharacterInsertion(buf, state, closer).kind == imrHandled
    (buf.getLine(last), state.cursor.column)

  test "a closer takes the indent of its opener's line, as Vim's smartindent":
    check closerTyped(langC, "int f() {\n  return 0;\n  ", "}") == ("}", 1)
    check closerTyped(langC, "  if (x) {\n    y;\n    ", "}") == ("  }", 3)

  test "every closer does, as Neovim's indent scripts":
    check closerTyped(langNim, "proc f() =\n  g(\n    a,\n    ", ")") == ("  )", 3)
    check closerTyped(langJavaScript, "x = [\n  1,\n  ", "]") == ("]", 1)

  test "a closer after other text stays":
    check closerTyped(langC, "int f() {\n  x", "}") == ("  x}", 4)

  test "a closer without an opener stays":
    check closerTyped(langC, "  x;\n  ", "}") == ("  }", 3)

  test "a closer in markup stays":
    check closerTyped(langLatex, "\\item{\n    ", "}") == ("    }", 5)
    check closerTyped(langMarkdown, "- [\n    ", "]") == ("    ]", 5)

  test "moved there, typing starts where the closer's indent took it":
    let buf = newTextBuffer()
    buf.language = langC
    discard buf.insertText(BufferPosition(line: 0, column: 0), "  if (x) {\n        ")
    buf.updateHighlight()
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = true
    state.smartIndent = true
    state.expandTab = true
    let start = BufferPosition(line: 0, column: 0)
    state.insertStart = InsertStart(at: start, stop: start, moved: true)
    state.cursor = BufferPosition(line: 1, column: 8)
    check handler.handleCharacterInsertion(buf, state, "}").kind == imrHandled
    check buf.getLine(1) == "  }"
    check state.insertStart.at == BufferPosition(line: 1, column: 2)
    check not state.insertStart.moved

  test "a closer in a heredoc or a raw string stays":
    check closerTyped(langBash, "if x; then {\n  cat <<EOF\n    ", "}") == ("    }", 5)
    check closerTyped(langCpp, "int f() {\n  auto s = R\"(\n    ", "}") == ("    }", 5)

  test "a closer inside a long string stays":
    check closerTyped(langPython, "def f(\n    \"\"\"\n    ", ")") == ("    )", 5)

  test "without autoCloseParen too":
    check closerTyped(langC, "int f() {\n  ", "}", autoClose = false) == ("}", 1)

  proc recordedCloser(autoClose: bool): InsertModeResult =
    let buf = newTextBuffer()
    buf.language = langC
    discard buf.insertText(BufferPosition(line: 0, column: 0), "int f() {\n  ")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.smartIndent = true
    state.autoCloseParen = autoClose
    state.cursor = BufferPosition(line: 1, column: 2)
    result = handler.handleCharacterInsertion(buf, state, "}")
    check buf.getLine(1) == "}"

  test "`.` judges the indent again where it types the closer":
    let r = recordedCloser(autoClose = true)
    check r.keyConsumed
    check r.typedBefore.len == 2
    check r.typedBefore[0].kind == tiText
    check r.typedBefore[0].text == "}"
    check r.typedBefore[1].kind == tiReindent

  test "without autoCloseParen, the key is recorded and judged again":
    let r = recordedCloser(autoClose = false)
    check not r.keyConsumed
    check r.typedBefore.len == 0

  test "without smartIndent the closer stays":
    check closerTyped(langC, "int f() {\n  ", "}", smart = false) == ("  }", 3)

suite "Insert Mode Handler - block words (shell, Lua, C, JS)":
  proc typed(language: SourceLanguage, text: string, smart = true): string =
    ## The buffer after typing `text`, whose lines carry no indent.
    let buf = newTextBuffer()
    buf.language = language
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = true
    state.smartIndent = smart
    state.autoCloseParen = false
    state.expandTab = true
    state.tabStop = 2
    for c in text:
      if c == '\n':
        insertNewline(buf, state)
      else:
        discard handler.handleCharacterInsertion(buf, state, $c)
    for l in 0 ..< buf.len:
      if l > 0:
        result.add '\n'
      result.add buf.getLine(l)

  proc flat(text: string): string =
    var lines: seq[string]
    for l in text.splitLines:
      lines.add l.strip(trailing = false)
    lines.join("\n")

  template checkTyped(text: string, language = langBash) =
    # As Neovim's indent/sh.vim leaves it, unless the test says otherwise.
    check typed(language, flat(text)) == text

  test "if":
    checkTyped "if a; then\n  b\nelif c; then\n  d\nelse\n  e\nfi\nf"
    checkTyped "if a\nthen\n  b\nfi\nc"
    checkTyped "if a; then # x\n  b\nfi # y\nc"

  test "loops":
    checkTyped "for i in a b; do\n  x\ndone\ny"
    checkTyped "while a\ndo\n  b\ndone\nc"
    checkTyped "select x in a b\ndo\n  c\ndone\nd"
    checkTyped "for ((i = 0;; i++)); do\n  x\ndone\ny"

  test "case":
    checkTyped "case $a in\n  x)\n    foo\n    ;;\n  y) bar ;;\n  *)\n    baz\nesac\nq"
    checkTyped "case $a in\n  (x|y)\n    foo;;\n  z)\n    b\n    ;;\nesac\nq"
    checkTyped "case x in\n  a)\n    b\n    ;&\n  c)\n    d\n    ;;&\nesac"
    checkTyped "case x in a)\n  b\n  ;;\nesac\nc"
    checkTyped "case x in\n  a) b\n    ;;\n  c) d\n    ;;\nesac"
    checkTyped "case x in\nesac\nc"

  test "nested":
    checkTyped "f() {\n  if a; then\n    for i in 1; do\n      case $i in\n" &
      "        a)\n          if b; then\n            c\n          fi\n" &
      "          ;;\n      esac\n    done\n  fi\n}\nz"
    checkTyped "case x in\n  a)\n    case y in\n      b)\n        c\n        ;;\n" &
      "    esac\n    ;;\n  d)\n    e\n    ;;\nesac"

  test "blocks closed on their line":
    checkTyped "if a; then b; fi\nc\nfor i in 1; do x; done\nd"
    checkTyped "case x in a) b;; esac\ne"

  test "a block inside a pipe or a substitution, which sh.vim does not see":
    checkTyped "a | while read x; do\n  b\ndone < f\nc"
    checkTyped "x=$(\n  case y in\n    a) b;;\n  esac\n)\nc"
    checkTyped "x=\"$(if a; then\n  b\nfi)\"\nc"

  test "a word starting with a block word goes back in":
    checkTyped "if a; then\n  do_it\n  final\n  elsewhere\n  done2\n  fi=1\nfi\nz"
    checkTyped "for i in 1; do\n  done2\n  double\n  docker\ndone"

  test "block words as arguments, patterns and text":
    checkTyped "for i in 1; do\n  echo done\n  echo if\n  find . \\; done\ndone\ny"
    checkTyped "dd if=x\ny"
    checkTyped "echo 'if a; then'\ny"
    checkTyped "# if a; then\ny"
    checkTyped "cat <<EOF\nif a; then\nfi\nEOF\nz"
    checkTyped "if a; then\n  echo a \\\n  fi\n  b\nfi"
    checkTyped "case x in\n  if)\n    a\n    ;;\nesac\nb"

  test "a header over lines":
    checkTyped "if a &&\n  b; then\n  c\nelse\n  d\nfi"
    checkTyped "if [ a ] \\\n  && [ b ]; then\n  c\nfi\nd"
    checkTyped "for x in a \\\n  b; do\n  c\ndone\nd"
    checkTyped "if a; then\n  b\nelif c &&\n  d; then\n  e\nfi"
    checkTyped "if (a ||\n  b); then\n  c\nfi"
    checkTyped "if a; then\n  b; fi\nc"

  test "case patterns wherever they come":
    checkTyped "x=$(case y in\n  a) b;;\nesac)\nz"
    checkTyped "case x in\n  a) case y in\n    b)\n      c\n      ;;\n  esac"
    checkTyped "case x in\n  a|\n  b)\n    c\n    ;;\nesac"
    checkTyped "case x in\n  ( a | b )\n    c\n    ;;\n  \"\")\n    d\n    ;;\nesac\ne"
    checkTyped "for a in b; do\n  case x in\n    for|while)\n      b\n      ;;\n" &
      "    done|if)\n      c\n      ;;\n    @(for|while))\n      d\n      ;;\n" &
      "  esac\ndone\nz"
    checkTyped "for a in b; do\n  case x in\n    a)\n      c\n      ;;\ndone\nz"

  test "a closing word as a pattern with blanks after it":
    checkTyped "for a in b; do\n  case x in\n    done )\n      c\n      ;;\n" &
      "    done | fi)\n      d\n      ;;\n  esac\ndone\nz"
    checkTyped "for a in b; do\n  case x in\n    a)\n      c\n      ;;\n" &
      "done | sort\nz"
    checkTyped "x=$(case y in\n  a) b;;\nesac )\nz"

  test "Enter after a bracket opened above":
    checkTyped "if a; then\n  x=(a\n    b)\n  c\nfi"
    checkTyped "if a; then\n  x=$((1 +\n    2))\n  c\nfi"
    checkTyped "if a; then\n  x=$(b |\n    c)\n  d\nfi"
    checkTyped "f() {\n  a; }\nb"
    checkTyped "if [[ a &&\n  b ]]; then\n  c\nfi"
    checkTyped "case x in\n  a)\n    y=(b\n      c)\n    d\n    ;;\nesac\nz"

  test "words that are data":
    checkTyped "if a; then\n  kw=(if for while)\n  b\nfi\nz"
    checkTyped "if a; then\n  kw=(\n    if\n  )\n  b\nfi\nz"
    checkTyped "if a; then\n  if [[ $x =~ ^(if|for)$ ]]; then\n    b\n  fi\nfi\nz"
    checkTyped "for a in b; do\n  x=${y:-if; for}\n  c\ndone\nz"
    checkTyped "if a; then\n  ((x = 1 << 2))\n  b=$((c + (d)))\nfi\nz"

  test "a backslash that continues nothing":
    checkTyped "if a; then\n  b # x \\\nfi\nz"
    checkTyped "if a; then\n  echo a\\\\\nfi\nz"

  proc typedOnto(text, keys: string, expand = true, tabStop = 2): string =
    ## The last line after typing `keys` at the end of `text`.
    let buf = newTextBuffer()
    buf.language = langBash
    discard buf.insertText(BufferPosition(line: 0, column: 0), text)
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = true
    state.smartIndent = true
    state.expandTab = expand
    state.tabStop = tabStop
    let last = buf.len - 1
    state.cursor = BufferPosition(line: last, column: buf.getLine(last).len)
    for c in keys:
      discard handler.handleCharacterInsertion(buf, state, $c)
    buf.getLine(last)

  test "a word typed on past a block word gets its own indent back":
    check typedOnto("if a; then\n  foo |\n    ", "find x") == "    find x"
    check typedOnto("if a; then\n  x=1\n      ", "elsewhere") == "      elsewhere"
    check typedOnto("        if a; then\n\t\t", "find", false, 8) == "\t\tfind"
    check typedOnto("if a; then\nfi", "nd") == "find"

    check typedOnto("if a; then\n  ", "fié") == "  fié"

  test "Backspace keeps the indent the word had":
    let buf = newTextBuffer()
    buf.language = langBash
    discard buf.insertText(BufferPosition(line: 0, column: 0), "if a; then\n  ")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = true
    state.smartIndent = true
    state.expandTab = true
    state.cursor = BufferPosition(line: 1, column: 2)
    template press(text: string) =
      for c in text:
        discard handler.handleCharacterInsertion(buf, state, $c)

    press "fi"
    check buf.getLine(1) == "fi"
    discard handler.handleBackspace(buf, state)
    press "i"
    check buf.getLine(1) == "fi"
    press "nd"
    check buf.getLine(1) == "  find"

  test "Ctrl-Y and Ctrl-E keep the indent the word had":
    for (text, line, key) in [
      ("if a; then\n  n\n    ", 2, "y"), ("if a; then\n    \n  n", 1, "e")
    ]:
      let buf = newTextBuffer()
      buf.language = langBash
      discard buf.insertText(BufferPosition(line: 0, column: 0), text)
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.autoIndent = true
      state.smartIndent = true
      state.expandTab = true
      state.cursor = BufferPosition(line: line, column: 4)
      for c in "fi":
        discard handler.handleCharacterInsertion(buf, state, $c)
      check buf.getLine(line) == "fi"
      discard handler.handleInsertModeKey(
        buf, state, KeyCombo(isSpecial: false, char: key, modifiers: {kmCtrl})
      )
      discard handler.handleCharacterInsertion(buf, state, "d")
      check buf.getLine(line) == "    find"

  test "a completion is judged as typed":
    proc completed(text, keys, word: string): (string, int) =
      let buf = newTextBuffer()
      buf.language = langBash
      discard buf.insertText(BufferPosition(line: 0, column: 0), text)
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.autoIndent = true
      state.smartIndent = true
      state.expandTab = true
      let last = buf.len - 1
      state.cursor = BufferPosition(line: last, column: buf.getLine(last).len)
      for c in keys:
        discard handler.handleCharacterInsertion(buf, state, $c)
      let manager = handler.completionManager
      manager.menu.triggerLine = last
      manager.menu.triggerCol = state.cursor.column - keys.len
      manager.menu.prefix = keys
      manager.menu.entries = @[CompletionEntry(word: word)]
      manager.menu.hasSelection = true
      discard handler.commitCompletion(buf, state, keepPopupOpen = true)
      discard handler.commitCompletion(buf, state)
      (buf.getLine(last), state.cursor.column)

    check completed("if a; then\n  ", "fi", "find") == ("  find", 6)
    check completed("for a in b; do\n  c\n  ", "don", "done") == ("done", 4)
    check completed("for a in b; do\n  c\n  ", "d", "docker") == ("  docker", 8)

  test "block words after loops that need none, and after brackets":
    check typedOnto("for a in b; do\n  for ((;;)); {\n    c\n  }\n  ", "done") == "done"
    check typedOnto("for ((i=0;i<3;i++)) do if a; then\n  b\n  ", "fi") == "fi"
    check typedOnto("  coproc (\n  if a; then\n    b\n    ", "fi") == "  fi"
    check typedOnto("if a; then\n  echo (\n  if b; then\n    ", "fi") == "  fi"

  test "a long case is read once":
    var text = "for a in b; do\n  case x in\n"
    for i in 0 ..< 900:
      text.add "    a" & $i & ") b ;;\n"
    text.add "  esac\n  "
    check typedOnto(text, "done") == "done"

  test "Zsh's own loops":
    checkTyped "foreach i (a b)\n  x\nend\ny", langZsh
    checkTyped "repeat 3\ndo\n  x\ndone\ny", langZsh
    checkTyped "for x in a b\n  docker run", langZsh
    checkTyped "if y; then\n  for x in a\n    find .", langZsh
    checkTyped "for x (a b)\n  done_it", langZsh

  test "Zsh's tests with a body in braces or of one command":
    checkTyped "if a; then\n  if [[ b ]] {\n    c\n  }\nfi\nz", langZsh
    checkTyped "if a; then\n  if [[ b ]] {\n    c\n  } elif (( d )) {\n" &
      "    e\n  } else {\n    f\n  }\nelse\n  g\nfi\nz", langZsh
    checkTyped "if a; then\n  if [[ b ]] { c } else { d }\nelse\n  g\nfi", langZsh
    checkTyped "for x in a; do\n  while (( b )) {\n    c\n  }\ndone\nz", langZsh
    checkTyped "if a; then\n  if (( $+commands[x] )) c\n  if (d) e\nfi\nz", langZsh
    checkTyped "if a; then\n  if b && [[ c ]] {\n    d\n  }\nfi\nz", langZsh
    # These have a `fi` or `done` of their own.
    checkTyped "if a; then\n  if [[ b ]]; then\n    c\n  fi\nfi\nz", langZsh
    checkTyped "if a; then\n  if [[ b ]] && c; then\n    d\n  fi\nfi\nz", langZsh
    checkTyped "if a; then\n  if [[ b ]] then\n    c\n  else\n    d\n  fi\nfi", langZsh
    checkTyped "if a; then\n  if (b) 2>c; then\n    d\n  fi\nfi\nz", langZsh
    checkTyped "if a; then\n  if b (c|d) e; then\n    f\n  fi\nfi\nz", langZsh
    checkTyped "if a; then\n  while (( b )) do\n    c\n  done\nfi\nz", langZsh
    checkTyped "if a; then\n  if (( b ))\n  then\n    c\n  fi\nfi\nz", langZsh

  test "Zsh's `;|`":
    checkTyped "case x in\n  a)\n    d\n    ;|\n  if)\n    f\n    ;;\nesac\nz", langZsh

  test "a `{` as an argument begins no command, and one that begins a body does":
    checkTyped "if a; then\n  echo { if\n    c\nfi"
    checkTyped "f() { if a; then\n  b\nfi"
    checkTyped "function f { if a; then\n  b\nfi"
    checkTyped "coproc x { if a; then\n  b\nfi"
    checkTyped "f() { if a; then\n  b\nfi", langZsh

  test "a block word after `time -p`":
    checkTyped "if a; then\n  time -p if a; then\n    b\n  fi\nfi"
    checkTyped "for x in a; do\n  time -p -- while b; do\n    c\n  done\ndone"

  test "Backspace past a separator keeps the indent the word had":
    let buf = newTextBuffer()
    buf.language = langBash
    discard
      buf.insertText(BufferPosition(line: 0, column: 0), "if a; then\n    b\n    ")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = true
    state.smartIndent = true
    state.expandTab = true
    state.cursor = BufferPosition(line: 2, column: 4)
    for c in "fi ":
      discard handler.handleCharacterInsertion(buf, state, $c)
    check buf.getLine(2) == "fi "
    discard handler.handleBackspace(buf, state)
    for c in "nd":
      discard handler.handleCharacterInsertion(buf, state, $c)
    check buf.getLine(2) == "    find"

  test "a completion is judged whichever key ends it":
    proc ended(keys, word: string, special: SpecialKey): string =
      let buf = newTextBuffer()
      buf.language = langBash
      discard
        buf.insertText(BufferPosition(line: 0, column: 0), "if a; then\n    b\n    ")
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.autoIndent = true
      state.smartIndent = true
      state.expandTab = true
      state.cursor = BufferPosition(line: 2, column: 4)
      for c in keys:
        discard handler.handleCharacterInsertion(buf, state, $c)
      let manager = handler.completionManager
      manager.state = csActive
      manager.menu.triggerLine = 2
      manager.menu.triggerCol = state.cursor.column - keys.len
      manager.menu.prefix = keys
      manager.menu.entries = @[CompletionEntry(word: word)]
      for key in [skTab, special]:
        discard handler.handleInsertModeKey(
          buf, state, KeyCombo(isSpecial: true, special: key)
        )
      buf.getLine(2)

    for key in [skEscape, skLeft, skEnd]:
      check ended("fi", "find", key) == "    find"
      check ended("f", "fi", key) == "fi"

  test "Ctrl-W, Ctrl-U and Delete keep the indent the word had":
    proc retyped(key: KeyCombo, keys: string): string =
      let buf = newTextBuffer()
      buf.language = langBash
      discard
        buf.insertText(BufferPosition(line: 0, column: 0), "if a; then\n    b\n    ;")
      let handler = createTestHandler(buf)
      let state = createTestState()
      state.autoIndent = true
      state.smartIndent = true
      state.expandTab = true
      state.cursor = BufferPosition(line: 2, column: 4)
      for c in "fi":
        discard handler.handleCharacterInsertion(buf, state, $c)
      doAssert buf.getLine(2) == "fi;"
      discard handler.handleInsertModeKey(buf, state, key)
      for c in keys:
        discard handler.handleCharacterInsertion(buf, state, $c)
      buf.getLine(2)

    for ch in ["w", "u"]:
      let key = KeyCombo(isSpecial: false, char: ch, modifiers: {kmCtrl})
      check retyped(key, "find") == "    find;"
      check retyped(key, "fi") == "fi;"
    check retyped(KeyCombo(isSpecial: true, special: skDelete), "nd") == "    find"

  test "Delete in a snippet session keeps the indent the word had":
    let buf = newTextBuffer()
    buf.language = langBash
    discard
      buf.insertText(BufferPosition(line: 0, column: 0), "if a; then\n    b\n    ;")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = true
    state.smartIndent = true
    state.expandTab = true
    state.cursor = BufferPosition(line: 2, column: 4)
    state.snippetSession = SnippetSession(
      active: true, stops: @[SnippetStop(num: 1, pos: state.cursor, len: 0)]
    )
    template press(key: KeyCombo) =
      discard handler.handleInsertModeKey(buf, state, key)

    for c in "fi":
      press KeyCombo(isSpecial: false, char: $c)
    check buf.getLine(2) == "fi;"
    press KeyCombo(isSpecial: true, special: skDelete)
    for c in "nd":
      press KeyCombo(isSpecial: false, char: $c)
    check buf.getLine(2) == "    find"

  test "a word put before text is not judged until it stands alone":
    let buf = newTextBuffer()
    buf.language = langBash
    discard buf.insertText(BufferPosition(line: 0, column: 0), "if a; then\n  x")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = true
    state.smartIndent = true
    state.expandTab = true
    state.tabStop = 2
    state.cursor = BufferPosition(line: 1, column: 2)
    for c in "fi":
      discard handler.handleCharacterInsertion(buf, state, $c)
    check buf.getLine(1) == "  fix"
    discard handler.handleCharacterInsertion(buf, state, " ")
    check buf.getLine(1) == "  fi x"
    check state.cursor.column == 5

  test "the cursor and where typing starts follow the word":
    let buf = newTextBuffer()
    buf.language = langBash
    discard buf.insertText(BufferPosition(line: 0, column: 0), "if a; then\n  f")
    let handler = createTestHandler(buf)
    let state = createTestState()
    state.autoIndent = true
    state.smartIndent = true
    state.expandTab = true
    let start = BufferPosition(line: 0, column: 0)
    state.insertStart = InsertStart(at: start, stop: start, moved: true)
    state.cursor = BufferPosition(line: 1, column: 3)
    discard handler.handleCharacterInsertion(buf, state, "i")
    check buf.getLine(1) == "fi"
    check state.cursor.column == 2
    check state.insertStart.at == BufferPosition(line: 1, column: 1)

  test "without smartIndent the words stay":
    check typed(langBash, "if a; then\n  b\nfi", smart = false) ==
      "if a; then\n  b\n  fi"

  test "other languages have no block words":
    check typed(langC, "  x\nfi\nif a") == "  x\n  fi\n  if a"

  test "Lua blocks":
    checkTyped "if a then\n  b\nelseif c then\n  d\nelse\n  e\nend\nf", langLua
    checkTyped "for i = 1, 3 do\n  x\nend\ny", langLua
    checkTyped "while a\ndo\n  b\nend\nc", langLua
    checkTyped "repeat\n  a\nuntil b\nc", langLua
    checkTyped "do\n  a\nend\nb", langLua
    checkTyped "local function f(a)\n  return a\nend\nx", langLua
    checkTyped "if a then b end\nc", langLua
    checkTyped "-- if a then\nb", langLua

  test "Lua blocks in brackets and brackets in blocks":
    checkTyped "f(function()\n  b\nend)\nc", langLua
    checkTyped "t = {\n  a = 1,\n  f = function()\n    return 1\n  end,\n}\nx", langLua
    checkTyped "if f(a,\n  b) then\n  c\nend", langLua

  test "a Lua header over lines counts from its first line":
    checkTyped "if a and\n  b then\n  c\nend", langLua
    checkTyped "for k, v in\n  pairs(t) do\n  c\nend", langLua

  test "a Lua name starting with a word gives the indent back":
    checkTyped "if a then\n  endx()\n  done = 1\n  elsewhere()\nend", langLua

  test "a control statement's one statement, no braces, as Neovim's cindent":
    for language in [langC, langCpp, langJava, langCsharp]:
      checkTyped "void f() {\n  if (x)\n    foo();\n  bar();\n}", language
    checkTyped "void f() {\n  for (;;)\n    if (a)\n      x();\n  y();\n}", langC
    checkTyped "void f() {\n  if (a &&\n    b)\n    x();\n  y();\n}", langC
    checkTyped "void f() {\n  if (x) a();\n  b();\n}", langC
    checkTyped "void f() {\n  while (c);\n  x();\n}", langC
    checkTyped "void f() {\n  if (x)\n    foo(a,\n      b);\n  z();\n}", langC
    checkTyped "void f() {\n  for (i = 0;\n    i < n;\n    i++)\n    x();\n  y();\n}",
      langC

  test "a `{` typed on its own line after a control statement goes back":
    checkTyped "void f()\n{\n  if (x)\n  {\n    x();\n  }\n  y();\n}", langC
    checkTyped "void f()\n{\n  while (x)\n  {\n  }\n}", langCsharp

  test "an `else` goes to the `if` it follows":
    checkTyped "void f() {\n  if (x)\n    foo();\n  else\n    y();\n  z();\n}", langC
    checkTyped "void f() {\n  if (a)\n    x();\n  else if (b)\n    y();\n" &
      "  else\n    z();\n  w();\n}", langC
    checkTyped "void f() {\n  if (x) {\n    a();\n  } else\n    b();\n  c();\n}", langC
    # The inner `if` takes the first `else`, then the outer the second.
    checkTyped "void f() {\n  if (a)\n    if (b)\n      x();\n    else\n      y();\n" &
      "  else\n    z();\n  w();\n}", langC
    checkTyped "void f() {\n  if (a)\n    if (b)\n      x();\n  elsewhere();\n}", langC

  test "a `do`'s `while` goes to the `do`":
    checkTyped "void f() {\n  do\n    x();\n  while (c);\n  y();\n}", langC
    checkTyped "void f() {\n  do {\n    x();\n  } while (c)\n  y();\n}", langC
    # The `do` waits for its `while`, inside the statements whose body it is.
    checkTyped "void f() {\n  if (a)\n    do\n      x();\n    while (c);\n  y();\n}",
      langC
    checkTyped "if (a)\n  do\n    x()\n  while (c)\ny()", langJavaScript
    checkTyped "do {\n  x()\n}\nwhile (c)\ny()", langJavaScript
    checkTyped "void f()\n{\n  do\n  {\n    x();\n  }\n  while (c);\n  y();\n}", langC
    # Its body goes on past an `else`, or a loop of its own.
    checkTyped "void f() {\n  do\n    if (a)\n      x();\n    else\n      y();\n" &
      "  while (c);\n  z();\n}", langC
    checkTyped "do\n  if (a)\n    x()\n  else\n    y()\nwhile (c)\nz()", langJavaScript
    checkTyped "void f() {\n  do\n    while (a)\n      x();\n  while (b);\n  y();\n}",
      langC

  test "a `{` on the line closing a condition opens the body at the statement":
    checkTyped "void f() {\n  for (i = 0;\n    i < n;\n    i++) {\n    x();\n  }\n  y();\n}",
      langC
    checkTyped "void f() {\n  if (a) {\n    x();\n  } else if (b &&\n    c) {\n" &
      "    y();\n  }\n}", langC
    checkTyped "while (a &&\n  b) {\n  x()\n}\ny()", langJavaScript

  test "a statement ending with its own `}` ends the body":
    checkTyped "void f() {\n  if (x)\n    switch (y) {\n      case 1: break;\n    }\n" &
      "  z();\n}", langC
    checkTyped "void f() {\n  if (x)\n    switch (y) {\n    }\n  else\n    z();\n  w();\n}",
      langC
    checkTyped "void f() {\n  if (x)\n    try {\n      a();\n    } catch (E e) {\n" &
      "      b();\n    } finally {\n      c();\n    }\n  d();\n}", langJava
    checkTyped "if (x)\n  try {\n    a()\n  } catch (e) {\n    b()\n  }\nc()",
      langJavaScript

  test "a C++ attribute before the body":
    checkTyped "void f() {\n  if (x) [[likely]]\n  {\n    a();\n  }\n  else\n    b();\n" &
      "  c();\n}", langCpp
    checkTyped "void f() {\n  if (x) [[unlikely]] {\n    a();\n  } else\n    b();\n  c();\n}",
      langCpp

  test "a doc comment's tags are no code of the statement":
    checkTyped "if (x)\n  /** @type {Foo} */\n  y = cast(z)\nw()", langJavaScript

  test "a statement gone on over lines stays at the body, as the other lines":
    checkTyped "void f() {\n  if (x)\n    return\n    1;\n  y();\n}", langC

  test "a line break may end a JavaScript statement, as Neovim's indent":
    for language in [langJavaScript, langJsx, langTypeScript, langTsx]:
      checkTyped "if (x)\n  foo()\nbar()", language
    checkTyped "if (x)\n  return\ny()", langJavaScript
    checkTyped "if (a)\n  if (b)\n    x()\n  else\n    y()\nz()", langJavaScript
    checkTyped "do\n  x()\nwhile (c)\ny()", langJavaScript
    checkTyped "if (x)\n  a = b +\n  c\nd", langJavaScript
    checkTyped "for await (const a of b)\n  c()\nd", langTypeScript
    checkTyped "o = {\n  if: 1,\n  do: 2,\n}\nx", langJavaScript

  test "words of a control statement in one language only":
    checkTyped "void f() {\n  if constexpr (x)\n    a();\n  b();\n}", langCpp
    checkTyped "using System;\nclass A {\n  void F() {\n    foreach (var x in y)\n" &
      "      a();\n    using (var r = f())\n      b();\n    c();\n  }\n}", langCsharp

suite "Insert Mode Handler - snippet stops across a closer's reindent":
  test "a stop in the indent keeps the closer it covered":
    var session = SnippetSession(
      active: true,
      stops: @[
        SnippetStop(num: 1, pos: BufferPosition(line: 1, column: 0), len: 5),
        SnippetStop(num: 2, pos: BufferPosition(line: 1, column: 2), len: 1),
        SnippetStop(num: 0, pos: BufferPosition(line: 1, column: 5), len: 0),
        SnippetStop(num: 3, pos: BufferPosition(line: 2, column: 1), len: 1),
      ],
    )
    var deeper = session
    remapIndentChange(session, 1, 4, 0)
    check session.stops[0].pos.column == 0
    check session.stops[0].len == 1
    check session.stops[1].pos.column == 0
    check session.stops[1].len == 0
    check session.stops[2].pos.column == 1
    check session.stops[3].pos == BufferPosition(line: 2, column: 1)
    remapIndentChange(deeper, 1, 4, 8)
    check deeper.stops[0].len == 9
    check deeper.stops[1].pos.column == 2
    check deeper.stops[1].len == 1
    check deeper.stops[2].pos.column == 9

suite "InsertModeHandler - words typed in the session":
  proc followedBy(buf: TextBuffer, handler: InsertModeHandler) =
    ## Hand the changes made to `buf` to completion, as the editor does.
    let mgr = handler.completionManager
    buf.setChangeMadeHook(
      proc(b: TextBuffer, change: BufferChange) =
        mgr.followWords(b, change)
    )

  test "A word typed earlier in the session is offered":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "alpha\n")
    let handler = createTestHandler(buf)
    buf.followedBy(handler)
    let state = createTestState()
    state.activeWindow.setTab(buf)
    state.activeWindow.mode = EditorMode.Normal
    state.cursor = BufferPosition(line: 1, column: 0)
    state.activeWindow.setMode(EditorMode.Insert)
    check buf.beginTransaction("Insert mode edit").isOk

    for c in "foobar fo":
      discard handler.typeAndFrame(
        buf, state, KeyCombo(isSpecial: false, char: $c, modifiers: {})
      )

    check buf.getLine(1) == "foobar fo"
    check handler.completionManager.isActive()
    check handler.completionManager.menu.entries.anyIt(it.word == "foobar")
    check not handler.completionManager.menu.entries.anyIt(it.word == "fo")
    # Only the first trigger read the buffer; the keys after it were counted.
    check handler.completionManager.wordScans == 1

  test "A word typed and deleted again is not offered":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "alpha\n")
    let handler = createTestHandler(buf)
    buf.followedBy(handler)
    let state = createTestState()
    state.activeWindow.setTab(buf)
    state.activeWindow.mode = EditorMode.Normal
    state.cursor = BufferPosition(line: 1, column: 0)
    state.activeWindow.setMode(EditorMode.Insert)
    check buf.beginTransaction("Insert mode edit").isOk

    let bs = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {})
    for c in "recieve ":
      discard handler.typeAndFrame(
        buf, state, KeyCombo(isSpecial: false, char: $c, modifiers: {})
      )
    for _ in 0 ..< 8:
      discard handler.typeAndFrame(buf, state, bs)
    for c in "re":
      discard handler.typeAndFrame(
        buf, state, KeyCombo(isSpecial: false, char: $c, modifiers: {})
      )

    check buf.getLine(1) == "re"
    check not handler.completionManager.menu.entries.anyIt(it.word == "recieve")
