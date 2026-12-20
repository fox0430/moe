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

import std/[algorithm, monotimes, options, os, sequtils, strutils, unittest]
from std/times import initDuration, `<`

import pkg/chronos

import ../src/moepkg/celina_backend
import ../src/moepkg/[editor, types, config, handler, editor_redraw, message_log]
import ../src/moepkg/command_handlers/result_processor
import ../src/moepkg/picker/[layout, render, session]
import ../src/moepkg/picker/files {.all.}
from vim_like_test_helper import keysOf
from ../src/moepkg/key_bindings/registry import keyComboToString

let dir = getTempDir() / ("moe_test_picker_files_" & $getCurrentProcessId())

var interruptedLooks = 0 ## Looks for a Ctrl-C while a key waited for the files.

proc newFilesEditor(): Editor =
  ## An editor that reads Ctrl-C while it waits, as the TUI does.
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  result = newEditor(config)
  result.blockingWait.interrupted = proc(): bool {.closure, gcsafe, raises: [].} =
    {.cast(gcsafe).}:
      inc interruptedLooks
    false

proc runRegister(e: Editor, spec: string) =
  ## Run `spec` as the keys of a register, as `@q` does.
  discard e.playbackMacro(keysOf(spec).mapIt(it.keyComboToString))

proc openFiles(e: Editor, hidden = false, ignored = false, follow = false) =
  ## Open the files picker over the active window.
  e.state.enterPickerOverlay(
    PickerSession(title: "Files", previews: true), "", e.activeWindow
  )
  e.state.picker.startFiles(
    PickerScope(hidden: hidden, ignored: ignored, follow: follow)
  )

proc walk() =
  ## Time for a small walk to end, taking nothing: shirabe says a run ended
  ## only once all of it is taken.
  sleep(1000)

proc frame(e: Editor) =
  ## What a frame does for the picker, the list made before it is drawn, as
  ## a fast matching thread makes it.
  e.advancePickerItems(initDuration(milliseconds = 4))
  let s = e.state.picker
  if not s.isNil:
    s.advancePicker(e.state.input.line.text, e.config.picker.fuzzy)

proc waitUntil(e: Editor, cond: proc(): bool, limit = 10.seconds): bool =
  ## Run frames until `cond` holds, for `limit` at most.
  let deadline = Moment.now() + limit
  while not cond():
    if Moment.now() > deadline:
      return false
    waitFor sleepAsync(5.milliseconds)
    if e.state.isPickerOverlay:
      e.frame()
  true

proc settle(e: Editor): bool =
  ## Run frames until the files are listed.
  e.waitUntil(
    proc(): bool =
      not e.state.picker.listing
  )

proc keys(s: PickerSession): seq[string] =
  for i in 0 ..< s.items.len:
    result.add s.items.key(i)

proc sortedKeys(s: PickerSession): seq[string] =
  s.keys.sorted

template typeKeys(e: Editor, spec: string) =
  for k in keysOf(spec):
    check e.handleKeyCombo(k)

