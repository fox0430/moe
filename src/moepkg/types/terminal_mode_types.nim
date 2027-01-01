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

## Lightweight type definitions for terminal mode.
##
## Split out from `terminal_mode` so modules that only need its State type
## (notably `types` and its importers) do not transitively pull in the
## PTY/ANSI pipeline procs.

import std/options

import ../terminal/[pty, ansi_parser]
import ../buffer/core

const TtyQuitChar* = "\x1c"
  ## The byte Ctrl-\ produces (FS), which a tty delivers as SIGQUIT.

type
  TerminalSubMode* = enum
    tsmInput # All keystrokes forwarded to PTY (default)
    tsmNormal # Vim-like scrollback navigation

  TerminalText* = object
    ## A session's scrollback and screen as text, as they were when it was last
    ## refreshed.
    buffer*: TextBuffer
    dropped*: int
      ## The grid's `scrollbackDropped` then: the rows dropped since are still
      ## in `buffer`, at its top.
    scrollback*: int
      ## How many rows of `buffer` were scrollback then. Those stay as they
      ## were; the screen rows below them are replaced.
    changes*: int ## The grid's `changes` then

  TerminalState* = ref object
    pty*: PtyHandle
    grid*: TerminalGrid
    exitCode*: Option[int]
    waitingForCtrlN*: bool # Waiting for Ctrl-N after Ctrl-\
    heldQuitKind*: WriteChunkKind
      ## Whether the held Ctrl-\ was typed or replayed. Its budget and what an
      ## interrupt may drop follow the key that held it, not the key after it.
    text*: TerminalText
      ## The session's tab, which holds its scrollback and screen as Vim's
      ## terminal buffer does. Refreshed on entering Terminal-Normal only; else
      ## it keeps the last refresh.
    inTerminalNormal*: bool
      ## Terminal-Normal: every window on the session browses `text` and keys
      ## no longer go to the job. Vim's per-buffer tl_normal_mode.
    responseFlushBlocked*: bool
      ## Set while a query answer is stuck unwritten, so the retry each poll
      ## makes is not logged once per render frame.
