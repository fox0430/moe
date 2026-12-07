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
## over it. `advancePicker` brings the list up to the query, a slice per frame
## with a time budget, and to the end when a key needs it
## (`picker_handler.syncPicker`).
##
## An item's index is its identity: the selection and the preview hold it, and
## it does not move while the items come.

import std/[algorithm, math, monotimes, options, strutils, times]

import ../types
import nav

const MatchCheckEvery = 64 ## Items matched between looks at the clock.

proc rowCount*(s: PickerSession): int =
  if s.matches.everyItem: s.items.len else: s.matches.ranks.len

proc rowItem*(s: PickerSession, row: int): int =
  if s.matches.everyItem:
    row
  else:
    s.matches.ranks[row].index

proc matchedAll*(s: PickerSession): bool =
  template m(): untyped =
    s.matches

  m.everyItem or (m.pendingAt >= m.pending.len and m.upTo >= s.items.len)

proc cmpRanks(s: PickerSession, a, b: FuzzyRank): int =
  ## matchfuzzy()'s order, the key breaking a tie before the index in
  ## `keyOrder`.
  if s.keyOrder and a.score == b.score and a.exact == b.exact:
    # The order of the keys, ties already broken by the index.
    if a.index < s.keyRanks.len and b.index < s.keyRanks.len:
      return cmp(s.keyRanks[a.index], s.keyRanks[b.index])
    result = cmp(s.items[a.index].key, s.items[b.index].key)
    if result != 0:
      return
  result = cmpFuzzyRank(a, b)

proc rankOrder(s: PickerSession): proc(a, b: FuzzyRank): int =
  result = proc(a, b: FuzzyRank): int =
    s.cmpRanks(a, b)

proc rankOf(s: PickerSession, item: int): Option[FuzzyRank] =
  ## How the query ranks `item`, none when it does not match. The same each
  ## time, so `selectedRow` finds the selection by its rank.
  template m(): untyped =
    s.matches

  if m.pattern.isEmpty:
    # Every item, ranked alike (`keyOrder`).
    some(FuzzyRank(index: item))
  else:
    m.scratch.fuzzyRank(m.pattern, s.items[item].key, item)

proc restartMatches(s: PickerSession, query: string, fuzzy: bool) =
  ## Match `query` from the start, or only over what the last query matched
  ## when this one adds to it: a longer or an added word matches fewer items.
  template m(): untyped =
    s.matches

  let pattern = initFuzzyPattern(query, fuzzy)
  let narrows =
    m.valid and not m.everyItem and s.matchedAll and m.query.len > 0 and
    m.pattern.isFuzzy == fuzzy and query.startsWith(m.query)
  var pending: seq[int]
  var upTo = 0
  if narrows:
    for rank in m.ranks:
      pending.add rank.index
    pending.sort()
    upTo = m.upTo
  m.valid = true
  m.query = query
  m.everyItem = pattern.isEmpty and not s.keyOrder
  m.pattern = pattern
  m.ranks.clear()
  m.pending = pending
  m.pendingAt = 0
  m.upTo = upTo
  if pattern.isEmpty and s.keyOrder and s.keyRanks.len > 0 and pending.len == 0:
    # The items whose places are known are in order already.
    var ranks = newSeq[FuzzyRank](s.keyRanks.len)
    for item, place in s.keyRanks:
      ranks[place] = FuzzyRank(index: item)
    m.ranks = initRankBlocks(ranks)
    m.upTo = s.keyRanks.len

proc learnKeyRanks(s: PickerSession) =
  ## Keep the places in the key order an empty query found for more items
  ## than known.
  template m(): untyped =
    s.matches

  if not s.keyOrder or not m.pattern.isEmpty or not s.matchedAll or
      s.keyRanks.len >= s.items.len:
    return
  assert m.ranks.len == s.items.len, "an empty query ranks every item once"
  s.keyRanks.setLen s.items.len
  var place = 0'i32
  for rank in m.ranks:
    s.keyRanks[rank.index] = place
    inc place

