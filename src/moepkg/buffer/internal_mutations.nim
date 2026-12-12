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

## Internal mutation helpers: backend-dispatch primitives and multi-line
## text mutation helpers used by edit.nim / undo.nim. These do NOT record
## undo entries — they are the lowest layer above the backend backends.

import std/strutils

import ../[primitives, unicode_utils]
import ../buffer_backends/[gap_buffer, sqrt_decomp, rope, piece_table]
import core

var backendFailIn {.threadvar.}: int

proc failBackendEditAt*(n: int) =
  ## Testing aid: make the `n`th backend edit from now raise IndexDefect, as a
  ## real backend failure does. 0 turns it off.
  backendFailIn = n

template backendEdit(b: TextBuffer, body: untyped) =
  ## Run a backend edit whose arguments were checked. If it raises anyway, the
  ## backend is at fault and the text may hold part of the edit, so flag the
  ## history as no longer matching before passing the failure on.
  try:
    if backendFailIn > 0:
      dec backendFailIn
      if backendFailIn == 0:
        raise newException(IndexDefect, "Injected backend failure")
    body
  # Named re-raises: Nim <= 2.2.6 infers a bare `raise` here as `Exception`.
  except CatchableError as e:
    b.markHistoryDrift()
    raise e
  except Defect as e:
    b.markHistoryDrift()
    raise e

proc requireLine(b: TextBuffer, line: int, appending = false) =
  ## Raise IndexDefect unless `line` names a line, or the slot after the last
  ## when `appending`. Run before writing: a rejected edit changes nothing.
  if line < 0 or line > b.len or (line == b.len and not appending):
    raise newException(IndexDefect, "Line out of bounds: " & $line)

# Writes to the storage alone, within the `writeStorage` of a primitive below.
proc storeInsertLine(
    b: TextBuffer, storage: var BufferStorage, lineNumber: int, content: string
) =
  b.backendEdit:
    case storage.kind
    of GapBuffer:
      storage.gapBuffer.insertLine(lineNumber, content)
    of SqrtDecomp:
      storage.sqrtDecomp.insertLine(lineNumber, content)
    of Rope:
      storage.rope.insertLine(lineNumber, content)
    of PieceTable:
      storage.pieceTable.insertLine(lineNumber, content)

proc storeDeleteLine(b: TextBuffer, storage: var BufferStorage, lineNumber: int) =
  b.backendEdit:
    case storage.kind
    of GapBuffer:
      storage.gapBuffer.deleteLine(lineNumber)
    of SqrtDecomp:
      storage.sqrtDecomp.deleteLine(lineNumber)
    of Rope:
      storage.rope.deleteLine(lineNumber)
    of PieceTable:
      storage.pieceTable.deleteLine(lineNumber)

proc storeReplaceLine(
    b: TextBuffer, storage: var BufferStorage, lineNumber: int, content: string
) =
  b.backendEdit:
    case storage.kind
    of GapBuffer:
      storage.gapBuffer.replaceLine(lineNumber, content)
    of SqrtDecomp:
      storage.sqrtDecomp.replaceLine(lineNumber, content)
    of Rope:
      storage.rope.replaceLine(lineNumber, content)
    of PieceTable:
      storage.pieceTable.replaceLine(lineNumber, content)

# Backend dispatch helpers for internal use (no undo recording). Each checks
# its arguments as the backends do, so only a backend fault raises past them,
# then writes within one `writeStorage`, which advances `contentVersion` before
# the first write, so a write that raises part way still moves the version.
proc backendInsertIntoLine*(b: TextBuffer, line, col: int, text: string) =
  b.requireLine(line)
  let lineLen = b.lineByteLen(line)
  if col < 0 or col > lineLen:
    raise newException(
      IndexDefect, "Insert column out of bounds: " & $col & " of " & $lineLen
    )
  b.writeStorage(storage):
    b.backendEdit:
      case storage.kind
      of GapBuffer:
        storage.gapBuffer.insertIntoLine(line, col, text)
      of SqrtDecomp:
        storage.sqrtDecomp.insertIntoLine(line, col, text)
      of Rope:
        storage.rope.insertIntoLine(line, col, text)
      of PieceTable:
        storage.pieceTable.insertIntoLine(line, col, text)

proc backendDeleteLine*(b: TextBuffer, lineNumber: int) =
  b.requireLine(lineNumber)
  b.writeStorage(storage):
    b.storeDeleteLine(storage, lineNumber)

