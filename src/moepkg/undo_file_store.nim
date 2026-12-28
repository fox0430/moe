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

## Where undofiles live and how they are read and written: a file of the
## user's own, never followed through a link, and nothing that is not an
## undofile replaced.

import std/[os, times]

import pkg/results

import buffer, sha256, undo_file_format
import buffer/atomic_write
from config_dir import absoluteHomeDir

when defined(posix):
  import std/posix

const
  MaxNameBytes = 143
    ## The least a common filesystem takes (eCryptfs), not NAME_MAX, so that a
    ## path has one name wherever the directory is.
  MaxHeadBytes = 64 * 1024 ## A header and the longest path in it, with room
  StaleTmpAge = initDuration(hours = 1)
    ## A temporary file older than this is left from a crash, not another
    ## moe writing.

type
  UndoFileReadIssue* = enum
    uriMissing ## No undofile
    uriNotRegular ## A link, a directory or the like
    uriNotOwner ## Another user's
    uriTooLarge
    uriFailed

  UndoFileWriteIssue* = enum
    uwiNotUndoFile ## Something other than an undofile is there
    uwiNotOwner ## Another user's undofile or, as root, directory
    uwiKept ## The caller would have the one there stay
    uwiFailed

  UndoFileReadFailure* = object
    issue*: UndoFileReadIssue
    msg*: string ## Why, without the path: the caller names it

  UndoFileWriteFailure* = object
    issue*: UndoFileWriteIssue
    msg*: string ## Why, without the path: the caller names it

proc defaultUndoDir*(): string =
  ## Neovim's: the state directory, `$XDG_STATE_HOME` when absolute, macOS
  ## too; `%LOCALAPPDATA%` on Windows.
  when defined(windows):
    let local = getEnv("LOCALAPPDATA")
    let base =
      if local.len > 0:
        local
      else:
        getHomeDir() / "AppData" / "Local"
    base / "moe" / "undo"
  else:
    let state = getEnv("XDG_STATE_HOME")
    if state.len > 0 and state.isAbsolute:
      state / "moe" / "undo"
    else:
      normalizedPath(absoluteHomeDir()) / ".local" / "state" / "moe" / "undo"

proc expandUndoDir*(dir, configDir: string): string =
  ## `dir` as set, `~` expanded and a relative one taken from `configDir`, so
  ## that it is one directory wherever moe starts; empty for the default.
  if dir.len == 0:
    return defaultUndoDir()
  result =
    if dir == "~" or (dir.len > 1 and dir[0] == '~' and dir[1] in {DirSep, AltSep}):
      # Not `expandTilde`, which a relative HOME would lead astray.
      absoluteHomeDir() / dir.substr(1)
    else:
      dir
  if not result.isAbsolute:
    result = normalizedPath(configDir / result)

proc undoFileName*(path: string, dir = ""): string =
  ## Vim's: the absolute path with its separators turned to `%`. A path too
  ## long for that, or with a `%` that would read as a separator, is named by
  ## its hash.
  result = newStringOfCap(path.len)
  for c in path:
    when defined(windows):
      result.add(if c in {'/', '\\', ':'}: '%' else: c)
    else:
      result.add(if c == '/': '%' else: c)
  var tooLong = result.len > MaxNameBytes
  when defined(windows):
    # MAX_PATH bounds the whole path there.
    tooLong = tooLong or (dir / result).len >= 260
  if tooLong or '%' in path:
    result = "%moe%" & sha256(path).toHex

proc resolvedUndoPath*(fullPath: string): string =
  ## `fullPath` with a link in its last part resolved, as Vim's
  ## resolve_symlink does: the file the undofile is of.
  try:
    expandFilename(fullPath)
  except OSError:
    fullPath

proc undoFilePath*(dir, fullPath: string): string =
  ## The undofile of `fullPath`.
  dir / undoFileName(resolvedUndoPath(fullPath), dir)

