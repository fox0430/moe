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

## The valid UTF-8 a regex walks on a line: undecodable bytes as U+FFFD.

import ../unicode_utils

proc validUtf8Step*(line: string, i: int): tuple[lineBytes, validBytes: int] =
  ## The character of `line` at byte `i` as `toValidUtf8` writes it: its bytes
  ## in `line` and in the result. An undecodable byte becomes U+FFFD.
  if line[i].uint8 < 0x80'u8:
    return (1, 1)
  let size = max(line.runeSizeAt(i), 1)
  if size == 1 and line[i].uint8 >= 0x80'u8:
    (1, "\uFFFD".len)
  else:
    (size, size)

proc hasInvalidUtf8*(line: string): bool =
  ## Check if `line` has invalid UTF-8 per `runeSizeAt`/`charLen` model.
  ## Invalid lines must not be passed to `regex` (asserts in debug, UB in release).
  var i = 0
  while i < line.len:
    let step = line.validUtf8Step(i)
    if step.lineBytes != step.validBytes:
      return true
    i += step.lineBytes
  false

proc replaceInvalidUtf8*(line: string): string =
  ## `line` with undecodable bytes replaced by U+FFFD.
  result = newStringOfCap(line.len)
  var i, kept = 0
  while i < line.len:
    let step = line.validUtf8Step(i)
    if step.lineBytes != step.validBytes:
      result.add(line[kept ..< i])
      result.add("\uFFFD")
      kept = i + step.lineBytes
    i += step.lineBytes
  result.add(line[kept .. ^1])

proc toValidUtf8*(line: string): string =
  ## Return `line` with undecodable bytes replaced by U+FFFD so the result is
  ## valid UTF-8 for `regex`. Each undecodable byte becomes one character, so
  ## character indices (`charLen`, `byteToCharPos`) agree between `line` and
  ## the result; regex matches on the result translate back by character.
  if line.hasInvalidUtf8: line.replaceInvalidUtf8 else: line
