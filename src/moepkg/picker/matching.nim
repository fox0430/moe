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

## Matching a picker's items on a thread of its own, across frames. The main
## thread asks for a query and takes each list the thread makes; a newer
## query stops the one before. A query that adds to the last matches only
## what that one matched, and items added later are matched alone and merged
## in.
##
## One matching thread and one pool of workers serve the process, made with
## the first query and never joined. What the thread made last for a session
## is the session's `PickerMatchState`. The thread reads the keys where they
## are, which `PickerItems` never moves, so the main thread may add items
## meanwhile but change neither the items nor the state otherwise until
## `stopMatching` returned. The main thread holds what the thread reads, so a
## session may go meanwhile.
##
## On a lone CPU the matching waits while the main thread is busy
## (`setMainBusy`), so a frame takes no longer.

import std/[algorithm, atomics, locks, options, os, strutils, times]
import std/typedthreads

import ../types/picker_types
import ../[chunk_pool, cpu_count]

when not defined(windows):
  from std/posix import
    TPollfd, Tnfds, POLLIN, poll, read, write, pipe, fcntl, F_SETFD, FD_CLOEXEC,
    F_SETFL, O_NONBLOCK, errno, EINTR

const
  CheckEvery = 64 ## Items matched or merged between looks at the request.
  ChunkItems = 1024 ## Items a worker takes at a time
  CopyEvery = 1024 ## Ranks copied whole between looks at the request
  FewRatio = 4
    ## How many times as long a list is, in a segment of a merge of two, for
    ## the other's ranks to be found in it rather than both merged rank by rank

type
  Request = object
    state: ptr PickerMatchStateObj
    gen: int
    query: string
    fuzzy: bool
    order: PickerOrder
    items: PickerItemsView
    growing: bool ## More items may come for this query

  Made* = object ## A list the matching thread made, or why it made none.
    gen*: int
    query*: string
    fuzzy*: bool
    covered*: int
    ranks*: RankList
    failed*: bool ## The list is empty for a failure, not for no match

  Shared = object
    lock: Lock
    wake: Cond ## For the thread: a request or `pagesBack`
    idle: Cond ## For a stop: the thread let go of a session
    mainIdle: Cond ## For a run waiting on the main thread
    gen: Atomic[int] ## The latest request's; a run that sees another stops
    asked: bool ## `request` waits for the thread
    request: Request
    running: ptr PickerMatchStateObj ## The session the thread works for
    growing: bool ## The last request taken's
    pagesBack: bool ## The thread is to call `settlePages`
    hasMade: bool
    made: Made
    madeFor: ptr PickerMatchStateObj
    failures: seq[string] ## What went wrong, until taken
    signaled: Atomic[bool] ## A byte was written since the main thread took one
    pausing: Atomic[bool] ## A lone CPU: runs wait while the main thread is busy
    mainBusy: Atomic[bool]
    held: Atomic[bool] ## For tests: runs wait until let go
    failing: Atomic[bool] ## For tests: each merge fails, as a bug in one would
    holdingInserts: Atomic[bool]
      ## For tests: inserts wait for a newer request or until let go
    heldInInsert: Atomic[bool] ## For tests: an insert waited so
    inserts: Atomic[int] ## For tests: segments merged by inserting the few
    when not defined(windows):
      readFd, writeFd: cint ## Written to as a list is made; -1 when none
    pool: ChunkPool
    parts: int ## Segments a merge is split into
    threaded: bool ## The thread runs; else the main thread matches in place

  View = object ## What the comparisons read.
    items: ptr PickerItemsView
    keyRanks: ptr UncheckedArray[int32]
    known: int
    order: PickerOrder

  MatchJob = object
    view: View
    pattern: ptr FuzzyPattern
    again: ptr UncheckedArray[FuzzyRank] ## Ranks matched again, to narrow them
    againLen: int
    first: int ## The items from here on are matched after them
    gen: int
    outs: ptr UncheckedArray[RankList]

  MergeJob = object
    view: View
    lists: ptr UncheckedArray[RankList]
    listCount: int
    splitters: ptr UncheckedArray[FuzzyRank]
    splitterCount: int
    output: ptr UncheckedArray[FuzzyRank]
    gen: int

  Held = object
    state: PickerMatchState
    items: PickerItemsHold

var
  shared: ptr Shared
  matchingThread: Thread[ptr Shared]

