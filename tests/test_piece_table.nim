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

import std/[unittest, strutils, random, importutils]

import ../src/moepkg/buffer_backends/piece_table {.all.}
import buffer_backend_test_helper

privateAccess(PieceTreeNode)
privateAccess(TextPieceBuffer)
privateAccess(PieceTable)
privateAccess(PieceTableSnapshot)

proc verifyMetricsNode(node: PieceTreeNode): bool =
  ## Verify subtreeLength and subtreeLineFeedCount are consistent
  ## with children + self for every node in the subtree.
  if node.isNil:
    return true
  if not verifyMetricsNode(node.left):
    return false
  if not verifyMetricsNode(node.right):
    return false

  let ll = if node.left.isNil: 0 else: node.left.subtreeLength
  let rl = if node.right.isNil: 0 else: node.right.subtreeLength
  let expectedLen = ll + node.length + rl
  if node.subtreeLength != expectedLen:
    return false

  let llf = if node.left.isNil: 0 else: node.left.subtreeLineFeedCount
  let rlf = if node.right.isNil: 0 else: node.right.subtreeLineFeedCount
  let expectedLF = llf + node.lineFeedCount + rlf
  if node.subtreeLineFeedCount != expectedLF:
    return false

  true

proc verifyMetrics(pt: PieceTable): bool =
  verifyMetricsNode(pt.root)

proc blackHeight(node: PieceTreeNode): int =
  ## Returns the black-height of the subtree, or -1 if invalid.
  if node.isNil:
    return 1 # nil leaves are black
  let lh = blackHeight(node.left)
  let rh = blackHeight(node.right)
  if lh == -1 or rh == -1 or lh != rh:
    return -1
  if node.color == rbBlack:
    lh + 1
  else:
    lh

proc verifyRBProperties(pt: PieceTable): bool =
  ## Verify Red-Black Tree invariants:
  ## 1. Root is black (or nil)
  ## 2. Red nodes have only black children
  ## 3. All paths from root to leaves have the same black-height
  if pt.root.isNil:
    return true
  # Property 1: Root is black
  if pt.root.color != rbBlack:
    return false
  # Check properties 2 and 3 recursively
  proc checkNode(node: PieceTreeNode): bool =
    if node.isNil:
      return true
    # Property 2: Red node's children must be black
    if node.color == rbRed:
      if (not node.left.isNil and node.left.color == rbRed):
        return false
      if (not node.right.isNil and node.right.color == rbRed):
        return false
    checkNode(node.left) and checkNode(node.right)

  if not checkNode(pt.root):
    return false
  # Property 3: Uniform black-height
  blackHeight(pt.root) != -1

proc verifyInOrder(pt: PieceTable): bool =
  ## Verify that in-order traversal of tree nodes produces
  ## text matching $pt (including the trailing newline logic).
  var text = ""
  # Stack-based in-order traversal (no parent pointers needed)
  var stack: seq[PieceTreeNode] = @[]
  var cur = pt.root
  while cur != nil or stack.len > 0:
    while cur != nil:
      stack.add(cur)
      cur = cur.left
    cur = stack.pop()
    let buf = cur.buffer
    let sOff = buf.bufferOffset(cur.start)
    let eOff = buf.bufferOffset(cur.endPos)
    text.add(buf.value[sOff ..< eOff])
    cur = cur.right
  # Match $pt trailing newline behavior
  if pt.cachedLineCount > 1 and text.len > 0 and text[^1] == '\n':
    text.add('\n')
  text == $pt

proc verifyChunks(pt: PieceTable): bool =
  ## Every chunk the tree and active buffers reach belongs to the table's
  ## ledger, so snapshots and the table account for the same chunks.
  if pt.ledger.isNil or pt.buffers[biOriginal].isNil or pt.buffers[biAdd].isNil:
    return false
  if pt.buffers[biOriginal].ledger != pt.ledger or pt.buffers[biAdd].ledger != pt.ledger:
    return false
  var stack: array[64, PieceTreeNode]
  var sp = 0
  var cur = pt.root
  while cur != nil or sp > 0:
    while cur != nil:
      stack[sp] = cur
      inc sp
      cur = cur.left
    dec sp
    cur = stack[sp]
    if cur.buffer.isNil or cur.buffer.ledger != pt.ledger:
      return false
    cur = cur.right
  true

proc verifyAll(pt: PieceTable): bool =
  ## Convenience: verify all RB properties, metrics, and in-order consistency.
  verifyRBProperties(pt) and verifyMetrics(pt) and verifyInOrder(pt) and verifyChunks(
    pt
  )

proc insertB(pt: PieceTable, index: int, text: string) =
  ## Byte-offset insert, mirroring the removed `insert(index, text)`.
  ## Negative index is a no-op; index is clamped to the buffer end.
  ## Calls the internal insertTextAt directly: text may hold '\n', which the
  ## public line API does not take.
  if index < 0:
    return
  pt.insertTextAt(min(index, pt.cachedByteLen), text)

proc deleteB(pt: PieceTable, index: int, count: int = 1) =
  ## Byte-offset delete, mirroring the removed `delete(index, count)`.
  ## Out-of-range index is a no-op. Maps to deleteAtLineCol, which calls the
  ## same internal deleteNodeAt, so the resulting piece tree is byte-identical.
  if index < 0 or index >= pt.cachedByteLen:
    return
  let (line, col) = pt.offsetToLineCol(index)
  pt.deleteAtLineCol(line, col, count)

