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

## The grep sources: the lines of the files under the working directory that
## hold a string (`grep_string`) or match the regex typed at the prompt
## (`live_grep`), all of them, as telescope's lists them, searched by
## `picker_run` on shirabe's threads. The hits come in no set order between
## files, so they go by file and line (`poLocation`).

import std/[monotimes, options, times]

import ../[types, unicode_utils]
import listing, session

const
  TakeBatch = 256 ## Lines taken between looks at the clock.
  DroppedRest = initDuration(milliseconds = 500)
    ## How long the prompt rests before a live search starts while dropped ones
    ## are still at work: longer than between the keys of usual typing, as over
    ## a dead mount each search started keeps a thread.

proc locationKey(shown: string, hit: PickerSearchLine, key: var string): Slice[int] =
  ## Make `key` the key of the hit `hit` in the file whose relative path made
  ## fit to display is `shown`, made once for all of the file's hits:
  ## `path:line:column:text`, the column 1-based in bytes and the text without
  ## its leading blanks, as rg's `--trim`. A cut text shows `…` where it was
  ## cut: at its start for a part around a match far into the line, else at
  ## its end. Returns the bytes of `key` that show the match to light, without
  ## what the trim or the cut took of it.
  let
    text = hit.text
    trimmed = text.leadingBlanks
    first = clamp(hit.column - hit.textStart, trimmed, text.len)
    last = clamp(hit.matchEnd - hit.textStart, first, text.len)
  key.setLen 0
  key.add shown
  key.add ':'
  key.addInt hit.line
  key.add ':'
  key.addInt hit.column + 1
  key.add ':'
  if hit.textStart > 0:
    key.add "…"
  if text.toOpenArray(trimmed, text.high).displaysAsIs:
    let at = key.len
    key.setLen at + text.len - trimmed
    if text.len > trimmed:
      copyMem(key[at].addr, text[trimmed].unsafeAddr, text.len - trimmed)
    result = at + first - trimmed ..< at + last - trimmed
  else:
    # In parts, as what is replaced may change its length.
    key.add text[trimmed ..< first].forDisplay
    let at = key.len
    key.add text[first ..< last].forDisplay
    result = at ..< key.len
    key.add text[last ..^ 1].forDisplay
  if hit.truncated and hit.textStart == 0:
    key.add "…"

proc seeksMatch(hit: PickerSearchLine): bool =
  ## Whether the match of `hit` is blank, so another in its line is to be lit.
  ## Not in a cut text: `^`, `$` and the like would match at the cut.
  if hit.truncated or hit.textStart > 0:
    return false
  let
    first = min(hit.column, hit.text.len)
    last = clamp(hit.matchEnd, first, hit.text.len)
  hit.text.toOpenArray(first, last - 1).isBlank

proc addRest(key: var string, text: string) =
  ## Add to `key`, the key of a hit in the line `text`, what `lineOf` needs to
  ## make the line again: the blanks trimmed, or the line when the key shows it
  ## with bytes replaced.
  let trimmed = text.leadingBlanks
  if text.toOpenArray(trimmed, text.high).displaysAsIs:
    key.add text[0 ..< trimmed]
  else:
    key.add text

proc lineOf(items: PickerItems, i: int): tuple[line: string, textAt: int] =
  ## The line of the `i`th item, a hit added with its rest, and the byte of its
  ## key that the line's text, trimmed, starts at.
  let
    key = items.key(i)
    target = items[i].target
  result.textAt =
    items.textOf(target.text).forDisplay.len + len(":" & $(target.line + 1)) +
    len(":" & $(target.column + 1) & ":")
  result.line = items.rest(i)
  if result.line.isBlank:
    result.line.add key[result.textAt ..^ 1]

proc lightRows*(s: PickerSession, height: int, deadline: MonoTime): bool =
  ## Look for another match to light in the rows on screen, `height` of them,
  ## whose first is blank: here and not as the hits come, which may be many
  ## more. Goes on until `deadline`, after a row at least; the next call looks
  ## in those left. Whether a row changed.
  if s.live.isNil or s.run.isNil:
    return
  var finder = none(PickerMatchFinder)
  for row in s.topIndex ..< min(s.rowCount, s.topIndex + height):
    let i = s.rowItem(row)
    if not s.items[i].seeks:
      continue
    if finder.isNone:
      finder = newMatchFinder(s.run.spec)
      if finder.isNone:
        return
    let
      (line, textAt) = s.items.lineOf(i)
      match = finder.get.visibleMatchIn(line)
    s.items[i].endSeek()
    if match.len > 0:
      let
        trimmed = line.leadingBlanks
        first = max(match.a, trimmed)
        start = textAt + line[trimmed ..< first].forDisplay.len
      s.items[i].light(start ..< start + line[first .. match.b].forDisplay.len)
      result = true
    if getMonoTime() >= deadline:
      return

proc startGrep*(
    s: PickerSession,
    pattern: string,
    fixed: bool,
    caseMode: PickerSearchCase,
    scope: PickerScope,
) =
  ## Start searching the files of `scope` under the working directory for
  ## `pattern` into `s`, whose root it becomes: the files `startFiles` lists.
  s.order = poLocation
  if not s.takeRoot(prkSearch):
    return
  let run = startSearch(
    PickerSearchSpec(
      root: s.root,
      scope: scope,
      pattern: pattern,
      fixed: fixed,
      caseMode: caseMode,
      crlf: true,
    )
  )
  s.run = run