var
  busyDepth = 0 ## The main thread's callbacks under way, nested ones too
  genBeforeStart = 0 ## The generations given before the thread was made

let held = create(seq[Held])
  ## What the thread may read, its references the main thread's alone. Never
  ## freed: the thread may still run as the process ends.

when not defined(release):
  var locksHeld {.threadvar.}: int ## This thread holds `s.lock`

template locked(s: ptr Shared, body: untyped) =
  ## `body` holding `s.lock`. Drop no `PageSeq` in it: its hook takes the lock.
  withLock s.lock:
    when defined(release):
      body
    else:
      inc locksHeld
      try:
        body
      finally:
        dec locksHeld

# Waiting on the other thread ------------------------------------------------

proc stale(s: ptr Shared, gen: int): bool =
  s.gen.load(moRelaxed) != gen

proc mustWait(s: ptr Shared): bool =
  # Matching in place on the main thread waits for nothing.
  s.threaded and (
    s.held.load(moRelaxed) or (s.pausing.load(moRelaxed) and s.mainBusy.load(moRelaxed))
  )

proc waitForMain(s: ptr Shared, gen: int) =
  ## On a lone CPU, let a busy main thread have it.
  if s.mustWait:
    s.locked:
      while s.mustWait and not s.stale(gen):
        wait(s.mainIdle, s.lock)

proc signalMade(s: ptr Shared) =
  ## A lost byte costs the main thread one wait, so failures are ignored.
  when not defined(windows):
    if s.writeFd >= 0:
      var b = 1'u8
      while write(s.writeFd, addr b, 1) < 0 and errno == EINTR:
        discard

proc drainWakes(s: ptr Shared): int =
  ## Read away the bytes in the pipe; how many there were.
  when not defined(windows):
    if s.readFd >= 0:
      var buf: array[64, byte]
      while true:
        let n = read(s.readFd, addr buf, buf.len)
        if n > 0:
          result += n
        elif n < 0 and errno == EINTR:
          continue
        else:
          break

proc waitMade(s: ptr Shared, timeout: Duration) =
  ## Waits up to `timeout` for the next list, rounded to milliseconds.
  let ms = (timeout.inMicroseconds + 500) div 1000
  if ms <= 0:
    return
  when defined(windows):
    sleep(1)
  else:
    if s.readFd < 0:
      sleep(1)
      return
    var pfd = TPollfd(fd: s.readFd, events: POLLIN)
    if poll(addr pfd, Tnfds(1), cint(min(ms, int32.high))) > 0:
      # Bytes left over would wake every wait after.
      discard s.drainWakes()

# Matching ---------------------------------------------------------------

proc cmpRanks(v: View, a, b: FuzzyRank): int =
  ## matchfuzzy()'s order, the key breaking a tie before the index in
  ## the session's order, as the session's `cmpRanks` does.
  if v.order != poArrival and a.score == b.score and a.exact == b.exact:
    # The session's order, ties already broken by the index.
    if a.index < v.known and b.index < v.known:
      return cmp(v.keyRanks[a.index], v.keyRanks[b.index])
    result = cmpOrder(
      v.order, v.items[].text, v.items[].itemAt(a.index), v.items[].itemAt(b.index)
    )
    if result != 0:
      return
  result = cmpFuzzyRank(a, b)

proc itemAt(j: ptr MatchJob, at: int): int =
  if at < j.againLen:
    j.again[at].index
  else:
    j.first + at - j.againLen

proc matchChunk(j: ptr MatchJob, first, last: int) {.nimcall, gcsafe, raises: [].} =
  ## Match the items `first ..< last` of the job and sort them. Left unmade
  ## when a newer request comes.
  {.cast(gcsafe).}:
    let s = shared
  var matcher: FuzzyMatcher
  var ranks: RankList
  let empty = j.pattern[].isEmpty
  var at = first
  while at < last:
    if s.stale(j.gen):
      return
    s.waitForMain(j.gen)
    for k in at ..< min(at + CheckEvery, last):
      let item = j.itemAt(k)
      if empty:
        ranks.add FuzzyRank(index: item)
      else:
        let rank = matcher.fuzzyRank(j.pattern[], j.view.items[].keyAt(item), item)
        if rank.isSome:
          ranks.add rank.get
    at = min(at + CheckEvery, last)
  let view = j.view
  ranks.sort(
    proc(a, b: FuzzyRank): int =
      view.cmpRanks(a, b)
  )
  j.outs[first div ChunkItems] = move ranks

