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

## Per-file state restored when a file opens and saved when the editor exits.

import std/[algorithm, options, sequtils, strutils, tables]

import pkg/results

import
  types/editor_types,
  path_key,
  persist,
  private_file,
  unicode_utils,
  backup,
  logger,
  editor_notify,
  editor_window_tab,
  syntax/tokenizer,
  search_utils

proc reportUnreadable[T](
    e: Editor, records: var PersistedRecords[T], what, error: string
) =
  ## Tell the user once that `what` will not be saved, since saving never
  ## replaces a file it cannot read.
  if records.unreadableReported:
    return
  records.unreadableReported = true
  let message = "Cannot read " & what & ", not saved until fixed or removed: " & error
  logError("persist", message)
  e.notify(message, nlError)

proc savedCursorPosition*(e: Editor, key: FullName): Option[CursorPositionEntry] =
  ## The cursor position recorded for the file at `key`.
  let saved = e.persistedCursorPositions.lookupCursorPosition(key)
  if saved.isErr:
    e.reportUnreadable(
      e.persistedCursorPositions, "cursor positions (cursor_positions.json)",
      saved.error,
    )
    return none(CursorPositionEntry)
  saved.get

proc keepsCursorPosition*(language: SourceLanguage): bool =
  ## Temporary git files are not reopened to continue work.
  language notin {SourceLanguage.langGitRebaseTodo, SourceLanguage.langCommitEditMsg}

proc cursorEntry(e: Editor, buffer: TextBuffer): Option[CursorPositionEntry] =
  ## Where the cursor stands in `buffer`, if persist.cursorPosition is enabled
  ## and a window has shown it.
  if not e.config.persist.cursorPosition or buffer.fullPath.isNone or
      not buffer.language.keepsCursorPosition:
    return
  let position = e.lastCursorIn(buffer)
  if position.isSome:
    return
      some(CursorPositionEntry(line: position.get.line, column: position.get.column))

proc recordCursorPosition(
    e: Editor, records: var PersistedRecords[CursorPositionEntry], buffer: TextBuffer
) =
  let entry = e.cursorEntry(buffer)
  if entry.isSome:
    records.record(buffer.fullPath.get, entry.get)

proc saveBufferCursorPosition*(e: Editor, buffer: TextBuffer) =
  ## Record where the cursor stands in `buffer` for the next save.
  e.recordCursorPosition(e.persistedCursorPositions, buffer)

proc cursorPositionsToSave*(e: Editor): PersistedRecords[CursorPositionEntry] =
  ## The cursor positions a save now would merge: those recorded so far, with
  ## where the cursor stands in each buffer.
  result = e.persistedCursorPositions
  for buffer in e.buffers:
    e.recordCursorPosition(result, buffer)

proc restoreCursorPosition*(e: Editor, buffer: TextBuffer) =
  ## Leave the position recorded for a freshly read `buffer` to the first window
  ## that shows it.
  if not e.config.persist.cursorPosition or buffer.fullPath.isNone or
      not buffer.language.keepsCursorPosition:
    return
  let key = buffer.fullPath.get
  let saved = e.savedCursorPosition(key)
  var position = BufferPosition(line: 0, column: 0)
  if saved.isSome:
    position =
      BufferPosition(line: saved.get.line, column: saved.get.column).keptInside(buffer)
    e.state.tabLines.add(
      TabLine(
        bufferId: buffer.id, line: position.line, column: position.column, saved: true
      )
    )
  e.persistedCursorPositions.markRestored(
    key, CursorPositionEntry(line: position.line, column: position.column)
  )

proc restoreBookmarks*(e: Editor, buffer: TextBuffer) =
  ## Give a freshly read `buffer` the bookmarks recorded for its file, minus
  ## lines past its end.
  if not e.config.persist.bookmarks or buffer.fullPath.isNone:
    return
  let key = buffer.fullPath.get
  let saved = e.persistedBookmarks.lookupBookmarks(key)
  if saved.isErr:
    e.reportUnreadable(e.persistedBookmarks, "bookmarks (bookmarks.json)", saved.error)
  elif saved.get.isSome:
    buffer.bookmarks = saved.get.get.filterIt(it < buffer.len)
  e.persistedBookmarks.markRestored(key, buffer.bookmarks)

