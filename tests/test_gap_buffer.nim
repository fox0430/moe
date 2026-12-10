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

import ../src/moepkg/buffer_backends/gap_buffer {.all.}
import buffer_backend_test_helper

# Test helpers reproducing the former linear-index API on top of the
# line/column API. The flat byte offset <-> (line, col) mapping is shared via
# buffer_backend_test_helper (offsetToLineCol / flatByteLen).

proc insertAtOffset(gb: GapBuffer, idx: int, text: string) =
  ## Reproduce the removed linear-index `insert(idx, text)` (splits on '\n').
  ## A negative index is a no-op, matching the removed API.
  if text.len == 0 or idx < 0:
    return
  let (line, col) = gb.offsetToLineCol(idx)
  if '\n' notin text:
    gb.insertIntoLine(line, col, text)
    return
  # Split on newlines and rebuild the line layout.
  let parts = text.split('\n')
  let original = gb.getLine(line)
  let
    pre = original[0 ..< col]
    post = original[col .. ^1]
  gb.replaceLine(line, pre & parts[0])
  for i in 1 ..< parts.len:
    let content =
      if i == parts.len - 1:
        parts[i] & post
      else:
        parts[i]
    gb.insertLine(line + i, content)

proc deleteAtOffset(gb: GapBuffer, idx: int, count: int) =
  ## Reproduce the removed linear-index `delete(idx, count)` no-op guards
  ## then delegate to the kept cross-line deleteAtLineCol. Bounds-checks against
  ## the flat byte length rather than `$gb`, which would allocate the whole
  ## buffer just to read its length.
  if count <= 0 or idx < 0 or idx >= gb.flatByteLen:
    return
  let (line, col) = gb.offsetToLineCol(idx)
  gb.deleteAtLineCol(line, col, count)

suite "GapBuffer - Byte-offset helpers":
  # Many tests below build their layout with insertAtOffset/deleteAtOffset.
  test "insertAtOffset at 0, mid-text and the end":
    let gb = newGapBuffer("ab\ncd")
    gb.insertAtOffset(0, "X")
    gb.insertAtOffset(4, "Y")
    gb.insertAtOffset(gb.flatByteLen, "Z")
    check $gb == "Xab\nYcdZ"

  test "insertAtOffset splits on newlines and ignores a negative index":
    let gb = newGapBuffer("ab")
    gb.insertAtOffset(1, "1\n2")
    gb.insertAtOffset(-1, "X")
    check gb.len == 2
    check $gb == "a1\n2b"

  test "deleteAtOffset at both ends, across a newline and past the end":
    let gb = newGapBuffer("ab\ncd")
    gb.deleteAtOffset(0, 1)
    check $gb == "b\ncd"
    gb.deleteAtOffset(gb.flatByteLen - 1, 1)
    check $gb == "b\nc"
    gb.deleteAtOffset(1, 1)
    check $gb == "bc"
    gb.deleteAtOffset(1, 100)
    check $gb == "b"

  test "deleteAtOffset out of range or with count 0 does nothing":
    let gb = newGapBuffer("hello")
    gb.deleteAtOffset(-1, 1)
    gb.deleteAtOffset(gb.flatByteLen, 1)
    gb.deleteAtOffset(2, 0)
    check $gb == "hello"

suite "GapBuffer - Memory Usage":
  test "getGapInfo returns valid info":
    let gb = newGapBuffer("test")
    let info = gb.getGapInfo()
    check info.start >= 0
    check info.size >= 0
    check info.capacity > 0

suite "GapBuffer - Gap Management & Resize":
  test "gap position after sequential insertions":
    let gb = newGapBuffer()
    for i in 0 ..< 5:
      gb.insertLine(i, "line " & $i)
    let info = gb.getGapInfo()
    # After sequential insertions, gap moves to insertion point + 1
    # After inserting at position i, gap is at i+1
    # Last insertion was at position 4, so gap should be at 5
    check info.start == 5

  test "gap position after insertions at beginning":
    let gb = newGapBuffer("initial")
    for i in 0 ..< 5:
      gb.insertLine(0, "line " & $i)
    let info = gb.getGapInfo()
    # After insertions at position 0, gap moves to 0, then after insert it's at 1
    # Since we keep inserting at 0, gap alternates but ends at 1
    check info.start == 1

  test "gap position after mixed insertions":
    let gb = newGapBuffer()
    gb.insertLine(0, "first")
    gb.insertLine(1, "second")
    gb.insertLine(1, "middle") # Insert in middle
    let info = gb.getGapInfo()
    # Gap should be at last insertion point
    check info.start == 2

  test "ensure gap resize on large insertion":
    let gb = newGapBuffer()
    let initialInfo = gb.getGapInfo()
    let initialCapacity = initialInfo.capacity

    # Insert enough lines to trigger resize
    for i in 0 ..< (initialCapacity + 10):
      gb.insertLine(i, "line " & $i)

    let finalInfo = gb.getGapInfo()
    check finalInfo.capacity > initialCapacity

  test "gap size maintained after deletions":
    let gb = newGapBuffer()
    for i in 0 ..< 50:
      gb.insertLine(i, "line " & $i)

    let beforeInfo = gb.getGapInfo()

    # Delete some lines
    for i in 0 ..< 10:
      gb.deleteLine(0)

    let afterInfo = gb.getGapInfo()
    # Gap size should increase after deletions
    check afterInfo.size >= beforeInfo.size + 10

  test "alternating insert/delete maintains consistency":
    let gb = newGapBuffer("initial")
    for i in 0 ..< 20:
      gb.insertLine(0, "line " & $i)
      if i mod 2 == 0 and gb.len > 1:
        gb.deleteLine(1)

    # Check buffer is still consistent
    check gb.len > 0
    for i in 0 ..< gb.len:
      discard gb[i] # Should not crash