proc lowerBound(v: View, list: openArray[FuzzyRank], rank: FuzzyRank): int =
  var hi = list.len
  while result < hi:
    let mid = (result + hi) div 2
    if v.cmpRanks(list[mid], rank) < 0:
      result = mid + 1
    else:
      hi = mid

proc insertFew(
    s: ptr Shared, j: ptr MergeJob, few, big: openArray[FuzzyRank], at: int
): bool =
  ## Merge `few` into the far longer `big` at `at` in the output: each found
  ## by galloping on from the last, the ranks of `big` between copied whole.
  ## False when a newer request came.
  discard s.inserts.fetchAdd(1, moRelaxed)
  let v = j.view
  var taken = 0 # In `big`
  var outAt = at
  template look() =
    if s.threaded and s.holdingInserts.load(moRelaxed):
      s.heldInInsert.store(true)
      while s.holdingInserts.load(moRelaxed) and not s.stale(j.gen):
        sleep(1)
    if s.stale(j.gen):
      return false
    s.waitForMain(j.gen)

  template copyBig(upTo: int) =
    while taken < upTo:
      let n = min(upTo - taken, CopyEvery)
      copyMem(j.output[outAt].addr, big[taken].unsafeAddr, n * sizeof(FuzzyRank))
      outAt += n
      taken += n
      if n == CopyEvery:
        look()

  for i, rank in few:
    if i mod CheckEvery == CheckEvery - 1:
      look()
    # Past every rank of `big` before `rank` by steps that double, then search
    # the last step.
    var lo = taken
    var step = 1
    while lo + step <= big.len and v.cmpRanks(big[lo + step - 1], rank) < 0:
      lo += step
      step *= 2
    let hi = min(lo + step - 1, big.len)
    copyBig(lo + v.lowerBound(big.toOpenArray(lo, hi - 1), rank))
    j.output[outAt] = rank
    inc outAt
  copyBig(big.len)
  true

proc mergeSegment(j: ptr MergeJob, first, last: int) {.nimcall, gcsafe, raises: [].} =
  ## Merge the segments `first ..< last` of the lists, each the ranks between
  ## two splitters, into their places in the output.
  {.cast(gcsafe).}:
    let s = shared
  if s.failing.load(moRelaxed):
    raise newException(IndexDefect, "a merge failed for a test")
  let v = j.view
  for part in first ..< last:
    var los = newSeq[int](j.listCount)
    var his = newSeq[int](j.listCount)
    var at = 0
    for k in 0 ..< j.listCount:
      los[k] = (
        if part == 0: 0
        else: v.lowerBound(j.lists[k].toOpenArray, j.splitters[part - 1])
      )
      his[k] =
        if part == j.splitterCount:
          j.lists[k].len
        else:
          v.lowerBound(j.lists[k].toOpenArray, j.splitters[part])
      at += los[k]
    if j.listCount == 2:
      # As a list grows, the items added since: a heap compares for each rank
      # of both lists, this about twice the log of the gap for each of the few.
      let (few, big) = (if his[0] - los[0] <= his[1] - los[1]: (0, 1)
      else: (1, 0))
      if (his[few] - los[few]) * FewRatio <= his[big] - los[big]:
        if not s.insertFew(
          j,
          j.lists[few].toOpenArray(los[few], his[few] - 1),
          j.lists[big].toOpenArray(los[big], his[big] - 1),
          at,
        ):
          return
        continue
    var heap: seq[int]
    template less(x, y: int): bool =
      v.cmpRanks(j.lists[x][los[x]], j.lists[y][los[y]]) < 0

    proc down(heap: var seq[int], start: int) =
      var i = start
      while true:
        var least = i
        let l = 2 * i + 1
        let r = l + 1
        if l < heap.len and less(heap[l], heap[least]):
          least = l
        if r < heap.len and less(heap[r], heap[least]):
          least = r
        if least == i:
          break
        swap heap[i], heap[least]
        i = least

    for k in 0 ..< j.listCount:
      if los[k] < his[k]:
        heap.add k
    for i in countdown(heap.len div 2 - 1, 0):
      down(heap, i)
    var count = 0
    while heap.len > 0:
      inc count
      if count mod CheckEvery == 0:
        if s.stale(j.gen):
          return
        s.waitForMain(j.gen)
      let k = heap[0]
      j.output[at] = j.lists[k][los[k]]
      inc at
      inc los[k]
      if los[k] >= his[k]:
        heap[0] = heap[^1]
        heap.setLen heap.len - 1
      if heap.len > 0:
        down(heap, 0)

