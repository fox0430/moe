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

## Git diff integration for sidebar indicators
##
## This module provides functionality for getting git diff information
## and applying it to buffer sidebar markers.

import std/[options, osproc, strutils, tables, os, tempfiles, times, monotimes]
when defined(windows):
  import std/winlean
else:
  import std/posix

import pkg/results

import buffer/[core, file_io, markers], logger, path_key

import types/git_diff_types
export git_diff_types

const
  DEFAULT_GIT_DIFF_TIMEOUT* = 5.0 ## Default timeout for git diff operations in seconds
  PROCESS_RUNNING = -1 ## Exit code value indicating process is still running

proc gitDiffTempDir(): string =
  ## Scratch dir for the buffer-diff pipeline. Kept in the OS temp dir so a
  ## defunct run can never leave `moe_*` files in the user's working tree.
  getTempDir()

proc newDiffTemp(prefix: string): string =
  ## Make an empty file for the pipeline that only the user may read, as it
  ## holds their text. Writing to it later keeps the mode; a shell needs `>|`,
  ## as `noclobber` has `>` refuse a file that exists.
  let (file, path) = createTempFile(prefix, ".tmp", gitDiffTempDir())
  file.close()
  path

proc removeTempFileSafely(filePath: string) =
  ## Safely remove a temporary file, ignoring errors
  ## Safe to call with empty path or non-existent file
  if filePath.len == 0:
    return

  try:
    if fileExists(filePath):
      removeFile(filePath)
  except CatchableError as e:
    # Ignore cleanup errors - file might already be deleted
    logWarn("git diff", "Failed to remove temp file " & filePath & ": " & e.msg)

proc cleanupTempFiles(diffProc: GitDiffProcess) =
  ## Clean up temporary files created for buffer diff
  ## Safe to call multiple times or when temp files don't exist
  removeTempFileSafely(diffProc.tempOriginal)
  removeTempFileSafely(diffProc.tempModified)
  removeTempFileSafely(diffProc.tempDiffOut)

proc terminateProcess(p: Process) =
  try:
    p.terminate()
  except CatchableError as e:
    logError("git diff", "Failed to terminate process: " & e.msg)
    try:
      p.kill()
    except CatchableError as killErr:
      logError("git diff", "Failed to kill process: " & killErr.msg)

proc drainExitedProcessOutput*(p: Process): string =
  ## Read only bytes already available after the Git child exits. Another
  ## process may still hold a copy of the pipe's write end, so waiting for EOF
  ## here would freeze the editor thread.
  try:
    const maxOutputBytes = 64 * 1024
    var buffer: array[4096, char]
    when defined(windows):
      let handle = p.outputHandle().Handle
      while result.len < maxOutputBytes:
        var available: int32
        if not peekNamedPipe(handle, lpTotalBytesAvail = addr available) or
            available <= 0:
          break
        var count: int32
        let amount = min(min(buffer.len, maxOutputBytes - result.len), available.int)
        if readFile(handle, addr buffer[0], amount.int32, addr count, nil) == 0 or
            count <= 0:
          break
        let start = result.len
        result.setLen(start + count.int)
        copyMem(addr result[start], addr buffer[0], count.int)
    else:
      let fd = p.outputHandle().cint
      while result.len < maxOutputBytes:
        var readyFd = TPollfd(fd: fd, events: POLLIN)
        if posix.poll(addr readyFd, Tnfds(1), 0) <= 0:
          break
        let count =
          posix.read(fd, addr buffer[0], min(buffer.len, maxOutputBytes - result.len))
        if count <= 0:
          break
        let start = result.len
        result.setLen(start + count.int)
        copyMem(addr result[start], addr buffer[0], count.int)
  except CatchableError as e:
    logError("git diff", "Failed to read process output: " & e.msg)

proc closeSafely(p: Process) =
  try:
    p.close()
  except CatchableError as e:
    logError("git diff", "Failed to close process: " & e.msg)

