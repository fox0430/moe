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

## Atomic-ish file save: temp+rename with hardlink/symlink fallback to
## in-place-with-backup. fsyncs the file and (POSIX) the parent directory
## for durability across power loss.
##
## Strategy follows Vim's `bkc=auto` + `writebackup` semantics:
##   - New file → exclusive create + fsync + fsync(dir).
##   - Symlink or hardlinked target → in-place with a `<path>~` backup
##     (another name when that one is taken) so the link relationship (target
##     of the symlink, or the shared inode of a hardlink group) is preserved.
##   - Otherwise → same-dir temp file + chmod/chown to match + rename over.
##
## Rename is atomic on POSIX when source and destination are on the same
## filesystem, which is why the temp is always created in the target's
## own directory.

import std/[options, os, times]

import pkg/results

import ../logger

when defined(posix):
  import std/posix

const
  TmpPrefix = ".moe.tmp."
  BackupSuffix = "~"
  CopyChunkSize = 64 * 1024
  MaxNameBytes = 255 ## NAME_MAX on the file systems moe targets.
  AtomicTmpPrefix* = TmpPrefix ## What temporary files a write makes begin with.

const FileAppearedErrorMsg* =
  "A file appeared at this path while saving. Use :w! to overwrite it."

const TargetChangedErrorMsg* =
  "File changed during save; please retry (use :w! to force save, or :e! to reload)."

proc osErrorText*(e: ref CatchableError): string =
  ## The reason alone, without the paths Nim adds, such as a temporary name.
  if e of OSError and (ref OSError)(e).errorCode != 0:
    osErrorMsg(OSErrorCode((ref OSError)(e).errorCode))
  else:
    e.msg

type WritePremise* = enum
  ## What the gate approved, carried to the writer. No default fail-open.
  wpOverwrite ## Existing file. A disappearance still exclusive-creates.
  wpCreateExclusive ## Nothing was there; refuse if something is there now.
  wpForce ## `:w!` — write even if a file appeared.

proc writePremise*(expectAbsent: bool, force: bool): WritePremise =
  ## Gate flags → the premise `writeAtomic` requires.
  if force:
    wpForce
  elif expectAbsent:
    wpCreateExclusive
  else:
    wpOverwrite

when defined(linux):
  const AclXattr = "system.posix_acl_access"

  proc fgetxattr(
    fd: cint, name: cstring, value: pointer, size: csize_t
  ): int {.importc, header: "<sys/xattr.h>".}

when not defined(posix):
  var tmpCounter {.threadvar.}: uint64

type TargetClass* = object
  ## Snapshot of the target's on-disk attributes used to decide the write
  ## strategy and to restore permissions/owner after a temp+rename.
  exists*: bool
  isSymlink*: bool
  linkCount*: int
  permissions*: set[FilePermission]
  when defined(posix):
    uid*: Uid
    gid*: Gid

proc classifyTarget*(path: string): TargetClass =
  ## Probe target metadata without following symlinks. Missing files return
  ## `exists: false` so callers pick the new-file path.
  when defined(posix):
    var st: Stat
    if lstat(path.cstring, st) != 0:
      return TargetClass(exists: false)
    result.exists = true
    result.isSymlink = S_ISLNK(st.st_mode)
    result.linkCount = int(st.st_nlink)
    result.uid = st.st_uid
    result.gid = st.st_gid

    try:
      # follow symlinks so we capture the permissions of the actual file we
      # will be overwriting in-place, not the symlink's own bits.
      let info = getFileInfo(path, followSymlink = true)
      result.permissions = info.permissions
    except OSError:
      result.permissions = {}
  else:
    if not (fileExists(path) or symlinkExists(path)):
      return TargetClass(exists: false)
    result.exists = true
    result.isSymlink = symlinkExists(path)
    try:
      let info = getFileInfo(path)
      result.permissions = info.permissions
      result.linkCount = int(info.linkCount)
    except OSError:
      discard

type TargetSnapshot* = tuple[modTime: times.Time, size: int64, dev: uint64, ino: uint64]
  ## Follow-stat identity of the write target. Re-checked with `classifyTarget`
  ## just before the write so a moved target does not get a stale strategy.

proc snapshotTarget*(path: string): Option[TargetSnapshot] =
  ## Follow-stat snapshot of `path`, or none when it cannot be resolved.
  try:
    let info = getFileInfo(path, followSymlink = true)
    if info.kind notin {pcFile, pcLinkToFile}:
      return none(TargetSnapshot)
    some(
      (
        modTime: info.lastWriteTime,
        size: info.size.int64,
        dev: info.id.device.uint64,
        ino: info.id.file.uint64,
      )
    )
  except CatchableError:
    none(TargetSnapshot)

