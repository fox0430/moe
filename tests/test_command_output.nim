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

## Tests for the window a background command writes its output into, shared by
## builds, QuickRun and `showOutput` hooks.

import std/[unittest, options, os, sequtils]

import pkg/results

import
  ../src/moepkg/[
    editor, config, config_mode, editor_window, modes, viewer_mode, window_manager,
    types, buffer,
  ]
import ../src/moepkg/types/editor_types
import ../src/moepkg/editor_command_output
import ../src/moepkg/command_handlers/[handler_result, result_processor]
import visual_test_helper

proc testEditor(): Editor =
  newEditor(newEditorConfig())

proc outputWindowCount(e: Editor): int =
  for window in e.windowManager.windows:
    if window.buffer.id == e.state.commandOutputBufferId:
      result.inc

proc run(e: Editor, r: HandlerResult) =
  discard e.processResult(r, e.activeBuffer())

proc replaceOutput(e: Editor, output: seq[string], keepFocus: bool) =
  ## Run a command that replaces the current output and check the previous
  ## buffer left the registry: `outputWindowCount` counts views, not buffers.
  let previous = e.state.commandOutputBufferId
  let count = e.buffers.len
  e.showCommandOutput(output, keepFocus)
  if previous != BufferId(0):
    check e.bufferById(previous).isNone
    check e.buffers.len == count

proc focus(e: Editor, win: EditorWindow) =
  for i, w in e.windowManager.windows:
    if w == win:
      e.windowManager.activateWindow(i)
  e.syncActiveWindow()

proc coverOutputWithBufferManager(
    e: Editor
): tuple[user, output: EditorWindow, listing: TextBuffer] =
  ## Show an output, cover its window with `:ls`, and go back to the user's
  ## window.
  let user = e.activeWindow
  e.showCommandOutput(@["first"], keepFocus = false)
  let output = e.activeWindow
  e.run(HandlerResult(kind: hrEnterBufferManager))
  require output.viewerEntry.isSome
  let listing = output.buffer
  e.focus(user)
  (user, output, listing)

proc editingConfigWindow(e: Editor): ConfigModeState =
  ## Focus a Config window with an edit in progress.
  result = newConfigModeState(e.config)
  require e.enterViewerMode(
    EditorMode.Config,
    ModeState(kind: mskConfig, config: result),
    newTextBuffer(""),
    vpVSplit,
  ).isOk
  for i, item in result.items:
    if item.kind == cvkInt:
      result.selectedIndex = i
      break
  result.startEdit()
  require result.isEditing()

suite "Background command output over a Config edit":
  test "Opening the output window ends the edit":
    let e = testEditor()
    let configState = e.editingConfigWindow()

    e.showCommandOutput(@["built"], keepFocus = false)

    check not configState.isEditing()
    check e.state.statusMessage == "Left the Config window; the edit was cancelled"

  test "Moving to a reused output window ends the edit":
    let e = testEditor()
    e.showCommandOutput(@["first"], keepFocus = false)
    let configState = e.editingConfigWindow()

    e.showCommandOutput(@["second"], keepFocus = false)

    check not configState.isEditing()

  test "An output that keeps the focus keeps the edit":
    let e = testEditor()
    let configState = e.editingConfigWindow()

    e.showCommandOutput(@["built"], keepFocus = true)

    check configState.isEditing()

