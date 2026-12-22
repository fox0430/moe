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

## Terminal mode command handler
##
## Handles input in Terminal mode, Terminal-Input: forwards keystrokes to the
## PTY. Terminal-Normal is Normal mode.

import std/options

import ../[terminal_mode, key_bindings, unicode_utils]
import ../terminal/pty
import handler_types
export handler_types

type TerminalResult* = enum
  trHandled # Key was forwarded to PTY or processed
  trSwitchToNormal # Switch to Terminal-Normal sub-mode
  trRefused # The child reads too slowly to take a replayed key

func isCtrlChar(keyCombo: KeyCombo, chars: openArray[string]): bool =
  ## Ctrl without Alt: a terminal sends ESC before the character for Alt.
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    kmAlt notin keyCombo.modifiers and keyCombo.char in chars

func ctrlByte(ch: char): string =
  ## The control character Ctrl with `ch` sends, or "".
  case ch
  of 'a' .. 'z', 'A' .. 'Z', '@', '[', '\\', ']', '^', '_':
    $chr(ch.ord and 0x1f)
  else:
    ""

proc keyComboToBytes*(keyCombo: KeyCombo): string =
  ## Convert a KeyCombo to raw terminal bytes for PTY forwarding.
  if keyCombo.isSpecial:
    case keyCombo.special
    of skEnter:
      return "\r"
    of skEscape:
      return "\x1b"
    of skBackspace:
      return "\x7f"
    of skTab:
      return "\t"
    of skBackTab:
      return "\x1b[Z"
    of skUp:
      return "\x1b[A"
    of skDown:
      return "\x1b[B"
    of skRight:
      return "\x1b[C"
    of skLeft:
      return "\x1b[D"
    of skHome:
      return "\x1b[H"
    of skEnd:
      return "\x1b[F"
    of skDelete:
      return "\x1b[3~"
    of skPageUp:
      return "\x1b[5~"
    of skPageDown:
      return "\x1b[6~"
    of skFunction:
      # Function keys F1-F12
      case keyCombo.fnNum
      of 1:
        return "\x1bOP"
      of 2:
        return "\x1bOQ"
      of 3:
        return "\x1bOR"
      of 4:
        return "\x1bOS"
      of 5:
        return "\x1b[15~"
      of 6:
        return "\x1b[17~"
      of 7:
        return "\x1b[18~"
      of 8:
        return "\x1b[19~"
      of 9:
        return "\x1b[20~"
      of 10:
        return "\x1b[21~"
      of 11:
        return "\x1b[23~"
      of 12:
        return "\x1b[24~"
      else:
        return ""
    of skNone:
      return ""
  else:
    if kmCtrl in keyCombo.modifiers:
      # Ctrl+letter -> ASCII control character
      let chOpt = keyCombo.char.asciiChar
      if chOpt.isNone:
        return ""
      result = chOpt.get.ctrlByte
      if result.len > 0 and kmAlt in keyCombo.modifiers:
        result = "\x1b" & result
    elif kmAlt in keyCombo.modifiers:
      # Alt+key -> ESC + key (ASCII only)
      let chOpt = keyCombo.char.asciiChar
      if chOpt.isNone:
        return ""
      return "\x1b" & keyCombo.char
    else:
      return keyCombo.char

proc releaseHeldQuitForKey*(termState: TerminalState, keyCombo: KeyCombo) =
  ## A held Ctrl-\ lives exactly one keystroke. Ctrl-N and a second Ctrl-\
  ## complete the idiom in `handleTerminalModeKey`; every other key delivers
  ## the quit character now, even when the editor consumes the key and the
  ## shell never sees it. Called before a typed key runs; a replayed one
  ## releases it in `sendInput`.
  if keyCombo.isCtrlChar(["n", "N"]) or keyCombo.isCtrlChar(["\\", TtyQuitChar]):
    return
  termState.releaseHeldQuit()

proc handleTerminalModeKey*(
    termState: TerminalState, keyCombo: KeyCombo, typed = true
): TerminalResult =
  ## Handle a key press in Terminal-Input: forward almost everything to the PTY.
  ## A key not `typed` comes from a replay, which a Ctrl-C drops and a full
  ## queue refuses.
  let kind = if typed: wcEssential else: wcReplayed

  # Ctrl-\ is held back rather than swallowed: only Ctrl-N completes the
  # idiom, and every other key releases it first.
  if termState.waitingForCtrlN and keyCombo.isCtrlChar(["n", "N"]):
    termState.waitingForCtrlN = false
    return trSwitchToNormal

  # Check for Ctrl-\ (escape sequence to enter Normal sub-mode)
  if keyCombo.isCtrlChar(["\\", TtyQuitChar]):
    # A doubled Ctrl-\ is the whole idiom: it delivers the held quit
    # character and arms nothing further.
    var sent = true
    if termState.waitingForCtrlN:
      sent = termState.releaseHeldQuit()
    else:
      termState.waitingForCtrlN = true
      termState.heldQuitKind = kind
    return if sent or typed: trHandled else: trRefused

  let sent = termState.sendInput(keyComboToBytes(keyCombo), kind)
  if sent or typed: trHandled else: trRefused
