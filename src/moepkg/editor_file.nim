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

## File operation procedures (load, save, auto-save, auto-backup)

import std/[options, os, monotimes, sequtils, times, strutils]

import pkg/results

import
  types/editor_types,
  editor_buffers,
  logger,
  git_cache,
  git_conflict,
  backup,
  search_utils,
  editorconfig_helper,
  editor_hooks,
  editor_window,
  editor_undo_file,
  path_key,
  editor_mode,
  editor_notify,
  highlight,
  buffer_load_config,
  persist,
  editor_persist,
  editor_window_tab,
  buffer,
  lsp_integration,
  quick_run_utils,
  recovery_notice,
  insert_record,
  editor_substitute,
  setting_issue,
  unicode_utils

type SkippedSave* = tuple[path: string, buffer: TextBuffer, reason: WriteRefusal]
  ## File a batch save skipped.

type
  BufferSaveTarget* = tuple[buffer: TextBuffer, path: string]
    ## One file to write and the buffer supplying its text.

  BatchSaveSelection* =
    tuple[
      targets: seq[BufferSaveTarget],
      skippedExternal: seq[SkippedSave],
      unwritten: seq[BufferSaveTarget],
    ] ## Files to write, refusals, and buffers left unwritten.

type SaveAllBuffersResult* = object
  savedCount*: int
  savedPaths*: seq[string]
  skippedExternal*: seq[SkippedSave] ## Files no buffer could write.
  unwritten*: seq[BufferSaveTarget]
    ## Modified buffers another buffer already wrote (`force` only).
  failures*: seq[tuple[path: string, error: string]]
  unnamed*: seq[BufferId]
    ## Modified buffers without a file name; the last of `failures`, in order.
  warnings*: seq[string] ## `BufWritePre` failures the writes went past.
  undoWarnings*: seq[string] ## Undo histories not saved.

proc refreshGitDiff*(e: Editor) =
  ## Mark the active buffer's diff stale so the next tick re-runs the pipeline.
  ## Used on the events that change the git state without touching the buffer:
  ## save, external reload and `:e!`.
  if e.showGitDiff:
    e.state.git.requestGitRefresh(e.activeBuffer())

proc loadFile*(e: Editor, path: string): Result[(), string] =
  ## Load text file
  logDebug("editor", "Loading file: " & path)
  e.activeBuffer.loadWithConfig(e.config):
    let r = e.activeBuffer.loadFile(path)
    if r.isErr:
      logError("editor", "Failed to load file " & path & ": " & r.error)
      return err r.error

  logInfo("editor", "Successfully loaded file: " & path)

  e.restoreCursorPosition(e.activeBuffer)
  e.placeInTab(e.activeWindow, e.activeBuffer)
  # In the middle, as every other way into a buffer puts it.
  e.centerCursorLine(e.activeWindow)

  e.restoreBookmarks(e.activeBuffer)

  if e.showGitDiff:
    e.state.git.requestGitRefresh(e.activeBuffer)

  # Scan for git conflict markers. Run regardless of the highlight config so
  # that `buffer.conflictBlocks` is populated for future navigation commands.
  e.activeBuffer.refreshConflicts()
  e.noteConflictScan()

  # LSP initialization - non-blocking, will start in background
  discard e.lsp.onBufferOpen(e.activeBuffer) # onBufferOpen reports its own failure

  # This path reads into the existing buffer instead of going through
  # `initLoadedBuffer`, so it announces the read itself.
  e.noteBufferRead(e.activeBuffer, roUser)

  ok(())

proc addCommandToHistory*(e: Editor, command: string) =
  ## Add a command to the command history
  ## Skips empty commands and duplicates of the last entry
  if command.len == 0:
    return
  # Skip if same as last entry
  if e.state.input.commandState.history.len > 0 and
      e.state.input.commandState.history[0] == command:
    return
  # Add to beginning (most recent first)
  e.state.input.commandState.history.insert(command, 0)
  # Trim to limit
  let limit = e.config.persist.commandHistoryLimit
  if e.state.input.commandState.history.len > limit:
    e.state.input.commandState.history.setLen(limit)

proc savePersistData*(e: Editor) {.raises: [].} =
  ## Save all persist data (search history, command history, cursor positions)
  ## Called on shutdown, so what could not be saved is reported at the exit.
  var failures: SaveFailures

  if e.config.persist.search:
    # Save search history
    let r = saveSearchHistory(
      e.state.input.search.history, e.config.persist.searchHistoryLimit
    )
    if r.isErr:
      failures.add("search history", r.error)
    e.rememberLastSearch(failures)

  if e.config.persist.commandHistory:
    # Save command history
    let r = saveCommandHistory(
      e.state.input.commandState.history, e.config.persist.commandHistoryLimit
    )
    if r.isErr:
      failures.add("command history", r.error)

  let used = e.lastUsedFiles
  if e.config.persist.cursorPosition:
    e.persistedCursorPositions = e.cursorPositionsToSave
    let r = updateCursorPositions(
      e.persistedCursorPositions.changes, used, e.persistedCursorPositions.restored
    )
    if r.isErr:
      failures.add("cursor positions", r.error)

  if e.config.persist.bookmarks:
    for buf in e.buffers:
      e.rememberBookmarks(buf)
    let r =
      updateBookmarks(e.persistedBookmarks.changes, used, e.persistedBookmarks.restored)
    if r.isErr:
      failures.add("bookmarks", r.error)

  e.reportAtExit(failures)

