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

## The redraw check (`-d:moeRedrawCheck`): every frame is still drawn, and each
## is compared with the one before to log the frames the editor would have
## left undrawn though the screen changed, and the frames it asked for that
## changed nothing. Run with `--debug` to read the log.

import std/[monotimes, times, tables, strutils]

import celina_backend as celina

import types/redraw_types, logger

type
  DrawnCursor = tuple[x, y: int, visible: bool, style: CursorStyle]

  RedrawCheck* = ref object
    frame: int
    framed: bool ## A frame handler ran since the last draw
    wouldDraw: bool ## The frontend would have drawn the frame
    cause: tuple[reasons: set[RedrawReason], parts: set[FrameKeyPart]]
    input: bool ## Input came since the last frame
    forced: bool ## Drawn now by a handler that waits, whatever was asked
    hasLast: bool
    last: Buffer
    lastCursor: DrawnCursor
    unchanged: CountTable[string] ## Frames asked for that drew the same, by why
    unexplained: int ## Frames the frontend wanted for no request or input
    lastReport: MonoTime

const ReportInterval = initDuration(seconds = 10)

proc newRedrawCheck*(): RedrawCheck =
  RedrawCheck(lastReport: getMonoTime())

proc noteInput*(c: RedrawCheck) =
  c.input = true

proc noteFrame*(
    c: RedrawCheck,
    wouldDraw: bool,
    cause: tuple[reasons: set[RedrawReason], parts: set[FrameKeyPart]],
) =
  ## Record what the frame handler decided, once it asked for the frame.
  inc c.frame
  c.framed = true
  c.wouldDraw = wouldDraw
  c.cause = cause

template forcing*(c: RedrawCheck, body: untyped) =
  ## Run `body`, which draws whatever was asked.
  c.forced = true
  try:
    body
  finally:
    c.forced = false

proc firstDifference(a, b: Buffer): tuple[x, y: int] =
  for y in 0 ..< a.area.height:
    for x in 0 ..< a.area.width:
      if a[x, y] != b[x, y]:
        return (x, y)
  (-1, -1)

proc rowText(b: Buffer, y: int): string =
  for x in 0 ..< b.area.width:
    result.add b[x, y].symbol
  result.strip(leading = false)

proc causeText(c: RedrawCheck): string =
  var parts: seq[string]
  for r in c.cause.reasons:
    parts.add $r
  for p in c.cause.parts:
    parts.add $p
  parts.join(",")

proc report(c: RedrawCheck) =
  let now = getMonoTime()
  if now - c.lastReport < ReportInterval:
    return
  c.lastReport = now
  if c.unchanged.len == 0 and c.unexplained == 0:
    return
  var counts: seq[string]
  for why, n in c.unchanged:
    counts.add why & "=" & $n
  logInfo(
    "redraw",
    "asked for, drew the same: " & counts.join(" ") & "; wanted for nothing: " &
      $c.unexplained,
  )
  c.unchanged.clear()
  c.unexplained = 0

proc checkDrawn*(c: RedrawCheck, buffer: Buffer, cursor: DrawnCursor) =
  ## Compare the frame drawn with the one before it.
  defer:
    c.last = buffer
    c.lastCursor = cursor
    c.hasLast = true
    c.framed = false
    # A draw forced inside a key's handling leaves the key to its frame.
    if not c.forced:
      c.input = false
    c.report()
  if not c.hasLast or c.forced or not c.framed or buffer.area != c.last.area:
    return
  let
    at = firstDifference(buffer, c.last)
    same = at.x < 0 and cursor == c.lastCursor
  if not c.wouldDraw:
    if not same:
      if at.x >= 0:
        logWarn(
          "redraw",
          "frame " & $c.frame & " changed undrawn at " & $at & ": " &
            buffer.rowText(at.y).escape,
        )
      else:
        logWarn(
          "redraw",
          "frame " & $c.frame & " moved the cursor undrawn: " & $c.lastCursor & " -> " &
            $cursor,
        )
    return
  if not same or c.input:
    return
  if c.cause.reasons != {} or c.cause.parts != {}:
    c.unchanged.inc c.causeText
  else:
    inc c.unexplained