when defined(posix):
  var O_NOFOLLOW {.importc, header: "<fcntl.h>".}: cint

  proc errText(): string =
    $strerror(errno)

  proc openNoFollow(path: string): cint =
    posix.open(path.cstring, O_RDONLY or O_NOFOLLOW or O_NONBLOCK or O_CLOEXEC)

  proc readAll(fd: cint, size: int): Result[string, string] =
    var data = newString(size)
    var got = 0
    while got < size:
      let n = posix.read(fd, addr data[got], size - got)
      if n < 0:
        if errno == EINTR:
          continue
        return err(errText())
      if n == 0:
        break
      got += n
    data.setLen(got)
    ok(data)

proc readStart(path: string, maxBytes, most: int): Result[string, UndoFileReadFailure] =
  ## The first `most` bytes of the undofile at `path`, if it is a file of the
  ## user's own no larger than `maxBytes`.
  template fail(i: UndoFileReadIssue, m: string): untyped =
    return err(UndoFileReadFailure(issue: i, msg: m))

  when defined(posix):
    # Opened before it is looked at, so nothing can be swapped in between;
    # O_NONBLOCK keeps a FIFO from stopping the read.
    let fd = openNoFollow(path)
    if fd < 0:
      # Not a case: errno values are not constants on every system.
      let e = errno
      if e == ENOENT or e == ENOTDIR:
        fail(uriMissing, "")
      elif e == ELOOP:
        fail(uriNotRegular, "A link")
      elif e == EACCES:
        # Undofiles are 0600, so another user's does not even open.
        var st: Stat
        if lstat(path.cstring, st) == 0 and st.st_uid != geteuid():
          fail(uriNotOwner, "Another user's")
      fail(uriFailed, $strerror(e))
    defer:
      discard posix.close(fd)
    var st: Stat
    if fstat(fd, st) != 0:
      fail(uriFailed, errText())
    if not S_ISREG(st.st_mode):
      fail(uriNotRegular, "Not a file")
    if st.st_uid != geteuid():
      fail(uriNotOwner, "Another user's")
    if st.st_size > maxBytes:
      fail(uriTooLarge, "Too large")
    let data = readAll(fd, int(min(st.st_size, most)))
    if data.isErr:
      fail(uriFailed, data.error)
    ok(data.get)
  else:
    if not fileExists(path):
      fail(uriMissing, "")
    try:
      if getFileSize(path) > maxBytes:
        fail(uriTooLarge, "Too large")
      var f = open(path)
      defer:
        f.close()
      var data = newString(int(min(f.getFileSize, most)))
      data.setLen(f.readChars(data))
      ok(data)
    except CatchableError as e:
      fail(uriFailed, e.msg)

proc readUndoFile*(path: string, maxBytes: int): Result[string, UndoFileReadFailure] =
  ## The bytes of the undofile at `path`, if it is a file of the user's own
  ## no larger than `maxBytes`.
  readStart(path, maxBytes, high(int))

proc readUndoFileHead*(path: string): Result[string, UndoFileReadFailure] =
  ## The start of the undofile at `path`, enough for `decodeHeader`, however
  ## large the file is.
  readStart(path, high(int), MaxHeadBytes)

proc checkReplaceable(path: string): Result[void, UndoFileWriteFailure] =
  ## An err when something other than an undofile of the user's own is at
  ## `path`. A link may be replaced: it goes, not what it points to.
  template notUndoFile(): untyped =
    return err(UndoFileWriteFailure(issue: uwiNotUndoFile, msg: "Not an undo file"))

  when defined(posix):
    var st: Stat
    if lstat(path.cstring, st) != 0:
      if errno == ENOENT:
        return ok()
      return err(UndoFileWriteFailure(issue: uwiFailed, msg: errText()))
    if st.st_uid != geteuid():
      # Its owner could not read what would take its place.
      return err(UndoFileWriteFailure(issue: uwiNotOwner, msg: "Another user's"))
    if S_ISLNK(st.st_mode):
      return ok()
    if not S_ISREG(st.st_mode):
      notUndoFile()
    let fd = openNoFollow(path)
    if fd < 0:
      return err(UndoFileWriteFailure(issue: uwiFailed, msg: errText()))
    defer:
      discard posix.close(fd)
    let head = readAll(fd, UndoFileMagic.len)
    if head.isErr or head.get != UndoFileMagic:
      notUndoFile()
    ok()
  else:
    if symlinkExists(path):
      return ok()
    if dirExists(path):
      notUndoFile()
    if not fileExists(path):
      return ok()
    try:
      var f = open(path)
      defer:
        f.close()
      var head = newString(UndoFileMagic.len)
      head.setLen(f.readChars(head.toOpenArray(0, head.high)))
      if head != UndoFileMagic:
        notUndoFile()
    except CatchableError as e:
      return err(UndoFileWriteFailure(issue: uwiFailed, msg: e.msg))
    ok()

