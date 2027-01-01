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

import std/[unittest, os, json, options, sequtils, times, posix]

import pkg/results

import ../src/moepkg/[backup_manager, buffer, path_key]
import ../src/moepkg/buffer/atomic_write

let TestBackupDir = getTempDir() / "moe_test_backup_manager"

proc cleanupTestDir() =
  if dirExists(TestBackupDir):
    removeDir(TestBackupDir)

proc createBackupSubDir(subDirName: string, sourcePath: string): string =
  ## Create a backup subdirectory with backup.json
  result = TestBackupDir / subDirName
  createDir(result)
  let jsonContent = %*{"path": sourcePath}
  writeFile(result / "backup.json", $jsonContent)

proc createTestBackupFile(
    backupDir: string, timestamp: string, content: string = "backup content"
) =
  writeFile(backupDir / timestamp, content)

suite "backup_manager - newBackupManagerState":
  test "Create new state with default values":
    let state = newBackupManagerState()
    check state.items.len == 0
    check state.sourceFilePath == ""
    check state.backupDir == ""
    check state.baseBackupDir == ""

suite "backup_manager - initBackupManagerEntries":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "Return empty seq for non-existent directory":
    let entries = initBackupManagerEntries("/nonexistent/dir")
    check entries.len == 0

  test "Return empty seq for empty string":
    let entries = initBackupManagerEntries("")
    check entries.len == 0

  test "Return empty seq for empty directory":
    let entries = initBackupManagerEntries(TestBackupDir)
    check entries.len == 0

  test "Parse backup files with valid datetime names":
    let backupDir = createBackupSubDir("test1", "/home/user/test.txt")
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")
    createTestBackupFile(backupDir, "2025-01-16T11:00:00+09:00")

    let entries = initBackupManagerEntries(backupDir)
    check entries.len == 2

  test "Ignore invalid filenames":
    let backupDir = createBackupSubDir("test2", "/home/user/test.txt")
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")
    writeFile(backupDir / "backup.json", "{}")
    writeFile(backupDir / "invalid.txt", "invalid")

    let entries = initBackupManagerEntries(backupDir)
    check entries.len == 1
    check entries[0].filename == "2025-01-15T10:30:45+09:00"

  test "Sort entries by timestamp descending (newest first)":
    let backupDir = createBackupSubDir("test3", "/home/user/test.txt")
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")
    createTestBackupFile(backupDir, "2025-01-17T12:00:00+09:00")
    createTestBackupFile(backupDir, "2025-01-16T11:00:00+09:00")

    let entries = initBackupManagerEntries(backupDir)
    check entries.len == 3
    # Newest first
    check entries[0].filename == "2025-01-17T12:00:00+09:00"
    check entries[1].filename == "2025-01-16T11:00:00+09:00"
    check entries[2].filename == "2025-01-15T10:30:45+09:00"

  test "Entry has correct fullPath":
    let backupDir = createBackupSubDir("test4", "/home/user/test.txt")
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")

    let entries = initBackupManagerEntries(backupDir)
    check entries.len == 1
    check entries[0].fullPath == backupDir / "2025-01-15T10:30:45+09:00"

suite "backup_manager - initBackupManagerState":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "Initialize state with source file that has backups":
    let
      sourcePath = "/home/user/myfile.txt"
      backupDir = createBackupSubDir("abc123", sourcePath)
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))
    check state.sourceFilePath == sourcePath
    check state.baseBackupDir == TestBackupDir
    check state.backupDir == backupDir
    check state.items.len == 1

  test "Backups under every older spelling of the file are listed":
    let
      a = createBackupSubDir("a", "/data/./myfile.txt")
      b = createBackupSubDir("b", "/data/myfile.txt")
    createTestBackupFile(a, "2025-01-14T10:30:45+09:00")
    createTestBackupFile(b, "2025-01-16T10:30:45+09:00")
    createTestBackupFile(a, "2025-01-15T10:30:45+09:00")

    let state = initBackupManagerState(TestBackupDir, fullName("/data/myfile.txt"))
    check state.backupDir == b
    check state.items.len == 3
    check state.items[0].fullPath == b / "2025-01-16T10:30:45+09:00"
    check state.items[1].fullPath == a / "2025-01-15T10:30:45+09:00"
    check state.items[2].fullPath == a / "2025-01-14T10:30:45+09:00"

  test "Initialize state with source file that has no backups":
    let sourcePath = "/home/user/nobackup.txt"

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))
    check state.sourceFilePath == sourcePath
    check state.baseBackupDir == TestBackupDir
    check state.backupDir == ""
    check state.items.len == 0

