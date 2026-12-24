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

## Enter -> operate -> leave round-trips for the viewer modes, whose entry and
## exit sequences are repeated by hand per mode. Buffer-swapping viewers
## (Filer, BufferManager, BookmarkManager, References, DocumentSymbol,
## CallHierarchy) stash the origin cursor/viewport and restore it on exit;
## split-window viewers (LogViewer/LspLog, BackupManager, Config, Debug, Help,
## FileTree) open their own window over a scratch buffer and close it again.
##
## Coverage here is the paths test_editor.nim does not already have: the second
## entry copy in `processResult`'s modeTransition block, the non-quit exits, the
## LSP-driven viewers, the remaining split viewers, and nested entry.

import std/[unittest, os, options, json, importutils, tables]

import pkg/results
from std/strutils import contains

import
  ../src/moepkg/[
    editor, config, config_loader, types, lsp_service, editor_navigation,
    editor_documentsymbol, editor_callhierarchy, editor_buffers, editor_window,
    diff_viewer,
  ]
import ../src/moepkg/command_handlers/[handler_result, result_processor]
from ../src/moepkg/handler import handleKeyCombo
import vim_like_test_helper
import ../src/moepkg/buffer/core
import ../src/moepkg/lsp/protocol/types as lspTypes

const TestLines = "aaaa\nbbbb\ncccc\ndddd\neeee\nffff\ngggg\nhhhh\niiii\njjjj\n"

proc createTestEditor(): Editor =
  let config = newEditorConfig()
  let vr = newValidationResult()
  result = newEditor(config, vr)

proc editorOnFile(name: string): tuple[e: Editor, path: string] =
  ## Editor with `name` (under the temp dir) opened in the active window.
  let path = getTempDir() / name
  writeFile(path, TestLines)
  let e = createTestEditor()
  discard e.editFile(path)
  (e, path)

proc placeOrigin(e: Editor, line, column, topLine, leftCell: int) =
  ## The pre-viewer editing position that every exit path must bring back.
  let win = e.activeWindow
  win.cursor.line = line
  win.cursor.column = column
  win.viewport.topLine = topLine
  win.viewport.leftCell = leftCell

proc makeLocation(path: string, line: int): lspTypes.Location =
  lspTypes.Location(
    uri: "file://" & path,
    range: lspTypes.Range(
      start: lspTypes.Position(line: line, character: 0),
      `end`: lspTypes.Position(line: line, character: 1),
    ),
  )

proc makeCallHierarchyItem(name, uri: string, line: int): lspTypes.CallHierarchyItem =
  result.name = name
  result.kind = skFunction
  result.uri = uri
  result.range = lspTypes.Range(
    start: lspTypes.Position(line: line, character: 0),
    `end`: lspTypes.Position(line: line, character: name.len),
  )
  result.selectionRange = result.range

