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

## A pool of worker threads for CPU work that a caller splits into chunks,
## such as matching the picker's items. The caller runs chunks too, so a run
## always progresses, even when no worker is free or none could be created.
##
## It is kept apart from shirabe's pool: a search there keeps its workers
## while its result queue is full, and a job stuck in a slow mount keeps its
## worker, so chunks queued behind them would get none. The workers start
## with the first run and are never joined.

import std/[atomics, locks, typedthreads]

const maxWorkers* = 1024 ## The most workers a pool creates.

type
  ChunkProc*[T] = proc(context: ptr T, first, last: int) {.nimcall, gcsafe, raises: [].}
    ## Works on the items `first ..< last`. Runs on a worker or the caller's
    ## thread alongside other chunks of the run, so it may only read what the
    ## chunks share and write what its range owns. A Defect fails the run and
    ## gives up the unclaimed chunks (needs `--panics:off`); see `wait`.

  RawChunkProc =
    proc(context: pointer, first, last: int) {.nimcall, gcsafe, raises: [].}

  ChunksState* = enum
    csRunning ## Chunks are left to claim or still running
    csDone ## Every chunk ran
    csStopped ## `stop` gave up a chunk
    csFailed ## A chunk raised a Defect

  ChunkDefect* = object of Defect ## A chunk's Defect on a worker, raised by `wait`.

  PoolShared = object
    lock: Lock
    cond: Cond ## Wakes the workers when a run is queued
    head, tail: ptr RunShared ## Runs that may have chunks left to claim
    workers: int ## Threads wanted
    spawned: int
    threads: ptr UncheckedArray[Thread[ptr PoolShared]]

  RunShared = object
    lock: Lock
    cond: Cond ## Wakes callers waiting for the last chunk
    refs: Atomic[int]
    next: Atomic[int]
      ## The next chunk to claim. Stays at `chunks` once every chunk is
      ## claimed or given up.
    settled: Atomic[int] ## Chunks that ran or were given up
    stopped: Atomic[bool] ## `stop` gave up a chunk
    failed: Atomic[bool] ## A chunk raised a Defect
    workerFailure: Atomic[pointer]
      ## The first worker Defect's text in shared memory, or nil. Written
      ## before its chunk settles.
    ended: Atomic[bool] ## Every chunk settled. Set under `lock`.
    queued: bool ## In the pool's queue, holding a reference. Under the pool's lock.
    link: ptr RunShared ## The next run in the pool's queue
    pool: ptr PoolShared ## Nil when the run was never queued
    chunks, count, chunkSize: int
    fn: RawChunkProc
    context: pointer

  ChunkPool* = object
    shared: ptr PoolShared

  ChunksRun* = object
    shared: ptr RunShared

proc release(s: ptr RunShared) =
  if fetchSub(s.refs, 1) == 1:
    let failure = s.workerFailure.load()
    if failure != nil:
      deallocShared(failure)
    deinitCond(s.cond)
    deinitLock(s.lock)
    deallocShared(s)

proc unqueue(s: ptr RunShared) =
  ## Takes the run out of its pool's queue if it is still there. The caller
  ## holds a reference of its own.
  let pool = s.pool
  if pool == nil:
    return
  var removed = false
  withLock pool.lock:
    if s.queued:
      var previous: ptr RunShared = nil
      var run = pool.head
      while run != s:
        previous = run
        run = run.link
      if previous == nil:
        pool.head = s.link
      else:
        previous.link = s.link
      if pool.tail == s:
        pool.tail = previous
      s.link = nil
      s.queued = false
      removed = true
  if removed:
    release(s)

proc settle(s: ptr RunShared, n: int) =
  ## Counts `n` chunks as over and ends the run with the last one.
  if n > 0 and fetchAdd(s.settled, n) + n == s.chunks:
    withLock s.lock:
      s.ended.store(true)
      broadcast s.cond

proc giveUp(s: ptr RunShared, byStop: bool) =
  ## Gives up the chunks no one has claimed yet, marking the run stopped
  ## when `byStop` gave some up.
  let claimed = exchange(s.next, s.chunks)
  if claimed < s.chunks:
    if byStop:
      s.stopped.store(true)
    settle(s, s.chunks - claimed)
  unqueue(s)

proc keepFailure(s: ptr RunShared, error: ref Defect) =
  ## Keeps the first Defect of a chunk on a worker for `wait` to raise.
  let text = $error.name & ": " & error.msg
  let copy = allocShared0(text.len + 1)
  if text.len > 0:
    copyMem(copy, text[0].unsafeAddr, text.len)
  var expected: pointer = nil
  if not compareExchange(s.workerFailure, expected, copy):
    deallocShared(copy)

proc runChunk(s: ptr RunShared, onWorker: bool): bool =
  ## Claims the next chunk and runs it on this thread. False once none is
  ## left.
  var i = s.next.load()
  while true:
    if i >= s.chunks:
      return false
    if compareExchangeWeak(s.next, i, i + 1):
      break
  let first = i * s.chunkSize
  var finished = false
  try:
    s.fn(s.context, first, first + min(s.chunkSize, s.count - first))
    finished = true
  except Defect as error:
    if onWorker:
      keepFailure(s, error)
    # Not a bare `raise`: Nim before 2.2.8 tracks that as raising Exception.
    raise error
  finally:
    if not finished:
      s.failed.store(true)
      giveUp(s, byStop = false)
    settle(s, 1)
  true

