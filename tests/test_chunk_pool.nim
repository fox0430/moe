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

import std/[unittest, atomics, importutils, locks, monotimes, os, random, times]

when defined(linux):
  import std/posix

import ../src/moepkg/chunk_pool {.all.}

type Counts = object
  ## One counter per item, so a chunk that ran twice or not at all shows.
  items: ptr UncheckedArray[Atomic[int]]
  ran: Atomic[int] ## Chunks that ran
  hold: Atomic[bool] ## Holds every chunk until cleared
  held: Atomic[int] ## Chunks waiting on `hold`
  workers: Atomic[int] ## Chunks that ran on a thread other than the test's
  raised: Atomic[bool] ## A chunk raised on the test's thread
  caller: int ## The test's thread

proc newCounts(count: int): ptr Counts =
  result = cast[ptr Counts](allocShared0(sizeof(Counts)))
  result.caller = getThreadId()
  result.items = cast[ptr UncheckedArray[Atomic[int]]](allocShared0(
    sizeof(Atomic[int]) * max(count, 1)
  ))

proc free(counts: ptr Counts) =
  deallocShared(counts.items)
  deallocShared(counts)

proc countItems(counts: ptr Counts, first, last: int) {.nimcall, gcsafe, raises: [].} =
  if getThreadId() != counts.caller:
    discard fetchAdd(counts.workers, 1)
  if counts.hold.load():
    discard fetchAdd(counts.held, 1)
    while counts.hold.load():
      sleep(1)
  for i in first ..< last:
    discard fetchAdd(counts.items[i], 1)
  discard fetchAdd(counts.ran, 1)

proc countRanges(counts: ptr Counts, first, last: int) {.nimcall, gcsafe, raises: [].} =
  ## Counts the chunk without touching its items, for counts too large to
  ## hold. A range out of order or negative counts in `items[0]`.
  if first < 0 or last <= first:
    discard fetchAdd(counts.items[0], 1)
  discard fetchAdd(counts.ran, 1)

proc failItems(counts: ptr Counts, first, last: int) {.nimcall, gcsafe, raises: [].} =
  ## Fails the first chunk as an index out of range would.
  if first == 0:
    raise newException(IndexDefect, "chunk failed")
  countItems(counts, first, last)

proc failOnCaller(
    counts: ptr Counts, first, last: int
) {.nimcall, gcsafe, raises: [].} =
  ## Fails on the test's thread; on a worker, counts the items.
  if getThreadId() == counts.caller:
    counts.raised.store(true)
    raise newException(IndexDefect, "chunk failed")
  countItems(counts, first, last)

proc eachOnce(counts: ptr Counts, count: int): bool =
  for i in 0 ..< count:
    if counts.items[i].load() != 1:
      return false
  true

proc waitUntil(cond: proc(): bool, timeoutMs = 30_000): bool =
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while not cond():
    if getMonoTime() > deadline:
      return false
    sleep(1)
  true

proc queuedRuns(pool: ChunkPool): int =
  privateAccess(ChunkPool)
  privateAccess(PoolShared)
  privateAccess(RunShared)
  withLock pool.shared.lock:
    var run = pool.shared.head
    while run != nil:
      inc result
      run = run.link

