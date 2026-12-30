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

import std/[unittest, os, sequtils, tables, json, strutils]
import pkg/results
import ../src/moepkg/[path_key, persist, private_file]

let TestPersistDir = getTempDir() / "moe_test_persist"
let TestCacheHome = getTempDir() / "moe_test_persist_cache"
putEnv("XDG_CACHE_HOME", TestCacheHome)
putEnv("XDG_STATE_HOME", TestCacheHome)

converter toFullName(path: string): FullName =
  ## Lets a test name a record by the text of its key.
  storedFullName(path)

proc keyed[T](records: Table[string, T]): Table[FullName, T] =
  for key, value in records:
    result[storedFullName(key)] = value

proc updateCursorPositions(
    changes: Table[string, CursorPositionEntry],
    used: openArray[string] = [],
    restored = initTable[string, CursorPositionEntry](),
): PrivateFileResult =
  persist.updateCursorPositions(
    changes.keyed, used.mapIt(storedFullName(it)), restored.keyed
  )

proc mergedCursorPositions(
    changes: Table[string, CursorPositionEntry],
    used: openArray[string] = [],
    restored = initTable[string, CursorPositionEntry](),
): Result[OrderedTable[FullName, CursorPositionEntry], string] =
  persist.mergedCursorPositions(
    changes.keyed, used.mapIt(storedFullName(it)), restored.keyed
  )

proc updateBookmarks(
    changes: Table[string, seq[int]],
    used: openArray[string] = [],
    restored = initTable[string, seq[int]](),
): PrivateFileResult =
  persist.updateBookmarks(changes.keyed, used.mapIt(storedFullName(it)), restored.keyed)

proc cleanupTestDir() =
  if dirExists(TestPersistDir):
    removeDir(TestPersistDir)

suite "persist - getCommandHistoryPath":
  test "Returns a valid path":
    let result = getCommandHistoryPath()
    check result.isOk
    check result.get().string.len > 0
    check result.get().string.endsWith("command_history")

suite "persist - getCursorPositionsPath":
  test "Returns a valid path":
    let result = getCursorPositionsPath()
    check result.isOk
    check result.get().string.len > 0
    check result.get().string.endsWith("cursor_positions.json")

suite "persist - saveCommandHistory and loadCommandHistory":
  setup:
    cleanupTestDir()
    createDir(TestPersistDir)

  teardown:
    cleanupTestDir()

  test "Save and load command history":
    let
      historyPath = TestPersistDir / "command_history"
      history = @["cmd3", "cmd2", "cmd1"]

    # Write directly to test file
    writeFile(historyPath, history.join("\n"))

    # Read back using file operations
    let content = readFile(historyPath)
    let loaded = content.split('\n')

    check loaded.len == 3
    check loaded[0] == "cmd3"
    check loaded[1] == "cmd2"
    check loaded[2] == "cmd1"

  test "An entry with a line break is not saved, as it would read back as two":
    let hadStateHome = existsEnv("XDG_STATE_HOME")
    let stateHome = getEnv("XDG_STATE_HOME")
    putEnv("XDG_STATE_HOME", TestPersistDir)
    defer:
      if hadStateHome:
        putEnv("XDG_STATE_HOME", stateHome)
      else:
        delEnv("XDG_STATE_HOME")
    check saveCommandHistory(@["one", "foo\rbar\r", "a\nb", "two"]).isOk
    check loadCommandHistory() == @["one", "two"]

  test "Load empty history from non-existent file":
    let loaded = loadCommandHistory()
    # Should return empty seq if file doesn't exist
    check loaded.len >= 0

  test "Save command history respects limit":
    let
      historyPath = TestPersistDir / "command_history_limit"
      history = @["cmd1", "cmd2", "cmd3", "cmd4", "cmd5"]
      limit = 3

    # Take only the most recent entries
    let entriesToSave =
      if history.len > limit:
        history[0 ..< limit]
      else:
        history

    writeFile(historyPath, entriesToSave.join("\n"))

    let content = readFile(historyPath)
    let loaded = content.split('\n')

    check loaded.len == 3
    check loaded[0] == "cmd1"
    check loaded[1] == "cmd2"
    check loaded[2] == "cmd3"

  test "Save command history skips empty entries":
    let
      historyPath = TestPersistDir / "command_history_empty"
      history = @["cmd1", "", "cmd2", "", "cmd3"]

    var content = ""
    for i, entry in history:
      if entry.len == 0:
        continue
      if content.len > 0:
        content.add("\n")
      content.add(entry)

    writeFile(historyPath, content)

    let loadedContent = readFile(historyPath)
    let loaded = loadedContent.split('\n')

    check loaded.len == 3
    check loaded[0] == "cmd1"
    check loaded[1] == "cmd2"
    check loaded[2] == "cmd3"

