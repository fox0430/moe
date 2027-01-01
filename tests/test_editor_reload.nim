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

## Tests for editor_reload.nim

import std/[unittest, os, monotimes, options, posix, tables, times, strutils]

import pkg/results
import visual_test_helper

import
  ../src/moepkg/[
    editor, config, config_loader, editor_reload, editor_file, editor_window,
    editor_buffers, editor_substitute, window_manager, modes, handler, frontend_input,
    key_bindings, keybind_config, editor_display, editor_frame,
  ]
import ../src/moepkg/types/editor_types
import ../src/moepkg/buffer
import ../src/moepkg/command_line/substitute_parser
import ../src/moepkg/terminal/[pty, ansi_parser]

proc createTestEditor(): Editor =
  let config = newEditorConfig()
  let vr = newValidationResult()
  result = newEditor(config, vr)

proc pastMonoTime(ms: int64): MonoTime =
  getMonoTime() - initDuration(milliseconds = ms)

suite "editor_reload - maybeReloadExternallyModifiedFile":
  test "is a no-op when liveReloadOfFile is disabled":
    var config = newEditorConfig()
    config.standard.liveReloadOfFile = false
    let vr = newValidationResult()
    let e = newEditor(config, vr)
    let path = getTempDir() / "moe_test_reload_disabled.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    sleep(50)
    writeFile(path, "changed on disk")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "original"
    check e.state.statusMessage != "File reloaded: " & path

  test "is a no-op during the debounce window":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_debounce.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    sleep(50)
    writeFile(path, "changed on disk")
    let lastCheck = getMonoTime()
    e.state.timing.lastFileModCheck = lastCheck
    e.maybeReloadExternallyModifiedFile()
    check e.state.timing.lastFileModCheck == lastCheck
    check e.activeBuffer.getLine(0) == "original"

  test "does not reload an unmodified buffer":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_unmodified.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "original"

  test "reloads an externally modified buffer":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_modified.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    e.activeBuffer.applyFileStamp(presentStamp(getTime() - 24.hours, 0))
    writeFile(path, "changed on disk")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "changed on disk"
    check e.state.statusMessage == "File reloaded: " & path

  test "keeps what :set gave the buffer, and rereads .editorconfig":
    let dir = getTempDir() / "moe_test_reload_keeps_set_indent"
    createDir(dir)
    defer:
      removeDir(dir)
    let path = dir / "a.txt"
    writeFile(dir / ".editorconfig", "root = true\n\n[*]\nindent_size = 2\n")
    writeFile(path, "original")
    let e = createTestEditor()
    check e.loadFile(path).isOk
    e.shiftWidth = 8
    check e.tabStop == 2

    writeFile(dir / ".editorconfig", "root = true\n\n[*]\nindent_size = 4\n")
    e.activeBuffer.applyFileStamp(presentStamp(getTime() - 24.hours, 0))
    writeFile(path, "changed on disk")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "changed on disk"
    check e.shiftWidth == 8
    check e.tabStop == 4

    # `:e!` goes back to .editorconfig.
    check e.reloadCurrentFile().isOk
    check e.shiftWidth == 4

  test "reloads a clean buffer when a file appears under its name":
    # `:e nofile` baselines against absence; an appearing file is a change.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_appeared.txt"
    removeFile(path)
    defer:
      removeFile(path)
    discard e.loadFile(path)
    writeFile(path, "written by someone else")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "written by someone else"

  test "warns when a file appears under a modified buffer's name":
    # Otherwise the first sign is `:w` failing, too late to cheaply recover.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_appeared_modified.txt"
    removeFile(path)
    defer:
      removeFile(path)
    discard e.loadFile(path)
    discard e.activeBuffer.insert(0, "mine")
    writeFile(path, "written by someone else")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "mine"
    check "Warning:" in e.state.statusMessage
    check e.activeBuffer.externalModWarned

  test "warns instead of reloading when the buffer has unsaved changes":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_unsaved.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    discard e.activeBuffer.insert(1, "unsaved")
    e.activeBuffer.applyFileStamp(presentStamp(getTime() - 24.hours, 0))
    writeFile(path, "changed on disk")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "original"
    check "Warning:" in e.state.statusMessage
    check e.activeBuffer.externalModWarned

  test "waits instead of reloading while an Insert session is open":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_insert.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    # Entering Insert opens the transaction before anything is typed, so the
    # buffer is unmodified and the unsaved-changes branch above does not apply.
    check e.activeBuffer.beginTransaction("Insert mode edit").isOk
    e.activeWindow.mode = EditorMode.Insert
    e.activeBuffer.applyFileStamp(presentStamp(getTime() - 24.hours, 0))
    writeFile(path, "changed on disk")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "original"
    check e.activeBuffer.inTransaction

    # Once the session ends the next check picks the change up.
    check e.activeBuffer.commitTransaction().isOk
    e.activeWindow.mode = EditorMode.Normal
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "changed on disk"

