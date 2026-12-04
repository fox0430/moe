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

import std/[unittest, os, posix, tempfiles, times]

import moepkg/restart_exec {.all.}

suite "restart_exec - restartArgs":
  test "The program and arguments as typed":
    check restartArgs("./moe", @["-R", "--buffer-backend=rope", "../a.txt"]) ==
      @["./moe", "-R", "--buffer-backend=rope", "../a.txt"]

  test "+ commands and --clear-log are dropped, as they did their work":
    check restartArgs("moe", @["+restart", "+10", "+/pat", "-d", "--clear-log", "a"]) ==
      @["moe", "-d", "a"]

  test "After --, everything is a file name":
    check restartArgs("moe", @["--", "+x", "--clear-log"]) ==
      @["moe", "--", "+x", "--clear-log"]

suite "restart_exec - restartBlocker":
  let dir = createTempDir("moe_restart", "")
  defer:
    removeDir(dir)

  test "Nothing stops a program found at the start":
    check RestartPlan(program: "/bin/sh", args: @["sh"], dir: dir).restartBlocker() == ""

  test "An unknown or vanished start directory":
    let sh = RestartPlan(program: "/bin/sh", args: @["sh"])
    var plan = sh
    plan.dir = ""
    check plan.restartBlocker().len > 0
    plan.dir = dir / "gone"
    check plan.restartBlocker().len > 0

  test "A start directory moe cannot enter":
    if geteuid() == 0:
      skip() # root enters it anyway
    else:
      let closed = dir / "closed"
      createDir(closed)
      defer:
        setFilePermissions(closed, {fpUserRead, fpUserWrite, fpUserExec})
      setFilePermissions(closed, {fpUserRead, fpUserWrite})
      check RestartPlan(program: "/bin/sh", args: @["sh"], dir: closed).restartBlocker().len >
        0

  test "A program not found, or no longer runnable":
    let plans = [
      RestartPlan(args: @["moe"], dir: dir),
      RestartPlan(program: dir / "none", args: @["moe"], dir: dir),
    ]
    for plan in plans:
      when defined(linux):
        # execAgain falls back to the file running now.
        check plan.restartBlocker() == ""
      else:
        check plan.restartBlocker().len > 0

  test "execAgain refuses a start directory restartBlocker refuses":
    # A program that can never run, should the refusal ever let it through.
    let never = dir / "never"
    writeFile(never, "#!/nonexistent/interpreter\n")
    setFilePermissions(never, {fpUserRead, fpUserWrite, fpUserExec})
    check execAgain(RestartPlan(program: never, args: @["never"], dir: "")).len > 0

suite "restart_exec - execRetryingBusy":
  let dir = createTempDir("moe_restart_busy", "")
  defer:
    removeDir(dir)

  test "A program still open for writing is retried, then given up":
    # The interpreter does not exist, so a successful exec still fails.
    let busy = dir / "busy"
    writeFile(busy, "#!/nonexistent/interpreter\n")
    setFilePermissions(busy, {fpUserRead, fpUserWrite, fpUserExec})
    let writer = posix.open(busy.cstring, O_WRONLY)
    check writer >= 0
    defer:
      discard posix.close(writer)
    let start = epochTime()
    check execRetryingBusy(busy, @["busy"]) == OSErrorCode(ETXTBSY)
    check epochTime() - start >= BusyRetryWait.inMilliseconds.float / 1000

