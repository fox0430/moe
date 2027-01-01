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

## Whether a frame needs drawing: what was requested (`RedrawState`) and what
## the editor shows that changed since the frame last drawn (`FrameKey`).
## Input, resizes and resumes are the frontend's to tell.

import std/[options, hashes]

import types/editor_types, buffer, editor_display, lsp_service, hit_enter
import picker/[preview, session]

proc windowKey(window: EditorWindow): WindowFrameKey =
  let b = window.buffer
  result.mode = window.mode.ord
  result.view = window.modeState.kind.ord
  result.cursor = (window.cursor.line, window.cursor.column)
  if window.viewport != nil:
    result.top =
      (window.viewport.topLine, window.viewport.topWrapOffset, window.viewport.leftCell)
    result.rect = (
      window.viewport.x, window.viewport.y, window.viewport.width,
      window.viewport.height,
    )
  if b != nil:
    result.bufferId = b.id.int
    result.contentVersion = b.contentVersion
    result.decorationVersion = b.decorationVersion
    result.folds = b.foldState.drawnKey
    result.modified = b.isModified

proc frameKey*(e: Editor): FrameKey =
  ## The key of a frame drawn now.
  for window in e.windowManager.windows:
    result.windows.add window.windowKey
  result.activeWindow = e.windowManager.activeWindowIndex
  result.tabPages = (e.tabPageIndex, e.tabPages.len)

  var modified: Hash = 0
  for b in e.buffers:
    if b.isModified:
      modified = modified !& hash(b.id.int)
  result.buffers = (e.buffers.len, int(!$modified))

  let s = e.state
  result.mode = (s.mode.ord, if s.overlay.isSome: s.overlay.get.ord else: -1)
  result.messages =
    (e.currentStatusMessage, s.input.line.text, s.ui.waitNotice, s.ui.lspProgressText)
  result.tempMessages = s.ui.tempMessages
  result.tempMessagesTop = s.ui.tempMessagesTop
  result.tempMessagePrompt = s.ui.tempMessagePrompt()
  result.commandLineCursor = s.input.line.cursor
  if s.searchCount.isSome:
    let c = s.searchCount.get
    result.searchCount = (c.current, c.total, c.complete, true)
  result.gitRevision = s.git.revision
  if e.lsp != nil and e.lsp.service != nil:
    result.lspActivity = e.lsp.service.activity
  result.yankLit = s.yankHighlight.isSome
  if s.notificationPopup != nil:
    result.notifications = s.notificationPopup.generation
  result.screenCursor = (s.screenCursor.x, s.screenCursor.y, s.cursorVisible)
  if s.isPickerOverlay and s.picker != nil:
    let p = s.picker
    let status = p.listStatus
    result.picker = (
      true, p.items.len, p.matches.gen, p.matches.covered, p.rowCount, status.state.ord,
      status.note, p.matchedAll,
    )
    let previewed = s.previewedBuffer
    if previewed.isSome:
      for b in e.buffers:
        if b.id == previewed.get:
          result.pickerPreview = (b.id.int, b.contentVersion, b.decorationVersion)
          break

proc changedParts*(a, b: FrameKey): set[FrameKeyPart] =
  ## The parts in which `a` and `b` differ.
  if a.windows != b.windows or a.activeWindow != b.activeWindow or
      a.tabPages != b.tabPages:
    result.incl fkWindows
  if a.buffers != b.buffers:
    result.incl fkBuffers
  if a.mode != b.mode:
    result.incl fkMode
  if a.messages != b.messages or a.tempMessages != b.tempMessages or
      a.tempMessagesTop != b.tempMessagesTop or
      a.tempMessagePrompt != b.tempMessagePrompt or
      a.commandLineCursor != b.commandLineCursor:
    result.incl fkMessages
  if a.searchCount != b.searchCount:
    result.incl fkSearchCount
  if a.gitRevision != b.gitRevision:
    result.incl fkGit
  if a.lspActivity != b.lspActivity:
    result.incl fkLsp
  if a.notifications != b.notifications:
    result.incl fkNotifications
  if a.yankLit != b.yankLit:
    result.incl fkYankHighlight
  if a.screenCursor != b.screenCursor:
    result.incl fkScreenCursor
  if a.picker != b.picker or a.pickerPreview != b.pickerPreview:
    result.incl fkPicker

proc requestRedraw*(e: Editor, reason: RedrawReason) =
  ## Ask for the next frame to be drawn, for a change `FrameKey` cannot see.
  e.state.redraw.request(reason)

proc redrawCause*(
    e: Editor
): tuple[reasons: set[RedrawReason], parts: set[FrameKeyPart]] =
  ## Why the editor wants the next frame drawn; both empty when it does not.
  (e.state.redraw.reasons, changedParts(e.frameKey, e.state.redraw.drawn))

proc wantsRedraw*(e: Editor): bool =
  ## Whether the editor wants the next frame drawn. Call it after the frame's
  ## work (`stepFrame`), so what it advanced shows.
  e.state.redraw.requested or e.frameKey != e.state.redraw.drawn

proc noteDrawn*(e: Editor) =
  ## Record a frame as drawn: what it showed, and that the requests are met.
  ## Call it once the frame is drawn, as the draw may move the screen cursor.
  e.state.redraw.drawn = e.frameKey
  if e.state.yankHighlight.isSome:
    e.state.yankHighlight.get.drawn = true
  e.state.redraw.reasons = {}