suite "editor_reload - externally deleted file":
  test "warns once when the active file is deleted on disk":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_deleted.txt"
    writeFile(path, "original")
    defer:
      if fileExists(path):
        removeFile(path)
    discard e.loadFile(path)
    removeFile(path)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check e.activeBuffer.getLine(0) == "original"
    check "Warning:" in e.state.statusMessage
    check "deleted" in e.state.statusMessage
    check e.activeBuffer.externalDeleteWarned
    check e.activeBuffer.externalModWarned

    e.state.statusMessage = ""
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.state.statusMessage == ""

  test "warns when a modified buffer's file is deleted on disk":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_deleted_modified.txt"
    writeFile(path, "original")
    defer:
      if fileExists(path):
        removeFile(path)
    discard e.loadFile(path)
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "unsaved ").isOk
    removeFile(path)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check e.activeBuffer.getLine(0) == "unsaved original"
    check "Warning:" in e.state.statusMessage
    check "deleted" in e.state.statusMessage

  test "warns while an edit group is open":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_deleted_insert.txt"
    writeFile(path, "original")
    defer:
      if fileExists(path):
        removeFile(path)
    discard e.loadFile(path)
    e.setMode(EditorMode.Insert)
    removeFile(path)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check e.activeBuffer.getLine(0) == "original"
    check "Warning:" in e.state.statusMessage
    check "deleted" in e.state.statusMessage
    check not e.activeBuffer.reloadDeferred

  test "warns for a buffer that is open but not active":
    let e = createTestEditor()
    e.config.notification.popupNotifications = true
    let
      pathA = getTempDir() / "moe_test_reload_deleted_bg_a.txt"
      pathB = getTempDir() / "moe_test_reload_deleted_bg_b.txt"
    writeFile(pathA, "a original")
    writeFile(pathB, "b original")
    defer:
      if fileExists(pathA):
        removeFile(pathA)
      if fileExists(pathB):
        removeFile(pathB)
    discard e.loadFile(pathA)
    let bufB = newTextBuffer("")
    check bufB.loadFile(pathB).isOk
    e.addBuffer(bufB)
    removeFile(pathB)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check e.state.notificationPopup.queue.len == 1
    check "deleted" in e.state.notificationPopup.queue[0].messages[0]
    check bufB.externalDeleteWarned

  test "does not warn for a file that never existed":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_deleted_never.txt"
    removeFile(path)
    defer:
      if fileExists(path):
        removeFile(path)
    discard e.loadFile(path)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check "Warning:" notin e.state.statusMessage

  test "resets the warning when the file returns and can warn again":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_deleted_return.txt"
    writeFile(path, "original")
    defer:
      if fileExists(path):
        removeFile(path)
    discard e.loadFile(path)
    removeFile(path)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.externalDeleteWarned

    sleep(50)
    writeFile(path, "recreated")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "recreated"
    check not e.activeBuffer.externalDeleteWarned
    check not e.activeBuffer.externalModWarned

    removeFile(path)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.externalDeleteWarned
    check "Warning:" in e.state.statusMessage
    check "deleted" in e.state.statusMessage

  test "resets the warning when a modified buffer's file returns":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_deleted_return_modified.txt"
    writeFile(path, "original")
    defer:
      if fileExists(path):
        removeFile(path)
    discard e.loadFile(path)
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "unsaved ").isOk
    removeFile(path)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.externalDeleteWarned

    sleep(50)
    writeFile(path, "new content")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "unsaved original"
    check not e.activeBuffer.externalDeleteWarned
    check e.activeBuffer.externalModWarned
    check "changed on disk" in e.state.statusMessage

    removeFile(path)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.externalDeleteWarned
    check "deleted" in e.state.statusMessage

  test "warns when a file with a deferred reload is deleted":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_deleted_deferred.txt"
    writeFile(path, "original")
    defer:
      if fileExists(path):
        removeFile(path)
    discard e.loadFile(path)
    e.setMode(EditorMode.Insert)
    sleep(50)
    writeFile(path, "changed on disk")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.reloadDeferred

    removeFile(path)
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.externalDeleteWarned
    check "deleted" in e.state.statusMessage

