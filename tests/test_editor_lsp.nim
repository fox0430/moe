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

## Tests for editor_lsp.nim

import
  std/[unittest, os, options, strutils, tables, importutils, json, unicode, tempfiles]

import pkg/[chronos, results]

import
  ../src/moepkg/
    [editor, buffer, config, config_loader, message_log, types, completion, highlight]
import ../src/moepkg/path_key
import ../src/moepkg/editor_lsp {.all.}
import ../src/moepkg/editor_lsp_rename {.all.}
import ../src/moepkg/[editor_buffers, editor_substitute]
import ../src/moepkg/command_line/substitute_parser
import ../src/moepkg/lsp_integration {.all.}
import ../src/moepkg/lsp_service
import ../src/moepkg/lsp/protocol/types as lspTypes
import ../src/moepkg/types/lsp_integration_types {.all.}

privateAccess(LspDocumentState)

proc syncedStatus(lsp: LspIntegration, buffer: TextBuffer): SyncVerdict =
  ## Frame sync with verdict.
  lsp.syncAndJudge(buffer, forceRetry = false, mayRestart = false)

proc createTestEditor(): Editor =
  ## Create a minimal editor for testing
  let config = newEditorConfig()
  let vr = newValidationResult()
  result = newEditor(config, vr)

proc syncMemo(e: Editor, buf: TextBuffer): Option[LspSyncAttempt] =
  ## Sync memo for this buffer only.
  if buf.fullPath.isNone:
    return none(LspSyncAttempt)
  let path = canonicalPath(buf.fullPath.get)
  if path notin e.lsp.documents:
    return none(LspSyncAttempt)
  result = e.lsp.documents[path].attempt
  if result.isSome and result.get.bufferId != buf.id:
    return none(LspSyncAttempt)

proc syncedVersion(e: Editor, buf: TextBuffer): int =
  let memo = e.syncMemo(buf)
  if memo.isSome: memo.get.contentVersion else: 0

proc hasSyncRecord(e: Editor, buf: TextBuffer): bool =
  e.syncMemo(buf).isSome

proc markDelivered(e: Editor, path: string) =
  ## Mark didOpen as delivered for tests.
  e.lsp.documents[path].delivered = true
  e.lsp.documents[path].attempt = none(LspSyncAttempt)

proc noteSyncedAt(e: Editor, buf: TextBuffer, version: int) =
  ## Plant the memo a landed sync would have left.
  let path = canonicalPath(buf.fullPath.get)
  if path notin e.lsp.documents:
    e.lsp.documents[path] = initLspDocumentState(1, "", delivered = true)
  e.lsp.documents[path].attempt = some(
    LspSyncAttempt(
      bufferId: buf.id, contentVersion: version, verdict: SyncVerdict(kind: svSynced)
    )
  )

suite "editor_lsp - maybeUpdateLsp":
  test "Does nothing when LSP is disabled":
    let e = createTestEditor()
    e.lsp.enabled = false
    let activeBuffer = e.activeBuffer()
    let initialVer = e.syncedVersion(activeBuffer)

    e.maybeUpdateLsp()

    check e.syncedVersion(activeBuffer) == initialVer

  test "Does nothing when buffer has not changed":
    let e = createTestEditor()
    e.lsp.enabled = true
    let activeBuffer = e.activeBuffer()
    activeBuffer.takeName(getTempDir() / "moe_test_unchanged.nim")
    e.noteSyncedAt(activeBuffer, activeBuffer.contentVersion)

    e.maybeUpdateLsp()

    check e.syncedVersion(activeBuffer) == activeBuffer.contentVersion

  test "Tracking is per-buffer":
    let e = createTestEditor()
    e.lsp.enabled = true
    let activeBuffer = e.activeBuffer()
    activeBuffer.takeName(getTempDir() / "moe_test_tracking_active.nim")
    # Another buffer's entry must not affect the active buffer's tracking
    let otherBuffer =
      newTextBuffer("other", some(getTempDir() / "moe_test_tracking_other.nim"))
    e.addBuffer(otherBuffer)
    e.noteSyncedAt(otherBuffer, 999)

    e.noteSyncedAt(activeBuffer, activeBuffer.contentVersion)
    e.maybeUpdateLsp()

    check e.syncedVersion(activeBuffer) == activeBuffer.contentVersion
    check e.syncedVersion(otherBuffer) == 999

  test "A memo left by another buffer on the same path is not this one's":
    # Other buffer's memo is not this buffer's.
    let e = createTestEditor()
    e.lsp.enabled = true
    let path = getTempDir() / "moe_test_shared_path.nim"

    let first = e.activeBuffer()
    first.takeName(path)
    check first.insertText(BufferPosition(line: 0, column: 0), "a").isOk
    e.noteSyncedAt(first, first.contentVersion)

    let second = newTextBuffer("second", some(path))
    e.addBuffer(second)

    check e.hasSyncRecord(first)
    check not e.hasSyncRecord(second)

  test "Undo then edit collides on changeSeq: server must still be resynced":
    # undo() rewinds changeSeq to the pre-mutation value, so a follow-up edit
    # can land on the exact same changeSeq that was already recorded as synced.
    # A gate keyed on changeSeq treats the two different contents as identical
    # and drops the didChange, permanently desyncing the server.
    privateAccess(LspIntegration)

    let tmpDir = getTempDir() / "moe_test_editor_lsp_content_version"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)

    let path = tmpDir / "collide.nim"
    privateAccess(LspService)
    let e = createTestEditor()
    defer:
      e.lsp.shutdown()
    e.lsp.enabled = true
    e.lsp.service.liveWorkerOverride = proc(p: string): bool =
      true
    # No-thread worker: queue stands in for the server.
    e.lsp.service.workers["nim"] = newLspWorker("nim").get

    let buf = e.activeBuffer()
    buf.takeName(path)
    e.openBufferWithLsp(buf)
    check e.lsp.sentDocumentVersion(fullName(path).get) == some(1)
    # Mark didOpen delivered to test steady state.
    e.markDelivered(path)

    check buf.insertText(BufferPosition(line: 0, column: 0), "a").isOk
    e.maybeUpdateLsp()
    check e.lsp.sentDocumentVersion(fullName(path).get) == some(2)
    let seqAfterA = buf.changeSeq

    check buf.insertText(BufferPosition(line: 0, column: 1), "b").isOk
    e.maybeUpdateLsp()
    let syncedVersion = e.lsp.sentDocumentVersion(fullName(path).get).get
    check syncedVersion == 3
    let syncedSeq = buf.changeSeq

    # Undo B then insert C without an intervening maybeUpdateLsp. The undo
    # rewinds changeSeq to seqAfterA; the follow-up insert increments it back
    # to syncedSeq. Content is now "ac", not the "ab" the server last saw.
    check buf.undo().isOk
    check buf.changeSeq == seqAfterA
    check buf.insertText(BufferPosition(line: 0, column: 1), "c").isOk
    check buf.changeSeq == syncedSeq
    check buf.getTextString() == "ac"

    e.maybeUpdateLsp()

    # The server must have received the "ac" state. With a changeSeq-keyed
    # gate, syncedSeq == the recorded value and the sync is dropped, leaving
    # the server on "ab" forever.
    check e.lsp.sentDocumentVersion(fullName(path).get).get > syncedVersion
    check e.lsp.documents[path].shadow == "ac"

  test "A failed pre-request flush is reported as stale, not swallowed":
    # Failed flush must be reported, not swallowed.
    privateAccess(LspIntegration)

    let tmpDir = getTempDir() / "moe_test_flush_pending_err"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)

    clearLspMessageLog()

    let path = tmpDir / "file.nim"
    let e = createTestEditor()
    defer:
      e.lsp.shutdown()
    e.lsp.enabled = true
    # No reachable worker, so didChange has nowhere to go.
    e.lsp.service.liveWorkerOverride = proc(p: string): bool =
      false

    let buf = e.activeBuffer()
    buf.takeName(path)
    e.lsp.documents[canonicalPath(fullName(path).get)] =
      initLspDocumentState(1, "", delivered = true)
    check buf.insertText(BufferPosition(line: 0, column: 0), "a").isOk

    check e.lsp.syncedStatus(buf).kind == svBehind

    let entries = getLspMessageLog()
    check entries.len == 1
    check entries[0].startsWith("[LSP] document sync ")
    check entries[0].contains("file.nim")

    # Report repeated failure once.
    check e.lsp.syncedStatus(buf).kind == svBehind
    check e.lsp.syncedStatus(buf).kind == svBehind

    check getLspMessageLog().len == 1

  test "A flush with nothing to sync stays quiet":
    privateAccess(LspIntegration)

    clearLspMessageLog()

    let e = createTestEditor()
    e.lsp.enabled = true

    # No file path: there is nothing the server could be missing.
    let buf = e.activeBuffer()
    check buf.insertText(BufferPosition(line: 0, column: 0), "a").isOk

    check e.lsp.syncedStatus(buf).kind == svNotApplicable

    check getLspMessageLog().len == 0

  test "An extension no server claims is not an outage":
    # Unclaimed extension is not an outage.
    privateAccess(LspIntegration)

    let tmpDir = getTempDir() / "moe_test_maybe_update_lsp_no_server"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)

    clearLspMessageLog()

    let path = tmpDir / "file.unknownlspext"
    let e = createTestEditor()
    e.lsp.enabled = true

    let buf = e.activeBuffer()
    buf.takeName(path)
    check buf.insertText(BufferPosition(line: 0, column: 0), "a").isOk

    check e.lsp.lspParticipation(buf) == lpNoServer

    e.maybeUpdateLsp()
    e.maybeUpdateLsp()

    check getLspMessageLog().len == 0
    # Nothing is tracked for it, so no didClose is owed and no text is held.
    check canonicalPath(fullName(path).get) notin e.lsp.documents
    check not e.hasSyncRecord(buf)

  test "A failed sync logs once and is retried on a budget, not per frame":
    # Unreachable server logs once, retries off render path.
    privateAccess(LspIntegration)

    let tmpDir = getTempDir() / "moe_test_maybe_update_lsp_err"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)

    clearLspMessageLog()

    let path = tmpDir / "file.nim"
    let e = createTestEditor()
    defer:
      e.lsp.shutdown()
    e.lsp.enabled = true
    e.lsp.service.liveWorkerOverride = proc(p: string): bool =
      false

    let buf = e.activeBuffer()
    buf.takeName(path)
    e.lsp.documents[canonicalPath(fullName(path).get)] =
      initLspDocumentState(1, "", delivered = true)
    check buf.insertText(BufferPosition(line: 0, column: 0), "a").isOk

    e.maybeUpdateLsp()

    # Failed attempt is recorded to stop repeats.
    check e.hasSyncRecord(buf)
    check e.syncedVersion(buf) == buf.contentVersion
    check not e.syncMemo(buf).get.verdict.syncSettled

    let logAfterFirst = getLspMessageLog()
    check logAfterFirst.len == 1
    check logAfterFirst[0].startsWith("[LSP] document sync ")

    let sentBefore = e.lsp.documents[canonicalPath(fullName(path).get)].version
    e.maybeUpdateLsp()
    check e.lsp.documents[canonicalPath(fullName(path).get)].version == sentBefore
    check getLspMessageLog().len == 1

    # Edit retries immediately.
    check buf.insertText(BufferPosition(line: 0, column: 1), "b").isOk
    e.maybeUpdateLsp()
    check e.syncedVersion(buf) == buf.contentVersion
    check getLspMessageLog().len == 1

    # Same outage from another flow must not re-log.
    check not e.lsp.syncedStatus(buf).syncSettled
    e.syncBufferAfterEdit(buf)
    e.maybeUpdateLsp()
    check getLspMessageLog().len == 1