suite "chunk pool":
  test "runs every item once, the last chunk short":
    let pool = newChunkPool(4)
    for count in [1, 7, 64, 1000, 1001]:
      let counts = newCounts(count)
      block:
        var run = startChunks(pool, count, 64, countItems, counts)
        run.wait()
        check run.state() == csDone
        check counts.eachOnce(count)
        check counts.ran.load() == (count + 63) div 64
      counts.free()

  test "workers run the chunks without the caller":
    let pool = newChunkPool(4)
    let counts = newCounts(100)
    block:
      var run = startChunks(pool, 100, 1, countItems, counts)
      check waitUntil(
        proc(): bool =
          run.state() != csRunning
      )
      check counts.eachOnce(100)
      check counts.workers.load() == 100
    counts.free()

  test "no items is done at once":
    let pool = newChunkPool(2)
    let counts = newCounts(0)
    block:
      var run = startChunks(pool, 0, 16, countItems, counts)
      check run.state() == csDone
      run.wait()
      run = startChunks(pool, -5, 16, countItems, counts)
      check run.state() == csDone
    check counts.ran.load() == 0
    counts.free()

  test "a pool without workers leaves every chunk to the caller":
    for pool in [newChunkPool(0), ChunkPool()]:
      let counts = newCounts(50)
      block:
        var run = startChunks(pool, 50, 10, countItems, counts)
        sleep(20)
        check run.state() == csRunning
        check counts.ran.load() == 0
        check run.help(2) == 2
        check counts.ran.load() == 2
        run.wait()
        check run.state() == csDone
        check counts.eachOnce(50)
        check counts.workers.load() == 0
        check run.help(1) == 0
      counts.free()

  when defined(linux):
    test "a thread refused is asked for again by the next run":
      const RLIMIT_NPROC = 6.cint
      if geteuid() == 0:
        skip() # The limit does not hold root back.
      else:
        let pool = newChunkPool(1)
        let counts = newCounts(10)
        var limit: RLimit
        check getrlimit(RLIMIT_NPROC, limit) == 0
        var none = limit
        none.rlim_cur = 0
        check setrlimit(RLIMIT_NPROC, none) == 0
        block:
          let run = startChunks(pool, 10, 1, countItems, counts)
          check setrlimit(RLIMIT_NPROC, limit) == 0
          check not run.hasWorkers
          run.wait()
          check counts.workers.load() == 0
        block:
          let run = startChunks(pool, 10, 1, countItems, counts)
          check run.hasWorkers
          check waitUntil(
            proc(): bool =
              counts.workers.load() == 10
          )
          run.wait()
        counts.free()

    test "a pool with a thread does not ask for the ones refused again":
      const RLIMIT_NPROC = 6.cint
      if geteuid() == 0:
        skip() # The limit does not hold root back.
      else:
        privateAccess(ChunkPool)
        privateAccess(PoolShared)
        let pool = newChunkPool(2)
        let counts = newCounts(10)
        pool.shared.workers = 1
        startChunks(pool, 10, 1, countItems, counts).wait()
        pool.shared.workers = 2
        var limit: RLimit
        check getrlimit(RLIMIT_NPROC, limit) == 0
        var none = limit
        none.rlim_cur = 0
        check setrlimit(RLIMIT_NPROC, none) == 0
        block:
          let run = startChunks(pool, 10, 1, countItems, counts)
          check setrlimit(RLIMIT_NPROC, limit) == 0
          check run.hasWorkers
          run.wait()
        check pool.shared.spawned == 1
        check pool.shared.workers == 1
        counts.free()

  test "stop gives up the unclaimed chunks and waits for running ones":
    let pool = newChunkPool(2)
    let counts = newCounts(100)
    counts.hold.store(true)
    block:
      var run = startChunks(pool, 100, 1, countItems, counts)
      check waitUntil(
        proc(): bool =
          counts.held.load() == 2
      )
      run.stop()
      check run.state() == csRunning
      check run.help(5) == 0
      counts.hold.store(false)
      run.wait()
      check run.state() == csStopped
      check counts.ran.load() == 2
    counts.free()

  test "dropping the handle waits for the running chunks":
    let pool = newChunkPool(1)
    let counts = newCounts(10)
    counts.hold.store(true)
    block:
      var run = startChunks(pool, 10, 1, countItems, counts)
      check waitUntil(
        proc(): bool =
          counts.held.load() == 1
      )
      var releaser: Thread[ptr Counts]
      createThread(
        releaser,
        proc(c: ptr Counts) {.thread.} =
          sleep(50)
          c.hold.store(false),
        counts,
      )
      run = ChunksRun()
      check counts.ran.load() == 1
      joinThread(releaser)
    counts.free()

  test "a later run gets the workers once the earlier one has none to claim":
    let pool = newChunkPool(2)
    let first = newCounts(3)
    first.hold.store(true)
    let second = newCounts(20)
    block:
      var a = startChunks(pool, 3, 1, countItems, first)
      check waitUntil(
        proc(): bool =
          first.held.load() == 2
      )
      var b = startChunks(pool, 20, 1, countItems, second)
      sleep(20)
      check second.ran.load() == 0
      # The caller claims the earlier run's last chunk, which frees no worker.
      first.hold.store(false)
      a.wait()
      check waitUntil(
        proc(): bool =
          b.state() != csRunning
      )
      check second.eachOnce(20)
      check second.workers.load() == 20
    first.free()
    second.free()

  test "many short runs in a row":
    let pool = newChunkPool(4)
    let counts = newCounts(256)
    for round in 0 ..< 200:
      var run = startChunks(pool, 256, 16, countItems, counts)
      discard run.help(1)
      run.wait()
    check counts.ran.load() == 200 * 16
    for i in 0 ..< 256:
      check counts.items[i].load() == 200
    counts.free()

  test "stopping after the last chunk leaves the run done":
    let pool = newChunkPool(2)
    let counts = newCounts(10)
    block:
      var run = startChunks(pool, 10, 3, countItems, counts)
      run.wait()
      run.stop()
      check run.state() == csDone
    counts.free()

  test "a huge count does not overflow the chunks":
    let counts = newCounts(1)
    block:
      var run = startChunks(ChunkPool(), int.high, int.high div 2, countRanges, counts)
      check run.state() == csRunning
      run.stop()
      check run.state() == csStopped
    block:
      # The last chunk starts at int.high - 1, so its end must not overflow.
      var run = startChunks(ChunkPool(), int.high, int.high div 2, countRanges, counts)
      check run.help(3) == 3
      check run.state() == csDone
    check counts.ran.load() == 3
    check counts.items[0].load() == 0
    counts.free()

  test "claims after stop do not wrap the chunks around":
    let counts = newCounts(1)
    block:
      var run = startChunks(ChunkPool(), int.high, 1, countRanges, counts)
      run.stop()
      check run.help(1) == 0
      check run.help(1) == 0
      run.wait()
      check run.state() == csStopped
    check counts.ran.load() == 0
    check counts.items[0].load() == 0
    counts.free()

  test "a Defect in a chunk on the caller's thread fails the run":
    let counts = newCounts(4)
    var caught = false
    try:
      # The handle's destruction on the way out must not wait for the chunk.
      var run = startChunks(ChunkPool(), 4, 1, failItems, counts)
      discard run.help(1)
    except IndexDefect:
      caught = true
    check caught
    block:
      var run = startChunks(ChunkPool(), 4, 1, failItems, counts)
      try:
        discard run.help(1)
      except IndexDefect:
        discard
      check run.state() == csFailed
      check run.help(1) == 0
      # The caller saw the Defect already.
      run.wait()
    check counts.ran.load() == 0
    counts.free()

  test "a Defect on the caller's thread leaves once the chunks on workers ended":
    # The handle in a block of its own, with no call that raises anything
    # tracked: its destruction on the way out waits for the chunk the worker
    # holds, which reads the context, till a while after the Defect.
    let pool = newChunkPool(1)
    let counts = newCounts(2)
    counts.hold.store(true)
    var releaser: Thread[ptr Counts]
    createThread(
      releaser,
      proc(c: ptr Counts) {.thread.} =
        var waited = 0
        while not c.raised.load() and waited < 30_000:
          sleep(1)
          inc waited
        sleep(50)
        c.hold.store(false),
      counts,
    )
    var caught = false
    try:
      block:
        var run = startChunks(pool, 2, 1, failOnCaller, counts)
        while counts.held.load() == 0:
          sleep(1)
        # The worker holds its chunk, so this one is the caller's.
        discard run.help(1)
    except IndexDefect:
      caught = true
    check caught
    check counts.ran.load() == 1
    joinThread(releaser)
    counts.free()

  test "a Defect in a chunk on a worker fails the run, not the process":
    # The caller never claims a chunk here, so the failing one runs on a
    # worker, and the run must end without the caller's help.
    let pool = newChunkPool(1)
    let counts = newCounts(100)
    block:
      var run = startChunks(pool, 100, 1, failItems, counts)
      check waitUntil(
        proc(): bool =
          run.state() != csRunning
      )
      check run.state() == csFailed
      check counts.ran.load() == 0
      expect ChunkDefect:
        run.wait()
    counts.free()
    # The worker goes on to the next run.
    let after = newCounts(64)
    block:
      var run = startChunks(pool, 64, 1, countItems, after)
      check waitUntil(
        proc(): bool =
          run.state() != csRunning
      )
      check run.state() == csDone
      check after.eachOnce(64)
      check after.workers.load() == 64
    after.free()

  test "a Defect in the last chunk on a worker fails the run":
    # No chunk is left to give up when it fails.
    let pool = newChunkPool(1)
    let counts = newCounts(1)
    block:
      var run = startChunks(pool, 1, 1, failItems, counts)
      check waitUntil(
        proc(): bool =
          run.state() != csRunning
      )
      check run.state() == csFailed
      var message = ""
      try:
        run.wait()
      except ChunkDefect as error:
        message = error.msg
      check message == "IndexDefect: chunk failed"
    counts.free()

  test "an ended run leaves the queue":
    let pool = newChunkPool(1)
    let held = newCounts(1)
    held.hold.store(true)
    let counts = newCounts(8)
    block:
      # The one worker is held, so later runs stay queued until their callers
      # end them.
      var holding = startChunks(pool, 1, 1, countItems, held)
      check waitUntil(
        proc(): bool =
          held.held.load() == 1
      )
      for round in 0 ..< 100:
        var run = startChunks(pool, 8, 1, countItems, counts)
        if round mod 2 == 0:
          run.wait()
        else:
          run.stop()
          check run.state() != csRunning
      check pool.queuedRuns() <= 1
      held.hold.store(false)
      holding.wait()
    check waitUntil(
      proc(): bool =
        pool.queuedRuns() == 0
    )
    held.free()
    counts.free()

  test "stopping while workers claim chunks counts every chunk once":
    let pool = newChunkPool(8)
    var rng = initRand(7)
    for round in 0 ..< 300:
      let count = 1 + rng.rand(2000)
      let counts = newCounts(count)
      block:
        var run = startChunks(pool, count, 1 + rng.rand(7), countItems, counts)
        discard run.help(rng.rand(3))
        if rng.rand(1) == 0:
          sleep(0)
        run.stop()
        run.wait()
        var covered = 0
        for i in 0 ..< count:
          let n = counts.items[i].load()
          check n in 0 .. 1
          covered += n
        if covered == count:
          check run.state() == csDone
        else:
          check run.state() == csStopped
      counts.free()
    check waitUntil(
      proc(): bool =
        pool.queuedRuns() == 0
    )
