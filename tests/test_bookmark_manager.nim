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

## Tests for bookmark_manager.nim

import std/[unittest, options, strutils]
import pkg/results

import ../src/moepkg/bookmark_manager {.all.}
import ../src/moepkg/buffer {.all.}

proc createTestBuffers(): seq[TextBuffer] =
  ## Create test buffers with bookmarks for testing
  var buf1 = newTextBuffer("line 0\nline 1\nline 2\nline 3\nline 4")
  buf1.takeName("/path/file1.nim")
  buf1.toggleBookmark(1)
  buf1.toggleBookmark(3)

  var buf2 = newTextBuffer("alpha\nbeta\ngamma")
  buf2.takeName("/path/file2.nim")
  buf2.toggleBookmark(0)

  var buf3 = newTextBuffer("no bookmarks here")
  buf3.takeName("/path/file3.nim")

  @[buf1, buf2, buf3]

proc text(b: TextBuffer): seq[string] =
  for line in b.lines:
    result.add line

suite "BookmarkManagerState - Constructor":
  test "newBookmarkManagerState creates empty state":
    let state = newBookmarkManagerState()

    check state.items.len == 0

suite "BookmarkManagerState - updateEntries":
  test "Update entries from buffers with bookmarks":
    let state = newBookmarkManagerState()
    let buffers = createTestBuffers()

    state.updateEntries(buffers)

    # buf1 has 2 bookmarks (lines 1, 3), buf2 has 1 (line 0), buf3 has 0
    check state.items.len == 3

    check state.items[0].bufferId == buffers[0].id
    check state.items[0].filePath == "/path/file1.nim"
    check state.items[0].line == 1
    check state.items[0].text == "line 1"

    check state.items[1].bufferId == buffers[0].id
    check state.items[1].filePath == "/path/file1.nim"
    check state.items[1].line == 3
    check state.items[1].text == "line 3"

    check state.items[2].bufferId == buffers[1].id
    check state.items[2].filePath == "/path/file2.nim"
    check state.items[2].line == 0
    check state.items[2].text == "alpha"

  test "Update entries from buffers with no bookmarks":
    let state = newBookmarkManagerState()
    let buf = newTextBuffer("hello")
    let buffers = @[buf]

    state.updateEntries(buffers)

    check state.items.len == 0

  test "Update entries with buffer without filePath shows No Name":
    let state = newBookmarkManagerState()
    var buf = newTextBuffer("line 0\nline 1")
    buf.toggleBookmark(0)
    let buffers = @[buf]

    state.updateEntries(buffers)

    check state.items.len == 1
    check state.items[0].filePath == "No Name"

  test "Text preview is truncated to 50 chars":
    let state = newBookmarkManagerState()
    let longLine = "a".repeat(60)
    var buf = newTextBuffer(longLine)
    buf.toggleBookmark(0)

    state.updateEntries(@[buf])

    check state.items.len == 1
    check state.items[0].text.len < 60
    check state.items[0].text.endsWith("...")

  test "Bookmark on line beyond buffer length gives empty text":
    let state = newBookmarkManagerState()
    var buf = newTextBuffer("short")
    # Manually add an out-of-range bookmark
    buf.bookmarks.add(999)

    state.updateEntries(@[buf])

    check state.items.len == 1
    check state.items[0].text == ""

  test "Update entries from empty buffer list":
    let state = newBookmarkManagerState()

    state.updateEntries(@[])

    check state.items.len == 0

suite "BookmarkEntry - formatLine":
  test "Format entry with file path and line":
    let entry = BookmarkEntry(
      bufferId: BufferId(1), filePath: "/path/file.nim", line: 41, text: "proc hello"
    )

    let formatted = formatLine(entry)

    check formatted == "/path/file.nim:42  proc hello"

  test "Format entry with No Name":
    let entry = BookmarkEntry(
      bufferId: BufferId(1), filePath: "No Name", line: 0, text: "first line"
    )

    let formatted = formatLine(entry)

    check formatted == "No Name:1  first line"

  test "Format entry with empty text":
    let entry =
      BookmarkEntry(bufferId: BufferId(1), filePath: "/file.nim", line: 5, text: "")

    let formatted = formatLine(entry)

    check formatted == "/file.nim:6  "

suite "BookmarkManagerState - createBookmarkManagerTextBuffer":
  test "Create text buffer with entries":
    let state = newBookmarkManagerState()
    let buffers = createTestBuffers()
    state.updateEntries(buffers)

    let buf = state.createBookmarkManagerTextBuffer()

    check buf.readOnly == true
    check buf.len == 3

  test "Create text buffer content matches formatLine":
    let state = newBookmarkManagerState()
    var buf = newTextBuffer("hello\nworld")
    buf.takeName("test.nim")
    buf.toggleBookmark(0)
    buf.toggleBookmark(1)
    state.updateEntries(@[buf])

    let textBuf = state.createBookmarkManagerTextBuffer()

    check textBuf.len == 2
    check textBuf.getLine(0) == formatLine(state.items[0])
    check textBuf.getLine(1) == formatLine(state.items[1])

  test "Create text buffer with no entries":
    let state = newBookmarkManagerState()

    let buf = state.createBookmarkManagerTextBuffer()

    check buf.readOnly == true
    check buf.text == @["No bookmarks"]
    check state.entryAt(0).isNone

  test "A line break in a path takes no second row":
    let state = newBookmarkManagerState()
    let buf = newTextBuffer("hello\nworld")
    buf.takeName("/dir/two\nrows.nim")
    buf.toggleBookmark(0)
    buf.toggleBookmark(1)
    state.updateEntries(@[buf])

    check state.createBookmarkManagerTextBuffer().text ==
      @["/dir/two rows.nim:1  hello", "/dir/two rows.nim:2  world"]

suite "BookmarkManagerState - entries":
  test "Multiple buffers with bookmarks across all":
    let state = newBookmarkManagerState()
    var buf1 = newTextBuffer("a\nb\nc")
    buf1.takeName("buf1.nim")
    buf1.toggleBookmark(0)
    buf1.toggleBookmark(2)

    var buf2 = newTextBuffer("x\ny\nz")
    buf2.takeName("buf2.nim")
    buf2.toggleBookmark(1)

    state.updateEntries(@[buf1, buf2])

    check state.items.len == 3
    check state.items[0].bufferId == buf1.id
    check state.items[0].line == 0
    check state.items[1].bufferId == buf1.id
    check state.items[1].line == 2
    check state.items[2].bufferId == buf2.id
    check state.items[2].line == 1

  test "a bookmark keeps its id while edits move its line":
    let state = newBookmarkManagerState()
    let buf = newTextBuffer("a\nb\nc\nd\ne\nf\ng")
    buf.toggleBookmark(4)
    buf.toggleBookmark(6)
    state.updateEntries(@[buf])
    let ids = state.ids

    check buf.insertText(BufferPosition(line: 0, column: 0), "\n").isOk
    state.updateEntries(@[buf])
    check state.items.len == 2
    check state.items[0].line == 5
    check state.ids == ids

    buf.toggleBookmark(5)
    state.updateEntries(@[buf])
    check state.ids == ids[1 ..^ 1]
    check state.entryAt(0).get.line == 7
    check state.entryAt(1).isNone
