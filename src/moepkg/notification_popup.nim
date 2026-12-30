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

## Notification Popup display
##
## This module provides floating popup notifications for editor messages.
## Notifications appear in a configurable screen corner and auto-dismiss
## after a timeout.

import std/[strutils, unicode, monotimes, times]

import celina_backend as celina

import color, popup_render, unicode_utils

import types/notification_popup_types
export notification_popup_types

const
  DefaultMaxVisible* = 3
  DefaultTimeoutMs*: int = 3000
  DefaultMaxWidth* = 60
  MaxQueueSize* = 10
  MaxNotifiedLines* = 8
    ## Rows one report may spend on screen, unless a height is configured for the
    ## popups. The first message is always kept, however tall it is.
  # Frame is either a border (2 cols) or space margins (2 cols) — always 2.
  PopupFrameSize* = 2

func clampedRowsMarker*(log: NotificationLog): string =
  ## Stands in for rows a popup had no room to draw, naming where the whole
  ## report can be read.
  "... (" & $log & ")"

proc notificationInfoStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.notificationPopupInfo)

proc notificationInfoBorderStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.notificationPopupInfoBorder)

proc notificationWarningStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.notificationPopupWarning)

proc notificationWarningBorderStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.notificationPopupWarningBorder)

proc notificationErrorStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.notificationPopupError)

proc notificationErrorBorderStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.notificationPopupErrorBorder)

proc newNotificationPopupManager*(): NotificationPopupManager =
  NotificationPopupManager(
    queue: @[],
    maxVisible: DefaultMaxVisible,
    timeoutMs: DefaultTimeoutMs,
    position: nppBottomRight,
    maxWidth: DefaultMaxWidth,
    reportRows: MaxNotifiedLines,
    showBorder: false,
  )

proc wrapMessage(mgr: NotificationPopupManager, message: string): seq[string] =
  # `maxWidth` bounds the outer popup width, so reserve frame space for content.
  let contentMaxWidth = max(1, mgr.maxWidth - PopupFrameSize)
  for line in message.splitLines():
    result.add(wrapLine(line, contentMaxWidth))

proc droppedLine(count: int, log: NotificationLog): string =
  "... and " & $count & " more (" & $log & ")"

proc boundedReport*(
    msgs: openArray[string], rows: proc(s: string): int, maxRows: int, log = nlgMessages
): string {.effectsOf: rows.} =
  ## As much of `msgs` as fits in `maxRows` rows, with a last line naming what
  ## was left out. `rows` measures a message on its route (status line clips,
  ## popup wraps).
  var
    shown: seq[string]
    used = 0
  for i, msg in msgs:
    # Every message but the last must leave room for the "and N more" line.
    let budget =
      if i == msgs.len - 1:
        maxRows
      else:
        maxRows - rows(droppedLine(msgs.len - i, log))
    let cost = rows(msg)
    if shown.len > 0 and used + cost > budget:
      break
    shown.add msg
    used += cost

  if shown.len == msgs.len:
    return shown.join("\n")

  shown.add droppedLine(msgs.len - shown.len, log)
  shown.join("\n")

proc fittedLines(
    mgr: NotificationPopupManager, messages: seq[string], log: NotificationLog
): seq[string] =
  ## The rows of a popup for `messages`, those of a report bounded in height.
  let report = messages.boundedReport(
    proc(s: string): int =
      mgr.wrapMessage(s).len,
    maxRows = mgr.reportRows,
    log = log,
  )
  mgr.wrapMessage(report)

func gapReserve(mgr: NotificationPopupManager, bottomReserve: int): int =
  ## The rows at the bottom the popups are placed over: `bottomReserve` and a
  ## row of padding for the bottom corners, none for the top ones.
  case mgr.position
  of nppBottomRight, nppBottomLeft:
    bottomReserve + 1
  of nppTopRight, nppTopLeft:
    0

func popupRoom(
    mgr: NotificationPopupManager, termHeight, bottomReserve: int
): tuple[rows: int, showBorder: bool] =
  ## The rows for a popup, its border included, and whether it has one. A
  ## popup taller than that would cover the editor. A top corner ignores the
  ## reserved rows when placing, but not when sizing. On a short screen the
  ## border goes first, since it can be what leaves no room for the message.
  result.rows = termHeight - max(mgr.gapReserve(bottomReserve), bottomReserve)
  result.showBorder = mgr.showBorder and result.rows >= 3

proc fitNotifications*(
    mgr: NotificationPopupManager,
    maxWidth, minWidth, maxRows, termHeight: int,
    bottomReserve = 0,
) =
  ## Set the sizes of the popups, laying the queued messages out again when
  ## they changed. A report keeps to the rows of the screen, so that the count
  ## of the messages it leaves out shows.
  let
    room = mgr.popupRoom(termHeight, bottomReserve)
    reportRows = clamp(
      if maxRows > 0: maxRows else: MaxNotifiedLines,
      1,
      max(1, room.rows - (if room.showBorder: 2 else: 0)),
    )
  mgr.minWidth = minWidth
  mgr.maxRows = maxRows
  if maxWidth != mgr.maxWidth or reportRows != mgr.reportRows:
    mgr.maxWidth = maxWidth
    mgr.reportRows = reportRows
    for item in mgr.queue.mitems:
      item.lines = mgr.fittedLines(item.messages, item.log)

