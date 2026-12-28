## Event-driven embedding, repository sharing and stale-result regressions.
import std/[options, os, osproc, streams, tables, tempfiles, monotimes, times]
import pkg/results
import ../src/moepkg/[buffer, git_cache, git_diff]
import isolation_test_helper

isolateGit()

proc git(root: string, args: openArray[string]): string =
  let child = startProcess(
    "git", workingDir = root, args = args, options = {poUsePath, poStdErrToStdOut}
  )
  try:
    result = child.outputStream.readAll()
    doAssert child.waitForExit() == 0, result
  finally:
    child.close()

proc repository(): string =
  result = expandFilename(createTempDir("moe-refresh-events-", ""))
  discard git(result, ["init", "-q"])
  discard git(result, ["symbolic-ref", "HEAD", "refs/heads/main"])
  writeFile(result / "a.txt", "one\n")
  createDir(result / "sub")
  writeFile(result / "sub/b.txt", "two\n")
  discard git(result, ["add", "."])
  discard git(
    result,
    [
      "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm",
      "initial",
    ],
  )

proc load(path: string): TextBuffer =
  result = newTextBuffer()
  doAssert result.loadFile(path).isOk

proc pending(gc: GitCacheState): bool =
  if gc.gitDiffPendingCount() > 0:
    return true
  for entry in gc.repositories.values:
    if not entry.pending.isNil:
      return true

proc drain(gc: var GitCacheState) =
  let deadline = getMonoTime() + initDuration(seconds = 10)
  while gc.pending() and getMonoTime() < deadline:
    gc.reapGitPipelines()
    if gc.pending():
      sleep(1)
  doAssert not gc.pending()

proc settle(gc: var GitCacheState, b: TextBuffer) =
  ## Run the diff ticks until nothing more is due: a probe first while git has
  ## not said the file is tracked, then the diff.
  for _ in 0 ..< 3:
    gc.scheduleGitRefresh(b)
    if not gc.pending():
      return
    gc.drain()
  doAssert false, "the diff did not settle"

block event_mode_suppresses_ttl_but_keeps_edits_and_requests:
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  let b = load(root / "a.txt")
  gc.setGitRefreshMode(grmEventDriven)
  gc.refreshGitBranch(b)
  gc.settle(b)
  doAssert gc.gitBranchName(b) == "main"
  doAssert gc.gitDiffCacheCounts(b).isSome
  doAssert gc.revision > 0
  gc.diffEntries[b.id].lastRefresh = getMonoTime() - initDuration(hours = 1)
  gc.repositories[root].lastRefresh = getMonoTime() - initDuration(hours = 1)
  let revision = gc.revision
  gc.scheduleGitRefresh(b)
  gc.refreshGitBranch(b)
  doAssert not gc.pending()
  doAssert gc.revision == revision
  b.advanceContentVersion()
  gc.scheduleGitRefresh(b)
  doAssert gc.gitDiffPendingCount() == 1
  gc.drain()
  gc.requestGitRefresh(b)
  gc.scheduleGitRefresh(b)
  doAssert gc.gitDiffPendingCount() == 1
  gc.drain()
  gc.setGitRefreshMode(grmPeriodic)
  gc.diffEntries[b.id].lastRefresh = getMonoTime() - initDuration(hours = 1)
  gc.scheduleGitRefresh(b)
  gc.refreshGitBranch(b)
  doAssert gc.gitDiffPendingCount() == 1
  doAssert not gc.repositories[root].pending.isNil

block branch_query_is_shared_and_notifications_are_scoped:
  let root = repository()
  let otherRoot = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
    removeDir(otherRoot)
  gc.setGitRefreshMode(grmEventDriven)
  let a = load(root / "a.txt")
  let b = load(root / "sub/b.txt")
  let other = load(otherRoot / "a.txt")
  gc.refreshGitBranch(a)
  let child = gc.repositories[root].pending
  gc.refreshGitBranch(b)
  doAssert gc.repositories.len == 1
  doAssert gc.repositories[root].pending == child
  gc.refreshGitBranch(other)
  gc.settle(a)
  gc.settle(other)
  discard git(root, ["checkout", "-qb", "updated"])
  gc.notifyGitRepositoryChanged(root)
  doAssert gc.diffEntries[a.id].forced
  doAssert not gc.diffEntries[other.id].forced
  doAssert gc.repositories[root].forced
  doAssert not gc.repositories[otherRoot].forced
  doAssert not gc.pending() # notification does not launch work
  gc.refreshGitBranch(b)
  gc.drain()
  doAssert gc.gitBranchName(a) == "updated"
  doAssert gc.gitBranchName(b) == "updated"
  doAssert gc.gitBranchName(other) == "main"
  gc.evictGitCacheForBuffer(a)
  doAssert root in gc.repositories
  gc.evictGitCacheForBuffer(b)
  doAssert root notin gc.repositories

