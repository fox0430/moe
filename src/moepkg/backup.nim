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

## Auto backup functionality for moe editor
##
## Backup files are stored in a configurable directory (default: ~/.cache/moe/backups).
## Each source file gets its own subdirectory identified by a unique ID.
## Backup filenames are timestamps (e.g., "2025-01-15T10:30:45+09:00").
## A backup.json file in each subdirectory maps the backup to the source file.

import std/[os, times, oids, json, options, strutils, algorithm]

import pkg/results

import config, logger, path_key

const
  BackupJsonFilename = "backup.json"
  FullPathKey = "fullPath"
    ## The full name of "path", written with every new backup directory; an
    ## older moe reads "path" alone.
  BackupDateFormat = "yyyy-MM-dd'T'HH:mm:sszzz"
  NoChangesSinceLastBackupError* = "No changes since last backup"
  DirExcludedFromBackupError* = "Directory excluded from backup"
  MaxBackupFiles* = 100 ## Maximum number of backup files per source file

type BackupResult* = Result[string, string]

proc expandBackupDir*(backupDir: string): string =
  ## Expand ~ in backup directory path
  ## Handles: ~/path, ~, but NOT ~user (which would require getpwnam)
  if backupDir.len == 1 and backupDir[0] == '~':
    return getHomeDir()
  elif backupDir.len > 1 and backupDir[0] == '~' and backupDir[1] == '/':
    return getHomeDir() / backupDir[2 .. ^1]
  return backupDir

proc getBaseBackupDir*(config: AutoBackupConfig): string =
  ## Get the base backup directory from config or use default
  if config.backupDir.isSome:
    expandBackupDir(config.backupDir.get)
  else:
    expandBackupDir(DefaultBackupDir)

proc backupInfoJsonPath(backupDir: string): string {.inline.} =
  backupDir / BackupJsonFilename

proc createBackupDir(dir: string): bool =
  ## Return true if dir already exists or is successfully created
  if dirExists(dir):
    return true
  try:
    createDir(dir)
    return true
  except CatchableError:
    return false

proc validateBackupInfoJson(jsonNode: JsonNode): bool =
  ## Return true if JSON has required fields
  jsonNode.contains("path") and jsonNode["path"].kind == JsonNodeKind.JString and
    jsonNode["path"].getStr.len > 0

proc newestBackupTime(backupDir: string): Time

proc storedFullName(backupJson: JsonNode): Option[FullName] =
  ## The full name a backup directory is for: "fullPath", or for one an older
  ## moe made, its "path" made full. Never written back here:
  ## `migrateBackupInfo` does that once.
  let known = backupJson{FullPathKey}
  if known != nil and known.kind == JString and known.getStr.len > 0:
    some(storedFullName(known.getStr))
  else:
    fullName(backupJson["path"].getStr, "")

proc migrateBackupInfo*(baseBackupDir: string): Result[void, string] =
  ## Give each backup.json an older moe wrote its "fullPath", once at startup,
  ## so no lookup has to resolve "path". A "path" with no full name is left.
  if not dirExists(baseBackupDir):
    return ok()
  var errors: seq[string]
  for entry in walkDir(baseBackupDir):
    if entry.kind notin {PathComponent.pcDir, PathComponent.pcLinkToDir}:
      continue
    let jsonFilePath = backupInfoJsonPath(entry.path)
    if not fileExists(jsonFilePath):
      continue
    try:
      let backupJson = json.parseFile(jsonFilePath)
      if not validateBackupInfoJson(backupJson) or backupJson{FullPathKey} != nil:
        continue
      let full = fullName(backupJson["path"].getStr, "")
      if full.isNone:
        continue
      backupJson[FullPathKey] = %($full.get)
      writeFile(jsonFilePath, $backupJson)
    except CatchableError as e:
      errors.add jsonFilePath & ": " & e.msg
  if errors.len > 0:
    return err(errors.join("; "))
  ok()