suite "editor_lsp - server config plumbing":
  test "custom command/extensions override the built-in default":
    let config = newEditorConfig()
    config.lsp.servers["nim"] = LspServerConfig(
      command: "my-nimlangserver --stdio",
      extensions: @["nim", "custom"],
      trace: LspTraceLevel.ltVerbose,
    )
    let vr = newValidationResult()
    let e = newEditor(config, vr)

    let svcCfg = e.lsp.service.getConfig("nim")
    check svcCfg.isSome
    check svcCfg.get.command == "my-nimlangserver --stdio"
    check svcCfg.get.args.len == 0
    check svcCfg.get.extensions == @["nim", "custom"]
    check svcCfg.get.traceLevel == traceVerbose

  test "trace = messages is preserved (not silently downgraded to off)":
    let config = newEditorConfig()
    config.lsp.servers["nim"] = LspServerConfig(
      command: "nimlangserver", extensions: @["nim"], trace: LspTraceLevel.ltMessages
    )
    let vr = newValidationResult()
    let e = newEditor(config, vr)

    let svcCfg = e.lsp.service.getConfig("nim")
    check svcCfg.isSome
    check svcCfg.get.traceLevel == traceMessages

  test "language without a built-in default is registered":
    let config = newEditorConfig()
    config.lsp.servers["zig"] =
      LspServerConfig(command: "zls", extensions: @["zig"], trace: LspTraceLevel.ltOff)
    let vr = newValidationResult()
    let e = newEditor(config, vr)

    let svcCfg = e.lsp.service.getConfig("zig")
    check svcCfg.isSome
    check svcCfg.get.command == "zls"
    check svcCfg.get.extensions == @["zig"]
    check svcCfg.get.traceLevel == traceOff

  test "empty command leaves the default untouched":
    let config = newEditorConfig()
    config.lsp.servers["nim"] =
      LspServerConfig(command: "", extensions: @[], trace: LspTraceLevel.ltOff)
    let vr = newValidationResult()
    let e = newEditor(config, vr)

    let svcCfg = e.lsp.service.getConfig("nim")
    check svcCfg.isSome
    check svcCfg.get.command == "nimlangserver" # built-in default preserved

