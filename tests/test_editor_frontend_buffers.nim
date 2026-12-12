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

## Tests for the frontend-neutral buffer-session API.

import std/[options, sequtils, strutils, unittest]

import pkg/results

import ../src/moepkg/[buffer, config, editor, path_key, types]
import ../src/moepkg/[viewer_mode, buffer_manager, buffer_listings]

proc createTestEditor(): Editor =
  newEditor(newEditorConfig())

proc addTitledBuffer(e: Editor, title: string): TextBuffer =
  result = newTextBuffer()
  result.displayName = some(title)
  e.addBuffer(result)

suite "Editor frontend buffers":
  test "listedBufferInfos returns value snapshots by buffer number":
    let
      e = createTestEditor()
      second = newTextBuffer()
    second.takeName("/tmp/second.nim")
    second.readOnly = true
    second.markUnrecordedChange()
    e.addBuffer(second)
    check e.tryActivateBuffer(second.id).isOk

    let buffers = e.listedBufferInfos()

    check buffers.len == 2
    check buffers[0].title == "No Name"
    check buffers[1] ==
      OpenBufferInfo(
        id: second.id,
        title: "second.nim",
        shownName: some("/tmp/second.nim"),
        fullPath: some($fullName("/tmp/second.nim").get),
        modified: true,
        readOnly: true,
        active: true,
      )

  test "listedBufferInfos gives the name shown apart from the full path":
    let
      e = createTestEditor()
      buf = newTextBuffer()
    buf.takeName(fullName("/real/dir/a.nim").get, "link/a.nim")
    e.addBuffer(buf)

    check e.listedBufferInfos()[^1].shownName == some("link/a.nim")
    check e.listedBufferInfos()[^1].fullPath == some("/real/dir/a.nim")

  test "The deprecated filePath gives the full path, which :cd leaves":
    let
      e = createTestEditor()
      buf = newTextBuffer()
    buf.takeName(fullName("/real/dir/a.nim").get, "link/a.nim")
    e.addBuffer(buf)

    {.push warning[Deprecated]: off.}
    check e.listedBufferInfos()[^1].filePath == some("/real/dir/a.nim")
    {.pop.}

  test "The deprecated activeWindowBuffers and moveBuffer keep old hosts building":
    let
      e = createTestEditor()
      second = e.addTitledBuffer("Second")

    {.push warning[Deprecated]: off.}
    check e.activeWindowBuffers() ==
      e.listedBufferInfos().mapIt(
        block:
          var info = it
          info.active = it.id == e.activeBuffer.id
          info
      )
    check not e.moveBuffer(second.id, 0)
    {.pop.}
    check e.listedBufferInfos().mapIt(it.id) == @[e.buffers[0].id, second.id]

  test "The deprecated activeWindowBuffers marks and appends a viewer's buffer":
    let e = createTestEditor()
    let covered = e.activeBuffer
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(covered.id))
    check e.enterViewerMode(
      EditorMode.BufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    ).isOk
    let viewer = e.activeBuffer
    check viewer != covered
    check e.listedBufferInfos().allIt(not it.active)

    {.push warning[Deprecated]: off.}
    let infos = e.activeWindowBuffers()
    {.pop.}

    check infos.mapIt(it.id) == @[covered.id, viewer.id]
    check infos.filterIt(it.active).mapIt(it.id) == @[viewer.id]

  test "listedBufferInfos uses a display name":
    let
      e = createTestEditor()
      named = e.addTitledBuffer("Terminal 1")

    let buffers = e.listedBufferInfos()

    check buffers.len == 2
    check buffers[1].id == named.id
    check buffers[1].title == "Terminal 1"

  test "listedBufferInfos is the same list from every window":
    let
      e = createTestEditor()
      first = e.activeBuffer
      second = e.addTitledBuffer("Second")
    check e.vsplit().isOk
    check e.tryActivateBuffer(second.id).isOk

    let fromSecond = e.listedBufferInfos()
    e.focusWindow(1)
    let fromFirst = e.listedBufferInfos()

    check fromSecond.mapIt(it.id) == @[first.id, second.id]
    check fromFirst.mapIt(it.id) == @[first.id, second.id]
    check fromSecond.mapIt(it.active) == @[false, true]
    check fromFirst.mapIt(it.active) == @[true, false]

  test "tryActivateBuffer resolves a stable id":
    let
      e = createTestEditor()
      target = newTextBuffer()
    e.addBuffer(target)

    check e.tryActivateBuffer(target.id).isOk
    check e.activeBuffer == target
    check e.tryActivateBuffer(BufferId(99999)).isErr

  test "tryActivateBuffer and activateBuffer, as the frontend exports them, are jumps":
    let
      e = createTestEditor()
      start = e.activeBuffer
      target = newTextBuffer()
    discard start.insertText(BufferPosition(line: 0, column: 0), "a\nb")
    e.addBuffer(target)
    e.activeWindow.cursor = BufferPosition(line: 1, column: 0)

    check e.tryActivateBuffer(target.id).isOk
    check e.activeBuffer == target
    check e.state.jumpList.list ==
      @[JumpPosition(bufferId: start.id, line: 1, column: 0)]
    check e.activateBuffer(start.id)
    check e.state.jumpList.list.len == 2
    check e.tryActivateBuffer(BufferId(99999)).isErr
    check not e.activateBuffer(BufferId(99999))
    check e.state.jumpList.list.len == 2

  test "with asJump = false, a switch the user did not ask for is no jump":
    let
      e = createTestEditor()
      start = e.activeBuffer
      target = newTextBuffer()
    e.addBuffer(target)

    check e.tryActivateBuffer(target.id, asJump = false).isOk
    check e.activeBuffer == target
    check e.activateBuffer(start.id, asJump = false)
    check e.activeBuffer == start
    check e.state.jumpList.len == 0

  test "closeBuffer rejects modified buffers":
    let
      e = createTestEditor()
      target = e.addTitledBuffer("Modified")
    target.markUnrecordedChange()

    let closeResult = e.closeBuffer(target.id)

    check closeResult.isErr
    check "No write since last change" in closeResult.error
    check e.bufferById(target.id).isSome

  test "closeBuffer with force discards a modified buffer":
    let
      e = createTestEditor()
      target = e.addTitledBuffer("Modified")
    target.markUnrecordedChange()

    check e.closeBuffer(target.id, force = true).isOk
    check e.bufferById(target.id).isNone

  test "closeBuffer removes an inactive buffer without changing selection":
    let
      e = createTestEditor()
      target = e.addTitledBuffer("Inactive")
      activeId = e.activeBuffer.id

    check e.closeBuffer(target.id).isOk
    check e.bufferById(target.id).isNone
    check e.activeBuffer.id == activeId
    check target.id notin e.listedBufferInfos.mapIt(it.id)

  test "closeBuffer redirects windows displaying the buffer":
    let
      e = createTestEditor()
      target = e.addTitledBuffer("Active")
    check e.tryActivateBuffer(target.id).isOk

    check e.closeBuffer(target.id).isOk
    check e.bufferById(target.id).isNone
    check e.activeBuffer.id != target.id

  test "closeBuffer redirects a buffer displayed by another window":
    let
      e = createTestEditor()
      initial = e.activeBuffer
      target = e.addTitledBuffer("Other window")
    check e.tryActivateBuffer(target.id).isOk
    check e.vsplit().isOk
    check e.tryActivateBuffer(initial.id).isOk
    check e.activeBuffer == initial
    check e.windowManager.windows.anyIt(it.buffer == target)

    check e.closeBuffer(target.id).isOk
    check e.activeBuffer == initial
    check e.windowManager.windows.allIt(it.buffer != target)

  test "closeBuffer replaces the final buffer and reports an unknown id":
    let e = createTestEditor()
    let originalId = e.activeBuffer.id

    check e.closeBuffer(originalId).isOk
    check e.buffers.len == 1
    check e.activeBuffer.id != originalId
    check e.activeBuffer.fullPath.isNone

    let missingResult = e.closeBuffer(originalId)
    check missingResult.isErr
    check missingResult.error == "Buffer does not exist"
