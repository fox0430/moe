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

import std/[bitops, math, monotimes, options, os, strutils]

import ../buffer/core
import ../[page_seq, primitives]
import ../picker/[catalog, matcher, picker_run]
when not defined(moe.embedded):
  import terminal_mode_types

export catalog, matcher, picker_run, page_seq

const PickerTextPageBytes = mappedLen(char)
  ## A page of `PickerText`, mapped: only the bytes written take memory

type
  RankList* = PageSeq[FuzzyRank]
    ## Shared by the matching thread and the list shown. In pages, as it may
    ## rank every item and is rebuilt as items come.

  PickerTargetKind* = enum
    ptkFile ## A path, opened where `:e` puts the cursor
    ptkBuffer ## A buffer of the editor
    ptkExCommand ## A command line, run as if typed after `:`
    ptkLocation ## A line of a file, opened at a byte of it

  PickerTarget* = object ## What opening an item does, its text whole.
    case kind*: PickerTargetKind
    of ptkFile:
      path*: string
    of ptkBuffer:
      buffer*: BufferId
    of ptkExCommand:
      command*: string
    of ptkLocation:
      locPath*: string ## Absolute, as for ptkFile
      locLine*: int ## 0-based
      locColumn*: int ## Byte offset in the line, 0-based

  PickerTextSpan* = object ## Bytes of a `PickerText`.
    page, start, len: int32

  PickerItemTarget* = object
    ## A target as an item keeps it, its text in the items' `PickerText`.
    case kind*: PickerTargetKind
    of ptkBuffer:
      buffer*: BufferId
    of ptkFile, ptkExCommand, ptkLocation:
      text*: PickerTextSpan
        ## The path, or the command. A hit's file's is the same span for all
        ## of its hits.
      underRoot*: bool ## The path is relative to the root
      line*: int32 ## ptkLocation's, 0-based
      column*: int32 ## ptkLocation's byte offset in the line, 0-based

  PickerTextPages* = seq[ptr UncheckedArray[char]] ## Each page's bytes, to read

  PickerText* = object
    ## Text that only grows, in pages that never move, so another thread may
    ## read what was written before while more is. Not Nim's heap, which keeps
    ## what is freed: the pages go back to the OS once dropped.
    pages: seq[PageSeq[char]]
    data: PickerTextPages
    used: int ## Bytes written to the last page

  PickerEntry* = object ## An item as a source makes it, before `add` keeps it.
    key*: string ## What the query is matched against
    display*: string ## What the list shows; empty to show `key`
    keyAt*: int ## The character of `display` that `key` starts at
    target*: PickerTarget

  PickerItem* = object ## An item kept: plain data, its text in the items' `PickerText`.
    key*: PickerTextSpan
    display*: PickerTextSpan
    keyAt*: uint16
    matchStart*, matchEnd*: uint16
      ## The bytes of `key` to light for the search that listed it; none when
      ## equal. Small, to fit where the item had padding.
    seek: uint16
      ## One more than the bytes kept after those of `key` (`rest`) while the
      ## hit's line is to be searched for a match to light (`seeks`), else 0
    target*: PickerItemTarget

  PickerItemBlock = PageSeq[PickerItem] ## `PickerBlockItems` long

  PickerItems* = object
    ## A picker's items, kept a block at a time: an item stays where it is
    ## while more are added, so another thread may read the ones before.
    blocks: seq[PickerItemBlock]
    count: int
    text: PickerText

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
    pvTerminal ## A Terminal session, its last rows first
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
    of pvTerminal:
      session*: BufferId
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

  PreviewMatchKey* = object ## What the matches a preview shows depend on.
    search*: PickerSearchSpec ## Its `matchPart`
    buffer*: BufferId
    contentVersion*: int
    markLine*: Option[int] ## With `markColumn`, how far it is scrolled sideways
    markColumn*, topLine*, width*, height*, tabStop*: int

  PreviewMatches* = object
    ## The matches in the preview on screen, kept as it is drawn again at each
    ## key typed and each batch of hits.
    key*: PreviewMatchKey
    ticket*: int ## What `rows` is to be taken by while still looked for, else 0
    askAgainAt*: Option[MonoTime] ## Set when there was no thread to look for them
    rows*: seq[seq[ColumnRange]] ## Empty until taken

  PickerPreview* = object
    ## The preview of the selected item. `subject` is worked out again only
    ## when the selection moves to another item, as finding a file's buffer
    ## asks the file system.
    item*: Option[int] ## The item `subject` is for
    subject*: PreviewSubject
    since*: MonoTime ## When the selection came to `item`
    when not defined(moe.embedded):
      terminal*: TerminalText
        ## The terminal `item` names, read into a buffer the editor does not
        ## hold: the session's own keeps what was set on its rows. Its buffer is
        ## nil before the first reading
    terminalReadAt*: MonoTime ## When `terminal` was last read
    scrollTop*: int
      ## The top line a scroll left, kept as it is: neither the file's length
      ## nor the preview's height moves it
    scrollDropped*: int
      ## A terminal's `dropped` when `scrollTop` was left: the rows cut
      ## from the top of its text since move the line up
    scrollItem*: Option[int]
      ## The item `scrollTop` is for; another starts where it starts, as the
      ## selection moving to it scrolled nothing
    reads*: seq[PreviewRead] ## Files read, the last shown first
    matches*: PreviewMatches

