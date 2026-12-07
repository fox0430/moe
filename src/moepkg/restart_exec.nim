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

## Starting moe again in place for `:restart`, once the session has ended: the
## same program and arguments, from the same directory, as Neovim's `:restart`
## reuses `v:argv`. moe execs in the state a child it starts gets, not the one
## it was found in: nothing blocked, SIGPIPE at its default, no descriptor
## above stderr. On Linux the session's teardown has reaped its children, and
## those handed to `reapLeft` get a moment to finish: exec keeps the pid, and
## the new moe would never wait for them. Elsewhere a killed child is left to
## chronos's wait, which does not come again, so the new moe inherits it.

import std/[monotimes, os, parseutils, posix, strutils, times]

import linux_close_range, posix_wait

const LeftChildrenWait = initDuration(milliseconds = 200)
  ## For a wl-copy or xdg-open that is about to exit. One that runs on (a
  ## browser xdg-open became) is inherited by the new moe, which never waits
  ## for it.

const BusyRetryWait = initDuration(seconds = 1)
  ## For a program a build is still writing (ETXTBSY).

type RestartPlan* = object ## How moe was first started.
  program*: string
    ## The file run, found when moe started, as Vim's `v:progpath`; empty
    ## when not found.
  args*: seq[string] ## Program name first, as typed.
  dir*: string ## Where relative arguments mean what they meant; empty when unknown.

proc restartArgs*(program: string, params: seq[string]): seq[string] =
  ## The arguments to start again with, program name first: as typed, but for
  ## what did its work at the first start, `+` commands (`+restart` would
  ## loop) and `--clear-log` (unless `[Log] clearOnStart` is set, the log may
  ## tell why the user restarted).
  result = @[program]
  var onlyFiles = false
  for arg in params:
    if not onlyFiles:
      if arg == "--":
        onlyFiles = true
      elif arg.startsWith("+") or arg == "--clear-log":
        continue
    result.add arg

proc isRunnable(path: string): bool =
  access(path.cstring, X_OK) == 0 and fileExists(path)

proc joinUnfolded(dir, name: string): string =
  ## `dir / name` without folding `..` as text: the kernel follows symlinks
  ## first.
  if dir.endsWith('/'):
    dir & name
  else:
    dir & '/' & name

proc programPath*(name, dir: string): string =
  ## The absolute path of the file `execvp(name)` would run from `dir`; empty
  ## when there is none. Symlinks are kept, as the program may go by its name.
  if name.len == 0:
    return ""
  if '/' in name:
    let path =
      if name.isAbsolute:
        name
      else:
        dir.joinUnfolded(name)
    return if path.isRunnable: path else: ""
  for entry in getEnv("PATH", "/bin:/usr/bin").split(':'):
    let candidate =
      if entry.len == 0:
        dir.joinUnfolded(name)
      elif entry.isAbsolute:
        entry.joinUnfolded(name)
      else:
        dir.joinUnfolded(entry).joinUnfolded(name)
    if candidate.isRunnable:
      return candidate

const RunningExe = "/proc/self/exe"
  ## Linux's link to the file this process runs, there even once it is
  ## removed.

when defined(linux):
  proc runningProgram(found: string): string =
    ## `found`, from argv[0], when it is the file running now, symlinks and
    ## all: a restart after an upgrade repointed the link starts the new moe.
    ## Else the file running now, as Vim's `v:progpath`: argv[0] may name
    ## another moe on PATH.
    try:
      if found.len > 0 and sameFile(found, RunningExe):
        return found
    except OSError:
      discard
    result =
      try:
        expandSymlink(RunningExe)
      except OSError:
        ""
    result.removeSuffix(" (deleted)")

proc captureRestartPlan*(): RestartPlan =
  let dir =
    try:
      getCurrentDir()
    except OSError:
      ""
  # argv may be empty: execve allows it.
  let name =
    if paramCount() >= 0:
      paramStr(0)
    else:
      ""
  let args = restartArgs(name, commandLineParams())
  var program =
    try:
      programPath(args[0], dir)
    except OSError, ValueError:
      ""
  when defined(linux):
    program = runningProgram(program)
  if program.len == 0:
    program =
      try:
        getAppFilename()
      except OSError:
        ""
  RestartPlan(program: program, args: args, dir: dir)

proc dirBlocker(plan: RestartPlan): string {.raises: [].} =
  try:
    if plan.dir.len == 0:
      return "the start directory is unknown"
    if not dirExists(plan.dir):
      return plan.dir & " is gone"
    if access(plan.dir.cstring, X_OK) != 0:
      return "cannot enter " & plan.dir
  except OSError as e:
    return e.msg

proc restartBlocker*(plan: RestartPlan): string {.raises: [].} =
  ## Why `execAgain` would fail, so `:restart` can refuse before the session
  ## ends; empty when nothing is known to stop it.
  result = plan.dirBlocker()
  if result.len > 0:
    return
  when defined(linux):
    if RunningExe.isRunnable:
      return "" # execAgain falls back to it
  try:
    if plan.program.len == 0:
      return "cannot find " & plan.args[0]
    if not plan.program.isRunnable:
      return "cannot run " & plan.program
  except OSError as e:
    return e.msg

