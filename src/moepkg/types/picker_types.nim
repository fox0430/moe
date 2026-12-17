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

## What a picker lists and what opening an item does. Free of chronos, as
## `types` is.

import std/[monotimes, options, strutils]

import ../buffer/core
import ../page_seq
import ../picker/[catalog, matcher, picker_run]

export catalog, matcher, picker_run, page_seq

const
  PickerBlockShift = 10
  PickerBlockItems = 1 shl PickerBlockShift ## Items in a block of `PickerItems`

type
  RankList* = PageSeq[FuzzyRank]
    ## Shared by the matching thread and the list shown. In pages, as it may
    ## rank every item and is rebuilt as items come.

  PickerTargetKind* = enum
    ptkFile ## A path, opened where `:e` puts the cursor
    ptkBuffer ## A buffer of the editor
    ptkExCommand ## A command line, run as if typed after `:`
    ptkLocation ## A line of a file, opened at a byte of it

  PickerFile* {.acyclic.} = ref object
    ## A file that hits were found in, shared by its hits' targets: fixed
    ## once made, as a change would move all of them.
    path: string ## Absolute, as for ptkFile
    relStart: int ## Where the part of `path` relative to the root starts

  PickerTarget* = object
    case kind*: PickerTargetKind
    of ptkFile:
      path*: string
    of ptkBuffer:
      buffer*: BufferId
    of ptkExCommand:
      command*: string
    of ptkLocation:
      locFile* {.requiresInit.}: PickerFile
      locLine*: int ## 0-based
      locColumn*: int ## Byte offset in the line, 0-based

  PickerItem* = object
    key*: string ## What the query is matched against
    display*: string ## What the list shows; empty to show `key`
    keyAt*: int ## The character of `display` that `key` starts at
    target*: PickerTarget

  PickerItemBlock = ref array[PickerBlockItems, PickerItem]

  PickerItems* = object
    ## A picker's items, kept a block at a time: an item stays where it is
    ## while more are added, so another thread may read the ones before.
    blocks: seq[PickerItemBlock]
    count: int

  PickerOrder* = enum
    ## How items that match alike are ordered.
    poArrival ## As the source listed them
    poKey ## By their keys, for a source that lists them in no set order
    poLocation ## By file and then line, for a search's hits

  PickerSourceState* = enum
    pssDone ## Every item is listed
    pssRunning ## More items may come
    pssCut ## Stopped before the end, by closing the picker
    pssFailed ## The listing broke off

  PickerAction* = enum
    paNext
    paPrevious
    paPageDown
    paPageUp
    paHalfPageDown
    paHalfPageUp
    paTop ## The item on the list's top row
    paBottom ## The item on the list's bottom row
    paSplit ## Open the item in a split
    paVSplit ## Open the item in a vertical split
    paPreviewDown ## Scroll the preview down half its height
    paPreviewUp ## Scroll the preview up half its height

  PickerMatches* = object
    ## The list shown: the items a query matches, best first. It may be for
    ## an earlier query until the list for the one typed is made.
    valid*: bool ## Made for `query`
    gen*: int ## The request it answers (`PickerAsked.gen`)
    query*: string
    pattern*: FuzzyPattern
    everyItem*: bool
      ## An empty query: all the items, in the source's order. Not in
      ## another `PickerOrder`, which ranks them instead.
    ranks*: RankList
    covered*: int ## It answers for the first `covered` items
    scratch*: FuzzyMatcher

  PickerAsked* = object ## What the matching thread was last asked for.
    valid*: bool
    gen*: int ## Stopping the matching, or asking for another query, makes a new one
    query*: string
    fuzzy*: bool
    count*: int ## The items there were

  PickerMatchStateObj* = object
    ## What the matching thread last made for a session, complete over the
    ## first `covered` items for `query`. The thread changes it only while it
    ## matches for the session, the main thread only while it does not (once
    ## `stopMatching` returned).
    made*: bool
    query*: string
    fuzzy*: bool
    covered*: int
    ranks*: RankList
    keyRanks*: PageSeq[int32]
      ## Out of `poArrival`, the first items' places in the session's order,
      ## from an empty query matched in full; cheaper to compare than the items

  PickerMatchState* = ref PickerMatchStateObj

  PreviewSubjectKind* = enum
    pvNone ## Nothing to show
    pvBuffer ## A buffer of the editor, shown as it is
    pvFile ## A file no buffer holds, read for the preview

  PreviewSubject* = object
    ## What the preview shows: a file or a buffer, whichever item named it.
    case kind*: PreviewSubjectKind
    of pvNone:
      discard
    of pvBuffer:
      buffer*: BufferId
      differs*: bool
        ## A hit's buffer no longer holds the file as searched: edited, or the
        ## file changed on disk
    of pvFile:
      path*: string

  PreviewRead* = object
    ## A file read for the preview, into a buffer the editor does not hold, so
    ## no window, hook or language server hears of it; or why it is not shown.
    path*: string
    stamp*: FileStamp ## The file as it was read
    buffer*: TextBuffer ## Nil when it is not shown
    message*: string ## Why it is not shown
    cut*: bool ## Only the start of the file was read

  PickerLive* = ref object ## How a search typed at the prompt follows it (`live_grep`).
    seen*: string ## The prompt as last looked at
    changedAt*: MonoTime ## When `seen` last changed
    caseMode*: PickerSearchCase
    scope*: PickerScope
    next*: PickerRun
      ## A run started for the prompt whose hits have not come yet: the items
      ## are still the run's before. It becomes the session's run with its
      ## first hit, or its end
    failed*: PickerRun
      ## The run for the prompt when its regex is in error: the items stay the
      ## run's before, as half typed it often is. One with no thread to start
      ## on is not kept here: it is asked for again

  PickerPreview* = object
    ## The preview of the selected item. `subject` is worked out again only
    ## when the selection moves to another item, as finding a file's buffer
    ## asks the file system.
    item*: Option[int] ## The item `subject` is for
    subject*: PreviewSubject
    since*: MonoTime ## When the selection came to `item`
    scrollTop*: int
      ## The top line a scroll left, kept as it is: neither the file's length
      ## nor the preview's height moves it
    scrollItem*: Option[int]
      ## The item `scrollTop` is for; another starts where it starts, as the
      ## selection moving to it scrolled nothing
    reads*: seq[PreviewRead] ## Files read, the last shown first