suite "PieceTable - Byte-offset helpers":
  # Many tests below build their layout with insertB/deleteB.
  test "insertB at 0, mid-text and cachedByteLen":
    let pt = newPieceTable("ab\ncd")
    pt.insertB(0, "X")
    pt.insertB(4, "Y")
    pt.insertB(pt.cachedByteLen, "Z")
    check $pt == "Xab\nYcdZ"

  test "insertB clamps past the end and ignores a negative index":
    let pt = newPieceTable("ab\ncd")
    pt.insertB(100, "Z")
    pt.insertB(-1, "X")
    check $pt == "ab\ncdZ"

  test "deleteB at both ends, across a newline and past the end":
    let pt = newPieceTable("ab\ncd")
    pt.deleteB(0, 1)
    check $pt == "b\ncd"
    pt.deleteB(pt.cachedByteLen - 1, 1)
    check $pt == "b\nc"
    pt.deleteB(1, 1)
    check $pt == "bc"
    pt.deleteB(1, 100)
    check $pt == "b"

  test "deleteB out of range does nothing":
    let pt = newPieceTable("hello")
    pt.deleteB(-1, 1)
    pt.deleteB(pt.cachedByteLen, 1)
    check $pt == "hello"

suite "PieceTable - Line Access":
  test "getLine and offset procs on empty middle line":
    # An empty line that is NOT the last line exercises the lineByteRange /
    # lineStartByteOffset path that getLine, [], and charAtLineCol depend on but
    # that the `lines` iterator (an independent leaf walk) bypasses.
    let pt = newPieceTable("a\n\nb")
    check pt.len == 3
    check pt.getLine(0) == "a"
    check pt.getLine(1) == "" # empty middle line
    check pt[1] == ""
    check pt.getLine(2) == "b" # line after the empty one
    check pt.charAtLineCol(2, 0) == 'b'
    # Direct offset endpoints on the empty non-last line and the line after it.
    check pt.lineStartByteOffset(1) == 2
    check pt.lineByteRange(1) == (2, 2) # empty line: start == end
    check pt.lineStartByteOffset(2) == 3
    check pt.lineByteRange(2) == (3, 4)

suite "PieceTable - Replace Line":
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
        bulk = newPieceTable(text)
        perLine = newPieceTable(text)
      bulk.replaceLineRun(start, lines)
      for j, line in lines:
        perLine.replaceLine(start + j, line)
      check $bulk == $perLine
      check bulk.len == perLine.len
      check verifyMetricsNode(bulk.root)

  test "replaceLineRun lands the run as one piece":
    var lines: seq[string]
    for i in 0 ..< 1000:
      lines.add "line " & $i
    let pt = newPieceTable(lines.join("\n"))
    for line in lines.mitems:
      line = line.toUpperAscii
    pt.replaceLineRun(0, lines)
    check $pt == lines.join("\n")
    check pt.getTableInfo.nodeCount == 1

  test "replaceLineRun refuses lines the table does not hold":
    let pt = newPieceTable("a\nb")
    expect IndexDefect:
      pt.replaceLineRun(1, @["x", "y"])
    check $pt == "a\nb"

suite "PieceTable - Memory and Info":
  test "getTableInfo":
    let pt = newPieceTable("hello\nworld")
    let info = pt.getTableInfo()
    check info.totalBytes > 0
    check info.nodeCount >= 1

suite "PieceTable - Subtree Metrics Consistency":
  test "metrics valid after many inserts":
    let pt = newPieceTable()
    for i in 0 ..< 20:
      pt.insertB(pt.cachedByteLen, "line" & $i & "\n")
    check verifyMetrics(pt)
    check verifyRBProperties(pt)

  test "metrics valid after many deletes":
    var text = ""
    for i in 0 ..< 20:
      text.add("line" & $i & "\n")
    let pt = newPieceTable(text)
    for i in countdown(pt.len - 1, 1):
      pt.deleteLine(i)
    check verifyMetrics(pt)
    check verifyRBProperties(pt)

  test "metrics valid after interleaved insert and delete":
    let pt = newPieceTable("start")
    for i in 0 ..< 15:
      pt.insertB(pt.cachedByteLen, "x" & $i)
      if pt.cachedByteLen > 5:
        pt.deleteB(0, 2)
    check verifyMetrics(pt)
    check verifyRBProperties(pt)

  test "metrics valid after node-splitting inserts":
    let pt = newPieceTable("abcdefghij")
    # Insert in the middle to force splits
    pt.insertB(5, "X")
    pt.insertB(3, "Y")
    pt.insertB(8, "Z")
    check verifyMetrics(pt)
    check verifyRBProperties(pt)
    check $pt == "abcYdeXfZghij"

  test "metrics valid after 15 consecutive operations with rotations":
    let pt = newPieceTable()
    for i in 0 ..< 15:
      pt.insertB(0, $chr(ord('a') + (i mod 26)))
    check verifyMetrics(pt)
    check verifyRBProperties(pt)
    check verifyInOrder(pt)

  test "cachedByteLen matches root subtreeLength":
    let pt = newPieceTable("hello\nworld\ntest")
    pt.insertB(5, "!!!")
    pt.deleteB(0, 2)
    if not pt.root.isNil:
      check pt.cachedByteLen == pt.root.subtreeLength

  test "cachedLineCount matches root subtreeLineFeedCount + 1":
    let pt = newPieceTable("a\nb\nc\nd")
    pt.insertLine(2, "new")
    pt.deleteLine(0)
    if not pt.root.isNil:
      check pt.cachedLineCount == pt.root.subtreeLineFeedCount + 1

