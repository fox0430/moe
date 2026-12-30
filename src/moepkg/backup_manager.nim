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

import std/[options, os, times, algorithm]

import pkg/results

import backup, buffer/core, list_viewer
import buffer/atomic_write
import types/backup_manager_types

export backup_manager_types
export list_viewer

const BackupDateFormat = "yyyy-MM-dd'T'HH:mm:sszzz"

proc newBackupManagerState*(): BackupManagerState =
  BackupManagerState(
    items: @[], selectedIndex: 0, sourceFilePath: "", backupDir: "", baseBackupDir: ""
  )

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
  ## Refresh the backup entries list. The selection stays on its backup, or on
  ## its row when that is gone.
  let selected = state.getSelectedItem
  let dirs = backupDirsOf(state.baseBackupDir, state.source)
  state.backupDir =
    if dirs.len > 0:
      dirs[0]
    else:
      ""
  state.items = initBackupManagerEntries(dirs)
  state.keepSelection(
    selected,
    proc(a, b: BackupEntry): bool =
      a.fullPath == b.fullPath,
  )

proc formatTimestamp*(dt: DateTime): string =
  ## Format a DateTime for display
  dt.format("yyyy-MM-dd HH:mm:ss")

proc formatLine*(entry: BackupEntry): string =
  ## Format a backup entry for display
  formatTimestamp(entry.timestamp)

proc deleteBackup*(state: BackupManagerState, index: int): bool =
  ## Delete a backup file
  ## Returns true on success
  if index < 0 or index >= state.items.len:
    return false

  let entry = state.items[index]
  try:
    removeFile(entry.fullPath)
    state.refresh()
    return true
  except OSError:
    return false

proc restoreBackup*(
    state: BackupManagerState,
    index: int,
    restoredContent: var string,
    premise = wpOverwrite,
): Result[void, string] =
  ## Restore a backup file to its source atomically.
  if index < 0 or index >= state.items.len:
    return err("no such backup")

  let entry = state.items[index]
  if not fileExists(entry.fullPath):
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
    content = readFile(entry.fullPath)
  except CatchableError as e:
    return err("cannot read the backup: " & e.msg)

  restoredContent = content
  let written = writeAtomic(state.sourceFilePath, content, premise)
  if written.isErr:
    return err(written.error)
  ok()

proc restoreBackup*(state: BackupManagerState, index: int): bool =
  var restoredContent: string
  state.restoreBackup(index, restoredContent).isOk

proc createBackupManagerTextBuffer*(state: BackupManagerState): TextBuffer =
  ## Create a TextBuffer from backup entries for rendering via the normal view path
  state.toListTextBuffer(
    "-- Backup Manager: " & state.sourceFilePath & " --",
    formatLine,
    emptyPlaceholder = "No backup files found",
    keyOf = proc(entry: BackupEntry): string =
      entry.fullPath,
  )