proc backendInsertLine*(b: TextBuffer, lineNumber: int, content: string) =
  b.requireLine(lineNumber, appending = true)
  b.writeStorage(storage):
    b.storeInsertLine(storage, lineNumber, content)

proc backendReplaceLine*(b: TextBuffer, lineNumber: int, content: string) =
  b.requireLine(lineNumber)
  b.writeStorage(storage):
    b.storeReplaceLine(storage, lineNumber, content)

proc backendReplaceLines*(
    b: TextBuffer, start, deleteCount: int, lines: openArray[string]
) =
  ## Swap the `deleteCount` lines at `start` for `lines`. Rows both sides have
  ## are overwritten in place, so the buffer never briefly holds both spans.
  if start < 0 or deleteCount < 0 or start + deleteCount > b.len:
    raise newException(
      IndexDefect,
      "Replaced lines out of bounds: " & $start & " +" & $deleteCount & " of " & $b.len,
    )
  let overlap = min(deleteCount, lines.len)
  b.writeStorage(storage):
    # The tree backends take the run in one edit; line by line, each line would
    # become a piece or leaf of its own.
    case storage.kind
    of PieceTable:
      b.backendEdit:
        storage.pieceTable.replaceLineRun(start, lines.toOpenArray(0, overlap - 1))
    of Rope:
      b.backendEdit:
        storage.rope.replaceLineRun(start, lines.toOpenArray(0, overlap - 1))
    of GapBuffer, SqrtDecomp:
      for j in 0 ..< overlap:
        b.storeReplaceLine(storage, start + j, lines[j])
    for j in overlap ..< lines.len:
      b.storeInsertLine(storage, start + j, lines[j])
    for _ in overlap ..< deleteCount:
      b.storeDeleteLine(storage, start + overlap)

proc deletableBytesFrom(b: TextBuffer, line, col, lineLen, atLeast: int): int =
  ## Bytes from (line, col) to the buffer end, newlines included. Stops once
  ## `atLeast` is reached to avoid walking a large buffer.
  result = lineLen - col
  var i = line + 1
  while result < atLeast and i < b.len:
    result += 1 + b.lineByteLen(i)
    inc i

proc backendDeleteAtLineCol*(b: TextBuffer, line, col, count: int) =
  ## Delete `count` bytes from (line, col), crossing line ends. `col` and
  ## `count` are byte offsets, not columns. Raises IndexDefect for a range the
  ## buffer does not hold, because the backends disagree about one.
  if count <= 0:
    raise newException(IndexDefect, "Delete count must be > 0: " & $count)
  if line < 0 or line >= b.len:
    raise newException(IndexDefect, "Delete line out of bounds: " & $line)

  let lineLen = b.lineByteLen(line)
  if col < 0 or col > lineLen:
    raise newException(
      IndexDefect, "Delete column out of bounds: " & $col & " of " & $lineLen
    )
  # A deletion inside the line cannot reach past the buffer end.
  if count > lineLen - col and count > b.deletableBytesFrom(line, col, lineLen, count):
    raise newException(
      IndexDefect, "Delete count reaches past the end of the buffer: " & $count
    )

  b.writeStorage(storage):
    b.backendEdit:
      case storage.kind
      of GapBuffer:
        storage.gapBuffer.deleteAtLineCol(line, col, count)
      of SqrtDecomp:
        storage.sqrtDecomp.deleteAtLineCol(line, col, count)
      of Rope:
        storage.rope.deleteAtLineCol(line, col, count)
      of PieceTable:
        storage.pieceTable.deleteAtLineCol(line, col, count)

