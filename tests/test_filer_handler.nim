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

import std/[unittest, os, strutils]
import ../src/moepkg/[filer, key_bindings]
import ../src/moepkg/command_handlers/filer_handler

suite "filer_handler: Handler creation":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    writeFile(testDir / "file.txt", "content")

  teardown:
    removeDir(testDir)

  test "fresh FilerState has waitingForG reset":
    let state = newFilerState(testDir)
    check state.waitingForG == false

suite "filer_handler: Escape key":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    writeFile(testDir / "file.txt", "content")

  teardown:
    removeDir(testDir)

  test "Escape key returns frHandled":
    let state = newFilerState(testDir)
    let key = toSpecialKeyCombo(skEscape)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

  test "a second Escape clears the search highlight":
    let state = newFilerState(testDir)
    let esc = toSpecialKeyCombo(skEscape)
    check handleFilerModeKey(state, 20, esc).kind == frHandled
    check handleFilerModeKey(state, 20, esc).kind == frClearSearchHighlight
    check handleFilerModeKey(state, 20, esc).kind == frHandled

  test "an Escape that cancels gg is not the first of two":
    let state = newFilerState(testDir)
    let esc = toSpecialKeyCombo(skEscape)
    discard handleFilerModeKey(state, 20, toKeyCombo('g'))
    check handleFilerModeKey(state, 20, esc).kind == frHandled
    check not state.waitingForG
    check handleFilerModeKey(state, 20, esc).kind == frHandled
    check handleFilerModeKey(state, 20, esc).kind == frClearSearchHighlight

  test "a key between the Escapes starts over":
    let state = newFilerState(testDir)
    let esc = toSpecialKeyCombo(skEscape)
    discard handleFilerModeKey(state, 20, esc)
    discard handleFilerModeKey(state, 20, toKeyCombo('j'))
    check handleFilerModeKey(state, 20, esc).kind == frHandled

suite "filer_handler: Navigation keys":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    writeFile(testDir / "file1.txt", "")
    writeFile(testDir / "file2.txt", "")
    writeFile(testDir / "file3.txt", "")

  teardown:
    removeDir(testDir)

  test "j key moves down":
    let state = newFilerState(testDir)
    let initialIndex = state.selectedIndex
    let key = toKeyCombo('j')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled
    check state.selectedIndex == initialIndex + 1

  test "k key moves up":
    let state = newFilerState(testDir)
    state.selectedIndex = 2
    let key = toKeyCombo('k')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled
    check state.selectedIndex == 1

  test "Down arrow moves down":
    let state = newFilerState(testDir)
    let initialIndex = state.selectedIndex
    let key = toSpecialKeyCombo(skDown)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled
    check state.selectedIndex == initialIndex + 1

  test "Up arrow moves up":
    let state = newFilerState(testDir)
    state.selectedIndex = 2
    let key = toSpecialKeyCombo(skUp)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled
    check state.selectedIndex == 1

  test "G moves to last entry":
    let state = newFilerState(testDir)
    let key = toKeyCombo('G')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled
    check state.selectedIndex == state.entries.len - 1

  test "gg moves to first entry":
    let state = newFilerState(testDir)
    state.selectedIndex = 3

    # First 'g'
    let key1 = toKeyCombo('g')
    let result1 = handleFilerModeKey(state, 20, key1)
    check result1.kind == frHandled
    check state.waitingForG == true

    # Second 'g'
    let key2 = toKeyCombo('g')
    let result2 = handleFilerModeKey(state, 20, key2)
    check result2.kind == frHandled
    check state.waitingForG == false
    check state.selectedIndex == 0

  test "g followed by non-g key cancels gg sequence":
    let state = newFilerState(testDir)
    state.selectedIndex = 0

    # First 'g'
    let key1 = toKeyCombo('g')
    discard handleFilerModeKey(state, 20, key1)
    check state.waitingForG == true

    # Press 'j' instead of 'g' - should move down
    let key2 = toKeyCombo('j')
    let result = handleFilerModeKey(state, 20, key2)
    check state.waitingForG == false
    check result.kind == frHandled
    check state.selectedIndex == 1

  test "g followed by a modified g is not gg":
    let state = newFilerState(testDir)
    for m in [kmCtrl, kmAlt]:
      state.selectedIndex = 2
      discard handleFilerModeKey(state, 20, toKeyCombo('g'))
      check state.waitingForG
      let r = handleFilerModeKey(
        state, 20, KeyCombo(isSpecial: false, char: "g", modifiers: {m})
      )
      check r.kind == frUnhandled
      check not state.waitingForG
      check state.selectedIndex == 2

  test "modified letters fall through instead of acting as the plain key":
    let state = newFilerState(testDir)
    for m in [kmCtrl, kmAlt]:
      state.selectedIndex = 1
      for ch in (if m == kmAlt: @["g", "G", "j", "k"] else: @["g", "G", "k"]):
        let r = handleFilerModeKey(
          state, 20, KeyCombo(isSpecial: false, char: ch, modifiers: {m})
        )
        check r.kind == frUnhandled
      check not state.waitingForG
      check state.selectedIndex == 1

  test "Ctrl-j moves down as j does":
    let state = newFilerState(testDir)
    state.selectedIndex = 0
    let r = handleFilerModeKey(state, 20, toKeyCombo('j', ctrl = true))
    check r.kind == frHandled
    check state.selectedIndex == 1

  test "Ctrl-h is <BS>, not h (split)":
    let state = newFilerState(testDir)
    let r = handleFilerModeKey(state, 20, toKeyCombo('h', ctrl = true))
    check r.kind == frUnhandled