proc incomingCallsResponseJson(items: seq[lspTypes.CallHierarchyItem]): JsonNode =
  result = newJArray()
  for it in items:
    result.add(
      %*{
        "from": it.toJson,
        "fromRanges":
          [%*{"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 1}}],
      }
    )

proc outgoingCallsResponseJson(items: seq[lspTypes.CallHierarchyItem]): JsonNode =
  result = newJArray()
  for it in items:
    result.add(
      %*{
        "to": it.toJson,
        "fromRanges":
          [%*{"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 1}}],
      }
    )

proc documentSymbolsResponseJson(names: seq[string]): JsonNode =
  ## DocumentSymbol[] (hierarchical) wire response.
  result = newJArray()
  for i, name in names:
    let r = %*{
      "start": {"line": i, "character": 0}, "end": {"line": i, "character": name.len}
    }
    result.add(
      %*{"name": name, "kind": 12, "range": r, "selectionRange": r, "children": []}
    )

proc injectPending(
    e: Editor, feature: LspRequestFeature, requestId: int, isItemDriven = false
) =
  ## Seed lspCache.pending as if the request had just been sent, pinned to the
  ## active buffer so classifyResponse accepts. `isItemDriven` mirrors requests
  ## issued from inside a viewer, whose synthetic buffer is not in the list.
  let buf = e.activeBuffer
  e.state.lspCache.pending[feature] = LspRequestContext(
    requestId: requestId,
    feature: feature,
    bufferId: buf.id,
    contentVersion: buf.contentVersion,
    path: buf.fullPathString,
    generation: 1,
    cursorLine: -1,
    cursorCol: -1,
    validModes: {},
    blockedByOverlay: true,
    isItemDriven: isItemDriven,
  )

proc injectLspResponse(e: Editor, requestId: int, resp: JsonNode) =
  privateAccess(LspService)
  e.lsp.service.pendingResponses[requestId] = (result: some($resp), error: none(string))

suite "Viewer round-trip - Filer":
  test "hrEnterFiler + hrFilerQuit restores cursor/viewport/buffer":
    let (e, path) = editorOnFile("moe_rt_filer_transition.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 5, column = 2, topLine = 4, leftCell = 3)

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    check win.mode == EditorMode.Filer
    check win.modeState.kind == mskFiler
    check win.buffer != origBuf
    check win.cursor.line == 0
    check win.cursor.column == 0
    check win.viewport.topLine == 0
    check win.viewport.leftCell == 0

    # Operate inside the filer.
    win.cursor.line = 2
    win.viewport.topLine = 1

    discard e.processResult(HandlerResult(kind: hrFilerQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 5
    check win.cursor.column == 2
    check win.viewport.topLine == 4
    check win.viewport.leftCell == 3

  test "a bare modeTransition enters the viewer through its real entry":
    # `mode_switch` keybindings (`:nmap <key> mode_switch filer`) reach the
    # modeTransition block with nothing but a target mode. It must build the
    # listing and mode state, or the window lands in a mode its dispatcher
    # cannot serve and no key — not even `:` — gets through.
    let (e, path) = editorOnFile("moe_rt_mode_switch_entry.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 5, column = 2, topLine = 4, leftCell = 3)

    for (mode, stateKind, quitResult) in [
      (EditorMode.Filer, mskFiler, hrFilerQuit),
      (EditorMode.BufferManager, mskBufferManager, hrBufferManagerQuit),
      (EditorMode.BookmarkManager, mskBookmarkManager, hrBookmarkManagerQuit),
    ]:
      discard e.processResult(
        HandlerResult(kind: hrHandled, modeTransition: some(mode)), e.activeBuffer()
      )
      check win.mode == mode
      check win.modeState.kind == stateKind
      check win.buffer != origBuf
      check win.viewerEntry.get.returnTab == origBuf.id

      discard e.processResult(HandlerResult(kind: quitResult), e.activeBuffer())
      check win.mode == EditorMode.Normal
      check win.modeState.kind == mskNone
      check win.buffer == origBuf
      check win.viewerEntry.isNone
      check win.cursor.line == 5
      check win.viewport.leftCell == 3

  test "returning to a live viewer through previousMode does not re-enter it":
    # `v` inside a viewer sets previousMode to it, and Escape transitions back.
    # The window still holds the viewer's state, so that transition needs the
    # mode flipped — replaying the entry would open a second listing each time.
    let (e, path) = editorOnFile("moe_rt_previous_mode_reentry.txt")
    defer:
      removeFile(path)

    discard e.processResult(HandlerResult(kind: hrEnterLogViewer), e.activeBuffer())
    let viewerWin = e.activeWindow
    let windowsWithViewer = e.windowManager.windows.len

    for _ in 0 .. 1:
      discard e.processResult(
        HandlerResult(kind: hrHandled, modeTransition: some(EditorMode.Visual)),
        e.activeBuffer(),
      )
      check e.state.mode == EditorMode.Visual
      check e.state.previousMode == EditorMode.LogViewer

      discard e.processResult(
        HandlerResult(kind: hrHandled, modeTransition: some(EditorMode.LogViewer)),
        e.activeBuffer(),
      )
      check e.windowManager.windows.len == windowsWithViewer
      check e.activeWindow == viewerWin
      check e.state.mode == EditorMode.LogViewer
      check viewerWin.modeState.kind == mskLogViewer

  test "returning to a live payload-only viewer through previousMode is allowed":
    # Escape from Visual made inside References produces the same modeTransition
    # as a bare mode_switch. The window still holds the state, so it must flip
    # back, not error with "Cannot switch to X directly".
    let (e, path) = editorOnFile("moe_rt_payload_reentry.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow

    check e.handleLspLocations(
      @[makeLocation(path, 1), makeLocation(path, 3)], "References", "Reference"
    )
    check win.mode == EditorMode.References
    let refsBuf = win.buffer
    let statusBefore = e.state.statusMessage

    discard e.processResult(
      HandlerResult(kind: hrHandled, modeTransition: some(EditorMode.Visual)),
      e.activeBuffer(),
    )
    check e.state.mode == EditorMode.Visual
    check e.state.previousMode == EditorMode.References

    discard e.processResult(
      HandlerResult(kind: hrHandled, modeTransition: some(EditorMode.References)),
      e.activeBuffer(),
    )
    check e.state.mode == EditorMode.References
    check win.modeState.kind == mskReferences
    check win.buffer == refsBuf
    check e.state.statusMessage == statusBefore

  test "a mode_switch to a payload-only mode is rejected, not entered":
    # References/DocumentSymbol/CallHierarchy/DiffViewer have nothing to list
    # without an LSP response or a file pair. Entering them bare would leave
    # the window mode-set with mskNone state.
    let (e, path) = editorOnFile("moe_rt_mode_switch_reject.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow

    for mode in [
      EditorMode.References, EditorMode.DocumentSymbol, EditorMode.CallHierarchy,
      EditorMode.DiffViewer,
    ]:
      discard e.processResult(
        HandlerResult(kind: hrHandled, modeTransition: some(mode)), e.activeBuffer()
      )
      check win.mode == EditorMode.Normal
      check win.modeState.kind == mskNone

  test "hrFilerOpenFile leaves the listing buffer behind":
    # Opening a file is an exit too. The origin cursor is deliberately not
    # restored (the new file owns it), but the listing buffer must not survive.
    let (e, path) = editorOnFile("moe_rt_filer_open.txt")
    let target = getTempDir() / "moe_rt_filer_target.txt"
    writeFile(target, "target 0\ntarget 1\n")
    defer:
      removeFile(path)
      removeFile(target)
    let win = e.activeWindow
    e.placeOrigin(line = 5, column = 2, topLine = 4, leftCell = 3)

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    let filerBuf = win.buffer
    check win.modeState.kind == mskFiler

    discard e.processResult(
      HandlerResult(kind: hrFilerOpenFile, filerFilePath: target), e.activeBuffer()
    )
    check win.mode == EditorMode.Normal
    check e.state.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer != filerBuf
    check $win.buffer.fullPath.get == target

suite "Viewer round-trip - BufferManager":
  test "hrBufferManagerSelectBuffer leaves the listing buffer behind":
    let (e, path) = editorOnFile("moe_rt_bm_select_a.txt")
    let other = getTempDir() / "moe_rt_bm_select_b.txt"
    writeFile(other, "other\n")
    defer:
      removeFile(path)
      removeFile(other)
    discard e.editFile(other)
    let win = e.activeWindow
    e.placeOrigin(line = 0, column = 0, topLine = 0, leftCell = 0)

    var targetId = BufferId(0)
    for buf in e.buffers:
      if buf.fullPathString == path:
        targetId = buf.id
    check targetId != BufferId(0)

    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer())
    let listingBuf = win.buffer
    check win.modeState.kind == mskBufferManager

    discard e.processResult(
      HandlerResult(kind: hrBufferManagerSelectBuffer, selectBufferId: targetId),
      e.activeBuffer(),
    )
    check win.mode == EditorMode.Normal
    check e.state.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer != listingBuf
    check $win.buffer.fullPath.get == path

suite "Viewer round-trip - BookmarkManager":
  test "hrEnterBookmarkManager resets leftCell on entry":
    # The dead second entry copy omitted `viewport.leftCell = 0`, so a
    # horizontally scrolled window kept its offset while showing the listing.
    # The single entry point resets it and restores it on quit.
    let (e, path) = editorOnFile("moe_rt_bkm_transition.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 7, column = 3, topLine = 6, leftCell = 1)

    discard
      e.processResult(HandlerResult(kind: hrEnterBookmarkManager), e.activeBuffer())
    check win.mode == EditorMode.BookmarkManager
    check win.modeState.kind == mskBookmarkManager
    check win.buffer != origBuf
    check win.cursor.line == 0
    check win.cursor.column == 0
    check win.viewport.topLine == 0
    check win.viewport.leftCell == 0

    discard
      e.processResult(HandlerResult(kind: hrBookmarkManagerQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 7
    check win.cursor.column == 3
    check win.viewport.topLine == 6
    check win.viewport.leftCell == 1

  test "hrBookmarkManagerJump leaves the listing buffer behind":
    let (e, path) = editorOnFile("moe_rt_bkm_jump.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    let origBuf = win.buffer
    origBuf.toggleBookmark(8)
    e.placeOrigin(line = 0, column = 0, topLine = 0, leftCell = 0)

    discard
      e.processResult(HandlerResult(kind: hrEnterBookmarkManager), e.activeBuffer())
    let listingBuf = win.buffer
    check win.modeState.kind == mskBookmarkManager

    discard e.processResult(
      HandlerResult(
        kind: hrBookmarkManagerJump,
        bookmarkJumpBufferId: origBuf.id,
        bookmarkJumpLine: 8,
      ),
      e.activeBuffer(),
    )
    check win.mode == EditorMode.Normal
    check e.state.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.buffer != listingBuf
    check win.cursor.line == 8

suite "Viewer round-trip - References":
  test "handleLspLocations entry + hrReferencesQuit restores cursor/viewport/buffer":
    let (e, path) = editorOnFile("moe_rt_refs_quit.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 6, column = 1, topLine = 5, leftCell = 2)

    check e.handleLspLocations(
      @[makeLocation(path, 1), makeLocation(path, 3)], "References", "Reference"
    )
    check win.mode == EditorMode.References
    check win.modeState.kind == mskReferences
    check win.buffer != origBuf
    check win.cursor.line == 0
    check win.cursor.column == 0
    check win.viewport.topLine == 0
    check win.viewport.leftCell == 0

    # Operate inside the viewer.
    win.cursor.line = 1
    win.viewport.topLine = 1

    discard e.processResult(HandlerResult(kind: hrReferencesQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 6
    check win.cursor.column == 1
    check win.viewport.topLine == 5
    check win.viewport.leftCell == 2

  test "hrReferencesJumpTo anchors the jump list at the origin cursor":
    # Recorded from the pre-viewer position, not the listing selection, so
    # Ctrl-o returns to the editing spot.
    let (e, path) = editorOnFile("moe_rt_refs_jump.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 6, column = 1, topLine = 5, leftCell = 2)

    check e.handleLspLocations(
      @[makeLocation(path, 1), makeLocation(path, 3)], "References", "Reference"
    )
    win.cursor.line = 1

    discard e.processResult(
      HandlerResult(kind: hrReferencesJumpTo, jumpToPath: path, jumpToLine: 3),
      e.activeBuffer(),
    )
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 3
    check e.state.jumpList.list.len > 0
    check e.state.jumpList.list[^1].bufferId == origBuf.id
    check e.state.jumpList.list[^1].line == 6
    check e.state.jumpList.list[^1].column == 1

  test "hrReferencesJumpTo rejects an empty or NUL path":
    # Defense-in-depth guard for server-sourced paths: refused before any
    # viewer teardown, so neither the mode nor the jump list moves.
    let e = createTestEditor()

    discard e.processResult(
      HandlerResult(kind: hrReferencesJumpTo, jumpToPath: "", jumpToLine: 0),
      e.activeBuffer(),
    )
    check e.state.statusMessage == "Invalid reference target path"
    check e.activeWindow.mode == EditorMode.Normal
    check e.state.jumpList.list.len == 0

    discard e.processResult(
      HandlerResult(kind: hrReferencesJumpTo, jumpToPath: "bad\0path", jumpToLine: 0),
      e.activeBuffer(),
    )
    check e.state.statusMessage == "Invalid reference target path"
    check e.activeWindow.mode == EditorMode.Normal
    check e.state.jumpList.list.len == 0

suite "Viewer round-trip - DocumentSymbol":
  test "poll entry + hrDocumentSymbolQuit restores cursor/viewport/buffer":
    let (e, path) = editorOnFile("moe_rt_symbols_quit.nim")
    defer:
      removeFile(path)
    e.lsp.enabled = true
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 4, column = 2, topLine = 3, leftCell = 1)

    let reqId = 7001
    e.injectPending(lrfDocumentSymbol, reqId)
    e.injectLspResponse(reqId, documentSymbolsResponseJson(@["alpha", "beta"]))
    e.pollLspDocumentSymbols()

    check win.mode == EditorMode.DocumentSymbol
    check win.modeState.kind == mskDocumentSymbol
    check win.buffer != origBuf
    check win.cursor.line == 0
    check win.viewport.topLine == 0
    check win.viewport.leftCell == 0

    # Operate inside the viewer.
    win.cursor.line = 1
    win.viewport.topLine = 1

    discard e.processResult(HandlerResult(kind: hrDocumentSymbolQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 4
    check win.cursor.column == 2
    check win.viewport.topLine == 3
    check win.viewport.leftCell == 1

  test "hrDocumentSymbolJumpTo anchors the jump list at the origin cursor":
    let (e, path) = editorOnFile("moe_rt_symbols_jump.nim")
    defer:
      removeFile(path)
    e.lsp.enabled = true
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 4, column = 2, topLine = 3, leftCell = 1)

    let reqId = 7002
    e.injectPending(lrfDocumentSymbol, reqId)
    e.injectLspResponse(reqId, documentSymbolsResponseJson(@["alpha", "beta"]))
    e.pollLspDocumentSymbols()
    check win.modeState.kind == mskDocumentSymbol
    win.cursor.line = 1

    discard e.processResult(
      HandlerResult(kind: hrDocumentSymbolJumpTo, symbolLine: 7, symbolColumn: 0),
      e.activeBuffer(),
    )
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 7
    check e.state.jumpList.list.len > 0
    check e.state.jumpList.list[^1].line == 4
    check e.state.jumpList.list[^1].column == 2

suite "Viewer round-trip - CallHierarchy":
  test "poll entry + hrCallHierarchyQuit restores cursor/viewport/buffer":
    let (e, path) = editorOnFile("moe_rt_ch_quit.nim")
    defer:
      removeFile(path)
    e.lsp.enabled = true
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 5, column = 3, topLine = 4, leftCell = 2)

    let reqId = 7101
    e.injectPending(lrfCallHierarchyIncoming, reqId)
    e.injectLspResponse(
      reqId,
      incomingCallsResponseJson(@[makeCallHierarchyItem("caller", "file://" & path, 2)]),
    )
    e.pollLspCallHierarchy()

    check win.mode == EditorMode.CallHierarchy
    check win.modeState.kind == mskCallHierarchy
    check win.buffer != origBuf
    check win.cursor.line == 0
    check win.viewport.topLine == 0
    check win.viewport.leftCell == 0

    discard e.processResult(HandlerResult(kind: hrCallHierarchyQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 5
    check win.cursor.column == 3
    check win.viewport.topLine == 4
    check win.viewport.leftCell == 2

  test "incoming -> outgoing re-entry keeps the first origin for the quit":
    # Switching the view kind re-enters the mode: the second entry must carry
    # the origin over instead of snapshotting the listing position.
    let (e, path) = editorOnFile("moe_rt_ch_reenter.nim")
    defer:
      removeFile(path)
    e.lsp.enabled = true
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 5, column = 3, topLine = 4, leftCell = 2)

    let incomingId = 7102
    e.injectPending(lrfCallHierarchyIncoming, incomingId)
    e.injectLspResponse(
      incomingId,
      incomingCallsResponseJson(@[makeCallHierarchyItem("caller", "file://" & path, 2)]),
    )
    e.pollLspCallHierarchy()
    check win.modeState.kind == mskCallHierarchy
    win.cursor.line = 1

    let outgoingId = 7103
    e.injectPending(lrfCallHierarchyOutgoing, outgoingId, isItemDriven = true)
    e.state.lspCache.pending[lrfCallHierarchyOutgoing].viewerWindow = win
    e.injectLspResponse(
      outgoingId,
      outgoingCallsResponseJson(@[makeCallHierarchyItem("callee", "file://" & path, 4)]),
    )
    e.pollLspCallHierarchy()
    check win.modeState.kind == mskCallHierarchy
    check win.modeState.callHierarchy.viewKind == chvkOutgoing
    check win.viewerEntry.get.returnTab == origBuf.id

    discard e.processResult(HandlerResult(kind: hrCallHierarchyQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 5
    check win.cursor.column == 3
    check win.viewport.topLine == 4
    check win.viewport.leftCell == 2

  test "hrCallHierarchyJumpTo opens the target file URI":
    # The item's URI drives the jump target: a well-formed file:// URI opens
    # that file and anchors the jump list at the pre-viewer origin.
    let (e, path) = editorOnFile("moe_rt_ch_jump.nim")
    defer:
      removeFile(path)
    let targetPath = getTempDir() / "moe_rt_ch_jump_target.nim"
    writeFile(targetPath, TestLines)
    defer:
      removeFile(targetPath)
    e.lsp.enabled = true
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 5, column = 3, topLine = 4, leftCell = 2)

    let reqId = 7104
    e.injectPending(lrfCallHierarchyIncoming, reqId)
    e.injectLspResponse(
      reqId,
      incomingCallsResponseJson(
        @[makeCallHierarchyItem("caller", "file://" & targetPath, 2)]
      ),
    )
    e.pollLspCallHierarchy()
    check win.mode == EditorMode.CallHierarchy

    discard e.processResult(
      HandlerResult(
        kind: hrCallHierarchyJumpTo,
        callHierarchyJumpUri: "file://" & targetPath,
        callHierarchyJumpLine: 2,
        callHierarchyJumpColumn: 0,
      ),
      e.activeBuffer(),
    )
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer != origBuf
    check win.buffer.fullPath.isSome
    check $win.buffer.fullPath.get == targetPath
    check win.cursor.line == 2
    check e.state.jumpList.list.len > 0
    check e.state.jumpList.list[^1].line == 5
    check e.state.jumpList.list[^1].column == 3

  test "hrCallHierarchyJumpTo rejects a non-file URI":
    # Server-sourced URIs like "untitled:" must not open a buffer: the viewer
    # stays put and the refusal is surfaced in the status line.
    let (e, path) = editorOnFile("moe_rt_ch_jump_reject.nim")
    defer:
      removeFile(path)
    e.lsp.enabled = true
    let win = e.activeWindow
    e.placeOrigin(line = 5, column = 3, topLine = 4, leftCell = 2)

    let reqId = 7105
    e.injectPending(lrfCallHierarchyIncoming, reqId)
    e.injectLspResponse(
      reqId,
      incomingCallsResponseJson(
        @[makeCallHierarchyItem("caller", "untitled:Untitled-1", 0)]
      ),
    )
    e.pollLspCallHierarchy()
    check win.mode == EditorMode.CallHierarchy

    discard e.processResult(
      HandlerResult(
        kind: hrCallHierarchyJumpTo,
        callHierarchyJumpUri: "untitled:Untitled-1",
        callHierarchyJumpLine: 0,
        callHierarchyJumpColumn: 0,
      ),
      e.activeBuffer(),
    )
    check win.mode == EditorMode.CallHierarchy
    check win.modeState.kind == mskCallHierarchy
    check e.state.statusMessage.contains("non-file")

suite "Viewer round-trip - split-window viewers":
  # These modes do not swap the window buffer, so the round-trip contract is
  # about the window list: the split disappears, its scratch buffer is evicted,
  # and the origin window is active again with buffer and cursor untouched.
  proc checkSplitClosed(
      e: Editor, origWin: EditorWindow, origBuf: TextBuffer, windowsBefore: int
  ) =
    check e.windowManager.windows.len == windowsBefore
    check e.activeWindow == origWin
    check e.activeWindow.buffer == origBuf
    check e.activeWindow.cursor.line == 5
    check e.activeWindow.cursor.column == 2
    check e.activeWindow.modeState.kind == mskNone

  test "hrEnterLogViewer + hrLogViewerQuit closes the split":
    let (e, path) = editorOnFile("moe_rt_logviewer.txt")
    defer:
      removeFile(path)
    let origWin = e.activeWindow
    let origBuf = origWin.buffer
    let windowsBefore = e.windowManager.windows.len
    e.placeOrigin(line = 5, column = 2, topLine = 4, leftCell = 3)

    discard e.processResult(HandlerResult(kind: hrEnterLogViewer), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore + 1
    check e.state.mode == EditorMode.LogViewer
    check e.activeWindow.mode == EditorMode.LogViewer
    check e.activeWindow.modeState.kind == mskLogViewer
    check e.activeWindow.modeState.logViewer.contentKind == lckEditor
    let scratchId = e.activeWindow.buffer.id

    discard e.processResult(HandlerResult(kind: hrLogViewerQuit), e.activeBuffer())
    check e.state.mode == EditorMode.Normal
    e.checkSplitClosed(origWin, origBuf, windowsBefore)
    check e.bufferById(scratchId).isNone

  test "hrLspLog opens the same viewer with the LSP content kind":
    let (e, path) = editorOnFile("moe_rt_lsplog.txt")
    defer:
      removeFile(path)
    let origWin = e.activeWindow
    let origBuf = origWin.buffer
    let windowsBefore = e.windowManager.windows.len
    e.placeOrigin(line = 5, column = 2, topLine = 4, leftCell = 3)

    discard e.processResult(HandlerResult(kind: hrLspLog), e.activeBuffer())
    check e.activeWindow.modeState.kind == mskLogViewer
    check e.activeWindow.modeState.logViewer.contentKind == lckLsp

    discard e.processResult(HandlerResult(kind: hrLogViewerQuit), e.activeBuffer())
    e.checkSplitClosed(origWin, origBuf, windowsBefore)

  test "hrEnterBackupManager + hrBackupManagerQuit closes the split":
    let (e, path) = editorOnFile("moe_rt_backupmanager.txt")
    defer:
      removeFile(path)
    let origWin = e.activeWindow
    let origBuf = origWin.buffer
    let windowsBefore = e.windowManager.windows.len
    e.placeOrigin(line = 5, column = 2, topLine = 4, leftCell = 3)

    discard e.processResult(HandlerResult(kind: hrEnterBackupManager), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore + 1
    check e.state.mode == EditorMode.BackupManager
    check e.activeWindow.mode == EditorMode.BackupManager
    check e.activeWindow.modeState.kind == mskBackupManager
    let scratchId = e.activeWindow.buffer.id

    discard e.processResult(HandlerResult(kind: hrBackupManagerQuit), e.activeBuffer())
    check e.state.mode == EditorMode.Normal
    e.checkSplitClosed(origWin, origBuf, windowsBefore)
    check e.bufferById(scratchId).isNone

  test "hrConfig from Insert, then :q in Config, leaves Normal":
    # Config can be opened from Insert, which waits in the editor while Config
    # has the focus. A key in Config is Config's and ends that wait, as Vim's
    # Esc before `:q` from a window it cannot type in.
    let (e, path) = editorOnFile("moe_rt_config.txt")
    defer:
      removeFile(path)
    let origWin = e.activeWindow
    let origBuf = origWin.buffer
    let windowsBefore = e.windowManager.windows.len
    e.placeOrigin(line = 5, column = 2, topLine = 4, leftCell = 3)
    e.setMode(EditorMode.Insert)

    discard e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore + 1
    check e.state.mode == EditorMode.Config
    check e.activeWindow != origWin
    check e.activeWindow.modeState.kind == mskConfig
    check e.state.previousMode == EditorMode.Insert
    # Insert waits in the editor, not in a window, for one that can take it.
    check origWin.mode == EditorMode.Normal
    require e.state.parkedTyping.isSome
    check e.state.parkedTyping.get.mode == EditorMode.Insert
    # The split never typed, so Config does not return to Insert in it.
    check e.activeWindow.viewerEntry.get.returnMode == EditorMode.Normal

    for key in keysOf(":q<Enter>"):
      check e.handleKeyCombo(key)
    check e.state.mode == EditorMode.Normal
    check e.state.parkedTyping.isNone
    check e.windowManager.windows.len == windowsBefore
    check e.activeWindow == origWin
    check e.activeWindow.buffer == origBuf
    check e.activeWindow.modeState.kind == mskNone

  test "hrConfig from Visual ends the selection, which Config does not resume":
    let (e, path) = editorOnFile("moe_rt_config_visual.txt")
    defer:
      removeFile(path)
    let origWin = e.activeWindow
    e.setMode(EditorMode.Visual)

    discard e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
    check e.state.previousMode == EditorMode.Normal
    check origWin.mode == EditorMode.Normal

    discard e.processResult(HandlerResult(kind: hrConfigQuit), e.activeBuffer())
    check e.activeWindow == origWin
    check e.state.mode == EditorMode.Normal

  test "Config quit commands close the scratch window through the overlay":
    for commandText in [":q", ":q foo", ": q", ":quit", ":q!"]:
      checkpoint commandText
      let (e, path) = editorOnFile("moe_rt_config_command.txt")
      defer:
        removeFile(path)
      let origWin = e.activeWindow
      let origBuf = origWin.buffer
      let windowsBefore = e.windowManager.windows.len

      discard e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
      check e.state.mode == EditorMode.Config
      let scratchId = e.activeWindow.buffer.id

      check e.executeCommandOverlay(commandText) != roQuit
      check e.state.mode == EditorMode.Normal
      check e.windowManager.windows.len == windowsBefore
      check e.activeWindow == origWin
      check e.activeWindow.buffer == origBuf
      check e.bufferById(scratchId).isNone

  test "hrDebug opens the debug split and registers its auto-refresh buffer":
    # Debug has no live quit result (hrDebugViewerQuit only reaches
    # processResult defensively), so only the entry half is pinned.
    let (e, path) = editorOnFile("moe_rt_debug.txt")
    defer:
      removeFile(path)
    let windowsBefore = e.windowManager.windows.len

    discard e.processResult(HandlerResult(kind: hrDebug), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore + 1
    check e.state.mode == EditorMode.Debug
    check e.activeWindow.modeState.kind == mskDebug
    check e.state.timing.debugUpdateInterval > 0

suite "Viewers take no buffer number":
  test "each viewer opened by a command":
    # The next buffer is numbered as if the viewer had not opened.
    for kind in [
      hrEnterFiler, hrEnterBufferManager, hrEnterBookmarkManager, hrEnterLogViewer,
      hrLspLog, hrEnterHelpViewer, hrEnterBackupManager, hrEnterRecoveryManager,
      hrRecentFile, hrDebug, hrConfig, hrEnterFileTree,
    ]:
      checkpoint $kind
      let (e, path) = editorOnFile("moe_rt_number.txt")
      defer:
        removeFile(path)
      let last = e.addEmptyBuffer().id.int
      discard e.processResult(HandlerResult(kind: kind), e.activeBuffer())
      check e.activeWindow.modeState.kind != mskNone
      check e.activeBuffer.id.int < 0
      check e.activeBuffer.readOnly
      check e.addEmptyBuffer().id.int == last + 1

  test "refreshing the log takes none either":
    let (e, path) = editorOnFile("moe_rt_number_refresh.txt")
    defer:
      removeFile(path)
    let last = e.addEmptyBuffer().id.int
    discard e.processResult(HandlerResult(kind: hrEnterLogViewer), e.activeBuffer())
    require e.activeWindow.modeState.kind == mskLogViewer
    let before = e.activeBuffer
    discard e.processResult(HandlerResult(kind: hrLogViewerRefresh), e.activeBuffer())
    check e.activeWindow.modeState.kind == mskLogViewer
    check e.activeBuffer != before
    check e.activeBuffer.id.int < 0
    check e.addEmptyBuffer().id.int == last + 1

  test "the diff's two layouts":
    let state = newDiffViewerState()
    check state.createDiffTextBuffer().id.int < 0
    check state.createSideBySideTextBuffer().id.int < 0

suite "Viewer round-trip - FileTree":
  test "hrEnterFileTree + hrFileTreeQuit drops the window and its fixed width":
    # clearModeState releases the window's fixedWidth for FileTree; a shared
    # exit helper must keep doing it or the layout reserves the column forever.
    let (e, path) = editorOnFile("moe_rt_filetree_quit.txt")
    defer:
      removeFile(path)
    let origWin = e.activeWindow
    let origBuf = origWin.buffer
    let windowsBefore = e.windowManager.windows.len

    discard e.processResult(HandlerResult(kind: hrEnterFileTree), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore + 1
    # The sidebar takes the focus, which hrFileTreeQuit acts on.
    let treeWin = e.activeWindow
    check treeWin.mode == EditorMode.FileTree
    check treeWin.modeState.kind == mskFileTree
    check treeWin.fixedWidth.isSome

    discard e.processResult(HandlerResult(kind: hrFileTreeQuit), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore
    check treeWin.modeState.kind == mskNone
    check treeWin.fixedWidth.isNone
    check e.activeWindow == origWin
    check e.activeWindow.buffer == origBuf

  test "hrEnterFileTree twice toggles the sidebar back off":
    let (e, path) = editorOnFile("moe_rt_filetree_toggle.txt")
    defer:
      removeFile(path)
    let windowsBefore = e.windowManager.windows.len

    discard e.processResult(HandlerResult(kind: hrEnterFileTree), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore + 1

    discard e.processResult(HandlerResult(kind: hrEnterFileTree), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore
    for win in e.windowManager.windows:
      check win.mode != EditorMode.FileTree
      check win.modeState.kind != mskFileTree

suite "Viewer round-trip - nested entry":
  test "entering a second viewer from inside one keeps the editing buffer":
    # enterViewerMode tears a live viewer down before taking its own snapshot,
    # so the stashed original is the file buffer and never the outer listing.
    let (e, path) = editorOnFile("moe_rt_nested_entry.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    let origBuf = win.buffer
    e.placeOrigin(line = 5, column = 2, topLine = 4, leftCell = 3)

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    let filerBuf = win.buffer
    check filerBuf != origBuf

    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer())
    check win.modeState.kind == mskBufferManager
    check win.viewerEntry.get.returnTab == origBuf.id

    discard e.processResult(HandlerResult(kind: hrBufferManagerQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    # The origin captured by the outer viewer survives the hand-off.
    check win.cursor.line == 5
    check win.cursor.column == 2
    check win.viewport.topLine == 4
    check win.viewport.leftCell == 3

  test "a split viewer opened from inside one leaves the origin window usable":
    # A split takes a *new* window, so the viewer live in the origin window is
    # none of its business. Tearing that one down would reset its mode state
    # while its mode stayed put, and every key afterwards would be rejected.
    let (e, path) = editorOnFile("moe_rt_split_over_inplace.txt")
    defer:
      removeFile(path)
    let originWin = e.activeWindow

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    check originWin.modeState.kind == mskFiler
    let filerBuf = originWin.buffer

    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    check e.activeWindow != originWin
    check originWin.mode == EditorMode.Filer
    check originWin.modeState.kind == mskFiler
    check originWin.buffer == filerBuf

    discard e.processResult(HandlerResult(kind: hrHelpViewerQuit), e.activeBuffer())
    check e.activeWindow == originWin
    check e.state.mode == EditorMode.Filer
    check e.activeWindow.modeState.kind == mskFiler

  test "a viewer entered in place restores the wrap sub-line it displaced":
    let (e, path) = editorOnFile("moe_rt_wrap_offset.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    e.placeOrigin(line = 5, column = 2, topLine = 4, leftCell = 3)
    win.viewport.topWrapOffset = 2

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    check win.viewport.topWrapOffset == 0

    discard e.processResult(HandlerResult(kind: hrFilerQuit), e.activeBuffer())
    check win.viewport.topLine == 4
    check win.viewport.topWrapOffset == 2

  test "the filer resolves its directory from the file, not the outer listing":
    # The buffer live in the window is the outer viewer's generated listing and
    # has no file path; the directory must come from the file underneath it.
    let (e, path) = editorOnFile("moe_rt_filer_start_path.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow

    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer())
    check win.buffer.fullPath.isNone

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    check win.modeState.kind == mskFiler
    check win.modeState.filer.currentPath == parentDir(path)

  test "an in-place viewer opened from a split one takes over the window left":
    # Tearing the split viewer down closes the window it was showing in, so the
    # in-place entry has to land on the window that survived. Writing it to the
    # closed one leaves the survivor mode-set with mskNone state, and every key
    # afterwards — `:` included — is rejected.
    let (e, path) = editorOnFile("moe_rt_inplace_over_split.txt")
    defer:
      removeFile(path)
    let originWin = e.activeWindow

    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    check e.windowManager.windows.len == 2
    check e.activeWindow != originWin

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    check e.windowManager.windows.len == 1
    check e.activeWindow == originWin
    check e.state.mode == EditorMode.Filer
    check originWin.mode == EditorMode.Filer
    check originWin.modeState.kind == mskFiler
    # Resolved from the file under the split, not from the help listing.
    check originWin.modeState.filer.currentPath == parentDir(path)

  test "hrEnterTerminal from an in-place viewer tears the viewer down first":
    # Otherwise the stranded viewerEntry leaks into the next viewer entry as
    # its origin, losing the file underneath.
    let (e, path) = editorOnFile("moe_rt_terminal_over_filer.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    let originBuf = win.buffer

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    check win.modeState.kind == mskFiler
    check win.viewerEntry.isSome
    check win.viewerEntry.get.returnTab == originBuf.id

    discard e.processResult(
      HandlerResult(kind: hrEnterTerminal, enterTerminalCommand: "true"),
      e.activeBuffer(),
    )
    check win.viewerEntry.isNone

suite "Viewer round-trip - teardown records":
  test "an overlay over a split viewer keeps that viewer's placement record":
    # The DiffViewer holds the BackupManager underneath it. Its own teardown
    # must not consume the backup manager's placement record, or the split can
    # never be closed.
    let (e, path) = editorOnFile("moe_rt_overlay_record.txt")
    defer:
      removeFile(path)
    let origWin = e.activeWindow
    let origBuf = origWin.buffer
    let windowsBefore = e.windowManager.windows.len
    let buffersBefore = e.buffers.len
    e.placeOrigin(line = 5, column = 2, topLine = 4, leftCell = 3)

    discard e.processResult(HandlerResult(kind: hrEnterBackupManager), e.activeBuffer())
    let viewerWin = e.activeWindow
    check viewerWin.viewerEntry.isSome

    # Same entry hrBackupManagerOpenDiff performs, without needing a real
    # backup on disk.
    viewerWin.setView(newTextBuffer("diff"))
    viewerWin.modeState = ModeState(
      kind: mskDiffViewer,
      diffViewer: initDiffViewerState(path, path),
      diffReturn: viewerWin.modeState.backupManager,
    )
    e.setMode(EditorMode.DiffViewer)

    discard e.processResult(HandlerResult(kind: hrDiffViewerQuit), e.activeBuffer())
    check e.activeWindow.mode == EditorMode.BackupManager
    check viewerWin.viewerEntry.isSome

    discard e.processResult(HandlerResult(kind: hrBackupManagerQuit), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore
    check e.activeWindow == origWin
    check e.activeWindow.buffer == origBuf
    check e.buffers.len == buffersBefore

  test "a split viewer registers no buffer, even across a regenerated listing":
    let (e, path) = editorOnFile("moe_rt_refresh_orphan.txt")
    defer:
      removeFile(path)
    let windowsBefore = e.windowManager.windows.len
    let buffersBefore = e.buffers.len

    discard e.processResult(HandlerResult(kind: hrEnterLogViewer), e.activeBuffer())
    let scratchId = e.activeWindow.buffer.id
    check e.bufferById(scratchId).isNone
    check e.buffers.len == buffersBefore

    discard e.processResult(HandlerResult(kind: hrLogViewerRefresh), e.activeBuffer())
    check e.activeWindow.buffer.id != scratchId

    discard e.processResult(HandlerResult(kind: hrLogViewerQuit), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore
    check e.buffers.len == buffersBefore

  test "hrDebugViewerQuit closes the debug split":
    let (e, path) = editorOnFile("moe_rt_debug_quit.txt")
    defer:
      removeFile(path)
    let origWin = e.activeWindow
    let windowsBefore = e.windowManager.windows.len
    let buffersBefore = e.buffers.len

    discard e.processResult(HandlerResult(kind: hrDebug), e.activeBuffer())
    check e.activeWindow.modeState.kind == mskDebug
    let scratchId = e.activeWindow.buffer.id

    discard e.processResult(HandlerResult(kind: hrDebugViewerQuit), e.activeBuffer())
    check e.windowManager.windows.len == windowsBefore
    check e.activeWindow == origWin
    check e.state.mode == EditorMode.Normal
    check e.bufferById(scratchId).isNone
    check e.buffers.len == buffersBefore

suite "Viewer round-trip - tab identity":
  test "a listing is a view swap, so the window stays on its tab":
    # Regression: which tab a window was on used to be guessed from
    # `originalBuffer`, so every consumer (tab line, `:bd`, `:bnext`, terminal
    # teardown) had to re-derive it and could disagree.
    let (e, path) = editorOnFile("moe_rt_tab_identity.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    let origBuf = win.buffer

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    check win.buffer != origBuf # the listing is up
    check win.tabBufferId == origBuf.id
    check e.tabBuffer(win) == origBuf

    discard e.processResult(HandlerResult(kind: hrFilerQuit), e.activeBuffer())
    check win.tabBufferId == origBuf.id
    check e.tabBuffer(win) == origBuf

  test "a listing refresh keeps the tab too":
    let (e, path) = editorOnFile("moe_rt_tab_identity_refresh.txt")
    defer:
      removeFile(path)
    let win = e.activeWindow
    let origBuf = win.buffer

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    let firstListing = win.buffer

    # What `processResult` does after a filer state change (enterDirectory,
    # toggleHidden): rebuild the listing into the window.
    win.modeState.filer.needsBufferRefresh = true
    discard e.processResult(HandlerResult(kind: hrHandled), e.activeBuffer())

    check win.buffer != firstListing
    check win.tabBufferId == origBuf.id

  test "deleting the tab under a live viewer moves the tab, not the view":
    # `:bd {number}` typed from inside a viewer can delete the buffer the window
    # is parked on while the listing stays up. The window has to end up on the
    # successor tab, and the viewer's exit has to restore that buffer rather
    # than the deleted one.
    let (e, pathA) = editorOnFile("moe_rt_tab_identity_bd_a.txt")
    let pathB = getTempDir() / "moe_rt_tab_identity_bd_b.txt"
    writeFile(pathB, TestLines)
    defer:
      removeFile(pathA)
      removeFile(pathB)

    let win = e.activeWindow
    let bufA = win.buffer
    discard e.editFile(pathB)
    let bufB = e.activeBuffer()
    check bufA != bufB
    check e.tryActivateBuffer(bufA.id).isOk
    check win.buffer == bufA

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    let listing = win.buffer
    check win.tabBufferId == bufA.id

    check e.deleteBufferByArg($bufA.id.int).isOk

    check e.bufferById(bufA.id).isNone
    check win.buffer == listing # the viewer is untouched
    check win.tabBufferId == bufB.id

    discard e.processResult(HandlerResult(kind: hrFilerQuit), e.activeBuffer())
    check win.buffer == bufB
    check win.tabBufferId == bufB.id

suite "Host command interception":
  test "consumed help aliases keep the editor open and queue parsed requests":
    let (e, path) = editorOnFile("moe_rt_host_help.txt")
    defer:
      removeFile(path)
    let origWin = e.activeWindow
    let origBuf = e.activeBuffer()
    check e.addCommandAlias("h", claHelp).isOk
    e.hostCommandFilter = proc(hostEditor: Editor, command: ParsedCommand): bool =
      command.action == claHelp

    check e.executeCommandOverlay(":help overview") != roQuit
    check e.executeCommandOverlay(":h keys") != roQuit
    check e.state.mode == EditorMode.Normal
    check e.activeWindow == origWin
    check e.activeBuffer() == origBuf
    let first = e.takeHostCommandRequest()
    let second = e.takeHostCommandRequest()
    check first.isSome
    check second.isSome
    if first.isSome and second.isSome:
      check first.get.action == claHelp
      check first.get.args == @["overview"]
      check first.get.rawText == ":help overview"
      check second.get.action == claHelp
      check second.get.args == @["keys"]
      check second.get.rawText == ":h keys"
    check e.takeHostCommandRequest().isNone

  test "interception happens before mutating or rejecting a command":
    let (e, path) = editorOnFile("moe_rt_host_commands.txt")
    defer:
      removeFile(path)
    let originalText = e.activeBuffer().getTextString()
    e.hostCommandFilter = proc(hostEditor: Editor, command: ParsedCommand): bool =
      command.action in {claDeleteLines, claUnknown}

    check e.executeCommandOverlay(":d") != roQuit
    check e.activeBuffer().getTextString() == originalText
    check e.executeCommandOverlay(":hostaction arg") != roQuit
    let deleted = e.takeHostCommandRequest()
    let custom = e.takeHostCommandRequest()
    check deleted.isSome
    check custom.isSome
    if deleted.isSome and custom.isSome:
      check deleted.get.action == claDeleteLines
      check custom.get.action == claUnknown
      check custom.get.rawText == ":hostaction arg"
      check custom.get.args == @["arg"]
    check e.takeHostCommandRequest().isNone

  test "declined commands still execute normally":
    let (e, path) = editorOnFile("moe_rt_host_passthrough.txt")
    defer:
      removeFile(path)
    e.hostCommandFilter = proc(hostEditor: Editor, command: ParsedCommand): bool =
      false

    check e.executeCommandOverlay(":d") != roQuit
    check e.activeBuffer().getLine(0) == "bbbb"
    check e.takeHostCommandRequest().isNone
