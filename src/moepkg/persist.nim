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

## Persistence utilities for moe editor
##
## Handles saving and loading of:
## - Command history (ex-mode commands)
## - Cursor positions (per file)
## - Bookmarks (per file)

import
  std/[
    algorithm, os, appdirs, paths, sequtils, sets, strformat, strutils, tables, json,
    options,
  ]

import pkg/results

import logger, path_key
import buffer/atomic_write
import types/persist_types
export persist_types

# Default limits (can be overridden by config)
const
  DefaultCommandHistoryLimit* = 1000
  DefaultSearchHistoryLimit* = 1000

# Command History

proc getCommandHistoryPath*(): Result[Path, string] =
  ## Get the path to the command history file
  ## Returns: ~/$XDG_CACHE_HOME/moe/command_history
  let cacheDir = appdirs.getCacheDir()
  if len(cacheDir.string) == 0:
    return Result[Path, string].err "Failed to get cache directory"

  var p = cacheDir
  p.add Path("moe")
  p.add Path("command_history")

  return Result[Path, string].ok p

proc loadCommandHistory*(limit: int = DefaultCommandHistoryLimit): seq[string] =
  ## Load command history from disk
  ## Returns: sequence of commands (most recent first)
  ## Returns empty sequence if file doesn't exist or on error
  let historyPath = getCommandHistoryPath()
  if historyPath.isErr:
    logError("persist", historyPath.error)
    return @[]

  let historyPathStr = historyPath.get.string

  if not fileExists(historyPathStr):
    logDebug("persist", fmt"command history file not found: {historyPathStr}")
    return @[]

  try:
    let content = readFile(historyPathStr)
    for line in content.splitLines():
      let trimmed = line.strip()
      if trimmed.len > 0:
        result.add trimmed
        if result.len >= limit:
          break
  except CatchableError as e:
    logError("persist", fmt"Failed to load command history: {e.msg}")
    return @[]

proc saveCommandHistory*(
    history: seq[string], limit: int = DefaultCommandHistoryLimit
): Result[void, string] =
  ## Save command history to disk
  ## Saves up to `limit` entries (most recent first)

  let historyPath = getCommandHistoryPath()
  if historyPath.isErr:
    return err(historyPath.error)

  let
    pathSplited = historyPath.get.splitPath
    pathHeadStr = pathSplited.head.string

  if not dirExists(pathHeadStr):
    try:
      createDir(pathHeadStr)
    except CatchableError as e:
      return err(fmt"Failed to create dir: {e.msg}: {pathHeadStr}")

  let historyPathStr = historyPath.get.string

  try:
    # Take only the most recent entries
    let entriesToSave =
      if history.len > limit:
        history[0 ..< limit]
      else:
        history

    var content = ""
    for i, entry in entriesToSave:
      # A line break would make it two entries when read
      if entry.len == 0 or entry.contains({'\r', '\n'}):
        continue
      content.add entry
      if i < entriesToSave.high:
        content.add("\n")

    writeFile(historyPathStr, content)
    return ok()
  except CatchableError as e:
    return err(fmt"Failed to save command history: {e.msg}")

# Per-file records
#
# Several sessions share one file, so a save merges the entries this session
# changed into what the file holds now instead of writing a table read at
# startup. Keys are full names.

const
  MaxRecordedFiles* = 100
    ## Files a per-file record file keeps, as Vim's viminfo default `'100`.
  FullNamesKey = "fullNames"
    ## Set in a file whose keys are all full names. An older moe skips it and
    ## drops it on its next write, so its keys are made full again.

type
  RecordParser[T] = proc(node: JsonNode): Option[T] {.nimcall, raises: [].}
  RecordEmitter[T] = proc(value: T): JsonNode {.nimcall, raises: [].}

proc cacheFilePath*(name: string): Result[Path, string] =
  ## `name` in moe's cache directory.
  let cacheDir = appdirs.getCacheDir()
  if len(cacheDir.string) == 0:
    return Result[Path, string].err "Failed to get cache directory"

  var p = cacheDir
  p.add Path("moe")
  p.add Path(name)

  return Result[Path, string].ok p

