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

## The guards LSP entry points share: LSP disabled, no file path and, for
## pollers, nothing pending. Covers the request, poll and command entry
## points; per-feature `[Lsp]` switches are tested with each feature.

import std/[unittest, tables]

import pkg/chronos

import ../src/moepkg/[editor, config, config_loader, types]
import
  ../src/moepkg/[
    editor_lsp, editor_lsp_rename, editor_hover, editor_callhierarchy,
    editor_documentlink, editor_documentsymbol, editor_selectionrange,
    editor_navigation, editor_codelens, editor_signaturehelp,
  ]
import ../src/moepkg/command_handlers/[handler_result, lsp_ops]
import ../src/moepkg/lsp/protocol/types as lspTypes

proc createTestEditor(lspEnabled: bool): Editor =
  result = newEditor(newEditorConfig(), newValidationResult())
  result.lsp.enabled = lspEnabled

proc testItem(): lspTypes.CallHierarchyItem =
  let r = lspTypes.Range(
    start: lspTypes.Position(line: 0, character: 0),
    `end`: lspTypes.Position(line: 0, character: 10),
  )
  lspTypes.CallHierarchyItem(
    name: "test",
    kind: SymbolKind.skFunction,
    uri: "file:///test.nim",
    range: r,
    selectionRange: r,
  )

type
  Request =
    tuple
      name: string
      needsPath: bool # also refuses a buffer without a file path, and says so
      run: proc(e: Editor): bool
  Poller = tuple[name: string, run: proc(e: Editor), features: set[LspRequestFeature]]

let requests: seq[Request] = @[
  (
    "startLspHover",
    false,
    proc(e: Editor): bool =
      e.startLspHover(),
  ),
  (
    "requestLspHover",
    false,
    proc(e: Editor): bool =
      e.requestLspHover(),
  ),
  (
    "requestLspCallHierarchyIncoming",
    false,
    proc(e: Editor): bool =
      e.requestLspCallHierarchyIncoming(),
  ),
  (
    "requestLspCallHierarchyOutgoing",
    false,
    proc(e: Editor): bool =
      e.requestLspCallHierarchyOutgoing(),
  ),
  (
    "requestCallHierarchyIncomingForItem",
    false,
    proc(e: Editor): bool =
      e.requestCallHierarchyIncomingForItem(testItem()),
  ),
  (
    "requestCallHierarchyOutgoingForItem",
    false,
    proc(e: Editor): bool =
      e.requestCallHierarchyOutgoingForItem(testItem()),
  ),
  (
    "startLspDocumentLinks",
    true,
    proc(e: Editor): bool =
      e.startLspDocumentLinks(),
  ),
  (
    "requestLspDocumentLinks",
    false,
    proc(e: Editor): bool =
      e.requestLspDocumentLinks(),
  ),
  (
    "startLspDocumentSymbols",
    true,
    proc(e: Editor): bool =
      e.startLspDocumentSymbols(),
  ),
  (
    "requestDocumentSymbols",
    false,
    proc(e: Editor): bool =
      e.requestDocumentSymbols(),
  ),
  (
    "startLspSelectionRange",
    false,
    proc(e: Editor): bool =
      e.startLspSelectionRange(),
  ),
  (
    "requestLspSelectionRange",
    false,
    proc(e: Editor): bool =
      e.requestLspSelectionRange(),
  ),
  (
    "requestLspGotoDefinition",
    false,
    proc(e: Editor): bool =
      e.requestLspGotoDefinition(),
  ),
  (
    "requestLspGotoDeclaration",
    false,
    proc(e: Editor): bool =
      e.requestLspGotoDeclaration(),
  ),
  (
    "requestLspReferences",
    false,
    proc(e: Editor): bool =
      e.requestLspReferences(),
  ),
  (
    "requestLspTypeDefinition",
    false,
    proc(e: Editor): bool =
      e.requestLspTypeDefinition(),
  ),
  (
    "requestLspImplementation",
    false,
    proc(e: Editor): bool =
      e.requestLspImplementation(),
  ),
  (
    "restartLspServer",
    true,
    proc(e: Editor): bool =
      e.restartLspServer(),
  ),
]