proc startGitMetadataProcess*(directory: string, args: openArray[string]): Process =
  ## Capture short Git metadata output without aliasing osproc's pipe handles.
  when defined(posix):
    # Keep stdout and stderr on distinct pipes.
    # Git -C avoids changing the parent cwd in Nim 2.2's POSIX launcher.
    if directory.len > 0 and not dirExists(directory):
      raise newException(OSError, "Git working directory does not exist: " & directory)
    const processOptions = {poUsePath}
  else:
    const processOptions = {poUsePath, poStdErrToStdOut}
  result =
    startProcess("git", args = @["-C", directory] & @args, options = processOptions)

proc releaseGitProcess*(process: var Process) =
  ## Reap and close a Git child exactly once. Give termination 100ms before
  ## escalating to kill. Call on the editor thread that owns the process.
  if process.isNil:
    return
  let child = process
  process = nil
  try:
    if child.peekExitCode() == PROCESS_RUNNING:
      terminateProcess(child)
      let deadline = getMonoTime() + initDuration(milliseconds = 100)
      while child.peekExitCode() == PROCESS_RUNNING and getMonoTime() < deadline:
        sleep(1)
      if child.peekExitCode() == PROCESS_RUNNING:
        child.kill()
    discard child.waitForExit()
  except CatchableError as e:
    logError("git diff", "Failed to reap process: " & e.msg)
  finally:
    closeSafely(child)

proc readFileSafely(path: string): string =
  try:
    readFile(path)
  except CatchableError as e:
    logError("git diff", "Failed to read temp file " & path & ": " & e.msg)
    ""

proc abandonGitDiffProcess*(diffProc: GitDiffProcess) =
  ## Terminate and reap a pending GitDiffProcess and release its resources.
  ## Used by callers that cache pending async diffs
  ## (e.g. status-line cache) to clean up on buffer close or editor
  ## shutdown. Safe to call multiple times; swallows all process/OS
  ## errors so it can be used from shutdown paths.
  if diffProc.isNil:
    return
  releaseGitProcess(diffProc.process)
  cleanupTempFiles(diffProc)

proc tryCanonicalPath(path: string): string =
  ## Resolve symlinks, falling back to the original path. For missing files,
  ## canonicalize the parent directory instead.
  try:
    return expandFilename(path)
  except OSError, ValueError:
    discard
  let parent = path.parentDir
  if parent.len > 0 and parent != path:
    try:
      let canonParent = expandFilename(parent)
      let base = path.extractFilename
      if base.len > 0:
        return canonParent / base
      else:
        return canonParent
    except OSError, ValueError:
      discard
  return path

proc tryCanonicalParentPath(path: string): string =
  ## Resolve directory symlinks without resolving the final path component.
  ## Git needs the final component when it is an in-repository symlink, while
  ## the parent must use the same canonical spelling as the repository root.
  let parent = path.parentDir()
  let base = path.extractFilename()
  if parent.len == 0 or parent == path or base.len == 0:
    path
  else:
    tryCanonicalPath(parent) / base

proc calculateRelativePath(filePath, gitRoot: string): string =
  ## Calculate relative path from git root to file
  ## Handles both absolute and relative paths
  if filePath.isAbsolute:
    # Absolute path: convert to relative
    if filePath == gitRoot:
      return ""
    # gitRoot "/": the generic prefix check would become "//" and fail.
    if gitRoot == "/":
      if filePath.len > 1:
        return filePath[1 .. ^1]
      else:
        return ""
    elif filePath.startsWith(gitRoot & "/"):
      return filePath[gitRoot.len + 1 .. ^1]
    else:
      # File is outside git root, just use filename
      return filePath.extractFilename()
  else:
    # Already relative path: use as-is
    return filePath

proc parseDiffHunk(hunkHeader: string): tuple[startLine: int, lineCount: int] =
  ## Parse a diff hunk header like "@@ -10,5 +10,7 @@"
  ## Returns the start line and line count for the new file
  ## Example: "@@ -10,5 +10,7 @@" means starting at line 10 with 7 lines

  # Find the second part (new file info) after the space
  let parts = hunkHeader.split(' ')
  if parts.len < 3:
    return (0, 0)

  # Parse "+10,7" -> startLine=10, lineCount=7
  let newInfo = parts[2]
  if not newInfo.startsWith('+'):
    return (0, 0)

  let newInfoParts = newInfo[1 ..^ 1].split(',')
  if newInfoParts.len == 0:
    return (0, 0)

  let startLine =
    try:
      parseInt(newInfoParts[0])
    except ValueError:
      0

  let lineCount =
    if newInfoParts.len > 1:
      try:
        parseInt(newInfoParts[1])
      except ValueError:
        1
    else:
      1

  return (startLine, lineCount)

