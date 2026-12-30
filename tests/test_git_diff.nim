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

import
  std/[unittest, os, osproc, strutils, options, times, streams, tempfiles, monotimes]

when defined(posix):
  import std/posix

import pkg/results

import ../src/moepkg/buffer
import ../src/moepkg/git_diff {.all.}
import isolation_test_helper

isolateGit()

proc writtenBuffer(content: string): string =
  ## A temp file holding `content`, as the pipeline's start writes the buffer.
  result = genTempPath("moe_modified_", ".tmp")
  writeFile(result, content)

when defined(posix):
  const outputProbeFlag = "--moe-git-output-probe"

  if paramCount() == 1 and paramStr(1) == outputProbeFlag:
    stdout.write("ready")
    stdout.flushFile()
    sleep(2000)
    quit(0)

  proc openDescriptorCount(): int =
    for fd in 0.cint ..< 4096.cint:
      if fcntl(fd, F_GETFD) != -1:
        inc result

  block git_cleanup_reaps_children_and_closes_pipes:
    let before = openDescriptorCount()
    for timeout in [false, true]:
      let child =
        startProcess("sleep", args = ["30"], options = {poUsePath, poStdErrToStdOut})
      let pid = Pid(child.processID())
      let (scratch, scratchPath) = createTempFile("moe_cleanup_", ".tmp")
      scratch.close()
      let pipeline = GitDiffProcess(
        process: child, startTime: epochTime() - 10, tempOriginal: scratchPath
      )
      if timeout:
        doAssert checkGitDiffComplete(pipeline, timeout = 0).get.isErr
      else:
        abandonGitDiffProcess(pipeline)
      doAssert pipeline.process.isNil
      doAssert not fileExists(scratchPath)
      var status: cint
      doAssert waitpid(pid, status, WNOHANG) == -1
      doAssert errno == ECHILD
      doAssert openDescriptorCount() == before
      abandonGitDiffProcess(pipeline)
      doAssert openDescriptorCount() == before

  suite "Git process output polling":
    test "available output does not wait for pipe EOF":
      let child =
        startProcess(getAppFilename(), args = @[outputProbeFlag], options = {})
      try:
        let deadline = getMonoTime() + initDuration(seconds = 5)
        var ready = false
        while getMonoTime() < deadline:
          var readyFd = TPollfd(fd: child.outputHandle().cint, events: POLLIN)
          if posix.poll(addr readyFd, Tnfds(1), 0) > 0:
            ready = true
            break
          sleep(1)
        require ready

        let started = getMonoTime()
        check child.drainExitedProcessOutput() == "ready"
        check getMonoTime() - started < initDuration(seconds = 1)
      finally:
        if child.peekExitCode() == -1:
          child.kill()
        discard child.waitForExit()
        child.close()

  block git_cleanup_kills_a_child_that_ignores_termination:
    let before = openDescriptorCount()
    let child = startProcess(
      "sh",
      args = ["-c", "trap '' TERM; echo ready; exec sleep 30"],
      options = {poUsePath, poStdErrToStdOut},
    )
    doAssert child.outputStream.readLine() == "ready"
    let pid = Pid(child.processID())
    let pipeline = GitDiffProcess(process: child)
    let started = getMonoTime()
    abandonGitDiffProcess(pipeline)
    doAssert (getMonoTime() - started).inMilliseconds < 2000
    var status: cint
    doAssert waitpid(pid, status, WNOHANG) == -1
    doAssert errno == ECHILD
    doAssert openDescriptorCount() == before

suite "GitDiff - parseDiffHunk":
  test "Parse standard hunk header":
    let (startLine, lineCount) = parseDiffHunk("@@ -10,5 +10,7 @@")
    check startLine == 10
    check lineCount == 7

  test "Parse hunk header with single line":
    let (startLine, lineCount) = parseDiffHunk("@@ -1 +1 @@")
    check startLine == 1
    check lineCount == 1

  test "Parse hunk header with added lines only":
    let (startLine, lineCount) = parseDiffHunk("@@ -0,0 +1,3 @@")
    check startLine == 1
    check lineCount == 3

  test "Parse hunk header with zero line count":
    let (startLine, lineCount) = parseDiffHunk("@@ -5,2 +5,0 @@")
    check startLine == 5
    check lineCount == 0

  test "Parse hunk header with context text":
    let (startLine, lineCount) = parseDiffHunk("@@ -1,3 +1,4 @@ func main() {")
    check startLine == 1
    check lineCount == 4

  test "Parse invalid hunk header":
    let (startLine, lineCount) = parseDiffHunk("invalid")
    check startLine == 0
    check lineCount == 0

  test "Parse empty string":
    let (startLine, lineCount) = parseDiffHunk("")
    check startLine == 0
    check lineCount == 0

suite "GitDiff - processDeleteAddPairs":
  test "Convert single delete+add to modified":
    let lines = @[
      GitDiffLine(lineNumber: 5, kind: Deleted), GitDiffLine(lineNumber: 5, kind: Added)
    ]
    let result = processDeleteAddPairs(lines)

    check result.len == 1
    check result[0].lineNumber == 5
    check result[0].kind == Modified

  test "Convert multiple consecutive delete+add pairs to modified":
    let lines = @[
      GitDiffLine(lineNumber: 5, kind: Deleted),
      GitDiffLine(lineNumber: 6, kind: Deleted),
      GitDiffLine(lineNumber: 5, kind: Added),
      GitDiffLine(lineNumber: 6, kind: Added),
    ]
    let result = processDeleteAddPairs(lines)

    check result.len == 2
    check result[0].kind == Modified
    check result[1].kind == Modified

  test "More deletes than adds":
    let lines = @[
      GitDiffLine(lineNumber: 5, kind: Deleted),
      GitDiffLine(lineNumber: 6, kind: Deleted),
      GitDiffLine(lineNumber: 7, kind: Deleted),
      GitDiffLine(lineNumber: 5, kind: Added),
    ]
    let result = processDeleteAddPairs(lines)

    check result.len == 3
    check result[0].kind == Modified
    check result[1].kind == Deleted
    check result[2].kind == Deleted

  test "More adds than deletes":
    let lines = @[
      GitDiffLine(lineNumber: 5, kind: Deleted),
      GitDiffLine(lineNumber: 5, kind: Added),
      GitDiffLine(lineNumber: 6, kind: Added),
      GitDiffLine(lineNumber: 7, kind: Added),
    ]
    let result = processDeleteAddPairs(lines)

    check result.len == 3
    check result[0].kind == Modified
    check result[1].kind == Added
    check result[2].kind == Added

  test "Only deletes":
    let lines = @[
      GitDiffLine(lineNumber: 5, kind: Deleted),
      GitDiffLine(lineNumber: 6, kind: Deleted),
    ]
    let result = processDeleteAddPairs(lines)

    check result.len == 2
    check result[0].kind == Deleted
    check result[1].kind == Deleted

  test "Only adds":
    let lines = @[
      GitDiffLine(lineNumber: 5, kind: Added), GitDiffLine(lineNumber: 6, kind: Added)
    ]
    let result = processDeleteAddPairs(lines)

    check result.len == 2
    check result[0].kind == Added
    check result[1].kind == Added

  test "Empty input":
    let lines: seq[GitDiffLine] = @[]
    let result = processDeleteAddPairs(lines)

    check result.len == 0

  test "Non-consecutive groups":
    let lines = @[
      GitDiffLine(lineNumber: 5, kind: Deleted),
      GitDiffLine(lineNumber: 5, kind: Added),
      GitDiffLine(lineNumber: 10, kind: Deleted),
      GitDiffLine(lineNumber: 10, kind: Added),
    ]
    let result = processDeleteAddPairs(lines)

    check result.len == 2
    check result[0].kind == Modified
    check result[0].lineNumber == 5
    check result[1].kind == Modified
    check result[1].lineNumber == 10