suite "editor_lsp - applyDiagnosticsForUri":
  privateAccess(LspIntegration)

  proc oneDiagnostic(msg: string): seq[lspTypes.Diagnostic] =
    @[
      lspTypes.Diagnostic(
        `range`: lspTypes.newRange(0, 0, 0, 1),
        severity: some(lspTypes.dsError),
        message: msg,
      )
    ]

  test "routes diagnostics to the matching non-active buffer":
    let e = createTestEditor()
    e.lsp.enabled = true
    let activeBuffer = e.activeBuffer()
    activeBuffer.takeName("/tmp/moe-diag-active.nim")

    let other = newTextBuffer("other\nlines", some("/tmp/moe-diag-other.nim"))
    e.addBuffer(other)

    e.applyDiagnosticsForUri(
      "nim", pathToUri("/tmp/moe-diag-other.nim"), oneDiagnostic("on other"), none(int)
    )

    check other.diagnostics[dsrcLsp].items.len == 1
    check other.diagnostics[dsrcLsp].items[0].message == "on other"
    check activeBuffer.diagnostics[dsrcLsp].items.len == 0

  test "active buffer still receives its own diagnostics":
    let e = createTestEditor()
    e.lsp.enabled = true
    let activeBuffer = e.activeBuffer()
    activeBuffer.takeName("/tmp/moe-diag-active.nim")

    e.applyDiagnosticsForUri(
      "nim",
      pathToUri("/tmp/moe-diag-active.nim"),
      oneDiagnostic("on active"),
      none(int),
    )
    check activeBuffer.diagnostics[dsrcLsp].items.len == 1

  test "unknown URI is dropped without crashing":
    let e = createTestEditor()
    e.lsp.enabled = true
    let activeBuffer = e.activeBuffer()
    activeBuffer.takeName("/tmp/moe-diag-active.nim")

    e.applyDiagnosticsForUri(
      "nim",
      pathToUri("/tmp/moe-diag-nonexistent.nim"),
      oneDiagnostic("nowhere"),
      none(int),
    )
    check activeBuffer.diagnostics[dsrcLsp].items.len == 0

  test "drops a publish from a server that does not serve the buffer":
    let e = createTestEditor()
    e.lsp.enabled = true
    let activeBuffer = e.activeBuffer()
    activeBuffer.takeName("/tmp/moe-diag-owner.nim")
    let uri = pathToUri("/tmp/moe-diag-owner.nim")

    e.applyDiagnosticsForUri("rust", uri, oneDiagnostic("foreign"), none(int))
    check activeBuffer.diagnostics[dsrcLsp].items.len == 0

    e.applyDiagnosticsForUri("nim", uri, oneDiagnostic("own"), none(int))
    check activeBuffer.diagnostics[dsrcLsp].items.len == 1
    check activeBuffer.diagnostics[dsrcLsp].owner == "nim"

  test "a buffer the server does not serve passes the publish on to one it does":
    let e = createTestEditor()
    e.lsp.enabled = true
    let dir = getTempDir() / "moe_test_diag_link"
    createDir(dir)
    defer:
      removeDir(dir)
    let path = dir / "a.nim"
    writeFile(path, "x")
    createSymlink(path, dir / "a")
    e.activeBuffer().takeName(dir / "a")
    let served = newTextBuffer("x", some(path))
    e.addBuffer(served)

    e.applyDiagnosticsForUri("nim", pathToUri(path), oneDiagnostic("own"), none(int))

    check e.activeBuffer().diagnostics[dsrcLsp].items.len == 0
    check served.diagnostics[dsrcLsp].items.len == 1

  test "a buffer the server does not serve passes the publish on with its diagnostics off":
    let e = createTestEditor()
    e.lsp.enabled = true
    e.config.lsp.languageFeatures["rust"] = {"Diagnostics": false}.toTable
    let dir = getTempDir() / "moe_test_diag_link_off"
    createDir(dir)
    defer:
      removeDir(dir)
    let path = dir / "a.nim"
    writeFile(path, "x")
    createSymlink(path, dir / "a.rs")
    e.activeBuffer().takeName(dir / "a.rs")
    let served = newTextBuffer("x", some(path))
    e.addBuffer(served)

    e.applyDiagnosticsForUri("nim", pathToUri(path), oneDiagnostic("own"), none(int))

    check served.diagnostics[dsrcLsp].items.len == 1

  test "drops a late publish for a buffer no server serves any more":
    # A server dropped from the config keeps running until :lspRestart.
    let e = createTestEditor()
    e.lsp.enabled = true
    let path = getTempDir() / "moe_test_diag_late.unknownlspext"
    let buf = newTextBuffer("x", some(path))
    e.addBuffer(buf)
    check e.lsp.lspParticipation(buf) == lpNoServer

    e.applyDiagnosticsForUri("nim", pathToUri(path), oneDiagnostic("late"), none(int))

    check buf.diagnostics[dsrcLsp].items.len == 0

  test "matches when buffer path has unnormalized segments vs normalized URI":
    # absolutePath is a no-op on absolute paths, so both sides must go
    # through normalizedPath or a `.` segment on one side drops diagnostics.
    let e = createTestEditor()
    e.lsp.enabled = true
    let activeBuffer = e.activeBuffer()
    let dir = getTempDir()
    let name = "moe_diag_unnormalized.nim"
    # Direct concat: joinPath ("/") collapses `.` so it can't build this form.
    let unnormalized = dir & "." & $DirSep & name
    let normalized = dir / name
    activeBuffer.takeName(unnormalized)

    e.applyDiagnosticsForUri(
      "nim", pathToUri(normalized), oneDiagnostic("via normalized"), none(int)
    )

    check activeBuffer.diagnostics[dsrcLsp].items.len == 1
    check activeBuffer.diagnostics[dsrcLsp].items[0].message == "via normalized"

  test "drops diagnostics aimed at a buffer that has become raw":
    # A reload can turn a tracked document into raw bytes; its document is
    # dropped, so the version guard has nothing to compare and a publish
    # already on the wire would paint markers at meaningless coordinates.
    let e = createTestEditor()
    e.lsp.enabled = true
    let activeBuffer = e.activeBuffer()
    activeBuffer.takeName("/tmp/moe-diag-raw.nim")
    activeBuffer.keepRaw = true

    e.applyDiagnosticsForUri(
      "nim", pathToUri("/tmp/moe-diag-raw.nim"), oneDiagnostic("stale"), none(int)
    )

    check activeBuffer.diagnostics[dsrcLsp].items.len == 0

  test "drops incoming diagnostics when disabled in config":
    let config = newEditorConfig()
    config.lsp.diagnostics.enable = false
    let vr = newValidationResult()
    let e = newEditor(config, vr)
    e.lsp.enabled = true
    let activeBuffer = e.activeBuffer()
    let path = getTempDir() / "moe_test_diag_disabled.nim"
    activeBuffer.takeName(path)

    e.applyDiagnosticsForUri(
      "nim", pathToUri(path), oneDiagnostic("dropped"), none(int)
    )

    check activeBuffer.diagnostics[dsrcLsp].items.len == 0
    check activeBuffer.diagnosticMarker(0).isNone

  test "drops publish tagged with a version older than last didChange":
    # Regression (P0'-3): reload / rapid-edit races leave an in-flight publish
    # on the wire tagged with the pre-edit version. Applying it to the new
    # content shifts diagnostics onto the wrong lines.
    let e = createTestEditor()
    e.lsp.enabled = true
    let path = normalizedPath(absolutePath(getTempDir() / "moe_test_diag_stale.nim"))
    let activeBuffer = e.activeBuffer()
    activeBuffer.takeName(path)
    # Simulate the server-side wire state: we've sent up to version 2.
    e.lsp.documents[path] = initLspDocumentState(2, "", delivered = true)

    # An in-flight publish tagged with version=1 arrives after we've already
    # sent version=2. It must be dropped.
    e.applyDiagnosticsForUri("nim", pathToUri(path), oneDiagnostic("stale"), some(1))
    check activeBuffer.diagnostics[dsrcLsp].items.len == 0

  test "applies publish whose version matches the last didChange":
    let e = createTestEditor()
    e.lsp.enabled = true
    let path = normalizedPath(absolutePath(getTempDir() / "moe_test_diag_current.nim"))
    let activeBuffer = e.activeBuffer()
    activeBuffer.takeName(path)
    e.lsp.documents[path] = initLspDocumentState(1, "", delivered = true)

    e.applyDiagnosticsForUri("nim", pathToUri(path), oneDiagnostic("current"), some(1))
    check activeBuffer.diagnostics[dsrcLsp].items.len == 1
    check activeBuffer.diagnostics[dsrcLsp].items[0].message == "current"

  test "drops a publish made before edits the next sync sends":
    let e = createTestEditor()
    e.lsp.enabled = true
    let path = normalizedPath(absolutePath(getTempDir() / "moe_test_diag_unsent.nim"))
    let buf = newTextBuffer("let x = 1", some(path))
    e.addBuffer(buf)
    e.lsp.documents[path] =
      initLspDocumentState(1, buf.getTextString(), delivered = true)
    check buf.insertText(BufferPosition(line: 0, column: 0), "\n").isOk

    e.applyDiagnosticsForUri("nim", pathToUri(path), oneDiagnostic("before"), some(1))
    check buf.diagnostics[dsrcLsp].items.len == 0
    e.applyDiagnosticsForUri(
      "nim", pathToUri(path), oneDiagnostic("untagged"), none(int)
    )
    check buf.diagnostics[dsrcLsp].items.len == 1

  test "applies a publish once the edits since leave the text the server has":
    let e = createTestEditor()
    e.lsp.enabled = true
    let path = normalizedPath(absolutePath(getTempDir() / "moe_test_diag_undone.nim"))
    let buf = newTextBuffer("let x = 1", some(path))
    e.addBuffer(buf)
    e.lsp.documents[path] =
      initLspDocumentState(1, buf.getTextString(), delivered = true)
    check buf.insertText(BufferPosition(line: 0, column: 0), "\n").isOk
    check buf.undo().isOk

    e.applyDiagnosticsForUri("nim", pathToUri(path), oneDiagnostic("current"), some(1))
    check buf.diagnostics[dsrcLsp].items.len == 1

  test "applies publish with no version (backward compatible)":
    # Many servers omit the optional version field; those frames still apply.
    let e = createTestEditor()
    e.lsp.enabled = true
    let path = getTempDir() / "moe_test_diag_untagged.nim"
    let activeBuffer = e.activeBuffer()
    activeBuffer.takeName(path)

    e.applyDiagnosticsForUri(
      "nim", pathToUri(path), oneDiagnostic("untagged"), none(int)
    )
    check activeBuffer.diagnostics[dsrcLsp].items.len == 1

  test "routes diagnostics aimed at a symlink's real path to the holder":
    when defined(posix):
      let e = createTestEditor()
      e.lsp.enabled = true
      let dir = getTempDir() / "moe_test_diag_alias"
      createDir(dir)
      defer:
        removeDir(dir)
      let real = dir / "real.nim"
      let link = dir / "link.nim"
      writeFile(real, "x\n")
      createSymlink(real, link)

      let activeBuffer = e.activeBuffer()
      activeBuffer.takeName(link)
      let didOpenKey = normalizedPath(absolutePath(link))
      e.lsp.documents[didOpenKey] = initLspDocumentState(1, "", delivered = true)
      e.lsp.openedPaths[activeBuffer.id] = didOpenKey

      e.applyDiagnosticsForUri(
        "nim", pathToUri(real), oneDiagnostic("via real"), some(1)
      )
      check activeBuffer.diagnostics[dsrcLsp].items.len == 1
      check activeBuffer.diagnostics[dsrcLsp].items[0].message == "via real"
    else:
      skip()

  test "drops a publish for the spelling a buffer left once the server names its own":
    when defined(posix):
      let e = createTestEditor()
      e.lsp.enabled = true
      let dir = getTempDir() / "moe_test_diag_left"
      createDir(dir)
      defer:
        removeDir(dir)
      let left = dir / "a.nim"
      let link = dir / "link.nim"
      writeFile(left, "x\n")
      createSymlink(left, link)

      # Saved from `a.nim` under `link.nim`, another spelling of the same file.
      let buf = e.activeBuffer()
      buf.takeName(link)
      let didOpenKey = normalizedPath(absolutePath(link))
      e.lsp.documents[didOpenKey] = initLspDocumentState(1, "", delivered = true)
      e.lsp.openedPaths[buf.id] = didOpenKey

      e.applyDiagnosticsForUri("nim", pathToUri(link), oneDiagnostic("own"), none(int))
      # The server answers the close of `a.nim` after the open of `link.nim`.
      e.applyDiagnosticsForUri(
        "nim", pathToUri(left), newSeq[lspTypes.Diagnostic](), none(int)
      )

      check buf.diagnostics[dsrcLsp].items.len == 1
      check buf.diagnostics[dsrcLsp].items[0].message == "own"
    else:
      skip()

suite "editor_lsp - save-as":
  test "saving under another path drops the diagnostics published for the old one":
    let e = createTestEditor()
    e.lsp.enabled = true
    # No server, so the save spawns none.
    e.lsp.service.liveWorkerOverride = proc(path: string): bool =
      false
    let original = getTempDir() / "moe_test_saveas_lsp_orig.nim"
    let target = getTempDir() / "moe_test_saveas_lsp_target.nim"
    writeFile(original, "x\n")
    defer:
      removeFile(original)
      if fileExists(target):
        removeFile(target)
    let buf = e.activeBuffer()
    check buf.loadFile(original).isOk
    let key = canonicalPath(fullName(original).get)
    e.lsp.documents[key] = initLspDocumentState(1, "x\n", delivered = true)
    e.lsp.openedPaths[buf.id] = key
    applyDiagnosticsToBuffer(
      buf, "nim", @[lspTypes.Diagnostic(`range`: lspTypes.newRange(0, 0, 0, 1))]
    )

    # A copy leaves the buffer, and its document, on the old path.
    check e.saveFile(buf, some(target)).isOk
    check buf.diagnostics[dsrcLsp].items.len == 1
    check e.lsp.openedPaths[buf.id] == key

    removeFile(target)
    check e.saveFile(buf, some(target), saveAs = true).isOk

    check buf.diagnostics[dsrcLsp].items.len == 0
    check e.lsp.openedPaths[buf.id] == canonicalPath(fullName(target).get)

suite "editor_lsp - onLspServerLost":
  test "drops the diagnostics the lost server published, and only those":
    let e = createTestEditor()
    e.lsp.enabled = true
    let lost = e.activeBuffer()
    lost.takeName(getTempDir() / "moe_test_diag_lost.nim")
    let kept = newTextBuffer("x", some(getTempDir() / "moe_test_diag_kept.rs"))
    e.addBuffer(kept)
    let diag = @[lspTypes.Diagnostic(`range`: lspTypes.newRange(0, 0, 0, 1))]
    applyDiagnosticsToBuffer(lost, "nim", diag)
    applyDiagnosticsToBuffer(kept, "rust", diag)
    lost.setDiagnostics(
      dsrcSyntaxCheck, @[BufferDiagnostic(startLine: 0, endLine: 0, severity: bdsError)]
    )

    e.onLspServerLost("nim")

    check lost.diagnostics[dsrcLsp].items.len == 0
    check lost.diagnostics[dsrcSyntaxCheck].items.len == 1
    check kept.diagnostics[dsrcLsp].items.len == 1

