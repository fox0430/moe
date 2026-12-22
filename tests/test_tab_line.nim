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

## Tests for tab_line.nim - Tab line rendering for moe editor

import std/[unittest, options, strutils]

import pkg/celina

import ../src/moepkg/[types, unicode_utils]
import ../src/moepkg/buffer/core
import ../src/moepkg/tab_line {.all.}

proc createTestBuffer(): celina.Buffer =
  ## Create a minimal Celina Buffer for testing
  result = newBuffer(80, 24)
  result.area = Rect(x: 0, y: 0, width: 80, height: 24)

proc createTestTextBuffer(filePath: string = "", modified: bool = false): TextBuffer =
  ## Create a TextBuffer for testing with optional file path
  result = newTextBuffer()
  if filePath.len > 0:
    result.takeName(filePath)
  if modified:
    # Simulate modification by a change undo did not record
    result.markUnrecordedChange()

proc getBufferLine(buffer: celina.Buffer, y: int): string =
  ## Extract a line from celina Buffer as string
  result = ""
  for x in 0 ..< buffer.area.width:
    result.add(buffer[x, y].symbol)

suite "TabLine - buildTabText":
  test "Build tab text for unnamed buffer":
    let buf = createTestTextBuffer()
    let text = buildTabText(buf)
    check text == " No Name "

  test "Build tab text for named buffer":
    let buf = createTestTextBuffer("/path/to/file.nim")
    let text = buildTabText(buf)
    check text == " file.nim "

  test "Build tab text for modified unnamed buffer":
    let buf = createTestTextBuffer("", modified = true)
    let text = buildTabText(buf)
    check text == " No Name[+] "

  test "Build tab text for modified named buffer":
    let buf = createTestTextBuffer("/path/to/file.nim", modified = true)
    let text = buildTabText(buf)
    check text == " file.nim[+] "

  test "Build tab text extracts filename only":
    let buf = createTestTextBuffer("/very/long/path/to/some/deep/directory/file.txt")
    let text = buildTabText(buf)
    check text == " file.txt "

  test "displayName overrides filename":
    let buf = createTestTextBuffer("/path/to/file.nim")
    buf.displayName = some("[Terminal: bash]")
    let text = buildTabText(buf)
    check text == " [Terminal: bash] "

  test "displayName suppresses modified marker":
    let buf = createTestTextBuffer("/path/to/file.nim", modified = true)
    buf.displayName = some("[Terminal: htop]")
    let text = buildTabText(buf)
    check text == " [Terminal: htop] "

suite "TabLine - tabLineLayout":
  test "All tabs fit":
    let layout = tabLineLayout([5, 5, 5], center = 1, width = 15)
    check layout.first == 0
    check layout.last == 2
    check layout.xs == @[0, 5, 10]
    check layout.leftHidden == 0
    check layout.rightHidden == 0

  test "The right end overflows":
    let layout = tabLineLayout([5, 5, 5, 5], center = 0, width = 14)
    check (layout.first, layout.last) == (0, 1)
    check layout.xs == @[0, 5]
    check layout.leftHidden == 0
    check layout.rightHidden == 2
    check layout.rightMarkerX == 10

  test "The left end overflows":
    let layout = tabLineLayout([5, 5, 5, 5], center = 3, width = 14)
    check (layout.first, layout.last) == (2, 3)
    # After "<2 ".
    check layout.xs == @[3, 8]
    check layout.leftHidden == 2
    check layout.rightHidden == 0

  test "Both ends overflow: the longer side loses a tab first":
    # 10 cells before the center, 20 after: the right side goes down to the
    # left's length, then they take turns, the left first on a tie.
    let layout = tabLineLayout([5, 5, 5, 5, 5, 5, 5], center = 2, width = 21)
    check (layout.first, layout.last) == (1, 3)
    check layout.xs == @[3, 8, 13]
    check layout.leftHidden == 1
    check layout.rightHidden == 3
    check layout.rightMarkerX == 18

  test "A center wider than the line is cut to fit beside the markers":
    # "<1 " + 14 + " 1>".
    let layout = tabLineLayout([5, 30, 5], center = 1, width = 20)
    check (layout.first, layout.last) == (1, 1)
    check layout.xs == @[3]
    check layout.widths == @[14]
    check layout.leftHidden == 1
    check layout.rightHidden == 1
    check layout.rightMarkerX == 17

  test "The only tab is cut to the line":
    let layout = tabLineLayout([30], center = 0, width = 20)
    check layout.xs == @[0]
    check layout.widths == @[20]

  test "The markers go when they leave the center too few cells":
    check tabLineLayout([5, 30, 5], center = 1, width = 15).widths == @[9]
    let layout = tabLineLayout([5, 30, 5], center = 1, width = 14)
    check layout.widths == @[14]
    check layout.leftHidden == 0
    check layout.rightHidden == 0

  test "Nothing on a line of no width":
    let layout = tabLineLayout([5, 30], center = 1, width = 0)
    check layout.last < layout.first

  test "The markers go when only the center fits":
    let layout = tabLineLayout([5, 10, 5], center = 1, width = 12)
    check (layout.first, layout.last) == (1, 1)
    check layout.xs == @[0]
    check layout.leftHidden == 0
    check layout.rightHidden == 0

  test "No neighbour beside the center when the markers do not fit":
    # "<1 " + 6 + 2 and 6 + " 1>" pass 8; a neighbour kept without markers
    # would hide the other tab with no count.
    let layout = tabLineLayout([2, 6, 2], center = 1, width = 8)
    check (layout.first, layout.last) == (1, 1)
    check layout.xs == @[0]
    check layout.leftHidden == 0
    check layout.rightHidden == 0

  test "No tab hides unmarked beside a neighbour":
    var widths = @[5, 15]
    for i in 0 ..< 10:
      widths.add 1
    let layout = tabLineLayout(widths, center = 1, width = 20)
    check (layout.first, layout.last) == (1, 1)
    check layout.leftHidden == 1
    check layout.rightHidden == 10

  test "Without a center the tabs fill from the left":
    let layout = tabLineLayout([5, 5, 5, 5], center = -1, width = 14)
    check (layout.first, layout.last) == (0, 1)
    check layout.rightHidden == 2

  test "A marker counts its digits":
    var widths: seq[int]
    for i in 0 ..< 13:
      widths.add 5
    # " 12>" takes 4 cells: 5 + 4 fits in 9, not in 8.
    check tabLineLayout(widths, center = 0, width = 9).rightHidden == 12
    check tabLineLayout(widths, center = 0, width = 8).rightHidden == 0