suite "GitDiff - parseDiffOutput":
  test "Parse simple added lines":
    let output = """diff --git a/test.txt b/test.txt
index 1234567..abcdefg 100644
--- a/test.txt
+++ b/test.txt
@@ -1,0 +1,2 @@
+line 1
+line 2
"""
    let diffInfo = parseDiffOutput(output)

    check diffInfo.lines.len == 2
    check diffInfo.lines[0].lineNumber == 0
    check diffInfo.lines[0].kind == Added
    check diffInfo.lines[1].lineNumber == 1
    check diffInfo.lines[1].kind == Added

  test "Parse deleted lines":
    let output = """@@ -1,2 +1,0 @@
-deleted line 1
-deleted line 2
"""
    let diffInfo = parseDiffOutput(output)

    check diffInfo.lines.len == 2
    check diffInfo.lines[0].kind == Deleted
    check diffInfo.lines[1].kind == Deleted

  test "Parse modified lines (delete+add)":
    let output = """@@ -5,1 +5,1 @@
-old line
+new line
"""
    let diffInfo = parseDiffOutput(output)

    check diffInfo.lines.len == 1
    check diffInfo.lines[0].kind == Modified
    check diffInfo.lines[0].lineNumber == 4

  test "Parse multiple hunks":
    let output = """@@ -1,1 +1,1 @@
-old first
+new first
@@ -10,1 +10,1 @@
-old tenth
+new tenth
"""
    let diffInfo = parseDiffOutput(output)

    check diffInfo.lines.len == 2
    check diffInfo.lines[0].kind == Modified
    check diffInfo.lines[0].lineNumber == 0
    check diffInfo.lines[1].kind == Modified
    check diffInfo.lines[1].lineNumber == 9

  test "Parse with context lines":
    let output = """@@ -2,3 +2,4 @@
 context line
-deleted
+added 1
+added 2
 context line
"""
    let diffInfo = parseDiffOutput(output)

    check diffInfo.lines.len == 2
    check diffInfo.lines[0].kind == Modified
    check diffInfo.lines[1].kind == Added

  test "Parse empty diff":
    let diffInfo = parseDiffOutput("")

    check diffInfo.lines.len == 0

  test "Parse diff with no newline marker":
    let output = """@@ -1,1 +1,1 @@
-old
+new
\ No newline at end of file
"""
    let diffInfo = parseDiffOutput(output)

    check diffInfo.lines.len == 1
    check diffInfo.lines[0].kind == Modified

suite "GitDiff - calculateRelativePath":
  test "Absolute path within git root":
    let result =
      calculateRelativePath("/home/user/repo/src/file.nim", "/home/user/repo")
    check result == "src/file.nim"

  test "Absolute path at git root":
    let result = calculateRelativePath("/home/user/repo/file.nim", "/home/user/repo")
    check result == "file.nim"

  test "Relative path":
    let result = calculateRelativePath("src/file.nim", "/home/user/repo")
    check result == "src/file.nim"

  test "Absolute path outside git root":
    let result = calculateRelativePath("/other/path/file.nim", "/home/user/repo")
    check result == "file.nim"

  test "Absolute path with prefix collision returns basename":
    # /home/x/proj is prefix of /home/x/project/file.py but not parent
    let result = calculateRelativePath("/home/x/project/file.py", "/home/x/proj")
    check result == "file.py"

  test "Absolute path equal to git root":
    let result = calculateRelativePath("/home/user/repo", "/home/user/repo")
    check result == ""

  test "Git root is filesystem root":
    check calculateRelativePath("/home/x/file.py", "/") == "home/x/file.py"
    check calculateRelativePath("/", "/") == ""

  test "Absolute path under git root returns relative path":
    check calculateRelativePath("/home/user/repo/src/file.nim", "/home/user/repo") ==
      "src/file.nim"

suite "GitDiff - tryCanonicalPath":
  test "Existing file resolves via expandFilename":
    let dir = getTempDir() / "moe_git_canon_test"
    createDir(dir)
    defer:
      removeDir(dir)
    writeFile(dir / "f.txt", "x")
    check tryCanonicalPath(dir / "f.txt") == expandFilename(dir / "f.txt")

  test "Symlinked file resolves to target":
    let dir = getTempDir() / "moe_git_canon_test"
    createDir(dir)
    defer:
      removeDir(dir)
    writeFile(dir / "target.txt", "x")
    createSymlink(dir / "target.txt", dir / "link.txt")
    check tryCanonicalPath(dir / "link.txt") == expandFilename(dir / "target.txt")

  test "Canonical parent preserves the final symlink":
    let dir = getTempDir() / "moe_git_canon_test"
    createDir(dir)
    defer:
      removeDir(dir)
    let target = getTempDir() / "moe_git_canon_outside.txt"
    writeFile(target, "x")
    defer:
      removeFile(target)
    let link = dir / "link.txt"
    createSymlink(target, link)

    check tryCanonicalParentPath(link) == expandFilename(dir) / "link.txt"

  test "Non-existent file falls back to canonical parent":
    let dir = getTempDir() / "moe_git_canon_test"
    createDir(dir)
    defer:
      removeDir(dir)
    check tryCanonicalPath(dir / "missing.txt") == expandFilename(dir) / "missing.txt"

  test "Non-existent parent returns original path":
    let p = "/nonexistent_moe_canon_dir/missing.txt"
    check tryCanonicalPath(p) == p

