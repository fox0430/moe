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

import config, logger, path_key, private_file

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

func reasonFirst(f: PrivateFileFailure): string =
  ## The status line does not wrap, and a path can fill it.
  f.msg & ": " & f.place

proc closeDefaultBackupDir*() =
  ## Close the default directory to other users, in use or not: an older moe
  ## left backups in it that they could read. One linked elsewhere is left.
  let dir = expandBackupDir(DefaultBackupDir)
  if symlinkExists(dir) or not dirExists(dir) or foreignDir(dir):
    return
  const Others =
    {fpGroupRead, fpGroupWrite, fpGroupExec, fpOthersRead, fpOthersWrite, fpOthersExec}
  try:
    let mode = getFilePermissions(dir)
    if mode * Others != {}:
      setFilePermissions(dir, mode - Others)
  except CatchableError as e:
    logError("backup", "Cannot close " & dir & " to other users: " & e.msg)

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
  ## Temporary files a crash left are removed on the way.
  if not dirExists(baseBackupDir):
    return ok()
  if foreignDir(baseBackupDir):
    return ok() # Left to that user's own moe.
  var errors: seq[string]
  for entry in walkDir(baseBackupDir):
    if entry.kind notin {PathComponent.pcDir, PathComponent.pcLinkToDir}:
      continue
    if foreignDir(entry.path):
      continue
    removeStaleTemps(entry.path)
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
      # In place: an fsync for each would hold up the start.
      let written = writePrivateFile(jsonFilePath, $backupJson)
      if written.isErr:
        errors.add written.error.reasonFirst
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
  ## The directory with the newest backup of `source`, or "" when there is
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

proc usableBackupDir(dirs: seq[string]): Option[string] =
  ## The first of a file's `dirs` that new backups can go to.
  for dir in dirs:
    # One can be another user's, such as root's from a `sudo moe`.
    if checkOwnDir(dir).isOk and checkMakesFiles(dir).isOk:
      return some(dir)

proc initBackupDir(
    baseBackupDir: string, source: FullName, dirs: seq[string]
): Result[string, string] =
  ## The one of `dirs`, those of `source`, for a new backup, or a new one.
  let own = checkOwnDir(baseBackupDir)
  if own.isErr:
    return err(own.error.reasonFirst)

  let usable = usableBackupDir(dirs)
  if usable.isSome:
    return ok(usable.get)

  let
    backupDir = baseBackupDir / $genOid()
    made = makePrivateDirs(backupDir)
  if made.isErr:
    return err("cannot create the directory: " & made.error & ": " & backupDir)

  # Before any backup, and always synced: a directory without it is never found
  # again.
  let written = replacePrivateFile(
    backupInfoJsonPath(backupDir), $(%*{"path": $source, FullPathKey: $source})
  )
  if written.isErr:
    try:
      removeDir(backupDir)
    except CatchableError:
      discard
    return err(written.error.reasonFirst)
  ok(backupDir)

proc genBackupFilename(): string {.inline.} =
  ## Generate a backup filename from current timestamp
  now().format(BackupDateFormat)

proc newestBackupFile(backupDir: string): string =
  ## The path of the newest backup in `backupDir`, or "" when there is none.
  var newest: DateTime
  for filename in getBackupFilesInDir(backupDir):
    try:
      let time = filename.parse(BackupDateFormat)
      if result.len == 0 or time > newest:
        result = backupDir / filename
        newest = time
    except CatchableError:
      continue

proc getMostRecentBackupInDir(backupDir: string): string =
  ## Get the most recent backup file content from a backup directory (internal version)
  ## Returns empty string if no backup exists or on error
  let newest = newestBackupFile(backupDir)
  if newest.len == 0:
    return ""
  try:
    readFile(newest)
  except CatchableError:
    ""

proc isKept(dirs: seq[string], content: string): bool =
  ## Whether the newest backup in `dirs`, the newest first, holds `content`.
  ## It counts even where no new one could be made.
  if dirs.len == 0:
    return false
  let newest = newestBackupFile(dirs[0])
  if newest.len == 0:
    return false
  try:
    readFile(newest) == content
  except CatchableError:
    false

proc getMostRecentBackup(baseBackupDir: string, source: FullName): string {.used.} =
  ## Get the most recent backup file content for comparison (public API)
  ## Returns empty string if no backup exists or on error
  let backupDir = getBackupDirForSource(baseBackupDir, source)
  if backupDir.len == 0:
    return ""
  getMostRecentBackupInDir(backupDir)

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

proc checkCanKeep*(
    source: Option[FullName], content: string, config: AutoBackupConfig
): Result[void, string] =
  ## An error if `content` is not the newest backup of `source` already and
  ## no backup could be made. Makes nothing.
  if source.isNone:
    return err("No file path")
  let
    base = getBaseBackupDir(config)
    dirs = getBackupDirsForSource(base, source.get)
  if dirs.isKept(content):
    return ok()
  ?checkOwnDir(base).mapErr(reasonFirst)
  if usableBackupDir(dirs).isSome:
    return ok()
  # The missing directories would be made in the first one that exists. A link
  # to nothing is there, and stops them.
  template isThere(path: string): bool =
    pathExists(path) or symlinkExists(path)

  var at = base
  while not isThere(at) and at.parentDir.len > 0:
    at = at.parentDir
  if not isThere(at):
    at = "."
  if not dirExists(at):
    return err("not a directory: " & at)
  checkMakesFiles(at).mapErr(reasonFirst)

proc backupBuffer*(
    filePath: Option[FullName], content: string, config: AutoBackupConfig, sync = true
): BackupResult =
  ## Backup the buffer content to the backup directory
  ## Returns Ok with backup file path on success, Err with message on failure
  ##
  ## Conditions checked:
  ## - filePath must be Some
  ## - `filePath` is not in dirToExclude, each entry also taken with its
  ##   directories followed
  ## - Content must be different from the most recent backup
  ##
  ## Without `sync` a power loss, but not a crash of moe, can cost the backup.

  # Check if file path exists
  if filePath.isNone:
    return err("No file path")

  let
    source = filePath.get
    baseBackupDir = getBaseBackupDir(config)

  if source.isExcludedFromBackup(config):
    return err(DirExcludedFromBackupError)

  let dirs = getBackupDirsForSource(baseBackupDir, source)
  if dirs.isKept(content):
    return err(NoChangesSinceLastBackupError)

  let backupDir = ?initBackupDir(baseBackupDir, source, dirs)

  # Generate backup filename and write
  let
    backupFilename = genBackupFilename()
    backupFilePath = backupDir / backupFilename

  # Whole or not at all: a part of one would be offered for a restore.
  let written = retryChanged(replacePrivateFile(backupFilePath, content, sync))
  if written.isErr:
    return err(written.error.reasonFirst)

  # Cleanup old backups to prevent disk filling
  # Use *InDir version to avoid redundant getBackupDirForSource call
  cleanupOldBackupsInDir(backupDir, MaxBackupFiles)

  logInfo("backup", "Created backup: " & backupFilePath)
  return ok(backupFilePath)