suite "editor_reload - reloadCurrentFile":
  test "returns an error when the buffer has no file path":
    let e = createTestEditor()
    let result = e.reloadCurrentFile()
    check result.isErr
    check "No file name" in result.error

  test "reloads the current file":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_current.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    sleep(50)
    writeFile(path, "reloaded content")
    let result = e.reloadCurrentFile()
    check result.isOk
    check e.activeBuffer.getLine(0) == "reloaded content"
    check e.state.statusMessage == "File reloaded: " & path

  test "drops what :set gave the buffer":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_local_indent.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    e.shiftWidth = 8
    e.config.standard.shiftWidth = 4
    check e.shiftWidth == 8
    check e.reloadCurrentFile().isOk
    check e.shiftWidth == 4

  test "a reload the user did not ask for keeps what :set gave the buffer":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_internal_indent.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    e.shiftWidth = 8
    e.config.standard.shiftWidth = 2
    require e.reloadCurrentFile(origin = roInternal).isOk
    check e.shiftWidth == 8
    require e.reloadCurrentFile().isOk
    check e.shiftWidth == 2

  test "does not announce when the caller asked for silence":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_silent.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    sleep(50)
    writeFile(path, "reloaded content")
    e.state.statusMessage = "Saved: " & path
    check e.reloadCurrentFile(origin = roInternal).isOk
    check e.activeBuffer.getLine(0) == "reloaded content"
    check e.state.statusMessage == "Saved: " & path

  test "leaves the cursor of a window on another buffer alone":
    # A reload only replaces one buffer, so a window showing a file it never
    # touched must keep the cursor it had -- including an Insert-mode one
    # resting one past the last character.
    let e = createTestEditor()
    let
      pathA = getTempDir() / "moe_test_reload_clamp_a.txt"
      pathB = getTempDir() / "moe_test_reload_clamp_b.txt"
    writeFile(pathA, "original")
    writeFile(pathB, "abc")
    defer:
      removeFile(pathA)
      removeFile(pathB)
    discard e.loadFile(pathA)

    let bufB = newTextBuffer("")
    check bufB.loadFile(pathB).isOk
    e.addBuffer(bufB)
    check e.hsplitWithBuffer(bufB).isOk
    e.syncActiveWindow()
    e.setMode(EditorMode.Insert)
    # One past the last character: valid in Insert, not in Normal.
    e.cursor = BufferPosition(line: 0, column: 3)

    # Back to the window on file A, in Normal mode, and reload it.
    var activatedA = false
    for i, window in e.windowManager.windows:
      if window.buffer.fullPath.isSome and $window.buffer.fullPath.get == pathA:
        e.windowManager.activateWindow(i)
        activatedA = true
        break
    check activatedA
    e.syncActiveWindow()
    e.setMode(EditorMode.Normal)
    sleep(50)
    writeFile(pathA, "reloaded content")
    check e.reloadCurrentFile().isOk

    var checkedB = false
    for window in e.windowManager.windows:
      if window.buffer == bufB:
        check window.cursor == BufferPosition(line: 0, column: 3)
        checkedB = true
    check checkedB

  test "clamps a second window on the same buffer with its own mode":
    # Both windows show the reloaded buffer, but they are in different modes:
    # clamping the inactive one with the active window's Insert rules would
    # leave its Normal cursor past the end of the line.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_clamp_same.txt"
    writeFile(path, "abc")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer

    check e.hsplitWithBuffer(buf).isOk
    e.syncActiveWindow()
    e.setMode(EditorMode.Insert)
    # One past the last character: valid in Insert, not in Normal.
    e.cursor = BufferPosition(line: 0, column: 3)
    let normalWindow = e.activeWindow

    var activatedOther = false
    for i, window in e.windowManager.windows:
      if window != normalWindow:
        e.windowManager.activateWindow(i)
        activatedOther = true
        break
    check activatedOther
    # Insert goes on in the window entered; the window left is in Normal with
    # its cursor where typing left it, as Vim's start_arrow leaves it.
    e.syncActiveWindow()
    check e.state.mode == EditorMode.Insert
    check normalWindow.mode == EditorMode.Normal
    check normalWindow.cursor == BufferPosition(line: 0, column: 3)
    e.cursor = BufferPosition(line: 0, column: 3)
    sleep(50)
    # Line 0 keeps its three characters, so column 3 stays valid for Insert and
    # stays invalid for Normal.
    writeFile(path, "abc\nsecond line")
    check e.reloadCurrentFile().isOk

    check e.cursor == BufferPosition(line: 0, column: 3)
    check normalWindow.cursor == BufferPosition(line: 0, column: 2)

suite "editor_reload - position state invalidation":
  test "cancels a visual selection and leaves visual mode":
    # The anchor names text the reload dropped, so the selection cannot be
    # re-derived: keeping it would apply the next operator to lines the user
    # never selected.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_visual.txt"
    writeFile(path, "one\ntwo\nthree\nfour")
    defer:
      removeFile(path)
    discard e.loadFile(path)

    e.setMode(EditorMode.VisualLine)
    e.cursor = BufferPosition(line: 3, column: 0)
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 3, column: 0), vskLine
    )

    sleep(50)
    writeFile(path, "only")
    check e.reloadCurrentFile().isOk

    check not e.state.visualSelection.active
    check e.state.mode == EditorMode.Normal
    check e.cursor == BufferPosition(line: 0, column: 0)

  test "saves the dropped selection for gv, following the reloaded lines":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_visual_area.txt"
    writeFile(path, "one\ntwo\nthree\nfour")
    defer:
      removeFile(path)
    discard e.loadFile(path)

    e.state.selectVisual(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 2, column: 0), vskLine
    )

    sleep(50)
    writeFile(path, "zero\none\ntwo\nthree\nfour")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check e.activeBuffer.getLine(0) == "zero"
    check e.state.mode == EditorMode.Normal
    check e.activeBuffer.lastVisual ==
      some(
        VisualArea(
          start: BufferPosition(line: 2, column: 0),
          cursor: BufferPosition(line: 3, column: 0),
          kind: vskLine,
        )
      )

  test "keeps the last Visual area when the text on disk is unchanged":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_visual_unchanged.txt"
    writeFile(path, "one\ntwo\nthree")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let lastArea = some(
      VisualArea(
        start: BufferPosition(line: 0, column: 0),
        cursor: BufferPosition(line: 0, column: 2),
        kind: vskChar,
      )
    )
    e.activeBuffer.lastVisual = lastArea

    e.state.selectVisual(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 2, column: 0), vskLine
    )

    sleep(50)
    writeFile(path, "one\ntwo\nthree")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check e.state.mode == EditorMode.VisualLine
    check e.activeBuffer.lastVisual == lastArea

  test "keeps the last Visual area when only the line endings change on disk":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_visual_line_endings.txt"
    writeFile(path, "one\ntwo\nthree")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let lastArea = some(
      VisualArea(
        start: BufferPosition(line: 0, column: 0),
        cursor: BufferPosition(line: 0, column: 2),
        kind: vskChar,
      )
    )
    e.activeBuffer.lastVisual = lastArea

    e.state.selectVisual(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 2, column: 0), vskLine
    )

    sleep(50)
    writeFile(path, "one\r\ntwo\r\nthree")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check e.activeBuffer.getLine(1) == "two"
    check e.state.mode == EditorMode.VisualLine
    check e.activeBuffer.lastVisual == lastArea

  test "pulls a viewport parked past the new end back into view":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_viewport.txt"
    writeFile(path, "a\nb\nc\nd\ne\nf\ng\nh")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    e.cursor = BufferPosition(line: 7, column: 0)
    e.activeWindow.viewport.topLine = 6

    sleep(50)
    writeFile(path, "a\nb")
    check e.reloadCurrentFile().isOk

    check e.activeWindow.viewport.topLine < e.activeBuffer.len
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "clamps jump list entries naming a line the reload dropped":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_jumplist.txt"
    writeFile(path, "a\nb\nc\nd\ne")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer
    e.state.jumpList =
      initJumpList(@[JumpPosition(bufferId: buf.id, line: 4, column: 0)])

    sleep(50)
    writeFile(path, "a\nb")
    check e.reloadCurrentFile().isOk

    check e.state.jumpList.list[0].line == 1

  test "jumps clamped onto one line keep one per line":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_jumplist_dup.txt"
    writeFile(path, "a\nb\nc\nd\ne")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer
    e.state.jumpList = initJumpList(
      @[
        JumpPosition(bufferId: buf.id, line: 3, column: 0),
        JumpPosition(bufferId: buf.id, line: 4, column: 0),
      ]
    )

    sleep(50)
    writeFile(path, "a\nb")
    check e.reloadCurrentFile().isOk

    check e.state.jumpList.list == @[JumpPosition(bufferId: buf.id, line: 1, column: 0)]