suite "restart_exec - programPath":
  let dir = createTempDir("moe_restart_path", "")
  defer:
    removeDir(dir)
  let program = dir / "prog"
  writeFile(program, "#!/bin/sh\n")
  setFilePermissions(program, {fpUserRead, fpUserWrite, fpUserExec})
  let unrunnable = dir / "unrunnable"
  writeFile(unrunnable, "#!/bin/sh\n")

  test "A path is taken from the start directory, when it can run":
    check programPath("./unrunnable", dir) == ""
    check programPath("./prog", dir) == dir & "/./prog"
    check programPath(program, "/") == program

  test "A path is kept unfolded, as the kernel resolves .. after symlinks":
    let real = dir / "real"
    createDir(real / "sub")
    writeFile(real / "other", "#!/bin/sh\n")
    setFilePermissions(real / "other", {fpUserRead, fpUserWrite, fpUserExec})
    createSymlink(real / "sub", dir / "link")
    # link/.. is real, not dir: folded as text, the path would name nothing.
    check programPath("./link/../other", dir) == dir & "/./link/../other"

  when defined(linux):
    test "On Linux the plan runs the file running now, whatever argv[0] says":
      check sameFile(captureRestartPlan().program, "/proc/self/exe")
      check runningProgram("/bin/sh") == expandSymlink("/proc/self/exe")
      check runningProgram("") == expandSymlink("/proc/self/exe")

    test "A name for the file running now keeps its symlink":
      let link = dir / "moe-link"
      createSymlink(expandSymlink("/proc/self/exe"), link)
      check runningProgram(link) == link

  test "A bare name is found on PATH as execvp would, from the start directory":
    let saved = getEnv("PATH")
    defer:
      putEnv("PATH", saved)
    putEnv("PATH", "/nonexistent::")
    # An empty entry is the start directory, not where moe is now.
    check programPath("prog", dir) == program
    check programPath("prog", "/") == ""
    putEnv("PATH", "/nonexistent")
    check programPath("prog", dir) == ""

  test "A directory is not a program":
    check programPath(".", dir) == ""

template inheritablePipe(fds: var array[2, cint]) =
  require pipe(fds) == 0
  for fd in fds:
    let flags = fcntl(fd, F_GETFD)
    require flags >= 0
    require fcntl(fd, F_SETFD, flags and not FD_CLOEXEC) == 0

template checkCloseOnExec(fds: array[2, cint]) =
  for fd in fds:
    check (fcntl(fd, F_GETFD) and FD_CLOEXEC) != 0

suite "restart_exec - closeOnExecFrom3":
  test "A descriptor left inheritable is marked close-on-exec":
    var fds: array[2, cint]
    inheritablePipe(fds)
    defer:
      discard close(fds[0])
      discard close(fds[1])

    closeOnExecFrom3()

    checkCloseOnExec(fds)

  when defined(linux):
    test "Walking /proc/self/fd marks it too":
      var fds: array[2, cint]
      inheritablePipe(fds)
      defer:
        discard close(fds[0])
        discard close(fds[1])

      check markListedCloseOnExec()

      checkCloseOnExec(fds)

  test "stdin, stdout and stderr stay inheritable":
    var before: array[3, cint]
    for fd in 0 .. 2:
      before[fd] = fcntl(cint(fd), F_GETFD)

    closeOnExecFrom3()

    for fd in 0 .. 2:
      check fcntl(cint(fd), F_GETFD) == before[fd]

suite "restart_exec - signalsForExec":
  test "A failed exec gets SIGPIPE and the mask back":
    let before = setSignal(SIGPIPE, SIG_IGN)
    defer:
      discard setSignal(SIGPIPE, before)
    var blocked, mask: Sigset
    discard sigemptyset(blocked)
    discard sigaddset(blocked, SIGUSR1)
    discard pthreadSigmask(SIG_BLOCK, addr blocked, nil)
    defer:
      discard pthreadSigmask(SIG_UNBLOCK, addr blocked, nil)

    let saved = signalsForExec()
    check setSignal(SIGPIPE, SIG_DFL) == SIG_DFL
    discard pthreadSigmask(SIG_SETMASK, nil, addr mask)
    check sigismember(mask, SIGUSR1) == 0

    saved.restore()
    check setSignal(SIGPIPE, SIG_IGN) == SIG_IGN
    discard pthreadSigmask(SIG_SETMASK, nil, addr mask)
    check sigismember(mask, SIGUSR1) == 1