proc workerMain(pool: ptr PoolShared) {.thread.} =
  while true:
    var s: ptr RunShared
    withLock pool.lock:
      while pool.head == nil:
        wait(pool.cond, pool.lock)
      s = pool.head
      discard fetchAdd(s.refs, 1)
    try:
      while runChunk(s, onWorker = true):
        discard
    except Defect:
      # `runChunk` has failed the run. Letting it out would end the process.
      discard
    unqueue(s)
    release(s)

proc newChunkPool*(workers: int): ChunkPool =
  ## A pool of up to `workers` threads, clamped to `0 .. maxWorkers`. With
  ## none, the callers run every chunk.
  let workers = clamp(workers, 0, maxWorkers)
  let s = cast[ptr PoolShared](allocShared0(sizeof(PoolShared)))
  initLock(s.lock)
  initCond(s.cond)
  s.workers = workers
  if workers > 0:
    s.threads = cast[ptr UncheckedArray[Thread[ptr PoolShared]]](allocShared0(
      sizeof(Thread[ptr PoolShared]) * workers
    ))
  ChunkPool(shared: s)

proc spawnWorkers(pool: ptr PoolShared) =
  ## Creates the threads not created yet. The caller holds `pool.lock`.
  while pool.spawned < pool.workers:
    try:
      createThread(pool.threads[pool.spawned], workerMain, pool)
    except ResourceExhaustedError:
      # Too few threads only slows the runs down: the callers run the rest.
      # With none at all, the next run asks again.
      if pool.spawned > 0:
        pool.workers = pool.spawned
      return
    inc pool.spawned

proc help*(run: ChunksRun, maxChunks: int): int {.raises: [Defect].} =
  ## Runs up to `maxChunks` unclaimed chunks on the calling thread and
  ## returns how many it ran.
  # The Defect is declared: a scope whose calls raise nothing tracked skips
  # its destructors when one goes through, and the handle's must wait for
  # the chunks running elsewhere.
  let s = run.shared
  if s == nil:
    return
  while result < maxChunks and runChunk(s, onWorker = false):
    inc result

proc state*(run: ChunksRun): ChunksState =
  ## Once it is not `csRunning`, the writes of every chunk that ran are
  ## visible to the caller.
  let s = run.shared
  if s == nil:
    csDone
  elif not s.ended.load():
    csRunning
  elif s.failed.load():
    csFailed
  elif s.stopped.load():
    csStopped
  else:
    csDone

proc hasWorkers*(run: ChunksRun): bool =
  ## Whether the pool had a thread to run the chunks as `run` started. With
  ## none, they run only in `help` and `wait`.
  run.shared != nil and run.shared.pool != nil

proc stop*(run: ChunksRun) =
  ## Gives up the unclaimed chunks. Running ones go on, and the run ends with
  ## them.
  if run.shared != nil:
    giveUp(run.shared, byStop = true)

proc waitEnded(s: ptr RunShared) =
  withLock s.lock:
    while not s.ended.load():
      wait(s.cond, s.lock)

proc wait*(run: ChunksRun) {.raises: [Defect].} =
  ## Runs the unclaimed chunks on the calling thread, then waits for the
  ## ones running elsewhere. A chunk's Defect on this thread goes on out of
  ## it, one on a worker is raised as a `ChunkDefect` once the run ended.
  # The Defect is declared, as for `help`.
  let s = run.shared
  if s == nil:
    return
  while runChunk(s, onWorker = false):
    discard
  waitEnded(s)
  let failure = s.workerFailure.load()
  if failure != nil:
    raise newException(ChunkDefect, $cast[cstring](failure))

proc `=destroy`(run: ChunksRun) =
  if run.shared != nil:
    stop(run)
    waitEnded(run.shared)
    release(run.shared)

proc `=copy`(dest: var ChunksRun, src: ChunksRun) {.error.}

proc startRaw(
    pool: ChunkPool, count, chunkSize: int, fn: RawChunkProc, context: pointer
): ChunksRun =
  doAssert chunkSize > 0, "chunkSize must be positive"
  doAssert fn != nil, "fn must not be nil"
  let s = cast[ptr RunShared](allocShared0(sizeof(RunShared)))
  initLock(s.lock)
  initCond(s.cond)
  s.refs.store(1) # The handle's
  s.count = max(count, 0)
  s.chunkSize = chunkSize
  s.chunks = s.count div chunkSize + ord(s.count mod chunkSize != 0)
  s.fn = fn
  s.context = context
  result = ChunksRun(shared: s)
  if s.chunks == 0:
    s.ended.store(true)
    return
  let p = pool.shared
  if p == nil:
    return
  withLock p.lock:
    spawnWorkers(p)
    if p.spawned == 0:
      return
    discard fetchAdd(s.refs, 1) # The queue's
    s.pool = p
    s.queued = true
    if p.tail == nil:
      p.head = s
    else:
      p.tail.link = s
    p.tail = s
    for i in 0 ..< min(s.chunks, p.spawned):
      signal p.cond

proc startChunks*[T](
    pool: ChunkPool, count, chunkSize: int, fn: ChunkProc[T], context: ptr T
): ChunksRun =
  ## Splits the items `0 ..< count` into chunks of `chunkSize` and runs `fn`
  ## on each, on the pool's workers and on the caller's thread through
  ## `help` and `wait`. Runs are served in the order they start, so a run
  ## may wait for the workers until earlier runs have no chunks left to
  ## claim; a nil pool or one without threads leaves every chunk to the
  ## caller. `context` must outlive the run: until `state` is not
  ## `csRunning`, `wait` returns or the handle is destroyed.
  startRaw(pool, count, chunkSize, cast[RawChunkProc](fn), context)