suite "editor_lsp - clearDisabledLspState":
  test "clears stored diagnostics and markers from all buffers when disabled":
    let e = createTestEditor()
    e.lsp.enabled = true
    let activeBuffer = e.activeBuffer()
    let activePath = getTempDir() / "moe_test_diag_clear_active.nim"
    activeBuffer.takeName(activePath)

    let otherPath = getTempDir() / "moe_test_diag_clear_other.nim"
    let other = newTextBuffer("other\nlines", some(otherPath))
    e.addBuffer(other)

    let diag = @[
      lspTypes.Diagnostic(
        `range`: lspTypes.newRange(0, 0, 0, 1),
        severity: some(lspTypes.dsError),
        message: "boom",
      )
    ]
    e.applyDiagnosticsForUri("nim", pathToUri(activePath), diag, none(int))
    e.applyDiagnosticsForUri("nim", pathToUri(otherPath), diag, none(int))
    check activeBuffer.diagnostics[dsrcLsp].items.len == 1
    check other.diagnostics[dsrcLsp].items.len == 1
    check activeBuffer.diagnosticMarker(0).isSome
    check other.diagnosticMarker(0).isSome

    e.clearDisabledLspState()
    check activeBuffer.diagnostics[dsrcLsp].items.len == 1
    check other.diagnostics[dsrcLsp].items.len == 1

    e.config.lsp.diagnostics.enable = false
    e.clearDisabledLspState()

    check activeBuffer.diagnostics[dsrcLsp].items.len == 0
    check other.diagnostics[dsrcLsp].items.len == 0
    check activeBuffer.diagnosticMarker(0).isNone
    check other.diagnosticMarker(0).isNone

  test "keeps the syntax checker's diagnostics":
    let e = createTestEditor()
    e.lsp.enabled = false
    let buf = e.activeBuffer()
    buf.setDiagnostics(
      dsrcSyntaxCheck, @[BufferDiagnostic(startLine: 0, endLine: 0, severity: bdsError)]
    )
    buf.diagnosticsDirty = false

    e.clearDisabledLspState()

    check buf.diagnosticMarker(0) == some(LineMarkerKind.SyntaxError)
    check not buf.diagnosticsDirty

  proc seedLspDiagnostics(buf: TextBuffer, langId: string) =
    applyDiagnosticsToBuffer(
      buf, langId, @[lspTypes.Diagnostic(`range`: lspTypes.newRange(0, 0, 0, 1))]
    )

  test "drops diagnostics from buffers no server serves any more":
    let e = createTestEditor()
    e.lsp.enabled = true
    let served = e.activeBuffer()
    served.takeName(getTempDir() / "moe_test_diag_served.nim")
    let unserved =
      newTextBuffer("x", some(getTempDir() / "moe_test_diag_unserved.unknownlspext"))
    e.addBuffer(unserved)
    served.seedLspDiagnostics("nim")
    unserved.seedLspDiagnostics("nim")
    check e.lsp.lspParticipation(unserved) == lpNoServer

    e.clearDisabledLspState()

    check served.diagnosticMarker(0).isSome
    check unserved.diagnostics[dsrcLsp].items.len == 0
    check unserved.diagnosticMarker(0).isNone

  test "drops diagnostics from a server that no longer serves the buffer":
    let e = createTestEditor()
    e.lsp.enabled = true
    let buf = e.activeBuffer()
    buf.takeName(getTempDir() / "moe_test_diag_moved.nim")
    buf.seedLspDiagnostics("nimlegacy")
    buf.setDiagnostics(
      dsrcSyntaxCheck,
      @[BufferDiagnostic(startLine: 0, endLine: 0, severity: bdsWarning)],
    )

    e.clearDisabledLspState()

    check buf.diagnostics[dsrcLsp].items.len == 0
    check buf.diagnosticMarker(0) == some(LineMarkerKind.SyntaxWarning)
    check buf.diagnostics[dsrcLsp].owner == ""

  test "drops the painted semantic overlay when semantic tokens are disabled":
    let e = createTestEditor()
    e.lsp.enabled = true
    let buf = e.activeBuffer()
    if buf.highlight.isNil:
      buf.highlight = Highlight(colorSegments: @[])
    buf.highlight.semantic[0] = SemanticOverlayLine(tokens: @[])
    buf.highlight.semanticContentVersion = buf.contentVersion

    e.clearDisabledLspState()
    check buf.highlight.semantic.len == 1

    e.config.lsp.semanticTokens.enable = false
    e.clearDisabledLspState()
    check buf.highlight.semantic.len == 0
    check buf.highlight.semanticContentVersion == -1

  proc pendingFor(buf: TextBuffer, feature: LspRequestFeature): LspRequestContext =
    LspRequestContext(feature: feature, bufferId: buf.id, cursorLine: -1, cursorCol: -1)

  test "cancels only the pending requests of disabled features":
    let e = createTestEditor()
    e.lsp.enabled = true
    let buf = e.activeBuffer()
    for feature in [lrfHover, lrfCodeLensResolve, lrfDefinition]:
      e.state.lspCache.pending[feature] = pendingFor(buf, feature)

    e.config.lsp.hover.enable = false
    e.config.lsp.codeLens.enable = false
    e.clearDisabledLspState()

    check not e.state.lspCache.pending.hasKey(lrfHover)
    check not e.state.lspCache.pending.hasKey(lrfCodeLensResolve)
    check e.state.lspCache.pending.hasKey(lrfDefinition)

  test "drops the in-flight completion request when completion is disabled":
    let e = createTestEditor()
    e.lsp.enabled = true
    let completionManager = e.handlerManager.insertHandler.completionManager
    completionManager.setLspRequestPending(42, e.activeBuffer().id)

    e.clearDisabledLspState()
    check completionManager.isPendingLsp

    e.config.lsp.completion.enable = false
    e.clearDisabledLspState()
    check not completionManager.isPendingLsp

  test "judges the in-flight completion request by the buffer it was sent for":
    let e = createTestEditor()
    e.lsp.enabled = true
    let nimBuf = e.activeBuffer()
    nimBuf.takeName(getTempDir() / "moe_test_lang_completion.nim")
    let rustBuf =
      newTextBuffer("fn main() {}", some(getTempDir() / "moe_test_lang_completion.rs"))
    e.addBuffer(rustBuf)
    let completionManager = e.handlerManager.insertHandler.completionManager
    e.config.lsp.languageFeatures["rust"] = {"Completion": false}.toTable

    completionManager.setLspRequestPending(42, nimBuf.id)
    e.clearDisabledLspState()
    check completionManager.isPendingLsp

    # The active buffer is still the nim one.
    completionManager.setLspRequestPending(43, rustBuf.id)
    e.clearDisabledLspState()
    check not completionManager.isPendingLsp

  test "clears diagnostics only from buffers of a language that disables them":
    let e = createTestEditor()
    e.lsp.enabled = true
    let nimPath = getTempDir() / "moe_test_lang_diag.nim"
    let rustPath = getTempDir() / "moe_test_lang_diag.rs"
    let nimBuf = e.activeBuffer()
    nimBuf.takeName(nimPath)
    let rustBuf = newTextBuffer("fn main() {}", some(rustPath))
    e.addBuffer(rustBuf)

    let diag = @[
      lspTypes.Diagnostic(
        `range`: lspTypes.newRange(0, 0, 0, 1),
        severity: some(lspTypes.dsError),
        message: "boom",
      )
    ]
    e.applyDiagnosticsForUri("nim", pathToUri(nimPath), diag, none(int))
    e.applyDiagnosticsForUri("rust", pathToUri(rustPath), diag, none(int))

    e.config.lsp.languageFeatures["nim"] = {"Diagnostics": false}.toTable
    e.clearDisabledLspState()

    check nimBuf.diagnostics[dsrcLsp].items.len == 0
    check nimBuf.diagnosticMarker(0).isNone
    check rustBuf.diagnostics[dsrcLsp].items.len == 1
    check rustBuf.diagnosticMarker(0).isSome

  test "keeps the document highlights of a language that still has them":
    let e = createTestEditor()
    e.lsp.enabled = true
    let nimBuf = e.activeBuffer()
    nimBuf.takeName(getTempDir() / "moe_test_lang_dochl.nim")
    let rustBuf =
      newTextBuffer("fn main() {}", some(getTempDir() / "moe_test_lang_dochl.rs"))
    e.addBuffer(rustBuf)
    e.config.lsp.languageFeatures["nim"] = {"DocumentHighlight": false}.toTable

    proc highlightsOf(buf: TextBuffer): DocumentHighlightCache =
      DocumentHighlightCache(
        itemsByLine: {
          0: @[DocumentHighlightItem(line: 0, startColumn: 0, endColumn: 2, kind: 1)]
        }.toTable,
        bufferId: buf.id,
        isValid: true,
      )

    e.state.lspCache.documentHighlightCache = highlightsOf(rustBuf)
    e.clearDisabledLspState()
    check e.state.lspCache.documentHighlightCache.isValid

    e.state.lspCache.documentHighlightCache = highlightsOf(nimBuf)
    e.clearDisabledLspState()
    check not e.state.lspCache.documentHighlightCache.isValid

suite "editor_lsp - pollLspCompletion":
  test "Does nothing when not in Insert mode":
    let e = createTestEditor()
    e.lsp.enabled = true
    e.state.mode = EditorMode.Normal

    e.pollLspCompletion()
    # No crash means success

