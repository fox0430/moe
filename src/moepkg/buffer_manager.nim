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

## Buffer Manager module
## Provides a UI for viewing and switching between open buffers

import std/[options, strutils]

import buffer/core, unicode_utils, highlight, color
import types/buffer_manager_types

export buffer_manager_types

proc newBufferManagerState*(): BufferManagerState =
  BufferManagerState()

proc toBufferInfo*(buf: TextBuffer, isActive: bool): BufferInfo =
  ## Build a `BufferInfo` from a live buffer; the one field mapping.
  BufferInfo(
    number: buf.id.int,
    filePath: buf.bufferName,
    displayName: buf.displayName,
    isModified: buf.isModified,
    isActive: isActive,
  )

proc initBufferManagerEntries*(bufferInfos: seq[BufferInfo]): seq[BufferEntry] =
  ## Create buffer entries from buffer information. Names stay raw; the
  ## display boundary (`createBufferManagerTextBuffer`) sanitizes them.
  result = @[]
  for info in bufferInfos:
    result.add(
      BufferEntry(
        number: info.number,
        name: displayLabel(info.displayName, info.filePath),
        modified: info.isModified,
        active: info.isActive,
      )
    )

  # If no buffers, add a placeholder; BufferId(0) names no live buffer.
  if result.len == 0:
    result.add(BufferEntry(number: 0, name: "No Name", modified: false, active: true))

proc updateEntries*(state: BufferManagerState, bufferInfos: seq[BufferInfo]) =
  ## Update the entries from buffer information.
  state.items = initBufferManagerEntries(bufferInfos)

proc entryAt*(state: BufferManagerState, row: int): Option[BufferEntry] =
  if row in 0 ..< state.items.len:
    some(state.items[row])
  else:
    none(BufferEntry)

proc rowOf*(state: BufferManagerState, entry: Option[BufferEntry], row: int): int =
  ## The row `entry`'s buffer is on now; if that is gone, `row` or the last one.
  if entry.isSome:
    for i, item in state.items:
      if item.number == entry.get.number:
        return i
  clamp(row, 0, max(0, state.items.high))

proc activeRow*(state: BufferManagerState): int =
  ## The current buffer's row, or the first.
  for i, entry in state.items:
    if entry.active:
      return i

proc createBufferManagerTextBuffer*(state: BufferManagerState): TextBuffer =
  ## Create a TextBuffer from buffer manager entries for rendering via the
  ## normal view path. Each row holds only the entry's name, sanitized, so a
  ## search matches names; the rest is the entry's `mark`, drawn left of it.
  var lines: seq[string]
  for entry in state.items:
    lines.add sanitizeForDisplay(entry.name)

  result = newListingBuffer(lines.join("\n"))
  for entry in state.items:
    result.rowKeys.add $entry.number
  result.isUtilityBuffer = true
  result.highlightNeedsUpdate = false

  # Modified wins over active: unsaved changes matter more.
  var segments: seq[ColorSegment] = @[]
  for row, entry in state.items:
    let color =
      if entry.modified:
        EditorColorPairIndex.bufferManagerModified
      elif entry.active:
        EditorColorPairIndex.bufferManagerActive
      else:
        EditorColorPairIndex.default
    segments.add(
      ColorSegment(
        firstRow: row,
        firstColumn: 0,
        lastRow: row,
        lastColumn: max(0, result[row].charLen - 1),
        color: color,
      )
    )
  result.highlight = Highlight(colorSegments: segments)
