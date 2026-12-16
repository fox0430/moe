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

## Tests for text piped into moe: reading it and the buffer it becomes.

import std/[options, os, posix, sequtils, strutils, unittest]
import pkg/results

import
  ../src/moepkg/
    [buffer, config, config_loader, editor, editor_buffers, editor_notify, piped_stdin]
import ../src/moepkg/command_handlers/startup_files
import ../src/moepkg/editor_frame {.all.}

proc posix_openpt(flags: cint): cint {.importc, header: "<stdlib.h>".}
proc grantpt(fd: cint): cint {.importc, header: "<stdlib.h>".}
proc unlockpt(fd: cint): cint {.importc, header: "<stdlib.h>".}
proc ptsname(fd: cint): cstring {.importc, header: "<stdlib.h>".}

proc createTestEditor(): Editor =
  newEditor(newEditorConfig(), newValidationResult())

proc readThroughPipe(text: string): PipedText =
  ## `text` must fit in the pipe: nothing reads while it is written.
  var fds: array[2, cint]
  doAssert pipe(fds) == 0
  if text.len > 0:
    doAssert write(fds[1], text.cstring, text.len) == text.len
  discard close(fds[1])
  result = readAllFrom(fds[0])
  discard close(fds[0])

suite "piped_stdin - readAllFrom":
  test "Reads to the end":
    check readThroughPipe("a\nb\n").text == "a\nb\n"
    check readThroughPipe("") == PipedText()

  test "Reads more than one chunk":
    let path = getTempDir() / "moe_test_piped_stdin_" & $getCurrentProcessId()
    let text = "0123456789abcde\n".repeat(20_000)
    writeFile(path, text)
    defer:
      removeFile(path)
    let fd = posix.open(path.cstring, O_RDONLY)
    defer:
      discard close(fd)
    check readAllFrom(fd).text == text

  test "A large text is not kept in a string twice its size":
    let path = getTempDir() / "moe_test_piped_large_" & $getCurrentProcessId()
    writeFile(path, repeat('a', 9 * 1024 * 1024))
    defer:
      removeFile(path)
    let fd = posix.open(path.cstring, O_RDONLY)
    let text = readAllFrom(fd).text
    discard close(fd)
    check text.len == 9 * 1024 * 1024
    check text.allCharsInSet({'a'})
    check text.capacity < 10 * 1024 * 1024

  test "A closed descriptor gives nothing, a directory an error":
    check readAllFrom(-1) == PipedText()
    let fd = posix.open("/".cstring, O_RDONLY)
    defer:
      discard close(fd)
    check readAllFrom(fd).error.len > 0

  test "What was read before an error is kept":
    var fds: array[2, cint]
    doAssert socketpair(AF_UNIX.cint, SOCK_STREAM.cint, 0, fds) == 0
    doAssert write(fds[1], "a\nb".cstring, 3) == 3
    # Closed with input unread, the other end is reset once it is drained.
    doAssert write(fds[0], "x".cstring, 1) == 1
    discard close(fds[1])
    let piped = readAllFrom(fds[0])
    discard close(fds[0])
    check piped.text == "a\nb"
    when defined(linux):
      check piped.error.len > 0

  test "A non-blocking pipe is waited for":
    for slowMs in [0, 10]:
      var fds: array[2, cint]
      doAssert pipe(fds) == 0
      doAssert fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0
      let pid = fork()
      doAssert pid >= 0
      if pid == 0:
        sleep(50)
        discard write(fds[1], "a".cstring, 1)
        sleep(50)
        discard write(fds[1], "b".cstring, 1)
        exitnow(0)
      discard close(fds[1])
      var told = 0
      proc tell() =
        inc told

      let piped = readAllFrom(fds[0], slowMs, if slowMs > 0: tell else: nil)
      discard close(fds[0])
      var status: cint
      discard waitpid(pid, status, 0)
      check piped == PipedText(text: "ab")
      check told == (if slowMs > 0: 1 else: 0)

