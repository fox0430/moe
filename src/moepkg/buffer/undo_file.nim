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

## The undo history in a form apart from the backends, as the undofile keeps
## it: for each entry the lines it swapped and what its undo and redo move.
## Built from Sn outwards, as far as the limits go, and read back as entries
## that undo and redo check against the text before they apply.

import std/[options, deques, sequtils]

import pkg/results

import ../[primitives, logger]
from ../encoding import invalidUtf8At
import ../buffer_backends/piece_table
import core, span_edit, row_ranges, undo, internal_mutations

type
  UndoFileEntry* = object ## One entry: its hunks take S(i) to S(i+1).
    hunks*: seq[LineHunk]
    cursor*: BufferPosition ## Where undo puts the cursor
    namedMarks*: seq[SavedMark]
      ## The entry's `marksAcross`: those of the state its next undo or redo
      ## leads to, the earlier one for the entries before `current`
    visual*: Option[VisualArea] ## The entry's `visualAcross`
    savedRows*: seq[RowSpan]
      ## The rows undo and redo move the folds, the last Visual area and the
      ## jump list across, in the order redo meets them
    notedRows*: seq[int] ## The rows they put on the changelist, in redo order
    time*: int64 ## When it was made, in Unix seconds; 0 when not known

  UndoFileHistory* = object
    entries*: seq[UndoFileEntry] ## The oldest first
    current*: int ## Entries before it are undone by `u`, the rest redone
    lineCount*: int ## Lines of the text now, S(current)

  BuiltHistory* = object
    history*: UndoFileHistory
    cutShort*: bool
      ## An entry could not be replayed, or the text left the history there, so
      ## the history stops before it rather than at the limits.
    overBytes*: bool ## An entry was left out for the byte limit.
    dropped*: seq[string] ## What did not fit its entry; see `fit`.

func hunkShift(hunks: openArray[LineHunk]): int =
  for hunk in hunks:
    result += hunk.newText.len - hunk.oldText.len

func lineBytes(lines: openArray[string]): int =
  for line in lines:
    result += line.len + 1

func encodedBytes*(entry: UndoFileEntry): int =
  ## What the undofile's bytes for `entry` come to; a test holds it to them.
  # Time and cursor, whether there is a Visual area, and four counts.
  result = 24 + 1 + 4 * 4
  result += entry.savedRows.len * 24 + entry.notedRows.len * 8
  result += entry.namedMarks.len * 17
  if entry.visual.isSome:
    result += 49
  for hunk in entry.hunks:
    # Where it starts and its two counts; before each line, its length.
    result += 16
    for line in hunk.oldText:
      result += 8 + line.len
    for line in hunk.newText:
      result += 8 + line.len

# Shared by writing and reading.

proc checkHunks(hunks: openArray[LineHunk], before, after: int): Result[void, string] =
  ## Whether `hunks` fit states of `before` and `after` lines.
  var
    d = 0
    below = 0
  for hunk in hunks:
    if hunk.oldText.len == 0 and hunk.newText.len == 0:
      return err("A hunk swaps no line")
    if hunk.start < below:
      return err("Hunks out of order")
    let oldStart = hunk.start - d
    if oldStart < 0 or oldStart + hunk.oldText.len > before or
        hunk.start + hunk.newText.len > after:
      return err("A hunk past the lines")
    for line in hunk.oldText:
      if '\n' in line:
        return err("A line holds a newline")
    for line in hunk.newText:
      if '\n' in line:
        return err("A line holds a newline")
    below = hunk.start + hunk.newText.len
    d += hunk.newText.len - hunk.oldText.len

  ok()

func addsUp(spans: openArray[RowSpan], before, after: int): bool =
  ## Whether `spans`, in turn, lead from `before` lines to `after`.
  var rows = before
  for span in spans:
    if span.start < 0 or span.before < 0 or span.after < 0 or span.start > rows or
        span.before > rows - span.start:
      return false
    rows += span.after - span.before
  rows == after