suite "TabLine - drawTabLine":
  test "Renders single tab":
    var displayBuffer = createTestBuffer()
    let buf1 = createTestTextBuffer("/path/file1.nim")

    drawTabLine(@[buf1], some(buf1.id), some(buf1.id), displayBuffer, 0, 0, 80)

    check " file1.nim " in getBufferLine(displayBuffer, 0)

  test "Renders multiple tabs":
    var displayBuffer = createTestBuffer()
    let buf1 = createTestTextBuffer("/path/file1.nim")
    let buf2 = createTestTextBuffer("/path/file2.nim")
    let buf3 = createTestTextBuffer("/path/file3.nim")

    drawTabLine(
      @[buf1, buf2, buf3], some(buf1.id), some(buf1.id), displayBuffer, 0, 0, 80
    )

    let line = getBufferLine(displayBuffer, 0)
    check line.startsWith(" file1.nim  file2.nim  file3.nim ")

  test "Renders modified marker":
    var displayBuffer = createTestBuffer()
    let buf1 = createTestTextBuffer("/path/file1.nim", modified = true)

    drawTabLine(@[buf1], some(buf1.id), some(buf1.id), displayBuffer, 0, 0, 80)

    check " file1.nim[+] " in getBufferLine(displayBuffer, 0)

  test "Keeps the center tab and counts what each end hides":
    var displayBuffer = createTestBuffer()
    # " verylongfilenameN.nim " is 23 cells or more: three fit in 80 with the
    # markers.
    var buffers: seq[TextBuffer] = @[]
    for i in 0 ..< 20:
      buffers.add(createTestTextBuffer("/path/verylongfilename" & $i & ".nim"))

    drawTabLine(
      buffers, some(buffers[10].id), some(buffers[10].id), displayBuffer, 0, 0, 80
    )

    let line = getBufferLine(displayBuffer, 0)
    check line.startsWith("<9 ")
    check "verylongfilename10" in line
    check line.strip.endsWith(" 8>")

  test "Cuts a center tab wider than the line, and a click on it hits":
    let
      other = createTestTextBuffer("/path/a.nim")
      long = createTestTextBuffer("/path/" & "x".repeat(30) & ".nim")
    var displayBuffer = createTestBuffer()
    drawTabLine(@[other, long], some(long.id), some(long.id), displayBuffer, 0, 0, 20)
    check displayBuffer.getBufferLine(0).strip(leading = false) ==
      "<1  " & "x".repeat(13) & "..."
    for column in 0 ..< 3:
      check hitTestTabLine(@[other, long], some(long.id), 0, 20, column) == -1
    for column in 3 ..< 20:
      check hitTestTabLine(@[other, long], some(long.id), 0, 20, column) == 1
    check hitTestTabLine(@[other, long], some(long.id), 0, 20, 20) == -1

  test "Pads a tab cut before a wide character":
    let long = createTestTextBuffer("/path/" & "あ".repeat(20) & ".nim")
    var displayBuffer = createTestBuffer()
    drawTabLine(@[long], some(long.id), some(long.id), displayBuffer, 0, 0, 21)
    # " " + 8 wide + "..." is 20 cells.
    check displayBuffer[19, 0].symbol == "."
    check displayBuffer[20, 0].symbol == " "
    check displayBuffer[20, 0].style == displayBuffer[0, 0].style
    check displayBuffer[21, 0].style != displayBuffer[0, 0].style

  test "An emoji of several runes is drawn whole, in the cells of its tab":
    for name in ["👨‍👩‍👧.txt", "👍🏽.md", "❤️.md"]:
      let
        buf = createTestTextBuffer("/path/" & name)
        w = displayWidth(buildTabText(buf))
      var displayBuffer = createTestBuffer()
      drawTabLine(@[buf], some(buf.id), some(buf.id), displayBuffer, 0, 0, 40)
      check name in displayBuffer.getBufferLine(0)
      check displayBuffer[w - 1, 0].style == getCurrentTabStyle()
      check displayBuffer[w, 0].style == getTabStyle()
      check hitTestTabLine(@[buf], some(buf.id), 0, 40, w - 1) == 0
      check hitTestTabLine(@[buf], some(buf.id), 0, 40, w) == -1

  test "A cut tab keeps its modified mark":
    let long = createTestTextBuffer("/path/" & "x".repeat(30), modified = true)
    var displayBuffer = createTestBuffer()
    drawTabLine(@[long], some(long.id), some(long.id), displayBuffer, 0, 0, 20)
    check displayBuffer.getBufferLine(0).strip(leading = false) ==
      " " & "x".repeat(13) & "...[+]"

  test "A tab cut the most beside the markers keeps a wide letter":
    let buf = createTestTextBuffer("日本語ファイル.txt", modified = true)
    check buildTabText(buf, MinCutTabWidth) == " 日...[+]"

  test "A name is whole when only its trailing blank does not fit":
    for modified in [false, true]:
      let
        buf = createTestTextBuffer("/path/file.nim", modified)
        text = " file.nim" & (if modified: "[+]" else: "")
      check buildTabText(buf, text.len + 1) == text & " "
      check buildTabText(buf, text.len) == text
      check "..." in buildTabText(buf, text.len - 1)

  test "A cut tab never passes its width":
    for modified in [false, true]:
      let long = createTestTextBuffer("/path/" & "👍🏽あ".repeat(9), modified)
      for width in 0 .. 30:
        check displayWidth(buildTabText(long, width)) <= width
      check ("[+]" in buildTabText(long, 3)) == modified

  test "Renders at specified Y position":
    var displayBuffer = createTestBuffer()
    let buf1 = createTestTextBuffer("/path/file1.nim")

    drawTabLine(@[buf1], some(buf1.id), some(buf1.id), displayBuffer, 5, 0, 80)

    check " file1.nim " in getBufferLine(displayBuffer, 5)
    check getBufferLine(displayBuffer, 0).strip() == ""

  test "Renders at specified X position":
    var displayBuffer = createTestBuffer()
    let buf1 = createTestTextBuffer("/path/file1.nim")

    drawTabLine(@[buf1], some(buf1.id), some(buf1.id), displayBuffer, 0, 10, 70)

    let line = getBufferLine(displayBuffer, 0)
    # First 10 characters should be spaces (unchanged)
    check line[0 ..< 10].strip() == ""
    check line[10 ..< 21] == " file1.nim "

