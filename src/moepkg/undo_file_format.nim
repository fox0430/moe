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

## The undofile's bytes: a header naming the text it belongs to, the history,
## and a checksum over both. Reading never raises: anything off is an err.

import std/[options, strutils]

import pkg/results

import primitives, sha256
import buffer/[core, span_edit, undo_file]

const
  UndoFileMagic* = "MoeUndo\0"
  UndoFileVersion* = 1'u32

type
  UndoFileHeader* = object
    textDigest*: Sha256Digest ## Of the text's lines, as `textDigest` hashes them
    lineCount*: int
    byteCount*: int ## The lines' bytes, a newline counted after each
    path*: string ## The file the history is of

  UndoFileReadError* = enum
    ufeCorrupt ## Cut short, a checksum off, or a value out of range
    ufeVersion ## Written in a form this moe does not read

  UndoFileFailure* = object
    kind*: UndoFileReadError
    msg*: string

proc textDigest*(b: TextBuffer): UndoFileHeader =
  ## What the header says of `b`'s text: each line hashed after its length,
  ## so neither a NUL in a line nor where lines break can make two texts
  ## hash alike.
  var h = initSha256()
  for line in b.lines:
    var len: array[8, byte]
    let n = uint64(line.len)
    for i in 0 ..< 8:
      len[i] = byte((n shr (8 * i)) and 0xff)
    h.update(len)
    h.update(line)
    result.byteCount += line.len + 1
    inc result.lineCount
  result.textDigest = h.finish()

proc textSize*(b: TextBuffer): tuple[lines, bytes: int] =
  ## The lines and bytes `textDigest` counts, without hashing.
  (lines: b.len, bytes: b.textBytes)

func sameSize*(h: UndoFileHeader, size: tuple[lines, bytes: int]): bool =
  h.lineCount == size.lines and h.byteCount == size.bytes

func sameText*(a, b: UndoFileHeader): bool =
  a.lineCount == b.lineCount and a.byteCount == b.byteCount and
    a.textDigest == b.textDigest

# Writing

proc putU8(s: var string, v: uint8) =
  s.add char(v)

proc putU32(s: var string, v: uint32) =
  for i in 0 ..< 4:
    s.add char((v shr (8 * i)) and 0xff)

proc putU64(s: var string, v: uint64) =
  for i in 0 ..< 8:
    s.add char((v shr (8 * i)) and 0xff)

proc putInt(s: var string, v: int) =
  s.putU64(cast[uint64](int64(v)))

proc putStr(s: var string, v: string) =
  s.putU64(uint64(v.len))
  s.add v

proc putPos(s: var string, pos: BufferPosition) =
  s.putInt(pos.line)
  s.putInt(pos.column)

func visualCode(kind: VisualSelectionKind): uint8 =
  # Fixed here, not the enum's order, so a reordered enum reads old files.
  case kind
  of vskChar: 1
  of vskBlock: 2
  of vskLine: 3

proc putLines(s: var string, lines: openArray[string]) =
  s.putU32(uint32(lines.len))
  for line in lines:
    s.putStr(line)

proc putEntry(s: var string, entry: UndoFileEntry) =
  s.putU64(cast[uint64](entry.time))
  s.putPos(entry.cursor)
  s.putU32(uint32(entry.hunks.len))
  for hunk in entry.hunks:
    s.putInt(hunk.start)
    s.putLines(hunk.oldText)
    s.putLines(hunk.newText)
  s.putU32(uint32(entry.namedMarks.len))
  for (name, pos) in entry.namedMarks:
    s.putU8(uint8(ord(name)))
    s.putPos(pos)
  if entry.visual.isSome:
    let v = entry.visual.get
    s.putU8(1)
    s.putPos(v.start)
    s.putPos(v.cursor)
    s.putU8(v.kind.visualCode)
    s.putInt(v.wanted.cell)
    s.putInt(v.wanted.screenCell)
  else:
    s.putU8(0)
  s.putU32(uint32(entry.savedRows.len))
  for span in entry.savedRows:
    s.putInt(span.start)
    s.putInt(span.before)
    s.putInt(span.after)
  s.putU32(uint32(entry.notedRows.len))
  for row in entry.notedRows:
    s.putInt(row)

proc headerBytes*(header: UndoFileHeader): int =
  ## What an undofile takes besides its entries.
  UndoFileMagic.len + 4 + 2 * Sha256Digest.len + 5 * 8 + header.path.len

proc encodeUndoFile*(header: UndoFileHeader, history: UndoFileHistory): string =
  result.add UndoFileMagic
  result.putU32(UndoFileVersion)
  for b in header.textDigest:
    result.putU8(b)
  result.putInt(header.lineCount)
  result.putInt(header.byteCount)
  result.putStr(header.path)
  result.putInt(history.current)
  result.putInt(history.entries.len)
  for entry in history.entries:
    result.putEntry(entry)
  let sum = sha256(result)
  for b in sum:
    result.putU8(b)

# Reading

type Reader = object
  data: ptr string
  pos, stop: int
  failed: bool

proc fail(r: var Reader) =
  r.failed = true
  r.pos = r.stop

proc left(r: Reader): int =
  r.stop - r.pos

proc getU8(r: var Reader): uint8 =
  if r.left < 1:
    r.fail()
    return
  result = uint8(r.data[][r.pos])
  inc r.pos

proc getU32(r: var Reader): uint32 =
  if r.left < 4:
    r.fail()
    return
  for i in 0 ..< 4:
    result = result or (uint32(uint8(r.data[][r.pos + i])) shl (8 * i))
  r.pos += 4