proc insertTextWithNewlines*(
    b: TextBuffer,
    pos: BufferPosition,
    text: string,
    cursorByte: int = -1,
    atByte: int = -1,
): InsertOutcome {.discardable.} =
  ## Insert text that may contain newlines, properly splitting into multiple
  ## lines. Reports where the insertion ends, where a cursor following it
  ## belongs and how many columns the line gained -- all measured on the line
  ## as it now stands, because a lead byte completed over a seam cannot be
  ## re-derived from `text` alone. The line is already in hand here, so no
  ## caller has to fetch it again.
  ##
  ## `cursorByte` is a byte offset into `text` for callers that wrote more than
  ## the cursor should move past (auto-closed pairs, completion tabstops); it
  ## defaults to the end of the text. This is also used internally for
  ## undo/redo operations.
  ##
  ## `atByte` overrides where in the line the text is written, for undo putting
  ## bytes back into a hole it recorded: after the edit that made the hole,
  ## `pos.column` may no longer walk to it.
  if '\n' notin text:
    # Simple case: no newlines, just insert into current line
    let line = b.getLine(pos.line)
    let bytePos =
      if atByte >= 0:
        atByte
      else:
        charToBytePos(line, pos.column)
    b.backendInsertIntoLine(pos.line, bytePos, text)

    let cursorOffset = if cursorByte < 0: text.len else: cursorByte
    # A seam absorbs only where a lead byte still waiting for its continuation
    # bytes meets continuation bytes (the line's tail meeting the text, or the
    # text's tail meeting the rest of the line).
    let absorbs =
      absorbsAtSeam(line, bytePos, text) or
      (text.mayAbsorbAtSeam and bytePos < line.len and line[bytePos].isContinuationByte)
    if not absorbs:
      let gained = text.charLen
      return InsertOutcome(
        insertEnd: BufferPosition(line: pos.line, column: pos.column + gained),
        cursor: BufferPosition(
          line: pos.line, column: pos.column + text.byteToCharPos(cursorOffset)
        ),
        colDelta: gained,
        byteOffset: bytePos,
      )

    # Read the line back rather than rebuilding it here: the backend owns what
    # it stored, and a second copy of its insert semantics could drift from it.
    let merged = b.getLine(pos.line)
    return InsertOutcome(
      insertEnd:
        BufferPosition(line: pos.line, column: merged.byteToCharPos(bytePos + text.len)),
      cursor: BufferPosition(
        line: pos.line, column: merged.byteToCharPos(bytePos + cursorOffset)
      ),
      colDelta: merged.charLen - line.charLen,
      byteOffset: bytePos,
    )
  else:
    # Complex case: text contains newlines, need to split current line and insert multiple lines
    let
      currentLine = b.getLine(pos.line)
      currentLineLen = currentLine.charLen

    # Split current line at insertion position
    let splitByte =
      if atByte >= 0:
        atByte
      elif pos.column < currentLineLen:
        charToBytePos(currentLine, pos.column)
      else:
        currentLine.len
    let
      prefix = currentLine[0 ..< splitByte]
      suffix = currentLine[splitByte .. ^1]

    # Split text to insert by newlines
    let insertedLines = text.split('\n')

    # Build new lines
    var newLines: seq[string] = @[]

    if insertedLines.len == 1:
      # Should not happen (we checked for \n above), but handle it
      newLines.add(prefix & insertedLines[0] & suffix)
    else:
      # First line: prefix + first inserted line
      newLines.add(prefix & insertedLines[0])

      # Middle lines: just the inserted lines
      for i in 1 ..< insertedLines.len - 1:
        newLines.add(insertedLines[i])

      # Last line: last inserted line + suffix
      newLines.add(insertedLines[^1] & suffix)

    # Replace current line with new lines
    b.backendDeleteLine(pos.line)
    for i, newLine in newLines:
      b.backendInsertLine(pos.line + i, newLine)

    # A byte offset into the written text, as a position on the line that byte
    # ended up on. Each line is measured whole, so a seam counts once, not
    # twice; the first line carries the prefix before the written bytes.
    proc positionAtWrittenByte(target: int): BufferPosition =
      var lineStart = 0
      for i, part in insertedLines:
        if target <= lineStart + part.len or i == insertedLines.high:
          let onLine = target - lineStart
          let leading = if i == 0: prefix.len else: 0
          return BufferPosition(
            line: pos.line + i, column: newLines[i].byteToCharPos(leading + onLine)
          )
        # +1 for the newline that separated this part from the next.
        lineStart += part.len + 1

    let endPos = positionAtWrittenByte(text.len)
    # colDelta describes a single-line edit; a multi-line insert is reported to
    # subscribers as whole rows moving.
    result = InsertOutcome(
      insertEnd: endPos,
      cursor:
        if cursorByte < 0 or cursorByte >= text.len:
          endPos
        else:
          positionAtWrittenByte(cursorByte),
      colDelta: 0,
      byteOffset: prefix.len,
    )

  # Line arrays and modified mark follow in pushUndoChange.
