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

## Backup Manager module
## Provides a UI for viewing and managing backup files

import std/[options, os, times, algorithm, sequtils, strutils]

import pkg/results

import backup, buffer/core, display_path
import buffer/atomic_write
import types/backup_manager_types

export backup_manager_types

const BackupDateFormat = "yyyy-MM-dd'T'HH:mm:sszzz"

proc newBackupManagerState*(): BackupManagerState =
  BackupManagerState()

proc parseBackupTimestamp(filename: string): Option[DateTime] =
  ## Parse a backup filename into a DateTime
  try:
    some(filename.parse(BackupDateFormat))
  except CatchableError:
    none(DateTime)

proc sortNewestFirst(entries: var seq[BackupEntry]) =
  entries.sort(
    proc(a, b: BackupEntry): int =
      if a.timestamp > b.timestamp:
        -1
      elif a.timestamp < b.timestamp:
        1
      else:
        0
  )

proc initBackupManagerEntries*(backupDir: string): seq[BackupEntry] =
  ## Create backup entries from a backup directory
  result = @[]

  if backupDir.len == 0 or not dirExists(backupDir):
    return

  let files = getBackupFilesInDir(backupDir)
  for filename in files:
    let timestamp = parseBackupTimestamp(filename)
    if timestamp.isSome:
      result.add(
        BackupEntry(
          filename: filename, timestamp: timestamp.get, fullPath: backupDir / filename
        )
      )

  result.sortNewestFirst

proc initBackupManagerEntries*(backupDirs: seq[string]): seq[BackupEntry] =
  ## The backups in all of `backupDirs`, newest first.
  for dir in backupDirs:
    result.add initBackupManagerEntries(dir)
  result.sortNewestFirst

proc backupDirsOf(baseBackupDir: string, source: Option[FullName]): seq[string] =
  if source.isSome:
    result = getBackupDirsForSource(baseBackupDir, source.get)

proc initBackupManagerState*(
    baseBackupDir: string, source: Option[FullName]
): BackupManagerState =
  ## Initialize backup manager state for a source file
  result = newBackupManagerState()
  result.source = source
  result.sourceFilePath =
    if source.isSome:
      $source.get
    else:
      ""
  result.baseBackupDir = baseBackupDir
  let dirs = backupDirsOf(baseBackupDir, source)
  result.backupDir =
    if dirs.len > 0:
      dirs[0]
    else:
      ""
  result.items = initBackupManagerEntries(dirs)

proc refresh*(state: BackupManagerState) =
  ## Read the backups there are again.
  let dirs = backupDirsOf(state.baseBackupDir, state.source)
  state.backupDir =
    if dirs.len > 0:
      dirs[0]
    else:
      ""
  state.items = initBackupManagerEntries(dirs)

proc entryAt*(state: BackupManagerState, row: int): Option[BackupEntry] =
  if row in 0 ..< state.items.len:
    some(state.items[row])
  else:
    none(BackupEntry)

proc lists*(state: BackupManagerState, path: string): bool =
  ## Whether the backup file `path` is one of those listed.
  state.items.anyIt(it.fullPath == path)

proc formatTimestamp*(dt: DateTime): string =
  ## Format a DateTime for display
  dt.format("yyyy-MM-dd HH:mm:ss")

proc formatLine*(entry: BackupEntry): string =
  ## Format a backup entry for display
  formatTimestamp(entry.timestamp)

proc deleteBackup*(state: BackupManagerState, path: string): bool =
  ## Delete the backup file `path`, one of those listed.
  ## Returns true on success
  if not state.lists(path):
    return false

  try:
    removeFile(path)
    state.refresh()
    return true
  except OSError:
    return false

proc restoreBackup*(
    state: BackupManagerState,
    path: string,
    restoredContent: var string,
    premise = wpOverwrite,
): Result[void, string] =
  ## Restore the backup file `path`, one of those listed, to its source
  ## atomically.
  if not state.lists(path):
    return err("no such backup")

  if not fileExists(path):
    return err("the backup file is gone")

  # rename() bypasses the read-only bit; check explicitly.
  if fileExists(state.sourceFilePath):
    try:
      if fpUserWrite notin getFilePermissions(state.sourceFilePath):
        return err("the file is read-only")
    except OSError as e:
      return err(e.msg)

  var content: string
  try:
    content = readFile(path)
  except CatchableError as e:
    return err("cannot read the backup: " & e.msg)

  restoredContent = content
  let written = writeAtomic(state.sourceFilePath, content, premise)
  if written.isErr:
    return err(written.error)
  ok()

proc restoreBackup*(state: BackupManagerState, path: string): bool =
  var restoredContent: string
  state.restoreBackup(path, restoredContent).isOk

proc createBackupManagerTextBuffer*(state: BackupManagerState): TextBuffer =
  ## Create a TextBuffer from backup entries for rendering via the normal view
  ## path, a row for each. It is named by the file they are of.
  result = newListingBuffer(state.items.map(formatLine).join("\n"))
  result.rowKeys =
    if state.items.len > 0:
      state.items.mapIt(it.fullPath)
    else:
      @[""] # The empty row is no backup
  if state.sourceFilePath.len > 0:
    result.displayName = some(homeReplace(state.sourceFilePath))
