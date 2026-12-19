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

## A picker's list: the items the query matches, best first, and the selection
## over it. The matching thread makes the list (`matching`); `advancePicker`
## asks it for the query and shows what it made, waiting up to a budget in a
## frame and to the end when a key needs it (`picker_handler.syncPicker`).
## Until then the list may be for an earlier query.
##
## An item's index is its identity: the selection and the preview hold it, and
## it does not move while the items come.

import std/[algorithm, math, monotimes, options, times]

import ../[types, unicode_utils]
import nav, matching

export
  matching.stopMatching, matching.matchingThreaded, matching.pauseForMain,
  matching.holdMatching, matching.matchingFor, matching.setMainBusy,
  matching.failMerges, matching.madeGen, matching.holdInserts, matching.heldInInsert,
  matching.fewInserts, matching.matchingWaitsForMain

const WaitSlice = initDuration(milliseconds = 100)
  ## How long a wait for the whole list waits between looks at it.

proc matchQuery*(s: PickerSession, prompt: string): string =
  ## What the matching thread is asked to match for `prompt`. A live search's
  ## items are its hits, matched by nothing: they only go in order.
  if s.live.isNil: prompt else: ""

proc searchesFor*(prompt: string): bool =
  ## Whether a live search runs for `prompt`: from its first character, as
  ## telescope's live_grep.
  prompt.searchTarget.pattern.len > 0

proc listsMatches*(s: PickerSession): bool =
  ## Whether the items are the hits of a search, also before its first run.
  not s.live.isNil or (not s.run.isNil and s.run.kind == prkSearch)

proc itemsAnswer*(s: PickerSession, prompt: string): bool =
  ## Whether the items are for `prompt`: a live search's the hits of a run
  ## for it not dropped, or none when it has no pattern. Any other source's
  ## always are.
  if s.live.isNil:
    true
  elif not prompt.searchesFor:
    s.run.isNil
  else:
    not s.run.isNil and s.run.kind == prkSearch and s.run.ended != preDropped and
      s.run.target == prompt.searchTarget

proc replaceItems*(s: PickerSession, run: PickerRun) =
  ## Drop the items for those of `run` to come, none for nil: the lists, the
  ## selection and the preview start over, as nothing holds an index of the
  ## items dropped.
  stopMatching(s.matchState)
  s.items = PickerItems()
  s.matchState = nil
  s.matches = PickerMatches(scratch: move s.matches.scratch)
  s.asked = PickerAsked()
  s.selected = none(int)
  s.topIndex = 0
  s.preview.item = none(int)
  s.preview.subject = PreviewSubject(kind: pvNone)
  s.preview.scrollTop = 0
  s.preview.scrollItem = none(int)
  s.run = run

proc rowCount*(s: PickerSession): int =
  if s.matches.everyItem: s.matches.covered else: s.matches.ranks.len

proc rowItem*(s: PickerSession, row: int): int =
  if s.matches.everyItem:
    row
  else:
    s.matches.ranks[row].index

proc matchedAll*(s: PickerSession): bool =
  ## Whether the list shown is the whole one for the query last asked for.
  s.matches.valid and s.asked.valid and s.matches.gen == s.asked.gen and
    s.matches.covered == s.items.len

proc cmpRanks(s: PickerSession, a, b: FuzzyRank): int =
  ## matchfuzzy()'s order, the session's order breaking a tie before the
  ## index, as the matching thread sorts.
  if s.order != poArrival and a.score == b.score and a.exact == b.exact:
    result = cmpOrder(s.order, s.items.textPages, s.items[a.index], s.items[b.index])
    if result != 0:
      return
  result = cmpFuzzyRank(a, b)

proc rankOf(s: PickerSession, item: int): Option[FuzzyRank] =
  ## How the list's query ranks `item`, none when it does not match. The same
  ## each time, so `selectedRow` finds the selection by its rank.
  template m(): untyped =
    s.matches

  if m.pattern.isEmpty:
    # Every item, ranked alike (the session's order).
    some(FuzzyRank(index: item))
  else:
    m.scratch.fuzzyRank(m.pattern, s.items.chars(s.items[item].key), item)