const
  PickerBlockShift = fastLog2(nextPowerOfTwo(mappedLen(PickerItem)))
  PickerBlockItems = 1 shl PickerBlockShift
    ## Items in a block of `PickerItems`: enough to be mapped, so only the
    ## items written take memory, and a power of two to look up cheaply.

proc clampedInt32*(n: int): int32 =
  ## `n` as an `int32`, cut to its range: a line or column past it is kept
  ## as the nearest end rather than failing.
  int32(clamp(n, int(int32.low), int(int32.high)))

proc add*(text: var PickerText, chars: openArray[char]): PickerTextSpan =
  ## Keep `chars` after the text written before, which stays where it is.
  if chars.len == 0:
    return
  if text.pages.len == 0 or text.used + chars.len > text.pages[^1].len:
    let page = newPageSeqUninit[char](max(PickerTextPageBytes, chars.len))
    text.data.add page.dataOf
    text.pages.add page
    text.used = 0
  # Written through the pointer: a held copy shares the page, and must see
  # the bytes before where it was moved to another.
  copyMem(text.data[^1][text.used].addr, chars[0].unsafeAddr, chars.len)
  result = PickerTextSpan(
    page: int32(text.pages.len - 1), start: int32(text.used), len: int32(chars.len)
  )
  text.used += chars.len

template chars*(pages: PickerTextPages, span: PickerTextSpan): openArray[char] =
  ## The bytes of `span`, read where they are.
  let at = span # Evaluated once: it may be an item looked up
  toOpenArray(
    if at.len != 0:
      pages[at.page]
    else:
      nil,
    int(at.start),
    int(at.start) + int(at.len) - 1,
  )

proc len*(span: PickerTextSpan): int =
  span.len

proc cmpChars*(a, b: openArray[char]): int =
  ## The bytes of `a` against those of `b`, as `cmp` for strings.
  let n = min(a.len, b.len)
  if n > 0:
    result = cmpMem(a[0].unsafeAddr, b[0].unsafeAddr, n)
    if result != 0:
      return
  result = cmp(a.len, b.len)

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
  items.blocks[i shr PickerBlockShift].dataOf[i and (PickerBlockItems - 1)]

# An index below the count has its block: the lookups need no checks of their
# own, which the matching loops would pay for.
{.push boundChecks: off.}

proc `[]`*(items: PickerItems, i: int): lent PickerItem =
  items.checkIndex(i)
  items.at(i)

proc `[]`*(items: var PickerItems, i: int): var PickerItem =
  items.checkIndex(i)
  items.at(i)

iterator items*(items: PickerItems): lent PickerItem =
  for i in 0 ..< items.count:
    yield items.at(i)

iterator pairs*(items: PickerItems): (int, lent PickerItem) =
  for i in 0 ..< items.count:
    yield (i, items.at(i))

{.pop.}

proc addKept(items: var PickerItems, item: sink PickerItem) =
  ## Add `item`, its text already in `items.text`, after the others, which
  ## stay where they are.
  if (items.count and (PickerBlockItems - 1)) == 0:
    items.blocks.add newPageSeqUninit[PickerItem](PickerBlockItems)
  # Written through the pointer: a held copy shares the block, and must see
  # the items before where they are.
  items.blocks[^1].dataOf[items.count and (PickerBlockItems - 1)] = item
  inc items.count