suite "PieceTable - Stress Tests":
  test "100 consecutive inserts maintain RB properties":
    let pt = newPieceTable()
    for i in 0 ..< 100:
      pt.insertB(pt.cachedByteLen, "item" & $i & "\n")
    check verifyAll(pt)
    check pt.len == 101 # 100 newlines + final line

  test "50 inserts + 50 deletes maintain RB properties":
    let pt = newPieceTable()
    for i in 0 ..< 50:
      pt.insertB(pt.cachedByteLen, "data" & $i & "\n")
    for i in countdown(49, 0):
      pt.deleteLine(i)
    check verifyRBProperties(pt)
    check verifyMetrics(pt)

  test "random position insert/delete with content verification":
    var rng = initRand(42)
    let pt = newPieceTable("seed")
    var expected = "seed"
    for i in 0 ..< 50:
      if expected.len > 0 and rng.rand(1) == 0:
        # Insert
        let pos = rng.rand(expected.len)
        let ch = $chr(ord('a') + (i mod 26))
        pt.insertB(pos, ch)
        expected.insert(ch, pos)
      elif expected.len > 1:
        # Delete
        let pos = rng.rand(expected.len - 1)
        pt.deleteB(pos, 1)
        expected.delete(pos .. pos)
    check $pt == expected
    check verifyAll(pt)

  test "many nodes - getLine accuracy":
    let pt = newPieceTable("base")
    for i in 0 ..< 25:
      pt.insertLine(pt.len, "line" & $i)
    for i in 0 ..< pt.len:
      let line = pt.getLine(i)
      if i == 0:
        check line == "base"
      else:
        check line == "line" & $(i - 1)

suite "PieceTable - Node Split Details":
  test "insert in middle splits node":
    let pt = newPieceTable("abcdef")
    let infoBefore = pt.getTableInfo()
    pt.insertB(3, "X") # "abcXdef"
    let infoAfter = pt.getTableInfo()
    check infoAfter.nodeCount > infoBefore.nodeCount
    check $pt == "abcXdef"

  test "split preserves content":
    let pt = newPieceTable("0123456789")
    pt.insertB(5, "A")
    check $pt == "01234A56789"
    check ($pt).len == 11

  test "multiple splits increase node count":
    let pt = newPieceTable("abcdefghijklmnop")
    let initial = pt.getTableInfo().nodeCount
    pt.insertB(4, "W")
    pt.insertB(9, "X")
    pt.insertB(14, "Y")
    let final_info = pt.getTableInfo()
    check final_info.nodeCount > initial
    check verifyAll(pt)

  test "delete from middle of node creates two pieces":
    let pt = newPieceTable("abcdefgh")
    let before = pt.getTableInfo().nodeCount
    pt.deleteB(3, 2) # delete "de" -> "abcfgh"
    check $pt == "abcfgh"
    # Middle delete splits node into left + right parts
    check pt.getTableInfo().nodeCount >= before

  test "split nodes have correct line feed counts":
    let pt = newPieceTable("aa\nbb\ncc\ndd")
    pt.insertB(6, "X") # insert into "cc" -> "aa\nbb\nXcc\ndd"
    check verifyMetrics(pt)
    check pt.len == 4
    check pt[2] == "Xcc"

suite "PieceTable - Boundary Conditions":
  test "insert empty string is no-op":
    let pt = newPieceTable("hello")
    pt.insertB(2, "")
    check $pt == "hello"
    check pt.getTableInfo().nodeCount == 1

suite "PieceTable - Coalescing":
  test "consecutive appends coalesce into single node":
    let pt = newPieceTable("base")
    pt.insertB(4, "a")
    pt.insertB(5, "b")
    pt.insertB(6, "c")
    check $pt == "baseabc"
    check pt.getTableInfo().nodeCount == 2 # original + coalesced add
    check verifyAll(pt)

  test "different buffer pieces don't coalesce":
    let pt = newPieceTable("hello")
    pt.insertB(5, "!")
    check $pt == "hello!"
    check pt.getTableInfo().nodeCount == 2
    check verifyAll(pt)

  test "non-adjacent add buffer inserts don't coalesce with unrelated nodes":
    let pt = newPieceTable("abcd")
    pt.insertB(0, "X")
    pt.insertB(6, "Y")
    check $pt == "XabcdY"
    check pt.getTableInfo().nodeCount == 3 # X + abcd + Y
    check verifyAll(pt)

  test "delete allows recoalescing of split pieces":
    let pt = newPieceTable("abcdef")
    pt.insertB(3, "X") # splits: [abc][X][def]
    let beforeDelete = pt.getTableInfo().nodeCount
    pt.deleteB(3, 1) # delete X: [abc][def] -> coalesce to [abcdef]
    let afterDelete = pt.getTableInfo().nodeCount
    check $pt == "abcdef"
    check afterDelete < beforeDelete
    check afterDelete == 1
    check verifyAll(pt)

  test "consecutive typing at cursor coalesces":
    let pt = newPieceTable()
    for i in 0 ..< 10:
      pt.insertB(i, $chr(ord('a') + i))
    check $pt == "abcdefghij"
    check pt.getTableInfo().nodeCount == 1 # all coalesced into one
    check verifyAll(pt)

  test "coalescing preserves line feed count":
    let pt = newPieceTable("abc")
    pt.insertB(3, "\n")
    pt.insertB(4, "d")
    pt.insertB(5, "\n")
    pt.insertB(6, "e")
    # All consecutive add-buffer appends coalesce into one node
    check $pt == "abc\nd\ne"
    check pt.len == 3
    check pt.getTableInfo().nodeCount == 2 # original + coalesced add
    check pt[1] == "d"
    check pt[2] == "e"
    check verifyAll(pt)

  test "deletion at offset 0 coalesces boundary":
    # Two add-buffer pieces separated by an original piece at the start
    let pt = newPieceTable("X")
    pt.insertB(0, "a") # [a(biAdd)][X(biOrig)]
    pt.insertB(2, "b") # [a(biAdd)][X(biOrig)][b(biAdd)]
    pt.deleteB(1, 1) # delete X at pos 1: [a][b] -> coalesce
    check $pt == "ab"
    check pt.getTableInfo().nodeCount == 1
    check verifyAll(pt)

  test "reverse typing does not coalesce":
    let pt = newPieceTable("base")
    pt.insertB(0, "c")
    pt.insertB(0, "b")
    pt.insertB(0, "a")
    # Each prepend is non-adjacent in the add buffer
    check $pt == "abcbase"
    check pt.getTableInfo().nodeCount == 4 # a + b + c + base
    check verifyAll(pt)

  test "random operations with coalescing maintain correctness":
    var rng = initRand(123)
    let pt = newPieceTable("line0\nline1\nline2")
    var expected = "line0\nline1\nline2"
    for i in 0 ..< 80:
      let op = rng.rand(2)
      if op == 0 and expected.len < 200:
        let pos = rng.rand(expected.len)
        let text =
          if rng.rand(3) == 0:
            "\n"
          else:
            $chr(ord('a') + (i mod 26))
        pt.insertB(pos, text)
        expected.insert(text, pos)
      elif op == 1 and expected.len > 1:
        let pos = rng.rand(expected.len - 1)
        pt.deleteB(pos, 1)
        expected.delete(pos .. pos)
    check $pt == expected
    check verifyAll(pt)

