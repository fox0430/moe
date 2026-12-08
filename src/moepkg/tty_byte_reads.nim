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

## Reading the terminal a byte at a time whatever a command left it in.

import std/termios

type ByteReads* = object
  fd: cint
  saved: Termios
  restore: bool

proc takeByteReads*(fd: cint): ByteReads =
  ## Set VMIN=1 if a command left `fd` non-canonical with VMIN>1: `select` and
  ## `poll` would wait for VMIN bytes, not one.
  result.fd = fd
  result.restore =
    tcGetAttr(fd, result.saved.addr) == 0 and (result.saved.c_lflag and ICANON) == 0 and
    result.saved.c_cc[VMIN].int > 1
  if result.restore:
    var t = result.saved
    t.c_cc[VMIN] = 1.char
    t.c_cc[VTIME] = 0.char
    discard tcSetAttr(fd, TCSANOW, t.addr)

proc giveBack*(r: var ByteReads) =
  if r.restore:
    discard tcSetAttr(r.fd, TCSANOW, r.saved.addr)
    r.restore = false

template withByteReads*(fd: cint, body: untyped) =
  ## Run `body` reading `fd` a byte at a time, then restore its settings.
  var reads = takeByteReads(fd)
  try:
    body
  finally:
    reads.giveBack()
