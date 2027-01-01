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

## The Buffer Manager and Bookmark Manager list what the buffers hold, so their
## rows are kept derived from the buffers.

import std/options

import
  types/editor_types,
  types,
  modes,
  editor_window,
  buffer_manager,
  bookmark_manager,
  buffer,
  cursor_util,
  page_scroll
from pending_input import cancelAll

export buffer_manager.BufferInfo

proc getBufferInfos*(e: Editor, activeTabId: BufferId): seq[BufferInfo] =
  ## Extract buffer information from the buffer list for BufferManager.
  ## Active means the given tab, not what an overlay viewer shows.
  for buf in e.buffers:
    result.add(buf.toBufferInfo(buf.id == activeTabId))

proc redrawListing*(e: Editor, win: EditorWindow, fresh: TextBuffer) =
  ## `redrawRows` for a listing shown in Normal mode, with what only Normal mode
  ## keeps by row. A selection follows its rows, and ends unless they are left
  ## together. A search being typed goes back to the row it began on, and a drag
  ## and a command waiting for keys end when rows moved. A smooth scroll goes to
  ## its end first, unless only the colors change.
  template search(): untyped =
    e.state.input.search

  # It knows its top by the line, which the rows move.
  if e.state.windowDisplay.scrollAnimation.window == win and
      not win.buffer.sameRowsAs(fresh):
    e.state.windowDisplay.scrollAnimation.finishPageScroll()

  let
    searching = win == e.activeWindow and e.state.overlay == some(okSearch)
    # The cursor of a search being typed is on a match, not where a selection ends.
    selectionEnd = if searching: search.startPos else: win.cursor
    rows = win.redrawRows(fresh)
  if win.mode.isVisualAllMode:
    let together = rows.keepsTogether(
      min(win.visualAnchor.line, selectionEnd.line),
      max(win.visualAnchor.line, selectionEnd.line),
    )
    win.visualAnchor = win.placeNow(rows, win.visualAnchor)
    if not together:
      # `gv` takes the selection up to its own end.
      let shown = win.cursor
      win.moveCursorKeepingWanted(win.placeNow(rows, selectionEnd))
      win.dropSelection()
      if searching:
        win.cursor = shown
        win.cursor.clampCursorToLastChar(win.buffer.getLineLen(shown.line))
  if not rows.movedAny:
    return
  if e.state.pointerSelection.window == win:
    e.state.pointerSelection.reset()
  if win != e.activeWindow:
    return
  e.state.pendingInput.cancelAll(e.keyRouter.registry)
  if searching:
    search.startPos = win.placeNow(rows, search.startPos)
    if search.startView.isSome:
      rows.followTop(search.startView.get.topLine, search.startView.get.topWrapOffset)

proc showListing(win: EditorWindow, view: TextBuffer, line: int) =
  ## Show `view` with the cursor on `line`, the selected row: the list may have
  ## shrunk under the old cursor.
  discard win.redrawRows(view)
  win.cursor = BufferPosition(line: line, column: 0)

proc syncBufferListings*(e: Editor) =
  ## Bring every listing up to the buffers, however they changed. Rows that still
  ## match keep their view, and the scroll with it. Runs after each result, so
  ## the next key of a mapping sees the new rows, and each frame.
  var rebind = false
  for win in e.allWindows:
    case win.modeState.kind
    of mskBufferManager:
      let state = win.modeState.bufferManager
      let entries = initBufferManagerEntries(e.getBufferInfos(e.tabBuffer(win).id))
      if entries == state.items:
        continue
      state.items = entries
      e.redrawListing(win, state.createBufferManagerTextBuffer())
    of mskBookmarkManager:
      let state = win.modeState.bookmarkManager
      let entries = bookmarkEntries(e.buffers)
      if entries == state.items:
        continue
      state.setEntries(entries)
      win.showListing(
        state.createBookmarkManagerTextBuffer(),
        state.selectedIndex + 1, # below the header
      )
    else:
      continue
    rebind = rebind or win == e.activeWindow
  if rebind:
    e.syncActiveWindow()