proc addText*(items: var PickerItems, chars: openArray[char]): PickerTextSpan =
  ## Keep `chars` in the items' text, for a target to name.
  items.text.add(chars)

proc seeks*(item: PickerItem): bool =
  ## Whether the match to light is blank and the line is still to be searched
  ## for another, once the item is on screen.
  item.seek > 0

proc endSeek*(item: var PickerItem) =
  ## Have `item`'s line searched no more; its rest is not told any more.
  item.seek = 0

proc light*(item: var PickerItem, match: Slice[int]) =
  ## Light the bytes `match` of the key, none past what an item can tell.
  if match.len > 0 and match.b < int(high(uint16)):
    item.matchStart = uint16(match.a)
    item.matchEnd = uint16(match.b + 1)

proc add*(
    items: var PickerItems,
    key: openArray[char],
    target: PickerItemTarget,
    match = 0 ..< 0,
    rest = none(int),
) =
  ## Add an item matched on `key` and showing it, that opens `target`. `match`
  ## is the bytes of `key` to light. With `rest` the item `seeks`, and the last
  ## `rest` bytes of `key` are no part of it, only kept with it.
  var item = PickerItem(key: items.text.add(key), target: target)
  if rest.isSome:
    item.seek = uint16(rest.get + 1)
    item.key.len -= int32(rest.get)
  item.light(match)
  items.addKept(item)

proc addUnderRoot(items: var PickerItems, keySpan, pathSpan: PickerTextSpan) =
  items.addKept(
    PickerItem(
      key: keySpan,
      target: PickerItemTarget(kind: ptkFile, text: pathSpan, underRoot: true),
    )
  )

proc addUnderRoot*(items: var PickerItems, path: openArray[char]) =
  ## Add the file at `path` under the root, matched on and showing `path`.
  let span = items.text.add(path)
  items.addUnderRoot(span, span)

proc addUnderRoot*(items: var PickerItems, path, key: openArray[char]) =
  ## Add the file at `path` under the root, matched on and showing `key`,
  ## which differs from `path`.
  let keySpan = items.text.add(key)
  items.addUnderRoot(keySpan, items.text.add(path))

proc add*(items: var PickerItems, entry: sink PickerEntry) =
  ## Add `entry`, showing its display, or its key when empty, its key from the
  ## `keyAt`th character.
  let key = items.text.add(entry.key)
  # A display that is the key shows as an empty one does, without its copy.
  let display =
    if entry.keyAt == 0 and entry.display == entry.key:
      PickerTextSpan()
    else:
      items.text.add(entry.display)
  let target =
    case entry.target.kind
    of ptkBuffer:
      PickerItemTarget(kind: ptkBuffer, buffer: entry.target.buffer)
    of ptkFile:
      PickerItemTarget(kind: ptkFile, text: items.text.add(entry.target.path))
    of ptkExCommand:
      PickerItemTarget(kind: ptkExCommand, text: items.text.add(entry.target.command))
    of ptkLocation:
      PickerItemTarget(
        kind: ptkLocation,
        text: items.text.add(entry.target.locPath),
        line: clampedInt32(entry.target.locLine),
        column: clampedInt32(entry.target.locColumn),
      )
  items.addKept(
    PickerItem(key: key, display: display, keyAt: uint16(entry.keyAt), target: target)
  )

template textPages*(items: PickerItems): PickerTextPages =
  ## The items' text, to read their spans with `chars`.
  items.text.data

template chars*(items: PickerItems, span: PickerTextSpan): openArray[char] =
  items.textPages.chars(span)

proc textOf*(items: PickerItems, span: PickerTextSpan): string =
  ## A copy of the text of `span`.
  result = newString(span.len)
  if span.len > 0:
    copyMem(result[0].addr, items.chars(span)[0].unsafeAddr, span.len)

proc key*(items: PickerItems, i: int): string =
  ## A copy of the key of the `i`th item.
  items.textOf(items[i].key)

proc rest*(items: PickerItems, i: int): string =
  ## A copy of what was kept after the key of the `i`th item, one that `seeks`.
  assert items[i].seeks
  var span = items[i].key
  span.start += span.len
  span.len = int32(items[i].seek) - 1
  items.textOf(span)

proc shown*(items: PickerItems, i: int): string =
  ## What the list shows for the `i`th item.
  let display = items[i].display
  if display.len > 0:
    items.textOf(display)
  else:
    items.key(i)

