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

  UndoFileLimits* = object
    entries*: int
    bytes*: int ## Of the entries as written, the header not counted

  BuiltHistory* = object
    history*: UndoFileHistory
    cutShort*: bool
      ## An entry could not be replayed, or the text left the history there, so
      ## the history stops before it rather than at the limits.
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

# Hunks from the rows an entry rewrote.

proc addTrimmed(hunks: var seq[LineHunk], start: int, old, new: sink seq[string]) =
  ## The hunk swapping `old` for `new` at `start`, the rows both keep at its
  ## ends dropped; as many rows on both sides, only the runs that differ.
  if old.len == new.len:
    var i = 0
    while i < old.len:
      if old[i] == new[i]:
        inc i
        continue
      var j = i
      while j < old.len and old[j] != new[j]:
        inc j
      hunks.add LineHunk(start: start + i, oldText: old[i ..< j], newText: new[i ..< j])
      i = j
    return
  var
    first = 0
    oldLast = old.len
    newLast = new.len
  while first < oldLast and first < newLast and old[first] == new[first]:
    inc first
  while oldLast > first and newLast > first and old[oldLast - 1] == new[newLast - 1]:
    dec oldLast
    dec newLast
  if first < oldLast or first < newLast:
    hunks.add LineHunk(
      start: start + first,
      oldText: old[first ..< oldLast],
      newText: new[first ..< newLast],
    )

proc trimmed(hunks: openArray[LineHunk]): seq[LineHunk] =
  for hunk in hunks:
    result.addTrimmed(hunk.start, hunk.oldText, hunk.newText)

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
  for i, r in ranges:
    result.addTrimmed(r.start, move old[i], move new[i])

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

proc take(budget: var Budget, entry: UndoFileEntry): bool =
  let size = entry.encodedBytes
  if budget.entries < 1 or size > budget.bytes:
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
    return some(change.entryOf(change.replaceLinesHunks.trimmed))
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

iterator undoSide(b: TextBuffer, open: Option[BufferChange]): BufferChange =
  ## The entries undo meets from the text now, the open transaction's first.
  if open.isSome:
    yield open.get
  for i in countdown(b.undoStack.len - 1, 0):
    yield b.undoStack[i]

iterator redoSide(b: TextBuffer): BufferChange =
  for i in countdown(b.redoStack.len - 1, 0):
    yield b.redoStack[i]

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

proc buildByReplay(
    b: TextBuffer, open: Option[BufferChange], budget: var Budget
): Result[BuiltHistory, string] =
  ## The history of a backend that keeps each change: replay the entries on a
  ## copy of the text, read the rows they rewrote, then apply the hunks made
  ## from them to see they lead back to the text now.
  var
    built = BuiltHistory()
    redone: seq[UndoFileEntry]
    undone: seq[UndoFileEntry]
    at = b.textId

  let far = b.textCopy
  for change in b.redoSide:
    if not change.leadsFrom(at, undone = false):
      built.cutShort = true
      break
    let entry = far.stepEntry(change, undone = false)
    if entry.isNone:
      built.cutShort = true
      break
    if not budget.take(entry.get):
      if far.undoText(change).isErr:
        return err("A redo replayed could not be taken back")
      break
    redone.add entry.get
  for i in countdown(redone.high, 0):
    if not far.undoHunks(redone[i].hunks):
      return err("A redo hunk does not fit the text it replaces")
  if not far.sameText(b):
    return err("The redo hunks do not lead back to the text")

  let old = b.textCopy
  at = b.textId
  for change in b.undoSide(open):
    if not change.leadsFrom(at, undone = true):
      built.cutShort = true
      break
    let entry = old.stepEntry(change, undone = true)
    if entry.isNone:
      built.cutShort = true
      break
    if not budget.take(entry.get):
      if old.redoText(change).isErr:
        return err("An undo replayed could not be taken back")
      break
    undone.add entry.get
  for i in countdown(undone.high, 0):
    if not old.redoHunks(undone[i].hunks):
      return err("An undo hunk does not fit the text it replaces")
  if not old.sameText(b):
    return err("The undo hunks do not lead back to the text")

  for i in countdown(undone.high, 0):
    built.history.entries.add move undone[i]
  built.history.current = undone.len
  for entry in redone.mitems:
    built.history.entries.add move entry
  ok(built)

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

