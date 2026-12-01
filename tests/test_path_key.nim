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

import std/[options, os, unittest]

import pkg/results

import moepkg/[buffer, path_key]

suite "path_key - pathKey":
  test "An empty path has no key":
    check pathKey("") == ""

  test "A relative path resolves against the current directory":
    check pathKey("a.txt") == getCurrentDir() / "a.txt"

  test "Redundant components are collapsed":
    # Built by hand rather than with `/`, which collapses them as it joins.
    let want = getTempDir() / "a.txt"
    check pathKey(getTempDir() & "." & $DirSep & "a.txt") == want
    check pathKey(getTempDir() & "sub" & $DirSep & ".." & $DirSep & "a.txt") == want

  test "A leading tilde is expanded":
    check pathKey("~" & $DirSep & "a.txt") == getHomeDir() / "a.txt"
    check pathKey("~") == normalizedPath(getHomeDir())

  test "A tilde inside a path is a plain directory name":
    check pathKey(getTempDir() / "~" / "a.txt") == getTempDir() / "~" / "a.txt"

  test "An absolute path is already its own key":
    let key = pathKey(getTempDir() / "a.txt")
    check pathKey(key) == key

suite "path_key - samePath":
  test "Two spellings of one file match":
    check samePath(getTempDir() / "a.txt", getTempDir() & "." & $DirSep & "a.txt")

  test "A tilde path and its expansion name one file":
    check samePath("~" & $DirSep & "a.txt", getHomeDir() / "a.txt")

  test "Different files do not match":
    check not samePath(getTempDir() / "a.txt", getTempDir() / "b.txt")

  test "An empty path matches nothing, including another empty one":
    check not samePath("", getTempDir() / "a.txt")
    check not samePath(getTempDir() / "a.txt", "")
    check not samePath("", "")

suite "path_key - sameFileEntity":
  test "An alias and its target are one entity":
    when defined(posix):
      let dir = getTempDir() / "moe_test_entity"
      createDir(dir)
      let real = dir / "real.txt"
      let link = dir / "link.txt"
      writeFile(real, "hello")
      createSymlink(real, link)
      defer:
        removeFile(link)
        removeFile(real)
        removeDir(dir)

      check sameFileEntity(real, link)
      check sameFileEntity(link, real)
    else:
      skip()

  test "Different files are not one entity":
    let dir = getTempDir() / "moe_test_entity_two"
    createDir(dir)
    let a = dir / "a.txt"
    let b = dir / "b.txt"
    writeFile(a, "hello")
    writeFile(b, "hello")
    defer:
      removeFile(a)
      removeFile(b)
      removeDir(dir)

    check not sameFileEntity(a, b)

  test "Unresolvable paths never match, even each other":
    let missing = getTempDir() / "moe_test_entity_missing.txt"
    removeFile(missing)
    let dir = getTempDir() / "moe_test_entity_dir"
    createDir(dir)
    defer:
      removeDir(dir)

    check not sameFileEntity(missing, missing)
    check not sameFileEntity(missing, dir)
    check not sameFileEntity(dir, missing)

proc named(path: string): Option[FullName] =
  some(storedFullName(path))

