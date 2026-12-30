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

## Tests for editor_frame.nim

import std/[unittest, options, os, tables, monotimes, times, importutils]

import pkg/celina

import std/strutils

import ../src/moepkg/[types, editor, config, message_log, editor_notify, setting_issue]
import ../src/moepkg/[highlight, editor_window, hover_popup, setting_options]
import ../src/moepkg/[completion, render_utils, popup_render]
from ../src/moepkg/signature_help import shsActive, cursorGap
from ../src/moepkg/command_completion import CommandCompletionEntry, ccsActive
import ../src/moepkg/command_handlers/[handler_result, result_processor]
from ../src/moepkg/command_handlers/command_mode_handler import
  handleCommandModeKeyCombo
from ../src/moepkg/key_bindings import KeyCombo, SpecialKey
import ../src/moepkg/editor_frame {.all.}
import ../src/moepkg/buffer {.all.}
from ../src/moepkg/command_handlers/insert_commands import openTypingSession
import ../src/moepkg/buffer/core {.all.}

suite "tick - forced Insert mode boundaries":
  test "commits an idle edit group and stays in Insert":
    let config = newEditorConfig()
    config.standard.forceInsertMode = true
    let e = newEditor(config)
    require e.activeBuffer.openTypingSession(e.state) == ""
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello").isOk
    e.cursor = BufferPosition(line: 0, column: 5)
    e.state.timing.lastInputTime = getMonoTime() - initDuration(milliseconds = 600)

    e.tick()

    check e.activeBuffer.undoStack.len == 1
    check not e.activeBuffer.inTransaction
    check e.state.mode == EditorMode.Insert

suite "tick - frontend Git status subscription":
  test "does not maintain Git status without a display or frontend consumer":
    let
      config = newEditorConfig()
      e = newEditor(config)
      activeBuffer = e.activeBuffer
    e.config.standard.statusLine = false
    e.config.git.showChangedLine = false
    activeBuffer.takeName(getTempDir() / "moe-no-git-status-consumer.txt")

    e.tick()

    check not e.state.git.diffEntries.hasKey(activeBuffer.id)
    check not e.state.git.branchEntries.hasKey(activeBuffer.id)

  test "maintains active Git status for a frontend when TUI indicators are hidden":
    let
      config = newEditorConfig()
      e = newEditor(config)
      activeBuffer = e.activeBuffer
    e.config.standard.statusLine = false
    e.config.git.showChangedLine = false
    activeBuffer.takeName(getTempDir() / "moe-frontend-git-status.txt")
    e.setFrontendGitStatusEnabled(true)

    e.tick()

    check e.state.git.diffEntries.hasKey(activeBuffer.id)
    check not e.state.git.diffEntries[activeBuffer.id].forced
    check e.state.git.branchEntries.hasKey(activeBuffer.id)

suite "buffer content notices":
  test "warns once for a buffer holding undecodable bytes":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    let buf = e.activeBuffer
    buf.takeName(getTempDir() / "moe-raw-notify.txt")
    buf.keepRaw = true
    clearMessageLog()

    buf.noteContent()

    e.drainNotices([buf])
    check buf.reportedContentKind == ucRaw
    check "undecodable bytes" in e.state.statusMessage

    # The latch keeps a second open of the same buffer quiet.
    e.state.setStatusQuiet("")
    buf.noteContent()
    e.drainNotices([buf])
    check e.state.statusMessage == ""

  test "warns again after the content goes back to ordinary and bad again":
    # Becoming ordinary has to clear the latch. Leaving it set would silence
    # the warning the next time the same kind comes back, and the refusals it
    # explains (join, substitute, case, indent, replace, LSP) would then have
    # nothing on screen accounting for them.
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    let buf = e.activeBuffer
    buf.takeName(getTempDir() / "moe-raw-recovered-notify.txt")
    buf.keepRaw = true
    clearMessageLog()

    buf.noteContent()

    e.drainNotices([buf])
    check buf.reportedContentKind == ucRaw

    # Reload: the file now decodes cleanly.
    buf.keepRaw = false
    e.state.setStatusQuiet("")
    buf.noteContent()
    e.drainNotices([buf])
    check buf.reportedContentKind == ucOrdinary
    check e.state.statusMessage == ""

    # Reload again: undecodable once more, so warn once more.
    buf.keepRaw = true
    buf.noteContent()
    e.drainNotices([buf])
    check buf.reportedContentKind == ucRaw
    check "undecodable bytes" in e.state.statusMessage

  test "a raw buffer with NUL bytes gets one message naming both":
    # Two notifications would share the status line with popups off, leaving
    # only the second visible.
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    let buf = e.activeBuffer
    buf.takeName(getTempDir() / "moe-raw-nul-notify.txt")
    buf.keepRaw = true
    buf.hasBinaryContent = true
    clearMessageLog()

    buf.noteContent()

    e.drainNotices([buf])

    check "undecodable bytes and NUL bytes" in e.state.statusMessage
    check "held raw" in e.state.statusMessage

  test "warns once for a decodable buffer holding NUL bytes":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    let buf = e.activeBuffer
    buf.takeName(getTempDir() / "moe-nul-notify.txt")
    buf.hasBinaryContent = true
    clearMessageLog()

    buf.noteContent()

    e.drainNotices([buf])
    check buf.reportedContentKind == ucBinary
    check "binary content (NUL bytes)" in e.state.statusMessage

    e.state.setStatusQuiet("")
    buf.noteContent()
    e.drainNotices([buf])
    check e.state.statusMessage == ""

  test "warns again when a reload changes what is unusual about the content":
    # The latch is keyed by kind: a raw buffer that reloads as decodable-with-NUL
    # would otherwise keep the "held raw" notice standing while it is no longer
    # true, and the user would never hear about the NUL bytes.
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    let buf = e.activeBuffer
    buf.takeName(getTempDir() / "moe-kind-change-notify.txt")
    buf.keepRaw = true
    clearMessageLog()

    buf.noteContent()

    e.drainNotices([buf])
    check "undecodable bytes" in e.state.statusMessage

    # Reload: the bytes now decode, but they still hold NUL.
    buf.keepRaw = false
    buf.hasBinaryContent = true
    e.state.setStatusQuiet("")

    buf.noteContent()

    e.drainNotices([buf])

    check buf.reportedContentKind == ucBinary
    check "binary content (NUL bytes)" in e.state.statusMessage

  test "warns again when a raw buffer reloads with NUL bytes":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    let buf = e.activeBuffer
    buf.takeName(getTempDir() / "moe-raw-gains-nul-notify.txt")
    buf.keepRaw = true
    clearMessageLog()

    buf.noteContent()

    e.drainNotices([buf])
    check e.state.statusMessage.count("NUL") == 0

    buf.hasBinaryContent = true
    e.state.setStatusQuiet("")

    buf.noteContent()

    e.drainNotices([buf])

    check buf.reportedContentKind == ucRawBinary
    check "undecodable bytes and NUL bytes" in e.state.statusMessage

  test "stays quiet for a decodable buffer":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    let buf = e.activeBuffer
    buf.takeName(getTempDir() / "moe-text-notify.txt")
    e.state.setStatusQuiet("")
    clearMessageLog()

    buf.noteContent()

    e.drainNotices([buf])

    check buf.reportedContentKind == ucOrdinary
    check e.state.statusMessage == ""