suite "TabLine - current tab":
  test "Marks no tab current when none is given":
    require getCurrentTabStyle() != getTabStyle()
    let buf1 = createTestTextBuffer("/path/file1.nim")
    var marked = createTestBuffer()
    var unmarked = createTestBuffer()

    drawTabLine(@[buf1], some(buf1.id), some(buf1.id), marked, 0, 0, 80)
    drawTabLine(@[buf1], none(BufferId), some(buf1.id), unmarked, 0, 0, 80)

    check marked[1, 0].style == getCurrentTabStyle()
    check unmarked[1, 0].style == getTabStyle()

  test "The markers are in the tab color":
    var displayBuffer = createTestBuffer()
    var buffers: seq[TextBuffer] = @[]
    for i in 0 ..< 3:
      buffers.add(createTestTextBuffer("/path/file" & $i & ".nim"))

    # " fileN.nim " is 11 cells: "<1 " and two tabs take 25.
    drawTabLine(
      buffers, some(buffers[2].id), some(buffers[2].id), displayBuffer, 0, 0, 25
    )

    check getBufferLine(displayBuffer, 0).startsWith("<1 ")
    check displayBuffer[0, 0].style == getTabStyle()

suite "TabLine - hitTestTabLine":
  test "Single tab - click inside":
    let buf1 = createTestTextBuffer("/path/file1.nim")
    # Tab text: " file1.nim " = 11 chars, range [0, 11)
    check hitTestTabLine(@[buf1], none(BufferId), 0, 80, 5) == 0

  test "Single tab - click at start":
    let buf1 = createTestTextBuffer("/path/file1.nim")
    check hitTestTabLine(@[buf1], none(BufferId), 0, 80, 0) == 0

  test "Single tab - click outside tab area":
    let buf1 = createTestTextBuffer("/path/file1.nim")
    let tabWidth = displayWidth(buildTabText(buf1))
    check hitTestTabLine(@[buf1], none(BufferId), 0, 80, tabWidth) == -1

  test "Multiple tabs - click each tab":
    let buf1 = createTestTextBuffer("/path/a.nim")
    let buf2 = createTestTextBuffer("/path/b.nim")
    let buf3 = createTestTextBuffer("/path/c.nim")
    let buffers = @[buf1, buf2, buf3]
    let w1 = displayWidth(buildTabText(buf1))
    let w2 = displayWidth(buildTabText(buf2))

    check hitTestTabLine(buffers, none(BufferId), 0, 80, 0) == 0
    check hitTestTabLine(buffers, none(BufferId), 0, 80, w1) == 1
    check hitTestTabLine(buffers, none(BufferId), 0, 80, w1 + w2) == 2

  test "Click beyond all tabs returns -1":
    let buf1 = createTestTextBuffer("/path/a.nim")
    let w = displayWidth(buildTabText(buf1))
    check hitTestTabLine(@[buf1], none(BufferId), 0, 80, w + 10) == -1

  test "Tab hidden by width limit returns -1":
    let buf1 = createTestTextBuffer("/path/verylongfilename1.nim")
    let buf2 = createTestTextBuffer("/path/verylongfilename2.nim")
    let w1 = displayWidth(buildTabText(buf1))
    # Only the first tab fits.
    check hitTestTabLine(@[buf1, buf2], some(buf1.id), 0, w1, w1 + 2) == -1

  test "A marker is no tab":
    var buffers: seq[TextBuffer] = @[]
    for i in 0 ..< 3:
      buffers.add(createTestTextBuffer("/path/file" & $i & ".nim"))
    let w = displayWidth(buildTabText(buffers[1]))
    # "<1 " then the second and third tabs.
    check hitTestTabLine(buffers, some(buffers[2].id), 0, 25, 0) == -1
    check hitTestTabLine(buffers, some(buffers[2].id), 0, 25, 3) == 1
    check hitTestTabLine(buffers, some(buffers[2].id), 0, 25, 3 + w) == 2

  test "With tabLineX offset":
    let buf1 = createTestTextBuffer("/path/file.nim")
    let w = displayWidth(buildTabText(buf1))
    check hitTestTabLine(@[buf1], none(BufferId), 10, 80, 10) == 0
    check hitTestTabLine(@[buf1], none(BufferId), 10, 80, 9) == -1
    check hitTestTabLine(@[buf1], none(BufferId), 10, 80, 10 + w) == -1

