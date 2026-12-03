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
import ../src/moepkg/[documentsymbol_viewer, key_bindings]
import ../src/moepkg/command_handlers/documentsymbol_handler

proc makeDocumentSymbol(
    name: string,
    kind: SymbolKind,
    line: int,
    col: int,
    detail: Option[string] = none(string),
    children: Option[seq[lspTypes.DocumentSymbol]] = none(seq[lspTypes.DocumentSymbol]),
): lspTypes.DocumentSymbol =
  ## Helper to create a DocumentSymbol for testing
  result.name = name
  result.kind = kind
  result.detail = detail
  result.range = lspTypes.Range(
    start: lspTypes.Position(line: line, character: col),
    `end`: lspTypes.Position(line: line + 5, character: col + name.len),
  )
  result.selectionRange = lspTypes.Range(
    start: lspTypes.Position(line: line, character: col),
    `end`: lspTypes.Position(line: line, character: col + name.len),
  )
  result.children = children

proc createTestState(symbolCount: int = 3): DocumentSymbolViewerState =
  ## Create a test state with multiple symbols
  var symbols: seq[lspTypes.DocumentSymbol] = @[]
  for i in 0 ..< symbolCount:
    symbols.add(makeDocumentSymbol("func" & $i, skFunction, i * 10, 0))
  let symResult = lspTypes.DocumentSymbolResult(isHierarchical: true, symbols: symbols)
  newDocumentSymbolViewerState(symResult, "/path/to/file.nim")

proc createEmptyState(): DocumentSymbolViewerState =
  ## Create a test state with no symbols
  let symResult = lspTypes.DocumentSymbolResult(isHierarchical: true, symbols: @[])
  newDocumentSymbolViewerState(symResult, "/path/to/file.nim")

proc charKeyCombo(ch: string): KeyCombo =
  ## Create a simple character key combo
  KeyCombo(isSpecial: false, char: ch, modifiers: {})

proc specialKeyCombo(key: SpecialKey): KeyCombo =
  ## Create a special key combo
  KeyCombo(isSpecial: true, special: key, modifiers: {})

suite "DocumentSymbolViewerState - waitingForG initial value":
  test "fresh DocumentSymbolViewerState has waitingForG reset":
    let state = createTestState()

    check state.waitingForG == false

suite "documentsymbol_handler: handleDocumentSymbolModeKey - Quit commands":
  test "Escape key quits":
    let state = createTestState()
    let keyCombo = specialKeyCombo(skEscape)

    let result = handleDocumentSymbolModeKey(state, 10, keyCombo)

    check result.kind == dsvrQuit

  test "'q' key quits":
    let state = createTestState()
    let keyCombo = charKeyCombo("q")

    let result = handleDocumentSymbolModeKey(state, 10, keyCombo)

    check result.kind == dsvrQuit

suite "documentsymbol_handler: handleDocumentSymbolModeKey - Command mode":
  test "':' key enters command mode":
    let state = createTestState()
    let keyCombo = charKeyCombo(":")

    let result = handleDocumentSymbolModeKey(state, 10, keyCombo)

    check result.kind == dsvrEnterCommand

suite "documentsymbol_handler: handleDocumentSymbolModeKey - Navigation with j/k":
  test "'j' key moves down":
    let state = createTestState()
    state.selectedIndex = 0
    let keyCombo = charKeyCombo("j")

    let result = handleDocumentSymbolModeKey(state, 10, keyCombo)

    check result.kind == dsvrHandled
    check state.selectedIndex == 1

suite "documentsymbol_handler: handleDocumentSymbolModeKey - Enter key":
  test "Enter key jumps to selected symbol":
    let state = createTestState()
    state.selectedIndex = 1
    let keyCombo = specialKeyCombo(skEnter)

    let result = handleDocumentSymbolModeKey(state, 10, keyCombo)

    check result.kind == dsvrJumpToSymbol
    check result.targetItem.name == "func1"
    check result.targetItem.line == 10

  test "Enter key with empty state returns error":
    let state = createEmptyState()
    let keyCombo = specialKeyCombo(skEnter)

    let result = handleDocumentSymbolModeKey(state, 10, keyCombo)

    check result.kind == dsvrError
    check result.errorMessage == "No symbol selected"

suite "documentsymbol_handler: handleDocumentSymbolModeKey - Unhandled keys":
  test "Unknown character key returns unhandled":
    let state = createTestState()
    let keyCombo = charKeyCombo("x")

    let result = handleDocumentSymbolModeKey(state, 10, keyCombo)

    check result.kind == dsvrUnhandled
