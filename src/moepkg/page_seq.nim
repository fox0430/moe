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

## A list of plain data whose large buffers are mapped pages, given back to
## the OS when dropped. Nim's allocator keeps freed blocks below about 1 GiB,
## and a list rebuilt a little longer each time can reuse none of them.
##
## A copy shares the buffer, counted atomically, until one side is changed.
##
## With a hook set (`setPagesBackHook`), dropped mapped buffers wait for
## `settlePages` on the thread that makes the lists. Mapping afresh costs a
## fault per page, so it may keep one in a `PageBuffer` for its next list.

import std/[algorithm, atomics, locks, typetraits]

when not defined(windows):
  import std/posix

type
  Head = object ## At the start of each buffer.
    rc: Atomic[int] ## References besides the first
    bytes: int ## The buffer's, the head included
    next: ptr Head ## In the buffers given back

  PageSeq*[T] = object
    head: ptr Head
    len: int

  PageBuffer* = object ## A mapped buffer kept for a later `newPageSeqUninit` it fits.
    head: ptr Head
    asked: int ## The bytes last asked of it

const
  HeadBytes = 32 ## The head with room for the items' alignment
  MapBytes = 1 shl 20
    ## Buffers from here up are mapped; smaller ones cost too little to matter.

static:
  doAssert sizeof(Head) <= HeadBytes

proc mapped(bytes: int): bool =
  when defined(windows):
    false
  else:
    bytes >= MapBytes

proc mappedLen*(T: typedesc): int =
  ## The fewest items of `T` whose list is mapped, given back to the OS when
  ## dropped: a shorter one comes from Nim's heap. Nothing is on Windows.
  (MapBytes - HeadBytes + sizeof(T) - 1) div sizeof(T)

proc roundBytes(bytes: int): int =
  ## The size to allocate for `bytes`: when mapped, in quarter steps between
  ## powers of two, so a list that grows a little takes the same size again.
  if not bytes.mapped:
    return bytes
  var power = MapBytes
  while power * 2 <= bytes:
    power *= 2
  let step = power div 4
  (bytes + step - 1) div step * step

when not defined(windows):
  var
    storeLock: Lock
    given: ptr Head ## Mapped buffers dropped since `settlePages`
    idle: Atomic[int] ## Mapped buffers given back or kept, not unmapped
    mapsMade: Atomic[int] ## For tests: buffers mapped so far
    pagesBack: Atomic[pointer] ## The hook, read by any thread
  initLock(storeLock)

  proc fits(bytes, asked: int): bool =
    ## Whether a buffer of `bytes` suits a list asking `asked`: at most half
    ## again as large, so `setLen` does not soon move the list out.
    bytes >= asked and 2 * bytes <= 3 * asked

  proc unmap(h: ptr Head) =
    discard munmap(h, h.bytes)

  proc unmapIdle(h: ptr Head) =
    discard idle.fetchSub(1, moRelaxed)
    unmap(h)

proc `=destroy`*(b: PageBuffer) =
  when not defined(windows):
    if b.head != nil:
      unmapIdle(b.head)

proc `=copy`*(dest: var PageBuffer, src: PageBuffer) {.error.}

proc setPagesBackHook*(hook: proc() {.nimcall, gcsafe, raises: [].}) =
  ## Keep dropped mapped buffers until `settlePages`, calling `hook` after
  ## each on the thread that dropped it, holding no lock.
  when not defined(windows):
    pagesBack.store(cast[pointer](hook), moRelease)

proc settlePages*(spare: var PageBuffer, keep: bool) =
  ## Unmap the buffers given back and `spare`'s. With `keep`, the largest that
  ## fits the size last asked of `spare` stays in it. Call on the thread that
  ## makes the lists, holding no lock.
  when not defined(windows):
    var drop: ptr Head
    withLock storeLock:
      drop = given
      given = nil
    if spare.head != nil:
      spare.head.next = drop
      drop = spare.head
      spare.head = nil
    if keep:
      var best: ptr Head
      var h = drop
      while h != nil:
        if h.bytes.fits(spare.asked) and (best == nil or h.bytes > best.bytes):
          best = h
        h = h.next
      if best != nil:
        var link = addr drop
        while link[] != best:
          link = addr link[].next
        link[] = best.next
        best.next = nil
        spare.head = best
    else:
      spare.asked = 0
    while drop != nil:
      let next = drop.next
      unmapIdle(drop)
      drop = next