proc matchItems(s: PickerSession, deadline: Option[MonoTime]) =
  ## Match the items left, each going in at its place in the list as it
  ## matches, until `deadline`.
  if s.matchedAll:
    return
  template m(): untyped =
    s.matches

  let order = s.rankOrder
  var count = 0
  template outOfTime(): bool =
    deadline.isSome and count mod MatchCheckEvery == 0 and count > 0 and
      getMonoTime() >= deadline.get

  template matchItem(i: int) =
    let rank = s.rankOf(i)
    if rank.isSome:
      m.ranks.add(rank.get, order)
    inc count

  while m.pendingAt < m.pending.len:
    if outOfTime():
      return
    matchItem(m.pending[m.pendingAt])
    inc m.pendingAt
  while m.upTo < s.items.len:
    if outOfTime():
      return
    matchItem(m.upTo)
    inc m.upTo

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
  max(s.matches.ranks.rowOf(rank.get, s.rankOrder), 0)

proc answers*(s: PickerSession, query: string, fuzzy: bool): bool =
  ## Whether the list is for `query`: what the last frame drew, or a key since
  ## acted on.
  template m(): untyped =
    s.matches

  m.valid and m.query == query and m.pattern.isFuzzy == fuzzy

proc advancePicker*(
    s: PickerSession, query: string, fuzzy: bool, budget = none(Duration)
) =
  ## Bring the list up to `query`: a new query, or a change to `fuzzy`, puts
  ## the selection back on the best, then the items are matched, for `budget`
  ## at most.
  if not s.answers(query, fuzzy):
    s.selected = none(int)
    s.restartMatches(query, fuzzy)
  let deadline =
    if budget.isSome:
      some(getMonoTime() + budget.get)
    else:
      none(MonoTime)
  s.matchItems(deadline)
  s.learnKeyRanks()
  # A query that moved the selection off the scrolled item drops its scroll,
  # as `moveSelection` does.
  let scrolled = s.preview.scrollItem
  if scrolled.isSome:
    let row = s.selectedRow
    if row < 0 or s.rowItem(row) != scrolled.get:
      s.preview.scrollItem = none(int)

proc selectedItem*(s: PickerSession): Option[PickerItem] =
  let row = s.selectedRow
  if row < 0:
    none(PickerItem)
  else:
    some(s.items[s.rowItem(row)])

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

proc reorderItems(s: PickerSession, newIndex: seq[int], kept: int) =
  ## Move each item `i` to `newIndex[i]`, the kept items keeping their order,
  ## or drop it at -1; `kept` items stay.
  ## The selection and the preview keep their items, matched items stay
  ## matched and the rest are left to match.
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

  template m(): untyped =
    s.matches

  var ranks: seq[FuzzyRank]
  for rank in m.ranks:
    if newIndex[rank.index] >= 0:
      var moved = rank
      moved.index = newIndex[rank.index]
      ranks.add moved
  # What was left to match is no longer a tail of the items.
  var pending: seq[int]
  for at in m.pendingAt ..< m.pending.len:
    if newIndex[m.pending[at]] >= 0:
      pending.add newIndex[m.pending[at]]
  for i in m.upTo ..< s.items.len:
    if newIndex[i] >= 0:
      pending.add newIndex[i]
  pending.sort()
  m.pending = pending
  m.pendingAt = 0
  m.upTo = kept
  s.selected = remap(s.selected)
  s.preview.item = remap(s.preview.item)
  s.preview.scrollItem = remap(s.preview.scrollItem)
  var items: PickerItems
  for i in 0 ..< s.items.len:
    if newIndex[i] >= 0:
      assert newIndex[i] == items.len, "the items kept keep their order"
      items.add move(s.items[i])
  s.items = move items
  s.keyRanks.setLen 0
  # Sort again: ties go by the index, which moved.
  ranks.sort(s.rankOrder)
  m.ranks = initRankBlocks(ranks)

proc dropItems*(s: PickerSession, keep: proc(item: PickerItem): bool) =
  ## Remove the items `keep` refuses. The list keeps its order and the
  ## selection its item, or follows the best again when that went.
  var newIndex = newSeq[int](s.items.len)
  var kept = 0
  for i, item in s.items:
    if keep(item):
      newIndex[i] = kept
      inc kept
    else:
      newIndex[i] = -1
  if kept < s.items.len:
    s.reorderItems(newIndex, kept)

proc keepSelectionVisible*(s: PickerSession, height: int) =
  ## Scroll the list so the selection shows in `height` rows, all of them
  ## holding items when the list has enough.
  pickerEnsureVisible(max(0, s.selectedRow), s.topIndex, height)
  if height > 0:
    s.topIndex = min(s.topIndex, max(0, s.rowCount - height))