suite "piped_stdin - onSlow":
  test "Told once when input came but the end does not":
    var fds: array[2, cint]
    doAssert pipe(fds) == 0
    doAssert write(fds[1], "a".cstring, 1) == 1
    var told = 0
    proc endPipe() =
      inc told
      doAssert write(fds[1], "b".cstring, 1) == 1
      discard close(fds[1])

    let text = readAllFrom(fds[0], 10, endPipe)
    discard close(fds[0])
    check text.text == "ab"
    check told == 1

  test "Not told when the end comes in time":
    var fds: array[2, cint]
    doAssert pipe(fds) == 0
    doAssert write(fds[1], "a".cstring, 1) == 1
    discard close(fds[1])
    var told = 0
    proc tell() =
      inc told

    let text = readAllFrom(fds[0], 60_000, tell)
    discard close(fds[0])
    check text.text == "a"
    check told == 0

  test "An empty device and a closed descriptor give nothing":
    proc ignore() =
      discard

    let fd = posix.open("/dev/null".cstring, O_RDONLY)
    check readAllFrom(fd, 1000, ignore) == PipedText()
    discard close(fd)
    # `poll` answers POLLNVAL here, as macOS does for a device.
    check readAllFrom(fd, 1000, ignore) == PipedText()

proc openRefusedTerminal(flags: cint): cint =
  ## Run `openTerminal` where stdout and stderr are a terminal opened with
  ## `flags` that cannot be opened by name any more, as after `su`. Exits 0 when
  ## it gives that terminal, 1 when it gives none.
  let master = posix_openpt(O_RDWR or O_NOCTTY)
  doAssert master >= 0
  doAssert grantpt(master) == 0 and unlockpt(master) == 0
  let
    name = $ptsname(master)
    slave = posix.open(name.cstring, flags or O_NOCTTY)
  doAssert slave >= 0
  doAssert chmod(name.cstring, Mode(0)) == 0
  let pid = fork()
  doAssert pid >= 0
  if pid == 0:
    # Without a controlling terminal `/dev/tty` fails too.
    if setsid() < 0 or dup2(slave, STDOUT_FILENO) < 0 or dup2(slave, STDERR_FILENO) < 0:
      exitnow(3)
    let fd = openTerminal()
    if fd < 0:
      exitnow(1)
    var shown, got: Stat
    if fstat(slave, shown) != 0 or fstat(fd, got) != 0 or shown.st_rdev != got.st_rdev:
      exitnow(4)
    exitnow(0)
  var status: cint
  doAssert waitpid(pid, status, 0) == pid
  discard close(slave)
  discard close(master)
  doAssert WIFEXITED(status)
  WEXITSTATUS(status)

suite "piped_stdin - openTerminal":
  test "A terminal that cannot be opened by name is taken as it is open":
    if geteuid() == 0:
      skip()
    else:
      check openRefusedTerminal(O_RDWR) == 0

  test "One open only for writing gives no keys":
    if geteuid() == 0:
      skip()
    else:
      check openRefusedTerminal(O_WRONLY) == 1

suite "piped_stdin - putOnStdin":
  test "STDIN_FILENO is left open":
    check putOnStdin(STDIN_FILENO)
    check fcntl(STDIN_FILENO, F_GETFD) >= 0