proc markCloseOnExec(fd: cint) =
  let flags = fcntl(fd, F_GETFD)
  if flags >= 0 and (flags and FD_CLOEXEC) == 0:
    discard fcntl(fd, F_SETFD, flags or FD_CLOEXEC)

when HasCloseRange:
  const CloseRangeCloexec = 4'u32

  proc closeRangeCloexec(): bool =
    ## Linux 5.11.
    closeRange(3'u32, high(uint32), CloseRangeCloexec)

proc markListedCloseOnExec(): bool =
  ## Walk /proc/self/fd, which lists only what is open: the limit may be in the
  ## billions. false when it cannot be read.
  try:
    for _, name in walkDir("/proc/self/fd", relative = true, checkDir = true):
      var fd = 0
      if parseInt(name, fd) == name.len and fd >= 3:
        markCloseOnExec(cint(fd))
    true
  except OSError, ValueError:
    false

proc descriptorLimit(): cint =
  ## One above the highest descriptor there can be.
  let openMax = sysconf(SC_OPEN_MAX)
  cint(
    if openMax > 0:
      min(openMax, int(high(cint)))
    else:
      1024
  )

proc closeOnExecFrom3() =
  ## Mark every descriptor from 3 up close-on-exec: one left open (an `osproc`
  ## pipe, say) would stay open in the new moe, and a pipe's reader would never
  ## see EOF.
  when HasCloseRange:
    if closeRangeCloexec():
      return
  if markListedCloseOnExec():
    return
  # No /proc.
  for fd in 3.cint ..< descriptorLimit():
    markCloseOnExec(fd)

proc pthreadSigmask(
  how: cint, set, old: ptr Sigset
): cint {.importc: "pthread_sigmask", header: "<signal.h>".}

proc setSignal(
  sig: cint, handler: typeof(SIG_DFL)
): typeof(SIG_DFL) {.importc: "signal", header: "<signal.h>".}
  ## posix.signal drops the return value before Nim 2.2.6.

proc exec(file: string, args: seq[string]): OSErrorCode =
  ## Replace this process with `file`. Returns only on failure, with the error.
  let argv = allocCStringArray(args)
  discard execv(file.cstring, argv)
  result = osLastError()
  deallocCStringArray(argv)

proc execRetryingBusy(file: string, args: seq[string]): OSErrorCode =
  ## `exec`, retried while the file is open for writing.
  let deadline = getMonoTime() + BusyRetryWait
  while true:
    result = exec(file, args)
    if result != OSErrorCode(ETXTBSY) or getMonoTime() >= deadline:
      return
    sleep(20)

type SavedSignals = object
  pipe: typeof(SIG_DFL)
  mask: Sigset

proc signalsForExec(): SavedSignals =
  ## SIGPIPE at its default and nothing blocked, returning what was there.
  ## chronos ignores SIGPIPE, and an ignored signal survives exec; caught ones
  ## go back to their default by themselves.
  result.pipe = setSignal(SIGPIPE, SIG_DFL)
  var none: Sigset
  discard sigemptyset(none)
  discard pthreadSigmask(SIG_SETMASK, addr none, addr result.mask)

proc restore(saved: SavedSignals) =
  ## After a failed exec, so writing why to a closed stderr only raises.
  var mask = saved.mask
  discard pthreadSigmask(SIG_SETMASK, addr mask, nil)
  discard setSignal(SIGPIPE, saved.pipe)

proc execAgain*(plan: RestartPlan): string =
  ## Replace this process with moe as `plan` says it was first started.
  ## Returns only on failure, with the error. The program is not checked
  ## again: the session is gone, and a failed exec still has a fallback.
  let blocker = plan.dirBlocker()
  if blocker.len > 0:
    return blocker
  try:
    setCurrentDir(plan.dir)
  except OSError as e:
    return plan.dir & ": " & e.msg
  # exec drops what stdio still buffers.
  try:
    stdout.flushFile()
    stderr.flushFile()
  except IOError:
    discard
  let deadline = getMonoTime() + LeftChildrenWait
  while not reapLeft() and getMonoTime() < deadline:
    sleep(5)
  closeOnExecFrom3()

  let saved = signalsForExec()
  result = plan.program & ": " & osErrorMsg(execRetryingBusy(plan.program, plan.args))
  saved.restore()
  when defined(linux):
    # The session is gone: the moe running now, even if its file was replaced
    # or removed since, beats leaving the user in the shell.
    try:
      stderr.writeLine "moe: " & result & "; starting the running moe instead"
    except IOError:
      discard
    discard signalsForExec()
    result &= "; " & RunningExe & ": " & osErrorMsg(exec(RunningExe, plan.args))
    saved.restore()
