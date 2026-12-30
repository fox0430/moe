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

## Tests for editor.nim

import
  std/[
    unittest, os, options, strutils, monotimes, times, tables, algorithm, math, sequtils
  ]
import pkg/results
import
  ../src/moepkg/[
    editor, buffer, config, config_loader, config_mode, highlight, window_manager,
    render_utils, lsp_service, lsp_integration, setting_options, editor_init,
    command_config, command_registry, logger, modes, types, viewer_mode, buffer_manager,
    editor_window_state,
  ]
from ../src/moepkg/config_dir import moeConfigDirs
from ../src/moepkg/config_sources import configDir
import ../src/moepkg/path_key
import ../src/moepkg/filer
from ../src/moepkg/vscode_theme {.all.} import VsCodeFlavor, vsCodeSettingsFilePath
import config_test_helper
import visual_test_helper
import
  ../src/moepkg/command_handlers/[
    command_mode_handler, editor_ops, file_ops, handler_result, result_processor,
    window_ops,
  ]
import ../src/moepkg/command_line/[parser, substitute_parser]

proc createTestEditor(): Editor =
  ## Create a minimal editor for testing
  let config = newEditorConfig()
  let vr = newValidationResult()
  result = newEditor(config, vr)

proc keepStartBuffer(e: Editor) =
  ## Give the start buffer saved text, so `:e` keeps it instead of reusing it
  ## as Vim reuses an empty `[No Name]` buffer.
  discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "start")
  e.activeBuffer.markSaved

proc windowBufferIndex(e: Editor): int =
  ## Where the active window's buffer is in the buffer list.
  e.listedBuffers.find(e.tabBuffer(e.activeWindow))

suite "Editor - git cache refresh gating":
  ## The tick must not run a git lookup for a readout the user turned off:
  ## a diff spawns a subprocess and a branch lookup blocks on `git rev-parse`.
  proc editorOnFile(): Editor =
    result = createTestEditor()
    result.activeBuffer.takeName(getTempDir() / "moe_no_repo" / "a.txt")
    result.showStatusLine = true

  test "branch is not refreshed when no readout shows it":
    let e = editorOnFile()
    e.showGitDiff = true # gutter only: needs the diff, not the branch
    e.config.statusLine.gitBranchName = false
    e.config.statusLine.setupText = ""

    e.tick()

    check e.state.git.branchEntries.len == 0
    check e.state.git.diffEntries.len == 1

  test "branch is refreshed when the status line shows it":
    let e = editorOnFile()
    e.config.statusLine.gitBranchName = true
    e.config.statusLine.setupText = ""

    e.tick()

    check e.state.git.branchEntries.len == 1

  test "a setupText placeholder is enough to refresh":
    let e = editorOnFile()
    e.showGitDiff = false
    e.config.statusLine.gitBranchName = false
    e.config.statusLine.gitChangedLines = false
    e.config.statusLine.setupText = "{filename} {gitBranch}"

    e.tick()

    check e.state.git.branchEntries.len == 1
    check e.state.git.diffEntries.len == 0

  test "no git lookup at all when every readout is off":
    let e = editorOnFile()
    e.showGitDiff = false
    e.config.statusLine.gitBranchName = false
    e.config.statusLine.gitChangedLines = false
    e.config.statusLine.setupText = ""

    e.tick()

    check e.state.git.branchEntries.len == 0
    check e.state.git.diffEntries.len == 0

suite "Editor - findBufferByPath":
  test "Find buffer by absolute path":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_find_buffer.txt"

    # Create a test file
    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    # Load the file
    let result = e.editFile(testFile)
    check result.isOk

    # Find the buffer by path
    let index = e.findBufferByPath(testFile)
    check index >= 0
    check e.buffers[index].fullPath.isSome
    check $e.buffers[index].fullPath.get == testFile

  test "Return -1 when buffer not found":
    let e = createTestEditor()
    let index = e.findBufferByPath("/nonexistent/path/file.txt")
    check index == -1

  test "Find buffer by alias spelling":
    # Lookup is by file, not raw spelling.
    let e = createTestEditor()
    let name = "moe_test_find_buffer_alias.txt"
    let testFile = getTempDir() / name
    # Built by hand rather than with `/`, which collapses `.` as it joins.
    let alias = getTempDir() & "." & $DirSep & name

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    let result = e.editFile(testFile)
    check result.isOk

    check e.findBufferByPath(alias) >= 0
    check e.findBufferByPath(testFile) >= 0

suite "Editor - currentBufferIndex":
  test "Returns index of active buffer":
    let e = createTestEditor()

    # Initial buffer should be at index 0
    let index = e.currentBufferIndex()
    check index == 0

  test "Returns correct index after adding buffers":
    let e = createTestEditor()
    let testFile1 = getTempDir() / "moe_test_index1.txt"
    let testFile2 = getTempDir() / "moe_test_index2.txt"

    writeFile(testFile1, "content1")
    writeFile(testFile2, "content2")
    defer:
      removeFile(testFile1)
      removeFile(testFile2)

    discard e.editFile(testFile1)
    discard e.editFile(testFile2)

    # After editFile, we should be at the last buffer
    let index = e.currentBufferIndex()
    check index == e.buffers.len - 1

suite "Editor - switchToBufferByIndex":
  test "Switch to valid buffer index":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_switch.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)

    # Switch to first buffer (index 0)
    e.switchToBufferByIndex(0)
    check e.currentBufferIndex() == 0

    # Switch to second buffer (index 1)
    e.switchToBufferByIndex(1)
    check e.currentBufferIndex() == 1

  test "Ignore invalid buffer index (negative)":
    let e = createTestEditor()
    let originalIndex = e.currentBufferIndex()

    e.switchToBufferByIndex(-1)
    check e.currentBufferIndex() == originalIndex

  test "Ignore invalid buffer index (out of bounds)":
    let e = createTestEditor()
    let originalIndex = e.currentBufferIndex()

    e.switchToBufferByIndex(999)
    check e.currentBufferIndex() == originalIndex

  test "Switching to the buffer the window is already on keeps its position":
    let e = createTestEditor()
    let buf = newTextBuffer("one\ntwo\nthree\n")
    e.addBuffer(buf)
    require e.tryActivateBuffer(buf.id).isOk
    e.activeWindow.cursor = BufferPosition(line: 2, column: 1)
    e.activeWindow.viewport.resetViewportTop(1)

    e.switchToBufferByIndex(e.bufferIndexById(buf.id))

    check e.activeWindow.tabBufferId == buf.id
    check e.activeWindow.cursor == BufferPosition(line: 2, column: 1)
    check e.activeWindow.viewport.topLine == 1

suite "Editor - switchToNextBuffer and switchToPrevBuffer":
  test "Switch to next buffer":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_next.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    e.switchToBufferByIndex(0)

    e.switchToNextBuffer()
    check e.currentBufferIndex() == 1

  test "Switch to next buffer wraps around":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_wrap.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    e.switchToBufferByIndex(1) # Last buffer

    e.switchToNextBuffer()
    check e.currentBufferIndex() == 0 # Wraps to first

  test "Switch to prev buffer":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_prev.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    e.switchToBufferByIndex(1)

    e.switchToPrevBuffer()
    check e.currentBufferIndex() == 0

  test "Switch to prev buffer wraps around":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_prev_wrap.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    e.switchToBufferByIndex(0) # First buffer

    e.switchToPrevBuffer()
    check e.currentBufferIndex() == 1 # Wraps to last

  test "No switch and no message when only one buffer, as Vim":
    let e = createTestEditor()
    let tab = e.activeWindow.tabBufferId

    e.switchToNextBuffer()
    check e.state.statusMessage == ""
    e.switchToPrevBuffer()
    check e.state.statusMessage == ""
    check e.activeWindow.tabBufferId == tab