suite "editor_lsp - didOpen bookkeeping":
  # Open stamps the memo with the record.
  test "The memo says what the open actually did, and covers this version":
    # Memo must agree with its record.
    let e = createTestEditor()
    e.lsp.enabled = true
    let buf = e.activeBuffer()
    buf.takeName(getTempDir() / "moe_test_note_open_ok.nim")
    check buf.insertText(BufferPosition(line: 0, column: 0), "a").isOk

    let opened = e.lsp.onBufferOpen(buf)

    let memo = e.syncMemo(buf)
    check memo.isSome
    check memo.get.contentVersion == buf.contentVersion
    check (memo.get.verdict.kind == svSynced) == opened.isOk
    check e.lsp.isDocumentDelivered(buf.fullPath.get) == opened.isOk

  test "shutdown forgets what the server was told, memo included":
    # Shutdown clears records and memos.
    let e = createTestEditor()
    e.lsp.enabled = true
    let buf = e.activeBuffer()
    buf.takeName(getTempDir() / "moe_test_shutdown_memo.nim")
    e.noteSyncedAt(buf, buf.contentVersion)
    check e.hasSyncRecord(buf)

    e.lsp.shutdown()

    check not e.hasSyncRecord(buf)

  test "Pathless buffer records nothing even on ok":
    let e = createTestEditor()
    e.lsp.enabled = true
    let buf = e.activeBuffer()
    buf.dropName()
    check e.lsp.onBufferOpen(buf).isOk
    check not e.hasSyncRecord(buf)

  test "Disabled integration records nothing even on ok":
    let e = createTestEditor()
    e.lsp.enabled = false
    let buf = e.activeBuffer()
    buf.takeName(getTempDir() / "moe_test_note_open_disabled.nim")
    check e.lsp.onBufferOpen(buf).isOk
    check not e.hasSyncRecord(buf)

  test "Raw buffer leaves nothing tracked":
    # Raw bytes are retracted, not tracked.
    let e = createTestEditor()
    e.lsp.enabled = true
    let buf = e.activeBuffer()
    buf.takeName(getTempDir() / "moe_test_note_open_raw.bin")
    buf.keepRaw = true

    check e.lsp.onBufferOpen(buf).isOk

    check not e.hasSyncRecord(buf)
    check not e.lsp.isDocumentDelivered(buf.fullPath.get)

  test "A failed open is reported once, however many callers watch it":
    # Failed open logs once via the streak.
    let e = createTestEditor()
    defer:
      e.lsp.shutdown()
    e.lsp.enabled = true
    # Claimed by a server the service will not start, so didOpen cannot land.
    e.lsp.service.enabled = false

    let buf = e.activeBuffer()
    buf.takeName(getTempDir() / "moe_test_open_logged_once.nim")

    clearLspMessageLog()
    e.openBufferWithLsp(buf)
    check getLspMessageLog().len == 1

    e.openBufferWithLsp(buf)
    check getLspMessageLog().len == 1

suite "editor_lsp - renotifyOpenBuffers":
  # Pre-restart baseline must not survive re-open; otherwise staleness guard
  # rejects every future server edit.
  test "Never leaves the pre-restart baseline behind":
    let e = createTestEditor()
    e.lsp.enabled = true

    let buf = e.activeBuffer()
    buf.takeName(getTempDir() / "moe_test_renotify.nim")
    check buf.insertText(BufferPosition(line: 0, column: 0), "a").isOk
    # Stale baseline from before the server died.
    e.noteSyncedAt(buf, buf.contentVersion - 1)

    # Death retracts holdings to let re-open through.
    e.lsp.forgetServerDocuments("nim")
    check e.syncMemo(buf).isNone

    discard e.lsp.onBufferOpen(buf, serverIsFresh = true)

    # Re-open rewrites the record.
    check e.syncMemo(buf).get.contentVersion == buf.contentVersion

  test "Leaves buffers of other languages untouched":
    let e = createTestEditor()
    e.lsp.enabled = false

    let other = newTextBuffer("other", some(getTempDir() / "moe_test_renotify.rs"))
    e.addBuffer(other)
    e.noteSyncedAt(other, 999)

    check e.renotifyOpenBuffers("nim") == 0
    check e.syncedVersion(other) == 999

suite "editor_lsp - per-feature config gates":
  proc createEditorWithLsp(config: EditorConfig): Editor =
    let vr = newValidationResult()
    result = newEditor(config, vr)
    result.lsp.enabled = true

  test "requestLspFormat returns false when disabled in config":
    let config = newEditorConfig()
    config.lsp.documentFormatting.enable = false
    let e = createEditorWithLsp(config)

    check not waitFor e.requestLspFormat()
    check e.state.statusMessage == "LSP document formatting is disabled"

  test "requestLspRename does nothing when disabled in config":
    let config = newEditorConfig()
    config.lsp.rename.enable = false
    let e = createEditorWithLsp(config)

    waitFor e.requestLspRename("newName")
    check e.state.statusMessage == "LSP rename is disabled"

  test "requestLspExecuteCommand does nothing when disabled in config":
    let config = newEditorConfig()
    config.lsp.executeCommand.enable = false
    let e = createEditorWithLsp(config)

    waitFor e.requestLspExecuteCommand("test.command")
    check e.state.statusMessage == "LSP execute command is disabled"

  test "requestLspFormat returns false when server lacks formatting capability":
    # Config is on and LSP is enabled, but the server never advertised
    # textDocument/formatting. Without the capability gate we would fire a
    # request that only fails after the response timeout.
    let config = newEditorConfig()
    let e = createEditorWithLsp(config)

    check not waitFor e.requestLspFormat()
    check e.state.statusMessage == "LSP document formatting is not supported"

when defined(posix):
  suite "editor_lsp - formatting options":
    proc formatOptionsSent(config: EditorConfig, editorConfig = ""): JsonNode =
      ## The `options` :lspformat sends for a file under `editorConfig`.
      let dir = createTempDir("moe_lsp_format_", "")
      defer:
        removeDir(dir)
      let
        path = dir / "a.nim"
        log = dir / "requests.log"
      writeFile(path, "echo 1\n")
      writeFile(dir / ".editorconfig", "root = true\n" & editorConfig)

      # Logs what it is sent, and answers the formatting request with no edits.
      let script = """
emit() { printf 'Content-Length: %s\r\n\r\n%s' "${#1}" "$1"; }
exec 3<&0
cat <&3 > "$0" &
emit '{"jsonrpc":"2.0","id":1,"result":{"capabilities":{"documentFormattingProvider":true}}}'
n=0
while [ $n -lt 400 ]; do
  id=$(sed -n '/textDocument\/formatting/s/.*"id":\([0-9]*\).*/\1/p' "$0")
  if [ -n "$id" ]; then
    emit "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":[]}"
    break
  fi
  n=$((n + 1))
  sleep 0.05
done
sleep 30
"""
      let e = newEditor(config, newValidationResult())
      e.lsp.setEnabled(true)
      e.lsp.service.setConfig(
        "nim",
        LanguageServerConfig(
          command: "sh", args: @["-c", script, log], extensions: @["nim"], enabled: true
        ),
      )
      defer:
        e.lsp.shutdown()
      doAssert e.openFileInActiveWindow(path).isOk
      let buffer = e.activeBuffer()

      for _ in 0 ..< 500:
        e.lsp.service.poll()
        # The capabilities arrive before the worker takes requests.
        if e.lsp.hasFormattingSupport(buffer) and e.lsp.service.isWorkerReady("nim"):
          break
        sleep(10)
      doAssert e.lsp.hasFormattingSupport(buffer)
      doAssert e.lsp.service.isWorkerReady("nim")

      doAssert waitFor(e.requestLspFormat()), e.state.statusMessage
      for line in readFile(log).splitLines:
        if "textDocument/formatting" in line:
          # The next message's header follows the body on the same line.
          let body = line[0 .. line.rfind('}')]
          return parseJson(body)["params"]["options"]

    test "the settings decide the indent":
      let config = newEditorConfig()
      config.standard.tabStop = 8
      config.standard.shiftWidth = 4
      config.standard.expandTab = true
      # Nim's own indent is spaces, which would hide the setting.
      config.filetype.recommendedIndent = false
      check formatOptionsSent(config) == %*{"tabSize": 4, "insertSpaces": true}

    test "a shiftWidth of 0 is tabStop, and tabs are asked for without expandTab":
      let config = newEditorConfig()
      config.standard.tabStop = 8
      config.standard.shiftWidth = 0
      config.standard.expandTab = false
      # Nim's own indent is spaces.
      config.filetype.recommendedIndent = false
      check formatOptionsSent(config) == %*{"tabSize": 8, "insertSpaces": false}

    test ".editorconfig wins over the settings":
      let config = newEditorConfig()
      config.standard.tabStop = 8
      config.standard.expandTab = false
      config.filetype.recommendedIndent = false
      check formatOptionsSent(config, "[*]\nindent_style = space\nindent_size = 3\n") ==
        %*{"tabSize": 3, "insertSpaces": true}

