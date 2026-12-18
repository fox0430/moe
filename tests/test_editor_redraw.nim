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

## Tests for editor_redraw.nim: what makes the editor want a frame drawn.

import std/[unittest, monotimes, times]

import pkg/celina

import
  ../src/moepkg/[
    types, editor, config, buffer, lsp_service, editor_redraw, notification_popup,
    handler,
  ]
import ../src/moepkg/[editor_frame, editor_window]
import ../src/moepkg/picker/session
import ../src/moepkg/syntax/tokenizer

const
  Width = 80
  Height = 24

proc drawFrame(e: Editor) =
  ## One frame, drawn.
  var b = newBuffer(Width, Height)
  e.stepFrame(b.area)
  e.draw(b)
  e.noteDrawn()

proc nextFrameWants(e: Editor): bool =
  ## Run a frame's work and say whether it would be drawn.
  e.stepFrame(newBuffer(Width, Height).area)
  e.wantsRedraw()

template settled(content: string = "hello\nworld\n"): Editor =
  ## An editor drawn until it has nothing more to show. A template so a failed
  ## check fails the test.
  let editor = newEditor(newEditorConfig())
  check editor.activeBuffer.insertText(BufferPosition(), content).isOk
  var calm = false
  for _ in 0 ..< 100:
    editor.drawFrame()
    if not editor.nextFrameWants():
      calm = true
      break
  check calm
  editor

suite "wantsRedraw - an idle editor":
  test "the first frame is drawn":
    let e = newEditor(newEditorConfig())
    check e.nextFrameWants()

  test "idle frames after the drawn one are not":
    let e = settled()
    for _ in 0 ..< 5:
      check not e.nextFrameWants()

  test "a drawn frame meets the requests made before it":
    let e = settled()
    e.requestRedraw(rrTerminal)
    check e.nextFrameWants()
    e.drawFrame()
    check not e.nextFrameWants()

suite "wantsRedraw - what a frame compares":
  test "an edit":
    let e = settled()
    check e.activeBuffer.insertText(BufferPosition(), "x").isOk
    check e.nextFrameWants()
    check fkWindows in e.redrawCause.parts

  test "diagnostics":
    let e = settled()
    e.activeBuffer.setDiagnostics(
      dsrcSyntaxCheck,
      @[BufferDiagnostic(startLine: 0, endLine: 0, startCol: 0, endCol: 1)],
    )
    check e.nextFrameWants()

  test "a sidebar marker, but not the same one set again":
    let e = settled()
    e.activeBuffer.setLineMarker(0, GitAdded)
    check e.nextFrameWants()
    e.drawFrame()
    e.activeBuffer.setLineMarker(0, GitAdded)
    check not e.nextFrameWants()
    e.activeBuffer.clearLineMarker(0)
    check e.nextFrameWants()

  test "a fold":
    let e = settled()
    check e.activeBuffer.foldState.addFold(0, 1)
    check e.nextFrameWants()

  test "a hidden buffer that becomes modified":
    let e = settled()
    let hidden = newTextBuffer("a\n")
    e.addBuffer(hidden)
    e.drawFrame()
    check not e.nextFrameWants()
    check hidden.insertText(BufferPosition(), "x").isOk
    check e.nextFrameWants()
    check fkBuffers in e.redrawCause.parts

  test "an LSP answer taken, a timeout included":
    let e = settled()
    discard e.lsp.service.checkResponse(424242)
    check e.nextFrameWants()
    check fkLsp in e.redrawCause.parts

  test "a notification added and one expiring":
    let e = settled()
    e.state.notificationPopup.addNotification("hi")
    check e.nextFrameWants()
    e.drawFrame()
    e.state.notificationPopup.queue[0].createdAt =
      getMonoTime() - initDuration(seconds = 3600)
    check e.nextFrameWants()
    check e.state.notificationPopup.queue.len == 0

  test "a search count finished":
    # The frame works the count out itself, a slice at a time.
    var a, b: FrameKey
    a.searchCount = (1, 2, false, true)
    b.searchCount = (1, 2, true, true)
    check changedParts(a, b) == {fkSearchCount}

  test "a git result":
    let e = settled()
    inc e.state.git.revision
    check e.nextFrameWants()

  test "a status message":
    let e = settled()
    e.state.setStatusQuiet("done")
    check e.nextFrameWants()
    check fkMessages in e.redrawCause.parts

