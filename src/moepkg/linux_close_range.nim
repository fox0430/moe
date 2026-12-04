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

## Linux's close_range, called by number: glibc before 2.34 has no wrapper.

const HasCloseRange* =
  defined(linux) and not defined(android) and (
    defined(amd64) or defined(i386) or defined(arm) or defined(arm64) or defined(
      riscv64
    ) or defined(powerpc64) or defined(powerpc64el) or defined(s390x) or
    defined(loongarch64)
  )
  ## Where its number is the generic 436; MIPS, alpha and ia64 differ, and go
  ## without. Android's seccomp would kill the call.

when HasCloseRange:
  proc syscall(number: clong): clong {.importc, header: "<unistd.h>", varargs.}

  const SysCloseRange = 436

  proc closeRange*(first, last, flags: uint32): bool =
    ## true on success; false on any error, ENOSYS before Linux 5.9 included.
    syscall(SysCloseRange, first, last, flags) == 0