suite "editor_reload - deferred reload":
  test "owes the reload while an edit group is open and warns once":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_defer.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    e.setMode(EditorMode.Insert)

    sleep(50)
    writeFile(path, "changed on disk")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check e.activeBuffer.getLine(0) == "original"
    check e.activeBuffer.reloadDeferred
    check "changed on disk" in e.state.statusMessage

  test "runs the owed reload on the first poll after the edit group closes":
    # The owed reload bypasses the poll interval: waiting one out would leave
    # the buffer stale for as long as the user kept typing.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_defer_run.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    e.setMode(EditorMode.Insert)

    sleep(50)
    writeFile(path, "changed on disk")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.reloadDeferred

    e.setMode(EditorMode.Normal)
    # No interval has elapsed since the poll above.
    e.state.timing.lastFileModCheck = getMonoTime()
    e.maybeReloadExternallyModifiedFile()

    check e.activeBuffer.getLine(0) == "changed on disk"
    check not e.activeBuffer.reloadDeferred

suite "editor_reload - sweep across buffers":
  test "reloads a buffer that is open but not active":
    # `git checkout` rewrites every open file at once, not just the one under
    # the cursor.
    let e = createTestEditor()
    let
      pathA = getTempDir() / "moe_test_reload_sweep_a.txt"
      pathB = getTempDir() / "moe_test_reload_sweep_b.txt"
    writeFile(pathA, "a original")
    writeFile(pathB, "b original")
    defer:
      removeFile(pathA)
      removeFile(pathB)
    discard e.loadFile(pathA)

    let bufB = newTextBuffer("")
    check bufB.loadFile(pathB).isOk
    e.addBuffer(bufB)

    sleep(50)
    writeFile(pathB, "b changed on disk")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check bufB.getLine(0) == "b changed on disk"
    # The active buffer is untouched, so its status line says nothing.
    check e.activeBuffer.getLine(0) == "a original"
    check e.state.statusMessage != "File reloaded: " & pathB

  test "leaves the buffer alone when the write did not change the bytes":
    # A formatter with nothing to change still moves the mtime. Reloading
    # would drop the undo history for no reason.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_same_bytes.txt"
    writeFile(path, "unchanged")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer

    sleep(50)
    writeFile(path, "unchanged")
    check buf.isExternallyModified()
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check buf.getLine(0) == "unchanged"
    check e.state.statusMessage != "File reloaded: " & path
    # Re-baselined, so the next sweep has nothing to report.
    check not buf.isExternallyModified()

suite "editor_reload - external change detection":
  test "detects a write that moved the mtime backwards":
    # A restore from backup or a checkout of an older revision replaces the
    # contents with an older timestamp.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_older_mtime.txt"
    writeFile(path, "current")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer

    writeFile(path, "restored from an older copy")
    setLastModificationTime(path, getTime() - initDuration(hours = 1))
    check buf.isExternallyModified()

  test "detects a same-mtime write through the size":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_same_mtime.txt"
    writeFile(path, "short")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer
    let stamp = buf.fileBaseline.modTime

    # Two writes inside the filesystem's timestamp granularity look alike.
    writeFile(path, "a good deal longer than before")
    setLastModificationTime(path, stamp)
    check buf.isExternallyModified()