proc trimTrailingWhitespaceIfConfigured(
    buffer: TextBuffer, keepLines: openArray[int] = []
): Result[(), string] =
  ## The lines of `keepLines` are left as they are.
  ## Raises TransactionRollbackError when a failed trim cannot be rolled back:
  ## nothing vouches for the buffer then.
  # Skip for read-only and raw buffers (trim may corrupt raw bytes).
  if buffer.readOnly or not buffer.allowsTextTransforms or
      not shouldTrimTrailingWhitespace(buffer):
    return ok(())

  # Skip trim while in a transaction; retried on the next save.
  if buffer.inTransaction:
    logDebug("editor", "Skipping trim: buffer in transaction")
    return ok(())

  # Fast check: skip transaction if nothing to trim.
  var hasTrailing = false
  for i in 0 ..< buffer.len:
    if i in keepLines:
      continue
    let line = buffer.getLine(i)
    if line.strip(leading = false, trailing = true).len != line.len:
      hasTrailing = true
      break

  if not hasTrailing:
    return ok(())

  let beginRes = buffer.beginTransaction("trim trailing whitespace")
  if beginRes.isErr:
    return err(beginRes.error)
  var trimErr = ""
  var failed = false
  try:
    for i in 0 ..< buffer.len:
      if i in keepLines:
        continue
      let line = buffer.getLine(i)
      let trimmed = line.strip(leading = false, trailing = true)
      if trimmed.len != line.len:
        let replaceResult = buffer.replaceLine(i, trimmed)
        if replaceResult.isErr:
          trimErr = replaceResult.error
          failed = true
          break
  except CatchableError, Defect:
    # Roll back so inTransaction does not leak after the exception.
    let e = getCurrentException()
    let rollbackRes = buffer.rollbackTransaction()
    if rollbackRes.isErr:
      logError(
        "editor",
        "Failed to rollback trim transaction after exception: " & rollbackRes.error &
          " (original: " & e.msg & ")",
      )

      if e of Defect:
        # Re-raise so the crash-rescue boundary sees the Defect, not a
        # benign save failure; fold in the rollback failure if present.
        e.msg = e.msg & " (rollback also failed: " & rollbackRes.error & ")"
        # NOTE: untestable (no API/hook injects Defects). Deliberate: a
        # Defect must reach the crash-rescue boundary, never err().
        raise e

      raise newException(
        TransactionRollbackError,
        e.msg & " (rollback also failed: " & rollbackRes.error & ")",
      )
    if e of Defect:
      # Buffer state is unknown after a Defect; re-raise to crash-rescue.
      logError("editor", "Trim transaction rolled back after Defect: " & e.msg)
      raise e

    # The caller says it was the trim.
    return err(e.msg)
  if failed:
    let rollbackRes = buffer.rollbackTransaction()
    if rollbackRes.isErr:
      logError("editor", "Failed to rollback trim transaction: " & rollbackRes.error)
      raise newException(
        TransactionRollbackError,
        trimErr & " (rollback also failed: " & rollbackRes.error & ")",
      )
    return err(trimErr)
  let commitRes = buffer.commitTransaction()
  if commitRes.isErr:
    return err(commitRes.error)
  ok(())

proc trimTrailingWhitespaceTracked(
    buffer: TextBuffer, keepLines: openArray[int]
): Result[tuple[didTrim: bool, changeList: ChangeListState], string] =
  ## Trim and report whether anything changed plus a pre-trim snapshot of the
  ## changelist, for exact revert on save failure. A failed rollback is an
  ## error too: the buffer is skipped either way.
  let prevChangeId = buffer.currentChangeId
  let changeListBefore = buffer.changeListState
  let trimResult =
    try:
      trimTrailingWhitespaceIfConfigured(buffer, keepLines)
    except TransactionRollbackError as exc:
      Result[(), string].err exc.msg
  if trimResult.isErr:
    return err(trimResult.error)
  ok((didTrim: buffer.currentChangeId != prevChangeId, changeList: changeListBefore))

proc revertTrimIfNeeded(
    buffer: TextBuffer, didTrim: bool, changeListBefore: ChangeListState
): Result[(), string] =
  ## Undo the trim after a failed save. No-op when nothing was trimmed.
  if not didTrim:
    return ok(())
  # Drop undo()'s redo entry so the user cannot redo the rolled-back trim.
  let trimChangeId = buffer.currentChangeId
  let undoRes = buffer.undo()
  if undoRes.isErr:
    return err(undoRes.error)
  # The newest redo entry must be the trim's inverse; surface a mismatch.
  if not buffer.discardRedoEntry(trimChangeId):
    logError(
      "editor",
      "Failed to discard the reverted trim's redo entry (changeId " & $trimChangeId &
        "); the trim may be re-appliable via redo",
    )
  # Restore the pre-trim changelist wholesale: the undo moved its newest
  # position, and the trim's own commit may have evicted the oldest at the
  # ChangeListMaxLen cap.
  buffer.restoreChangeListState(changeListBefore)
  ok(())