block superseded_diffs_never_publish:
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  let b = load(root / "a.txt")
  gc.settle(b)
  for reason in 0 .. 2:
    gc.requestGitRefresh(b)
    gc.scheduleGitRefresh(b)
    doAssert gc.gitDiffPendingCount() == 1
    case reason
    of 0:
      doAssert not gc.diffEntries[b.id].pending.get.probe
      b.advanceContentVersion()
    of 1:
      b.takeName(root / "sub/b.txt")
    else:
      gc.notifyGitRepositoryChanged(root)
    let revision = gc.revision
    gc.drain()
    doAssert gc.diffEntries[b.id].forced
    doAssert gc.diffEntries[b.id].pendingDiffInfo.isNone
    doAssert gc.revision == revision
  # The path moved, so git is asked about the new file before the diff.
  gc.settle(b)
  doAssert not gc.diffEntries[b.id].forced
  doAssert gc.gitDiffCacheCounts(b).isSome

block revision_advances_only_when_the_shown_answer_changes:
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  let b = load(root / "a.txt")
  gc.refreshGitBranch(b)
  gc.settle(b)
  doAssert gc.gitBranchName(b) == "main"
  let revision = gc.revision
  # The same answers again, as a periodic refresh would ask.
  gc.requestGitRefresh(b)
  gc.repositories[root].forced = true
  gc.settle(b)
  gc.refreshGitBranch(b)
  gc.drain()
  doAssert gc.revision == revision
  # HEAD moves away from the buffer's text: the counts change.
  writeFile(root / "a.txt", "one\nmore\n")
  discard git(
    root,
    [
      "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qam",
      "more",
    ],
  )
  gc.requestGitRefresh(b)
  gc.settle(b)
  doAssert gc.gitDiffCounts(b) != (0, 0, 0)
  doAssert gc.revision > revision

block in_flight_branch_notification_discards_old_result:
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  let b = load(root / "a.txt")
  gc.refreshGitBranch(b)
  gc.notifyGitRepositoryChanged(root)
  gc.drain()
  doAssert gc.gitBranchName(b) == ""
  doAssert gc.revision == 0
  doAssert gc.repositories[root].forced
  gc.refreshGitBranch(b)
  gc.drain()
  doAssert gc.gitBranchName(b) == "main"

block linked_worktrees_have_separate_branch_entries:
  let root = repository()
  let container = expandFilename(createTempDir("moe-refresh-worktree-", ""))
  let worktree = container / "linked"
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(container)
    removeDir(root)
  discard git(root, ["worktree", "add", "-qb", "linked", worktree])
  let a = load(root / "a.txt")
  let b = load(worktree / "a.txt")
  gc.refreshGitBranch(a)
  gc.refreshGitBranch(b)
  gc.drain()
  doAssert gc.repositories.len == 2
  doAssert gc.gitBranchName(a) == "main"
  doAssert gc.gitBranchName(b) == "linked"

block notification_discovers_a_new_repository:
  let root = expandFilename(createTempDir("moe-refresh-init-", ""))
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  writeFile(root / "a.txt", "one\n")
  let b = load(root / "a.txt")
  gc.setGitRefreshMode(grmEventDriven)
  gc.refreshGitBranch(b)
  gc.scheduleGitRefresh(b)
  gc.drain()
  doAssert gc.repositories.len == 0
  discard git(root, ["init", "-q"])
  discard git(root, ["add", "."])
  discard git(
    root,
    [
      "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm",
      "initial",
    ],
  )
  gc.notifyGitRepositoryChanged(root)
  gc.refreshGitBranch(b)
  gc.settle(b)
  doAssert gc.repositories.len == 1
  doAssert gc.isBufferGitTracked(b)

