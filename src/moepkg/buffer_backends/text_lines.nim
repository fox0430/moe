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

## Splitting a text into the lines a backend stores, each made once at its
## size: POSIX lines, where a newline ends a line, so "hello\n" and "hello" are
## one line, "hello\n\n" two, and "" one empty line.

from std/strutils import count, find

func posixLineCount*(text: string): int =
  ## How many lines `text` holds.
  result = text.count('\n')
  if text.len == 0 or text[^1] != '\n':
    inc result

iterator posixLines*(text: string): string =
  ## The lines of `text`, without their newlines.
  if text.len == 0:
    yield ""
  var start = 0
  while start < text.len:
    var stop = text.find('\n', start)
    if stop < 0:
      stop = text.len
    yield text.substr(start, stop - 1)
    start = stop + 1