proc addReport*(
    mgr: NotificationPopupManager,
    messages: openArray[string],
    level: NotificationLevel = nlInfo,
    log = nlgMessages,
) =
  ## Show `messages` in one popup, with a count of those it has no rows for.
  ## The caller adds them to `log`, which a shortened popup refers to.
  if messages.len == 0:
    return

  mgr.queue.add(
    NotificationItem(
      messages: @messages,
      level: level,
      log: log,
      createdAt: getMonoTime(),
      lines: mgr.fittedLines(@messages, log),
    )
  )
  inc mgr.generation

  # Cap queue size
  while mgr.queue.len > MaxQueueSize:
    mgr.queue.delete(0)

proc addNotification*(
    mgr: NotificationPopupManager,
    message: string,
    level: NotificationLevel = nlInfo,
    log = nlgMessages,
) =
  if message.len > 0:
    mgr.addReport([message], level, log)

proc tick*(mgr: NotificationPopupManager) =
  let now = getMonoTime()
  let timeout = initDuration(milliseconds = mgr.timeoutMs)
  var i = 0
  while i < mgr.queue.len:
    if now - mgr.queue[i].createdAt >= timeout:
      mgr.queue.delete(i)
      inc mgr.generation
    else:
      inc i

proc hasActiveNotifications*(mgr: NotificationPopupManager): bool =
  mgr.queue.len > 0

proc getContentStyle*(level: NotificationLevel): Style =
  case level
  of nlInfo:
    notificationInfoStyle()
  of nlWarning:
    notificationWarningStyle()
  of nlError:
    notificationErrorStyle()

proc getBorderStyle*(level: NotificationLevel): Style =
  case level
  of nlInfo:
    notificationInfoBorderStyle()
  of nlWarning:
    notificationWarningBorderStyle()
  of nlError:
    notificationErrorBorderStyle()

proc clampedRow(item: NotificationItem, shownLines, width: int): string =
  ## The last row of a popup that leaves rows out, in `width` columns: the
  ## marker, after the start of the message when there is no other row.
  const MinMessageWidth = 8 ## Less of the message tells nothing
  let marker = item.log.clampedRowsMarker
  if shownLines == 1:
    let suffix = if width >= MinMessageWidth + marker.displayWidth: marker else: "…"
    (item.lines[0] & suffix).truncateToWidthWithSuffix(width, suffix)
  elif marker.displayWidth <= width:
    marker
  else:
    "..."

type NotificationRect* = object
  item*: NotificationItem
  x*, y*, width*, height*: int
  showBorder*: bool
  clampedRow*: string
    ## Drawn as the last row when rows are left out. Settled with the width it
    ## was measured in, wider than the popup may end up.

proc calculateNotificationPositions*(
    mgr: NotificationPopupManager, termWidth, termHeight: int, bottomReserve: int = 0
): seq[NotificationRect] =
  ## Calculate positions for visible notifications.
  ## `bottomReserve` is the number of rows reserved at the bottom
  ## (e.g. status line + command line).
  if mgr.queue.len == 0:
    return @[]

  let visibleCount = min(mgr.queue.len, mgr.maxVisible)
  # Show newest notifications (end of queue)
  let startIdx = mgr.queue.len - visibleCount

  result = @[]
  var stackOffset = 0

  for i in countdown(mgr.queue.len - 1, startIdx):
    let item = mgr.queue[i]

    let corner =
      case mgr.position
      of nppBottomRight: pcBottomRight
      of nppBottomLeft: pcBottomLeft
      of nppTopRight: pcTopRight
      of nppTopLeft: pcTopLeft
    # The padding gap is folded into the reserve so placeCorner can stay
    # generic.
    let
      effectiveReserve = mgr.gapReserve(bottomReserve)
      (available, showBorder) = mgr.popupRoom(termHeight - stackOffset, bottomReserve)
      borderSize = if showBorder: 2 else: 0

    # A popup with no rows left would be pinned to the screen edge on top of
    # the ones already placed, so it is left to the message log. Later entries
    # are older and stacked further, so none of them fit either.
    if available < 1:
      break

    let
      wantedLines =
        if mgr.maxRows > 0:
          min(item.lines.len, mgr.maxRows)
        else:
          item.lines.len
      popupHeight = min(wantedLines + borderSize, available)
      shownLines = popupHeight - borderSize
      # The last row of a clamped popup goes to the marker, not to content.
      isClamped = shownLines < item.lines.len

    # Width comes from the rows drawn, not the ones the item holds: sizing to a
    # line the clamp drops leaves a band of empty background across the editor.
    var maxLineWidth = 0
    for j in 0 ..< (if isClamped: shownLines - 1 else: shownLines):
      maxLineWidth = max(maxLineWidth, item.lines[j].displayWidth)
    var clampedRow = ""
    if isClamped:
      clampedRow = item.clampedRow(shownLines, max(1, mgr.maxWidth - PopupFrameSize))
      maxLineWidth = max(maxLineWidth, clampedRow.displayWidth)

    # When border is off, add left and right space margins.
    let margin = if showBorder: 0 else: 2
    # Clamp outer width so popup never exceeds `maxWidth` on screen.
    let popupWidth =
      min(max(maxLineWidth + borderSize + margin, mgr.minWidth), mgr.maxWidth)

    let rect = placeCorner(
      corner,
      popupWidth,
      popupHeight,
      initScreen(termWidth, termHeight, effectiveReserve),
      stackOffset = stackOffset,
    )

    result.add(
      NotificationRect(
        item: item,
        x: rect.x,
        y: rect.y,
        width: rect.width,
        height: rect.height,
        showBorder: showBorder,
        clampedRow: clampedRow,
      )
    )

    stackOffset += popupHeight + 1 # +1 for gap between popups

