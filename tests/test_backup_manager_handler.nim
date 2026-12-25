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

## Tests for backup_manager_handler.nim
## This module tests the Backup Manager mode command handler functionality.

import std/[unittest, times, os, strutils]

import ../src/moepkg/[key_bindings, backup_manager]
import ../src/moepkg/buffer/atomic_write
import ../src/moepkg/command_handlers/backup_manager_handler
import ../src/moepkg/command_handlers/backup_ops {.all.}

const TestViewportHeight = 24

proc charKey(c: string, mods: set[KeyModifier] = {}): KeyCombo =
  ## Helper to create a character key combo
  KeyCombo(isSpecial: false, char: c, modifiers: mods)

proc specialKey(sk: SpecialKey, mods: set[KeyModifier] = {}): KeyCombo =
  ## Helper to create a special key combo
  KeyCombo(isSpecial: true, special: sk, fnNum: 0, modifiers: mods)

proc newTestBackupManagerState(entryCount: int = 10): BackupManagerState =
  ## Create a test BackupManagerState with mock entries
  result = newBackupManagerState()
  result.sourceFilePath = "/home/user/test.txt"
  result.baseBackupDir = "/home/user/.cache/moe/backups"
  result.backupDir = "/home/user/.cache/moe/backups/abc123"
  for i in 0 ..< entryCount:
    # Use hours and minutes to avoid day overflow
    let
      day = 1 + (i div 24) mod 28 # Stay within valid day range
      hour = i mod 24
    let timestamp = dateTime(2025, mJan, day, hour, 30, 45, zone = utc())
    result.items.add(
      BackupEntry(
        filename: $timestamp,
        timestamp: timestamp,
        fullPath: result.backupDir / $timestamp,
      )
    )

suite "backup_manager_handler: BackupManagerState":
  test "fresh BackupManagerState has waitingForG reset":
    let bkState = newBackupManagerState()
    check bkState.waitingForG == false

suite "backup_manager_handler: handleBackupManagerModeKey - Basic movement keys":
  test "j key moves down":
    let bkState = newTestBackupManagerState(5)
    check bkState.selectedIndex == 0

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("j"))

    check result.kind == bkmrHandled
    check bkState.selectedIndex == 1

suite "backup_manager_handler: handleBackupManagerModeKey - Mode transitions":
  test ": enters command mode":
    let bkState = newTestBackupManagerState(5)

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey(":"))

    check result.kind == bkmrEnterCommand

  test "q quits backup manager":
    let bkState = newTestBackupManagerState(5)

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("q"))

    check result.kind == bkmrUnhandled

  test "Escape quits backup manager":
    let bkState = newTestBackupManagerState(5)

    let result =
      handleBackupManagerModeKey(bkState, TestViewportHeight, specialKey(skEscape))

    check result.kind == bkmrUnhandled

suite "backup_manager_handler: handleBackupManagerModeKey - Backup actions":
  test "R returns restore with index when entry selected":
    let bkState = newTestBackupManagerState(5)
    bkState.selectedIndex = 2

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("R"))

    check result.kind == bkmrRestore
    check result.restoreIndex == 2

  test "R returns handled when no entries":
    let bkState = newBackupManagerState()
    check bkState.items.len == 0

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("R"))

    check result.kind == bkmrHandled

  test "D returns delete with index when entry selected":
    let bkState = newTestBackupManagerState(5)
    bkState.selectedIndex = 3

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("D"))

    check result.kind == bkmrDelete
    check result.deleteIndex == 3

  test "modified R, D and r fall through instead of acting":
    let bkState = newTestBackupManagerState(5)
    bkState.selectedIndex = 3
    for m in [{kmAlt}, {kmCtrl, kmAlt}]:
      for ch in ["R", "D", "r"]:
        let result =
          handleBackupManagerModeKey(bkState, TestViewportHeight, charKey(ch, m))
        check result.kind == bkmrUnhandled

  test "D returns handled when no entries":
    let bkState = newBackupManagerState()
    check bkState.items.len == 0

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("D"))

    check result.kind == bkmrHandled

  test "r returns refresh":
    let bkState = newTestBackupManagerState(5)

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("r"))

    check result.kind == bkmrRefresh

  test "Enter returns openDiff with index when entry selected":
    let bkState = newTestBackupManagerState(5)
    bkState.selectedIndex = 1

    let result =
      handleBackupManagerModeKey(bkState, TestViewportHeight, specialKey(skEnter))

    check result.kind == bkmrOpenDiff
    check result.diffIndex == 1

  test "Enter returns handled when no entries":
    let bkState = newBackupManagerState()
    check bkState.items.len == 0

    let result =
      handleBackupManagerModeKey(bkState, TestViewportHeight, specialKey(skEnter))

    check result.kind == bkmrHandled

