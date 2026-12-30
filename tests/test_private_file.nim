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

## moe's own files: for the user alone, and never written by root in a user's
## directory.

import std/[algorithm, os, strutils, tables, unittest]
import std/times except `$`

import pkg/results

import ../src/moepkg/[config, config_loader, editor, path_key]
import ../src/moepkg/[persist, private_file, search_utils, types]

when defined(posix):
  import std/posix

  var RLIMIT_FSIZE {.importc, header: "<sys/resource.h>".}: cint

  const
    UserFile = {fpUserRead, fpUserWrite}
    UserDir = {fpUserRead, fpUserWrite, fpUserExec}
    Shared = {fpUserRead, fpUserWrite, fpGroupRead, fpOthersRead}

  let scratch = getTempDir() / "moe_private_file_test_" & $getCurrentProcessId()

  proc freshState(): string =
    ## An empty state home; moe's directory in it is not made yet.
    removeDir(scratch)
    createDir(scratch)
    putEnv("XDG_STATE_HOME", scratch)
    putEnv("XDG_CACHE_HOME", scratch / "cache")
    scratch / "moe"

  proc saveAll(): seq[string] =
    ## Save one of each; the errors.
    template note(r: untyped) =
      let res = r
      if res.isErr:
        result.add $res.error

    note saveCommandHistory(@["w"])
    note saveSearchHistory(@["foo"])
    note saveLastSearch(LastSearch(pattern: "foo"))
    note updateCursorPositions(
      {storedFullName("/a"): CursorPositionEntry(line: 1, column: 1)}.toTable
    )
    note updateBookmarks({storedFullName("/a"): @[1]}.toTable)

  const Names = [
    "command_history", "search_history", "last_search", "cursor_positions.json",
    "bookmarks.json",
  ]

  suite "Private files":
    teardown:
      removeDir(scratch)

    test "made for the user alone, whatever the umask":
      let dir = freshState()
      let old = umask(0)
      let errors = saveAll()
      discard umask(old)
      check errors.len == 0
      check getFilePermissions(dir) == UserDir
      for name in Names:
        checkpoint name
        check getFilePermissions(dir / name) == UserFile

    test "a file and a directory already there keep their mode":
      let dir = freshState()
      createDir(dir)
      setFilePermissions(dir, UserDir + {fpGroupRead, fpGroupExec})
      for name in Names:
        writeFile(dir / name, if name.endsWith(".json"): "{}" else: "")
        setFilePermissions(dir / name, Shared)
      check saveAll().len == 0
      check getFilePermissions(dir) == UserDir + {fpGroupRead, fpGroupExec}
      for name in Names:
        checkpoint name
        check readFile(dir / name) notin ["", "{}"]
        check getFilePermissions(dir / name) == Shared

    test "a history made read-only stays as it is":
      if geteuid() != 0:
        let dir = freshState()
        createDir(dir)
        writeFile(dir / "command_history", "kept")
        setFilePermissions(dir / "command_history", {fpUserRead})
        check saveCommandHistory(@["w"]).isErr
        check readFile(dir / "command_history") == "kept"

    test "a link is followed, a dangling one and one to a device too":
      let dir = freshState()
      createDir(dir)
      createSymlink(scratch / "elsewhere", dir / "command_history")
      createSymlink("/dev/null", dir / "search_history")
      check saveCommandHistory(@["w"]).isOk
      check saveSearchHistory(@["foo"]).isOk
      check symlinkExists(dir / "command_history")
      check symlinkExists(dir / "search_history")
      check readFile(scratch / "elsewhere") == "w"
      check getFilePermissions(scratch / "elsewhere") == UserFile

    test "a record linked to a device or to nothing yet is written too":
      for target in ["/dev/null", scratch / "elsewhere"]:
        for name in Names[2 ..^ 1]:
          checkpoint name & " -> " & target
          let dir = freshState()
          createDir(dir)
          createSymlink(target, dir / name)
          check saveAll().len == 0
          check symlinkExists(dir / name)
          check not fileExists(dir / (name & "~"))
          if target != "/dev/null":
            check readFile(target).len > 0
            check getFilePermissions(target) == UserFile

    test "a dangling `..` link in a linked state directory is written":
      # By name, the `..` would lead beside the link, not the directory.
      for name in Names:
        checkpoint name
        let dir = freshState()
        createDir(scratch / "data" / "moe")
        createDir(scratch / "data" / "shared")
        createSymlink(scratch / "data" / "moe", dir)
        createSymlink("../shared/record", dir / name)
        check saveAll().len == 0
        check symlinkExists(dir / name)
        check readFile(scratch / "data" / "shared" / "record").len > 0

    test "a full disk is an error":
      if pathExists("/dev/full"):
        for name in Names:
          checkpoint name
          let dir = freshState()
          createDir(dir)
          createSymlink("/dev/full", dir / name)
          let errors = saveAll()
          check errors.len == 1
          check "No space left" in errors[0]

    test "a first save that fails leaves nothing behind":
      # An empty record could not be read, and so never be saved again.
      let dir = freshState()
      createDir(dir)
      createSymlink(scratch / "elsewhere", dir / "bookmarks.json")
      let changes = {storedFullName("/a"): @[1]}.toTable
      var old: RLimit
      require getrlimit(RLIMIT_FSIZE, old) == 0
      var none = old
      none.rlim_cur = 0
      let handler = signal(SIGXFSZ, SIG_IGN)
      require setrlimit(RLIMIT_FSIZE, none) == 0
      let
        linked = updateBookmarks(changes)
        plain = saveLastSearch(LastSearch(pattern: "foo"))
      discard setrlimit(RLIMIT_FSIZE, old)
      discard signal(SIGXFSZ, handler)
      check linked.isErr
      check plain.isErr
      var left: seq[string]
      for entry in walkDir(scratch, relative = true):
        left.add entry.path
      for entry in walkDir(dir, relative = true):
        left.add entry.path
      check left.sorted == @["bookmarks.json", "moe"]

      check updateBookmarks(changes).isOk
      check symlinkExists(dir / "bookmarks.json")
      check loadBookmarks().get == {storedFullName("/a"): @[1]}.toOrderedTable

    test "links that lead in a circle are an error":
      let dir = freshState()
      createDir(dir)
      createSymlink("last_search", dir / "last_search")
      let r = saveLastSearch(LastSearch(pattern: "foo"))
      check r.isErr
      check r.error.issue != pfiChanged
      check symlinkExists(dir / "last_search")

    test "a save is done again only while the file changes under it":
      var tries = 0
      proc save(failures: int, issue: PrivateFileIssue): PrivateFileResult =
        inc tries
        if tries <= failures:
          err(failure("/x", "why", issue))
        else:
          ok()

      check retryChanged(save(2, pfiChanged)).isOk
      check tries == 3
      tries = 0
      check retryChanged(save(1, pfiFailed)).error.issue == pfiFailed
      check tries == 1
      tries = 0
      check retryChanged(save(100, pfiChanged)).error.issue == pfiChanged
      check tries < 100

    test "a file that cannot be written back is named":
      if geteuid() != 0:
        let dir = freshState()
        createDir(dir)
        writeFile(scratch / "elsewhere", """{"/a": [1]}""")
        setFilePermissions(scratch / "elsewhere", {fpUserRead})
        createSymlink(scratch / "elsewhere", dir / "bookmarks.json")
        check migrateRecordFiles(true, true).error ==
          "bookmarks: " & dir / "bookmarks.json" & ": the file is read-only"

    test "root is not led out of a user's directory by its links":
      if geteuid() != 0:
        let dir = freshState()
        # The state directory itself, which leads to one of root's.
        createSymlink("/dev", dir)
        check foreignDir(dir, user = 0)
        check preparePrivateFile(dir / "null", user = 0).isErr
        # And a file, whatever it leads to.
        for i, target in ["/moe_missing", "/etc/passwd", "/dev/null"]:
          checkpoint target
          let link = scratch / ("link" & $i)
          createSymlink(target, link)
          let made = preparePrivateFile(link, user = 0)
          check made.isErr
          check "running as root" in made.error.msg
        # What root refuses is no matter to the user.
        check preparePrivateFile(scratch / "link1").isOk

    test "root writes where every directory is its own":
      if geteuid() != 0:
        check not foreignDir("/dev", user = 0)
        check preparePrivateFile("/dev/null", user = 0).isOk

    test "an empty history makes no file, but empties one":
      let dir = freshState()
      check saveCommandHistory(@[]).isOk
      check saveSearchHistory(@["a\nb"]).isOk
      check not dirExists(dir)
      check saveCommandHistory(@["w"]).isOk
      check saveCommandHistory(@[]).isOk
      check readFile(dir / "command_history") == ""

    test "a relative directory is judged by the current one too":
      if geteuid() != 0:
        discard freshState()
        let old = getCurrentDir()
        setCurrentDir(scratch)
        let foreign = foreignDir("not_made_yet", user = 0)
        setCurrentDir(old)
        check foreign

    test "a save clears old temporary files a crash left":
      discard freshState()
      let dir = scratch / "swept"
      createDir(dir)
      for name in [".moe.tmp.state.old", ".moe.tmp.state.new"]:
        writeFile(dir / name, "x")
      setLastModificationTime(
        dir / ".moe.tmp.state.old", getTime() - initDuration(hours = 2)
      )
      check replacePrivateFile(dir / "last_search", "{}").isOk
      check not fileExists(dir / ".moe.tmp.state.old")
      check fileExists(dir / ".moe.tmp.state.new")

    test "a save through a link to nothing clears them where the file is made":
      discard freshState()
      let
        links = scratch / "links"
        target = scratch / "linked"
      createDir(links)
      createDir(target)
      createSymlink(target / "last_search", links / "last_search")
      writeFile(target / ".moe.tmp.state.old", "x")
      setLastModificationTime(
        target / ".moe.tmp.state.old", getTime() - initDuration(hours = 2)
      )
      check replacePrivateFile(links / "last_search", "{}").isOk
      check readFile(target / "last_search") == "{}"
      check not fileExists(target / ".moe.tmp.state.old")

    test "only a user namespace has owners outside it":
      check mapsAllUsers("         0          0 4294967295\n")
      check not mapsAllUsers("         0       1000          1\n")
      check not mapsAllUsers("0 1000 1\n1 100000 65536\n")

    test "root makes, changes and removes nothing in a user's directory":
      if geteuid() != 0:
        let
          dir = freshState()
          path = dir / "command_history"
        check preparePrivateFile(path, user = 0).isErr
        check not dirExists(dir)
        createDir(dir)
        check preparePrivateFile(path, user = 0).isErr
        writeFile(path, "")
        check preparePrivateFile(path, user = 0).isErr
        check removePrivateFile(path, user = 0).isErr
        check fileExists(path)
        check removePrivateFile(path).isOk
        check not fileExists(path)

  proc quietEditor(): Editor =
    let config = newEditorConfig()
    config.clipboard.enable = false
    result = newEditor(config, newValidationResult())
    result.state.input.commandState.history = @["w"]
    result.state.input.search.history = @["foo"]

  suite "Histories that could not be saved":
    teardown:
      if dirExists(scratch / "moe"):
        setFilePermissions(scratch / "moe", UserDir)
      removeDir(scratch)

    test "reported once when no file could be made":
      if geteuid() != 0:
        let dir = freshState()
        createDir(dir)
        let e = quietEditor()
        setFilePermissions(dir, {fpUserRead, fpUserExec})
        e.savePersistData()
        e.savePersistData()
        check e.state.exitReports.len == 1
        check dir in e.state.exitReports[0]
        check "search history, command history" in e.state.exitReports[0]

    test "not reported for a file of the user's own made read-only":
      if geteuid() != 0:
        let dir = freshState()
        createDir(dir)
        let e = quietEditor()
        for name in ["command_history", "search_history"]:
          writeFile(dir / name, "kept")
          setFilePermissions(dir / name, {fpUserRead})
        e.savePersistData()
        check e.state.exitReports.len == 0

    test "a full disk is reported, for the file it kept from being saved":
      if pathExists("/dev/full"):
        let dir = freshState()
        createDir(dir)
        let e = quietEditor()
        createSymlink("/dev/full", dir / "search_history")
        e.savePersistData()
        check e.state.exitReports.len == 1
        check "Not saved: search history (" in e.state.exitReports[0]
        check "No space left" in e.state.exitReports[0]

    proc fullEditor(): Editor =
      ## One with something to save in each of the files.
      result = quietEditor()
      result.state.input.search.last = SearchSpec(pattern: "foo")
      result.persistedCursorPositions.recordChanged(
        storedFullName("/a"), CursorPositionEntry(line: 1, column: 1)
      )
      result.persistedBookmarks.recordChanged(storedFullName("/a"), @[1])

    test "one cause is one line, however the files are written":
      # A size limit fails the writes as a full disk does.
      let dir = freshState()
      createDir(dir)
      for name in Names:
        writeFile(dir / name, if name.endsWith(".json"): "{}" else: "")
      let e = fullEditor()
      var old: RLimit
      require getrlimit(RLIMIT_FSIZE, old) == 0
      var none = old
      none.rlim_cur = 0
      let handler = signal(SIGXFSZ, SIG_IGN)
      require setrlimit(RLIMIT_FSIZE, none) == 0
      e.savePersistData()
      discard setrlimit(RLIMIT_FSIZE, old)
      discard signal(SIGXFSZ, handler)
      check e.state.exitReports.len == 1
      check "search history, last search, command history, cursor positions, bookmarks (" &
        dir in e.state.exitReports[0]

    test "one cause is one line for linked records too":
      let dir = freshState()
      createDir(dir)
      for name in Names[2 ..^ 1]:
        writeFile(scratch / name, "{}")
        createSymlink(scratch / name, dir / name)
      let e = fullEditor()
      e.state.input.search.history = @[]
      e.state.input.commandState.history = @[]
      var old: RLimit
      require getrlimit(RLIMIT_FSIZE, old) == 0
      var none = old
      none.rlim_cur = 0
      let handler = signal(SIGXFSZ, SIG_IGN)
      require setrlimit(RLIMIT_FSIZE, none) == 0
      e.savePersistData()
      discard setrlimit(RLIMIT_FSIZE, old)
      discard signal(SIGXFSZ, handler)
      check e.state.exitReports.len == 1
      check "last search, cursor positions, bookmarks (" & dir in e.state.exitReports[0]

    test "a read-only record is replaced, and its failure told by its own cause":
      if geteuid() != 0:
        let dir = freshState()
        createDir(dir)
        let e = fullEditor()
        for name in Names[2 .. 3]:
          writeFile(dir / name, "{}")
          setFilePermissions(dir / name, {fpUserRead})
        writeFile(dir / "bookmarks.json", "broken")
        setFilePermissions(dir / "bookmarks.json", {fpUserRead})
        e.savePersistData()
        check readFile(dir / "last_search") != "{}"
        check readFile(dir / "cursor_positions.json") != "{}"
        check e.state.exitReports.len == 1
        check "Not saved: bookmarks (" in e.state.exitReports[0]
        check "bookmarks.json" in e.state.exitReports[0]

    test "not reported for a read-only record written through a link":
      if geteuid() != 0:
        let dir = freshState()
        createDir(dir)
        let e = quietEditor()
        e.state.input.search.last = SearchSpec(pattern: "foo")
        writeFile(scratch / "elsewhere", "{}")
        setFilePermissions(scratch / "elsewhere", {fpUserRead})
        createSymlink(scratch / "elsewhere", dir / "last_search")
        e.savePersistData()
        check readFile(scratch / "elsewhere") == "{}"
        check e.state.exitReports.len == 0

    test "a file of the user's own in a directory made read-only is reported":
      if geteuid() != 0:
        let dir = freshState()
        createDir(dir)
        let e = quietEditor()
        e.state.input.search.last = SearchSpec(pattern: "foo")
        writeFile(dir / "last_search", "{}")
        writeFile(dir / "command_history", "")
        writeFile(dir / "search_history", "")
        setFilePermissions(dir, {fpUserRead, fpUserExec})
        e.savePersistData()
        check e.state.exitReports.len == 1
        check "Not saved: last search (" & dir & ": cannot create files: " in
          e.state.exitReports[0]

    test "reported for another user's file":
      if geteuid() != 0:
        let dir = freshState()
        createDir(dir)
        let e = quietEditor()
        e.state.input.search.history = @[]
        createSymlink("/etc/passwd", dir / "command_history")
        e.savePersistData()
        check e.state.exitReports.len == 1
        check "another user's files" in e.state.exitReports[0]