proc writtenLanguage(buffer: TextBuffer, writtenPath: string): SourceLanguage =
  ## The language write hooks match `buffer` written to `writtenPath` by: the
  ## written file's, since after `:w <other-ext>` `buffer.language` still names
  ## the old one.
  if buffer.allowsTextTransforms:
    detectLanguage(writtenPath)
  else:
    buffer.language

proc queueWriteHooks(e: Editor, buffer: TextBuffer, writtenPath: string) =
  ## Queue `BufWritePost` hooks for `buffer` written to `writtenPath`.
  let names = buffer.hookNames(writtenPath)
  e.queueHooks(
    heBufWritePost, names.path, writtenLanguage(buffer, writtenPath), names.shown
  )

func withWarnings(error: string, warnings: seq[string]): string =
  ## `error` with the warnings of the write below it: the failed write is all
  ## the user hears of them.
  result = error
  for warning in warnings:
    result.add "\n" & warning

type LentTrim = object
  ## A trim only a name not yet taken asks for: undone if the write fails, one
  ## undo entry with the hooks' edits if it succeeds.
  since: UndoJoinPoint ## Where the write's own edits begin.
  didTrim: bool
  changeList: ChangeListState ## As it was before the trim.

proc settleBeforeWrite(
    e: Editor, buffer: TextBuffer, savePath: string, lendTrim: bool
): tuple[pre: WritePreResult, lent: LentTrim] =
  ## Run the `BufWritePre` hooks and the EditorConfig trim for `buffer` about
  ## to be written to `savePath`, joined as one undo entry: Vim takes back what
  ## one write's autocommands did with one `u`. It stays if the write fails, as
  ## in Vim, but for a trim lent with `lendTrim`, left unjoined for the caller to
  ## settle. Each step that fails takes back only its own change. A failed
  ## rollback leaves the history as it is: it is not to be built on.
  result.lent.since = buffer.undoJoinPoint()
  # The write is one change on the changelist.
  buffer.withChangeListBlock:
    result.pre = e.runWritePreHooks(buffer, savePath, writtenLanguage(buffer, savePath))
    if result.pre.refusal.len == 0:
      let changeId = buffer.currentChangeId
      result.lent.changeList = buffer.changeListState
      try:
        let trimmed = trimTrailingWhitespaceIfConfigured(buffer)
        if trimmed.isErr:
          result.pre.refusal = "Failed to trim trailing whitespace: " & trimmed.error
        elif lendTrim:
          result.lent.didTrim = buffer.currentChangeId != changeId
      except TransactionRollbackError as exc:
        result.pre.refusal = "Failed to trim trailing whitespace: " & exc.msg
        result.pre.rollbackFailed = true
  if not result.pre.rollbackFailed and not result.lent.didTrim:
    buffer.joinUndoSince(result.lent.since)
  if result.pre.refusal.len > 0:
    logError("editor", "Save refused for " & savePath & ": " & result.pre.refusal)

proc settleBeforeWrite(
    e: Editor, buffer: TextBuffer, savePath: string
): WritePreResult =
  ## The same for a write to the buffer's own file, whose trim stays.
  e.settleBeforeWrite(buffer, savePath, lendTrim = false).pre

proc takeBack(buffer: TextBuffer, lent: LentTrim) =
  ## Undo a lent trim after its write failed; the hooks' edits stay.
  if not lent.didTrim:
    return
  let reverted = buffer.revertTrimIfNeeded(lent.didTrim, lent.changeList)
  if reverted.isErr:
    logError("editor", "Failed to revert trim after a failed write: " & reverted.error)
  buffer.joinUndoSince(lent.since)

proc noteBufferSaved*(
    e: Editor, buffer: TextBuffer, savedPath: string, automatic = false
): seq[string] =
  ## Queue `BufWritePost` hooks, refresh git gutter, notify LSP and settle
  ## restored copies after `buffer` was written to `savedPath`.
  ## `automatic` (timer write) fires hooks only when `onAutoSave` is set.
  ## Returns warnings to show below the save's own message.
  if not automatic or e.config.hooks.onAutoSave:
    e.queueWriteHooks(buffer, savedPath)
  e.noteSavedForRecovery(buffer)
  for warning in e.writeUndoFileFor(buffer):
    result.add (buffer.bufferName.get(savedPath) & ": " & warning).forDisplay
  if e.showGitDiff:
    e.state.git.requestGitRefresh(buffer)
  if e.lsp.enabled:
    e.lsp.onBufferSave(buffer)