suite "editor_reload - maybeUpdateConflicts":
  test "is a no-op when the buffer has not changed":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_conflicts.txt"
    writeFile(path, "line 1\nline 2")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let staleScan = pastMonoTime(5000)
    e.state.timing.lastConflictScan = staleScan
    e.maybeUpdateConflicts()
    check e.state.timing.lastConflictScan == staleScan

  test "rescans after the buffer changes":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_conflicts2.txt"
    writeFile(path, "line 1\nline 2")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let staleScan = pastMonoTime(5000)
    e.state.timing.lastConflictScan = staleScan
    discard e.activeBuffer.insert(1, "new line")
    e.maybeUpdateConflicts()
    check e.state.timing.lastConflictScan > staleScan
    e.state.timing.lastConflictScan = staleScan
    e.maybeUpdateConflicts()
    check e.state.timing.lastConflictScan == staleScan

  test "a scan of one buffer does not pass for another's":
    let e = createTestEditor()
    let first = e.activeBuffer
    discard first.insert(1, "x")
    e.state.timing.lastConflictScan = pastMonoTime(5000)
    e.maybeUpdateConflicts()
    let other = newTextBuffer("")
    e.addBuffer(other)
    e.activeWindow.setTab(other)
    discard other.insert(1, "<<<<<<< a")
    check other.changeSeq == first.changeSeq
    e.state.timing.lastConflictScan = pastMonoTime(5000)
    e.maybeUpdateConflicts()
    check other.lineMarkers[1] == some(GitConflict)

    # Back to one scanned before, there is nothing to look for.
    e.activeWindow.setTab(first)
    let staleScan = pastMonoTime(5000)
    e.state.timing.lastConflictScan = staleScan
    e.maybeUpdateConflicts()
    check e.state.timing.lastConflictScan == staleScan

  test "a terminal's output is not scanned":
    let e = createTestEditor()
    let b = e.activeBuffer
    e.terminalStates[b.id] = TerminalState(
      pty: PtyHandle(masterFd: -1, childPid: Pid(0), closed: false),
      grid: newTerminalGrid(80, 24),
      exitCode: none(int),
      inTerminalNormal: true,
      text: TerminalText(buffer: b),
    )
    check b.refreshRows(
      [LineEdit(start: 0, delete: 1, insert: @["<<<<<<< a", "=======", ">>>>>>> b"])]
    ).isOk
    e.state.timing.lastConflictScan = pastMonoTime(5000)
    e.maybeUpdateConflicts()
    check b.conflictBlocks.len == 0
    check b.lineMarkers[0].isNone

  test "a :s preview is not scanned until it ends":
    let e = createTestEditor()
    let b = e.activeBuffer
    discard b.insert(1, "x")
    e.state.timing.lastConflictScan = pastMonoTime(5000)
    e.maybeUpdateConflicts()
    e.startSubstitutePreview()
    e.updateSubstitutePreview("x", "<<<<<<< a", SubstituteFlags())
    check b.getLine(1) == "<<<<<<< a"
    let staleScan = pastMonoTime(5000)
    e.state.timing.lastConflictScan = staleScan
    e.maybeUpdateConflicts()
    check e.state.timing.lastConflictScan == staleScan
    check b.lineMarkers[1].isNone
    e.cancelSubstitutePreview()
    check b.getLine(1) == "x"

suite "editor_reload - content replacement drives invalidation":
  test "a bare loadFile on a registered buffer invalidates its window":
    # The backup-restore shape: the contents are replaced by a plain
    # `buf.loadFile`, with nothing calling finishReload afterwards.
    let e = createTestEditor()
    let
      pathA = getTempDir() / "moe_test_replace_hook_a.txt"
      pathB = getTempDir() / "moe_test_replace_hook_b.txt"
    writeFile(pathA, "original")
    writeFile(pathB, "one\ntwo\nthree\nfour\nfive")
    defer:
      removeFile(pathA)
      removeFile(pathB)
    discard e.loadFile(pathA)

    let bufB = newTextBuffer("")
    check bufB.loadFile(pathB).isOk
    e.addBuffer(bufB)
    check e.hsplitWithBuffer(bufB).isOk
    e.syncActiveWindow()
    e.cursor = BufferPosition(line: 4, column: 3)
    e.viewport.topLine = 4

    writeFile(pathB, "short")
    check bufB.loadFile(pathB).isOk

    var checkedB = false
    for window in e.windowManager.windows:
      if window.buffer == bufB:
        check window.cursor == BufferPosition(line: 0, column: 3)
        check window.viewport.topLine == 0
        checkedB = true
    check checkedB

  test "a bare loadFile drops a pointer gesture anchored in that buffer":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_replace_hook_pointer.txt"
    writeFile(path, "one\ntwo\nthree")
    defer:
      removeFile(path)
    discard e.loadFile(path)

    e.state.pointerSelection.active = true
    e.state.pointerSelection.bufferId = e.activeBuffer.id
    e.state.pointerSelection.anchorFirst = BufferPosition(line: 2, column: 0)

    writeFile(path, "one")
    check e.activeBuffer.loadFile(path).isOk

    check not e.state.pointerSelection.active