suite "Editor - switchToFirstBuffer and switchToLastBuffer":
  test "Switch to first buffer":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile1 = getTempDir() / "moe_test_first1.txt"
    let testFile2 = getTempDir() / "moe_test_first2.txt"

    writeFile(testFile1, "content1")
    writeFile(testFile2, "content2")
    defer:
      removeFile(testFile1)
      removeFile(testFile2)

    discard e.editFile(testFile1)
    discard e.editFile(testFile2)

    # Now at last buffer
    check e.currentBufferIndex() == 2

    e.switchToFirstBuffer()
    check e.currentBufferIndex() == 0

  test "Switch to last buffer":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile1 = getTempDir() / "moe_test_last1.txt"
    let testFile2 = getTempDir() / "moe_test_last2.txt"

    writeFile(testFile1, "content1")
    writeFile(testFile2, "content2")
    defer:
      removeFile(testFile1)
      removeFile(testFile2)

    discard e.editFile(testFile1)
    discard e.editFile(testFile2)

    e.switchToBufferByIndex(0)
    check e.currentBufferIndex() == 0

    e.switchToLastBuffer()
    check e.currentBufferIndex() == 2

  test ":bfirst on the first buffer stays silently, as Vim":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_already_first.txt"

    writeFile(testFile, "content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    e.switchToBufferByIndex(0)

    let tab = e.activeWindow.tabBufferId
    e.switchToFirstBuffer()
    check e.state.statusMessage == ""
    check e.activeWindow.tabBufferId == tab

  test ":blast on the last buffer stays silently, as Vim":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_already_last.txt"

    writeFile(testFile, "content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    # Now at last buffer (index 1)

    let tab = e.activeWindow.tabBufferId
    e.switchToLastBuffer()
    check e.state.statusMessage == ""
    check e.activeWindow.tabBufferId == tab

suite "Editor - switchToBuffer":
  test "Switch to buffer by number":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_switch_num.txt"

    writeFile(testFile, "content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    let targetNumber = $e.buffers[1].id.int
    e.switchToBufferByIndex(0)

    # Buffer numbers are stable BufferIds, not positions in the list
    let result = e.switchToBuffer(targetNumber)
    check result == true
    check e.currentBufferIndex() == 1

  test "Buffer numbers from getBufferInfos are the ones :b takes":
    # The seam the buffer manager and `:b` share: the number shown in `:ls`
    # must be the number `:b` resolves. Read the numbers from the production
    # producer (`getBufferInfos`) instead of restating the implementation's
    # value, so a number that turned back into a list position fails here.
    let e = createTestEditor()
    let files = @[
      getTempDir() / "moe_test_number_a.txt",
      getTempDir() / "moe_test_number_b.txt",
      getTempDir() / "moe_test_number_c.txt",
    ]
    defer:
      for f in files:
        if fileExists(f):
          removeFile(f)

    for f in files:
      writeFile(f, "content")
      discard e.editFile(f)

    let infos = e.getBufferInfos(e.commandTab().id)
    check infos.len == e.buffers.len

    for i, info in infos:
      # Leave the target first, so a switch that silently does nothing — or
      # lands on the wrong buffer — cannot pass.
      let other = (i + 1) mod infos.len
      e.switchToBufferByIndex(other)
      check e.currentBufferIndex() == other
      check e.switchToBuffer($info.number)
      check e.currentBufferIndex() == i

  test "Deleting a buffer leaves the other buffer numbers alone":
    let e = createTestEditor()
    e.keepStartBuffer()
    let files = @[
      getTempDir() / "moe_test_renumber_a.txt", getTempDir() / "moe_test_renumber_b.txt"
    ]
    defer:
      for f in files:
        if fileExists(f):
          removeFile(f)

    for f in files:
      writeFile(f, "content")
      discard e.editFile(f)

    let infos = e.getBufferInfos(e.commandTab().id)
    let doomed = infos[1]
    let survivor = infos[2]
    check e.deleteBufferById(e.buffers[1].id).isOk

    # The deleted number is gone...
    check e.switchToBuffer($doomed.number) == false
    check e.state.statusMessage == "E86: Buffer " & $doomed.number & " does not exist"
    # ...and the survivors keep theirs, so `:b <number>` still lands on the
    # same file. A renumbering would silently open the other one.
    check e.switchToBuffer($survivor.number)
    check e.activeBuffer().bufferName == survivor.filePath

  proc openNew(e: Editor): BufferId =
    check e.enew().isOk
    e.activeWindow.tabBufferId

  test ":b # goes back and forth between two buffers":
    let e = createTestEditor()
    let a = e.activeWindow.tabBufferId
    let b = e.openNew()

    check e.switchToBuffer("#")
    check e.activeWindow.tabBufferId == a
    check e.switchToBuffer($a.int)
    check e.switchToBuffer("#")
    check e.activeWindow.tabBufferId == b

  test ":b # without an alternate buffer is refused":
    let e = createTestEditor()
    check not e.switchToBuffer("#")
    check e.state.statusMessage == "E23: No alternate file"

  test ":b # is refused once the alternate buffer is deleted":
    let e = createTestEditor()
    let b = e.openNew()
    check e.deleteBufferByArg("#").isOk
    check not e.switchToBuffer("#")
    check e.activeWindow.tabBufferId == b

  test ":bd # from the FileTree sidebar deletes the served window's alternate":
    let e = createTestEditor()
    let a = e.activeWindow.tabBufferId
    let b = e.openNew()
    e.toggleFileTree(none(string), e.activeBuffer())
    e.windowManager.activateWindow(0)
    e.syncActiveWindow()
    check e.activeWindow.isSidebar
    check e.deleteBufferByArg("#").isOk
    check e.bufferById(a).isNone
    check e.bufferById(b).isSome
    check e.deleteBufferByArg("#").error == "E23: No alternate file"

  test "Deleting the current buffer leaves no deleted alternate":
    let e = createTestEditor()
    let a = e.activeWindow.tabBufferId
    discard e.openNew()
    let c = e.openNew()
    check e.deleteCurrentBuffer().isOk
    check e.activeWindow.tabBufferId != c
    check e.activeWindow.alternateBufferId != c
    discard e.deleteCurrentBuffer()
    check e.activeWindow.tabBufferId == a
    check not e.switchToBuffer("#")

  test "The alternate buffer is the window's own":
    let e = createTestEditor()
    let a = e.activeWindow.tabBufferId
    let b = e.openNew()
    # A split of the same buffer takes the alternate over.
    check e.vsplit().isOk
    check e.activeWindow.alternateBufferId == a
    let c = e.openNew()
    check e.activeWindow.alternateBufferId == b
    for win in e.windowManager.windows:
      if win != e.activeWindow:
        check win.alternateBufferId == a
    # A split onto another file has the tab it was split from.
    check e.vsplit(some(getTempDir() / "moe_test_alternate.txt")).isOk
    check e.activeWindow.alternateBufferId == c

  test "A split onto a file makes it the alternate of the window split":
    for vertical in [true, false]:
      let e = createTestEditor()
      let origin = e.activeWindow
      let a = origin.tabBufferId
      let file = some(getTempDir() / "moe_test_alternate.txt")
      check (if vertical: e.vsplit(file) else: e.hsplit(file)).isOk
      check origin.alternateBufferId == e.activeWindow.tabBufferId
      check e.activeWindow.alternateBufferId == a

  test "A split of the same buffer or onto an empty one keeps the alternate":
    let e = createTestEditor()
    let a = e.activeWindow.tabBufferId
    discard e.openNew()
    let origin = e.activeWindow
    check e.vsplit().isOk
    check origin.alternateBufferId == a
    check e.new().isOk
    check origin.alternateBufferId == a

  test "A refused :b beeps, ending the mapping that ran it":
    let e = createTestEditor()
    let beeps = e.state.beepCount
    check e.processWindowResult(
      HandlerResult(kind: hrBuffer, bufferArg: "#"), e.activeBuffer
    )
    check e.state.beepCount == beeps + 1

  test "Switch to buffer by filename":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_switch_name.txt"

    writeFile(testFile, "content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    e.switchToBufferByIndex(0)

    let result = e.switchToBuffer("moe_test_switch_name.txt")
    check result == true
    check e.currentBufferIndex() == 1

  test "Switch to buffer by partial path":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_switch_partial.txt"

    writeFile(testFile, "content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    e.switchToBufferByIndex(0)

    let result = e.switchToBuffer("moe_test_switch_partial")
    check result == true
    check e.currentBufferIndex() == 1

  test "Error when buffer number does not exist":
    let e = createTestEditor()

    let unknownNumber = $(e.buffers[0].id.int + 1000)

    let result = e.switchToBuffer(unknownNumber)
    check result == false
    check e.state.statusMessage == "E86: Buffer " & unknownNumber & " does not exist"

  test "Error when buffer name not found":
    let e = createTestEditor()

    let result = e.switchToBuffer("nonexistent_file.txt")
    check result == false
    check e.state.statusMessage == "E94: No matching buffer for nonexistent_file.txt"

suite "Editor - going to another buffer is a jump, as Vim's setpcmark":
  template lastJump(e: Editor): JumpPosition =
    e.state.jumpList.list[^1]

  template filesOnDisk(prefix: string, body: untyped) =
    let a {.inject.} = getTempDir() / (prefix & "_a.txt")
    let b {.inject.} = getTempDir() / (prefix & "_b.txt")
    writeFile(a, "a0\na1\na2\n")
    writeFile(b, "b0\nb1\n")
    try:
      body
    finally:
      removeFile(a)
      removeFile(b)

  test ":e records where the window left":
    filesOnDisk("moe_jump_e"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 1)
      check e.editFile(b).isOk
      # After the jump into a, which took the place of the empty [No Name]
      check e.state.jumpList.list.len == 2
      check e.lastJump.bufferId == aId
      check e.lastJump.line == 2
      check e.lastJump.column == 1

  test ":e of the file shown records nothing":
    filesOnDisk("moe_jump_same"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let count = e.state.jumpList.list.len
      check e.editFile(a).isOk
      check e.state.jumpList.list.len == count

  test ":e that fails records nothing":
    filesOnDisk("moe_jump_fail"):
      let bad = getTempDir() / "moe_jump_fail_unreadable.txt"
      writeFile(bad, "x\n")
      setFilePermissions(bad, {fpUserWrite})
      defer:
        setFilePermissions(bad, {fpUserRead, fpUserWrite})
        removeFile(bad)
      var readable = true
      try:
        discard readFile(bad)
      except CatchableError:
        readable = false
      if readable:
        # Running as root: there is no way to fail the load here.
        skip()
      else:
        let e = createTestEditor()
        check e.editFile(a).isOk
        e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
        let jumps = e.state.jumpList
        check e.editFile(bad).isErr
        check e.state.jumpList == jumps

  test ":e onto an empty [No Name] is a jump into the file, as Vim reuses it":
    filesOnDisk("moe_jump_noname"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.state.jumpList.list == @[JumpPosition(bufferId: aId)]
      # As gx or a link to the file from the same place.
      let e2 = createTestEditor()
      check e2.jumpTo(
        JumpSubject(isBuffer: false, path: a), none(TargetPosition), vpInPlace
      ).isOk
      check e2.state.jumpList.list.len == 1
      check e2.state.jumpList.list[0].bufferId == e2.activeWindow.tabBufferId

  test "a jump moved off a replaced [No Name] keeps one per line":
    filesOnDisk("moe_jump_noname_dup"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.enew().isOk
      let noName = e.activeWindow.tabBufferId
      e.state.jumpList =
        initJumpList(@[JumpPosition(bufferId: aId), JumpPosition(bufferId: noName)])
      check e.editFile(a).isOk
      check e.state.jumpList.list == @[JumpPosition(bufferId: aId)]

  test ":b and :bnext record, :b of the buffer shown does not":
    filesOnDisk("moe_jump_b"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.editFile(b).isOk
      let bId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
      check e.switchToBuffer($aId.int)
      check e.lastJump.bufferId == bId
      check e.lastJump.line == 1
      let count = e.state.jumpList.list.len
      check e.switchToBuffer($aId.int)
      check e.state.jumpList.list.len == count
      e.switchToNextBuffer()
      check e.activeWindow.tabBufferId == bId
      check e.lastJump.bufferId == aId
      # It replaces the jump from line 0 of a taken by :e
      check e.state.jumpList.list.len == count

  test ":e of the file shown is a jump too, as Vim's do_exedit":
    filesOnDisk("moe_jump_e_same"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 1)
      check e.editFile(a).isOk
      check e.activeWindow.tabBufferId == aId
      check e.lastJump == JumpPosition(bufferId: aId, line: 2, column: 1)

  test "a buffer chosen in the buffer list is a jump from the buffer it covered":
    filesOnDisk("moe_jump_ls"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.editFile(b).isOk
      let bId = e.activeWindow.tabBufferId
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
      discard e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      )
      let r = HandlerResult(kind: hrBufferManagerSelectBuffer, selectBufferId: aId)
      discard e.processResult(r, e.activeBuffer())
      check e.activeWindow.tabBufferId == aId
      check e.lastJump.bufferId == bId

  test ":b from under a viewer is a jump from the file it covers":
    filesOnDisk("moe_jump_b_viewer"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.editFile(b).isOk
      let bId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(bId))
      discard e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      )
      e.activeWindow.cursor = BufferPosition(line: 0, column: 0)
      check e.switchToBuffer($aId.int)
      check e.activeWindow.tabBufferId == aId
      check e.lastJump == JumpPosition(bufferId: bId, line: 1, column: 0)

  test "a buffer deleted under a listing takes no jump back to it":
    filesOnDisk("moe_jump_listing_deleted"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.editFile(b).isOk
      let bId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(bId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      let listing = e.activeWindow.shownBufferId
      e.addToJumpList(e.state.jumpHere)
      check e.closeBuffer(bId).isOk
      require e.activeWindow.viewerEntry.isSome
      check e.activeWindow.tabBufferId == aId
      e.closeLiveViewer()
      check not e.state.jumpList.list.anyIt(it.bufferId in [bId, listing])

  test ":e from a split viewer leaves a jump to where the split stood":
    filesOnDisk("moe_jump_split_viewer_e"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpVSplit,
      ).isOk
      let viewer = e.activeWindow
      check viewer.viewerEntry.get.placement == vpVSplit
      check e.editFile(b).isOk
      check e.activeWindow == viewer
      check viewer.viewerEntry.isNone
      check e.lastJump == JumpPosition(bufferId: aId, line: 2)

  test "opening a viewer in place is a jump, as `:e` of another buffer":
    filesOnDisk("moe_jump_viewer_opened"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 1)
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      check e.lastJump == JumpPosition(bufferId: aId, line: 2, column: 1)

  test "leaving a viewer's listing forgets the jumps into it, as Vim's on a wiped buffer":
    filesOnDisk("moe_jump_listing"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
      e.addToJumpList(e.state.jumpHere)
      e.activeWindow.cursor = BufferPosition(line: 1, column: 1)
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      let listing = e.activeWindow.buffer.id
      let before = e.state.jumpList.list
      check before[^1] == JumpPosition(bufferId: aId, line: 1, column: 1)
      # A jump within the listing, as `G` there makes.
      e.addToJumpList(e.state.jumpHere)
      check e.lastJump.bufferId == listing
      e.closeLiveViewer()
      check e.state.jumpList.list == before

  test "a listing built anew keeps the jumps into it, as Vim's buffer through a rewrite":
    filesOnDisk("moe_jump_listing_rebuilt"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      let listing = e.activeWindow.buffer.id
      e.addToJumpList(e.state.jumpHere)
      check e.lastJump.bufferId == listing
      # A buffer more, so the listing is built again.
      discard e.addEmptyBuffer()
      e.syncBufferListings()
      check e.activeWindow.buffer.id == listing
      check e.activeWindow.shownBufferId == listing
      check e.lastJump.bufferId == listing
      e.closeLiveViewer()
      check e.lastJump == JumpPosition(bufferId: aId, line: 2)

  test "a listing redrawn without a sync stays the one Ctrl-o walks in":
    # As the LogViewer's refresh and the Debug view's frame redraw it.
    filesOnDisk("moe_jump_listing_redrawn"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      # Rows enough for the jump to be on one.
      discard e.addEmptyBuffer()
      discard e.addEmptyBuffer()
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      let listing = e.activeWindow.shownBufferId
      e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
      e.addToJumpList(e.state.jumpHere)
      let view = e.activeWindow.buffer
      check view.len == 3
      e.activeWindow.redrawListing(newListingBuffer(view[0] & "\n" & view[1] & "\nz"))
      e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
      check e.state.jumpList.walkBack(e.state.jumpHere) == jwMoved
      # The same listing: Ctrl-o moves the cursor in it.
      check e.state.jumpList.walked.bufferId == e.activeWindow.shownBufferId
      check e.state.jumpList.walked.line == 1
      check e.activeWindow.shownBufferId == listing

  test "another listing in the viewer forgets the jumps into the old one":
    # As the backup manager opening a diff in its place.
    filesOnDisk("moe_jump_listing_switched"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      let listing = e.activeWindow.shownBufferId
      e.addToJumpList(e.state.jumpHere)
      let diff = newTextBuffer("diff")
      e.activeWindow.switchListing(diff)
      check e.activeWindow.shownBufferId == diff.id
      check not e.state.jumpList.list.anyIt(it.bufferId == listing)
      check e.lastJump == JumpPosition(bufferId: aId, line: 2)

  test "a viewer opened again over itself is another listing":
    # As CallHierarchy going from incoming to outgoing calls.
    filesOnDisk("moe_jump_listing_reentered"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      let listing = e.activeWindow.shownBufferId
      e.addToJumpList(e.state.jumpHere)
      check e.lastJump.bufferId == listing
      let again = bmState.createBufferManagerTextBuffer()
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        again,
        vpInPlace,
      ).isOk
      check e.activeWindow.shownBufferId == again.id
      check not e.state.jumpList.list.anyIt(it.bufferId == listing)
      check e.lastJump == JumpPosition(bufferId: aId, line: 2)

  test "a viewer split keeps the jumps into its listing, as Vim's win_init":
    filesOnDisk("moe_jump_listing_split"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      let origin = e.activeWindow
      let listing = origin.shownBufferId
      origin.redrawListing(bmState.createBufferManagerTextBuffer())
      check origin.buffer.id == listing
      origin.cursor = BufferPosition(line: 1, column: 0)
      e.addToJumpList(e.state.jumpHere)
      check e.splitViewer(vpHSplit).isOk
      let copy = e.activeWindow
      check copy != origin
      # The copy's listing is its own, and so are its jumps into it.
      let copied = copy.shownBufferId
      check copied == copy.buffer.id
      check copied != listing
      check copy.jumps.len == origin.jumps.len
      check not copy.jumps.list.anyIt(it.bufferId == listing)
      check origin.jumps.list[^1].bufferId == listing
      check e.lastJump == JumpPosition(bufferId: copied, line: 1)

  test ":vsplit file from a viewer leaves its listing to the window split":
    filesOnDisk("moe_jump_listing_split_file"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      let origin = e.activeWindow
      let listing = origin.shownBufferId
      e.addToJumpList(e.state.jumpHere)
      check e.vsplit(some(b)).isOk
      check e.activeWindow != origin
      check origin.jumps.list[^1].bufferId == listing
      check not e.activeWindow.jumps.list.anyIt(it.bufferId == listing)
      # Where the window split stood, in the place its listing covered.
      check e.lastJump == JumpPosition(bufferId: aId, line: 2)

  test "the Filer in another directory is another listing":
    filesOnDisk("moe_jump_filer_dir"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
      let filer = newFilerState(getTempDir())
      check e.enterViewerMode(
        EditorMode.Filer,
        ModeState(kind: mskFiler, filer: filer),
        filer.createFilerTextBuffer(false),
        vpInPlace,
      ).isOk
      let listing = e.activeWindow.shownBufferId
      e.addToJumpList(e.state.jumpHere)
      # The same directory again (hidden files shown, say) is a redraw.
      filer.needsBufferRefresh = true
      e.refreshFilerBuffer(e.activeWindow)
      check e.activeWindow.shownBufferId == listing
      check e.lastJump.bufferId == listing
      filer.currentPath = getTempDir().parentDir
      filer.needsBufferRefresh = true
      e.refreshFilerBuffer(e.activeWindow)
      check e.activeWindow.shownBufferId != listing
      check e.lastJump == JumpPosition(bufferId: aId, line: 2)

  test ":jumps names a jump in the listing by its viewer":
    filesOnDisk("moe_jump_listing_name"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      e.addToJumpList(e.state.jumpHere)
      discard e.processResult(HandlerResult(kind: hrJumpList), e.activeBuffer())
      check e.state.ui.tempMessages.anyIt(it.endsWith("[BufferManager]"))
      check not e.state.ui.tempMessages.anyIt(it.endsWith("[Invalid]"))

  test "Ctrl-o in a viewer's listing goes back first to where it opened":
    filesOnDisk("moe_jump_listing_walk"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.editFile(b).isOk
      let bId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(bId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      proc ctrlO(e: Editor): bool =
        # As the Normal handler takes it.
        if e.state.jumpList.walkBack(e.state.jumpHere) != jwMoved:
          return false
        let walked = e.state.jumpList.walked
        e.processWindowResult(
          HandlerResult(
            kind: hrJumpToBuffer,
            jumpBufferId: walked.bufferId,
            jumpLine: walked.line,
            jumpColumn: walked.column,
          ),
          e.activeBuffer,
        )

      check e.ctrlO()
      check e.activeWindow.viewerEntry.isNone
      check e.activeWindow.tabBufferId == bId
      check e.activeWindow.cursor == BufferPosition(line: 1, column: 0)
      check e.ctrlO()
      check e.activeWindow.tabBufferId == aId
      check e.state.jumpList.walkForward() == jwMoved
      check e.state.jumpList.walked == JumpPosition(bufferId: bId, line: 1)

  test ":vsplit file and :new are a jump in the new window, as Vim's do_exedit":
    filesOnDisk("moe_jump_split_file"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 1)
      let origin = e.activeWindow
      let originJumps = origin.jumps
      check e.vsplit(some(b)).isOk
      check e.activeWindow != origin
      check e.lastJump == JumpPosition(bufferId: aId, line: 2, column: 1)
      # Not the window split's.
      check origin.jumps == originJumps
      let bId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
      check e.new().isOk
      check e.lastJump == JumpPosition(bufferId: bId, line: 1)

  test "a listing's jumps stay while another window has the focus":
    # Only the window showing the listing reaches it, and it still does.
    filesOnDisk("moe_jump_listing_focus"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.vsplit().isOk
      let viewerWin = e.activeWindow
      let bmState = newBufferManagerState()
      bmState.updateEntries(e.getBufferInfos(aId))
      check e.enterViewerMode(
        EditorMode.BufferManager,
        ModeState(kind: mskBufferManager, bufferManager: bmState),
        bmState.createBufferManagerTextBuffer(),
        vpInPlace,
      ).isOk
      e.addToJumpList(e.state.jumpHere)
      let jumps = e.state.jumpList.list
      check jumps[^1].bufferId == e.activeWindow.buffer.id
      let other = e.windowManager.windows.find(viewerWin) xor 1
      e.focusWindow(other)
      # Not the other window's to walk.
      check jumps[^1] notin e.state.jumpList.list
      e.focusWindow(e.windowManager.windows.find(viewerWin))
      check e.state.jumpList.list == jumps

  test "a Ctrl-o that cannot show the buffer leaves the walk where it stepped":
    filesOnDisk("moe_jump_walk_back"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      let walked = initJumpList(
        @[JumpPosition(bufferId: aId, line: 2), JumpPosition(bufferId: aId)], 0
      )
      e.state.jumpList = walked
      check e.processWindowResult(
        HandlerResult(kind: hrJumpToBuffer, jumpBufferId: BufferId(99999)),
        e.activeBuffer,
      )
      # As Vim's movemark when getfile fails: the next Ctrl-o goes on from it.
      check e.state.jumpList == walked
      check e.state.statusMessage == "Buffer no longer available"

  test "a bookmark in the buffer shown is a jump too":
    filesOnDisk("moe_jump_bookmark"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
      let count = e.state.jumpList.list.len
      let r = HandlerResult(
        kind: hrBookmarkManagerJump, bookmarkJumpBufferId: aId, bookmarkJumpLine: 0
      )
      discard e.processResult(r, e.activeBuffer())
      check e.activeWindow.cursor.line == 0
      check e.state.jumpList.list.len == count + 1
      check e.lastJump.bufferId == aId
      check e.lastJump.line == 2

  test "going back and forth keeps one jump per line":
    filesOnDisk("moe_jump_toggle"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.editFile(b).isOk
      let bId = e.activeWindow.tabBufferId
      for _ in 0 ..< 5:
        check e.switchToBuffer($aId.int)
        check e.switchToBuffer($bId.int)
      check e.state.jumpList.list.len == 2
      check e.lastJump.bufferId == aId

  test ":enew is a jump":
    filesOnDisk("moe_jump_enew"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
      discard e.processResult(HandlerResult(kind: hrEnew), e.activeBuffer())
      check e.activeWindow.tabBufferId != aId
      check e.lastJump.bufferId == aId
      check e.lastJump.line == 1

  test "a deleted buffer takes its jumps with it":
    filesOnDisk("moe_jump_bd"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.editFile(b).isOk
      let bId = e.activeWindow.tabBufferId
      check e.enew().isOk
      e.state.jumpList = initJumpList(
        @[
          JumpPosition(bufferId: aId),
          JumpPosition(bufferId: bId),
          JumpPosition(bufferId: aId, line: 1),
          JumpPosition(bufferId: bId, line: 1),
        ],
        2,
      )
      check e.deleteBufferByArg($bId.int).isOk
      check e.state.jumpList.list.len == 2
      for jump in e.state.jumpList.list:
        check jump.bufferId == aId
      # Still on the jump it was on.
      check e.state.jumpList.index == 1

  test "deleting the buffer of the jump being walked ends the walk":
    filesOnDisk("moe_jump_bd_current"):
      let e = createTestEditor()
      check e.editFile(a).isOk
      let aId = e.activeWindow.tabBufferId
      check e.editFile(b).isOk
      let bId = e.activeWindow.tabBufferId
      check e.enew().isOk
      e.state.jumpList = initJumpList(
        @[
          JumpPosition(bufferId: aId),
          JumpPosition(bufferId: bId),
          JumpPosition(bufferId: aId, line: 1),
          JumpPosition(bufferId: aId, line: 2),
        ],
        1,
      )
      check e.deleteBufferByArg($bId.int).isOk
      check e.state.jumpList.list.len == 3
      # Any index would skip a neighbour with Ctrl-o or Ctrl-i.
      check e.state.jumpList.index == -1

suite "Editor - isBufferShared":
  test "Buffer not shared when in single window":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    # Initially, buffer is only in one window
    check e.isBufferShared(buffer) == false

  test "Buffer shared when in multiple windows":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    # Add a second window with the same buffer
    e.windowManager.windows.add(
      EditorWindow(
        viewBuffer: buffer,
        tabBufferId: buffer.id,
        viewport: e.viewport,
        cursor: BufferPosition(line: 0, column: 0),
      )
    )

    check e.isBufferShared(buffer) == true

suite "Editor - editFile":
  test "Edit existing file":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_edit_existing.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    let result = e.editFile(testFile)
    check result.isOk
    check e.buffers.len == 1
    check e.activeBuffer().fullPath.isSome
    check $e.activeBuffer().fullPath.get == testFile

  test "Edit new file (file does not exist)":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_edit_new.txt"

    # Ensure file does not exist
    if fileExists(testFile):
      removeFile(testFile)

    let result = e.editFile(testFile)
    check result.isOk
    check e.buffers.len == 1
    check e.activeBuffer().fullPath.isSome
    check $e.activeBuffer().fullPath.get == testFile

  test "Edit new file detects language from extension":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_new_lang.nim"

    if fileExists(testFile):
      removeFile(testFile)

    let result = e.editFile(testFile)
    check result.isOk
    check e.activeBuffer().language == SourceLanguage.langNim

  test "Edit new file detects language for various extensions":
    let e = createTestEditor()

    let cases = [
      (getTempDir() / "moe_test_new.py", SourceLanguage.langPython),
      (getTempDir() / "moe_test_new.rs", SourceLanguage.langRust),
      (getTempDir() / "moe_test_new.js", SourceLanguage.langJavaScript),
      (getTempDir() / "moe_test_new.ts", SourceLanguage.langTypeScript),
      (getTempDir() / "moe_test_new.c", SourceLanguage.langC),
      (getTempDir() / "moe_test_new.cpp", SourceLanguage.langCpp),
      (getTempDir() / "moe_test_new.md", SourceLanguage.langMarkdown),
      (getTempDir() / "moe_test_new.sh", SourceLanguage.langBash),
    ]

    for (path, expectedLang) in cases:
      if fileExists(path):
        removeFile(path)
      let r = e.editFile(path)
      check r.isOk
      check e.activeBuffer().language == expectedLang

  test "Edit new file with unknown extension has langNone":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_new.xyz"

    if fileExists(testFile):
      removeFile(testFile)

    let result = e.editFile(testFile)
    check result.isOk
    check e.activeBuffer().language == SourceLanguage.langNone

  test "Edit existing file also detects language":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_existing_lang.nim"

    writeFile(testFile, "echo \"hello\"")
    defer:
      removeFile(testFile)

    let result = e.editFile(testFile)
    check result.isOk
    check e.activeBuffer().language == SourceLanguage.langNim

  test "Switch to existing buffer if already loaded":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_edit_switch.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    # Load file first time
    discard e.editFile(testFile)
    check e.buffers.len == 2

    # Switch to first buffer
    e.switchToBufferByIndex(0)
    check e.currentBufferIndex() == 0

    # Edit same file again - should switch to existing buffer, not create new
    discard e.editFile(testFile)
    check e.buffers.len == 2
    check e.currentBufferIndex() == 1

suite "Editor - reloadCurrentFile cursor clamp":
  test "Clamps cursor line when the file shrank on disk":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_clamp_shrink.txt"
    writeFile(path, "line1\nline2\nline3\nline4\nline5")
    defer:
      removeFile(path)

    check e.editFile(path).isOk
    # Park the cursor near the old end, then shrink the file to a single line.
    e.cursor = BufferPosition(line: 4, column: 3)
    writeFile(path, "x")

    check e.reloadCurrentFile().isOk
    check e.activeBuffer().len == 1
    # Without the clamp the cursor would dangle at line 4 (>= buf.len).
    check e.cursor.line == 0
    check e.cursor.column == 0

  test "Clamps a dangling column when its line got shorter":
    let e = createTestEditor()
    let path = getTempDir() / "moe_test_reload_clamp_col.txt"
    writeFile(path, "abcdefghij")
    defer:
      removeFile(path)

    check e.editFile(path).isOk
    e.cursor = BufferPosition(line: 0, column: 8)
    writeFile(path, "ab")

    check e.reloadCurrentFile().isOk
    check e.cursor.line == 0
    # Normal-mode clamp keeps the cursor on the last character, not past it.
    check e.cursor.column == 1

  test "Reload picks up .editorconfig edits (removed keys clear overrides)":
    let e = createTestEditor()
    let testDir = getTempDir() / "moe_test_reload_editorconfig"
    let path = testDir / "sample.py"
    createDir(testDir)
    defer:
      removeDir(testDir)

    writeFile(
      testDir / ".editorconfig",
      """
root = true

[*.py]
indent_style = space
indent_size = 3
""",
    )
    writeFile(path, "print('hi')\n")

    check e.editFile(path).isOk
    check e.activeBuffer.editorConfig.isSome
    check e.activeBuffer.editorConfig.get.expandTab == some(true)
    check e.state.shiftWidth == 3

    # Drop the matching section so a reload should discard the overrides.
    writeFile(
      testDir / ".editorconfig",
      """
root = true

[*.nim]
indent_style = space
""",
    )

    check e.reloadCurrentFile().isOk
    check e.activeBuffer.editorConfig.isNone
    # Python's own.
    check e.state.shiftWidth == 4

suite "Editor - Display toggle functions":
  test "Toggle status line visibility":
    let e = createTestEditor()

    let initial = e.state.showStatusLine
    e.toggleStatusLine()
    check e.state.showStatusLine == not initial

    e.toggleStatusLine()
    check e.state.showStatusLine == initial

  test "Set status line visibility":
    let e = createTestEditor()

    e.setStatusLineVisible(false)
    check e.state.showStatusLine == false

    e.setStatusLineVisible(true)
    check e.state.showStatusLine == true

  test "Toggle line wrap":
    let e = createTestEditor()

    let initial = e.state.lineWrap
    e.toggleLineWrap()
    check e.state.lineWrap == not initial

  test "Set line wrap":
    let e = createTestEditor()

    e.setLineWrap(false)
    check e.state.lineWrap == false

    e.setLineWrap(true)
    check e.state.lineWrap == true

  test "Toggle multi status line":
    let e = createTestEditor()

    let initial = e.state.multiStatusLine
    e.toggleMultiStatusLine()
    check e.state.multiStatusLine == not initial

  test "Toggle sidebar visibility":
    let e = createTestEditor()

    let initial = e.state.showSidebar
    e.toggleSidebar()
    check e.state.showSidebar == not initial

  test "Toggle syntax checker visibility":
    let e = createTestEditor()

    let initial = e.state.showSyntaxChecker
    e.toggleSyntaxChecker()
    check e.state.showSyntaxChecker == not initial

suite "Editor - Substitute preview":
  test "Start substitute preview":
    let e = createTestEditor()

    check e.state.ui.substitutePreview.isActive == false

    e.startSubstitutePreview()
    check e.state.ui.substitutePreview.isActive == true
    check e.state.ui.substitutePreview.swap.isNone

  test "Cancel substitute preview restores original content":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    # Insert some content
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "Hello World")

    e.startSubstitutePreview()
    e.updateSubstitutePreview("World", "There", "".parseSubstituteFlags)
    check buffer.getLine(0) == "Hello There"

    e.cancelSubstitutePreview()

    check e.state.ui.substitutePreview.isActive == false
    check buffer.getLine(0) == "Hello World"

  test "Commit substitute preview keeps changes":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    # Insert some content
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "Hello World")

    e.startSubstitutePreview()
    e.updateSubstitutePreview("World", "There", "".parseSubstituteFlags)

    e.commitSubstitutePreview()

    check e.state.ui.substitutePreview.isActive == false
    check buffer.getLine(0) == "Hello There"

  test "Update substitute preview applies pattern replacement":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    # Insert content with text to replace
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo bar foo")

    e.startSubstitutePreview()
    e.updateSubstitutePreview("foo", "baz", "g".parseSubstituteFlags)

    check buffer.getLine(0) == "baz bar baz"

  test "Update substitute preview with non-global flag":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    # Insert content with text to replace
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo bar foo")

    e.startSubstitutePreview()
    e.updateSubstitutePreview("foo", "baz", "".parseSubstituteFlags)

    # Only first occurrence replaced
    check buffer.getLine(0) == "baz bar foo"

  test "Start substitute preview captures cursor and viewport":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    e.cursor = BufferPosition(line: 0, column: 3)
    e.activeWindow.viewport.topLine = 2
    e.activeWindow.viewport.topWrapOffset = 1
    e.activeWindow.viewport.leftCell = 5

    e.startSubstitutePreview()

    check e.state.ui.substitutePreview.originalCursor ==
      BufferPosition(line: 0, column: 3)
    check e.state.ui.substitutePreview.originalView == (2, 1, 5)

  test "Cancel substitute preview restores cursor and viewport":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    e.cursor = BufferPosition(line: 0, column: 2)
    e.activeWindow.viewport.topLine = 0
    e.activeWindow.viewport.topWrapOffset = 1
    e.activeWindow.viewport.leftCell = 0

    e.startSubstitutePreview()

    # Simulate viewport/cursor moving during preview jump
    e.cursor = BufferPosition(line: 0, column: 0)
    e.activeWindow.viewport.topLine = 10
    e.activeWindow.viewport.topWrapOffset = 0
    e.activeWindow.viewport.leftCell = 7

    e.cancelSubstitutePreview()

    check e.cursor == BufferPosition(line: 0, column: 2)
    check e.activeWindow.viewport.topLine == 0
    check e.activeWindow.viewport.topWrapOffset == 1
    check e.activeWindow.viewport.leftCell == 0

  test "findFirstSubstituteMatch finds first occurrence across lines":
    let lines = @["aaa", "bbb foo", "ccc foo ddd"]
    let match = findFirstSubstituteMatch(lines, "foo", false)
    check match.isSome
    check match.get == (line: 1, cols: ColumnRange(startCol: 4, endCol: 7))

  test "findFirstSubstituteMatch returns none when pattern absent":
    let lines = @["aaa", "bbb", "ccc"]
    let match = findFirstSubstituteMatch(lines, "zzz", false)
    check match.isNone

  test "findFirstSubstituteMatch returns none for empty pattern":
    let lines = @["aaa", "bbb"]
    let match = findFirstSubstituteMatch(lines, "", false)
    check match.isNone

  test "findFirstSubstituteMatch returns none for a pattern that does not compile":
    let lines = @["foo(", "foo"]
    check findFirstSubstituteMatch(lines, "foo(", false).isNone
    check findFirstSubstituteMatch(lines, "foo\\(", false).isSome

  test "showSubstituteMatch moves cursor to the first match":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    # Build multi-line content
    discard buffer.insertText(
      BufferPosition(line: 0, column: 0), "no match here\nalso nothing\ntarget foo here"
    )

    e.cursor = BufferPosition(line: 0, column: 0)
    e.startSubstitutePreview()

    let found = findFirstSubstituteMatch(e.activeBuffer, "foo", false)
    check found.isSome
    e.showSubstituteMatch(found)

    check e.cursor == BufferPosition(line: 2, column: 7)

  test "Each substitute match scrolls from what the window showed as the preview began":
    proc topAfter(content: string, patterns: varargs[string]): int =
      let e = createTestEditor()
      discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), content)
      e.motionController.bindToWindow(e.activeWindow)
      e.startSubstitutePreview()
      for pattern in patterns:
        let found = findFirstSubstituteMatch(e.activeBuffer, pattern, false)
        check found.isSome
        e.showSubstituteMatch(found)
      check e.cursor.line == 112
      e.activeWindow.viewport.topLine

    var content = ""
    for i in 0 ..< 200:
      content.add(
        case i
        of 100: "f\n"
        of 112: "foo\n"
        else: "zzzz\n"
      )
    # Typed a key at a time or pasted, the pattern leaves the same view.
    check topAfter(content, "f", "foo") == topAfter(content, "foo")

  test "restoreFromPreview clears last applied state and undoes preview":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo bar")

    e.startSubstitutePreview()
    e.updateSubstitutePreview("foo", "baz", "g".parseSubstituteFlags)
    check buffer.getLine(0) == "baz bar"

    e.restoreFromPreview()
    check buffer.getLine(0) == "foo bar"
    check e.state.ui.substitutePreview.swap.isNone

    e.updateSubstitutePreview("foo", "baz", "g".parseSubstituteFlags)
    check buffer.getLine(0) == "baz bar"

  test "showSubstituteMatch restores cursor when no match":
    let e = createTestEditor()
    let buffer = e.activeBuffer()

    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello world")
    e.cursor = BufferPosition(line: 0, column: 4)
    e.activeWindow.viewport.topLine = 3
    e.activeWindow.viewport.topWrapOffset = 1
    e.activeWindow.viewport.leftCell = 2

    e.startSubstitutePreview()

    # Simulate cursor moved elsewhere
    e.cursor = BufferPosition(line: 0, column: 0)
    e.activeWindow.viewport.topLine = 0
    e.activeWindow.viewport.topWrapOffset = 0
    e.activeWindow.viewport.leftCell = 0

    let found = findFirstSubstituteMatch(e.activeBuffer, "zzz", false)
    check found.isNone
    e.showSubstituteMatch(found)

    check e.cursor == BufferPosition(line: 0, column: 4)
    check e.activeWindow.viewport.topLine == 3
    check e.activeWindow.viewport.topWrapOffset == 1
    check e.activeWindow.viewport.leftCell == 2

suite "Editor - newEditor":
  test "Create editor with default config":
    let e = createTestEditor()

    check e.buffers.len == 1
    check e.windowManager.windows.len == 1
    check e.windowManager.activeWindowIndex == 0

  test "Editor has initial empty buffer":
    let e = createTestEditor()

    check e.buffers[0] != nil
    check e.buffers[0].len >= 1

  test "Editor state is properly initialized":
    let e = createTestEditor()

    check e.state.mode == EditorMode.Normal
    check e.state.cursor.line == 0
    check e.state.cursor.column == 0

  test "Editor with validation errors shows status message":
    let config = newEditorConfig()
    var vr = newValidationResult()
    vr.addError("test", "invalid_value", "valid_value")

    let e = newEditor(config, vr)

    check "Config error" in e.state.statusMessage

suite "Editor - the buffer list":
  test "The initial window shows the only listed buffer":
    let e = createTestEditor()

    check e.listedBuffers == @[e.buffers[0]]

  test "editFile lists the buffer":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_window_edit.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)

    check e.listedBuffers.len == 2
    check e.listedBuffers[1] == e.activeWindow.buffer

  test "switchToNextBuffer cycles through the listed buffers":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_next_window.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    check e.tryActivateBuffer(e.listedBuffers[0].id).isOk

    e.switchToNextBuffer()
    check e.windowBufferIndex() == 1

    e.switchToNextBuffer()
    check e.windowBufferIndex() == 0 # Wraps around

  test "switchToPrevBuffer cycles through the listed buffers":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_prev_window.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)

    e.switchToPrevBuffer()
    check e.windowBufferIndex() == 0

    e.switchToPrevBuffer()
    check e.windowBufferIndex() == 1 # Wraps around

suite "Editor - windows share the buffer list":
  test "A split shows the buffer of the window split":
    for vertical in [true, false]:
      let e = createTestEditor()
      e.keepStartBuffer()
      let testFile = getTempDir() / "moe_test_split_buflist.txt"

      writeFile(testFile, "test content")
      defer:
        removeFile(testFile)

      discard e.editFile(testFile)
      let shown = e.activeBuffer

      if vertical:
        discard e.vsplit()
      else:
        discard e.hsplit()

      check e.windowManager.windows.len == 2
      check e.activeBuffer == shown
      check e.listedBuffers.len == 2

  test "A file opened in one window is reached by :bnext from the other":
    let e = createTestEditor()
    let testFile1 = getTempDir() / "moe_test_indep1.txt"
    let testFile2 = getTempDir() / "moe_test_indep2.txt"

    writeFile(testFile1, "content1")
    writeFile(testFile2, "content2")
    defer:
      removeFile(testFile1)
      removeFile(testFile2)

    discard e.editFile(testFile1)
    discard e.vsplit()
    discard e.editFile(testFile2)
    let second = e.activeBuffer

    e.switchToPrevWindow()
    check e.activeBuffer != second
    e.switchToNextBuffer()
    check e.activeBuffer == second

  test "enew lists the new buffer":
    let e = createTestEditor()

    discard e.enew()

    check e.listedBuffers.len == 2
    check e.listedBuffers[^1] == e.activeWindow.buffer

  test "switchToFirstBuffer goes to the lowest number":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_first_buflist.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    check e.windowBufferIndex() == 1

    e.switchToFirstBuffer()
    check e.windowBufferIndex() == 0

  test "switchToLastBuffer goes to the highest number":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_last_buflist.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    check e.tryActivateBuffer(e.listedBuffers[0].id).isOk
    check e.windowBufferIndex() == 0

    e.switchToLastBuffer()
    check e.windowBufferIndex() == 1

  test "switchToFirstBuffer and switchToLastBuffer with a single buffer stay silently":
    let e = createTestEditor()
    check e.listedBuffers.len == 1

    e.switchToFirstBuffer()
    e.switchToLastBuffer()
    check e.state.statusMessage == ""

  test "switchToBufferByIndex shows a buffer the window never showed":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_switch_add.txt"

    writeFile(testFile, "test content")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)

    # The new window shows the active buffer (testFile = buffers[1]).
    discard e.vsplit()
    check e.activeWindow.buffer == e.buffers[1]

    e.switchToBufferByIndex(0)
    check e.activeWindow.buffer == e.buffers[0]
    check e.listedBuffers.len == 2

suite "Editor - Edge cases with single buffer":
  test "switchToNextBuffer and switchToPrevBuffer with a single buffer stay silently":
    let e = createTestEditor()
    check e.listedBuffers.len == 1

    e.switchToNextBuffer()
    e.switchToPrevBuffer()
    check e.state.statusMessage == ""

suite "Editor - clipboard tool wiring":
  test "newEditor wires the configured clipboard tool into the registers":
    # `initRegisters` leaves the tool unset; newEditor's applyConfigSettings
    # call is what makes the register clipboard paths usable before any reload.
    let config = newEditorConfig()
    config.clipboard.enable = true
    config.clipboard.tool = cbtXsel
    let e = newEditor(config, newValidationResult())

    check e.state.registers.clipboardTool == some(cbtXsel)

suite "Editor - applyConfigSettings syncs display state":
  test "Syncs showLineNumbers from config.standard.number":
    let e = createTestEditor()

    e.config.standard.number = false
    e.applyConfigSettings(e.config)
    check e.state.showLineNumbers == false

    e.config.standard.number = true
    e.applyConfigSettings(e.config)
    check e.state.showLineNumbers == true

  test "Syncs showStatusLine from config.standard.statusLine":
    let e = createTestEditor()

    e.config.standard.statusLine = false
    e.applyConfigSettings(e.config)
    check e.state.showStatusLine == false

    e.config.standard.statusLine = true
    e.applyConfigSettings(e.config)
    check e.state.showStatusLine == true

  test "Syncs tabStop from config.standard.tabStop":
    let e = createTestEditor()

    e.config.standard.tabStop = 8
    e.applyConfigSettings(e.config)
    check e.state.tabStop == 8

    e.config.standard.tabStop = 4
    e.applyConfigSettings(e.config)
    check e.state.tabStop == 4

  test "Syncs showSyntax from config.standard.syntax":
    let e = createTestEditor()

    e.config.standard.syntax = false
    e.applyConfigSettings(e.config)
    check e.state.showSyntax == false

  test "Disabling diagnostics clears stored diagnostics and markers":
    # Diagnostics are server-push, so disabling only stops future updates;
    # the reload path must clear what was already applied.
    let e = createTestEditor()
    e.config.lsp.enable = true
    let buf = e.activeBuffer()
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 0,
          endLine: 0,
          endCol: 1,
          severity: bdsError,
          message: "boom",
        )
      ],
    )

    e.config.lsp.diagnostics.enable = false
    e.applyConfigSettings(e.config)

    check buf.diagnostics[dsrcLsp].items.len == 0
    check buf.diagnosticMarker(0).isNone

  test "Keeps stored diagnostics while diagnostics stay enabled":
    let e = createTestEditor()
    let buf = e.activeBuffer()
    buf.takeName(getTempDir() / "moe_test_keep_diagnostics.nim")
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 0,
          endLine: 0,
          endCol: 1,
          severity: bdsError,
          message: "boom",
        )
      ],
      owner = "nim",
    )

    e.config.lsp.enable = true
    e.applyConfigSettings(e.config)

    check buf.diagnostics[dsrcLsp].items.len == 1
    check buf.diagnosticMarker(0).isSome

  test "Turning LSP off clears stored diagnostics and markers":
    let e = createTestEditor()
    let buf = e.activeBuffer()
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 0,
          endLine: 0,
          endCol: 1,
          severity: bdsError,
          message: "boom",
        )
      ],
    )

    e.config.lsp.enable = false
    e.applyConfigSettings(e.config)

    check buf.diagnostics[dsrcLsp].items.len == 0
    check buf.diagnosticMarker(0).isNone

  proc fillOverlayCaches(e: Editor) =
    let id = e.activeBuffer().id
    e.state.lspCache.codeLensCache.isValid = true
    e.state.lspCache.codeLensCache.bufferId = id
    e.state.lspCache.documentHighlightCache.isValid = true
    e.state.lspCache.documentHighlightCache.bufferId = id
    e.state.lspCache.inlayHintCache.isValid = true
    e.state.lspCache.inlayHintCache.bufferId = id

  test "Drops only the overlay cache of a disabled feature":
    let e = createTestEditor()
    e.config.lsp.enable = true
    e.fillOverlayCaches()

    e.config.lsp.codeLens.enable = false
    e.applyConfigSettings(e.config)

    check not e.state.lspCache.codeLensCache.isValid
    check e.state.lspCache.documentHighlightCache.isValid
    check e.state.lspCache.inlayHintCache.isValid

  test "Keeps the overlay caches when an unrelated setting changes":
    let e = createTestEditor()
    e.config.lsp.enable = true
    e.config.lsp.codeLens.enable = true
    e.fillOverlayCaches()

    e.config.standard.lineWrap = not e.config.standard.lineWrap
    e.applyConfigSettings(e.config)

    check e.state.lspCache.codeLensCache.isValid
    check e.state.lspCache.documentHighlightCache.isValid
    check e.state.lspCache.inlayHintCache.isValid

  test "Turning LSP off drops every overlay cache":
    let e = createTestEditor()
    e.config.lsp.enable = true
    e.applyConfigSettings(e.config)
    e.fillOverlayCaches()

    e.config.lsp.enable = false
    e.applyConfigSettings(e.config)

    check not e.state.lspCache.codeLensCache.isValid
    check not e.state.lspCache.documentHighlightCache.isValid
    check not e.state.lspCache.inlayHintCache.isValid

  test "Syncs showIndentationLines from config.standard.indentationLines":
    let e = createTestEditor()

    e.config.standard.indentationLines = true
    e.applyConfigSettings(e.config)
    check e.state.showIndentationLines == true

  test "Syncs showSidebar from config.standard.sidebar":
    let e = createTestEditor()

    e.config.standard.sidebar = true
    e.applyConfigSettings(e.config)
    check e.state.showSidebar == true

  test "Syncs expandTab from config.standard.expandTab":
    let e = createTestEditor()

    e.config.standard.expandTab = false
    e.applyConfigSettings(e.config)
    check e.state.expandTab == false

  test "Syncs autoIndent from config.standard.autoIndent":
    let e = createTestEditor()

    e.config.standard.autoIndent = false
    e.applyConfigSettings(e.config)
    check e.state.autoIndent == false

  test "Syncs autoCloseParen from config.standard.autoCloseParen":
    let e = createTestEditor()

    e.config.standard.autoCloseParen = true
    e.applyConfigSettings(e.config)
    check e.state.autoCloseParen == true

  test "Syncs autoDeleteParen from config.standard.autoDeleteParen":
    let e = createTestEditor()

    e.config.standard.autoDeleteParen = true
    e.applyConfigSettings(e.config)
    check e.state.autoDeleteParen == true

  test "Syncs search settings from config":
    let e = createTestEditor()

    e.config.standard.ignorecase = false
    e.config.standard.smartcase = false
    e.config.standard.incrementalSearch = false
    e.applyConfigSettings(e.config)

    check e.state.input.search.ignorecase == false
    check e.state.input.search.smartcase == false
    check e.state.input.search.incsearch == false

suite "Editor - Config mode changes sync to display via applyConfigSettings":
  test "Config mode toggle number syncs to display":
    let e = createTestEditor()
    let configState = newConfigModeState(e.config)

    # Find the "number" bool item
    for i, item in configState.items:
      if item.kind == cvkBool and item.displayName == "number":
        configState.selectedIndex = i
        break

    let originalDisplay = e.state.showLineNumbers

    # Toggle in config mode (updates EditorConfig)
    configState.toggleBoolValue(e.state)
    check e.config.standard.number == not originalDisplay

    # Simulate what handleEvent now does for config mode
    e.applyConfigSettings(e.config)
    check e.state.showLineNumbers == not originalDisplay

  test "Config mode toggle statusLine syncs to display":
    let e = createTestEditor()
    let configState = newConfigModeState(e.config)

    for i, item in configState.items:
      if item.kind == cvkBool and item.displayName == "statusLine":
        configState.selectedIndex = i
        break

    let original = e.state.showStatusLine

    configState.toggleBoolValue(e.state)
    e.applyConfigSettings(e.config)
    check e.state.showStatusLine == not original

  test "Config mode change tabStop syncs to display":
    let e = createTestEditor()
    let configState = newConfigModeState(e.config)

    for i, item in configState.items:
      if item.kind == cvkInt and item.displayName == "tabStop":
        configState.selectedIndex = i
        break

    let original = e.state.tabStop

    configState.incrementIntValue(e.state)
    e.applyConfigSettings(e.config)
    check e.state.tabStop == original + 1

  test "Config mode toggle syntax syncs to display":
    let e = createTestEditor()
    let configState = newConfigModeState(e.config)

    for i, item in configState.items:
      if item.kind == cvkBool and item.displayName == "syntax":
        configState.selectedIndex = i
        break

    let original = e.state.showSyntax

    configState.toggleBoolValue(e.state)
    e.applyConfigSettings(e.config)
    check e.state.showSyntax == not original

  test "Config mode toggle sidebar syncs to display":
    let e = createTestEditor()
    let configState = newConfigModeState(e.config)

    for i, item in configState.items:
      if item.kind == cvkBool and item.displayName == "sidebar":
        configState.selectedIndex = i
        break

    let original = e.state.showSidebar

    configState.toggleBoolValue(e.state)
    e.applyConfigSettings(e.config)
    check e.state.showSidebar == not original

suite "Editor - :set mouse":
  test "set and toggle update the config and ask the frontend for the capture":
    let e = createTestEditor()
    e.config.standard.mouse = false
    discard e.state.takeMouseCaptureRequest()

    discard e.processResult(
      HandlerResult(kind: hrSetBoolOption, boolOption: bsoMouse, boolValue: true),
      e.activeBuffer(),
    )
    check e.config.standard.mouse
    check e.state.takeMouseCaptureRequest() == some(true)

    discard e.processResult(
      HandlerResult(kind: hrToggleBoolOption, toggledOption: bsoMouse), e.activeBuffer()
    )
    check not e.config.standard.mouse
    check e.state.takeMouseCaptureRequest() == some(false)

suite "Editor - :set ignorecase/smartcase/incsearch survive Config-mode re-apply":
  # Regression: bsoIgnoreCase/SmartCase/IncSearch used to write only the
  # `state.input.search` mirror; applyConfigSettings (run on every Config-mode
  # keystroke via pendingApply) then rolled the mirror back to the unchanged
  # `config.standard.*`, so the toggle silently vanished.
  test "hrSetBoolOption(bsoIgnoreCase) updates config, survives re-apply":
    let e = createTestEditor()
    e.config.standard.ignorecase = false
    e.state.input.search.ignorecase = false

    let r =
      HandlerResult(kind: hrSetBoolOption, boolOption: bsoIgnoreCase, boolValue: true)
    discard e.processResult(r, e.activeBuffer())
    check e.config.standard.ignorecase
    check e.state.input.search.ignorecase

    e.applyConfigSettings(e.config)
    check e.state.input.search.ignorecase

  test "hrSetBoolOption(bsoSmartCase) updates config, survives re-apply":
    let e = createTestEditor()
    e.config.standard.smartcase = false
    e.state.input.search.smartcase = false

    let r =
      HandlerResult(kind: hrSetBoolOption, boolOption: bsoSmartCase, boolValue: true)
    discard e.processResult(r, e.activeBuffer())
    check e.config.standard.smartcase
    check e.state.input.search.smartcase

    e.applyConfigSettings(e.config)
    check e.state.input.search.smartcase

  test "hrSetBoolOption(bsoIncSearch) updates config, survives re-apply":
    let e = createTestEditor()
    e.config.standard.incrementalSearch = false
    e.state.input.search.incsearch = false

    let r =
      HandlerResult(kind: hrSetBoolOption, boolOption: bsoIncSearch, boolValue: true)
    discard e.processResult(r, e.activeBuffer())
    check e.config.standard.incrementalSearch
    check e.state.input.search.incsearch

    e.applyConfigSettings(e.config)
    check e.state.input.search.incsearch

suite "Editor - :set toggle and show":
  proc run(e: Editor, r: HandlerResult) =
    discard e.processResult(r, e.activeBuffer())

  proc specNamed(name: string): SetOptionSpec =
    for spec in SetOptionTable:
      if spec.longName == name:
        return spec
    raiseAssert name & " is not in SetOptionTable"

  test "hrToggleBoolOption inverts the option and reports the new value":
    let e = createTestEditor()
    e.config.standard.number = true

    e.run(HandlerResult(kind: hrToggleBoolOption, toggledOption: bsoNumber))
    check not e.config.standard.number
    check e.state.statusMessage == "number = false"

    e.run(HandlerResult(kind: hrToggleBoolOption, toggledOption: bsoNumber))
    check e.config.standard.number
    check e.state.statusMessage == "number = true"

  test "hrToggleBoolOption writes the config behind a search flag":
    let e = createTestEditor()
    e.config.standard.ignorecase = false
    e.state.input.search.ignorecase = false

    e.run(HandlerResult(kind: hrToggleBoolOption, toggledOption: bsoIgnoreCase))
    check e.config.standard.ignorecase
    check e.state.input.search.ignorecase

  test "hrShowOption shows the value as Vim does, changing nothing":
    let e = createTestEditor()
    e.config.standard.number = true
    e.config.standard.relativeNumber = false
    e.config.standard.tabStop = 4
    e.config.smoothScroll.friction = 80.0

    for (name, expected) in [
      ("number", "  number"),
      ("relativenumber", "norelativenumber"),
      ("syntax", "  syntax=none"),
      ("tabstop", "  tabstop=4"),
      ("scrollfriction", "  scrollfriction=80.0"),
    ]:
      e.run(HandlerResult(kind: hrShowOption, shownOption: specNamed(name)))
      check e.state.statusMessage == expected
    check e.config.standard.number
    check not e.config.standard.relativeNumber

  test "Every option reads back what was set and toggled":
    let e = createTestEditor()
    for spec in SetOptionTable:
      checkpoint spec.longName
      let show = HandlerResult(kind: hrShowOption, shownOption: spec)
      case spec.kind
      of sokBool:
        for value in [true, false]:
          e.run(
            HandlerResult(
              kind: hrSetBoolOption, boolOption: spec.boolOption, boolValue: value
            )
          )
          e.run(show)
          check e.state.statusMessage ==
            (if value: "  " else: "no") & spec.longName &
            (if value and spec.boolOption == bsoSyntax: "=none" else: "")
        e.run(HandlerResult(kind: hrToggleBoolOption, toggledOption: spec.boolOption))
        e.run(show)
        check e.state.statusMessage ==
          "  " & spec.longName & (if spec.boolOption == bsoSyntax: "=none" else: "")
      of sokInt:
        e.run(
          HandlerResult(kind: hrSetIntOption, intOption: spec.intOption, intValue: 3)
        )
        e.run(show)
        check e.state.statusMessage == "  " & spec.longName & "=3"
      of sokFloat:
        e.run(
          HandlerResult(
            kind: hrSetFloatOption, floatOption: spec.floatOption, floatValue: 1.5
          )
        )
        e.run(show)
        check e.state.statusMessage == "  " & spec.longName & "=1.5"
      of sokChoice:
        for choice in spec.choices:
          e.run(
            HandlerResult(
              kind: hrSetChoiceOption,
              choiceOption: spec.choiceOption,
              choiceValue: choice,
            )
          )
          e.run(show)
          check e.state.statusMessage == "  " & spec.longName & "=" & choice

  test "The status message names the option as :set does":
    let e = createTestEditor()
    e.run(
      HandlerResult(
        kind: hrSetBoolOption, boolOption: bsoMultipleStatusLine, boolValue: false
      )
    )
    check e.state.statusMessage == "multistatusline = false"

  test "hrSetSyntaxLanguage highlights only the current buffer as the language":
    let e = createTestEditor()
    let other = newTextBuffer("class B {}")
    e.addBuffer(other)
    let current = e.activeBuffer()
    check current.id != other.id

    e.run(HandlerResult(kind: hrSetSyntaxLanguage, highlightLanguage: langCpp))
    check current.syntaxLanguage == langCpp
    check current.language == langNone
    check current.highlightNeedsUpdate
    check other.syntaxLanguage == langNone
    check e.state.statusMessage == "syntax = cpp"

  test "syntax=off then a language highlights the buffer again":
    let e = createTestEditor()
    let current = e.activeBuffer()
    current.language = langPython

    e.run(HandlerResult(kind: hrSetSyntaxLanguage, highlightLanguage: langNone))
    check current.syntaxLanguage == langNone
    check e.config.standard.syntax

    e.run(HandlerResult(kind: hrSetSyntaxLanguage, highlightLanguage: langPython))
    check current.syntaxLanguage == langPython
    check current.syntaxOverride.isNone
    check e.state.statusMessage == "syntax = python"

  test "syntax=on goes back to the file's language and turns highlighting on":
    let e = createTestEditor()
    e.config.standard.syntax = false
    let current = e.activeBuffer()
    current.language = langPython
    current.setSyntaxLanguage(langCpp)

    e.run(HandlerResult(kind: hrSetSyntaxLanguage, followFiletype: true))
    check current.syntaxLanguage == langPython
    check current.syntaxOverride.isNone
    check e.config.standard.syntax
    check e.state.statusMessage == "syntax = python"

  test ":syntax on takes every buffer back to its file's language":
    let e = createTestEditor()
    e.config.standard.syntax = false
    let current = e.activeBuffer()
    current.language = langPython
    current.setSyntaxLanguage(langNone)
    let other = newTextBuffer("class B {}")
    other.language = langJava
    other.setSyntaxLanguage(langCpp)
    e.addBuffer(other)

    e.run(
      HandlerResult(kind: hrSetSyntaxLanguage, followFiletype: true, allBuffers: true)
    )
    check e.config.standard.syntax
    check current.syntaxLanguage == langPython
    check other.syntaxLanguage == langJava

  test "syntax=on in a listing turns highlighting on; syntax=off says how":
    let e = createTestEditor()
    let current = e.activeBuffer()
    current.isUtilityBuffer = true

    e.config.standard.syntax = false
    e.run(HandlerResult(kind: hrSetSyntaxLanguage, followFiletype: true))
    check e.config.standard.syntax
    check current.syntaxOverride.isNone
    check e.state.statusMessage == "syntax = on"

    e.run(HandlerResult(kind: hrSetSyntaxLanguage, highlightLanguage: langNone))
    check e.config.standard.syntax
    check current.syntaxOverride.isNone
    check e.state.statusMessage ==
      "Cannot highlight this buffer: syntax=none (:set nosyntax turns highlighting off everywhere)"

  test "syntax=on drops a pick on raw bytes, so a decoding reload keeps it off":
    let e = createTestEditor()
    let current = e.activeBuffer()
    current.language = langPython
    current.setSyntaxLanguage(langCpp)
    current.keepRaw = true

    e.run(HandlerResult(kind: hrSetSyntaxLanguage, followFiletype: true))
    check current.syntaxOverride.isNone
    current.keepRaw = false
    check current.syntaxLanguage == langPython

  test "syntax=on on a buffer with no file type says on, not none":
    let e = createTestEditor()
    check e.activeBuffer().language == langNone
    e.run(HandlerResult(kind: hrSetSyntaxLanguage, followFiletype: true))
    check e.state.statusMessage == "syntax = on"

  test "syntax? on raw bytes shows the language as set":
    let e = createTestEditor()
    let current = e.activeBuffer()
    let show = HandlerResult(kind: hrShowOption, shownOption: specNamed("syntax"))
    current.setSyntaxLanguage(langJava)
    current.keepRaw = true

    e.run(show)
    check e.state.statusMessage == "  syntax=java"
    e.config.standard.syntax = false
    e.run(show)
    check e.state.statusMessage == "nosyntax (syntax=java)"

  test "Picking a language with highlighting off says how to turn it on":
    let e = createTestEditor()
    e.config.standard.syntax = false
    e.run(HandlerResult(kind: hrSetSyntaxLanguage, highlightLanguage: langCpp))
    check e.activeBuffer().syntaxLanguage == langCpp
    check not e.config.standard.syntax
    check e.state.statusMessage == "syntax = cpp (highlighting is off: :set syntax)"

  test "hrSetSyntaxLanguage is refused on a buffer with colors of its own":
    let e = createTestEditor()
    let current = e.activeBuffer()
    current.highlight = Highlight(colorSegments: @[ColorSegment()], ownColors: true)
    e.run(HandlerResult(kind: hrSetSyntaxLanguage, highlightLanguage: langCpp))
    check current.syntaxOverride.isNone
    check e.state.statusMessage == "Cannot highlight this buffer: syntax=cpp"

  test "hrSetSyntaxLanguage is refused on a listing and a raw buffer":
    let e = createTestEditor()
    let current = e.activeBuffer()
    for raw in [false, true]:
      current.isUtilityBuffer = not raw
      current.keepRaw = raw
      current.highlightNeedsUpdate = false
      e.run(HandlerResult(kind: hrSetSyntaxLanguage, highlightLanguage: langCpp))
      check current.syntaxOverride.isNone
      check not current.highlightNeedsUpdate
      check e.state.statusMessage == "Cannot highlight this buffer: syntax=cpp"

  test "syntax? shows the language picked, while off too":
    let e = createTestEditor()
    let current = e.activeBuffer()
    let show = HandlerResult(kind: hrShowOption, shownOption: specNamed("syntax"))
    e.run(HandlerResult(kind: hrSetSyntaxLanguage, highlightLanguage: langJava))
    e.run(show)
    check e.state.statusMessage == "  syntax=java"
    check current.language == langNone

    e.run(HandlerResult(kind: hrSetBoolOption, boolOption: bsoSyntax, boolValue: false))
    e.run(show)
    check e.state.statusMessage == "nosyntax (syntax=java)"

    e.run(HandlerResult(kind: hrSetSyntaxLanguage, followFiletype: true))
    e.config.standard.syntax = false
    e.run(show)
    check e.state.statusMessage == "nosyntax"

suite "Startup window - FileTree":
  ## These tests simulate handleStartUpWindows: viewport height is set to
  ## termHeight - StatusLineReserve (reserving the command line row) and
  ## screenSize is synced so no ratio-based resizeWindows runs afterward.

  test "FileTree opens with correct layout":
    let config = newEditorConfig()
    config.startUpFileTree.enable = true
    let e = newEditor(config, newValidationResult())

    const
      termWidth = 120
      termHeight = 40
      # The windows start below the tab line.
      viewportHeight = termHeight - StatusLineReserve - TabLineHeight

    let win = e.activeWindow
    win.viewport.width = termWidth
    win.viewport.height = viewportHeight

    e.toggleFileTree(none(string), e.activeBuffer())

    check e.windowManager.windows.len == 2

    let ftWin = e.windowManager.windows[0]
    let edWin = e.windowManager.windows[1]

    # FileTree window
    check ftWin.mode == EditorMode.FileTree
    check ftWin.viewport.x == 0
    check ftWin.viewport.width == config.fileTree.width
    check ftWin.viewport.height == viewportHeight

    # Editor window fills remaining space
    check edWin.viewport.x == config.fileTree.width + WindowSeparatorWidth
    check edWin.viewport.width ==
      termWidth - config.fileTree.width - WindowSeparatorWidth
    check edWin.viewport.height == viewportHeight

    # No gap between fileTree and editor
    check ftWin.viewport.x + ftWin.viewport.width + WindowSeparatorWidth ==
      edWin.viewport.x

    # Total width covers entire terminal
    check edWin.viewport.x + edWin.viewport.width == termWidth

    # Command line row is reserved (viewport does not extend to last row)
    check ftWin.viewport.y + ftWin.viewport.height < termHeight
    check edWin.viewport.y + edWin.viewport.height < termHeight

  test "FileTree does not open when disabled":
    let config = newEditorConfig()
    config.startUpFileTree.enable = false
    let e = newEditor(config, newValidationResult())

    check e.windowManager.windows.len == 1

  test "startUpWindowsDone flag prevents double execution":
    let config = newEditorConfig()
    config.startUpFileTree.enable = true
    let e = newEditor(config, newValidationResult())

    const
      termWidth = 120
      termHeight = 40
      # The windows start below the tab line.
      viewportHeight = termHeight - StatusLineReserve - TabLineHeight

    let win = e.activeWindow
    win.viewport.width = termWidth
    win.viewport.height = viewportHeight

    e.toggleFileTree(none(string), e.activeBuffer())
    e.state.startUpWindowsDone = true

    # Calling again closes (true toggle), so back to 1 window
    e.toggleFileTree(none(string), e.activeBuffer())
    check e.windowManager.windows.len == 1

  test "FileTree layout with custom width":
    let config = newEditorConfig()
    config.startUpFileTree.enable = true
    config.fileTree.width = 50
    let e = newEditor(config, newValidationResult())

    const
      termWidth = 200
      termHeight = 50
      # The windows start below the tab line.
      viewportHeight = termHeight - StatusLineReserve - TabLineHeight

    let win = e.activeWindow
    win.viewport.width = termWidth
    win.viewport.height = viewportHeight

    e.toggleFileTree(none(string), e.activeBuffer())

    check e.windowManager.windows.len == 2

    let ftWin = e.windowManager.windows[0]
    let edWin = e.windowManager.windows[1]

    check ftWin.viewport.width == 50
    check edWin.viewport.x == 50 + WindowSeparatorWidth
    check edWin.viewport.width == termWidth - 50 - WindowSeparatorWidth

    # No gap
    check edWin.viewport.x + edWin.viewport.width == termWidth

    # Command line row is reserved
    check ftWin.viewport.y + ftWin.viewport.height < termHeight
    check edWin.viewport.y + edWin.viewport.height < termHeight

  test "toggleFileTree closes when already open":
    ## Calling toggleFileTree when fileTree is already open should close it.
    ## Calling a third time should reopen it.
    let config = newEditorConfig()
    let e = newEditor(config, newValidationResult())

    const
      termWidth = 120
      termHeight = 40
      # The windows start below the tab line.
      viewportHeight = termHeight - StatusLineReserve - TabLineHeight

    let win = e.activeWindow
    win.viewport.width = termWidth
    win.viewport.height = viewportHeight

    # 1st call: Open fileTree
    e.toggleFileTree(none(string), e.activeBuffer())
    check e.windowManager.windows.len == 2
    check e.windowManager.windows[0].mode == EditorMode.FileTree

    # 2nd call: Should close
    e.toggleFileTree(none(string), e.activeBuffer())
    check e.windowManager.windows.len == 1

    # 3rd call: Should reopen
    e.toggleFileTree(none(string), e.activeBuffer())
    check e.windowManager.windows.len == 2
    check e.windowManager.windows[0].mode == EditorMode.FileTree

  test "toggleFileTree focuses the opened sidebar":
    let e = createTestEditor()
    let editWin = e.activeWindow
    e.toggleFileTree(none(string), e.activeBuffer())
    check e.activeWindow.isSidebar
    check e.state.mode == EditorMode.FileTree
    # Files picked in the sidebar open in the window left
    check e.sidebarTarget() == e.windowManager.windows.find(editWin)

  test "toggleFileTree with focus = false keeps the focus":
    let e = createTestEditor()
    let editWin = e.activeWindow
    e.toggleFileTree(none(string), e.activeBuffer(), focus = false)
    check e.windowManager.windows.len == 2
    check e.activeWindow == editWin

  test "Single window startup reserves command line":
    ## Without fileTree, handleStartUpWindows still reserves the command line.
    let config = newEditorConfig()
    let e = newEditor(config, newValidationResult())

    const
      termWidth = 160
      termHeight = 48
      # The windows start below the tab line.
      viewportHeight = termHeight - StatusLineReserve - TabLineHeight

    let win = e.activeWindow
    win.viewport.width = termWidth
    win.viewport.height = viewportHeight

    check e.windowManager.windows.len == 1
    check win.viewport.height == viewportHeight
    check win.viewport.y + win.viewport.height < termHeight

  test "toggleFileTree with vsplit distributes width to all windows":
    ## When 2 windows exist via vsplit, opening filetree should redistribute
    ## width across all windows, not just shrink the active one.
    let config = newEditorConfig()
    let e = newEditor(config, newValidationResult())

    const
      termWidth = 120
      termHeight = 40
      # The windows start below the tab line.
      viewportHeight = termHeight - StatusLineReserve - TabLineHeight

    let win = e.activeWindow
    win.viewport.width = termWidth
    win.viewport.height = viewportHeight

    # Create a vertical split (2 windows)
    discard e.vsplit()
    check e.windowManager.windows.len == 2

    # Open filetree
    e.toggleFileTree(none(string), e.activeBuffer())
    check e.windowManager.windows.len == 3

    let ftWin = e.windowManager.windows[0]
    let win1 = e.windowManager.windows[1]
    let win2 = e.windowManager.windows[2]

    # FileTree has fixed width
    check ftWin.mode == EditorMode.FileTree
    check ftWin.viewport.width == config.fileTree.width

    # Both editor windows should have equal width
    check win1.viewport.width == win2.viewport.width

    # No gaps: windows are contiguous
    check ftWin.viewport.x + ftWin.viewport.width + WindowSeparatorWidth ==
      win1.viewport.x
    check win1.viewport.x + win1.viewport.width + WindowSeparatorWidth == win2.viewport.x

    # Total width covers entire terminal
    check win2.viewport.x + win2.viewport.width == termWidth

  test "toggleFileTree with multiple vsplits distributes evenly":
    ## With 3 windows via vsplit, filetree should give equal width to all 3.
    let config = newEditorConfig()
    let e = newEditor(config, newValidationResult())

    const
      termWidth = 160
      termHeight = 40
      # The windows start below the tab line.
      viewportHeight = termHeight - StatusLineReserve - TabLineHeight

    let win = e.activeWindow
    win.viewport.width = termWidth
    win.viewport.height = viewportHeight

    # Create 3 editor windows
    discard e.vsplit()
    discard e.vsplit()
    check e.windowManager.windows.len == 3

    # Open filetree
    e.toggleFileTree(none(string), e.activeBuffer())
    check e.windowManager.windows.len == 4

    let ftWin = e.windowManager.windows[0]

    # FileTree has fixed width
    check ftWin.mode == EditorMode.FileTree
    check ftWin.viewport.width == config.fileTree.width

    # All 3 editor windows should have approximately equal width
    # (last window absorbs integer division remainder, so allow diff of 1)
    let edWin1 = e.windowManager.windows[1]
    let edWin2 = e.windowManager.windows[2]
    let edWin3 = e.windowManager.windows[3]
    check edWin1.viewport.width == edWin2.viewport.width
    check abs(edWin2.viewport.width - edWin3.viewport.width) <= 1

    # No gaps between filetree and first editor window
    check ftWin.viewport.x + ftWin.viewport.width + WindowSeparatorWidth ==
      edWin1.viewport.x
    check edWin1.viewport.x + edWin1.viewport.width + WindowSeparatorWidth ==
      edWin2.viewport.x

    # Last window extends to terminal edge (absorbs remainder)
    check edWin3.viewport.x + edWin3.viewport.width == termWidth

  test "toggleFileTree with hsplit spans full height and adjusts all rows":
    ## When windows are split horizontally (sp), filetree should span the full
    ## height and shrink windows in both rows.
    let config = newEditorConfig()
    let e = newEditor(config, newValidationResult())

    const
      termWidth = 120
      termHeight = 40
      # The windows start below the tab line.
      viewportHeight = termHeight - StatusLineReserve - TabLineHeight

    let win = e.activeWindow
    win.viewport.width = termWidth
    win.viewport.height = viewportHeight

    # Create a horizontal split (top and bottom)
    discard e.hsplit()
    check e.windowManager.windows.len == 2

    let topY = e.windowManager.windows[0].viewport.y
    let bottomY = e.windowManager.windows[1].viewport.y
    check topY != bottomY

    # Open filetree
    e.toggleFileTree(none(string), e.activeBuffer())
    check e.windowManager.windows.len == 3

    let ftWin = e.windowManager.windows[0]
    check ftWin.mode == EditorMode.FileTree
    check ftWin.viewport.width == config.fileTree.width

    # FileTree spans full height (top of topmost to bottom of bottommost)
    let topWin = e.windowManager.windows[1]
    let bottomWin = e.windowManager.windows[2]
    check ftWin.viewport.y == min(topWin.viewport.y, bottomWin.viewport.y)
    check ftWin.viewport.height ==
      max(
        topWin.viewport.y + topWin.viewport.height,
        bottomWin.viewport.y + bottomWin.viewport.height,
      ) - ftWin.viewport.y

    # Both editor windows should be shifted right
    check topWin.viewport.x == config.fileTree.width + WindowSeparatorWidth
    check bottomWin.viewport.x == config.fileTree.width + WindowSeparatorWidth

    # Both editor windows fill remaining width
    check topWin.viewport.x + topWin.viewport.width == termWidth
    check bottomWin.viewport.x + bottomWin.viewport.width == termWidth

  test "toggleFileTree with hsplit+vsplit adjusts all windows":
    ## Mixed splits: hsplit then vsplit in top row. FileTree should span full
    ## height and redistribute widths in both rows.
    let config = newEditorConfig()
    let e = newEditor(config, newValidationResult())

    const
      termWidth = 120
      termHeight = 40
      # The windows start below the tab line.
      viewportHeight = termHeight - StatusLineReserve - TabLineHeight

    let win = e.activeWindow
    win.viewport.width = termWidth
    win.viewport.height = viewportHeight

    # hsplit → 2 windows (top, bottom)
    discard e.hsplit()
    check e.windowManager.windows.len == 2

    # vsplit in top window → 3 windows total
    # Make top window active
    e.windowManager.activateWindow(0)
    e.syncActiveWindow()
    discard e.vsplit()
    check e.windowManager.windows.len == 3

    # Open filetree
    e.toggleFileTree(none(string), e.activeBuffer())
    check e.windowManager.windows.len == 4

    let ftWin = e.windowManager.windows[0]
    check ftWin.mode == EditorMode.FileTree
    check ftWin.viewport.width == config.fileTree.width

    # All editor windows should start after filetree
    for i in 1 ..< e.windowManager.windows.len:
      check e.windowManager.windows[i].viewport.x >=
        config.fileTree.width + WindowSeparatorWidth

    # Last window in each row extends to terminal edge
    for i in 1 ..< e.windowManager.windows.len:
      let w = e.windowManager.windows[i]
      # Check that window + anything to its right fills to termWidth
      var isLastInRow = true
      for j in 1 ..< e.windowManager.windows.len:
        if j != i and e.windowManager.windows[j].viewport.y == w.viewport.y and
            e.windowManager.windows[j].viewport.x > w.viewport.x:
          isLastInRow = false
          break
      if isLastInRow:
        check w.viewport.x + w.viewport.width == termWidth

suite "Editor - lspForcePopup":
  test "lspForcePopup routes all messages to popup with correct levels":
    let e = createTestEditor()
    e.config.notification.lspForcePopup = true

    # Simulate LSP messages via pendingMessages
    e.lsp.pendingMessages.add("[LSP Error] nim: something failed")
    e.lsp.pendingMessages.add("[LSP Warning] nim: deprecation notice")
    e.lsp.pendingMessages.add("[LSP Info] nim: server ready")
    e.lsp.pendingMessages.add("[LSP Log] nim: trace data")

    e.tick()

    check e.state.notificationPopup.queue.len == 4
    check e.state.notificationPopup.queue[0].level == nlError
    check e.state.notificationPopup.queue[1].level == nlWarning
    check e.state.notificationPopup.queue[2].level == nlInfo
    check e.state.notificationPopup.queue[3].level == nlInfo
    for item in e.state.notificationPopup.queue:
      check item.log == nlgLsp

  test "lspForcePopup disabled falls back to normal notify":
    let e = createTestEditor()
    e.config.notification.lspForcePopup = false
    e.config.notification.screenNotifications = true
    e.config.notification.lspScreenNotify = true
    e.config.notification.popupNotifications = false

    e.lsp.pendingMessages.add("[LSP Error] nim: something failed")

    e.tick()

    # Should go to statusMessage, not popup
    check e.state.notificationPopup.queue.len == 0
    check e.state.statusMessage == "[LSP Error] nim: something failed"

suite "Editor - tickLsp timed-out request cleanup":
  test "tick sweeps an abandoned timed-out request":
    let e = createTestEditor()

    # A request whose consumer stopped polling: already past its timeout and
    # never reclaimed via checkResponse/cancelRequest.
    e.lsp.service.activeRequests[42] =
      LspPendingRequest(requestId: 42, langId: "nim", startTime: 0.0, timeoutMs: 1)

    # The throttle timestamp is reset to "now" at construction, so a tick this
    # instant would be within the 1s window. Backdate it so the sweep fires.
    e.state.timing.lastLspCleanup = getMonoTime() - initDuration(seconds = 2)

    e.tick()

    check 42 notin e.lsp.service.activeRequests
    check not e.lsp.service.hasPendingRequests()

  test "tick leaves a fresh request that has not timed out":
    let e = createTestEditor()

    # A long-lived request that is nowhere near its timeout yet.
    e.lsp.service.activeRequests[7] = LspPendingRequest(
      requestId: 7, langId: "nim", startTime: epochTime(), timeoutMs: 60_000
    )
    e.state.timing.lastLspCleanup = getMonoTime() - initDuration(seconds = 2)

    e.tick()

    check 7 in e.lsp.service.activeRequests

  test "tick within the throttle window does not sweep yet":
    let e = createTestEditor()

    e.lsp.service.activeRequests[99] =
      LspPendingRequest(requestId: 99, langId: "nim", startTime: 0.0, timeoutMs: 1)
    # lastLspCleanup stays at its construction time (~now), so the throttle
    # gate should skip the sweep on this tick.

    e.tick()

    check 99 in e.lsp.service.activeRequests

suite "Editor - openFileInNewRightWindow":
  proc setupLoneFileTree(termWidth: int = 120, termHeight: int = 40): Editor =
    ## Set up an editor where the FileTree is the only window.
    let config = newEditorConfig()
    let e = newEditor(config, newValidationResult())
    e.applyStartUpScreenSize(termWidth, termHeight)

    # Open fileTree (creates [FileTree, editor])
    e.toggleFileTree(none(string), e.activeBuffer())
    doAssert e.windowManager.windows.len == 2

    # Close the editor window, leaving only the FileTree
    e.windowManager.activateWindow(1)
    discard e.closeWindow()
    doAssert e.windowManager.windows.len == 1
    doAssert e.activeWindow.mode == EditorMode.FileTree

    return e

  test "opens new window on the right of FileTree":
    const
      termWidth = 120
      termHeight = 40
    let e = setupLoneFileTree(termWidth, termHeight)
    let ftWidth = e.config.fileTree.width

    let testFile = getTempDir() / "moe_test_open_right.txt"
    writeFile(testFile, "hello right window")
    defer:
      removeFile(testFile)

    let r = e.openFileInNewRightWindow(testFile)
    check r.isOk

    check e.windowManager.windows.len == 2
    let ftWin = e.windowManager.windows[0]
    let newWin = e.windowManager.windows[1]

    check ftWin.mode == EditorMode.FileTree
    check ftWin.viewport.width == ftWidth

    check newWin.mode == EditorMode.Normal
    check newWin.viewport.x == ftWidth + WindowSeparatorWidth
    check newWin.viewport.width == termWidth - ftWidth - WindowSeparatorWidth
    check newWin.viewport.y == ftWin.viewport.y
    check newWin.viewport.height == ftWin.viewport.height

    # No gap; total width covers entire terminal
    check newWin.viewport.x + newWin.viewport.width == termWidth

    # New window is active and contains the loaded file
    check e.windowManager.activeWindowIndex == 1
    check newWin.buffer.fullPath.isSome
    check $newWin.buffer.fullPath.get == testFile

  test "reuses existing buffer when file is already loaded":
    let e = setupLoneFileTree()

    let testFile = getTempDir() / "moe_test_open_right_reuse.txt"
    writeFile(testFile, "reused")
    defer:
      removeFile(testFile)

    # Pre-load the file into the global buffer list via loadOrCreateBuffer
    # (no window created yet)
    let preloadResult = e.loadOrCreateBuffer(testFile)
    check preloadResult.isOk
    let preloadedBuffer = preloadResult.get
    let bufferCountAfterPreload = e.buffers.len

    # Opening the preloaded file should reuse the buffer, not create a new one
    let r = e.openFileInNewRightWindow(testFile)
    check r.isOk
    check e.buffers.len == bufferCountAfterPreload
    check e.activeWindow.buffer == preloadedBuffer
    check e.activeWindow.buffer.fullPath.isSome
    check $e.activeWindow.buffer.fullPath.get == testFile

  test "creates new file buffer when path does not exist":
    let e = setupLoneFileTree()

    let newPath = getTempDir() / "moe_test_open_right_new_file_does_not_exist.txt"
    # Ensure it really doesn't exist
    if fileExists(newPath):
      removeFile(newPath)
    defer:
      if fileExists(newPath):
        removeFile(newPath)

    let r = e.openFileInNewRightWindow(newPath)
    check r.isOk

    let newWin = e.windowManager.windows[1]
    check newWin.buffer.fullPath.isSome
    check $newWin.buffer.fullPath.get == newPath

  test "returns error when active window is not FileTree":
    let e = createTestEditor()
    # Default single window is Normal mode
    check e.activeWindow.mode == EditorMode.Normal

    let r = e.openFileInNewRightWindow(getTempDir() / "moe_test_open_right_not_ft.txt")
    check r.isErr
    # Still only one window
    check e.windowManager.windows.len == 1

  test "returns error when there is not enough space":
    # Make the FileTree fill the width such that no room remains for a split
    let e = setupLoneFileTree()
    let ftWin = e.activeWindow
    # Force the filetree's fixed width to equal the full viewport width so
    # there's no space left on the right
    ftWin.fixedWidth = some(ftWin.viewport.width)

    let testFile = getTempDir() / "moe_test_open_right_nospace.txt"
    writeFile(testFile, "nospace")
    defer:
      removeFile(testFile)

    let r = e.openFileInNewRightWindow(testFile)
    check r.isErr
    check e.windowManager.windows.len == 1

suite "Editor - BufferId":
  test "BufferId is unique across newly created buffers":
    let e = createTestEditor()
    let initialId = e.buffers[0].id

    let testFile = getTempDir() / "moe_test_bufferid_unique.txt"
    writeFile(testFile, "x")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    check e.activeBuffer.id != initialId

  test "bufferById returns Some for live buffer":
    let e = createTestEditor()
    let buf = e.activeBuffer()
    let opt = e.bufferById(buf.id)
    check opt.isSome
    check opt.get == buf

  test "bufferById returns None for unknown id":
    let e = createTestEditor()
    let opt = e.bufferById(BufferId(99999))
    check opt.isNone

  test "bufferIndexById returns -1 for unknown id":
    let e = createTestEditor()
    check e.bufferIndexById(BufferId(99999)) == -1

suite "Editor - :bnext / :bprev wrapping":
  test ":bnext wraps around at the end of the buffer list":
    let e = createTestEditor()
    e.keepStartBuffer()
    let f1 = getTempDir() / "moe_test_bnext_wrap1.txt"
    let f2 = getTempDir() / "moe_test_bnext_wrap2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    # Currently on f2 (index 2); :bnext should wrap to index 0
    e.switchToNextBuffer()
    check e.currentBufferIndex() == 0

  test ":bprev wraps around at the beginning of the buffer list":
    let e = createTestEditor()
    e.keepStartBuffer()
    let f1 = getTempDir() / "moe_test_bprev_wrap1.txt"
    writeFile(f1, "1")
    defer:
      removeFile(f1)

    discard e.editFile(f1)
    # Currently on f1 (index 1); switch to index 0, then bprev wraps to last
    e.switchToBufferByIndex(0)
    e.switchToPrevBuffer()
    check e.currentBufferIndex() == 1

suite "Editor - bufferIdIndex synchronization":
  test "addBuffer registers the buffer in bufferIdIndex":
    let e = createTestEditor()
    let initialLen = e.buffers.len

    let buf = newTextBuffer()
    e.addBuffer(buf)

    check e.buffers.len == initialLen + 1
    check e.bufferIdIndex.hasKey(buf.id)
    check e.bufferIdIndex[buf.id] == buf

  test "deleteBufferAt drops the buffer from bufferIdIndex":
    let e = createTestEditor()
    let buf = newTextBuffer()
    e.addBuffer(buf)
    let bufId = buf.id
    let idx = e.bufferIndexById(bufId)
    check idx >= 0

    e.deleteBufferAt(idx)

    check not e.bufferIdIndex.hasKey(bufId)
    check e.bufferById(bufId).isNone

  test "deleteBufferAt drops the buffer's jumps and stops following its edits":
    let e = createTestEditor()
    let buf = newTextBuffer("0\n1\n2\n3\n4")
    e.addBuffer(buf)
    let kept = JumpPosition(bufferId: e.buffers[0].id, line: 0)
    e.state.jumpList = initJumpList(@[JumpPosition(bufferId: buf.id, line: 3), kept])

    check buf.deleteLine(0).isOk
    check e.state.jumpList.list[0].line == 2

    e.deleteBufferAt(e.bufferIndexById(buf.id))
    check e.state.jumpList.list == @[kept]
    check buf.deleteLine(0).isOk
    check e.state.jumpList.list == @[kept]

  test "newEditor initializes bufferIdIndex with the initial buffer":
    let e = createTestEditor()
    check e.bufferIdIndex.len == e.buffers.len
    check e.bufferIdIndex.hasKey(e.buffers[0].id)
    check e.bufferIdIndex[e.buffers[0].id] == e.buffers[0]

  test "bufferIdIndex stays consistent after editFile + delete cycle":
    let e = createTestEditor()
    e.keepStartBuffer()
    let testFile = getTempDir() / "moe_test_bufferIdIndex_cycle.txt"
    writeFile(testFile, "x")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    check e.bufferIdIndex.len == e.buffers.len
    let openedId = e.buffers[1].id
    check e.bufferIdIndex.hasKey(openedId)

    e.deleteBufferAt(1)
    check e.bufferIdIndex.len == e.buffers.len
    check not e.bufferIdIndex.hasKey(openedId)

  test "deleteBufferAt sends LSP didClose so re-open doesn't collide":
    # Regression: bdelete left the path tracked, duplicating didOpen.
    # Unstartable server tracks the document without a worker.
    let config = newEditorConfig()
    config.lsp.servers["txtlang"] =
      LspServerConfig(command: "moe-no-such-language-server", extensions: @["txt"])
    let e = newEditor(config, newValidationResult())
    e.lsp.setEnabled(true)
    let testFile = getTempDir() / "moe_test_bdelete_lsp_close.txt"
    writeFile(testFile, "x")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    check e.lsp.sentDocumentVersion(fullName(testFile).get).isSome

    let idx = e.findBufferByPath(testFile)
    check idx >= 0
    e.deleteBufferAt(idx)

    check e.lsp.sentDocumentVersion(fullName(testFile).get).isNone

  test "bufferById returns the same TextBuffer as a linear scan":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_bufferById_match.txt"
    writeFile(testFile, "x")
    defer:
      removeFile(testFile)

    discard e.editFile(testFile)
    for buf in e.buffers:
      let opt = e.bufferById(buf.id)
      check opt.isSome
      check opt.get == buf

suite "Editor - BufferManager delete moves the active window off the buffer":
  test "the active window moves off the deleted buffer's id":
    # Regression: hrBufferManagerDeleteBuffer used to leave the window on the
    # deleted BufferId, which Ctrl-o/Ctrl-i compare against.
    let e = createTestEditor()
    e.keepStartBuffer()
    let f1 = getTempDir() / "moe_test_bmgrdel_currentid_1.txt"
    let f2 = getTempDir() / "moe_test_bmgrdel_currentid_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    # e.buffers = [initial, f1, f2], active = f2
    let f2Id = e.buffers[2].id

    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: f2Id)
    discard e.processResult(r, e.activeBuffer())

    check e.bufferById(f2Id).isNone # buffer is gone
    check e.activeWindow.shownBufferId != f2Id # and the anchor moved off it
    check e.bufferById(e.activeWindow.shownBufferId).isSome # to a live buffer

  test "the active window is left alone when a non-current buffer is deleted":
    let e = createTestEditor()
    e.keepStartBuffer()
    let f1 = getTempDir() / "moe_test_bmgrdel_unrelated_1.txt"
    let f2 = getTempDir() / "moe_test_bmgrdel_unrelated_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    let f1Id = e.buffers[1].id
    let f2Id = e.buffers[2].id

    # Delete f1, which the window does not show
    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: f1Id)
    discard e.processResult(r, e.activeBuffer())

    check e.bufferById(f1Id).isNone
    check e.activeWindow.shownBufferId == f2Id # unchanged

  test "refusing to delete the last buffer fails the command":
    let e = createTestEditor()
    require e.buffers.len == 1
    let onlyId = e.buffers[0].id
    let beeps = e.state.beepCount

    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: onlyId)
    discard e.processResult(r, e.activeBuffer())

    check e.bufferById(onlyId).isSome
    check e.state.statusMessage == "Cannot delete the last buffer"
    check e.state.beepCount == beeps + 1

suite "Editor - BufferManager delete refuses a modified buffer":
  test "D keeps a buffer with unsaved changes as :bd does":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bmgrdel_modified_1.txt"
    let f2 = getTempDir() / "moe_test_bmgrdel_modified_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    let f1Buf = e.buffers[1]
    discard f1Buf.insertText(BufferPosition(line: 0, column: 1), "x")
    require f1Buf.isModified
    let bufferCount = e.buffers.len

    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: f1Buf.id)
    discard e.processResult(r, e.activeBuffer())

    check e.bufferById(f1Buf.id).isSome
    check e.buffers.len == bufferCount
    check e.state.statusMessage ==
      "No write since last change (use :bd! " & $f1Buf.id.int & " to override)"

  test "the list keeps the refused entry":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bmgrdel_modified_list.txt"
    writeFile(f1, "1")
    defer:
      removeFile(f1)

    discard e.editFile(f1)
    let f1Buf = e.activeBuffer()
    discard f1Buf.insertText(BufferPosition(line: 0, column: 1), "x")
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      EditorMode.BufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    let listBefore = e.activeWindow.buffer.getTextString

    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: f1Buf.id)
    discard e.processResult(r, e.activeBuffer())

    check e.activeWindow.modeState.kind == mskBufferManager
    check e.activeWindow.buffer.getTextString == listBefore
    check e.activeWindow.tabBufferId == f1Buf.id

suite "Editor - :bdelete closes the windows showing the buffer, as Vim":
  proc openNew(e: Editor): BufferId =
    check e.enew().isOk
    e.activeWindow.tabBufferId

  proc show(e: Editor, id: BufferId) =
    check e.switchToBuffer($id.int)
    require e.activeWindow.tabBufferId == id

  proc jumpsTo(ids: openArray[BufferId], index = -1): JumpListState =
    var list: seq[JumpPosition]
    for id in ids:
      list.add JumpPosition(bufferId: id)
    initJumpList(list, index)

  proc setJumps(e: Editor, ids: openArray[BufferId], index = -1) =
    e.state.jumpList = jumpsTo(ids, index)

  proc fourBuffers(e: Editor): array[4, BufferId] =
    e.keepStartBuffer()
    result[0] = e.activeWindow.tabBufferId
    for i in 1 .. 3:
      result[i] = e.openNew()

  test "shows the most recent buffer of the jump list":
    # Vim 9.2: :e a b c d, :b a, :b c, :bd shows a
    let e = createTestEditor()
    let (a, b, c, d) = block:
      let ids = e.fourBuffers()
      (ids[0], ids[1], ids[2], ids[3])
    e.show(c)
    e.setJumps([a, b, c, d, a])
    check e.deleteCurrentBuffer().isOk
    check e.bufferById(c).isNone
    check e.activeWindow.tabBufferId == a

  test "after :e and :b, shows the buffer left most recently":
    # Vim 9.2: :e a b c d, :b a, :b c, :bd shows a; then :bd shows d
    let e = createTestEditor()
    let ids = e.fourBuffers()
    e.show(ids[0])
    e.show(ids[2])
    check e.deleteCurrentBuffer().isOk
    check e.activeWindow.tabBufferId == ids[0]

  test "passes over the deleted buffer and gone ones in the jump list":
    # Vim 9.2: :e a b c d, :b b, :bd shows d
    let e = createTestEditor()
    let ids = e.fourBuffers()
    e.show(ids[1])
    e.setJumps([ids[0], ids[2], ids[3], BufferId(99999), ids[1]])
    check e.deleteCurrentBuffer().isOk
    check e.activeWindow.tabBufferId == ids[3]

  test "without a jump shows the next buffer by number, else the previous":
    let e = createTestEditor()
    let ids = e.fourBuffers()
    e.show(ids[1])
    e.setJumps([])
    check e.deleteCurrentBuffer().isOk
    check e.activeWindow.tabBufferId == ids[2]
    e.show(ids[3])
    check e.deleteCurrentBuffer().isOk
    check e.activeWindow.tabBufferId == ids[2]

  test "going back in the jump list, older entries come first, then newer":
    let e = createTestEditor()
    let ids = e.fourBuffers()
    e.show(ids[3])
    e.setJumps([ids[1], ids[3], ids[2]], index = 1)
    check e.deleteCurrentBuffer().isOk
    check e.activeWindow.tabBufferId == ids[1]
    e.show(ids[2])
    e.setJumps([ids[2], ids[2], ids[0]], index = 1)
    check e.deleteCurrentBuffer().isOk
    check e.activeWindow.tabBufferId == ids[0]

  test "picks from the jump list of the window left on it":
    # Vim 9.2: :e a b c, :split, :e d, :b c, then :bd shows b from the new
    # window (the one left has [a, b]), d from the old one
    for fromNew in [true, false]:
      let e = createTestEditor()
      let ids = e.fourBuffers()
      e.show(ids[2])
      let oldWin = e.activeWindow
      check e.vsplit().isOk
      let newWin = e.activeWindow
      require newWin != oldWin
      newWin.jumps = jumpsTo([ids[0], ids[1], ids[2], ids[3]])
      oldWin.jumps = jumpsTo([ids[0], ids[1]])
      if not fromNew:
        e.windowManager.activateWindow(e.windowManager.windows.find(oldWin))
        e.syncActiveWindow()
      check e.deleteCurrentBuffer().isOk
      check e.windowManager.windows.len == 1
      check e.activeWindow == (if fromNew: oldWin else: newWin)
      check e.activeWindow.tabBufferId == (if fromNew: ids[1] else: ids[3])

  test "closes the other windows showing it and keeps the last one":
    let e = createTestEditor()
    e.keepStartBuffer()
    let a = e.activeWindow.tabBufferId
    let b = e.openNew()
    check e.vsplit().isOk
    check e.vsplit().isOk
    require e.windowManager.windows.len == 3
    for win in e.windowManager.windows:
      require win.tabBufferId == b
    check e.deleteCurrentBuffer().isOk
    check e.windowManager.windows.len == 1
    check e.activeWindow.tabBufferId == a

  test "the focus goes where closing the active window sends it":
    let e = createTestEditor()
    e.keepStartBuffer()
    let a = e.activeWindow.tabBufferId
    let b = e.openNew()
    let left = e.activeWindow
    check e.vsplit().isOk
    let right = e.activeWindow
    require right != left
    e.windowManager.activateWindow(e.windowManager.windows.find(left))
    e.syncActiveWindow()
    e.show(a)
    e.windowManager.activateWindow(e.windowManager.windows.find(right))
    e.syncActiveWindow()
    require e.activeWindow.tabBufferId == b
    check e.deleteCurrentBuffer().isOk
    check e.windowManager.windows.len == 1
    check e.activeWindow == left
    check e.activeWindow.tabBufferId == a

  test "deleting what another window shows closes it and keeps the focus":
    let e = createTestEditor()
    e.keepStartBuffer()
    let a = e.activeWindow.tabBufferId
    let b = e.openNew()
    check e.vsplit().isOk
    let active = e.activeWindow
    e.show(a)
    check e.deleteBufferByArg($b.int).isOk
    check e.bufferById(b).isNone
    check e.windowManager.windows.len == 1
    check e.activeWindow == active
    check e.activeWindow.tabBufferId == a

  test "deleting the last buffer keeps the active window for a new one":
    let e = createTestEditor()
    let a = e.activeWindow.tabBufferId
    check e.vsplit().isOk
    let active = e.activeWindow
    check e.deleteCurrentBuffer().isOk
    check e.windowManager.windows.len == 1
    check e.activeWindow == active
    check e.bufferById(a).isNone
    check e.activeBuffer().fullPath.isNone

  test "a viewer over the buffer stays and resumes on another":
    let e = createTestEditor()
    e.keepStartBuffer()
    let a = e.activeWindow.tabBufferId
    let b = e.openNew()
    check e.vsplit().isOk
    let active = e.activeWindow
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      EditorMode.BufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    require active.viewerEntry.isSome
    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: b)
    discard e.processResult(r, e.activeBuffer())
    check e.bufferById(b).isNone
    check e.windowManager.windows.len == 1
    check e.activeWindow == active
    check e.activeWindow.modeState.kind == mskBufferManager
    check e.activeWindow.tabBufferId == a

  test "the FileTree is not left alone":
    let e = createTestEditor()
    e.keepStartBuffer()
    let a = e.activeWindow.tabBufferId
    discard e.openNew()
    e.toggleFileTree(none(string), e.activeBuffer())
    require e.windowManager.windows.len == 2
    for i, win in e.windowManager.windows:
      if not win.isSidebar:
        e.windowManager.activateWindow(i)
    e.syncActiveWindow()
    check e.deleteCurrentBuffer().isOk
    check e.windowManager.windows.len == 2
    check e.activeWindow.tabBufferId == a

suite "Editor - :bdelete (deleteCurrentBuffer)":
  test "switches the active window to a survivor when other buffers exist":
    # Regression: :bd used to call closeWindow, closing the window even when
    # other buffers were still in the buffer list.
    let e = createTestEditor()
    e.keepStartBuffer()
    let f1 = getTempDir() / "moe_test_bd_multi_1.txt"
    let f2 = getTempDir() / "moe_test_bd_multi_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    # e.buffers = [initial, f1, f2], active window shows f2
    check e.buffers.len == 3
    let f2Id = e.activeBuffer().id
    let windowCountBefore = e.windowManager.windows.len

    check e.deleteCurrentBuffer().isOk

    check e.windowManager.windows.len == windowCountBefore # window stays open
    check e.buffers.len == 2 # f2 removed from the buffer list
    check e.bufferById(f2Id).isNone
    check e.activeBuffer().id != f2Id # active window moved to another buffer

  test "refuses a modified buffer without force":
    let e = createTestEditor()
    let originalId = e.activeBuffer().id
    discard e.activeBuffer().insertText(BufferPosition(line: 0, column: 0), "x")

    let refused = e.deleteCurrentBuffer()

    check refused.isErr
    check refused.error == "No write since last change (add ! to override)"
    check e.bufferById(originalId).isSome

    check e.deleteCurrentBuffer(force = true).isOk

    check e.bufferById(originalId).isNone

  test "replaces the last buffer with a fresh [No Name] enew buffer":
    let e = createTestEditor()
    # The initial editor has exactly one buffer
    check e.buffers.len == 1
    let originalId = e.activeBuffer().id

    check e.deleteCurrentBuffer().isOk

    check e.windowManager.windows.len == 1 # window stays open
    check e.buffers.len == 1 # enew added a replacement
    check e.bufferById(originalId).isNone
    check e.activeBuffer().id != originalId
    check e.activeBuffer().fullPath.isNone # [No Name]

  test "closes the window and leaves another showing a different buffer untouched":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bd_otherwin_1.txt"
    let f2 = getTempDir() / "moe_test_bd_otherwin_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.vsplit() # active becomes a new window
    discard e.editFile(f2) # active window switches to f2
    check e.windowManager.windows.len == 2
    let f2Id = e.activeBuffer().id

    # Find the non-active window; it must not be on f2 for this test to mean
    # anything.
    let activeIdx = e.windowManager.activeWindowIndex
    let otherIdx = if activeIdx == 0: 1 else: 0
    let otherBufferRef = e.windowManager.windows[otherIdx].buffer
    check otherBufferRef.id != f2Id

    let otherWindow = e.windowManager.windows[otherIdx]

    check e.deleteCurrentBuffer().isOk

    check e.windowManager.windows.len == 1
    check e.bufferById(f2Id).isNone
    check e.activeWindow == otherWindow
    check otherWindow.buffer == otherBufferRef # untouched

  test "keeps one of the windows showing the deleted buffer, on a survivor":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bd_shared_1.txt"
    let f2 = getTempDir() / "moe_test_bd_shared_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    discard e.vsplit()
    discard e.editFile(f2)
    # After this sequence both windows display the same f2 TextBuffer
    # (`editFile` reuses the existing buffer entry by path).
    check e.windowManager.windows.len == 2
    let f2Id = e.activeBuffer().id
    check e.windowManager.windows[0].buffer.id == f2Id
    check e.windowManager.windows[1].buffer.id == f2Id

    check e.deleteCurrentBuffer().isOk

    check e.bufferById(f2Id).isNone
    check e.windowManager.windows.len == 1
    check e.activeBuffer().id != f2Id

  test "moves the active window off the deleted buffer's id":
    # Mirrors the BufferManager-delete regression: a window left on it
    # mis-routes the Jump List (Ctrl-o/Ctrl-i).
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bd_currentid_1.txt"
    let f2 = getTempDir() / "moe_test_bd_currentid_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    let f2Id = e.activeBuffer().id
    check e.activeWindow.shownBufferId == f2Id

    check e.deleteCurrentBuffer().isOk

    check e.bufferById(f2Id).isNone
    check e.activeWindow.shownBufferId != f2Id
    check e.bufferById(e.activeWindow.shownBufferId).isSome

  test "processResult(hrBufferDelete) routes through deleteCurrentBuffer":
    # Regression: hrBufferDelete used to call closeWindow() directly.
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bd_wired_1.txt"
    let f2 = getTempDir() / "moe_test_bd_wired_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    let f2Id = e.activeBuffer().id
    let windowCountBefore = e.windowManager.windows.len

    let r = HandlerResult(kind: hrBufferDelete, forceBufferDelete: false)
    discard e.processResult(r, e.activeBuffer())

    check e.windowManager.windows.len == windowCountBefore # window NOT closed
    check e.bufferById(f2Id).isNone
    check e.activeBuffer().id != f2Id

suite "Editor - :bd with a buffer argument":
  test "deletes a buffer by number without moving the active window":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bd_arg_num_1.txt"
    let f2 = getTempDir() / "moe_test_bd_arg_num_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    let f1Id = e.activeBuffer().id
    discard e.editFile(f2)
    let f2Id = e.activeBuffer().id

    let deleted = e.deleteBufferByArg($f1Id.int)

    check deleted.isOk
    check e.bufferById(f1Id).isNone
    check e.bufferById(f2Id).isSome
    check e.activeBuffer().id == f2Id
    check e.windowManager.windows.len == 1

  test "deletes a buffer by name":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bd_arg_name.txt"
    let f2 = getTempDir() / "moe_test_bd_arg_name_keep.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    let f1Id = e.activeBuffer().id
    discard e.editFile(f2)
    let f2Id = e.activeBuffer().id

    let deleted = e.deleteBufferByArg("moe_test_bd_arg_name.txt")

    check deleted.isOk
    check e.bufferById(f1Id).isNone
    check e.activeBuffer().id == f2Id

  test "takes the window in Visual on the buffer out of Visual":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bd_arg_visual_1.txt"
    let f2 = getTempDir() / "moe_test_bd_arg_visual_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f2)
    discard e.editFile(f1)
    let f1Id = e.activeBuffer().id
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 0)
    )

    check e.deleteBufferByArg($f1Id.int).isOk

    check e.state.mode == EditorMode.Normal
    check not e.state.visualSelection.active

  test "deleting the active buffer by number switches to a survivor":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bd_arg_active_1.txt"
    let f2 = getTempDir() / "moe_test_bd_arg_active_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    let f2Id = e.activeBuffer().id

    check e.deleteBufferByArg($f2Id.int).isOk

    check e.bufferById(f2Id).isNone
    check e.activeBuffer().id != f2Id

  test "refuses a modified buffer by argument without force":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bd_arg_modified_1.txt"
    let f2 = getTempDir() / "moe_test_bd_arg_modified_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    let f1Id = e.activeBuffer().id
    discard e.editFile(f2)

    let f1Buffer = e.bufferById(f1Id).get
    discard f1Buffer.insertText(BufferPosition(line: 0, column: 0), "x")

    let refused = e.deleteBufferByArg($f1Id.int)
    check refused.isErr
    check refused.error == "No write since last change (add ! to override)"
    check e.bufferById(f1Id).isSome

    check e.deleteBufferByArg($f1Id.int, force = true).isOk
    check e.bufferById(f1Id).isNone

  test "reports E86 for an unknown number and E94 for an unknown name":
    let e = createTestEditor()
    let unknown = $(e.buffers[0].id.int + 1000)

    let byNumber = e.deleteBufferByArg(unknown)
    check byNumber.isErr
    check byNumber.error == "E86: Buffer " & unknown & " does not exist"

    let byName = e.deleteBufferByArg("nonexistent_file.txt")
    check byName.isErr
    check byName.error == "E94: No matching buffer for nonexistent_file.txt"

  test "reports E93 and keeps both buffers when two names tie":
    let e = createTestEditor()
    let d1 = getTempDir() / "moe_test_bd_arg_tie_a"
    let d2 = getTempDir() / "moe_test_bd_arg_tie_b"
    createDir(d1)
    createDir(d2)
    let f1 = d1 / "main.nim"
    let f2 = d2 / "main.nim"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeDir(d1)
      removeDir(d2)

    discard e.editFile(f1)
    let f1Id = e.activeBuffer().id
    discard e.editFile(f2)
    let f2Id = e.activeBuffer().id

    let exact = e.deleteBufferByArg("main.nim")
    check exact.isErr
    check exact.error == "E93: More than one match for main.nim"

    let partial = e.deleteBufferByArg("moe_test_bd_arg_tie")
    check partial.isErr
    check partial.error == "E93: More than one match for moe_test_bd_arg_tie"

    check e.bufferById(f1Id).isSome
    check e.bufferById(f2Id).isSome

    check not e.switchToBuffer("main.nim")
    check e.activeBuffer().id == f2Id
    check e.state.statusMessage == "E93: More than one match for main.nim"

  test "a relative tail picks the buffer it ends":
    let e = createTestEditor()
    let d = getTempDir() / "moe_test_bd_arg_tail"
    createDir(d / "src")
    createDir(d / "test" / "src")
    defer:
      removeDir(d)
    let outer = d / "src" / "main.nim"
    let inner = d / "test" / "src" / "main.nim"
    writeFile(outer, "")
    writeFile(inner, "")

    discard e.editFile(outer)
    let outerId = e.activeBuffer().id
    discard e.editFile(inner)
    let innerId = e.activeBuffer().id

    check e.deleteBufferByArg("test/src/main.nim").isOk
    check e.bufferById(innerId).isNone
    check e.bufferById(outerId).isSome

  test "a stricter attempt settles a looser tie":
    let e = createTestEditor()
    let d = getTempDir() / "moe_test_bd_arg_rank"
    createDir(d)
    defer:
      removeDir(d)
    let partial1 = d / "a.rank.nim.bak"
    let partial2 = d / "b.rank.nim.bak"
    let exact = d / "rank.nim"
    for f in [partial1, partial2, exact]:
      writeFile(f, "")

    discard e.editFile(partial1)
    let partial1Id = e.activeBuffer().id
    discard e.editFile(partial2)
    let partial2Id = e.activeBuffer().id
    discard e.editFile(exact)
    let exactId = e.activeBuffer().id

    check e.deleteBufferByArg("rank.nim").isOk
    check e.bufferById(exactId).isNone
    check e.bufferById(partial1Id).isSome
    check e.bufferById(partial2Id).isSome

  test "a prefix of the short name under cwd settles a substring tie":
    let e = createTestEditor()
    let d = getTempDir() / "moe_test_bd_arg_prefix"
    createDir(d)
    let saved = getCurrentDir()
    setCurrentDir(d)
    defer:
      setCurrentDir(saved)
      removeDir(d)
    writeFile(d / "domain.nim", "")
    writeFile(d / "main.nim", "")

    discard e.editFile(d / "domain.nim")
    let domainId = e.activeBuffer().id
    discard e.editFile(d / "main.nim")
    let mainId = e.activeBuffer().id

    check e.deleteBufferByArg("mai").isOk
    check e.bufferById(mainId).isNone
    check e.bufferById(domainId).isSome

  test "the whole short name under cwd beats the same name deeper down":
    let e = createTestEditor()
    let d = getTempDir() / "moe_test_bd_arg_short"
    createDir(d / "test")
    let saved = getCurrentDir()
    setCurrentDir(d)
    defer:
      setCurrentDir(saved)
      removeDir(d)
    writeFile(d / "main.nim", "")
    writeFile(d / "test" / "main.nim", "")

    discard e.editFile(d / "test" / "main.nim")
    let deepId = e.activeBuffer().id
    discard e.editFile(d / "main.nim")
    let topId = e.activeBuffer().id

    check e.deleteBufferByArg("main.nim").isOk
    check e.bufferById(topId).isNone
    check e.bufferById(deepId).isSome

  test "a filename outside cwd settles a suffix tie":
    let e = createTestEditor()
    let d = getTempDir() / "moe_test_bd_arg_outside"
    createDir(d)
    defer:
      removeDir(d)
    writeFile(d / "domain.nim", "")
    writeFile(d / "main.nim", "")

    discard e.editFile(d / "domain.nim")
    let domainId = e.activeBuffer().id
    discard e.editFile(d / "main.nim")
    let mainId = e.activeBuffer().id

    check e.deleteBufferByArg("main.nim").isOk
    check e.bufferById(mainId).isNone
    check e.bufferById(domainId).isSome

  test "a buffer reached through a symlink is the same file":
    let e = createTestEditor()
    let d = getTempDir() / "moe_test_bd_arg_link"
    createDir(d / "real")
    defer:
      removeDir(d)
    writeFile(d / "real" / "a.nim", "")
    createSymlink(d / "real", d / "link")

    discard e.editFile(d / "real" / "a.nim")
    let realId = e.activeBuffer().id
    let twin = newTextBuffer("")
    twin.takeName(d / "link" / "a.nim")
    e.addBuffer(twin)

    let resolved = e.resolveBufferArg("a.nim")
    check resolved.isOk
    check resolved.get == realId

  test "two buffers of one file are one match":
    let e = createTestEditor()
    let f = getTempDir() / "moe_test_bd_arg_same.txt"
    writeFile(f, "")
    defer:
      removeFile(f)

    discard e.editFile(f)
    let firstId = e.activeBuffer().id
    let twin = newTextBuffer("")
    twin.takeName(getTempDir() / "." / "moe_test_bd_arg_same.txt")
    e.addBuffer(twin)

    let resolved = e.resolveBufferArg("moe_test_bd_arg_same.txt")
    check resolved.isOk
    check resolved.get == firstId

  test "processResult(hrBufferDelete) deletes the named buffer":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bd_arg_wired_1.txt"
    let f2 = getTempDir() / "moe_test_bd_arg_wired_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    let f1Id = e.activeBuffer().id
    discard e.editFile(f2)
    let f2Id = e.activeBuffer().id

    let r = HandlerResult(
      kind: hrBufferDelete, forceBufferDelete: false, deleteBufferArg: $f1Id.int
    )
    discard e.processResult(r, e.activeBuffer())

    check e.bufferById(f1Id).isNone
    check e.activeBuffer().id == f2Id

  test "processResult(hrBufferDelete) surfaces a refusal as a status message":
    let e = createTestEditor()
    let unknown = $(e.buffers[0].id.int + 1000)

    let r = HandlerResult(
      kind: hrBufferDelete, forceBufferDelete: false, deleteBufferArg: unknown
    )
    discard e.processResult(r, e.activeBuffer())

    check e.state.statusMessage == "E86: Buffer " & unknown & " does not exist"

suite "Editor - BackupManager <-> DiffViewer round-trip":
  # Regression: opening a diff from the backup manager overwrote the window's
  # modeState with the DiffViewer variant, and quitting the diff reset it to
  # mskNone instead of restoring the BackupManagerState. The dispatcher then
  # rejected every key in "BackupManager" mode ("state not initialized"),
  # leaving the manager inoperable. Suspending/resuming the mode fixes this.
  test "quitting the diff restores an operable backup manager":
    let e = createTestEditor()
    let sourceFile = getTempDir() / "moe_test_bk_diff_src.txt"
    let backupFile = getTempDir() / "moe_test_bk_diff_bak.txt"
    writeFile(sourceFile, "line1\nline2\n")
    writeFile(backupFile, "line1\nchanged\n")
    defer:
      removeFile(sourceFile)
      removeFile(backupFile)

    let bkState = BackupManagerState(
      items: @[BackupEntry(filename: "bak", timestamp: now(), fullPath: backupFile)],
      selectedIndex: 0,
      sourceFilePath: sourceFile,
    )
    let win = e.activeWindow
    win.mode = EditorMode.BackupManager
    e.setMode(EditorMode.BackupManager)
    win.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)

    # Open the diff for the selected backup.
    discard e.processResult(
      HandlerResult(kind: hrBackupManagerOpenDiff, diffBackupIndex: 0), e.activeBuffer()
    )
    check win.mode == EditorMode.DiffViewer
    check win.modeState.kind == mskDiffViewer

    # Simulate scrolling deep into a long diff: the cursor/viewport sit far past
    # the short backup-list buffer's length.
    win.cursor.line = 50
    win.cursor.column = 3
    win.viewport.topLine = 40
    win.viewport.leftCell = 5
    let diffView = win.buffer

    # Quit the diff: must land back on the *same* backup manager state. The
    # selectedIndex carried by that state is what places the cursor at render
    # time (syncSelectionCursor), so restoring the exact bkState ref is the
    # meaningful guarantee here; the post-quit `cursor` is a pre-render reset
    # the user never observes. processResult also drops the diff's stale scroll
    # position by resetting the viewport to the top.
    discard e.processResult(HandlerResult(kind: hrDiffViewerQuit), e.activeBuffer())
    check win.mode == EditorMode.BackupManager
    check win.modeState.kind == mskBackupManager
    check win.modeState.backupManager == bkState
    check win.buffer != diffView
    check win.viewport.topLine == 0
    check win.viewport.leftCell == 0

suite "Editor - BackupManager restore failure":
  test "refuses a clean restore when the current file cannot be snapshotted":
    let e = createTestEditor()
    let
      sourceFile = getTempDir() / "moe_test_backup_restore_clean_unreadable.txt"
      backupFile = getTempDir() / "moe_test_backup_restore_clean_unreadable.bak"
    if fileExists(sourceFile):
      removeFile(sourceFile)
    if fileExists(backupFile):
      removeFile(backupFile)
    writeFile(sourceFile, "original content")
    writeFile(backupFile, "restored content")
    defer:
      setFilePermissions(sourceFile, {fpUserRead, fpUserWrite})
      if fileExists(sourceFile):
        removeFile(sourceFile)
      if fileExists(backupFile):
        removeFile(backupFile)

    check e.editFile(sourceFile).isOk
    # Too long a name to make, which only the safety backup itself finds out.
    e.config.autoBackup.backupDir = some(getTempDir() / repeat('x', 300))
    let sourceBuffer = e.activeBuffer()
    let win = e.activeWindow
    let bkState = BackupManagerState(
      items: @[BackupEntry(filename: "backup", timestamp: now(), fullPath: backupFile)],
      selectedIndex: 0,
      sourceFilePath: sourceFile,
    )

    # The buffer remains clean while the on-disk file is changed externally.
    writeFile(sourceFile, "external content")
    setFilePermissions(sourceFile, {fpUserWrite})
    # Re-baseline so the write gate does not refuse before the snapshot is tried.
    sourceBuffer.noteFileStamp(sourceFile)
    var canRead = true
    try:
      discard readFile(sourceFile)
    except CatchableError:
      canRead = false
    if canRead:
      setFilePermissions(sourceFile, {fpUserRead, fpUserWrite})
      skip()
    else:
      win.setTab(newTextBuffer("backup list"))
      win.mode = EditorMode.BackupManager
      e.setMode(EditorMode.BackupManager)
      win.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)

      let result = e.processResult(
        HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: 0),
        e.activeBuffer(),
      )

      check result == true
      check sourceBuffer.getTextString == "original content"
      check e.state.statusMessage.contains("safely")

      setFilePermissions(sourceFile, {fpUserRead, fpUserWrite})
      check readFile(sourceFile) == "external content"

  test "refuses a dirty restore when the current file cannot be snapshotted":
    let e = createTestEditor()
    let
      sourceFile = getTempDir() / "moe_test_backup_restore_dirty_unreadable.txt"
      backupFile = getTempDir() / "moe_test_backup_restore_dirty_unreadable.bak"
    if fileExists(sourceFile):
      removeFile(sourceFile)
    if fileExists(backupFile):
      removeFile(backupFile)
    writeFile(sourceFile, "original content")
    writeFile(backupFile, "restored content")
    defer:
      setFilePermissions(sourceFile, {fpUserRead, fpUserWrite})
      if fileExists(sourceFile):
        removeFile(sourceFile)
      if fileExists(backupFile):
        removeFile(backupFile)

    check e.editFile(sourceFile).isOk
    let sourceBuffer = e.activeBuffer()
    discard sourceBuffer.insertText(BufferPosition(line: 0, column: 0), "unsaved ")
    let win = e.activeWindow
    let bkState = BackupManagerState(
      items: @[BackupEntry(filename: "backup", timestamp: now(), fullPath: backupFile)],
      selectedIndex: 0,
      sourceFilePath: sourceFile,
    )

    setFilePermissions(sourceFile, {fpUserWrite})
    var canRead = true
    try:
      discard readFile(sourceFile)
    except CatchableError:
      canRead = false
    if canRead:
      setFilePermissions(sourceFile, {fpUserRead, fpUserWrite})
      skip()
    else:
      win.setTab(newTextBuffer("backup list"))
      win.mode = EditorMode.BackupManager
      e.setMode(EditorMode.BackupManager)
      win.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)

      let result = e.processResult(
        HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: 0),
        e.activeBuffer(),
      )

      check result == true
      check sourceBuffer.getTextString == "unsaved original content"
      check e.state.statusMessage.contains("safely")

      setFilePermissions(sourceFile, {fpUserRead, fpUserWrite})
      check readFile(sourceFile) == "original content"

  test "rolls back when a dirty buffer safety backup fails":
    let e = createTestEditor()
    let
      sourceFile = getTempDir() / "moe_test_backup_restore_dirty_backup_failure.txt"
      backupFile = getTempDir() / "moe_test_backup_restore_dirty_backup_failure.bak"
    if fileExists(sourceFile):
      removeFile(sourceFile)
    if fileExists(backupFile):
      removeFile(backupFile)
    writeFile(sourceFile, "original content")
    writeFile(backupFile, "restored content")
    defer:
      if fileExists(sourceFile):
        removeFile(sourceFile)
      if fileExists(backupFile):
        removeFile(backupFile)

    check e.editFile(sourceFile).isOk
    # Too long a name to make, which only the safety backup itself finds out.
    e.config.autoBackup.backupDir = some(getTempDir() / repeat('x', 300))
    let sourceBuffer = e.activeBuffer()
    discard sourceBuffer.insertText(BufferPosition(line: 0, column: 0), "unsaved ")
    let win = e.activeWindow
    let bkState = BackupManagerState(
      items: @[BackupEntry(filename: "backup", timestamp: now(), fullPath: backupFile)],
      selectedIndex: 0,
      sourceFilePath: sourceFile,
    )

    win.setTab(newTextBuffer("backup list"))
    win.mode = EditorMode.BackupManager
    e.setMode(EditorMode.BackupManager)
    win.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)

    let result = e.processResult(
      HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: 0),
      e.activeBuffer(),
    )

    check result == true
    check sourceBuffer.getTextString == "unsaved original content"
    check e.state.statusMessage.contains("preserve unsaved changes")
    check readFile(sourceFile) == "original content"
    check not sourceBuffer.isExternallyModified()

  test "rolls back when a clean buffer safety backup fails":
    let e = createTestEditor()
    let
      sourceFile = getTempDir() / "moe_test_backup_restore_clean_backup_failure.txt"
      backupFile = getTempDir() / "moe_test_backup_restore_clean_backup_failure.bak"
    if fileExists(sourceFile):
      removeFile(sourceFile)
    if fileExists(backupFile):
      removeFile(backupFile)
    writeFile(sourceFile, "original content")
    writeFile(backupFile, "restored content")
    defer:
      if fileExists(sourceFile):
        removeFile(sourceFile)
      if fileExists(backupFile):
        removeFile(backupFile)

    check e.editFile(sourceFile).isOk
    # Too long a name to make, which only the safety backup itself finds out.
    e.config.autoBackup.backupDir = some(getTempDir() / repeat('x', 300))
    let sourceBuffer = e.activeBuffer()
    let win = e.activeWindow
    let bkState = BackupManagerState(
      items: @[BackupEntry(filename: "backup", timestamp: now(), fullPath: backupFile)],
      selectedIndex: 0,
      sourceFilePath: sourceFile,
    )

    win.setTab(newTextBuffer("backup list"))
    win.mode = EditorMode.BackupManager
    e.setMode(EditorMode.BackupManager)
    win.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)

    let result = e.processResult(
      HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: 0),
      e.activeBuffer(),
    )

    check result == true
    check sourceBuffer.getTextString == "original content"
    check e.state.statusMessage.contains("create safety backup")
    check readFile(sourceFile) == "original content"
    check not sourceBuffer.isExternallyModified()

  test "a file back after a rollback removed it leaves the text to undo":
    let e = createTestEditor()
    let dir = getTempDir() / "moe_test_backup_restore_rollback_removed"
    removeDir(dir)
    createDir(dir)
    defer:
      removeDir(dir)
    let
      sourceFile = dir / "a.txt"
      backupFile = dir / "a.bak"
    writeFile(sourceFile, "original")
    writeFile(backupFile, "restored")
    check e.editFile(sourceFile).isOk
    # Too long a name to make, which only the safety backup itself finds out.
    e.config.autoBackup.backupDir = some(getTempDir() / repeat('x', 300))
    let sourceBuffer = e.activeBuffer()
    removeFile(sourceFile)

    let win = e.activeWindow
    win.setTab(newTextBuffer("backup list"))
    win.mode = EditorMode.BackupManager
    e.setMode(EditorMode.BackupManager)
    win.modeState = ModeState(
      kind: mskBackupManager,
      backupManager: BackupManagerState(
        items:
          @[BackupEntry(filename: "backup", timestamp: now(), fullPath: backupFile)],
        selectedIndex: 0,
        sourceFilePath: sourceFile,
      ),
    )
    check e.processResult(
      HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: 0),
      e.activeBuffer(),
    )
    check not fileExists(sourceFile)
    check sourceBuffer.fileBaseline.observed == fileObservedAbsent

    writeFile(sourceFile, "other")
    let reloaded = sourceBuffer.reloadFileIfContentChanged()
    check reloaded.isOk and reloaded.get
    check sourceBuffer.getTextString == "other"
    check sourceBuffer.undo().isOk
    check sourceBuffer.getTextString == "original"

  test "preserves external changes after clean rollback":
    let e = createTestEditor()
    let
      sourceFile = getTempDir() / "moe_test_backup_restore_external_rollback.txt"
      backupFile = getTempDir() / "moe_test_backup_restore_external_rollback.bak"
    if fileExists(sourceFile):
      removeFile(sourceFile)
    if fileExists(backupFile):
      removeFile(backupFile)
    writeFile(sourceFile, "original content")
    writeFile(backupFile, "restored content")
    defer:
      if fileExists(sourceFile):
        removeFile(sourceFile)
      if fileExists(backupFile):
        removeFile(backupFile)

    check e.editFile(sourceFile).isOk
    # Too long a name to make, which only the safety backup itself finds out.
    e.config.autoBackup.backupDir = some(getTempDir() / repeat('x', 300))
    let sourceBuffer = e.activeBuffer()

    # Keep the in-memory buffer clean while making the disk content external.
    writeFile(sourceFile, "external content")
    sourceBuffer.applyFileStamp(presentStamp(getTime() - initDuration(seconds = 2), 0))
    let win = e.activeWindow
    let bkState = BackupManagerState(
      items: @[BackupEntry(filename: "backup", timestamp: now(), fullPath: backupFile)],
      selectedIndex: 0,
      sourceFilePath: sourceFile,
    )

    win.setTab(newTextBuffer("backup list"))
    win.mode = EditorMode.BackupManager
    e.setMode(EditorMode.BackupManager)
    win.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)

    let result = e.processResult(
      HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: 0),
      e.activeBuffer(),
    )

    check result == true
    check sourceBuffer.getTextString == "original content"
    check readFile(sourceFile) == "external content"
    check sourceBuffer.isExternallyModified()

    let saveResult = sourceBuffer.saveFile(sourceFile, checkExternalMod = true)
    check saveResult.isErr
    check readFile(sourceFile) == "external content"

  test "refuses to restore over a file that changed on disk":
    # Restore rewrites the file; unread on-disk bytes must not be destroyed.
    let e = createTestEditor()
    let
      sourceFile = getTempDir() / "moe_test_backup_restore_external_refused.txt"
      backupFile = getTempDir() / "moe_test_backup_restore_external_refused.bak"
      backupDir = getTempDir() / "moe_test_backup_restore_external_refused_backups"
    removeFile(sourceFile)
    removeFile(backupFile)
    removeDir(backupDir)
    writeFile(sourceFile, "original content")
    writeFile(backupFile, "restored content")
    defer:
      removeFile(sourceFile)
      removeFile(backupFile)
      removeDir(backupDir)

    check e.editFile(sourceFile).isOk
    # A safety backup that succeeds, so nothing rolls the restore back.
    e.config.autoBackup.backupDir = some(backupDir)
    e.config.autoBackup.dirToExclude = @[]
    let sourceBuffer = e.activeBuffer()

    # Clean buffer, but the file moved under it.
    writeFile(sourceFile, "external content")
    sourceBuffer.applyFileStamp(presentStamp(getTime() - initDuration(seconds = 2), 0))
    check sourceBuffer.isExternallyModified()

    let win = e.activeWindow
    let bkState = BackupManagerState(
      items: @[BackupEntry(filename: "backup", timestamp: now(), fullPath: backupFile)],
      selectedIndex: 0,
      sourceFilePath: sourceFile,
    )
    win.setView(newTextBuffer("backup list"))
    win.mode = EditorMode.BackupManager
    e.setMode(EditorMode.BackupManager)
    win.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)

    let result = e.processResult(
      HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: 0),
      e.activeBuffer(),
    )

    check result == true
    check readFile(sourceFile) == "external content"
    check e.state.statusMessage.contains("Cannot restore")
    check e.state.statusMessage.contains(":e!")

  test "refuses up front when the current content could not be backed up":
    let e = createTestEditor()
    let root = getTempDir() / "moe_test_backup_restore_no_backup"
    removeDir(root)
    createDir(root)
    defer:
      removeDir(root)
    let
      sourceFile = root / "a.txt"
      backupFile = root / "a.bak"
    writeFile(sourceFile, "original")
    writeFile(backupFile, "restored")
    check e.editFile(sourceFile).isOk
    # Under a regular file.
    e.config.autoBackup.backupDir = some(backupFile / "backups")
    let before = getFileInfo(sourceFile)

    let win = e.activeWindow
    win.setTab(newTextBuffer("backup list"))
    win.mode = EditorMode.BackupManager
    e.setMode(EditorMode.BackupManager)
    win.modeState = ModeState(
      kind: mskBackupManager,
      backupManager: BackupManagerState(
        items:
          @[BackupEntry(filename: "backup", timestamp: now(), fullPath: backupFile)],
        selectedIndex: 0,
        sourceFilePath: sourceFile,
      ),
    )
    check e.processResult(
      HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: 0),
      e.activeBuffer(),
    )
    check e.state.statusMessage.contains("could not be kept")
    let after = getFileInfo(sourceFile)
    # Not written and put back: neither the file nor its time is new.
    check after.id == before.id
    check after.lastWriteTime == before.lastWriteTime
    check readFile(sourceFile) == "original"

  test "refuses up front to restore a file in an excluded directory":
    let e = createTestEditor()
    let
      root = getTempDir() / "moe_test_backup_restore_excluded"
      sourceFile = root / "a.txt"
      backupFile = root / "a.bak"
    removeDir(root)
    createDir(root)
    writeFile(sourceFile, "original content")
    writeFile(backupFile, "restored content")
    defer:
      removeDir(root)

    check e.editFile(sourceFile).isOk
    e.config.autoBackup.dirToExclude = @[root]
    let sourceBuffer = e.activeBuffer()
    discard sourceBuffer.insertText(BufferPosition(line: 0, column: 0), "unsaved ")
    let stampBefore = getLastModificationTime(sourceFile)

    let win = e.activeWindow
    let bkState = BackupManagerState(
      items: @[BackupEntry(filename: "backup", timestamp: now(), fullPath: backupFile)],
      selectedIndex: 0,
      sourceFilePath: sourceFile,
    )
    win.setView(newTextBuffer("backup list"))
    win.mode = EditorMode.BackupManager
    e.setMode(EditorMode.BackupManager)
    win.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)

    let result = e.processResult(
      HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: 0),
      e.activeBuffer(),
    )

    check result == true
    check sourceBuffer.getTextString == "unsaved original content"
    check readFile(sourceFile) == "original content"
    check getLastModificationTime(sourceFile) == stampBefore
    check e.state.statusMessage.startsWith("Cannot restore")
    check e.state.statusMessage.contains("excluded from backup")

  test "refuses to restore while another edited buffer holds the file":
    # Restore is editor-driven like `:wa`: it must not pick whose edits survive.
    let e = createTestEditor()
    let
      sourceFile = getTempDir() / "moe_test_backup_restore_held.txt"
      backupFile = getTempDir() / "moe_test_backup_restore_held.bak"
    removeFile(sourceFile)
    removeFile(backupFile)
    writeFile(sourceFile, "original content")
    writeFile(backupFile, "restored content")
    defer:
      removeFile(sourceFile)
      removeFile(backupFile)

    check e.editFile(sourceFile).isOk
    let other = newTextBuffer("original content", some(sourceFile))
    e.addBuffer(other)
    discard other.insertText(BufferPosition(line: 0, column: 0), "other ")

    let win = e.activeWindow
    let bkState = BackupManagerState(
      items: @[BackupEntry(filename: "backup", timestamp: now(), fullPath: backupFile)],
      selectedIndex: 0,
      sourceFilePath: sourceFile,
    )
    win.setView(newTextBuffer("backup list"))
    win.mode = EditorMode.BackupManager
    e.setMode(EditorMode.BackupManager)
    win.modeState = ModeState(kind: mskBackupManager, backupManager: bkState)

    let result = e.processResult(
      HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: 0),
      e.activeBuffer(),
    )

    check result == true
    check readFile(sourceFile) == "original content"
    check e.state.statusMessage.contains("Cannot restore")
    check e.state.statusMessage.contains("another buffer")

