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

## The processors moe may run on, for sizing its thread pools. On Linux the
## CPU affinity and the cgroup's CPU quota (`taskset`, `docker --cpus`) count,
## which `countProcessors` does not see.

import std/[osproc, strutils]

when defined(linux):
  import std/bitops

  const CpuSetBytes = 128 ## Room for 1024 CPUs, glibc's `cpu_set_t`.

  proc sched_getaffinity(
    pid: cint, size: csize_t, mask: pointer
  ): cint {.importc, header: "<sched.h>".}

  proc affinityCount(): int =
    ## CPUs in this thread's affinity mask, 0 when it cannot be read.
    var mask: array[CpuSetBytes, uint8]
    if sched_getaffinity(0, csize_t(CpuSetBytes), mask[0].addr) != 0:
      return 0
    for b in mask:
      result += popcount(b)

proc cpuMaxLimit*(text: string): int =
  ## The CPUs a cgroup v2 `cpu.max` ("quota period") allows, rounded up; 0
  ## when it sets no limit or cannot be read.
  let fields = text.strip.splitWhitespace
  if fields.len != 2 or fields[0] == "max":
    return 0
  try:
    let quota = parseBiggestInt(fields[0])
    let period = parseBiggestInt(fields[1])
    if quota <= 0 or period <= 0:
      return 0
    int((quota + period - 1) div period)
  except ValueError:
    0

proc cgroupLimitAt*(root, path: string): int =
  ## The smallest CPU limit of the cgroup v2 at `path` under `root` and of the
  ## cgroups above it, 0 when none sets one: a parent's quota holds its
  ## children too, as a systemd slice's holds the services in it.
  var dir = path
  while true:
    let limit =
      try:
        cpuMaxLimit(readFile(root & (if dir == "/": "" else: dir) & "/cpu.max"))
      except IOError, OSError:
        0
    if limit > 0 and (result == 0 or limit < result):
      result = limit
    let slash = dir.rfind('/')
    if slash < 0 or dir == "/":
      return
    dir =
      if slash == 0:
        "/"
      else:
        dir[0 ..< slash]

when defined(linux):
  proc cgroupLimit(): int =
    ## The CPU limit of this process's cgroup v2, 0 when none.
    try:
      for line in readFile("/proc/self/cgroup").splitLines:
        if line.startsWith("0::"):
          return cgroupLimitAt("/sys/fs/cgroup", line[3 ..^ 1])
    except IOError, OSError:
      discard

proc usableProcessors*(): int =
  ## The processors moe's threads may use, at least 1.
  result = countProcessors()
  when defined(linux):
    let affinity = affinityCount()
    if affinity > 0:
      result =
        if result > 0:
          min(result, affinity)
        else:
          affinity
    let limit = cgroupLimit()
    if limit > 0:
      result =
        if result > 0:
          min(result, limit)
        else:
          limit
  result = max(result, 1)