suite "piped_stdin - openPipedText":
  test "Shown, it fills the buffer moe starts with, as unsaved work":
    let e = createTestEditor()
    e.openPipedText(PipedText(text: "one\ntwo\n"), show = true, readonly = false)
    check e.buffers.len == 1
    check e.activeBuffer.len == 2
    check e.activeBuffer.getLine(1) == "two"
    check e.activeBuffer.fullPath.isNone
    check e.activeBuffer.isModified
    check not e.activeBuffer.readOnly

  test "Undo does not take the text away, nor make it saved":
    let e = createTestEditor()
    e.openPipedText(PipedText(text: "one\n"), show = true, readonly = false)
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "x").isOk
    check e.activeBuffer.undo().isOk
    check e.activeBuffer.getLine(0) == "one"
    discard e.activeBuffer.undo()
    check e.activeBuffer.getLine(0) == "one"
    check e.activeBuffer.isModified

  test "Not shown, it is only listed":
    let e = createTestEditor()
    let shown = e.activeBuffer
    e.openPipedText(PipedText(text: "one\n"), show = false, readonly = false)
    check e.activeBuffer == shown
    check e.buffers.len == 2
    check e.buffers[1].getLine(0) == "one"

  test "Readonly, it is no unsaved work":
    for show in [true, false]:
      let e = createTestEditor()
      e.openPipedText(PipedText(text: "one\n"), show = show, readonly = true)
      let buffer = e.buffers[^1]
      check buffer.readOnly
      check not buffer.isModified

  test "Forced Insert mode keeps a transaction after loading piped text":
    var config = newEditorConfig()
    config.standard.forceInsertMode = true
    let e = newEditor(config, newValidationResult())
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.inTransaction
    e.openPipedText(PipedText(text: "one\n"), show = true, readonly = false)
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.inTransaction
    check not e.activeBuffer.readOnly

  test "Readonly piped text leaves forced Insert mode":
    var config = newEditorConfig()
    config.standard.forceInsertMode = true
    let e = newEditor(config, newValidationResult())
    e.openPipedText(PipedText(text: "one\n"), show = true, readonly = true)
    check e.activeBuffer.readOnly
    check e.state.mode == EditorMode.Normal
    check not e.activeBuffer.inTransaction

  test "The line ending is kept for a save":
    let e = createTestEditor()
    e.openPipedText(PipedText(text: "a\r\nb"), show = true, readonly = false)
    check e.activeBuffer.getLine(0) == "a"
    check e.activeBuffer.lineEnding == CRLF
    check not e.activeBuffer.endOfLine

  test "Bytes that are not text are kept as they are":
    let e = createTestEditor()
    e.openPipedText(PipedText(text: "caf\xE9\n"), show = true, readonly = false)
    check e.activeBuffer.getLine(0) == "caf\xE9"
    check not e.activeBuffer.allowsTextTransforms

  test "A read error is reported with the buffer, beside other notices":
    let e = createTestEditor()
    e.config.notification.popupNotifications = false
    e.openPipedText(
      PipedText(text: "caf\xE9", error: "Connection reset"),
      show = true,
      readonly = false,
    )
    check e.activeBuffer.isModified
    e.drainNotices([e.activeBuffer])
    check "undecodable bytes" in e.state.statusMessage
    check "Connection reset" in e.state.statusMessage

  test "Updates the conflict-scan baseline of the active buffer":
    let e = createTestEditor()
    e.state.timing.lastConflictScanSeq = -1
    e.openPipedText(
      PipedText(text: "<<<<<<< a\nx\n=======\ny\n>>>>>>> b\n"),
      show = true,
      readonly = false,
    )
    check e.state.timing.lastConflictScanSeq == e.activeBuffer.changeSeq

  test "A listed buffer does not replace the active buffer's scan baseline":
    let e = createTestEditor()
    let shown = e.activeBuffer
    e.state.timing.lastConflictScanSeq = 42
    e.openPipedText(PipedText(text: "one\n"), show = false, readonly = false)
    check e.activeBuffer == shown
    check e.state.timing.lastConflictScanSeq == 42

suite "piped_stdin - listStartupFiles":
  test "Files are listed behind the piped text, missing ones too":
    let e = createTestEditor()
    # A buffer's path has its symlinks followed; macOS's temp directory is one.
    let missing =
      expandFilename(getTempDir()) / "moe_test_piped_missing_" & $getCurrentProcessId()
    e.openPipedText(PipedText(text: "one\n"), show = true, readonly = false)
    let refusals = e.listStartupFiles([missing, getTempDir()], readonly = false)
    check refusals == @["Not opened: " & getTempDir() & " is a directory"]
    check e.buffers.len == 2
    check e.activeBuffer.getLine(0) == "one"
    check e.buffers[1].fullPathString == missing

  test "A file that cannot be read is reported":
    if geteuid() == 0:
      skip()
    else:
      let e = createTestEditor()
      let path = getTempDir() / "moe_test_piped_unreadable_" & $getCurrentProcessId()
      writeFile(path, "a")
      setFilePermissions(path, {})
      defer:
        removeFile(path)
      let refusals = e.listStartupFiles([path], readonly = false)
      check refusals.len == 1
      check path in refusals[0]
      check e.buffers.len == 1