proc mergeLists(
    s: ptr Shared, view: View, lists: var seq[RankList], gen: int, spare: var PageBuffer
): Option[RankList] =
  ## The sorted `lists` in one, merged in segments on the pool; none when a
  ## newer request came.
  var total = 0
  var nonEmpty = 0
  for list in lists:
    total += list.len
    if list.len > 0:
      inc nonEmpty
  if nonEmpty <= 1:
    for list in lists.mitems:
      if list.len > 0:
        return some(move list)
    return some(RankList())
  var merged = newPageSeqUninit[FuzzyRank](total, spare)
  # Splitters from a sample of every list, so the segments are about even.
  var samples: seq[FuzzyRank]
  let step = max(1, total div (s.parts * 16))
  for list in lists:
    var i = step div 2
    while i < list.len:
      samples.add list[i]
      i += step
  samples.sort(
    proc(a, b: FuzzyRank): int =
      view.cmpRanks(a, b)
  )
  var splitters: seq[FuzzyRank]
  if samples.len > 0:
    for part in 1 ..< s.parts:
      let rank = samples[min(samples.len - 1, part * samples.len div s.parts)]
      if splitters.len == 0 or view.cmpRanks(splitters[^1], rank) < 0:
        splitters.add rank
  var job = MergeJob(
    view: view,
    lists: cast[ptr UncheckedArray[RankList]](lists[0].addr),
    listCount: lists.len,
    splitters:
      if splitters.len > 0:
        cast[ptr UncheckedArray[FuzzyRank]](splitters[0].addr)
      else:
        nil,
    splitterCount: splitters.len,
    output: merged.writableDataOf,
    gen: gen,
  )
  block:
    var run = startChunks(s.pool, splitters.len + 1, 1, mergeSegment, addr job)
    run.wait()
  if s.stale(gen):
    return none(RankList)
  some(merged)

proc matchSome(
    s: ptr Shared,
    view: View,
    pattern: var FuzzyPattern,
    again: openArray[FuzzyRank],
    first, last, gen: int,
    spare: var PageBuffer,
): Option[RankList] =
  ## The ranks of the items of `again` and of `first ..< last`, sorted; none
  ## when a newer request came.
  let count = again.len + max(last - first, 0)
  if count == 0:
    return some(RankList())
  var lists = newSeq[RankList]((count + ChunkItems - 1) div ChunkItems)
  var job = MatchJob(
    view: view,
    pattern: addr pattern,
    again:
      if again.len > 0:
        cast[ptr UncheckedArray[FuzzyRank]](again[0].unsafeAddr)
      else:
        nil,
    againLen: again.len,
    first: first,
    gen: gen,
    outs: cast[ptr UncheckedArray[RankList]](lists[0].addr),
  )
  block:
    var run = startChunks(s.pool, count, ChunkItems, matchChunk, addr job)
    while not s.stale(gen) and run.help(1) == 1:
      discard
    run.stop()
    run.wait()
  if s.stale(gen):
    return none(RankList)
  s.mergeLists(view, lists, gen, spare)

proc learnKeyRanks(
    st: ptr PickerMatchStateObj, order: PickerOrder, pattern: FuzzyPattern
) =
  ## Keep the places in the session's order an empty query found for more
  ## items than known.
  if order == poArrival or not pattern.isEmpty or st.keyRanks.len >= st.covered:
    return
  assert st.ranks.len == st.covered, "an empty query ranks every item once"
  st.keyRanks.setLen st.covered
  let places = st.keyRanks.writableDataOf
  var place = 0'i32
  for rank in st.ranks:
    places[rank.index] = place
    inc place

proc publish(s: ptr Shared, r: Request, made: sink Made, failure = "") =
  ## Give the main thread `made` and any `failure`, waking it unless a wake
  ## is still pending, so the pipe holds a byte or so.
  var wake: bool
  var old = made # Swapped for the one replaced, to drop it after the lock
  s.locked:
    if failure.len > 0:
      s.failures.add failure
    swap(s.made, old)
    s.madeFor = r.state
    s.hasMade = true
    wake = not s.signaled.exchange(true)
  if wake:
    s.signalMade()

