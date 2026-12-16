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

## Text piped into moe, as in `ls | moe`. Read whole before the editor starts,
## as Neovim does; then the terminal takes its place on stdin, where keys are
## read from.

import std/[monotimes, posix, times]
from system/ansi_c import c_free, c_realloc

proc stdinIsPiped*(): bool =
  ## Whether stdin is anything but a terminal.
  isatty(STDIN_FILENO) != 1

type PipedText* = object
  text*: string
  error*: string ## Why reading stopped before the end; empty when it did not.

proc readAllFrom*(fd: cint, slowMs = 0, onSlow: proc() = nil): PipedText =
  ## Everything `fd` gives until its end, or until an error. A closed `fd`
  ## gives nothing. `onSlow` is called once if the end has not come within
  ## `slowMs`.
  ##
  ## POLLNVAL is left to `read` to judge: macOS gives it for devices such as
  ## `/dev/null` too, which read fine.
  const
    ChunkSize = 64 * 1024
    MaxRead = 1 shl 30 # macOS refuses a read of more than INT_MAX bytes.
  var
    # libc's, which gives a large block back to the system once freed; Nim keeps
    # every string outgrown on the way.
    buf: pointer = nil
    size = 0
    used = 0
    told = onSlow.isNil
    blocked = false ## Whoever shares the pipe made it non-blocking.
  defer:
    c_free(buf)

  let start = getMonoTime()
  while true:
    if blocked or not told:
      let left =
        if told:
          -1
        else:
          max(slowMs - (getMonoTime() - start).inMilliseconds.int, 0)
      var waiting = TPollfd(fd: fd, events: POLLIN)
      let ready =
        if left == 0:
          0
        else:
          poll(waiting.addr, 1, left.cint)
      if ready < 0:
        if errno == EINTR:
          continue
        result.error = $strerror(errno)
        break
      if ready == 0:
        told = true
        onSlow()
        continue
      if blocked and (waiting.revents and POLLNVAL) != 0:
        # `poll` cannot wait for this one; do not spin on `read`.
        discard poll(nil, 0, 10)
      blocked = false
    # Doubled, so a large input is not copied once per chunk.
    if size - used < ChunkSize:
      size = max(size * 2, ChunkSize)
      let grown = c_realloc(buf, size.csize_t)
      if grown.isNil:
        result.error = "out of memory"
        break
      buf = grown
    let n =
      read(fd, cast[pointer](cast[uint](buf) + used.uint), min(size - used, MaxRead))
    if n > 0:
      used += n
    elif n == 0 or errno == EBADF:
      break
    elif errno == EAGAIN or errno == EWOULDBLOCK:
      blocked = true
    elif errno != EINTR:
      result.error = $strerror(errno)
      break
  result.text = newString(used)
  if used > 0:
    copyMem(result.text[0].addr, buf, used)

proc openTerminal*(): cint =
  ## The terminal moe draws on, opened for reading and writing, or -1. By its
  ## own name where it has one: macOS cannot wait for input on `/dev/tty`.
  const Shown = [STDOUT_FILENO.cint, STDERR_FILENO.cint]
  for shown in Shown:
    if isatty(shown) == 1:
      let name = ttyname(shown)
      if not name.isNil:
        let fd = posix.open(name, O_RDWR or O_NOCTTY)
        if fd >= 0:
          return fd
  when not defined(macosx):
    let fd = posix.open("/dev/tty".cstring, O_RDWR or O_NOCTTY)
    if fd >= 0:
      return fd
  # After `su` the terminal is still another user's, and only what is already
  # open can be used.
  for shown in Shown:
    if isatty(shown) == 1 and (fcntl(shown, F_GETFL) and O_ACCMODE) == O_RDWR:
      let fd = dup(shown)
      if fd >= 0:
        return fd
  -1

proc putOnStdin*(fd: cint): bool =
  ## Make stdin what `fd` is, and close `fd`.
  if fd == STDIN_FILENO:
    return true
  result = dup2(fd, STDIN_FILENO) >= 0
  discard posix.close(fd)
