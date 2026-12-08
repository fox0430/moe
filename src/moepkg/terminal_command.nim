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

## Running a shell command on the terminal while the TUI is handed over.

when defined(linux) and not defined(moe.embedded):
  import terminal_command_linux
  export terminal_command_linux
else:
  import std/os

  proc runInTerminal*(command: string): int =
    execShellCmd(command)

  when defined(posix):
    import std/posix
    import tty_byte_reads

  proc waitForEnter*() =
    when defined(posix):
      # A byte at a time: a command may leave the terminal raw, where Enter
      # sends a lone `\r`. Wait for input first: it may also leave stdin
      # non-blocking or with VMIN=0, where `read` returns at once with
      # nothing. `select`, not `poll`: Darwin's `poll` rejects ttys.
      withByteReads(STDIN_FILENO):
        while true:
          var fds: TFdSet
          FD_ZERO(fds)
          FD_SET(STDIN_FILENO, fds)
          let ready = select(STDIN_FILENO + 1, fds.addr, nil, nil, nil)
          if ready < 0:
            if errno == EINTR:
              continue
            return
          if ready == 0:
            continue
          var c: char
          let n = read(STDIN_FILENO, c.addr, 1)
          if n < 0 and errno in [EINTR, EAGAIN, EWOULDBLOCK]:
            continue
          if n <= 0:
            return # End of file, or the terminal is gone.
          if c in {'\n', '\r'}:
            return
    else:
      discard stdin.readLine()

  proc stayStoppedInBackground*() =
    discard

  proc inBackground*(): bool =
    false

  template withTerminalOutput*(body: untyped) =
    body
