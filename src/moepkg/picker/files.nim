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

## The files source: the files under the working directory, listed by shirabe
## on its own threads as rg would list them, ignore files honored and hidden
## files passed over.
##
## `advancePickerItems` takes what came and matches it: in a frame for its
## budget, and to the end before a key that reads a list not drawn for the
## query (`picker_handler.syncPicker`). The walk lists them in no set order,
## so the files that match alike go by their paths (`keyOrder`), and a key of
## a running register waits for all of them (`waitForFiles`): a replay opens
## the same file however fast they came. A listing cut at the limit holds
## whichever files came first.

import std/[monotimes, options, os, osproc, times]

import pkg/shirabe

import ../types/editor_types
import ../[types, unicode_utils, logger]
import session

const
  MaxPickerItems* = 100_000 ## Files listed at most: the listing is cut there.
  TakeBatch = 256 ## Paths taken between looks at the clock.
  SettleTime = initDuration(milliseconds = 20)
    ## How long the jobs still at work when the listing ended are waited for,
    ## a look each frame, so their messages are read too. One stuck on a dead
    ## mount is left.
  WaitNoticeDelay = initDuration(milliseconds = 300)
    ## A wait for the files longer than this says so on the status line.

var filesPool: Option[Pool]
  ## Kept for the life of the process, as shirabe asks; made on first use.

proc pool(): Pool =
  if filesPool.isNone:
    filesPool = some(newPool(countProcessors()))
  filesPool.get

proc fileItem(root, path: string): PickerItem =
  ## `path`, relative to `root`, shown and matched as it is and opened from
  ## `root` wherever the working directory is by then. The list shows the
  ## key, so the item holds it once.
  PickerItem(
    key: path.forDisplay, target: PickerTarget(kind: ptkFile, path: root / path)
  )

proc startFiles*(s: PickerSession, limit = MaxPickerItems) =
  ## Start listing the files under the working directory into `s`, `limit`
  ## at most.
  s.state = pssRunning
  s.keyOrder = true
  s.root =
    try:
      getCurrentDir()
    except OSError as error:
      s.state = pssFailed
      s.message = "Cannot get the working directory: " & error.msg.forDisplay
      return
  s.files = PickerFilesRun(
    run: pool().startFiles(s.root, defaultWalkOptions(), maxFiles = limit), limit: limit
  )

proc outOfTime(deadline: Option[MonoTime]): bool =
  deadline.isSome and getMonoTime() >= deadline.get

proc takeFiles(s: PickerSession, deadline: Option[MonoTime]) =
  ## Add the files listed so far: what `deadline` leaves time for, or with no
  ## deadline what was queued by now. Not until the queue is found empty, as
  ## the walkers may fill it as fast as it is taken.
  if deadline.isNone:
    for path in s.files.run.take(int.high):
      s.items.add fileItem(s.root, path)
    return
  while true:
    let paths = s.files.run.take(TakeBatch)
    if paths.len == 0:
      return
    for path in paths:
      s.items.add fileItem(s.root, path)
    if deadline.outOfTime:
      return

proc finishFiles(s: PickerSession) =
  ## Once the listing ended and all of it is taken, say how it went.
  let
    state = s.files.run.state
    limit = s.files.limit
  if state == rsRunning:
    return
  # A cut or stopped run ends without waiting for its other jobs, which may
  # still add messages. They are looked at without blocking, so a frame or a
  # key does not stall on them.
  let now = getMonoTime()
  if s.files.endedAt.isNone:
    s.files.endedAt = some(now)
  if not s.files.run.settle(0) and now - s.files.endedAt.get < SettleTime:
    return
  let
    warnings = s.files.run.warnings
    diagnostics = s.files.run.diagnostics
  for warning in warnings:
    logWarn("picker", warning)
  for diagnostic in diagnostics:
    logWarn("picker", diagnostic)
  s.files = nil
  # What could not be read or why the listing could not start comes before a
  # problem the walk went on past.
  let said =
    if diagnostics.len > 0:
      diagnostics[0].forDisplay
    elif warnings.len > 0:
      warnings[0].forDisplay
    else:
      ""
  case state
  of rsRunning:
    discard
  of rsStopped:
    s.state = pssCut
    s.note = StoppedNote
  of rsCut:
    s.state = pssCut
    s.note = "Stopped at " & $limit & " files"
  of rsDone:
    if s.items.len == 0 and diagnostics.len > 0:
      # Nothing listed, for a reason: a root that cannot be read, or a run
      # that could not start.
      s.state = pssFailed
      s.message = said
    else:
      s.state = pssDone
      s.note = said
      if s.items.len == 0:
        s.message = "No files"

proc listsFiles*(s: PickerSession): bool =
  ## Whether `s` is the files source's: what shirabe listed under `root`.
  s.root.len > 0

proc listing*(s: PickerSession): bool =
  ## Whether more items may come while the picker is open.
  s.state == pssRunning

proc advancePickerItems*(e: Editor, budget = none(Duration)) =
  ## Bring the open picker up to its source and its query. In a frame
  ## (`budget`) what the source listed is taken for half the budget, then
  ## matched for the rest. Before a key that reads a list not drawn for the
  ## query (no budget) all that came is taken and matched.
  let s = e.state.picker
  if s.isNil:
    return
  let started = getMonoTime()
  if not s.files.isNil:
    let half =
      if budget.isSome:
        some(started + budget.get div 2)
      else:
        none(MonoTime)
    s.takeFiles(half)
    s.finishFiles()
  let rest =
    if budget.isSome:
      some(max(budget.get - (getMonoTime() - started), DurationZero))
    else:
      none(Duration)
  s.advancePicker(e.state.input.line.text, e.config.picker.fuzzy, rest)

proc waitForFiles*(e: Editor): bool =
  ## Take the files of the open picker until the listing ends, the screen
  ## drawn and Ctrl-C read meanwhile, as a `BufWritePre` command is waited
  ## for. False when Ctrl-C stopped the wait.
  let s = e.state.picker
  if s.isNil or s.files.isNil:
    return true
  let
    started = getMonoTime()
    wasWaiting = e.waitingInPlace
  var shown = false
  e.waitingInPlace = true
  defer:
    e.waitingInPlace = wasWaiting
    e.state.ui.waitNotice = ""
    if not e.blockingWait.finish.isNil:
      e.blockingWait.finish()
  while true:
    s.takeFiles(none(MonoTime))
    s.finishFiles()
    if s.files.isNil:
      return true
    let wait = e.blockingWait
    if not shown and not wait.render.isNil and getMonoTime() - started >= WaitNoticeDelay:
      e.state.ui.waitNotice = "Listing files (Ctrl-C to stop)"
      shown = wait.render()
    if not wait.interrupted.isNil and wait.interrupted():
      return false
    sleep(1)