suite "drainNotices":
  proc rawBuffer(e: Editor, name: string): TextBuffer =
    result = newTextBuffer()
    result.takeName(getTempDir() / name)
    result.keepRaw = true
    result.noteContent()

  test "two buffers coming into view together get one report":
    # With popups off the status line holds a single message, so reporting
    # them one after another would leave only the last one readable.
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    let
      a = e.rawBuffer("moe-drain-a.txt")
      b = e.rawBuffer("moe-drain-b.txt")
    clearMessageLog()

    e.drainNotices([a, b])

    check e.state.statusMessage.count('\n') == 1
    check "moe-drain-a.txt" in e.state.statusMessage
    check "moe-drain-b.txt" in e.state.statusMessage
    # The log keeps them apart.
    check getMessageLog().len == 2

  test "a buffer shown twice says nothing the second time":
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    let buf = e.rawBuffer("moe-drain-twice.txt")
    clearMessageLog()

    e.drainNotices([buf, buf])

    check getMessageLog().len == 1

  test "a drained buffer stays quiet on the next pass":
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    let buf = e.rawBuffer("moe-drain-again.txt")

    e.drainNotices([buf])
    e.state.setStatusQuiet("")
    e.drainNotices([buf])

    check e.state.statusMessage == ""

  test "a buffer that owes nothing leaves the status line alone":
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    let buf = newTextBuffer()
    buf.takeName(getTempDir() / "moe-drain-quiet.txt")
    e.state.setStatusQuiet("standing message")

    e.drainNotices([buf])

    check e.state.statusMessage == "standing message"

suite "tickBufferNotes":
  proc rawBufferNamed(name: string): TextBuffer =
    result = newTextBuffer()
    result.takeName(getTempDir() / name)
    result.keepRaw = true
    result.noteContent()

  test "reports for a split the user has not moved into":
    # A split is on screen whether or not it holds the cursor, so its notices
    # are due now rather than when the user steps across.
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    let split = EditorWindow(viewBuffer: rawBufferNamed("moe-tick-split.txt"))
    e.windowManager.windows.add split
    clearMessageLog()

    e.tickBufferNotes()

    check "moe-tick-split.txt" in e.state.statusMessage
    check getMessageLog().len == 1

  test "a buffer no window shows keeps what it owes":
    # `:lspRename` loads project files with nothing showing them.
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    let offscreen = rawBufferNamed("moe-tick-offscreen.txt")
    clearMessageLog()

    e.tickBufferNotes()

    check getMessageLog().len == 0
    check offscreen.pendingNotices.len == 1

  test "stays quiet once every buffer on screen has been drained":
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    e.windowManager.windows.add EditorWindow(
      viewBuffer: rawBufferNamed("moe-tick-drained.txt")
    )

    e.tickBufferNotes()
    e.state.setStatusQuiet("")
    e.tickBufferNotes()

    check e.state.statusMessage == ""

suite "notifyAll - bounded delivery":
  test "a long report is cut short on screen and kept whole in the log":
    # A line the display drops is never reported again, so the log keeps it.
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    var msgs: seq[string]
    for i in 0 ..< 20:
      msgs.add "note " & $i
    clearMessageLog()

    e.notifyAll(msgs, nlWarning)

    check e.state.statusMessage.count('\n') + 1 == MaxNotifiedLines
    check "note 0" in e.state.statusMessage
    check "and 13 more (:messages)" in e.state.statusMessage
    check getMessageLog().len == 20
    check getMessageLog()[19] == "note 19"

  test "a report below a standing one leaves all of it on screen":
    # Bounded by the screen in the first case, by the status area in the second.
    for (height, standingRows, shownNotes) in [(8, 4, 2), (24, 8, 1)]:
      let e = newEditor(newEditorConfig())
      e.config.notification.popupNotifications = false
      e.screenSize.height = height
      var standing, msgs: seq[string]
      for i in 0 ..< standingRows:
        standing.add "config " & $i
      for i in 0 ..< 8:
        msgs.add "note " & $i
      e.state.setStatusQuiet(standing.join("\n"))
      clearMessageLog()

      e.notifyAll(msgs, nlWarning, belowStatus = true)

      let expected =
        standing & msgs[0 ..< shownNotes] &
        @["... and " & $(8 - shownNotes) & " more (:messages)"]
      check e.state.statusMessage.split('\n') == expected
      check expected.len <= min(height - 1, MaxStatusMessageLines)
      check getMessageLog() == msgs

  test "a screen shorter than the bound keeps the head of the report":
    # The status line area is rendered from its last row up, so a report
    # taller than the screen would lose the messages it chose to keep.
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    e.screenSize.height = 4
    var msgs: seq[string]
    for i in 0 ..< 20:
      msgs.add "note " & $i
    clearMessageLog()

    e.notifyAll(msgs, nlWarning)

    let lines = e.state.statusMessage.split('\n')
    check lines.len <= 3
    check lines[0] == "note 0"
    check lines[^1].endsWith "more (:messages)"
    check getMessageLog().len == 20

  test "a popup report is bounded by the rows it wraps to, not by message count":
    # A notice wraps to more than one row, so counting messages instead of
    # rows would let eight of them blanket the editor.
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = true
    let mgr = e.state.notificationPopup
    var msgs: seq[string]
    for i in 0 ..< 20:
      msgs.add "/very/long/path/to/some/file" & $i &
        ".nim: the setting is out of range and was dropped"
    clearMessageLog()

    e.notifyAll(msgs, nlWarning)

    check mgr.queue.len == 1
    check mgr.queue[0].lines.len <= MaxNotifiedLines
    check mgr.queue[0].lines[^1].endsWith "more (:messages)"
    check getMessageLog().len == 20

  test "a narrow popup counts the rows the \"and N more\" line itself wraps to":
    # That line wraps like any other message, so budgeting it as a single row
    # lets the report overrun its bound.
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = true
    let mgr = e.state.notificationPopup
    mgr.maxWidth = 12
    var msgs: seq[string]
    for i in 0 ..< 20:
      msgs.add "note " & $i & " abcdefghij"
    clearMessageLog()

    e.notifyAll(msgs, nlWarning)

    check mgr.queue.len == 1
    check mgr.queue[0].lines.len <= MaxNotifiedLines
    check mgr.queue[0].lines[^1].endsWith ")"

  test "a report that fits is shown whole":
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    clearMessageLog()

    e.notifyAll(@["one", "two"], nlWarning)

    check e.state.statusMessage == "one\ntwo"
    check getMessageLog().len == 2

suite "reportConfigIssues":
  test "errors come before deprecation notices, all logged":
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false
    var vr = newValidationResult()
    vr.addDeprecated("Old.key", "use New.key")
    vr.addUnknownKey("Bad.key")
    clearMessageLog()

    check e.reportConfigIssues(vr)

    let lines = e.state.statusMessage.split('\n')
    check lines ==
      @[
        "Config error: Unknown key: 'Bad.key'",
        "Config notice: Deprecated key 'Old.key': use New.key",
      ]
    check getMessageLog().len == 2

  test "nothing to report leaves the status line alone":
    let e = newEditor(newEditorConfig())
    e.state.statusMessage = "standing"

    check not e.reportConfigIssues(newValidationResult())
    check e.state.statusMessage == "standing"