proc selectedRow*(s: PickerSession): int =
  ## The row of the selection, the first while it follows the best; -1 with no
  ## rows.
  let count = s.rowCount
  if count == 0:
    return -1
  if s.selected.isNone:
    return 0
  let item = s.selected.get
  if s.matches.everyItem:
    return (if item < count: item else: 0)
  if item >= s.items.len:
    return 0
  let rank = s.rankOf(item)
  if rank.isNone:
    return 0
  let row = s.matches.ranks.toOpenArray.lowerBound(
    rank.get,
    proc(a, b: FuzzyRank): int =
      s.cmpRanks(a, b),
  )
  if row < count and s.matches.ranks[row] == rank.get: row else: 0

proc answers*(s: PickerSession, query: string, fuzzy: bool): bool =
  ## Whether the list is for `query`: what the last frame drew, or a key since
  ## acted on.
  template m(): untyped =
    s.matches

  m.valid and m.query == query and m.pattern.isFuzzy == fuzzy

proc show(s: PickerSession, matches: sink PickerMatches) =
  ## Show `matches`. A list for another query or `fuzzy` puts the selection
  ## back on the best.
  if not s.answers(matches.query, matches.pattern.isFuzzy):
    s.selected = none(int)
  matches.scratch = move s.matches.scratch
  s.matches = matches

proc askThread(s: PickerSession, query: string, fuzzy: bool, growing: bool) =
  ## As `askPicker`, `growing` when more items may come.
  template a(): untyped =
    s.asked

  let fresh =
    a.valid and a.gen == currentGen() and a.query == query and a.fuzzy == fuzzy
  let pattern = initFuzzyPattern(query, fuzzy)
  if pattern.isEmpty and s.order == poArrival:
    if not fresh:
      a = PickerAsked(valid: true, gen: nextGen(), query: query, fuzzy: fuzzy)
      s.show(
        PickerMatches(
          valid: true, gen: a.gen, query: query, pattern: pattern, everyItem: true
        )
      )
    a.count = s.items.len
    s.matches.covered = s.items.len
    return
  if fresh and a.count == s.items.len:
    return
  if not fresh:
    a = PickerAsked(valid: true, gen: nextGen(), query: query, fuzzy: fuzzy)
  a.count = s.items.len
  if s.matchState.isNil:
    s.matchState = PickerMatchState()
  askMatching(s.matchState, a.gen, query, fuzzy, s.order, s.items, growing)

proc askPicker*(s: PickerSession, query: string, fuzzy: bool) =
  ## Ask the matching thread for the list of `query` over the items there
  ## are, unless it was asked already. An empty query in the source's order
  ## needs no matching: its list is shown at once.
  let growing = not s.run.isNil and s.run.ended == preNone
  s.askThread(query, fuzzy, growing)
  if not growing:
    # A listing may end in a frame that asks for nothing.
    endGrowing()

proc standsIn(s: PickerSession, made: Made): bool =
  ## Whether `made`, older than the query asked for, may be shown until that
  ## one's list comes. A query the asked one begins matches no item it does
  ## not, so its list stands in unless the shown one does and is as near.
  ## Otherwise one the shown query begins is nearer, unless the shown list
  ## stands in already. A failure's empty list stands in for nothing.
  if made.failed:
    return false
  let asked = initFuzzyPattern(s.asked.query, s.asked.fuzzy)
  let pattern = initFuzzyPattern(made.query, made.fuzzy)
  if not s.matches.valid:
    return asked.beginsWith(pattern)
  let shownStandsIn = asked.beginsWith(s.matches.pattern)
  if asked.beginsWith(pattern):
    return not (shownStandsIn and s.matches.pattern.beginsWith(pattern))
  not shownStandsIn and s.matches.pattern.beginsWith(pattern)