proc writeTargetMoved*(
    expected: Option[TargetSnapshot], expectedCls: TargetClass, path: string
): bool =
  ## True when `path` is no longer the file the write strategy was chosen for.
  ## Fail closed if the initial snapshot could not be taken: proceeding would
  ## apply a stale decision to whatever is there now.
  expected.isNone or snapshotTarget(path) != expected or
    classifyTarget(path) != expectedCls

when defined(posix):
  proc writeFd(fd: cint, data: openArray[char]): Result[(), string] =
    ## Write all of `data` to `fd`.
    var written = 0
    while written < data.len:
      let n =
        posix.write(fd, cast[pointer](unsafeAddr data[written]), data.len - written)
      if n < 0:
        let e = errno
        if e == EINTR:
          continue
        return Result[(), string].err("cannot write: " & $posix.strerror(e))
      if n == 0:
        return Result[(), string].err("cannot write: no progress")
      written += n

    Result[(), string].ok ()

  proc fsyncFd(fd: cint): Result[(), string] =
    var rc = posix.fsync(fd)
    while rc != 0 and errno == EINTR:
      rc = posix.fsync(fd)
    if rc != 0:
      return Result[(), string].err("fsync failed: " & $posix.strerror(errno))

    Result[(), string].ok ()

  proc writeFdAndFsync(fd: cint, content: string): Result[(), string] =
    ## Write `content` to `fd` and fsync. Leaves `fd` open.
    let wr = writeFd(fd, content)
    if wr.isErr:
      return wr
    fsyncFd(fd)

proc writeTruncated*(
    path: string, content: string, newMode = 0o666, sync = true
): Result[(), string] =
  ## Write `content` to `path` in place. `newMode`, less the umask, is for a
  ## file this creates. An error does not name `path`.
  when defined(posix):
    # Not through `File`: its flush does not report a full disk.
    let fd = posix.open(
      path.cstring, O_WRONLY or O_CREAT or O_TRUNC or O_CLOEXEC, newMode.Mode
    )
    if fd < 0:
      return
        Result[(), string].err("cannot open for writing: " & $posix.strerror(errno))
    let wr =
      if sync:
        writeFdAndFsync(fd, content)
      else:
        writeFd(fd, content)
    # Some file systems report a failed write only here.
    let closed = posix.close(fd)
    if wr.isErr:
      return wr
    if closed != 0 and errno != EINTR:
      return Result[(), string].err("cannot write: " & $posix.strerror(errno))
  else:
    try:
      writeFile(path, content)
    except CatchableError as e:
      return Result[(), string].err(e.msg)

  Result[(), string].ok ()

when defined(posix):
  proc writeTempExclusive*(
      dir: string, base: string, content: string, tmpPath: var string, sync = true
  ): Result[(), string] =
    ## Same-dir temp via mkstemp (kernel-random, O_EXCL). A planted symlink
    ## cannot redirect the write. On error no temp file remains.
    var tmpl = TmpPrefix & base & ".XXXXXX"
    if dir.len > 0:
      # Not `/`, which drops a `..` by name, past a linked directory.
      tmpl = dir & DirSep & tmpl
    let fd = posix.mkstemp(tmpl.cstring)
    if fd < 0:
      let e = errno
      return
        Result[(), string].err("cannot create temporary file: " & $posix.strerror(e))
    tmpPath = tmpl

    var wr =
      if sync:
        writeFdAndFsync(fd, content)
      else:
        writeFd(fd, content)
    # Some file systems report a failed write only here.
    if posix.close(fd) != 0 and errno != EINTR and wr.isOk:
      wr = Result[(), string].err("cannot write: " & $posix.strerror(errno))
    if wr.isErr:
      try:
        removeFile(tmpPath)
      except CatchableError:
        discard
      return wr

    Result[(), string].ok ()

else:
  proc writeTempExclusive*(
      dir: string, base: string, content: string, tmpPath: var string, sync = true
  ): Result[(), string] =
    ## Non-POSIX fallback: predictable name without O_EXCL, so a planted
    ## symlink could redirect the write in shared directories. moe targets
    ## POSIX and this mirrors the killProcessGroup stance: documented
    ## limitation on other platforms.
    inc tmpCounter
    tmpPath = dir / (TmpPrefix & base & "." & $tmpCounter)
    let wr = writeTruncated(tmpPath, content, sync = sync)
    if wr.isErr:
      try:
        removeFile(tmpPath)
      except CatchableError:
        discard
      return wr
    Result[(), string].ok ()