suite "notify - routing and logging":
  test "status line route sets the status message":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    clearMessageLog()

    e.notify("hello")

    check e.state.statusMessage == "hello"
    check e.state.notificationPopup.queue.len == 0

  test "popup route queues the message with its level":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = true
    e.state.setStatusQuiet("")
    clearMessageLog()

    e.notify("Build error: boom", nlError)

    check e.state.notificationPopup.queue.len == 1
    check e.state.notificationPopup.queue[0].messages[0] == "Build error: boom"
    check e.state.notificationPopup.queue[0].level == nlError
    check e.state.statusMessage.len == 0

  test "both routes record to the message log":
    # What the log holds must not depend on a display preference: with popups
    # on, the status-line setter (which logs) is bypassed.
    for popups in [false, true]:
      let config = newEditorConfig()
      let e = newEditor(config)
      e.config.notification.popupNotifications = popups
      clearMessageLog()

      e.notify("QuickRun error: boom", nlError)

      check getMessageLog().len == 1
      check getMessageLog()[0] == "QuickRun error: boom"

  test "an overlay does not override the status line preference":
    # An open command / search line must not turn every background
    # notification into a popup for a user who asked for the status line.
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    e.state.overlay = some(okCommand)
    clearMessageLog()

    e.notify("LSP: server ready")

    check e.state.statusMessage == "LSP: server ready"
    check e.state.notificationPopup.queue.len == 0

  test "notifyPopup uses the popup even with popups disabled":
    # For a caller whose message would land on a row an overlay owns.
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    e.state.overlay = some(okCommand)
    e.state.setStatusQuiet("")
    clearMessageLog()

    e.notifyPopup("Paste failed: boom", nlError)

    check e.state.notificationPopup.queue.len == 1
    check e.state.notificationPopup.queue[0].messages[0] == "Paste failed: boom"
    check e.state.notificationPopup.queue[0].level == nlError
    check e.state.statusMessage.len == 0
    check getMessageLog().len == 1

  test "empty message is not logged":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.config.notification.popupNotifications = false
    clearMessageLog()

    e.notify("")

    check getMessageLog().len == 0

proc addLoadingRust(e: Editor, name: string, lines: int): TextBuffer =
  ## A Rust buffer whose initial load stopped after its first 1000-line chunk,
  ## so each frame's sweep advances `settled` by what the budget allows.
  result = newTextBuffer()
  let path = getTempDir() / name
  var content = ""
  for i in 0 ..< lines:
    content.add("let value" & $i & " = " & $i & ";\n")
  writeFile(path, content)
  discard result.loadFile(path)
  removeFile(path)
  e.addBuffer(result)