suite "PieceTable - Compaction":
  test "flatten preserves text":
    let pt = newPieceTable("hello")
    pt.insertB(5, " world")
    pt.deleteB(0, 2)
    let textBefore = $pt
    pt.flatten()
    check $pt == textBefore
    check verifyAll(pt)

  test "flatten results in single node with empty add buffer":
    let pt = newPieceTable("hello")
    pt.insertB(5, " world")
    pt.flatten()
    check pt.buffers[biAdd].value == ""
    check pt.getTableInfo().nodeCount == 1

  test "flatten on empty table":
    let pt = newPieceTable()
    pt.flatten()
    check pt.len == 1
    check pt[0] == ""
    check pt.cachedByteLen == 0
    check verifyAll(pt)

  test "flatten with only add-buffer content":
    let pt = newPieceTable()
    pt.insertB(0, "hello\nworld")
    pt.flatten()
    check $pt == "hello\nworld"
    check pt.len == 2
    check pt.buffers[biAdd].value == ""
    check pt.buffers[biOriginal].value == "hello\nworld"
    check pt.getTableInfo().nodeCount == 1
    check verifyAll(pt)

  test "flatten multi-line preserves line count":
    let pt = newPieceTable("aa\nbb\ncc")
    pt.insertB(2, "X")
    pt.flatten()
    check pt.len == 3
    check pt[0] == "aaX"
    check pt[1] == "bb"
    check pt[2] == "cc"
    check verifyAll(pt)

  test "editing after flatten":
    let pt = newPieceTable("hello")
    pt.insertB(5, " world")
    pt.flatten()
    pt.insertB(11, "!")
    pt.insertLine(1, "second")
    check pt[0] == "hello world!"
    check pt[1] == "second"
    check verifyAll(pt)

  test "flatten is idempotent":
    let pt = newPieceTable("hello")
    pt.insertB(5, " world")
    pt.flatten()
    let text1 = $pt
    pt.flatten()
    check $pt == text1
    check verifyAll(pt)

  test "wasteRatio accuracy":
    let pt = newPieceTable("hello")
    pt.insertB(5, " world")
    pt.deleteB(0, 5)
    let ratio = pt.wasteRatio()
    # Total: 5 + 6 = 11, referenced: 6. Waste = 5/11 ≈ 0.4545
    check ratio > 0.4 and ratio < 0.5

  test "wasteRatio counts each chunk once across checkpoints":
    let pt = newPieceTable("hello")
    for _ in 0 ..< 3:
      discard pt.takeCheckpoint()
      pt.insertB(2, "ab")
    check pt.liveChunks.len == 4
    check pt.wasteRatio() == 0.0

  test "wasteRatio zero for no edits":
    let pt = newPieceTable("hello")
    check pt.wasteRatio() == 0.0

  test "wasteRatio zero for empty table":
    let pt = newPieceTable()
    check pt.wasteRatio() == 0.0

  test "wasteRatio zero after flatten":
    let pt = newPieceTable("hello")
    pt.insertB(5, " world")
    pt.deleteB(0, 5)
    pt.flatten()
    check pt.wasteRatio() == 0.0

  test "maybeCompact triggers above threshold":
    let pt = newPieceTable("hello")
    pt.insertB(5, " world")
    pt.deleteB(0, 5)
    pt.maybeCompact(0.3) # 0.45 > 0.3, triggers
    check pt.getTableInfo().nodeCount == 1
    check pt.buffers[biAdd].value == ""
    check verifyAll(pt)

  test "maybeCompact does not trigger below threshold":
    let pt = newPieceTable("hello")
    pt.insertB(5, " world")
    pt.deleteB(0, 5)
    let nodesBefore = pt.getTableInfo().nodeCount
    pt.maybeCompact(0.5) # 0.45 < 0.5, does not trigger
    check pt.getTableInfo().nodeCount == nodesBefore

  test "maybeCompact with default threshold":
    let pt = newPieceTable("hello")
    pt.insertB(5, " world")
    pt.deleteB(0, 5)
    # wasteRatio ≈ 0.45 < default 0.5, should not trigger
    let nodesBefore = pt.getTableInfo().nodeCount
    pt.maybeCompact()
    check pt.getTableInfo().nodeCount == nodesBefore