type
  SaveChoice* = enum
    ## Who picked the buffer to write.
    chosenByUser ## Explicit `:w`.
    chosenByEditor ## `:wa` or auto save.

  WriteDecision* = object
    ## Session gate result. `premise` is meaningful when `refusal == writeAllowed`.
    refusal*: WriteRefusal
    premise*: WritePremise

  WriteKind* = enum
    ## What a `:w` does to the buffer.
    wkOwnFile ## Writes the buffer's own file and marks it saved.
    wkTakesName ## Takes the name of the file written, then is saved as wkOwnFile.
    wkCopy ## Writes a copy; the buffer keeps its name and unsaved state.

  WriteOutcome* = object
    kind*: WriteKind
    path*: string ## The file written.
    warnings*: seq[string]
      ## What the write went past: `BufWritePre` failures and, for a name taken,
      ## `.editorconfig` issues; or an undo history not saved.

proc writeDecisionInSession*(
    e: Editor,
    buffer: TextBuffer,
    savePath: string,
    force = false,
    choice = chosenByUser,
): WriteDecision =
  ## Session-aware write gate. `:wa`/auto save refuse a file two edited buffers
  ## hold; `:w` writes this buffer. Writing another file refuses any buffer
  ## holding it even with `!`, as Vim's E139 does; `!` overrides the rest.
  ## Own vs other is the file, not the spelling.
  if buffer.isNil:
    return WriteDecision(refusal: writeAllowed, premise: wpForce)

  let isOther = not buffer.bufferHoldsFile(savePath)
  if isOther and bufferHoldingPath(e.buffers, savePath, excluding = buffer).isSome:
    return WriteDecision(refusal: writeRefusedHeldByAnotherBuffer, premise: wpForce)

  if force:
    return WriteDecision(refusal: writeAllowed, premise: wpForce)

  let gate = writeGate(buffer, savePath, force)
  let premise = writePremise(gate.expectAbsent, force)
  if gate.refusal != writeAllowed:
    return WriteDecision(refusal: gate.refusal, premise: premise)

  if choice == chosenByEditor and not isOther and
      editedBufferHoldingPath(e.buffers, savePath, excluding = buffer).isSome:
    return WriteDecision(refusal: writeRefusedHeldByAnotherBuffer, premise: premise)

  WriteDecision(refusal: writeAllowed, premise: premise)

proc writeRefusalInSession*(
    e: Editor,
    buffer: TextBuffer,
    savePath: string,
    force = false,
    choice = chosenByUser,
): WriteRefusal =
  ## `writeDecisionInSession` without the premise; for callers that only refuse.
  e.writeDecisionInSession(buffer, savePath, force, choice).refusal

proc isListing*(e: Editor, buffer: TextBuffer): bool =
  ## Text no file stands behind, like Vim's 'buftype' nofile or terminal: a
  ## listing, a viewer's unregistered view, command output or a terminal.
  buffer.isUtilityBuffer or e.bufferById(buffer.id).isNone or
    buffer.id == e.state.commandOutputBufferId or e.isTerminalBuffer(buffer.id)

proc writeKindFor(
    buffer: TextBuffer, savePath: string, saveAs, listing: bool
): WriteKind =
  ## As Vim's `:w {file}`: only `:saveas` or a buffer without a name takes the
  ## name; anything else gets a copy.
  if listing:
    wkCopy
  elif buffer.bufferHoldsFile(savePath):
    wkOwnFile
  elif saveAs or buffer.fullPath.isNone:
    wkTakesName
  else:
    wkCopy

type FileSettings = object
  ## What `.editorconfig` sets on a buffer, and what was said of it.
  editorConfig: Option[BufferEditorConfig]
  shape: FileShape
  issues: seq[SettingIssue]
  notices: seq[BufferNotice]

proc fileSettings(buffer: TextBuffer): FileSettings =
  FileSettings(
    editorConfig: buffer.editorConfig,
    shape: buffer.fileShape,
    issues: buffer.settingIssues,
    notices: buffer.pendingNotices,
  )

proc restore(buffer: TextBuffer, settings: FileSettings) =
  buffer.editorConfig = settings.editorConfig
  buffer.adoptFileShape(settings.shape)
  buffer.settingIssues = settings.issues
  buffer.pendingNotices = settings.notices

proc takeSettingsOf(
    e: Editor, buffer: TextBuffer, file: FullName, shown: string
): seq[string] =
  ## Give `buffer` what `.editorconfig` sets for `file` in place of what it set
  ## for the former file, returning what is wrong with it.
  buffer.settingIssues = @[]
  buffer.pendingNotices.keepItIf(it.kind != bnSetting)
  buffer.applyEditorConfigOf(e.config, some(file))
  for notice in buffer.pendingNotices:
    if notice.kind == bnSetting:
      let msg = (shown & ": " & notice.issue.toMessage).forDisplay
      logWarn("buffer", msg)
      result.add msg
  buffer.pendingNotices.keepItIf(it.kind != bnSetting)

proc named[T](written: Result[T, string], name: string): Result[T, string] =
  ## Lead the error of a write, which names no file, with `name`.
  if written.isErr:
    return err(name & ": " & written.error)
  written