proc fsyncDir*(dir: string): bool =
  ## fsync a directory so a preceding rename is durable across power loss.
  ## No-op on non-POSIX platforms.
  when defined(posix):
    let d = if dir.len == 0: "." else: dir
    let fd = posix.open(d.cstring, O_RDONLY)
    if fd < 0:
      return false
    let rc = fsync(fd)
    discard posix.close(fd)
    rc == 0
  else:
    true

proc restoreOwner(path: string, cls: TargetClass) =
  ## Best-effort chown to the original uid/gid. Non-root usually cannot chown
  ## and that is not an error condition — permission failures are silent.
  when defined(posix):
    if chown(path.cstring, cls.uid, cls.gid) != 0:
      let e = errno
      if e != EPERM and e != EACCES:
        logWarn("buffer", "atomic write: chown failed on " & path)

proc createExclusively*(
    path: string, content: string, newMode = 0o666
): Result[(), string] =
  ## Create `path` with `content`; fail if it already exists (O_EXCL).
  when defined(posix):
    let fd = posix.open(path.cstring, O_WRONLY or O_CREAT or O_EXCL, newMode.Mode)
    if fd < 0:
      let e = errno
      if e == EEXIST:
        return Result[(), string].err(FileAppearedErrorMsg)
      return Result[(), string].err("cannot create: " & $strerror(e))
    let wr = writeFdAndFsync(fd, content)
    discard posix.close(fd)
    if wr.isErr:
      try:
        removeFile(path)
      except CatchableError:
        discard
      return wr
    Result[(), string].ok ()
  else:
    # No O_EXCL outside POSIX; check-then-create only.
    if fileExists(path) or symlinkExists(path):
      return Result[(), string].err(FileAppearedErrorMsg)
    writeTruncated(path, content)

proc writeNewFile(
    path: string, content: string, refuseIfAppeared: bool, newMode: int
): Result[(), string] =
  ## Create-a-new-file path. No rename gain (nothing to swap), but still
  ## fsync file + parent dir so the new inode is durable.
  let wr =
    if refuseIfAppeared:
      createExclusively(path, content, newMode)
    else:
      # Forced overwrite; existing file may go.
      writeTruncated(path, content, newMode)
  if wr.isErr:
    return wr
  if not fsyncDir(path.parentDir):
    logWarn("buffer", "atomic write: fsync(dir) failed for " & path)

  Result[(), string].ok ()