proc dropUnfit(
    entry: var UndoFileEntry, before, after: int, undone: bool, dropped: var seq[string]
) =
  ## Drop what `entry`, whose hunks fit, has besides them that does not fit
  ## its states, met next by an undo when `undone`, else by a redo.
  if not entry.savedRows.addsUp(before, after):
    dropped.add "saved rows"
    entry.savedRows = @[]
    for hunk in entry.hunks:
      if hunk.oldText.len != hunk.newText.len:
        entry.savedRows.add RowSpan(
          start: hunk.start, before: hunk.oldText.len, after: hunk.newText.len
        )

  template keepOnly(items: untyped, what: string, cond: untyped) =
    let count = items.len
    items.keepItIf(cond)
    if items.len < count:
      dropped.add what

  # A row an edit in the entry started on, in a state on the way that may have
  # more lines than either end; the changelist takes rows past the text.
  entry.notedRows.keepOnly("a noted row", it >= 0)
  # A mark stays behind when the file is read again with fewer lines.
  let markRows = if undone: before else: after
  entry.namedMarks.keepOnly(
    "a mark",
    it.name in 'a' .. 'z' and it.pos.line in 0 ..< markRows and it.pos.column >= 0,
  )

  # At most the row below the last, where the first edit added rows.
  if entry.cursor.line notin 0 .. before or entry.cursor.column < 0:
    dropped.add "the cursor"
    entry.cursor = BufferPosition(line: clamp(entry.cursor.line, 0, before))

  # One end of the last Visual area may sit just past the last line, where
  # deleting the rows under it sent it.
  if entry.visual.isSome:
    let v = entry.visual.get
    if v.start.line < 0 or v.start.column < 0 or v.cursor.line < 0 or v.cursor.column < 0:
      dropped.add "the Visual area"
      entry.visual = none(VisualArea)

func stateLineCounts(h: UndoFileHistory): seq[int] =
  ## The lines of S(0) to S(n).
  result = newSeq[int](h.entries.len + 1)
  result[h.current] = h.lineCount
  for i in countdown(h.current - 1, 0):
    result[i] = result[i + 1] - h.entries[i].hunks.hunkShift
  for i in h.current ..< h.entries.len:
    result[i + 1] = result[i] + h.entries[i].hunks.hunkShift

proc fit*(h: var UndoFileHistory): Result[seq[string], string] =
  ## Check that the hunks of `h` fit its states, from the text now outwards,
  ## and drop the rest that does not, naming what. A wrong hunk gives a wrong
  ## text, so it fails the whole; the rest only places marks and the like, and
  ## is not worth losing the history for.
  if h.current < 0 or h.current > h.entries.len:
    return err("The current entry is not in the history")
  if h.lineCount < 1:
    return err("A state with no line")
  let counts = h.stateLineCounts
  for count in counts:
    if count < 1:
      return err("A state with no line")
  var dropped: seq[string]
  for i, entry in h.entries.mpairs:
    ?checkHunks(entry.hunks, counts[i], counts[i + 1])
    entry.dropUnfit(counts[i], counts[i + 1], undone = i < h.current, dropped)
  ok(dropped)

proc keepDecodable*(h: var UndoFileHistory): int =
  ## Drop the entries whose undo or redo would bring back bytes that are not
  ## UTF-8, and those past them, for a buffer whose text was decoded. How many.
  func undecodable(lines: openArray[string]): bool =
    lines.anyIt(it.invalidUtf8At >= 0)

  var
    first = h.current
    last = h.current
  while first > 0 and not h.entries[first - 1].hunks.anyIt(it.oldText.undecodable):
    dec first
  while last < h.entries.len and not h.entries[last].hunks.anyIt(it.newText.undecodable):
    inc last
  result = h.entries.len - (last - first)
  if result > 0:
    h.entries = h.entries[first ..< last]
    h.current -= first

# Hunks from the rows an entry rewrote.

type TableRows = object ## `len` rows of a PieceTable from `start`, read as asked.
  table: PieceTable
  start, len: int

proc `[]`(rows: TableRows, i: int): string =
  rows.table.getLine(rows.start + i)

proc byteLen(rows: TableRows, i: int): int =
  rows.table.lineByteLen(rows.start + i)

func byteLen(rows: seq[string], i: int): int =
  rows[i].len

