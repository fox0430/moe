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
## on its own threads as rg lists them (ignore files honored, hidden files
## passed over, unless `[Picker] showIgnoredFiles` and `showHiddenFiles` say
## so), as many as there are. The walk has no set order, so files that match
## alike go by path (`keyOrder`).

import std/[monotimes, options, os, times]

import pkg/shirabe

import ../types/editor_types
import ../[types, unicode_utils, logger, cpu_count, editor_notify, message_log]
import session

const
  TakeBatch = 256 ## Paths taken between looks at the clock.
  SettleTime = initDuration(milliseconds = 20)
    ## How long, a look each frame, the jobs still at work when the listing
    ## ended are waited for, for their messages. One stuck on a dead mount is
    ## left.
  WaitNoticeDelay = initDuration(milliseconds = 300)
    ## A wait for the files or the list longer than this says so on the status
    ## line.
  MatchWaitSlice = initDuration(milliseconds = 10)
    ## How long a wait for the list waits between looks at Ctrl-C.

var filesPool: Option[Pool]
  ## Kept for the life of the process, as shirabe asks; made on first use.

proc pool(): Pool =
  if filesPool.isNone:
    filesPool = some(newPool(usableProcessors()))
  filesPool.get

proc rootPrefix(root: string): string =
  ## `root` ending in a separator; an empty root stays empty.
  if root.len == 0 or root[^1] in {DirSep, AltSep}:
    root
  else:
    root & DirSep

proc fileItem(prefix, path: string): PickerItem =
  ## `path`, relative to the root `prefix` ends in: shown and matched as it
  ## is, opened by its full path whatever the working directory is by then.
  # `&`, not `/`, which costs more than the rest of the item: shirabe's paths
  # are relative and normal.
  assert not path.isAbsolute and (path.len == 0 or path[0] notin {DirSep, AltSep})
  PickerItem(
    key: path.forDisplay, target: PickerTarget(kind: ptkFile, path: prefix & path)
  )

proc walkOptions(hidden, ignored: bool): WalkOptions =
  ## shirabe's defaults; with `hidden`, hidden entries too, `.git` among
  ## them, as `rg --hidden`; with `ignored`, no ignore file honored, as
  ## `rg --no-ignore`.
  result = defaultWalkOptions()
  if hidden:
    result.hidden = true
  if ignored:
    result.ignoreFiles = {}

proc startFiles*(s: PickerSession, hidden = false, ignored = false) =
  ## Start listing the files under the working directory into `s`, hidden
  ## ones too with `hidden` and ignored ones with `ignored`.
  s.state = pssRunning
  s.keyOrder = true
  s.root =
    try:
      getCurrentDir()
    except OSError as error:
      s.state = pssFailed
      s.message = "Cannot get the working directory: " & error.msg.forDisplay
      return
  # No limit, as telescope's find_files.
  let run = pool().startFiles(s.root, walkOptions(hidden, ignored), maxFiles = 0)
  s.files = PickerFilesRun(run: run)

proc outOfTime(deadline: Option[MonoTime]): bool =
  deadline.isSome and getMonoTime() >= deadline.get

proc takeFiles(s: PickerSession, deadline: Option[MonoTime]) =
  ## Add the files listed so far, until `deadline`. With none, only what is
  ## queued now: the walkers may fill the queue as fast as it is taken.
  let prefix = s.root.rootPrefix
  if deadline.isNone:
    for path in s.files.run.take(int.high):
      s.items.add fileItem(prefix, path)
    return
  while true:
    let paths = s.files.run.take(TakeBatch)
    if paths.len == 0:
      return
    for path in paths:
      s.items.add fileItem(prefix, path)
    if deadline.outOfTime:
      return

proc finishFiles(s: PickerSession) =
  ## Once the listing ended and all of it is taken, say how it went.
  let state = s.files.run.state
  if state == rsRunning:
    return
  # A stopped run ends before its other jobs, which may still add
  # messages: look without blocking, up to `SettleTime`.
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
  # An unreadable root or a failed start comes before what the walk went past.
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
  of rsStopped, rsCut:
    # With no limit, only a stop cuts the listing.
    s.state = pssCut
    s.note = StoppedNote
  of rsDone:
    if s.items.len == 0 and diagnostics.len > 0:
      s.state = pssFailed
      s.message = said
    else:
      s.state = pssDone
      s.note = said
      if s.items.len == 0:
        s.message = "No files"

