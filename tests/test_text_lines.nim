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

import std/[unittest, sequtils, strutils]

import ../src/moepkg/buffer_backends/text_lines

suite "Text lines: POSIX splitting":
  for (text, lines) in [
    ("", @[""]),
    ("hello", @["hello"]),
    ("hello\n", @["hello"]),
    ("hello\n\n", @["hello", ""]),
    ("\n", @[""]),
    ("a\n\nb", @["a", "", "b"]),
    ("a\nb\n", @["a", "b"]),
  ]:
    test "Splits " & text.escape:
      check text.posixLineCount == lines.len
      check toSeq(text.posixLines) == lines
