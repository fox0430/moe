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

import std/[monotimes, options, os, strutils, unittest]
from std/times import initDuration

import pkg/chronos
import pkg/results

import ../src/moepkg/celina_backend
import ../src/moepkg/[editor, types, config, handler, color, keybind_config]
import ../src/moepkg/picker/[render, session, files, layout]
import ../src/moepkg/picker/grep {.all.}
from vim_like_test_helper import keysOf

let dir = getTempDir() / ("moe_test_picker_grep_" & $getCurrentProcessId())

proc newGrepEditor(): Editor =
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  newEditor(config)

proc frame(e: Editor) =
  ## What a frame does for the picker, the list made before it is drawn.
  e.advancePickerItems(initDuration(milliseconds = 4))
  let s = e.state.picker
  if not s.isNil:
    s.advancePicker(e.state.input.line.text, e.config.picker.fuzzy)

proc waitUntil(e: Editor, cond: proc(): bool, limit = 10.seconds): bool =
  let deadline = Moment.now() + limit
  while not cond():
    if Moment.now() > deadline:
      return false
    waitFor sleepAsync(5.milliseconds)
    if e.state.isPickerOverlay:
      e.frame()
  true

proc settle(e: Editor): bool =
  ## Run frames until the search ended and the list is made.
  result = e.waitUntil(
    proc(): bool =
      not e.state.picker.listing
  )
  e.frame()

proc rows(s: PickerSession): seq[string] =
  ## The list as shown, best first.
  for row in 0 ..< s.rowCount:
    result.add s.items[s.rowItem(row)].key

template typeKeys(e: Editor, spec: string) =
  for k in keysOf(spec):
    check e.handleKeyCombo(k)

proc finish(run: PickerRun): PickerRunEnd =
  ## Take all of `run` until it ends.
  let deadline = getMonoTime() + initDuration(seconds = 10)
  while getMonoTime() < deadline:
    discard run.takeHits(int.high)
    result = run.state
    if result != preNone:
      return
    sleep(1)

proc hit(
    line = 1, column = 0, text = "", textStart = 0, truncated = false
): PickerSearchLine =
  PickerSearchLine(
    line: line, column: column, text: text, textStart: textStart, truncated: truncated
  )

proc edit(e: Editor, path: string, line = 0, column = 0) =
  ## Open `path` with the cursor at `line` and `column`.
  e.typeKeys(":e " & path & "<Enter>")
  e.activeWindow.cursor = BufferPosition(line: line, column: column)

proc settlePreview(e: Editor) =
  ## Let the selection rest on its item long enough to be read.
  let now = getMonoTime()
  e.advancePickerPreview(now, onScreen = true)
  e.advancePickerPreview(now + PreviewSettle, onScreen = true)

suite "picker: grep item":
  test "A hit shows as path:line:column:text, the text's leading blanks left out":
    let item = locationItem(
      newPickerFile("/r/a.nim", 3), hit(line = 3, column = 6, text = "\t  let x")
    )
    check item.key == "a.nim:3:7:let x"
    check item.target.kind == ptkLocation
    check item.target.locPath == "/r/a.nim"
    check item.target.locLine == 2
    check item.target.locColumn == 6

  test "A file's hits share one file, also over groups and takes":
    proc group(path: string, lines: varargs[int]): PickerSearchHits =
      result.path = path
      for line in lines:
        result.lines.add hit(line = line)

    let s = PickerSession()
    var first = @[group("a", 1, 2), group("a", 3), group("b", 1)]
    s.addHits("/r/", first)
    var second = @[group("b", 2), group("a", 4)]
    s.addHits("/r/", second)
    check s.items.len == 6
    let files = block:
      var files: seq[PickerFile]
      for item in s.items:
        files.add item.target.locFile
      files
    check files[0] == files[1] and files[1] == files[2]
    check files[3] == files[4]
    check files[5] != files[0] and files[3] != files[0]
    check files[0].path == "/r/a" and files[0].relPath == "a"
    check files[3].path == "/r/b"
    check s.items[3].key == "b:1:1:"
    check s.items[4].key == "b:2:1:"
    check s.items[5].key == "a:4:1:"

  test "A bad byte shows as one character":
    let item = locationItem(newPickerFile("a"), hit(column = 2, text = "\xff foo"))
    check item.key == "a:1:3:� foo"

  test "A cut text shows where it was cut":
    let headCut =
      locationItem(newPickerFile("a"), hit(text = "foo bar", truncated = true))
    check headCut.key == "a:1:1:foo bar…"
    let partCut = locationItem(
      newPickerFile("a"),
      hit(column = 600, text = "foo bar", textStart = 600, truncated = true),
    )
    check partCut.key == "a:1:601:…foo bar"