suite "TabLine - tabPageNumbers":
  test "None for only one tab page":
    let numbers = tabPageNumbers(1, 0, 80)
    check numbers.texts.len == 0
    check numbers.x == 80
    check numbers.buffersWidth == 80
    check numbers.layout.tabAt(0) == -1

  test "Flush with the right end":
    let numbers = tabPageNumbers(3, 1, 80)
    check numbers.texts == @[" 1 ", " 2 ", " 3 "]
    check numbers.x == 71
    check numbers.buffersWidth == 70
    check numbers.layout.xs == @[0, 3, 6]

  test "At most half of the line, the current one in view":
    for current in 0 ..< 20:
      let numbers = tabPageNumbers(20, current, 40)
      check numbers.x >= 20
      check current in numbers.layout.first .. numbers.layout.last
      check numbers.layout.leftHidden + numbers.layout.rightHidden +
        numbers.layout.xs.len == 20

  test "Past half of a narrow line for the counts beside the current one":
    # "<2 " + " 3 " + " 2>" is 9 cells, all five numbers 15.
    for width in 9 .. 17:
      let numbers = tabPageNumbers(5, 2, width)
      check numbers.x == width - 9
      check numbers.layout.leftHidden == 2
      check numbers.layout.rightHidden == 2
    check tabPageNumbers(5, 2, 8).layout.xs.len == 0

  test "None on a line too narrow for the current one":
    let numbers = tabPageNumbers(2, 0, 5)
    check numbers.x == 5
    check numbers.layout.last < numbers.layout.first