proc takeMade(s: PickerSession) =
  ## Show the last list the matching thread made unless older than the one
  ## shown, or older than the one asked for and not standing in for it,
  ## keeping its failures to be told. A failed request's list is empty, so a
  ## wait for it ends.
  s.matchFailures.add takeFailures()
  if s.matchState.isNil:
    return
  # A var, so the ranks move out.
  var made = takeMade(s.matchState)
  if made.isNone:
    return
  if made.get.gen < s.matches.gen:
    return
  if made.get.gen < s.asked.gen and not s.standsIn(made.get):
    return
  template m(): untyped =
    made.get

  s.show(
    PickerMatches(
      valid: true,
      gen: m.gen,
      query: m.query,
      pattern: initFuzzyPattern(m.query, m.fuzzy),
      ranks: move m.ranks,
      covered: m.covered,
    )
  )

proc advancePicker*(
    s: PickerSession, query: string, fuzzy: bool, budget = none(Duration)
) =
  ## Bring the list up to `query`: ask for it and show what the matching
  ## thread made, waiting `budget` at most for the whole list, or with none
  ## until it is made.
  let deadline = getMonoTime() + budget.get(DurationZero)
  while true:
    # Asked again each time: a request the thread dropped is not waited for.
    s.askPicker(query, fuzzy)
    s.takeMade()
    if s.matchedAll:
      break
    var wait = WaitSlice
    if budget.isSome:
      wait = deadline - getMonoTime()
      # The wait is in milliseconds, rounded.
      if wait < initDuration(microseconds = 500):
        break
    waitMade(min(wait, WaitSlice))
  # A query that moved the selection off the scrolled item drops its scroll,
  # as `moveSelection` does.
  let scrolled = s.preview.scrollItem
  if scrolled.isSome:
    let row = s.selectedRow
    if row < 0 or s.rowItem(row) != scrolled.get:
      s.preview.scrollItem = none(int)

proc takeMatchFailures*(s: PickerSession): seq[string] =
  ## The matching failures since last taken.
  move s.matchFailures

proc targetOf*(s: PickerSession, i: int): PickerTarget =
  ## What opening the `i`th item does.
  s.items.targetOf(i, s.root.rootPrefix)

proc selectedTarget*(s: PickerSession): Option[PickerTarget] =
  ## What opening the selected item does, none with no selection.
  let row = s.selectedRow
  if row >= 0:
    result = some(s.targetOf(s.rowItem(row)))

proc moveSelection*(s: PickerSession, rows: int, wrap = false) =
  ## Move the selection `rows` down, up when negative. It stops at either end
  ## of the list, or with `wrap` goes on from the other. The item it lands on
  ## shows its preview from the start, also one scrolled before, as
  ## telescope's does.
  let row = s.selectedRow
  if row < 0:
    return
  let target =
    if wrap:
      floorMod(row + rows, s.rowCount)
    else:
      clamp(row + rows, 0, s.rowCount - 1)
  let item = s.rowItem(target)
  if item != s.rowItem(row):
    s.preview.scrollItem = none(int)
  s.selected = some(item)