suite "Editor - list viewer quit restores origin cursor/viewport":
  # Regression: hrFilerQuit/hrBufferManagerQuit/hrBookmarkManagerQuit
  # used to restore the original buffer but leave the cursor/viewport wherever
  # the viewer had moved them, losing the editing position. Each state now
  # snapshots the origin cursor/viewport on entry and the quit path restores
  # it, mirroring the References/DocumentSymbol/CallHierarchy viewers.
  test "processResult(hrFilerQuit) restores the pre-filer cursor/viewport":
    let e = createTestEditor()
    let f = getTempDir() / "moe_test_filer_quit_restore.txt"
    writeFile(f, "aaaa\nbbbb\ncccc\ndddd\neeee\nffff\ngggg\nhhhh\niiii\njjjj\n")
    defer:
      removeFile(f)

    discard e.editFile(f)
    let win = e.activeWindow
    let origBuf = win.buffer
    win.cursor.line = 5
    win.cursor.column = 2
    win.viewport.topLine = 4
    win.viewport.leftCell = 3

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    check win.mode == EditorMode.Filer
    check win.modeState.kind == mskFiler
    check win.cursor.line == 0
    check win.viewport.topLine == 0

    # Simulate navigation inside the filer.
    win.cursor.line = 3
    win.viewport.topLine = 2

    discard e.processResult(HandlerResult(kind: hrFilerQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 5
    check win.cursor.column == 2
    check win.viewport.topLine == 4
    check win.viewport.leftCell == 3

  test "processResult(hrBufferManagerQuit) restores the pre-manager cursor/viewport":
    let e = createTestEditor()
    let f = getTempDir() / "moe_test_bm_quit_restore.txt"
    writeFile(f, "aaaa\nbbbb\ncccc\ndddd\neeee\nffff\ngggg\nhhhh\niiii\njjjj\n")
    defer:
      removeFile(f)

    discard e.editFile(f)
    let win = e.activeWindow
    let origBuf = win.buffer
    win.cursor.line = 6
    win.cursor.column = 1
    win.viewport.topLine = 5
    win.viewport.leftCell = 2

    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer())
    check win.mode == EditorMode.BufferManager
    check win.modeState.kind == mskBufferManager
    check win.cursor.line == 0
    check win.viewport.topLine == 0

    # Simulate navigation inside the manager.
    win.cursor.line = 2
    win.viewport.topLine = 1

    discard e.processResult(HandlerResult(kind: hrBufferManagerQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 6
    check win.cursor.column == 1
    check win.viewport.topLine == 5
    check win.viewport.leftCell == 2

  test "processResult(hrEnterBufferManager) swaps buffer and preserves origin for quit":
    let e = createTestEditor()
    let f = getTempDir() / "moe_test_bm_mode_transition.txt"
    writeFile(f, "aaaa\nbbbb\ncccc\ndddd\neeee\nffff\ngggg\nhhhh\niiii\njjjj\n")
    defer:
      removeFile(f)

    discard e.editFile(f)
    let win = e.activeWindow
    let origBuf = win.buffer
    win.cursor.line = 5
    win.cursor.column = 2
    win.viewport.topLine = 4
    win.viewport.leftCell = 3

    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer())
    check win.mode == EditorMode.BufferManager
    check win.modeState.kind == mskBufferManager
    check win.buffer != origBuf
    check win.cursor.line == 0
    check win.cursor.column == 0
    check win.viewport.topLine == 0
    check win.viewport.leftCell == 0

    discard e.processResult(HandlerResult(kind: hrBufferManagerQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 5
    check win.cursor.column == 2
    check win.viewport.topLine == 4
    check win.viewport.leftCell == 3

  test "processResult(hrBookmarkManagerQuit) restores the pre-manager cursor/viewport":
    let e = createTestEditor()
    let f = getTempDir() / "moe_test_bkm_quit_restore.txt"
    writeFile(f, "aaaa\nbbbb\ncccc\ndddd\neeee\nffff\ngggg\nhhhh\niiii\njjjj\n")
    defer:
      removeFile(f)

    discard e.editFile(f)
    let win = e.activeWindow
    let origBuf = win.buffer
    win.cursor.line = 7
    win.cursor.column = 3
    win.viewport.topLine = 6
    win.viewport.leftCell = 1

    discard
      e.processResult(HandlerResult(kind: hrEnterBookmarkManager), e.activeBuffer())
    check win.mode == EditorMode.BookmarkManager
    check win.modeState.kind == mskBookmarkManager
    check win.cursor.line == 0
    check win.viewport.topLine == 0

    # Simulate navigation inside the manager.
    win.cursor.line = 4
    win.viewport.topLine = 3

    discard
      e.processResult(HandlerResult(kind: hrBookmarkManagerQuit), e.activeBuffer())
    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == origBuf
    check win.cursor.line == 7
    check win.cursor.column == 3
    check win.viewport.topLine == 6
    check win.viewport.leftCell == 1

suite "Editor - a command line from Visual":
  test "a mapping that runs a command line leaves Visual first, as `:` does":
    let e = createTestEditor()
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "hello world")
    e.state.selectVisual(
      BufferPosition(line: 0, column: 2), BufferPosition(line: 0, column: 7)
    )

    discard e.processReplayedResult(
      HandlerResult(
        kind: hrExecCommand, execLine: ExecLine(text: "noh"), execCommandCount: 1
      ),
      e.activeBuffer(),
    )

    check e.state.mode == EditorMode.Normal
    check not e.state.visualSelection.active

suite "Editor - Command mode command alias bridge end-to-end (#2597)":
  # Regression: the `keyMappableCommandModeAliases` bridge in
  # `command_handlers/handler_manager.nim` rewrites a `K = "bdelete"` keymap
  # dispatch into `HandlerResult(kind: hrExecCommand, execLine:
  # ExecLine(text: "bdelete"))`, which reaches `processReplayedResult`. That is supposed to
  # drive the full `:bdelete` command-line parser (so the modified-buffer guard
  # fires). These tests exercise the processReplayedResult half of that
  # pipeline with the exact result the
  # bridge produces — guarding both the bridge contract (text == "bdelete")
  # and the command-line parser dispatch wiring.
  test "processReplayedResult(hrExecCommand bdelete) deletes a clean buffer":
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bridge_clean_1.txt"
    let f2 = getTempDir() / "moe_test_bridge_clean_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    let f2Id = e.activeBuffer().id
    let windowCountBefore = e.windowManager.windows.len
    check not e.activeBuffer().isModified

    # The bridge in handler_manager.nim/normal_handler.nim builds exactly this
    # HandlerResult for an alias like "bdelete".
    let r = HandlerResult(
      kind: hrExecCommand, execLine: ExecLine(text: "bdelete"), execCommandCount: 1
    )
    discard e.processReplayedResult(r, e.activeBuffer())

    check e.windowManager.windows.len == windowCountBefore
    check e.bufferById(f2Id).isNone
    check e.activeBuffer().id != f2Id

  test "processReplayedResult(hrExecCommand bdelete) refuses to delete a dirty buffer":
    # The whole reason the bridge routes through `:bdelete` (instead of
    # invoking deleteCurrentBuffer directly) is to inherit the parser-side
    # modified-buffer guard. This test would silently regress to
    # "buffer destroyed despite unsaved edits" if a future refactor short-
    # circuited the command-line parser path.
    let e = createTestEditor()
    let f1 = getTempDir() / "moe_test_bridge_dirty_1.txt"
    let f2 = getTempDir() / "moe_test_bridge_dirty_2.txt"
    writeFile(f1, "1")
    writeFile(f2, "2")
    defer:
      removeFile(f1)
      removeFile(f2)

    discard e.editFile(f1)
    discard e.editFile(f2)
    let f2Id = e.activeBuffer().id
    let bufferCountBefore = e.buffers.len

    # Dirty the active buffer so :bdelete should reject.
    discard e.activeBuffer().insertText(BufferPosition(line: 0, column: 0), "X")
    check e.activeBuffer().isModified

    let r = HandlerResult(
      kind: hrExecCommand, execLine: ExecLine(text: "bdelete"), execCommandCount: 1
    )
    discard e.processReplayedResult(r, e.activeBuffer())

    check e.bufferById(f2Id).isSome # buffer survived the guard
    check e.activeBuffer().id == f2Id # still focused on the dirty buffer
    check e.buffers.len == bufferCountBefore
    check "No write since last change" in e.state.statusMessage

suite "Editor - unreachable kinds reaching processResult are loud":
  ## Kinds whose real processing happens before processResult (folded by
  ## handleCommandMode, handled by handler.handleRecentFileModeKeyCombo, or
  ## intercepted by processReplayedResult) must not silently no-op if a
  ## routing bug ever lets them through: log a warning instead (S9-style).
  test "hrMapAdd / hrRecentFileOpenFile / hrPlaybackMacro / hrExecCommand log a warning":
    let e = createTestEditor()
    let oldLogger = getGlobalLogger()
    let oldDir = getCurrentDir()
    # Per-process temp dir so the test cannot clobber a real ./moe-debug.log
    # or collide with parallel test processes.
    let logDir = getTempDir() / "moe-result-processor-log-" & $getCurrentProcessId()
    let logPath = logDir / "moe-debug.log"
    createDir(logDir)
    setCurrentDir(logDir)
    let newLogger = initLogger(LogLevel.Warn, enabled = true, clearOnStart = true)
    defer:
      close(newLogger)
      setGlobalLogger(oldLogger)
      setCurrentDir(oldDir)
      removeFile(logPath)
      removeDir(logDir)
    setGlobalLogger(newLogger)

    let kinds = [
      HandlerResult(
        kind: hrMapAdd,
        mapAddLhs: "x",
        mapAddRhs: "y",
        mapAddModes: @[EditorMode.Normal],
        mapAddNoremap: false,
      ),
      HandlerResult(kind: hrRecentFileOpenFile, recentFilePath: "/tmp/nonexistent"),
      HandlerResult(
        kind: hrPlaybackMacro, playbackMacroKeys: @[], playbackMacroCount: 1
      ),
      HandlerResult(
        kind: hrExecCommand, execLine: ExecLine(text: "noh"), execCommandCount: 1
      ),
    ]
    for r in kinds:
      check e.processResult(r, e.activeBuffer())
    let logContent = readFile(logPath)
    check logContent.contains("unreachable kind reached processResult: hrMapAdd")
    check logContent.contains(
      "unreachable kind reached processResult: hrRecentFileOpenFile"
    )
    check logContent.contains("unreachable kind reached processResult: hrPlaybackMacro")
    check logContent.contains("unreachable kind reached processResult: hrExecCommand")

suite "Editor - :theme routes through config so save/reload stay in sync":
  test ":theme default resets config.theme to tkDefault":
    let e = createTestEditor()
    e.config.theme.kind = tkConfig
    e.config.theme.path = getTempDir() / "moe_test_theme_prev.toml"

    e.applyThemeCommand("default")

    check e.config.theme.kind == tkDefault
    check e.config.theme.path == ""
    check e.state.statusMessage == "Theme changed to: default"

  const ThemeText = """
[Colors]
foreground = "#eeeeee"
background = "#111111"
"""

  test ":theme <name> updates config.theme.path to the loaded file":
    withTempHome(tmpHome):
      let e = createTestEditor()
      let themesDir = tmpHome / ".config" / "moe" / "themes"
      createDir(themesDir)
      let themeFile = themesDir / "mytheme.toml"
      writeFile(themeFile, ThemeText)

      e.config.theme.kind = tkConfig
      e.config.theme.path = getTempDir() / "moe_test_theme_prev.toml"

      e.applyThemeCommand("mytheme")

      check e.config.theme.kind == tkConfig
      check e.config.theme.path == themeFile
      check e.state.statusMessage == "Theme changed to: mytheme"

  test ":theme <name> looks under XDG_CONFIG_HOME before the home fallback":
    withTempHome(tmpHome):
      let
        e = createTestEditor()
        xdg = tmpHome / "xdg"
        xdgThemes = xdg / "moe" / "themes"
        homeThemes = tmpHome / ".config" / "moe" / "themes"
      for dir in [xdgThemes, homeThemes]:
        createDir(dir)
        writeFile(dir / "both.toml", ThemeText)
      writeFile(xdgThemes / "xdgonly.toml", ThemeText)
      writeFile(homeThemes / "homeonly.toml", ThemeText)
      putEnv("XDG_CONFIG_HOME", xdg)

      for (name, dir) in {
        "xdgonly": xdgThemes, "homeonly": homeThemes, "both": xdgThemes
      }:
        e.applyThemeCommand(name)
        check e.state.statusMessage == "Theme changed to: " & name
        check e.config.theme.path == dir / (name & ".toml")

  test ":theme ignores an empty or relative XDG_CONFIG_HOME":
    withTempHome(tmpHome):
      let
        e = createTestEditor()
        homeThemes = tmpHome / ".config" / "moe" / "themes"
        project = tmpHome / "project"
        origDir = getCurrentDir()
      createDir(homeThemes)
      writeFile(homeThemes / "mytheme.toml", ThemeText)
      for dir in [project / "moe" / "themes", project / "rel" / "moe" / "themes"]:
        createDir(dir)
        writeFile(dir / "mytheme.toml", ThemeText)
      setCurrentDir(project)
      defer:
        setCurrentDir(origDir)

      for xdg in ["", "rel"]:
        putEnv("XDG_CONFIG_HOME", xdg)
        e.config.theme.path = ""
        e.state.statusMessage = ""
        e.applyThemeCommand("mytheme")
        check e.state.statusMessage == "Theme changed to: mytheme"
        check e.config.theme.path == homeThemes / "mytheme.toml"

  when defined(linux):
    test ":theme <name> works after the working directory was deleted":
      withTempHome(tmpHome):
        let
          e = createTestEditor()
          homeThemes = tmpHome / ".config" / "moe" / "themes"
          gone = tmpHome / "gone"
          origDir = getCurrentDir()
        createDir(homeThemes)
        writeFile(homeThemes / "mytheme.toml", ThemeText)
        createDir(gone)
        setCurrentDir(gone)
        defer:
          setCurrentDir(origDir)
        removeDir(gone)

        e.applyThemeCommand("mytheme")
        check e.state.statusMessage == "Theme changed to: mytheme"
        check e.config.theme.path == homeThemes / "mytheme.toml"

  template shownTheme(e: Editor, setting: ThemeConfig): string =
    ## What `:theme` shows once `setting` is in use. A template, for its checks
    ## to fail the test.
    block:
      let theme = setting
      var vr = newValidationResult()
      e.config.theme = theme
      e.state.timing.configSources.putThemeInUse(theme, vr)
      check e.processResult(HandlerResult(kind: hrTheme), e.activeBuffer)
      check e.config.theme == theme
      e.state.statusMessage

  test ":theme without a name shows the current theme":
    withTempHome(tmpHome):
      let
        e = createTestEditor()
        before = snapshotTheme()
        themesDir = tmpHome / ".config" / "moe" / "themes"
        outside = tmpHome / "outside.toml"
      defer:
        restoreTheme(before)
      createDir(themesDir)
      for name in ["mytheme", "default", "my theme"]:
        writeFile(themesDir / (name & ".toml"), ThemeText)
      writeFile(outside, ThemeText)
      createSymlink(tmpHome / ".config", tmpHome / "linked")

      check e.shownTheme(ThemeConfig(kind: tkDefault)) == "default"
      for (path, shown) in {
        themesDir / "mytheme.toml": "mytheme",
        "~/.config/moe/themes/mytheme.toml": "mytheme",
        # Other spellings of the file `:theme mytheme` loads.
        themesDir & "/../themes/mytheme.toml": "mytheme",
        tmpHome / "linked" / "moe" / "themes" / "mytheme.toml": "mytheme",
        # `:theme default` is the built-in theme, not this file.
        themesDir / "default.toml": themesDir / "default.toml",
        # `:theme` takes one word.
        themesDir / "my theme.toml": themesDir / "my theme.toml",
        outside: outside,
      }:
        check e.shownTheme(ThemeConfig(kind: tkConfig, path: path)) == shown

  test ":theme shows the name of a theme file with an invalid entry":
    withTempHome(tmpHome):
      let
        e = createTestEditor()
        before = snapshotTheme()
        path = tmpHome / ".config" / "moe" / "themes" / "partial.toml"
      defer:
        restoreTheme(before)
      createDir(path.parentDir)
      writeFile(path, ThemeText & "lineNum = \"notacolor\"\n")

      check e.shownTheme(ThemeConfig(kind: tkConfig, path: path)) == "partial"
      e.applyThemeCommand("partial")
      check e.state.statusMessage.startsWith("Failed to load theme: ")

  test ":theme shows the theme file loaded after the config dir moves":
    withTempHome(tmpHome):
      putEnv("XDG_CONFIG_HOME", tmpHome / "xdg")
      let
        e = createTestEditor()
        before = snapshotTheme()
        dirs = moeConfigDirs()
        loadedPath = dirs[0] / "themes" / "a.toml"
      defer:
        restoreTheme(before)
      require dirs.len > 1
      createDir(loadedPath.parentDir)
      writeFile(loadedPath, ThemeText)

      # No moerc.toml is in use, so a relative path is taken from the first dir.
      check e.shownTheme(ThemeConfig(kind: tkConfig, path: "themes/a.toml")) == "a"

      createDir(dirs[1])
      writeFile(dirs[1] / "moerc.toml", "")
      check e.state.timing.configSources.configDir == dirs[1]
      e.applyThemeCommand("")
      check e.state.statusMessage == "a"

  test ":theme shows default when the configured theme failed to load":
    withTempHome(tmpHome):
      let
        e = createTestEditor()
        before = snapshotTheme()
        themesDir = tmpHome / ".config" / "moe" / "themes"
      defer:
        restoreTheme(before)
      createDir(themesDir)
      writeFile(themesDir / "broken.toml", "[Colors\n")

      for theme in [
        ThemeConfig(kind: tkConfig),
        ThemeConfig(kind: tkConfig, path: themesDir / "broken.toml"),
        ThemeConfig(kind: tkConfig, path: tmpHome / "missing.toml"),
        ThemeConfig(kind: tkVscode),
      ]:
        check e.shownTheme(theme) == "default"

  test ":theme shows the theme drawn, though another editor loaded it":
    withTempHome(tmpHome):
      let
        failed = createTestEditor()
        other = createTestEditor()
        before = snapshotTheme()
        themesDir = tmpHome / ".config" / "moe" / "themes"
      defer:
        restoreTheme(before)
      createDir(themesDir)
      writeFile(themesDir / "broken.toml", "[Colors\n")
      writeFile(themesDir / "mytheme.toml", ThemeText)

      check failed.shownTheme(
        ThemeConfig(kind: tkConfig, path: themesDir / "broken.toml")
      ) == "default"
      check other.shownTheme(
        ThemeConfig(kind: tkConfig, path: themesDir / "mytheme.toml")
      ) == "mytheme"
      failed.applyThemeCommand("")
      check failed.state.statusMessage == "mytheme"
      check failed.shownTheme(ThemeConfig(kind: tkDefault)) == "default"
      other.applyThemeCommand("")
      check other.state.statusMessage == "default"

  test ":theme shows the theme file a save writes again":
    withTempHome(tmpHome):
      let
        e = createTestEditor()
        before = snapshotTheme()
        configDir = tmpHome / ".config" / "moe"
      defer:
        restoreTheme(before)
      createDir(configDir / "themes")
      check e.shownTheme(ThemeConfig(kind: tkDefault)) == "default"

      let path = configDir / "themes" / "new.toml"
      writeFile(path, "[Colors]\n")
      check e.shownTheme(ThemeConfig(kind: tkConfig, path: path)) == "new"
      e.config.theme = ThemeConfig(kind: tkConfig, path: path)
      removeFile(path)
      check saveConfigToToml(e.config, configDir / "moerc.toml").isOk
      e.applyThemeCommand("")
      check e.state.statusMessage == "new"

  test ":theme shows the VS Code theme by its setting":
    withTempHome(tmpHome):
      let
        e = createTestEditor()
        before = snapshotTheme()
        settings = vsCodeSettingsFilePath(VsCodeFlavor.VSCode)
        extDir = tmpHome / ".vscode" / "extensions" / "me.my-theme"
      defer:
        restoreTheme(before)
      createDir(settings.parentDir)
      writeFile(settings, """{"workbench.colorTheme": "My Theme"}""")
      createDir(extDir)
      writeFile(
        extDir / "package.json",
        """{"contributes": {"themes": [
          {"label": "My Theme", "uiTheme": "vs-dark", "path": "./t.json"}]}}""",
      )
      writeFile(extDir / "t.json", """{"colors": {}, "tokenColors": []}""")

      check e.shownTheme(ThemeConfig(kind: tkVscode)) == "vscode (Theme.kind)"

      # A `:theme` that fails puts the VS Code theme back.
      let themesDir = tmpHome / ".config" / "moe" / "themes"
      createDir(themesDir)
      writeFile(themesDir / "broken.toml", "[Colors\n")
      e.applyThemeCommand("broken")
      check e.state.statusMessage.startsWith("Failed to load theme: ")
      e.applyThemeCommand("")
      check e.state.statusMessage == "vscode (Theme.kind)"

  test ":theme <missing> leaves config.theme untouched":
    withTempHome(tmpHome):
      let e = createTestEditor()
      createDir(tmpHome / ".config" / "moe" / "themes")

      let previousPath = getTempDir() / "moe_test_theme_previous.toml"
      e.config.theme.kind = tkConfig
      e.config.theme.path = previousPath

      e.applyThemeCommand("nope")

      check e.config.theme.kind == tkConfig
      check e.config.theme.path == previousPath
      check e.state.statusMessage == "Theme not found: nope"

suite "Editor - processResult(hrSave) actually saves (regression)":
  test "processResult(hrSave) writes modified buffer to disk":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_hSave_regression.txt"
    writeFile(testFile, "original")
    defer:
      removeFile(testFile)

    check e.editFile(testFile).isOk
    discard
      e.activeBuffer().insertText(BufferPosition(line: 0, column: 0), "modified: ")
    check e.activeBuffer().isModified

    let r = HandlerResult(kind: hrSave, saveFilename: none(string), forceSave: false)
    let ok = e.processResult(r, e.activeBuffer())
    check ok

    check readFile(testFile).startsWith("modified: original")
    check not e.activeBuffer().isModified

  test "processResult(hrSave) still returns true when save fails":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_hSave_readonly" / "nested.txt"
    defer:
      removeFile(testFile)
      removeDir(testFile.parentDir)

    createDir(testFile.parentDir)
    writeFile(testFile, "content")
    check e.editFile(testFile).isOk
    discard e.activeBuffer().insertText(BufferPosition(line: 0, column: 0), "X")
    setFilePermissions(testFile, {fpUserRead})
    defer:
      setFilePermissions(testFile, {fpUserRead, fpUserWrite})

    let r = HandlerResult(kind: hrSave, saveFilename: none(string), forceSave: false)
    let ok = e.processResult(r, e.activeBuffer())
    check ok

suite "Editor - processResult(hrSaveAll) actually saves (regression)":
  test "processResult(hrSaveAll) writes every modified buffer to disk":
    let e = createTestEditor()
    e.keepStartBuffer()
    let f1 = getTempDir() / "moe_test_hSaveAll_regr_a.txt"
    let f2 = getTempDir() / "moe_test_hSaveAll_regr_b.txt"
    writeFile(f1, "A")
    writeFile(f2, "B")
    defer:
      removeFile(f1)
      removeFile(f2)

    check e.editFile(f1).isOk
    check e.editFile(f2).isOk

    # Dirty the first buffer (active = f2 after second editFile)
    discard e.buffers[1].insertText(BufferPosition(line: 0, column: 0), "modA: ")
    check e.buffers[1].isModified
    # Dirty f2 as well
    discard e.activeBuffer().insertText(BufferPosition(line: 0, column: 0), "modB: ")
    check e.activeBuffer().isModified

    let r = HandlerResult(kind: hrSaveAll, forceSaveAll: false)
    let ok = e.processResult(r, e.activeBuffer())
    check ok

    check readFile(f1) == "modA: A"
    check readFile(f2) == "modB: B"
    check not e.buffers[1].isModified
    check not e.activeBuffer().isModified

suite "Editor - addCommandAlias/removeCommandAlias":
  test "addCommandAlias updates parser, command config, and persisted config":
    let e = createTestEditor()

    check e.addCommandAlias("zz", claQuit).isOk

    check e.commandLineParser.aliases["zz"] == claQuit
    check e.commandConfig.aliases["zz"] == claQuit
    check e.config.commandAliases["zz"].command == "quit"

  test "addCommandAlias normalises the alias to lowercase":
    let e = createTestEditor()

    check e.addCommandAlias("ZZ", claQuit).isOk

    check "zz" in e.commandLineParser.aliases
    check "zz" in e.commandConfig.aliases
    check "zz" in e.config.commandAliases

  test "removeCommandAlias updates parser, command config, and persisted config":
    let e = createTestEditor()

    check e.addCommandAlias("zz", claQuit).isOk
    check e.removeCommandAlias("zz").isOk

    check "zz" notin e.commandLineParser.aliases
    check "zz" notin e.commandConfig.aliases
    check "zz" notin e.config.commandAliases

  test "removeCommandAlias normalises the alias to lowercase":
    let e = createTestEditor()

    check e.addCommandAlias("zz", claQuit).isOk
    check e.removeCommandAlias("ZZ").isOk

    check "zz" notin e.commandLineParser.aliases

  test "removeCommandAlias and addCommandAlias keep tabN apart from tabprevious":
    let e = createTestEditor()

    check e.removeCommandAlias("tabN").isOk
    check "tabn" in e.commandLineParser.aliases
    check e.commandLineParser.parseCommandLine("tabN").action == claUnknown
    check e.commandLineParser.parseCommandLine("tabprevious").action == claTabPrevious

    check e.addCommandAlias("tabN", claTabPrevious).isOk
    check e.commandLineParser.parseCommandLine("tabN").action == claTabPrevious
    check e.commandLineParser.parseCommandLine("tabn").action == claTabNext
    check e.config.disabledCommandAliases.len == 0

    check e.addCommandAlias("tabNext", claTabClose).isOk
    check e.commandLineParser.parseCommandLine("tabN").action == claTabClose
    check e.commandLineParser.parseCommandLine("tabprevious").action == claTabPrevious

  test "removeCommandAlias takes an abbreviation for the alias it abbreviates":
    let e = createTestEditor()

    check e.removeCommandAlias("noh").isOk

    check "nohlsearch" notin e.commandLineParser.aliases
    check e.config.disabledCommandAliases == @["nohlsearch"]

  test "removeCommandAlias prefers an alias named as an abbreviation":
    let e = createTestEditor()

    check e.addCommandAlias("noh", claQuit).isOk
    check e.removeCommandAlias("noh").isOk

    check "noh" notin e.commandLineParser.aliases
    check "nohlsearch" in e.commandLineParser.aliases
    check e.config.disabledCommandAliases.len == 0

  test "removeCommandAlias leaves an alias the abbreviation no longer runs":
    let e = createTestEditor()

    check e.addCommandAlias("nohlsearch", claQuit).isOk
    check e.removeCommandAlias("noh").isErr

    check e.commandLineParser.aliases["nohlsearch"] == claQuit
    check e.config.disabledCommandAliases.len == 0

  test "removeCommandAlias leaves the alias when a shell command takes the abbreviation":
    let e = createTestEditor()
    e.commandLineParser.shellCommands["noh"] = ShellCommandEntry(command: "make")

    check e.removeCommandAlias("noh").isErr

    check "nohlsearch" in e.commandLineParser.aliases
    check e.config.disabledCommandAliases.len == 0

  test "addCommandAlias with an abbreviation restores the default it disabled":
    let e = createTestEditor()

    check e.removeCommandAlias("noh").isOk
    check e.addCommandAlias("noh", claClearSearchHighlight).isOk

    check e.commandLineParser.aliases["nohlsearch"] == claClearSearchHighlight
    check "noh" notin e.commandLineParser.aliases
    check e.config.disabledCommandAliases.len == 0

  test "removeCommandAlias fails for an unknown alias":
    let e = createTestEditor()

    let r = e.removeCommandAlias("nosuchalias")

    check r.isErr
    check "nosuchalias" in r.error

  test "Removed alias does not revive when another alias is added (regression)":
    let e = createTestEditor()

    check e.addCommandAlias("zz", claQuit).isOk
    check e.removeCommandAlias("zz").isOk
    # Pre-fix, applyToParser re-applied commandConfig.aliases (which still
    # held "zz") and revived the removed alias.
    check e.addCommandAlias("yy", claSaveAndQuit).isOk

    check "zz" notin e.commandLineParser.aliases
    check "yy" in e.commandLineParser.aliases

  test "Added alias survives a save/reload round-trip":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_alias_roundtrip.toml"
    defer:
      removeFile(testFile)

    check e.addCommandAlias("zz", claQuit).isOk
    check saveConfigToToml(e.config, testFile).isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loadedConfig, vr) = loadResult.get
    check not vr.hasErrors
    check loadedConfig.commandAliases["zz"].command == "quit"
    check resolveCommandName(loadedConfig.commandAliases["zz"].command) == some(claQuit)

  test "Removed alias stays removed after a save/reload round-trip":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_alias_remove_roundtrip.toml"
    defer:
      removeFile(testFile)

    check e.addCommandAlias("zz", claQuit).isOk
    check e.removeCommandAlias("zz").isOk
    check saveConfigToToml(e.config, testFile).isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loadedConfig, _) = loadResult.get
    check "zz" notin loadedConfig.commandAliases

  test "Removing a user-defined alias does not touch disabledCommandAliases":
    let e = createTestEditor()

    check e.addCommandAlias("zz", claQuit).isOk
    check e.removeCommandAlias("zz").isOk

    check e.config.disabledCommandAliases.len == 0

  test "Removing a built-in default alias persists as DisabledCommandAliases":
    let e = createTestEditor()
    let testFile = getTempDir() / "moe_test_alias_disable_default.toml"
    defer:
      removeFile(testFile)

    check "q" in e.commandLineParser.aliases
    check e.removeCommandAlias("q").isOk

    check "q" notin e.commandLineParser.aliases
    check "q" notin e.commandConfig.aliases
    check e.config.disabledCommandAliases == @["q"]

    # The removal survives a save/reload round-trip: a parser built from the
    # reloaded config must not have the default alias back.
    check saveConfigToToml(e.config, testFile).isOk
    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loadedConfig, vr) = loadResult.get
    check not vr.hasErrors
    check loadedConfig.disabledCommandAliases == @["q"]

    var initVr = newValidationResult()
    let (_, _, cmdConfig, cmdLineParser) = newEditorRegistries(loadedConfig, initVr)
    check "q" notin cmdConfig.aliases
    check "q" notin cmdLineParser.aliases

  test "addCommandAlias lifts a persisted disable of the same name":
    let e = createTestEditor()

    check e.removeCommandAlias("q").isOk
    check e.config.disabledCommandAliases == @["q"]

    check e.addCommandAlias("q", claQuit).isOk

    check e.config.disabledCommandAliases.len == 0
    check "q" in e.config.commandAliases
    check "q" in e.commandLineParser.aliases

  test "Removed default alias does not revive when another alias is added":
    let e = createTestEditor()

    check e.removeCommandAlias("q").isOk
    check e.addCommandAlias("zz", claQuit).isOk

    check "q" notin e.commandLineParser.aliases