suite "PieceTable - Optimized Lines Iterator":
  test "lines matches getLine after complex edits":
    let pt = newPieceTable("alpha\nbeta\ngamma\ndelta")
    pt.insertLine(2, "inserted")
    pt.deleteLine(0)
    pt.insertB(0, "X")
    pt[1] = "modified"
    var fromIter: seq[string] = @[]
    for line in pt.lines:
      fromIter.add(line)
    check fromIter.len == pt.len
    for i in 0 ..< pt.len:
      check fromIter[i] == pt.getLine(i)

  test "lines on zero-line state yields nothing":
    let pt = newPieceTable("hello")
    pt.deleteLine(0) # cachedLineCount becomes 0
    var count = 0
    for line in pt.lines:
      inc count
    check count == 0

  test "lines with line spanning 3+ nodes":
    # Create a single line whose content is split across multiple nodes
    let pt = newPieceTable("abcdef")
    pt.insertB(2, "X") # [ab][X][cdef] - 3 nodes
    pt.insertB(5, "Y") # [ab][X][cd][Y][ef] - 5 nodes
    # All on one line, iterator must accumulate across nodes
    var fromIter: seq[string] = @[]
    for line in pt.lines:
      fromIter.add(line)
    check fromIter == @["abXcdYef"]
    check fromIter[0] == pt.getLine(0)

  test "lines after flatten":
    let pt = newPieceTable("hello\nworld\nfoo")
    pt.insertB(5, "!")
    pt.flatten()
    var fromIter: seq[string] = @[]
    for line in pt.lines:
      fromIter.add(line)
    check fromIter == @["hello!", "world", "foo"]

  test "lines with trailing newline added by edit":
    let pt = newPieceTable("abc\ndef")
    pt.insertB(pt.cachedByteLen, "\n")
    pt.insertB(pt.cachedByteLen, "ghi")
    # "abc\ndef\nghi" - 3 lines
    var fromIter: seq[string] = @[]
    for line in pt.lines:
      fromIter.add(line)
    check fromIter.len == pt.len
    for i in 0 ..< pt.len:
      check fromIter[i] == pt.getLine(i)

suite "PieceTable - Persistence / Snapshots":
  test "snapshot + edit + restore recovers text":
    let pt = newPieceTable("hello\nworld")
    let snap = pt.takeSnapshot()
    pt.insertB(5, "!!!")
    check $pt == "hello!!!\nworld"
    pt.restoreSnapshot(snap)
    check $pt == "hello\nworld"
    check pt.len == 2

  test "multiple snapshots with correct restore":
    let pt = newPieceTable("base")
    let snap0 = pt.takeSnapshot()
    pt.insertB(4, "A")
    let snap1 = pt.takeSnapshot()
    pt.insertB(5, "B")
    let snap2 = pt.takeSnapshot()
    check $pt == "baseAB"
    pt.restoreSnapshot(snap1)
    check $pt == "baseA"
    pt.restoreSnapshot(snap0)
    check $pt == "base"
    pt.restoreSnapshot(snap2)
    check $pt == "baseAB"

  test "editing after restore works":
    let pt = newPieceTable("abc")
    let snap = pt.takeSnapshot()
    pt.insertB(3, "DEF")
    pt.restoreSnapshot(snap)
    pt.insertB(1, "X")
    check $pt == "aXbc"
    check verifyAll(pt)

  test "snapshot + flatten + restore (buffer ref independence)":
    let pt = newPieceTable("hello")
    pt.insertB(5, " world")
    let snap = pt.takeSnapshot()
    pt.flatten()
    check $pt == "hello world"
    pt.restoreSnapshot(snap)
    check $pt == "hello world"
    check verifyAll(pt)

  test "snapshot + deleteLine + restore":
    let pt = newPieceTable("line0\nline1\nline2")
    let snap = pt.takeSnapshot()
    pt.deleteLine(1)
    check pt.len == 2
    check pt[0] == "line0"
    check pt[1] == "line2"
    pt.restoreSnapshot(snap)
    check pt.len == 3
    check pt[1] == "line1"
    check verifyAll(pt)

  test "stress: 50 snapshots, reverse restore":
    let pt = newPieceTable("start")
    var snaps: seq[PieceTableSnapshot] = @[]
    var texts: seq[string] = @[]
    for i in 0 ..< 50:
      snaps.add(pt.takeSnapshot())
      texts.add($pt)
      pt.insertB(pt.cachedByteLen, $chr(ord('a') + (i mod 26)))
    # Restore in reverse order
    for i in countdown(49, 0):
      pt.restoreSnapshot(snaps[i])
      check $pt == texts[i]
      check verifyAll(pt)

  test "snapshot preserves cachedLineCount and cachedByteLen":
    let pt = newPieceTable("a\nb\nc")
    let snap = pt.takeSnapshot()
    pt.deleteLine(0)
    check pt.len == 2
    pt.restoreSnapshot(snap)
    check pt.len == 3
    check ($pt).len == 5

suite "PieceTable - Persistent RB Properties":
  test "continuous inserts maintain RB properties":
    let pt = newPieceTable()
    for i in 0 ..< 30:
      pt.insertB(pt.cachedByteLen, "item" & $i & "\n")
      check verifyAll(pt)

  test "continuous deletes maintain RB properties":
    var text = ""
    for i in 0 ..< 20:
      text.add("line" & $i & "\n")
    let pt = newPieceTable(text)
    for i in countdown(pt.len - 1, 1):
      pt.deleteLine(i)
      check verifyAll(pt)

  test "snapshot + edit + both trees valid":
    let pt = newPieceTable("hello\nworld")
    let snap = pt.takeSnapshot()
    pt.insertB(5, "!!!")
    pt.deleteB(0, 2)
    check verifyAll(pt)
    # Restore and verify old tree still valid
    pt.restoreSnapshot(snap)
    check verifyAll(pt)