proc getBackupDirsForSource*(baseBackupDir: string, source: FullName): seq[string] =
  ## Every backup directory for the file `source`. Older directories made
  ## under different spellings of one file can share its full name; the one
  ## with the newest backup comes first, then by name, so every lookup agrees.
  # Use walkDir (not walkPattern) so that glob metacharacters like `[`, `*`,
  # `?` inside baseBackupDir are treated as literal path characters.
  if not dirExists(baseBackupDir):
    return

  var found: seq[tuple[newest: Time, dir: string]]
  for entry in walkDir(baseBackupDir):
    if entry.kind notin {PathComponent.pcDir, PathComponent.pcLinkToDir}:
      continue
    let jsonFilePath = entry.path / BackupJsonFilename
    if not fileExists(jsonFilePath):
      continue

    let backupJson =
      try:
        json.parseFile(jsonFilePath)
      except CatchableError:
        continue

    if validateBackupInfoJson(backupJson) and storedFullName(backupJson) == some(source):
      found.add (newestBackupTime(entry.path), entry.path)

  found.sort(
    proc(a, b: tuple[newest: Time, dir: string]): int =
      if a.newest != b.newest:
        cmp(b.newest, a.newest)
      else:
        cmp(a.dir, b.dir)
  )
  for f in found:
    result.add f.dir

proc getBackupDirForSource*(baseBackupDir: string, source: FullName): string =
  ## The backup directory new backups of `source` go to, or "" when there is
  ## none.
  let dirs = getBackupDirsForSource(baseBackupDir, source)
  if dirs.len > 0:
    dirs[0]
  else:
    ""

proc validateBackupFileName*(filename: string): bool =
  ## Valid filename is DateTime string (e.g., "2025-01-15T10:30:45+09:00")
  try:
    discard filename.parse(BackupDateFormat)
    return true
  except CatchableError:
    return false

proc getBackupFilesInDir*(backupDir: string): seq[string] =
  ## Get all backup files in a backup directory (internal version)
  ## backupDir: the specific backup directory for a source file
  if backupDir.len == 0 or not dirExists(backupDir):
    return @[]

  for f in walkDir(backupDir):
    if f.kind == PathComponent.pcFile:
      let filename = f.path.extractFilename
      if validateBackupFileName(filename):
        result.add(filename)

proc newestBackupTime(backupDir: string): Time =
  ## When the newest backup in `backupDir` was taken; the epoch for none.
  for filename in getBackupFilesInDir(backupDir):
    try:
      result = max(result, filename.parse(BackupDateFormat).toTime)
    except CatchableError:
      discard

proc getBackupFiles*(baseBackupDir: string, source: FullName): seq[string] =
  ## Get all backup files for a source file (public API)
  let backupDir = getBackupDirForSource(baseBackupDir, source)
  getBackupFilesInDir(backupDir)

proc initBackupDir(baseBackupDir: string, source: FullName): string =
  ## Initialize backup directory for a source file
  ## Returns the backup directory path, or empty string on error
  if not createBackupDir(baseBackupDir):
    return ""

  # Check if a backup directory already exists for this source file
  let existingDir = getBackupDirForSource(baseBackupDir, source)
  if existingDir.len > 0:
    return existingDir

  # Create a new directory with a unique ID
  let
    id = $genOid()
    backupDir = baseBackupDir / id

  if not createBackupDir(backupDir):
    return ""

  return backupDir

proc genBackupFilename(): string {.inline.} =
  ## Generate a backup filename from current timestamp
  now().format(BackupDateFormat)

proc getMostRecentBackupInDir(backupDir: string): string =
  ## Get the most recent backup file content from a backup directory (internal version)
  ## Returns empty string if no backup exists or on error
  let backupFiles = getBackupFilesInDir(backupDir)
  if backupFiles.len == 0:
    return ""

  var mostRecentFile = ""
  var mostRecentTime: DateTime

  for filename in backupFiles:
    try:
      let fileTime = filename.parse(BackupDateFormat)
      if mostRecentFile.len == 0 or fileTime > mostRecentTime:
        mostRecentFile = filename
        mostRecentTime = fileTime
    except CatchableError:
      continue

  if mostRecentFile.len == 0:
    return ""

  let backupFilePath = backupDir / mostRecentFile
  try:
    return readFile(backupFilePath)
  except CatchableError:
    return ""

proc getMostRecentBackup(baseBackupDir: string, source: FullName): string {.used.} =
  ## Get the most recent backup file content for comparison (public API)
  ## Returns empty string if no backup exists or on error
  let backupDir = getBackupDirForSource(baseBackupDir, source)
  if backupDir.len == 0:
    return ""
  getMostRecentBackupInDir(backupDir)

proc writeBackupInfoJson(backupDir: string, source: FullName): bool =
  ## Write backup info JSON file
  let jsonNode = %*{"path": $source, FullPathKey: $source}
  try:
    writeFile(backupInfoJsonPath(backupDir), $jsonNode)
    return true
  except CatchableError:
    return false