suite "updateForFrame - split buffer re-parse budget":
  test "advances in-flight re-parses of inactive buffers across frames":
    let config = newEditorConfig()
    let e = newEditor(config)

    # Second buffer with a large Rust file and an in-flight re-parse; it is
    # registered in e.buffers but is not the active buffer.
    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_split.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 5000:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    while buf.continueHighlight(1000):
      discard
    e.addBuffer(buf)

    discard buf.beginTransaction()
    discard buf.insert(0, "/* inserted")
    discard buf.commitTransaction()
    # Start the flight (as the render pass would for a visible split buffer).
    check buf.updateHighlight(100)
    check buf.highlightLeft

    let frameBuffer = newBuffer(80, 24)
    let oldFrontier = buf.incrementalHighlight.settled - 1
    # The frame must advance the inactive buffer's re-parse from its loop, not
    # wait for the buffer to become active again.
    discard e.updateForFrame(frameBuffer)
    check buf.highlightLeft
    check buf.incrementalHighlight.settled - 1 > oldFrontier

    var frames = 1
    while buf.highlightLeft and frames < 100:
      discard e.updateForFrame(frameBuffer)
      inc frames
    check frames < 100
    check not buf.highlightLeft
    check buf.incrementalHighlight.lineStates.len == buf.len

  test "a new edit mid-re-parse goes on from the settled rows":
    let config = newEditorConfig()
    let e = newEditor(config)

    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_restart.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 5000:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    while buf.continueHighlight(1000):
      discard
    e.addBuffer(buf)

    discard buf.beginTransaction()
    discard buf.insert(0, "/* inserted")
    discard buf.commitTransaction()
    check buf.updateHighlight(100)
    check buf.highlightLeft
    check buf.incrementalHighlight.settled == 100

    let frameBuffer = newBuffer(80, 24)
    # Below the settled rows, so the next frame parses on as it would have.
    discard buf.beginTransaction()
    discard buf.insert(1000, "let second = 1;")
    discard buf.commitTransaction()
    discard e.updateForFrame(frameBuffer)

    check buf.incrementalHighlight.settled == 1100

    var frames = 1
    while buf.highlightLeft and frames < 100:
      discard e.updateForFrame(frameBuffer)
      inc frames
    check frames < 100
    check not buf.highlightLeft
    check buf.incrementalHighlight.lineStates.len == buf.len

  test "advances the active buffer's in-flight re-parse across frames":
    # The active-buffer branch (updateHighlight / continueHighlight
    # on the frame's active buffer) must drive a multi-frame flight, not just
    # the inactive-buffer loop.
    let config = newEditorConfig()
    let e = newEditor(config)
    # One slice a frame, so the flight is still on after the first.
    e.state.timing.highlightFrameMs = 0

    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_active.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 5000:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    while buf.continueHighlight(1000):
      discard
    e.addBuffer(buf)
    # Make it the active buffer so the frame drives it from the active-buffer
    # branch instead of the inactive-buffer loop.
    e.activeWindow.setTab(buf)

    discard buf.beginTransaction()
    discard buf.insert(0, "/* inserted")
    discard buf.commitTransaction()
    check buf.updateHighlight(100)
    check buf.highlightLeft
    let oldFrontier = buf.incrementalHighlight.settled - 1

    # Continuation frames change no content, so the LSP overlay caches must
    # stay valid while the flight advances and after it completes; only a
    # fresh edit invalidates.
    e.state.lspCache.inlayHintCache.isValid = true
    e.state.lspCache.semanticTokensCache = SemanticTokensCache(isValid: true)

    let frameBuffer = newBuffer(80, 24)
    discard e.updateForFrame(frameBuffer)
    check buf.highlightLeft
    check buf.incrementalHighlight.settled - 1 > oldFrontier
    # Still in flight after this frame: no invalidation.
    check e.state.lspCache.inlayHintCache.isValid
    check e.state.lspCache.semanticTokensCache.isValid

    var frames = 1
    while buf.highlightLeft and frames < 100:
      e.state.lspCache.inlayHintCache.isValid = true
      e.state.lspCache.semanticTokensCache = SemanticTokensCache(isValid: true)
      discard e.updateForFrame(frameBuffer)
      inc frames
    check frames < 100
    check not buf.highlightLeft
    check buf.incrementalHighlight.lineStates.len == buf.len
    # The frame that completed the flight changed no content: the overlay
    # caches stay valid.
    check e.state.lspCache.inlayHintCache.isValid
    check e.state.lspCache.semanticTokensCache.isValid

  test "a frame advances an in-flight re-parse once, not twice":
    # Regression: the frame's explicit continuation plus the delegation
    # inside `continueHighlight` advanced the same flight twice in
    # the frame's first slices, double-charging the frame budget. The timed
    # loop after them advances it again, so it is off here.
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightFrameMs = 0

    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_single_advance.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 5000:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    while buf.continueHighlight(1000):
      discard
    e.addBuffer(buf)
    e.activeWindow.setTab(buf)

    discard buf.beginTransaction()
    discard buf.insert(0, "/* inserted")
    discard buf.commitTransaction()
    check buf.updateHighlight(100)
    check buf.highlightLeft
    let oldFrontier = buf.incrementalHighlight.settled - 1

    let frameBuffer = newBuffer(80, 24)
    discard e.updateForFrame(frameBuffer)
    check buf.highlightLeft
    # At most one budget slice (1000) per frame; the double advance moved
    # it by ~2000.
    check buf.incrementalHighlight.settled - 1 <= oldFrontier + 1000
    check buf.incrementalHighlight.settled - 1 > oldFrontier

  test "a re-parse completing within a frame charges the shared budget":
    # The inactive-buffer budget must be charged the ACTUAL lines a re-parse
    # consumed, even when the flight completes within the continuation call
    # (a completed trigger used to charge nothing).
    let config = newEditorConfig()
    let e = newEditor(config)

    # A small Rust buffer whose flight completes within the frame's
    # continuation call (~500 lines of remaining work).
    var flightBuf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_charge.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 600:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard flightBuf.loadFile(path)
    while flightBuf.continueHighlight(1000):
      discard
    discard flightBuf.beginTransaction()
    discard flightBuf.insert(0, "/* inserted")
    discard flightBuf.commitTransaction()
    check flightBuf.updateHighlight(100)
    check flightBuf.highlightLeft
    e.addBuffer(flightBuf)

    # Two loading buffers after it in e.buffers order.
    var loading: seq[TextBuffer]
    for i in 0 ..< 2:
      loading.add e.addLoadingRust("moe_test_frame_charge" & $i & ".rs", 10_000)

    let frameBuffer = newBuffer(80, 24)
    discard e.updateForFrame(frameBuffer)

    # The flight completed within the frame's continuation and its actual
    # (~500-line) work was charged, so loading[1] did NOT get a full
    # 1000-line chunk this frame.
    check not flightBuf.highlightLeft
    check loading[0].incrementalHighlight.settled == 2000
    check loading[1].incrementalHighlight.settled < 1999

  test "a trigger completing a flight within a frame charges the shared budget":
    # Regression: a trigger that restarts AND completes a flight within the
    # frame's in-loop updateHighlight call lost its consumed-line charge
    # (the continuation branch reset the counter), so later buffers got more
    # budget than the cap allows.
    let config = newEditorConfig()
    let e = newEditor(config)

    # A small Rust buffer whose flight the frame's trigger restarts from ~0
    # and completes within the same call (~600 lines of work).
    var flightBuf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_trigger_charge.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 600:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard flightBuf.loadFile(path)
    while flightBuf.continueHighlight(1000):
      discard
    discard flightBuf.beginTransaction()
    discard flightBuf.insert(0, "/* inserted")
    discard flightBuf.commitTransaction()
    check flightBuf.updateHighlight(100)
    check flightBuf.highlightLeft
    # A second edit lands mid-flight: the next frame's trigger restarts it
    # from ~0 and completes it within the call.
    discard flightBuf.beginTransaction()
    discard flightBuf.insert(300, "let second = 1;")
    discard flightBuf.commitTransaction()
    e.addBuffer(flightBuf)

    var loading: seq[TextBuffer]
    for i in 0 ..< 2:
      loading.add e.addLoadingRust("moe_test_frame_trigger_charge" & $i & ".rs", 10_000)

    let frameBuffer = newBuffer(80, 24)
    discard e.updateForFrame(frameBuffer)

    # The trigger's ~600-line re-parse is charged to the shared budget:
    # loading[0] gets a full chunk and loading[1] only the rest (without the
    # charge both would load full chunks).
    check not flightBuf.highlightLeft
    check loading[0].incrementalHighlight.settled == 2000
    check loading[1].incrementalHighlight.settled < 1999

  test "inactive buffers share one frame budget":
    let config = newEditorConfig()
    let e = newEditor(config)

    # Three large loading buffers: their initial loads are the only
    # per-frame work. The shared 2000-line budget must cap the aggregate
    # load: the first two buffers consume it and the third is deferred.
    var bufs: seq[TextBuffer]
    for i in 0 ..< 3:
      bufs.add e.addLoadingRust("moe_test_frame_budget" & $i & ".rs", 10_000)

    let frameBuffer = newBuffer(80, 24)
    discard e.updateForFrame(frameBuffer)

    check bufs[0].incrementalHighlight.settled == 2000
    check bufs[1].incrementalHighlight.settled == 2000
    # The budget is exhausted by the first two buffers; the third must not
    # run this frame.
    check bufs[2].incrementalHighlight.settled == 1000

    # ... and the loop catches up on later frames (the front buffers finish
    # first, then the deferred one).
    var frames = 1
    while bufs[2].highlightLeft and frames < 100:
      discard e.updateForFrame(frameBuffer)
      inc frames
    check frames < 100
    check not bufs[2].highlightLeft

  test "the frame loop drives an incomplete initial load of an inactive buffer":
    # Regression: the per-frame load-resume and its `loadLines` budget
    # accounting had no test. Without the resume, an inactive buffer's tail
    # rows stay uncolored.
    let config = newEditorConfig()
    let e = newEditor(config)

    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_load_resume.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 5000:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    # Advance the initial load by one chunk only: the frontier stalls at 999.
    check buf.continueHighlight(1000)
    check buf.highlightLeft
    e.addBuffer(buf)
    # An edit below the load frontier; the load re-parses the uncovered band
    # below the edit.
    discard buf.beginTransaction()
    discard buf.insert(2000, "let inserted = 1;")
    discard buf.commitTransaction()

    let frameBuffer = newBuffer(80, 24)
    # The frame loop must advance the load until the tail rows are covered.
    var frames = 1
    while buf.highlightLeft and frames < 100:
      discard e.updateForFrame(frameBuffer)
      inc frames
    check frames < 100
    check not buf.highlightLeft
    check buf.incrementalHighlight.lineStates.len == buf.len

  test "flag-only edit on an inactive buffer is processed by the frame loop":
    # Regression: the inactive-buffer branch used to gate on
    # lines left to parse, so a flag-only edit (LSP publishDiagnostics)
    # with none was skipped until the buffer became active.
    let config = newEditorConfig()
    let e = newEditor(config)

    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_flag_only.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 200:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    while buf.continueHighlight(1000):
      discard
    e.addBuffer(buf)

    # Simulate an LSP publishDiagnostics that sets the flag with no flight.
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 10,
          startCol: 0,
          endLine: 10,
          endCol: 5,
          severity: bdsError,
          message: "test error",
        )
      ],
    )
    buf.diagnosticsDirty = true
    buf.highlightNeedsUpdate = true
    check not buf.highlightLeft

    let frameBuffer = newBuffer(80, 24)
    discard e.updateForFrame(frameBuffer)

    check not buf.highlightNeedsUpdate
    check not buf.diagnosticsDirty
    check buf.highlight.getSegmentModifiers(10, 2) == {StyleModifier.Undercurl}

  test "render does not advance an in-flight re-parse in the draw pass":
    # Regression: the draw path advanced the active buffer's flight once more
    # per frame (`continueHighlight(1000)` in renderWindow),
    # bypassing the frame budget owned by `updateForFrame`. The draw pass
    # must not advance re-parses at all.
    let config = newEditorConfig()
    let e = newEditor(config)
    # One slice a frame, as the checks below count.
    e.state.timing.highlightFrameMs = 0

    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_render_advance.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 5000:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    while buf.continueHighlight(1000):
      discard
    e.addBuffer(buf)
    e.activeWindow.setTab(buf)

    discard buf.beginTransaction()
    discard buf.insert(0, "/* inserted")
    discard buf.commitTransaction()
    check buf.updateHighlight(100)
    check buf.highlightLeft
    let oldFrontier = buf.incrementalHighlight.settled - 1

    var screenBuffer = newBuffer(80, 24)
    e.render(screenBuffer)

    # `updateForFrame` advances the active buffer by at most one budget slice
    # (1000); a draw-pass advance (the regression) would move the frontier by
    # another 1000, and a per-row advance by ~visibleHeight * 1000.
    if buf.highlightLeft:
      check buf.incrementalHighlight.settled - 1 <= oldFrontier + 1000
      check buf.incrementalHighlight.settled - 1 > oldFrontier
    else:
      check false

  test "a split showing the same buffer does not advance the flight per window":
    # Regression: the draw pass advanced the flight once per window, so
    # N windows showing the same buffer re-parsed up to N*1000 lines per frame
    # outside the frame budget. The budget is owned solely by `updateForFrame`.
    let config = newEditorConfig()
    let e = newEditor(config)
    # One slice a frame, as the checks below count.
    e.state.timing.highlightFrameMs = 0

    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_render_split_advance.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 5000:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    while buf.continueHighlight(1000):
      discard
    e.addBuffer(buf)
    e.activeWindow.setTab(buf)

    discard e.vsplit()
    check e.windowManager.windows.len == 2
    check e.windowManager.windows[0].buffer == buf
    check e.windowManager.windows[1].buffer == buf

    discard buf.beginTransaction()
    discard buf.insert(0, "/* inserted")
    discard buf.commitTransaction()
    check buf.updateHighlight(100)
    check buf.highlightLeft
    let oldFrontier = buf.incrementalHighlight.settled - 1

    var screenBuffer = newBuffer(80, 24)
    e.render(screenBuffer)

    # The flight advances by at most one budget slice (1000); a per-window
    # draw advance (the regression) would move it by ~2000.
    if buf.highlightLeft:
      check buf.incrementalHighlight.settled - 1 <= oldFrontier + 1000
      check buf.incrementalHighlight.settled - 1 > oldFrontier
    else:
      check false

  test "inactive buffers keep advancing while the debug viewer is active":
    # Regression: the sweep must run while the debug viewer holds the focus.
    let config = newEditorConfig()
    let e = newEditor(config)

    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_debug_active.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 5000:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    while buf.continueHighlight(1000):
      discard
    e.addBuffer(buf)
    e.activeWindow.setTab(buf)

    # Simulate an open debug viewer: the new split window becomes the active
    # one and shows a generated (read-only) listing, as `:debug` does.
    discard e.vsplit()
    var debugBuf = newTextBuffer()
    debugBuf.readOnly = true
    e.activeWindow.setView(debugBuf)
    e.activeWindow.modeState = ModeState(kind: mskDebug, debug: DebugViewerState())
    e.state.timing.lastDebugUpdate = getMonoTime()
    e.state.timing.debugUpdateInterval = 60 * 60 * 1000
    check e.activeBuffer() == debugBuf

    discard buf.beginTransaction()
    discard buf.insert(0, "/* inserted")
    discard buf.commitTransaction()
    check buf.updateHighlight(100)
    check buf.highlightLeft
    let oldFrontier = buf.incrementalHighlight.settled - 1

    var screenBuffer = newBuffer(80, 24)
    e.render(screenBuffer)

    # The sweep advances `buf` by at most one budget slice (1000) even though
    # the debug buffer holds the focus.
    if buf.highlightLeft:
      check buf.incrementalHighlight.settled - 1 <= oldFrontier + 1000
      check buf.incrementalHighlight.settled - 1 > oldFrontier
    else:
      check false