let pollers: seq[Poller] = @[
  (
    "pollLspHover",
    proc(e: Editor) =
      e.pollLspHover(),
    {lrfHover},
  ),
  (
    "pollLspCallHierarchy",
    proc(e: Editor) =
      e.pollLspCallHierarchy(),
    {
      lrfCallHierarchyPrepareIncoming, lrfCallHierarchyPrepareOutgoing,
      lrfCallHierarchyIncoming, lrfCallHierarchyOutgoing,
    },
  ),
  (
    "pollLspDocumentLinks",
    proc(e: Editor) =
      e.pollLspDocumentLinks(),
    {lrfDocumentLink},
  ),
  (
    "pollLspDocumentLinkResolve",
    proc(e: Editor) =
      e.pollLspDocumentLinkResolve(),
    {lrfDocumentLinkResolve},
  ),
  (
    "pollLspDocumentSymbols",
    proc(e: Editor) =
      e.pollLspDocumentSymbols(),
    {lrfDocumentSymbol},
  ),
  (
    "pollLspSelectionRange",
    proc(e: Editor) =
      e.pollLspSelectionRange(),
    {lrfSelectionRange},
  ),
  (
    "pollLspLocationRequest",
    proc(e: Editor) =
      e.pollLspLocationRequest(),
    LocationFeatures,
  ),
]

suite "LSP entry points - LSP disabled":
  for r in requests:
    test r.name & " returns false and says LSP is off":
      let e = createTestEditor(lspEnabled = false)

      check not r.run(e)
      check e.state.statusMessage == "LSP is not enabled"

  test "requestLspFormat returns false and says LSP is off":
    let e = createTestEditor(lspEnabled = false)

    check not waitFor e.requestLspFormat()
    check e.state.statusMessage == "LSP not enabled"

  test "refreshLspFolds says LSP is off":
    let e = createTestEditor(lspEnabled = false)

    waitFor e.refreshLspFolds()

    check e.state.statusMessage == "LSP not enabled"

  test "requestLspRename says LSP is off":
    let e = createTestEditor(lspEnabled = false)

    waitFor e.requestLspRename("renamed")

    check e.state.statusMessage == "LSP not enabled"

  test "requestLspExecuteCommand says LSP is off":
    let e = createTestEditor(lspEnabled = false)

    waitFor e.requestLspExecuteCommand("cmd")

    check e.state.statusMessage == "LSP not enabled"

  test "executeCurrentLineCodeLens says LSP is off":
    let e = createTestEditor(lspEnabled = false)

    waitFor e.executeCurrentLineCodeLens()

    check e.state.statusMessage == "LSP is not enabled"

  test "LSP rename from a key says LSP is off":
    let e = createTestEditor(lspEnabled = false)

    check e.processLspResult(
      HandlerResult(kind: hrLspRename, hrLspNewName: ""), e.activeBuffer
    )
    check e.state.statusMessage == "LSP not enabled"

suite "LSP entry points - no file path":
  for r in requests:
    if not r.needsPath:
      continue
    test r.name & " returns false and says the buffer has no path":
      let e = createTestEditor(lspEnabled = true)

      check not r.run(e)
      check e.state.statusMessage == "No file path for current buffer"

suite "LSP pollers":
  for p in pollers:
    for f in p.features:
      test p.name & " leaves a pending " & $f & " alone while LSP is off":
        # An unknown request id reads as a timeout, so a poller that skipped
        # the gate would drop the entry and report the timeout.
        let e = createTestEditor(lspEnabled = false)
        e.state.lspCache.pending[f] = LspRequestContext(requestId: 1, feature: f)

        p.run(e)

        check e.state.lspCache.pending.hasKey(f)
        check e.state.statusMessage == ""

    test p.name & " leaves other features' requests alone":
      # No poller here serves signature help.
      let e = createTestEditor(lspEnabled = true)
      e.state.lspCache.pending[lrfSignatureHelp] =
        LspRequestContext(requestId: 1, feature: lrfSignatureHelp)

      p.run(e)

      check e.state.lspCache.pending.hasKey(lrfSignatureHelp)
      check e.state.statusMessage == ""

  test "requestSignatureHelpFromLsp leaves a pending request alone while LSP is off":
    let e = createTestEditor(lspEnabled = false)
    e.state.mode = EditorMode.Insert
    e.handlerManager.insertHandler.signatureHelpManager.parenDepth = 1
    e.state.lspCache.pending[lrfSignatureHelp] =
      LspRequestContext(requestId: 1, feature: lrfSignatureHelp)

    e.requestSignatureHelpFromLsp()

    check e.state.lspCache.pending.hasKey(lrfSignatureHelp)
    check e.state.statusMessage == ""

  test "pollLspCompletion does nothing while LSP is off":
    let e = createTestEditor(lspEnabled = false)
    e.state.mode = EditorMode.Insert

    e.pollLspCompletion()

    check e.state.statusMessage == ""
