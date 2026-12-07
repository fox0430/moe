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

import std/[os, osproc, unittest]

import ../src/moepkg/cpu_count

suite "cpu count: cpu.max":
  test "No limit":
    check cpuMaxLimit("max 100000\n") == 0

  test "A quota rounds up to whole CPUs":
    check cpuMaxLimit("200000 100000\n") == 2
    check cpuMaxLimit("150000 100000") == 2
    check cpuMaxLimit("50000 100000") == 1

  test "What cannot be read sets no limit":
    check cpuMaxLimit("") == 0
    check cpuMaxLimit("abc 100000") == 0
    check cpuMaxLimit("0 100000") == 0

suite "cpu count: cgroup limits":
  let root = getTempDir() / "moe_test_cpu_count"

  setup:
    removeDir(root)
    createDir(root / "limited.slice" / "app.scope")

  teardown:
    removeDir(root)

  test "A parent's quota holds a child that sets none":
    writeFile(root / "limited.slice" / "cpu.max", "200000 100000\n")
    writeFile(root / "limited.slice" / "app.scope" / "cpu.max", "max 100000\n")
    check cgroupLimitAt(root, "/limited.slice/app.scope") == 2

  test "The smallest limit on the way up":
    writeFile(root / "limited.slice" / "cpu.max", "200000 100000\n")
    writeFile(root / "limited.slice" / "app.scope" / "cpu.max", "300000 100000\n")
    check cgroupLimitAt(root, "/limited.slice/app.scope") == 2
    writeFile(root / "limited.slice" / "app.scope" / "cpu.max", "100000 100000\n")
    check cgroupLimitAt(root, "/limited.slice/app.scope") == 1

  test "None set, or the root cgroup":
    check cgroupLimitAt(root, "/limited.slice/app.scope") == 0
    check cgroupLimitAt(root, "/") == 0

suite "cpu count: usable processors":
  test "At least one, at most the online ones":
    let n = usableProcessors()
    check n >= 1
    check n <= max(countProcessors(), 1)
