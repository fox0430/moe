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

## Tests for the exit sequence in moe.nim: preserving on a crash or a signal,
## the user's quit suppressing it, and teardown dying of a late signal.

import std/[deques, importutils, os, options, posix, sequtils, strutils, unittest]

import pkg/chronos
import pkg/celina/async/async_app {.all.}
import pkg/celina/async/async_io {.all.}
import pkg/celina/core/events

import ../src/moe {.all.}
import
  ../src/moepkg/[
    buffer, editor, config, config_loader, cmdline, logger, signal_watcher,
    deadly_signals, piped_stdin, recovery_format,
  ]
import ../src/moepkg/types/editor_types

privateAccess(Death)

proc defaultActions() =
  ## Run as if started from an interactive shell, whatever the runner ignores.
  for sig in DeadlySignals:
    var
      act = Sigaction(sa_handler: SIG_DFL)
      previous: Sigaction
    doAssert sigemptyset(act.sa_mask) == 0
    doAssert sigaction(sig, act, previous) == 0

defaultActions()

let TestRoot = getTempDir() / "moe_test_exit_sequence"

# Each scenario runs in a child: the watcher is process-wide and the sequence
# ends the process. The child's HOME points at `home`, so the recovery copy
# lands there through the real save path.

proc waitChild(pid: Pid, limit: Duration): cint =
  ## Wait up to `limit` for the child, then kill it rather than hang the run.
  let deadline = Moment.now() + limit
  while true:
    var status: cint
    let got = waitpid(pid, status, WNOHANG)
    if got == pid:
      return status
    doAssert got >= 0
    if Moment.now() >= deadline:
      discard kill(pid, SIGKILL)
      doAssert waitpid(pid, status, 0) == pid
      doAssert false
    sleep(10)

proc runChild(home: string, body: proc()): cint =
  ## Run `body` in a child with HOME and stderr redirected under `home`, and
  ## return its wait status.
  createDir(home)
  let pid = fork()
  doAssert pid >= 0
  if pid == 0:
    putEnv("HOME", home)
    let errFd = posix.open(cstring(home / "stderr"), O_WRONLY or O_CREAT, 0o600)
    discard dup2(errFd, STDERR_FILENO)
    # Uncaught here it reaches the test runner, and the child goes on to run
    # the remaining tests and report them as this scenario's result.
    try:
      body()
    except Exception as ex:
      stderr.writeLine "child failed: " & ex.msg
      stderr.writeLine ex.getStackTrace()
      exitnow(1)
    exitnow(0)
  waitChild(pid, 30.seconds)

proc recoverySessions(home: string): seq[string] =
  let base = home / ".cache/moe/crash_recovery"
  if dirExists(base):
    for kind, path in walkDir(base):
      if kind == pcDir:
        result.add path

proc savedCopies(home: string): seq[string] =
  ## The contents of every copy in every session under `home`.
  for session in recoverySessions(home):
    for kind, path in walkDir(session / PayloadDirName):
      if kind == pcFile:
        result.add readFile(path)

proc editedEditor(home: string): Editor =
  ## An editor holding a file with an unsaved edit.
  let path = home / "edited.txt"
  writeFile(path, "unsaved edit")
  result = newEditor(newEditorConfig(), newValidationResult())
  discard result.loadFile(path)
  let buf = result.activeBuffer()
  buf.markUnrecordedChange()
  buf.lastLoadedContent = none(ContentFingerprint)

proc watch(answer = 10.seconds, finish = 10.seconds) =
  ## Start the watcher with the loop running, or exit 3.
  if not startSignalWatcher(answer, finish):
    exitnow(3)
  loopAnswers()

when defined(linux):
  proc posix_openpt(flags: cint): cint {.importc, header: "<stdlib.h>".}
  proc grantpt(fd: cint): cint {.importc, header: "<stdlib.h>".}
  proc unlockpt(fd: cint): cint {.importc, header: "<stdlib.h>".}
  proc ptsname(fd: cint): cstring {.importc, header: "<stdlib.h>".}