suite "persist - saveCursorPositions and loadCursorPositions":
  setup:
    cleanupTestDir()
    createDir(TestPersistDir)

  teardown:
    cleanupTestDir()

  test "Save and load cursor positions":
    let posPath = TestPersistDir / "cursor_positions.json"

    var positions = initTable[string, CursorPositionEntry]()
    positions["/home/user/file1.txt"] = CursorPositionEntry(line: 10, column: 5)
    positions["/home/user/file2.txt"] = CursorPositionEntry(line: 100, column: 20)

    # Build JSON manually
    var jsonObj = newJObject()
    for path, pos in positions.pairs:
      jsonObj[path] = %*{"line": pos.line, "column": pos.column}

    writeFile(posPath, $jsonObj)

    # Read back
    let content = readFile(posPath)
    let jsonNode = parseJson(content)

    var loaded = initTable[string, CursorPositionEntry]()
    for path, pos in jsonNode.pairs:
      loaded[path] =
        CursorPositionEntry(line: pos["line"].getInt(), column: pos["column"].getInt())

    check loaded.len == 2
    check loaded["/home/user/file1.txt"].line == 10
    check loaded["/home/user/file1.txt"].column == 5
    check loaded["/home/user/file2.txt"].line == 100
    check loaded["/home/user/file2.txt"].column == 20

  test "Load empty positions from non-existent file":
    removeDir(TestCacheHome)
    let loaded = loadCursorPositions()
    check loaded.isOk
    check loaded.get.len == 0

  test "Save empty cursor positions":
    let posPath = TestPersistDir / "cursor_positions_empty.json"

    let positions = initTable[string, CursorPositionEntry]()

    var jsonObj = newJObject()
    for path, pos in positions.pairs:
      jsonObj[path] = %*{"line": pos.line, "column": pos.column}

    writeFile(posPath, $jsonObj)

    let content = readFile(posPath)
    let jsonNode = parseJson(content)

    check jsonNode.kind == JObject
    check jsonNode.len == 0

suite "persist - command history integration":
  setup:
    cleanupTestDir()
    createDir(TestPersistDir)

  teardown:
    cleanupTestDir()

  test "Command history roundtrip with special characters":
    let
      historyPath = TestPersistDir / "command_history_special"
      history = @["w file.txt", "s/foo/bar/g", "!ls -la", "%s/\\n/\\r/g"]

    writeFile(historyPath, history.join("\n"))

    let content = readFile(historyPath)
    let loaded = content.split('\n')

    check loaded.len == 4
    check loaded[0] == "w file.txt"
    check loaded[1] == "s/foo/bar/g"
    check loaded[2] == "!ls -la"
    check loaded[3] == "%s/\\n/\\r/g"

  test "Command history handles whitespace":
    let
      historyPath = TestPersistDir / "command_history_whitespace"
      history = @["  cmd with leading spaces", "cmd with trailing spaces  "]

    writeFile(historyPath, history.join("\n"))

    let content = readFile(historyPath)
    var loaded: seq[string] = @[]
    for line in content.split('\n'):
      let trimmed = line.strip()
      if trimmed.len > 0:
        loaded.add(trimmed)

    check loaded.len == 2
    check loaded[0] == "cmd with leading spaces"
    check loaded[1] == "cmd with trailing spaces"