proc writeUnderNewName(
    e: Editor, buffer: TextBuffer, path: string, force: bool, warnings: var seq[string]
): Result[(), string] =
  ## Write `buffer` to `path` and give it that name. The hooks, the trim and the
  ## write go by the `.editorconfig` of `path`, but the buffer is the former
  ## file's until the write succeeds: unlike in Vim, a failed one leaves its name
  ## and settings alone, and takes back a trim only `path` asks for. As in Vim a
  ## language it already has stays.
  let file = ?fullNameOf(path)
  let former = buffer.fileSettings
  let ownTrim = buffer.shouldTrimTrailingWhitespace
  var written = false
  var lent: LentTrim
  defer:
    if not written:
      buffer.restore(former)
      buffer.takeBack(lent)
  warnings.add e.takeSettingsOf(buffer, file, path)
  let settled = e.settleBeforeWrite(buffer, path, lendTrim = not ownTrim)
  lent = settled.lent
  let writePre = settled.pre
  warnings.add writePre.warnings
  if writePre.refusal.len > 0:
    return err(writePre.refusal)
  let joinSince =
    if lent.didTrim:
      some(lent.since)
    else:
      none(UndoJoinPoint)
  discard ?buffer
    .saveFile(path, checkExternalMod = not force, joinSince = joinSince)
    .named(path)
  written = true
  if buffer.language == SourceLanguage.langNone and buffer.allowsTextTransforms:
    buffer.setFileLanguage(detectLanguage(path))
  e.noteRenamed(buffer)
  ok(())

proc writeOwnFile(
    e: Editor, buffer: TextBuffer, path: string, force: bool, warnings: var seq[string]
): Result[(), string] =
  ## Write `buffer` to the file it already names.
  let writePre = e.settleBeforeWrite(buffer, path)
  warnings.add writePre.warnings
  if writePre.refusal.len > 0:
    return err(writePre.refusal)
  buffer.saveFile(path, checkExternalMod = not force).named(buffer.bufferName.get(path))

proc saveFile*(
    e: Editor,
    buffer: TextBuffer,
    path: Option[string] = none(string),
    force: bool = false,
    saveAs: bool = false,
): Result[WriteOutcome, string] =
  ## Write `buffer` to its file, or to `path` (`:w <name>`, `:saveas` with
  ## `saveAs`); see `WriteKind` for what the write does to the buffer.
  ## Without `force`, refuse when the target was modified externally or
  ## already exists. Another buffer holding the target refuses even with
  ## `force`. A listing only writes copies: its `fullPath` is the directory it
  ## lists.
  let listing = e.isListing(buffer)
  if listing and (path.isNone or saveAs):
    logError("editor", "Save refused: the buffer is a listing")
    return err("Cannot write a listing")

  # `:w ~/f` keeps the tilde, so expand it like the open commands do.
  let requested =
    if path.isSome:
      expandTilde(path.get)
    elif buffer.fullPath.isSome:
      $buffer.fullPath.get
    else:
      logError("editor", "Save failed: No file path specified")
      return err("No file path specified")
  if dirExists(requested):
    # Vim's E17/E502, with or without `!`; a listing's own path is one too.
    return err("\"" & requested & "\" is a directory")
  let kind = writeKindFor(buffer, requested, saveAs, listing)
  # Another spelling of the buffer's own file keeps the buffer's name, as Vim.
  let savePath =
    if kind == wkOwnFile:
      $buffer.fullPath.get
    else:
      requested

  # Check before trimming, and again just before writing.
  let refusal = e.writeRefusalInSession(buffer, savePath, force)
  if refusal != writeAllowed:
    logError("editor", "Save refused for " & savePath & ": " & refusal.message)
    return err(refusal.message)

  # A forced-Insert session only ever belongs to the active buffer, so saving
  # any other buffer has no boundary of its own to commit and must not disturb
  # the active buffer's undo grouping.
  let savingActiveBuffer = buffer == e.activeBuffer()
  if savingActiveBuffer:
    let insertBoundaryResult = e.commitForcedInsertBoundary()
    if insertBoundaryResult.isErr:
      return err(insertBoundaryResult.error)
  defer:
    if savingActiveBuffer:
      e.enforceModePolicy()

  if kind == wkCopy:
    # The buffer is not saved, so leave its text and its file's state alone.
    let copyResult =
      buffer.writeCopy(savePath, checkExternalMod = not force).named(savePath)
    if copyResult.isErr:
      logError("editor", "Failed to write copy: " & copyResult.error)
      return err(copyResult.error)
    logInfo("editor", "Wrote a copy: " & savePath)
    # A listing fires no hooks, as `queueHooks` for a buffer skips it: it is a
    # utility buffer or has no path.
    if not listing:
      e.queueWriteHooks(buffer, savePath)
    return ok(WriteOutcome(kind: kind, path: savePath))

  logDebug("editor", "Saving file: " & savePath)
  var warnings: seq[string]
  let saveResult =
    if kind == wkTakesName:
      e.writeUnderNewName(buffer, savePath, force, warnings)
    else:
      e.writeOwnFile(buffer, savePath, force, warnings)
  if saveResult.isErr:
    logError("editor", "Failed to save file " & savePath & ": " & saveResult.error)
    return err(saveResult.error.withWarnings(warnings))

  logInfo("editor", "Successfully saved file: " & savePath)
  warnings.add e.noteBufferSaved(buffer, savePath)

  ok(WriteOutcome(kind: kind, path: savePath, warnings: warnings))

