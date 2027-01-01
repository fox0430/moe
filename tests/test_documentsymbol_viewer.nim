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
import ../src/moepkg/[buffer, documentsymbol_viewer]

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

proc makeSymbolInformation(
    name: string,
    kind: SymbolKind,
    uri: string,
    line: int,
    col: int,
    containerName: Option[string] = none(string),
): lspTypes.SymbolInformation =
  ## Helper to create a SymbolInformation for testing
  result.name = name
  result.kind = kind
  result.location = lspTypes.Location(
    uri: uri,
    range: lspTypes.Range(
      start: lspTypes.Position(line: line, character: col),
      `end`: lspTypes.Position(line: line, character: col + name.len),
    ),
  )
  result.containerName = containerName

suite "DocumentSymbolViewer - symbolKindToString":
  test "Function kind":
    check symbolKindToString(skFunction) == "Func"

  test "Class kind":
    check symbolKindToString(skClass) == "Class"

  test "Method kind":
    check symbolKindToString(skMethod) == "Method"

  test "Variable kind":
    check symbolKindToString(skVariable) == "Var"

  test "Constant kind":
    check symbolKindToString(skConstant) == "Const"

  test "Struct kind":
    check symbolKindToString(skStruct) == "Struct"

  test "Enum kind":
    check symbolKindToString(skEnum) == "Enum"

  test "Interface kind":
    check symbolKindToString(skInterface) == "Iface"

  test "Module kind":
    check symbolKindToString(skModule) == "Mod"

  test "Constructor kind":
    check symbolKindToString(skConstructor) == "Ctor"

suite "DocumentSymbolViewer - symbolKindToIcon":
  test "Function icon":
    check symbolKindToIcon(skFunction) == "f"

  test "Method icon":
    check symbolKindToIcon(skMethod) == "f"

  test "Class icon":
    check symbolKindToIcon(skClass) == "c"

  test "Struct icon":
    check symbolKindToIcon(skStruct) == "c"

  test "Interface icon":
    check symbolKindToIcon(skInterface) == "i"

  test "Variable icon":
    check symbolKindToIcon(skVariable) == "v"

  test "Field icon":
    check symbolKindToIcon(skField) == "v"

  test "Property icon":
    check symbolKindToIcon(skProperty) == "v"

  test "Constant icon":
    check symbolKindToIcon(skConstant) == "C"

  test "Enum icon":
    check symbolKindToIcon(skEnum) == "e"

  test "EnumMember icon":
    check symbolKindToIcon(skEnumMember) == "e"

  test "Module icon":
    check symbolKindToIcon(skModule) == "m"

  test "Namespace icon":
    check symbolKindToIcon(skNamespace) == "m"

  test "Package icon":
    check symbolKindToIcon(skPackage) == "m"

  test "Constructor icon":
    check symbolKindToIcon(skConstructor) == "+"

  test "Other kinds return dash":
    check symbolKindToIcon(skFile) == "-"
    check symbolKindToIcon(skNull) == "-"
    check symbolKindToIcon(skBoolean) == "-"

suite "DocumentSymbolViewer - newDocumentSymbolViewerState with hierarchical symbols":
  test "Create state with single symbol":
    let symbols = @[makeDocumentSymbol("myFunc", skFunction, 10, 0)]
    let result = lspTypes.DocumentSymbolResult(isHierarchical: true, symbols: symbols)
    let state = newDocumentSymbolViewerState(result, "/path/to/file.nim")

    check state.items.len == 1
    check state.items[0].name == "myFunc"
    check state.items[0].kind == skFunction
    check state.items[0].line == 10
    check state.items[0].column == 0
    check state.items[0].depth == 0
    check state.filePath == "/path/to/file.nim"

  test "Create state with nested symbols":
    let childSymbols = @[
      makeDocumentSymbol("method1", skMethod, 5, 4),
      makeDocumentSymbol("method2", skMethod, 10, 4),
    ]
    let parentSymbol =
      makeDocumentSymbol("MyClass", skClass, 0, 0, children = some(childSymbols))
    let result =
      lspTypes.DocumentSymbolResult(isHierarchical: true, symbols: @[parentSymbol])
    let state = newDocumentSymbolViewerState(result, "/path/to/file.nim")

    check state.items.len == 3
    check state.items[0].name == "MyClass"
    check state.items[0].depth == 0
    check state.items[1].name == "method1"
    check state.items[1].depth == 1
    check state.items[2].name == "method2"
    check state.items[2].depth == 1

  test "Create state with deeply nested symbols":
    let grandchildSymbols = @[makeDocumentSymbol("innerFunc", skFunction, 10, 8)]
    let childSymbols = @[
      makeDocumentSymbol(
        "nestedClass", skClass, 5, 4, children = some(grandchildSymbols)
      )
    ]
    let parentSymbol =
      makeDocumentSymbol("OuterClass", skClass, 0, 0, children = some(childSymbols))
    let result =
      lspTypes.DocumentSymbolResult(isHierarchical: true, symbols: @[parentSymbol])
    let state = newDocumentSymbolViewerState(result, "/path/to/file.nim")

    check state.items.len == 3
    check state.items[0].name == "OuterClass"
    check state.items[0].depth == 0
    check state.items[1].name == "nestedClass"
    check state.items[1].depth == 1
    check state.items[2].name == "innerFunc"
    check state.items[2].depth == 2

  test "Create state with empty symbols":
    let result = lspTypes.DocumentSymbolResult(isHierarchical: true, symbols: @[])
    let state = newDocumentSymbolViewerState(result, "/path/to/file.nim")

    check state.items.len == 0

  test "Create state with symbol that has detail":
    let symbols = @[
      makeDocumentSymbol(
        "myFunc", skFunction, 0, 0, detail = some("proc(a: int): string")
      )
    ]
    let result = lspTypes.DocumentSymbolResult(isHierarchical: true, symbols: symbols)
    let state = newDocumentSymbolViewerState(result, "/path/to/file.nim")

    check state.items[0].detail == "proc(a: int): string"

