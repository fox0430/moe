# Parallel test runner.
# Usage: nim r tools/paralleltest.nim [jobs]
# Ex: nim r tools/paralleltest.nim 8
#
# Environment:
#   MOE_TEST_JOBS      parallel jobs (default: number of logical CPUs)
#   MOE_TEST_TIMEOUT   per-file run timeout in seconds, 0 disables (default: 120)
#   MOE_TEST_COMPILE_TIMEOUT
#                      per-file compile timeout in seconds (default: 600)
#   MOE_TEST_EXCLUDE   comma separated file names to skip entirely
#   MOE_TEST_SHARDS    total number of shards (default: 1, i.e. run everything)
#   MOE_TEST_SHARD     1-based index of the shard to run (default: 1)
#   MOE_TEST_DRY_RUN   list the selected files and exit without running them
#   MOE_TEST_NIM_FLAGS extra flags for `nim c`, e.g. "--opt:size"
#
# The runner sets MOE_TEST_CACHE_ROOT for the tests: a directory for their
# private caches, removed at the end even when a test was killed or the run was
# stopped with Ctrl-C.
#
# A sharded run prints `Timing: <file> <seconds>s` per file, which
# tools/rebalance_shards.nim reads to update tools/test_shards.txt.
#
# The parallel batch compiles and runs each file, and compiles the
# SequentialTests too. It starts the jobs that took longest last time first,
# so that a small file with a long run does not start last and hold up the
# end. The times are kept in the user's cache directory
# (moe-test/ptest_durations.tsv); jobs with none yet start before all others,
# largest file first. The SequentialTests then run once the batch is done:
# the ones of DisplayTests one after another with the display, the others
# side by side without it, and the TerminalTests last, each alone.

import
  std/[algorithm, osproc, os, strtabs, strutils, sequtils, tables, tempfiles, times]
import ./test_sharding

const
  # Fallback when the number of CPUs cannot be detected (countProcessors() == 0).
  FallbackJobs = 4
  DefaultTimeoutSec = 120
  DefaultCompileTimeoutSec = 600

  # Display variables the parallel batch runs without: an editor a test creates
  # sends its yanks and deletes to the X11/Wayland selections, which every test
  # process shares and the user's desktop owns. WAYLAND_DISPLAY points at a
  # socket that does not exist instead of being unset, since libwayland falls
  # back to wayland-0 without it. Tests of the real tools are in DisplayTests,
  # which get the variables back. pbcopy and win32yank.exe need no
  # display and stay shared. The stand-in WAYLAND_DISPLAY also makes clipboard
  # detection see a Wayland session, so a parallel test detects wl-copy
  # wherever wl-clipboard is installed, even on an X11 desktop; with no
  # display left, every detected tool fails alike.
  HiddenDisplayVars = [
    ("DISPLAY", ""),
    ("WAYLAND_SOCKET", ""),
    ("WAYLAND_DISPLAY", "moe-test-no-wayland-display"),
  ]

type InterruptedError = object of CatchableError

var interrupted {.volatile.}: bool

proc onInterrupt() {.noconv.} =
  # Only note it: Nim's own handler would end the runner without its cleanup.
  # The tests get the Ctrl-C too. A second one ends the runner at once.
  interrupted = true
  unsetControlCHook()

proc checkInterrupted() =
  if interrupted:
    raise newException(InterruptedError, "interrupted")

proc durationsPath(): string =
  # An empty XDG_CACHE_HOME counts as unset, but getCacheDir returns it as is.
  let dir =
    if getCacheDir().len > 0:
      getCacheDir()
    else:
      getHomeDir() / ".cache"
  dir / "moe-test" / "ptest_durations.tsv"

proc loadDurations(): Table[string, float] =
  # A missing or damaged file only loses the order, never the run.
  try:
    for line in lines(durationsPath()):
      let fields = line.split('\t')
      if fields.len == 2:
        try:
          result[fields[0]] = parseFloat(fields[1])
        except ValueError:
          discard
  except IOError, OSError:
    discard