proc readRecords[T](
    path: Result[Path, string], parse: RecordParser[T]
): Result[tuple[records: OrderedTable[FullName, T], stale: bool], string] {.raises: [].} =
  ## Entries in `path` in file order; empty when there is no file. A file that
  ## cannot be read or is not a JSON object is an error, never an empty table.
  ## The keys of a file without `FullNamesKey`, written by an older moe, are
  ## made full, the first record of each kept, and `stale` says so; a relative
  ## one, which has no full name, is kept as it is. Never
  ## writes: `migrateRecordFiles` does that once.
  if path.isErr:
    return err(path.error)
  let pathStr = path.get.string
  var records = initOrderedTable[FullName, T]()
  if not fileExists(pathStr):
    return ok((records, false))
  try:
    let node = parseJson(readFile(pathStr))
    if node.kind != JObject:
      return err(fmt"{pathStr}: not a JSON object")
    let marked = node{FullNamesKey} == %true
    for key, value in node.pairs:
      if key == FullNamesKey:
        continue
      let parsed = parse(value)
      if parsed.isNone:
        continue
      let full =
        if marked:
          storedFullName(key)
        else:
          fullName(key, "").get(storedFullName(key))
      if full notin records:
        records[full] = parsed.get
    ok((records, not marked))
  except CatchableError as e:
    err(fmt"{pathStr}: {e.msg}")

proc writeRecords[T](
    pathStr: string, records: OrderedTable[FullName, T], emit: RecordEmitter[T]
): Result[void, string] {.raises: [].} =
  ## Write `records` to `pathStr` marked, or remove it when there are none.
  if records.len == 0:
    try:
      if fileExists(pathStr):
        removeFile(pathStr)
    except CatchableError as e:
      return err(fmt"Failed to remove {pathStr}: {e.msg}")
    return ok()

  let dir = pathStr.parentDir
  try:
    createDir(dir)
  except CatchableError as e:
    return err(fmt"Failed to create dir: {e.msg}: {dir}")

  var obj = %*{FullNamesKey: true}
  for key, value in records:
    obj[$key] = emit(value)
  try:
    # `copyFileWithPermissions` in the hardlink path is declared to raise
    # `Exception`; it raises only OS and I/O errors.
    {.cast(raises: [CatchableError]).}:
      let w = writeAtomic(pathStr, $obj, wpForce)
      if w.isErr:
        return err(fmt"{pathStr}: {w.error}")
  except CatchableError as e:
    return err(fmt"{pathStr}: {e.msg}")
  ok()

proc loadRecords[T](
    path: Result[Path, string], parse: RecordParser[T]
): Result[OrderedTable[FullName, T], string] {.raises: [].} =
  ## As `readRecords`, the records alone.
  ok((?readRecords(path, parse)).records)

proc migrateRecords[T](
    path: Result[Path, string], parse: RecordParser[T], emit: RecordEmitter[T]
): Result[void, string] {.raises: [].} =
  ## Write a file of an older moe back marked, so its keys are made full once
  ## and not on every lookup. One whose entries all fail to parse is left as
  ## it is, since nothing would be gained by removing it.
  let (records, stale) = ?readRecords(path, parse)
  if not stale or records.len == 0:
    return ok()
  writeRecords(path.get.string, records, emit)

