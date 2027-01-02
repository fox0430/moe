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

import std/[unittest, os, times, options, strutils, unicode]
import pkg/[celina, results]

import ../src/moepkg/filer {.all.}
import ../src/moepkg/[buffer, highlight, color, unicode_utils]

suite "Filer - FileEntry":
  test "isDirectory returns true for directory":
    let entry = FileEntry(
      name: "testdir",
      kind: fekDirectory,
      size: 0,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekDirectory,
    )
    check entry.isDirectory == true

  test "isDirectory returns true for symlink to directory":
    let entry = FileEntry(
      name: "linkdir",
      kind: fekSymlink,
      size: 0,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekDirectory,
    )
    check entry.isDirectory == true

  test "isDirectory returns false for file":
    let entry = FileEntry(
      name: "testfile.txt",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check entry.isDirectory == false

  test "isDirectory returns false for symlink to file":
    let entry = FileEntry(
      name: "linkfile",
      kind: fekSymlink,
      size: 0,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check entry.isDirectory == false

suite "Filer - FilerState creation":
  setup:
    let testDir = getTempDir() / "moe_filer_test"
    createDir(testDir)

  teardown:
    removeDir(testDir)

  test "newFilerState creates state with correct path":
    let state = newFilerState(testDir)
    check state.currentPath == absolutePath(testDir)
    check state.showHidden == true

suite "Filer - Directory navigation":
  setup:
    let testDir = getTempDir() / "moe_filer_test"
    createDir(testDir)
    createDir(testDir / "subdir1")
    createDir(testDir / "subdir2")
    writeFile(testDir / "file1.txt", "content1")
    writeFile(testDir / "file2.txt", "content2")

  teardown:
    removeDir(testDir)

  test "refresh loads directory contents":
    let state = newFilerState(testDir)
    # Should have ".." plus 2 subdirs and 2 files
    check state.entries.len == 5
    check state.entries[0].name == ".."

  test "enterDirectory changes current path":
    let state = newFilerState(testDir)
    let subdir = testDir / "subdir1"
    check state.enterDirectory(subdir) == true
    check state.currentPath == absolutePath(subdir)

  test "enterDirectory returns false for non-existent directory":
    let state = newFilerState(testDir)
    check state.enterDirectory("/nonexistent/path") == false
    check state.currentPath == absolutePath(testDir)

suite "Filer - Hidden files":
  setup:
    let testDir = getTempDir() / "moe_filer_test"
    createDir(testDir)
    writeFile(testDir / "visible.txt", "")
    writeFile(testDir / ".hidden", "")

  teardown:
    removeDir(testDir)

  test "hidden files are shown by default":
    let state = newFilerState(testDir)
    check state.showHidden == true
    # Should have "..", ".hidden", and "visible.txt"
    check state.entries.len == 3
    var hasHidden = false
    for entry in state.entries:
      if entry.name == ".hidden":
        hasHidden = true
    check hasHidden == true

  test "toggleHidden hides hidden files":
    let state = newFilerState(testDir)
    state.toggleHidden()
    check state.showHidden == false
    # Should have ".." and "visible.txt" only
    check state.entries.len == 2
    var hasHidden = false
    for entry in state.entries:
      if entry.name == ".hidden":
        hasHidden = true
    check hasHidden == false

  test "rowLeft":
    check rowLeft(["a", "b", "c"], ["b", "c"], 0) == 0
    check rowLeft(["a", "b", "c"], ["a", "b"], 2) == 1
    check rowLeft(["a", "b", "c"], ["c", "a", "b"], 1) == 2
    check rowLeft(["a"], [], 0) == 0
    check rowLeft([], ["a"], 3) == 0

  test "toggleHidden can show again":
    let state = newFilerState(testDir)
    state.toggleHidden()
    state.toggleHidden()
    check state.showHidden == true
    check state.entries.len == 3

suite "Filer - Entry queries":
  setup:
    let testDir = getTempDir() / "moe_filer_test"
    createDir(testDir)
    writeFile(testDir / "test.txt", "content")

  teardown:
    removeDir(testDir)

  test "entryAt returns the entry of a row, none past the last":
    let state = newFilerState(testDir)
    check state.entryAt(1).get.name == "test.txt"
    check state.entryAt(2).isNone
    check state.entryAt(-1).isNone

  test "rowOf finds an entry by name, else the first row":
    let state = newFilerState(testDir)
    check state.rowOf("test.txt") == 1
    check state.rowOf("missing") == 0

  test "pathOf returns the full path, the parent's for ..":
    let state = newFilerState(testDir)
    check state.pathOf(state.entries[1]) == absolutePath(testDir) / "test.txt"
    check state.pathOf(state.entries[0]) == parentDir(absolutePath(testDir))

suite "Filer - File deletion":
  setup:
    let testDir = getTempDir() / "moe_filer_test"
    createDir(testDir)
    writeFile(testDir / "deleteme.txt", "content")
    createDir(testDir / "deletedir")
    writeFile(testDir / "deletedir" / "inner.txt", "inner")
    let state = newFilerState(testDir)

  teardown:
    removeDir(testDir)

  test "deleteEntry deletes a file":
    check state.deleteEntry(testDir / "deleteme.txt").isOk
    check not fileExists(testDir / "deleteme.txt")
    check state.entries.len == 2

  test "deleteEntry deletes a directory recursively":
    check state.deleteEntry(testDir / "deletedir").isOk
    check not dirExists(testDir / "deletedir")

  test "deleteEntry refuses what is not listed, the parent included":
    check state.deleteEntry(testDir.parentDir).isErr
    check state.deleteEntry(testDir / "missing").isErr
    check dirExists(testDir)

suite "Filer - File info":
  setup:
    let testDir = getTempDir() / "moe_filer_test"
    createDir(testDir)
    writeFile(testDir / "info.txt", "test content")
    createDir(testDir / "infodir")

  teardown:
    removeDir(testDir)

  test "entryInfo returns info for file":
    let state = newFilerState(testDir)
    let info = state.entries[state.rowOf("info.txt")].entryInfo
    check info.contains("info.txt")
    check info.contains("[File]")

  test "entryInfo returns info for directory":
    let state = newFilerState(testDir)
    let info = state.entries[state.rowOf("infodir")].entryInfo
    check info.contains("infodir")
    check info.contains("[Dir]")

  test "entryInfo returns parent directory for ..":
    let state = newFilerState(testDir)
    let info = state.entries[0].entryInfo
    check info == "Parent directory"

suite "Filer - Sorting":
  setup:
    let testDir = getTempDir() / "moe_filer_test"
    createDir(testDir)
    writeFile(testDir / "zebra.txt", "")
    writeFile(testDir / "apple.txt", "")
    createDir(testDir / "zdir")
    createDir(testDir / "adir")

  teardown:
    removeDir(testDir)

  test "directories appear before files":
    let state = newFilerState(testDir)
    # After "..", directories should come first
    var seenFile = false
    for entry in state.entries[1 ..^ 1]:
      if entry.kind == fekFile:
        seenFile = true
      elif entry.kind == fekDirectory and seenFile:
        # Found a directory after a file - fail
        check false

  test "entries are sorted alphabetically within type":
    let state = newFilerState(testDir)
    # Find directories (skip "..")
    var dirs: seq[string] = @[]
    var files: seq[string] = @[]
    for entry in state.entries[1 ..^ 1]:
      if entry.kind == fekDirectory:
        dirs.add(entry.name)
      else:
        files.add(entry.name)
    # Check directories are sorted
    check dirs.len == 2
    check dirs[0].toLowerAscii < dirs[1].toLowerAscii
    # Check files are sorted
    check files.len == 2
    check files[0].toLowerAscii < files[1].toLowerAscii

suite "Filer - Root directory":
  test "root directory has no parent entry":
    let state = newFilerState("/")
    # Root should not have ".." entry
    for entry in state.entries:
      check entry.name != ".."

suite "Filer - Empty directory":
  setup:
    let testDir = getTempDir() / "moe_filer_test_empty"
    createDir(testDir)

  teardown:
    removeDir(testDir)

  test "empty directory has only parent entry":
    let state = newFilerState(testDir)
    check state.entries.len == 1
    check state.entries[0].name == ".."

suite "Filer - Symlinks":
  setup:
    let testDir = getTempDir() / "moe_filer_test_symlink"
    createDir(testDir)
    writeFile(testDir / "realfile.txt", "content")
    createDir(testDir / "realdir")
    createSymlink(testDir / "realfile.txt", testDir / "linktofile")
    createSymlink(testDir / "realdir", testDir / "linktodir")

  teardown:
    removeDir(testDir)

  test "symlink to file is detected":
    let state = newFilerState(testDir)
    var found = false
    for entry in state.entries:
      if entry.name == "linktofile":
        found = true
        check entry.kind == fekSymlink
        check entry.targetKind == fekFile
        check entry.isDirectory == false
    check found == true

  test "symlink to directory is detected":
    let state = newFilerState(testDir)
    var found = false
    for entry in state.entries:
      if entry.name == "linktodir":
        found = true
        check entry.kind == fekSymlink
        check entry.targetKind == fekDirectory
        check entry.isDirectory == true
    check found == true

  test "entryInfo shows symlink to file":
    let state = newFilerState(testDir)
    let info = state.entries[state.rowOf("linktofile")].entryInfo
    check info.contains("linktofile")
    check info.contains("[Symlink->File]")

  test "entryInfo shows symlink to directory":
    let state = newFilerState(testDir)
    let info = state.entries[state.rowOf("linktodir")].entryInfo
    check info.contains("linktodir")
    check info.contains("[Symlink->Dir]")

  test "deleteEntry deletes a symlink":
    let state = newFilerState(testDir)
    check state.deleteEntry(testDir / "linktofile").isOk
    check symlinkExists(testDir / "linktofile") == false
    # Original file should still exist
    check fileExists(testDir / "realfile.txt") == true

suite "Filer - Executable files":
  setup:
    let testDir = getTempDir() / "moe_filer_test_exec"
    createDir(testDir)
    writeFile(testDir / "script.sh", "#!/bin/bash\necho hello")
    setFilePermissions(testDir / "script.sh", {fpUserRead, fpUserWrite, fpUserExec})
    writeFile(testDir / "normal.txt", "content")

  teardown:
    removeDir(testDir)

  test "executable file is detected":
    let state = newFilerState(testDir)
    var foundExec = false
    var foundNormal = false
    for entry in state.entries:
      if entry.name == "script.sh":
        foundExec = true
        check entry.isExecutable == true
      if entry.name == "normal.txt":
        foundNormal = true
        check entry.isExecutable == false
    check foundExec == true
    check foundNormal == true

  test "entryInfo shows executable flag":
    let state = newFilerState(testDir)
    let info = state.entries[state.rowOf("script.sh")].entryInfo
    check info.contains("[x]")

suite "Filer - File size formatting":
  setup:
    let testDir = getTempDir() / "moe_filer_test_size"
    createDir(testDir)

  teardown:
    removeDir(testDir)

  test "small file shows bytes":
    writeFile(testDir / "small.txt", "x".repeat(500))
    let state = newFilerState(testDir)
    let info = state.entries[state.rowOf("small.txt")].entryInfo
    check info.contains(" B")

  test "kilobyte file shows KB":
    writeFile(testDir / "medium.txt", "x".repeat(2048))
    let state = newFilerState(testDir)
    let info = state.entries[state.rowOf("medium.txt")].entryInfo
    check info.contains(" KB")

suite "Filer - Trailing slash normalization":
  test "newFilerState strips trailing slash":
    let state = newFilerState("/tmp/")
    check state.currentPath == "/tmp"

  test "newFilerState preserves root path":
    let state = newFilerState("/")
    check state.currentPath == "/"

  test "enterDirectory strips trailing slash":
    let state = newFilerState("/tmp")
    check state.enterDirectory("/tmp/") == true
    check state.currentPath == "/tmp"

suite "Filer - Tilde expansion":
  test "newFilerState expands tilde":
    let state = newFilerState("~")
    check state.currentPath == normalizedPath(expandTilde("~"))
    check state.currentPath != "~"

suite "Filer - Refresh behavior":
  setup:
    let testDir = getTempDir() / "moe_filer_test_refresh"
    createDir(testDir)
    writeFile(testDir / "initial.txt", "")

  teardown:
    removeDir(testDir)

  test "refresh updates entries when files are added":
    let state = newFilerState(testDir)
    check state.entries.len == 2 # ".." and "initial.txt"

    writeFile(testDir / "new.txt", "")
    state.refresh()

    check state.entries.len == 3

suite "Filer - pathToIcon":
  test "Directory icon":
    let entry = FileEntry(
      name: "mydir",
      kind: fekDirectory,
      size: 0,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekDirectory,
    )
    check pathToIcon(entry) == "📁 "

  test "Nim file icon":
    let entry = FileEntry(
      name: "main.nim",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "👑 "

  test "Executable file icon":
    let entry = FileEntry(
      name: "run",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: true,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "🏃 "

  test "Dockerfile icon":
    let entry = FileEntry(
      name: "Dockerfile",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "🐳 "

  test "Unknown extension icon":
    let entry = FileEntry(
      name: "data.xyz",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "📄 "

suite "Filer - createFilerTextBuffer":
  test "Buffer line count equals entries":
    let entries = @[
      FileEntry(
        name: "dir1",
        kind: fekDirectory,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      ),
      FileEntry(
        name: "file1.txt",
        kind: fekFile,
        size: 100,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      ),
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.len == entries.len

  test "Buffer with icons enabled":
    let entries = @[
      FileEntry(
        name: "main.nim",
        kind: fekFile,
        size: 100,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(true)
    check buf.getLine(0) == "main.nim"
    check state.marks == @[" 👑 "]
    check state.markWidth == 4

  test "Buffer without icons shows kind markers":
    let entries = @[
      FileEntry(
        name: "mydir",
        kind: fekDirectory,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.getLine(0) == "mydir/"
    check state.marks == @[" ▸ "]
    check state.markWidth == 3

  test "A name that is not UTF-8 is colored to its end":
    let state = FilerState(
      currentPath: "/tmp",
      entries: @[
        FileEntry(
          name: "caf\xE9.backup",
          kind: fekDirectory,
          modified: getTime(),
          targetKind: fekDirectory,
        ),
        FileEntry(name: "z", kind: fekFile, modified: getTime(), targetKind: fekFile),
      ],
    )
    let buf = state.createFilerTextBuffer(false)
    for col in 0 ..< buf.getLine(0).charLen:
      checkpoint "column " & $col
      check buf.highlight.getColorPair(0, col) == EditorColorPairIndex.filerDirectory

  test "A one-cell icon's mark is padded to the mark width":
    let state = FilerState(
      currentPath: "/tmp",
      entries: @[
        FileEntry(name: "a.hs", kind: fekFile, modified: getTime(), targetKind: fekFile)
      ],
    )
    discard state.createFilerTextBuffer(true)
    check state.marks == @[" λ  "]

  test "Buffer is read-only and utility":
    let state = FilerState(currentPath: "/tmp", entries: @[], showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.readOnly == true
    check buf.isUtilityBuffer == true

  test "Highlight segments count matches entries + 1":
    let entries = @[
      FileEntry(
        name: "dir1",
        kind: fekDirectory,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      ),
      FileEntry(
        name: "file.txt",
        kind: fekFile,
        size: 100,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      ),
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check not buf.highlight.isNil
    # 1 per entry
    check buf.highlight.colorSegments.len == entries.len

  test "filePath is set to currentPath":
    let state = FilerState(currentPath: "/home/user", entries: @[], showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.fullPath.isSome
    check $buf.fullPath.get == "/home/user"

  test "highlightNeedsUpdate is false":
    let state = FilerState(currentPath: "/tmp", entries: @[], showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.highlightNeedsUpdate == false

  test "A line break in a name takes no second row":
    let state = FilerState(
      currentPath: "/tmp",
      entries: @[
        FileEntry(name: "a\nb", kind: fekFile, modified: getTime(), targetKind: fekFile),
        FileEntry(name: "c", kind: fekFile, modified: getTime(), targetKind: fekFile),
      ],
    )
    let buf = state.createFilerTextBuffer(false)
    check buf.len == 2
    check buf.getLine(0) == "a b"
    check buf.getLine(1) == "c"

  test "Directory entry line ends with slash":
    let entries = @[
      FileEntry(
        name: "mydir",
        kind: fekDirectory,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.getLine(0).endsWith("mydir/")

  test "File entry line does not end with slash":
    let entries = @[
      FileEntry(
        name: "file.txt",
        kind: fekFile,
        size: 100,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.getLine(0).endsWith("file.txt")
    check not buf.getLine(0).endsWith("/")

  test "Symlink entry without icons shows @ marker":
    let entries = @[
      FileEntry(
        name: "link",
        kind: fekSymlink,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.getLine(0) == "link"
    check state.marks == @[" @ "]

  test "Directory entry highlight uses filerDirectory color":
    let entries = @[
      FileEntry(
        name: "dir1",
        kind: fekDirectory,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.highlight.colorSegments[0].color == EditorColorPairIndex.filerDirectory

  test "Entry highlight does not store the theme's italic":
    let saved = themeColors
    var colors = saved
    for pair in colors.mitems:
      pair.italic = true
    setThemeColors(colors)
    defer:
      setThemeColors(saved)

    let state = FilerState(
      currentPath: "/tmp",
      entries: @[
        FileEntry(
          name: "dir1",
          kind: fekDirectory,
          modified: getTime(),
          targetKind: fekDirectory,
        ),
        FileEntry(
          name: "file1", kind: fekFile, modified: getTime(), targetKind: fekFile
        ),
      ],
    )
    for seg in state.createFilerTextBuffer(false).highlight.colorSegments:
      check Italic notin seg.style.modifiers

  test "Symlink-to-file highlight uses filerSymlink color":
    let entries = @[
      FileEntry(
        name: "link",
        kind: fekSymlink,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.highlight.colorSegments[0].color == EditorColorPairIndex.filerSymlink

  test "Symlink-to-dir highlight uses filerSymlinkDir color":
    let entries = @[
      FileEntry(
        name: "linkdir",
        kind: fekSymlink,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.highlight.colorSegments[0].color == EditorColorPairIndex.filerSymlinkDir

  test "Hidden file highlight uses filerHiddenFile color":
    let entries = @[
      FileEntry(
        name: ".hidden",
        kind: fekFile,
        size: 0,
        modified: getTime(),
        isHidden: true,
        isExecutable: false,
        targetKind: fekFile,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: true)
    let buf = state.createFilerTextBuffer(false)
    check buf.highlight.colorSegments[0].color == EditorColorPairIndex.filerHiddenFile

  test "Executable file highlight uses filerExecutable color":
    let entries = @[
      FileEntry(
        name: "run.sh",
        kind: fekFile,
        size: 100,
        modified: getTime(),
        isHidden: false,
        isExecutable: true,
        targetKind: fekFile,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.highlight.colorSegments[0].color == EditorColorPairIndex.filerExecutable

  test "Normal file highlight uses default color":
    let entries = @[
      FileEntry(
        name: "normal.txt",
        kind: fekFile,
        size: 100,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.highlight.colorSegments[0].color == EditorColorPairIndex.file
    check buf.highlight.cursorLineColor == some(EditorColorPairIndex.currentFile)

  test "Symlink to directory shows folder icon with icons enabled":
    let entries = @[
      FileEntry(
        name: "linkdir",
        kind: fekSymlink,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    discard state.createFilerTextBuffer(true)
    check state.marks[0].contains("📁")

  test "Symlink to directory line ends with slash":
    let entries = @[
      FileEntry(
        name: "linkdir",
        kind: fekSymlink,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    check buf.getLine(0).endsWith("linkdir/")

suite "Filer - createFilerTextBuffer highlight width unicode":
  test "Highlight width correct for multibyte filename without icons":
    let entries = @[
      FileEntry(
        name: "日本語.txt",
        kind: fekFile,
        size: 100,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    let line = buf.getLine(0)
    check line.toRunes.len < line.len
    check buf.highlight.colorSegments[0].lastColumn == max(0, line.toRunes.high)

  test "Highlight covers only the name with icons enabled":
    let entries = @[
      FileEntry(
        name: "mydir",
        kind: fekDirectory,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(true)
    check buf.getLine(0) == "mydir/"
    check buf.highlight.colorSegments[0].lastColumn == 5

  test "Highlight width correct for multiple entries with mixed unicode":
    let entries = @[
      FileEntry(
        name: "a.txt",
        kind: fekFile,
        size: 100,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      ),
      FileEntry(
        name: "日本語.nim",
        kind: fekFile,
        size: 100,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      ),
      FileEntry(
        name: "dir",
        kind: fekDirectory,
        size: 0,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekDirectory,
      ),
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(true)
    check buf.highlight.colorSegments.len == entries.len
    for i in 0 ..< entries.len:
      let line = buf.getLine(i)
      check buf.highlight.colorSegments[i].lastColumn == max(0, line.toRunes.high)
      check buf.highlight.colorSegments[i].firstRow == i
      check buf.highlight.colorSegments[i].lastRow == i

  test "Highlight width for ascii only matches both byte and rune length":
    let entries = @[
      FileEntry(
        name: "a.txt",
        kind: fekFile,
        size: 100,
        modified: getTime(),
        isHidden: false,
        isExecutable: false,
        targetKind: fekFile,
      )
    ]
    let state = FilerState(currentPath: "/tmp", entries: entries, showHidden: false)
    let buf = state.createFilerTextBuffer(false)
    let line = buf.getLine(0)
    # Without icons and ascii-only, byte and rune lengths coincide except for marker
    check line.toRunes.len == line.len
    check buf.highlight.colorSegments[0].lastColumn == max(0, line.toRunes.high)
    check buf.highlight.colorSegments[0].lastColumn == max(0, line.high)

suite "Filer - pathToIcon additional":
  test "Symlink to directory icon":
    let entry = FileEntry(
      name: "link",
      kind: fekSymlink,
      size: 0,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekDirectory,
    )
    check pathToIcon(entry) == "📁 "

  test "Python file icon":
    let entry = FileEntry(
      name: "script.py",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "🐍 "

  test "Rust file icon":
    let entry = FileEntry(
      name: "main.rs",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "🦀 "

  test "Go file icon":
    let entry = FileEntry(
      name: "main.go",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "🐹 "

  test "Shell script icon":
    let entry = FileEntry(
      name: "build.sh",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "🐚 "

  test "Dockerfile variant icon":
    let entry = FileEntry(
      name: "Dockerfile.dev",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "🐳 "

  test "No extension file icon":
    let entry = FileEntry(
      name: "Makefile",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "📄 "

  test "Lock file icon":
    let entry = FileEntry(
      name: "package.lock",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "🔒 "

  test "Nix file icon":
    let entry = FileEntry(
      name: "default.nix",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "❄ "

  test "TOML file icon":
    let entry = FileEntry(
      name: "config.toml",
      kind: fekFile,
      size: 100,
      modified: getTime(),
      isHidden: false,
      isExecutable: false,
      targetKind: fekFile,
    )
    check pathToIcon(entry) == "⚙ "