suite "path_key - fullName":
  let root = expandFilename(getTempDir()) / "moe_test_full_name"

  setup:
    removeDir(root)
    createDir(root / "proj")
    createDir(root / "other" / "dir")
    createSymlink(root / "other" / "dir", root / "proj" / "link")

  teardown:
    removeDir(root)

  test "An empty path has no full name":
    check fullName("").isNone

  test "A relative path resolves against the current directory":
    check fullName("a.txt") == named(getCurrentDir() / "a.txt")

  test "A relative path resolves against the directory given":
    check fullName("a.txt", root / "proj") == named(root / "proj" / "a.txt")
    check fullName("a.txt", "").isNone
    check fullName(root / "proj" / "a.txt", "") == named(root / "proj" / "a.txt")

  test "A tilde is a name like any other":
    check fullName("~" & $DirSep & "a.txt", root) == named(root / "~" / "a.txt")

  test "`..` goes up from where a symlinked directory leads":
    let sep = $DirSep
    check fullName(root / "proj" / "link" & sep & ".." & sep & "x.txt") ==
      named(root / "other" / "x.txt")

  test "A relative `..` goes up from where a symlinked directory leads":
    let start = getCurrentDir()
    setCurrentDir(root / "proj")
    defer:
      setCurrentDir(start)
    let sep = $DirSep
    check fullName("link" & sep & ".." & sep & "x.txt") ==
      named(root / "other" / "x.txt")

  test "A symlinked directory is followed, the file itself is not":
    createSymlink(root / "proj" / "a.txt", root / "proj" / "b.txt")
    check fullName(root / "proj" / "link" / "b.txt") ==
      named(root / "other" / "dir" / "b.txt")
    check fullName(root / "proj" / "b.txt") == named(root / "proj" / "b.txt")

  test "Directories that do not exist yet are taken as written":
    let sep = $DirSep
    check fullName(root / "new" / "sub" & sep & ".." & sep & "a.txt") ==
      named(root / "new" / "a.txt")

  test "A relative path has none once the current directory is gone":
    let start = getCurrentDir()
    createDir(root / "gone")
    setCurrentDir(root / "gone")
    removeDir(root / "gone")
    defer:
      setCurrentDir(start)
    check fullName("a.txt").isNone
    check fullName(root / "proj" / "a.txt") == named(root / "proj" / "a.txt")

  test "A buffer read through a directory named ~ is named the file it read":
    let start = getCurrentDir()
    createDir(root / "~")
    writeFile(root / "~" / "notes.txt", "x")
    setCurrentDir(root)
    defer:
      setCurrentDir(start)
    let buf = newTextBuffer()
    check buf.loadFile("~" & $DirSep & "notes.txt").isOk
    check buf.fullPath == named(root / "~" / "notes.txt")
    check buf.bufferName == some("~" & $DirSep & "notes.txt")

suite "path_key - shortenedName":
  test "A path under the directory is relative to it":
    check shortenedName("/a/b/c.txt", "/a") == "b/c.txt"
    check shortenedName("/a/b/c.txt", "/a/") == "b/c.txt"

  test "A path elsewhere stays full, never `../`":
    check shortenedName("/a/b/c.txt", "/a/x") == "/a/b/c.txt"
    check shortenedName("/ab/c.txt", "/a") == "/ab/c.txt"

  test "The directory itself is not shortened to nothing":
    check shortenedName("/a", "/a") == "/a"

  test "Under the root directory the name stays full":
    check shortenedName("/etc/hosts", "/") == "/etc/hosts"

suite "buffer - the file a buffer holds, through a symlinked directory":
  let root = expandFilename(getTempDir()) / "moe_test_holds_file"

  setup:
    removeDir(root)
    createDir(root / "proj")
    createDir(root / "other" / "dir")
    createSymlink(root / "other" / "dir", root / "proj" / "link")
    writeFile(root / "proj" / "x.txt", "proj")
    writeFile(root / "other" / "x.txt", "other")

  teardown:
    removeDir(root)

  test "`..` after a symlinked directory names the file it leads to":
    let buf = newTextBuffer("", some(root / "proj" / "x.txt"))
    let sep = $DirSep
    let viaLink = root / "proj" / "link" & sep & ".." & sep & "x.txt"

    check not buf.bufferHoldsFile(viaLink)
    check indexOfBufferHoldingPath([buf], viaLink) == -1
    check buf.bufferHoldsFile(root / "proj" / "x.txt")

  test "A buffer named through the link holds the file it leads to":
    let buf = newTextBuffer("", some(root / "proj" / "link" / "a.txt"))

    check buf.fullPathString == root / "other" / "dir" / "a.txt"
    check buf.bufferName == some(root / "proj" / "link" / "a.txt")
    check buf.bufferHoldsFile(root / "other" / "dir" / "a.txt")

  test "A relative name with the current directory gone names nothing":
    let start = getCurrentDir()
    createDir(root / "gone")
    setCurrentDir(root / "gone")
    removeDir(root / "gone")
    defer:
      setCurrentDir(start)
    let buf = newTextBuffer("", some("a.txt"))

    check buf.fullPath.isNone
    check buf.bufferName.isNone