proc allocBuffer(bytes: int, fresh: var bool, spare: ptr PageBuffer): ptr Head =
  ## A buffer of `bytes` (from `roundBytes`), `spare`'s when it fits; zeroed
  ## only when `fresh`. Never nil.
  when not defined(windows):
    if spare != nil:
      spare.asked = bytes
      if spare.head != nil and spare.head.bytes.fits(bytes):
        result = spare.head
        spare.head = nil
        result.next = nil
        discard idle.fetchSub(1, moRelaxed)
        fresh = false
        return
    if bytes.mapped:
      let p =
        mmap(nil, bytes, PROT_READ or PROT_WRITE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0)
      if p == MAP_FAILED:
        raise newException(OutOfMemDefect, "mmap of " & $bytes & " bytes failed")
      discard mapsMade.fetchAdd(1, moRelaxed)
      fresh = true
      result = cast[ptr Head](p)
      result.bytes = bytes
      return
  fresh = false
  result = cast[ptr Head](allocShared(bytes))
  result.rc.store(0, moRelaxed)
  result.bytes = bytes
  result.next = nil

proc freeBuffer(h: ptr Head) =
  when not defined(windows):
    if h.bytes.mapped:
      let hook = cast[proc() {.nimcall, gcsafe, raises: [].}](pagesBack.load(moAcquire))
      if hook == nil:
        unmap(h)
        return
      h.rc.store(0, moRelaxed)
      discard idle.fetchAdd(1, moRelaxed)
      withLock storeLock:
        h.next = given
        given = h
      hook()
      return
  deallocShared(h)

proc `=destroy`*[T](x: PageSeq[T]) =
  if x.head != nil and x.head.rc.fetchSub(1, moAcquireRelease) == 0:
    freeBuffer(x.head)

proc `=wasMoved`*[T](x: var PageSeq[T]) =
  x.head = nil
  x.len = 0

proc `=copy`*[T](dest: var PageSeq[T], src: PageSeq[T]) =
  if src.head != nil:
    discard src.head.rc.fetchAdd(1, moRelaxed)
  `=destroy`(dest)
  dest.head = src.head
  dest.len = src.len

proc `=dup`*[T](src: PageSeq[T]): PageSeq[T] =
  if src.head != nil:
    discard src.head.rc.fetchAdd(1, moRelaxed)
  result.head = src.head
  result.len = src.len

proc data[T](x: PageSeq[T]): ptr UncheckedArray[T] =
  if x.head == nil:
    nil
  else:
    cast[ptr UncheckedArray[T]](cast[uint](x.head) + HeadBytes)

proc capacity[T](x: PageSeq[T]): int =
  if x.head == nil:
    0
  else:
    (x.head.bytes - HeadBytes) div sizeof(T)

proc shared[T](x: PageSeq[T]): bool =
  x.head != nil and x.head.rc.load(moAcquire) > 0

proc resize[T](x: var PageSeq[T], cap: int, spare: ptr PageBuffer = nil): bool =
  ## Move `x` to a buffer of its own for `cap >= x.len` items, `spare`'s when
  ## it fits. Returns whether the room past the items is zeroed.
  static:
    doAssert supportsCopyMem(T), "PageSeq holds plain data only"
    # allocShared aligns small buffers to 16 bytes only.
    doAssert alignof(T) <= 16
  var fresh: bool
  let h = allocBuffer(roundBytes(HeadBytes + cap * sizeof(T)), fresh, spare)
  if x.len > 0:
    copyMem(cast[pointer](cast[uint](h) + HeadBytes), x.data, x.len * sizeof(T))
  let len = x.len
  `=destroy`(x)
  x.head = h
  x.len = len
  fresh

proc makeUnique[T](x: var PageSeq[T]) =
  ## Give `x` a buffer of its own, to change.
  if x.shared:
    discard x.resize(x.len)

proc newPageSeqUninit*[T](len: Natural): PageSeq[T] =
  ## `len` items, their values undefined.
  if len > 0:
    discard result.resize(len)
    result.len = len