proc prepareQuickRun*(
    e: Editor, buffer: TextBuffer
): Result[QuickRunPrepareResult, string] =
  ## Prepare QuickRun for `buffer`. Staging saves the buffer's file as `:w`
  ## does, write hooks and trim included.
  quick_run_utils.prepareQuickRun(
    buffer,
    e.config,
    proc(): Result[seq[string], string] =
      let written = e.saveFile(buffer)
      if written.isErr:
        return err(written.error)
      ok(written.get.warnings),
  )

proc showWarnings*(e: Editor, saved: SaveAllBuffersResult) =
  ## Report a batch's warnings below what the status line says of it.
  e.notifyAll(saved.warnings & saved.undoWarnings, nlWarning, belowStatus = true)

proc batchFileKey(full: FullName): string =
  ## Batch key for the file `full`: entity when resolvable, else full name.
  let id = fileEntityId($full)
  if id.isSome:
    "entity:" & $id.get.dev & ":" & $id.get.ino
  else:
    "path:" & $full

proc buffersToSave*(e: Editor, force: bool): BatchSaveSelection =
  ## One write per file for `:wa`/auto save, first-seen in `e.buffers`.
  ## Losers go in `unwritten` even if the winner was refused (`skippedExternal`
  ## names the winner). First-seen is shared with auto save, which has no focus.
  var seen: seq[string]
  for buffer in e.buffers:
    if buffer.isUtilityBuffer or not buffer.isModified or buffer.fullPath.isNone:
      continue

    let path = $buffer.fullPath.get
    let key = batchFileKey(buffer.fullPath.get)
    if key in seen:
      # Already decided; report the loser so the first-seen pick is not silent.
      logDebug(
        "editor",
        "Batch save leaves unwritten " & path & ": another buffer holds the file",
      )
      result.unwritten.add (buffer: buffer, path: path)
      continue
    seen.add key

    let refusal = e.writeRefusalInSession(buffer, path, force, chosenByEditor)
    if refusal != writeAllowed:
      logDebug("editor", "Batch save skipped " & path & ": " & refusal.message)
      result.skippedExternal.add (path: path, buffer: buffer, reason: refusal)
      continue

    result.targets.add (buffer: buffer, path: path)

proc saveAllBuffers*(e: Editor, force: bool = false): SaveAllBuffersResult =
  ## Save every modified file-backed buffer (`:wa`). Each path is written once.
  ## As Vim's E141, one without a file name is a failure, `force` or not.
  let insertBoundaryResult = e.commitForcedInsertBoundary()
  if insertBoundaryResult.isErr:
    result.failures.add((path: "", error: insertBoundaryResult.error))
    return
  defer:
    e.enforceModePolicy()

  let selected = e.buffersToSave(force)
  result.skippedExternal = selected.skippedExternal
  result.unwritten = selected.unwritten

  for i, target in selected.targets:
    let (buffer, savePath) = target
    let writePre = e.settleBeforeWrite(buffer, savePath)
    result.warnings.add writePre.warnings
    let name = buffer.bufferName.get(savePath)
    if writePre.refusal.len > 0:
      result.failures.add((path: name, error: writePre.refusal))
      if writePre.interrupted:
        # As Vim's `:wa`: an interrupt ends the batch. The files it leaves are
        # still unsaved, so they are counted with it.
        for rest in selected.targets[i + 1 .. ^1]:
          let restName = rest.buffer.bufferName.get(rest.path)
          result.failures.add((path: restName, error: "Interrupted; not written"))
        break
      continue

    let saveResult = buffer.saveFile(savePath, checkExternalMod = not force)
    if saveResult.isErr:
      logError("editor", "Save all failed for " & savePath & ": " & saveResult.error)
      result.failures.add((path: name, error: saveResult.error))
      continue

    result.savedCount += 1
    result.savedPaths.add(name)
    logInfo("editor", "Saved file: " & savePath)

    result.undoWarnings.add e.noteBufferSaved(buffer, savePath)

  for buffer in e.buffers:
    if buffer.isModified and buffer.fullPath.isNone and not buffer.isUtilityBuffer and
        not e.isTerminalBuffer(buffer.id):
      let error = "No file name for buffer " & $buffer.id
      logError("editor", "Save all failed: " & error)
      result.failures.add((path: buffer.displayName.get("[No Name]"), error: error))
      result.unnamed.add buffer.id