suite "PieceTable - Multi-Node Deletion":
  test "delete spanning multiple nodes":
    let pt = newPieceTable("abcdef")
    pt.insertB(2, "X") # [ab][X][cdef] — 3 nodes
    pt.insertB(5, "Y") # [ab][X][cd][Y][ef] — 5 nodes
    pt.deleteB(1, 6) # delete "bXcdYe" spanning 4+ nodes
    check $pt == "af"
    check verifyAll(pt)

  test "delete spanning all nodes":
    let pt = newPieceTable("abc")
    pt.insertB(1, "X") # [a][X][bc]
    pt.insertB(4, "Y") # [a][X][bc][Y]
    pt.deleteB(0, pt.cachedByteLen)
    check pt.cachedByteLen == 0
    check verifyAll(pt)

  test "delete spanning nodes with newlines":
    let pt = newPieceTable("aa\nbb")
    pt.insertB(3, "X\nY") # "aa\nX\nYbb" — 3 lines: aa / X / Ybb
    check pt.len == 3
    pt.deleteB(1, 6) # delete "a\nX\nYb" → "ab"
    check $pt == "ab"
    check pt.len == 1
    check verifyAll(pt)

  test "large multi-node delete":
    let pt = newPieceTable("base")
    # Create many nodes by inserting at different positions
    for i in 0 ..< 10:
      pt.insertB(i * 2, $chr(ord('A') + i))
    let before = $pt
    let info = pt.getTableInfo()
    check info.nodeCount > 5
    # Delete a large range spanning many nodes
    let mid = before.len div 4
    let delLen = before.len div 2
    let expected = before[0 ..< mid] & before[mid + delLen ..< before.len]
    pt.deleteB(mid, delLen)
    check $pt == expected
    check verifyAll(pt)

suite "PieceTable - Multi-Newline Insert":
  test "insert text with multiple newlines":
    let pt = newPieceTable("start")
    pt.insertB(5, "\nline2\nline3\nline4")
    check pt.len == 4
    check pt[0] == "start"
    check pt[1] == "line2"
    check pt[2] == "line3"
    check pt[3] == "line4"
    check verifyAll(pt)

  test "insert block of empty lines":
    let pt = newPieceTable("ab")
    pt.insertB(1, "\n\n\n")
    check pt.len == 4
    check pt[0] == "a"
    check pt[1] == ""
    check pt[2] == ""
    check pt[3] == "b"
    check verifyAll(pt)

  test "insert multi-newline at beginning":
    let pt = newPieceTable("hello")
    pt.insertB(0, "a\nb\nc\n")
    check pt.len == 4
    check pt[0] == "a"
    check pt[1] == "b"
    check pt[2] == "c"
    check pt[3] == "hello"
    check verifyAll(pt)

suite "PieceTable - Snapshot Edge Cases":
  test "snapshot of empty table":
    let pt = newPieceTable()
    let snap = pt.takeSnapshot()
    pt.insertB(0, "hello\nworld")
    check pt.len == 2
    pt.restoreSnapshot(snap)
    check pt.len == 1
    check pt.cachedByteLen == 0
    check pt[0] == ""
    check verifyAll(pt)

  test "snapshot → delete all content → restore":
    let pt = newPieceTable("hello\nworld\nfoo")
    let snap = pt.takeSnapshot()
    pt.deleteB(0, pt.cachedByteLen)
    check pt.cachedByteLen == 0
    pt.restoreSnapshot(snap)
    check $pt == "hello\nworld\nfoo"
    check pt.len == 3
    check verifyAll(pt)

  test "snapshot → clear → restore":
    let pt = newPieceTable("abc\ndef")
    let snap = pt.takeSnapshot()
    pt.clear()
    check pt.len == 1
    check pt.cachedByteLen == 0
    pt.restoreSnapshot(snap)
    check $pt == "abc\ndef"
    check pt.len == 2
    check verifyAll(pt)

  test "snapshot + bracket assign + restore":
    let pt = newPieceTable("aaa\nbbb\nccc")
    let snap = pt.takeSnapshot()
    pt[1] = "XXX"
    check pt[1] == "XXX"
    pt.restoreSnapshot(snap)
    check pt[1] == "bbb"
    check verifyAll(pt)

  test "mixed snapshot chain with insert/delete/replace":
    let pt = newPieceTable("base\ntext")
    let s0 = pt.takeSnapshot()
    pt.insertLine(1, "new")
    let s1 = pt.takeSnapshot()
    pt.deleteLine(0)
    pt[0] = "modified"
    let s2 = pt.takeSnapshot()
    # Restore oldest, edit, then restore newer snapshots
    pt.restoreSnapshot(s0)
    check $pt == "base\ntext"
    pt.insertB(0, "X")
    check verifyAll(pt)
    pt.restoreSnapshot(s2)
    check pt[0] == "modified"
    check verifyAll(pt)
    pt.restoreSnapshot(s1)
    check pt[0] == "base"
    check pt[1] == "new"
    check pt[2] == "text"
    check verifyAll(pt)

  test "snapshot after clear then edit":
    let pt = newPieceTable("hello")
    pt.clear()
    let snap = pt.takeSnapshot()
    pt.insertB(0, "world")
    check $pt == "world"
    pt.restoreSnapshot(snap)
    check pt.cachedByteLen == 0
    check pt.len == 1
    check verifyAll(pt)

  test "double restore to same snapshot":
    let pt = newPieceTable("abc")
    let snap = pt.takeSnapshot()
    pt.insertB(3, "DEF")
    pt.restoreSnapshot(snap)
    check $pt == "abc"
    pt.insertB(0, "X")
    pt.restoreSnapshot(snap)
    check $pt == "abc"
    check verifyAll(pt)

  test "snapshot + deleteLine all + restore":
    let pt = newPieceTable("a\nb\nc")
    let snap = pt.takeSnapshot()
    pt.deleteLine(2)
    pt.deleteLine(1)
    pt.deleteLine(0)
    check pt.len == 0
    pt.restoreSnapshot(snap)
    check pt.len == 3
    check pt[0] == "a"
    check pt[1] == "b"
    check pt[2] == "c"
    check verifyAll(pt)

