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

## The line range an Ex command can be given in front of its name.
##
## Parsing stops at the first character that cannot be part of a range, so the
## caller recognises its own name from `rest` onwards. Addresses are left
## unresolved: `.` needs the cursor, `$` and marks need the buffer.

import std/[parseutils, strutils, unicode]

import pkg/results

const Blanks = {' ', '\t'}

type
  ExAddressBase* = enum
    ## What an address counts from.
    eabCurrent ## `.`, or an address that is only an offset.
    eabLine ## A typed line number.
    eabLast ## `$`.
    eabMark ## `'<`, or `'` and any character: resolving refuses an unknown one.

  ExAddress* = object ## One side of a range, unresolved.
    offset*: int ## Signed, applied once the base resolves.
    case base*: ExAddressBase
    of eabLine:
      line*: int ## 1-based, as typed.
    of eabMark:
      mark*: string ## The character after the `'`.
    of eabCurrent, eabLast:
      discard

  ExRangeKind* = enum
    ## Which lines an Ex command was pointed at.
    erkCurrent ## No range was given; the command acts on the current line.
    erkAll ## `%`: every line.
    erkAddresses ## One or two addresses.

  ExLineRange* = object
    case kind*: ExRangeKind
    of erkAddresses:
      first*, last*: ExAddress
    of erkCurrent, erkAll:
      discard

  ExRangePrefix* = object
    ## A parsed range prefix and where the command name starts after it.
    range*: ExLineRange
    rest*: int ## Index past the prefix and the blanks and colons after it.

  ExRangeResult* = Result[ExRangePrefix, string]

func exCurrent*(offset = 0): ExAddress =
  ExAddress(base: eabCurrent, offset: offset)

func exLine*(line: int, offset = 0): ExAddress =
  ExAddress(base: eabLine, line: line, offset: offset)

func exLast*(offset = 0): ExAddress =
  ExAddress(base: eabLast, offset: offset)

func exMark*(mark: string, offset = 0): ExAddress =
  ExAddress(base: eabMark, mark: mark, offset: offset)

func `==`*(a, b: ExAddress): bool =
  # Written out because the compiler cannot derive equality for a case object.
  if a.base != b.base or a.offset != b.offset:
    return false
  case a.base
  of eabLine:
    a.line == b.line
  of eabMark:
    a.mark == b.mark
  of eabCurrent, eabLast:
    true

func `==`*(a, b: ExLineRange): bool =
  a.kind == b.kind and
    (a.kind != erkAddresses or (a.first == b.first and a.last == b.last))

func exAddresses*(first, last: ExAddress): ExLineRange =
  ExLineRange(kind: erkAddresses, first: first, last: last)

func satAdd*(a, b: int): int =
  ## Add, saturating instead of wrapping. The user can type a number large
  ## enough to overflow before it is refused.
  if b > 0 and a > high(int) - b:
    high(int)
  elif b < 0 and a < low(int) - b:
    low(int)
  else:
    a + b

func numberedLine*(a: ExAddress): int =
  ## The 0-based line an `eabLine` address names before a buffer judges it: -1
  ## is line 0, the gap above the first line.
  satAdd(a.line - 1, a.offset)

proc parseAddress(
    cmd: string, i: var int
): Result[tuple[address: ExAddress, found: bool], string] =
  ## Parse an optional base followed by any number of `+N` / `-N` offsets.
  ## An address that is only offsets counts from the current line.
  var
    base = eabCurrent
    line = 0
    mark = ""
    offset = 0
    found = false

  if i < cmd.len:
    case cmd[i]
    of '.':
      found = true
      i.inc
    of '$':
      base = eabLast
      found = true
      i.inc
    of '0' .. '9':
      var digits = ""
      while i < cmd.len and cmd[i] in {'0' .. '9'}:
        digits.add cmd[i]
        i.inc
      line =
        try:
          parseInt(digits)
        except ValueError:
          return err("Line number out of range: " & digits)
      base = eabLine
      found = true
    of '\'':
      i.inc
      if i >= cmd.len:
        return err("Mark name expected after '")
      mark = cmd[i ..< min(cmd.len, i + cmd.runeLenAt(i))]
      i += mark.len
      base = eabMark
      found = true
    else:
      discard

  while true:
    # Blanks may come before an offset, which adds without its sign (`1 2` is
    # line 3), as in vim.
    let at = i + cmd.skipWhile(Blanks, i)
    if at >= cmd.len or cmd[at] notin {'+', '-'} + (if found: Digits else: {}):
      break
    let sign = if cmd[at] == '-': -1 else: 1
    i =
      if cmd[at] in Digits:
        at
      else:
        at + 1
    var digits = ""
    while i < cmd.len and cmd[i] in {'0' .. '9'}:
      digits.add cmd[i]
      i.inc
    # A bare `+` or `-` moves by one, as in vim.
    let step =
      if digits.len == 0:
        1
      else:
        try:
          parseInt(digits)
        except ValueError:
          return err("Line offset out of range: " & digits)
    offset = satAdd(offset, sign * step)
    found = true

  let address =
    case base
    of eabCurrent:
      exCurrent(offset)
    of eabLine:
      exLine(line, offset)
    of eabLast:
      exLast(offset)
    of eabMark:
      exMark(mark, offset)
  ok((address: address, found: found))

proc parseExRangePrefix*(cmd: string): ExRangeResult =
  ## Parse the range in front of an Ex command name, which may be absent.
  ##
  ## `cmd` is the command, with or without its leading `:`. Blanks around the
  ## addresses are skipped, and colons before and after the range, as in Vim. No
  ## range is a valid answer, and so is an out-of-buffer address; only an
  ## unparsable number or a `'` at the end fails here.
  const ColonsAndBlanks = Blanks + {':'}
  var i = cmd.skipWhile(ColonsAndBlanks)

  if i < cmd.len and cmd[i] == '%':
    # `%` stands alone, never combined with a comma.
    i.inc
    i += cmd.skipWhile(ColonsAndBlanks, i)
    return ok ExRangePrefix(range: ExLineRange(kind: erkAll), rest: i)

  let first = ?parseAddress(cmd, i)
  var
    last = first
    foundComma = false

  let comma = i + cmd.skipWhile(Blanks, i)
  if comma < cmd.len and cmd[comma] == ',':
    foundComma = true
    i = comma + 1
    i += cmd.skipWhile(Blanks, i)
    last = ?parseAddress(cmd, i)

  if not (first.found or foundComma):
    # Nothing that could be a range, so the name starts here.
    return ok ExRangePrefix(rest: i)

  i += cmd.skipWhile(ColonsAndBlanks, i)
  ok ExRangePrefix(range: exAddresses(first.address, last.address), rest: i)