proc processDeleteAddPairs(lines: seq[GitDiffLine]): seq[GitDiffLine] =
  ## Convert consecutive delete+add groups to modified
  ## Collects groups of consecutive deletes followed by adds and converts
  ## matching pairs to Modified kind
  ##
  ## This is a common pattern in git diff output where a modified line
  ## is represented as a delete followed by an add
  var i = 0
  while i < lines.len:
    # Collect all consecutive deletes
    var deleteStart = i
    var deleteCount = 0
    while i < lines.len and lines[i].kind == Deleted:
      deleteCount.inc
      i.inc

    # Collect all consecutive adds that follow
    var addStart = i
    var addCount = 0
    while i < lines.len and lines[i].kind == Added:
      addCount.inc
      i.inc

    if deleteCount > 0 and addCount > 0:
      # We have deletes followed by adds - convert pairs to modified
      let minCount = min(deleteCount, addCount)

      # Convert matching pairs to modified
      for j in 0 ..< minCount:
        let addLine = lines[addStart + j]
        result.add(GitDiffLine(lineNumber: addLine.lineNumber, kind: Modified))

      # Add remaining deletes (if any)
      for j in minCount ..< deleteCount:
        result.add(lines[deleteStart + j])

      # Add remaining adds (if any)
      for j in minCount ..< addCount:
        result.add(lines[addStart + j])
    elif deleteCount > 0:
      # Only deletes, no adds
      for j in 0 ..< deleteCount:
        result.add(lines[deleteStart + j])
    elif addCount > 0:
      # Only adds, no deletes
      for j in 0 ..< addCount:
        result.add(lines[addStart + j])
    # else: no deletes or adds, continue to next iteration

proc parseDiffOutput(output: string): GitDiffInfo =
  ## Parse git diff output into GitDiffInfo
  ## This is a shared function used by both sync and async implementations
  var diffInfo = GitDiffInfo(lines: @[])

  # Track current line number while parsing
  var currentLine = 0
  var inHunk = false

  for line in output.splitLines():
    if line.startsWith("@@"):
      # Parse hunk header to get starting line number
      let (startLine, _) = parseDiffHunk(line)
      currentLine = startLine - 1 # Convert to 0-based
      inHunk = true
    elif inHunk:
      if line.startsWith("+") and not line.startsWith("+++"):
        # Added line
        diffInfo.lines.add(GitDiffLine(lineNumber: currentLine, kind: Added))
        currentLine.inc
      elif line.startsWith("-") and not line.startsWith("---"):
        # Deleted line (doesn't increment currentLine)
        diffInfo.lines.add(GitDiffLine(lineNumber: currentLine, kind: Deleted))
      elif line.startsWith(" "):
        # Unchanged line (context)
        currentLine.inc
      elif line.len > 0 and not line.startsWith("\\"):
        # Modified line is represented as delete + add
        # This is handled by the above cases
        discard

  # Convert consecutive delete+add groups to modified
  diffInfo.lines = processDeleteAddPairs(diffInfo.lines)
  return diffInfo

