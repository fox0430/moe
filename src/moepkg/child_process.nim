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

## Starting a child process and waiting for it.
##
## On Linux and macOS chronos never starts a child: it changes the whole
## process's directory around the spawn, lets the child inherit descriptors
## that are not close-on-exec, and learns of the exit from SIGCHLD, which
## another thread's dispatcher can take first. The child is started here, by
## `posix_spawnp` where libc can do everything asked of it in the child, and
## on Linux by fork and exec otherwise. Either way it enters its working
## directory itself, reads /dev/null or a pipe, holds no descriptor of moe's,
## and leads a process group of its own. The start is over when the call
## returns. The exit is read from a pidfd on Linux and from kqueue on macOS,
## or polled for.
##
## Only `release` reaps, or `abandonChildren` at a teardown. Until then the
## pid, and the number of the group it leads, stay the child's even after it
## has exited, so a signal never reaches somebody else's process and a kill
## after a timeout still takes out what the command left running in its group.
##
## macOS needs 10.15 or later to start a child in a working directory.
##
## Elsewhere (Windows and the BSDs) chronos starts the child and its one wait
## reaps it. A signal can then race that reap, and the start changes moe's
## directory for its duration.

import std/[options, oserrors]

import pkg/[results, chronos]
import pkg/chronos/[asyncproc, streams/asyncstream]

when defined(posix):
  import std/posix

const ownStart = defined(linux) or defined(macosx)
  ## Whether the child is started here rather than by chronos.

when ownStart:
  from pkg/chronos/osutils import DescriptorFlag, createOsPipe
  import logger, posix_spawn_setup, posix_wait
when defined(linux):
  import fork_exec_linux

type
  ChildStdin* = enum
    csNull ## /dev/null: nothing to read, and never the terminal.
    csPipe ## A pipe the caller writes through `stdinStream`.

  ChildStderr* = enum
    ceMerge ## Into standard output.
    cePipe ## A pipe of its own, read through `stderrStream`.

  ChildFate* = enum
    ## What is known of a child, and so what its pid may still be used for.
    cfRunning ## Not seen to exit.
    cfExited
      ## Exited, unreaped: the pid and its group's number are still the
      ## child's, so a signal to them reaches nobody else.
    cfReaped ## Reaped: the pid may be somebody else's now.
    cfUnknown
      ## Waiting for it failed, or it outlived its kill and was left to be
      ## reaped later: how it ended is not known, and the pid is not this
      ## handle's to use.

  ChildEnd = object
    case fate: ChildFate
    of cfExited, cfReaped:
      status: int ## How it ended, as a shell reports it.
    of cfRunning, cfUnknown:
      discard

  ChildProcess* = ref object ## A started child and the one record of its life.
    ending: ChildEnd
    signalledRunning: bool ## `terminate` or `kill` reached it while it was known to run.
    releasing: FutureBase ## The one `release`; nil until it starts.
    stdinMode: ChildStdin
    stderrMode: ChildStderr
    when ownStart:
      childPid: int
      pidfd: cint ## -1 without one, or once closed.
      when defined(macosx):
        exitWatch: int
          ## The kqueue watch on the pid; -1 without one. chronos's ids for
          ## these are negative, so -1 is the only one never handed out.
        exitWatchClosed: bool ## Never watched again: the pid may be reused.
      exitReady: Future[void]
        ## Completes once the dispatcher says the child exited, or once the
        ## watch is closed; shared by every waiter. nil until the first wait.
      stdinWriter: AsyncStreamWriter
      stdoutReader: AsyncStreamReader
      stderrReader: AsyncStreamReader
    else:
      process: AsyncProcessRef
      exitWait: FutureBase
        ## The one wait on `process`, which reaps it: chronos refuses a second
        ## at once, and a reap outside it leaves it waiting forever.

const ReleaseGrace = 2.seconds
  ## How long `release` waits for a killed child before leaving it to be
  ## reaped later.

when ownStart:
  const
    PollFirst = 10.milliseconds
    PollMax = 250.milliseconds

proc pid*(c: ChildProcess): int =
  when ownStart: c.childPid else: c.process.pid

