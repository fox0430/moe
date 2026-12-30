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

## moe's own files that only the user may read, such as the histories and
## backups. What is there already keeps its mode and owner.

import std/[os, sets, strutils, times]

import pkg/results

import buffer/atomic_write

when defined(posix):
  import std/posix

const PrivateFileMode* = 0o600

type
  PrivateFileIssue* = enum
    pfiFailed
    pfiReadOnly ## The user's own file, maybe read-only on purpose.
    pfiChanged ## Something else wrote the file meanwhile.

  PrivateFileFailure* = object
    ## Equal for one cause: `place` is the file only if the cause is its own.
    issue*: PrivateFileIssue
    place*: string
    msg*: string

  PrivateFileResult* = Result[void, PrivateFileFailure]

func `$`*(f: PrivateFileFailure): string =
  f.place & ": " & f.msg

func failure*(place, msg: string, issue = pfiFailed): PrivateFileFailure =
  PrivateFileFailure(issue: issue, place: place, msg: msg)

func leavesToOwner*(user, owner: int): bool =
  ## Whether `user` is root in another's directory, where it would leave files
  ## the owner cannot use and could be led by the owner's links.
  user == 0 and owner != 0

proc effectiveUser(): int =
  when defined(posix):
    int(geteuid())
  else:
    -1

func mapsAllUsers*(uidMap: string): bool =
  ## Whether /proc/self/uid_map reads as outside any user namespace.
  uidMap.splitWhitespace == ["0", "0", "4294967295"]

proc isUnmapped(owner: int): bool =
  ## Whether `owner` stands for all outside this user namespace, as for `/`.
  ## Without a namespace it is a real user, `nobody`.
  const OverflowUid = 65534
  if not defined(linux) or owner != OverflowUid:
    return false
  try:
    not mapsAllUsers(readFile("/proc/self/uid_map"))
  except CatchableError:
    false

proc foreignDir*(dir: string, user = effectiveUser()): bool =
  ## `leavesToOwner` for `dir` or any directory above it by name. Where root's
  ## own links lead is root's choice.
  when defined(posix):
    if user != 0:
      return false
    let full =
      try:
        dir.absolutePath
      except CatchableError:
        dir
    for at in full.parentDirs:
      var st: Stat
      if stat(at.cstring, st) == 0:
        let owner = int(st.st_uid)
        if leavesToOwner(user, owner) and not isUnmapped(owner):
          return true
  false

proc makePrivateDirs*(dir: string): Result[void, string] =
  ## Make `dir` and its missing parents, for the user alone.
  if dir.len == 0 or dirExists(dir):
    return ok()
  ?makePrivateDirs(dir.parentDir)
  when defined(posix):
    # Not by chmod, which a mount may refuse.
    if mkdir(dir.cstring, 0o700.Mode) != 0:
      let e = errno
      # Another moe may have made it meanwhile.
      if e != EEXIST or not dirExists(dir):
        return err($strerror(e))
  else:
    try:
      createDir(dir)
      setFilePermissions(dir, {fpUserRead, fpUserWrite, fpUserExec})
    except CatchableError as e:
      return err(e.msg)
  ok()

proc pathExists*(path: string): bool =
  ## As `fileExists`, but for anything, such as a device.
  when defined(posix):
    var st: Stat
    stat(path.cstring, st) == 0
  else:
    fileExists(path) or dirExists(path)

const MaxSaveAttempts = 5

template retryChanged*(save: untyped): PrivateFileResult =
  ## Retry `save` while it fails with `pfiChanged`.
  block:
    var saved: PrivateFileResult
    for _ in 0 ..< MaxSaveAttempts:
      saved = save
      if saved.isOk or saved.error.issue != pfiChanged:
        break
    saved

when defined(posix):
  proc denied(path: string, mode: cint): bool =
    ## Whether the mode or the owner of `path` keeps the user from `mode`.
    access(path.cstring, mode) != 0 and errno in [EACCES, EPERM]

  proc isAnothers(path: string): bool =
    var st: Stat
    stat(path.cstring, st) == 0 and int(st.st_uid) != effectiveUser()

proc anothersFiles(dir: string): PrivateFileFailure =
  failure(dir, "another user's files")

proc checkReadable*(path: string): PrivateFileResult =
  ## An error if `path` is another user's and closed to this one.
  when defined(posix):
    if denied(path, R_OK) and isAnothers(path):
      return err(anothersFiles(path.splitPath.head))
  ok()

proc checkWritable(path: string): PrivateFileResult =
  ## For a write in place, which the file's own mode can refuse.
  when defined(posix):
    if access(path.cstring, W_OK) != 0:
      let e = errno
      if e in [EACCES, EPERM]:
        return err(
          if isAnothers(path):
            anothersFiles(path.splitPath.head)
          else:
            failure(path, "the file is read-only", pfiReadOnly)
        )
      if e == EROFS:
        return err(failure(path.splitPath.head, $strerror(e)))
  ok()

proc linkTarget(path: string): string =
  ## The last target of the link `path`, there or not, or `path` itself.
  const MaxLinks = 40 # As the kernel.
  result = path
  for _ in 0 ..< MaxLinks:
    if not symlinkExists(result):
      break
    let target =
      try:
        expandSymlink(result)
      except OSError:
        break
    # Joined as it is: `/` would drop a `..` by name, past a linked directory.
    result =
      if target.isAbsolute:
        target
      else:
        result.splitPath.head & DirSep & target

