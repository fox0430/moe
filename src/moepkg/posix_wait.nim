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

## Waiting on children with `waitid`, what it reports, and reaping the
## children their owners let go.

import std/[locks, posix]

# Own names: some systems' `std/posix` declares these and others do not.
var
  idPid {.importc: "P_PID", header: "<sys/wait.h>".}: cint
  cldExited {.importc: "CLD_EXITED", header: "<signal.h>".}: cint
  cldKilled {.importc: "CLD_KILLED", header: "<signal.h>".}: cint
  cldDumped {.importc: "CLD_DUMPED", header: "<signal.h>".}: cint
  cldStopped* {.importc: "CLD_STOPPED", header: "<signal.h>".}: cint

proc waitidRetrying*(pid: int, info: var SigInfo, options: cint): cint =
  ## `waitid` on `pid`, again when a signal interrupts it. `si_pid` is zeroed
  ## first: under `WNOHANG` it is what tells a change from none.
  info.si_pid = Pid(0)
  result = waitid(idPid, Id(pid), info, options)
  while result != 0 and errno == EINTR:
    result = waitid(idPid, Id(pid), info, options)

proc exited*(info: SigInfo): bool =
  ## Whether a `waitid` under `WEXITED` reported an exit. Not only that `si_pid`
  ## is set: macOS may report a stopped child too.
  info.si_pid != Pid(0) and info.si_code in [cldExited, cldKilled, cldDumped]

proc decodeSiginfo*(info: SigInfo): int =
  ## Decode a `waitid` result to an exit code as a shell reports it.
  if info.si_code == cldExited:
    # macOS puts the high bits of the value given to exit above these.
    return info.si_status.int and 0xFF
  return 128 + info.si_status.int

var
  leftLock: Lock
  leftPids: array[64, int]
    ## Children whose owner let them go unreaped, reaped by `reapLeft` on any
    ## thread. 0 is free.
initLock(leftLock)

proc leaveToReaper*(pid: int): bool =
  ## Hand `pid`, a child nothing else will wait on, to `reapLeft`, which owns
  ## it from then on. False with no room: it stays a zombie until moe exits.
  withLock leftLock:
    for slot in leftPids.mitems:
      if slot == 0:
        slot = pid
        return true
  false

proc reapLeft*(): bool =
  ## Reap those handed over that have exited. Whether none is left.
  result = true
  withLock leftLock:
    for pid in leftPids.mitems:
      if pid != 0:
        var info: SigInfo
        if waitidRetrying(pid, info, WEXITED or WNOHANG) != 0 or info.exited:
          pid = 0
        else:
          result = false
