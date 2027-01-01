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

## Bookmark Manager module
## Provides a UI for viewing and managing bookmarks across all open buffers

import std/[options, sequtils, strutils]

import buffer/core, unicode_utils
import types/bookmark_manager_types

export bookmark_manager_types

proc newBookmarkManagerState*(): BookmarkManagerState =
  BookmarkManagerState()

proc bookmarkEntries*(buffers: seq[TextBuffer]): seq[BookmarkEntry] =
  ## One entry for each bookmark in `buffers`.
  for buf in buffers:
    let filePath = buf.bufferName.get("No Name")
    for bline in buf.bookmarks:
      let text =
        if bline < buf.len:
          buf.getLine(bline).truncateToCharsWithSuffix(50)
        else:
          ""
      result.add(
        BookmarkEntry(bufferId: buf.id, filePath: filePath, line: bline, text: text)
      )

func rowsOf(entries: seq[BookmarkEntry], id: BufferId): seq[int] =
  for row, entry in entries:
    if entry.bufferId == id:
      result.add row

func keptRows(old, now: seq[BookmarkEntry]): seq[int] =
  ## The row in `old` of each bookmark in `now`, or -1 for a new one. Edits move
  ## the lines, so while a buffer has as many as before they are the same ones.
  ## Else those before the change kept their line, and those after it moved alike.
  result = newSeqWith(now.len, -1)
  var row = 0
  while row < now.len:
    let
      id = now[row].bufferId
      wasRows = old.rowsOf(id)
      nowRows = now.rowsOf(id)
      asMany = wasRows.len == nowRows.len
      both = min(wasRows.len, nowRows.len)
    var head = 0
    while head < both and (asMany or old[wasRows[head]].line == now[nowRows[head]].line):
      result[nowRows[head]] = wasRows[head]
      inc head
    if head < both:
      let moved = now[nowRows[^1]].line - old[wasRows[^1]].line
      for i in 1 .. both - head:
        if now[nowRows[^i]].line - old[wasRows[^i]].line != moved:
          break
        result[nowRows[^i]] = wasRows[^i]
    # The bookmarks of a buffer are listed together.
    row = nowRows[^1] + 1

proc setEntries*(state: BookmarkManagerState, entries: seq[BookmarkEntry]) =
  ## Replace the entries. A bookmark still listed keeps its id.
  let kept = keptRows(state.items, entries)
  var ids = newSeq[int](entries.len)
  for row, was in kept:
    if was in 0 .. state.ids.high:
      ids[row] = state.ids[was]
    else:
      inc state.lastId
      ids[row] = state.lastId
  state.items = entries
  state.ids = ids

proc updateEntries*(state: BookmarkManagerState, buffers: seq[TextBuffer]) =
  ## Update the entries by scanning all buffers for bookmarks.
  state.setEntries(bookmarkEntries(buffers))

proc entryAt*(state: BookmarkManagerState, row: int): Option[BookmarkEntry] =
  if row in 0 ..< state.items.len:
    some(state.items[row])
  else:
    none(BookmarkEntry)

proc formatLine*(entry: BookmarkEntry): string =
  ## Format a bookmark entry for display. The path is sanitized, as a line break
  ## in it would take a second row.
  sanitizeForDisplay(entry.filePath) & ":" & $(entry.line + 1) & "  " & entry.text

proc createBookmarkManagerTextBuffer*(state: BookmarkManagerState): TextBuffer =
  ## Create a TextBuffer from bookmark manager entries for rendering via the
  ## normal view path, a row for each, or one saying there are none.
  if state.items.len == 0:
    result = newListingBuffer("No bookmarks")
    result.rowKeys = @[""] # The row is no bookmark
  else:
    result = newListingBuffer(state.items.map(formatLine).join("\n"))
    result.rowKeys = state.ids.mapIt($it)
