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

## Tests for bookmark_manager_handler.nim

import std/[unittest]

import ../src/moepkg/[bookmark_manager, key_bindings]
import ../src/moepkg/buffer/core
import ../src/moepkg/command_handlers/bookmark_manager_handler

proc createTestBookmarkManagerState(): BookmarkManagerState =
  ## Create a BookmarkManagerState with test entries from buffers
  let state = newBookmarkManagerState()
  var buf1 = newTextBuffer("line 0\nline 1\nline 2\nline 3")
  buf1.takeName("/file1.nim")
  buf1.toggleBookmark(1)
  buf1.toggleBookmark(3)

  var buf2 = newTextBuffer("alpha\nbeta")
  buf2.takeName("/file2.nim")
  buf2.toggleBookmark(0)

  state.updateEntries(@[buf1, buf2])
  result = state

suite "bookmark_manager_handler: Constructor":
  test "fresh BookmarkManagerState has waitingForG reset":
    let bmState = newBookmarkManagerState()

    check bmState != nil
    check bmState.waitingForG == false

suite "bookmark_manager_handler: Result Types":
  test "bkmrHandled result":
    let result = BookmarkManagerResult(kind: bkmrHandled)
    check result.kind == bkmrHandled

  test "bkmrJumpToBookmark result":
    let result = BookmarkManagerResult(
      kind: bkmrJumpToBookmark, jumpBufferId: BufferId(42), jumpLine: 5
    )
    check result.kind == bkmrJumpToBookmark
    check result.jumpBufferId == BufferId(42)
    check result.jumpLine == 5

  test "bkmrDeleteBookmark result":
    let result = BookmarkManagerResult(kind: bkmrDeleteBookmark, deleteEntryIndex: 1)
    check result.kind == bkmrDeleteBookmark
    check result.deleteEntryIndex == 1

  test "bkmrEnterCommand result":
    let result = BookmarkManagerResult(kind: bkmrEnterCommand)
    check result.kind == bkmrEnterCommand

  test "bkmrQuit result":
    let result = BookmarkManagerResult(kind: bkmrQuit)
    check result.kind == bkmrQuit

  test "bkmrUnhandled result":
    let result = BookmarkManagerResult(kind: bkmrUnhandled)
    check result.kind == bkmrUnhandled

  test "bkmrError result with message":
    let result = BookmarkManagerResult(kind: bkmrError, errorMessage: "test error")
    check result.kind == bkmrError
    check result.errorMessage == "test error"

suite "bookmark_manager_handler: Navigation":
  test "Move down with j":
    let bmState = createTestBookmarkManagerState()
    bmState.selectedIndex = 0

    let keyCombo = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrHandled
    check bmState.selectedIndex == 1

suite "bookmark_manager_handler: Jump to Bookmark":
  test "Jump to bookmark with Enter":
    let bmState = createTestBookmarkManagerState()
    bmState.selectedIndex = 1 # file1.nim line 3

    let keyCombo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrJumpToBookmark
    check result.jumpBufferId == bmState.items[1].bufferId
    check result.jumpLine == 3

  test "Jump to bookmark in second buffer":
    let bmState = createTestBookmarkManagerState()
    bmState.selectedIndex = 2 # file2.nim line 0

    let keyCombo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrJumpToBookmark
    check result.jumpBufferId == bmState.items[2].bufferId
    check result.jumpLine == 0

  test "Enter with empty entries returns handled":
    let bmState = newBookmarkManagerState()

    let keyCombo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrHandled

suite "bookmark_manager_handler: Delete Bookmark":
  test "Delete bookmark with D":
    let bmState = createTestBookmarkManagerState()
    bmState.selectedIndex = 1

    let keyCombo = KeyCombo(isSpecial: false, char: "D", modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrDeleteBookmark
    check result.deleteEntryIndex == 1

  test "modified D falls through instead of deleting":
    let bmState = createTestBookmarkManagerState()
    bmState.selectedIndex = 1
    for m in [{kmAlt}, {kmCtrl, kmAlt}]:
      let result = handleBookmarkManagerModeKey(
        bmState, 24, KeyCombo(isSpecial: false, char: "D", modifiers: m)
      )
      check result.kind == bkmrUnhandled

  test "Delete with D on empty entries returns handled":
    let bmState = newBookmarkManagerState()

    let keyCombo = KeyCombo(isSpecial: false, char: "D", modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrHandled

  test "D after g cancels gg and still deletes":
    let bmState = createTestBookmarkManagerState()
    bmState.selectedIndex = 1

    let g = KeyCombo(isSpecial: false, char: "g", modifiers: {})
    discard handleBookmarkManagerModeKey(bmState, 24, g)
    let keyCombo = KeyCombo(isSpecial: false, char: "D", modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check not bmState.waitingForG
    check result.kind == bkmrDeleteBookmark
    check result.deleteEntryIndex == 1

  test "Enter and D act on the entry the keys moved to":
    let bmState = createTestBookmarkManagerState()
    let enter = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})

    discard handleBookmarkManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "j", modifiers: {})
    )
    let jump = handleBookmarkManagerModeKey(bmState, 24, enter)
    check jump.kind == bkmrJumpToBookmark
    check jump.jumpBufferId == bmState.items[1].bufferId
    check jump.jumpLine == 3

    discard handleBookmarkManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "G", modifiers: {})
    )
    let delete = handleBookmarkManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "D", modifiers: {})
    )
    check delete.kind == bkmrDeleteBookmark
    check delete.deleteEntryIndex == bmState.items.high

suite "bookmark_manager_handler: Mode Transitions":
  test "Quit with Escape":
    let bmState = createTestBookmarkManagerState()

    let keyCombo = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrQuit

  test "Quit with q":
    let bmState = createTestBookmarkManagerState()

    let keyCombo = KeyCombo(isSpecial: false, char: "q", modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrQuit

  test "Enter command mode with :":
    let bmState = createTestBookmarkManagerState()

    let keyCombo = KeyCombo(isSpecial: false, char: ":", modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrEnterCommand

suite "bookmark_manager_handler: Window Navigation (Unhandled)":
  test "Ctrl+k returns unhandled":
    let bmState = createTestBookmarkManagerState()

    let keyCombo = KeyCombo(isSpecial: false, char: "k", modifiers: {kmCtrl})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrUnhandled

  test "Ctrl+j moves down as j does":
    let bmState = createTestBookmarkManagerState()
    bmState.selectedIndex = 0

    let keyCombo = KeyCombo(isSpecial: false, char: "j", modifiers: {kmCtrl})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrHandled
    check bmState.selectedIndex == 1

suite "bookmark_manager_handler: Waiting for G State":
  test "Waiting for G cancelled when Ctrl-k passes through":
    let bmState = createTestBookmarkManagerState()
    bmState.selectedIndex = 2

    # First 'g' starts waiting
    discard handleBookmarkManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "g", modifiers: {})
    )
    check bmState.waitingForG == true

    # Ctrl-k is passed through for window switching; the pending 'gg' must clear.
    let result = handleBookmarkManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "k", modifiers: {kmCtrl})
    )
    check result.kind == bkmrUnhandled
    check bmState.waitingForG == false
    check bmState.selectedIndex == 2

    # A later lone 'g' only re-arms gg; it must not jump to the first bookmark.
    let result2 = handleBookmarkManagerModeKey(
      bmState, 24, KeyCombo(isSpecial: false, char: "g", modifiers: {})
    )
    check result2.kind == bkmrHandled
    check bmState.waitingForG == true
    check bmState.selectedIndex == 2

suite "bookmark_manager_handler: Unhandled Keys":
  test "Unhandled character key returns bkmrUnhandled":
    let bmState = createTestBookmarkManagerState()

    let keyCombo = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrUnhandled

suite "bookmark_manager_handler: Edge Cases":
  test "Single entry - Enter returns correct jump":
    let bmState = newBookmarkManagerState()
    var buf = newTextBuffer("only line")
    buf.takeName("single.nim")
    buf.toggleBookmark(0)
    bmState.updateEntries(@[buf])

    let keyCombo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrJumpToBookmark
    check result.jumpBufferId == buf.id
    check result.jumpLine == 0

  test "Single entry - D returns correct delete":
    let bmState = newBookmarkManagerState()
    var buf = newTextBuffer("only line")
    buf.toggleBookmark(0)
    bmState.updateEntries(@[buf])

    let keyCombo = KeyCombo(isSpecial: false, char: "D", modifiers: {})
    let result = handleBookmarkManagerModeKey(bmState, 24, keyCombo)

    check result.kind == bkmrDeleteBookmark
    check result.deleteEntryIndex == 0