suite "GitDiff - advanceToGitShow guards":
  test "Empty git root output returns error":
    let diffProc = GitDiffProcess(filePath: "/tmp/moe_guard/f.txt")
    let result = advanceToGitShow(diffProc, "")
    check result.isSome
    check result.get.isErr
    check result.get.error == "File is not in a git repository"

  test "Buffer path equal to git root returns error":
    let dir = getTempDir() / "moe_git_guard_equal"
    createDir(dir)
    defer:
      removeDir(dir)
    let diffProc = GitDiffProcess(filePath: dir)
    let result = advanceToGitShow(diffProc, dir)
    check result.isSome
    check result.get.isErr
    check result.get.error == "File is not in a git repository"

  test "Prefix collision outside root returns error":
    # /tmp/x/proj is a string prefix of /tmp/x/project but not a parent.
    let root = getTempDir() / "moe_git_guard_proj"
    let outsideDir = getTempDir() / "moe_git_guard_project"
    createDir(root)
    createDir(outsideDir)
    defer:
      removeDir(root)
      removeDir(outsideDir)
    let diffProc = GitDiffProcess(filePath: outsideDir / "f.py")
    let result = advanceToGitShow(diffProc, root)
    check result.isSome
    check result.get.isErr
    check result.get.error == "File is not in a git repository"

  test "Dotdot path outside root is rejected by the collapse-aware guard":
    # This path string-prefixes the root yet resolves outside it; the guard
    # must collapse "." / ".." before the prefix check.
    let root = getTempDir() / "moe_git_guard_dot"
    let outsideDir = getTempDir() / "moe_git_guard_dot_out"
    createDir(root)
    createDir(outsideDir)
    defer:
      removeDir(root)
      removeDir(outsideDir)
    let filePath = root / ".." / "moe_git_guard_dot_out" / "f.py"
    let diffProc = GitDiffProcess(filePath: filePath)
    let result = advanceToGitShow(diffProc, root)
    check result.isSome
    check result.get.isErr
    check result.get.error == "File is not in a git repository"

suite "GitDiff - countGitChangedLines":
  test "Count all types of changes":
    let diffInfo = GitDiffInfo(
      lines: @[
        GitDiffLine(lineNumber: 0, kind: Added),
        GitDiffLine(lineNumber: 1, kind: Added),
        GitDiffLine(lineNumber: 5, kind: Modified),
        GitDiffLine(lineNumber: 10, kind: Deleted),
        GitDiffLine(lineNumber: 11, kind: Deleted),
        GitDiffLine(lineNumber: 12, kind: Deleted),
      ]
    )

    let (added, modified, deleted) = countGitChangedLines(diffInfo)

    check added == 2
    check modified == 1
    check deleted == 3

  test "Count empty diff":
    let diffInfo = GitDiffInfo(lines: @[])

    let (added, modified, deleted) = countGitChangedLines(diffInfo)

    check added == 0
    check modified == 0
    check deleted == 0

  test "Count only added":
    let diffInfo = GitDiffInfo(
      lines: @[
        GitDiffLine(lineNumber: 0, kind: Added), GitDiffLine(lineNumber: 1, kind: Added)
      ]
    )

    let (added, modified, deleted) = countGitChangedLines(diffInfo)

    check added == 2
    check modified == 0
    check deleted == 0

suite "GitDiff - applyGitDiffToBuffer":
  test "Apply diff to buffer sets markers":
    let buf = newTextBuffer()
    discard buf.insertText(
      BufferPosition(line: 0, column: 0), "Line 1\nLine 2\nLine 3\nLine 4\nLine 5"
    )

    let diffInfo = GitDiffInfo(
      lines: @[
        GitDiffLine(lineNumber: 0, kind: Added),
        GitDiffLine(lineNumber: 2, kind: Modified),
        GitDiffLine(lineNumber: 4, kind: Deleted),
      ]
    )

    buf.applyGitDiffToBuffer(diffInfo)

    check buf.getLineMarker(0) == some(GitAdded)
    check buf.getLineMarker(1) == none(LineMarkerKind)
    check buf.getLineMarker(2) == some(GitChanged)
    check buf.getLineMarker(3) == none(LineMarkerKind)
    check buf.getLineMarker(4) == some(GitDeleted)

  test "The same diff again is no change to draw, keeping a conflict":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1\nLine 2\nLine 3")
    buf.setLineMarker(2, GitConflict)
    let diffInfo = GitDiffInfo(
      lines: @[
        GitDiffLine(lineNumber: 0, kind: Added), GitDiffLine(lineNumber: 2, kind: Added)
      ]
    )
    buf.applyGitDiffToBuffer(diffInfo)
    let drawn = buf.decorationVersion
    buf.applyGitDiffToBuffer(diffInfo)
    check buf.decorationVersion == drawn
    check buf.getLineMarker(2) == some(GitConflict)

    buf.applyGitDiffToBuffer(
      GitDiffInfo(lines: @[GitDiffLine(lineNumber: 1, kind: Added)])
    )
    check buf.decorationVersion != drawn
    check buf.getLineMarker(0) == none(LineMarkerKind)
    check buf.getLineMarker(1) == some(GitAdded)

  test "Apply empty diff clears markers":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1\nLine 2")
    buf.setLineMarker(0, GitAdded)
    buf.setLineMarker(1, GitChanged)

    let diffInfo = GitDiffInfo(lines: @[])

    buf.applyGitDiffToBuffer(diffInfo)

    check buf.getLineMarker(0) == none(LineMarkerKind)
    check buf.getLineMarker(1) == none(LineMarkerKind)

  test "Apply diff ignores out of bounds lines":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Line 1\nLine 2")

    let diffInfo = GitDiffInfo(
      lines: @[
        GitDiffLine(lineNumber: 0, kind: Added),
        GitDiffLine(lineNumber: 10, kind: Modified),
        GitDiffLine(lineNumber: -1, kind: Deleted),
      ]
    )

    buf.applyGitDiffToBuffer(diffInfo)

    check buf.getLineMarker(0) == some(GitAdded)
    check buf.getLineMarker(1) == none(LineMarkerKind)

  test "Apply diff preserves diagnostics and conflict markers":
    let buf = newTextBuffer()
    discard buf.insertText(
      BufferPosition(line: 0, column: 0), "Line 1\nLine 2\nLine 3\nLine 4"
    )

    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 1,
          startCol: 0,
          endLine: 1,
          endCol: 5,
          severity: bdsError,
          message: "oops",
        )
      ],
    )
    buf.setLineMarker(3, GitConflict)
    # And a pre-existing git marker that should be cleared on re-apply.
    buf.setLineMarker(0, GitAdded)

    let diffInfo = GitDiffInfo(
      lines: @[
        GitDiffLine(lineNumber: 1, kind: Modified),
        GitDiffLine(lineNumber: 2, kind: Modified),
        GitDiffLine(lineNumber: 3, kind: Added),
      ]
    )

    buf.applyGitDiffToBuffer(diffInfo)

    # New git markers applied, one of them on the diagnostic's line.
    check buf.getLineMarker(1) == some(GitChanged)
    check buf.getLineMarker(2) == some(GitChanged)
    # Old git marker cleared.
    check buf.getLineMarker(0) == none(LineMarkerKind)
    check buf.getLineMarker(3) == some(GitConflict)
    # Diagnostics untouched.
    check buf.diagnosticMarker(1) == some(SyntaxError)
    check buf.diagnostics[dsrcLsp].items.len == 1
    check buf.diagnostics[dsrcLsp].items[0].message == "oops"