proc sameRow[T](old: T, i: int, new: T, j: int): bool =
  old.byteLen(i) == new.byteLen(j) and old[i] == new[j]

const HunkBytes = 16 ## Where a hunk starts and its two counts

proc rowBytes[T](rows: T, i: int): int =
  ## What the row takes in the undofile, its length before it.
  8 + rows.byteLen(i)

proc addTrimmed[T](
    hunks: var seq[LineHunk], start: int, old, new: T, left: var int
): bool =
  ## Add the hunk swapping `old` for `new` at `start`, the rows both keep at its
  ## ends dropped; as many rows on both sides, only the runs that differ. What
  ## they take in the undofile comes off `left`: false as soon as it does not
  ## fit, before the rows past it are copied.
  template spend(bytes: int) =
    let cost = bytes
    if cost > left:
      return false
    left -= cost

  if old.len == new.len:
    var inRun = false
    for i in 0 ..< old.len:
      if sameRow(old, i, new, i):
        inRun = false
        continue
      spend(old.rowBytes(i) + new.rowBytes(i) + (if inRun: 0 else: HunkBytes))
      if not inRun:
        hunks.add LineHunk(start: start + i)
        inRun = true
      hunks[^1].oldText.add old[i]
      hunks[^1].newText.add new[i]
    return true
  var
    first = 0
    oldLast = old.len
    newLast = new.len
  while first < oldLast and first < newLast and sameRow(old, first, new, first):
    inc first
  while oldLast > first and newLast > first and
      sameRow(old, oldLast - 1, new, newLast - 1):
    dec oldLast
    dec newLast
  # As many rows on both sides would have come above, so some are left.
  spend(HunkBytes)
  var hunk = LineHunk(start: start + first)
  for i in first ..< oldLast:
    spend(old.rowBytes(i))
    hunk.oldText.add old[i]
  for i in first ..< newLast:
    spend(new.rowBytes(i))
    hunk.newText.add new[i]
  hunks.add move hunk
  true

proc trimmed(hunks: openArray[LineHunk], left = high(int)): Option[seq[LineHunk]] =
  ## None when they take more than `left` bytes.
  var
    left = left
    kept: seq[LineHunk]
  for hunk in hunks:
    if not kept.addTrimmed(hunk.start, hunk.oldText, hunk.newText, left):
      return none(seq[LineHunk])
  some(move kept)

proc hunksBetween(
    ranges: openArray[RowRange], old, new: PieceTable, left: int
): Option[seq[LineHunk]] =
  ## The hunks for the rows `ranges` rewrote, read from the states on either
  ## side. None when they take more than `left` bytes.
  var
    left = left
    d = 0
    hunks: seq[LineHunk]
  for r in ranges:
    let
      before = TableRows(table: old, start: r.start - d, len: r.before)
      after = TableRows(table: new, start: r.start, len: r.after)
    if not hunks.addTrimmed(r.start, before, after, left):
      return none(seq[LineHunk])
    d += r.rowDelta
  some(move hunks)

proc rowsIn[T](source: T, start, count: int): seq[string] =
  result = newSeqOfCap[string](count)
  for i in start ..< start + count:
    result.add source.getLine(i)

proc oldRows[T](source: T, ranges: openArray[RowRange]): seq[seq[string]] =
  ## The rows `ranges` rewrote, read from the earlier state.
  var d = 0
  for r in ranges:
    result.add source.rowsIn(r.start - d, r.before)
    d += r.rowDelta

proc newRows[T](source: T, ranges: openArray[RowRange]): seq[seq[string]] =
  ## The rows `ranges` rewrote, read from the later state.
  for r in ranges:
    result.add source.rowsIn(r.start, r.after)

proc hunksOf(
    ranges: openArray[RowRange], old, new: sink seq[seq[string]]
): seq[LineHunk] =
  var left = high(int)
  for i, r in ranges:
    discard result.addTrimmed(r.start, old[i], new[i], left)

# The parts of an entry other than its hunks.

proc entryOf(change: BufferChange, hunks: sink seq[LineHunk]): UndoFileEntry =
  UndoFileEntry(
    hunks: hunks,
    cursor: getChangePosition(change),
    namedMarks: change.marksAcross,
    visual:
      if change.visualAcross == nil:
        none(VisualArea)
      else:
        some(change.visualAcross[]),
    savedRows: change.savedRowSpans,
    notedRows: change.notedRows,
    time: change.time,
  )

