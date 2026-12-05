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

import std/[unittest, strutils]

import ../src/moepkg/buffer_backends/rope {.all.}

suite "Rope - Line Access":
  test "getLine and offset procs on empty middle line":
    # An empty non-last line exercises the lineStartByteOffset /
    # lineEndByteOffset path that getLine, [], and charAtLineCol use but the
    # lines/chars leaf walk bypasses.
    let r = newRope("a\n\nb")
    check r.len == 3
    check r.getLine(0) == "a"
    check r.getLine(1) == "" # empty middle line
    check r[1] == ""
    check r.getLine(2) == "b" # line after the empty one
    check r.charAtLineCol(2, 0) == 'b'
    # Direct offset endpoints on the empty non-last line and the line after it.
    check r.lineStartByteOffset(1) == 2
    check r.lineEndByteOffset(1) == 2 # empty line: start == end
    check r.lineStartByteOffset(2) == 3

suite "Rope - Replace Line":
  test "replaceLineRun matches replacing line by line":
    for (text, start, lines) in [
      ("a\nb\nc", 0, @["x", "y"]),
      ("a\nb\nc", 1, @["", "zz"]),
      ("a\nb\nc", 2, @["last"]),
      ("a\n\nc", 0, @["", "", ""]),
      ("a\nbb\nccc", 0, @["", "", ""]),
      ("", 0, @["only"]),
      ("", 0, @[""]),
    ]:
      let
        bulk = newRope(text)
        perLine = newRope(text)
      bulk.replaceLineRun(start, lines)
      for j, line in lines:
        perLine.replaceLine(start + j, line)
      check $bulk == $perLine
      check bulk.len == perLine.len

  test "replaceLineRun lands the run as one subtree":
    var lines: seq[string]
    for i in 0 ..< 1000:
      lines.add "line " & $i
    let r = newRope(lines.join("\n"))
    for line in lines.mitems:
      line = line.toUpperAscii
    r.replaceLineRun(0, lines)
    check $r == lines.join("\n")
    check r.getTreeInfo.leafCount == newRope(lines.join("\n")).getTreeInfo.leafCount

  test "replaceLineRun refuses lines the rope does not hold":
    let r = newRope("a\nb")
    expect IndexDefect:
      r.replaceLineRun(1, @["x", "y"])
    check $r == "a\nb"

suite "Rope - Memory and Info":
  test "getTreeInfo":
    let r = newRope("hello\nworld")
    let info = r.getTreeInfo()
    check info.totalBytes > 0
    check info.leafCount >= 1