suite "picker: grep_string argument":
  test "grep_string takes visual, another source no argument":
    let spec = parsePickerCommand("grep_string visual", @["grep_string", "visual"])
    check spec.isOk
    check spec.get.source == some(psGrepString)
    check spec.get.visual
    check parsePickerCommand("files visual", @["files", "visual"]).isErr
    check parsePickerCommand("grep_string x", @["grep_string", "x"]).isErr

suite "picker: search run":
  setup:
    createDir(dir)
  teardown:
    removeDir(dir)

  test "A pattern refused fails at once, with why first in its messages":
    let run = startSearch(PickerSearchSpec(root: dir, pattern: "("))
    check run.state == preFailed
    check run.failure.len > 0
    check run.messages.diagnostics[0] == run.failure
    check run.takeHits(10).len == 0

  test "The end is kept once told, the tool let go":
    writeFile(dir / "a.txt", "foo\n")
    let run = startSearch(PickerSearchSpec(root: dir, pattern: "foo", fixed: true))
    check run.finish == preDone
    check run.state == preDone
    check run.ended == preDone

suite "picker: grep_string":
  var home: string
  setup:
    home = getCurrentDir()
    createDir(dir)
    setCurrentDir(dir)
  teardown:
    setCurrentDir(home)
    removeDir(dir)

  test "The word under the cursor, in the files under the working directory":
    writeFile(dir / "c.txt", "x alphabet\nbeta\n")
    let e = newGrepEditor()
    e.edit("c.txt", 0, 4)
    e.typeKeys(":picker grep_string<Enter>")
    check e.state.isPickerOverlay
    check e.state.picker.title == "Grep: alphabet"
    check e.settle()
    check e.state.picker.rows == @["c.txt:1:3:x alphabet"]

  test "The hits of a file share its absolute path":
    writeFile(dir / "a.txt", "foo\nfoo\n")
    writeFile(dir / "b.txt", "foo\n")
    let e = newGrepEditor()
    e.edit("b.txt", 0, 0)
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    let picker = e.state.picker
    check picker.items.len == 3
    var files: seq[PickerFile]
    for item in picker.items:
      if item.target.locFile notin files:
        files.add item.target.locFile
    check files.len == 2
    for item in picker.items:
      let name = item.key.split(':')[0]
      check item.target.locPath == getCurrentDir() / name

  test "Hits go by path, then line, also when they match alike":
    writeFile(dir / "a.nim", "foo\n".repeat(8) & "x foo\nfoo y\n")
    writeFile(dir / "a.nim.bak", "foo\n")
    writeFile(dir / "f.txt", "foo\n")
    let e = newGrepEditor()
    e.edit("f.txt", 0, 1)
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    let rows = e.state.picker.rows
    check rows.len == 12
    check rows[8] == "a.nim:9:3:x foo"
    check rows[9] == "a.nim:10:1:foo y"
    check rows[10] == "a.nim.bak:1:1:foo"
    check rows[11] == "f.txt:1:1:foo"

  test "Hits a query matches alike go by path, then line":
    proc at(file: PickerFile, line: int): PickerItem =
      PickerItem(
        key: "x", target: PickerTarget(kind: ptkLocation, locFile: file, locLine: line)
      )

    let a = newPickerFile("a")
    let s = PickerSession(order: poLocation)
    for item in [
      at(newPickerFile("b"), 1),
      at(newPickerFile("a.bak"), 0),
      at(a, 10),
      at(newPickerFile("a"), 11),
      at(a, 9),
    ]:
      s.items.add item
    for query in ["", "x"]:
      s.advancePicker(query, fuzzy = true)
      var places: seq[(string, int)]
      for row in 0 ..< s.rowCount:
        let t = s.items[s.rowItem(row)].target
        places.add (t.locPath, t.locLine)
      check places == @[("a", 9), ("a", 10), ("a", 11), ("a.bak", 0), ("b", 1)]
    stopMatching(s.matchState)

  test "No word under the cursor beeps and opens nothing":
    writeFile(dir / "a.txt", "   \n")
    let e = newGrepEditor()
    e.edit("a.txt", 0, 1)
    let beeps = e.state.beepCount
    e.typeKeys(":picker grep_string<Enter>")
    check not e.state.isPickerOverlay
    check e.state.beepCount == beeps + 1
    check e.state.statusMessage == "E348: No string under cursor"

  test "Case counts unless 'ignorecase', whatever 'smartcase'":
    writeFile(dir / "a.txt", "Foo\nfoo\n")
    let e = newGrepEditor()
    e.state.ignorecase = false
    e.state.smartcase = true
    e.edit("a.txt", 1, 0)
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows == @["a.txt:2:1:foo"]
    e.typeKeys("<Esc><Esc>")
    e.state.ignorecase = true
    e.activeWindow.cursor = BufferPosition(line: 0, column: 0)
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows == @["a.txt:1:1:Foo", "a.txt:2:1:foo"]

  test "The last Visual text is searched as it is, regex marks and all":
    writeFile(dir / "a.txt", "call(a.b)\ncallXa.b)\n")
    let e = newGrepEditor()
    e.edit("a.txt")
    e.activeBuffer.lastVisual = some(
      VisualArea(
        start: BufferPosition(line: 0, column: 8),
        cursor: BufferPosition(line: 0, column: 4),
        kind: vskChar,
      )
    )
    e.typeKeys(":picker grep_string visual<Enter>")
    check e.state.picker.title == "Grep: (a.b)"
    check e.settle()
    check e.state.picker.rows == @["a.txt:1:5:call(a.b)"]

  test "A Visual mapping searches the text selected now":
    writeFile(dir / "a.txt", "alpha beta\nbeta\n")
    let e = newGrepEditor()
    e.edit("a.txt")
    check e.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Visual, "Space g", "picker", args = @["grep_string", "visual"]
    ).len == 0
    e.typeKeys("wve")
    e.typeKeys(" g")
    check not e.state.picker.isNil
    check e.state.picker.title == "Grep: beta"

  test "Visual text over two lines, or none, beeps and opens nothing":
    writeFile(dir / "a.txt", "one\ntwo\n\n")
    let e = newGrepEditor()
    e.edit("a.txt")
    e.activeBuffer.lastVisual = some(
      VisualArea(
        start: BufferPosition(line: 0, column: 0),
        cursor: BufferPosition(line: 1, column: 0),
        kind: vskChar,
      )
    )
    let beeps = e.state.beepCount
    e.typeKeys(":picker grep_string visual<Enter>")
    check not e.state.isPickerOverlay
    check e.state.beepCount == beeps + 1
    e.activeBuffer.lastVisual = some(
      VisualArea(
        start: BufferPosition(line: 2, column: 0),
        cursor: BufferPosition(line: 2, column: 0),
        kind: vskLine,
      )
    )
    e.typeKeys(":picker grep_string visual<Enter>")
    check not e.state.isPickerOverlay
    check e.state.statusMessage == "E348: No string under cursor"

  test "One line selected whole is searched":
    writeFile(dir / "a.txt", "one two\nx one two y\n")
    let e = newGrepEditor()
    e.edit("a.txt")
    e.activeBuffer.lastVisual = some(
      VisualArea(
        start: BufferPosition(line: 0, column: 3),
        cursor: BufferPosition(line: 0, column: 3),
        kind: vskLine,
      )
    )
    e.typeKeys(":picker grep_string visual<Enter>")
    check e.settle()
    check e.state.picker.rows == @["a.txt:1:1:one two", "a.txt:2:3:x one two y"]

  test "A CRLF file's hit keeps no carriage return":
    writeFile(dir / "a.txt", "foo bar\r\n")
    writeFile(dir / "b.txt", "foo\n")
    let e = newGrepEditor()
    e.edit("b.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows == @["a.txt:1:1:foo bar", "b.txt:1:1:foo"]

  test "The files searched are those the files source lists, hidden ones as it says":
    writeFile(dir / ".hidden.txt", "foo\n")
    writeFile(dir / "b.txt", "foo\n")
    let e = newGrepEditor()
    e.edit("b.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows == @["b.txt:1:1:foo"]
    e.typeKeys("<Esc><Esc>")
    e.config.picker.showHiddenFiles = true
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows == @[".hidden.txt:1:1:foo", "b.txt:1:1:foo"]

  test "Links are searched through as followSymlinks says, a loop left to the log":
    writeFile(dir / "b.txt", "foo\n")
    createSymlink("b.txt", dir / "link.txt")
    createSymlink(".", dir / "self")
    let e = newGrepEditor()
    e.edit("b.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows == @["b.txt:1:1:foo"]
    e.typeKeys("<Esc><Esc>")
    e.config.picker.followSymlinks = true
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows == @["b.txt:1:1:foo", "link.txt:1:1:foo"]
    check e.state.picker.listStatus == (pssDone, "", "")
    check e.state.picker.run.passedLinks.len == 1

  test "No hits say so":
    let elsewhere = getTempDir() / ("moe_test_picker_grep_x" & $getCurrentProcessId())
    createDir(elsewhere)
    defer:
      removeDir(elsewhere)
    writeFile(elsewhere / "a.txt", "nowhere\n")
    writeFile(dir / "b.txt", "zebra\n")
    let e = newGrepEditor()
    e.edit(elsewhere / "a.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    let view = e.state.pickerView(10)
    check view.message == "No matches"
    check view.count == "0/0"

  test "No hits with a file it could not read say so, the file in the note":
    let shut = dir / "shut.txt"
    writeFile(shut, "foo\n")
    setFilePermissions(shut, {})
    defer:
      setFilePermissions(shut, {fpUserRead, fpUserWrite})
    writeFile(dir / "b.txt", "zebra\n")
    let s = PickerSession(title: "Grep")
    s.run = startSearch(PickerSearchSpec(root: dir, pattern: "foo", fixed: true))
    check s.run.finish == preDone
    if s.run.messages.diagnostics.len > 0: # Not when run as root
      check s.listStatus == (pssDone, s.run.messages.diagnostics[0], "No matches")

  test "A search that could not read its root says no hits, and why in the note":
    let shut = dir / "shut"
    createDir(shut)
    setFilePermissions(shut, {})
    defer:
      setFilePermissions(shut, {fpUserRead, fpUserWrite, fpUserExec})
    let s = PickerSession(title: "Grep")
    s.run = startSearch(PickerSearchSpec(root: shut, pattern: "foo", fixed: true))
    check s.run.finish == preDone
    if s.run.messages.diagnostics.len > 0: # Not when run as root
      check s.listStatus == (pssDone, s.run.messages.diagnostics[0], "No matches")

  test "A file whose search stopped at a NUL keeps its hits and says so":
    # The NUL past the first chunk read, so the hits before it are kept.
    writeFile(dir / "a.bin", "foo\n" & "x".repeat(100_000) & "\n\0foo\n")
    let s = PickerSession(title: "Grep")
    s.run = startSearch(PickerSearchSpec(root: dir, pattern: "foo", fixed: true))
    var lines = 0
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while s.run.state == preNone and getMonoTime() < deadline:
      for group in s.run.takeHits(int.high):
        lines += group.lines.len
      sleep(1)
    check s.run.ended == preDone
    check lines == 1
    let note = s.listStatus.note
    check note.startsWith("a.bin: stopped searching binary file after match")
    check note.contains("byte around offset")

  test "A gone working directory fails the search":
    let gone = dir / "gone"
    createDir(gone)
    setCurrentDir(gone)
    removeDir(gone)
    let s = PickerSession(title: "Grep")
    s.startGrep("foo", fixed = true, pscSensitive, PickerScope())
    check s.listStatus.state == pssFailed
    check s.listStatus.message.startsWith("Cannot get the working directory")
    setCurrentDir(dir)

  test "A search runs as such whatever source the session names":
    writeFile(dir / "a.txt", "foo\n")
    let s = PickerSession(title: "Grep")
    s.startGrep("foo", fixed = true, pscSensitive, PickerScope())
    check s.listing
    check s.listStatus.state == pssRunning
    s.run.stop()

  test "Enter opens the hit at its line and byte, past what comes before":
    writeFile(dir / "a.txt", "日本 target\n" & "x".repeat(600) & " target\n")
    writeFile(dir / "b.txt", "target\n")
    let e = newGrepEditor()
    e.edit("b.txt", column = 3)
    let origin = e.state.jumpHere
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows.len == 3
    e.typeKeys("<Enter>")
    check not e.state.isPickerOverlay
    check e.activeBuffer.bufferName == some("a.txt")
    check e.activeWindow.cursor == BufferPosition(line: 0, column: 3)
    check e.state.jumpList.list[^1] == origin
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.typeKeys("<Down><Enter>")
    check e.activeWindow.cursor == BufferPosition(line: 1, column: 601)

  test "A file with a byte order mark opens at the hit, as it was decoded":
    # shirabe reads past a BOM and decodes UTF-16 as the buffer does.
    writeFile(dir / "a.txt", "\xEF\xBB\xBF日本 target\n")
    var utf16 = "\xFF\xFE"
    for c in "ab target\n":
      utf16.add c
      utf16.add '\0'
    writeFile(dir / "b.txt", utf16)
    writeFile(dir / "c.txt", "target\n")
    let e = newGrepEditor()
    e.edit("c.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows ==
      @["a.txt:1:8:日本 target", "b.txt:1:4:ab target", "c.txt:1:1:target"]
    e.typeKeys("<Enter>")
    check e.activeBuffer.bufferName == some("a.txt")
    check e.activeWindow.cursor == BufferPosition(line: 0, column: 3)
    e.edit("c.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.typeKeys("<Down><Enter>")
    check e.activeBuffer.bufferName == some("b.txt")
    check e.activeWindow.cursor == BufferPosition(line: 0, column: 3)

  test "A file edited since it was saved previews the buffer, where Enter goes":
    writeFile(dir / "a.txt", "x\ntarget\n")
    let e = newGrepEditor()
    e.edit("a.txt")
    e.typeKeys("Onew<Esc>jj")
    check e.activeBuffer.isModified
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.settlePreview()
    let view = e.pickerPreviewView(10)
    require view.buffer != nil
    check view.buffer.id == e.activeBuffer.id
    check view.markLine == some(1)
    check view.buffer.getLine(1) == "x"
    check view.title == "Preview (buffer differs from the file searched)"
    e.typeKeys("<Enter>")
    check e.activeWindow.cursor == BufferPosition(line: 1, column: 0)

  test "A file changed on disk since it was read previews the buffer as read":
    writeFile(dir / "a.txt", "x\ntarget\n")
    let e = newGrepEditor()
    e.edit("a.txt")
    e.typeKeys("j")
    check not e.activeBuffer.isModified
    writeFile(dir / "a.txt", "a\nb\nx\ntarget\n")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.settlePreview()
    let view = e.pickerPreviewView(10)
    require view.buffer != nil
    check view.buffer.id == e.activeBuffer.id
    check view.markLine == none(int)
    check view.title == "Preview (buffer differs from the file searched)"

  test "A buffer as saved previews without a note":
    writeFile(dir / "a.txt", "x\ntarget\n")
    let e = newGrepEditor()
    e.edit("a.txt")
    e.typeKeys("j")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.settlePreview()
    let view = e.pickerPreviewView(10)
    require view.buffer != nil
    check view.buffer.id == e.activeBuffer.id
    check view.markLine == some(1)
    check view.title == "Preview"

  test "Ctrl-V opens the hit in a split":
    writeFile(dir / "a.txt", "one\ntwo target\n")
    writeFile(dir / "b.txt", "target\n")
    let e = newGrepEditor()
    e.edit("b.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.typeKeys("<C-v>")
    check e.windowManager.windows.len == 2
    check e.activeWindow.cursor == BufferPosition(line: 1, column: 4)

  test "A resume keeps the hits of a file gone since":
    writeFile(dir / "a.txt", "foo\n")
    writeFile(dir / "b.txt", "foo\n")
    let e = newGrepEditor()
    e.edit("b.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.typeKeys("<Esc><Esc>")
    removeFile(dir / "a.txt")
    e.typeKeys(":picker resume<Enter>")
    check e.state.picker.rows == @["a.txt:1:1:foo", "b.txt:1:1:foo"]

  test "The preview puts the hit's line in the middle and marks it":
    var text = ""
    for i in 0 ..< 100:
      text.add (if i == 60: "here target\n" else: "line " & $i & "\n")
    writeFile(dir / "a.txt", text)
    writeFile(dir / "b.txt", "target\n")
    let e = newGrepEditor()
    e.edit("b.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.settlePreview()
    let view = e.pickerPreviewView(10)
    check view.buffer != nil
    check view.markLine == some(60)
    check view.topLine == 55
    # Scrolled up from there, no further than the first line.
    e.scrollPickerPreview(-3, getMonoTime(), 10)
    check e.pickerPreviewView(10).topLine == 52
    e.scrollPickerPreview(-100, getMonoTime(), 10)
    check e.pickerPreviewView(10).topLine == 0
    # Another hit starts at its own line.
    e.typeKeys("<Down>")
    e.settlePreview()
    check e.pickerPreviewView(10).markLine == some(0)
    check e.pickerPreviewView(10).topLine == 0

  test "A scroll before the file is read moves it as one after does":
    var text = ""
    for i in 0 ..< 100:
      text.add (if i == 3: "here target\n" else: "line " & $i & "\n")
    writeFile(dir / "a.txt", text)
    writeFile(dir / "b.txt", "target\n")
    let e = newGrepEditor()
    e.edit("b.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    # Selected but not read yet: the hit near the top starts at line 0.
    e.advancePickerPreview(getMonoTime(), onScreen = true)
    check e.state.picker.preview.reads.len == 0
    e.scrollPickerPreview(5, getMonoTime(), 20)
    e.settlePreview()
    check e.pickerPreviewView(20).topLine == 5
    e.scrollPickerPreview(5, getMonoTime(), 20)
    check e.pickerPreviewView(20).topLine == 10
    # A scrolled preview stays where it was whatever its height.
    check e.pickerPreviewView(8).topLine == 10

  test "A hit past what the preview read shows the end of it":
    var text = ""
    while text.len <= PreviewMaxBytes:
      text.add "line of filler text\n"
    text.add "here target\n"
    writeFile(dir / "a.txt", text)
    writeFile(dir / "b.txt", "target\n")
    let e = newGrepEditor()
    e.edit("b.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.settlePreview()
    let view = e.pickerPreviewView(10)
    check view.buffer != nil
    check view.title.endsWith("past it)")
    check view.markLine.isNone
    check view.topLine == view.buffer.len - 10

  test "The preview scrolls sideways to a match past its right edge":
    writeFile(dir / "a.txt", "x".repeat(300) & " target\n")
    writeFile(dir / "b.txt", "target\n")
    let e = newGrepEditor()
    e.edit("b.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.settlePreview()
    let view = e.pickerPreviewView(5)
    check view.markLine == some(0)
    var frame = newBuffer(41, 5)
    e.renderPickerPreview(frame, PickerRect(x: 0, y: 0, width: 41, height: 5), view)
    var row = ""
    for x in 0 ..< 41:
      row.add frame[x, 0].symbol
    check "target" in row
    # The hit's line is marked over the preview's own background.
    check frame[1, 0].style.bg ==
      getThemeStyle(EditorColorPairIndex.pickerPreviewLine).bg

  test "The preview scrolls back to the left once the hit's line is out of it":
    writeFile(dir / "a.txt", "x".repeat(300) & " target\nshort\n")
    writeFile(dir / "b.txt", "target\n")
    let e = newGrepEditor()
    e.edit("b.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    e.settlePreview()
    var view = e.pickerPreviewView(5)
    check view.markLine == some(0)
    view.topLine = 1
    var frame = newBuffer(41, 5)
    e.renderPickerPreview(frame, PickerRect(x: 0, y: 0, width: 41, height: 5), view)
    var row = ""
    for x in 0 ..< 41:
      row.add frame[x, 0].symbol
    check row.strip.startsWith("short")