suite "Editor - tab/indent setters under .editorconfig":
  # Regression: Editor-layer setters used to write only config.standard.*,
  # and the getter prefers .editorconfig, so a write via `e.tabStop = v` was
  # silently overshadowed on read.
  test "tabStop= wins in the buffer and leaves what .editorconfig said":
    let e = createTestEditor()
    let buf = e.activeBuffer()
    buf.editorConfig = some(BufferEditorConfig(tabStop: some(2)))

    e.tabStop = 8

    check e.config.standard.tabStop == 8
    check buf.localIndent.tabStop == some(8)
    check buf.editorConfig.get.tabStop == some(2)
    check e.tabStop == 8

  test "shiftWidth= wins in the buffer and leaves what .editorconfig said":
    let e = createTestEditor()
    let buf = e.activeBuffer()
    buf.editorConfig = some(BufferEditorConfig(shiftWidth: some(2)))

    e.shiftWidth = 8

    check e.config.standard.shiftWidth == 8
    check buf.localIndent.shiftWidth == some(8)
    check buf.editorConfig.get.shiftWidth == some(2)
    check e.shiftWidth == 8

  test "expandTab= wins in the buffer and leaves what .editorconfig said":
    let e = createTestEditor()
    let buf = e.activeBuffer()
    buf.editorConfig = some(BufferEditorConfig(expandTab: some(false)))

    e.expandTab = true

    check e.config.standard.expandTab == true
    check buf.localIndent.expandTab == some(true)
    check buf.editorConfig.get.expandTab == some(false)
    check e.expandTab == true

  test "a set value stays in its buffer when the global one changes":
    for editorConfig in [
      none(BufferEditorConfig), some(BufferEditorConfig(expandTab: some(true)))
    ]:
      let e = createTestEditor()
      e.activeBuffer.editorConfig = editorConfig
      let other = newTextBuffer()

      e.shiftWidth = 8
      check e.state.shiftWidth(other) == 8
      e.config.standard.shiftWidth = 4
      check e.shiftWidth == 8
      check e.state.shiftWidth(other) == 4

  test "a file loaded into the buffer drops what :set gave it":
    let dir = getTempDir() / "moe_test_load_drops_set_indent"
    createDir(dir)
    defer:
      removeDir(dir)
    writeFile(dir / ".editorconfig", "root = true\n\n[*]\nindent_size = 2\n")
    writeFile(dir / "a.txt", "a\n")

    let e = createTestEditor()
    e.tabStop = 8
    e.shiftWidth = 8
    check e.loadFile(dir / "a.txt").isOk
    check e.activeBuffer.localIndent == LocalIndent()
    check e.shiftWidth == 2
    check e.tabStop == 2

  test "a second set wins over the first":
    let e = createTestEditor()
    e.activeBuffer.editorConfig = some(BufferEditorConfig(tabStop: some(2)))
    e.tabStop = 8
    e.tabStop = 4
    check e.tabStop == 4

