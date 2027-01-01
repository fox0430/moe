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

## A listing drawn again keeps its buffer: what sits on its rows, and the jumps
## into it, stay on the rows both hold.

import std/[unittest, deques, options, os, sequtils, strutils, tempfiles]

import pkg/results

import
  ../src/moepkg/[
    buffer, buffer_listings, config, config_loader, editor, editor_window_layout, filer,
    filetree, highlight, types, viewer_mode,
  ]
import ../src/moepkg/command_handlers/[handler_result, result_processor]

proc createTestEditor(): Editor =
  let config = newEditorConfig()
  config.clipboard.enable = false
  newEditor(config, newValidationResult())

proc run(e: Editor, r: HandlerResult) =
  discard e.processResult(r, e.activeBuffer())

proc text(b: TextBuffer): seq[string] =
  toSeq(b.lines)

proc at(line: int): Option[BufferPosition] =
  some(BufferPosition(line: line, column: 0))

suite "refreshListing":
  test "takes the name, which a draw then shows":
    let
      b = newListingBuffer("a")
      fresh = newListingBuffer("a")
      drawn = b.decorationVersion
    fresh.displayName = some("name")

    b.refreshListing(fresh)

    check b.displayName == some("name")
    check b.decorationVersion != drawn

  test "takes the text, with nothing to undo or save":
    let b = newListingBuffer("a\nb\nc")
    let id = b.id
    let version = b.contentVersion

    b.refreshListing(newListingBuffer("a\nx\ny\nc\nd"))

    check b.text == @["a", "x", "y", "c", "d"]
    check b.id == id
    check b.contentVersion > version
    check b.readOnly
    check not b.isModified
    check b.undoStack.len == 0
    check b.lineMarkers.len == 5
    check b.modifiedLines == newSeq[LineModificationKind](5)
    check b.insert(0, "z").isErr

  test "marks and the last Visual area follow their rows":
    let b = newListingBuffer("a\nb\nc\nd")
    b.namedMarks['a'] = at(3)
    b.lastVisual = some(VisualArea(start: at(2).get, cursor: at(3).get))

    b.refreshListing(newListingBuffer("new\na\nc\nd"))
    check b.namedMarks['a'] == at(3)
    b.refreshListing(newListingBuffer("new\nnewer\na\nc\nd"))
    check b.namedMarks['a'] == at(4)
    check b.lastVisual.get.start.line == 3
    check b.lastVisual.get.cursor.line == 4

    b.refreshListing(newListingBuffer("new\na\nc"))
    check b.namedMarks['a'].isNone

  test "marks stay on rows given new text one for one":
    let b = newListingBuffer("a\nb\nc")
    b.namedMarks['a'] = at(1)
    b.refreshListing(newListingBuffer("a\nb (reviewed)\nc"))
    check b.namedMarks['a'] == at(1)

    b.refreshListing(newListingBuffer("a  \nb  \nc  "))
    check b.namedMarks['a'] == at(1)

  test "rows with keys are told apart by them, not by their text":
    proc keyed(rows: openArray[(string, string)]): TextBuffer =
      result = newListingBuffer(rows.mapIt(it[1]).join("\n"))
      result.rowKeys = rows.mapIt(it[0])

    let b = keyed({"a": "a", "b": "b", "c": "c"})
    b.namedMarks['b'] = at(1)
    b.namedMarks['c'] = at(2)
    b.toggleBookmark(2)

    # A row given new text next to new rows stays, as do those below.
    b.refreshListing(keyed({"a": "a", "b": "B", "b1": "x", "b2": "y", "c": "C"}))
    check b.text == @["a", "B", "x", "y", "C"]
    check b.namedMarks['b'] == at(1)
    check b.namedMarks['c'] == at(4)
    check b.bookmarks == @[4]
    check b.lineMarkers.len == 5
    check b.modifiedLines == newSeq[LineModificationKind](5)

    # Another entry in a row's place is another row, even with the same text.
    b.refreshListing(keyed({"a": "a", "d": "B", "c": "C"}))
    check b.namedMarks['b'].isNone
    check b.namedMarks['c'] == at(2)
    check b.bookmarks == @[2]
    check b.rowKeys == @["a", "d", "c"]

  test "the same text moves no version, its new colors only the decoration":
    let b = newListingBuffer("a\nb")
    let (version, decoration) = (b.contentVersion, b.decorationVersion)

    b.refreshListing(newListingBuffer("a\nb"))
    check (b.contentVersion, b.decorationVersion) == (version, decoration)

    let fresh = newListingBuffer("a\nb")
    fresh.highlight.colorSegments =
      @[ColorSegment(firstRow: 1, lastRow: 1, color: EditorColorPairIndex.keyword)]
    b.refreshListing(fresh)
    check b.contentVersion == version
    check b.decorationVersion > decoration
    check b.highlight.colorSegments == fresh.highlight.colorSegments

  test "the listing's own colors are not parsed over":
    let b = newListingBuffer("+a")
    b.language = SourceLanguage.langDiff
    let fresh = newListingBuffer("+a\n+b")
    fresh.language = SourceLanguage.langDiff
    b.refreshListing(fresh)
    check not b.highlightNeedsUpdate

  test "a text with nothing in common is taken whole":
    let b = newListingBuffer((0 ..< 2000).mapIt("old " & $it).join("\n"))
    b.refreshListing(newListingBuffer((0 ..< 3000).mapIt("new " & $it).join("\n")))
    check b.len == 3000
    check b[2999] == "new 2999"

  test "odd bytes are kept as a new listing keeps them":
    const Content = "a\r\nb\xff\n\n"
    let b = newListingBuffer("x")
    b.refreshListing(newListingBuffer(Content))
    check b.text == newListingBuffer(Content).text