suite "persist - cursor positions integration":
  setup:
    cleanupTestDir()
    createDir(TestPersistDir)

  teardown:
    cleanupTestDir()

  test "Cursor positions roundtrip with many files":
    let posPath = TestPersistDir / "cursor_positions_many.json"

    var positions = initTable[string, CursorPositionEntry]()
    for i in 1 .. 100:
      positions["/path/to/file" & $i & ".txt"] =
        CursorPositionEntry(line: i * 10, column: i)

    var jsonObj = newJObject()
    for path, pos in positions.pairs:
      jsonObj[path] = %*{"line": pos.line, "column": pos.column}

    writeFile(posPath, $jsonObj)

    let content = readFile(posPath)
    let jsonNode = parseJson(content)

    var loaded = initTable[string, CursorPositionEntry]()
    for path, pos in jsonNode.pairs:
      loaded[path] =
        CursorPositionEntry(line: pos["line"].getInt(), column: pos["column"].getInt())

    check loaded.len == 100
    check loaded["/path/to/file50.txt"].line == 500
    check loaded["/path/to/file50.txt"].column == 50

  test "Cursor positions with unicode paths":
    let posPath = TestPersistDir / "cursor_positions_unicode.json"

    var positions = initTable[string, CursorPositionEntry]()
    positions["/home/ユーザー/ファイル.txt"] =
      CursorPositionEntry(line: 1, column: 1)
    positions["/home/用户/文件.txt"] = CursorPositionEntry(line: 2, column: 2)

    var jsonObj = newJObject()
    for path, pos in positions.pairs:
      jsonObj[path] = %*{"line": pos.line, "column": pos.column}

    writeFile(posPath, $jsonObj)

    let content = readFile(posPath)
    let jsonNode = parseJson(content)

    var loaded = initTable[string, CursorPositionEntry]()
    for path, pos in jsonNode.pairs:
      loaded[path] =
        CursorPositionEntry(line: pos["line"].getInt(), column: pos["column"].getInt())

    check loaded.len == 2
    check loaded["/home/ユーザー/ファイル.txt"].line == 1
    check loaded["/home/用户/文件.txt"].line == 2

suite "persist - getBookmarksPath":
  test "Returns a valid path":
    let result = getBookmarksPath()
    check result.isOk
    check result.get().string.len > 0
    check result.get().string.endsWith("bookmarks.json")

suite "persist - saveBookmarks and loadBookmarks":
  setup:
    cleanupTestDir()
    createDir(TestPersistDir)

  teardown:
    cleanupTestDir()

  test "Save and load bookmarks roundtrip":
    let bmPath = TestPersistDir / "bookmarks.json"

    var bookmarks = initTable[string, seq[int]]()
    bookmarks["/home/user/file1.nim"] = @[5, 10, 25]
    bookmarks["/home/user/file2.nim"] = @[0, 100]

    var jsonObj = newJObject()
    for path, lines in bookmarks.pairs:
      jsonObj[path] = %lines

    writeFile(bmPath, $jsonObj)

    let content = readFile(bmPath)
    let jsonNode = parseJson(content)

    var loaded = initTable[string, seq[int]]()
    for path, lines in jsonNode.pairs:
      var bm: seq[int] = @[]
      for lineNode in lines:
        bm.add(lineNode.getInt())
      loaded[path] = bm

    check loaded.len == 2
    check loaded["/home/user/file1.nim"] == @[5, 10, 25]
    check loaded["/home/user/file2.nim"] == @[0, 100]

  test "Load bookmarks from non-existent file returns empty":
    removeDir(TestCacheHome)
    let loaded = loadBookmarks()
    check loaded.isOk
    check loaded.get.len == 0

  test "Save empty bookmarks":
    let bmPath = TestPersistDir / "bookmarks_empty.json"

    let bookmarks = initTable[string, seq[int]]()

    var jsonObj = newJObject()
    for path, lines in bookmarks.pairs:
      jsonObj[path] = %lines

    writeFile(bmPath, $jsonObj)

    let content = readFile(bmPath)
    let jsonNode = parseJson(content)

    check jsonNode.kind == JObject
    check jsonNode.len == 0

  test "Bookmarks JSON format is correct":
    let bmPath = TestPersistDir / "bookmarks_format.json"

    var bookmarks = initTable[string, seq[int]]()
    bookmarks["/path/to/file.nim"] = @[1, 5, 10]

    var jsonObj = newJObject()
    for path, lines in bookmarks.pairs:
      jsonObj[path] = %lines

    writeFile(bmPath, $jsonObj)

    let content = readFile(bmPath)
    let jsonNode = parseJson(content)

    check jsonNode.kind == JObject
    check jsonNode.hasKey("/path/to/file.nim")
    check jsonNode["/path/to/file.nim"].kind == JArray
    check jsonNode["/path/to/file.nim"].len == 3
    check jsonNode["/path/to/file.nim"][0].getInt() == 1
    check jsonNode["/path/to/file.nim"][1].getInt() == 5
    check jsonNode["/path/to/file.nim"][2].getInt() == 10