when defined(posix):
  proc copyFd(src, dst: cint): Result[(), string] =
    ## Copy the rest of `src` to `dst`. Leaves both open.
    var chunk = newString(CopyChunkSize)
    while true:
      let n = posix.read(src, addr chunk[0], chunk.len)
      if n < 0:
        let e = errno
        if e == EINTR:
          continue
        return Result[(), string].err("cannot read: " & $posix.strerror(e))
      if n == 0:
        return Result[(), string].ok ()
      let wr = writeFd(dst, chunk.toOpenArray(0, n - 1))
      if wr.isErr:
        return wr

  proc mayHaveAcl(fd: cint): bool =
    ## True unless `fd` is known to have no POSIX ACL.
    when defined(linux):
      fgetxattr(fd, AclXattr, nil, 0) >= 0 or
        (errno != ENODATA and errno != EOPNOTSUPP and errno != ENOSYS)
    else:
      false

  proc copyAccess(src, dst: cint): Result[(), string] =
    ## Give `dst` the group and mode of `src`. When the group cannot be given,
    ## group and others get only what both had, so nobody gains access.
    if mayHaveAcl(src) or mayHaveAcl(dst):
      # The group bits are the ACL mask, not the group's rights. `dst` can
      # inherit an ACL from its directory. Leave it to its owner alone.
      return Result[(), string].ok ()
    var st: Stat
    if fstat(src, st) != 0:
      return Result[(), string].err("cannot stat: " & $posix.strerror(errno))
    var mode = st.st_mode.int and 0o777
    if fchown(dst, cast[Uid](-1), st.st_gid) != 0:
      let shared = (mode shr 3) and mode and 0o7
      mode = (mode and 0o700) or (shared shl 3) or shared
    if fchmod(dst, mode.Mode) != 0:
      return Result[(), string].err("cannot chmod: " & $posix.strerror(errno))
    Result[(), string].ok ()

  proc fallbackBackupTemplate(path: string): string =
    ## `<path>.XXXXXX~` for mkstemps, with the file name cut to fit the limit.
    const Suffix = ".XXXXXX" & BackupSuffix
    let nameLen = path.extractFilename.len
    var keep = min(nameLen, MaxNameBytes - Suffix.len)
    if keep < nameLen:
      # Do not cut inside a UTF-8 character: some file systems refuse that.
      let start = path.len - nameLen
      while keep > 0 and (path[start + keep].ord and 0xC0) == 0x80:
        dec keep
    path[0 ..< path.len - nameLen + keep] & Suffix

  proc openBackup(path: string, backup: var string): cint =
    ## Create `<path>~`, or `<path>.XXXXXX~` when that is taken or too long.
    ## O_EXCL also refuses a symlink, so the copy cannot land in its target.
    backup = path & BackupSuffix
    result = posix.open(backup.cstring, O_WRONLY or O_CREAT or O_EXCL, 0o600.Mode)
    if result < 0 and (errno == EEXIST or errno == ENAMETOOLONG):
      backup = fallbackBackupTemplate(path)
      result = posix.mkstemps(backup.cstring, BackupSuffix.len)

  proc createBackup(path: string): Result[string, string] =
    ## Copy `path` to a backup name nothing uses yet and return that name.
    ## Whatever is already at `<path>~` belongs to the user and is not touched.
    ## An error names neither file.
    let src = posix.open(path.cstring, O_RDONLY)
    if src < 0:
      return Result[string, string].err(
        "cannot create backup: cannot read the file: " & $posix.strerror(errno)
      )
    defer:
      discard posix.close(src)

    var backup: string
    let dst = openBackup(path, backup)
    # Beside a link, not its target: the two directories may differ.
    const Failed = "cannot create a backup beside it: "
    if dst < 0:
      return Result[string, string].err(Failed & $posix.strerror(errno))
    var copied = copyFd(src, dst)
    if copied.isOk:
      copied = fsyncFd(dst)
    if copied.isOk:
      # Not fatal: the backup stays readable by its owner alone.
      let access = copyAccess(src, dst)
      if access.isErr:
        logWarn("buffer", "atomic write: " & access.error & ": " & backup)
    discard posix.close(dst)
    if copied.isErr:
      try:
        removeFile(backup)
      except CatchableError:
        discard
      return Result[string, string].err(Failed & copied.error)
    Result[string, string].ok(backup)

  proc rewriteFrom(backup, path: string): bool =
    ## Overwrite `path` with `backup` and fsync it.
    let src = posix.open(backup.cstring, O_RDONLY)
    if src < 0:
      return false
    defer:
      discard posix.close(src)

    var dst = posix.open(path.cstring, O_WRONLY)
    if dst < 0:
      # The failed write could not open it either; the caller compares.
      dst = posix.open(path.cstring, O_RDONLY)
      if dst < 0:
        return false
      result = fsyncFd(dst).isOk
    else:
      # Rewritten even when it reads back the same: a failed fsync leaves pages
      # that look written but may never reach the disk.
      let copied = copyFd(src, dst).isOk
      # Cut even after a partial copy, so no tail of the failed write remains.
      let cut = ftruncate(dst, lseek(dst, 0, SEEK_CUR)) == 0
      result = copied and cut and fsyncFd(dst).isOk
    discard posix.close(dst)

else:
  proc createBackup(path: string): Result[string, string] =
    ## No O_EXCL outside POSIX; check-then-create only.
    var
      backup = path & BackupSuffix
      n = 0
    while fileExists(backup) or dirExists(backup) or symlinkExists(backup):
      inc n
      backup = path & "." & $n & BackupSuffix
    try:
      copyFile(path, backup)
      setFilePermissions(backup, getFilePermissions(path))
    except CatchableError as e:
      return Result[string, string].err("cannot create a backup beside it: " & e.msg)
    Result[string, string].ok(backup)

  proc rewriteFrom(backup, path: string): bool =
    try:
      copyFile(backup, path)
      true
    except CatchableError:
      false

proc restoreFromBackup(path: string, backup: string): bool =
  ## Put the pre-save content back after a failed write. True only when `path`
  ## holds it durably, so the backup is no longer needed.
  try:
    rewriteFrom(backup, path) and sameFileContent(backup, path)
  except CatchableError:
    false

