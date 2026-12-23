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

import std/[monotimes, options, os, sequtils, strutils, unittest]
from std/times import initDuration, inMilliseconds

import pkg/chronos
import pkg/results

import ../src/moepkg/celina_backend
import
  ../src/moepkg/
    [editor, types, config, handler, color, keybind_config, logger, editor_redraw]
import ../src/moepkg/picker/[render, session, files, layout]
import ../src/moepkg/picker/grep {.all.}
import ../src/moepkg/picker/picker_run {.all.}
from pkg/shirabe import Pool, RunState, SearchOptions, newPool, settle, stop
from vim_like_test_helper import keysOf
from ../src/moepkg/key_bindings/registry import keyComboToString
from ../src/moepkg/command_handlers/result_processor import playbackMacro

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
    s.advancePicker(s.matchQuery(e.state.input.line.text), e.config.picker.fuzzy)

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

proc settleLive(e: Editor): bool =
  ## Run frames until the live search's items are for the prompt and all
  ## came, and the list is made.
  result = e.waitUntil(
    proc(): bool =
      let s = e.state.picker
      s.itemsAnswer(e.state.input.line.text) and not s.listing
  )
  e.frame()

proc rows(s: PickerSession): seq[string] =
  ## The list as shown, best first.
  for row in 0 ..< s.rowCount:
    result.add s.items.key(s.rowItem(row))

template typeKeys(e: Editor, spec: string) =
  for k in keysOf(spec):
    check e.handleKeyCombo(k)