suite "Background command output":
  test ":e in an output window that printed nothing keeps the output":
    let e = testEditor()
    e.showCommandOutput(@[], keepFocus = false)
    let output = e.state.commandOutputBufferId
    check e.activeBuffer.id == output
    let path = getTempDir() / "moe_test_output_edit.txt"
    writeFile(path, "a\n")
    defer:
      removeFile(path)
    check e.editFile(path).isOk
    check e.bufferById(output).isSome

  test "A command the user did not start keeps the focus and the mode":
    let e = testEditor()
    let userWindow = e.activeWindow
    e.setMode(EditorMode.Insert)

    e.showCommandOutput(@["built"], keepFocus = true)

    check e.windowManager.windows.len == 2
    check e.activeWindow == userWindow
    check e.state.mode == EditorMode.Insert

  test "A command the user did not start leaves the previous window alone":
    # The user never visited the output window, so `<C-w>p` must not go there.
    let e = testEditor()
    let first = e.activeWindow
    check e.hsplitWithBuffer(e.activeBuffer).isOk
    let second = e.activeWindow
    require e.windowManager.previousWindow == first

    e.showCommandOutput(@["built"], keepFocus = true)

    check e.activeWindow == second
    check e.windowManager.previousWindow == first

  test "A command the user asked for moves the focus to its output":
    let e = testEditor()
    let userWindow = e.activeWindow

    e.showCommandOutput(@["ran"], keepFocus = false)

    check e.windowManager.windows.len == 2
    check e.activeWindow != userWindow
    check e.activeWindow.buffer.id == e.state.commandOutputBufferId
    check e.activeWindow.buffer.getLine(0) == "ran"

  test "A later command replaces the output instead of splitting again":
    let e = testEditor()
    e.showCommandOutput(@["first"], keepFocus = true)
    let windowCount = e.windowManager.windows.len

    e.replaceOutput(@["second"], keepFocus = true)

    check e.windowManager.windows.len == windowCount
    check e.outputWindowCount == 1
    for window in e.windowManager.windows:
      if window.buffer.id == e.state.commandOutputBufferId:
        check window.buffer.getLine(0) == "second"

  test "A later command reopens the output window after it was closed":
    let e = testEditor()
    e.showCommandOutput(@["first"], keepFocus = false)
    let stale = e.state.commandOutputBufferId
    discard e.closeWindow()
    require e.windowManager.windows.len == 1
    # The buffer outlives the window; the next command must still replace it.
    require e.bufferById(stale).isSome

    e.replaceOutput(@["second"], keepFocus = false)

    check e.windowManager.windows.len == 2
    check e.outputWindowCount == 1
    check e.activeWindow.buffer.id == e.state.commandOutputBufferId
    check e.activeWindow.buffer.getLine(0) == "second"

  test "A later command keeps the output the alternate of a window that left it":
    let e = testEditor()
    let
      user = e.activeWindow
      file = user.tabBufferId
    e.showCommandOutput(@["first"], keepFocus = true)
    check e.switchToBuffer($e.state.commandOutputBufferId.int)
    check e.switchToBuffer($file.int)

    e.replaceOutput(@["second"], keepFocus = true)

    check e.activeWindow == user
    check e.switchToBuffer("#")
    check user.tabBufferId == e.state.commandOutputBufferId

  test "A command that reopens the output keeps it the alternate":
    let e = testEditor()
    let
      user = e.activeWindow
      file = user.tabBufferId
    e.showCommandOutput(@["first"], keepFocus = false)
    let output = e.activeWindow
    e.focus(user)
    check e.switchToBuffer($e.state.commandOutputBufferId.int)
    check e.switchToBuffer($file.int)
    e.focus(output)
    discard e.closeWindow()
    require e.windowManager.windows == @[user]

    e.replaceOutput(@["second"], keepFocus = true)

    check e.activeWindow == user
    check e.switchToBuffer("#")
    check user.tabBufferId == e.state.commandOutputBufferId

  test "An output window that moved to a file keeps the output its alternate":
    let e = testEditor()
    let file = e.activeWindow.tabBufferId
    e.showCommandOutput(@["first"], keepFocus = false)
    let former = e.activeWindow
    check e.switchToBuffer($file.int)

    e.replaceOutput(@["second"], keepFocus = true)

    check e.windowManager.windows.len == 3
    check e.activeWindow == former
    check e.switchToBuffer("#")
    check former.tabBufferId == e.state.commandOutputBufferId

  test "A later command lists only the new output":
    let e = testEditor()
    let
      user = e.activeWindow
      file = user.tabBufferId
      other = e.addEmptyBuffer().id
    e.showCommandOutput(@["first"], keepFocus = true)
    check e.switchToBuffer($e.state.commandOutputBufferId.int)
    check e.switchToBuffer($other.int)
    check user.tabBufferId == other

    e.replaceOutput(@["second"], keepFocus = true)

    check e.listedBuffers.mapIt(it.id) == @[file, other, e.state.commandOutputBufferId]

  test "A command that reopens the output lists it once":
    let e = testEditor()
    let
      user = e.activeWindow
      file = user.tabBufferId
    e.showCommandOutput(@["first"], keepFocus = false)
    let output = e.activeWindow
    e.focus(user)
    check e.switchToBuffer($e.state.commandOutputBufferId.int)
    check e.switchToBuffer($file.int)
    e.focus(output)
    discard e.closeWindow()
    require e.windowManager.windows == @[user]

    e.replaceOutput(@["second"], keepFocus = true)

    check e.listedBuffers.mapIt(it.id) == @[file, e.state.commandOutputBufferId]
    check e.windowManager.windows.len == 2

  test "The reused output window lists the new output once":
    let e = testEditor()
    let file = e.activeWindow.tabBufferId
    e.showCommandOutput(@["first"], keepFocus = false)
    let output = e.activeWindow

    e.replaceOutput(@["second"], keepFocus = false)

    check output.tabBufferId == e.state.commandOutputBufferId
    check e.listedBuffers.mapIt(it.id) == @[file, e.state.commandOutputBufferId]

  test "A build and a QuickRun share the one output window":
    let e = testEditor()
    e.showCommandOutput(@["build output"], keepFocus = true)
    let afterBuild = e.windowManager.windows.len

    e.showCommandOutput(@["quickrun output"], keepFocus = false)

    check e.windowManager.windows.len == afterBuild
    check e.outputWindowCount == 1

  test "Reusing the window still moves the focus for a command the user asked for":
    let e = testEditor()
    # The first run leaves the window open with the focus elsewhere, so the
    # second reuses it.
    e.showCommandOutput(@["first"], keepFocus = true)
    let userWindow = e.activeWindow

    e.showCommandOutput(@["second"], keepFocus = false)

    check e.activeWindow != userWindow
    check e.activeWindow.buffer.id == e.state.commandOutputBufferId
    check e.activeWindow.buffer.getLine(0) == "second"

  test "Reusing the window still keeps the focus for one the user did not":
    let e = testEditor()
    e.showCommandOutput(@["first"], keepFocus = false)
    let outputWindow = e.activeWindow

    e.showCommandOutput(@["second"], keepFocus = true)

    check e.activeWindow == outputWindow

  test "Putting the output on screen is reported":
    let e = testEditor()
    check e.showCommandOutput(@["output"], keepFocus = false)

  test "The output buffer is read only":
    let e = testEditor()
    e.showCommandOutput(@["output"], keepFocus = false)
    check e.activeWindow.buffer.readOnly

  test "Several lines are shown as several lines":
    let e = testEditor()
    e.showCommandOutput(@["one", "two"], keepFocus = false)
    check e.activeWindow.buffer.getLine(1) == "two"