proc getU64(r: var Reader): uint64 =
  if r.left < 8:
    r.fail()
    return
  for i in 0 ..< 8:
    result = result or (uint64(uint8(r.data[][r.pos + i])) shl (8 * i))
  r.pos += 8

proc getInt(r: var Reader): int =
  ## A row, a column or a count. One no text reaches fails here, so sums of
  ## them cannot overflow.
  const Most = min(1'i64 shl 40, int64(int.high div 2))
  let v = cast[int64](r.getU64())
  if v notin -Most .. Most:
    r.fail()
    return 0
  int(v)

proc getCell(r: var Reader): int =
  ## A cell to aim for, which after `$` is the highest int: not held to rows.
  int(clamp(cast[int64](r.getU64()), -1'i64, int64(int.high)))

proc getCount(r: var Reader, minBytesEach: int): int =
  ## A count of items taking at least `minBytesEach` bytes, so a bad one fails
  ## here rather than asking for memory the file cannot fill.
  let n = r.getU32()
  if int64(n) * int64(max(minBytesEach, 1)) > int64(r.left):
    r.fail()
    return 0
  int(n)

proc getStr(r: var Reader): string =
  let n = r.getU64()
  if n > uint64(r.left):
    r.fail()
    return
  result = r.data[][r.pos ..< r.pos + int(n)]
  r.pos += int(n)

proc getPos(r: var Reader): BufferPosition =
  BufferPosition(line: r.getInt(), column: r.getInt())

proc getLines(r: var Reader): seq[string] =
  let n = r.getCount(8)
  result = newSeqOfCap[string](n)
  for _ in 0 ..< n:
    result.add r.getStr()

proc getEntry(r: var Reader): UndoFileEntry =
  result.time = cast[int64](r.getU64())
  result.cursor = r.getPos()
  let hunks = r.getCount(16)
  for _ in 0 ..< hunks:
    var hunk = LineHunk(start: r.getInt())
    hunk.oldText = r.getLines()
    hunk.newText = r.getLines()
    result.hunks.add hunk
  let marks = r.getCount(17)
  for _ in 0 ..< marks:
    let name = char(r.getU8())
    result.namedMarks.add (name, r.getPos())
  case r.getU8()
  of 0:
    discard
  of 1:
    var v = VisualArea(start: r.getPos(), cursor: r.getPos())
    case r.getU8()
    of 1:
      v.kind = vskChar
    of 2:
      v.kind = vskBlock
    of 3:
      v.kind = vskLine
    else:
      r.fail()
    v.wanted = WantedColumn(cell: r.getCell(), screenCell: r.getCell())
    result.visual = some(v)
  else:
    r.fail()
  let spans = r.getCount(24)
  for _ in 0 ..< spans:
    result.savedRows.add RowSpan(
      start: r.getInt(), before: r.getInt(), after: r.getInt()
    )
  let noted = r.getCount(8)
  for _ in 0 ..< noted:
    result.notedRows.add r.getInt()

proc corrupt(msg: string): UndoFileFailure =
  UndoFileFailure(kind: ufeCorrupt, msg: msg)

proc decodeHeader*(data: string): Result[UndoFileHeader, UndoFileFailure] =
  ## The header alone, to tell whether the history is of the text before
  ## reading the rest. The checksum is not looked at.
  if data.len < UndoFileMagic.len + 4 or not data.startsWith(UndoFileMagic):
    return err(corrupt("Not an undo file"))
  var r = Reader(data: unsafeAddr data, pos: UndoFileMagic.len, stop: data.len)
  let version = r.getU32()
  if version != UndoFileVersion:
    return err(UndoFileFailure(kind: ufeVersion, msg: "Undo file version " & $version))
  var header: UndoFileHeader
  for i in 0 ..< header.textDigest.len:
    header.textDigest[i] = r.getU8()
  header.lineCount = r.getInt()
  header.byteCount = r.getInt()
  header.path = r.getStr()
  if r.failed or header.lineCount < 1 or header.byteCount < header.lineCount:
    return err(corrupt("The undo file's header is broken"))
  ok(header)

proc decodeUndoFile*(
    data: string
): Result[(UndoFileHeader, UndoFileHistory), UndoFileFailure] =
  ## The header and the history, checksum and form checked; whether the
  ## history fits the text is `fit`'s.
  let header = ?decodeHeader(data)
  if data.len < Sha256Digest.len:
    return err(corrupt("The undo file is cut short"))
  let body = data.len - Sha256Digest.len
  let sum = sha256(data.toOpenArray(0, body - 1))
  for i in 0 ..< sum.len:
    if uint8(data[body + i]) != sum[i]:
      return err(corrupt("The undo file's checksum is off"))
  var r = Reader(data: unsafeAddr data, pos: UndoFileMagic.len + 4, stop: body)
  # Past the header, read again to keep one reader.
  for _ in 0 ..< Sha256Digest.len:
    discard r.getU8()
  discard r.getInt()
  discard r.getInt()
  discard r.getStr()
  var history = UndoFileHistory(lineCount: header.lineCount)
  history.current = r.getInt()
  let count = r.getInt()
  if count < 0 or count > r.left:
    return err(corrupt("The undo file's entry count is broken"))
  history.entries = newSeqOfCap[UndoFileEntry](count)
  for _ in 0 ..< count:
    history.entries.add r.getEntry()
    if r.failed:
      break
  if r.failed or r.left != 0:
    return err(corrupt("The undo file is broken"))
  ok((header, history))