proc noInput(): bool {.gcsafe, raises: [].} =
  false

suite "updateForFrame - active buffer highlight time":
  # No time limit: the checks are on how far a frame goes, not how fast.
  test "a frame goes on loading while it has time":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightFrameMs = high(int32)
    e.inputArrived = noInput
    let buf = e.addLoadingRust("moe_test_frame_active_load.rs", 3000)
    e.activeWindow.setTab(buf)
    check buf.incrementalHighlight.settled == 1000

    discard e.updateForFrame(newBuffer(80, 24))

    check not buf.highlightLeft

  test "a frame goes on with the re-parse of an edit, then the load":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightFrameMs = high(int32)
    e.inputArrived = noInput
    let buf = e.addLoadingRust("moe_test_frame_active_reparse.rs", 3000)
    e.activeWindow.setTab(buf)
    check buf.insertText(BufferPosition(line: 0, column: 0), "// first\n").isOk

    discard e.updateForFrame(newBuffer(80, 24))

    check not buf.highlightLeft
    check not buf.highlightLeft
    check buf.incrementalHighlight.lineStates.len == buf.len

  test "a key that comes ends the frame's extra time":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightFrameMs = high(int32)
    e.inputArrived = proc(): bool {.closure, gcsafe, raises: [].} =
      true
    let buf = e.addLoadingRust("moe_test_frame_active_input.rs", 5000)
    e.activeWindow.setTab(buf)

    discard e.updateForFrame(newBuffer(80, 24))

    check buf.highlightLeft

  test "a frame that cannot look for input keeps to its share":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightFrameMs = high(int32)
    let buf = e.addLoadingRust("moe_test_frame_active_no_probe.rs", 5000)
    e.activeWindow.setTab(buf)

    discard e.updateForFrame(newBuffer(80, 24))

    check buf.incrementalHighlight.settled == 2000

  test "a frame drawn while a command waits in place shows no input":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightInputFrameMs = 0
    e.inputArrived = noInput
    let buf = e.addLoadingRust("moe_test_frame_active_in_place.rs", 7000)
    e.activeWindow.setTab(buf)
    e.state.timing.highlightFrameMs = 0
    discard e.updateForFrame(newBuffer(80, 24))
    e.state.timing.lastInputTime = getMonoTime()
    e.waitingInPlace = true
    discard e.updateForFrame(newBuffer(80, 24))
    e.waitingInPlace = false
    e.state.timing.highlightFrameMs = high(int32)

    discard e.updateForFrame(newBuffer(80, 24))

    check buf.incrementalHighlight.settled == 4000

  test "a frame drawn while a command waits in place keeps to its share":
    # Keys read meanwhile are held where `inputArrived` does not look.
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightFrameMs = high(int32)
    e.inputArrived = noInput
    let buf = e.addLoadingRust("moe_test_frame_active_wait_share.rs", 5000)
    e.activeWindow.setTab(buf)
    e.waitingInPlace = true

    discard e.updateForFrame(newBuffer(80, 24))

    check buf.incrementalHighlight.settled == 2000

  test "time the frame spent before it is not left for it":
    # As the picker's search in `tick`.
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightFrameMs = 500
    e.inputArrived = noInput
    let buf = e.addLoadingRust("moe_test_frame_active_late.rs", 5000)
    e.activeWindow.setTab(buf)

    discard e.updateForFrame(
      newBuffer(80, 24).area, getMonoTime() - initDuration(seconds = 1)
    )

    check buf.incrementalHighlight.settled == 2000

  test "a frame that shows input has the shorter time":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightInputFrameMs = 0
    e.inputArrived = noInput
    let buf = e.addLoadingRust("moe_test_frame_active_after_input.rs", 5000)
    e.activeWindow.setTab(buf)
    e.state.timing.highlightFrameMs = 0
    discard e.updateForFrame(newBuffer(80, 24))
    e.state.timing.highlightFrameMs = high(int32)
    e.state.timing.lastInputTime = getMonoTime()

    discard e.updateForFrame(newBuffer(80, 24))
    check buf.incrementalHighlight.settled == 3000

    discard e.updateForFrame(newBuffer(80, 24))
    check not buf.highlightLeft

  test "the first frame shows no input":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightFrameMs = high(int32)
    e.state.timing.highlightInputFrameMs = 0
    e.inputArrived = noInput
    let buf = e.addLoadingRust("moe_test_frame_active_first.rs", 5000)
    e.activeWindow.setTab(buf)
    e.state.timing.lastInputTime = getMonoTime()

    discard e.updateForFrame(newBuffer(80, 24))

    check not buf.highlightLeft

  test "a frame with nothing left to color looks for no input":
    let config = newEditorConfig()
    let e = newEditor(config)
    e.state.timing.highlightFrameMs = high(int32)
    var looks = 0
    e.inputArrived = proc(): bool {.closure, gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        inc looks
      false
    let buf = e.addLoadingRust("moe_test_frame_active_done.rs", 3000)
    e.activeWindow.setTab(buf)
    discard e.updateForFrame(newBuffer(80, 24))
    check not buf.highlightLeft
    looks = 0

    discard e.updateForFrame(newBuffer(80, 24))

    check looks == 0

suite "updateForFrame - LSP overlay invalidation":
  test "single-frame edit invalidates the inlay-hint cache":
    # Regression: an edit whose re-parse fit within the 1000-line budget with
    # no prior in-flight re-parse used to skip `invalidateInlayHintCache`,
    # leaving stale hints on shifted absolute lines.
    let config = newEditorConfig()
    let e = newEditor(config)

    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_frame_inlay_invalidate.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 20:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    while buf.continueHighlight(1000):
      discard
    e.addBuffer(buf)
    e.activeWindow.setTab(buf)

    e.state.lspCache.inlayHintCache.isValid = true

    discard buf.beginTransaction()
    discard buf.insert(0, "let inserted = 1;")
    discard buf.commitTransaction()

    let frameBuffer = newBuffer(80, 24)
    discard e.updateForFrame(frameBuffer)

    check not e.state.lspCache.inlayHintCache.isValid

suite "stepFrame and draw":
  test "a frame sizes an open hover popup before the draw":
    let e = newEditor(newEditorConfig())
    let hover = e.state.lspCache.hoverPopup
    hover.show("first\nsecond\nthird", 0, 0)
    hover.display.maxVisibleLines = 0
    hover.display.maxVisibleWidth = 0

    e.stepFrame(Rect(x: 0, y: 0, width: 80, height: 24))

    check hover.display.maxVisibleLines == 3
    check hover.display.maxVisibleWidth > 0

  test "the draw leaves the hover popup's size alone":
    let e = newEditor(newEditorConfig())
    let hover = e.state.lspCache.hoverPopup
    hover.show("first\nsecond\nthird", 0, 0)
    var frameBuffer = newBuffer(80, 24)
    e.stepFrame(frameBuffer.area)
    hover.display.maxVisibleLines = 2
    hover.display.maxVisibleWidth = 30

    e.draw(frameBuffer)

    check hover.display.maxVisibleLines == 2
    check hover.display.maxVisibleWidth == 30

  test "a frame of no size runs the background work but leaves the layout alone":
    let config = newEditorConfig()
    config.standard.forceInsertMode = true
    let e = newEditor(config)
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello").isOk
    e.cursor = BufferPosition(line: 0, column: 5)
    e.state.timing.lastInputTime = getMonoTime() - initDuration(milliseconds = 600)
    let before = e.screenSize

    e.stepFrame(Rect(x: 0, y: 0, width: 0, height: 0))

    check e.activeBuffer.undoStack.len == 1
    check e.screenSize == before

  test "a frame keeps the long line it draws, and lets it go once hidden":
    let e = newEditor(newEditorConfig())
    let long = newTextBuffer(repeat("a", max(SharedLineMinBytes, 1)))
    e.addBuffer(long)
    e.activeWindow.setTab(long)
    var frameBuffer = newBuffer(80, 24)
    e.render(frameBuffer)
    var first = long.sharedLine(0)
    e.render(frameBuffer)
    check long.sharedLine(0) == first

    privateAccess(SharedLongLine)
    # Held, the line would stay shared.
    first = nil
    let short = newTextBuffer("b")
    e.addBuffer(short)
    e.activeWindow.setTab(short)
    e.render(frameBuffer)
    var kept = false
    for k in keptLongs:
      kept = kept or k.buffer == long.id
    check not kept

suite "updateForFrame - paren and word under the cursor":
  test "an edit that moves the match is seen with the cursor still":
    let e = newEditor(newEditorConfig())
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(ab)").isOk
    e.cursor = BufferPosition(line: 0, column: 0)
    let frameBuffer = newBuffer(80, 24)

    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos == some(BufferPosition(line: 0, column: 3))

    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 1), "xy").isOk
    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos == some(BufferPosition(line: 0, column: 5))

  test "a cursor move and a config change are seen":
    let e = newEditor(newEditorConfig())
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(ab)").isOk
    e.cursor = BufferPosition(line: 0, column: 0)
    let frameBuffer = newBuffer(80, 24)

    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos.isSome

    e.cursor = BufferPosition(line: 0, column: 1)
    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos.isNone
    check e.state.currentWord == "ab"

    e.config.highlight.currentWord = false
    discard e.updateForFrame(frameBuffer)
    check e.state.currentWord == ""

  test "a frame with the same inputs does not scan the line again":
    let e = newEditor(newEditorConfig())
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(ab)").isOk
    e.cursor = BufferPosition(line: 0, column: 0)
    let frameBuffer = newBuffer(80, 24)

    discard e.updateForFrame(frameBuffer)
    let sentinel = some(BufferPosition(line: 9, column: 9))
    e.state.matchingParenPos = sentinel
    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos == sentinel

  test "a reload that moves the match is seen with the cursor still":
    let e = newEditor(newEditorConfig())
    let path = getTempDir() / "moe_test_frame_cursor_marks_reload.txt"
    defer:
      removeFile(path)
    writeFile(path, "(ab)\n")
    check e.activeBuffer.loadFile(path).isOk
    e.cursor = BufferPosition(line: 0, column: 0)
    let frameBuffer = newBuffer(80, 24)

    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos == some(BufferPosition(line: 0, column: 3))

    writeFile(path, "(xyab)\n")
    check e.activeBuffer.loadFile(path).isOk
    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos == some(BufferPosition(line: 0, column: 5))

  test "a switch to another buffer at the same version and cursor is seen":
    let e = newEditor(newEditorConfig())
    let a = e.activeBuffer
    check a.insertText(BufferPosition(line: 0, column: 0), "(ab)").isOk
    check e.enew().isOk
    let b = e.activeBuffer
    check b.insertText(BufferPosition(line: 0, column: 0), "xy").isOk
    # Only the buffer tells them apart.
    check a.id != b.id
    check a.contentVersion == b.contentVersion
    let frameBuffer = newBuffer(80, 24)

    check e.switchToBuffer($a.id.int)
    e.cursor = BufferPosition(line: 0, column: 0)
    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos == some(BufferPosition(line: 0, column: 3))

    check e.switchToBuffer($b.id.int)
    e.cursor = BufferPosition(line: 0, column: 0)
    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos.isNone
    check e.state.currentWord == "xy"

  test "Insert pairs the bracket just before the cursor and paints both":
    let e = newEditor(newEditorConfig())
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(ab)").isOk
    e.state.mode = EditorMode.Insert
    e.cursor = BufferPosition(line: 0, column: 4)
    let frameBuffer = newBuffer(80, 24)

    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos == some(BufferPosition(line: 0, column: 0))
    check e.state.matchingParenOrigin == some(BufferPosition(line: 0, column: 3))

  test "Replace looks before the cursor too":
    let e = newEditor(newEditorConfig())
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(ab)").isOk
    e.state.mode = EditorMode.Replace
    e.cursor = BufferPosition(line: 0, column: 4)

    discard e.updateForFrame(newBuffer(80, 24))
    check e.state.matchingParenPos == some(BufferPosition(line: 0, column: 0))
    check e.state.matchingParenOrigin == some(BufferPosition(line: 0, column: 3))

  test "Normal pairs only the bracket under the cursor":
    let e = newEditor(newEditorConfig())
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(ab)x").isOk
    e.state.mode = EditorMode.Normal
    e.cursor = BufferPosition(line: 0, column: 3)
    let frameBuffer = newBuffer(80, 24)

    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos == some(BufferPosition(line: 0, column: 0))
    check e.state.matchingParenOrigin.isNone

    e.cursor = BufferPosition(line: 0, column: 4)
    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos.isNone
    check e.state.matchingParenOrigin.isNone

  test "Insert prefers the bracket under the cursor and paints it too":
    let e = newEditor(newEditorConfig())
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(a)(b)").isOk
    e.state.mode = EditorMode.Insert
    e.cursor = BufferPosition(line: 0, column: 3)

    discard e.updateForFrame(newBuffer(80, 24))
    check e.state.matchingParenPos == some(BufferPosition(line: 0, column: 5))
    check e.state.matchingParenOrigin == some(BufferPosition(line: 0, column: 3))

  test "entering Insert with the cursor still looks again":
    let e = newEditor(newEditorConfig())
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "(ab)x").isOk
    e.state.mode = EditorMode.Normal
    e.cursor = BufferPosition(line: 0, column: 4)
    let frameBuffer = newBuffer(80, 24)

    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos.isNone

    e.state.mode = EditorMode.Insert
    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos == some(BufferPosition(line: 0, column: 0))
    check e.state.matchingParenOrigin == some(BufferPosition(line: 0, column: 3))

    e.state.mode = EditorMode.Normal
    discard e.updateForFrame(frameBuffer)
    check e.state.matchingParenPos.isNone
    check e.state.matchingParenOrigin.isNone

  test "a list's selection the layout puts the cursor on is seen in that frame":
    # Found before the layout, the word would be the old row's, and the next
    # frame, with nothing left to draw, would leave it on screen.
    let e = newEditor(newEditorConfig())
    # Text keeps the unnamed buffer from :e: "No Name" on the first row.
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "x").isOk
    let path = getTempDir() / "moe_test_frame_cursor_marks_list.txt"
    writeFile(path, "")
    defer:
      removeFile(path)
    check e.editFile(path).isOk
    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer())
    let win = e.activeWindow
    require win.modeState.kind == mskBufferManager
    let frameBuffer = newBuffer(80, 24)
    discard e.updateForFrame(frameBuffer)
    let listing = win.buffer
    require listing.len == 2
    let
      row = 1 - e.cursor.line
      word = listing.getLine(row).getWordAtPosition(0)
    require word != listing.getLine(e.cursor.line).getWordAtPosition(0)

    win.modeState.bufferManager.selectedIndex = row
    discard e.updateForFrame(frameBuffer)

    check e.cursor.line == row
    check e.state.currentWord == word