suite "filer_handler: Page navigation":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    for i in 0 ..< 30:
      writeFile(testDir / ("file" & $i & ".txt"), "")

  teardown:
    removeDir(testDir)

  test "Ctrl+d moves half page down":
    let state = newFilerState(testDir)
    state.selectedIndex = 0
    var key = toKeyCombo('d', ctrl = true)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled
    check state.selectedIndex > 0

  test "Ctrl+u moves half page up":
    let state = newFilerState(testDir)
    state.selectedIndex = 15
    var key = toKeyCombo('u', ctrl = true)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled
    check state.selectedIndex < 15

suite "filer_handler: Enter and l key (file/directory open)":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    createDir(testDir / "subdir")
    writeFile(testDir / "file.txt", "content")

  teardown:
    removeDir(testDir)

  test "Enter on directory returns frOpenDirectory":
    let state = newFilerState(testDir)
    # Find subdir
    for i, entry in state.entries:
      if entry.name == "subdir":
        state.selectedIndex = i
        break
    let key = toSpecialKeyCombo(skEnter)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenDirectory
    check result.dirPath.endsWith("subdir")

  test "Enter on file returns frOpenFile":
    let state = newFilerState(testDir)
    # Find file.txt
    for i, entry in state.entries:
      if entry.name == "file.txt":
        state.selectedIndex = i
        break
    let key = toSpecialKeyCombo(skEnter)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenFile
    check result.filePath.endsWith("file.txt")

  test "l on directory returns frOpenDirectory":
    let state = newFilerState(testDir)
    # Find subdir
    for i, entry in state.entries:
      if entry.name == "subdir":
        state.selectedIndex = i
        break
    let key = toKeyCombo('l')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenDirectory
    check result.dirPath.endsWith("subdir")

  test "l on file returns frOpenFile":
    let state = newFilerState(testDir)
    # Find file.txt
    for i, entry in state.entries:
      if entry.name == "file.txt":
        state.selectedIndex = i
        break
    let key = toKeyCombo('l')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenFile
    check result.filePath.endsWith("file.txt")

  test "Enter on .. returns frOpenDirectory with parent path":
    let state = newFilerState(testDir)
    state.selectedIndex = 0 # ".."
    let key = toSpecialKeyCombo(skEnter)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenDirectory
    check result.dirPath == parentDir(absolutePath(testDir))

suite "filer_handler: Split open (v and h keys)":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    createDir(testDir / "subdir")
    writeFile(testDir / "file.txt", "content")

  teardown:
    removeDir(testDir)

  test "v on file returns frOpenFileVSplit":
    let state = newFilerState(testDir)
    # Find file.txt
    for i, entry in state.entries:
      if entry.name == "file.txt":
        state.selectedIndex = i
        break
    let key = toKeyCombo('v')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenFileVSplit
    check result.filePath.endsWith("file.txt")

  test "v on directory returns frHandled":
    let state = newFilerState(testDir)
    # Find subdir
    for i, entry in state.entries:
      if entry.name == "subdir":
        state.selectedIndex = i
        break
    let key = toKeyCombo('v')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

  test "h on file returns frOpenFileHSplit":
    let state = newFilerState(testDir)
    # Find file.txt
    for i, entry in state.entries:
      if entry.name == "file.txt":
        state.selectedIndex = i
        break
    let key = toKeyCombo('h')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenFileHSplit
    check result.filePath.endsWith("file.txt")

  test "h on directory returns frHandled":
    let state = newFilerState(testDir)
    # Find subdir
    for i, entry in state.entries:
      if entry.name == "subdir":
        state.selectedIndex = i
        break
    let key = toKeyCombo('h')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