suite "GapBuffer - Memory & Performance Characteristics":
  test "gap info reflects actual buffer state":
    let gb = newGapBuffer()
    let info1 = gb.getGapInfo()
    check info1.start == 1 # After initial empty line
    check info1.capacity >= 16 # MIN_GAP_SIZE

    gb.insertLine(0, "line0")
    let info2 = gb.getGapInfo()
    check info2.start == 1

    gb.insertLine(2, "line2")
    let info3 = gb.getGapInfo()
    check info3.start == 3

suite "GapBuffer - Gap Management (Low-level)":
  test "gap expansion on many insertions":
    let gb = newGapBuffer()

    # Insert many lines to force gap expansion
    for i in 0 ..< 100:
      gb.insertLine(i, "Line " & $i)

    # Verify all lines are intact
    check gb.lineCount() == 101 # 100 inserted + 1 initial
    for i in 0 ..< 100:
      check gb.getLine(i) == "Line " & $i

  test "content integrity after gap moves":
    let gb = newGapBuffer("Line1\nLine2\nLine3\nLine4\nLine5")

    # Insert at different positions to force gap movement
    gb.insertAtOffset(0, "A") # Gap moves to line 0
    gb.insertAtOffset(($gb).len, "Z") # Gap moves to end

    # Verify content is still correct
    check gb.getLine(0) == "ALine1"
    check gb.getLine(4) == "Line5Z"

  test "alternating insert positions":
    let gb = newGapBuffer("AAAA\nBBBB\nCCCC")

    # Insert at first line
    gb.insertIntoLine(0, 2, "1")
    check gb.getLine(0) == "AA1AA"

    # Insert at last line (line number is gb.lineCount - 1)
    gb.insertIntoLine(gb.lineCount - 1, 2, "2")
    check gb.getLine(2) == "CC2CC"

    # Insert at middle line (line 1)
    gb.insertIntoLine(1, 2, "3")
    check gb.getLine(1) == "BB3BB"

  test "large buffer with many operations":
    let gb = newGapBuffer()

    # Build a large buffer
    for i in 0 ..< 500:
      gb.insertAtOffset(($gb).len, "X")
      if i mod 10 == 0:
        gb.insertAtOffset(($gb).len, "\n")

    # Verify structure
    let lineCount = gb.lineCount()
    check lineCount > 1

    # Delete from various positions
    gb.deleteAtOffset(0, 10)
    gb.deleteAtOffset(100, 10)
    gb.deleteAtOffset(200, 10)

    # Insert again
    gb.insertAtOffset(50, "TEST")

    # Verify buffer is still usable
    let text = $gb
    check text.find("TEST") != -1
    check text.find("X") != -1

  test "gap remains functional after resize":
    let gb = newGapBuffer()

    # Small operations
    for i in 0 ..< 10:
      gb.insertLine(i, "Small" & $i)

    check gb.lineCount() == 11

    # Large expansion
    for i in 10 ..< 200:
      gb.insertLine(i, "Large" & $i)

    check gb.lineCount() == 201

    # Verify random access still works
    check gb.getLine(5) == "Small5"
    check gb.getLine(50) == "Large50"
    check gb.getLine(150) == "Large150"

  test "rapid insert/delete cycles":
    let gb = newGapBuffer("Base")

    for cycle in 0 ..< 50:
      gb.insertAtOffset(2, "XY")
      gb.deleteAtOffset(2, 2)

    # Should return to original state
    check $gb == "Base"

suite "GapBuffer - Stress Tests":
  test "alternating operations at different positions":
    let gb = newGapBuffer("AAAA\nBBBB\nCCCC\nDDDD")

    # Operations that force gap movement
    for i in 0 ..< 50:
      gb.insertAtOffset(0, "X") # Insert at start
      gb.insertAtOffset(($gb).len, "Y") # Insert at end
      if i mod 5 == 0:
        gb.deleteAtOffset(($gb).len div 2, 1) # Delete from middle

    # Verify buffer is still consistent
    check gb.lineCount() >= 1
    let text = $gb
    check text.len > 0

suite "GapBuffer - Boundary Conditions":
  test "insert at exact capacity boundary":
    let gb = newGapBuffer()
    let initialInfo = gb.getGapInfo()

    # Fill exactly to initial capacity
    for i in 0 ..< initialInfo.capacity - 1:
      gb.insertLine(i, "L" & $i)

    # One more should trigger resize
    let beforeResize = gb.getGapInfo()
    gb.insertLine(gb.lineCount(), "Overflow")
    let afterResize = gb.getGapInfo()

    check afterResize.capacity > beforeResize.capacity

suite "GapBuffer - Deleted lines release their strings":
  test "deleteLine empties the slot it takes into the gap":
    let gb = newGapBuffer("aaa\nbbb\nccc")
    gb.deleteLine(1)
    check $gb == "aaa\nccc"
    check gb.gapHoldsNoText

  test "a multi-line deleteAtLineCol empties the joined lines' slots":
    let gb = newGapBuffer("aaa\nbbb\nccc\nddd")
    gb.deleteAtLineCol(0, 1, 10) # "aa\nbbb\nccc\n"
    check $gb == "a\nddd"
    check gb.gapHoldsNoText

  test "clear empties every slot":
    let gb = newGapBuffer("aaa\nbbb\nccc")
    gb.clear()
    check $gb == ""
    check gb.lineCount == 1
    check gb.gapHoldsNoText

  test "a single-line deleteAtLineCol cuts within the line":
    let gb = newGapBuffer("abcdef\nxyz")
    gb.deleteAtLineCol(0, 1, 3)
    check $gb == "aef\nxyz"
