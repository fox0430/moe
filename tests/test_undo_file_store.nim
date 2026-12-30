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

## Where undofiles go and how they are written and read.

import std/[sequtils, unittest, os, strutils]
# Its `$` has side effects, which the `error` of a Result with a stamp may not.
import std/times except `$`

import pkg/results

import ../src/moepkg/[buffer, private_file, undo_file_store, undo_file_format]
from ../src/moepkg/config_dir import absoluteHomeDir

when defined(posix):
  import std/posix

proc scratchDir(name: string): string =
  result = getTempDir() / "moe_undo_store_test" / name
  removeDir(result)
  createDir(result)

suite "Undo file store - names":
  test "the path's separators turn into %":
    when not defined(windows):
      check undoFileName("/home/u/a.txt") == "%home%u%a.txt"

  test "a path too long for a name is named by its hash":
    let name = undoFileName("/" & repeat("d/", 200) & "a.txt")
    check name.len <= 143
    check name.startsWith("%moe%")
    when not defined(windows):
      # 143 is all eCryptfs takes.
      check undoFileName("/" & repeat("d", 142)) == "%" & repeat("d", 142)
      check undoFileName("/" & repeat("d", 143)).startsWith("%moe%")

  test "a path with a % does not share a name with another":
    when not defined(windows):
      check undoFileName("/d/a%b") != undoFileName("/d/a/b")
      check undoFileName("/a/%b") != undoFileName("/a%/b")
      check undoFileName("/d/a%b").startsWith("%moe%")

  test "the default directory is the state one":
    when not defined(windows):
      let saved = getEnv("XDG_STATE_HOME")
      putEnv("XDG_STATE_HOME", "/somewhere/state")
      check defaultUndoDir() == "/somewhere/state/moe/undo"
      # Relative is ignored, as the XDG spec says.
      putEnv("XDG_STATE_HOME", "relative")
      check defaultUndoDir() == getHomeDir() / ".local" / "state" / "moe" / "undo"
      # Nor does a relative HOME make it one of the current directory.
      let home = getEnv("HOME")
      putEnv("HOME", ".")
      check defaultUndoDir().isAbsolute
      putEnv("HOME", home)
      putEnv("XDG_STATE_HOME", saved)

  test "a relative directory is taken from the config's":
    when not defined(windows):
      check expandUndoDir("undo", "/home/u/.config/moe") == "/home/u/.config/moe/undo"
      check expandUndoDir("../undo", "/home/u/.config/moe") == "/home/u/.config/undo"
      check expandUndoDir("/var/undo", "/home/u/.config/moe") == "/var/undo"
      check expandUndoDir("~/undo", "/etc") == getHomeDir() / "undo"
      check expandUndoDir("", "/etc") == defaultUndoDir()

  test "a relative HOME does not put ~ under the config's directory":
    when defined(posix):
      let home = getEnv("HOME")
      putEnv("HOME", ".")
      defer:
        putEnv("HOME", home)
      check expandUndoDir("~/undo", "/etc") == absoluteHomeDir() / "undo"
      check expandUndoDir("~", "/etc") == absoluteHomeDir()
      # Not a home: a directory of that name.
      check expandUndoDir("~undo", "/etc") == "/etc/~undo"

  test "a write gives the stamp of the very file it wrote":
    let path = scratchDir("stamp") / "f"
    let first = writeUndoFile(path, UndoFileMagic & "1")
    check first.isOk
    check first.get == captureFileStamp(path)
    # One of the same size that took its place is another.
    let second = writeUndoFile(path, UndoFileMagic & "2")
    check second.isOk
    check second.get == captureFileStamp(path)
    check first.get != second.get

  test "a link in the last part is resolved":
    when defined(posix):
      let dir = scratchDir("resolve")
      writeFile(dir / "real.txt", "x")
      createSymlink(dir / "real.txt", dir / "link.txt")
      check undoFilePath("/u", dir / "link.txt") == undoFilePath("/u", dir / "real.txt")