proc advanceToGitShow(
    diffProc: GitDiffProcess, gitRootOutput: string
): Option[Result[GitDiffInfo, string]] =
  var gitRoot = gitRootOutput.strip()
  if gitRoot.len == 0:
    diffProc.head = ghUntracked
    return some(Result[GitDiffInfo, string].err("File is not in a git repository"))
  # Normalize trailing slash (e.g. "/home/x/proj/") except for root "/".
  if gitRoot.len > 1 and gitRoot.endsWith("/"):
    gitRoot = gitRoot[0 .. ^2]

  let # git rev-parse returns the real path; canonicalize to match symlinked paths.
    canonGitRoot = tryCanonicalPath(gitRoot)
  # Relative buffer paths resolve against the process CWD, matching the
  # directory where the rev-parse stage ran git.
  let resolvedFilePath = absoluteName(diffProc.filePath)
  let canonFilePath = tryCanonicalPath(resolvedFilePath)
  # Compare collapsed paths so a ".."-reached sibling is not mistaken for an
  # in-repo file.
  let canonGuardPath = normalizedPath(canonFilePath)
  let isUnderCanonRoot =
    if canonGitRoot == "/":
      true
    else:
      canonGuardPath.startsWith(canonGitRoot & "/")
  # Preserve the final symlink when it points outside the root, but canonicalize
  # its parent so aliases such as macOS /var -> /private/var still match.
  let effectivePath =
    if isUnderCanonRoot:
      canonFilePath
    else:
      tryCanonicalParentPath(resolvedFilePath)
  # Collapse "." / ".." / duplicate separators for the guard and the
  # `HEAD:<path>` argument (git rejects "..").
  let guardEffectivePath = normalizedPath(effectivePath)
  let relativePath = calculateRelativePath(guardEffectivePath, canonGitRoot)
  # Reject paths at the git root itself or outside it (basename fallback).
  if relativePath.len == 0:
    diffProc.head = ghUntracked
    return some(Result[GitDiffInfo, string].err("File is not in a git repository"))
  let isUnderRoot =
    if canonGitRoot == "/":
      true
    else:
      guardEffectivePath.startsWith(canonGitRoot & "/")
  if not isUnderRoot:
    diffProc.head = ghUntracked
    return some(Result[GitDiffInfo, string].err("File is not in a git repository"))
  diffProc.workingDir = canonGitRoot
  diffProc.resolvedOutsideRepo = not isUnderCanonRoot
  # Only a diff reads HEAD's copy. A probe, or a symlink pointing outside
  # (HEAD holds the link text, so there is nothing to diff), only asks whether
  # the path is in HEAD.
  if diffProc.probe or diffProc.resolvedOutsideRepo:
    try:
      diffProc.process = startGitMetadataProcess(
        canonGitRoot, ["cat-file", "-e", "HEAD:" & relativePath]
      )
    except OSError as e:
      return
        some(Result[GitDiffInfo, string].err("Failed to start git cat-file: " & e.msg))
    diffProc.stage = gdsGitShow
    return none(Result[GitDiffInfo, string])

  let tempOriginal =
    try:
      newDiffTemp("moe_original_")
    except CatchableError as e:
      return
        some(Result[GitDiffInfo, string].err("Failed to create temp file: " & e.msg))

  # Before the child starts, so that every failure cleans it up.
  diffProc.tempOriginal = tempOriginal

  # Redirect via `sh -c` so `git show` writes straight to the temp file.
  # stdout would deadlock the poll loop for blobs larger than the pipe
  # buffer, and a chatty stderr (LFS/textconv filters) would do the same;
  # both fds are routed off the Nim-side pipe so `peekExitCode` polling
  # can never wedge on a full pipe.
  let nextProc =
    try:
      when defined(posix):
        let command = "exec git -C \"$1\" show \"HEAD:$2\" >| \"$3\" 2>/dev/null"
        startProcess(
          "sh",
          args = ["-c", command, "sh", canonGitRoot, relativePath, tempOriginal],
          options = {poUsePath},
        )
      else:
        let command = "exec git show \"HEAD:$1\" >| \"$2\" 2>/dev/null"
        startProcess(
          "sh",
          workingDir = canonGitRoot,
          args = ["-c", command, "sh", relativePath, tempOriginal],
          options = {poUsePath, poStdErrToStdOut},
        )
    except OSError as e:
      removeTempFileSafely(tempOriginal)
      return some(Result[GitDiffInfo, string].err("Failed to start git show: " & e.msg))

  diffProc.process = nextProc
  diffProc.stage = gdsGitShow
  return none(Result[GitDiffInfo, string])