proc saveDurations(measured: Table[string, float]) =
  # Checkouts share the file, so this run's times go on top of what is there
  # now, and files this checkout lacks stay.
  var durations = loadDurations()
  for name, seconds in measured:
    durations[name] = seconds
  var names = toSeq(durations.keys)
  names.sort()
  var content = ""
  for name in names:
    content.add name & "\t" & formatFloat(durations[name], ffDecimal, 1) & "\n"
  let
    path = durationsPath()
    temp = path & "." & $getCurrentProcessId()
  try:
    createDir(path.parentDir)
    writeFile(temp, content)
    moveFile(temp, path)
  except IOError, OSError:
    stderr.writeLine "Could not save the test durations: ", getCurrentExceptionMsg()
    discard tryRemoveFile(temp)

proc defaultJobs(): int =
  # Default to the number of logical CPUs (hardware threads) available.
  let cpus = osproc.countProcessors()
  if cpus > 0: cpus else: FallbackJobs

proc shardConfig(): tuple[index, total: int] =
  # 1-based shard index out of `total` shards. Defaults to a single shard so
  # local runs stay unchanged; CI sets both to split the suite across runners.
  let total =
    if getEnv("MOE_TEST_SHARDS").len > 0:
      parseInt(getEnv("MOE_TEST_SHARDS"))
    else:
      1
  let index =
    if getEnv("MOE_TEST_SHARD").len > 0:
      parseInt(getEnv("MOE_TEST_SHARD"))
    else:
      1

  if total < 1:
    quit("MOE_TEST_SHARDS must be >= 1 (got " & $total & ")", 1)
  if index < 1 or index > total:
    quit("MOE_TEST_SHARD must be in 1.." & $total & " (got " & $index & ")", 1)

  (index, total)

proc reportTimings(
    timings: seq[tuple[name: string, seconds: float]], shardIndex, shardTotal, jobs: int
) =
  ## Compile plus run time per passing file, and the shard's load as
  ## tools/rebalance_shards.nim estimates it.
  var sorted = timings
  sorted.sort do(a, b: tuple[name: string, seconds: float]) -> int:
    cmp(b.seconds, a.seconds)
  echo ""
  for (name, seconds) in sorted:
    echo "Timing: ", name, " ", formatFloat(seconds, ffDecimal, 1), "s"
  let load = estimateLoad(sorted.mapIt(it.seconds), jobs)

  let summaryPath = getEnv("GITHUB_STEP_SUMMARY")
  if summaryPath.len == 0:
    return
  var md =
    "### Shard " & $shardIndex & "/" & $shardTotal & ": estimated load " &
    formatFloat(load / 60, ffDecimal, 1) & " min\n\n" & "| Test | Seconds |\n|---|---|\n"
  for (name, seconds) in sorted[0 ..< min(10, sorted.len)]:
    md.add "| " & name & " | " & formatFloat(seconds, ffDecimal, 1) & " |\n"
  try:
    let f = open(summaryPath, fmAppend)
    defer:
      f.close()
    f.write(md & "\n")
  except IOError as e:
    echo "Could not write the step summary: ", e.msg