# Building, from the text now outwards.

type Budget = object
  entries, bytes: int
  overBytes: bool ## An entry was refused for its bytes.

proc take(budget: var Budget, entry: UndoFileEntry): bool =
  let size = entry.encodedBytes
  if size > budget.bytes:
    budget.overBytes = true
    return false
  dec budget.entries
  budget.bytes -= size
  true

proc textCopy(b: TextBuffer): TextBuffer =
  ## A buffer of `b`'s text and nothing else, not one the editor lists.
  var text = newStringOfCap(b.len * 16)
  for line in b.lines:
    text.add line
    text.add '\n'
  # The backends drop one trailing newline.
  newTextBuffer(move text, backend = b.backendKind, detached = true)

proc sameText(a, b: TextBuffer): bool =
  if a.len != b.len:
    return false
  for i in 0 ..< a.len:
    if a.getLine(i) != b.getLine(i):
      return false
  true

proc fits(r: TextBuffer, start: int, rows: openArray[string]): bool =
  if start < 0 or start + rows.len > r.len:
    return false
  for i, row in rows:
    if r.getLine(start + i) != row:
      return false
  true

proc redoHunks(r: TextBuffer, hunks: openArray[LineHunk]): bool =
  ## Apply `hunks` to `r` if its rows are the ones they replace.
  var d = 0
  for hunk in hunks:
    if not r.fits(hunk.start - d, hunk.oldText):
      return false
    d += hunk.newText.len - hunk.oldText.len
  for hunk in hunks:
    r.backendReplaceLines(hunk.start, hunk.oldText.len, hunk.newText)
  true

proc undoHunks(r: TextBuffer, hunks: openArray[LineHunk]): bool =
  ## Take `hunks` back on `r` if its rows are the ones they put in.
  for hunk in hunks:
    if not r.fits(hunk.start, hunk.newText):
      return false
  for i in countdown(hunks.high, 0):
    r.backendReplaceLines(hunks[i].start, hunks[i].newText.len, hunks[i].oldText)
  true

proc stepEntry(
    r: TextBuffer, change: BufferChange, undone: bool
): Option[UndoFileEntry] =
  ## Replay `change` on `r`, the text only: undo it when `undone`, else redo
  ## it. The entry for it, or none when it cannot be replayed.
  if change.isRestored and not r.restoredEntryFits(change, undone):
    return none(UndoFileEntry)
  if change.kind == ckReplaceLines:
    let replayed =
      if undone:
        r.undoText(change)
      else:
        r.redoText(change)
    if replayed.isErr:
      return none(UndoFileEntry)
    return some(change.entryOf(change.replaceLinesHunks.trimmed.get))
  let ranges = change.rowsOf
  if undone:
    var new = r.newRows(ranges)
    if r.undoText(change).isErr:
      return none(UndoFileEntry)
    some(change.entryOf(hunksOf(ranges, r.oldRows(ranges), move new)))
  else:
    var old = r.oldRows(ranges)
    if r.redoText(change).isErr:
      return none(UndoFileEntry)
    some(change.entryOf(hunksOf(ranges, move old, r.newRows(ranges))))

func leadsFrom(change: BufferChange, at: var int64, undone: bool): bool =
  ## Whether `change` is undone or redone from the text `at`, which then
  ## becomes the text it leads to. A write the history did not record breaks
  ## this, and what lies past it would give texts the file never held.
  let (near, far) =
    if undone:
      (change.textIdAfter, change.textIdBefore)
    else:
      (change.textIdBefore, change.textIdAfter)
  result = near == at and far != UnknownTextId
  at = far

type Side = object ## One way out from the text now, an entry at a time.
  undone: bool ## Towards the older entries, else the ones to redo
  next: int ## The entry met next, 0 the nearest to the text now
  at: int64 ## The text reached
  entries: seq[UndoFileEntry] ## Those taken, the nearest first
  replayed: TextBuffer ## The text reached, for a backend that keeps each change
  near, spare: PieceTable ## The state reached and one to swap with it, else
  known: bool
    ## Whether `near` is the state reached. An entry read from the file and not
    ## yet applied has no state of its own, so none follows it.