suite "backup_manager_handler: handleBackupManagerModeKey - Keys after g":
  test "R, D and r after g cancel gg and still act":
    let bkState = newTestBackupManagerState(10)
    bkState.selectedIndex = 5

    discard handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("g"))
    let restore = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("R"))
    check not bkState.waitingForG
    check restore.kind == bkmrRestore
    check restore.restoreIndex == 5

    discard handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("g"))
    let delete = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("D"))
    check not bkState.waitingForG
    check delete.kind == bkmrDelete
    check delete.deleteIndex == 5

    discard handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("g"))
    let refresh = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("r"))
    check not bkState.waitingForG
    check refresh.kind == bkmrRefresh

    # The pending g is gone, so a later g only arms again.
    discard handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("g"))
    check bkState.waitingForG
    check bkState.selectedIndex == 5

suite "backup_manager_handler: handleBackupManagerModeKey - Window switching":
  test "Ctrl+k falls through":
    let bkState = newTestBackupManagerState(5)

    let result =
      handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("k", {kmCtrl}))

    check result.kind == bkmrUnhandled

  test "Ctrl+j moves down as j does":
    let bkState = newTestBackupManagerState(5)

    let result =
      handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("j", {kmCtrl}))

    check result.kind == bkmrHandled
    check bkState.selectedIndex == 1

suite "backup_manager_handler: handleBackupManagerModeKey - Unhandled keys":
  test "Unbound key returns unhandled":
    let bkState = newTestBackupManagerState(5)

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("z"))

    check result.kind == bkmrUnhandled

suite "backup_manager_handler: BackupManagerResult kinds":
  test "bkmrHandled result":
    let result = BackupManagerResult(kind: bkmrHandled)
    check result.kind == bkmrHandled

  test "bkmrRestore result with index":
    let result = BackupManagerResult(kind: bkmrRestore, restoreIndex: 5)
    check result.kind == bkmrRestore
    check result.restoreIndex == 5

  test "bkmrDelete result with index":
    let result = BackupManagerResult(kind: bkmrDelete, deleteIndex: 3)
    check result.kind == bkmrDelete
    check result.deleteIndex == 3

  test "bkmrOpenDiff result with index":
    let result = BackupManagerResult(kind: bkmrOpenDiff, diffIndex: 2)
    check result.kind == bkmrOpenDiff
    check result.diffIndex == 2

  test "bkmrRefresh result":
    let result = BackupManagerResult(kind: bkmrRefresh)
    check result.kind == bkmrRefresh

  test "bkmrEnterCommand result":
    let result = BackupManagerResult(kind: bkmrEnterCommand)
    check result.kind == bkmrEnterCommand

  test "bkmrUnhandled result":
    let result = BackupManagerResult(kind: bkmrUnhandled)
    check result.kind == bkmrUnhandled

  test "bkmrError result with message":
    let result = BackupManagerResult(kind: bkmrError, errorMessage: "test error")
    check result.kind == bkmrError
    check result.errorMessage == "test error"

suite "backup_manager_handler: Single entry state":
  test "R on single entry state returns restore":
    let bkState = newTestBackupManagerState(1)

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("R"))

    check result.kind == bkmrRestore
    check result.restoreIndex == 0

  test "D on single entry state returns delete":
    let bkState = newTestBackupManagerState(1)

    let result = handleBackupManagerModeKey(bkState, TestViewportHeight, charKey("D"))

    check result.kind == bkmrDelete
    check result.deleteIndex == 0

suite "backup_ops: restore failure message":
  test "a file that moved during the restore is not answered with :w!":
    for error in [TargetChangedErrorMsg, FileAppearedErrorMsg]:
      let msg = restoreFailureMessage(error)
      check ":w!" notin msg
      check ":e!" in msg
      check "Close the backup manager" in msg

  test "other errors are shown as they are":
    check restoreFailureMessage("the file is read-only") == "the file is read-only"