suite "picker: files":
  var home: string
  setup:
    home = getCurrentDir()
    createDir(dir)
    setCurrentDir(dir)
  teardown:
    setCurrentDir(home)
    removeDir(dir)

  test "The files under the working directory, opened from where they were listed":
    createDir(dir / "sub")
    writeFile(dir / "b.txt", "")
    writeFile(dir / "sub" / "a b.txt", "")
    let e = newFilesEditor()
    e.openFiles()
    check e.state.picker.listing
    check e.settle()
    let s = e.state.picker
    check s.sortedKeys == @["b.txt", "sub" / "a b.txt"]
    check s.listStatus == (pssDone, "", "")
    check not s.listing
    for i in 0 ..< s.items.len:
      check s.targetOf(i).path == getCurrentDir() / s.items.key(i)
    check e.state.pickerView(10).title == "Files"

  test "Hidden files, ignored files and links are passed over":
    createDir(dir / ".git")
    createDir(dir / "build")
    writeFile(dir / ".gitignore", "build/\n*.log\n")
    writeFile(dir / "a.txt", "")
    writeFile(dir / "x.log", "")
    writeFile(dir / ".hidden", "")
    writeFile(dir / ".git" / "config", "")
    writeFile(dir / "build" / "out.txt", "")
    createSymlink(dir / "a.txt", dir / "link.txt")
    let e = newFilesEditor()
    e.openFiles()
    check e.settle()
    check e.state.picker.keys == @["a.txt"]
    check e.state.picker.listStatus.state == pssDone

  test "With hidden, hidden files are listed, VCS stores too, but not ignored files":
    createDir(dir / ".git")
    for vcs in [".hg", ".svn", ".jj", ".bzr", ".pijul", ".sl"]:
      createDir(dir / vcs)
      writeFile(dir / vcs / "store", "")
    createDir(dir / ".config")
    createDir(dir / "sub")
    createDir(dir / "sub" / ".git")
    writeFile(dir / ".gitignore", "*.log\n")
    writeFile(dir / "a.txt", "")
    writeFile(dir / ".hidden", "")
    writeFile(dir / ".hidden.log", "")
    writeFile(dir / ".config" / "c.toml", "")
    writeFile(dir / ".git" / "config", "")
    writeFile(dir / "sub" / ".git" / "HEAD", "")
    # A worktree's or a submodule's `.git` is a file.
    createDir(dir / "wt")
    writeFile(dir / "wt" / ".git", "gitdir: elsewhere\n")
    writeFile(dir / "wt" / "b.txt", "")
    # Fossil's checkout database is a file.
    writeFile(dir / ".fslckout", "")
    let e = newFilesEditor()
    e.openFiles(hidden = true)
    check e.settle()
    check e.state.picker.sortedKeys ==
      @[
        ".bzr" / "store",
        ".config" / "c.toml",
        ".fslckout",
        ".git" / "config",
        ".gitignore",
        ".hg" / "store",
        ".hidden",
        ".jj" / "store",
        ".pijul" / "store",
        ".sl" / "store",
        ".svn" / "store",
        "a.txt",
        "sub" / ".git" / "HEAD",
        "wt" / ".git",
        "wt" / "b.txt",
      ]
    check e.state.picker.listStatus.state == pssDone

  test "With ignored, what every kind of ignore file leaves out is listed":
    createDir(dir / ".git" / "info")
    createDir(dir / "build")
    writeFile(dir / ".gitignore", "build/\n*.log\n")
    writeFile(dir / ".ignore", "secret.txt\n")
    writeFile(dir / ".git" / "info" / "exclude", "local.txt\n")
    writeFile(dir / ".git" / "config", "")
    writeFile(dir / "a.txt", "")
    writeFile(dir / "x.log", "")
    writeFile(dir / "secret.txt", "")
    writeFile(dir / "local.txt", "")
    writeFile(dir / ".hidden.log", "")
    writeFile(dir / "build" / "out.txt", "")
    # A VCS store, but not hidden: listed in every mode, as rg.
    writeFile(dir / "_FOSSIL_", "")
    let ignored = @["build" / "out.txt", "local.txt", "secret.txt", "x.log"]
    for (hidden, ignore, expected) in [
      (false, false, @["_FOSSIL_", "a.txt"]),
      (false, true, @["_FOSSIL_", "a.txt"] & ignored),
      (
        true,
        true,
        @[
          ".git" / "config",
          ".git" / "info" / "exclude",
          ".gitignore",
          ".hidden.log",
          ".ignore",
          "_FOSSIL_",
          "a.txt",
        ] & ignored,
      ),
    ]:
      let e = newFilesEditor()
      e.openFiles(hidden = hidden, ignored = ignore)
      check e.settle()
      check e.state.picker.sortedKeys == expected
      check e.state.picker.listStatus.state == pssDone

  test "`:picker files` lists the files as [Picker] showHiddenFiles and showIgnoredFiles say":
    createDir(dir / ".git")
    writeFile(dir / ".gitignore", "*.log\n")
    writeFile(dir / "a.txt", "")
    writeFile(dir / "x.log", "")
    for (hidden, ignored, expected) in [
      (false, false, @["a.txt"]),
      (true, false, @[".gitignore", "a.txt"]),
      (false, true, @["a.txt", "x.log"]),
      (true, true, @[".gitignore", "a.txt", "x.log"]),
    ]:
      let e = newFilesEditor()
      e.config.picker.showHiddenFiles = hidden
      e.config.picker.showIgnoredFiles = ignored
      e.typeKeys(":picker files<Enter>")
      check e.state.isPickerOverlay
      check e.settle()
      check e.state.picker.sortedKeys == expected

  test "`:picker files` leaves out the files [Picker] ignore says":
    createDir(dir / ".git")
    createDir(dir / "build")
    createDir(dir / "dist")
    createDir(dir / "vendor")
    createDir(dir / "src")
    createDir(dir / "sub" / "build")
    writeFile(dir / ".gitignore", "x.log\nbuild/\n")
    writeFile(dir / "a.txt", "")
    writeFile(dir / ".hidden", "")
    writeFile(dir / "x.log", "")
    writeFile(dir / "build" / "out.txt", "")
    writeFile(dir / "sub" / "build" / "nested.txt", "")
    writeFile(dir / "dist" / "d.txt", "")
    writeFile(dir / "vendor" / "v.txt", "")
    writeFile(dir / "a.min.js", "")
    writeFile(dir / "keep.js", "")
    writeFile(dir / ".hidden.min.js", "")
    writeFile(dir / "src" / "a.nim", "")
    writeFile(dir / "src" / "b.min.js", "")
    for (hidden, ignored, expected) in [
      (false, false, @["a.txt", "keep.js", "src" / "a.nim"]),
      (
        true,
        true,
        @[".gitignore", ".hidden", "a.txt", "keep.js", "src" / "a.nim", "x.log"],
      ),
    ]:
      let e = newFilesEditor()
      e.config.picker.ignore = @["build/", "*.min.js", "{dist,vendor}/"]
      e.config.picker.showHiddenFiles = hidden
      e.config.picker.showIgnoredFiles = ignored
      e.typeKeys(":picker files<Enter>")
      check e.state.isPickerOverlay
      check e.settle()
      check e.state.picker.sortedKeys == expected

  test "[Picker] ignore does not leave buffers out":
    writeFile(dir / "a.txt", "")
    let e = newFilesEditor()
    e.typeKeys(":e a.txt<Enter>")
    e.config.picker.ignore = @["*.txt"]
    e.typeKeys(":picker buffers<Enter>")
    check e.state.isPickerOverlay
    check "a.txt" in e.state.picker.keys

  test "`:picker files` reports an invalid [Picker] ignore":
    writeFile(dir / "a.txt", "")
    let e = newFilesEditor()
    e.config.picker.ignore = @["[abc"]
    e.typeKeys(":picker files<Enter>")
    check e.state.isPickerOverlay
    check e.settle()
    check e.state.picker.listStatus.state == pssFailed
    check "error parsing glob '[abc'" in e.state.picker.listStatus.message
    check "![abc" notin e.state.picker.listStatus.message

  test "[Picker] ignore excludes a name starting with ! by escaping it":
    createDir(dir / "sub")
    writeFile(dir / "!keep.txt", "")
    writeFile(dir / "keep.txt", "")
    writeFile(dir / "sub" / "!drop.txt", "")
    writeFile(dir / "sub" / "drop.txt", "")
    let e = newFilesEditor()
    e.config.picker.ignore = @["\\!keep.txt", "\\!drop.txt"]
    e.typeKeys(":picker files<Enter>")
    check e.state.isPickerOverlay
    check e.settle()
    check e.state.picker.sortedKeys == @["keep.txt", "sub" / "drop.txt"]

  test "With follow, the files through symlinks are listed, but not a loop or a dangling link":
    let outside =
      getTempDir() / ("moe_test_picker_files_outside_" & $getCurrentProcessId())
    removeDir(outside)
    createDir(outside / "o")
    defer:
      removeDir(outside)
    writeFile(outside / "o" / "out.txt", "")
    createDir(dir / "sub")
    writeFile(dir / "a.txt", "")
    writeFile(dir / "sub" / "b.txt", "")
    createSymlink("a.txt", dir / "file-link")
    createSymlink("sub", dir / "dir-link")
    createSymlink(outside / "o", dir / "away")
    createSymlink("..", dir / "sub" / "up")
    # Above the working directory: a loop as well, not a way out.
    createSymlink("..", dir / "parent")
    createSymlink("missing", dir / "dangling")
    for (follow, expected) in [
      (false, @["a.txt", "sub" / "b.txt"]),
      (
        true,
        @[
          "a.txt",
          "away" / "out.txt",
          "dir-link" / "b.txt",
          "file-link",
          "sub" / "b.txt",
        ],
      ),
    ]:
      let e = newFilesEditor()
      e.openFiles(follow = follow)
      check e.settle()
      check e.state.picker.sortedKeys == expected
      check e.state.picker.listStatus == (pssDone, "", "")

  test "With follow, a loop alone leaves no files, not a failure":
    createSymlink(".", dir / "self")
    let e = newFilesEditor()
    e.openFiles(follow = true)
    check e.settle()
    check e.state.picker.listStatus == (pssDone, "", "No files")

  test "With follow, links that lead nowhere alone leave no files, not a failure":
    createSymlink("missing", dir / "dangling")
    # Through a regular file: stat fails with ENOTDIR.
    createSymlink(getAppFilename() / "x", dir / "through")
    let e = newFilesEditor()
    e.openFiles(follow = true)
    check e.settle()
    check e.state.picker.listStatus == (pssDone, "", "No files")

  test "With follow, a link to a file that cannot be read is told":
    # The target is in a directory that cannot be searched, out of the walk:
    # stat fails with EACCES, which is no dangling link.
    let locked =
      getTempDir() / ("moe_test_picker_files_locked_" & $getCurrentProcessId())
    # A run killed before the defer below may have left it locked.
    if dirExists(locked):
      setFilePermissions(locked, {fpUserRead, fpUserWrite, fpUserExec})
    removeDir(locked)
    createDir(locked)
    defer:
      setFilePermissions(locked, {fpUserRead, fpUserWrite, fpUserExec})
      removeDir(locked)
    writeFile(locked / "a.txt", "")
    createSymlink(locked / "a.txt", dir / "link")
    setFilePermissions(locked, {})
    if fileExists(dir / "link"):
      skip() # Run as root.
    else:
      let e = newFilesEditor()
      e.openFiles(follow = true)
      check e.settle()
      let status = e.state.picker.listStatus
      check status.state == pssFailed
      check status.message.endsWith("link': Permission denied")

  test "`:picker files` follows symlinks as [Picker] followSymlinks says":
    writeFile(dir / "a.txt", "")
    createSymlink("a.txt", dir / "link.txt")
    for (follow, expected) in [(false, @["a.txt"]), (true, @["a.txt", "link.txt"])]:
      let e = newFilesEditor()
      e.config.picker.followSymlinks = follow
      e.typeKeys(":picker files<Enter>")
      check e.state.isPickerOverlay
      check e.settle()
      check e.state.picker.sortedKeys == expected

  test "The end of the listing is drawn though no item comes with it":
    # The last frame of a listing may change only how it went.
    let e = newFilesEditor()
    e.openFiles()
    walk()
    let before = e.frameKey
    e.state.picker.advanceListing("", none(MonoTime))
    check not e.state.picker.listing
    check e.frameKey != before

  test "The count says more may come while the files are listed":
    writeFile(dir / "a.txt", "")
    let e = newFilesEditor()
    e.openFiles()
    check e.state.picker.pickerCount == "0/0+"
    check e.settle()
    check e.state.picker.pickerCount == "1/1"

  test "The count says the list may change until it is matched in full":
    # Matched in place, with no thread, the list is whole at once.
    if not matchingThreaded():
      skip()
    else:
      writeFile(dir / "a.txt", "")
      writeFile(dir / "b.txt", "")
      let e = newFilesEditor()
      e.openFiles()
      check e.settle()
      let s = e.state.picker
      var withPlus: PickerLayout
      holdMatching(true)
      try:
        s.advancePicker("a", fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
        check not s.matchedAll
        check s.pickerCount == "2/2+"
        withPlus = e.state.pickerScreenLayout(80, 24)
      finally:
        holdMatching(false)
      s.advancePicker("a", fuzzy = true)
      check s.pickerCount == "1/2"
      # The prompt keeps its width as the `+` goes.
      let without = e.state.pickerScreenLayout(80, 24)
      check without.countX == withPlus.countX
      check without.prompt.width == withPlus.prompt.width

  test "What was listed before the picker closed is kept for a resume":
    writeFile(dir / "a", "")
    writeFile(dir / "b", "")
    let e = newFilesEditor()
    e.openFiles()
    # Listed both, with no frame to take them.
    walk()
    check e.state.picker.items.len == 0
    e.typeKeys("<Esc><Esc>")
    check not e.state.isPickerOverlay
    check e.state.resumePickerOverlay(e.activeWindow)
    e.frame()
    let s = e.state.picker
    check not s.listing
    check s.sortedKeys == @["a", "b"]
    check s.listStatus.state == pssDone

  test "Closed at once, the listing stops and a resume takes what came":
    for i in 0 ..< 50:
      createDir(dir / $i)
      writeFile(dir / $i / "f.txt", "")
    let e = newFilesEditor()
    e.openFiles()
    e.typeKeys("<Esc><Esc>")
    check e.state.resumePickerOverlay(e.activeWindow)
    check e.settle()
    let s = e.state.picker
    check not s.listing
    # The stop may come after the walk ended.
    let status = s.listStatus
    if status.state == pssDone:
      check s.items.len == 50
    else:
      check status.state == pssCut
      check status.note == StoppedNote
      check s.items.len <= 50

  test "A working directory that is gone fails the listing":
    let
      gone = dir / "gone"
      e = newFilesEditor()
    createDir(gone)
    setCurrentDir(gone)
    removeDir(gone)
    e.openFiles()
    check e.state.picker.listStatus.state == pssFailed
    check e.state.picker.listStatus.message.startsWith(
      "Cannot get the working directory"
    )
    check not e.state.picker.listing
    setCurrentDir(dir)

  test "A key of a running register waits for the files, then opens":
    for i in 0 ..< 200:
      createDir(dir / $i)
      writeFile(dir / $i / "f.txt", "")
    writeFile(dir / "zzz.txt", "z\n")
    let e = newFilesEditor()
    e.openFiles()
    # However fast they come, the replay opens the file the query names.
    e.runRegister("zzz<Enter>")
    check not e.state.isPickerOverlay
    check e.activeBuffer.bufferName == some("zzz.txt")
    check not e.waitingInPlace

  test "Resumed, the files listed are kept though one is gone":
    writeFile(dir / "a.txt", "")
    writeFile(dir / "b.txt", "")
    let e = newFilesEditor()
    e.openFiles()
    check e.settle()
    e.typeKeys("<Esc><Esc>")
    removeFile(dir / "a.txt")
    e.typeKeys(":picker resume<Enter>")
    check e.state.isPickerOverlay
    check e.state.picker.sortedKeys == @["a.txt", "b.txt"]

  test "An empty directory says there are no files":
    let e = newFilesEditor()
    e.openFiles()
    check e.settle()
    check e.state.picker.listStatus == (pssDone, "", "No files")

  test "A key typed ahead of the frame finds what was listed":
    writeFile(dir / "a.txt", "a\n")
    writeFile(dir / "b.txt", "b\n")
    let e = newFilesEditor()
    e.openFiles()
    walk()
    check e.state.picker.items.len == 0
    e.typeKeys("b<Enter>")
    check e.activeBuffer.bufferName == some("b.txt")

  test "A file opens by its name relative to the working directory, as :e names it":
    createDir(dir / "sub")
    writeFile(dir / "sub" / "a.txt", "a\n")
    let e = newFilesEditor()
    e.openFiles()
    check e.settle()
    let root = getCurrentDir()
    # Whatever the working directory is by then, as for a resume after a :cd.
    e.typeKeys("<Esc><Esc>")
    setCurrentDir(dir / "sub")
    check e.state.resumePickerOverlay(e.activeWindow)
    e.typeKeys("<Enter>")
    check e.activeBuffer.bufferName == some("a.txt")
    check e.activeBuffer.getLine(0) == "a"
    setCurrentDir(root)

  test "The preview reads the file the list names, also after a :cd":
    createDir(dir / "sub")
    writeFile(dir / "sub" / "a.txt", "a\n")
    let e = newFilesEditor()
    e.openFiles()
    check e.settle()
    let now = getMonoTime()
    e.advancePickerPreview(now, onScreen = true)
    e.advancePickerPreview(now + PreviewSettle, onScreen = true)
    check e.pickerPreviewView(10).buffer.getLine(0) == "a"
    # And after a :cd, as the list still does.
    let root = getCurrentDir()
    e.typeKeys("<Esc><Esc>")
    setCurrentDir(dir / "sub")
    check e.state.resumePickerOverlay(e.activeWindow)
    e.advancePickerPreview(now, onScreen = true)
    e.advancePickerPreview(now + PreviewSettle, onScreen = true)
    check e.pickerPreviewView(10).buffer != nil
    check e.pickerPreviewView(10).buffer.getLine(0) == "a"
    setCurrentDir(root)

  test "A typed Enter opens the best shown, not a better match that came since":
    writeFile(dir / "xmainx.txt", "shown\n")
    writeFile(dir / "main", "came\n")
    let e = newFilesEditor()
    e.state.enterPickerOverlay(PickerSession(title: "Files"), "", e.activeWindow)
    let s = e.state.picker
    s.items.add PickerEntry(
      key: "xmainx.txt", target: PickerTarget(kind: ptkFile, path: dir / "xmainx.txt")
    )
    e.typeKeys("main")
    e.frame()
    check s.items.key(s.rowItem(s.selectedRow)) == "xmainx.txt"
    # Taken after the frame drew the list, and a better match.
    s.items.add PickerEntry(
      key: "main", target: PickerTarget(kind: ptkFile, path: dir / "main")
    )
    e.typeKeys("<Enter>")
    check e.activeBuffer.getLine(0) == "shown"

  test "A replayed move waits for the files, so it lands where it would on all":
    for i in 0 ..< 200:
      createDir(dir / $i)
      writeFile(dir / $i / "f.txt", "")
    writeFile(dir / "zz.txt", "")
    writeFile(dir / "zzz.txt", "")
    writeFile(dir / "zzzz.txt", "")
    # The second best for the query, with all the files listed.
    let listed = newFilesEditor()
    listed.openFiles()
    check listed.settle()
    listed.typeKeys("zz")
    listed.frame()
    let s = listed.state.picker
    let second = s.items.key(s.rowItem(1))
    listed.typeKeys("<Esc><Esc>")

    let e = newFilesEditor()
    e.openFiles()
    e.runRegister("zz<C-n><Enter>")
    check not e.state.isPickerOverlay
    check e.activeBuffer.bufferName == some(second)

  test "The files are listed in path order, whichever came first":
    for name in ["c", "a", "b"]:
      writeFile(dir / name, "")
    let e = newFilesEditor()
    e.openFiles()
    check e.settle()
    let s = e.state.picker
    var rows: seq[string]
    for row in 0 ..< s.rowCount:
      rows.add s.items.key(s.rowItem(row))
    check rows == @["a", "b", "c"]

  test "A replay opens the same of the files that match alike, whichever came first":
    for i in 0 ..< 200:
      createDir(dir / $i)
      writeFile(dir / $i / "f.txt", "")
    createDir(dir / "b")
    createDir(dir / "a")
    writeFile(dir / "b" / "main.txt", "b\n")
    writeFile(dir / "a" / "main.txt", "a\n")
    let e = newFilesEditor()
    e.openFiles()
    e.runRegister("main.txt<Enter>")
    check e.activeBuffer.bufferName == some("a" / "main.txt")

  test "Scrolling the preview leaves the selection following the best":
    writeFile(dir / "xmainx.txt", "shown\n")
    writeFile(dir / "main", "came\n")
    let e = newFilesEditor()
    e.state.enterPickerOverlay(
      PickerSession(title: "Files", previews: true), "", e.activeWindow
    )
    let s = e.state.picker
    s.items.add PickerEntry(
      key: "xmainx.txt", target: PickerTarget(kind: ptkFile, path: dir / "xmainx.txt")
    )
    e.typeKeys("main")
    e.frame()
    e.typeKeys("<S-Down>")
    check s.selected.isNone
    s.items.add PickerEntry(
      key: "main", target: PickerTarget(kind: ptkFile, path: dir / "main")
    )
    e.frame()
    check s.items.key(s.rowItem(s.selectedRow)) == "main"

  test "Scrolling the preview scrolls the item shown, not a better match that came since":
    writeFile(dir / "xmainx.txt", "shown\n")
    writeFile(dir / "main", "came\n")
    let e = newFilesEditor()
    e.state.enterPickerOverlay(
      PickerSession(title: "Files", previews: true), "", e.activeWindow
    )
    let s = e.state.picker
    s.items.add PickerEntry(
      key: "xmainx.txt", target: PickerTarget(kind: ptkFile, path: dir / "xmainx.txt")
    )
    e.typeKeys("main")
    e.frame()
    s.items.add PickerEntry(
      key: "main", target: PickerTarget(kind: ptkFile, path: dir / "main")
    )
    e.typeKeys("<S-Down>")
    check s.rowCount == 1
    check s.items.key(s.rowItem(s.selectedRow)) == "xmainx.txt"

  test "A typed move goes over the rows drawn, not ones that came since":
    let e = newFilesEditor()
    e.state.enterPickerOverlay(PickerSession(title: "Files"), "", e.activeWindow)
    let s = e.state.picker
    s.items.add PickerEntry(
      key: "za.txt", target: PickerTarget(kind: ptkFile, path: dir / "za.txt")
    )
    e.typeKeys("a")
    e.frame()
    s.items.add PickerEntry(
      key: "a.txt", target: PickerTarget(kind: ptkFile, path: dir / "a.txt")
    )
    # Round the one row drawn.
    e.typeKeys("<C-n>")
    check s.rowCount == 1
    check s.items.key(s.rowItem(s.selectedRow)) == "za.txt"

  test "A typed Enter on an empty list drawn beeps, though files came since":
    writeFile(dir / "a.txt", "a\n")
    let e = newFilesEditor()
    e.state.enterPickerOverlay(PickerSession(title: "Files"), "", e.activeWindow)
    let s = e.state.picker
    e.typeKeys("a")
    e.frame()
    s.items.add PickerEntry(
      key: "a.txt", target: PickerTarget(kind: ptkFile, path: dir / "a.txt")
    )
    e.typeKeys("<Enter>")
    check e.state.isPickerOverlay
    check s.rowCount == 0

  test "A key a mapping of a typed key gives does not wait for the files":
    # As `cnoremap <C-j> <Down>`: the user is there, so it acts on the list shown.
    for i in 0 ..< 2000:
      writeFile(dir / ("f" & $i), "")
    let e = newFilesEditor()
    e.openFiles()
    interruptedLooks = 0
    discard e.playbackKeyCombos(keysOf("<C-n>"))
    check interruptedLooks == 0
    check e.state.isPickerOverlay

  test "A typed key asks for the list of its query, before a frame":
    let e = newFilesEditor()
    e.state.enterPickerOverlay(PickerSession(title: "Files"), "", e.activeWindow)
    let s = e.state.picker
    s.items.add PickerEntry(
      key: "main", target: PickerTarget(kind: ptkFile, path: "main")
    )
    e.typeKeys("ma")
    check s.asked.valid
    check s.asked.query == "ma"
    check s.asked.count == 1

  test "Closed, the picker's items are no more the matching thread's":
    let e = newFilesEditor()
    e.state.enterPickerOverlay(PickerSession(title: "Files"), "", e.activeWindow)
    let s = e.state.picker
    for i in 0 ..< 5000:
      s.items.add PickerEntry(
        key: "f" & $i, target: PickerTarget(kind: ptkFile, path: "f" & $i)
      )
    holdMatching(true)
    defer:
      holdMatching(false)
    e.typeKeys("f1")
    var waited = 0
    while not matchingFor(s.matchState) and waited < 2000:
      sleep(1)
      inc waited
    check matchingFor(s.matchState)
    e.typeKeys("<Esc><Esc>")
    check not e.state.isPickerOverlay
    check not matchingFor(s.matchState)

  test "Ctrl-C stops a replayed key's wait for the list":
    let e = newFilesEditor()
    e.blockingWait.interrupted = proc(): bool {.closure, gcsafe, raises: [].} =
      true
    e.state.enterPickerOverlay(PickerSession(title: "Files"), "", e.activeWindow)
    let s = e.state.picker
    for i in 0 ..< 5000:
      s.items.add PickerEntry(
        key: "f" & $i, target: PickerTarget(kind: ptkFile, path: "f" & $i)
      )
    holdMatching(true)
    defer:
      holdMatching(false)
    let started = getMonoTime()
    e.runRegister("f1<C-n>")
    check getMonoTime() - started < initDuration(seconds = 5)
    check e.state.isPickerOverlay
    check e.state.input.line.text == "f1"
    check s.selected.isNone
    check not s.matchedAll

  test "A failure of the matching is told once, each kept in the message log":
    proc failures(): int =
      for message in getMessageLog():
        if message.startsWith("Picker matching failed: "):
          inc result

    let e = newFilesEditor()
    let s = PickerSession(title: "Items")
    for i in 0 ..< 5000:
      s.items.add PickerEntry(key: "file" & $i)
    let before = failures()
    failMerges(true)
    try:
      e.state.enterPickerOverlay(s, "f1", e.activeWindow)
      check e.waitUntil(
        proc(): bool =
          failures() == before + 1
      )
      check e.state.statusMessage.startsWith("Picker matching failed: ")
      check s.rowCount == 0
      # Resumed with another query, it fails again.
      e.state.enterPickerOverlay(s, "f2", e.activeWindow)
      check e.waitUntil(
        proc(): bool =
          failures() == before + 2
      )
      check e.state.statusMessage == ""
    finally:
      failMerges(false)
    e.state.enterPickerOverlay(s, "f3", e.activeWindow)
    check e.waitUntil(
      proc(): bool =
        s.matchedAll and s.rowCount > 0
    )
    check failures() == before + 2

suite "picker: a frame's spare time":
  var home: string
  setup:
    home = getCurrentDir()
    createDir(dir)
    setCurrentDir(dir)
  teardown:
    setCurrentDir(home)
    removeDir(dir)

  proc openListed(): Editor =
    ## A files picker whose walk listed its files, none of them taken yet.
    for i in 0 ..< 2000:
      writeFile(dir / ("f" & $i & ".txt"), "")
    result = newFilesEditor()
    result.openFiles()
    walk()

  proc later(ms: int): MonoTime =
    getMonoTime() + initDuration(milliseconds = ms)

  test "With no input waiting, it takes what the walk listed":
    let e = openListed()
    var asked = 0
    e.inputArrived = proc(): bool {.gcsafe, raises: [].} =
      inc asked
      false
    e.advancePickerInSpareTime(initDuration(milliseconds = 4), later(5000))
    check e.state.picker.items.len == 2000
    check e.state.picker.matchedAll
    check asked > 0

  test "Input waiting stops it before it takes anything":
    let e = openListed()
    e.inputArrived = proc(): bool {.gcsafe, raises: [].} =
      true
    e.advancePickerInSpareTime(initDuration(milliseconds = 4), later(5000))
    check e.state.picker.items.len == 0

  test "No time left for a step takes nothing":
    let e = openListed()
    e.inputArrived = proc(): bool {.gcsafe, raises: [].} =
      false
    e.advancePickerInSpareTime(initDuration(milliseconds = 4), later(2))
    check e.state.picker.items.len == 0

  test "A frontend that cannot tell takes nothing beyond a frame's share":
    let e = openListed()
    check e.inputArrived.isNil
    e.advancePickerInSpareTime(initDuration(milliseconds = 4), later(5000))
    check e.state.picker.items.len == 0

suite "picker: files rootPrefix":
  test "A root gets one separator at its end, an empty root none":
    check rootPrefix("/home/u") == "/home/u" & DirSep
    check rootPrefix("/") == "/"
    check rootPrefix("") == ""
    var items: PickerItems
    items.addFile("src/a.nim")
    check items.targetOf(0, rootPrefix("")).path == "src/a.nim"
    check items.targetOf(0, rootPrefix("/r")).path == "/r/src/a.nim"

  test "A file shown otherwise than its path opens by its path":
    var items: PickerItems
    items.addFile("a\x01b")
    check items.key(0) != "a\x01b"
    check items.targetOf(0, "/r/").path == "/r/a\x01b"