suite "TabLine - sanitize control characters":
  proc hasControl(s: string): bool =
    for r in s.runes:
      if isC0Control(r):
        return true
    false

  test "buildTabText sanitizes C0 and DEL in filePath filename":
    let buf = createTestTextBuffer("/path/to/\x1Bfile\x00name\x7F.nim")
    let txt = buildTabText(buf)
    check not hasControl(txt)
    check "\x1B" notin txt
    check "file name .nim" in txt or "file name" in txt
    check displayWidth(txt) == displayWidth(sanitizeForDisplay(txt))

  test "buildTabText sanitizes displayName with controls":
    let buf = createTestTextBuffer("/path/file.nim")
    buf.displayName = some("Term\x1B[2Jbash\x00\x7F")
    let txt = buildTabText(buf)
    check not hasControl(txt)
    check "Term [2Jbash" in txt
    check txt == " Term [2Jbash   "

  test "buildTabText preserves wide chars and emoji while sanitizing controls":
    let buf = createTestTextBuffer("/tmp/漢\x00字🎉\x1B.nim")
    let txt = buildTabText(buf)
    check not hasControl(txt)
    check "漢 字" in txt
    check "🎉" in txt
    check displayWidth(txt) == displayWidth(sanitizeForDisplay(txt))

  test "buildTabTextHitTest width consistency after sanitization":
    let bufCtrl = createTestTextBuffer("/path/a\x1Bb.nim")
    let bufSpace = createTestTextBuffer("/path/a b.nim")
    check buildTabText(bufCtrl) == buildTabText(bufSpace)
    check displayWidth(buildTabText(bufCtrl)) == displayWidth(buildTabText(bufSpace))
    let buffers = @[bufCtrl]
    let w = displayWidth(buildTabText(bufCtrl))
    check hitTestTabLine(buffers, none(BufferId), 0, 80, 0) == 0
    check hitTestTabLine(buffers, none(BufferId), 0, 80, w) == -1
    check hitTestTabLine(buffers, none(BufferId), 0, 80, w - 1) == 0

  test "buildTabText with modified marker still sanitizes filename":
    let buf = createTestTextBuffer("/tmp/file\x1Bname.nim", modified = true)
    let txt = buildTabText(buf)
    check not hasControl(txt)
    check "file name.nim[+]" in txt

  test "drawTabLine sanitizes tabs with controls":
    var displayBuffer = createTestBuffer()
    let buf1 = createTestTextBuffer("/path/\x1Bfile1\x00.nim")
    let buf2 = createTestTextBuffer("/path/file2\x7F.nim")
    let buffers = @[buf1, buf2]
    drawTabLine(buffers, some(buf1.id), some(buf1.id), displayBuffer, 0, 0, 80)
    let line = getBufferLine(displayBuffer, 0)
    check not hasControl(line)
    check " file1 " in line or "file1" in line
    check "file2" in line

  test "drawTabLine sanitizes with displayName controls":
    var displayBuffer = createTestBuffer()
    let buf1 = createTestTextBuffer("/path/file1.nim")
    buf1.displayName = some("[Term\x1B:\x00bash]")
    let buffers = @[buf1]
    drawTabLine(buffers, some(buf1.id), some(buf1.id), displayBuffer, 0, 0, 80)
    let line = getBufferLine(displayBuffer, 0)
    check not hasControl(line)
    check "[Term : bash]" in line

  test "hitTestTabLine with multiple tabs sanitized widths":
    let buf1 = createTestTextBuffer("/path/a\x1Bb.nim")
    let buf2 = createTestTextBuffer("/path/c\x00d.nim")
    let buffers = @[buf1, buf2]
    let w1 = displayWidth(buildTabText(buf1))
    check hitTestTabLine(buffers, none(BufferId), 0, 80, 0) == 0
    check hitTestTabLine(buffers, none(BufferId), 0, 80, w1) == 1
    check hitTestTabLine(buffers, none(BufferId), 10, 80, 10) == 0
    check hitTestTabLine(buffers, none(BufferId), 10, 80, 10 + w1) == 1
