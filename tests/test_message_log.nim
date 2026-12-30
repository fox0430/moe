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

import std/unittest

import pkg/celina

import
  ../src/moepkg/[types, message_log, editor, config, editor_notify, buffer, handler]

suite "message_log - Message Log":
  setup:
    clearMessageLog()
    clearLspMessageLog()

  test "addMessageLog single message":
    addMessageLog("hello")
    check messageLogLen() == 1
    check getMessageLog() == @["hello"]

  test "addMessageLog multiple messages one by one":
    addMessageLog("first")
    addMessageLog("second")
    addMessageLog("third")
    check messageLogLen() == 3
    check getMessageLog() == @["first", "second", "third"]

  test "addMessageLog seq overload":
    addMessageLog(@["a", "b", "c"])
    check messageLogLen() == 3
    check getMessageLog() == @["a", "b", "c"]

  test "clearMessageLog":
    addMessageLog("msg")
    check messageLogLen() == 1
    clearMessageLog()
    check messageLogLen() == 0
    check getMessageLog().len == 0

  test "the log is capped at MaxMessageLogLen":
    for i in 0 ..< MaxMessageLogLen + 5000:
      addMessageLog("line " & $i)
    check messageLogLen() <= MaxMessageLogLen
    check getMessageLog()[^1] == "line " & $(MaxMessageLogLen + 4999)

  test "the cap holds via the seq overload":
    var batch: seq[string]
    for i in 0 ..< MaxMessageLogLen + 5000:
      batch.add("b" & $i)
    addMessageLog(batch)
    check messageLogLen() <= MaxMessageLogLen
    check getMessageLog()[^1] == "b" & $(MaxMessageLogLen + 4999)

  test "messageLogLen on empty log":
    check messageLogLen() == 0

suite "message_log - LSP Message Log":
  setup:
    clearMessageLog()
    clearLspMessageLog()

  test "addLspMessageLog single message":
    addLspMessageLog("lsp msg")
    check lspMessageLogLen() == 1
    check getLspMessageLog() == @["lsp msg"]

  test "addLspMessageLog multiple messages one by one":
    addLspMessageLog("first")
    addLspMessageLog("second")
    check lspMessageLogLen() == 2
    check getLspMessageLog() == @["first", "second"]

  test "addLspMessageLog seq overload":
    addLspMessageLog(@["x", "y"])
    check lspMessageLogLen() == 2
    check getLspMessageLog() == @["x", "y"]

  test "clearLspMessageLog":
    addLspMessageLog("msg")
    clearLspMessageLog()
    check lspMessageLogLen() == 0
    check getLspMessageLog().len == 0

  test "lspMessageLogLen on empty log":
    check lspMessageLogLen() == 0

  test "LSP log is capped at MaxLspMessageLogLen":
    for i in 0 ..< MaxLspMessageLogLen + 5000:
      addLspMessageLog("line " & $i)
    check lspMessageLogLen() <= MaxLspMessageLogLen
    # The most recent entries are retained
    check getLspMessageLog()[^1] == "line " & $(MaxLspMessageLogLen + 4999)

  test "LSP log cap via seq overload":
    var batch: seq[string]
    for i in 0 ..< MaxLspMessageLogLen + 5000:
      batch.add("b" & $i)
    addLspMessageLog(batch)
    check lspMessageLogLen() <= MaxLspMessageLogLen
    check getLspMessageLog()[^1] == "b" & $(MaxLspMessageLogLen + 4999)

suite "message_log - Isolation":
  setup:
    clearMessageLog()
    clearLspMessageLog()

  test "message log and LSP log are independent":
    addMessageLog("editor msg")
    addLspMessageLog("lsp msg")

    check messageLogLen() == 1
    check lspMessageLogLen() == 1
    check getMessageLog() == @["editor msg"]
    check getLspMessageLog() == @["lsp msg"]

  test "clearing one log does not affect the other":
    addMessageLog("editor")
    addLspMessageLog("lsp")

    clearMessageLog()
    check messageLogLen() == 0
    check lspMessageLogLen() == 1

    clearLspMessageLog()
    check lspMessageLogLen() == 0

suite "addLspMessageLogOnce - one line per degradation, not per check":
  setup:
    clearLspMessageLog()

  test "a repeat of what already stands is dropped":
    check addLspMessageLogOnce("sync:1", "[LSP] a: down")
    check not addLspMessageLogOnce("sync:1", "[LSP] a: down")
    check not addLspMessageLogOnce("sync:1", "[LSP] a: down")
    check getLspMessageLog() == @["[LSP] a: down"]

  test "a different reason for the same key is a change worth showing":
    check addLspMessageLogOnce("sync:1", "[LSP] a: down")
    check addLspMessageLogOnce("sync:1", "[LSP] a: no worker")
    check getLspMessageLog().len == 2

  test "keys do not silence each other":
    check addLspMessageLogOnce("sync:1", "[LSP] a: down")
    check addLspMessageLogOnce("sync:2", "[LSP] a: down")
    check getLspMessageLog().len == 2

  test "clearing the streak lets the same message through again":
    check addLspMessageLogOnce("sync:1", "[LSP] a: down")
    clearLspMessageLogStreak("sync:1")
    check addLspMessageLogOnce("sync:1", "[LSP] a: down")
    check getLspMessageLog().len == 2

  test "clearing the log clears what stands, so nothing is silently swallowed":
    check addLspMessageLogOnce("sync:1", "[LSP] a: down")
    clearLspMessageLog()
    check addLspMessageLogOnce("sync:1", "[LSP] a: down")
    check getLspMessageLog() == @["[LSP] a: down"]

suite "EditorState - statusMessage logging side effects":
  setup:
    clearMessageLog()

  test "statusMessage= appends non-empty messages to the message log":
    let state = EditorState()
    state.statusMessage = "hello"

    check state.statusMessage == "hello"
    check getMessageLog() == @["hello"]

  test "setStatusQuiet sets the message without touching the log":
    let state = EditorState()
    state.setStatusQuiet("quiet")

    check state.statusMessage == "quiet"
    check messageLogLen() == 0

suite "message_log - notify":
  setup:
    clearMessageLog()

  test "A notification on the status line is recorded":
    # The status line is gone at the next keystroke, so a background report is
    # only readable afterwards because it also reaches the log. `notify` leaves
    # that to the `statusMessage=` setter; recording it twice here is the
    # failure this pins down.
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false

    e.notify("hook failed", nlError)

    check e.state.statusMessage == "hook failed"
    check getMessageLog() == @["hook failed"]

  test "A notification shown as a popup is recorded too":
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = true

    e.notify("hook failed", nlError)

    check getMessageLog() == @["hook failed"]

  test "A yank and a delete shown as popups are recorded once":
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = true
    e.config.clipboard.enable = false
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "a\nb")
    clearMessageLog()

    for key in ["y", "y", "d", "d"]:
      discard e.handleEvent(
        Event(kind: EventKind.Key, key: KeyEvent(code: KeyCode.Char, char: key))
      )

    check getMessageLog() == @["Yanked 1 line(s)", "Deleted 1 line(s)"]
    check e.state.notificationPopup.queue.len == 2

  test "Clearing the status line is not a message":
    let e = newEditor(newEditorConfig())
    e.config.notification.popupNotifications = false

    e.notify("")

    check messageLogLen() == 0