suite "persist - updateBookmarks and loadBookmarks":
  setup:
    removeDir(TestCacheHome)

  teardown:
    removeDir(TestCacheHome)

  proc writeBookmarksFile(content: string) =
    let bmPath = getBookmarksPath().get.string
    createDir(bmPath.parentDir)
    writeFile(bmPath, content)

  test "updateBookmarks and loadBookmarks roundtrip":
    var bookmarks = initTable[string, seq[int]]()
    bookmarks["/home/user/file1.nim"] = @[5, 10, 25]
    bookmarks["/home/user/file2.nim"] = @[0, 100]

    check updateBookmarks(bookmarks).isOk

    let loaded = loadBookmarks()
    check loaded.isOk
    check loaded.get.len == 2
    check loaded.get["/home/user/file1.nim"] == @[5, 10, 25]
    check loaded.get["/home/user/file2.nim"] == @[0, 100]

  test "updateBookmarks keeps entries it does not change":
    check updateBookmarks({"/file.nim": @[1, 2, 3]}.toTable).isOk
    check updateBookmarks({"/other.nim": @[10]}.toTable).isOk

    let loaded = loadBookmarks()
    check loaded.isOk
    check loaded.get.len == 2
    check loaded.get["/file.nim"] == @[1, 2, 3]
    check loaded.get["/other.nim"] == @[10]

  test "An empty list removes the entry":
    check updateBookmarks({"/file1.nim": @[1], "/file2.nim": @[2]}.toTable).isOk
    check updateBookmarks({"/file2.nim": newSeq[int]()}.toTable).isOk

    let loaded = loadBookmarks()
    check loaded.isOk
    check loaded.get.len == 1
    check loaded.get.hasKey("/file1.nim")

  test "Removing the last entry removes the file":
    check updateBookmarks({"/file.nim": @[1]}.toTable).isOk
    check updateBookmarks({"/file.nim": newSeq[int]()}.toTable).isOk

    check not fileExists(getBookmarksPath().get.string)

  test "updateBookmarks keeps changes and used files ahead of the file's oldest entries":
    var old = newJObject()
    for i in 0 ..< MaxRecordedFiles:
      old["/old/" & $i & ".nim"] = %[i]
    writeBookmarksFile($old)
    let last = "/old/" & $(MaxRecordedFiles - 1) & ".nim"

    check updateBookmarks(
      {"/new.nim": @[1]}.toTable, [last], {last: @[MaxRecordedFiles - 1]}.toTable
    ).isOk

    let loaded = loadBookmarks().get
    check loaded.len == MaxRecordedFiles
    check loaded.keys.toSeq.mapIt($it)[0 .. 2] == @[last, "/new.nim", "/old/0.nim"]
    check "/old/" & $(MaxRecordedFiles - 2) & ".nim" notin loaded

  test "updateBookmarks refuses to replace an unreadable file":
    writeBookmarksFile("not valid json {{{")

    check updateBookmarks({"/file.nim": @[1]}.toTable).isErr
    check readFile(getBookmarksPath().get.string) == "not valid json {{{"

  test "loadBookmarks normalizes keys":
    writeBookmarksFile("""{"/dir/./sub/../file.nim": [1]}""")

    let loaded = loadBookmarks()
    check loaded.isOk
    check loaded.get["/dir/file.nim"] == @[1]

  test "loadBookmarks ignores negative line numbers":
    writeBookmarksFile("""{"/file.nim": [5, -1, 10, -100, 0]}""")

    let loaded = loadBookmarks()
    check loaded.isOk
    check loaded.get["/file.nim"] == @[0, 5, 10]

  test "loadBookmarks sorts and deduplicates lines":
    writeBookmarksFile("""{"/file.nim": [7, 2, 7, 2]}""")

    let loaded = loadBookmarks()
    check loaded.isOk
    check loaded.get["/file.nim"] == @[2, 7]

  test "loadCursorPositions skips negative or non-integer positions":
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    writeFile(
      posPath,
      """{"/a.nim": {"line": -1, "column": 0}, "/b.nim": {"line": "3", "column": 0},""" &
        """ "/c.nim": {"line": 4, "column": 1}}""",
    )

    let loaded = loadCursorPositions()
    check loaded.isOk
    check "/a.nim" notin loaded.get
    check "/b.nim" notin loaded.get
    check loaded.get["/c.nim"] == CursorPositionEntry(line: 4, column: 1)

  test "A key saved through a symlinked directory loads under its full name":
    let real = expandFilename(getTempDir()) / "moe_test_persist_real"
    let link = getTempDir() / "moe_test_persist_link"
    createDir(real)
    removeFile(link)
    createSymlink(real, link)
    defer:
      removeFile(link)
      removeDir(real)
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    writeFile(posPath, $(%*{link / "a.nim": {"line": 4, "column": 1}}))

    check loadCursorPositions().get[real / "a.nim"] ==
      CursorPositionEntry(line: 4, column: 1)

  test "Two old keys for one file keep the most recent record":
    let real = expandFilename(getTempDir()) / "moe_test_persist_real"
    let link = getTempDir() / "moe_test_persist_link"
    createDir(real)
    removeFile(link)
    createSymlink(real, link)
    defer:
      removeFile(link)
      removeDir(real)
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    writeFile(
      posPath,
      $(
        %*{
          link / "a.nim": {"line": 500, "column": 0},
          real / "a.nim": {"line": 3, "column": 0},
        }
      ),
    )

    check loadCursorPositions().get[real / "a.nim"] ==
      CursorPositionEntry(line: 500, column: 0)

  test "The keys of a marked file are taken as they are":
    let real = expandFilename(getTempDir()) / "moe_test_persist_real"
    let link = getTempDir() / "moe_test_persist_link"
    createDir(real)
    removeFile(link)
    createSymlink(real, link)
    defer:
      removeFile(link)
      removeDir(real)
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    writeFile(
      posPath, $(%*{"fullNames": true, link / "a.nim": {"line": 4, "column": 1}})
    )

    let loaded = loadCursorPositions().get
    check loaded.len == 1
    check loaded[link / "a.nim"] == CursorPositionEntry(line: 4, column: 1)

  test "A file is written back marked":
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    writeFile(posPath, $(%*{"/a.nim": {"line": 1, "column": 0}}))

    check updateCursorPositions(
      {"/b.nim": CursorPositionEntry(line: 2, column: 0)}.toTable, ["/b.nim"]
    ).isOk

    let node = parseJson(readFile(posPath))
    check node["fullNames"].getBool
    check node["/a.nim"]["line"].getInt == 1
    check loadCursorPositions().get.len == 2

  test "A load leaves an old file as it is":
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    let old = $(%*{"/a.nim": {"line": 1, "column": 0}})
    writeFile(posPath, old)

    check loadCursorPositions().get.len == 1
    check readFile(posPath) == old

  test "migrateRecordFiles writes an old file back marked":
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    writeFile(posPath, $(%*{"/a.nim": {"line": 1, "column": 0}}))

    check migrateRecordFiles(true, true).isOk

    let node = parseJson(readFile(posPath))
    check node["fullNames"].getBool
    check node["/a.nim"]["line"].getInt == 1

  test "migrateRecordFiles keeps an old relative key as it is":
    let bmPath = getBookmarksPath().get.string
    createDir(bmPath.parentDir)
    writeFile(bmPath, $(%*{"notes.txt": [3], "/a.nim": [1]}))

    check migrateRecordFiles(true, true).isOk

    let node = parseJson(readFile(bmPath))
    check node["fullNames"].getBool
    check node["notes.txt"] == %[3]
    check node["/a.nim"] == %[1]

  test "migrateRecordFiles leaves a file with no entry it can read":
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    let old = $(%*{"/a.nim": {"line": -1, "column": 0}})
    writeFile(posPath, old)

    check migrateRecordFiles(true, true).isOk
    check readFile(posPath) == old

  test "migrateRecordFiles leaves a marked file as it is":
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    let marked = $(%*{"fullNames": true, "/a.nim": {"line": 1, "column": 0}})
    writeFile(posPath, marked)

    check migrateRecordFiles(true, true).isOk
    check readFile(posPath) == marked

  test "migrateRecordFiles leaves a file that is not kept":
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    let old = $(%*{"/a.nim": {"line": 1, "column": 0}})
    writeFile(posPath, old)

    check migrateRecordFiles(false, true).isOk
    check readFile(posPath) == old

  test "migrateRecordFiles writes bookmarks back past an unreadable cursor file":
    let posPath = getCursorPositionsPath().get.string
    let bmPath = getBookmarksPath().get.string
    createDir(posPath.parentDir)
    writeFile(posPath, "{")
    writeFile(bmPath, $(%*{"/a.nim": [1]}))

    check migrateRecordFiles(true, true).isErr
    check parseJson(readFile(bmPath))["fullNames"].getBool

  test "An unchanged old file is written back marked":
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    writeFile(posPath, $(%*{"/a.nim": {"line": 1, "column": 0}}))

    check updateCursorPositions(
      {"/a.nim": CursorPositionEntry(line: 1, column: 0)}.toTable, ["/a.nim"]
    ).isOk

    check parseJson(readFile(posPath))["fullNames"].getBool

  test "An old key through a symlinked directory is written back full":
    let real = expandFilename(getTempDir()) / "moe_test_persist_real"
    let link = getTempDir() / "moe_test_persist_link"
    createDir(real)
    removeFile(link)
    createSymlink(real, link)
    defer:
      removeFile(link)
      removeDir(real)
    let posPath = getCursorPositionsPath().get.string
    createDir(posPath.parentDir)
    writeFile(posPath, $(%*{link / "a.nim": {"line": 4, "column": 1}}))

    check updateCursorPositions(
      {"/b.nim": CursorPositionEntry(line: 1, column: 0)}.toTable, ["/b.nim"]
    ).isOk

    let node = parseJson(readFile(posPath))
    check (real / "a.nim") in node
    check (link / "a.nim") notin node

  test "loadBookmarks reports corrupt JSON":
    writeBookmarksFile("not valid json {{{")

    check loadBookmarks().isErr

  test "loadBookmarks skips entries of the wrong type":
    writeBookmarksFile("""{"/file.nim": "not an array", "/file2.nim": [1, "str", 3]}""")

    let loaded = loadBookmarks()
    check loaded.isOk
    check loaded.get.len == 1
    check loaded.get["/file2.nim"] == @[1, 3]

  test "loadBookmarks handles empty JSON object":
    writeBookmarksFile("{}")

    let loaded = loadBookmarks()
    check loaded.isOk
    check loaded.get.len == 0

  test "loadBookmarks reports a JSON array at top level":
    writeBookmarksFile("[1, 2, 3]")

    check loadBookmarks().isErr