proc step(s: ptr Shared, r: var Request, spare: var PageBuffer) =
  ## Bring the session's state up to the request and give the list to the
  ## main thread, unless a newer request comes first: the state is then left
  ## as it was.
  let st = r.state
  var pattern = initFuzzyPattern(r.query, r.fuzzy)
  var view = View(items: addr r.items, order: r.order)
  if st.keyRanks.len > 0:
    view.keyRanks = st.keyRanks.dataOf
    view.known = st.keyRanks.len
  let count = r.items.count
  var lists: seq[RankList]
  var matched: Option[RankList]
  var noSpare: PageBuffer # For a list merged into the one made below
  let sameQuery = st.made and st.query == r.query and st.fuzzy == r.fuzzy
  if sameQuery:
    # The same query: only the items added since.
    matched = s.matchSome(view, pattern, [], st.covered, count, r.gen, noSpare)
    if matched.isNone:
      return
    # Put back below when stopped: the merge leaves the lists as they were.
    lists = @[move st.ranks, move matched.get]
  elif st.made and st.query.len > 0 and st.fuzzy == r.fuzzy and
      r.query.startsWith(st.query):
    # A longer or an added word matches fewer items: only the ones the last
    # query matched, then the items added since.
    matched =
      s.matchSome(view, pattern, st.ranks.toOpenArray, st.covered, count, r.gen, spare)
    if matched.isNone:
      return
    lists = @[move matched.get]
  elif pattern.isEmpty and r.order != poArrival and st.keyRanks.len > 0:
    # The items whose places are known are in order already. Zeroed, so a
    # hole in the places would only misorder.
    var known = newPageSeq[FuzzyRank](st.keyRanks.len)
    let slots = known.writableDataOf
    for item, place in st.keyRanks:
      slots[place] = FuzzyRank(index: item)
    matched = s.matchSome(view, pattern, [], st.keyRanks.len, count, r.gen, noSpare)
    if matched.isNone:
      return
    lists = @[move known, move matched.get]
  else:
    matched = s.matchSome(view, pattern, [], 0, count, r.gen, spare)
    if matched.isNone:
      return
    lists = @[move matched.get]
  var ranks = s.mergeLists(view, lists, r.gen, spare)
  if ranks.isNone:
    if sameQuery:
      st.ranks = move lists[0]
    return
  st.made = true
  st.query = r.query
  st.fuzzy = r.fuzzy
  st.covered = count
  st.ranks = move ranks.get
  st.learnKeyRanks(r.order, pattern)
  s.publish(
    r, Made(gen: r.gen, query: r.query, fuzzy: r.fuzzy, covered: count, ranks: st.ranks)
  )

proc runStep(s: ptr Shared, r: var Request, spare: var PageBuffer) =
  ## `step`, a failure given to the main thread with an empty list. The state
  ## is reset, so the next step matches every item.
  try:
    s.step(r, spare)
  except CatchableError, Defect:
    let e = getCurrentException()
    r.state.made = false
    r.state.keyRanks = PageSeq[int32]()
    s.publish(
      r,
      Made(
        gen: r.gen, query: r.query, fuzzy: r.fuzzy, covered: r.items.count, failed: true
      ),
      $e.name & ": " & e.msg,
    )

proc matchingMain(s: ptr Shared) {.thread.} =
  var spare: PageBuffer
    ## For request `gen`'s next list, made a little longer as its items grow
  var gen = -1 ## The last request taken
  while true:
    var r: Request
    var asked, keep: bool
    s.locked:
      while not s.asked and not s.pagesBack:
        wait(s.wake, s.lock)
      s.pagesBack = false
      if s.asked:
        asked = true
        r = move s.request
        s.asked = false
        s.running = r.state
        # Even if no longer growing: this last list may take the spare.
        keep = r.gen == gen
        gen = r.gen
        s.growing = r.growing
      else:
        keep = s.growing and not s.stale(gen)
    settlePages(spare, keep)
    if asked:
      s.runStep(r, spare)
      s.locked:
        s.running = nil
        broadcast s.idle
        # The spare may be of no more use.
        s.pagesBack = true

proc settleSoon(s: ptr Shared) =
  ## Have the thread call `settlePages`. Call holding the lock.
  s.pagesBack = true
  signal s.wake

proc pagesBack() {.nimcall, gcsafe, raises: [].} =
  ## The hook for `setPagesBackHook`.
  {.cast(gcsafe).}:
    let s = shared
  when not defined(release):
    assert locksHeld == 0, "a list of mapped pages dropped holding the lock"
  s.locked:
    s.settleSoon()