proc typingLines(e: Editor, buffer: TextBuffer): seq[int] =
  ## The lines of `buffer` typing may go on in: where a cursor is, or goes back
  ## to when a viewer over the buffer closes or a search is cancelled. That is
  ## the focused window's, the one typed in last while typing waits for a
  ## window, and every window's in forced Insert.
  let
    parked = e.state.parkedTyping
    typesInFocused =
      e.forceInsertMode or e.state.resumesInsert or
      e.activeWindow.mode in {EditorMode.Insert, EditorMode.Replace}
  for win in e.allWindows:
    if not (
      e.forceInsertMode or (typesInFocused and win == e.activeWindow) or
      (parked.isSome and win == parked.get.window)
    ):
      continue
    if win.buffer == buffer:
      result.add win.cursor.line
    elif win.viewerEntry.isSome and win.viewerEntry.get.returnTab == buffer.id:
      result.add win.viewerEntry.get.originCursor.line
  if typesInFocused and e.state.isSearchOverlay and e.activeWindow.buffer == buffer:
    result.add e.state.input.search.startPos.line

proc autoSave*(e: Editor) =
  ## Automatically save modified buffers if auto save is enabled and interval has passed
  ## This should be called periodically (e.g., from render loop)
  ##
  ## Conditions for auto save:
  ## - autoSave.enable is true in config
  ## - Buffer has been modified (isModified)
  ## - Buffer has a file path
  ## - Enough time has passed since last auto save (interval in minutes)

  if not e.config.autoSave.enable:
    return

  let now = getMonoTime()
  let elapsed = now - e.state.timing.lastAutoSave

  # Convert interval from minutes to Duration
  let intervalMinutes = e.config.autoSave.interval
  let threshold = initDuration(minutes = intervalMinutes)

  # A buffer held back by a preview is due as soon as the preview ends, not a
  # whole interval later.
  let previewEnded =
    e.state.timing.autoSaveAfterPreview and not e.state.ui.substitutePreview.isActive
  if elapsed < threshold and not previewEnded:
    return

  let insertBoundaryResult = e.commitForcedInsertBoundary()
  if insertBoundaryResult.isErr:
    logError(
      "editor", "Auto save insert boundary failed: " & insertBoundaryResult.error
    )
    return
  defer:
    e.enforceModePolicy()

  # All buffers, not just visible windows, so background tabs are covered.
  var savedCount = 0
  var savedPaths: seq[string] = @[]
  var undoWarnings: seq[string]
  var reported = false ## Whether the status line says what was saved.

  # Same set as `:wa`: one write per file.
  let selected = e.buffersToSave(force = false)
  var heldByPreview = false
  for (buffer, savePath) in selected.targets:
    # Writing a live `:s` preview would save a replacement nobody confirmed and
    # mark it saved, and even with nothing swapped in the trim would edit the
    # text the preview restores to; it is retried once the preview ends.
    if e.previewIsOn(buffer):
      logDebug("editor", "Auto save deferred for " & savePath & ": :s preview is open")
      heldByPreview = true
      continue
    # Reverted on save failure, unlike `:w`'s: an autosave failure is only
    # logged, so a kept trim would be an edit nobody saw.
    # Text being typed keeps its trailing space.
    let
      keepLines = e.typingLines(buffer)
      versionBefore = buffer.contentVersion
      textBefore = buffer.textId
    let didTrimRes = trimTrailingWhitespaceTracked(buffer, keepLines)
    if didTrimRes.isErr:
      logError(
        "editor", "Auto save trim failed for " & savePath & ": " & didTrimRes.error
      )
      if buffer.textId == textBefore:
        # Rolled back to the same text, under a new version.
        e.state.keepTypingOver(buffer, versionBefore)
      continue
    let (didTrim, changeListBefore) = didTrimRes.get
    defer:
      if didTrim:
        e.state.keepTypingOver(buffer, versionBefore)

    let saveResult = buffer.saveFile(savePath, checkExternalMod = true)
    if saveResult.isErr:
      let revertRes = revertTrimIfNeeded(buffer, didTrim, changeListBefore)
      if revertRes.isErr:
        logError(
          "editor",
          "Failed to revert trim after auto save failure for " & savePath & ": " &
            revertRes.error,
        )
        logError(
          "editor",
          "Auto save failed for " & savePath & ": " & saveResult.error &
            " (failed to revert trim: " & revertRes.error & ")",
        )
      else:
        logError("editor", "Auto save failed for " & savePath & ": " & saveResult.error)
      continue

    if didTrim:
      for win in e.allWindows:
        if win.buffer == buffer and win.cursor.line notin keepLines:
          # The cursor may have been on the space trimmed.
          e.checkWindowCursor(win)

    savedCount += 1
    savedPaths.add(buffer.bufferName.get(savePath))

    undoWarnings.add e.noteBufferSaved(buffer, savePath, automatic = true)

  e.state.timing.lastAutoSave = now
  e.state.timing.autoSaveAfterPreview = heldByPreview

  # Show notification if any files were saved
  if savedCount > 0:
    # Log notification
    if e.config.notification.logNotifications and e.config.notification.autoSaveLogNotify:
      if savedCount == 1:
        logInfo("editor", "Auto saved: " & savedPaths[0])
      else:
        logInfo("editor", "Auto saved " & $savedCount & " files")

    # Screen notification (status message)
    if e.config.notification.screenNotifications and
        e.config.notification.autoSaveScreenNotify:
      reported = true
      if savedCount == 1:
        e.state.statusMessage = "Auto saved: " & savedPaths[0]
      else:
        e.state.statusMessage = "Auto saved " & $savedCount & " files"

  # Skips outrank saves. One latch per buffer; skipped and unwritten share a
  # report so they do not overwrite each other on the status line.
  var skipNotes: seq[string] = @[]
  for (skippedPath, skippedBuffer, reason) in selected.skippedExternal:
    if skippedBuffer.isNil or skippedBuffer.autoSaveSkipWarned:
      continue
    skippedBuffer.autoSaveSkipWarned = true
    let msg =
      "Auto save skipped " & skippedBuffer.bufferName.get(skippedPath) & ": " &
      reason.message
    logWarn("editor", msg)
    skipNotes.add msg
  for (unwrittenBuffer, unwrittenPath) in selected.unwritten:
    if unwrittenBuffer.isNil or unwrittenBuffer.autoSaveSkipWarned:
      continue
    unwrittenBuffer.autoSaveSkipWarned = true
    let msg =
      "Auto save skipped " & unwrittenBuffer.bufferName.get(unwrittenPath) &
      ": another buffer holds the file with unsaved edits"
    logWarn("editor", msg)
    skipNotes.add msg
  if skipNotes.len > 0:
    e.notifyAll(skipNotes, nlError)
  # Below a message this auto save put there, not one left from before.
  e.notifyAll(undoWarnings, nlWarning, belowStatus = reported or skipNotes.len > 0)

