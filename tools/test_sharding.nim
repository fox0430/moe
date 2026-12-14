# Which CI shard runs a test file. Shared by paralleltest and rebalance_shards.

import std/[os, strutils, tables]

const
  # Tests run one at a time after the parallel batch: flaky ones that
  # concurrent file/clipboard/etc. usage can perturb, and ones that need the
  # display the parallel batch runs without. Adding a test here moves it to
  # the shard its index picks (unless test_shards.txt lists it), a one-time
  # reshard of its ccache.
  SequentialTests* = [
    "test_registers.nim", "test_terminal_handler.nim", "test_pty.nim",
    "test_deadly_signals.nim", "test_signal_watcher.nim", "test_terminal_command.nim",
    "test_exit_sequence.nim", "test_clipboard.nim",
  ]

  ShardOverridesPath* = "tools" / "test_shards.txt"

type ShardOverrides* = object
  ## Files moved off their default shard, for one shard count. Shards are
  ## 0-based. A zero shardTotal means there is no table.
  shardTotal*: int
  shards*: Table[string, int]

proc crc32(s: string): uint32 =
  # Explicit so that a Nim upgrade cannot reshuffle the shards.
  result = high(uint32)
  for c in s:
    result = result xor uint32(c)
    for _ in 0 .. 7:
      result = (result shr 1) xor (0xEDB88320'u32 and (0'u32 - (result and 1)))
  result = not result

proc defaultShardOf*(file: string, shardTotal: int): int =
  ## By name so a test keeps its shard, and so its ccache, across commits:
  ## the SequentialTests index for those, the crc32 of the name otherwise.
  let sequentialIndex = SequentialTests.find(file)
  if sequentialIndex >= 0:
    sequentialIndex mod shardTotal
  else:
    int(crc32(file) mod uint32(shardTotal))

proc shardOf*(file: string, shardTotal: int, overrides: ShardOverrides): int =
  ## The override wins only when it was made for this shard count.
  if overrides.shardTotal == shardTotal and file in overrides.shards:
    overrides.shards[file]
  else:
    defaultShardOf(file, shardTotal)

proc parseShardOverrides*(text: string): ShardOverrides =
  ## `shards: N` first and once, then one `test_x.nim K` line per file with
  ## 1-based K. `#` starts a comment. Raises ValueError on a malformed line.
  proc fail(message, rawLine: string) {.noreturn.} =
    raise newException(ValueError, message & ": " & rawLine)

  proc toInt(field, rawLine: string): int =
    try:
      parseInt(field)
    except ValueError:
      fail("not a number", rawLine)

  for rawLine in text.splitLines:
    let line = rawLine.split('#', 1)[0].strip
    if line.len == 0:
      continue
    if line.startsWith("shards:"):
      if result.shardTotal != 0:
        fail("`shards:` given twice", rawLine)
      result.shardTotal = toInt(line["shards:".len .. ^1].strip, rawLine)
      if result.shardTotal < 1:
        fail("shards must be >= 1", rawLine)
      continue
    if result.shardTotal == 0:
      fail("`shards: N` must come first", rawLine)
    let fields = line.splitWhitespace
    if fields.len != 2:
      fail("expected `file shard`", rawLine)
    if fields[0] in result.shards:
      fail("file listed twice", rawLine)
    let shard = toInt(fields[1], rawLine)
    if shard < 1 or shard > result.shardTotal:
      fail("shard out of 1.." & $result.shardTotal, rawLine)
    result.shards[fields[0]] = shard - 1

proc readShardOverrides*(path = ShardOverridesPath): ShardOverrides =
  ## No file means no overrides.
  if fileExists(path):
    parseShardOverrides(readFile(path))
  else:
    ShardOverrides()

proc parseFileList*(s: string): seq[string] =
  ## Comma separated test file names, e.g. "test_a.nim,test_b.nim".
  for name in s.split(','):
    if name.strip.len > 0:
      result.add name.strip

proc excludedTestFiles*(): seq[string] =
  ## Files MOE_TEST_EXCLUDE keeps out of every shard.
  parseFileList(getEnv("MOE_TEST_EXCLUDE"))

proc estimateLoad*(
    parallelSeconds: openArray[float], sequentialSeconds: float, jobs: int
): float =
  ## Wall time of a shard: the parallel batch spread over `jobs` but never
  ## shorter than its slowest file, then the sequential files one by one.
  var sum, longest: float
  for seconds in parallelSeconds:
    sum += seconds
    longest = max(longest, seconds)
  max(sum / float(jobs), longest) + sequentialSeconds

proc discoverTestFiles*(dir = "tests"): seq[string] =
  ## Test file names (not paths) under `dir`.
  for it in walkDir(dir, relative = true):
    if it.kind == pcFile and it.path.startsWith("t") and it.path.endsWith(".nim"):
      result.add it.path