proc advanceToGitDiff(diffProc: GitDiffProcess): Option[Result[GitDiffInfo, string]] =
  let tempModified = diffProc.tempModified
  if tempModified.len == 0:
    return some(Result[GitDiffInfo, string].err("The buffer was not written"))

  let tempDiffOut =
    try:
      newDiffTemp("moe_diffout_")
    except CatchableError as e:
      cleanupTempFiles(diffProc)
      return
        some(Result[GitDiffInfo, string].err("Failed to create temp file: " & e.msg))

  diffProc.tempDiffOut = tempDiffOut

  # Same rationale as `advanceToGitShow`: redirect stdout to a temp file and
  # discard stderr, so a large diff (>~64KB, easy to hit with a bulk edit
  # under --unified=0) cannot block `git diff` on a full pipe while
  # `peekExitCode` spins waiting for it to exit.
  let nextProc =
    try:
      when defined(posix):
        let shellCmd =
          "exec git -C \"$1\" diff --no-index --unified=0 \"$2\" \"$3\" >| \"$4\" 2>/dev/null"
        startProcess(
          "sh",
          args = [
            "-c", shellCmd, "sh", diffProc.workingDir, diffProc.tempOriginal,
            tempModified, tempDiffOut,
          ],
          options = {poUsePath},
        )
      else:
        let shellCmd =
          "exec git diff --no-index --unified=0 \"$1\" \"$2\" >| \"$3\" 2>/dev/null"
        startProcess(
          "sh",
          workingDir = diffProc.workingDir,
          args =
            ["-c", shellCmd, "sh", diffProc.tempOriginal, tempModified, tempDiffOut],
          options = {poUsePath, poStdErrToStdOut},
        )
    except OSError as e:
      cleanupTempFiles(diffProc)
      return some(Result[GitDiffInfo, string].err("Failed to start git diff: " & e.msg))

  diffProc.process = nextProc
  diffProc.stage = gdsGitDiff
  return none(Result[GitDiffInfo, string])

proc pollGitDiff(
    diffProc: GitDiffProcess, timeout: float = DEFAULT_GIT_DIFF_TIMEOUT
): Option[Result[GitDiffInfo, string]] =
  ## Poll the buffer-diff pipeline. Returns:
  ## - `none` while a stage is still running
  ## - `some(ok(info))` after the final stage completes successfully
  ## - `some(err(msg))` on timeout or any stage failure

  if diffProc.isNil or diffProc.process.isNil:
    return some(Result[GitDiffInfo, string].err("Git diff process is closed"))

  if epochTime() - diffProc.startTime > timeout:
    abandonGitDiffProcess(diffProc)
    return some(
      Result[GitDiffInfo, string].err(
        "Git diff timed out after " & $timeout & " seconds"
      )
    )

  let exitCode = diffProc.process.peekExitCode()
  if exitCode == PROCESS_RUNNING:
    return none(Result[GitDiffInfo, string])

  let output = drainExitedProcessOutput(diffProc.process)
  releaseGitProcess(diffProc.process)

  case diffProc.stage
  of gdsGitRoot:
    if exitCode != 0:
      diffProc.head = ghUntracked
      return some(Result[GitDiffInfo, string].err("File is not in a git repository"))
    return advanceToGitShow(diffProc, output)
  of gdsGitShow:
    if exitCode != 0:
      diffProc.head = ghUntracked
      return some(Result[GitDiffInfo, string].err("File is not in a git repository"))
    diffProc.head = ghTracked
    # A probe has its answer. A symlink pointing outside has no diff, and
    # still counts as tracked (the symlink is in HEAD).
    if diffProc.probe or diffProc.resolvedOutsideRepo:
      return some(Result[GitDiffInfo, string].ok(GitDiffInfo(lines: @[])))
    return advanceToGitDiff(diffProc)
  of gdsGitDiff:
    let diffOutput = readFileSafely(diffProc.tempDiffOut)
    cleanupTempFiles(diffProc)
    if exitCode != 0 and exitCode != 1:
      return some(
        Result[GitDiffInfo, string].err("Git diff failed with exit code " & $exitCode)
      )
    return some(Result[GitDiffInfo, string].ok(parseDiffOutput(diffOutput)))