suite "Editor - handler CommandContext sees live config after applyConfigSettings":
  # Regression: handlers used to snapshot Clipboard/SmoothScroll/Notification at
  # construction, so applyConfigSettings' reload never reached them. Now
  # CommandContext getters pull from state.config directly.
  test "CommandContext.clipboardConfig reflects post-reload clipboard":
    let e = createTestEditor()

    let ctx = CommandContext(state: e.state)
    let originalTool = e.config.clipboard.tool
    check originalTool != cbtXclip

    var newConfig = newEditorConfig()
    newConfig.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
    e.applyConfigSettings(newConfig)

    check ctx.clipboardConfig.enable == true
    check ctx.clipboardConfig.tool == cbtXclip

  test "CommandContext.smoothScrollConfig reflects post-reload smoothScroll":
    let e = createTestEditor()

    let ctx = CommandContext(state: e.state)

    var newConfig = newEditorConfig()
    newConfig.smoothScroll =
      SmoothScrollConfig(enable: false, friction: 42.0, airDrag: 3.0)
    e.applyConfigSettings(newConfig)

    check ctx.smoothScrollConfig.enable == false
    check ctx.smoothScrollConfig.friction == 42.0
    check ctx.smoothScrollConfig.airDrag == 3.0

  test "CommandContext.notificationConfig reflects post-reload notification":
    let e = createTestEditor()

    let ctx = CommandContext(state: e.state)

    var newConfig = newEditorConfig()
    newConfig.notification.screenNotifications = false
    newConfig.notification.yankScreenNotify = false
    e.applyConfigSettings(newConfig)

    check ctx.notificationConfig.screenNotifications == false
    check ctx.notificationConfig.yankScreenNotify == false

