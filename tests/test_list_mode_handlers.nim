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

## Every list-style mode handler hands its keys and viewport height to the
## shared `handleListNavKey`. The navigation itself is tested in
## test_list_viewer.nim; this checks the wiring of each handler.

import std/unittest

import
  ../src/moepkg/[
    key_bindings, help_viewer, backup_manager, bookmark_manager, buffer_manager,
    callhierarchy_viewer, diff_viewer, documentsymbol_viewer, references_viewer,
    recent_file_mode, recovery_manager,
  ]
import
  ../src/moepkg/command_handlers/[
    help_handler, backup_manager_handler, bookmark_manager_handler,
    buffer_manager_handler, callhierarchy_handler, diff_viewer_handler,
    documentsymbol_handler, references_handler, recent_file_mode_handler,
    recovery_manager_handler,
  ]

const
  ViewportHeight = 10
  ItemCount = 40

proc charKey(c: string, mods: set[KeyModifier] = {}): KeyCombo =
  KeyCombo(isSpecial: false, char: c, modifiers: mods)

proc specialKey(sk: SpecialKey): KeyCombo =
  KeyCombo(isSpecial: true, special: sk)

template checkListNavWiring(newState, handle, handled: untyped) =
  ## `handled` is the handler's result kind for a key the shared handler took.
  let state = newState
  state.items.setLen(ItemCount)

  template press(key: KeyCombo) =
    check handle(state, ViewportHeight, key).kind == handled

  # Ctrl-d and PageDown move by the viewport height the handler was given.
  state.selectedIndex = 0
  press(charKey("d", {kmCtrl}))
  check state.selectedIndex == ViewportHeight div 2
  press(specialKey(skPageDown))
  check state.selectedIndex == ViewportHeight div 2 + ViewportHeight - 1

  # G and gg reach the shared handler.
  press(charKey("G"))
  check state.selectedIndex == ItemCount - 1
  press(charKey("g"))
  check state.waitingForG
  press(charKey("g"))
  check state.selectedIndex == 0
  check not state.waitingForG

suite "list-style mode handlers pass keys to the shared list navigation":
  test "Help":
    checkListNavWiring(newHelpViewerState(), handleHelpViewerModeKey, hvrHandled)

  test "Backup Manager":
    checkListNavWiring(
      newBackupManagerState(),
      handleBackupManagerModeKey,
      backup_manager_handler.bkmrHandled,
    )

  test "Bookmark Manager":
    checkListNavWiring(
      newBookmarkManagerState(),
      handleBookmarkManagerModeKey,
      bookmark_manager_handler.bkmrHandled,
    )

  test "Buffer Manager":
    checkListNavWiring(newBufferManagerState(), handleBufferManagerModeKey, bmrHandled)

  test "Recovery Manager":
    checkListNavWiring(
      newRecoveryManagerState(), handleRecoveryManagerModeKey, rcmrHandled
    )

  test "Call Hierarchy":
    checkListNavWiring(
      CallHierarchyViewerState(), handleCallHierarchyModeKey, chvrHandled
    )

  test "Diff Viewer":
    checkListNavWiring(newDiffViewerState(), handleDiffViewerModeKey, dvrHandled)

  test "Document Symbol":
    checkListNavWiring(
      DocumentSymbolViewerState(), handleDocumentSymbolModeKey, dsvrHandled
    )

  test "References":
    checkListNavWiring(ReferencesViewerState(), handleReferencesModeKey, rvrHandled)

  test "Recent File":
    checkListNavWiring(newRecentFileModeState(), handleRecentFileModeKey, rfmrHandled)