suite "copyListing":
  test "holds the same rows, and is apart from then on":
    for content in ["", "a", "a\n", "a\n\n", "\n", "a\nb"]:
      let b = newListingBuffer(content)
      let copy = b.copyListing
      check copy.text == b.text
      check copy.id != b.id
      check copy.isListing

      b.refreshListing(newListingBuffer("other\nrows"))
      check copy.text == newListingBuffer(content).text

  test "takes the marks and the colors":
    let b = newListingBuffer("a\nb")
    b.isUtilityBuffer = true
    b.rowKeys = @["1", "2"]
    b.namedMarks['a'] = at(1)
    b.highlight.colorSegments =
      @[ColorSegment(firstRow: 1, lastRow: 1, color: EditorColorPairIndex.keyword)]
    let copy = b.copyListing
    check copy.isUtilityBuffer
    check copy.namedMarks == b.namedMarks
    check copy.rowKeys == b.rowKeys
    check copy.highlight != b.highlight
    check copy.highlight.colorSegments == b.highlight.colorSegments

  test "takes the options set in it, and the bookmarks":
    let b = newListingBuffer("a\n  b\n  c")
    b.foldMethod = fmIndent
    b.localIndent.tabStop = some(2)
    b.toggleBookmark(1)
    let copy = b.copyListing
    check copy.foldMethod == fmIndent
    check copy.localIndent == b.localIndent
    check copy.bookmarks == @[1]