proc replay(
    side: var Side, change: BufferChange, budget: var Budget, built: var BuiltHistory
): Result[bool, string] =
  ## Replay `change` on the copy of the text and read the rows it rewrote.
  ## False when the side ends before it.
  let entry = side.replayed.stepEntry(change, side.undone)
  if entry.isNone:
    built.cutShort = true
    return ok(false)
  if not budget.take(entry.get):
    let back =
      if side.undone:
        side.replayed.redoText(change)
      else:
        side.replayed.undoText(change)
    if back.isErr:
      return err("An entry replayed could not be taken back")
    return ok(false)
  side.entries.add entry.get
  ok(true)

proc balances(before, after: PieceTable, hunks: openArray[LineHunk]): bool =
  ## Whether `hunks` account for the lines and bytes `before` and `after`
  ## differ by: what a range missed shows, but for a rewrite in a line that
  ## keeps its length.
  var lines, bytes = 0
  for hunk in hunks:
    lines += hunk.newText.len - hunk.oldText.len
    bytes += lineBytes(hunk.newText) - lineBytes(hunk.oldText)
  before.lineCount + lines == after.lineCount and
    before.cachedByteLen + bytes == after.cachedByteLen

proc compareStates(
    side: var Side, change: BufferChange, budget: var Budget, built: var BuiltHistory
): Result[bool, string] =
  ## Read the rows `change`, of the PieceTable, rewrote from the states on
  ## either side of it. False when the side ends before it.
  # What it takes besides its hunks, which may then have the rest.
  var entry = change.entryOf(@[])
  let left = budget.bytes - entry.encodedBytes
  var hunks: Option[seq[LineHunk]]
  if change.isRestored:
    hunks = change.replaceLinesHunks.trimmed(left)
    side.known = false
  elif change.kind == ckSnapshot and side.known:
    side.spare.restoreSnapshot(change.snapshotData)
    let (old, new) =
      if side.undone:
        (side.spare, side.near)
      else:
        (side.near, side.spare)
    hunks = hunksBetween(change.rowsOf, old, new, left)
    if hunks.isSome and not balances(old, new, hunks.get):
      return err("An entry's hunks do not account for its change")
    swap(side.near, side.spare)
  else:
    built.cutShort = true
    return ok(false)
  if hunks.isNone:
    budget.overBytes = true
    return ok(false)
  entry.hunks = move hunks.get
  if not budget.take(entry):
    return ok(false)
  side.entries.add entry
  ok(true)

proc step(
    side: var Side,
    b: TextBuffer,
    open: Option[BufferChange],
    budget: var Budget,
    built: var BuiltHistory,
): Result[bool, string] =
  ## Take the next entry of `side`, the open transaction's before those undo
  ## meets. False when the side ends.
  if budget.entries < 1:
    # What lies past the limit is not looked at, so nothing is said of it.
    return ok(false)

  template take(change: BufferChange): untyped =
    if not change.leadsFrom(side.at, side.undone):
      built.cutShort = true
      return ok(false)
    if b.backendKind == PieceTable:
      side.compareStates(change, budget, built)
    else:
      side.replay(change, budget, built)

  var i = side.next
  inc side.next
  if side.undone:
    if open.isSome:
      if i == 0:
        return take(open.get)
      dec i
    if i >= b.undoStack.len:
      return ok(false)
    take(b.undoStack[b.undoStack.len - 1 - i])
  else:
    if i >= b.redoStack.len:
      return ok(false)
    take(b.redoStack[b.redoStack.len - 1 - i])

proc leadsBack(side: Side, b: TextBuffer): Result[void, string] =
  ## Whether the hunks replayed lead back to the text now. Ends with
  ## `side.replayed` there.
  for i in countdown(side.entries.high, 0):
    let fits =
      if side.undone:
        side.replayed.redoHunks(side.entries[i].hunks)
      else:
        side.replayed.undoHunks(side.entries[i].hunks)
    if not fits:
      return err("A hunk does not fit the text it replaces")
  if not side.replayed.sameText(b):
    return err("The hunks do not lead back to the text")
  ok()

