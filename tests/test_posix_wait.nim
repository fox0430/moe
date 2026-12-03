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

import std/[unittest, posix]

import ../src/moepkg/posix_wait

proc forkExiting(): Pid =
  result = fork()
  if result == 0:
    exitnow(0)

proc forkRunning(): Pid =
  result = fork()
  if result == 0:
    while true:
      discard pause()

proc stillOurs(pid: Pid): bool =
  ## Whether `pid` is an unreaped child of this process.
  var info: SigInfo
  waitidRetrying(pid.int, info, WEXITED or WNOHANG or WNOWAIT) == 0

proc waitExited(pid: Pid) =
  ## Until `pid` has exited, leaving it unreaped.
  var info: SigInfo
  discard waitidRetrying(pid.int, info, WEXITED or WNOWAIT)

suite "posix_wait - leaveToReaper":
  test "A child handed over is reaped once it exits":
    let pid = forkExiting()
    require pid > 0
    waitExited(pid)
    require leaveToReaper(pid.int)
    check reapLeft()
    check not stillOurs(pid)

  test "A child not handed over is left to its owner":
    let pid = forkExiting()
    require pid > 0
    defer:
      var status: cint
      discard waitpid(pid, status, 0)
    waitExited(pid)
    discard reapLeft()
    check stillOurs(pid)

  test "A running child is kept until it exits":
    let pid = forkRunning()
    require pid > 0
    require leaveToReaper(pid.int)
    check not reapLeft()
    check stillOurs(pid)
    discard kill(pid, SIGKILL)
    waitExited(pid)
    check reapLeft()
    check not stillOurs(pid)