suite "PieceTable - Path-Copying Isolation":
  test "snapshot root is not mutated by edits":
    let pt = newPieceTable("abcdefghij")
    let snap = pt.takeSnapshot()
    let origRoot = snap.root
    let origText = $pt
    # Many edits that trigger path-copying on different paths
    pt.insertB(5, "XXXXX")
    pt.deleteB(0, 3)
    pt.insertB(pt.cachedByteLen, "YYYYY")
    pt.deleteB(2, 4)
    # Restore and verify original root pointer is unchanged
    pt.restoreSnapshot(snap)
    check pt.root == origRoot
    check $pt == origText
    check verifyAll(pt)

  test "independent edits after snapshot don't interfere":
    let pt = newPieceTable("hello\nworld")
    let snap = pt.takeSnapshot()
    # Perform many operations creating new paths
    for i in 0 ..< 20:
      pt.insertB(pt.cachedByteLen, $chr(ord('a') + (i mod 26)))
    for i in countdown(9, 0):
      pt.deleteB(i, 1)
    check verifyAll(pt)
    # Restore and verify snapshot is intact
    pt.restoreSnapshot(snap)
    check $pt == "hello\nworld"
    check verifyAll(pt)

suite "PieceTable - Successor Coalesce":
  test "coalesce with successor in mid-tree":
    # Create: [ab(add)] [M(orig)] [cd(add)]
    # Delete M → [ab(add)] [cd(add)]
    # If ab.endPos == cd.start (adjacent in add buffer), they coalesce
    let pt = newPieceTable("M")
    pt.insertB(0, "ab") # add buffer: "ab"
    pt.insertB(3, "cd") # add buffer: "abcd"
    # Now: [ab(add,0..2)] [M(orig)] [cd(add,2..4)]
    check pt.getTableInfo().nodeCount == 3
    pt.deleteB(2, 1) # delete M
    check $pt == "abcd"
    # ab and cd are adjacent in add buffer → should coalesce
    check pt.getTableInfo().nodeCount == 1
    check verifyAll(pt)

  test "coalesce with successor when predecessor not eligible":
    let pt = newPieceTable("XY")
    pt.insertB(1, "ab") # add buffer: "ab"
    pt.insertB(4, "cd") # add buffer: "abcd"
    # [X(orig)] [ab(add,0..2)] [Y(orig)] [cd(add,2..4)]
    pt.deleteB(3, 1) # delete Y
    # [X(orig)] [ab(add)] [cd(add)] → ab+cd coalesce
    check $pt == "Xabcd"
    check verifyAll(pt)

suite "PieceTable - Rows a snapshot changes":
  proc rowsOf(pt: PieceTable): seq[string] =
    for i in 0 ..< pt.len:
      result.add pt.getLine(i)

  test "one line edited is one row":
    let pt = newPieceTable("a\nb\nc\nd")
    let snap = pt.takeSnapshot()
    check pt.changedRows(snap) == 0 .. -1
    pt.replaceLine(1, "xy")
    check pt.changedRows(snap) == 1 .. 1
    pt.replaceLine(2, "z")
    check pt.changedRows(snap) == 1 .. 2

  test "the rows below other lines are not changed, only moved":
    let pt = newPieceTable("a\nb\nc\nd")
    let snap = pt.takeSnapshot()
    pt.insertLine(2, "new")
    check pt.changedRows(snap).a == 2
    check pt.changedRows(snap).b in 2 .. 3
    let longer = pt.takeSnapshot()
    pt.restoreSnapshot(snap)
    check pt.changedRows(longer).b in 1 .. 2

  test "a rebuilt table changes every row":
    let pt = newPieceTable("a\nb")
    let snap = pt.takeSnapshot()
    pt.flatten()
    check pt.changedRows(snap) == 0 .. high(int)

  test "from and to an empty text":
    let pt = newPieceTable("")
    let empty = pt.takeSnapshot()
    pt.insertB(0, "a\nb")
    let full = pt.takeSnapshot()
    check pt.changedRows(empty) == 0 .. 1
    pt.restoreSnapshot(empty)
    check pt.changedRows(full) == 0 .. 0

  test "from and to no lines":
    for text in ["a", ""]:
      let pt = newPieceTable(text)
      let one = pt.takeSnapshot()
      pt.deleteLine(0)
      check pt.len == 0
      let none = pt.takeSnapshot()
      check pt.changedRows(none) == 0 .. -1
      check pt.changedRows(one) == 0 .. 0
      pt.restoreSnapshot(one)
      check pt.changedRows(none) == 0 .. 0

  test "every row outside keeps its text, between any two texts":
    var missed = 0
    for seed in 1 .. 300:
      var rng = initRand(seed)
      let pt = newPieceTable("l0\nl1\nl2\nl3\nl4\nl5\nl6\nl7")
      var snaps = @[(pt.takeSnapshot(), pt.rowsOf)]
      for i in 0 ..< 40:
        case rng.rand(5)
        of 0, 1:
          pt.insertB(
            rng.rand(pt.cachedByteLen), ["x", "\n", "ab\ncd", "y"][rng.rand(3)]
          )
        of 2, 3:
          if pt.cachedByteLen > 4:
            pt.deleteB(rng.rand(pt.cachedByteLen - 4), 1 + rng.rand(2))
        else:
          pt.restoreSnapshot(snaps[rng.rand(snaps.high)][0])
        snaps.add (pt.takeSnapshot(), pt.rowsOf)
        let
          (snap, want) = snaps[rng.rand(snaps.high)]
          rows = pt.changedRows(snap)
          have = pt.rowsOf
        for row in 0 ..< have.len:
          if row in rows:
            continue
          let wanted =
            if row < rows.a:
              row
            else:
              row + want.len - have.len
          if wanted notin 0 ..< want.len or have[row] != want[wanted]:
            inc missed
    check missed == 0