suite "editor_lsp - per-language feature gates":
  proc langEditor(): (Editor, TextBuffer, TextBuffer) =
    ## An LSP-enabled editor holding a nim buffer and a rust buffer.
    let e = createTestEditor()
    e.lsp.enabled = true
    let nimBuf = e.activeBuffer()
    nimBuf.takeName(getTempDir() / "moe_test_lang_gate.nim")
    let rustBuf =
      newTextBuffer("fn main() {}", some(getTempDir() / "moe_test_lang_gate.rs"))
    e.addBuffer(rustBuf)
    (e, nimBuf, rustBuf)

  test "a language can turn on a feature that is off globally":
    let (e, nimBuf, rustBuf) = langEditor()
    e.config.lsp.codeLens.enable = false
    e.config.lsp.languageFeatures["rust"] = {"CodeLens": true}.toTable

    check e.lsp.lspFeatureEnabled(e.config.lsp, rustBuf, codeLens)
    check not e.lsp.lspFeatureEnabled(e.config.lsp, nimBuf, codeLens)

  test "a language can turn off a feature that is on globally":
    let (e, nimBuf, rustBuf) = langEditor()
    e.config.lsp.hover.enable = true
    e.config.lsp.languageFeatures["nim"] = {"Hover": false}.toTable

    check not e.lsp.lspFeatureEnabled(e.config.lsp, nimBuf, hover)
    check e.lsp.lspFeatureEnabled(e.config.lsp, rustBuf, hover)

  test "features a language does not name follow the global setting":
    let (e, nimBuf, _) = langEditor()
    e.config.lsp.languageFeatures["nim"] = {"Hover": false}.toTable

    check e.lsp.lspFeatureEnabled(e.config.lsp, nimBuf, completion)
    e.config.lsp.completion.enable = false
    check not e.lsp.lspFeatureEnabled(e.config.lsp, nimBuf, completion)

  test "buffers with no language follow the global setting":
    let (e, _, _) = langEditor()
    e.config.lsp.languageFeatures["nim"] = {"Hover": false}.toTable
    let pathless = newTextBuffer("text")
    let unknown = newTextBuffer("text", some(getTempDir() / "moe_test_lang_gate.xyz"))

    check e.lsp.lspFeatureEnabled(e.config.lsp, pathless, hover)
    check e.lsp.lspFeatureEnabled(e.config.lsp, unknown, hover)

  test "[Lsp] enable = false still wins over a language override":
    let (e, _, rustBuf) = langEditor()
    e.config.lsp.languageFeatures["rust"] = {"CodeLens": true}.toTable
    e.lsp.enabled = false

    check not e.lsp.lspFeatureEnabled(e.config.lsp, rustBuf, codeLens)

  test "request kinds resolve through the language override":
    let (e, nimBuf, rustBuf) = langEditor()
    e.config.lsp.languageFeatures["nim"] = {"CodeLens": true}.toTable

    check e.lsp.lspRequestEnabled(e.config.lsp, nimBuf, lrfCodeLensResolve)
    check not e.lsp.lspRequestEnabled(e.config.lsp, rustBuf, lrfCodeLensResolve)

suite "editor_lsp - applyWorkspaceEditFromServer staleness":
  proc replaceFirstThree(path: string): lspTypes.WorkspaceEdit =
    var changes = initTable[string, seq[lspTypes.TextEdit]]()
    changes[pathToUri(path)] =
      @[lspTypes.TextEdit(`range`: lspTypes.newRange(0, 0, 0, 3), newText: "xxx")]
    lspTypes.WorkspaceEdit(
      changes: some(changes), documentChanges: none(seq[lspTypes.TextDocumentEdit])
    )

  test "rejects an edit to an unsynced buffer the server never received":
    # Regression: unsynced buffer rejects server edit.
    let tmpDir = getTempDir() / "moe_test_server_edit_unsynced"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)

    let path = tmpDir / "Cargo.toml"
    let e = createTestEditor()
    e.lsp.enabled = true

    let buf = e.activeBuffer()
    buf.takeName(path)
    check buf.insertText(BufferPosition(line: 0, column: 0), "aaa").isOk
    e.maybeUpdateLsp()

    # Nothing reached a server, so no baseline is recorded.
    check not e.hasSyncRecord(buf)

    let res = e.applyWorkspaceEditFromServer(replaceFirstThree(path))

    check not res.applied
    check buf.getTextString() == "aaa"
    check e.state.statusMessage ==
      "Buffer changed since last sync; server edit discarded"

  test "applies an edit when the unsynced buffer still matches disk":
    let tmpDir = getTempDir() / "moe_test_server_edit_saved"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)

    let path = tmpDir / "Cargo.toml"
    let e = createTestEditor()
    e.lsp.enabled = true

    let buf = e.activeBuffer()
    buf.takeName(path)
    check buf.insertText(BufferPosition(line: 0, column: 0), "aaa").isOk
    buf.markSaved()
    e.maybeUpdateLsp()

    let res = e.applyWorkspaceEditFromServer(replaceFirstThree(path))

    check res.applied
    check buf.getTextString() == "xxx"

  test "applies an edit to a server-held buffer that is in sync":
    let tmpDir = getTempDir() / "moe_test_server_edit_synced"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)

    let path = tmpDir / "synced.nim"
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    e.lsp.service.liveWorkerOverride = proc(p: string): bool =
      true
    # No-thread worker: queue stands in for the server.
    e.lsp.service.workers["nim"] = newLspWorker("nim").get

    let buf = e.activeBuffer()
    buf.takeName(path)
    check buf.insertText(BufferPosition(line: 0, column: 0), "aaa").isOk
    e.openBufferWithLsp(buf)
    e.markDelivered(path)
    e.maybeUpdateLsp()

    let res = e.applyWorkspaceEditFromServer(replaceFirstThree(path))

    check res.applied
    check buf.getTextString() == "xxx"

  test "rejects an edit to a buffer a :s preview writes":
    # The server holds the preview, so the buffer is in sync; the edit would
    # move the rows the preview takes back.
    let tmpDir = getTempDir() / "moe_test_server_edit_preview"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)

    let path = tmpDir / "preview.nim"
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    e.lsp.service.liveWorkerOverride = proc(p: string): bool =
      true
    e.lsp.service.workers["nim"] = newLspWorker("nim").get

    let buf = e.activeBuffer()
    buf.takeName(path)
    check buf.insertText(BufferPosition(line: 0, column: 0), "aaa").isOk
    e.openBufferWithLsp(buf)
    e.markDelivered(path)
    e.startSubstitutePreview()
    e.updateSubstitutePreview("a", "b", "g".parseSubstituteFlags)
    e.maybeUpdateLsp()

    let res = e.applyWorkspaceEditFromServer(replaceFirstThree(path))

    check not res.applied
    check e.state.statusMessage == "Substitute preview showing; server edit discarded"
    e.cancelSubstitutePreview()
    check buf.getTextString() == "aaa"

  test "rejects an edit targeting a file not open in the editor":
    # Server-initiated applyEdit must not write files the user has not opened:
    # the whole edit is refused, nothing is written, and the refusal is
    # reported through the status message.
    let tmpDir = getTempDir() / "moe_test_server_edit_unopened"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)

    let path = tmpDir / "closed.txt"
    writeFile(path, "aaa")

    let e = createTestEditor()
    e.lsp.enabled = true

    let res = e.applyWorkspaceEditFromServer(replaceFirstThree(path))

    check not res.applied
    check e.state.statusMessage.contains("not open in the editor")
    check readFile(path) == "aaa"

suite "editor_lsp - TransactionRollbackError propagation":
  test "tick propagates TransactionRollbackError from the LSP poll":
    # The frame's tick is the poller that feeds the main loop's
    # emergency-save boundary (moe.nim editorCallback), so a
    # TransactionRollbackError from the LSP layer must propagate out of the
    # frame, not be swallowed. Defensive path: the production wiring converts
    # the exception to an err inside applyWorkspaceEdit, so this only fires
    # for a custom callback that raises directly.
    privateAccess(LspIntegration)
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    let worker = newLspWorker("nim").get
    worker.enqueueEventForTest(
      LspEvent(
        kind: levApplyEdit,
        applyEditReqIdJson: "7",
        applyEditEditJson: $(%*{"changes": {"file:///t.nim": []}}),
      )
    )
    e.lsp.service.workers["nim"] = worker
    e.lsp.service.onApplyWorkspaceEdit = proc(
        edit: WorkspaceEdit
    ): ApplyWorkspaceEditResult {.gcsafe.} =
      {.cast(gcsafe).}:
        raise newException(
          TransactionRollbackError, "withTransaction: failed to roll back: boom"
        )
    expect TransactionRollbackError:
      e.tick()