let quietLog = initLogger(enabled = false)

suite "exit sequence - preserveAndExit":
  setup:
    removeDir(TestRoot)

  teardown:
    removeDir(TestRoot)

  test "A signal saves the unsaved buffer and dies of that signal":
    let home = TestRoot / "signal"
    let status = runChild(
      home,
      proc() =
        let e = editedEditor(home)
        e.preserveAndExit(
          nil, Death(kind: ckSignal, signal: SIGTERM), CmdLineConfig(), quietLog
        ),
    )
    check WIFSIGNALED(status)
    check WTERMSIG(status) == SIGTERM
    check savedCopies(home) == @["unsaved edit"]
    let report = readFile(home / "stderr")
    check "caught deadly signal TERM" in report
    check "Recovery files saved to" in report

  test "A crash saves the unsaved buffer and exits 1":
    let home = TestRoot / "crash"
    let status = runChild(
      home,
      proc() =
        let e = editedEditor(home)
        e.preserveAndExit(
          nil,
          Death(kind: ckCrash, exception: newException(ValueError, "boom")),
          CmdLineConfig(),
          quietLog,
        ),
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 1
    check savedCopies(home) == @["unsaved edit"]
    check "fatal error: boom" in readFile(home / "stderr")

  test "Nothing is saved once the user quit":
    let home = TestRoot / "quit"
    let status = runChild(
      home,
      proc() =
        let e = editedEditor(home)
        e.state.quitDecided = true
        e.preserveAndExit(
          nil, Death(kind: ckSignal, signal: SIGHUP), CmdLineConfig(), quietLog
        ),
    )
    check WIFSIGNALED(status)
    check WTERMSIG(status) == SIGHUP
    check recoverySessions(home).len == 0

  test "A nested death keeps the first death's signal and saves nothing more":
    let home = TestRoot / "nested"
    let status = runChild(
      home,
      proc() =
        let e = editedEditor(home)
        preserving = some(Death(kind: ckSignal, signal: SIGHUP))
        e.preserveAndExit(
          nil,
          Death(kind: ckCrash, exception: newException(ValueError, "nested")),
          CmdLineConfig(),
          quietLog,
        ),
    )
    check WIFSIGNALED(status)
    check WTERMSIG(status) == SIGHUP
    check recoverySessions(home).len == 0

suite "exit sequence - answerDeadlySignals":
  setup:
    removeDir(TestRoot)
    when not signalWatcherSupported:
      skip()

  teardown:
    removeDir(TestRoot)

  test "A signal before the user quit preserves":
    let home = TestRoot / "answer"
    let status = runChild(
      home,
      proc() =
        watch()
        let e = editedEditor(home)
        let answered = e.answerDeadlySignals(nil, CmdLineConfig(), quietLog)
        discard kill(getpid(), SIGTERM)
        discard waitFor answered.withTimeout(5.seconds)
        exitnow(7),
    )
    check WIFSIGNALED(status)
    check WTERMSIG(status) == SIGTERM
    check savedCopies(home) == @["unsaved edit"]

  test "A signal after the user quit winds down and teardown dies of it":
    let home = TestRoot / "windDown"
    let reachedTeardown = home / "teardown"
    let status = runChild(
      home,
      proc() =
        watch(500.milliseconds, 10.seconds)
        let e = editedEditor(home)
        e.state.quitDecided = true
        let answered = e.answerDeadlySignals(nil, CmdLineConfig(), quietLog)
        discard kill(getpid(), SIGHUP)
        discard waitFor answered.withTimeout(5.seconds)
        # Past the answer deadline: without winding down the watcher kills.
        sleep(900)
        writeFile(reachedTeardown, "")
        e.windDown(CmdLineConfig(), quietLog)
        exitnow(7),
    )
    check WIFSIGNALED(status)
    check WTERMSIG(status) == SIGHUP
    check fileExists(reachedTeardown)
    check recoverySessions(home).len == 0

proc piped(text: string): Option[PipedText] =
  some(PipedText(text: text))

suite "exit sequence - startSession":
  setup:
    removeDir(TestRoot)

  teardown:
    removeDir(TestRoot)

  test "A crash during a `+` command preserves the piped text":
    let home = TestRoot / "startCrash"
    let status = runChild(
      home,
      proc() =
        writeFile(home / "a.txt", "a\n")
        let e = newEditor(newEditorConfig(), newValidationResult())
        var replaced = 0
        e.activeBuffer.setContentReplacedHook(
          proc(b: TextBuffer) =
            inc replaced
            if replaced == 2:
              raise newException(IndexDefect, "boom")
        )
        # Listed, the text is in a buffer `+e!` does not touch.
        e.startSession(
          nil, parseCmdLine(@["+e!", home / "a.txt"]), quietLog, piped("piped\n")
        )
        exitnow(7),
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 1
    check savedCopies(home) == @["piped\n"]
    check "fatal error: boom" in readFile(home / "stderr")

  test "A crash while the first file loads preserves the piped text":
    let home = TestRoot / "loadCrash"
    let status = runChild(
      home,
      proc() =
        writeFile(home / "a.txt", "a\n")
        let e = newEditor(newEditorConfig(), newValidationResult())
        e.activeBuffer.setContentReplacedHook(
          proc(b: TextBuffer) =
            raise newException(IndexDefect, "boom")
        )
        e.startSession(nil, parseCmdLine(@[home / "a.txt"]), quietLog, piped("piped\n"))
        exitnow(7),
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 1
    check savedCopies(home) == @["piped\n"]
    check "fatal error: boom" in readFile(home / "stderr")

  test "A crash before there is an editor preserves the piped text":
    let home = TestRoot / "setUpCrash"
    let status = runChild(
      home,
      proc() =
        preservePipedText(
          PipedText(text: "piped\n"),
          newException(ValueError, "boom"),
          parseCmdLine(newSeq[string]()),
        ),
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 1
    check savedCopies(home) == @["piped\n"]
    check "fatal error: boom" in readFile(home / "stderr")

  when signalWatcherSupported:
    test "A signal while starting up preserves the piped text":
      let home = TestRoot / "startSignal"
      let status = runChild(
        home,
        proc() =
          writeFile(home / "a.txt", "a\n")
          if not startSignalWatcher(10.seconds, 10.seconds):
            exitnow(3)
          startupAnswers()
          let e = newEditor(newEditorConfig(), newValidationResult())
          e.activeBuffer.setContentReplacedHook(
            proc(b: TextBuffer) =
              discard kill(getpid(), SIGHUP)
              discard waitForTakenSignal(5.seconds)
          )
          # The `+` command after the signal must not run.
          e.startSession(
            nil,
            parseCmdLine(@["+w " & home / "ran", home / "a.txt"]),
            quietLog,
            piped("piped\n"),
          )
          exitnow(7),
      )
      check WIFSIGNALED(status)
      check WTERMSIG(status) == SIGHUP
      check savedCopies(home) == @["piped\n"]
      check not fileExists(home / "ran")

suite "exit sequence - takePipedText":
  setup:
    removeDir(TestRoot)

  teardown:
    removeDir(TestRoot)

  test "Refused before the read when stdout is not a terminal":
    let home = TestRoot / "stdoutFile"
    var fds: array[2, cint]
    doAssert pipe(fds) == 0
    doAssert write(fds[1], "piped\n".cstring, 6) == 6
    discard close(fds[1])
    let status = runChild(
      home,
      proc() =
        let outFd = posix.open(cstring(home / "out"), O_WRONLY or O_CREAT, 0o600)
        discard dup2(outFd, STDOUT_FILENO)
        discard dup2(fds[0], STDIN_FILENO)
        discard takePipedText(hasFiles = false)
        exitnow(7),
    )
    var left: array[16, char]
    check read(fds[0], left[0].addr, left.len) == 6
    discard close(fds[0])
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 1
    check "stdout is not a terminal" in readFile(home / "stderr")

  when defined(linux):
    test "What was read before an error is kept, with the terminal on stdin":
      let home = TestRoot / "readError"
      let status = runChild(
        home,
        proc() =
          let master = posix_openpt(O_RDWR or O_NOCTTY)
          if master < 0 or grantpt(master) != 0 or unlockpt(master) != 0:
            exitnow(3)
          let slave = posix.open(ptsname(master), O_RDWR or O_NOCTTY)
          var fds: array[2, cint]
          if slave < 0 or dup2(slave, STDOUT_FILENO) < 0 or
              socketpair(posix.AF_UNIX, posix.SOCK_STREAM, 0, fds) != 0:
            exitnow(3)
          # Closed with input unread, the other end is reset once it is drained.
          discard write(fds[1], "piped\n".cstring, 6)
          discard write(fds[0], "x".cstring, 1)
          discard close(fds[1])
          discard dup2(fds[0], STDIN_FILENO)
          let piped = takePipedText(hasFiles = false)
          if piped.isNone or piped.get.text != "piped\n" or piped.get.error.len == 0:
            exitnow(4)
          exitnow(if isatty(STDIN_FILENO) == 1: 7 else: 5),
      )
      check WIFEXITED(status)
      check WEXITSTATUS(status) == 7

    test "An error with no text ends moe only without a file to open":
      for hasFiles in [false, true]:
        let home = TestRoot / "onlyError" & $hasFiles
        let status = runChild(
          home,
          proc() =
            let master = posix_openpt(O_RDWR or O_NOCTTY)
            if master < 0 or grantpt(master) != 0 or unlockpt(master) != 0:
              exitnow(3)
            let
              slave = posix.open(ptsname(master), O_RDWR or O_NOCTTY)
              dirFd = posix.open("/", O_RDONLY)
            if slave < 0 or dup2(slave, STDOUT_FILENO) < 0 or
                dup2(dirFd, STDIN_FILENO) < 0:
              exitnow(3)
            let piped = takePipedText(hasFiles)
            if piped.isNone or piped.get.text.len > 0 or piped.get.error.len == 0:
              exitnow(4)
            exitnow(if isatty(STDIN_FILENO) == 1: 7 else: 5),
        )
        check WIFEXITED(status)
        check WEXITSTATUS(status) == (if hasFiles: 7 else: 1)
        check ("cannot read stdin" in readFile(home / "stderr")) == not hasFiles

suite "exit sequence - windDown":
  setup:
    removeDir(TestRoot)

  teardown:
    removeDir(TestRoot)

  test "Without a signal teardown returns":
    let home = TestRoot / "clean"
    let status = runChild(
      home,
      proc() =
        let e = editedEditor(home)
        e.windDown(CmdLineConfig(), quietLog),
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 0

suite "exit sequence - waitUntilWritable":
  setup:
    removeDir(TestRoot)

  teardown:
    removeDir(TestRoot)

  proc fullPipe(): array[2, cint] =
    doAssert pipe(result) == 0
    doAssert fcntl(result[1], F_SETFL, O_NONBLOCK) == 0
    var chunk: array[4096, char]
    while write(result[1], chunk[0].addr, chunk.len) > 0:
      discard

  test "Waits for a stalled reader to drain":
    let status = runChild(
      TestRoot / "drain",
      proc() =
        let
          fds = fullPipe()
          start = Moment.now() # Before the fork, so load only lengthens the wait.
          pid = fork()
        doAssert pid >= 0
        if pid == 0:
          sleep(300)
          var chunk: array[4096, char]
          for _ in 0 ..< 4:
            discard read(fds[0], chunk[0].addr, chunk.len)
          exitnow(0)
        # `fds[0]` stays open here, so the write below has a reader.
        doAssert waitUntilWritable(fds[1], 20.seconds)
        doAssert Moment.now() - start >= 300.milliseconds
        doAssert write(fds[1], "x".cstring, 1) == 1
        exitnow(0),
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 0

  test "Returns when the reader is gone":
    let status = runChild(
      TestRoot / "gone",
      proc() =
        let fds = fullPipe()
        discard close(fds[0])
        doAssert waitUntilWritable(fds[1], 20.seconds)
        exitnow(0),
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 0

  test "Gives up at the limit":
    let status = runChild(
      TestRoot / "limit",
      proc() =
        let
          fds = fullPipe()
          start = Moment.now()
        doAssert not waitUntilWritable(fds[1], 300.milliseconds)
        doAssert Moment.now() - start >= 300.milliseconds
        exitnow(0),
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 0

  when signalWatcherSupported:
    test "A signal ends the wait, unless it is the one being died of":
      let status = runChild(
        TestRoot / "signal",
        proc() =
          watch(20.seconds, 20.seconds)
          let fds = fullPipe()
          discard kill(getpid(), SIGTERM)
          doAssert waitForTakenSignal(5.seconds) == SIGTERM
          var start = Moment.now()
          doAssert not waitUntilWritable(fds[1], 10.seconds)
          doAssert Moment.now() - start < 5.seconds
          start = Moment.now()
          doAssert not waitUntilWritable(fds[1], 300.milliseconds, SIGTERM)
          doAssert Moment.now() - start >= 300.milliseconds
          exitnow(0),
      )
      check WIFEXITED(status)
      check WEXITSTATUS(status) == 0

suite "exit sequence - settle":
  setup:
    removeDir(TestRoot)
    when not signalWatcherSupported:
      skip()

  teardown:
    removeDir(TestRoot)

  test "A signal after settle ends the process at once":
    let home = TestRoot / "settled"
    let status = runChild(
      home,
      proc() =
        # Both deadlines long, so only the settled stage can end this child.
        watch(10.seconds, 10.seconds)
        beginWindingDown()
        settle()
        discard kill(getpid(), SIGHUP)
        # Without settle() the watcher only hands the signal on, and the
        # finish deadline is ten seconds out.
        sleep(2000)
        exitnow(7),
    )
    check WIFSIGNALED(status)
    check WTERMSIG(status) == SIGHUP

  test "Teardown settles the watcher, so a later signal ends the process":
    let home = TestRoot / "settledByTeardown"
    let status = runChild(
      home,
      proc() =
        watch(10.seconds, 10.seconds)
        let e = editedEditor(home)
        e.windDown(CmdLineConfig(), quietLog)
        # Nothing was taken yet, so the teardown above returned.
        discard kill(getpid(), SIGHUP)
        # Only the stage teardown left can end this child: without the settle()
        # inside windDown the watcher hands the signal on until the finish
        # deadline ten seconds out.
        sleep(2000)
        exitnow(7),
    )
    check WIFSIGNALED(status)
    check WTERMSIG(status) == SIGHUP
    check recoverySessions(home).len == 0

  test "A child that raises is contained":
    let home = TestRoot / "raiseChild"
    let status = runChild(
      home,
      proc() =
        raise newException(ValueError, "child blew up"),
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 1
    check "child blew up" in readFile(home / "stderr")

suite "exit sequence - crashDeath":
  setup:
    removeDir(TestRoot)
    when not signalWatcherSupported:
      skip()

  teardown:
    removeDir(TestRoot)

  test "A crash that is not I/O does not wait for a signal":
    let status = runChild(
      TestRoot / "logic",
      proc() =
        watch()
        let started = Moment.now()
        let death = crashDeath(newException(ValueError, "logic"))
        if death.kind != ckCrash:
          exitnow(7)
        if Moment.now() - started > 100.milliseconds:
          exitnow(8)
      ,
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 0

  test "An I/O crash takes a signal that follows shortly as the cause":
    let status = runChild(
      TestRoot / "hangup",
      proc() =
        watch()
        var t: Thread[void]
        createThread(
          t,
          proc() {.thread.} =
            sleep(50)
            discard kill(getpid(), SIGHUP),
        )
        let death = crashDeath(newException(IOError, "tty gone"))
        joinThread(t)
        if death.kind != ckSignal or death.signal != SIGHUP:
          exitnow(7)
        if death.detail != "HUP: tty gone":
          exitnow(8)
      ,
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 0

  test "An I/O crash without a signal is a crash after the wait":
    let status = runChild(
      TestRoot / "ioOnly",
      proc() =
        watch()
        let started = Moment.now()
        let death = crashDeath(newException(OSError, "write failed"))
        if death.kind != ckCrash:
          exitnow(7)
        if Moment.now() - started < 150.milliseconds:
          exitnow(8)
      ,
    )
    check WIFEXITED(status)
    check WEXITSTATUS(status) == 0

suite "blockingWait - InputClosed":
  test "InputClosed stops a wait and is given back by finish":
    privateAccess(AsyncApp)
    privateAccess(AsyncInputReader)
    let app = newAsyncApp()
    app.inputReader = AsyncInputReader(closed: true)
    app.typeahead = initDeque[Event]()
    app.unreadEvents([Event(kind: EventKind.InputClosed)])

    let wait = blockingWait(app)
    check wait.interrupted()
    wait.finish()

    let events = app.readAvailableEvents()
    check events.len == 1
    check events[0].kind == EventKind.InputClosed

  proc appWithInput(stdinFd: cint, events: openArray[Event]): AsyncApp =
    privateAccess(AsyncApp)
    privateAccess(AsyncInputReader)
    result = newAsyncApp()
    result.inputReader = AsyncInputReader(usePolling: true, stdinFd: stdinFd)
    result.typeahead = initDeque[Event]()
    result.unreadEvents(events)

  proc keyEvent(ch: string): Event =
    Event(kind: EventKind.Key, key: KeyEvent(code: KeyCode.Char, char: ch))

  test "a wait in a replay gives the replay's input back in order":
    var fds: array[2, cint]
    require pipe(fds) == 0
    defer:
      discard close(fds[0])
      discard close(fds[1])
    let app = appWithInput(fds[0], [keyEvent("a")])

    let wait = blockingWait(app)
    check wait.breakcheck() == bcNone
    app.unreadEvents([keyEvent("b")])
    check not wait.interrupted()
    wait.finish()
    check wait.breakcheck() == bcNone
    wait.finish()

    let events = app.readAvailableEvents()
    check events.mapIt(it.key.char) == @["a", "b"]

  test "a Ctrl-C in a wait drops what the replay around it read before":
    var fds: array[2, cint]
    require pipe(fds) == 0
    defer:
      discard close(fds[0])
      discard close(fds[1])
    let app = appWithInput(fds[0], [keyEvent("d"), keyEvent("d")])

    let wait = blockingWait(app)
    check wait.breakcheck() == bcNone
    app.unreadEvents([Event(kind: EventKind.Quit)])
    check wait.interrupted()
    wait.finish()
    # The replay ends with the wait's failure.
    wait.finish()

    check app.readAvailableEvents().len == 0

  test "a large paste does not stop a replay, and is all kept":
    var fds: array[2, cint]
    require pipe(fds) == 0
    defer:
      discard close(fds[0])
      discard close(fds[1])
    const PasteLen = 2 shl 20
    let
      paste = Event(kind: EventKind.Paste, pastedText: "x".repeat(PasteLen))
      app = appWithInput(fds[0], [keyEvent("o"), paste, keyEvent("z")])

    let wait = blockingWait(app)
    check wait.breakcheck() == bcNone
    wait.finish()

    let events = app.readAvailableEvents()
    require events.len == 3
    check events[0].key.char == "o"
    check events[1].pastedText.len == PasteLen
    check events[2].key.char == "z"