proc listsFiles*(s: PickerSession): bool =
  ## Whether `s` is the files source's.
  s.root.len > 0

proc listing*(s: PickerSession): bool =
  ## Whether more items may come while the picker is open.
  s.state == pssRunning

proc tellMatchFailures(e: Editor, s: PickerSession) =
  ## Notify the first matching failure; log the later ones.
  for failure in s.takeMatchFailures():
    let message = "Picker matching failed: " & failure
    if s.matchFailureTold:
      addMessageLog(message)
    else:
      s.matchFailureTold = true
      e.notify(message, nlError)

proc advancePickerItems*(e: Editor, budget: Duration) =
  ## Bring the open picker up to its source and its query in a frame: half of
  ## `budget` to take what the source listed, the rest to wait for the list.
  let s = e.state.picker
  if s.isNil:
    return
  let started = getMonoTime()
  if not s.files.isNil:
    s.takeFiles(some(started + budget div 2))
    s.finishFiles()
  let rest = max(budget - (getMonoTime() - started), DurationZero)
  s.advancePicker(e.state.input.line.text, e.config.picker.fuzzy, some(rest))
  e.tellMatchFailures(s)

proc advancePickerInSpareTime*(e: Editor, step: Duration, until: MonoTime) =
  ## Go on bringing the open picker up to its source a `step` at a time, until
  ## `until` or until input waits: a key that comes meanwhile waits a step at
  ## most, as it does for a frame's share. A step that took nothing and left
  ## the list whole ends it, so a source still at work is not waited for.
  if e.inputArrived.isNil:
    return
  while true:
    let s = e.state.picker
    if s.isNil or getMonoTime() + step > until:
      return
    if not s.listing and s.matchedAll:
      return
    if e.inputArrived():
      return
    let before = s.items.len
    e.advancePickerItems(step)
    if s.items.len == before and s.matchedAll:
      return

proc waitInPlace(
    e: Editor, notice: string, done: proc(): bool, quiet = DurationZero
): bool =
  ## Wait until `done`, the screen drawn and Ctrl-C read meanwhile, as a
  ## `BufWritePre` command is waited for: after a while the status line says
  ## `notice`. Ctrl-C is read once the wait took `quiet`. False when Ctrl-C
  ## stopped the wait.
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
  while not done():
    let wait = e.blockingWait
    if not shown and not wait.render.isNil and getMonoTime() - started >= WaitNoticeDelay:
      e.state.ui.waitNotice = notice
      shown = wait.render()
    if not wait.interrupted.isNil and getMonoTime() - started >= quiet and
        wait.interrupted():
      return false
  true

proc waitForMatches*(e: Editor): bool =
  ## Take what the source listed so far and wait for the whole list of the
  ## query over it, before a key that reads a list not drawn for the query.
  ## False when Ctrl-C stopped the wait.
  let s = e.state.picker
  if s.isNil:
    return true
  if not s.files.isNil:
    s.takeFiles(none(MonoTime))
    s.finishFiles()
  let
    query = e.state.input.line.text
    fuzzy = e.config.picker.fuzzy
  # A short wait reads no input: Ctrl-C stops it once the status line says
  # it can.
  result = e.waitInPlace(
    "Matching (Ctrl-C to stop)",
    proc(): bool =
      s.advancePicker(query, fuzzy, some(MatchWaitSlice))
      s.matchedAll,
    quiet = WaitNoticeDelay,
  )
  e.tellMatchFailures(s)

proc waitForFiles*(e: Editor): bool =
  ## Take the files of the open picker until the listing ends, the screen
  ## drawn and Ctrl-C read meanwhile. False when Ctrl-C stopped the wait.
  let s = e.state.picker
  if s.isNil or s.files.isNil:
    return true
  e.waitInPlace(
    "Listing files (Ctrl-C to stop)",
    proc(): bool =
      s.takeFiles(none(MonoTime))
      s.finishFiles()
      if s.files.isNil:
        return true
      sleep(1)
      false,
  )