suite "editor_lsp - levApplyEdit target validation":
  proc negativeResponseQueued(worker: LspWorker, reqId: string): bool =
    ## A rejected edit must still be answered: queue an lcmdApplyEditResponse
    ## with applied = false and a non-empty reason.
    for cmd in worker.pendingCommandsForTest():
      if cmd.kind == lcmdApplyEditResponse and cmd.applyEditReqIdJson == reqId and
          not cmd.applyEditApplied and cmd.applyEditFailureReason.len > 0:
        return true
    false

  proc positiveResponseQueued(worker: LspWorker, reqId: string): bool =
    ## An applied edit must be answered: queue an lcmdApplyEditResponse
    ## with applied = true and an empty reason.
    for cmd in worker.pendingCommandsForTest():
      if cmd.kind == lcmdApplyEditResponse and cmd.applyEditReqIdJson == reqId and
          cmd.applyEditApplied and cmd.applyEditFailureReason.len == 0:
        return true
    false

  test "rejects an applyEdit with a non-file target URI without the callback":
    # Bad target URIs must not reach the apply callback.
    privateAccess(LspIntegration)
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    worker.enqueueEventForTest(
      LspEvent(
        kind: levApplyEdit,
        applyEditReqIdJson: "7",
        applyEditEditJson: $(%*{"changes": {"untitled:Untitled-1": []}}),
      )
    )
    e.lsp.service.workers["nim"] = worker
    var callbackCalled = false
    e.lsp.service.onApplyWorkspaceEdit = proc(
        edit: WorkspaceEdit
    ): ApplyWorkspaceEditResult {.gcsafe.} =
      {.cast(gcsafe).}:
        callbackCalled = true
        (applied: true, failureReason: none(string))
    e.tick()
    check not callbackCalled
    check negativeResponseQueued(worker, "7")

  test "rejects an applyEdit whose documentChanges targets a non-file URI":
    privateAccess(LspIntegration)
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    worker.enqueueEventForTest(
      LspEvent(
        kind: levApplyEdit,
        applyEditReqIdJson: "7",
        applyEditEditJson:
          $(%*{"documentChanges": [{"textDocument": {"uri": "untitled:Untitled-1"}}]}),
      )
    )
    e.lsp.service.workers["nim"] = worker
    var callbackCalled = false
    e.lsp.service.onApplyWorkspaceEdit = proc(
        edit: WorkspaceEdit
    ): ApplyWorkspaceEditResult {.gcsafe.} =
      {.cast(gcsafe).}:
        callbackCalled = true
        (applied: true, failureReason: none(string))
    e.tick()
    check not callbackCalled
    check negativeResponseQueued(worker, "7")

  test "rejects an applyEdit carrying file operations without the callback":
    # File operations must not reach a weaker callback either.
    privateAccess(LspIntegration)
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    worker.enqueueEventForTest(
      LspEvent(
        kind: levApplyEdit,
        applyEditReqIdJson: "7",
        applyEditEditJson: $(%*{"documentChanges": [{"kind": "rename"}]}),
      )
    )
    e.lsp.service.workers["nim"] = worker
    var callbackCalled = false
    e.lsp.service.onApplyWorkspaceEdit = proc(
        edit: WorkspaceEdit
    ): ApplyWorkspaceEditResult {.gcsafe.} =
      {.cast(gcsafe).}:
        callbackCalled = true
        (applied: true, failureReason: none(string))
    e.tick()
    check not callbackCalled
    check negativeResponseQueued(worker, "7")

  test "rejects an applyEdit mixing a valid and an invalid target URI":
    # All-or-nothing: a single malformed target refuses the whole edit.
    privateAccess(LspIntegration)
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    worker.enqueueEventForTest(
      LspEvent(
        kind: levApplyEdit,
        applyEditReqIdJson: "7",
        applyEditEditJson: $(%*{"changes": {"file:///ok.nim": [], "untitled:Bad": []}}),
      )
    )
    e.lsp.service.workers["nim"] = worker
    var callbackCalled = false
    e.lsp.service.onApplyWorkspaceEdit = proc(
        edit: WorkspaceEdit
    ): ApplyWorkspaceEditResult {.gcsafe.} =
      {.cast(gcsafe).}:
        callbackCalled = true
        (applied: true, failureReason: none(string))
    e.tick()
    check not callbackCalled
    check negativeResponseQueued(worker, "7")

  test "forwards an applyEdit with a well-formed file URI to the callback":
    privateAccess(LspIntegration)
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    worker.enqueueEventForTest(
      LspEvent(
        kind: levApplyEdit,
        applyEditReqIdJson: "7",
        applyEditEditJson: $(%*{"changes": {"file:///t.nim": []}}),
      )
    )
    e.lsp.service.workers["nim"] = worker
    var callbackCalled = false
    e.lsp.service.onApplyWorkspaceEdit = proc(
        edit: WorkspaceEdit
    ): ApplyWorkspaceEditResult {.gcsafe.} =
      {.cast(gcsafe).}:
        callbackCalled = true
        (applied: true, failureReason: none(string))
    e.tick()
    check callbackCalled
    check positiveResponseQueued(worker, "7")

  test "forwards an applyEdit with a well-formed documentChanges URI":
    privateAccess(LspIntegration)
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    worker.enqueueEventForTest(
      LspEvent(
        kind: levApplyEdit,
        applyEditReqIdJson: "7",
        applyEditEditJson:
          $(%*{"documentChanges": [{"textDocument": {"uri": "file:///t.nim"}}]}),
      )
    )
    e.lsp.service.workers["nim"] = worker
    var callbackCalled = false
    e.lsp.service.onApplyWorkspaceEdit = proc(
        edit: WorkspaceEdit
    ): ApplyWorkspaceEditResult {.gcsafe.} =
      {.cast(gcsafe).}:
        callbackCalled = true
        (applied: true, failureReason: none(string))
    e.tick()
    check callbackCalled
    check positiveResponseQueued(worker, "7")

  test "forwards an applyEdit when documentChanges is valid and changes is not":
    # documentChanges takes precedence; the ignored changes map is not checked.
    privateAccess(LspIntegration)
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    worker.enqueueEventForTest(
      LspEvent(
        kind: levApplyEdit,
        applyEditReqIdJson: "7",
        applyEditEditJson: $(
          %*{
            "documentChanges": [{"textDocument": {"uri": "file:///t.nim"}}],
            "changes": {"untitled:Bad": []},
          }
        ),
      )
    )
    e.lsp.service.workers["nim"] = worker
    var callbackCalled = false
    e.lsp.service.onApplyWorkspaceEdit = proc(
        edit: WorkspaceEdit
    ): ApplyWorkspaceEditResult {.gcsafe.} =
      {.cast(gcsafe).}:
        callbackCalled = true
        (applied: true, failureReason: none(string))
    e.tick()
    check callbackCalled
    check positiveResponseQueued(worker, "7")

suite "editor_lsp - rename path formatting":
  test "sanitizeForLog replaces C0 controls with ?":
    check sanitizeForLog("a\nb\rc\td\x1b") == "a?b?c?d?"
    check sanitizeForLog("/tmp/normal.nim") == "/tmp/normal.nim"
    check sanitizeForLog("") == ""
    check sanitizeForLog("a\x7Fb") == "a?b"
    check sanitizeForLog("\x7F") == "?"
    check sanitizeForLog("a b") == "a b"
    check sanitizeForLog("a\x7F\nb") == "a??b"

  test "formatPathList sanitizes, truncates count and chars":
    let many = @[
      "/tmp/a.nim", "/tmp/b.nim", "/tmp/c.nim", "/tmp/d.nim", "/tmp/e.nim",
      "/tmp/f.nim", "/tmp/g.nim", "/tmp/h.nim", "/tmp/i.nim", "/tmp/j.nim",
      "/tmp/k.nim", "/tmp/l.nim",
    ]
    let formatted = formatPathList(many)
    check formatted.contains(" and 2 more")
    check not formatted.contains("/tmp/k.nim")
    # Control-char sanitization
    check formatPathList(@["/tmp/a\nb.nim"]) == "/tmp/a?b.nim"
    # Char cap - count truncation alone
    check formatted.runeLen <= MaxRenamePathListChars
    # Char cap - char truncation with 10 long paths exceeding 800 runes
    var longPaths: seq[string] = @[]
    for i in 0 ..< 10:
      longPaths.add("/very/long/path/number_" & $i & "_" & "x".repeat(60) & ".nim")
    let longFormatted = formatPathList(longPaths)
    check longFormatted.runeLen <= MaxRenamePathListChars
    check longFormatted.endsWith("...")
    # Combined: many long paths should trigger both count and char limits
    # Suffix must survive char truncation (fixed from truncation hiding "and N more").
    var veryLongMany: seq[string] = @[]
    for i in 0 ..< 30:
      veryLongMany.add("/very/long/path/number_" & $i & "_" & "x".repeat(60) & ".nim")
    let veryLongFormatted = formatPathList(veryLongMany)
    check veryLongFormatted.runeLen <= MaxRenamePathListChars
    check veryLongFormatted.contains(" and 20 more")
    check veryLongFormatted.contains("...")

  test "formatPathList empty returns empty":
    check formatPathList(@[]) == ""

  test "formatPathList sanitizes DEL as well":
    check formatPathList(@["/tmp/a\x7Fb.nim"]) == "/tmp/a?b.nim"
    check sanitizeForLog("/tmp/a\x7F\nb.nim") == "/tmp/a??b.nim"

suite "editor_lsp - applyWorkspaceEditFromServer logging":
  test "includes truncated, sanitized path in status and LSP log":
    let tmpDir = getTempDir() / "moe_test_server_edit_log"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)

    let path = tmpDir / "synced_log.nim"
    privateAccess(LspService)
    let e = createTestEditor()
    e.lsp.enabled = true
    e.lsp.service.liveWorkerOverride = proc(p: string): bool =
      true
    # No-thread worker: queue stands in for the server.
    e.lsp.service.workers["nim"] = newLspWorker("nim").get

    clearLspMessageLog()

    let buf = e.activeBuffer()
    buf.takeName(path)
    check buf.insertText(BufferPosition(line: 0, column: 0), "aaa").isOk
    e.openBufferWithLsp(buf)
    e.markDelivered(path)
    e.maybeUpdateLsp()

    var changes = initTable[string, seq[lspTypes.TextEdit]]()
    changes[pathToUri(path)] =
      @[lspTypes.TextEdit(`range`: lspTypes.newRange(0, 0, 0, 3), newText: "xxx")]
    let edit = lspTypes.WorkspaceEdit(
      changes: some(changes), documentChanges: none(seq[lspTypes.TextDocumentEdit])
    )

    let res = e.applyWorkspaceEditFromServer(edit)
    check res.applied
    check e.state.statusMessage.contains("Applied server edit")
    check e.state.statusMessage.contains("synced_log.nim")
    check getLspMessageLog().len > 0
    check getLspMessageLog()[^1].contains("Applied server edit")

