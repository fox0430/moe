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
# A sharded run prints `Timing: <file> <seconds>s` per file, which
# tools/rebalance_shards.nim reads to update tools/test_shards.txt.

import std/[algorithm, osproc, os, strutils, sequtils, tables, times]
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
  # back to wayland-0 without it. Tests of the real tools run in the sequential
  # batch, which gets the variables back. pbcopy and win32yank.exe need no
  # display and stay shared. The stand-in WAYLAND_DISPLAY also makes clipboard
  # detection see a Wayland session, so a parallel test detects wl-copy
  # wherever wl-clipboard is installed, even on an X11 desktop; with no
  # display left, every detected tool fails alike.
  HiddenDisplayVars = [
    ("DISPLAY", ""),
    ("WAYLAND_SOCKET", ""),
    ("WAYLAND_DISPLAY", "moe-test-no-wayland-display"),
  ]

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
  var
    parallelSeconds: seq[float]
    sequentialSum: float
  for (name, seconds) in sorted:
    echo "Timing: ", name, " ", formatFloat(seconds, ffDecimal, 1), "s"
    if name in SequentialTests:
      sequentialSum += seconds
    else:
      parallelSeconds.add seconds
  let load = estimateLoad(parallelSeconds, sequentialSum, jobs)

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

  var discovered = discoverTestFiles().filterIt(it notin excluded)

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

  if timeoutSec > 0:
    echo "Running ",
      parallelFiles.len, " tests with ", jobs, " parallel jobs (timeout: ",
      compileTimeoutSec, "s compile / ", timeoutSec, "s run per file)..."
  else:
    echo "Running ", parallelFiles.len, " tests with ", jobs, " parallel jobs..."

  proc withTimeout(sec: int, command: string): string =
    "timeout --foreground --kill-after=5 " & $sec & " " & command

  # Some bugs show only in optimized C.
  let nimC =
    if getEnv("MOE_TEST_NIM_FLAGS").len > 0:
      "nim c " & getEnv("MOE_TEST_NIM_FLAGS") & " "
    else:
      "nim c "

  proc buildCommand(file: string): string =
    if timeoutSec > 0:
      let binary = "tests" / file.changeFileExt("")
      withTimeout(compileTimeoutSec, nimC & "tests/" & file) & " && " &
        withTimeout(timeoutSec, binary)
    else:
      nimC & "-r tests/" & file

  let commands = parallelFiles.mapIt(buildCommand(it))

  var
    failedTests: seq[tuple[name: string, exitCode: int]]
    startedAt = newSeq[float](parallelFiles.len)
    timings: seq[tuple[name: string, seconds: float]]

  proc beforeTest(idx: int) =
    startedAt[idx] = epochTime()

  # A failed file's time says nothing about its cost, so it is left out.
  proc afterTest(idx: int, p: Process) =
    let code = p.peekExitCode()
    if code == 0:
      timings.add((parallelFiles[idx], epochTime() - startedAt[idx]))
    else:
      failedTests.add((parallelFiles[idx], code))

  var savedDisplay: seq[(string, string)]
  for (name, standIn) in HiddenDisplayVars:
    if existsEnv(name):
      savedDisplay.add((name, getEnv(name)))
    if standIn.len > 0:
      putEnv(name, standIn)
    else:
      delEnv(name)

  var exitCode: int
  try:
    exitCode = execProcesses(
      commands,
      n = jobs,
      options = {poParentStreams, poUsePath},
      beforeRunEvent = beforeTest,
      afterRunEvent = afterTest,
    )
  finally:
    for (name, _) in HiddenDisplayVars:
      delEnv(name)
    for (name, value) in savedDisplay:
      putEnv(name, value)

  if sequentialFiles.len > 0:
    echo "\nRunning ", sequentialFiles.len, " isolated test(s) sequentially..."
    for file in sequentialFiles:
      let start = epochTime()
      let code = execCmd(buildCommand(file))
      if code == 0:
        timings.add((file, epochTime() - start))
      else:
        failedTests.add((file, code))
        if exitCode == 0:
          exitCode = code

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