suite "filer_handler: Toggle hidden (. key)":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    writeFile(testDir / "visible.txt", "")
    writeFile(testDir / ".hidden", "")

  teardown:
    removeDir(testDir)

  test ". toggles hidden files visibility":
    let state = newFilerState(testDir)
    check state.showHidden == true
    let initialLen = state.entries.len

    let key = toKeyCombo('.')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled
    check state.showHidden == false
    check state.entries.len < initialLen

suite "filer_handler: Delete (D key)":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    writeFile(testDir / "deleteme.txt", "content")

  teardown:
    removeDir(testDir)

  test "D on file returns frDeleteFile":
    let state = newFilerState(testDir)
    # Find deleteme.txt
    for i, entry in state.entries:
      if entry.name == "deleteme.txt":
        state.selectedIndex = i
        break
    let key = toKeyCombo('D')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frDeleteFile
    check result.deletePath.endsWith("deleteme.txt")

  test "D on .. returns frHandled":
    let state = newFilerState(testDir)
    state.selectedIndex = 0 # ".."
    let key = toKeyCombo('D')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

suite "filer_handler: File info (i key)":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    writeFile(testDir / "info.txt", "content")

  teardown:
    removeDir(testDir)

  test "i returns frShowInfo with file info":
    let state = newFilerState(testDir)
    # Find info.txt
    for i, entry in state.entries:
      if entry.name == "info.txt":
        state.selectedIndex = i
        break
    let key = toKeyCombo('i')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frShowInfo
    check result.fileInfo.contains("info.txt")

suite "filer_handler: Command mode (: key)":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)

  teardown:
    removeDir(testDir)

  test ": returns frEnterCommand":
    let state = newFilerState(testDir)
    let key = toKeyCombo(':')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frEnterCommand

suite "filer_handler: Unhandled keys":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)

  teardown:
    removeDir(testDir)

  test "Unhandled key returns frUnhandled":
    let state = newFilerState(testDir)
    let key = toKeyCombo('z') # Not a bound key
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frUnhandled

  test "Unhandled special key returns frUnhandled":
    let state = newFilerState(testDir)
    let key = toSpecialKeyCombo(skPageUp) # Not bound in filer
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frUnhandled

suite "filer_handler: Symlink handling":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    writeFile(testDir / "realfile.txt", "content")
    createDir(testDir / "realdir")
    createSymlink(testDir / "realfile.txt", testDir / "linktofile")
    createSymlink(testDir / "realdir", testDir / "linktodir")

  teardown:
    removeDir(testDir)

  test "l on symlink to directory returns frOpenDirectory":
    let state = newFilerState(testDir)
    # Find linktodir
    for i, entry in state.entries:
      if entry.name == "linktodir":
        state.selectedIndex = i
        break
    let key = toKeyCombo('l')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenDirectory
    check result.dirPath.endsWith("linktodir")

  test "l on symlink to file returns frOpenFile":
    let state = newFilerState(testDir)
    # Find linktofile
    for i, entry in state.entries:
      if entry.name == "linktofile":
        state.selectedIndex = i
        break
    let key = toKeyCombo('l')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenFile
    check result.filePath.endsWith("linktofile")

  test "v on symlink to file returns frOpenFileVSplit":
    let state = newFilerState(testDir)
    # Find linktofile
    for i, entry in state.entries:
      if entry.name == "linktofile":
        state.selectedIndex = i
        break
    let key = toKeyCombo('v')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenFileVSplit

  test "v on symlink to directory returns frHandled":
    let state = newFilerState(testDir)
    # Find linktodir
    for i, entry in state.entries:
      if entry.name == "linktodir":
        state.selectedIndex = i
        break
    let key = toKeyCombo('v')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

  test "h on symlink to file returns frOpenFileHSplit":
    let state = newFilerState(testDir)
    # Find linktofile
    for i, entry in state.entries:
      if entry.name == "linktofile":
        state.selectedIndex = i
        break
    let key = toKeyCombo('h')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenFileHSplit

  test "h on symlink to directory returns frHandled":
    let state = newFilerState(testDir)
    # Find linktodir
    for i, entry in state.entries:
      if entry.name == "linktodir":
        state.selectedIndex = i
        break
    let key = toKeyCombo('h')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

  test "Enter on symlink to directory returns frOpenDirectory":
    let state = newFilerState(testDir)
    # Find linktodir
    for i, entry in state.entries:
      if entry.name == "linktodir":
        state.selectedIndex = i
        break
    let key = toSpecialKeyCombo(skEnter)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenDirectory

  test "Enter on symlink to file returns frOpenFile":
    let state = newFilerState(testDir)
    # Find linktofile
    for i, entry in state.entries:
      if entry.name == "linktofile":
        state.selectedIndex = i
        break
    let key = toSpecialKeyCombo(skEnter)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frOpenFile