func leavesToOwner*(user, owner: int): bool =
  ## Whether `user` writes no undofile where the directory is `owner`'s: root,
  ## with a user's HOME kept, would leave files that user can neither read nor
  ## replace.
  user == 0 and owner != 0

proc foreignDir(dir: string): bool =
  ## `leavesToOwner` for `dir`, or for the nearest one above it there is.
  when defined(posix):
    var
      at = dir
      st: Stat
    while stat(at.cstring, st) != 0:
      let above = at.parentDir
      if above.len == 0 or above == at:
        return false
      at = above
    leavesToOwner(int(geteuid()), int(st.st_uid))
  else:
    false

proc makeDirs(dir: string): Result[void, string] =
  ## `dir` and the directories above it that are missing, the ones made
  ## readable by the user alone.
  if dir.len == 0 or dirExists(dir):
    return ok()
  ?makeDirs(dir.parentDir)
  try:
    createDir(dir)
    when defined(posix):
      setFilePermissions(dir, {fpUserRead, fpUserWrite, fpUserExec})
  except CatchableError as e:
    return err(e.msg)
  ok()

var sweptDir {.threadvar.}: string ## The directory last cleared of stale temps.

proc removeStaleTemps(dir: string) =
  ## Remove temporary files a crash left, the user's own and old enough
  ## that no other moe is still writing them. Once for a directory, not on every
  ## save: it may hold thousands of files.
  if dir == sweptDir:
    return
  sweptDir = dir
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

proc writeUndoFile*(
    path, data: string, keepsOther: proc(): bool {.raises: [].} = nil
): Result[FileStamp, UndoFileWriteFailure] =
  ## Write `data` to `path` whole or not at all, readable by the user alone.
  ## `keepsOther` is asked just before the replacement whether what is there by
  ## then stays. Returns the stamp of the file written, not of what is at `path`
  ## afterwards: another moe may have replaced it by then.
  template failed(m: string): untyped =
    return err(UndoFileWriteFailure(issue: uwiFailed, msg: m))

  let dir = path.parentDir
  if foreignDir(dir):
    return
      err(UndoFileWriteFailure(issue: uwiNotOwner, msg: "Another user's directory"))
  let made = makeDirs(dir)
  if made.isErr:
    failed(made.error)
  ?checkReplaceable(path)
  removeStaleTemps(dir)
  var tmp: string
  # Not named after `path`, whose name may leave no room for more.
  let wrote = writeTempExclusive(dir, "undo", data, tmp)
  if wrote.isErr:
    failed(wrote.error)
  when not defined(posix):
    try:
      setFilePermissions(tmp, {fpUserRead, fpUserWrite})
    except CatchableError:
      discard
  template dropTemp() =
    try:
      removeFile(tmp)
    except CatchableError:
      discard

  # A rename changes none of it.
  let stamp = captureFileStamp(tmp)
  if keepsOther != nil and keepsOther():
    dropTemp()
    return err(UndoFileWriteFailure(issue: uwiKept, msg: "Replaced since"))
  try:
    moveFile(tmp, path)
  except CatchableError as e:
    dropTemp()
    failed(e.msg)
  discard fsyncDir(dir)
  ok(stamp)