suite "DocumentSymbolViewer - newDocumentSymbolViewerState with SymbolInformation":
  test "Create state with flat symbol information":
    let infos = @[
      makeSymbolInformation("func1", skFunction, "file:///test.nim", 0, 0),
      makeSymbolInformation("func2", skFunction, "file:///test.nim", 10, 0),
    ]
    let result =
      lspTypes.DocumentSymbolResult(isHierarchical: false, symbolInfos: infos)
    let state = newDocumentSymbolViewerState(result, "/path/to/file.nim")

    check state.items.len == 2
    check state.items[0].name == "func1"
    check state.items[0].depth == 0
    check state.items[1].name == "func2"
    check state.items[1].depth == 0

  test "Create state with symbol information that has containerName":
    let infos = @[
      makeSymbolInformation(
        "myMethod", skMethod, "file:///test.nim", 5, 4, containerName = some("MyClass")
      )
    ]
    let result =
      lspTypes.DocumentSymbolResult(isHierarchical: false, symbolInfos: infos)
    let state = newDocumentSymbolViewerState(result, "/path/to/file.nim")

    check state.items[0].detail == "MyClass"

suite "DocumentSymbolViewer - formatLine":
  test "Format line without detail":
    let item = SymbolItem(
      name: "myFunc", kind: skFunction, line: 9, column: 0, detail: "", depth: 0
    )
    let line = formatLine(item)

    check line == "[f] myFunc :10"

  test "Format line with detail":
    let item = SymbolItem(
      name: "myFunc",
      kind: skFunction,
      line: 9,
      column: 0,
      detail: "proc(a: int): string",
      depth: 0,
    )
    let line = formatLine(item)

    check line == "[f] myFunc (proc(a: int): string) :10"

  test "Format line with indentation":
    let item = SymbolItem(
      name: "method", kind: skMethod, line: 4, column: 4, detail: "", depth: 2
    )
    let line = formatLine(item)

    check line == "    [f] method :5"

  test "Format line with class icon":
    let item = SymbolItem(
      name: "MyClass", kind: skClass, line: 0, column: 0, detail: "", depth: 0
    )
    let line = formatLine(item)

    check line == "[c] MyClass :1"

suite "DocumentSymbolViewer - entryAt + formatLine":
  test "Get formatted line at valid index":
    let symbols = @[
      makeDocumentSymbol("foo", skFunction, 0, 0),
      makeDocumentSymbol("bar", skFunction, 10, 5),
    ]
    let result = lspTypes.DocumentSymbolResult(isHierarchical: true, symbols: symbols)
    let state = newDocumentSymbolViewerState(result, "/path/to/file.nim")

    check state.entryAt(1).get.formatLine == "[f] bar :11"

suite "DocumentSymbolViewer - createDocumentSymbolTextBuffer":
  test "a row for each symbol, whatever the server puts in its texts":
    let symbols = @[
      makeDocumentSymbol("a\nb", skFunction, 0, 0, detail = some("int\n  x")),
      makeDocumentSymbol("c", skFunction, 3, 0),
    ]
    let result = lspTypes.DocumentSymbolResult(isHierarchical: true, symbols: symbols)
    let buf = newDocumentSymbolViewerState(result, "/path/to/file.nim")
      .createDocumentSymbolTextBuffer()

    check buf.len == 2
    check buf.getLine(0) == "[f] a b (int   x) :1"
    check buf.getLine(1) == "[f] c :4"
    check buf.displayName == some("/path/to/file.nim")
    check buf.readOnly

  test "entryAt has nothing past the rows":
    let state = DocumentSymbolViewerState(items: @[SymbolItem(name: "a")])
    check state.entryAt(-1).isNone
    check state.entryAt(1).isNone