proc rememberBookmarks*(e: Editor, buffer: TextBuffer) =
  ## Record `buffer`'s bookmarks for the next save if they differ from what its
  ## file was opened with, so an untouched file never overwrites another
  ## session's newer entry. An empty list removes the entry.
  if not e.config.persist.bookmarks or buffer.fullPath.isNone:
    return
  e.persistedBookmarks.record(buffer.fullPath.get, buffer.bookmarks)

proc noteRenamed*(e: Editor, buffer: TextBuffer) =
  ## `buffer` took a new name. Its records are changes for that file whatever
  ## they are, since the file now holds its text.
  if buffer.fullPath.isNone:
    return
  let key = buffer.fullPath.get
  let entry = e.cursorEntry(buffer)
  if entry.isSome:
    e.persistedCursorPositions.recordChanged(key, entry.get)
  if e.config.persist.bookmarks:
    e.persistedBookmarks.recordChanged(key, buffer.bookmarks)

proc lastUsedFiles*(e: Editor): seq[FullName] =
  ## Full names of the files windows started showing this session, the most
  ## recent first: each buffer under the name it has now, and a deleted one
  ## under the name it had.
  var stamps = e.bufferUse.closed
  for buffer in e.buffers:
    let used = e.bufferUse.shown.getOrDefault(buffer.id)
    if used > 0 and buffer.fullPath.isSome:
      let key = buffer.fullPath.get
      stamps[key] = max(stamps.getOrDefault(key), used)
  var order: seq[(int, FullName)]
  for key, used in stamps:
    order.add (used, key)
  order.sort(Descending)
  order.mapIt(it[1])

proc oldfiles*(e: Editor): Result[seq[FullName], string] =
  ## The files the cursor positions file would hold if the editor saved now,
  ## the last used first: this session's ahead of the file's. An error when
  ## the file cannot be read, as a save would then write nothing.
  let records = ?mergedCursorPositions(
    e.cursorPositionsToSave.changes, e.lastUsedFiles,
    e.persistedCursorPositions.restored,
  )
  ok(toSeq(records.keys))

proc migratePersistedRecords*(e: Editor) =
  ## Give record files and backup directories an older moe wrote full names,
  ## once per start, so no lookup has to. A failure only costs each lookup the
  ## resolving.
  let r =
    migrateRecordFiles(e.config.persist.cursorPosition, e.config.persist.bookmarks)
  if r.isErr:
    logError("persist", r.error)
  closeDefaultBackupDir()
  let b = migrateBackupInfo(getBaseBackupDir(e.config.autoBackup))
  if b.isErr:
    logError("backup", b.error)

proc restoreLastSearch*(e: Editor) =
  ## Bring back the last search the previous session left, as Vim's viminfo
  ## brings `@/` back, so `n`, an empty `/` and an empty :s pattern replay it.
  ## Only the application calls this: tests must not read the user's state.
  if not e.config.persist.search:
    return
  let saved = loadLastSearch()
  if saved.isSome:
    # As Vim's viminfo, a new session searches forward.
    e.state.input.search.last = SearchSpec(
      pattern: saved.get.pattern, noSmartcase: saved.get.noSmartcase, direction: Forward
    )
    # A restored pattern waits for the next search command: the first screen
    # stays clean, as after :noh, and `n`, an empty `/` and a :s show it again.
    e.state.hideSearchMatches()

type SaveFailures* = OrderedTable[PrivateFileFailure, seq[string]]
  ## What could not be saved, by cause.

proc add*(failures: var SaveFailures, what: string, error: PrivateFileFailure) =
  ## Log the failure, and keep it for the exit unless the file may be read-only
  ## on purpose.
  logError("persist", "Failed to save " & what & ": " & $error)
  if error.issue != pfiReadOnly:
    failures.mgetOrPut(error, @[]).add what

proc reportAtExit*(e: Editor, failures: SaveFailures) =
  ## Add one line per cause to the exit reports.
  for cause, whats in failures:
    let report = ("Not saved: " & whats.join(", ") & " (" & $cause & ")").forDisplay
    if report notin e.state.exitReports:
      e.state.exitReports.add report

proc rememberLastSearch*(e: Editor, failures: var SaveFailures) =
  ## Keep this session's last search for the next one. Saving goes by
  ## 'persist.search', which the caller has checked.
  let last = e.state.input.search.last
  if last.pattern.len == 0:
    return
  let r =
    saveLastSearch(LastSearch(pattern: last.pattern, noSmartcase: last.noSmartcase))
  if r.isErr:
    failures.add("last search", r.error)