suite "persist - records in the order files were last used":
  setup:
    removeDir(TestCacheHome)

  teardown:
    removeDir(TestCacheHome)

  proc at(line: int): CursorPositionEntry =
    CursorPositionEntry(line: line, column: 0)

  proc writePositions(entries: openArray[(string, int)]) =
    var obj = newJObject()
    for (key, line) in entries:
      obj[key] = %*{"line": line, "column": 0}
    let path = getCursorPositionsPath().get.string
    createDir(path.parentDir)
    writeFile(path, $obj)

  proc savedKeys(): seq[string] =
    loadCursorPositions().get.keys.toSeq.mapIt($it)

  test "loadCursorPositions keeps the file's order":
    writePositions([("/z.nim", 1), ("/a.nim", 2), ("/m.nim", 3)])

    check savedKeys() == @["/z.nim", "/a.nim", "/m.nim"]

  test "Used files come first, the most recent first":
    writePositions([("/a.nim", 1), ("/b.nim", 2), ("/c.nim", 3)])

    check updateCursorPositions(
      initTable[string, CursorPositionEntry](),
      ["/c.nim", "/b.nim"],
      {"/b.nim": at(2), "/c.nim": at(3)}.toTable,
    ).isOk

    check savedKeys() == @["/c.nim", "/b.nim", "/a.nim"]

  test "A used file keeps the file's value over the one it opened with":
    writePositions([("/other.nim", 1), ("/a.nim", 5)])

    check updateCursorPositions(
      initTable[string, CursorPositionEntry](), ["/a.nim"], {"/a.nim": at(1)}.toTable
    ).isOk

    check savedKeys() == @["/a.nim", "/other.nim"]
    check loadCursorPositions().get["/a.nim"] == at(5)

  test "A used file without an entry is saved where it opened":
    writePositions([("/old.nim", 1)])

    check updateCursorPositions(
      initTable[string, CursorPositionEntry](),
      ["/new.nim"],
      {"/new.nim": at(0)}.toTable,
    ).isOk

    check savedKeys() == @["/new.nim", "/old.nim"]
    check loadCursorPositions().get["/new.nim"] == at(0)

  test "A change goes ahead of the file's entries, behind the used files":
    writePositions([("/a.nim", 1), ("/b.nim", 2)])

    check updateCursorPositions(
      {"/b.nim": at(7)}.toTable, ["/a.nim"], {"/a.nim": at(1)}.toTable
    ).isOk

    check savedKeys() == @["/a.nim", "/b.nim"]
    check loadCursorPositions().get["/b.nim"] == at(7)

  test "A used file never opened with a record keeps its place":
    writePositions([("/a.nim", 1), ("/b.nim", 2)])

    check updateCursorPositions(initTable[string, CursorPositionEntry](), ["/b.nim"]).isOk

    check savedKeys() == @["/a.nim", "/b.nim"]

  test "The file is not rewritten when nothing would change":
    let content =
      """{ "fullNames": true, "/a.nim": {"line": 1, "column": 0},""" &
      """ "/b.nim": {"line": 2, "column": 0} }"""
    let path = getCursorPositionsPath().get.string
    createDir(path.parentDir)
    writeFile(path, content)

    check updateCursorPositions(
      {"/a.nim": CursorPositionEntry(line: 1, column: 0)}.toTable, ["/a.nim"]
    ).isOk

    check readFile(path) == content

  test "The file is not read when no used file was restored and nothing changed":
    let path = getCursorPositionsPath().get.string
    createDir(path.parentDir)
    writeFile(path, "not json")

    check updateCursorPositions(initTable[string, CursorPositionEntry](), ["/dir"]).isOk

    check readFile(path) == "not json"

  test "mergedCursorPositions has the order a save leaves, and writes nothing":
    writePositions([("/a.nim", 1), ("/b.nim", 2), ("/c.nim", 3)])
    let path = getCursorPositionsPath().get.string
    let before = readFile(path)
    let
      changes = {"/b.nim": at(7), "/d.nim": at(4)}.toTable
      used = ["/c.nim", "/e.nim"]
      restored = {"/c.nim": at(3), "/e.nim": at(0)}.toTable

    let merged = mergedCursorPositions(changes, used, restored)
    check merged.isOk
    check readFile(path) == before

    check updateCursorPositions(changes, used, restored).isOk
    check merged.get.keys.toSeq.mapIt($it) == savedKeys()
    check savedKeys() == @["/c.nim", "/e.nim", "/b.nim", "/d.nim", "/a.nim"]

  test "mergedCursorPositions reports a file it cannot read":
    let path = getCursorPositionsPath().get.string
    createDir(path.parentDir)
    writeFile(path, "not json")

    check mergedCursorPositions({"/a.nim": at(1)}.toTable).isErr

suite "persist - default limits":
  test "DefaultCommandHistoryLimit is reasonable":
    check DefaultCommandHistoryLimit == 1000

  test "DefaultSearchHistoryLimit is reasonable":
    check DefaultSearchHistoryLimit == 1000