proc fate*(c: ChildProcess): ChildFate =
  ## As last learnt; `running` and the waits learn more.
  c.ending.fate

proc released*(c: ChildProcess): bool =
  ## Whether `release` has begun: the pipes are closed or closing.
  not c.releasing.isNil

var unreleased {.threadvar.}: seq[ChildProcess]
  ## Children started on this thread whose release has not finished.

proc forget(c: ChildProcess) =
  for i, kept in unreleased:
    if kept == c:
      unreleased.del(i)
      return

proc signalled*(c: ChildProcess): bool =
  ## Whether `terminate` or `kill` reached the child while it ran, so that how
  ## it ended may be the signal's doing rather than its own.
  c.signalledRunning

proc exitCode*(c: ChildProcess): Option[int] =
  ## How the child ended, as a shell reports it; none until then, or if that
  ## is not known.
  case c.ending.fate
  of cfExited, cfReaped:
    some(c.ending.status)
  of cfRunning, cfUnknown:
    none(int)

proc stdinStream*(c: ChildProcess): AsyncStreamWriter =
  ## nil unless standard input is a pipe.
  if c.stdinMode != csPipe:
    return nil
  when ownStart:
    c.stdinWriter
  else:
    c.process.stdinStream()

proc stdoutStream*(c: ChildProcess): AsyncStreamReader =
  when ownStart:
    c.stdoutReader
  else:
    c.process.stdoutStream()

proc stderrStream*(c: ChildProcess): AsyncStreamReader =
  ## nil when standard error is merged into standard output.
  if c.stderrMode != cePipe:
    return nil
  when ownStart:
    c.stderrReader
  else:
    c.process.stderrStream()