proc newPageSeqUninit*[T](len: Natural, spare: var PageBuffer): PageSeq[T] =
  ## The same in `spare`'s buffer when it fits. `spare` notes the size for
  ## `settlePages`.
  if len > 0:
    discard result.resize(len, spare.addr)
    result.len = len

proc newPageSeq*[T](len: Natural): PageSeq[T] =
  ## `len` items, zeroed.
  if len > 0:
    if not result.resize(len):
      zeroMem(result.data, len * sizeof(T))
    result.len = len

proc len*[T](x: PageSeq[T]): int =
  x.len

template checkIndex(x: PageSeq, i: int) =
  when compileOption("boundChecks"):
    if i < 0 or i >= x.len:
      raise newException(IndexDefect, "index " & $i & " not in 0 .. " & $(x.len - 1))

proc `[]`*[T](x: PageSeq[T], i: int): lent T =
  checkIndex(x, i)
  x.data[i]

proc `[]=`*[T](x: var PageSeq[T], i: int, value: sink T) =
  checkIndex(x, i)
  x.makeUnique()
  x.data[i] = value

proc setLen*[T](x: var PageSeq[T], len: Natural) =
  ## As `seq`'s: added items are zeroed. A mapped buffer left over half empty
  ## is replaced by one that fits.
  if len <= x.len:
    # Changes no item, so a shared buffer stays shared.
    x.len = len
    if len == 0:
      x = PageSeq[T]()
    elif not x.shared and x.head.bytes.mapped and
        roundBytes(HeadBytes + len * sizeof(T)) <= x.head.bytes div 2:
      # Not when shared: a copy would free nothing.
      discard x.resize(len)
    return
  if len > x.capacity or x.shared:
    let room = if x.shared: x.len else: x.capacity
    if x.resize(max(len, room + room div 2)):
      x.len = len
      return
  zeroMem(x.data[x.len].addr, (len - x.len) * sizeof(T))
  x.len = len

proc add*[T](x: var PageSeq[T], value: sink T) =
  if x.len == x.capacity or x.shared:
    discard x.resize(max(4, x.len * 2))
  x.data[x.len] = value
  inc x.len

iterator items*[T](x: PageSeq[T]): T =
  for i in 0 ..< x.len:
    yield x.data[i]

iterator pairs*[T](x: PageSeq[T]): (int, T) =
  for i in 0 ..< x.len:
    yield (i, x.data[i])

proc dataOf*[T](x: PageSeq[T]): ptr UncheckedArray[T] =
  ## The items, to read from other threads; nil when empty.
  x.data

proc writableDataOf*[T](x: var PageSeq[T]): ptr UncheckedArray[T] =
  ## The items, to write in place, unshared first.
  x.makeUnique()
  x.data

template sort*[T](x: var PageSeq[T], cmp: untyped) =
  ## Sort the items in place with `cmp`, as `algorithm.sort`.
  if x.len > 0:
    let items = x.writableDataOf
    algorithm.sort(toOpenArray(items, 0, x.len - 1), cmp)

proc checkedFirst(len, first, last: int): int =
  ## `first`, after a bounds check of `first .. last`.
  when compileOption("boundChecks"):
    if last < first - 1 or (last >= first and (first < 0 or last >= len)):
      raise newException(
        IndexDefect, $first & " .. " & $last & " not in 0 .. " & $(len - 1)
      )
  first

template toOpenArray*[T](x: PageSeq[T]): openArray[T] =
  ## All the items, to read only: the buffer may be shared.
  toOpenArray(x.dataOf, 0, x.len - 1)

template toOpenArray*[T](x: PageSeq[T], first, last: int): openArray[T] =
  ## The items `first .. last`, to read only.
  toOpenArray(x.dataOf, checkedFirst(x.len, first, last), last)

proc toPageSeq*[T](items: openArray[T]): PageSeq[T] =
  result = newPageSeqUninit[T](items.len)
  if items.len > 0:
    copyMem(result.data, items[0].unsafeAddr, items.len * sizeof(T))

when not defined(windows):
  proc pagesHeld*(): int =
    ## For tests: the mapped buffers given back or kept, not unmapped.
    idle.load(moRelaxed)

  proc pagesMapped*(): int =
    ## For tests: the buffers mapped so far.
    mapsMade.load(moRelaxed)
