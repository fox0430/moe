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

## The lines `:registers` shows, in the form of Vim's ex_display.

import std/[enumerate, strutils, unicode]

import registers, unicode_utils

const RegisterListingHeader* = "Type Name Content"

proc typeLetter(kind: RegisterKind): char =
  case kind
  of rkChars: 'c'
  of rkLines: 'l'
  of rkBlock: 'b'

proc isUnprintable(r: Rune): bool =
  ## Whether Vim's utf_printable refuses `r`: format characters that show no
  ## glyph or turn the text around. Surrogates are not here: their bytes do
  ## not decode, so they show byte by byte (`<ed><a0><80>`), not as `<d800>`.
  case r.int
  of 0x070F,
      0x180B .. 0x180E,
      0x200B .. 0x200F,
      0x202A .. 0x202E,
      0x2060 .. 0x206F,
      0xFEFF,
      0xFFF9 .. 0xFFFB,
      0xFFFE .. 0xFFFF:
    true
  else:
    false

proc listedText(r: Rune): string =
  ## `r` as ex_display shows it: a C0 control or DEL as `^X`, a C1 control or a
  ## byte that does not decode as `<85>`, a format character as `<200b>`.
  if r.isInvalidByteRune:
    invalidByteText(r)
  elif r.isC0Control:
    if r.int == 0x7F:
      "^?"
    else:
      "^" & chr(r.int + 64)
  elif r.isC1Control:
    "<" & toHex(r.int, 2).toLowerAscii & ">"
  elif r.isUnprintable:
    "<" & toHex(r.int, 4).toLowerAscii & ">"
  else:
    $r

proc listingContent*(reg: Register, width: int): string =
  ## `reg`'s text in `width - 11` cells: its line breaks as `^J`, a linewise
  ## one's last line ended by one too, and what does not fit dropped with no
  ## mark, as Vim's ex_display.
  var room = width - 11
  for i, (text, first, last) in enumerate(reg.lineSpans):
    if room <= 1:
      break
    if i > 0:
      result.add "^J"
      room -= 2
    var pos = first
    while pos <= last:
      let (r, size) = text.charAtByte(pos)
      pos += size
      let shown = r.listedText
      room -= (if shown == $r: r.charWidth else: shown.len)
      if room < 0:
        break
      result.add shown
  if room > 1 and reg.kind == rkLines:
    result.add "^J"

proc listingLine*(name: char, reg: Register, width: int): string =
  ## The line `:registers` shows for the register `name` on a screen `width`
  ## cells wide.
  "  " & reg.kind.typeLetter & "  \"" & name & "   " & reg.listingContent(width)

proc registerListing*(
    r: Registers,
    names: string,
    readSelections: bool,
    width: int,
    readOnly: openArray[(char, Register)] = [],
): seq[string] =
  ## What `:registers {names}` shows: the header, then the registers in
  ## `names` that were ever written (all when empty), then the read-only
  ## ones in `readOnly` that hold something, as Vim's ex_display.
  result = @[RegisterListingHeader]
  for (name, reg) in r.listedRegisters(names, readSelections):
    result.add listingLine(name, reg, width)
  for (name, reg) in readOnly:
    result.add listingLine(name, reg, width)