when ownStart:
  proc observe(c: ChildProcess) =
    ## Learn whether a running child has exited, without reaping it.
    if c.ending.fate != cfRunning:
      return
    var info: SigInfo
    if waitidRetrying(c.childPid, info, WEXITED or WNOHANG or WNOWAIT) != 0:
      # Not moe's child any more: nothing about it can be learnt now.
      c.ending = ChildEnd(fate: cfUnknown)
    elif info.exited:
      c.ending = ChildEnd(fate: cfExited, status: decodeSiginfo(info))

  proc reap(c: ChildProcess) =
    ## Reap a child seen to exit.
    if c.ending.fate != cfExited:
      return
    var info: SigInfo
    discard waitidRetrying(c.childPid, info, WEXITED or WNOHANG)
    c.ending = ChildEnd(fate: cfReaped, status: c.ending.status)

  proc leaveToReaper(c: ChildProcess) =
    ## Hand an unreaped child over to `reapLeft`, which owns its pid from then
    ## on.
    if not leaveToReaper(c.childPid):
      logWarn "child_process",
        "Process " & $c.childPid & " outlived its kill with no room to track it: " &
          "it stays a zombie until moe exits"
    c.ending = ChildEnd(fate: cfUnknown)

  proc canWatchExit(c: ChildProcess): bool =
    when defined(macosx):
      not c.exitWatchClosed
    else:
      c.pidfd >= 0

  proc watchExit(c: ChildProcess): Result[Future[void], OSErrorCode] =
    ## `exitReady`, registering with the dispatcher only once.
    if not c.exitReady.isNil:
      return ok(c.exitReady)
    when defined(macosx):
      # EVFILT_PROC, which does not reap. ESRCH when the child is already a
      # zombie: the caller's observe then sees the exit.
      let ready = newFuture[void]("child.exit")
      proc onExit(udata: pointer) {.gcsafe, raises: [].} =
        if c.exitWatch != -1:
          discard removeProcess2(ProcessHandle(c.exitWatch))
          c.exitWatch = -1
        if not ready.finished:
          ready.complete()

      c.exitWatch = int(?addProcess2(c.childPid, onExit))
      c.exitReady = ready
      # An exit just before the watch was added may not be reported.
      c.observe()
      if c.ending.fate != cfRunning:
        onExit(nil)
      ok(ready)
    else:
      let
        fd = AsyncFD(c.pidfd)
        ready = newFuture[void]("child.exit")
      proc onExit(udata: pointer) {.gcsafe, raises: [].} =
        discard removeReader2(fd)
        if not ready.finished:
          ready.complete()

      ?register2(fd)
      let added = addReader2(fd, onExit)
      if added.isErr:
        discard unregister2(fd)
        return err(added.error)
      c.exitReady = ready
      ok(ready)

  proc closeExitWatch(c: ChildProcess) =
    ## Let go of the pidfd or the kqueue watch. Waiters on it go on by
    ## polling.
    when defined(macosx):
      c.exitWatchClosed = true
      if c.exitWatch != -1:
        discard removeProcess2(ProcessHandle(c.exitWatch))
        c.exitWatch = -1
      if not c.exitReady.isNil and not c.exitReady.finished:
        c.exitReady.complete()
    else:
      if c.pidfd < 0:
        return
      if not c.exitReady.isNil:
        # Out of the dispatcher before the number can be reused.
        discard removeReader2(AsyncFD(c.pidfd))
        discard unregister2(AsyncFD(c.pidfd))
        if not c.exitReady.finished:
          c.exitReady.complete()
      discard posix.close(c.pidfd)
      c.pidfd = -1

  proc running*(c: ChildProcess): bool =
    ## Whether the child is known to run still.
    c.observe()
    c.ending.fate == cfRunning

  proc signal(c: ChildProcess, sig: cint) =
    ## Signal the child and everything in the process group it leads, as long
    ## as the pid is still its own.
    c.observe()
    if c.ending.fate notin {cfRunning, cfExited}:
      return
    if c.ending.fate == cfRunning:
      c.signalledRunning = true
    let pid = Pid(c.childPid)
    # The child by its pid too only when it has left the group, so it is not
    # signalled twice.
    if posix.kill(-pid, sig) != 0 or getpgid(pid) != pid:
      discard posix.kill(pid, sig)

  proc terminate*(c: ChildProcess) =
    ## SIGTERM the child and everything it started.
    c.signal(SIGTERM)

  proc kill*(c: ChildProcess) =
    ## SIGKILL the child and everything it started.
    c.signal(SIGKILL)

  proc waitForExit*(
      c: ChildProcess
  ): Future[int] {.async: (raises: [AsyncProcessError, CancelledError]).} =
    ## Wait for the child to exit and return how it ended. Any number of
    ## waiters may overlap. Raises when how it ended is not known.
    c.observe()
    if c.ending.fate == cfRunning and c.canWatchExit():
      let ready = c.watchExit()
      if ready.isOk:
        await ready.get.join()
      c.observe()
    var pause = PollFirst
    # Without a watch, or once it is closed or refused by the dispatcher.
    while c.ending.fate == cfRunning:
      await sleepAsync(pause)
      pause = min(pause * 2, PollMax)
      c.observe()
    case c.ending.fate
    of cfExited, cfReaped:
      return c.ending.status
    of cfRunning, cfUnknown:
      raise newException(AsyncProcessError, "How the process ended is not known")

  proc closePipes(c: ChildProcess) {.async: (raises: []).} =
    if not c.stdinWriter.isNil:
      await c.stdinWriter.closeWait()
      await c.stdinWriter.tsource.closeWait()
    if not c.stdoutReader.isNil:
      await c.stdoutReader.closeWait()
      await c.stdoutReader.tsource.closeWait()
    if not c.stderrReader.isNil:
      await c.stderrReader.closeWait()
      await c.stderrReader.tsource.closeWait()

  proc settle(c: ChildProcess) {.async: (raises: []).} =
    ## The one release of `c`.
    if c.running():
      c.kill()
      try:
        discard await c.waitForExit().wait(ReleaseGrace)
      except AsyncTimeoutError, AsyncProcessError, CancelledError:
        discard
    await c.closePipes()
    c.closeExitWatch()
    case c.ending.fate
    of cfExited:
      c.reap()
    of cfRunning:
      # Alive past a SIGKILL: uninterruptible sleep.
      c.leaveToReaper()
    of cfReaped, cfUnknown:
      discard
    c.forget()
    discard reapLeft()