suite "backup_manager - refresh":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "Refresh updates entries list":
    let
      sourcePath = "/home/user/refresh.txt"
      backupDir = createBackupSubDir("refresh1", sourcePath)
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))
    check state.items.len == 1

    # Add another backup file
    createTestBackupFile(backupDir, "2025-01-16T11:00:00+09:00")

    state.refresh()
    check state.items.len == 2

  test "Refresh drops an entry whose file is gone":
    let
      sourcePath = "/home/user/clamp.txt"
      backupDir = createBackupSubDir("clamp1", sourcePath)
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")
    createTestBackupFile(backupDir, "2025-01-16T11:00:00+09:00")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))
    check state.items.len == 2

    # Remove one file
    removeFile(backupDir / "2025-01-16T11:00:00+09:00")

    state.refresh()
    check state.items.mapIt(it.filename) == @["2025-01-15T10:30:45+09:00"]

  test "Refresh leaves no entries when every file is gone":
    let
      sourcePath = "/home/user/empty.txt"
      backupDir = createBackupSubDir("empty1", sourcePath)
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))
    check state.items.len == 1

    # Remove all backup files
    removeFile(backupDir / "2025-01-15T10:30:45+09:00")

    state.refresh()
    check state.items.len == 0

suite "backup_manager - formatTimestamp":
  test "Format timestamp correctly":
    let dt = dateTime(2025, mJan, 15, 10, 30, 45, zone = utc())
    let formatted = formatTimestamp(dt)
    check formatted == "2025-01-15 10:30:45"

suite "backup_manager - formatLine":
  test "Format entry uses formatTimestamp":
    let dt = dateTime(2025, mJan, 15, 10, 30, 45, zone = utc())
    let entry = BackupEntry(filename: "test", timestamp: dt, fullPath: "/test")
    let formatted = formatLine(entry)
    check formatted == "2025-01-15 10:30:45"

suite "backup_manager - deleteBackup":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "Delete backup removes file and refreshes":
    let
      sourcePath = "/home/user/delete.txt"
      backupDir = createBackupSubDir("delete1", sourcePath)
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")
    createTestBackupFile(backupDir, "2025-01-16T11:00:00+09:00")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))
    check state.items.len == 2

    let success = state.deleteBackup(state.items[0].fullPath)
    check success == true
    check state.items.len == 1
    check not fileExists(backupDir / "2025-01-16T11:00:00+09:00")

  test "Delete backup returns false for a file not listed":
    let
      sourcePath = "/home/user/invalid.txt"
      backupDir = createBackupSubDir("invalid1", sourcePath)
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))

    check state.deleteBackup("") == false
    check state.deleteBackup(backupDir / "backup.json") == false
    check fileExists(backupDir / "backup.json")
    check state.items.len == 1

  test "Delete backup returns false for empty entries":
    let state = newBackupManagerState()
    check state.deleteBackup("") == false

suite "backup_manager - restoreBackup":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "Restore backup copies file to source":
    let
      sourcePath = TestBackupDir / "source.txt"
      backupDir = createBackupSubDir("restore1", sourcePath)
    writeFile(sourcePath, "original content")
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00", "backup content")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))

    let success = state.restoreBackup(state.items[0].fullPath)
    check success == true
    check readFile(sourcePath) == "backup content"

  test "Restore backup returns false for a file not listed":
    let
      sourcePath = TestBackupDir / "source2.txt"
      backupDir = createBackupSubDir("restore2", sourcePath)
    writeFile(sourcePath, "original")
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))

    check state.restoreBackup("") == false
    check state.restoreBackup(backupDir / "backup.json") == false
    check readFile(sourcePath) == "original"

  test "Restore backup returns false if backup file does not exist":
    let
      sourcePath = TestBackupDir / "source3.txt"
      backupDir = createBackupSubDir("restore3", sourcePath)
    writeFile(sourcePath, "original")
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))

    # Delete the backup file after state initialization
    removeFile(backupDir / "2025-01-15T10:30:45+09:00")

    check state.restoreBackup(state.items[0].fullPath) == false

  test "Restore backup returns false for empty entries":
    let state = newBackupManagerState()
    check state.restoreBackup("") == false