proc addHits(s: PickerSession, hits: var seq[PickerSearchHits]) =
  # shirabe hands a file's groups over in a row, also across takes, and never
  # between another file's: the last item's path is reused when it is the
  # same. The last item's shown path is made only once a group is of its file.
  var
    path = PickerTextSpan()
    shown = ""
    key = "" # Reused, so each hit's key costs no allocation of its own
  if s.items.len > 0 and s.items[s.items.len - 1].target.kind == ptkLocation:
    path = s.items[s.items.len - 1].target.text
  for group in hits.mitems:
    if path.len == 0 or cmpChars(s.items.chars(path), group.path) != 0:
      path = s.items.addText(group.path)
      shown = group.path.forDisplay
    elif shown.len == 0:
      shown = group.path.forDisplay
    for hit in group.lines:
      let
        match = locationKey(shown, hit, key)
        keyLen = key.len
      var rest = none(int)
      # Only a live search's matches are lit.
      if not s.live.isNil and hit.seeksMatch:
        key.addRest(hit.text)
        rest = some(key.len - keyLen)
      s.items.add(
        key,
        PickerItemTarget(
          kind: ptkLocation,
          text: path,
          underRoot: true,
          line: clampedInt32(hit.line - 1),
          column: clampedInt32(hit.column),
        ),
        match,
        rest,
      )

proc takeHits*(s: PickerSession, deadline: Option[MonoTime]) =
  ## Add the hits found so far, until `deadline`. With none, only what is
  ## queued now: the searchers may fill the queue as fast as it is taken.
  if deadline.isNone:
    var hits = s.run.takeHits(int.high)
    s.addHits(hits)
    return
  while true:
    var hits = s.run.takeHits(TakeBatch)
    if hits.len == 0:
      return
    s.addHits(hits)
    if deadline.outOfTime:
      return

proc startNext(s: PickerSession, target: PickerSearchTarget) =
  ## Start the live search `s`'s run for `target`. A pattern in error leaves
  ## the items, its reason shown. With no thread for it nothing is kept: the
  ## items still do not answer the prompt, so the next advance asks again.
  let live = s.live
  let run = startSearch(
    PickerSearchSpec(
      root: s.root,
      scope: live.scope,
      pattern: target.pattern,
      caseMode: live.caseMode,
      crlf: true,
    ),
    typed = true,
  )
  if run.refused:
    return
  if run.ended == preFailed:
    live.failed = run
  else:
    live.next = run

proc startLiveGrep*(
    s: PickerSession, prompt: string, caseMode: PickerSearchCase, scope: PickerScope
) =
  ## Make `s` search the files of `scope` under the working directory, its
  ## root from now on, for what is typed at its prompt, `prompt` to start
  ## with.
  s.order = poLocation
  s.live = PickerLive(seen: prompt, caseMode: caseMode, scope: scope)
  if not s.takeRoot(prkSearch):
    return
  if prompt.searchesFor:
    s.startNext(prompt.searchTarget)

proc searching(s: PickerSession): PickerRun =
  ## The live search `s`'s run whose hits may still come; nil for none.
  if not s.live.next.isNil:
    s.live.next
  elif not s.run.isNil and s.run.ended == preNone:
    s.run
  else:
    nil

proc dropSearching(s: PickerSession) =
  ## Drop the run whose hits may still come. The items' run stays theirs,
  ## told how it ended; one the tool had ended, its messages whole, logs
  ## them. A next one was never shown, so what it said is not logged.
  let run = s.searching
  if run.isNil:
    return
  run.abandon()
  if run == s.live.next:
    s.live.next = nil
  elif run.ended == preDone:
    run.logMessages()

proc takeLiveHits(s: PickerSession, run: PickerRun, deadline: Option[MonoTime]) =
  ## `takeHits` from `run`, the live search `s`'s run for the prompt, whose
  ## first hits replace the items when it is the next one. Then see whether it
  ## ended: the next one ending with no hits replaces the items too.
  let max = if deadline.isNone: int.high else: TakeBatch
  while true:
    var hits = run.takeHits(max)
    if hits.len == 0:
      break
    if run == s.live.next:
      s.replaceItems(run)
      s.live.next = nil
    s.addHits(hits)
    if deadline.isNone or deadline.outOfTime:
      break
  run.finishRun()
  if run == s.live.next and run.ended != preNone:
    s.live.next = nil
    s.replaceItems(run)

proc advanceLiveGrep*(s: PickerSession, prompt: string, deadline: Option[MonoTime]) =
  ## Bring the live search `s` up to `prompt`: drop a run for another, take
  ## the hits of the one for `prompt` until `deadline`, or with none what is
  ## queued now, see whether it ended, and start one if the items do not
  ## answer it. As each key typed searches at once, shirabe is asked for many
  ## runs soon dropped: it starts and stops them cheaply. When those dropped
  ## before this call are still at work, the prompt rests `DroppedRest` first,
  ## or until they end. The items and how they went come only from a run for
  ## the prompt, so they do not depend on how fast the hits for another came.
  if s.root.len == 0:
    # No working directory to search.
    return
  let live = s.live
  if prompt != live.seen:
    live.seen = prompt
    live.changedAt = getMonoTime()
  if not live.failed.isNil and live.failed.target != prompt.searchTarget:
    live.failed = nil
  if not prompt.searchesFor:
    s.dropSearching()
    if not s.run.isNil or s.items.len > 0:
      s.replaceItems(nil)
    return
  let
    target = prompt.searchTarget
    run = s.searching
    # Asked before `run` is dropped, as it takes a moment to end.
    waits = droppedAtWork() and getMonoTime() - live.changedAt < DroppedRest
  if not run.isNil:
    if run.target == target:
      s.takeLiveHits(run, deadline)
    else:
      s.dropSearching()
  if not waits and s.searching.isNil and live.failed.isNil and not s.itemsAnswer(prompt):
    s.startNext(target)