suite "GitDiff - startGitDiffFromBufferAsync":
  test "Buffer without file path returns error":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "test")

    let result = startGitDiffFromBufferAsync(buf)

    check result.isErr
    check result.error == "Buffer has no associated file path"

suite "GitDiff - Integration tests with git repository":
  setup:
    let testDir = getTempDir() / "moe_git_diff_test"
    if dirExists(testDir):
      removeDir(testDir)
    createDir(testDir)

    discard execCmdEx("git init", workingDir = testDir)
    discard execCmdEx("git config user.email 'test@test.com'", workingDir = testDir)
    discard execCmdEx("git config user.name 'Test'", workingDir = testDir)

  teardown:
    if dirExists(testDir):
      removeDir(testDir)

  when defined(posix):
    test "metadata process honors a symlinked Git shim on PATH":
      let realGit = findExe("git", followSymlinks = false)
      require realGit.len > 0
      let shimDir = createTempDir("moe_git_shim_", "")
      defer:
        removeDir(shimDir)
      let shim = shimDir / "shim"
      writeFile(
        shim,
        """
#!/bin/sh
[ "${0##*/}" = git ] || exit 1
exec """ & quoteShell(realGit) &
          " \"$@\"\n",
      )
      setFilePermissions(shim, {fpUserRead, fpUserWrite, fpUserExec})
      createSymlink(shim, shimDir / "git")

      let originalPath = getEnv("PATH")
      putEnv("PATH", shimDir & PathSep & originalPath)
      defer:
        putEnv("PATH", originalPath)

      var child = startGitMetadataProcess(testDir, ["rev-parse", "--show-toplevel"])
      defer:
        releaseGitProcess(child)
      let deadline = getMonoTime() + initDuration(seconds = 5)
      var exitCode = child.peekExitCode()
      while exitCode == -1 and getMonoTime() < deadline:
        sleep(1)
        exitCode = child.peekExitCode()
      require exitCode == 0
      check child.drainExitedProcessOutput().strip() == expandFilename(testDir)

    test "buffer diff uses its repo config and each Git stage owns distinct pipes":
      let testFile = testDir / "file ' $(not-a-command).txt"
      writeFile(testFile, "original\n")
      require execCmdEx("git config color.diff never", workingDir = testDir).exitCode ==
        0
      require execCmdEx("git add -A", workingDir = testDir).exitCode == 0
      require execCmdEx("git commit -m initial", workingDir = testDir).exitCode == 0

      let otherRepo = createTempDir("moe_git_diff_other_", "")
      defer:
        removeDir(otherRepo)
      require execCmdEx("git init", workingDir = otherRepo).exitCode == 0
      require execCmdEx("git config color.diff always", workingDir = otherRepo).exitCode ==
        0
      let originalDir = getCurrentDir()
      setCurrentDir(otherRepo)
      defer:
        setCurrentDir(originalDir)

      let buffer = newTextBuffer()
      require buffer.loadFile(testFile).isOk
      discard buffer.insertText(BufferPosition(line: 0, column: 0), "modified ")

      let started = startGitDiffFromBufferAsync(buffer)
      require started.isOk
      let pipeline = started.get
      defer:
        abandonGitDiffProcess(pipeline)
      var seen: set[GitDiffStage]
      var completed = false
      let deadline = getMonoTime() + initDuration(seconds = 60)
      while not completed and getMonoTime() < deadline:
        if pipeline.stage notin seen:
          seen.incl pipeline.stage
          check pipeline.process.outputHandle() != pipeline.process.errorHandle()
        let outcome = checkGitDiffComplete(pipeline)
        if outcome.isSome:
          completed = true
          require outcome.get.isOk
          check outcome.get.get.lines.len > 0
        else:
          sleep(1)
      check completed
      check seen == {gdsGitRoot, gdsGitShow, gdsGitDiff}

  test "startGitDiffFromBufferAsync with unchanged buffer (LF, no trailing newline) returns no diff":
    let testFile = testDir / "test.txt"
    writeFile(testFile, "line 1\nline 2\nline 3")
    discard execCmdEx("git add test.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'Initial commit'", workingDir = testDir)

    let buf = newTextBuffer()
    let loadResult = buf.loadFile(testFile)
    check loadResult.isOk

    let startResult = startGitDiffFromBufferAsync(buf)
    check startResult.isOk

    var completed = false
    var diffLineCount = -1
    for _ in 0 ..< 100:
      let checkResult = checkGitDiffComplete(startResult.get)
      if checkResult.isSome:
        completed = true
        check checkResult.get.isOk
        diffLineCount = checkResult.get.get.lines.len
        break
      sleep(10)

    check completed
    check diffLineCount == 0

  test "startGitDiffFromBufferAsync with unchanged buffer (CRLF) returns no diff":
    let testFile = testDir / "test.txt"
    writeFile(testFile, "line 1\r\nline 2\r\nline 3\r\n")
    discard execCmdEx("git add test.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'Initial commit'", workingDir = testDir)

    let buf = newTextBuffer()
    let loadResult = buf.loadFile(testFile)
    check loadResult.isOk

    let startResult = startGitDiffFromBufferAsync(buf)
    check startResult.isOk

    var completed = false
    var diffLineCount = -1
    for _ in 0 ..< 100:
      let checkResult = checkGitDiffComplete(startResult.get)
      if checkResult.isSome:
        completed = true
        check checkResult.get.isOk
        diffLineCount = checkResult.get.get.lines.len
        break
      sleep(10)

    check completed
    check diffLineCount == 0

  test "startGitDiffFromBufferAsync with unchanged buffer (LF, trailing newline) returns no diff":
    let testFile = testDir / "test.txt"
    writeFile(testFile, "line 1\nline 2\nline 3\n")
    discard execCmdEx("git add test.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'Initial commit'", workingDir = testDir)

    let buf = newTextBuffer()
    let loadResult = buf.loadFile(testFile)
    check loadResult.isOk

    let startResult = startGitDiffFromBufferAsync(buf)
    check startResult.isOk

    let diffProc = startResult.get

    var completed = false
    var diffLineCount = -1
    for _ in 0 ..< 100:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        check checkResult.get.isOk
        diffLineCount = checkResult.get.get.lines.len
        break
      sleep(10)

    check completed
    check diffLineCount == 0

  test "startGitDiffFromBufferAsync with modified buffer returns diff":
    let testFile = testDir / "test.txt"
    writeFile(testFile, "line 1\nline 2\nline 3\n")
    discard execCmdEx("git add test.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'Initial commit'", workingDir = testDir)

    let buf = newTextBuffer()
    let loadResult = buf.loadFile(testFile)
    check loadResult.isOk

    discard buf.deleteRange(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 1, column: 5)
    )
    discard buf.insertText(BufferPosition(line: 1, column: 0), "modified")

    let startResult = startGitDiffFromBufferAsync(buf)
    check startResult.isOk

    let diffProc = startResult.get

    var completed = false
    var diffLineCount = -1
    for _ in 0 ..< 200:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        check checkResult.get.isOk
        diffLineCount = checkResult.get.get.lines.len
        break
      sleep(10)

    check completed
    check diffLineCount > 0

  test "startGitDiffFromBufferAsync with relative path opened from a subdirectory works":
    # Regression: bare relative filenames (e.g. `moe file.txt` from a
    # subdirectory) must resolve correctly. The path-string derivation would
    # produce `git show HEAD:file.txt` relative to the git root and fail.
    createDir(testDir / "sub")
    let testFile = testDir / "sub" / "file.txt"
    writeFile(testFile, "line 1\nline 2\n")
    discard execCmdEx("git add -A", workingDir = testDir)
    discard execCmdEx("git commit -m 'add sub/file'", workingDir = testDir)

    let cwd = getCurrentDir()
    setCurrentDir(testDir / "sub")
    try:
      let buf = newTextBuffer()
      let loadResult = buf.loadFile("file.txt")
      check loadResult.isOk
      check buf.fullPathString == testFile
      check buf.bufferName == some("file.txt")

      discard buf.insertText(BufferPosition(line: 1, column: 0), "modified ")

      let startResult = startGitDiffFromBufferAsync(buf)
      check startResult.isOk

      let diffProc = startResult.get

      var completed = false
      var diffLineCount = -1
      for _ in 0 ..< 200:
        let checkResult = checkGitDiffComplete(diffProc)
        if checkResult.isSome:
          completed = true
          check checkResult.get.isOk
          diffLineCount = checkResult.get.get.lines.len
          break
        sleep(10)

      check completed
      check diffLineCount > 0
    finally:
      setCurrentDir(cwd)

  test "startGitDiffFromBufferAsync with a multi-level relative path works":
    # Guard: a multi-level relative path (e.g. `moe sub/deep/deep.txt`) must
    # resolve to `git show HEAD:sub/deep/deep.txt` rather than a collapsed
    # or otherwise malformed repo-relative path.
    createDir(testDir / "sub" / "deep")
    let testFile = testDir / "sub" / "deep" / "deep.txt"
    writeFile(testFile, "line 1\nline 2\n")
    discard execCmdEx("git add -A", workingDir = testDir)
    discard execCmdEx("git commit -m 'add sub/deep/deep'", workingDir = testDir)

    let cwd = getCurrentDir()
    setCurrentDir(testDir)
    try:
      let buf = newTextBuffer()
      let loadResult = buf.loadFile("sub/deep/deep.txt")
      check loadResult.isOk
      check buf.fullPathString == testFile
      check buf.bufferName == some("sub/deep/deep.txt")

      discard buf.insertText(BufferPosition(line: 1, column: 0), "modified ")

      let startResult = startGitDiffFromBufferAsync(buf)
      check startResult.isOk

      let diffProc = startResult.get

      var completed = false
      var diffLineCount = -1
      for _ in 0 ..< 200:
        let checkResult = checkGitDiffComplete(diffProc)
        if checkResult.isSome:
          completed = true
          check checkResult.get.isOk
          diffLineCount = checkResult.get.get.lines.len
          break
        sleep(10)

      check completed
      check diffLineCount > 0
    finally:
      setCurrentDir(cwd)

  test "startGitDiffFromBufferAsync with a file opened through a symlinked directory works":
    # Regression: a buffer path crossing a symlinked directory lies outside the
    # git root lexically, so the HEAD path must be reconciled against the real
    # repo root reported by `rev-parse`.
    createDir(testDir / "sub")
    let testFile = testDir / "sub" / "file.txt"
    writeFile(testFile, "line 1\nline 2\n")
    discard execCmdEx("git add -A", workingDir = testDir)
    discard execCmdEx("git commit -m 'add sub/file'", workingDir = testDir)

    # The symlink must live outside the repo, like a user's ~/projects tree.
    let linkPath = getTempDir() / ("moe_git_diff_link_" & $getCurrentProcessId())
    if symlinkExists(linkPath):
      removeFile(linkPath)
    createSymlink(testDir, linkPath)
    try:
      let buf = newTextBuffer()
      let loadResult = buf.loadFile(linkPath / "sub" / "file.txt")
      check loadResult.isOk
      check buf.fullPathString == testFile
      check buf.bufferName == some(linkPath / "sub" / "file.txt")

      discard buf.insertText(BufferPosition(line: 1, column: 0), "modified ")

      let startResult = startGitDiffFromBufferAsync(buf)
      check startResult.isOk

      let diffProc = startResult.get

      var completed = false
      var diffLineCount = -1
      for _ in 0 ..< 200:
        let checkResult = checkGitDiffComplete(diffProc)
        if checkResult.isSome:
          completed = true
          check checkResult.get.isOk
          diffLineCount = checkResult.get.get.lines.len
          break
        sleep(10)

      check completed
      check diffLineCount > 0
    finally:
      if symlinkExists(linkPath):
        removeFile(linkPath)

  test "startGitDiffFromBufferAsync with untracked file returns error":
    discard
      execCmdEx("git commit --allow-empty -m 'Initial commit'", workingDir = testDir)
    let testFile = testDir / "untracked.txt"
    writeFile(testFile, "content\n")

    let buf = newTextBuffer()
    let loadResult = buf.loadFile(testFile)
    check loadResult.isOk

    let startResult = startGitDiffFromBufferAsync(buf)
    check startResult.isOk

    let diffProc = startResult.get

    var completed = false
    var gotErr = false
    for _ in 0 ..< 200:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        gotErr = checkResult.get.isErr
        break
      sleep(10)

    check completed
    check gotErr

  test "startGitDiffFromBufferAsync with large HEAD blob does not deadlock":
    # HEAD blob larger than a typical pipe buffer (~64KB on Linux). The old
    # sync-in-async path read the pipe with readAll before waitForExit, so it
    # was safe; the state machine polls peekExitCode without draining, so
    # `git show` output has to bypass the pipe (redirected to a temp file).
    let testFile = testDir / "big.txt"
    var big = ""
    for i in 0 ..< 10000:
      big.add("this is a line with some content number " & $i & "\n")
    writeFile(testFile, big)
    discard execCmdEx("git add big.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'add big'", workingDir = testDir)

    let buf = newTextBuffer()
    let loadResult = buf.loadFile(testFile)
    check loadResult.isOk

    discard buf.insertText(BufferPosition(line: 0, column: 0), "changed ")

    let startResult = startGitDiffFromBufferAsync(buf)
    check startResult.isOk

    let diffProc = startResult.get

    var completed = false
    var diffLineCount = -1
    for _ in 0 ..< 500:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        check checkResult.get.isOk
        diffLineCount = checkResult.get.get.lines.len
        break
      sleep(10)

    check completed
    check diffLineCount > 0

  test "startGitDiffFromBufferAsync with large diff output does not deadlock":
    # Bulk edit so `git diff --no-index --unified=0` output blows past the
    # kernel pipe buffer (~64KB on Linux). The gdsGitDiff stage has to
    # redirect stdout to a temp file for the same reason gdsGitShow does,
    # or `git diff` blocks on write while `peekExitCode` polls, and the
    # pipeline hits its 5s timeout.
    let testFile = testDir / "bulk.txt"
    let lineCount = 2000
    var head = ""
    for i in 0 ..< lineCount:
      head.add("original content on line number " & $i & "\n")
    writeFile(testFile, head)
    discard execCmdEx("git add bulk.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'add bulk'", workingDir = testDir)

    let buf = newTextBuffer()
    let loadResult = buf.loadFile(testFile)
    check loadResult.isOk

    # Prepend a marker to every line so every line differs from HEAD.
    for lineIdx in 0 ..< lineCount:
      discard buf.insertText(BufferPosition(line: lineIdx, column: 0), "X ")

    let startResult = startGitDiffFromBufferAsync(buf)
    check startResult.isOk

    let diffProc = startResult.get

    var completed = false
    var diffLineCount = -1
    for _ in 0 ..< 500:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        check checkResult.get.isOk
        diffLineCount = checkResult.get.get.lines.len
        break
      sleep(10)

    check completed
    check diffLineCount == lineCount

  test "buffer-diff temp files live under the OS temp dir, not the file directory":
    let testFile = testDir / "scratch.txt"
    writeFile(testFile, "line 1\nline 2\n")
    discard execCmdEx("git add scratch.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'init'", workingDir = testDir)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    discard buf.insertText(BufferPosition(line: 0, column: 0), "changed ")

    let startResult = startGitDiffFromBufferAsync(buf)
    check startResult.isOk

    let diffProc = startResult.get
    for _ in 0 ..< 500:
      if checkGitDiffComplete(diffProc).isSome:
        break
      sleep(10)

    check diffProc.tempOriginal.len > 0
    check diffProc.tempOriginal.parentDir != testDir
    check diffProc.tempModified.parentDir != testDir
    check diffProc.tempDiffOut.parentDir != testDir

    # No `moe_*` scratch files may remain in the file's directory.
    var leftovers: seq[string]
    for kind, path in walkDir(testDir):
      if kind == pcFile and extractFilename(path).startsWith("moe_"):
        leftovers.add(path)
    check leftovers.len == 0

  when defined(posix):
    test "a shell that keeps > from replacing files still gives a diff":
      let testFile = testDir / "noclobber.txt"
      writeFile(testFile, "line 1\n")
      require execCmdEx("git add noclobber.txt", workingDir = testDir).exitCode == 0
      require execCmdEx("git commit -m init", workingDir = testDir).exitCode == 0
      let buf = newTextBuffer()
      check buf.loadFile(testFile).isOk
      discard buf.insertText(BufferPosition(line: 0, column: 0), "changed ")

      # Read where sh is bash.
      let
        had = existsEnv("SHELLOPTS")
        old = getEnv("SHELLOPTS")
      putEnv("SHELLOPTS", "noclobber")
      defer:
        if had:
          putEnv("SHELLOPTS", old)
        else:
          delEnv("SHELLOPTS")
      let started = startGitDiffFromBufferAsync(buf)
      require started.isOk
      var done = none(Result[GitDiffInfo, string])
      for _ in 0 ..< 500:
        done = checkGitDiffComplete(started.get)
        if done.isSome:
          break
        sleep(10)
      require done.isSome
      require done.get.isOk
      check done.get.get.lines.len == 1

    test "the temp files are for the user alone, whatever the umask":
      let testFile = testDir / "private.txt"
      writeFile(testFile, "line 1\n")
      require execCmdEx("git add private.txt", workingDir = testDir).exitCode == 0
      require execCmdEx("git commit -m init", workingDir = testDir).exitCode == 0
      let buf = newTextBuffer()
      check buf.loadFile(testFile).isOk
      discard buf.insertText(BufferPosition(line: 0, column: 0), "changed ")

      let old = umask(0)
      defer:
        discard umask(old)
      let started = startGitDiffFromBufferAsync(buf)
      require started.isOk
      let diffProc = started.get
      defer:
        abandonGitDiffProcess(diffProc)
      # All three are there from the start of the last stage to its last poll.
      for _ in 0 ..< 500:
        require checkGitDiffComplete(diffProc).isNone
        if diffProc.stage == gdsGitDiff:
          break
        sleep(10)
      require diffProc.stage == gdsGitDiff
      for path in [diffProc.tempOriginal, diffProc.tempModified, diffProc.tempDiffOut]:
        check getFilePermissions(path) == {fpUserRead, fpUserWrite}

  test "the buffer is written before the first child starts":
    # The diff is of the text when the pipeline started, and the copy is not
    # held while the git children run.
    let testFile = testDir / "early.txt"
    writeFile(testFile, "line 1\n")
    require execCmdEx("git add early.txt", workingDir = testDir).exitCode == 0
    require execCmdEx("git commit -m init", workingDir = testDir).exitCode == 0
    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    discard buf.insertText(BufferPosition(line: 0, column: 0), "changed ")

    let diffProc = startGitDiffFromBufferAsync(buf).get
    check not diffProc.probe
    check diffProc.stage == gdsGitRoot
    check readFile(diffProc.tempModified) == buf.getFileContent()

    var finished = none(Result[GitDiffInfo, string])
    for _ in 0 ..< 500:
      finished = checkGitDiffComplete(diffProc)
      if finished.isSome:
        break
      sleep(10)
    check finished.isSome
    check finished.get.isOk
    check finished.get.get.lines.len == 1
    check diffProc.head == ghTracked
    check not fileExists(diffProc.tempModified)

  test "a probe copies neither the buffer nor HEAD's file":
    writeFile(testDir / "tracked.txt", "line 1\n")
    require execCmdEx("git add tracked.txt", workingDir = testDir).exitCode == 0
    require execCmdEx("git commit -m init", workingDir = testDir).exitCode == 0
    writeFile(testDir / "untracked.txt", "line 1\n")
    for (name, head) in [("tracked.txt", ghTracked), ("untracked.txt", ghUntracked)]:
      let buf = newTextBuffer()
      check buf.loadFile(testDir / name).isOk
      let diffProc = startGitDiffFromBufferAsync(buf, probe = true).get
      check diffProc.probe
      check diffProc.tempModified.len == 0

      var finished = none(Result[GitDiffInfo, string])
      for _ in 0 ..< 500:
        finished = checkGitDiffComplete(diffProc)
        if finished.isSome:
          break
        sleep(10)
      check finished.isSome
      check finished.get.isOk == (head == ghTracked)
      check diffProc.head == head
      check diffProc.stage == gdsGitShow
      check diffProc.tempOriginal.len == 0

  test "a pipeline that ends early still removes the written buffer":
    writeFile(testDir / "tracked.txt", "line 1\n")
    require execCmdEx("git add tracked.txt", workingDir = testDir).exitCode == 0
    require execCmdEx("git commit -m init", workingDir = testDir).exitCode == 0
    let testFile = testDir / "untracked.txt"
    writeFile(testFile, "line 1\n")
    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    let diffProc = startGitDiffFromBufferAsync(buf).get
    check fileExists(diffProc.tempModified)

    var finished = none(Result[GitDiffInfo, string])
    for _ in 0 ..< 500:
      finished = checkGitDiffComplete(diffProc)
      if finished.isSome:
        break
      sleep(10)
    check finished.isSome
    check finished.get.isErr
    check diffProc.head == ghUntracked
    check not fileExists(diffProc.tempModified)

  test "advanceToGitShow with absolute inside path completes pipeline":
    let testFile = testDir / "test.txt"
    writeFile(testFile, "line 1\nline 2\n")
    discard execCmdEx("git add test.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'Initial commit'", workingDir = testDir)

    let diffProc = GitDiffProcess(
      stage: gdsGitRoot,
      startTime: epochTime(),
      filePath: testFile,
      workingDir: testDir,
      tempModified: writtenBuffer(readFile(testFile)),
    )

    # Feed the known root directly, skipping the rev-parse stage.
    let advanced = advanceToGitShow(diffProc, expandFilename(testDir))
    check advanced.isNone
    check diffProc.stage == gdsGitShow

    var completed = false
    var finalOk = false
    for _ in 0 ..< 200:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        finalOk = checkResult.get.isOk
        break
      sleep(10)

    check completed
    check finalOk

  test "advanceToGitShow normalizes trailing slash in git root output":
    # Without normalization the prefix guard would reject every path.
    let testFile = testDir / "test.txt"
    writeFile(testFile, "line 1\nline 2\n")
    discard execCmdEx("git add test.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'Initial commit'", workingDir = testDir)

    let diffProc = GitDiffProcess(
      stage: gdsGitRoot,
      startTime: epochTime(),
      filePath: testFile,
      workingDir: testDir,
      tempModified: writtenBuffer(readFile(testFile)),
    )

    let advanced = advanceToGitShow(diffProc, expandFilename(testDir) & "/")
    check advanced.isNone
    check diffProc.stage == gdsGitShow

    var completed = false
    var finalOk = false
    for _ in 0 ..< 200:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        finalOk = checkResult.get.isOk
        break
      sleep(10)

    check completed
    check finalOk

  test "advanceToGitShow accepts in-repo path with dotdot segments":
    # The in-repo dotdot path must pass the guard with a collapsed relative
    # path rather than "sub/../test.txt".
    let testFile = testDir / "test.txt"
    writeFile(testFile, "line 1\nline 2\n")
    discard execCmdEx("git add test.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'Initial commit'", workingDir = testDir)
    createDir(testDir / "sub")

    let dotdotPath = testDir / "sub" / ".." / "test.txt"
    let diffProc = GitDiffProcess(
      stage: gdsGitRoot,
      startTime: epochTime(),
      filePath: dotdotPath,
      workingDir: testDir,
      tempModified: writtenBuffer(readFile(testFile)),
    )

    let advanced = advanceToGitShow(diffProc, expandFilename(testDir))
    check advanced.isNone
    check diffProc.stage == gdsGitShow

    var completed = false
    var finalOk = false
    for _ in 0 ..< 200:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        finalOk = checkResult.get.isOk
        break
      sleep(10)

    check completed
    check finalOk

  test "advanceToGitShow resolves symlinked buffer path against real repo root":
    # git rev-parse reports the real path; reconcile symlinked buffer paths.
    let testFile = testDir / "test.txt"
    writeFile(testFile, "line 1\nline 2\n")
    discard execCmdEx("git add test.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'Initial commit'", workingDir = testDir)

    let linkDir = getTempDir() / "moe_git_diff_test_link"
    if symlinkExists(linkDir) or fileExists(linkDir):
      removeFile(linkDir)
    createSymlink(testDir, linkDir)
    defer:
      removeFile(linkDir)

    let openedPath = linkDir / "test.txt"
    let diffProc = GitDiffProcess(
      stage: gdsGitRoot,
      startTime: epochTime(),
      filePath: openedPath,
      workingDir: linkDir,
      tempModified: writtenBuffer(readFile(openedPath)),
    )

    let advanced = advanceToGitShow(diffProc, expandFilename(testDir))
    check advanced.isNone
    check diffProc.stage == gdsGitShow

    var completed = false
    var finalOk = false
    for _ in 0 ..< 200:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        finalOk = checkResult.get.isOk
        break
      sleep(10)

    check completed
    check finalOk

  test "advanceToGitShow returns empty diff for tracked in-repo symlink pointing outside":
    # HEAD:<symlink> resolves to the symlink blob (link target text), never the
    # target's content, so comparing it against the buffer would always report
    # the whole file as rewritten. The pipeline must complete with no markers.
    let outsideFile = getTempDir() / "moe_git_diff_outside_target.txt"
    writeFile(outsideFile, "outside\n")
    let linkFile = testDir / "link.txt"
    if symlinkExists(linkFile) or fileExists(linkFile):
      removeFile(linkFile)
    createSymlink(outsideFile, linkFile)
    defer:
      removeFile(linkFile)
      removeFile(outsideFile)

    discard execCmdEx("git add link.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'Add symlink'", workingDir = testDir)

    let repoLink = getTempDir() / "moe_git_diff_outside_repo_link"
    if symlinkExists(repoLink) or fileExists(repoLink):
      removeFile(repoLink)
    createSymlink(testDir, repoLink)
    defer:
      removeFile(repoLink)

    let diffProc = GitDiffProcess(
      stage: gdsGitRoot,
      startTime: epochTime(),
      filePath: repoLink / "link.txt",
      workingDir: repoLink,
      tempModified: writtenBuffer(readFile(linkFile)),
    )

    let advanced = advanceToGitShow(diffProc, expandFilename(testDir))
    check advanced.isNone
    check diffProc.stage == gdsGitShow
    # Nothing to diff, so HEAD's link text is not copied.
    check diffProc.tempOriginal.len == 0

    var completed = false
    var finalInfo = GitDiffInfo(lines: @[])
    for _ in 0 ..< 200:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        check checkResult.get.isOk
        finalInfo = checkResult.get.get
        break
      sleep(10)

    check completed
    check finalInfo.lines.len == 0

  test "advanceToGitShow marks an untracked in-repo symlink pointing outside as untracked":
    # Absent from HEAD, so git show fails and the file must read as untracked,
    # never a bogus empty-diff "tracked".
    let outsideFile = getTempDir() / "moe_git_diff_outside_untracked.txt"
    writeFile(outsideFile, "outside\n")
    let linkFile = testDir / "untracked_link.txt"
    if symlinkExists(linkFile) or fileExists(linkFile):
      removeFile(linkFile)
    createSymlink(outsideFile, linkFile)
    defer:
      removeFile(linkFile)
      removeFile(outsideFile)

    let repoLink = getTempDir() / "moe_git_diff_untracked_repo_link"
    if symlinkExists(repoLink) or fileExists(repoLink):
      removeFile(repoLink)
    createSymlink(testDir, repoLink)
    defer:
      removeFile(repoLink)

    let diffProc = GitDiffProcess(
      stage: gdsGitRoot,
      startTime: epochTime(),
      filePath: repoLink / "untracked_link.txt",
      workingDir: repoLink,
      tempModified: writtenBuffer(readFile(linkFile)),
    )

    let advanced = advanceToGitShow(diffProc, expandFilename(testDir))
    check advanced.isNone
    check diffProc.stage == gdsGitShow

    var completed = false
    var pipelineErr = false
    for _ in 0 ..< 200:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        pipelineErr = checkResult.get.isErr
        break
      sleep(10)

    check completed
    check pipelineErr

  test "advanceToGitShow accepts a relative in-repo buffer path":
    # `moe relpath_in.txt` from the repo root: the relative path must resolve
    # against the CWD and the pipeline must complete normally.
    let testFile = testDir / "relpath_in.txt"
    writeFile(testFile, "line 1\nline 2\n")
    discard execCmdEx("git add relpath_in.txt", workingDir = testDir)
    discard execCmdEx("git commit -m 'Add relative path file'", workingDir = testDir)

    let origCwd = getCurrentDir()
    defer:
      setCurrentDir(origCwd)
    setCurrentDir(testDir)

    let diffProc = GitDiffProcess(
      stage: gdsGitRoot,
      startTime: epochTime(),
      filePath: "relpath_in.txt",
      workingDir: testDir,
      tempModified: writtenBuffer(readFile(testFile)),
    )

    let advanced = advanceToGitShow(diffProc, expandFilename(testDir))
    check advanced.isNone
    check diffProc.stage == gdsGitShow

    var completed = false
    var finalOk = false
    for _ in 0 ..< 200:
      let checkResult = checkGitDiffComplete(diffProc)
      if checkResult.isSome:
        completed = true
        finalOk = checkResult.get.isOk
        break
      sleep(10)

    check completed
    check finalOk

  test "advanceToGitShow rejects a relative buffer path outside the repo":
    # A file outside the repo, opened via a relative path, must be rejected
    # rather than falling through to a basename lookup against HEAD.
    let outsideDir = getTempDir() / "moe_git_diff_rel_outside"
    createDir(outsideDir)
    defer:
      removeDir(outsideDir)
    writeFile(outsideDir / "out.txt", "x\n")

    let origCwd = getCurrentDir()
    defer:
      setCurrentDir(origCwd)
    setCurrentDir(outsideDir)

    let diffProc = GitDiffProcess(
      stage: gdsGitRoot,
      startTime: epochTime(),
      filePath: "out.txt",
      workingDir: outsideDir,
    )

    let result = advanceToGitShow(diffProc, expandFilename(testDir))
    check result.isSome
    check result.get.isErr
    check result.get.error == "File is not in a git repository"

  test "advanceToGitShow rejects a relative basename collision with a tracked file":
    # A different file with the same basename as a tracked one, opened
    # relative from outside the repo, must be rejected instead of diffing
    # `HEAD:basename` against the repo's file.
    let testFile = testDir / "basename_collision.txt"
    writeFile(testFile, "tracked\n")
    discard execCmdEx("git add basename_collision.txt", workingDir = testDir)
    discard
      execCmdEx("git commit -m 'Add basename collision file'", workingDir = testDir)

    let outsideDir = getTempDir() / "moe_git_diff_rel_collide"
    createDir(outsideDir)
    defer:
      removeDir(outsideDir)
    writeFile(outsideDir / "basename_collision.txt", "different\n")

    let origCwd = getCurrentDir()
    defer:
      setCurrentDir(origCwd)
    setCurrentDir(outsideDir)

    let diffProc = GitDiffProcess(
      stage: gdsGitRoot,
      startTime: epochTime(),
      filePath: "basename_collision.txt",
      workingDir: outsideDir,
    )

    let result = advanceToGitShow(diffProc, expandFilename(testDir))
    check result.isSome
    check result.get.isErr
    check result.get.error == "File is not in a git repository"