suite "editor_reload - LSP overlay cache scoping":
  proc seedOverlayCaches(e: Editor, bufferId: BufferId) =
    e.state.lspCache.semanticTokensCache =
      SemanticTokensCache(bufferId: bufferId, isValid: true)
    e.state.lspCache.inlayHintCache = InlayHintCache(bufferId: bufferId, isValid: true)
    e.state.lspCache.codeLensCache = CodeLensCache(bufferId: bufferId, isValid: true)
    e.state.lspCache.documentHighlightCache =
      DocumentHighlightCache(bufferId: bufferId, isValid: true)

  proc anyOverlayValid(e: Editor): bool =
    e.state.lspCache.semanticTokensCache.isValid or
      e.state.lspCache.inlayHintCache.isValid or e.state.lspCache.codeLensCache.isValid or
      e.state.lspCache.documentHighlightCache.isValid

  proc allOverlaysValid(e: Editor): bool =
    e.state.lspCache.semanticTokensCache.isValid and
      e.state.lspCache.inlayHintCache.isValid and e.state.lspCache.codeLensCache.isValid and
      e.state.lspCache.documentHighlightCache.isValid

  test "reloading a background buffer keeps the active buffer's overlays":
    let e = createTestEditor()
    let
      pathA = getTempDir() / "moe_test_overlay_scope_a.txt"
      pathB = getTempDir() / "moe_test_overlay_scope_b.txt"
    writeFile(pathA, "active")
    writeFile(pathB, "background")
    defer:
      removeFile(pathA)
      removeFile(pathB)
    discard e.loadFile(pathA)

    let bufB = newTextBuffer("")
    check bufB.loadFile(pathB).isOk
    e.addBuffer(bufB)

    e.seedOverlayCaches(e.activeBuffer.id)
    writeFile(pathB, "background changed")
    check bufB.loadFile(pathB).isOk

    check e.allOverlaysValid()

  test "reloading the buffer the overlays belong to drops them":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_overlay_scope_own.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)
    discard e.loadFile(path)

    e.seedOverlayCaches(e.activeBuffer.id)
    writeFile(path, "changed")
    check e.reloadCurrentFile().isOk

    check not e.anyOverlayValid()

suite "editor_reload - unchanged bytes are recognised after normalization":
  # The load normalizes line endings, so re-serializing the buffer does not
  # reproduce the file it came from. Comparing the two would report a change
  # for every external write, however harmless, and reload a CRLF file on
  # every `touch` — dropping its undo history each time.
  proc reloadIsSkippedFor(content: string, name: string) =
    let e = createTestEditor()
    let path = getTempDir() / name
    writeFile(path, content)
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer
    let versionBefore = buf.contentVersion

    sleep(50)
    writeFile(path, content)
    check buf.isExternallyModified()
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    # An untouched contentVersion is the proof: a reload always advances it.
    check buf.contentVersion == versionBefore
    check not buf.isExternallyModified()

  test "a CRLF file is not reloaded by a rewrite of the same bytes":
    reloadIsSkippedFor("a\r\nb\r\nc\r\n", "moe_test_reload_crlf.txt")

  test "a file without a trailing newline is not reloaded by the same bytes":
    reloadIsSkippedFor("a\nb\nc", "moe_test_reload_noeol.txt")

  test "a file with mixed line endings is not reloaded by the same bytes":
    reloadIsSkippedFor("a\r\nb\nc\r\n", "moe_test_reload_mixed.txt")

  test "a rewrite that does change the bytes still reloads":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_crlf_changed.txt"
    writeFile(path, "a\r\nb\r\n")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer

    sleep(50)
    writeFile(path, "a\r\nb\r\nc\r\n")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check buf.len == 3
    check buf.getLine(2) == "c"

suite "editor_reload - every position naming the buffer survives a shrink":
  test "nothing is left pointing past the new end":
    # A net over the individual cases: whatever position-keyed state the editor
    # grows, a reload to a shorter file must leave none of it out of range.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_shrink_all.txt"
    writeFile(path, "aaaa\nbbbb\ncccc\ndddd\neeee\nffff")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer

    e.cursor = BufferPosition(line: 5, column: 3)
    e.state.preferredColumn = 3
    e.activeWindow.viewport.topLine = 4
    e.state.matchingParenPos = some(BufferPosition(line: 5, column: 2))
    e.state.matchingParenOrigin = some(BufferPosition(line: 5, column: 3))
    e.state.input.search.startPos = BufferPosition(line: 5, column: 0)
    e.state.jumpList = initJumpList(
      @[
        JumpPosition(bufferId: buf.id, line: 5, column: 3),
        JumpPosition(bufferId: buf.id, line: 0, column: 0),
      ]
    )

    sleep(50)
    writeFile(path, "a")
    check e.reloadCurrentFile().isOk

    check buf.len == 1
    for window in e.windowManager.windows:
      if window.buffer == buf:
        check window.cursor.line < buf.len
        check window.cursor.column <= buf.getLine(window.cursor.line).len
        check window.preferredColumn <= buf.getLine(window.cursor.line).len
        check window.viewport.topLine < buf.len
    check e.state.matchingParenPos.isNone
    check e.state.matchingParenOrigin.isNone
    check e.state.input.search.startPos.line < buf.len
    if e.state.input.search.startView.isSome:
      check e.state.input.search.startView.get.topLine < buf.len
    for jump in e.state.jumpList.list:
      check jump.line < buf.len

  test "a search under way still goes back to where it began":
    # The cursor of an incsearch is at a match; Esc goes back to the start,
    # not to that match.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_search_start.txt"
    writeFile(path, "aaaa\nbbbb\ncccc\ndddd\neeee\nffff")
    defer:
      removeFile(path)
    discard e.loadFile(path)

    e.state.input.search.startPos = BufferPosition(line: 1, column: 2)
    e.state.input.search.startView = some((1, 0, 0))
    e.cursor = BufferPosition(line: 5, column: 0)

    sleep(50)
    writeFile(path, "a\nbb\nc\nd\ne\nf")
    check e.reloadCurrentFile().isOk

    check e.state.input.search.startPos == BufferPosition(line: 1, column: 1)
    check e.state.input.search.startView == some((1, 0, 0))

  test "a search start past the new end is brought into it":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_search_start_past.txt"
    writeFile(path, "aaaa\nbbbb\ncccc\ndddd\neeee\nffff")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer

    e.state.input.search.startPos = BufferPosition(line: 5, column: 2)
    e.state.input.search.startView = some((4, 1, 3))

    sleep(50)
    writeFile(path, "aa\nb")
    check e.reloadCurrentFile().isOk

    check buf.len == 2
    check e.state.input.search.startPos == BufferPosition(line: 1, column: 0)
    check e.state.input.search.startView == some((1, 0, 3))