proc checkMakesFiles*(dir: string): PrivateFileResult =
  ## An error if files cannot be made, replaced or removed in `dir`.
  when defined(posix):
    if access(dir.cstring, W_OK or X_OK) != 0:
      let e = errno
      if e in [EACCES, EPERM] and isAnothers(dir):
        return err(anothersFiles(dir))
      if e == EROFS:
        return err(failure(dir, $strerror(e)))
      return err(failure(dir, "cannot create files: " & $strerror(e)))
  ok()

proc checkOwnDir*(dir: string, user = effectiveUser()): PrivateFileResult =
  ## An error for root in another user's directory.
  if foreignDir(dir, user):
    return err(failure(dir, "running as root in another user's directory"))
  ok()

proc preparePrivateFile*(path: string, user = effectiveUser()): PrivateFileResult =
  ## Make the directory of `path` if a write would create the file. Fails for
  ## root in another user's directory, even if the file exists.
  ?checkOwnDir(path.splitPath.head, user)
  if pathExists(path):
    return ok()
  let dir = linkTarget(path).splitPath.head
  if not symlinkExists(path):
    let made = makePrivateDirs(dir)
    if made.isErr:
      return err(failure(dir, "cannot create the directory: " & made.error))
  checkMakesFiles(dir)

proc removePrivateFile*(path: string, user = effectiveUser()): PrivateFileResult =
  ## Remove the file `path`, if any, under the same rule for root.
  if not fileExists(path):
    return ok()
  let dir = path.splitPath.head
  ?checkOwnDir(dir, user)
  ?checkMakesFiles(dir)
  try:
    removeFile(path)
  except CatchableError as e:
    return err(failure(dir, "cannot remove: " & e.osErrorText))
  ok()

proc writeInPlace(path, content: string): PrivateFileResult =
  ?checkWritable(path)
  let w = writeTruncated(path, content, PrivateFileMode, sync = false)
  if w.isErr:
    return err(failure(path.splitPath.head, w.error))
  ok()

proc writePrivateFile*(path, content: string): PrivateFileResult =
  ## Write in place: links are followed and a read-only file is left alone.
  ?preparePrivateFile(path)
  writeInPlace(path, content)

const StaleTmpAge = initDuration(hours = 1)
  ## A temporary file older than this is left from a crash, not another moe
  ## writing.

var sweptDirs {.threadvar.}: HashSet[string] ## Cleared of stale temps already.

proc removeStaleTemps*(dir: string) =
  ## Remove temporary files a crash left, the user's own and old enough
  ## that no other moe is still writing them. Once for a directory, not on every
  ## save: it may hold thousands of files.
  if sweptDirs.containsOrIncl(dir):
    return
  let cutoff = getTime() - StaleTmpAge
  try:
    for kind, path in walkDir(dir):
      if kind != pcFile or path.extractFilename.len <= AtomicTmpPrefix.len or
          path.extractFilename[0 ..< AtomicTmpPrefix.len] != AtomicTmpPrefix:
        continue
      when defined(posix):
        var st: Stat
        if lstat(path.cstring, st) != 0 or not S_ISREG(st.st_mode) or
            st.st_uid != geteuid():
          continue
      # Another moe may be clearing the same files: one gone leaves the rest.
      try:
        if getLastModificationTime(path) < cutoff:
          removeFile(path)
      except CatchableError:
        discard
  except CatchableError:
    discard

proc changed(path: string): PrivateFileFailure =
  failure(path, "the file kept changing while it was saved", pfiChanged)

proc createWhole(path, content: string, sync: bool): PrivateFileResult =
  ## Create `path` whole or not at all: a partial record could not be read, and
  ## so never be saved again.
  let dir = path.splitPath.head
  var tmp: string
  # Not named after `path`, whose name may leave no room for more.
  let w = writeTempExclusive(dir, "state", content, tmp, sync)
  if w.isErr:
    return err(failure(dir, w.error))
  template dropTemp() =
    try:
      removeFile(tmp)
    except CatchableError:
      discard

  if pathExists(path) or symlinkExists(path):
    dropTemp()
    return err(changed(path))
  try:
    when not defined(posix):
      setFilePermissions(tmp, {fpUserRead, fpUserWrite})
    # Older Nim infers `Exception` for moveFile.
    {.cast(raises: [CatchableError]).}:
      moveFile(tmp, path)
  except CatchableError as e:
    dropTemp()
    return err(failure(dir, e.osErrorText))
  if sync:
    discard fsyncDir(dir)
  ok()

proc replacePrivateFile*(path, content: string, sync = true): PrivateFileResult =
  ## Write so that a crash or a full disk leaves the old or the new. A device,
  ## such as a link to /dev/null, is written in place. Without `sync` a new file
  ## may not survive a power loss whole; replacing one always syncs.
  ?preparePrivateFile(path)
  removeStaleTemps(path.splitPath.head)
  if not pathExists(path):
    let created = linkTarget(path)
    # Still a link if links form a circle; the write below reports that.
    if not symlinkExists(created):
      removeStaleTemps(created.splitPath.head)
      return createWhole(created, content, sync)
  if not fileExists(path):
    return writeInPlace(path, content)
  let
    dir = path.splitPath.head
    target = classifyTarget(path)
  if target.isSymlink or target.linkCount > 1:
    # `writeAtomic` writes these in place.
    ?checkWritable(path)
  # The new file or the backup is made beside `path`.
  ?checkMakesFiles(dir)
  try:
    let w = writeAtomic(path, content, wpOverwrite, PrivateFileMode)
    if w.isErr:
      if w.error in [TargetChangedErrorMsg, FileAppearedErrorMsg]:
        return err(changed(path))
      return err(failure(dir, w.error))
  except CatchableError as e:
    return err(failure(dir, e.osErrorText))
  ok()