proc mergeRecords[T](
    current: OrderedTable[FullName, T],
    changes: Table[FullName, T],
    used: openArray[FullName],
    restored: Table[FullName, T],
    drop: proc(value: T): bool {.nimcall, raises: [].},
): OrderedTable[FullName, T] {.raises: [].} =
  ## This session's records merged into `current`, the entries of a record
  ## file. Like Vim's viminfo, it keeps the `MaxRecordedFiles` most recently
  ## used files: `used` (shown this session, the most recent first), then the
  ## other `changes`, then `current`'s own order. Unlike Vim, which merges by
  ## when each file was used, this session's files always go ahead of the
  ## file's entries, however long ago they were shown. A used file the session
  ## did not change keeps the file's value, else the one it was opened with
  ## (`restored`); one never restored keeps its place. A value `drop` accepts
  ## removes its entry.
  result = initOrderedTable[FullName, T]()
  var settled: HashSet[FullName]
  template put(key: FullName, value: T) =
    let v = value
    settled.incl key
    if not drop(v) and result.len < MaxRecordedFiles:
      result[key] = v

  for key in used:
    if key in settled:
      continue
    if key in changes:
      put(key, changes.getOrDefault(key))
    elif key in restored:
      put(key, current.getOrDefault(key, restored.getOrDefault(key)))
  for key, value in changes:
    if key notin settled:
      put(key, value)
  for key, value in current:
    if key notin settled:
      put(key, value)

proc updateRecords[T](
    path: Result[Path, string],
    changes: Table[FullName, T],
    used: openArray[FullName],
    restored: Table[FullName, T],
    parse: RecordParser[T],
    emit: RecordEmitter[T],
    drop: proc(value: T): bool {.nimcall, raises: [].},
): Result[void, string] {.raises: [].} =
  ## Merge this session's records into the entries in `path` as
  ## `mergeRecords` does, leaving the rest as they are. Nothing is written
  ## when the current file cannot be read or would stay the same, and nothing
  ## is read when there is no change and no used file was restored.
  if changes.len == 0 and not used.anyIt(it in restored):
    return ok()
  let (current, stale) = ?readRecords(path, parse)
  let records = mergeRecords(current, changes, used, restored, drop)
  if records == current and not stale:
    return ok()

  writeRecords(path.get.string, records, emit)

# Cursor Position Persistence

proc getCursorPositionsPath*(): Result[Path, string] =
  ## Get the path to the cursor positions file
  ## Returns: ~/$XDG_CACHE_HOME/moe/cursor_positions.json
  cacheFilePath("cursor_positions.json")

proc parseCursorPosition(node: JsonNode): Option[CursorPositionEntry] =
  if node.kind != JObject:
    return
  let line = node{"line"}
  let column = node{"column"}
  if line != nil and line.kind == JInt and line.getInt() >= 0 and column != nil and
      column.kind == JInt and column.getInt() >= 0:
    return some(CursorPositionEntry(line: line.getInt(), column: column.getInt()))

proc emitCursorPosition(pos: CursorPositionEntry): JsonNode =
  %*{"line": pos.line, "column": pos.column}

proc neverDrop(pos: CursorPositionEntry): bool =
  false

proc loadCursorPositions*(): Result[OrderedTable[FullName, CursorPositionEntry], string] =
  ## Cursor positions by full name, the most recently used file first (Vim's
  ## v:oldfiles); empty when there is no file.
  loadRecords(getCursorPositionsPath(), parseCursorPosition)

proc updateCursorPositions*(
    changes: Table[FullName, CursorPositionEntry],
    used: openArray[FullName] = [],
    restored = initTable[FullName, CursorPositionEntry](),
): Result[void, string] =
  ## Merge `changes` into the cursor positions file. `used` are the files this
  ## session showed, the most recent first, and `restored` the positions they
  ## were opened at.
  updateRecords(
    getCursorPositionsPath(),
    changes,
    used,
    restored,
    parseCursorPosition,
    emitCursorPosition,
    neverDrop,
  )

proc mergedCursorPositions*(
    changes: Table[FullName, CursorPositionEntry],
    used: openArray[FullName] = [],
    restored = initTable[FullName, CursorPositionEntry](),
): Result[OrderedTable[FullName, CursorPositionEntry], string] =
  ## What `updateCursorPositions` with the same arguments would leave in the
  ## cursor positions file, without writing it; an error when the file cannot
  ## be read, which that would not write over.
  ok(
    mergeRecords(
      ?loadRecords(getCursorPositionsPath(), parseCursorPosition),
      changes,
      used,
      restored,
      neverDrop,
    )
  )