block notification_discovers_a_nested_repository:
  let root = repository()
  let otherRoot = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
    removeDir(otherRoot)
  gc.setGitRefreshMode(grmEventDriven)
  let b = load(root / "sub/b.txt")
  let other = load(otherRoot / "a.txt")
  gc.refreshGitBranch(b)
  gc.refreshGitBranch(other)
  gc.settle(b)
  gc.settle(other)
  doAssert gc.branchEntries[b.id].repositoryPath == root
  doAssert gc.diffEntries[b.id].repositoryPath == root
  doAssert gc.gitBranchName(b) == "main"
  doAssert gc.gitBranchName(other) == "main"

  let nestedRoot = root / "sub"
  discard git(nestedRoot, ["init", "-q"])
  discard git(nestedRoot, ["symbolic-ref", "HEAD", "refs/heads/inner"])
  discard git(nestedRoot, ["add", "b.txt"])
  discard git(
    nestedRoot,
    [
      "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm",
      "initial",
    ],
  )

  gc.notifyGitRepositoryChanged(nestedRoot)
  doAssert gc.repositories[root].forced
  doAssert gc.diffEntries[b.id].forced
  doAssert not gc.branchEntries[b.id].populated
  doAssert not gc.diffEntries[other.id].forced
  doAssert gc.branchEntries[other.id].populated

  gc.refreshGitBranch(b)
  gc.scheduleGitRefresh(b)
  gc.drain()
  doAssert gc.branchEntries[b.id].repositoryPath == nestedRoot
  doAssert gc.diffEntries[b.id].repositoryPath == nestedRoot
  doAssert gc.gitBranchName(b) == "inner"
  doAssert gc.isBufferGitTracked(b)

  removeDir(nestedRoot / ".git")
  gc.notifyGitRepositoryChanged(nestedRoot)
  gc.refreshGitBranch(b)
  gc.scheduleGitRefresh(b)
  gc.drain()
  doAssert gc.branchEntries[b.id].repositoryPath == root
  doAssert gc.diffEntries[b.id].repositoryPath == root
  doAssert gc.gitBranchName(b) == "main"
  doAssert gc.isBufferGitTracked(b)

block revision_advances_when_a_buffer_moves_to_a_cached_repository:
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  let outer = load(root / "a.txt")
  gc.refreshGitBranch(outer)
  gc.drain()
  let nestedRoot = root / "sub"
  discard git(nestedRoot, ["init", "-q"])
  discard git(nestedRoot, ["symbolic-ref", "HEAD", "refs/heads/inner"])
  discard git(
    nestedRoot,
    [
      "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm",
      "initial", "--allow-empty",
    ],
  )
  let b = load(nestedRoot / "b.txt")
  gc.refreshGitBranch(b)
  gc.drain()
  doAssert gc.gitBranchName(b) == "inner"
  doAssert gc.gitBranchName(outer) == "main"

  # The outer repository is already cached, so no process starts or is reaped.
  removeDir(nestedRoot / ".git")
  gc.branchEntries[b.id].populated = false
  let revision = gc.revision
  gc.refreshGitBranch(b)
  doAssert gc.repositories[root].pending.isNil
  doAssert gc.gitBranchName(b) == "main"
  doAssert gc.revision > revision

block failed_diff_completion_retries_in_event_mode:
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  gc.setGitDiffRefreshInterval(50)
  let b = load(root / "a.txt")
  gc.settle(b)
  doAssert gc.isBufferGitTracked(b)

  let child =
    startProcess("sleep", args = ["30"], options = {poUsePath, poStdErrToStdOut})
  gc.diffEntries[b.id].pending = some(
    GitDiffProcess(
      process: child,
      stage: gdsGitRoot,
      startTime: epochTime() - 10,
      filePath: $b.fullPath.get,
    )
  )
  gc.reapGitPipelines()
  doAssert not gc.pending()
  # The timeout came before git answered, so the last answer stands.
  doAssert gc.isBufferGitTracked(b)
  doAssert gc.diffEntries[b.id].retryAfter.isSome
  let retryDeadline = gc.diffEntries[b.id].retryAfter
  gc.scheduleGitRefresh(b)
  doAssert not gc.pending()
  doAssert gc.diffEntries[b.id].retryAfter == retryDeadline

  gc.diffEntries[b.id].retryAfter = some(getMonoTime() - initDuration(seconds = 1))
  gc.scheduleGitRefresh(b)
  doAssert gc.gitDiffPendingCount() == 1
  gc.drain()
  doAssert gc.isBufferGitTracked(b)
  doAssert gc.diffEntries[b.id].retryAfter.isNone

block an_untracked_file_is_probed_and_never_written:
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  writeFile(root / "c.txt", "untracked\n")
  let b = load(root / "c.txt")
  for edit in 0 .. 1:
    if edit > 0:
      doAssert b.insertText(BufferPosition(line: 0, column: 0), "x").isOk
    gc.scheduleGitRefresh(b)
    doAssert gc.gitDiffPendingCount() == 1
    let diffProc = gc.diffEntries[b.id].pending.get
    doAssert diffProc.probe
    doAssert diffProc.tempModified.len == 0
    gc.drain()
    doAssert diffProc.head == ghUntracked
    doAssert not gc.isBufferGitTracked(b)
    doAssert not gc.diffEntries[b.id].forced