proc buildUndoFileHistory*(
    b: TextBuffer, limits: UndoFileLimits
): Result[BuiltHistory, string] =
  ## The history to write for `b`, as far as `limits` go: from the text now
  ## outwards, an entry of each side in turn, so neither uses up what the
  ## nearest of the other need. An err is a check the built hunks failed, which
  ## only an error in recording explains.
  let open = b.openTransactionEntry
  var
    built = BuiltHistory()
    budget = Budget(entries: limits.entries, bytes: limits.bytes)
    undoSide = Side(undone: true, at: b.textId)
    redoSide = Side(undone: false, at: b.textId)
  for side in [addr undoSide, addr redoSide]:
    if b.backendKind == PieceTable:
      side.near = newPieceTable()
      side.spare = newPieceTable()
      side.near.restoreSnapshot(b.takeStorageSnapshot())
      side.known = true
    else:
      side.replayed = b.textCopy

  var undoGoes, redoGoes = true
  while undoGoes or redoGoes:
    if undoGoes:
      undoGoes = ?undoSide.step(b, open, budget, built)
    if redoGoes:
      redoGoes = ?redoSide.step(b, open, budget, built)

  if b.backendKind != PieceTable:
    ?undoSide.leadsBack(b)
    ?redoSide.leadsBack(b)

  for i in countdown(undoSide.entries.high, 0):
    built.history.entries.add move undoSide.entries[i]
  built.history.current = undoSide.entries.len
  for entry in redoSide.entries.mitems:
    built.history.entries.add move entry
  built.overBytes = budget.overBytes
  built.history.lineCount = b.len
  built.dropped = ?built.history.fit
  if built.dropped.len > 0:
    logWarn(
      "buffer",
      "Left out of the undo file: " & $built.dropped.len & " that did not fit, first " &
        built.dropped[0],
    )
  ok(move built)

proc restoreUndoFileHistory*(b: TextBuffer, h: sink UndoFileHistory) =
  ## Put `h`, taken by `fit` and matched to the text, as `b`'s history. The
  ## text is at its saved state, and the history is empty. The text does not
  ## change, so neither does `contentVersion`: what was made of it still holds.
  ## An open transaction, which has no change yet, starts over from `h`.
  doAssert b.undoStack.len == 0 and b.redoStack.len == 0 and not b.hasOpenChanges
  let open = b.currentTransaction
  if b.inTransaction:
    doAssert b.commitTransaction().isOk
  var
    h = h
    changes = newSeq[BufferChange](h.entries.len)
    textIds = newSeq[int64](h.entries.len + 1) # Of S(0) to S(n).
  for id in textIds.mitems:
    id = b.allocateTextId()
  for i, entry in h.entries.mpairs:
    changes[i] = BufferChange(
      kind: ckReplaceLines,
      replaceLinesHunks: move entry.hunks,
      replaceLinesColumn: entry.cursor.column,
      replaceLinesRows: rrKeep,
      replaceLinesRestored: true,
      replaceLinesCursor: some(entry.cursor),
      replaceLinesSavedRows: move entry.savedRows,
      replaceLinesNotedRows: move entry.notedRows,
    )
    changes[i].marksAcross = move entry.namedMarks
    if entry.visual.isSome:
      changes[i].visualAcross = entry.visual.boxed
    changes[i].time = entry.time
    # S(i) is changeSeq i + 1: 0 is what an open read noted before it.
    changes[i].startSeq = i + 1
    changes[i].endSeq = i + 2
    changes[i].id = b.allocateChangeId()
    changes[i].textIdBefore = textIds[i]
    changes[i].textIdAfter = textIds[i + 1]
  for i in 0 ..< h.current:
    b.undoStack.addLast move changes[i]
  for i in countdown(changes.high, h.current):
    b.redoStack.addLast move changes[i]
  b.changeSeq = h.current + 1
  b.textId = textIds[h.current]
  b.baseTextId = textIds[0]
  b.markSaved()
  if open.isSome:
    doAssert b.beginTransaction(open.get.description, open.get.cursorPos).isOk
