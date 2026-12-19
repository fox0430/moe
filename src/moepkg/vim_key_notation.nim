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

## The `<...>` names Vim reads as keys. Kept free of dependencies so the key
## bindings and the Vim script lexer share one table.

import std/[algorithm, strutils, unicode]

const
  VimKeyNames* = [
    "backspace", "bar", "bs", "bslash", "cmd", "cr", "csi", "cursorhold", "decmouse",
    "del", "delete", "down", "drop", "end", "enter", "esc", "focusgained", "focuslost",
    "help", "home", "ignore", "ins", "insert", "k0", "k1", "k2", "k3", "k4", "k5", "k6",
    "k7", "k8", "k9", "kdel", "kdivide", "kend", "kenter", "khome", "kinsert", "kminus",
    "kmultiply", "kpagedown", "kpageup", "kplus", "kpoint", "left", "leftdrag",
    "leftmouse", "leftmousenm", "leftrelease", "leftreleasenm", "lf", "linefeed", "lt",
    "middledrag", "middlemouse", "middlerelease", "mouse", "mousedown", "mousemove",
    "mouseup", "netmouse", "newline", "nl", "nul", "osc", "pagedown", "pageup",
    "pasteend", "pastestart", "plug", "return", "right", "rightdrag", "rightmouse",
    "rightrelease", "scriptcmd", "scrollwheeldown", "scrollwheelleft",
    "scrollwheelright", "scrollwheelup", "sgrmouse", "sgrmouserelease", "snr", "space",
    "tab", "undo", "up", "urxvtmouse", "x1drag", "x1mouse", "x1release", "x2drag",
    "x2mouse", "x2release", "xcsi", "xdown", "xend", "xf1", "xf2", "xf3", "xf4",
    "xhome", "xleft", "xosc", "xright", "xup", "zend", "zhome",
  ]
    ## Lowercase and sorted. The names Vim turns into a key in `"\<name>"`,
    ## other than `<F1>` to `<F37>` and `<Char-65>`.

  VimMappingKeyNames* = ["leader", "localleader", "sid"]
    ## Lowercase and sorted. The names only a mapping turns into keys.
    ## Not `<Nop>`, which a mapping reads only as its whole right-hand side.

  VimModifierChars = {'2', '3', '4', 'A', 'C', 'M', 'S', 'T', 'a', 'c', 'm', 's', 't'}
    ## `2` to `4` are click counts: `<2-LeftMouse>`.

func isVimCharKey*(name: string): bool =
  ## `name` is lowercase `<Char-65>`, `<Char-0x41>`, `<Char-0101>` or
  ## `<Char-0b1000001>`.
  if not name.startsWith("char-") or name.len == 5:
    return false
  let n = name[5 ..^ 1]
  if n.len > 2 and n[0] == '0' and n[1] in {'x', 'b'}:
    n[2 ..^ 1].allCharsInSet(
      if n[1] == 'x':
        HexDigits
      else:
        {'0', '1'}
    )
  else:
    n.allCharsInSet(Digits)

func isVimFunctionKey(name: string): bool =
  ## `name` is lowercase `<F1>` to `<F37>`.
  if name.len notin 2 .. 3 or name[0] != 'f' or name[1] == '0' or
      not name[1 ..^ 1].allCharsInSet(Digits):
    return false
  parseInt(name[1 ..^ 1]) <= 37

func vimNamesKey(name: string): bool =
  ## Lowercase `name` is a key in `"\<name>"`.
  VimKeyNames.binarySearch(name) >= 0 or name.isVimFunctionKey or name.isVimCharKey

func isVimTermcapKey(name: string): bool =
  ## `name` is `<t_xx>`, a key by its termcap entry. Vim reads only those the
  ## terminal has.
  name.len == 4 and name.startsWith("t_")

func vimModifiersEnd*(s: string, start: int): int =
  ## Where the key after the modifiers starting at `start` begins: past `C-`
  ## and `S-` in `C-S-x`. A modifier needs a key after it.
  result = start
  while result + 2 < s.len and s[result] in VimModifierChars and s[result + 1] == '-':
    result += 2

func vimMappingReadsAsKey*(body: string): bool =
  ## A mapping reads `<body>` as keys, as Vim 9.2 does: a key name, a character
  ## with modifiers (`<C-x>`, `<M-é>`), or `<leader>`. `<b>` is text.
  let keyStart = vimModifiersEnd(body, 0)
  let name = body[keyStart ..^ 1]
  if keyStart > 0:
    name.runeLen == 1 or name.isVimTermcapKey or name.toLowerAscii.vimNamesKey
  else:
    let lower = name.toLowerAscii
    name.isVimTermcapKey or lower.vimNamesKey or
      VimMappingKeyNames.binarySearch(lower) >= 0