suite "startup_files - openStartupFiles":
  setup:
    let
      e = createTestEditor()
      dir = expandFilename(getTempDir()) / "moe_test_startup_" & $getCurrentProcessId()
      notes = dir / "notes.txt"
    createDir(dir)
    writeFile(notes, "notes\n")

  teardown:
    removeDir(dir)

  proc open(
      e: Editor,
      files: openArray[string],
      piped: Option[string],
      first = false,
      readonly = false,
      error = "",
  ): Result[(), string] =
    let text = piped.map(
      proc(s: string): PipedText =
        PipedText(text: s, error: error)
    )
    e.openStartupFiles(files, text, pipedTextFirst = first, readonly = readonly)

  test "A file comes before the piped text":
    check e.open([notes], some("one\n")).isOk
    check e.activeBuffer.getLine(0) == "notes"
    check e.buffers.len == 2
    check e.buffers[1].getLine(0) == "one"

  test "With -, the piped text comes before the file":
    check e.open([notes], some("one\n"), first = true).isOk
    check e.activeBuffer.getLine(0) == "one"
    check e.buffers.len == 2

  test "With -, an empty pipe does not bring the file forward":
    check e.open([notes], some(""), first = true).isOk
    check e.activeBuffer.fullPath.isNone
    check not e.activeBuffer.isModified
    check e.buffers.len == 2
    check e.buffers[1].fullPathString == notes

  test "Readonly applies to an empty piped buffer shown with -":
    check e.open([notes], some(""), first = true, readonly = true).isOk
    check e.activeBuffer.fullPath.isNone
    check e.activeBuffer.readOnly
    check not e.activeBuffer.isModified
    check e.buffers.len == 2
    check e.buffers[1].readOnly
    let e2 = createTestEditor()
    check e2.open([], some(""), first = true, readonly = true).isOk
    check e2.activeBuffer.readOnly
    check not e2.activeBuffer.isModified
    var config = newEditorConfig()
    config.standard.forceInsertMode = true
    let e3 = newEditor(config, newValidationResult())
    check e3.open([], some(""), first = true, readonly = true).isOk
    check e3.activeBuffer.readOnly
    check e3.state.mode == EditorMode.Normal

  test "An empty pipe adds no buffer":
    check e.open([notes], some("")).isOk
    check e.activeBuffer.getLine(0) == "notes"
    check e.buffers.len == 1

  test "With - but nothing piped in, the file is shown":
    check e.open([notes], none(string), first = true).isOk
    check e.activeBuffer.getLine(0) == "notes"
    check e.buffers.len == 1

  test "A directory opens the filer, the piped text behind it":
    check e.open([dir], some("one\n")).isOk
    check e.state.mode == EditorMode.Filer
    check e.buffers.anyIt(it.getLine(0) == "one")

  test "A first file that cannot be read gives way to the piped text":
    if geteuid() == 0:
      skip()
    else:
      let secret = dir / "secret.txt"
      writeFile(secret, "a")
      setFilePermissions(secret, {})
      check e.open([secret, notes], some("one\n")).isOk
      check e.activeBuffer.getLine(0) == "one"
      check e.activeBuffer.isModified
      check secret in e.state.statusMessage
      check e.buffers.len == 2
      check e.buffers[1].fullPathString == notes
      # Without any text to lose, it is an error.
      check createTestEditor().open([secret], some("")).isErr
      check createTestEditor().open([secret], none(string)).isErr
      let both = createTestEditor().open([secret], some(""), error = "Is a directory")
      check both.isErr
      check secret in both.error
      check "Cannot read stdin: Is a directory" in both.error
      var config = newEditorConfig()
      config.standard.forceInsertMode = true
      for readonly in [false, true]:
        let forced = newEditor(config, newValidationResult())
        check forced.open([secret], some("one\n"), readonly = readonly).isOk
        check forced.activeBuffer.getLine(0) == "one"
        check forced.buffers.len == 1
        check forced.activeBuffer.inTransaction == not readonly
        check forced.state.mode ==
          (if readonly: EditorMode.Normal else: EditorMode.Insert)

  test "A refusal goes below the other startup messages":
    e.state.setStatusQuiet("Config error: x")
    check e.open([dir], some("one\n"), first = true).isOk
    check e.state.statusMessage ==
      "Config error: x\nNot opened: " & dir & " is a directory"

  test "Several refusals take one line":
    e.state.setStatusQuiet("Config error: x")
    check e.open([dir, dir, dir], some("one\n"), first = true).isOk
    check e.state.statusMessage ==
      "Config error: x\nNot opened: " & dir &
      " is a directory (and 2 more, see :messages)"

  test "A read error is told at once though a file is shown":
    e.config.notification.popupNotifications = false
    # The file has a notice of its own.
    writeFile(notes, "caf\xE9\n")
    check e.open([notes], some("one\n"), error = "Connection reset").isOk
    e.tickBufferNotes()
    check e.activeBuffer.fullPathString == notes
    check "Connection reset" in e.state.statusMessage
    check "undecodable bytes" in e.state.statusMessage

  test "A notice names a file under the current directory by its short name":
    e.config.notification.popupNotifications = false
    writeFile(notes, "caf\xE9\n")
    let cwd = getCurrentDir()
    setCurrentDir(dir)
    defer:
      setCurrentDir(cwd)
    check e.open([notes], none(string)).isOk
    check e.state.statusMessage.startsWith("notes.txt: undecodable bytes")

  test "Stdin that gives only an error leaves the file open with a warning":
    for first in [false, true]:
      let shown =
        if first:
          createTestEditor()
        else:
          e
      check shown.open([notes], some(""), first = first, error = "Is a directory").isOk
      check shown.state.statusMessage == "Cannot read stdin: Is a directory"
      check shown.buffers.anyIt(it.fullPathString == notes)
      check shown.buffers.allIt(not it.isModified)

  test "Other notices of the hidden piped text wait until it is shown":
    e.config.notification.popupNotifications = false
    check e.open([notes], some("caf\xE9\n")).isOk
    e.tickBufferNotes()
    check e.state.statusMessage == ""
    check e.buffers[1].pendingNotices.len == 1

  test "Notices of the piped text do not hide a refusal":
    e.config.notification.popupNotifications = false
    check e.open([dir], some("caf\xE9\n"), first = true).isOk
    e.tickBufferNotes()
    check "is a directory" in e.state.statusMessage
    check "undecodable bytes" in e.state.statusMessage

  test "Readonly applies to the piped text and listed files with -":
    check e.open([notes], some("one\n"), first = true, readonly = true).isOk
    check e.activeBuffer.getLine(0) == "one"
    check e.activeBuffer.readOnly
    check e.buffers.len == 2
    check e.buffers[1].fullPathString == notes
    check e.buffers[1].readOnly

  test "Readonly applies to the first file and the hidden piped text":
    let extra = dir / "extra.txt"
    writeFile(extra, "extra\n")
    check e.open([notes, extra], some("one\n"), readonly = true).isOk
    check e.activeBuffer.getLine(0) == "notes"
    check e.activeBuffer.readOnly
    check e.buffers.len == 3
    for buf in e.buffers:
      check buf.readOnly
    let piped = e.buffers.filterIt(it.fullPath.isNone)
    check piped.len == 1
    check piped[0].getLine(0) == "one"

  test "Readonly applies when the first file fails and piped text is shown":
    if geteuid() == 0:
      skip()
    else:
      let secret = dir / "secret.txt"
      writeFile(secret, "a")
      setFilePermissions(secret, {})
      check e.open([secret, notes], some("one\n"), readonly = true).isOk
      check e.activeBuffer.getLine(0) == "one"
      check e.activeBuffer.readOnly
      check e.buffers.len == 2
      check e.buffers[1].fullPathString == notes
      check e.buffers[1].readOnly