suite "wantsRedraw - requests":
  test "a key a mapping held runs once the wait runs out":
    let e = settled()
    discard e.handleKeyMappingTimeout()
    check rrKeyTimeout in e.redrawCause.reasons

  test "the diagnostics of a buffer another window shows underlined again":
    let e = settled()
    # No language: the underlines are made again without a line parsed.
    let other = newTextBuffer("some text\n")
    check e.vsplitWithBuffer(other, checkRoom = false).isOk
    e.focusWindow(1 - e.windowManager.activeWindowIndex)
    check e.activeBuffer != other
    for _ in 0 ..< 100:
      e.drawFrame()
      if not e.nextFrameWants():
        break
    check not e.nextFrameWants()
    # As `setDiagnostics` leaves it: no line to parse.
    other.highlightNeedsUpdate = true
    other.diagnosticsDirty = true
    check e.nextFrameWants()
    check rrHighlight in e.redrawCause.reasons

  test "not highlighting a buffer no window shows":
    let e = settled()
    var content = ""
    for i in 0 ..< 20_000:
      content.add "let x" & $i & " = " & $i & "\n"
    let other = newTextBuffer(content)
    other.language = SourceLanguage.langNim
    other.highlightNeedsUpdate = true
    e.addBuffer(other)
    e.drawFrame()
    check not e.nextFrameWants()
    check other.incrementalHighlight != nil

  test "highlighting a buffer only the picker's preview shows":
    let e = settled()
    var content = ""
    for i in 0 ..< 20_000:
      content.add "let x" & $i & " = " & $i & "\n"
    let other = newTextBuffer(content)
    other.language = SourceLanguage.langNim
    other.highlightNeedsUpdate = true
    e.addBuffer(other)
    let item = PickerEntry(
      key: "other",
      display: "other",
      target: PickerTarget(kind: ptkBuffer, buffer: other.id),
    )
    e.state.enterPickerOverlay(
      PickerSession(title: "Buffers", items: @[item].toPickerItems, previews: true),
      "",
      e.activeWindow,
    )
    e.state.picker.advancePicker("", fuzzy = true)
    e.drawFrame()
    check e.nextFrameWants()
    check rrHighlight in e.redrawCause.reasons
    for _ in 0 ..< 1000:
      e.drawFrame()
      if not e.nextFrameWants():
        break
    check not e.nextFrameWants()
    inc other.decorationVersion
    check e.nextFrameWants()
    check fkPicker in e.redrawCause.parts

  test "not a utility buffer that keeps its highlight request":
    let e = settled()
    e.activeBuffer.isUtilityBuffer = true
    e.activeBuffer.highlightNeedsUpdate = true
    e.drawFrame()
    check not e.nextFrameWants()

  test "highlighting going on over frames":
    var content = ""
    for i in 0 ..< 20_000:
      content.add "let x" & $i & " = " & $i & "\n"
    let e = newEditor(newEditorConfig())
    # One slice a frame: a fast machine would finish in the first.
    e.state.timing.highlightFrameMs = 0
    e.activeBuffer.language = SourceLanguage.langNim
    check e.activeBuffer.insertText(BufferPosition(), content).isOk
    e.drawFrame()
    check e.nextFrameWants()
    check rrHighlight in e.redrawCause.reasons
    for _ in 0 ..< 1000:
      e.drawFrame()
      if not e.nextFrameWants():
        break
    check not e.nextFrameWants()