else:
  proc waitChronos(c: ChildProcess) {.async: (raises: []).} =
    try:
      let status = await c.process.waitForExit()
      c.ending = ChildEnd(fate: cfReaped, status: status)
    except AsyncProcessError, CancelledError:
      c.ending = ChildEnd(fate: cfUnknown)

  proc startWait(c: ChildProcess) =
    if c.exitWait.isNil and c.ending.fate == cfRunning:
      c.exitWait = c.waitChronos()

  proc running*(c: ChildProcess): bool =
    ## Whether the child is known to run still. Learnt from the one wait, so
    ## the answer lags the exit by a turn of the dispatcher.
    c.startWait()
    c.ending.fate == cfRunning

  proc signal(c: ChildProcess, sig: cint) =
    if c.ending.fate != cfRunning:
      return
    # The fate is learnt only through the one wait, which may not have begun
    # yet, so a child that has exited may count as signalled.
    c.signalledRunning = true
    when defined(posix):
      let pid = Pid(c.process.pid)
      if posix.kill(-pid, sig) != 0 or getpgid(pid) != pid:
        discard posix.kill(pid, sig)
    else:
      discard (if sig == 9: c.process.kill() else: c.process.terminate())

  proc terminate*(c: ChildProcess) =
    ## SIGTERM the child and everything it started.
    c.signal(15)

  proc kill*(c: ChildProcess) =
    ## SIGKILL the child and everything it started.
    c.signal(9)

  proc waitForExit*(
      c: ChildProcess
  ): Future[int] {.async: (raises: [AsyncProcessError, CancelledError]).} =
    ## Wait for the child to exit and return how it ended. Any number of
    ## waiters may overlap. Raises when how it ended is not known.
    c.startWait()
    if not c.exitWait.isNil:
      # Joined, not awaited: one waiter's cancellation is not the others'.
      await c.exitWait.join()
    case c.ending.fate
    of cfExited, cfReaped:
      return c.ending.status
    of cfRunning, cfUnknown:
      raise newException(AsyncProcessError, "How the process ended is not known")

  proc settle(c: ChildProcess) {.async: (raises: []).} =
    if c.running():
      c.kill()
      try:
        discard await c.waitForExit().wait(ReleaseGrace)
      except AsyncTimeoutError, AsyncProcessError, CancelledError:
        discard
    # A wait still pending reaps the child once it exits.
    await c.process.closeWait()
    c.forget()

proc release*(c: ChildProcess) {.async: (raises: []).} =
  ## Let the child go: stopped if it still runs, reaped, pipes closed. A child
  ## that outlives the kill by `ReleaseGrace` (uninterruptible sleep) is
  ## reaped once it exits. Every call waits for the one release, which no
  ## cancellation cuts short.
  if c.releasing.isNil:
    c.releasing = c.settle()
  await noCancel c.releasing.join()

proc abandonChildren*(wait: Duration) =
  ## Kill every child started on this thread and not released yet, whichever
  ## editor started it, for a teardown whose event loop turns no more. On Linux
  ## and macOS each is reaped, waiting up to `wait` in all; one still running
  ## then is handed to `reapLeft` with its pid, which the handle never uses
  ## again. Elsewhere chronos's wait owns the reap.
  let children = move(unreleased)
  for c in children:
    c.kill()
  when ownStart:
    let deadline = Moment.now() + wait
    for c in children:
      c.observe()
      while c.ending.fate == cfRunning and Moment.now() < deadline:
        discard usleep(5_000)
        c.observe()
      # Out of the dispatcher before the reap, as in `settle`.
      c.closeExitWatch()
      case c.ending.fate
      of cfExited:
        c.reap()
      of cfRunning:
        c.leaveToReaper()
      of cfReaped, cfUnknown:
        discard

when defined(linux):
  # The syscall number differs between architectures; the header knows it.
  {.
    emit: """/*TYPESECTION*/
#include <errno.h>
#include <sys/syscall.h>
#include <unistd.h>
static int moePidfdOpen(int pid) {
  /* Android's seccomp may kill a process for asking. */
#if defined(SYS_pidfd_open) && !defined(__ANDROID__)
  return (int)syscall(SYS_pidfd_open, pid, 0);
#else
  errno = ENOSYS;
  return -1;
#endif
}
"""
  .}
  proc moePidfdOpen(pid: cint): cint {.importc, nodecl.}

  const forkAlways = defined(moeSpawnViaFork)
    ## Start every child with fork and exec, so the tests exercise both ways.