suite "editor_reload - a failed load leaves no half-registered buffer":
  test "the buffer is unregistered again when the load fails":
    when defined(posix):
      if getuid() != 0:
        let e = createTestEditor()
        let path = getTempDir() / "moe_test_reload_unreadable.txt"
        writeFile(path, "secret")
        setFilePermissions(path, {})
        defer:
          setFilePermissions(path, {fpUserRead, fpUserWrite})
          removeFile(path)

        let countBefore = e.buffers.len
        check e.loadOrCreateBuffer(path).isErr
        check e.buffers.len == countBefore
        check e.findBufferByPath(path) < 0

suite "editor_window - opening a file in a split":
  test "the split buffer is registered and fully initialised":
    # The load moved out of the window manager and now goes through
    # `vsplitWithBuffer` with an already-registered buffer. That path exists to
    # show buffers the editor must NOT re-initialise, so this guards against
    # the delegation skipping the freshly loaded file's setup.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_split_registered.txt"
    writeFile(path, "a\nb\nc")
    defer:
      removeFile(path)

    let windowsBefore = e.windowManager.windows.len
    check e.vsplit(some(path)).isOk

    check e.windowManager.windows.len == windowsBefore + 1
    check e.findBufferByPath(path) >= 0
    let splitBuf = e.activeBuffer
    check splitBuf.fullPathString == path
    check splitBuf.len == 3
    check e.activeWindow.buffer == splitBuf
    # `initLoadedBuffer` ran: conflict scanning is part of it, and a file with
    # no markers must come back with none rather than an unscanned buffer.
    check splitBuf.conflictBlocks.len == 0

  test "a split on an unreadable file leaves no buffer behind":
    # The buffer is registered before the load now, so a failed load has to
    # unregister it again.
    when defined(posix):
      if getuid() != 0:
        let e = createTestEditor()
        let path = getTempDir() / "moe_test_split_unreadable.txt"
        writeFile(path, "secret")
        setFilePermissions(path, {})
        defer:
          setFilePermissions(path, {fpUserRead, fpUserWrite})
          removeFile(path)

        let countBefore = e.buffers.len
        let windowsBefore = e.windowManager.windows.len
        check e.vsplit(some(path)).isErr
        check e.buffers.len == countBefore
        check e.windowManager.windows.len == windowsBefore