suite ":s with `e` in a viewer":
  test "a count that finds nothing leaves the viewer in its mode, as one that finds something does":
    for command in [":%s/zzzz//ne", ":%s/the//n"]:
      let e = createTestEditor()
      discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
      require e.state.mode == EditorMode.Help
      discard e.executeCommandOverlay(command)
      check e.state.mode == EditorMode.Help
      check e.activeWindow.mode == EditorMode.Help

suite "processResult - viewer split window teardown":
  ## hrHelpViewerQuit and its siblings share one teardown path; these cover it
  ## through processResult rather than re-implementing the sequence.

  test "hrHelpViewerQuit closes the split window and leaves no buffer behind":
    let e = createTestEditor()
    let origBuffer = e.activeBuffer
    let initialBufferCount = e.buffers.len

    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
    check e.windowManager.windows.len == 2
    check e.state.mode == EditorMode.Help
    let helpBufId = e.activeWindow.buffer.id

    check e.processResult(HandlerResult(kind: hrHelpViewerQuit), e.activeBuffer) == true

    check e.windowManager.windows.len == 1
    check e.buffers.len == initialBufferCount
    check e.bufferIndexById(helpBufId) < 0
    check e.state.mode == EditorMode.Normal
    check e.activeWindow.mode == EditorMode.Normal
    check e.activeWindow.buffer == origBuffer

  test "hrHelpViewerQuit on the only window returns to the covered buffer":
    let e = createTestEditor()
    let origBuffer = e.activeBuffer
    let initialBufferCount = e.buffers.len

    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
    discard e.processResult(HandlerResult(kind: hrOnlyWindow), e.activeBuffer)
    require e.windowManager.windows.len == 1

    check e.processResult(HandlerResult(kind: hrHelpViewerQuit), e.activeBuffer) == true

    check e.windowManager.windows.len == 1
    check e.buffers.len == initialBufferCount
    check e.state.mode == EditorMode.Normal
    check e.activeWindow.modeState.kind == mskNone
    check e.activeWindow.buffer == origBuffer