proc renderNotificationPopup*(termBuffer: var Buffer, rect: NotificationRect) =
  let item = rect.item
  let pos = rect
  let contentStyle = getContentStyle(item.level)
  let borderStyle = getBorderStyle(item.level)

  let borderOffset = if pos.showBorder: 1 else: 0
  let margin = if pos.showBorder: 0 else: 1
  let contentX = pos.x + borderOffset + margin
  let contentY = pos.y + borderOffset
  let contentWidth = pos.width - borderOffset * 2 - margin * 2

  # Top border
  if pos.showBorder and pos.y >= 0 and pos.y < termBuffer.area.height:
    if pos.x >= 0 and pos.x < termBuffer.area.width:
      termBuffer[pos.x, pos.y] = cell("┌", borderStyle)
    for x in pos.x + 1 ..< min(pos.x + pos.width - 1, termBuffer.area.width):
      if x >= 0:
        termBuffer[x, pos.y] = cell("─", borderStyle)
    if pos.x + pos.width - 1 >= 0 and pos.x + pos.width - 1 < termBuffer.area.width:
      termBuffer[pos.x + pos.width - 1, pos.y] = cell("┐", borderStyle)

  # Content lines. The rect is what fits on screen; the item may hold more.
  let shownLines = max(0, min(item.lines.len, pos.height - borderOffset * 2))
  # A clamp can drop the line saying the report was shortened, so the last row
  # drawn says so itself.
  let ellipsisRow =
    if shownLines < item.lines.len:
      shownLines - 1
    else:
      -1
  for i in 0 ..< shownLines:
    let lineY = contentY + i
    if lineY < 0 or lineY >= termBuffer.area.height:
      continue

    let lineText =
      if i == ellipsisRow:
        rect.clampedRow
      else:
        item.lines[i]

    # Left border or space margin
    if pos.x >= 0 and pos.x < termBuffer.area.width:
      if pos.showBorder:
        termBuffer[pos.x, lineY] = cell("│", borderStyle)
      else:
        termBuffer[pos.x, lineY] = cell(" ", contentStyle)

    # Content
    var x = contentX
    for r in lineText.runes:
      if x >= contentX + contentWidth or x >= termBuffer.area.width:
        break
      if x >= 0:
        x += setRuneCell(termBuffer, x, lineY, r, contentStyle)
      else:
        x += runeWidth(r)

    # Fill remaining space with background
    while x < contentX + contentWidth and x < termBuffer.area.width:
      if x >= 0:
        termBuffer[x, lineY] = cell(" ", contentStyle)
      inc x

    # Right border / margin
    if pos.x + pos.width - 1 >= 0 and pos.x + pos.width - 1 < termBuffer.area.width:
      if pos.showBorder:
        termBuffer[pos.x + pos.width - 1, lineY] = cell("│", borderStyle)
      else:
        termBuffer[pos.x + pos.width - 1, lineY] = cell(" ", contentStyle)

  # Bottom border
  if pos.showBorder:
    let bottomY = contentY + shownLines
    if bottomY >= 0 and bottomY < termBuffer.area.height:
      if pos.x >= 0 and pos.x < termBuffer.area.width:
        termBuffer[pos.x, bottomY] = cell("└", borderStyle)
      for x in pos.x + 1 ..< min(pos.x + pos.width - 1, termBuffer.area.width):
        if x >= 0:
          termBuffer[x, bottomY] = cell("─", borderStyle)
      if pos.x + pos.width - 1 >= 0 and pos.x + pos.width - 1 < termBuffer.area.width:
        termBuffer[pos.x + pos.width - 1, bottomY] = cell("┘", borderStyle)