elif defined(moeSpawnViaFork):
  {.error: "moeSpawnViaFork is Linux's: elsewhere there is no fork path".}

when ownStart:
  proc posixSpawnSuffices(workingDir: string): bool =
    ## Whether libc's `posix_spawn` can do all a start needs in the child.
    ## macOS has entered the directory in the child since 10.15, and always
    ## closes the rest.
    when defined(linux):
      not forkAlways and canCloseInherited() and
        (workingDir.len == 0 or canChdirInChild())
    else:
      workingDir.len == 0 or canChdirInChild()

  proc spawnWithPosixSpawn(
      command, workingDir: string, args: seq[string], input, output, errors: cint
  ): Result[Pid, OSErrorCode] =
    proc addActions(actions: var Tposix_spawn_file_actions): cint =
      result = posix_spawn_file_actions_adddup2(actions, input, 0)
      if result == 0:
        result = posix_spawn_file_actions_adddup2(actions, output, 1)
      if result == 0:
        result = posix_spawn_file_actions_adddup2(actions, errors, 2)
      if result == 0 and workingDir.len > 0:
        result = chdirInChild(actions, workingDir)
      if result == 0:
        result = closeInherited(actions)

    var pid: Pid
    let rc = spawnChild(pid, command, @[command] & args, ownGroup = true, addActions)
    if rc != 0:
      return err(OSErrorCode(rc))
    ok(pid)

  proc closeIfOpen(fd: var cint) =
    if fd >= 0:
      discard posix.close(fd)
      fd = -1

  proc transportOf(fd: var cint): Result[StreamTransport, OSErrorCode] =
    ## The chronos transport over the parent's end of a pipe, which owns the
    ## descriptor from then on.
    let transport = ?fromPipe2(AsyncFD(fd))
    fd = -1
    ok(transport)

  proc makePipe(
      pipe: var array[2, cint], parentReads: bool
  ): Result[void, OSErrorCode] =
    ## Close-on-exec, for children started later. From the start where there is
    ## pipe2; macOS has none, so a child another thread starts between the two
    ## steps inherits these.
    let
      parent = {DescriptorFlag.CloseOnExec, DescriptorFlag.NonBlock}
      child = {DescriptorFlag.CloseOnExec}
    let fds =
      ?(if parentReads: createOsPipe(parent, child)
      else: createOsPipe(child, parent))
    pipe = [fds.read, fds.write]
    ok()

  proc startChild*(
      command, workingDir: string,
      args: seq[string],
      stdinMode = csNull,
      stderrMode = ceMerge,
  ): Result[ChildProcess, string] =
    ## Start `command` (looked up on PATH) in `workingDir`, or in moe's own
    ## when empty, as the leader of a process group of its own. The child
    ## exists when this returns, and its handle must be released.
    discard reapLeft()
    var
      output: array[2, cint] = [cint(-1), cint(-1)]
      errors: array[2, cint] = [cint(-1), cint(-1)]
      input: array[2, cint] = [cint(-1), cint(-1)]
    template closeAll() =
      for fd in output.mitems:
        closeIfOpen(fd)
      for fd in errors.mitems:
        closeIfOpen(fd)
      for fd in input.mitems:
        closeIfOpen(fd)

    template failWith(what: string, code: OSErrorCode) =
      closeAll()
      return err(what & ": " & osErrorMsg(code))

    template pipeOrFail(pipe: var array[2, cint], parentReads: bool) =
      let made = makePipe(pipe, parentReads)
      if made.isErr:
        failWith("Unable to create a pipe", made.error)

    pipeOrFail(output, parentReads = true)
    if stderrMode == cePipe:
      pipeOrFail(errors, parentReads = true)
    case stdinMode
    of csPipe:
      pipeOrFail(input, parentReads = false)
    of csNull:
      input[0] = posix.open("/dev/null", O_RDONLY or O_CLOEXEC)
      if input[0] < 0:
        # Better no command than one reading the keys meant for moe.
        failWith("Unable to open /dev/null", osLastError())

    let
      errorTarget =
        if stderrMode == cePipe:
          errors[1]
        else:
          output[1]
      spawned =
        if posixSpawnSuffices(workingDir):
          spawnWithPosixSpawn(
            command, workingDir, args, input[0], output[1], errorTarget
          )
        else:
          when defined(linux):
            forkExec(command, workingDir, args, input[0], output[1], errorTarget)
          else:
            # A macOS before 10.15, which cannot enter the directory in the
            # child.
            Result[Pid, OSErrorCode].err(OSErrorCode(posix.ENOSYS))
    # The child's ends are the child's now.
    closeIfOpen(output[1])
    closeIfOpen(errors[1])
    closeIfOpen(input[0])
    if spawned.isErr:
      failWith("Unable to start a process", spawned.error)

    let pid = spawned.get
    let child = ChildProcess(
      childPid: int(pid),
      # -1 off Linux and before Linux 5.3.
      pidfd:
        when defined(linux):
          moePidfdOpen(cint(pid))
        else:
          -1,
      stdinMode: stdinMode,
      stderrMode: stderrMode,
    )
    when defined(macosx):
      child.exitWatch = -1
    unreleased.add child
    var failure = OSErrorCode(0)
    let transport = transportOf(output[0])
    if transport.isOk:
      child.stdoutReader = newAsyncStreamReader(transport.get)
    else:
      failure = transport.error
    if stderrMode == cePipe and failure == OSErrorCode(0):
      let transport = transportOf(errors[0])
      if transport.isOk:
        child.stderrReader = newAsyncStreamReader(transport.get)
      else:
        failure = transport.error
    if stdinMode == csPipe and failure == OSErrorCode(0):
      let transport = transportOf(input[1])
      if transport.isOk:
        child.stdinWriter = newAsyncStreamWriter(transport.get)
      else:
        failure = transport.error
    if failure != OSErrorCode(0):
      # Started, but not in a state to be run: stopped, reaped and released in
      # the background, with the streams made so far.
      closeAll()
      asyncSpawn child.release()
      return err("Unable to reach the process: " & osErrorMsg(failure))
    ok(child)