proc writeInPlace(path: string, content: string): Result[(), string] =
  ## Vim `bkc=yes` + `writebackup`: copy current content to a backup, write
  ## in place, fsync, drop backup on success. Preserves hardlinks and the
  ## symlink target since neither the inode nor the link itself is replaced.
  let expected = snapshotTarget(path)
  let expectedCls = classifyTarget(path)
  if expected.isNone:
    return Result[(), string].err(TargetChangedErrorMsg)
  # copy — not rename — so hardlinks stay linked and symlinks stay pointing at
  # the same target.
  let created = createBackup(path)
  if created.isErr:
    return Result[(), string].err(created.error)
  let backup = created.get

  if writeTargetMoved(expected, expectedCls, path):
    # Target changed after the strategy was chosen; drop the backup of the new content.
    try:
      removeFile(backup)
    except CatchableError:
      discard
    return Result[(), string].err(TargetChangedErrorMsg)

  let wr = writeTruncated(path, content)
  if wr.isErr:
    # Keep the backup only while it is the sole good copy.
    if not restoreFromBackup(path, backup):
      logError(
        "buffer",
        "atomic write: recovery failed for " & path & "; its content is in " & backup,
      )
      return
        Result[(), string].err(wr.error & "; the previous content is kept in " & backup)
    try:
      removeFile(backup)
    except CatchableError:
      logWarn("buffer", "atomic write: could not remove backup " & backup)
    return wr

  if not fsyncDir(path.parentDir):
    logWarn("buffer", "atomic write: fsync(dir) failed for " & path)

  try:
    removeFile(backup)
  except CatchableError:
    logWarn("buffer", "atomic write: could not remove backup " & backup)

  Result[(), string].ok ()

proc writeTempRename(
    path: string, content: string, cls: TargetClass
): Result[(), string] =
  ## Vim `bkc=no`: write same-dir temp with restored mode/owner, then rename
  ## over the target. Rename is atomic on POSIX within a filesystem.
  let expected = snapshotTarget(path)
  let expectedCls = classifyTarget(path)
  if expected.isNone:
    return Result[(), string].err(TargetChangedErrorMsg)
  let dir = if path.parentDir.len == 0: "." else: path.parentDir
  let base = path.extractFilename
  var tmp: string
  let wr = writeTempExclusive(dir, base, content, tmp)
  if wr.isErr:
    return wr

  try:
    setFilePermissions(tmp, cls.permissions)
  except CatchableError as e:
    logWarn("buffer", "atomic write: chmod failed on tmp " & tmp & ": " & e.msg)
  restoreOwner(tmp, cls)

  if writeTargetMoved(expected, expectedCls, path):
    # Target changed after the strategy was chosen. classifyTarget also catches
    # chmod/chown/hardlink, which the byte snapshot cannot.
    try:
      removeFile(tmp)
    except CatchableError:
      discard
    return Result[(), string].err(TargetChangedErrorMsg)

  try:
    # Older Nim (2.2.4) infers `Exception` for moveFile; it raises only OS and
    # I/O errors.
    {.cast(raises: [CatchableError]).}:
      moveFile(tmp, path)
  except OSError as e:
    try:
      removeFile(tmp)
    except CatchableError:
      discard
    return Result[(), string].err("rename failed: " & e.osErrorText)
  except CatchableError as e:
    try:
      removeFile(tmp)
    except CatchableError:
      discard
    return Result[(), string].err("rename failed: " & e.osErrorText)

  if not fsyncDir(path.parentDir):
    logWarn("buffer", "atomic write: fsync(dir) failed for " & path)

  Result[(), string].ok ()

proc writeAtomic*(
    path: string, content: string, premise = wpOverwrite, newMode = 0o666
): Result[(), string] =
  ## Save `content` to `path` with crash/power-loss resistance. Picks the
  ## write strategy per Vim `bkc=auto`:
  ##   - No existing file → exclusive create + fsync + fsync(dir).
  ##   - Symlink or hardlinked → in-place with a backup beside it.
  ##   - Otherwise → same-dir temp + rename with permissions/owner restore.
  ##
  ## `premise` is what the gate approved and must be passed explicitly;
  ## omitting it is overwrite of an existing file, not "nothing was there".
  ## `newMode`, less the umask, is for a file this creates.
  ## An error does not name `path`.
  let cls = classifyTarget(path)
  case premise
  of wpForce:
    if not cls.exists:
      return writeNewFile(path, content, refuseIfAppeared = false, newMode)
  of wpCreateExclusive:
    if cls.exists:
      return Result[(), string].err(FileAppearedErrorMsg)
    return writeNewFile(path, content, refuseIfAppeared = true, newMode)
  of wpOverwrite:
    if not cls.exists:
      return writeNewFile(path, content, refuseIfAppeared = true, newMode)
  if cls.isSymlink or cls.linkCount > 1:
    return writeInPlace(path, content)
  writeTempRename(path, content, cls)