proc checkGitDiffComplete*(
    diffProc: GitDiffProcess, timeout: float = DEFAULT_GIT_DIFF_TIMEOUT
): Option[Result[GitDiffInfo, string]] =
  ## Advance a diff pipeline, releasing resources on completion or any error.
  ## Returns none while running, or a result once finished. Closed pipelines
  ## return an error; repeated cleanup is safe.
  try:
    result = pollGitDiff(diffProc, timeout)
  except CatchableError as e:
    abandonGitDiffProcess(diffProc)
    result = some(Result[GitDiffInfo, string].err(e.msg))
  if result.isSome and not diffProc.isNil:
    # Whichever stage it ended at, no temp file outlives the pipeline.
    cleanupTempFiles(diffProc)

proc writeBufferForDiff(buffer: TextBuffer): Result[string, string] =
  ## Write `buffer` as saved to a new temp file and return its path. The copy
  ## lives only for this call.
  let path =
    try:
      newDiffTemp("moe_modified_")
    except CatchableError as e:
      return err("Failed to create temp file: " & e.msg)
  try:
    writeFile(path, buffer.getFileContent())
  except CatchableError as e:
    removeTempFileSafely(path)
    return err("Failed to write the buffer: " & e.msg)
  ok(path)

proc startGitDiffFromBufferAsync*(
    buffer: TextBuffer, probe = false
): Result[GitDiffProcess, string] =
  ## Start the buffer-vs-HEAD diff pipeline as a background state machine.
  ## Returns a `GitDiffProcess` that must be polled with `checkGitDiffComplete`;
  ## every `git` invocation runs in a subprocess so this call never blocks.
  ## The buffer is read now, so the diff is of the text at this call. With
  ## `probe`, only ask whether the file is in HEAD and leave the buffer unread.

  when defined(moe.embedded) and defined(windows):
    discard buffer
    return err("Git diff is unavailable in embedded mode on Windows")

  if buffer.fullPath.isNone:
    return err("Buffer has no associated file path")

  let filePath = $buffer.fullPath.get
  let fileDir = filePath.parentDir()
  # Write before starting a child so a buffer read failure cannot orphan it.
  let tempModified =
    if probe:
      ""
    else:
      ?buffer.writeBufferForDiff()

  let process =
    try:
      when defined(posix):
        startGitMetadataProcess(fileDir, ["rev-parse", "--show-toplevel"])
      else:
        startProcess(
          "git",
          workingDir = fileDir,
          args = ["rev-parse", "--show-toplevel"],
          options = {poUsePath, poStdErrToStdOut},
        )
    except OSError as e:
      removeTempFileSafely(tempModified)
      return err("Failed to start git process: " & e.msg)

  let diffProc = GitDiffProcess(
    process: process,
    stage: gdsGitRoot,
    # After the write, so a large buffer's copy does not eat into the timeout.
    startTime: epochTime(),
    filePath: filePath,
    workingDir: fileDir,
    probe: probe,
    tempModified: tempModified,
  )

  return ok(diffProc)

proc applyGitDiffToBuffer*(buffer: TextBuffer, diffInfo: GitDiffInfo) =
  ## Apply git diff information to buffer sidebar markers
  ## This will set appropriate markers for added, modified, and deleted lines
  var markers = initTable[int, LineMarkerKind]()
  for diffLine in diffInfo.lines:
    if diffLine.lineNumber >= 0 and diffLine.lineNumber < buffer.len:
      markers[diffLine.lineNumber] =
        case diffLine.kind
        of Added: GitAdded
        of Modified: GitChanged
        of Deleted: GitDeleted
  # Compared with the markers there, so the same diff draws nothing.
  buffer.setGitMarkers(markers)

proc countGitChangedLines*(
    diffInfo: GitDiffInfo
): tuple[added: int, modified: int, deleted: int] =
  ## Count the number of added, modified, and deleted lines in a git diff
  result = (added: 0, modified: 0, deleted: 0)
  for line in diffInfo.lines:
    case line.kind
    of Added: result.added.inc
    of Modified: result.modified.inc
    of Deleted: result.deleted.inc