template withPools(run, spare: Option[Pool], body: untyped) =
  ## Run `body` with the pools `run` and `spare` in place of the process's.
  ## `Pool()`, never made, refuses every run, as one out of threads does.
  block:
    let pools = (runPool, sparePool)
    defer:
      (runPool, sparePool) = pools
    (runPool, sparePool) = (run, spare)
    body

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
    line = 1, column = 0, text = "", textStart = 0, truncated = false, matchEnd = 0
): PickerSearchLine =
  PickerSearchLine(
    line: line,
    column: column,
    matchEnd: matchEnd,
    text: text,
    textStart: textStart,
    truncated: truncated,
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

proc keyOf(path: string, hit: PickerSearchLine): string =
  discard locationKey(path, hit, result)

proc group(path: string, lines: varargs[int]): PickerSearchHits =
  result.path = path
  for line in lines:
    result.lines.add hit(line = line)

suite "picker: grep item":
  test "A hit shows as path:line:column:text, the text's leading blanks left out":
    check keyOf("a.nim", hit(line = 3, column = 6, text = "\t  let x")) ==
      "a.nim:3:7:let x"
    let s = PickerSession()
    var hits = @[PickerSearchHits(path: "a.nim", lines: @[hit(line = 3, column = 6)])]
    s.addHits(hits)
    let target = s.items.targetOf(0, "/r/")
    check target.kind == ptkLocation
    check target.locPath == "/r/a.nim"
    check target.locLine == 2
    check target.locColumn == 6

  test "A line or column past int32 is kept as its largest":
    let s = PickerSession()
    let far = int(int32.high) + 10
    var hits = @[PickerSearchHits(path: "a", lines: @[hit(line = far, column = far)])]
    s.addHits(hits)
    let target = s.items.targetOf(0, "/r/")
    check target.locLine == int(int32.high)
    check target.locColumn == int(int32.high)

  test "A file's hits share one path, also over groups and takes":
    let s = PickerSession()
    var first = @[group("a", 1, 2), group("a", 3), group("b", 1)]
    s.addHits(first)
    var second = @[group("b", 2), group("a", 4)]
    s.addHits(second)
    check s.items.len == 6
    let files = block:
      var files: seq[PickerTextSpan]
      for item in s.items:
        files.add item.target.text
      files
    check files[0] == files[1] and files[1] == files[2]
    check files[3] == files[4]
    check files[5] != files[0] and files[3] != files[0]
    check s.items.targetOf(0, "/r/").locPath == "/r/a"
    check s.items.targetOf(3, "/r/").locPath == "/r/b"
    check s.items.targetOf(5, "/r/").locPath == "/r/a"
    check s.items.key(3) == "b:1:1:"
    check s.items.key(4) == "b:2:1:"
    check s.items.key(5) == "a:4:1:"

  test "A bad byte shows as one character":
    check keyOf("a", hit(column = 2, text = "\xff foo")) == "a:1:3:� foo"

  test "A cut text shows where it was cut":
    check keyOf("a", hit(text = "foo bar", truncated = true)) == "a:1:1:foo bar…"
    let partCut = hit(column = 600, text = "foo bar", textStart = 600, truncated = true)
    check keyOf("a", partCut) == "a:1:601:…foo bar"

  test "The bytes of the key that show the match":
    proc shownMatch(hit: PickerSearchLine): string =
      var key = ""
      let match = locationKey("a", hit, key)
      key[match]

    check shownMatch(hit(column = 4, matchEnd = 7, text = "    foo bar")) == "foo"
    # What the trim or the cut took of the match does not show.
    check shownMatch(hit(column = 0, matchEnd = 5, text = "    foo")) == "f"
    check shownMatch(hit(column = 0, matchEnd = 2, text = "    foo")) == ""
    check shownMatch(hit(matchEnd = 900, text = "foo bar", truncated = true)) ==
      "foo bar"
    let part = hit(
      column = 604, matchEnd = 607, text = "foo bar", textStart = 600, truncated = true
    )
    check shownMatch(part) == "bar"
    check shownMatch(hit(column = 3, matchEnd = 3, text = "foo bar")) == ""
    # A replaced byte takes more bytes than it did.
    check shownMatch(hit(column = 2, matchEnd = 6, text = "\xff f\xffoo b")) == "f�oo"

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

  test "An invalid ignore glob fails a files or search run at once":
    let scope = PickerScope(ignore: @["[abc"])
    for run in [
      startFiles(dir, scope),
      startSearch(PickerSearchSpec(root: dir, scope: scope, pattern: "foo")),
    ]:
      check run.ended == preFailed
      check run.state == preFailed
      check "error parsing glob '[abc'" in run.failure
      check "![abc" notin run.failure
      check run.messages.diagnostics == @[run.failure]

  test "The end is kept once told, the tool let go":
    writeFile(dir / "a.txt", "foo\n")
    let run = startSearch(PickerSearchSpec(root: dir, pattern: "foo", fixed: true))
    check run.finish == preDone
    check run.state == preDone
    check run.ended == preDone

suite "picker: search run dropped":
  setup:
    createDir(dir)
  teardown:
    removeDir(dir)

  test "A run dropped before its end ends dropped, its queue lost":
    for i in 0 ..< 200:
      writeFile(dir / ($i & ".txt"), "foo\n".repeat(200))
    let run = startSearch(PickerSearchSpec(root: dir, pattern: "foo", fixed: true))
    run.abandon()
    check run.ended in {preDropped, preDone}
    check run.takeHits(int.high).len == 0
    check run.state == run.ended

  test "A run dropped once it ended keeps its end":
    writeFile(dir / "a.txt", "foo\nfoo\nfoo\n")
    let run = startSearch(PickerSearchSpec(root: dir, pattern: "foo", fixed: true))
    let deadline = getMonoTime() + initDuration(seconds = 10)
    # The tool says done once its queue is empty.
    while run.toolState != rsDone and getMonoTime() < deadline:
      discard run.takeHits(int.high)
      sleep(1)
    run.abandon()
    check run.ended == preDone

  test "A run the tool has no thread for fails with the reason":
    writeFile(dir / "a.txt", "foo\n")
    withPools(some(Pool()), some(Pool())):
      for run in [
        startSearch(PickerSearchSpec(root: dir, pattern: "foo", fixed: true)),
        startFiles(dir, PickerScope()),
      ]:
        check run.ended == preFailed
        check run.state == preFailed
        check run.refused
        check run.failure.len > 0
        check run.messages.diagnostics == @[run.failure]

  test "Searches stuck leave the spare threads to the runs not typed":
    # More hits than a run's queue holds: at work until taken or stopped.
    writeFile(dir / "a.txt", "foo\n".repeat(20000))
    let spec = PickerSearchSpec(root: dir, pattern: "foo")
    withPools(some(newPool(1)), none(Pool)):
      var stuck: seq[PickerRun]
      while stuck.len < 100:
        let run = startSearch(spec, typed = true)
        if run.refused:
          break
        stuck.add run
      check stuck.len in 1 ..< 100
      check sparePool.isNone
      let others = [startSearch(spec), startFiles(dir, PickerScope())]
      for run in others:
        check run.ended == preNone
      check sparePool.isSome
      check startSearch(spec, typed = true).refused
      for run in stuck:
        run.abandon()
      # Their threads come back as they see the stop.
      let deadline = getMonoTime() + initDuration(seconds = 10)
      var again = startSearch(spec, typed = true)
      while again.refused and getMonoTime() < deadline:
        sleep(1)
        again = startSearch(spec, typed = true)
      check again.ended == preNone
      again.abandon()
      for run in others:
        run.stop()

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
    var files: seq[PickerTextSpan]
    for item in picker.items:
      if item.target.text notin files:
        files.add item.target.text
    check files.len == 2
    for i in 0 ..< picker.items.len:
      let name = picker.items.key(i).split(':')[0]
      check picker.targetOf(i).locPath == getCurrentDir() / name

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
    proc at(path: string, line: int): PickerEntry =
      PickerEntry(
        key: "x", target: PickerTarget(kind: ptkLocation, locPath: path, locLine: line)
      )

    let s = PickerSession(order: poLocation)
    for item in [at("b", 1), at("a.bak", 0), at("a", 10), at("a", 11), at("a", 9)]:
      s.items.add item
    for query in ["", "x"]:
      s.advancePicker(query, fuzzy = true)
      var places: seq[(string, int)]
      for row in 0 ..< s.rowCount:
        let t = s.targetOf(s.rowItem(row))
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

  test "[Picker] ignore leaves files and directories out of the files searched":
    createDir(dir / "build")
    createDir(dir / "src")
    writeFile(dir / "a.txt", "foo\n")
    writeFile(dir / "a.min.js", "foo\n")
    writeFile(dir / "keep.js", "foo\n")
    writeFile(dir / "build" / "out.txt", "foo\n")
    writeFile(dir / "src" / "b.txt", "foo\n")
    let e = newGrepEditor()
    e.edit("a.txt")
    e.config.picker.ignore = @["build/", "*.min.js", "src/"]
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows == @["a.txt:1:1:foo", "keep.js:1:1:foo"]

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

suite "picker: live_grep":
  var home: string
  setup:
    home = getCurrentDir()
    createDir(dir)
    setCurrentDir(dir)
    # Those an earlier test dropped would make a search wait.
    block:
      let deadline = getMonoTime() + initDuration(seconds = 10)
      while droppedAtWork() and getMonoTime() < deadline:
        sleep(1)
  teardown:
    setCurrentDir(home)
    removeDir(dir)

  proc liveSession(prompt = "", caseMode = pscSensitive): PickerSession =
    result = PickerSession(title: "Live Grep")
    result.startLiveGrep(prompt, caseMode, PickerScope())

  proc runTo(s: PickerSession, prompt: string) =
    ## Type `prompt` and advance `s` until its run ended, all of it taken.
    s.advanceLiveGrep(prompt, none(MonoTime))
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while s.listing and getMonoTime() < deadline:
      sleep(1)
      s.advanceLiveGrep(prompt, none(MonoTime))

  test "The regex typed is searched in the files under the working directory":
    writeFile(dir / "a.txt", "foo1\nbar\nfoo22\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep<Enter>")
    check e.state.picker.title == "Live Grep"
    e.typeKeys("fo+\\d{2}")
    check e.settleLive()
    check e.state.picker.rows == @["a.txt:3:1:foo22"]

  proc lit(e: Editor): seq[string] =
    ## The rows of the list as drawn, `.` for what is not in the match's colors.
    let
      layout = e.state.pickerScreenLayout(80, 24)
      height = layout.list.height
    discard e.state.picker.lightRows(height, getMonoTime() + initDuration(seconds = 10))
    let view = e.state.pickerView(height)
    var screen = newBuffer(80, 24)
    screen.renderPicker(layout, view, "")
    for i, row in view.rows:
      let index =
        if row.selected:
          EditorColorPairIndex.pickerMatchSel
        else:
          EditorColorPairIndex.pickerMatch
      var text = ""
      for x in layout.list.x + 1 ..< layout.list.x + layout.list.width:
        let cell = screen[x, layout.list.y + i]
        text.add(if cell.style.fg == getThemeStyle(index).fg: cell.symbol else: ".")
      result.add text.strip(leading = false, chars = {'.'})

  test "The first match of each hit is lit in the list":
    # `f` and `a` in the path are not the regex's match.
    writeFile(dir / "fa.txt", "  日本 foo foo\nfa\nfoooo\n")
    let e = newGrepEditor()
    e.config.picker.preview = false
    e.typeKeys(":picker live_grep<Enter>fo+")
    check e.settleLive()
    check e.state.picker.rows == @["fa.txt:1:10:日本 foo foo", "fa.txt:3:1:foooo"]
    # Two cells each for 日 and 本.
    check e.lit == @[".".repeat("fa.txt:1:10:".len + 5) & "foo", "...........foooo"]

  test "A match is lit where the search found it, whatever the blanks trimmed":
    writeFile(dir / "a.txt", "x foo\n    foo foo\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep<Enter>^\\s+foo")
    check e.settleLive()
    check e.lit == @[".".repeat("a.txt:2:1:".len) & "foo"]

  test "The next match is lit when none of the first shows":
    writeFile(dir / "a.txt", "    foo bar\nx foo\n\tbar\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep<Enter>\\s+|foo")
    check e.settleLive()
    check e.state.picker.rows ==
      @["a.txt:1:1:foo bar", "a.txt:2:2:x foo", "a.txt:3:1:bar"]
    # A blank would not be seen lit, also between words.
    check e.lit ==
      @[
        ".".repeat("a.txt:1:1:".len) & "foo", ".".repeat("a.txt:2:2:x ".len) & "foo", ""
      ]
    e.typeKeys("<C-u>foo|")
    check e.settleLive()
    check e.lit ==
      @[
        ".".repeat("a.txt:1:1:".len) & "foo", ".".repeat("a.txt:2:1:x ".len) & "foo", ""
      ]

  test "The next match is lit where the key shows the line changed":
    # Interior tabs and broken bytes are replaced in the key; the regex sees
    # the line as it is.
    writeFile(dir / "a.txt", "\t\xff\tfoo\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep<Enter>^|\\t\\Kfoo")
    check e.settleLive()
    let rows = e.lit
    check rows.len == 1
    check rows[0].endsWith(".foo")

  test "Only rows on screen are searched for another match, a few at a time":
    writeFile(dir / "a.txt", "x foo\n".repeat(50))
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep<Enter>foo|")
    check e.settleLive()
    let s = e.state.picker
    proc sought(): int =
      for item in s.items:
        if not item.seeks:
          inc result

    check sought() == 0
    # Past the deadline, a row at a call.
    check s.lightRows(10, getMonoTime())
    check sought() == 1
    let later = getMonoTime() + initDuration(seconds = 10)
    check s.lightRows(10, later)
    check sought() == 10
    check not s.lightRows(10, later)

  test "No other match is looked for in a cut line":
    # `$` would match where the text is cut.
    writeFile(dir / "a.txt", "o".repeat(2000) & "\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep<Enter>x*|o$")
    check e.settleLive()
    check e.state.picker.rows.len == 1
    check e.lit == @[""]

  test "An empty match lights nothing, nor does grep_string's search":
    writeFile(dir / "a.txt", "foo\n")
    let e = newGrepEditor()
    e.edit("a.txt")
    e.typeKeys(":picker grep_string<Enter>")
    check e.settle()
    check e.state.picker.rows == @["a.txt:1:1:foo"]
    check e.lit == @[""]
    e.typeKeys("<Esc><Esc>:picker live_grep<Enter>x*")
    check e.settleLive()
    check e.state.picker.rows == @["a.txt:1:1:foo"]
    check e.lit == @[""]

  test "[Picker] ignore leaves files out of the live search":
    createDir(dir / "vendor")
    writeFile(dir / "a.txt", "foo\n")
    writeFile(dir / "vendor" / "v.txt", "foo\n")
    let e = newGrepEditor()
    e.config.picker.ignore = @["vendor/"]
    e.typeKeys(":picker live_grep<Enter>foo")
    check e.settleLive()
    check e.state.picker.rows == @["a.txt:1:1:foo"]

  test "A pattern of one character searches, an empty one not":
    writeFile(dir / "a.txt", "日本\nf\n")
    let s = liveSession()
    s.advanceLiveGrep("", none(MonoTime))
    check s.searching.isNil
    check s.run.isNil
    check s.itemsAnswer("")
    s.runTo("f")
    check s.items.len == 1
    check s.itemsAnswer("f")
    s.runTo("日")
    check s.items.len == 1
    check s.itemsAnswer("日")

  test "A query to start with is searched at once, an empty one not":
    writeFile(dir / "a.txt", "foo\n")
    for query in ["foo", "f"]:
      let s = liveSession(query)
      check not s.searching.isNil
      s.searching.stop()
    check liveSession("").run.isNil

  test "A typed pattern is searched at once, the one before it dropped":
    writeFile(dir / "a.txt", "foo\n")
    let s = liveSession()
    s.advanceLiveGrep("fo", none(MonoTime))
    let typedOver = s.searching
    check not typedOver.isNil
    check typedOver.target.pattern == "fo"
    s.advanceLiveGrep("foo", none(MonoTime))
    check typedOver.ended != preNone
    check s.searching != typedOver
    check s.searching.target.pattern == "foo"
    s.searching.stop()

  test "Typing over and back before the hits come keeps the list and selection":
    writeFile(dir / "a.txt", "foo\nfoox\nfoo\n")
    let s = liveSession("foo")
    s.runTo("foo")
    check s.items.len == 3
    s.selected = some(1)
    s.advanceLiveGrep("foox", none(MonoTime))
    check not s.searching.isNil
    s.advanceLiveGrep("foo", none(MonoTime))
    check s.searching.isNil
    s.runTo("foo")
    check s.items.len == 3
    check s.selected == some(1)
    check s.run.target.pattern == "foo"

  test "Searching a pattern again replaces the items, not adding to them":
    for i in 0 ..< 50:
      writeFile(dir / ($i & ".txt"), "foo\n".repeat(100))
    let s = liveSession("foo")
    # Some of foo's hits, then foox searched, then foo again.
    s.advanceLiveGrep("foo", none(MonoTime))
    s.advanceLiveGrep("foox", none(MonoTime))
    s.advanceLiveGrep("foo", none(MonoTime))
    s.runTo("foo")
    check s.items.len == 5000

  test "Typing over a run partly taken and back searches again":
    for i in 0 ..< 50:
      writeFile(dir / ($i & ".txt"), "foo\n".repeat(100))
    let s = liveSession("foo")
    # Some of foo's hits, a batch at a time, its queue not drained.
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while s.items.len == 0 and getMonoTime() < deadline:
      s.advanceLiveGrep("foo", some(getMonoTime()))
    check s.items.len > 0
    check s.items.len < 5000
    s.advanceLiveGrep("foox", none(MonoTime))
    check s.run.ended == preDropped
    check not s.itemsAnswer("foo")
    # Back before foox's run ended: foo's cut list is no answer for it.
    s.advanceLiveGrep("foo", none(MonoTime))
    check s.listing
    s.runTo("foo")
    check s.items.len == 5000
    check s.listStatus.state == pssDone

  test "The hits of a pattern typed over are not shown":
    writeFile(dir / "a.txt", "foo\nbar\n")
    let s = liveSession("foo")
    s.runTo("foo")
    let fooRun = s.run
    s.advanceLiveGrep("bar", none(MonoTime))
    let barRun = s.searching
    check not barRun.isNil
    # Its hit comes meanwhile; typed over, it is not taken.
    sleep(300)
    s.advanceLiveGrep("barx", none(MonoTime))
    check s.run == fooRun
    check s.items.len == 1
    check s.searching != barRun
    check s.listStatus == (pssRunning, "", "")
    s.runTo("bar")
    check s.run != barRun
    check s.items.len == 1
    check s.items.key(0) == "a.txt:2:1:bar"

  test "What an earlier pattern said is not shown for the one typed":
    writeFile(dir / "a.txt", "foo\n")
    let s = liveSession("fo(")
    s.runTo("fo(")
    check s.listStatus.state == pssFailed
    s.advanceLiveGrep("fo()", none(MonoTime))
    check s.listStatus == (pssRunning, "", "")
    s.runTo("zzz")
    check s.listStatus == (pssDone, "", "No matches")
    s.advanceLiveGrep("zzzz", none(MonoTime))
    check s.listStatus == (pssRunning, "", "")
    s.searching.stop()

  test "A pattern typed over before its hits showed logs nothing it said":
    let shut = dir / "shut.txt"
    writeFile(shut, "foo\n")
    setFilePermissions(shut, {})
    let logDir = dir / "log"
    createDir(logDir)
    setCurrentDir(logDir)
    let
      oldLogger = getGlobalLogger()
      logger = initLogger(LogLevel.Warn, enabled = true, clearOnStart = true)
    setCurrentDir(dir)
    setGlobalLogger(logger)
    defer:
      setGlobalLogger(oldLogger)
      close(logger)
      setFilePermissions(shut, {fpUserRead, fpUserWrite})
    let s = liveSession()
    s.advanceLiveGrep("foo", none(MonoTime))
    let typedOver = s.searching
    check typedOver == s.live.next
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while typedOver.toolState != rsDone and getMonoTime() < deadline:
      sleep(1)
    s.advanceLiveGrep("fooo", none(MonoTime))
    check typedOver.ended == preDone
    if typedOver.messages.diagnostics.len > 0: # Not when run as root
      check readFile(logDir / "moe-debug.log") == ""
    s.searching.abandon()

  test "The prompt is not matched against the hits":
    writeFile(dir / "a.txt", "a.*z\nabz\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep -- a.*z<Enter>")
    check e.settleLive()
    check e.state.picker.rows == @["a.txt:1:1:a.*z", "a.txt:2:1:abz"]
    check e.state.picker.matches.query == ""

  test "Enter beeps until the hits of the pattern typed come":
    writeFile(dir / "a.txt", "foo\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep -- foo<Enter>")
    check e.settleLive()
    let s = e.state.picker
    # A pattern that finds nothing, typed and confirmed before it ended.
    e.typeKeys("qqq")
    let beeps = e.state.beepCount
    e.typeKeys("<Enter>")
    if e.state.isPickerOverlay:
      check e.state.beepCount == beeps + 1
      check not s.searching.isNil or s.items.len == 0
      if not s.searching.isNil:
        s.searching.stop()
    else:
      fail()

  test "Enter takes the hits of the pattern typed come by then":
    writeFile(dir / "a.txt", "foo\n")
    writeFile(dir / "b.txt", "bar\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep -- foo<Enter>")
    check e.settleLive()
    e.typeKeys("<C-u>bar")
    let s = e.state.picker
    check e.waitUntil(
      proc(): bool =
        not s.searching.isNil and s.searching.target.pattern == "bar"
    )
    # No frame from here on, so only an Enter can take the hits in.
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while e.state.isPickerOverlay and getMonoTime() < deadline:
      sleep(5)
      e.typeKeys("<Enter>")
    check not e.state.isPickerOverlay
    check e.activeBuffer.bufferName == some("b.txt")

  test "A pattern in error lists nothing and says why":
    writeFile(dir / "a.txt", "foo\n")
    let s = liveSession("fo(")
    s.runTo("fo(")
    let status = s.listStatus
    check status.state == pssFailed
    check status.message.len > 0
    check status.message != "No matches"
    check s.items.len == 0

  test "A pattern in error leaves the hits before it, and Enter beeps":
    writeFile(dir / "a.txt", "foo\nfoo\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep -- foo<Enter>")
    check e.settleLive()
    let
      s = e.state.picker
      fooRun = s.run
    s.selected = some(1)
    e.typeKeys("(")
    e.frame()
    check s.run == fooRun
    check s.rows == @["a.txt:1:1:foo", "a.txt:2:1:foo"]
    check s.selected == some(1)
    let status = s.listStatus
    check status.state == pssFailed
    check status.note.len > 0
    check status.message == ""
    check e.state.pickerView(5).note == status.note
    let beeps = e.state.beepCount
    e.typeKeys("<Enter>")
    check e.state.isPickerOverlay
    check e.state.beepCount == beeps + 1
    # Back to the pattern before: its hits answer it, not searched again.
    e.typeKeys("<Backspace>")
    e.frame()
    check s.run == fooRun
    check s.searching.isNil
    check s.selected == some(1)
    check s.listStatus == (pssDone, "", "")

  test "Erasing a pattern in error empties the list":
    writeFile(dir / "a.txt", "foo\n")
    let s = liveSession("foo")
    s.runTo("foo")
    s.advanceLiveGrep("foo(", none(MonoTime))
    check s.items.len == 1
    s.advanceLiveGrep("", none(MonoTime))
    check s.items.len == 0
    check s.listStatus == (pssDone, "", "")

  test "No hits say so":
    writeFile(dir / "a.txt", "foo\n")
    let s = liveSession("zzz")
    s.runTo("zzz")
    check s.listStatus == (pssDone, "", "No matches")

  test "A search waits for a thread, the earlier hits listed":
    writeFile(dir / "a.txt", "foo\nbar\n")
    let s = liveSession("foo")
    s.runTo("foo")
    withPools(some(Pool()), none(Pool)):
      for _ in 0 ..< 3:
        s.advanceLiveGrep("bar", none(MonoTime))
        check s.searching.isNil
        check s.listing
        check s.listStatus == (pssRunning, WaitingNote, "")
        check s.items.len == 1
        check s.items.key(0) == "a.txt:1:1:foo"
      # The threads left are for the other pickers.
      check sparePool.isNone
      # What the items answer needs no thread.
      s.advanceLiveGrep("foo", none(MonoTime))
      check s.listStatus == (pssDone, "", "")
    s.runTo("bar")
    check s.items.len == 1
    check s.items.key(0) == "a.txt:2:1:bar"

  test "The wait for a thread and its end are drawn though no item comes":
    let e = newGrepEditor()
    withPools(some(Pool()), none(Pool)):
      e.typeKeys(":picker live_grep -- foo<Enter>")
      e.frame()
      check e.state.pickerView(10).note == WaitingNote
      let waiting = e.frameKey
      runPool = some(newPool(1))
      e.frame()
      check e.state.pickerView(10).note == ""
      check e.frameKey != waiting
      check e.settleLive()
      check e.state.picker.listStatus == (pssDone, "", "No matches")

  test "Typing over dropped searches still at work rests before searching":
    for i in 0 ..< 100:
      writeFile(dir / ($i & ".txt"), "foo\n".repeat(2000))
    # As one stuck: at work until its full queue is taken or it is stopped.
    dropped.add shirabe.startSearch(
      runPool.made, dir, walkOptions(PickerScope()), SearchOptions(pattern: "foo")
    )
    defer:
      dropped.setLen 0
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while dropped[0].settle(0) and getMonoTime() < deadline:
      sleep(1)
    let s = liveSession()
    for prompt in ["f", "fo", "foo"]:
      s.advanceLiveGrep(prompt, none(MonoTime))
      check s.searching.isNil
      check s.listStatus == (pssRunning, WaitingNote, "")
      # Nearly rested when the next key comes.
      s.live.changedAt = getMonoTime() - DroppedRest + initDuration(milliseconds = 400)
    # The prompt rested: searched though the dropped one is still at work.
    s.live.changedAt = getMonoTime() - DroppedRest
    s.advanceLiveGrep("foo", none(MonoTime))
    check not s.searching.isNil
    check droppedAtWork()
    # Once the dropped ones end, no rest is waited for.
    s.advanceLiveGrep("foo1", none(MonoTime))
    check s.searching.isNil
    dropped[0].stop()
    while droppedAtWork() and getMonoTime() < deadline:
      sleep(1)
    s.live.changedAt = getMonoTime()
    s.advanceLiveGrep("foo1", none(MonoTime))
    check not s.searching.isNil
    s.searching.abandon()

  test "A regex in error is not searched for again":
    let s = liveSession("fo(")
    let failed = s.live.failed
    check not failed.isNil
    check not failed.refused
    s.advanceLiveGrep("fo(", none(MonoTime))
    check s.live.failed == failed

  test "The count tells of a list cut short under a regex in error":
    for i in 0 ..< 50:
      writeFile(dir / ($i & ".txt"), "foo\n".repeat(100))
    let s = liveSession("foo")
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while s.items.len == 0 and getMonoTime() < deadline:
      s.advanceLiveGrep("foo", some(getMonoTime()))
    s.advanceLiveGrep("foo(", none(MonoTime))
    check s.run.ended == preDropped
    check s.listStatus.state == pssFailed
    s.advancePicker("", true, some(initDuration(seconds = 10)))
    check s.matchedAll
    check s.pickerCount == $s.items.len & "/" & $s.items.len & "+"
    s.runTo("foo")
    s.advanceLiveGrep("foo(", none(MonoTime))
    s.advancePicker("", true, some(initDuration(seconds = 10)))
    check s.pickerCount == "5000/5000"

  test "The blanks a regex on the command line starts with are searched for":
    writeFile(dir / "a.txt", "foo\n  foo\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep --   foo<Enter>")
    check e.state.input.line.text == "  foo"
    check e.settleLive()
    check e.state.picker.rows == @["a.txt:2:1:foo"]

  test "\\< and \\> bound a word, as in Vim":
    writeFile(dir / "a.txt", "foox\nfoo\n")
    let s = liveSession("\\<foo\\>")
    s.runTo("\\<foo\\>")
    check s.items.len == 1
    check s.items.key(0) == "a.txt:2:1:foo"

  test "A pattern starting with a dash is searched":
    writeFile(dir / "a.txt", "x -foo\n")
    let s = liveSession("-foo")
    s.runTo("-foo")
    check s.items.len == 1

  test "New hits put the selection and the preview's scroll back at the start":
    writeFile(dir / "a.txt", "foo\nfoo\nbar\nbar\n")
    let s = liveSession("foo")
    s.runTo("foo")
    s.selected = some(1)
    s.preview.scrollItem = some(1)
    s.preview.scrollTop = 3
    s.runTo("bar")
    check s.items.len == 2
    check s.selected.isNone
    check s.preview.scrollItem.isNone
    check s.preview.scrollTop == 0

  test "Erasing the query empties the list":
    writeFile(dir / "a.txt", "foo\n")
    let s = liveSession("foo")
    s.runTo("foo")
    check s.items.len == 1
    s.preview.item = some(0)
    s.preview.subject = PreviewSubject(kind: pvFile, path: dir / "a.txt")
    s.advanceLiveGrep("", none(MonoTime))
    check s.items.len == 0
    check s.run.isNil
    check s.preview.subject.kind == pvNone
    check s.listStatus == (pssDone, "", "")

  test "Case follows 'ignorecase' and 'smartcase'":
    writeFile(dir / "a.txt", "Foo\nfoo\n")
    let e = newGrepEditor()
    proc search(e: Editor, ic, sc: bool, pattern: string): seq[string] =
      e.state.ignorecase = ic
      e.state.smartcase = sc
      e.typeKeys(":picker live_grep -- " & pattern & "<Enter>")
      check e.settleLive()
      result = e.state.picker.rows
      e.typeKeys("<C-c>")

    check e.search(false, true, "foo") == @["a.txt:2:1:foo"]
    check e.search(true, false, "Foo") == @["a.txt:1:1:Foo", "a.txt:2:1:foo"]
    check e.search(true, true, "foo") == @["a.txt:1:1:Foo", "a.txt:2:1:foo"]
    check e.search(true, true, "Foo") == @["a.txt:1:1:Foo"]

  test "A resume of an ended search does not search again":
    writeFile(dir / "a.txt", "foo\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep -- foo<Enter>")
    check e.settleLive()
    let run = e.state.picker.run
    e.typeKeys("<C-c>")
    e.typeKeys(":picker resume<Enter>")
    e.frame()
    check e.state.picker.run == run
    check e.state.picker.searching.isNil

  test "A resume searches the root the picker opened in, after a :cd":
    let sub = dir / "sub"
    createDir(sub)
    writeFile(dir / "a.txt", "foo\n")
    writeFile(sub / "b.txt", "foo\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep<Enter>")
    e.typeKeys("<C-c>")
    setCurrentDir(sub)
    e.typeKeys(":picker resume<Enter>")
    e.typeKeys("foo")
    check e.settleLive()
    check e.state.picker.rows == @["a.txt:1:1:foo", "sub/b.txt:1:1:foo"]
    setCurrentDir(dir)

  test "A resume of a search closed before its hits searches again":
    writeFile(dir / "a.txt", "foo\nfoo\n")
    let e = newGrepEditor()
    e.typeKeys(":picker live_grep -- foo<Enter>")
    let closed = e.state.picker.searching
    check not closed.isNil
    # A hit left in its queue by the close, its jobs over. One is taken first:
    # until a job starts, the run looks settled.
    let deadline = getMonoTime() + initDuration(seconds = 10)
    var taken = closed.takeHits(1)
    while taken.len == 0 and getMonoTime() < deadline:
      sleep(1)
      taken = closed.takeHits(1)
    check taken.len == 1
    while not closed.toolSettled and getMonoTime() < deadline:
      sleep(1)
    check closed.toolSettled
    e.typeKeys("<C-c>")
    check e.state.lastPicker.searching.isNil
    e.typeKeys(":picker resume<Enter>")
    check e.settleLive()
    check e.state.picker.run != closed
    check e.state.picker.rows == @["a.txt:1:1:foo", "a.txt:2:1:foo"]
    check e.state.picker.listStatus.state == pssDone

  test "A register's Enter waits for the hits of the pattern typed":
    writeFile(dir / "a.txt", "foo\n")
    writeFile(dir / "b.txt", "bar\n")
    let e = newGrepEditor()
    e.blockingWait.interrupted = proc(): bool {.closure, gcsafe, raises: [].} =
      false
    discard e.playbackMacro(
      keysOf(":picker live_grep<Enter>bar<Enter>").mapIt(it.keyComboToString)
    )
    check not e.state.isPickerOverlay
    check e.activeBuffer.bufferName == some("b.txt")

  test "A register's Enter waits for a thread to search on too":
    writeFile(dir / "a.txt", "foo\n")
    writeFile(dir / "b.txt", "bar\n")
    let e = newGrepEditor()
    withPools(some(Pool()), none(Pool)):
      var looks = 0
      e.blockingWait.interrupted = proc(): bool {.closure, gcsafe, raises: [].} =
        inc looks
        if looks == 5:
          {.cast(gcsafe).}:
            runPool = some(newPool(1))
        false
      discard e.playbackMacro(
        keysOf(":picker live_grep<Enter>bar<Enter>").mapIt(it.keyComboToString)
      )
      check looks >= 5
      check not e.state.isPickerOverlay
      check e.activeBuffer.bufferName == some("b.txt")

  test "Ctrl-C stops a register's wait for a thread":
    let e = newGrepEditor()
    withPools(some(Pool()), none(Pool)):
      e.blockingWait.interrupted = proc(): bool {.closure, gcsafe, raises: [].} =
        true
      discard e.playbackMacro(
        keysOf(":picker live_grep<Enter>bar<Enter>").mapIt(it.keyComboToString)
      )
      check e.state.isPickerOverlay
      check not e.waitingInPlace

  test "A gone working directory searches nothing, whatever is typed":
    let gone = dir / "gone"
    createDir(gone)
    setCurrentDir(gone)
    removeDir(gone)
    let s = liveSession("foo")
    setCurrentDir(dir)
    s.advanceLiveGrep("foo", none(MonoTime))
    check s.searching.isNil
    check s.listStatus.state == pssFailed