suite "updateForFrame - the syntax option":
  test "`:syntax off` shows no colors, `:syntax on` shows them in the next frame":
    let e = newEditor(newEditorConfig())
    let buf = e.activeBuffer()
    buf.language = langC
    var text = ""
    for i in 0 ..< 3000:
      text.add "int x" & $i & " = 1;\n"
    check buf.insertText(BufferPosition(line: 0, column: 0), text).isOk
    e.state.timing.highlightFrameMs = high(int32)
    e.inputArrived = noInput
    e.cursor = BufferPosition(line: 2500, column: 0)
    var frame = newBuffer(80, 24)
    proc shownFg(): ColorValue =
      ## The color of the `int` on the cursor's line.
      frame[e.state.screenCursor.x, e.state.screenCursor.y].style.fg

    e.render(frame)
    let colored = shownFg()

    discard e.processResult(
      HandlerResult(kind: hrSetBoolOption, boolOption: bsoSyntax, boolValue: false), buf
    )
    e.render(frame)
    check shownFg() != colored

    # No time to parse: the states were kept.
    e.state.timing.highlightFrameMs = 0
    discard e.processResult(
      HandlerResult(kind: hrSetSyntaxLanguage, followFiletype: true, allBuffers: true),
      buf,
    )
    e.render(frame)
    check shownFg() == colored

  test "`:syntax on` keeps the inlay hints of an unchanged buffer":
    let e = newEditor(newEditorConfig())
    let frameBuffer = newBuffer(80, 24)
    e.config.standard.syntax = false
    discard e.updateForFrame(frameBuffer)
    check e.activeBuffer().incrementalHighlight == nil

    e.state.lspCache.inlayHintCache.isValid = true
    e.config.standard.syntax = true
    discard e.updateForFrame(frameBuffer)
    check e.state.lspCache.inlayHintCache.isValid

