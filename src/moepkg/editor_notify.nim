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

## Notification routing: popup or status line depending on config, plus the
## pending buffer notices, reported when a window first shows the buffer.

import std/[options, strutils, sequtils]

import
  types/editor_types, logger, message_log, notification_popup, buffer, setting_issue

proc notifyPopup*(e: Editor, msg: string, level: NotificationLevel = nlInfo) =
  ## Notify via popup, always logged to message log.
  if msg.len == 0:
    return
  e.state.notificationPopup.addNotification(msg, level)
  addMessageLog(msg)

proc notify*(e: Editor, msg: string, level: NotificationLevel = nlInfo) =
  ## Notify via popup or status line based on config. Always logged.
  if e.config.notification.popupNotifications:
    e.notifyPopup(msg, level)
  else:
    e.state.statusMessage = msg

proc showBelowStatus*(e: Editor, msg: string) =
  ## Show `msg` below the status line rather than replace it, leaving the
  ## message log alone.
  let standing = e.state.statusMessage
  e.state.setStatusQuiet(
    if standing.len == 0:
      msg
    else:
      standing & "\n" & msg
  )

proc appendStatus*(e: Editor, msg: string) =
  ## Add `msg` below the status line rather than replace, e.g. a startup
  ## config error.
  if e.state.statusMessage.len == 0:
    e.state.statusMessage = msg
  else:
    # `statusMessage=` would log the standing message a second time.
    addMessageLog(msg)
    e.showBelowStatus(msg)

const MaxNotifiedLines* = 8
  ## Rows one report may spend on screen. The first message is always kept,
  ## however tall it is.

proc droppedLine(count: int): string =
  "... and " & $count & " more (:messages)"

proc boundedReport(
    msgs: openArray[string], rows: proc(s: string): int, maxRows = MaxNotifiedLines
): string =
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
        maxRows - rows(droppedLine(msgs.len - i))
    let cost = rows(msg)
    if shown.len > 0 and used + cost > budget:
      break
    shown.add msg
    used += cost

  if shown.len == msgs.len:
    return shown.join("\n")

  shown.add droppedLine(msgs.len - shown.len)
  shown.join("\n")

proc notifyAll*(
    e: Editor,
    msgs: openArray[string],
    level: NotificationLevel = nlInfo,
    belowStatus = false,
) =
  ## Notify about several things as one multi-line message; separate reports
  ## would overwrite each other. The log keeps them apart. With `belowStatus`
  ## what the status line already shows stays, above them.
  if msgs.len == 0:
    return

  # Logged first and in full, so a line the screen drops is still readable.
  # Both paths below stay quiet to avoid logging the joined form on top.
  for msg in msgs:
    addMessageLog(msg)

  if e.config.notification.popupNotifications:
    let mgr = e.state.notificationPopup
    mgr.addNotification(
      msgs.boundedReport(
        proc(s: string): int =
          mgr.wrappedRowCount(s)
      ),
      level,
    )
  else:
    # A report taller than the status area would lose its head, since the area
    # grows upward and the renderer keeps its last rows. Height 0 means nothing
    # has been rendered yet.
    let screenRows =
      if e.screenSize.height > 0:
        clamp(e.screenSize.height - 1, 1, MaxStatusMessageLines)
      else:
        MaxStatusMessageLines
    let standingRows =
      if belowStatus and e.state.statusMessage.len > 0:
        e.state.statusMessage.count('\n') + 1
      else:
        0
    let report = msgs.boundedReport(
      proc(s: string): int =
        s.count('\n') + 1,
      maxRows = clamp(screenRows - standingRows, 1, MaxNotifiedLines),
    )
    if belowStatus:
      e.showBelowStatus(report)
    else:
      e.state.setStatusQuiet(report)

proc reportConfigIssues*(e: Editor, vr: ValidationResult, lead = ""): bool =
  ## Report what loading the config left unapplied, errors first, as one
  ## report under `lead` when given. False when there was nothing to report.
  let issues =
    vr.toErrorMessages.mapIt("Config error: " & it) &
    vr.toDeprecationMessages.mapIt("Config notice: " & it)
  if issues.len == 0:
    return false
  let msgs = (if lead.len > 0: @[lead] else: @[]) & issues
  e.notifyAll(msgs, if vr.hasErrors: nlError else: nlWarning)
  true

proc render(buf: TextBuffer, notice: BufferNotice): string =
  ## The sentence for a notice, kept apart from where the notice is made.
  let where = buf.bufferName.get("(unnamed)")
  case notice.kind
  of bnContent:
    let isRaw = notice.content in {ucRaw, ucRawBinary}
    let what =
      if not isRaw:
        "binary content (NUL bytes)"
      elif notice.content == ucRawBinary:
        "undecodable bytes and NUL bytes"
      else:
        "undecodable bytes"
    let fate =
      if isRaw: "held raw and saved back unchanged" else: "bytes are preserved on save"
    where & ": " & what & "; " & fate
  of bnSetting:
    where & ": " & notice.issue.toMessage
  of bnReadError:
    where & ": read error: " & notice.error & "; holds only the part read"
  of bnUndoFile:
    where & ": " & notice.problem

proc drainNotices*(e: Editor, bufs: openArray[TextBuffer], belowStatus = false) =
  ## Report and clear the pending notices of `bufs` as one report, so that two
  ## buffers coming into view together do not overwrite each other. Those of an
  ## undofile are reported for every buffer: they tell what went wrong now, not
  ## how to take the text once it is seen. They go below the status line when
  ## alone: what it says may be of another file. `belowStatus` is as for
  ## `notifyAll`.
  var
    msgs: seq[string]
    undoOnly = true
  template report(buf: TextBuffer, notices: seq[BufferNotice]) =
    for notice in notices:
      let msg = buf.render(notice)
      msgs.add msg
      # One of an undofile was logged when it was queued.
      if notice.kind != bnUndoFile:
        logWarn("buffer", msg)
        undoOnly = false

  for buf in bufs:
    report(buf, buf.takeNotices)
  for buf in e.buffers:
    report(buf, buf.takeUndoFileNotices)
  e.notifyAll(msgs, nlWarning, belowStatus or undoOnly)

proc shownWithNotices*(e: Editor): seq[TextBuffer] =
  ## The buffers on screen that have pending notices.
  for w in e.windowManager.windows:
    if w.buffer != nil and w.buffer.pendingNotices.len > 0:
      result.add w.buffer