suite "backup_manager - initBackupManagerEntries (edge cases)":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "Handle entries with same timestamp":
    let backupDir = createBackupSubDir("same_ts", "/home/user/test.txt")
    # Create two files with identical timestamps
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00", "content1")
    # Note: In real scenarios, identical timestamps are rare, but the sort should handle it
    let entries = initBackupManagerEntries(backupDir)
    check entries.len == 1

suite "backup_manager - createBackupManagerTextBuffer":
  test "a row for each backup, kept by its path, and the file as the name":
    let state = newBackupManagerState()
    state.sourceFilePath = "/dir/file.txt"
    for day in [16, 15]:
      state.items.add BackupEntry(
        filename: $day,
        timestamp: dateTime(2025, mJan, day, 10, 30, 45, zone = utc()),
        fullPath: "/backups/" & $day,
      )
    let listing = state.createBackupManagerTextBuffer()
    check listing.len == 2
    check listing.getLine(0) == "2025-01-16 10:30:45"
    check listing.rowKeys == @["/backups/16", "/backups/15"]
    check listing.displayName == some("/dir/file.txt")
    check listing.copyListing.displayName == listing.displayName
    check state.entryAt(1).get.fullPath == "/backups/15"
    check state.entryAt(2).isNone

  test "without backups, an empty row that is none":
    let
      state = newBackupManagerState()
      listing = state.createBackupManagerTextBuffer()
    check listing.len == 1
    check listing.getLine(0) == ""
    check listing.rowKeys == @[""]
    check state.entryAt(0).isNone

suite "backup_manager - deleteBackup (edge cases)":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "Delete backup returns false when file is read-only":
    let
      sourcePath = "/home/user/readonly.txt"
      backupDir = createBackupSubDir("readonly1", sourcePath)
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))
    check state.items.len == 1

    # Make directory read-only to prevent file deletion
    discard chmod(backupDir.cstring, 0o555)

    let success = state.deleteBackup(state.items[0].fullPath)
    # Restore permissions for cleanup
    discard chmod(backupDir.cstring, 0o755)

    check success == false

suite "backup_manager - restoreBackup (edge cases)":
  setup:
    cleanupTestDir()
    createDir(TestBackupDir)

  teardown:
    cleanupTestDir()

  test "Restore backup returns false when destination is read-only":
    let
      sourcePath = TestBackupDir / "readonly_dest.txt"
      backupDir = createBackupSubDir("restore_ro", sourcePath)
    writeFile(sourcePath, "original")
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00", "backup content")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))

    # Make source file read-only
    discard chmod(sourcePath.cstring, 0o444)

    let success = state.restoreBackup(state.items[0].fullPath)
    # Restore permissions for cleanup
    discard chmod(sourcePath.cstring, 0o644)

    check success == false
    check readFile(sourcePath) == "original" # Should remain unchanged

  test "Restore backup preserves destination permissions":
    let
      sourcePath = TestBackupDir / "perms_dest.txt"
      backupDir = createBackupSubDir("restore_perms", sourcePath)
    writeFile(sourcePath, "original")
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00", "backup content")
    discard chmod(sourcePath.cstring, 0o640)

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))
    check state.restoreBackup(state.items[0].fullPath) == true
    check readFile(sourcePath) == "backup content"

    var st: Stat
    check stat(sourcePath.cstring, st) == 0
    check (st.st_mode.int and 0o777) == 0o640

  test "Restore backup preserves a symlinked destination":
    let
      realPath = TestBackupDir / "symlink_target.txt"
      sourcePath = TestBackupDir / "symlink.txt"
      backupDir = createBackupSubDir("restore_sym", sourcePath)
    writeFile(realPath, "original")
    createSymlink(realPath, sourcePath)
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00", "backup content")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))
    check state.restoreBackup(state.items[0].fullPath) == true
    check symlinkExists(sourcePath)
    check readFile(realPath) == "backup content"

  test "Create-exclusive restore refuses a file that appeared":
    let
      sourcePath = TestBackupDir / "appeared.txt"
      backupDir = createBackupSubDir("restore_excl", sourcePath)
    createTestBackupFile(backupDir, "2025-01-15T10:30:45+09:00", "backup content")
    writeFile(sourcePath, "appeared")

    let state = initBackupManagerState(TestBackupDir, fullName(sourcePath))
    var restored: string
    check state.restoreBackup(state.items[0].fullPath, restored, wpCreateExclusive).isErr
    check readFile(sourcePath) == "appeared"