suite "Completion window size":
  proc cornerCells(buf: Buffer): tuple[x, y, width, height: int] =
    ## The first box drawn in `buf`.
    for y in 0 ..< buf.area.height:
      for x in 0 ..< buf.area.width:
        if buf[x, y].symbol == "┌":
          var right = x
          while right < buf.area.width - 1 and buf[right, y].symbol != "┐":
            inc right
          var bottom = y
          while bottom < buf.area.height - 1 and buf[x, bottom].symbol != "└":
            inc bottom
          return (x, y, right - x + 1, bottom - y + 1)

  proc insertMenu(config: EditorConfig): Editor =
    result = newEditor(config)
    result.state.mode = EditorMode.Insert
    let mgr = result.handlerManager.insertHandler.completionManager
    for i in 0 ..< 50:
      mgr.menu.entries.add CompletionEntry(
        word: "candidate" & $i, matchScore: 100, source: csBuffer
      )
    mgr.state = csActive

  proc frame(e: Editor, width = 80, height = 40): Buffer =
    result = newBuffer(width, height)
    discard e.updateForFrame(result)
    e.draw(result)

  test "the defaults fit the candidates in ten rows":
    let box = insertMenu(newEditorConfig()).frame.cornerCells
    check box.height == 12
    check box.width == completion.MinPopupWidth + 2

  test "a share follows the screen":
    let config = newEditorConfig()
    config.autocomplete.windowMaxHeight = percentSize(50)
    config.autocomplete.windowMaxWidth = percentSize(50)
    let e = insertMenu(config)
    e.handlerManager.insertHandler.completionManager.menu.entries[0].word =
      'w'.repeat(70)
    let box = e.frame.cornerCells
    check (box.width, box.height) == (42, 22)
    let smaller = e.frame(60, 20).cornerCells
    check (smaller.width, smaller.height) == (32, 12)

  test "a menu taller than the room leaves the cursor line uncovered":
    let config = newEditorConfig()
    config.autocomplete.windowMaxHeight = percentSize(100)
    let e = insertMenu(config)
    let box = e.frame.cornerCells
    check box.y > e.state.screenCursor.y
    check box.y + box.height <= 40 - e.state.bottomAreaHeight(80)

  test "equal limits fix the width":
    let config = newEditorConfig()
    config.autocomplete.windowMinWidth = cellSize(40)
    config.autocomplete.windowMaxWidth = cellSize(40)
    let e = insertMenu(config)
    check e.frame.cornerCells.width == 42
    e.handlerManager.insertHandler.completionManager.menu.entries[0].word =
      'w'.repeat(70)
    check e.frame.cornerCells.width == 42

  test "a configured width shows long details whole":
    let detail = "proc(" & 'a'.repeat(60) & ")"

    proc rowsWith(width: PopupSize): tuple[width: int, whole: bool] =
      let config = newEditorConfig()
      config.autocomplete.windowMaxWidth = width
      let e = insertMenu(config)
      e.handlerManager.insertHandler.completionManager.menu.entries[0].detail =
        some(detail)
      let buf = e.frame(width = 200)
      result.width = buf.cornerCells.width
      for y in 0 ..< buf.area.height:
        var row = ""
        for x in 0 ..< buf.area.width:
          row.add buf[x, y].symbol
        if detail in row:
          result.whole = true

    # "candidate49", the gap, the detail, the padding and the border
    check rowsWith(cellSize(0)) == (11 + 2 + 30 + 2 + 2, false)
    check rowsWith(cellSize(100)) == (11 + 2 + detail.len + 2 + 2, true)
    check rowsWith(percentSize(100)) == (11 + 2 + detail.len + 2 + 2, true)
    check rowsWith(cellSize(50)) == (52, false)

  test "signature help and the menu leave each other's rows":
    let config = newEditorConfig()
    config.autocomplete.windowMaxHeight = percentSize(50)
    let e = insertMenu(config)
    let
      menu = e.handlerManager.insertHandler.completionManager
      help = e.handlerManager.insertHandler.signatureHelpManager
    help.state = shsActive
    help.display.signature = "f(a: int)"
    check e.activeBuffer.insertText(BufferPosition(), "x\n".repeat(60)).isOk
    for line in 0 .. 36:
      e.activeWindow.cursor.line = line
      discard e.frame
      let
        cursorY = e.state.screenCursor.y
        gap = help.cursorGap(cursorY, initScreen(80, 40, e.state.bottomAreaHeight(80)))
        pos = menu.menu.position
      check gap.above + gap.below == 3
      check pos.y + pos.height <= cursorY - gap.above or pos.y > cursorY + gap.below

  test "the selection stays shown when the menu shrinks":
    let config = newEditorConfig()
    config.autocomplete.windowMaxHeight = cellSize(20)
    let e = insertMenu(config)
    let mgr = e.handlerManager.insertHandler.completionManager
    mgr.menu.hasSelection = true
    mgr.menu.selectedIndex = 15
    discard e.frame
    check mgr.menu.scrollOffset == 0
    config.autocomplete.windowMaxHeight = cellSize(5)
    discard e.frame
    check mgr.menu.maxVisible == 5
    check mgr.menu.scrollOffset == 11

  test "moves before the first frame scroll by the configured height":
    let config = newEditorConfig()
    config.autocomplete.windowMaxHeight = cellSize(20)
    let e = insertMenu(config)
    let mgr = e.handlerManager.insertHandler.completionManager
    for _ in 0 ..< 14:
      mgr.selectNext()
    discard e.frame
    check mgr.menu.scrollOffset == 0
    for _ in 0 ..< 10:
      mgr.selectNext()
    discard e.frame
    check mgr.menu.scrollOffset == 5

  test "every width and height draws":
    for border in [true, false]:
      for size in [cellSize(1), cellSize(2), cellSize(3), cellSize(500)]:
        let config = newEditorConfig()
        config.autocomplete.windowBorder = border
        config.autocomplete.windowMaxHeight = size
        config.autocomplete.windowMaxWidth = size
        let e = insertMenu(config)
        e.handlerManager.insertHandler.completionManager.menu.entries[0].detail =
          some("detail")
        for (w, h) in [(80, 24), (4, 4), (1, 1)]:
          discard e.frame(w, h)

  test "the command line's menu takes the same sizes":
    let config = newEditorConfig()
    config.autocomplete.windowMaxHeight = cellSize(4)
    config.autocomplete.windowMaxWidth = cellSize(50)
    let e = newEditor(config)
    e.state.enterCommandOverlay()
    let mgr = e.state.commandCompletionManager
    for i in 0 ..< 50:
      mgr.menu.entries.add CommandCompletionEntry(
        command: "command" & $i, description: 'd'.repeat(70)
      )
    mgr.state = ccsActive
    let box = e.frame.cornerCells
    check (box.width, box.height) == (52, 6)
    config.autocomplete.windowMaxWidth = cellSize(1)
    check e.frame.cornerCells.width == 3
    config.autocomplete.windowMaxWidth = cellSize(0)
    config.autocomplete.windowMinWidth = cellSize(70)
    check e.frame.cornerCells.width == 72

  test "paging before the first frame moves by the configured height":
    let config = newEditorConfig()
    config.autocomplete.windowMaxHeight = cellSize(5)
    let e = newEditor(config)
    e.state.enterCommandOverlay()
    let mgr = e.state.commandCompletionManager
    for i in 0 ..< 50:
      mgr.menu.entries.add CommandCompletionEntry(command: "command" & $i)
    mgr.state = ccsActive
    mgr.menu.selectedIndex = 0
    discard e.handleCommandModeKeyCombo(KeyCombo(isSpecial: true, special: skPageDown))
    check mgr.menu.selectedIndex == 5

  test "a host that draws the menus still gets the scroll":
    let e = insertMenu(newEditorConfig())
    e.hostPopupMenus = true
    let mgr = e.handlerManager.insertHandler.completionManager
    for _ in 0 ..< 11:
      mgr.selectNext()
    discard e.frame
    check (mgr.menu.maxVisible, mgr.menu.scrollOffset) == (10, 2)

    e.state.mode = EditorMode.Normal
    e.state.enterCommandOverlay()
    let commands = e.state.commandCompletionManager
    for i in 0 ..< 50:
      commands.menu.entries.add CommandCompletionEntry(command: "command" & $i)
    commands.state = ccsActive
    commands.menu.selectedIndex = 11
    discard e.frame
    check (commands.menu.maxVisible, commands.menu.scrollOffset) == (10, 2)

  test "documentation shows with a menu too wide to have it beside":
    let e = insertMenu(newEditorConfig())
    let mgr = e.handlerManager.insertHandler.completionManager
    for entry in mgr.menu.entries.mitems:
      entry.detail = some('t'.repeat(30))
    mgr.menu.entries[0].word = 'w'.repeat(40)
    mgr.menu.entries[0].documentation = some("Explained")
    mgr.menu.hasSelection = true
    mgr.updateDocPanel()
    let buf = e.frame
    var shown = false
    for y in 0 ..< buf.area.height:
      var row = ""
      for x in 0 ..< buf.area.width:
        row.add buf[x, y].symbol
      if "Explained" in row:
        shown = true
    check shown