suite "Undo file store - writing and reading":
  test "written, it reads back, the user's alone":
    let dir = scratchDir("rw") / "made" / "here"
    let path = dir / "f"
    let data = UndoFileMagic & "rest"
    check writeUndoFile(path, data).isOk
    check readUndoFile(path, 1 shl 20).get == data
    when defined(posix):
      check getFilePermissions(path) == {fpUserRead, fpUserWrite}
      check getFilePermissions(dir) == {fpUserRead, fpUserWrite, fpUserExec}

  test "a name as long as a name may be is written":
    let path = scratchDir("longname") / repeat("n", 255)
    check writeUndoFile(path, UndoFileMagic & "x").isOk
    check fileExists(path)

  test "root leaves a user's directory alone":
    check leavesToOwner(user = 0, owner = 1000)
    check not leavesToOwner(user = 0, owner = 0)
    check not leavesToOwner(user = 1000, owner = 0)
    check leavesToOwner(user = 0, owner = 65534)

  test "another user's file is not replaced":
    when defined(posix):
      if geteuid() != 0:
        # Refused for its owner, before anything is tried.
        check writeUndoFile("/etc/passwd", UndoFileMagic).error.issue == uwiNotOwner

  test "another user's file that may not be read is told apart":
    when defined(posix):
      if geteuid() != 0:
        # macOS has the second.
        for path in ["/etc/shadow", "/etc/master.passwd"]:
          if fileExists(path):
            check readUndoFile(path, 1 shl 20).error.issue == uriNotOwner

  test "a file of the user's own that may not be read is named":
    when defined(posix):
      if geteuid() != 0:
        let path = scratchDir("unreadable") / "f"
        writeFile(path, UndoFileMagic)
        setFilePermissions(path, {})
        let r = readUndoFile(path, 1 shl 20)
        check r.error.issue == uriFailed
        check path notin r.error.msg

  test "a file that is not an undofile is not replaced":
    let dir = scratchDir("foreign")
    let path = dir / "f"
    writeFile(path, "the user's own file")
    let wrote = writeUndoFile(path, UndoFileMagic & "x")
    check wrote.isErr
    check wrote.error.issue == uwiNotUndoFile
    check readFile(path) == "the user's own file"

  test "an undofile is replaced":
    let dir = scratchDir("own")
    let path = dir / "f"
    check writeUndoFile(path, UndoFileMagic & "1").isOk
    check writeUndoFile(path, UndoFileMagic & "2").isOk
    check readFile(path) == UndoFileMagic & "2"

  test "one that is to stay is not replaced":
    let dir = scratchDir("kept")
    let path = dir / "f"
    check writeUndoFile(path, UndoFileMagic & "1").isOk
    let wrote = writeUndoFile(
      path,
      UndoFileMagic & "2",
      proc(): bool =
        true,
    )
    check wrote.isErr
    check wrote.error.issue == uwiKept
    check readFile(path) == UndoFileMagic & "1"
    check toSeq(walkDir(dir)).len == 1

  test "a link is replaced, not what it points to":
    when defined(posix):
      let dir = scratchDir("link")
      writeFile(dir / "target", "keep")
      createSymlink(dir / "target", dir / "f")
      check writeUndoFile(dir / "f", UndoFileMagic & "x").isOk
      check readFile(dir / "target") == "keep"
      check not symlinkExists(dir / "f")
      check readFile(dir / "f") == UndoFileMagic & "x"

  test "a link is not read through":
    when defined(posix):
      let dir = scratchDir("readlink")
      writeFile(dir / "target", UndoFileMagic & "x")
      createSymlink(dir / "target", dir / "f")
      let r = readUndoFile(dir / "f", 1 shl 20)
      check r.isErr
      check r.error.issue == uriNotRegular

  test "a FIFO is not read, nor does it stop the read":
    when defined(posix):
      let dir = scratchDir("fifo")
      check mkfifo(cstring(dir / "f"), 0o600) == 0
      let r = readUndoFile(dir / "f", 1 shl 20)
      check r.isErr
      check r.error.issue == uriNotRegular
      check writeUndoFile(dir / "f", UndoFileMagic).isErr

  test "too large is not read":
    let dir = scratchDir("large")
    check writeUndoFile(dir / "f", UndoFileMagic & repeat('x', 100)).isOk
    let r = readUndoFile(dir / "f", 50)
    check r.isErr
    check r.error.issue == uriTooLarge

  test "the head of a file is read however large it is":
    let dir = scratchDir("head")
    let data = UndoFileMagic & repeat('x', 200_000)
    check writeUndoFile(dir / "f", data).isOk
    let r = readUndoFileHead(dir / "f")
    check r.isOk
    check r.get.len < data.len
    check data.startsWith(r.get)

  test "missing is told apart":
    let r = readUndoFile(scratchDir("missing") / "f", 50)
    check r.isErr
    check r.error.issue == uriMissing

  test "a temporary file a crash left goes, another moe's stays":
    let dir = scratchDir("tmp")
    let stale = dir / ".moe.tmp.f.AAAAAA"
    let fresh = dir / ".moe.tmp.f.BBBBBB"
    writeFile(stale, "x")
    writeFile(fresh, "x")
    setLastModificationTime(stale, getTime() - initDuration(hours = 2))
    check writeUndoFile(dir / "f", UndoFileMagic).isOk
    check not fileExists(stale)
    check fileExists(fresh)