suite "redrawRows":
  test "never writes over a buffer's text":
    let e = createTestEditor()
    let tab = newTextBuffer("mine")
    e.addBuffer(tab)
    tab.readOnly = true
    let win = e.activeWindow
    win.setTab(tab)
    let fresh = newListingBuffer("rows")

    discard win.redrawRows(fresh)

    check tab.text == @["mine"]
    check win.buffer == fresh

  proc showing(e: Editor, rows: string, keys: seq[string] = @[]): EditorWindow =
    result = e.activeWindow
    let listing = newListingBuffer(rows)
    listing.rowKeys = keys
    result.setView(listing)

  proc keyed(rows: string, keys: seq[string]): TextBuffer =
    result = newListingBuffer(rows)
    result.rowKeys = keys

  test "the cursor and the anchor follow their rows by key":
    let e = createTestEditor()
    let win = e.showing("a\nb\nc\nd", @["1", "2", "3", "4"])
    win.cursor = BufferPosition(line: 1, column: 0)
    win.setMode(EditorMode.Visual)
    win.cursor = BufferPosition(line: 2, column: 0)

    e.redrawListing(win, keyed("new\na\nb!\nc\nd", @["0", "1", "2", "3", "4"]))
    check win.mode == EditorMode.Visual
    check win.visualAnchor.line == 2
    check win.cursor.line == 3

    e.redrawListing(win, keyed("new\na\nx\nc\nd", @["0", "1", "9", "3", "4"]))
    check win.mode == EditorMode.Normal
    check win.cursor.line == 3

  test "a cursor whose row is gone stays on the line, within the text":
    let win = createTestEditor().showing("a\nb\nlong", @["1", "2", "3"])
    win.cursor = BufferPosition(line: 1, column: 0)
    discard win.redrawRows(keyed("a\nx\nlong", @["1", "9", "3"]))
    check win.cursor.line == 1
    win.cursor = BufferPosition(line: 2, column: 3)
    discard win.redrawRows(keyed("a\nx", @["1", "9"]))
    check win.cursor == BufferPosition(line: 1, column: 0)

  test "a cursor whose row went with one above it goes to the row after":
    let win = createTestEditor().showing("a\nb\nc\nd\ne", @["1", "2", "3", "4", "5"])
    win.cursor = BufferPosition(line: 2, column: 0)
    discard win.redrawRows(keyed("b\nd\ne", @["2", "4", "5"]))
    check win.cursor.line == 1

  test "a row put in another order takes the cursor along":
    let win = createTestEditor().showing("a\nb\nc", @["1", "2", "3"])
    discard win.redrawRows(keyed("b\nc\na", @["2", "3", "1"]))
    check win.cursor.line == 2

  test "the top line stays on its row":
    let
      win = createTestEditor().showing("a\nb\nc\nd\ne", @["1", "2", "3", "4", "5"])
      vp = win.viewport
    vp.topLine = 2
    discard win.redrawRows(keyed("a\nc\nd\ne", @["1", "3", "4", "5"]))
    check vp.topLine == 1
    # The row after it takes the place of one that is gone.
    discard win.redrawRows(keyed("a\nd\ne", @["1", "4", "5"]))
    check vp.topLine == 1
    discard win.redrawRows(keyed("a\nd\ne\nf", @["1", "4", "5", "6"]))
    check vp.topLine == 1
    discard win.redrawRows(keyed("a", @["1"]))
    check vp.topLine == 0
    # New rows above the first are shown.
    discard win.redrawRows(keyed("0\na", @["0", "1"]))
    check vp.topLine == 0

  test "another text as a whole leaves the top line and the cursor on their lines":
    let win = createTestEditor().showing((0 ..< 3000).mapIt("old " & $it).join("\n"))
    win.viewport.topLine = 1000
    win.cursor = BufferPosition(line: 1010, column: 0)
    discard
      win.redrawRows(newListingBuffer((0 ..< 2000).mapIt("new " & $it).join("\n")))
    check win.viewport.topLine == 1000
    check win.cursor.line == 1010

  test "a row put in another order leaves the top line":
    let keys = (0 ..< 200).mapIt($it)
    # The row above the top one, or the top one itself, goes far up.
    for (moved, top) in [(99, 100), (100, 101)]:
      checkpoint $moved
      let win = createTestEditor().showing(keys.join("\n"), keys)
      win.viewport.topLine = 100
      win.cursor = BufferPosition(line: 110, column: 0)
      var now = keys
      now.delete(moved)
      now.insert($moved, 5)
      discard win.redrawRows(keyed(now.join("\n"), now))
      check win.viewport.topLine == top
      check win.cursor.line == 110

  test "gv takes the rows left of a selection that lost some":
    let e = createTestEditor()
    let win = e.showing("a\nb\nc\nd\ne", @["1", "2", "3", "4", "5"])
    win.cursor = BufferPosition(line: 1, column: 0)
    win.setMode(EditorMode.VisualLine)
    win.cursor = BufferPosition(line: 3, column: 0)
    e.redrawListing(win, keyed("b\nd\ne", @["2", "4", "5"]))
    check win.mode == EditorMode.Normal
    check win.buffer.lastVisual.get.start.line == 0
    check win.buffer.lastVisual.get.cursor.line == 1

  test "without keys they follow the text":
    let e = createTestEditor()
    let win = e.showing("a\nb\nc\nd")
    win.cursor = BufferPosition(line: 2, column: 0)
    win.setMode(EditorMode.VisualLine)
    win.cursor = BufferPosition(line: 3, column: 0)

    e.redrawListing(win, newListingBuffer("b\nc\nd\ne"))
    check win.mode == EditorMode.VisualLine
    check win.visualAnchor.line == 1
    check win.cursor.line == 2

    e.redrawListing(win, newListingBuffer("b\nd\ne"))
    check win.mode == EditorMode.Normal
    check win.cursor.line == 1

  test "a selection ends when the text is another as a whole":
    for grown in [false, true]:
      checkpoint $grown
      let e = createTestEditor()
      let win = e.showing((0 ..< 3000).mapIt("old " & $it).join("\n"))
      win.cursor = BufferPosition(line: 100, column: 0)
      win.setMode(EditorMode.VisualLine)
      win.cursor = BufferPosition(line: 110, column: 0)
      let
        len = if grown: 4000 else: 2000
        fresh = newListingBuffer((0 ..< len).mapIt("new " & $it).join("\n"))
      e.redrawListing(win, fresh)
      check win.mode == EditorMode.Normal
      check win.cursor.line == 110

  test "a selection ends when its rows are put apart":
    let e = createTestEditor()
    let win = e.showing("a\nb\nc\nd", @["1", "2", "3", "4"])
    win.setMode(EditorMode.VisualLine)
    win.cursor = BufferPosition(line: 1, column: 0)
    e.redrawListing(win, keyed("b\nc\nd\na", @["2", "3", "4", "1"]))
    check win.mode == EditorMode.Normal
    check win.cursor.line == 0

  test "rows only added at the end move none":
    let win = createTestEditor().showing("a\nb", @["1", "2"])
    check not win.redrawRows(keyed("a!\nb\nc", @["1", "2", "3"])).movedAny
    check win.redrawRows(keyed("a!\nc", @["1", "3"])).movedAny

  test "the Bookmark Manager stays on its bookmarks as edits move their lines":
    let e = createTestEditor()
    let buf = newTextBuffer("\n".repeat(60))
    e.addBuffer(buf)
    for line in 10 .. 40:
      buf.toggleBookmark(line)
    e.run(HandlerResult(kind: hrEnterBookmarkManager))
    let
      win = e.activeWindow
      listing = win.buffer
    require listing.len == 31
    win.viewport.topLine = 15
    win.cursor = BufferPosition(line: 20, column: 0)
    listing.namedMarks['a'] = at(25)

    check buf.insertText(BufferPosition(line: 0, column: 0), "\n").isOk
    require buf.bookmarks[0] == 11
    e.syncBufferListings()
    check win.buffer == listing
    check win.viewport.topLine == 15
    check win.cursor.line == 20
    check listing.namedMarks['a'] == at(25)

    # One that goes takes the rows below it up.
    buf.toggleBookmark(buf.bookmarks[4])
    e.syncBufferListings()
    check win.viewport.topLine == 14
    check win.cursor.line == 19
    check listing.namedMarks['a'] == at(24)

  test "a buffer closed under the Buffer Manager moves the jumps below it up":
    let e = createTestEditor()
    let gone = newTextBuffer("gone", some(getTempDir() / "moe_listing_gone"))
    e.addBuffer(gone)
    e.addBuffer(newTextBuffer("kept", some(getTempDir() / "moe_listing_kept")))
    e.run(HandlerResult(kind: hrEnterBufferManager))
    let win = e.activeWindow
    let listing = win.buffer
    require listing.len == 3
    win.cursor.line = 2
    e.addToJumpList(e.state.jumpHere)

    e.run(HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: gone.id))
    e.syncBufferListings()

    check win.buffer == listing
    check listing.len == 2
    check win.jumps.list[^1] == JumpPosition(bufferId: listing.id, line: 1)

  test "a split copy keeps its rows when the other is redrawn":
    let dir = createTempDir("moe_listing_split", "")
    defer:
      removeDir(dir)
    writeFile(dir / ".hidden", "")
    writeFile(dir / "shown", "")
    let e = createTestEditor()
    e.run(HandlerResult(kind: hrEnterFiler, enterFilerPath: some(dir)))
    let win = e.activeWindow
    require win.buffer.text == @["../", ".hidden", "shown"]
    require e.splitViewer(vpVSplit).isOk
    let copy = e.activeWindow

    copy.modeState.filer.toggleHidden()
    e.run(HandlerResult(kind: hrHandled))

    check copy.buffer.text == @["../", "shown"]
    check win.buffer.text == @["../", ".hidden", "shown"]
    check win.modeState.filer.entries.len == 3

  test "the Filer redraws in place, and lists another directory in another buffer":
    let dir = createTempDir("moe_listing_filer", "")
    defer:
      removeDir(dir)
    createDir(dir / "sub")
    writeFile(dir / ".hidden", "")
    writeFile(dir / "shown", "")
    let e = createTestEditor()
    e.run(HandlerResult(kind: hrEnterFiler, enterFilerPath: some(dir)))
    let win = e.activeWindow
    let listing = win.buffer
    win.modeState.filer.selectEntry("shown")

    win.modeState.filer.toggleHidden()
    e.run(HandlerResult(kind: hrHandled))
    check win.buffer == listing
    check win.modeState.filer.getSelectedEntry.get.name == "shown"

    check win.modeState.filer.enterDirectory(dir / "sub")
    e.run(HandlerResult(kind: hrHandled))
    check win.buffer != listing
    check win.viewerEntry.get.listing == win.buffer.id

  test "a FileTree directory keeps its marks when opened and closed":
    let dir = createTempDir("moe_listing_toggle", "")
    defer:
      removeDir(dir)
    createDir(dir / "sub")
    writeFile(dir / "sub" / "inner", "")
    writeFile(dir / "zlast", "")
    let e = createTestEditor()
    e.run(HandlerResult(kind: hrEnterFileTree, enterFileTreePath: some(dir)))
    let
      win = e.activeWindow
      tree = win.modeState.fileTree
      listing = win.buffer
      row = tree.flatList.mapIt(it.name).find("sub")
      closed = listing.text
    require row >= 0
    listing.namedMarks['a'] = at(row)
    listing.namedMarks['z'] = at(closed.high)
    listing.toggleBookmark(row)
    tree.selectedIndex = row

    tree.toggleExpand()
    e.showFileTree(win)
    check listing.len == closed.len + 1
    check listing.namedMarks['a'] == at(row)
    check listing.namedMarks['z'] == at(closed.len)
    check listing.bookmarks == @[row]

    tree.toggleExpand()
    e.showFileTree(win)
    check listing.text == closed
    check listing.namedMarks['a'] == at(row)
    check listing.namedMarks['z'] == at(closed.high)
    check listing.bookmarks == @[row]

  test "the FileTree redraws in place, and lists another root in another buffer":
    let dir = createTempDir("moe_listing_tree", "")
    defer:
      removeDir(dir)
    createDir(dir / "sub")
    writeFile(dir / "sub" / ".hidden", "")
    writeFile(dir / "sub" / "shown", "")
    let e = createTestEditor()
    e.run(HandlerResult(kind: hrEnterFileTree, enterFileTreePath: some(dir / "sub")))
    let win = e.activeWindow
    require win.modeState.kind == mskFileTree
    let
      tree = win.modeState.fileTree
      listing = win.buffer
    e.addToJumpList(e.state.jumpHere)

    tree.toggleHidden()
    e.run(HandlerResult(kind: hrHandled))
    check win.buffer == listing
    check win.jumps.list[^1].bufferId == listing.id

    tree.moveRootUp()
    e.run(HandlerResult(kind: hrHandled))
    check win.buffer != listing
    check $win.buffer.fullPath.get == tree.rootPath
    check win.shownBufferId == win.buffer.id
    check not win.jumps.list.anyIt(it.bufferId == listing.id)

  test "the log keeps its marks when read again":
    let e = createTestEditor()
    e.run(HandlerResult(kind: hrEnterLogViewer))
    let win = e.activeWindow
    let listing = win.buffer
    listing.namedMarks['a'] = at(0)
    e.run(HandlerResult(kind: hrLogViewerRefresh))
    check win.buffer == listing
    check listing.namedMarks['a'] == at(0)