suite "Editor - :bnext walks every buffer in the active window":
  proc splitFiles(name: string): tuple[e: Editor, paths: seq[string]] =
    ## One window has tabs a and b; the active one, split from it, has tab c.
    result.e = createTestEditor()
    for file in ["a", "b", "c"]:
      let path = getTempDir() / (name & "_" & file & ".txt")
      # Two lines of two characters, so a cursor can rest past column 0.
      writeFile(path, file & file & "\n" & file & file & "\n")
      result.paths.add path
    check result.e.editFile(result.paths[0]).isOk
    check result.e.editFile(result.paths[1]).isOk
    check result.e.vsplit(some(result.paths[2])).isOk
    require result.e.windowManager.windows.len == 2

  proc remove(paths: seq[string]) =
    for path in paths:
      removeFile(path)

  proc numbers(e: Editor): seq[BufferId] =
    for buf in e.buffers:
      result.add buf.id
    result.sort(
      proc(x, y: BufferId): int =
        cmp(x.int, y.int)
    )

  test ":bnext and :bprev go by buffer number in the active window, wrapping":
    let (e, paths) = splitFiles("moe_bnext_walk")
    defer:
      paths.remove()
    let win = e.activeWindow
    let other = e.windowManager.previousWindow
    let othersTab = other.tabBufferId
    let ids = e.numbers()
    require ids.len >= 3
    let start = ids.find(win.tabBufferId)

    for step in 1 .. ids.len:
      e.switchToNextBuffer()
      check e.activeWindow == win
      check win.tabBufferId == ids[(start + step) mod ids.len]
    for step in 1 .. ids.len:
      e.switchToPrevBuffer()
      check e.activeWindow == win
      check win.tabBufferId == ids[floorMod(start - step, ids.len)]
    check other.tabBufferId == othersTab
    check e.state.statusMessage == ""

  test "the order is the buffer number, not the list's":
    let (e, paths) = splitFiles("moe_bnext_order")
    defer:
      paths.remove()
    swap(e.buffers[0], e.buffers[^1])
    let ids = e.numbers()
    e.switchToFirstBuffer()
    check e.activeWindow.tabBufferId == ids[0]
    e.switchToNextBuffer()
    check e.activeWindow.tabBufferId == ids[1]

  test "a buffer no window shows is reached":
    let (e, paths) = splitFiles("moe_bnext_hidden")
    defer:
      paths.remove()
    let hidden = getTempDir() / "moe_bnext_hidden_d.txt"
    writeFile(hidden, "d\n")
    defer:
      removeFile(hidden)
    let buffer = e.loadOrCreateBuffer(hidden)
    require buffer.isOk

    var seen = false
    for _ in 0 ..< e.buffers.len:
      e.switchToNextBuffer()
      if e.activeBuffer() == buffer.get:
        seen = true
    check seen

  test "the buffer of a closed window is reached":
    let (e, paths) = splitFiles("moe_bnext_closed")
    defer:
      paths.remove()
    let closedTab = e.activeWindow.tabBufferId
    check not e.closeWindow()
    require e.windowManager.windows.len == 1
    require e.activeWindow.tabBufferId != closedTab

    var seen = false
    for _ in 0 ..< e.buffers.len:
      e.switchToNextBuffer()
      if e.activeWindow.tabBufferId == closedTab:
        seen = true
    check seen

  test "coming back puts the cursor on the line it left":
    let (e, paths) = splitFiles("moe_bnext_cursor")
    defer:
      paths.remove()
    let win = e.activeWindow
    let start = win.tabBufferId
    win.cursor = BufferPosition(line: 1, column: 1)
    for _ in 0 ..< e.buffers.len:
      e.switchToNextBuffer()
    check win.tabBufferId == start
    # The column does not come back, as with Vim's 'startofline'.
    check win.cursor == BufferPosition(line: 1, column: 0)

  test ":bfirst and :blast show the lowest and highest number, silently":
    let (e, paths) = splitFiles("moe_bnext_ends")
    defer:
      paths.remove()
    let win = e.activeWindow
    let ids = e.numbers()

    e.switchToFirstBuffer()
    check e.activeWindow == win
    check win.tabBufferId == ids[0]
    e.switchToFirstBuffer()
    check win.tabBufferId == ids[0]
    check e.state.statusMessage == ""

    e.switchToLastBuffer()
    check win.tabBufferId == ids[^1]
    e.switchToLastBuffer()
    check win.tabBufferId == ids[^1]
    check e.state.statusMessage == ""

  test ":bfirst on the first buffer clears an old message, as :bnext does":
    let (e, paths) = splitFiles("moe_bnext_first_message")
    defer:
      paths.remove()
    e.switchToFirstBuffer()
    e.state.statusMessage = "stale"
    e.switchToFirstBuffer()
    check e.state.statusMessage == ""

  test "with one buffer :bnext stays, as Vim does":
    let e = createTestEditor()
    require e.buffers.len == 1
    let tab = e.activeWindow.tabBufferId
    e.state.statusMessage = "stale"
    e.switchToNextBuffer()
    e.switchToPrevBuffer()
    check e.activeWindow.tabBufferId == tab
    check e.state.statusMessage == ""

  proc openViewer(e: Editor) =
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      EditorMode.BufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    require e.activeWindow.viewerEntry.isSome

  test "from under a viewer :bnext leaves it for the next buffer":
    let (e, paths) = splitFiles("moe_bnext_viewer")
    defer:
      paths.remove()
    let win = e.activeWindow
    let ids = e.numbers()
    let next = ids[(ids.find(win.tabBufferId) + 1) mod ids.len]
    e.openViewer()

    e.switchToNextBuffer()

    check e.activeWindow == win
    check win.viewerEntry.isNone
    check win.tabBufferId == next

  test "each kind takes its own walk through processResult":
    let (e, paths) = splitFiles("moe_bnext_result")
    defer:
      paths.remove()
    let win = e.activeWindow
    let ids = e.numbers()

    proc run(kind: HandlerResultKind) =
      discard e.processResult(HandlerResult(kind: kind), e.activeBuffer())

    run(hrBufferFirst)
    check win.tabBufferId == ids[0]
    run(hrBufferNext)
    check win.tabBufferId == ids[1]
    run(hrBufferPrev)
    check win.tabBufferId == ids[0]
    run(hrBufferLast)
    check win.tabBufferId == ids[^1]
    check e.activeWindow == win

  test "the editor's view of the active buffer follows":
    let (e, paths) = splitFiles("moe_bnext_focus_state")
    defer:
      paths.remove()
    let win = e.activeWindow
    e.switchToNextBuffer()
    check e.activeWindow.shownBufferId == win.tabBufferId
    check e.activeBuffer() == win.buffer

