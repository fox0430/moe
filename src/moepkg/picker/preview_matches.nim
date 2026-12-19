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

## Finding the matches a picker's preview shows, on a thread of its own: a
## regex search cannot be stopped on its way, and takes as long as the line is
## long, so no frame may wait for one. The main thread asks for a screen's
## matches and takes them once they are found.
##
## One search of a screen is under way at a time: asking for another stops it.
## A stopped one ends with the match it is looking for, and what it reads is
## held until a frame after that. The one thread is made as the first is asked
## for and never joined; with none to be had, nothing is searched.

import std/[atomics, monotimes, options, times]

import ../[chunk_pool, message_log, primitives, unicode_utils]
import ../buffer/core
import picker_run

const MatchTimeLimit* = initDuration(seconds = 2)
  ## How long one screen is searched, as Vim's 'redrawtime': the matches found
  ## by then are all it shows.

type
  PreviewMatchRow* = object ## What a row of the preview shows of its line.
    line*: SharedLine
    column*: int ## Of the character at `first`
    first*, last*: int ## The bytes shown, `last` not among them

  MatchJob = object # Read by the thread; the lines stay where they are, held in `rows`.
    spec: PickerSearchSpec
    timeLimit: Duration
    rows: seq[PreviewMatchRow]
    texts: seq[ptr string]
    hitRow, hitByte: int
    stopped: Atomic[bool]
    # Written by the thread, and read once `run` ended.
    found: seq[seq[ColumnRange]]
    # The main thread's.
    ticket: int
    run: ChunksRun

let left = create(seq[ptr MatchJob])
  ## Stopped jobs the thread may still be at. Never freed: the thread may
  ## run as the process ends.

var
  pool = newChunkPool(1)
  current: ptr MatchJob
  lastTicket = 0
  toldNoThread = false

proc findRow(
    finder: var PickerMatchFinder, j: ptr MatchJob, i: int, over: StopCheck
) {.raises: [].} =
  ## The columns of the matches in row `i`.
  # Not `j.rows[i].line`: the thread may touch no reference's count.
  let first = j.rows[i].first
  var (byte, column) = (first, j.rows[i].column)
  template columnAt(to: int): int =
    column += j.texts[i][].charLen(byte, to)
    byte = to
    column

  let hit = if i == j.hitRow: j.hitByte else: -1
  for span in finder.spansIn(j.texts[i][], first, j.rows[i].last, over, hit):
    let start = columnAt(span.a)
    j.found[i].add ColumnRange(startCol: start, endCol: columnAt(span.b + 1))

proc findAll(j: ptr MatchJob, first, last: int) {.nimcall, gcsafe, raises: [].} =
  ## Search the rows, the hit's first for the time there is.
  let
    deadline = getMonoTime() + j.timeLimit
    over = proc(): bool {.gcsafe, raises: [].} =
      j.stopped.load(moRelaxed) or getMonoTime() >= deadline
  var made = newMatchFinder(j.spec)
  if made.isNone:
    return
  template finder(): untyped =
    made.get

  if j.hitRow in 0 ..< j.texts.len:
    finder.findRow(j, j.hitRow, over)
  for i in 0 ..< j.texts.len:
    if over():
      return
    if i != j.hitRow:
      finder.findRow(j, i, over)

proc free(j: ptr MatchJob) =
  `=destroy`(j[])
  dealloc(j)

proc freeEndedMatches*() =
  ## Let go of what the stopped searches read, once they ended. For each frame,
  ## with a picker or not: one may end after its picker closed. Never waits.
  for i in countdown(left[].high, 0):
    if left[][i].run.state != csRunning:
      left[][i].free()
      left[].del(i)

proc dropPreviewMatches*() =
  ## Stop the search under way, if any: nothing waits for it. Returns at once.
  if current != nil:
    current.stopped.store(true)
    current.run.stop()
    left[].add current
    current = nil
  freeEndedMatches()

proc stoppedMatchesAtWork*(): bool =
  ## Whether a stopped search still has the thread, so one asked for waits.
  freeEndedMatches()
  left[].len > 0

proc askPreviewMatches*(
    spec: PickerSearchSpec,
    rows: sink seq[PreviewMatchRow],
    hitRow = -1,
    hitByte = -1,
    timeLimit = MatchTimeLimit,
): int =
  ## Start finding the matches of the search `spec` in `rows`, in place of the
  ## search under way: first in `hitRow`, whose listed match starts at
  ## `hitByte` of its line. Returns the ticket to take them by, 0 with no
  ## thread to find them on.
  dropPreviewMatches()
  let j = create(MatchJob)
  j.spec = spec
  j.timeLimit = timeLimit
  j.rows = rows
  for i in 0 ..< j.rows.len:
    j.texts.add j.rows[i].line.text.unsafeAddr
  j.hitRow = hitRow
  j.hitByte = hitByte
  j.found.setLen(j.rows.len)
  j.run = pool.startChunks(1, 1, findAll, j)
  if not j.run.hasWorkers:
    # Not run here instead: the frame would wait for it.
    j.run.stop()
    j.free()
    if not toldNoThread:
      toldNoThread = true
      addMessageLog("Picker preview matching: no thread to search on")
    return 0
  inc lastTicket
  j.ticket = lastTicket
  current = j
  j.ticket

proc previewMatchesAsked*(ticket: int): bool =
  ## Whether the search `ticket` is for is under way or still to be taken.
  current != nil and current.ticket == ticket

proc takePreviewMatches*(ticket: int): Option[seq[seq[ColumnRange]]] =
  ## The matches in each row asked for as `ticket`, in order and apart, once
  ## they are found. Never waits.
  if ticket.previewMatchesAsked and current.run.state != csRunning:
    if current.run.state == csFailed:
      # Logged only: the preview goes on without the matches not found.
      try:
        current.run.wait()
      except ChunkDefect as error:
        addMessageLog("Picker preview matching failed: " & error.msg)
    result = some(move current.found)
    current.free()
    current = nil