proc pathOf*(items: PickerItems, target: PickerItemTarget, prefix: string): string =
  ## The absolute path of a file or a hit's file `target`, under the root
  ## `prefix` ends in. Joined by appending, not with `/`, which costs more:
  ## the paths under the root are relative and normal.
  assert target.kind in {ptkFile, ptkLocation}
  if target.underRoot:
    result = prefix
  result.add items.textOf(target.text)

proc targetOf*(items: PickerItems, i: int, prefix: string): PickerTarget =
  ## What opening the `i`th item does, its paths under the root `prefix` ends
  ## in.
  let target = items[i].target
  case target.kind
  of ptkBuffer:
    PickerTarget(kind: ptkBuffer, buffer: target.buffer)
  of ptkFile:
    PickerTarget(kind: ptkFile, path: items.pathOf(target, prefix))
  of ptkExCommand:
    PickerTarget(kind: ptkExCommand, command: items.textOf(target.text))
  of ptkLocation:
    PickerTarget(
      kind: ptkLocation,
      locPath: items.pathOf(target, prefix),
      locLine: target.line,
      locColumn: target.column,
    )

proc addFrom*(kept: var PickerItems, items: var PickerItems, i: int) =
  ## Add the `i`th item of `items` to `kept`, its text left in `items`, for
  ## `takeText`.
  kept.addKept(move items[i])

proc takeText*(kept: var PickerItems, items: var PickerItems) =
  ## Give `kept`, items `addFrom` took from `items`, the text they are in.
  ## The text of the items not taken stays in it, until `kept` is dropped.
  assert kept.text.pages.len == 0, "kept has text of its own"
  kept.text = move items.text

type PickerItemsView* = object
  ## The items as another thread reads them: the blocks where they are, the
  ## first `count` of them, and their text. Valid while the items are only
  ## added to.
  blocks*: seq[ptr UncheckedArray[PickerItem]]
  count*: int
  text*: PickerTextPages

proc view*(items: PickerItems): PickerItemsView =
  result.count = items.count
  for b in items.blocks:
    result.blocks.add b.dataOf
  result.text = items.text.data

type PickerItemsHold* = object
  ## The blocks and text pages of the items, alive while held, for a view.
  blocks: seq[PickerItemBlock]
  pages: seq[PageSeq[char]]

proc hold*(items: PickerItems): PickerItemsHold =
  PickerItemsHold(blocks: items.blocks, pages: items.text.pages)

template itemAt*(view: PickerItemsView, i: int): PickerItem =
  view.blocks[i shr PickerBlockShift][i and (PickerBlockItems - 1)]

template keyAt*(view: PickerItemsView, i: int): openArray[char] =
  view.text.chars(view.itemAt(i).key)

proc cmpOrder*(order: PickerOrder, text: PickerTextPages, a, b: PickerItem): int =
  ## How `order` puts `a` and `b`, items that match alike, their keys in
  ## `text`; 0 to leave it to their indexes. A location goes by the path's
  ## bytes, then the line.
  case order
  of poArrival:
    0
  of poKey:
    cmpChars(text.chars(a.key), text.chars(b.key))
  of poLocation:
    if a.target.kind != ptkLocation or b.target.kind != ptkLocation:
      0
    else:
      # A source's hits are all under the root or none: the paths compare as
      # the absolute ones do. One that mixed them would need `pathOf` here.
      assert a.target.underRoot == b.target.underRoot
      let byPath =
        if a.target.text == b.target.text:
          0
        else:
          cmpChars(text.chars(a.target.text), text.chars(b.target.text))
      if byPath != 0:
        byPath
      else:
        cmp(a.target.line, b.target.line)

proc rootPrefix*(root: string): string =
  ## `root` ending in a separator; an empty root stays empty.
  if root.len == 0 or root[^1] in {DirSep, AltSep}:
    root
  else:
    root & DirSep

proc toPickerItems*(list: sink seq[PickerEntry]): PickerItems =
  for entry in list.mitems:
    result.add move(entry)

const
  StoppedNote* = "Stopped before the end"
    ## The note of a listing stopped, as by closing the picker.
  WaitingNote* = "Waiting for earlier searches to stop"
    ## The note of a live search not started yet: no thread is left for it, or
    ## earlier ones keep theirs while the prompt still changes.
