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

import std/[monotimes, options]

import ../buffer/core
import pkg/shirabe
import ../picker/[catalog, matcher]

export catalog, matcher

const
  PickerBlockShift = 10
  PickerBlockItems = 1 shl PickerBlockShift ## Items in a block of `PickerItems`

type
  PickerTargetKind* = enum
    ptkFile ## A path, opened where `:e` puts the cursor
    ptkBuffer ## A buffer of the editor
    ptkExCommand ## A command line, run as if typed after `:`

  PickerTarget* = object
    case kind*: PickerTargetKind
    of ptkFile:
      path*: string
    of ptkBuffer:
      buffer*: BufferId
    of ptkExCommand:
      command*: string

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

  PickerSourceState* = enum
    pssDone ## Every item is listed
    pssRunning ## More items may come
    pssCut ## Stopped before the end: closed, or at the item limit
    pssFailed ## The listing broke off

  PickerFilesRun* = ref object
    ## A shirabe listing of the files under the session's root. Kept after a
    ## stop, so a resume still takes what it queued.
    run*: FilesRun
    limit*: int ## Files listed at most
    endedAt*: Option[MonoTime]
      ## When the listing was first seen over, for the wait for its last jobs.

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
      ## `keyOrder`, which ranks them instead.
    ranks*: seq[FuzzyRank]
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
    ranks*: seq[FuzzyRank]
    keyRanks*: seq[int32]
      ## In `keyOrder`, the first items' places in the order of the keys, from
      ## an empty query matched in full; cheaper to compare than the keys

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

  PickerPreview* = object
    ## The preview of the selected item. `subject` is worked out again only
    ## when the selection moves to another item, as finding a file's buffer
    ## asks the file system.
    item*: Option[int] ## The item `subject` is for
    subject*: PreviewSubject
    since*: MonoTime ## When the selection came to `item`
    scroll*: int ## Lines scrolled down from the start
    scrollItem*: Option[int]
      ## The item `scroll` is for; another starts at the top, as the selection
      ## moving to it scrolled nothing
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

template keyAt*(view: PickerItemsView, i: int): string =
  view.blocks[i shr PickerBlockShift][i and (PickerBlockItems - 1)].key

proc toPickerItems*(list: sink seq[PickerItem]): PickerItems =
  for item in list.mitems:
    result.add move(item)

const StoppedNote* = "Stopped before the end"
  ## The note of a listing stopped, as by closing the picker.

proc stop*(files: PickerFilesRun) =
  files.run.stop()