proc main() =
  let jobs =
    if paramCount() >= 1:
      parseInt(paramStr(1))
    elif getEnv("MOE_TEST_JOBS").len > 0:
      parseInt(getEnv("MOE_TEST_JOBS"))
    else:
      defaultJobs()

  # Compile and run get separate budgets so a slow compile cannot consume the
  # budget that is meant to catch a hanging test.
  # Set MOE_TEST_TIMEOUT=0 to disable both. Requires GNU coreutils `timeout`.
  let timeoutSec =
    if getEnv("MOE_TEST_TIMEOUT").len > 0:
      parseInt(getEnv("MOE_TEST_TIMEOUT"))
    else:
      DefaultTimeoutSec

  let compileTimeoutSec =
    if getEnv("MOE_TEST_COMPILE_TIMEOUT").len > 0:
      parseInt(getEnv("MOE_TEST_COMPILE_TIMEOUT"))
    else:
      DefaultCompileTimeoutSec

  let
    excluded = excludedTestFiles()
    (shardIndex, shardTotal) = shardConfig()

  var discovered =
    try:
      discoverTestFiles().filterIt(it notin excluded)
    except ValueError as e:
      quit("Bad test group: " & e.msg, 1)

  # Largest first: it packs the parallel batch better and keeps the order
  # deterministic regardless of what walkDir happens to return.
  discovered.sort do(a, b: string) -> int:
    result = cmp(getFileSize("tests" / b), getFileSize("tests" / a))
    if result == 0:
      result = cmp(a, b)

  # Only a sharded run reads the table, so a bad table never stops a local run.
  let overrides =
    if shardTotal > 1:
      try:
        readShardOverrides()
      except ValueError as e:
        quit(ShardOverridesPath & ": " & e.msg, 1)
    else:
      ShardOverrides()
  if overrides.shardTotal != 0 and overrides.shardTotal != shardTotal:
    stderr.writeLine "Warning: ",
      ShardOverridesPath, " is for ", overrides.shardTotal, " shards, not ", shardTotal,
      "; ignoring it. Rerun tools/rebalance_shards.nim."
  let allTestFiles =
    discovered.filterIt(shardOf(it, shardTotal, overrides) == shardIndex - 1)

  let parallelFiles = allTestFiles.filterIt(it notin SequentialTests)
  let sequentialFiles = allTestFiles.filterIt(it in SequentialTests)
  let totalFiles = parallelFiles.len + sequentialFiles.len

  if getEnv("MOE_TEST_DRY_RUN").len > 0:
    # Lets a shard split be audited (e.g. that the shards union to the full set)
    # without paying for a real run. stdout stays a bare file list.
    stderr.writeLine "Shard " & $shardIndex & "/" & $shardTotal & ": " & $totalFiles &
      " of " & $discovered.len & " test files"
    let known = discoverTestFiles()
    for file in overrides.shards.keys:
      if file notin known:
        stderr.writeLine "Warning: ", ShardOverridesPath, " lists missing ", file
    for file in parallelFiles & sequentialFiles:
      echo file
    quit(0)

  if excluded.len > 0:
    echo "Excluded: ", excluded.join(", ")
  if shardTotal > 1:
    echo "Shard ",
      shardIndex, "/", shardTotal, ": ", totalFiles, " of ", discovered.len,
      " test files"

  let batchSummary =
    "Running " & $parallelFiles.len & " tests and compiling " & $sequentialFiles.len &
    " isolated test(s) with " & $jobs & " parallel jobs"
  if timeoutSec > 0:
    echo batchSummary,
      " (timeout: ", compileTimeoutSec, "s compile / ", timeoutSec, "s run per file)..."
  else:
    echo batchSummary, "..."

  proc withTimeout(sec: int, command: string): string =
    if timeoutSec > 0:
      "timeout --foreground --kill-after=5 " & $sec & " " & command
    else:
      command

  # Some bugs show only in optimized C.
  let nimC =
    if getEnv("MOE_TEST_NIM_FLAGS").len > 0:
      "nim c " & getEnv("MOE_TEST_NIM_FLAGS") & " "
    else:
      "nim c "

  proc compileCommand(file: string): string =
    withTimeout(compileTimeoutSec, nimC & "tests/" & file)

  proc runCommand(file: string): string =
    withTimeout(timeoutSec, "tests" / file.changeFileExt(""))

  let durations = loadDurations()

  # The batch: each parallel file whole, and the compile of each sequential
  # one. Stable, so jobs with equal keys keep the size order of allTestFiles.
  let batchFiles = allTestFiles.sortedByIt(
    if it in durations:
      -durations[it]
    else:
      -Inf
  )
  let commands = batchFiles.mapIt(
    if it in SequentialTests:
      compileCommand(it)
    else:
      compileCommand(it) & " && " & runCommand(it)
  )

  var
    failedTests: seq[tuple[name: string, exitCode: int]]
    startedAt = newSeq[float](batchFiles.len)
    timings: seq[tuple[name: string, seconds: float]]
    compiled: Table[string, float]
    measured: Table[string, float]

  proc beforeTest(idx: int) =
    checkInterrupted()
    startedAt[idx] = epochTime()

  # A failed file's time says nothing about its cost, so it is left out of
  # the timings and keeps its last recorded duration.
  proc afterTest(idx: int, p: Process) =
    checkInterrupted()
    let
      file = batchFiles[idx]
      seconds = epochTime() - startedAt[idx]
      code = p.peekExitCode()
    if code != 0:
      failedTests.add((file, code))
      return
    measured[file] = seconds
    if file in SequentialTests:
      compiled[file] = seconds
    else:
      timings.add((file, seconds))

  var
    realEnv = newStringTable(modeCaseSensitive)
    savedDisplay: seq[(string, string)]
  setControlCHook(onInterrupt)
  let cacheRoot = createTempDir("moe_ptest_cache_", "")
  putEnv("MOE_TEST_CACHE_ROOT", cacheRoot)
  for name, value in envPairs():
    realEnv[name] = value
  for (name, standIn) in HiddenDisplayVars:
    if existsEnv(name):
      savedDisplay.add((name, getEnv(name)))
    if standIn.len > 0:
      putEnv(name, standIn)
    else:
      delEnv(name)

  var exitCode: int

  type
    Lane = tuple[files: seq[string], env: StringTableRef]
    Running = object
      lane, next: int
      process: Process
      startedAt: float

  # Each lane runs its files in turn, and the lanes run side by side, capped
  # at `jobs` like the batch, so `jobs = 1` runs one file at a time.
  proc runLanes(lanes: seq[Lane]) =
    proc start(lane, next: int): Running =
      Running(
        lane: lane,
        next: next,
        process: startProcess(
          runCommand(lanes[lane].files[next]),
          env = lanes[lane].env,
          options = {poParentStreams, poUsePath, poEvalCommand},
        ),
        startedAt: epochTime(),
      )

    var
      running: seq[Running]
      nextLane = 0
    while nextLane < min(jobs, lanes.len):
      running.add start(nextLane, 0)
      inc nextLane
    while running.len > 0:
      checkInterrupted()
      var i = 0
      while i < running.len:
        let code = running[i].process.peekExitCode()
        if code == -1:
          inc i
          continue
        let
          r = running[i]
          file = lanes[r.lane].files[r.next]
        r.process.close()
        if code == 0:
          timings.add((file, compiled[file] + epochTime() - r.startedAt))
        else:
          failedTests.add((file, code))
          if exitCode == 0:
            exitCode = code
        if r.next + 1 < lanes[r.lane].files.len:
          running[i] = start(r.lane, r.next + 1)
          inc i
        elif nextLane < lanes.len:
          running[i] = start(nextLane, 0)
          inc nextLane
          inc i
        else:
          running.delete(i)
      if running.len > 0:
        sleep(50)

  try:
    exitCode = execProcesses(
      commands,
      n = jobs,
      options = {poParentStreams, poUsePath},
      beforeRunEvent = beforeTest,
      afterRunEvent = afterTest,
    )

    if compiled.len > 0:
      echo "\nRunning ", compiled.len, " isolated test(s) apart from the others..."

    var lanes: seq[Lane]
    let displayFiles = DisplayTests.filterIt(it in compiled)
    if displayFiles.len > 0:
      lanes.add((displayFiles, realEnv))
    for file in sequentialFiles:
      if file in compiled and file notin DisplayTests and file notin TerminalTests:
        lanes.add((@[file], StringTableRef(nil)))
    runLanes(lanes)

    let terminalFiles = TerminalTests.filterIt(it in compiled)
    if terminalFiles.len > 0:
      runLanes(@[(terminalFiles, StringTableRef(nil))])
  except InterruptedError:
    discard # Reported below, once the cleanup is done.
  finally:
    saveDurations(measured)
    for (name, _) in HiddenDisplayVars:
      delEnv(name)
    for (name, value) in savedDisplay:
      putEnv(name, value)
    try:
      removeDir(cacheRoot)
    except OSError as e:
      stderr.writeLine "Could not remove ", cacheRoot, ": ", e.msg

  if interrupted:
    echo "\nInterrupted."
    quit(1)

  echo "\nFinished ", totalFiles, " files"

  if shardTotal > 1:
    reportTimings(timings, shardIndex, shardTotal, jobs)

  if failedTests.len > 0:
    echo "\nFailed (", failedTests.len, "/", totalFiles, "):"
    for (name, code) in failedTests:
      let suffix =
        if code == 124:
          " (TIMEOUT)"
        elif code == 137:
          " (TIMEOUT/KILLED)"
        else:
          ""
      echo "  FAIL: tests/", name, " (exit code: ", code, ")", suffix
    echo '\n'
  else:
    echo "\nAll tests passed."

  quit(exitCode)

main()