proc reorderItems(s: PickerSession, newIndex: seq[int]) =
  ## Move each item `i` to `newIndex[i]`, in order, or drop it at -1. The
  ## selection, the preview and both lists (the one shown and the matching
  ## thread's, which it must have let go of) keep their items.
  var droppedAbove = 0
  for row in 0 ..< min(s.topIndex, s.rowCount):
    if newIndex[s.rowItem(row)] < 0:
      inc droppedAbove
  s.topIndex -= droppedAbove

  proc remap(i: Option[int]): Option[int] =
    if i.isSome and newIndex[i.get] >= 0:
      some(newIndex[i.get])
    else:
      none(int)

  proc remap(ranks: var RankList) =
    let items = ranks.writableDataOf
    var kept = 0
    for i in 0 ..< ranks.len:
      let index = newIndex[items[i].index]
      if index >= 0:
        items[kept] = items[i]
        items[kept].index = index
        inc kept
    ranks.setLen kept

  proc keptBefore(count: int): int =
    for i in 0 ..< count:
      if newIndex[i] >= 0:
        inc result

  # Lists sharing a buffer are remapped once, in place, and shared again.
  let together =
    not s.matchState.isNil and s.matches.ranks.dataOf == s.matchState.ranks.dataOf
  if together:
    s.matchState.ranks = RankList()
  s.matches.ranks.remap()
  s.matches.covered = keptBefore(s.matches.covered)
  if not s.matchState.isNil:
    if together:
      s.matchState.ranks = s.matches.ranks
    else:
      s.matchState.ranks.remap()
    s.matchState.covered = keptBefore(s.matchState.covered)
    # Places with gaps no longer list the items in order.
    s.matchState.keyRanks = PageSeq[int32]()
  s.selected = remap(s.selected)
  s.preview.item = remap(s.preview.item)
  s.preview.scrollItem = remap(s.preview.scrollItem)
  var items: PickerItems
  for i in 0 ..< s.items.len:
    if newIndex[i] >= 0:
      assert newIndex[i] == items.len, "the items kept keep their order"
      items.addFrom(s.items, i)
  # With none kept, the text goes with the old items.
  if items.len > 0:
    items.takeText(s.items)
  s.items = move items

proc dropItems*(s: PickerSession, keep: proc(items: PickerItems, i: int): bool) =
  ## Remove the items `keep` refuses. The list keeps its order and the
  ## selection its item, or follows the best again when that went.
  stopMatching(s.matchState)
  var newIndex = newSeq[int](s.items.len)
  var kept = 0
  for i in 0 ..< s.items.len:
    if keep(s.items, i):
      newIndex[i] = kept
      inc kept
    else:
      newIndex[i] = -1
  if kept < s.items.len:
    s.reorderItems(newIndex)

proc keepSelectionVisible*(s: PickerSession, height: int) =
  ## Scroll the list so the selection shows in `height` rows, all of them
  ## holding items when the list has enough.
  pickerEnsureVisible(max(0, s.selectedRow), s.topIndex, height)
  if height > 0:
    s.topIndex = min(s.topIndex, max(0, s.rowCount - height))

proc listStatus*(
    s: PickerSession
): tuple[state: PickerSourceState, note, message: string] =
  ## How the listing goes, followed from the run the items came from, not to
  ## drift from it. A source listed at once is done, with its message. A live
  ## search's items not for the prompt last seen are searched for, whatever
  ## their run said, unless its regex is in error; with no run for it, one
  ## waits to start.
  if not s.live.isNil and s.root.len > 0:
    if not s.live.failed.isNil:
      let why = s.live.failed.failure.forDisplay
      return
        if s.items.len > 0:
          (pssFailed, why, "")
        else:
          (pssFailed, "", why)
    if not s.live.next.isNil:
      return (pssRunning, "", "")
    if not s.itemsAnswer(s.live.seen):
      return (pssRunning, WaitingNote, "")
  let run = s.run
  if run.isNil:
    return (pssDone, "", s.message)
  let noun =
    case run.kind
    of prkFiles: "files"
    of prkSearch: "matches"
  case run.ended
  of preNone:
    (pssRunning, "", "")
  of preDone:
    # The first thing the tool said is the note. An unreadable root comes as a
    # diagnostic like any other: with no file listed it is why. No hit is a
    # search's usual end, whatever files it could not read.
    let said = run.firstMessage.forDisplay
    if s.items.len == 0 and run.kind == prkFiles and run.hasDiagnostics:
      (pssFailed, "", said)
    else:
      (
        pssDone,
        said,
        if s.items.len == 0:
          "No " & noun
        else:
          "",
      )
  of preStopped, preDropped:
    (pssCut, StoppedNote, "")
  of preFailed:
    (pssFailed, "", run.failure.forDisplay)
