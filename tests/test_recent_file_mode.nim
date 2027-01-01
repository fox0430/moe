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

import std/[unittest, os, options, tempfiles]
import pkg/results
import ../src/moepkg/[buffer, recent_file_mode]

suite "RecentFileMode - State creation":
  test "newRecentFileModeState creates empty state":
    check newRecentFileModeState().items.len == 0

  test "getRecentUsedXbelPath returns correct path":
    let path = getRecentUsedXbelPath()
    check path == getHomeDir() / ".local/share/recently-used.xbel"

suite "RecentFileMode - XBEL parsing":
  setup:
    let testDir = getTempDir() / "moe_recentfile_test"
    createDir(testDir)

  teardown:
    removeDir(testDir)

  test "getRecentUsedFiles returns empty seq for non-existent file":
    let result = getRecentUsedFiles("/non/existent/file.xbel")
    check result.isOk
    check result.get.len == 0

  test "getRecentUsedFiles parses valid xbel file":
    let xbelPath = testDir / "test.xbel"
    let xbelContent = """<?xml version="1.0" encoding="UTF-8"?>
<xbel version="1.0">
  <bookmark href="file:///home/user/file1.txt" added="2024-01-01T00:00:00Z">
    <info><metadata owner="test"/></info>
  </bookmark>
  <bookmark href="file:///home/user/file2.nim" added="2024-01-02T00:00:00Z">
    <info><metadata owner="test"/></info>
  </bookmark>
</xbel>"""
    writeFile(xbelPath, xbelContent)

    let result = getRecentUsedFiles(xbelPath)
    check result.isOk
    let files = result.get
    check files.len == 2
    check files[0] == "/home/user/file1.txt"
    check files[1] == "/home/user/file2.nim"

  test "getRecentUsedFiles decodes URL-encoded paths":
    let xbelPath = testDir / "test_encoded.xbel"
    let xbelContent = """<?xml version="1.0" encoding="UTF-8"?>
<xbel version="1.0">
  <bookmark href="file:///home/user/My%20Documents/file%20with%20spaces.txt" added="2024-01-01T00:00:00Z">
    <info><metadata owner="test"/></info>
  </bookmark>
</xbel>"""
    writeFile(xbelPath, xbelContent)

    let result = getRecentUsedFiles(xbelPath)
    check result.isOk
    let files = result.get
    check files.len == 1
    check files[0] == "/home/user/My Documents/file with spaces.txt"

  test "getRecentUsedFiles returns empty seq for xbel without bookmarks":
    let xbelPath = testDir / "empty.xbel"
    let xbelContent = """<?xml version="1.0" encoding="UTF-8"?>
<xbel version="1.0">
</xbel>"""
    writeFile(xbelPath, xbelContent)

    let result = getRecentUsedFiles(xbelPath)
    check result.isOk
    check result.get.len == 0

  test "getRecentUsedFiles handles malformed xbel with missing end quote":
    let xbelPath = testDir / "malformed.xbel"
    let xbelContent = """<?xml version="1.0" encoding="UTF-8"?>
<xbel version="1.0">
  <bookmark href="file:///home/user/file1.txt" added="2024-01-01T00:00:00Z">
  </bookmark>
  <bookmark href="file:///home/user/incomplete_no_end_quote
</xbel>"""
    writeFile(xbelPath, xbelContent)

    let result = getRecentUsedFiles(xbelPath)
    check result.isOk
    let files = result.get
    check files.len == 1
    check files[0] == "/home/user/file1.txt"

  test "getRecentUsedFiles handles xbel with non-file URIs":
    let xbelPath = testDir / "mixed.xbel"
    let xbelContent = """<?xml version="1.0" encoding="UTF-8"?>
<xbel version="1.0">
  <bookmark href="https://example.com" added="2024-01-01T00:00:00Z">
  </bookmark>
  <bookmark href="file:///home/user/file.txt" added="2024-01-02T00:00:00Z">
  </bookmark>
</xbel>"""
    writeFile(xbelPath, xbelContent)

    let result = getRecentUsedFiles(xbelPath)
    check result.isOk
    let files = result.get
    check files.len == 1
    check files[0] == "/home/user/file.txt"

suite "RecentFileMode - Listing":
  test "a row for each file, with a line break in a path taking no second one":
    let state = newRecentFileModeState()
    state.items = @[
      RecentFileEntry(path: "/dir/two\nrows.txt"), RecentFileEntry(path: "/dir/b.txt")
    ]

    let listing = state.createRecentFileTextBuffer()

    check listing.readOnly
    check listing.len == 2
    check listing.getLine(0) == "/dir/two rows.txt"
    check listing.getLine(1) == "/dir/b.txt"
    check state.entryAt(0).get.path == "/dir/two\nrows.txt"
    check state.entryAt(1).get.path == "/dir/b.txt"
    check state.entryAt(2).isNone

  test "the empty row of an empty list is no file":
    let state = newRecentFileModeState()
    check state.createRecentFileTextBuffer().len == 1
    check state.entryAt(0).isNone

suite "RecentFileMode - loadRecentFiles":
  test "loadRecentFiles replaces the entries with the recorded ones":
    let
      home = createTempDir("moe_recentfile_home", "")
      origHome = getEnv("HOME")
      state = newRecentFileModeState()
    putEnv("HOME", home)
    defer:
      putEnv("HOME", origHome)
      removeDir(home)
    createDir(home / ".local" / "share")
    writeFile(getRecentUsedXbelPath(), """<bookmark href="file:///new/file.txt">""")
    state.items = @[RecentFileEntry(path: "/old/file.txt")]

    check state.loadRecentFiles().isOk
    check state.items == @[RecentFileEntry(path: "/new/file.txt")]