proc cleanupOldBackupsInDir(backupDir: string, maxFiles: int) =
  ## Remove oldest backup files if count exceeds maxFiles (internal version)
  let backupFiles = getBackupFilesInDir(backupDir)
  if backupFiles.len <= maxFiles:
    return

  # Sort by timestamp (oldest first)
  var sortedFiles: seq[tuple[time: DateTime, name: string]] = @[]
  for filename in backupFiles:
    try:
      let fileTime = filename.parse(BackupDateFormat)
      sortedFiles.add((time: fileTime, name: filename))
    except CatchableError:
      continue

  # Sort by time ascending (oldest first)
  sortedFiles.sort(
    proc(a, b: tuple[time: DateTime, name: string]): int =
      if a.time < b.time:
        -1
      elif a.time > b.time:
        1
      else:
        0
  )

  # Delete oldest files to keep only maxFiles
  let toDelete = sortedFiles.len - maxFiles
  for i in 0 ..< toDelete:
    let filePath = backupDir / sortedFiles[i].name
    try:
      removeFile(filePath)
      logDebug("backup", "Removed old backup: " & filePath)
    except CatchableError:
      discard

proc cleanupOldBackups(
    baseBackupDir: string, source: FullName, maxFiles: int
) {.used.} =
  ## Remove oldest backup files if count exceeds maxFiles (public API)
  let backupDir = getBackupDirForSource(baseBackupDir, source)
  if backupDir.len == 0:
    return
  cleanupOldBackupsInDir(backupDir, maxFiles)

proc inExcludedDir(path: string, dirs: seq[string]): bool =
  ## `path` lies in one of `dirs` or below it; `/etc` never matches `/etcfoo`.
  let dir = path.parentDir
  for excludeDir in dirs:
    let base =
      if excludeDir.endsWith("/"):
        excludeDir
      else:
        excludeDir & "/"
    if dir == excludeDir or dir.startsWith(base):
      return true

proc withFullNames(dirs: seq[string]): seq[string] =
  ## `dirs` with `~` expanded and, for each through a symlinked directory,
  ## where it leads, so `/etc` still excludes a file shown as
  ## `/private/etc/hosts`. A relative entry names no directory, whatever the
  ## current one is, and is left out.
  for entry in dirs:
    let dir = expandBackupDir(entry)
    if not dir.isAbsolute:
      continue
    result.add dir
    let full = fullName(dir & DirSep, "")
    if full.isSome and $full.get notin result:
      result.add $full.get

proc isExcludedFromBackup*(source: FullName, config: AutoBackupConfig): bool =
  ## `source` lies under a `dirToExclude` entry.
  ($source).inExcludedDir(config.dirToExclude.withFullNames)

proc backupBuffer*(
    filePath: Option[FullName], content: string, config: AutoBackupConfig
): BackupResult =
  ## Backup the buffer content to the backup directory
  ## Returns Ok with backup file path on success, Err with message on failure
  ##
  ## Conditions checked:
  ## - filePath must be Some
  ## - `filePath` is not in dirToExclude, each entry also taken with its
  ##   directories followed
  ## - Content must be different from the most recent backup

  # Check if file path exists
  if filePath.isNone:
    return err("No file path")

  let
    source = filePath.get
    baseBackupDir = getBaseBackupDir(config)

  if source.isExcludedFromBackup(config):
    return err(DirExcludedFromBackupError)

  # Initialize backup directory
  let backupDir = initBackupDir(baseBackupDir, source)
  if backupDir.len == 0:
    return err("Failed to create backup directory")

  # Use provided content
  let currentContent = content

  # Skip if unchanged; "" means both no backup and empty backup, so check
  # file count first. Use *InDir to avoid extra lookup.
  let backupFiles = getBackupFilesInDir(backupDir)
  if backupFiles.len > 0:
    let mostRecentContent = getMostRecentBackupInDir(backupDir)
    if mostRecentContent == currentContent:
      return err(NoChangesSinceLastBackupError)

  # Generate backup filename and write
  let
    backupFilename = genBackupFilename()
    backupFilePath = backupDir / backupFilename

  try:
    writeFile(backupFilePath, currentContent)
  except CatchableError as e:
    return err("Failed to write backup: " & e.msg)

  # Write backup info JSON if it doesn't exist
  if not fileExists(backupInfoJsonPath(backupDir)):
    if not writeBackupInfoJson(backupDir, source):
      return err("Failed to write backup info")

  # Cleanup old backups to prevent disk filling
  # Use *InDir version to avoid redundant getBackupDirForSource call
  cleanupOldBackupsInDir(backupDir, MaxBackupFiles)

  logInfo("backup", "Created backup: " & backupFilePath)
  return ok(backupFilePath)