# The main thread's side --------------------------------------------------

proc start(): ptr Shared =
  ## The thread and its pool, made on first use.
  if shared != nil:
    return shared
  let s = cast[ptr Shared](allocShared0(sizeof(Shared)))
  initLock(s.lock)
  initCond(s.wake)
  initCond(s.idle)
  initCond(s.mainIdle)
  let processors = usableProcessors()
  # The thread and the workers leave the main thread a CPU of its own.
  s.pool = newChunkPool(processors - 2)
  s.parts = 2 * max(processors - 1, 1)
  when not defined(windows):
    var fds: array[2, cint]
    if pipe(fds) == 0:
      for fd in fds:
        discard fcntl(fd, F_SETFD, FD_CLOEXEC)
        discard fcntl(fd, F_SETFL, O_NONBLOCK)
      (s.readFd, s.writeFd) = (fds[0], fds[1])
    else:
      (s.readFd, s.writeFd) = (-1.cint, -1.cint)
  s.gen.store(genBeforeStart)
  shared = s
  try:
    createThread(matchingThread, matchingMain, s)
    s.threaded = true
    setPagesBackHook(pagesBack)
    s.pausing.store(processors == 1)
    s.mainBusy.store(busyDepth > 0)
  except ResourceExhaustedError:
    # The main thread matches as it asks, a frame waiting for it.
    discard
  s

proc letGo(s: ptr Shared, gone: var seq[Held]) =
  ## Move to `gone` what the thread reads no more, to drop after the lock. A
  ## state with a list not taken stays: a new state at its address would take
  ## that list.
  var kept = 0
  for i in 0 ..< held[].len:
    let st = cast[ptr PickerMatchStateObj](held[][i].state)
    if st == s.running or (s.asked and s.request.state == st) or
        (s.hasMade and s.madeFor == st):
      if kept != i:
        held[][kept] = move held[][i]
      inc kept
    else:
      gone.add move held[][i]
  held[].setLen kept

proc showBusy(s: ptr Shared, busy: bool) =
  s.mainBusy.store(busy)
  if not busy:
    s.locked:
      broadcast s.mainIdle

proc setMainBusy*(busy: bool) =
  ## The main thread begins or ends a piece of work, which may nest. On a
  ## lone CPU the matching waits while it is at one; a wait for a list does
  ## not count.
  busyDepth += (if busy: 1 else: -1)
  let s = shared
  if s != nil and s.pausing.load(moRelaxed):
    s.showBusy(busyDepth > 0)

proc nextGen*(): int =
  ## A new request's generation; the matching for any before stops. Starts no
  ## thread, as an empty query needs none.
  let s = shared
  if s == nil:
    inc genBeforeStart
    return genBeforeStart
  result = s.gen.fetchAdd(1) + 1
  s.locked:
    s.settleSoon()

proc currentGen*(): int =
  if shared == nil:
    genBeforeStart
  else:
    shared.gen.load()

proc askMatching*(
    state: PickerMatchState,
    gen: int,
    query: string,
    fuzzy: bool,
    order: PickerOrder,
    items: PickerItems,
    growing: bool,
) =
  ## Ask for the list of `query` over `items`, as request `gen`, `growing`
  ## when more items may come. One asked before and not taken by the thread
  ## yet is dropped.
  let s = start()
  var r = Request(
    state: cast[ptr PickerMatchStateObj](state),
    gen: gen,
    query: query,
    fuzzy: fuzzy,
    order: order,
    items: items.view,
    growing: growing,
  )
  if not s.threaded:
    var noSpare: PageBuffer # Nothing is given back to keep
    s.runStep(r, noSpare)
    return
  var gone: seq[Held]
  # Swapped out with the old hold, dropped after the lock.
  var hold = items.hold
  s.locked:
    s.request = move r
    s.asked = true
    signal s.wake
    # The items only grew since asked before, so their blocks hold those.
    var found = false
    for h in held[].mitems:
      if h.state == state:
        swap h.items, hold
        found = true
        break
    if not found:
      held[].add Held(state: state, items: move hold)
    s.letGo(gone)

proc endGrowing*() =
  ## The listing ended: the items asked for last grow no more.
  let s = shared
  if s == nil:
    return
  s.locked:
    if s.asked:
      # Its list may still take the spare.
      s.request.growing = false
    elif s.growing:
      s.growing = false
      s.settleSoon()

