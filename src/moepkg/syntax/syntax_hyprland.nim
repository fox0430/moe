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

import std/strutils

import tokenizer, flags, lexer

const
  HexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
  SymCharsHypr = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '-', '\x80' .. '\xFF'}

  Booleans = ["false", "no", "off", "on", "true", "yes"]

  # Sorted for binary search. Hyprland's keywords plus hyprpaper's.
  Keywords = [
    "animations", "bezier", "bind", "bindd", "binde", "bindel", "bindl", "bindm",
    "bindr", "env", "envd", "exec", "exec-once", "exec-shutdown", "execr", "execr-once",
    "layerrule", "monitor", "plugin", "preload", "source", "submap", "wallpaper",
    "windowrule", "windowrulev2", "workspace",
  ]

proc isFollowedByBrace(g: GeneralTokenizer, position: int): bool =
  var pos = position
  while g.buf[pos] != '\0' and g.buf[pos] in {' ', '\t'}:
    inc(pos)
  return g.buf[pos] == '{'

proc prevNonBlank(g: GeneralTokenizer, position: int): char =
  ## The character before `position` with blanks skipped, or `\n` at the start
  ## of the input.
  var pos = position - 1
  while pos >= 0 and g.buf[pos] in {' ', '\t'}:
    dec(pos)
  return
    if pos >= 0:
      g.buf[pos]
    else:
      '\n'

proc isBindKey(key: string): bool =
  ## `bind` with any flag letters, not `binds:` options.
  key.startsWith("bind") and key[4 .. ^1].allCharsInSet(Letters)

proc isFreeTextKey(key: string): bool =
  ## Keys whose values are shell commands, labels or paths, where words like
  ## `off` or `true` are not booleans.
  key.startsWith('$') or key.endsWith("cmd") or key.endsWith("text") or
    key.endsWith("message") or "kb_" in key or
    key in [
      "env", "envd", "exec", "exec-once", "exec-shutdown", "execr", "execr-once",
      "on-resume", "on-timeout", "path", "permission", "plugin", "preload", "source",
      "wallpaper",
    ]

proc enterValue(g: var GeneralTokenizer, eqPos: int) =
  ## Set the part after the `=` at `eqPos` from the key before it.
  var start = eqPos
  while start > 0 and g.buf[start - 1] notin {'\n', '\r'}:
    dec(start)
  var key = ""
  for i in start ..< eqPos:
    key.add g.buf[i].toLowerAscii
  key = key.strip
  if key.isBindKey:
    g.hyprPart = hpBindValue
    # `MODS, key, dispatcher`, with a description before the dispatcher for
    # the `d` flag.
    g.hyprCommasToDispatcher = if 'd' in key[4 .. ^1]: 3 else: 2
  elif key.isFreeTextKey:
    g.hyprPart = hpFreeText
  else:
    g.hyprPart = hpValue

proc hyprlandNextToken*(g: var GeneralTokenizer) =
  var pos = g.pos
  g.start = g.pos
  if g.prevNonBlank(pos) in {'\n', '\r'}:
    # From the buffer, not from who lexed the newline: Markdown lexes it and
    # the indent itself in a fenced block.
    g.hyprPart = hpKey

  if g.state == gtStringLit:
    g.kind = gtStringLit
    while true:
      case g.buf[pos]
      of '\\':
        # Emit the text before the escape as its own token.
        if pos > g.start:
          break
        g.kind = gtEscapeSequence
        inc(pos)
        g.skipEscapedChar(pos)
        # Strings end with the line, even right after an escape.
        if g.buf[pos] in eolChars:
          g.state = gtNone
        break
      of '\0', '\r', '\n':
        g.state = gtNone
        break
      of '\"':
        inc(pos)
        g.state = gtNone
        break
      else:
        inc(pos)
  else:
    case g.buf[pos]
    of ' ', '\t' .. '\r':
      g.kind = gtWhitespace
      while g.buf[pos] in {' ', '\t' .. '\r'}:
        inc(pos)
    of '#':
      if g.buf[pos + 1] == '#' and g.prevNonBlank(pos) notin {'\n', '\r'}:
        # `##` in a value is an escaped literal `#`. A line that starts with
        # `#` is a comment, `##` or not.
        g.kind = gtEscapeSequence
        inc(pos, 2)
      else:
        pos = g.lexHash(pos, flagsHyprland)
    of '$':
      g.kind = gtSpecialVar
      inc(pos)
      while g.buf[pos] in SymCharsHypr:
        inc(pos)
    of 'a' .. 'z', 'A' .. 'Z', '_', '\x80' .. '\xFF':
      var id = ""
      while g.buf[pos] in SymCharsHypr:
        add(id, g.buf[pos])
        inc(pos)
      if g.hyprPart == hpValue and id.toLowerAscii in Booleans:
        g.kind = gtBoolean
      elif (
        isKeyword(Keywords, id) >= 0 or
        # Not the `binds {` category.
        g.hyprPart == hpKey and id.toLowerAscii.isBindKey and
        not g.isFollowedByBrace(pos)
      ) and (
        case g.hyprPart
        of hpKey:
          g.prevNonBlank(g.start) in {'\n', '\r'}
        of hpValue:
          # A field such as `workspace` in a rule, not a word in a path.
          g.prevNonBlank(g.start) in {'=', ','}
        of hpBindValue:
          g.hyprCommasToDispatcher == 0 and g.prevNonBlank(g.start) == ','
        of hpFreeText:
          false
      ):
        g.kind = gtKeyword
      elif g.isFollowedByBrace(pos):
        g.kind = gtTable
      else:
        g.kind = gtIdentifier
    of '0':
      g.kind = gtDecNumber
      inc(pos)
      case g.buf[pos]
      of 'x', 'X':
        g.kind = gtHexNumber
        inc(pos)
        while g.buf[pos] in HexChars:
          inc(pos)
      else:
        pos = generalNumber(g, pos)
    of '1' .. '9':
      pos = generalNumber(g, pos)
    of '\"':
      inc(pos)
      g.kind = gtStringLit
      pos = g.scanStringBody(pos, '\"')
    of '=':
      g.kind = gtOperator
      if g.hyprPart == hpKey:
        g.enterValue(pos)
      inc(pos)
    of '{', '}', ',':
      g.kind = gtPunctuation
      if g.buf[pos] == ',' and g.hyprPart == hpBindValue:
        dec(g.hyprCommasToDispatcher)
      inc(pos)
    of '\0':
      g.kind = gtEof
    else:
      if g.buf[pos] in opChars:
        g.kind = gtOperator
        while g.buf[pos] in opChars:
          inc(pos)
      else:
        inc(pos)
        g.kind = gtNone

  g.length = pos - g.pos
  if g.kind != gtEof and g.length <= 0:
    assert false, "hyprlandNextToken: produced an empty token"
  g.pos = pos