# Bookmark Persistence

proc getBookmarksPath*(): Result[Path, string] =
  ## Get the path to the bookmarks file
  ## Returns: ~/$XDG_CACHE_HOME/moe/bookmarks.json
  cacheFilePath("bookmarks.json")

proc parseBookmarks(node: JsonNode): Option[seq[int]] =
  if node.kind != JArray:
    return
  var lines: seq[int]
  for lineNode in node:
    if lineNode.kind == JInt and lineNode.getInt() >= 0:
      lines.add lineNode.getInt()
  lines.sort()
  lines = lines.deduplicate(isSorted = true)
  if lines.len > 0:
    return some(lines)

proc emitBookmarks(lines: seq[int]): JsonNode =
  %lines

proc noBookmarks(lines: seq[int]): bool =
  lines.len == 0

proc loadBookmarks*(): Result[OrderedTable[FullName, seq[int]], string] =
  ## Bookmarked lines by full name, the most recently used file first; empty
  ## when there is no file.
  loadRecords(getBookmarksPath(), parseBookmarks)

proc updateBookmarks*(
    changes: Table[FullName, seq[int]],
    used: openArray[FullName] = [],
    restored = initTable[FullName, seq[int]](),
): Result[void, string] =
  ## Merge `changes` into the bookmarks file. An empty list removes the entry,
  ## and the file goes away with its last entry. `used` and `restored` are as
  ## for `updateCursorPositions`.
  updateRecords(
    getBookmarksPath(),
    changes,
    used,
    restored,
    parseBookmarks,
    emitBookmarks,
    noBookmarks,
  )

# Session state

proc lookup[T](
    records: PersistedRecords[T],
    key: FullName,
    path: Result[Path, string],
    parse: RecordParser[T],
): Result[Option[T], string] =
  ## This session's record for `key`, else the file's as it is now.
  if key in records.changes:
    return ok(some(records.changes[key]))
  let loaded = ?loadRecords(path, parse)
  if key in loaded:
    return ok(some(loaded[key]))
  ok(none(T))

proc lookupCursorPosition*(
    records: PersistedRecords[CursorPositionEntry], key: FullName
): Result[Option[CursorPositionEntry], string] =
  records.lookup(key, getCursorPositionsPath(), parseCursorPosition)

proc lookupBookmarks*(
    records: PersistedRecords[seq[int]], key: FullName
): Result[Option[seq[int]], string] =
  records.lookup(key, getBookmarksPath(), parseBookmarks)

proc markRestored*[T](records: var PersistedRecords[T], key: FullName, value: T) =
  ## Note that the file at `key` was opened with `value`.
  records.restored[key] = value

proc record*[T](records: var PersistedRecords[T], key: FullName, value: T) =
  ## Record `value` for the next save unless it is what `key` was opened with.
  ## A file never opened counts as opened with the default value.
  if key in records.changes or records.restored.getOrDefault(key) != value:
    records.changes[key] = value

proc recordChanged*[T](records: var PersistedRecords[T], key: FullName, value: T) =
  ## Record `value` for the next save whatever `key` was opened with.
  records.changes[key] = value

proc migrateRecordFiles*(cursorPositions, bookmarks: bool): Result[void, string] =
  ## Write the cursor position and bookmark files of an older moe back with
  ## full names, each only when it is kept. Called once at startup, so a
  ## lookup never writes.
  var errors: seq[string]
  if cursorPositions:
    let r =
      migrateRecords(getCursorPositionsPath(), parseCursorPosition, emitCursorPosition)
    if r.isErr:
      errors.add r.error
  if bookmarks:
    let r = migrateRecords(getBookmarksPath(), parseBookmarks, emitBookmarks)
    if r.isErr:
      errors.add r.error
  if errors.len > 0:
    return err(errors.join("; "))
  ok()