suite "PieceTable - Tree Height Bounds":
  test "height stays logarithmic after many inserts":
    let pt = newPieceTable()
    for i in 0 ..< 500:
      pt.insertB(pt.cachedByteLen, "item" & $i & "\n")
    let info = pt.getTableInfo()
    # RB tree: height ≤ 2·log₂(n+1); for coalesced tree, fewer nodes
    # but height should still be bounded
    check info.height <= 40
    check verifyAll(pt)

  test "height stays logarithmic after inserts at random positions":
    var rng = initRand(999)
    let pt = newPieceTable("seed")
    for i in 0 ..< 200:
      let pos = rng.rand(pt.cachedByteLen)
      pt.insertB(pos, $chr(ord('a') + (i mod 26)))
    let info = pt.getTableInfo()
    # Random inserts create more nodes (less coalescing)
    check info.height <= 40
    check verifyAll(pt)

  test "height stays bounded after mixed insert/delete":
    var rng = initRand(7777)
    let pt = newPieceTable("initial content here")
    for i in 0 ..< 300:
      if pt.cachedByteLen < 5 or rng.rand(2) != 0:
        let pos = rng.rand(pt.cachedByteLen)
        pt.insertB(pos, $chr(ord('A') + (i mod 26)))
      else:
        let pos = rng.rand(pt.cachedByteLen - 1)
        pt.deleteB(pos, 1)
    let info = pt.getTableInfo()
    check info.height <= 40
    check verifyAll(pt)

suite "PieceTable - Checkpoints":
  test "taking a checkpoint keeps the add chunk for the first write":
    let pt = newPieceTable("base")
    let add = pt.buffers[biAdd]
    let checkpoint = pt.takeCheckpoint()
    check pt.buffers[biAdd] == add
    pt.insertTextAt(pt.cachedByteLen, "x")
    check pt.buffers[biAdd] != add
    check add.value == ""
    pt.restoreSnapshot(checkpoint)
    check $pt == "base"
    check verifyAll(pt)

  test "restoring a checkpoint drops what was written after it":
    let pt = newPieceTable("a\nb\nc")
    pt.insertLine(1, "kept")
    let
      snap = pt.takeCheckpoint()
      text = $pt
      used = pt.estimateMemoryUsage
    pt.replaceLineRun(0, ["x", "y", "z"])
    pt.insertLine(2, "w")
    check pt.estimateMemoryUsage > used
    pt.restoreSnapshot(snap)
    check $pt == text
    check pt.estimateMemoryUsage <= used
    check verifyAll(pt)

  test "restoring a checkpoint releases text written into a non-empty add buffer":
    let pt = newPieceTable("base")
    pt.insertTextAt(pt.cachedByteLen, "x\n".repeat(100))
    let
      before = $pt
      snap = pt.takeCheckpoint()
      used = pt.estimateMemoryUsage
    pt.insertTextAt(pt.cachedByteLen, "!")
    check pt.estimateMemoryUsage > used
    pt.restoreSnapshot(snap)
    check $pt == before
    check pt.estimateMemoryUsage <= used
    check verifyAll(pt)

  test "a checkpoint can be taken back and written again":
    let pt = newPieceTable("a\nb")
    let
      checkpoint = pt.takeCheckpoint()
      used = pt.estimateMemoryUsage
    for _ in 0 ..< 3:
      pt.insertTextAt(pt.cachedByteLen, "x".repeat(1000))
      check pt.estimateMemoryUsage > used
      pt.restoreSnapshot(checkpoint)
      check $pt == "a\nb"
      check pt.estimateMemoryUsage <= used
    check verifyAll(pt)

  test "estimateMemoryUsage counts chunks a snapshot keeps alive":
    let pt = newPieceTable("base")
    pt.insertTextAt(pt.cachedByteLen, "x".repeat(10000))
    let before = pt.estimateMemoryUsage
    var snap = pt.takeSnapshot()
    pt.flatten()
    let withSnap = pt.estimateMemoryUsage
    check withSnap > before
    check pt.memoryUsage.snapshotText >= 10000
    snap = pt.takeSnapshot()
    check pt.estimateMemoryUsage < withSnap
    check pt.memoryUsage.snapshotText == 0

  test "a checkpoint restore keeps chunks a later snapshot still reaches":
    let pt = newPieceTable("a\nb")
    let
      checkpoint = pt.takeCheckpoint()
      used = pt.estimateMemoryUsage
    pt.insertTextAt(pt.cachedByteLen, "x".repeat(10000))
    var later = pt.takeSnapshot()
    check pt.estimateMemoryUsage > used
    pt.restoreSnapshot(checkpoint)
    check $pt == "a\nb"
    check pt.estimateMemoryUsage > used
    later = pt.takeSnapshot()
    check pt.estimateMemoryUsage <= used
    check verifyAll(pt)

  test "snapshots before and after a checkpoint stay valid":
    let pt = newPieceTable("a\nb")
    let first = pt.takeSnapshot()
    pt[0] = "one"
    let second = pt.takeSnapshot()
    let checkpoint = pt.takeCheckpoint()
    pt[1] = "dropped"
    let later = pt.takeSnapshot()
    check $pt == "one\ndropped"
    pt.restoreSnapshot(checkpoint)
    check $pt == "one\nb"
    check verifyAll(pt)
    pt.insertLine(2, "two\nthree")
    check $pt == "one\nb\ntwo\nthree"
    check verifyAll(pt)
    pt.restoreSnapshot(first)
    check $pt == "a\nb"
    pt.restoreSnapshot(second)
    check $pt == "one\nb"
    pt.restoreSnapshot(later)
    check $pt == "one\ndropped"