suite "editor_lsp - rename path helpers":
  test "sanitizeForLog covers rename originalWord and newName":
    check sanitizeForLog("foo\nbar") == "foo?bar"
    check sanitizeForLog("new\x1bName") == "new?Name"
    check sanitizeForLog("a\rb\tc") == "a?b?c"

  test "formatPathList handles mixed buffer and unopened paths for rename":
    # Simulate rename's allPaths (buffer + file) and verify sanitization and limits
    let paths = @["/tmp/open1.nim", "/tmp/\nbad.nim", "/tmp/open2.nim"]
    let formatted = formatPathList(paths)
    check formatted.contains("/tmp/open1.nim")
    check formatted.contains("/tmp/?bad.nim")
    check formatted.contains("/tmp/open2.nim")

  test "non-ASCII path respects runeLen limit":
    let nonAscii = "/tmp/あ".repeat(200) & ".nim" # multi-byte runes
    let single = formatPathList(@[nonAscii])
    # Should be truncated by runeLen, not byte len, and use rune-based capacity
    check single.runeLen <= MaxRenamePathListChars
    if nonAscii.runeLen > MaxRenamePathListChars:
      check single.endsWith("...")

suite "lsp_integration - applyWorkspaceEdit sanitization":
  test "invalid URI with control chars is sanitized in error":
    var buffers: seq[TextBuffer] = @[]
    # Use unsupported scheme with control char so validateLocalFileUri rejects and error contains URI
    let badUri = "http://tmp/a\nb\x7F.nim"
    var changes = initTable[string, seq[lspTypes.TextEdit]]()
    changes[badUri] =
      @[lspTypes.TextEdit(`range`: lspTypes.newRange(0, 0, 0, 0), newText: "x")]
    let edit = lspTypes.WorkspaceEdit(
      changes: some(changes), documentChanges: none(seq[lspTypes.TextDocumentEdit])
    )
    let res = applyWorkspaceEdit(buffers, edit)
    check res.isErr
    check not res.error.contains("\n")
    check not res.error.contains("\x7F")
    check res.error.contains("?")

  test "unopened file path with control chars is sanitized when rejected":
    var buffers: seq[TextBuffer] = @[]
    # Use percent-encoded control char so it passes URI validation but decodes to control
    let uri = "file:///tmp/a%0Ab.nim"
    var changes = initTable[string, seq[lspTypes.TextEdit]]()
    changes[uri] =
      @[lspTypes.TextEdit(`range`: lspTypes.newRange(0, 0, 0, 0), newText: "x")]
    let edit = lspTypes.WorkspaceEdit(
      changes: some(changes), documentChanges: none(seq[lspTypes.TextDocumentEdit])
    )
    let res = applyWorkspaceEdit(buffers, edit)
    check res.isErr
    check not res.error.contains("\n")
    check res.error.contains("?")

  test "formatEditPathList warning suffix survives truncation with control chars":
    let many = @["/tmp/a\nb.nim", "/tmp/c\x7Fd.nim", "/tmp/e\rb.nim"]
    let formatted = formatEditPathList(many)
    check not formatted.contains("\n")
    check not formatted.contains("\r")
    check not formatted.contains("\x7F")
    check formatted.contains("?")

  test "sanitizeEditPath replaces C1 controls and shows undecodable bytes":
    check sanitizeEditPath("/tmp/a\xC2\x9B2J.nim") == "/tmp/a?2J.nim"
    check sanitizeEditPath("/tmp/a\x9Bb.nim") == "/tmp/a<9b>b.nim"
    check sanitizeEditPath("/tmp/a\xC2\x1Bb.nim") == "/tmp/a<c2>?b.nim"
    check sanitizeEditPath("/tmp/café.nim") == "/tmp/café.nim"

suite "editor_lsp - applyWorkspaceEditFromServer failure logging":
  test "failure sanitizes and logs to LSP message log":
    let tmpDir = getTempDir() / "moe_test_server_edit_fail_log"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)
    let path = tmpDir / "fail_log.nim"
    let e = createTestEditor()
    e.lsp.enabled = true
    e.lsp.service.liveWorkerOverride = proc(p: string): bool =
      true
    clearLspMessageLog()
    let buf = e.activeBuffer()
    buf.takeName(path)
    check buf.insertText(BufferPosition(line: 0, column: 0), "aaa").isOk
    e.openBufferWithLsp(buf)
    e.maybeUpdateLsp()
    # Craft edit with invalid URI containing control char to force failure
    let badUri = "file:///tmp/fail\nbad.nim"
    var changes = initTable[string, seq[lspTypes.TextEdit]]()
    changes[badUri] =
      @[lspTypes.TextEdit(`range`: lspTypes.newRange(0, 0, 0, 0), newText: "x")]
    let edit = lspTypes.WorkspaceEdit(
      changes: some(changes), documentChanges: none(seq[lspTypes.TextDocumentEdit])
    )
    let res = e.applyWorkspaceEditFromServer(edit)
    check not res.applied
    check res.failureReason.isSome
    check not res.failureReason.get.contains("\n")
    check e.state.statusMessage.contains("Failed to apply server edit")
    check not e.state.statusMessage.contains("\n")
    check getLspMessageLog().len > 0
    check getLspMessageLog()[^1].contains("Failed to apply server edit")
    check not getLspMessageLog()[^1].contains("\n")

suite "editor_lsp - helper - buildModifiedPathSuffix":
  test "deduplicates path collection logic and sanitizes":
    let tmpDir = getTempDir() / "moe_test_suffix_helper"
    createDir(tmpDir)
    defer:
      removeDir(tmpDir)
    let p1 = tmpDir / "a.nim"
    let p2 = tmpDir / "b.nim"
    let e = createTestEditor()
    let b1 = newTextBuffer()
    b1.takeName(p1)
    let b2 = newTextBuffer()
    b2.takeName(p2)
    e.buffers = @[b1, b2]
    let res = WorkspaceEditResult(modifiedCount: 2, modifiedBufferIndexes: @[0, 1])
    let suffix = e.buildModifiedPathSuffix(res)
    check suffix.contains("a.nim")
    check suffix.contains("b.nim")
    check suffix.startsWith(": ")
  test "buildModifiedPathSuffix handles empty and sanitizes control characters":
    let e = createTestEditor()
    let empty = WorkspaceEditResult(modifiedCount: 0, modifiedBufferIndexes: @[])
    check e.buildModifiedPathSuffix(empty) == ""
    let bad = newTextBuffer()
    bad.takeName("/tmp/a\nb.nim")
    e.buffers = @[bad]
    let withBad = WorkspaceEditResult(modifiedCount: 1, modifiedBufferIndexes: @[0])
    let s = e.buildModifiedPathSuffix(withBad)
    check s.contains("?")
    check not s.contains("\n")

suite "editor_lsp - recoverFromFailedWorkspaceEdit":
  let tmpDir = getTempDir() / "moe_test_recover_failed_edit"

  setup:
    removeDir(tmpDir)
    createDir(tmpDir)

  teardown:
    removeDir(tmpDir)

  proc editTargeting(path: string): lspTypes.WorkspaceEdit =
    var changes = initTable[string, seq[lspTypes.TextEdit]]()
    changes[pathToUri(path)] =
      @[lspTypes.TextEdit(`range`: lspTypes.newRange(0, 0, 0, 1), newText: "x")]
    lspTypes.WorkspaceEdit(
      changes: some(changes), documentChanges: none(seq[lspTypes.TextDocumentEdit])
    )

  proc withReachableServer(path: string): Editor =
    ## Editor with server holding path at empty text.
    privateAccess(LspIntegration)
    result = createTestEditor()
    result.lsp.enabled = true
    result.lsp.service.liveWorkerOverride = proc(p: string): bool =
      true
    result.lsp.documents[canonicalPath(fullName(path).get)] =
      initLspDocumentState(1, "", delivered = true)

  test "re-syncs a target the half-applied edit left modified":
    # applyWorkspaceEdit commits buffer by buffer, so a failure partway through
    # leaves earlier targets modified but unsynced.
    privateAccess(LspIntegration)
    let path = tmpDir / "modified.nim"
    let e = withReachableServer(path)
    let buf = e.activeBuffer()
    buf.takeName(path)
    check buf.insertText(BufferPosition(line: 0, column: 0), "hello").isOk

    e.recoverFromFailedWorkspaceEdit(editTargeting(path), "Failed to apply edits: boom")

    check e.lsp.documents[canonicalPath(fullName(path).get)].shadow ==
      buf.getTextString()
    check e.syncedVersion(buf) == buf.contentVersion
    check buf.contentVersion > 0

  test "skips the re-sync when the rollback itself failed":
    # Partially reverted text must not become the server's new baseline.
    privateAccess(LspIntegration)
    let path = tmpDir / "inconsistent.nim"
    let e = withReachableServer(path)
    let buf = e.activeBuffer()
    buf.takeName(path)
    check buf.insertText(BufferPosition(line: 0, column: 0), "hello").isOk

    e.recoverFromFailedWorkspaceEdit(
      editTargeting(path), "Failed to apply edits: boom" & BufferStateInconsistentSuffix
    )

    check e.lsp.documents[canonicalPath(fullName(path).get)].shadow == ""
    check not e.hasSyncRecord(buf)

  test "leaves a buffer outside the edit's targets alone":
    let e = createTestEditor()
    let buf = e.activeBuffer()
    buf.takeName(tmpDir / "untouched.nim")
    check buf.insertText(BufferPosition(line: 0, column: 0), "hello").isOk
    e.noteSyncedAt(buf, 0)

    e.recoverFromFailedWorkspaceEdit(
      editTargeting(tmpDir / "other.nim"), "Failed to apply edits: boom"
    )

    check e.syncedVersion(buf) == 0

  test "re-clamps a cursor left past a shrunk buffer's end":
    let e = createTestEditor()
    let buf = e.activeBuffer()
    buf.takeName(tmpDir / "shrunk.nim")
    check buf.insertText(BufferPosition(line: 0, column: 0), "hello").isOk
    e.activeWindow.cursor = BufferPosition(line: 99, column: 99)

    e.recoverFromFailedWorkspaceEdit(
      editTargeting(tmpDir / "shrunk.nim"), "Failed to apply edits: boom"
    )

    check e.activeWindow.cursor.line < buf.len
