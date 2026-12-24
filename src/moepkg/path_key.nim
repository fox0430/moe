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

## Three names for a path, used in different questions:
##
##   - Given: as typed, a buffer's `bufferName` for display and for hook
##     filters to match too. Never says which file.
##   - Full (`fullName`, a `FullName`): absolute, directories followed through
##     symlinks, as Vim's b_ffname. A buffer's `fullPath`, and every key made
##     from it: persisted state, the LSP URI, a recovery manifest. A path from
##     outside is made full once where it comes in, then compared as is.
##     `pathKey` only normalizes spelling and never says which file.
##   - Entity (`fileEntityId` / `sameFileEntity`): the file a path resolves to
##     (device + inode, following symlinks).
##
## "Is this the same file?" is the full name or the entity: the entity catches
## a symlinked last component and hard links, the full name a file not there
## yet. Never the given name.

import std/[hashes, options, os, strutils]

type
  FullName* = distinct string
    ## A name `fullName` made. Every "which file?" key takes one, so a name
    ## as given, or one made absolute some other way, cannot pass for it.

  FileEntityId* = tuple[dev: uint64, ino: uint64]
    ## Device + inode the path resolves to. Same entity = one file.

proc `$`*(n: FullName): string {.borrow.}
proc `==`*(a, b: FullName): bool {.borrow.}
proc `<`*(a, b: FullName): bool {.borrow.}
proc hash*(n: FullName): Hash {.borrow.}
proc len*(n: FullName): int {.borrow.}

proc storedFullName*(name: string): FullName =
  ## A name a record written as full keeps; nothing else makes one this way.
  FullName(name)

proc currentDir*(): string {.raises: [].} =
  ## The current directory, or "" when it has been removed, which
  ## `getCurrentDir` raises for.
  try:
    getCurrentDir()
  except OSError:
    ""

proc absoluteName*(path: string): string {.raises: [].} =
  ## `path` from the current directory, or as it is when that has been removed.
  ## `absolutePath` raises then, even for a `path` already absolute.
  if path.isAbsolute:
    return path
  let cwd = currentDir()
  if cwd.len == 0:
    path
  else:
    cwd / path

proc pathKey*(path: string): string {.raises: [].} =
  ## Tilde-expanded, absolute, normalized form of `path`. Never raises.
  if path.len == 0:
    return ""
  normalizedPath(absoluteName(expandTilde(path)))

proc fullName*(path, cwd: string): Option[FullName] {.raises: [].} =
  ## As Vim's fix_fname: absolute against `cwd`, with the directories followed
  ## through symlinks, so `..` is taken where a symlink leads, and the last
  ## component kept. A `~` is a name like any other: expanding it is for
  ## whoever read the path from the user. None when a relative `path` has no
  ## `cwd` to go by.
  if path.len == 0:
    return none(FullName)
  var abs = path
  if not abs.isAbsolute:
    if cwd.len == 0:
      return none(FullName)
    abs = cwd & DirSep & abs
  when defined(windows):
    some(FullName(normalizedPath(abs)))
  else:
    var parts = abs.split(DirSep)
    var last = ""
    if parts[^1] notin ["", ".", ".."]:
      last = parts.pop()
    var resolved = "/"
    for part in parts:
      case part
      of "", ".":
        discard
      of "..":
        if resolved != "/":
          resolved = resolved.parentDir
      else:
        let next = resolved / part
        resolved =
          if symlinkExists(next) and dirExists(next):
            try:
              expandFilename(next)
            except OSError:
              next
          else:
            next
    some(
      FullName(
        if last.len == 0:
          resolved
        else:
          resolved / last
      )
    )

proc fullName*(path: string): Option[FullName] {.raises: [].} =
  ## `fullName` against the current directory.
  fullName(path, currentDir())

proc shortenedName*(fullPath, dir: string): string {.raises: [].} =
  ## As Vim's shorten_fname: `fullPath` relative to `dir` when it lies under
  ## it, else `fullPath`; never `../`.
  if dir.len == 0 or dir == $DirSep:
    return fullPath
  let base =
    if dir.endsWith(DirSep):
      dir
    else:
      dir & DirSep
  let under =
    when defined(windows) or defined(macosx):
      fullPath.len > base.len and cmpIgnoreCase(fullPath[0 ..< base.len], base) == 0
    else:
      fullPath.len > base.len and fullPath.startsWith(base)
  if under:
    fullPath[base.len .. ^1]
  else:
    fullPath

proc samePath*(a, b: string): bool {.raises: [].} =
  ## Canonicalized spelling equality. Empty paths match nothing.
  if a.len == 0 or b.len == 0:
    return false
  pathKey(a) == pathKey(b)

proc fileEntityId*(path: string): Option[FileEntityId] {.raises: [].} =
  ## File identity `path` resolves to, or none. Follows symlinks.
  if path.len == 0:
    return none(FileEntityId)
  try:
    let info = getFileInfo(path, followSymlink = true)
    if info.kind notin {pcFile, pcLinkToFile}:
      return none(FileEntityId)
    some((dev: info.id.device.uint64, ino: info.id.file.uint64))
  except CatchableError:
    none(FileEntityId)

proc sameFileEntity*(a, b: string): bool {.raises: [].} =
  ## True only when both paths resolve to the same entity. Failures never match.
  if a.len == 0 or b.len == 0:
    return false
  let ida = fileEntityId(a)
  let idb = fileEntityId(b)
  ida.isSome and idb.isSome and ida.get == idb.get