proc updateInputTime*(e: Editor) =
  ## Update the last input time (called when user provides input)
  e.state.timing.lastInputTime = getMonoTime()

proc autoBackup*(e: Editor) =
  ## Automatically backup modified buffers if auto backup is enabled
  ## This should be called periodically (e.g., from render loop)
  ##
  ## Conditions for auto backup:
  ## - autoBackup.enable is true in config
  ## - User has been idle for idleTime seconds
  ## - Enough time has passed since last backup (interval in minutes)

  if not e.config.autoBackup.enable:
    return

  let now = getMonoTime()

  # Check idle time (user must be idle for idleTime seconds)
  let idleElapsed = now - e.state.timing.lastInputTime
  let idleThreshold = initDuration(seconds = e.config.autoBackup.idleTime)

  if idleElapsed < idleThreshold:
    return

  # Check backup interval (must have passed interval minutes since last backup)
  let backupElapsed = now - e.state.timing.lastAutoBackup
  let backupThreshold = initDuration(minutes = e.config.autoBackup.interval)

  if backupElapsed < backupThreshold:
    return

  # Iterate `e.buffers`, not windows: windows only expose foreground tabs,
  # so background-tab buffers would silently miss auto backup.
  var backupCount = 0
  var backupPaths: seq[string] = @[]
  var backupFailures: seq[tuple[name, error: string]] = @[]

  for buffer in e.buffers:
    # Only backup modified buffers with a file path, never a live `:s` preview
    if buffer.isModified and buffer.fullPath.isSome and not e.holdsPreviewText(buffer):
      # On the frame loop, where an fsync for each could hold up the keys.
      let backupResult = backupBuffer(
        buffer.fullPath, buffer.getFileContent(), e.config.autoBackup, sync = false
      )

      if backupResult.isOk:
        backupCount += 1
        backupPaths.add(backupResult.get)
      else:
        if backupResult.error notin
            [NoChangesSinceLastBackupError, DirExcludedFromBackupError]:
          backupFailures.add((buffer.bufferName.get, backupResult.error))

  # Always update last backup time to prevent repeated checks every frame
  e.state.timing.lastAutoBackup = now

  # Report failures: backup is the user's safety net, a silent miss means
  # work is only one crash away from being lost.
  for failure in backupFailures:
    logError "editor", "Auto backup failed for " & failure.name & ": " & failure.error
  if backupFailures.len > 0 and e.config.notification.screenNotifications and
      e.config.notification.autoBackupScreenNotify:
    let
      first = backupFailures[0]
      more =
        if backupFailures.len > 1:
          " and " & $(backupFailures.len - 1) & " more"
        else:
          ""
    e.state.statusMessage = (
      "Auto backup failed for " & first.name.extractFilename & more & ": " & first.error
    ).forDisplay

  # Show notification if any files were backed up
  if backupCount > 0:
    # Log notification
    if e.config.notification.logNotifications and
        e.config.notification.autoBackupLogNotify:
      if backupCount == 1:
        logInfo("editor", "Auto backup: " & backupPaths[0])
      else:
        logInfo("editor", "Auto backup: " & $backupCount & " files")

    # Screen notification (status message), which would hide a failure
    if backupFailures.len == 0 and e.config.notification.screenNotifications and
        e.config.notification.autoBackupScreenNotify:
      if backupCount == 1:
        e.state.statusMessage = "Auto backup created"
      else:
        e.state.statusMessage = "Auto backup: " & $backupCount & " files"