else:
  proc startChild*(
      command, workingDir: string,
      args: seq[string],
      stdinMode = csNull,
      stderrMode = ceMerge,
  ): Result[ChildProcess, string] =
    ## Start `command` (looked up on PATH) in `workingDir`, or in moe's own
    ## when empty, as the leader of a process group of its own. The child
    ## exists when this returns, and its handle must be released.
    var options = {AsyncProcessOption.UsePath, AsyncProcessOption.ProcessGroup}
    if stderrMode == ceMerge:
      options.incl AsyncProcessOption.StdErrToStdOut
    var stdinHandle = ProcessStreamHandle.init()
    var devNull: cint = -1
    when defined(posix):
      if stdinMode == csNull:
        devNull = posix.open("/dev/null", O_RDONLY or O_CLOEXEC)
        if devNull < 0:
          # Better no command than one reading the keys meant for moe.
          return err("Unable to open /dev/null: " & osErrorMsg(osLastError()))
        stdinHandle = ProcessStreamHandle.init(AsyncFD(devNull))
    if stdinMode == csPipe:
      stdinHandle = AsyncProcess.Pipe
    defer:
      when defined(posix):
        if devNull >= 0:
          discard posix.close(devNull)
    let started = startProcess(
      command,
      workingDir,
      args,
      options = options,
      stdinHandle = stdinHandle,
      stdoutHandle = AsyncProcess.Pipe,
      stderrHandle =
        if stderrMode == cePipe:
          AsyncProcess.Pipe
        else:
          ProcessStreamHandle.init(),
    )
    # chronos finishes a start that succeeds before returning it; only its
    # failure path waits, to close the pipes it made.
    if not started.finished:
      return err("Unable to start a process")
    if started.failed:
      return err(started.error.msg)
    let child =
      ChildProcess(process: started.value, stdinMode: stdinMode, stderrMode: stderrMode)
    unreleased.add child
    ok(child)