suite "Background command output - from Visual":
  test "A command the user did not start keeps the selection":
    let e = testEditor()
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let userWindow = e.activeWindow
    e.state.selectVisual(
      BufferPosition(line: 0, column: 2), BufferPosition(line: 0, column: 7)
    )

    e.showCommandOutput(@["built"], keepFocus = true)

    check e.activeWindow == userWindow
    check e.state.mode == EditorMode.Visual
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 2)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 7)

  test "The window a command takes the focus from leaves Visual":
    let e = testEditor()
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let userWindow = e.activeWindow
    e.state.selectVisual(
      BufferPosition(line: 0, column: 2), BufferPosition(line: 0, column: 7)
    )

    e.showCommandOutput(@["ran"], keepFocus = false)

    check e.activeWindow != userWindow
    check not e.state.visualSelection.active
    check userWindow.mode == EditorMode.Normal
    check not userWindow.visualSelection.active

suite "Background command output - window covered by a viewer":
  test "The covered window moves its tab to the new output":
    let e = testEditor()
    let (_, output, _) = e.coverOutputWithBufferManager()

    e.replaceOutput(@["second"], keepFocus = true)

    check output.viewerEntry.isSome
    check output.tabBufferId == e.state.commandOutputBufferId
    check e.bufferById(output.tabBufferId).isSome

  test "Leaving the viewer shows the new output":
    let e = testEditor()
    let (_, output, _) = e.coverOutputWithBufferManager()
    e.showCommandOutput(@["second"], keepFocus = true)

    e.focus(output)
    e.run(HandlerResult(kind: hrBufferManagerQuit))

    check output.viewerEntry.isNone
    check output.buffer.id == e.state.commandOutputBufferId
    check output.buffer.getLine(0) == "second"

  test "Splitting the covered window registers no listing":
    let e = testEditor()
    let (_, output, listing) = e.coverOutputWithBufferManager()
    e.showCommandOutput(@["second"], keepFocus = true)

    e.focus(output)
    e.run(HandlerResult(kind: hrVSplit))

    check e.bufferById(listing.id).isNone
    check e.activeWindow.tabBufferId == e.state.commandOutputBufferId

  test "The viewer is left alone and the output opens in a window of its own":
    let e = testEditor()
    let (user, output, listing) = e.coverOutputWithBufferManager()
    let windowCount = e.windowManager.windows.len

    e.showCommandOutput(@["second"], keepFocus = true)

    check e.windowManager.windows.len == windowCount + 1
    check e.activeWindow == user
    check output.buffer == listing
    check e.outputWindowCount == 1

  test "A command the user asked for moves the focus to the new window":
    let e = testEditor()
    let (_, output, _) = e.coverOutputWithBufferManager()

    e.showCommandOutput(@["second"], keepFocus = false)

    check e.activeWindow != output
    check e.activeWindow.buffer.id == e.state.commandOutputBufferId
    check e.activeWindow.buffer.getLine(0) == "second"
    check e.state.mode == EditorMode.Normal

  test "A viewer that opens in a split leaves the output window to be reused":
    let e = testEditor()
    e.showCommandOutput(@["first"], keepFocus = false)
    let output = e.activeWindow
    e.run(HandlerResult(kind: hrEnterHelpViewer))
    let viewer = e.activeWindow
    require viewer != output
    require viewer.tabBufferId == output.tabBufferId
    let windowCount = e.windowManager.windows.len

    e.showCommandOutput(@["second"], keepFocus = false)

    check e.windowManager.windows.len == windowCount
    check e.activeWindow == output
    check output.buffer.getLine(0) == "second"
    check viewer.viewerEntry.isSome
    check viewer.tabBufferId == e.state.commandOutputBufferId
    check e.outputWindowCount == 1

  test "A later command reuses the window the earlier one opened under a viewer":
    let e = testEditor()
    let (user, output, _) = e.coverOutputWithBufferManager()
    e.showCommandOutput(@["second"], keepFocus = true)
    let windowCount = e.windowManager.windows.len

    e.replaceOutput(@["third"], keepFocus = true)

    check e.windowManager.windows.len == windowCount
    check output.viewerEntry.isSome
    check output.tabBufferId == e.state.commandOutputBufferId
    check e.outputWindowCount == 1
    check e.activeWindow == user