block a_tracked_file_is_probed_then_diffed:
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  let b = load(root / "a.txt")
  doAssert b.insertText(BufferPosition(line: 0, column: 0), "new\n").isOk
  gc.scheduleGitRefresh(b)
  doAssert gc.diffEntries[b.id].pending.get.probe
  gc.drain()
  # Tracked, so the diff is due; nothing is shown until it lands.
  doAssert gc.diffEntries[b.id].forced
  doAssert gc.diffEntries[b.id].gitTracked
  doAssert gc.gitDiffCacheCounts(b).isNone
  gc.scheduleGitRefresh(b)
  let diffProc = gc.diffEntries[b.id].pending.get
  doAssert not diffProc.probe
  doAssert readFile(diffProc.tempModified) == b.getFileContent()
  gc.drain()
  doAssert gc.gitDiffCacheCounts(b) == some((added: 1, modified: 0, deleted: 0))
  doAssert gc.isBufferGitTracked(b)
  doAssert not fileExists(diffProc.tempModified)

block a_change_since_the_read_supersedes_even_when_changeSeq_matches:
  # Undo then a new edit brings `changeSeq` back to the value at the read with
  # other text, so the result is judged by `contentVersion`.
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  let b = load(root / "a.txt")
  gc.settle(b)
  doAssert b.insertText(BufferPosition(line: 0, column: 0), "a\n").isOk
  let seqAtRead = b.changeSeq
  gc.scheduleGitRefresh(b)
  doAssert not gc.diffEntries[b.id].pending.get.probe
  doAssert b.undo().isOk
  doAssert b.insertText(BufferPosition(line: 0, column: 0), "b\nb\n").isOk
  doAssert b.changeSeq == seqAtRead
  gc.drain()
  doAssert gc.diffEntries[b.id].forced
  doAssert gc.diffEntries[b.id].pendingDiffInfo.isNone
  doAssert gc.gitDiffCacheCounts(b) == some((added: 0, modified: 0, deleted: 0))
  gc.settle(b)
  doAssert gc.gitDiffCacheCounts(b) == some((added: 2, modified: 0, deleted: 0))

block a_no_undo_change_since_the_read_supersedes_the_diff:
  # A live `:s` preview writes without undo and leaves `changeSeq` alone. A
  # diff read before it must not land on the previewed text.
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  let b = load(root / "a.txt")
  gc.settle(b)
  gc.requestGitRefresh(b)
  gc.scheduleGitRefresh(b)
  let seqAtRead = b.changeSeq
  let swap = b.replaceLinesNoUndo(0, 1, @["preview", "preview"])
  doAssert swap.isSome
  doAssert b.changeSeq == seqAtRead
  gc.drain()
  doAssert gc.diffEntries[b.id].forced
  gc.applyPendingGitMarkers(b)
  for i in 0 ..< b.len:
    doAssert b.lineMarkers[i].isNone
  doAssert b.revertNoUndo(swap.get)
  gc.settle(b)
  doAssert gc.gitDiffCacheCounts(b) == some((added: 0, modified: 0, deleted: 0))

block a_new_path_is_probed_before_the_buffer_is_read:
  # Whether a file is tracked is an answer about that file, so after
  # `:saveas` the buffer is not copied until git answers for the new one.
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  let b = load(root / "a.txt")
  gc.settle(b)
  doAssert gc.isBufferGitTracked(b)
  b.takeName(root / "c.txt")
  gc.scheduleGitRefresh(b)
  doAssert gc.diffEntries[b.id].pending.get.probe
  doAssert not gc.isBufferGitTracked(b)
  gc.drain()
  doAssert not gc.isBufferGitTracked(b)

block a_failed_start_keeps_the_last_answer:
  let root = repository()
  let emptyPath = createTempDir("moe-no-git-", "")
  let savedPath = getEnv("PATH")
  let savedDirectory = getCurrentDir()
  var gc: GitCacheState
  defer:
    putEnv("PATH", savedPath)
    setCurrentDir(savedDirectory)
    gc.clearGitCache()
    removeDir(emptyPath)
    removeDir(root)
  gc.setGitRefreshMode(grmEventDriven)
  let b = load(root / "a.txt")
  gc.settle(b)
  doAssert gc.isBufferGitTracked(b)
  gc.requestGitRefresh(b)
  putEnv("PATH", emptyPath)
  gc.scheduleGitRefresh(b)
  setCurrentDir(savedDirectory)
  putEnv("PATH", savedPath)
  doAssert not gc.pending()
  doAssert gc.diffEntries[b.id].retryAfter.isSome
  doAssert gc.isBufferGitTracked(b)

