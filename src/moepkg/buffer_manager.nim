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

import std/options

import buffer/core, list_viewer, unicode_utils, highlight, color
import types/buffer_manager_types

export buffer_manager_types
export list_viewer

proc newBufferManagerState*(): BufferManagerState =
  BufferManagerState(items: @[], selectedIndex: 0)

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
  ## display boundary (`formatLine`) sanitizes them.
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

proc setEntries*(state: BufferManagerState, entries: seq[BufferEntry]) =
  ## Replace the entries. The selection stays on its buffer; if that is gone, on
  ## its row.
  let selected = state.getSelectedItem
  state.items = entries
  state.keepSelection(
    selected,
    proc(a, b: BufferEntry): bool =
      a.number == b.number,
  )

proc updateEntries*(state: BufferManagerState, bufferInfos: seq[BufferInfo]) =
  ## Update the entries from buffer information.
  state.setEntries(initBufferManagerEntries(bufferInfos))

proc selectActive*(state: BufferManagerState) =
  ## Select the current buffer's entry.
  for i, entry in state.items:
    if entry.active:
      state.selectedIndex = i
      return

proc formatLine*(entry: BufferEntry): string =
  ## Format a buffer entry for display, with the name sanitized.
  let
    modifiedMark = if entry.modified: "[+] " else: "    "
    activeMark = if entry.active: "* " else: "  "
    numberStr = $entry.number & ": "
  result = activeMark & numberStr & modifiedMark & sanitizeForDisplay(entry.name)

proc createBufferManagerTextBuffer*(state: BufferManagerState): TextBuffer =
  ## Create a TextBuffer from buffer manager entries for rendering via the normal view path
  result = state.toListTextBuffer("-- Buffer Manager --", formatLine)
  result.isUtilityBuffer = true
  result.highlightNeedsUpdate = false

  # Every row gets a segment: a lookup between segments takes the one above.
  # Modified wins over active: unsaved changes matter more.
  var segments: seq[ColorSegment] = @[]
  for row in 0 ..< result.len:
    let color =
      if row == 0 or state.items.len == 0:
        EditorColorPairIndex.default
      else:
        let entry = state.items[row - 1]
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