proc buildFromSnapshots(
    b: TextBuffer, open: Option[BufferChange], budget: var Budget
): Result[BuiltHistory, string] =
  ## The history of the PieceTable, whose entries keep the states, not the
  ## changes: read the rows each rewrote from the states on either side.
  var
    built = BuiltHistory()
    redone: seq[UndoFileEntry]
    undone: seq[UndoFileEntry]
    at = b.textId
  let live = b.takeStorageSnapshot()

  # Each side walks from the text now; an entry read from the file and not
  # yet applied has no state of its own, so none follows it.
  var
    near = newPieceTable()
    spare = newPieceTable()
    known = true
  near.restoreSnapshot(live)
  for change in b.redoSide:
    if not change.leadsFrom(at, undone = false):
      built.cutShort = true
      break
    var entry: UndoFileEntry
    if change.isRestored:
      entry = change.entryOf(change.replaceLinesHunks.trimmed)
      known = false
    elif change.kind == ckSnapshot and known:
      spare.restoreSnapshot(change.snapshotData)
      let ranges = change.rowsOf
      entry =
        change.entryOf(hunksOf(ranges, near.oldRows(ranges), spare.newRows(ranges)))
      if not balances(near, spare, entry.hunks):
        return err("A redo's hunks do not account for its change")
      swap(near, spare)
    else:
      built.cutShort = true
      break
    if not budget.take(entry):
      break
    redone.add entry

  near.restoreSnapshot(live)
  known = true
  at = b.textId
  for change in b.undoSide(open):
    if not change.leadsFrom(at, undone = true):
      built.cutShort = true
      break
    var entry: UndoFileEntry
    if change.isRestored:
      entry = change.entryOf(change.replaceLinesHunks.trimmed)
      known = false
    elif change.kind == ckSnapshot and known:
      spare.restoreSnapshot(change.snapshotData)
      let ranges = change.rowsOf
      entry =
        change.entryOf(hunksOf(ranges, spare.oldRows(ranges), near.newRows(ranges)))
      if not balances(spare, near, entry.hunks):
        return err("An undo's hunks do not account for its change")
      swap(near, spare)
    else:
      built.cutShort = true
      break
    if not budget.take(entry):
      break
    undone.add entry

  for i in countdown(undone.high, 0):
    built.history.entries.add move undone[i]
  built.history.current = undone.len
  for entry in redone.mitems:
    built.history.entries.add move entry
  ok(built)

proc buildUndoFileHistory*(
    b: TextBuffer, limits: UndoFileLimits
): Result[BuiltHistory, string] =
  ## The history to write for `b`, as far as `limits` go: the redo side
  ## first, the nearest entries to the text now first. An err is a check the
  ## built hunks failed, which only an error in recording explains.
  var budget = Budget(entries: limits.entries, bytes: limits.bytes)
  let open = b.openTransactionEntry
  var built =
    if b.backendKind == PieceTable:
      ?b.buildFromSnapshots(open, budget)
    else:
      ?b.buildByReplay(open, budget)
  built.history.lineCount = b.len
  built.dropped = ?built.history.fit
  if built.dropped.len > 0:
    logWarn(
      "buffer",
      "Left out of the undo file: " & $built.dropped.len & " that did not fit, first " &
        built.dropped[0],
    )
  ok(built)

proc restoreUndoFileHistory*(b: TextBuffer, h: UndoFileHistory) =
  ## Put `h`, taken by `fit` and matched to the text, as `b`'s history. The
  ## text is at its saved state, and the history is empty.
  doAssert b.undoStack.len == 0 and b.redoStack.len == 0 and not b.inTransaction
  var
    changes = newSeq[BufferChange](h.entries.len)
    textIds = newSeq[int64](h.entries.len + 1) # Of S(0) to S(n).
  for id in textIds.mitems:
    id = b.allocateTextId()
  for i, entry in h.entries:
    changes[i] = BufferChange(
      kind: ckReplaceLines,
      replaceLinesHunks: entry.hunks,
      replaceLinesColumn: entry.cursor.column,
      replaceLinesRows: rrKeep,
      replaceLinesRestored: true,
      replaceLinesCursor: some(entry.cursor),
      replaceLinesSavedRows: entry.savedRows,
      replaceLinesNotedRows: entry.notedRows,
    )
    changes[i].marksAcross = entry.namedMarks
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
  b.advanceContentVersion()
  b.textId = textIds[h.current]
  b.baseTextId = textIds[0]
  b.markSaved()