suite "editor_reload - state a reload cannot be run under":
  test "owes the reload while a substitute preview is showing":
    # The preview mutates the buffer without a transaction, without touching
    # `changeSeq` and with the base mode showing, so none of the other edit
    # group tests catch it. Reloading under it would be written back on Esc.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_substitute.txt"
    writeFile(path, "foo\nfoo")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    e.startSubstitutePreview()
    e.updateSubstitutePreview("foo", "bar", "g".parseSubstituteFlags)
    check not e.activeBuffer.isModified

    sleep(50)
    writeFile(path, "changed on disk")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check e.activeBuffer.reloadDeferred
    check e.activeBuffer.getLine(0) == "bar"

    # Leaving the preview restores the pre-preview text, and only then is the
    # buffer safe to reload.
    e.cancelSubstitutePreview()
    e.state.timing.lastFileModCheck = getMonoTime()
    e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.getLine(0) == "changed on disk"

  test "drops a preview snapshot when the contents are replaced anyway":
    # `:e!` and a backup restore do not go through the poll sweep, so the
    # snapshot has to be dropped where the replacement lands.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_substitute_forced.txt"
    writeFile(path, "foo")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    e.startSubstitutePreview()

    sleep(50)
    writeFile(path, "changed on disk")
    check e.reloadCurrentFile().isOk

    check not e.state.ui.substitutePreview.isActive
    e.cancelSubstitutePreview()
    check e.activeBuffer.getLine(0) == "changed on disk"

  test "drops an operator waiting for its motion":
    # `d` anchors at the position it was typed on; the next motion would build
    # a range from that anchor into text the reload dropped.
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_pending_operator.txt"
    writeFile(path, "a\nb\nc\nd\ne")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    e.cursor = BufferPosition(line: 4, column: 0)
    e.state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: BufferPosition(line: 4, column: 0),
      )
    )

    sleep(50)
    writeFile(path, "a")
    check e.reloadCurrentFile().isOk

    check e.state.pendingInput.pendingOperator.isNone

  test "ends Visual in a background window on the reloaded buffer only":
    # Each window's selection is its own, so the reload ends the one naming
    # text that is gone and leaves the active window's alone.
    let e = createTestEditor()
    let
      pathA = getTempDir() / "moe_test_reload_bg_visual_a.txt"
      pathB = getTempDir() / "moe_test_reload_bg_visual_b.txt"
    writeFile(pathA, "one\ntwo\nthree\nfour")
    writeFile(pathB, "b")
    defer:
      removeFile(pathA)
      removeFile(pathB)
    discard e.loadFile(pathA)
    let bufA = e.activeBuffer
    check e.vsplit(some(pathB)).isOk
    check e.activeBuffer != bufA

    var backgroundWindow: EditorWindow
    for window in e.windowManager.windows:
      if window.buffer == bufA:
        backgroundWindow = window
    check not backgroundWindow.isNil
    backgroundWindow.mode = EditorMode.VisualLine
    backgroundWindow.visualAnchor = BufferPosition(line: 0, column: 0)
    backgroundWindow.cursor = BufferPosition(line: 3, column: 0)
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 0)
    )

    sleep(50)
    writeFile(pathA, "only")
    e.state.timing.lastFileModCheck = pastMonoTime(5000)
    e.maybeReloadExternallyModifiedFile()

    check bufA.getLine(0) == "only"
    check backgroundWindow.mode == EditorMode.Normal
    check not backgroundWindow.visualSelection.active
    check e.state.visualSelection.active

  test "clamps a jump list column onto a line that grew shorter":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_jump_column.txt"
    writeFile(path, "aaaaaaaa\nbbbb")
    defer:
      removeFile(path)
    discard e.loadFile(path)
    let buf = e.activeBuffer
    e.state.jumpList =
      initJumpList(@[JumpPosition(bufferId: buf.id, line: 0, column: 7)])

    sleep(50)
    writeFile(path, "a\nbbbb")
    check e.reloadCurrentFile().isOk

    check e.state.jumpList.list[0].line == 0
    check e.state.jumpList.list[0].column < buf.getLine(0).len

suite "editor_reload - a selection Insert or Replace waits on":
  proc reloadUnderSelection(
      path: string, start: EditorMode, keys: openArray[string], forced = false
  ): Editor =
    ## Select from `start`, with the mouse if `keys` do not, run `keys` and let
    ## another program change the file, which ends the selection.
    writeFile(path, "alpha beta\n")
    let config = newEditorConfig()
    config.clipboard.enable = false
    config.standard.mouse = true
    config.standard.forceInsertMode = forced
    config.tabLine.enable = false
    result = newEditor(config)
    doAssert result.loadFile(path).isOk
    result.state.showTabLine = false
    result.state.showLineNumbers = false
    result.state.showSidebar = false
    result.activeWindow.viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    doAssert result.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Visual, "Q", "<Nop>"
    ).len == 0
    doAssert result.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Visual, "d9", "<Nop>"
    ).len == 0
    result.setMode(start)
    if "v" notin keys:
      doAssert result.handlePointerInput(initPointerInput(0, 2))
      doAssert result.handlePointerInput(initPointerInput(0, 4, action = paDrag))
      doAssert result.handlePointerInput(initPointerInput(0, 4, action = paRelease))
    for key in keys:
      doAssert result.handleKeyCombo(parseKeyCombo(key).get)
    doAssert result.state.mode == EditorMode.Visual

    sleep(50)
    writeFile(path, "gamma delta\nnew\nlines\n")
    result.state.timing.lastFileModCheck = pastMonoTime(5000)
    result.maybeReloadExternallyModifiedFile()
    doAssert result.activeBuffer.getLine(0) == "gamma delta"
    doAssert result.state.mode == EditorMode.Normal

  test "the next key is typed in the mode resumed, not run in Normal mode":
    let path = getTempDir() / "moe_test_reload_selection_resume.txt"
    defer:
      removeFile(path)
    for forced in [false, true]:
      for (start, line) in [
        (EditorMode.Insert, "gammxa delta"), (EditorMode.Replace, "gammx delta")
      ]:
        # A count, a register, a built-in prefix and a key held for a mapping.
        for keys in [newSeq[string](), @["Q"], @["3"], @["\""], @["g"], @["d"]]:
          checkpoint $(forced, start, keys)
          let e = reloadUnderSelection(path, start, keys, forced)
          check e.handleKeyCombo(parseKeyCombo("x").get)
          check e.state.mode == start
          check not e.state.resumesInsert
          check e.activeBuffer.getLine(0) == line

  test "the next key is typed after a selection Ctrl-o started":
    let path = getTempDir() / "moe_test_reload_ctrl_o_resume.txt"
    defer:
      removeFile(path)
    let e = reloadUnderSelection(path, EditorMode.Insert, ["C-o", "v"])
    check e.handleKeyCombo(parseKeyCombo("x").get)
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(0) == "xgamma delta"

  test "the frame after the reload shows the mode the next key is typed in":
    let path = getTempDir() / "moe_test_reload_selection_label.txt"
    defer:
      removeFile(path)
    for (start, label) in [
      (EditorMode.Insert, "INSERT"), (EditorMode.Replace, "REPLACE")
    ]:
      checkpoint $start
      let e = reloadUnderSelection(path, start, [])
      e.tick()
      check e.state.mode == start
      check e.statusModeLabel == label