suite "filer_handler: Edge cases":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test_empty"
    createDir(testDir)

  teardown:
    removeDir(testDir)

  test "Enter with no valid selection returns frHandled":
    let state = newFilerState(testDir)
    state.selectedIndex = 100 # Invalid
    let key = toSpecialKeyCombo(skEnter)
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

  test "l with no valid selection returns frHandled":
    let state = newFilerState(testDir)
    state.selectedIndex = 100 # Invalid
    let key = toKeyCombo('l')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

  test "v with no valid selection returns frHandled":
    let state = newFilerState(testDir)
    state.selectedIndex = 100 # Invalid
    let key = toKeyCombo('v')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

  test "D with no valid selection returns frHandled":
    let state = newFilerState(testDir)
    state.selectedIndex = 100 # Invalid
    let key = toKeyCombo('D')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

  test "h with no valid selection returns frHandled":
    let state = newFilerState(testDir)
    state.selectedIndex = 100 # Invalid
    let key = toKeyCombo('h')
    let result = handleFilerModeKey(state, 20, key)
    check result.kind == frHandled

  test "g followed by special key cancels gg and returns frUnhandled":
    let state = newFilerState(testDir)

    # First 'g'
    let key1 = toKeyCombo('g')
    discard handleFilerModeKey(state, 20, key1)
    check state.waitingForG == true

    # Press PageUp (special key) instead of 'g'
    let key2 = toSpecialKeyCombo(skPageUp)
    let result = handleFilerModeKey(state, 20, key2)
    check state.waitingForG == false
    check result.kind == frUnhandled

  test "g followed by Escape returns frHandled":
    let state = newFilerState(testDir)

    # First 'g'
    let key1 = toKeyCombo('g')
    discard handleFilerModeKey(state, 20, key1)
    check state.waitingForG == true

    # Press Escape - should return handled
    let key2 = toSpecialKeyCombo(skEscape)
    let result = handleFilerModeKey(state, 20, key2)
    check state.waitingForG == false
    check result.kind == frHandled

suite "filer_handler: Search keys":
  setup:
    let testDir = getTempDir() / "moe_filer_handler_test"
    createDir(testDir)
    writeFile(testDir / "file.txt", "content")

  teardown:
    removeDir(testDir)

  test "/ and ? enter search":
    let state = newFilerState(testDir)
    check handleFilerModeKey(state, 20, toKeyCombo('/')).kind == frEnterSearch
    check handleFilerModeKey(state, 20, toKeyCombo('?')).kind == frEnterSearchBackward

  test "n and N repeat the search, N reversed":
    let state = newFilerState(testDir)
    let n = handleFilerModeKey(state, 20, toKeyCombo('n'))
    check n.kind == frRepeatSearch
    check not n.reverse
    let bigN = handleFilerModeKey(state, 20, toKeyCombo('N'))
    check bigN.kind == frRepeatSearch
    check bigN.reverse

  test "the search keys with Ctrl or Alt are not search commands":
    let state = newFilerState(testDir)
    for ch in ["/", "?", "n", "N"]:
      for m in [kmCtrl, kmAlt]:
        let r = handleFilerModeKey(
          state, 20, KeyCombo(isSpecial: false, char: ch, modifiers: {m})
        )
        check r.kind notin {frEnterSearch, frEnterSearchBackward, frRepeatSearch}