proc takeMade*(state: PickerMatchState): Option[Made] =
  ## The last list the thread made for `state`, once.
  let s = shared
  if s == nil:
    return
  # Read the wake first: one for a list made after the flag is cleared stays.
  if s.signaled.load():
    discard s.drainWakes()
  var gone: seq[Held]
  s.locked:
    s.signaled.store(false)
    if s.hasMade and s.madeFor == cast[ptr PickerMatchStateObj](state):
      s.hasMade = false
      result = some(move s.made)
    s.letGo(gone)

proc takeFailures*(): seq[string] =
  ## What went wrong matching since last taken, for any session.
  let s = shared
  if s == nil:
    return
  s.locked:
    result = move s.failures

proc waitMade*(timeout: Duration) =
  ## Wait up to `timeout` for the thread to make a list, letting it have a
  ## lone CPU meanwhile.
  let s = shared
  if s == nil:
    return
  let busy = s.pausing.load(moRelaxed) and busyDepth > 0
  if busy:
    s.showBusy(false)
  s.waitMade(timeout)
  if busy:
    s.showBusy(true)

proc stopMatching*(state: PickerMatchState) =
  ## Stop matching for `state` and wait for the thread to let go of it: the
  ## session's items and state are the main thread's again.
  let s = shared
  if s == nil or state.isNil:
    return
  let st = cast[ptr PickerMatchStateObj](state)
  discard s.gen.fetchAdd(1)
  var gone: seq[Held]
  var made: Made # Dropped after the lock
  s.locked:
    if s.asked and s.request.state == st:
      s.asked = false
      s.request = Request()
    broadcast s.mainIdle
    while s.running == st:
      wait(s.idle, s.lock)
    # A list made as the stop came: the items may change once it returns.
    if s.hasMade and s.madeFor == st:
      s.hasMade = false
      made = move s.made
    s.letGo(gone)
    s.settleSoon()

proc matchingThreaded*(): bool =
  ## Whether the matching runs on a thread of its own.
  start().threaded

proc matchingWaitsForMain*(): bool =
  ## Whether the matching waits while the main thread is busy, as on a lone
  ## CPU: it runs while the main thread waits for a list or is idle between
  ## its pieces of work (`setMainBusy`).
  let s = shared
  s != nil and s.pausing.load(moRelaxed)

proc pauseForMain*(on: bool) =
  ## For tests: make the matching wait for a busy main thread, as on a lone
  ## CPU, or not.
  let s = start()
  if s.threaded:
    s.pausing.store(on)
    s.showBusy(on and busyDepth > 0)

proc holdMatching*(on: bool) =
  ## For tests: make the matching wait until let go, or let it go.
  let s = start()
  s.held.store(on)
  if not on:
    s.locked:
      broadcast s.mainIdle

proc failMerges*(on: bool) =
  ## For tests: make each merge fail, as a bug in one would, or not.
  start().failing.store(on)

proc holdInserts*(on: bool) =
  ## For tests: make each insert of the few wait for a newer request or until
  ## let go, or let it go.
  let s = start()
  s.heldInInsert.store(false)
  s.holdingInserts.store(on)

proc heldInInsert*(): bool =
  ## For tests: whether an insert waited since `holdInserts`.
  start().heldInInsert.load(moRelaxed)

proc fewInserts*(): int =
  ## For tests: the segments merged so far by inserting the few.
  start().inserts.load(moRelaxed)

proc madeGen*(state: PickerMatchState): int =
  ## For tests: the request of the list made for `state` and not taken; -1
  ## with none.
  result = -1
  let s = shared
  if s == nil or state.isNil:
    return
  s.locked:
    if s.hasMade and s.madeFor == cast[ptr PickerMatchStateObj](state):
      result = s.made.gen

proc matchingFor*(state: PickerMatchState): bool =
  ## For tests: whether the thread works for `state`.
  let s = shared
  if s == nil or state.isNil:
    return false
  s.locked:
    result = s.running == cast[ptr PickerMatchStateObj](state)

proc matchingStarted*(): bool =
  ## For tests: whether the thread and its pool were made.
  shared != nil

proc pendingWakes*(): int =
  ## For tests: the bytes waiting in the pipe that wakes the main thread,
  ## read away.
  let s = shared
  if s != nil:
    result = s.drainWakes()