proc shown*(item: PickerItem): string =
  ## What the list shows for `item`.
  # Not lent: lent through an if expression is nil once optimized.
  if item.display.len > 0: item.display else: item.key

proc `=copy`(dest: var PickerItems, src: PickerItems) {.error.}
  ## A copy would share the last block, the next item of each landing in the
  ## same place.

proc len*(items: PickerItems): int =
  items.count

proc raiseIndex(i, count: int) {.noinline, noreturn.} =
  raise newException(IndexDefect, "index " & $i & " not in 0 .. " & $(count - 1))

template checkIndex(items: PickerItems, i: int) =
  # The raise out of line, so the lookup stays small enough to inline: the
  # matching loops read the keys through it.
  if i < 0 or i >= items.count:
    raiseIndex(i, items.count)

template at(items: PickerItems, i: int): untyped =
  items.blocks[i shr PickerBlockShift][i and (PickerBlockItems - 1)]

# An index below the count has its block: the lookups need no checks of their
# own, which the matching loops would pay for.
{.push boundChecks: off.}

proc `[]`*(items: PickerItems, i: int): lent PickerItem =
  items.checkIndex(i)
  items.at(i)

proc `[]`*(items: var PickerItems, i: int): var PickerItem =
  items.checkIndex(i)
  items.at(i)

proc add*(items: var PickerItems, item: sink PickerItem) =
  ## Add `item` after the others, which stay where they are.
  if (items.count and (PickerBlockItems - 1)) == 0:
    var b: PickerItemBlock
    new(b)
    items.blocks.add b
  items.blocks[^1][items.count and (PickerBlockItems - 1)] = item
  inc items.count

iterator items*(items: PickerItems): lent PickerItem =
  for i in 0 ..< items.count:
    yield items.at(i)

iterator pairs*(items: PickerItems): (int, lent PickerItem) =
  for i in 0 ..< items.count:
    yield (i, items.at(i))

{.pop.}

type PickerItemsView* = object
  ## The items as another thread reads them: the blocks where they are, the
  ## first `count` of them. Valid while the items are only added to.
  blocks*: seq[ptr UncheckedArray[PickerItem]]
  count*: int

proc view*(items: PickerItems): PickerItemsView =
  result.count = items.count
  for b in items.blocks:
    result.blocks.add cast[ptr UncheckedArray[PickerItem]](b[0].addr)

type PickerItemsHold* = object
  ## The blocks of the items, alive while held, for a view of them.
  blocks: seq[PickerItemBlock]

proc hold*(items: PickerItems): PickerItemsHold =
  PickerItemsHold(blocks: items.blocks)

template itemAt*(view: PickerItemsView, i: int): PickerItem =
  view.blocks[i shr PickerBlockShift][i and (PickerBlockItems - 1)]

template keyAt*(view: PickerItemsView, i: int): string =
  view.itemAt(i).key

proc cmpOrder*(order: PickerOrder, a, b: PickerItem): int =
  ## How `order` puts `a` and `b`, items that match alike; 0 to leave it to
  ## their indexes. A location goes by the path's bytes, then the line.
  case order
  of poArrival:
    0
  of poKey:
    cmp(a.key, b.key)
  of poLocation:
    if a.target.kind != ptkLocation or b.target.kind != ptkLocation:
      0
    else:
      # No copy of the refs: this runs on the matching thread too.
      assert not a.target.locFile.isNil and not b.target.locFile.isNil
      let byPath =
        if a.target.locFile == b.target.locFile:
          0
        else:
          cmp(a.target.locFile.path, b.target.locFile.path)
      if byPath != 0:
        byPath
      else:
        cmp(a.target.locLine, b.target.locLine)

proc newPickerFile*(path: string, relStart = 0): PickerFile =
  ## The file at the absolute `path`, relative to the root from `relStart`.
  PickerFile(path: path, relStart: relStart)

proc path*(file: PickerFile): lent string =
  ## `file`'s absolute path.
  file.path

proc locPath*(target: PickerTarget): lent string =
  ## The absolute path of the file of the location `target`.
  assert not target.locFile.isNil
  target.locFile.path

proc relPath*(file: PickerFile): string =
  ## `file`'s path relative to the root.
  file.path[file.relStart ..^ 1]

proc isAt*(file: PickerFile, prefix, rel: string): bool =
  ## Whether `file` is `rel` under the root `prefix`.
  file.relStart == prefix.len and file.path.len == prefix.len + rel.len and
    file.path.continuesWith(rel, prefix.len) and file.path.startsWith(prefix)

proc toPickerItems*(list: sink seq[PickerItem]): PickerItems =
  for item in list.mitems:
    result.add move(item)

const
  StoppedNote* = "Stopped before the end"
    ## The note of a listing stopped, as by closing the picker.
  WaitingNote* = "Waiting for earlier searches to stop"
    ## The note of a live search not started yet: no thread is left for it, or
    ## earlier ones keep theirs while the prompt still changes.