block failed_starts_back_off_and_retry_in_both_modes:
  let root = repository()
  let emptyPath = createTempDir("moe-no-git-", "")
  let savedPath = getEnv("PATH")
  let savedDirectory = getCurrentDir()
  defer:
    putEnv("PATH", savedPath)
    setCurrentDir(savedDirectory)
    removeDir(emptyPath)
    removeDir(root)
  let b = load(root / "a.txt")
  for mode in [grmPeriodic, grmEventDriven]:
    var gc: GitCacheState
    defer:
      gc.clearGitCache()
    gc.setGitRefreshMode(mode)
    putEnv("PATH", emptyPath)
    gc.refreshGitBranch(b)
    gc.scheduleGitRefresh(b)
    # Nim's macOS spawn path can leave cwd changed when spawning raises.
    setCurrentDir(savedDirectory)
    doAssert not gc.pending()
    doAssert gc.repositories[root].retryAfter.isSome
    doAssert gc.diffEntries[b.id].retryAfter.isSome
    let branchDeadline = gc.repositories[root].retryAfter
    let diffDeadline = gc.diffEntries[b.id].retryAfter
    putEnv("PATH", savedPath)
    for tick in 0 .. 2:
      gc.refreshGitBranch(b)
      gc.scheduleGitRefresh(b)
      doAssert not gc.pending()
      doAssert gc.repositories[root].retryAfter == branchDeadline
      doAssert gc.diffEntries[b.id].retryAfter == diffDeadline
    gc.repositories[root].retryAfter = some(getMonoTime() - initDuration(seconds = 1))
    gc.diffEntries[b.id].retryAfter = some(getMonoTime() - initDuration(seconds = 1))
    gc.refreshGitBranch(b)
    gc.scheduleGitRefresh(b)
    doAssert not gc.repositories[root].pending.isNil
    doAssert gc.gitDiffPendingCount() == 1
    gc.drain()
    doAssert gc.gitBranchName(b) == "main"
    doAssert gc.isBufferGitTracked(b)
    doAssert gc.repositories[root].retryAfter.isNone
    doAssert gc.diffEntries[b.id].retryAfter.isNone

block failed_branch_completion_preserves_name_and_retries:
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  let b = load(root / "a.txt")
  gc.setGitRefreshMode(grmEventDriven)
  gc.refreshGitBranch(b)
  gc.drain()
  for timedOut in [false, true]:
    let child =
      if timedOut:
        startProcess("/bin/sleep", args = ["30"])
      else:
        startProcess(
          "git",
          args = ["--invalid-moe-test-option"],
          options = {poUsePath, poStdErrToStdOut},
        )
    gc.repositories[root].pending = child
    gc.repositories[root].started = getMonoTime() - initDuration(seconds = 6)
    gc.drain()
    doAssert gc.gitBranchName(b) == "main"
    doAssert gc.repositories[root].retryAfter.isSome
    gc.refreshGitBranch(b)
    doAssert not gc.pending()
    gc.repositories[root].retryAfter = some(getMonoTime() - initDuration(seconds = 1))
    gc.refreshGitBranch(b)
    doAssert gc.pending()
    gc.drain()
    doAssert gc.repositories[root].retryAfter.isNone
    doAssert gc.gitBranchName(b) == "main"

block diff_only_buffer_keeps_shared_repository_alive:
  let root = repository()
  var gc: GitCacheState
  defer:
    gc.clearGitCache()
    removeDir(root)
  let a = load(root / "a.txt")
  let b = load(root / "sub/b.txt")
  gc.refreshGitBranch(a)
  let child = gc.repositories[root].pending
  gc.scheduleGitRefresh(b)
  gc.evictGitCacheForBuffer(a)
  doAssert b.id notin gc.branchEntries
  doAssert root in gc.repositories
  doAssert gc.repositories[root].pending == child
  gc.drain()
  gc.refreshGitBranch(b)
  doAssert gc.gitBranchName(b) == "main"
  doAssert not gc.pending()
  gc.evictGitCacheForBuffer(b)
  doAssert root notin gc.repositories

echo "Git refresh event regressions passed"
