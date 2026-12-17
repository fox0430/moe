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
## passed over, symlinks not followed, unless `[Picker] showIgnoredFiles`,
## `showHiddenFiles` and `followSymlinks` say so), as many as there are. The
## walk has no set order, so files that match alike go by path (`poKey`).

import std/[monotimes, options, os, times]

import ../types/editor_types
import ../[types, unicode_utils, editor_notify, message_log]
import session, listing, grep

const
  TakeBatch = 256 ## Paths taken between looks at the clock.
  WaitNoticeDelay = initDuration(milliseconds = 300)
    ## A wait for the files or the list longer than this says so on the status
    ## line.
  MatchWaitSlice = initDuration(milliseconds = 10)
    ## How long a wait for the list waits between looks at Ctrl-C.

proc fileItem(prefix, path: string): PickerItem =
  ## `path`, relative to the root `prefix` ends in: shown and matched as it
  ## is, opened by its full path whatever the working directory is by then.
  # `&`, not `/`, which costs more than the rest of the item: shirabe's paths
  # are relative and normal.
  assert not path.isAbsolute and (path.len == 0 or path[0] notin {DirSep, AltSep})
  PickerItem(
    key: path.forDisplay, target: PickerTarget(kind: ptkFile, path: prefix & path)
  )

proc startFiles*(s: PickerSession, scope: PickerScope) =
  ## Start listing the files of `scope` under the working directory into `s`.
  s.order = poKey
  if not s.takeRoot(prkFiles):
    return
  let run = startFiles(s.root, scope)
  s.run = run

proc takeFiles(s: PickerSession, deadline: Option[MonoTime]) =
  ## Add the files listed so far, until `deadline`. With none, only what is
  ## queued now: the walkers may fill the queue as fast as it is taken.
  let prefix = s.root.rootPrefix
  if deadline.isNone:
    for path in s.run.takePaths(int.high):
      s.items.add fileItem(prefix, path)
    return
  while true:
    let paths = s.run.takePaths(TakeBatch)
    if paths.len == 0:
      return
    for path in paths:
      s.items.add fileItem(prefix, path)
    if deadline.outOfTime:
      return

proc listing*(s: PickerSession): bool =
  ## Whether more items may come while the picker is open, as last told: also
  ## those of a live search still waiting to start.
  s.listStatus.state == pssRunning

proc advanceListing*(s: PickerSession, prompt: string, deadline: Option[MonoTime]) =
  ## Take what the source listed or found so far, until `deadline`, or with
  ## none what is queued now, and see whether it ended. A live search follows
  ## `prompt` too.
  if not s.live.isNil:
    s.advanceLiveGrep(prompt, deadline)
    return
  if not s.listing:
    return
  case s.run.kind
  of prkFiles:
    s.takeFiles(deadline)
  of prkSearch:
    s.takeHits(deadline)
  s.finishListing()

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
  ## Bring the open picker up to its source and its query in a frame: `budget`
  ## to take what the source listed, the time left, once nothing more is
  ## queued, to wait for the list. While items come, the list is shown as the
  ## matching thread makes it, not waited for. On a lone CPU the matching runs
  ## in a frame only while the list is waited for, so taking stops at half of
  ## `budget`.
  let s = e.state.picker
  if s.isNil:
    return
  let
    started = getMonoTime()
    prompt = e.state.input.line.text
    listing =
      if matchingWaitsForMain():
        budget div 2
      else:
        budget
  s.advanceListing(prompt, some(started + listing))
  let rest = max(budget - (getMonoTime() - started), DurationZero)
  s.advancePicker(s.matchQuery(prompt), e.config.picker.fuzzy, some(rest))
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
  let prompt = e.state.input.line.text
  s.advanceListing(prompt, none(MonoTime))
  let
    query = s.matchQuery(prompt)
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

proc waitForListing*(e: Editor): bool =
  ## Take the files or the hits of the open picker until the listing ends,
  ## the screen drawn and Ctrl-C read meanwhile. A live search searches for
  ## the prompt first, if its items are not for it. False when Ctrl-C stopped
  ## the wait.
  let s = e.state.picker
  if s.isNil:
    return true
  let prompt = e.state.input.line.text
  if not s.live.isNil:
    s.advanceListing(prompt, none(MonoTime))
  if not s.listing:
    return true
  let notice =
    if not s.live.isNil or s.run.kind == prkSearch:
      "Searching (Ctrl-C to stop)"
    else:
      "Listing files (Ctrl-C to stop)"
  e.waitInPlace(
    notice,
    proc(): bool =
      s.advanceListing(prompt, none(MonoTime))
      if not s.listing:
        return true
      sleep(1)
      false,
  )