suite "Editor - listings start on the current file":
  test "The filer starts on the current file":
    let e = createTestEditor()
    let dir = getTempDir() / "moe_test_filer_current"
    createDir(dir)
    defer:
      removeDir(dir)
    for name in ["a.txt", "b.txt", "c.txt"]:
      writeFile(dir / name, "x\n")
    check e.editFile(dir / "b.txt").isOk

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())

    let selected = e.activeWindow.modeState.filer.getSelectedEntry()
    check selected.isSome
    check selected.get.name == "b.txt"

  test "The filer starts on a current file named relative to the directory":
    let e = createTestEditor()
    let dir = getTempDir() / "moe_test_filer_relative"
    createDir(dir)
    let before = getCurrentDir()
    setCurrentDir(dir)
    defer:
      setCurrentDir(before)
      removeDir(dir)
    for name in ["a.txt", "b.txt", "c.txt"]:
      writeFile(name, "x\n")
    check e.editFile("b.txt").isOk

    discard e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())

    let selected = e.activeWindow.modeState.filer.getSelectedEntry()
    check selected.isSome
    check selected.get.name == "b.txt"

  test "A filer on another directory starts at the top":
    let e = createTestEditor()
    let dir = getTempDir() / "moe_test_filer_other"
    createDir(dir)
    defer:
      removeDir(dir)
    writeFile(dir / "here.txt", "x\n")
    check e.editFile(dir / "here.txt").isOk

    discard e.processResult(
      HandlerResult(kind: hrEnterFiler, enterFilerPath: some(getTempDir())),
      e.activeBuffer(),
    )

    check e.activeWindow.modeState.filer.selectedIndex == 0

  test "The buffer manager starts on the current buffer":
    let e = createTestEditor()
    let dir = getTempDir() / "moe_test_bufmgr_current"
    createDir(dir)
    defer:
      removeDir(dir)
    for name in ["a.txt", "b.txt", "c.txt"]:
      writeFile(dir / name, "x\n")
      check e.editFile(dir / name).isOk
    let current = e.activeBuffer()
    check e.switchToBuffer(dir / "b.txt")
    check e.activeBuffer() != current
    let shown = e.activeBuffer()

    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer())

    let selected = e.activeWindow.modeState.bufferManager.getSelectedItem()
    check selected.isSome
    check selected.get.number == shown.id.int
