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

## Random edits through the public buffer API, for tests that need a varied
## undo history: transactions, joined entries, undo and redo.

import std/[random, options]

import pkg/results

import ../src/moepkg/[buffer, unicode_utils]

proc lines*(b: TextBuffer): seq[string] =
  for i in 0 ..< b.len:
    result.add b.getLine(i)

proc randomLine*(rng: var Rand): string =
  # Few distinct lines, so kept ends and repeats are common.
  const Words = ["", "a", "b", "ab", "x y", "é", "日本"]
  Words[rng.rand(Words.high)]

proc randomContent*(rng: var Rand): string =
  for i in 0 ..< 1 + rng.rand(8):
    if i > 0:
      result.add '\n'
    result.add randomLine(rng)

proc randomText(rng: var Rand): string =
  let n = 1 + rng.rand(4)
  for _ in 0 ..< n:
    case rng.rand(5)
    of 0, 1:
      result.add '\n'
    of 2:
      result.add "é"
    else:
      result.add char(ord('a') + rng.rand(2))

proc randomPos(b: TextBuffer, rng: var Rand, allowEnd: bool): BufferPosition =
  let line = rng.rand(b.len - 1)
  let n = b.getLine(line).charLen
  let maxCol =
    if allowEnd:
      n
    else:
      max(0, n - 1)
  BufferPosition(line: line, column: rng.rand(maxCol))

proc randomRange(b: TextBuffer, rng: var Rand): (BufferPosition, BufferPosition) =
  let s = randomPos(b, rng, true)
  let eLine = s.line + rng.rand(min(3, b.len - 1 - s.line))
  let eMax = b.getLine(eLine).charLen
  let eCol =
    if eLine == s.line:
      s.column + rng.rand(max(0, eMax - s.column))
    else:
      rng.rand(eMax)
  (s, BufferPosition(line: eLine, column: eCol))

proc randomSpans(b: TextBuffer, rng: var Rand): seq[LineEdit] =
  var row = 0
  while row <= b.len and rng.rand(2) != 0:
    let start = row + rng.rand(min(3, b.len - row))
    let delete = rng.rand(min(2, b.len - start))
    var ins: seq[string]
    for _ in 0 ..< rng.rand(3):
      ins.add randomLine(rng)
    result.add LineEdit(start: start, delete: delete, insert: ins)
    row = start + delete
    if row >= b.len:
      break

proc randomEdit*(b: TextBuffer, rng: var Rand) =
  ## One edit through the public API; a refused one records nothing.
  case rng.rand(12)
  of 0, 1:
    let ol = OpenLine(rng.rand(2))
    discard b.insertText(randomPos(b, rng, true), randomText(rng), openLine = ol)
  of 2:
    discard b.deleteChar(randomPos(b, rng, false))
  of 3, 4:
    let (s, e) = randomRange(b, rng)
    discard b.deleteRange(s, e)
  of 5:
    discard b.insert(rng.rand(b.len), randomLine(rng))
  of 6:
    if b.len > 1:
      discard b.deleteLine(rng.rand(b.len - 1))
  of 7:
    discard b.replaceLine(rng.rand(b.len - 1), randomLine(rng))
  of 8:
    let start = rng.rand(b.len)
    let delete = rng.rand(min(3, b.len - start))
    var ins: seq[string]
    for _ in 0 ..< rng.rand(3):
      ins.add randomLine(rng)
    discard b.replaceLines(start, delete, ins, rows = ReplacedRows(rng.rand(2)))
  of 9:
    discard b.replaceLineSpans(randomSpans(b, rng), rows = ReplacedRows(rng.rand(2)))
  of 10:
    discard b.joinLines(rng.rand(b.len - 1), 2 + rng.rand(2))
  of 11:
    let first = rng.rand(b.len - 1)
    if rng.rand(20) == 0:
      discard b.deleteAllLines()
    else:
      discard b.deleteLines(first, first + rng.rand(2))
  else:
    let (s, e) = randomRange(b, rng)
    var last = e
    last.column += 1
    # Transactions do not nest; in one, it sits among the others' changes.
    if b.inTransaction:
      discard b.replaceSpan(s, last, randomText(rng))
    else:
      discard b.withTransaction("replace span"):
        discard b.replaceSpan(s, last, randomText(rng))

proc randomStep*(b: TextBuffer, rng: var Rand, undoRedo = true) =
  ## An edit, a transaction of a few, edits joined into one entry, or (when
  ## `undoRedo`) an undo or a redo. A mark may be set first, for the edits to
  ## move or delete.
  if rng.rand(3) == 0:
    b.namedMarks[char(ord('a') + rng.rand(2))] = some(randomPos(b, rng, false))
  case rng.rand(if undoRedo: 9 else: 6)
  of 0, 1, 2, 3:
    b.randomEdit(rng)
  of 4, 5:
    if b.beginTransaction("fuzz").isOk:
      if rng.rand(1) == 0:
        b.beginTyping()
      for _ in 0 ..< 1 + rng.rand(5):
        b.randomEdit(rng)
      discard b.commitTransaction()
  of 6:
    let point = b.undoJoinPoint()
    for _ in 0 ..< 1 + rng.rand(3):
      b.randomEdit(rng)
    b.joinUndoSince(point)
  of 7, 8:
    discard b.undo(1 + rng.rand(1))
  else:
    discard b.redo(1 + rng.rand(1))

proc randomHistory*(
    backend: BufferBackend, seed, steps: int, undoRedo = true
): TextBuffer =
  ## A detached buffer after `steps` random steps.
  var rng = initRand(seed)
  result = newTextBuffer(randomContent(rng), backend = backend, detached = true)
  for _ in 0 ..< steps:
    result.randomStep(rng, undoRedo)
