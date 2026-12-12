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

## Undo / Redo system: transaction grouping, ckSnapshot fast path for
## PieceTable, and the inverse-application helpers used by both undo()
## and redo().

import std/[deques, options]

import pkg/results

import ../[primitives, logger]
import ../buffer_backends/piece_table
import core, internal_mutations

type TransactionRollbackError* = object of ValueError
  ## Raised by `withTransaction` when the rollback itself fails: the buffer
  ## can no longer be trusted. Callers catching CatchableError broadly must
  ## re-raise it (an in-flight Defect is re-raised unchanged).

# Forward declaration: undoChange calls redoChange for ckTransaction
# roll-forward on partial failure. The reverse direction (redoChange ->
# undoChange) does not need one because undoChange is defined first.
# NOTE: this signature must stay in sync with the redoChange definition
# below. Nim does not cross-check the two — editing one without the other
# will silently call the wrong overload or fail at link time.
proc redoChange(b: TextBuffer, change: BufferChange): Result[(), string]

proc changedMarkNames(change: BufferChange): set[char] =
  ## Collect names touched anywhere inside a transaction. A mark can be
  ## deleted and restored to the same position by a composite edit such as J;
  ## it still needs an aggregate delta so redo restores it after replaying the
  ## inner line operations.
  for markChange in change.namedMarkChanges:
    result.incl(markChange.name)
  if change.kind == ckTransaction:
    for inner in change.transactionChanges:
      result = result + changedMarkNames(inner)

func undoFollowers(change: BufferChange): set[EditFollower] =
  ## Followers undo/redo moves across `change`: all but wholesale-restored
  ## line arrays; only diagnostics for ckSnapshot, without semantic overlay.
  ## The folds, the Visual area and the jump list move by `rowsAcrossUndo`
  ## instead.
  if change.kind == ckSnapshot:
    {efDiagnostics}
  else:
    AllFollowers - {efLineArrays, efSemantic, efFolds, efLastVisual, efRowsMoved}

proc undoChange(b: TextBuffer, change: BufferChange): Result[(), string] =
  ## Apply the inverse of a single change (internal helper)
  ## Returns error if the operation fails
  try:
    case change.kind
    of ckInsertText:
      # Undo insert by deleting the inserted text (all bytes at once) from the
      # byte the insertion recorded: a lead byte that completed over the
      # insertion swallows the columns a walk from `insertPos.column` counts on.
      b.backendDeleteAtLineCol(
        change.insertPos.line, change.insertByteOffset, change.insertText.len
      )
    of ckDeleteText:
      # Undo delete by putting the bytes back where the hole was made: a lead
      # byte before the hole may have completed over the bytes that followed,
      # so `deletePos.column` no longer addresses it.
      b.backendInsertIntoLine(
        change.deletePos.line, change.deleteByteOffset, change.deletedText
      )
    of ckInsertLine:
      # Undo insert line by deleting it
      b.backendDeleteLine(change.insertLineIdx)
    of ckDeleteLine:
      # Undo delete line by inserting it
      b.backendInsertLine(change.deleteLineIdx, change.deletedLineText)
    of ckDeleteRange:
      # Undo delete range by inserting the deleted text
      # Handle both single-line and multi-line deletions correctly
      b.insertTextWithNewlines(
        change.deleteStartPos,
        change.deletedRangeText,
        atByte = change.deleteRangeByteOffset,
      )
    of ckReplaceLine:
      b.backendReplaceLine(change.replaceLineIdx, change.replaceLineOldText)
    of ckReplaceLines:
      for i in countdown(change.replaceLinesHunks.high, 0):
        let hunk = change.replaceLinesHunks[i]
        b.backendReplaceLines(hunk.start, hunk.newText.len, hunk.oldText)
    of ckTransaction:
      # Undo all changes in transaction in reverse order. If one fails partway,
      # roll forward (redo) the inner changes we already undid so the buffer
      # ends up back at the pre-undo state instead of an intermediate one.
      let n = change.transactionChanges.len
      var i = n - 1
      b.holdingRows(change):
        while i >= 0:
          let r = b.undoChange(change.transactionChanges[i])
          if r.isErr:
            # Roll forward indices (i+1 .. n-1) which we already reverted.
            for j in (i + 1) .. (n - 1):
              let rr = b.redoChange(change.transactionChanges[j])
              if rr.isErr:
                logError(
                  "buffer",
                  "Failed to roll forward after partial transaction undo: " & rr.error,
                )
            return r
          dec i
    of ckSnapshot:
      b.storage.pieceTable.restoreSnapshot(change.snapshotData)
      b.lineMarkers = change.snapshotLineMarkers
      # b.modifiedLines currently holds the post-mutation state; reverse it.
      applyUndo(b.modifiedLines, change.modifiedLinesDelta)
      b.bookmarks = change.snapshotBookmarks
      b.lastChangedLines = 0

    # Move followers back; ckTransaction recurses.
    if change.kind != ckTransaction:
      b.followChange(change, change.undoFollowers, undone = true)
    b.rowsAcrossUndo(change, undone = true)
    b.namedMarks.applyNamedMarkChanges(change.namedMarkChanges, useAfter = false)

    # For non-snapshot: restore modifiedLines from pre-mutation snapshot
    if change.kind != ckSnapshot and change.savedModifiedLines.len > 0:
      b.modifiedLines = change.savedModifiedLines

    # For non-snapshot: restore lineMarkers from pre-mutation snapshot
    if change.kind != ckSnapshot and change.savedLineMarkers.len > 0:
      b.lineMarkers = change.savedLineMarkers

    # A rewritten span that gave rows up dropped their bookmarks and the
    # reversed events cannot bring them back, so restore them wholesale.
    if change.givesRowsUp:
      b.bookmarks = change.replaceLinesSavedBookmarks

    # Ensure lineMarkers and modifiedLines stay in sync after undo operations
    b.ensureMarkersSize()
    b.ensureModifiedLinesSize()
    return ok(())
  except CatchableError, Defect:
    # Defect is included so that backend IndexDefect (out-of-range line/col)
    # surfaces as a Result err and triggers the ckTransaction roll-forward
    # path, instead of crashing the editor mid-undo.
    let e = getCurrentException()
    logError("buffer", "Undo operation failed: " & e.msg)
    return err("Failed to undo change: " & e.msg)

proc makeInverseSnapshotEntry(b: TextBuffer, change: BufferChange): BufferChange =
  ## Build the inverse ckSnapshot entry for undo()/redo(). The piece tree and
  ## markers are captured from the CURRENT (pre-restore) buffer; the
  ## bidirectional modifiedLinesDelta is shared as-is so the same delta drives
  ## both directions.
  BufferChange(
    startSeq: change.startSeq,
    endSeq: change.endSeq,
    id: change.id, # preserve identity across undo/redo
    kind: ckSnapshot,
    snapshotData: b.storage.pieceTable.takeSnapshot(),
    snapshotCursorPos: change.snapshotCursorPos,
    snapshotLineMarkers: b.lineMarkers,
    modifiedLinesDelta: change.modifiedLinesDelta,
    snapshotBookmarks: b.bookmarks,
    snapshotEdits: change.snapshotEdits,
    snapshotRows: change.snapshotRows,
    snapshotNotedRows: change.snapshotNotedRows,
    namedMarkChanges: change.namedMarkChanges,
    isReload: change.isReload,
    reloadChangeList: change.reloadChangeList,
    visualAcross: change.visualAcross,
    reloadChargeLines: change.reloadChargeLines,
    reloadChargeBytes: change.reloadChargeBytes,
  )

proc clearMarkersIfAtSavedState(b: TextBuffer) {.inline.} =
  ## After undo/redo lands on the saved undo-tree node the buffer matches disk,
  ## so no line is session-modified. The pre-delta code restored this implicitly
  ## via the wholesale modifiedLines copy; the delta-based restore must do it
  ## on BOTH paths (redo() previously lacked this).
  if b.isAtSavedState:
    for i in 0 ..< b.modifiedLines.len:
      b.modifiedLines[i] = lmkUnmodified

proc beginTransaction*(
    b: TextBuffer,
    description: string = "",
    cursorPos: Option[BufferPosition] = none(BufferPosition),
): Result[(), string] =
  ## Begin a transaction to group multiple changes
  ## If cursorPos is provided, it will be used as the cursor position when undoing
  ## Returns error for read-only buffers or if a transaction is already in progress
  if b.readOnly:
    return err("Buffer is read-only")

  if b.inTransaction:
    let currentDesc =
      if b.currentTransaction.isSome:
        b.currentTransaction.get.description
      else:
        "(unknown)"
    return err("Transaction already in progress: " & currentDesc)

  b.captureSnapshotIfNeeded()
  b.forgetSavedRows()
  b.inTransaction = true
  b.currentTransaction = some(
    BufferTransaction(
      changes: @[],
      description: description,
      startSeq: b.changeSeq,
      startTextId: b.textId,
      lastTextId: b.textId,
      chained: true,
      cursorPos: cursorPos,
      namedMarksBefore: b.namedMarks,
      lastVisualBefore: b.lastVisual,
      foldsBefore: b.foldState.snapshot,
    )
  )
  return ok(())

proc commitTransaction*(b: TextBuffer): Result[(), string] =
  ## Commit the current transaction
  ## Returns error if no transaction is in progress
  if not b.inTransaction or b.currentTransaction.isNone:
    return err("No transaction in progress")

  # Moved out, not copied: the changes seq holds one entry per inner change,
  # so copying it out costs as much as the transaction itself.
  var transaction = move(b.currentTransaction.get)
  b.inTransaction = false
  b.currentTransaction = none(BufferTransaction)
  b.forgetSavedRows()

  # Add transaction as a single undo entry if it has changes
  if transaction.changes.len > 0:
    let firstChangePos = getChangePosition(transaction.changes[0])
    # changeSeq was inc'd once per inner change in pushUndoChange. Snapshot the
    # post-commit value so undo() can restore the pre-transaction state in one
    # step, regardless of inner change count.
    let preTxnSeq = transaction.startSeq
    let postTxnSeq = b.changeSeq
    var touchedMarks: set[char]
    for change in transaction.changes:
      touchedMarks = touchedMarks + changedMarkNames(change)
    b.noteChangePosition(transaction.changedAt.get(firstChangePos))
    if b.pendingSnapshot.isSome:
      # PieceTable: single O(1) snapshot undo entry for entire transaction
      b.undoStack.addLast(
        BufferChange(
          startSeq: preTxnSeq,
          endSeq: postTxnSeq,
          id: b.allocateChangeId(),
          textIdBefore: b.pendingSnapshotTextId,
          textIdAfter: b.textId,
          kind: ckSnapshot,
          snapshotData: b.pendingSnapshot.get,
          snapshotCursorPos:
            if transaction.cursorPos.isSome:
              transaction.cursorPos.get
            else:
              firstChangePos,
          snapshotLineMarkers: b.pendingSnapshotMarkers,
          modifiedLinesDelta:
            computeDelta(b.pendingSnapshotModifiedLines, b.modifiedLines),
          snapshotBookmarks: b.pendingSnapshotBookmarks,
          snapshotEdits: b.takePendingSnapshotEdits(),
          snapshotRows: b.takePendingSnapshotRows(),
          snapshotNotedRows: b.takePendingSnapshotNotedRows(),
          namedMarkChanges:
            diffNamedMarks(b.pendingSnapshotNamedMarks, b.namedMarks, touchedMarks),
          visualAcross: transaction.lastVisualBefore.boxed,
        )
      )
      # Pending snapshot state is now consumed into the entry; reset it all.
      b.discardPendingSnapshot()
    else:
      let transactionChange = BufferChange(
        startSeq: preTxnSeq,
        endSeq: postTxnSeq,
        id: b.allocateChangeId(),
        # Undoing the changes gives the start back only if nothing they do not
        # hold was written between or after them.
        textIdBefore:
          if transaction.chained and transaction.lastTextId == b.textId:
            transaction.startTextId
          else:
            UnknownTextId,
        textIdAfter: b.textId,
        kind: ckTransaction,
        transactionChanges: move(transaction.changes),
        transactionDescription: transaction.description,
        transactionCursorPos: transaction.cursorPos,
        namedMarkChanges:
          diffNamedMarks(transaction.namedMarksBefore, b.namedMarks, touchedMarks),
        visualAcross: transaction.lastVisualBefore.boxed,
      )
      b.undoStack.addLast(transactionChange)
    # Note: changeSeq was inc'd per inner change in pushUndoChange; preTxnSeq /
    # postTxnSeq above let undo() / redo() restore changeSeq atomically.
    # Note: redoStack was already cleared by the first change in pushUndoChange

    # No lastChangedLines recompute needed: pushUndoChange min-merged each
    # inner change's line into the pending anchor via markLineChanged.
  else:
    # Zero-change transaction: beginTransaction captured a pending snapshot that
    # no undo entry consumes here. Discard it so the next edit's ckSnapshot
    # doesn't reuse this stale base and desync markers on undo.
    b.discardPendingSnapshot()

  return ok(())

type SavedRowsMark = object ## Where the edits `savingRows` groups begin.
  changes, seq, snapshotRows, snapshotNotedRows: int

proc markSavedRows(b: TextBuffer): SavedRowsMark =
  doAssert b.inTransaction and b.currentTransaction.isSome
  SavedRowsMark(
    changes: b.currentTransaction.get.changes.len,
    seq: b.changeSeq,
    snapshotRows: b.pendingSnapshotRows.len,
    snapshotNotedRows: b.pendingSnapshotNotedRows.len,
  )

proc putSavedRows(b: TextBuffer, mark: SavedRowsMark, rows: RowSpan) =
  ## Record the edits since `mark` as having saved `rows`.
  if b.changeSeq == mark.seq or b.currentTransaction.isNone:
    return
  if b.pendingSnapshot.isSome:
    b.pendingSnapshotRows.setLen(mark.snapshotRows)
    b.pendingSnapshotRows.add rows
    # Noted once, at their first, as the other backends note them.
    b.pendingSnapshotNotedRows.setLen(mark.snapshotNotedRows)
    b.pendingSnapshotNotedRows.add rows.start
  else:
    template changes(): untyped =
      b.currentTransaction.get.changes

    if changes.len <= mark.changes:
      return
    var inner = newSeqOfCap[BufferChange](changes.len - mark.changes)
    for i in mark.changes ..< changes.len:
      inner.add move(changes[i])
    changes.setLen(mark.changes)
    changes.add BufferChange(
      startSeq: inner[0].startSeq,
      endSeq: inner[^1].endSeq,
      id: inner[^1].id,
      kind: ckTransaction,
      textIdBefore: inner[0].textIdBefore,
      textIdAfter: inner[^1].textIdAfter,
      transactionChanges: inner,
      transactionRows: some(rows),
    )

template savingRows*(b: TextBuffer, rows: RowSpan, body: untyped) =
  ## Run `body`, edits in the open transaction, as one command that saved
  ## `rows` as Vim's u_save does: undo and redo move the folds, the last Visual
  ## area and the jump list across `rows` once, not across each edit. Vim's
  ## fold adjustment on undo is not linear, so the two differ.
  bind markSavedRows, putSavedRows
  let savedRowsMark = markSavedRows(b)
  try:
    body
  finally:
    putSavedRows(b, savedRowsMark, rows)

template guardedTransaction(
    b: TextBuffer,
    description: string,
    cursorPos: Option[BufferPosition],
    body: untyped,
    onSuccess: untyped,
): Result[(), string] =
  ## Begin a transaction, run `body` and then `onSuccess`, the result. Rolls
  ## back if `body` raises or returns from the enclosing proc, so
  ## `inTransaction` never leaks across edits.
  ## `body` runs inside a `block`, so a bare `break` escapes the template rather
  ## than an enclosing loop and leaves the result uninitialized: every `break` in
  ## `body` must belong to a loop `body` itself owns.
  ##
  ## If the rollback itself fails, a TransactionRollbackError is raised:
  ## the buffer can no longer be trusted, so the failure is converted to an
  ## err / status message at each call boundary.
  block:
    let beginRes = b.beginTransaction(description, cursorPos)
    if beginRes.isErr:
      beginRes
    else:
      var completed = false
      var inFlight: ref Exception = nil
      try:
        # `if true` avoids UnreachableCode when body ends with `return`.
        # `if` (unlike `block`) does not capture a bare `break`.
        if true:
          body
        completed = true
      except Exception as exc:
        # Capture the exception now: getCurrentException() inside finally
        # would see a stale one left over from an earlier handler on this
        # thread, and a rollback failure would then re-raise an unrelated
        # Defect instead of the TransactionRollbackError.
        inFlight = exc
        raise
      finally:
        if not completed:
          let rollbackResult = b.rollbackTransaction()
          if rollbackResult.isErr:
            # Keep an in-flight Defect a Defect: demoting it to a catchable
            # TransactionRollbackError would let blanket handlers swallow a
            # fatal signal. A body that returned err(...) has no in-flight
            # exception to recover the message from.
            let cause =
              if inFlight != nil:
                " (original error: " & inFlight.msg & ")"
              else:
                " (original error unavailable: body returned without raising)"
            logError "buffer",
              "withTransaction: failed to roll back: " & rollbackResult.error & cause
            if inFlight != nil and inFlight of Defect:
              raise inFlight
            raise newException(
              TransactionRollbackError,
              "withTransaction: failed to roll back: " & rollbackResult.error & cause,
            )
      onSuccess

template withTransaction*(
    b: TextBuffer, description: string, cursorPos: Option[BufferPosition], body: untyped
): Result[(), string] =
  ## Scope-guarded begin/commit; see guardedTransaction.
  guardedTransaction(b, description, cursorPos, body, b.commitTransaction())

template withTransaction*(
    b: TextBuffer, description: string, body: untyped
): Result[(), string] =
  withTransaction(b, description, none(BufferPosition), body)

template withTransactionForInsert*(
    b: TextBuffer, description: string, undoCursor: BufferPosition, body: untyped
): Result[(), string] =
  ## As withTransaction, but a success leaves the transaction open for the
  ## Insert session the change enters, so one undo takes back the change and
  ## what was typed, putting the cursor at `undoCursor`. The change list gets
  ## the first change's position, so `body` makes it where typing starts.
  guardedTransaction(b, description, some(undoCursor), body):
    Result[(), string].ok(())

proc rollbackTransaction*(b: TextBuffer): Result[(), string] =
  ## Rollback the current transaction by undoing all changes
  ## Restores changeSeq to its value at transaction start
  ## Returns error if no transaction is in progress
  if not b.inTransaction or b.currentTransaction.isNone:
    return err("No transaction in progress")

  b.rollingBackRows:
    # Undo all changes in transaction in reverse order. Moved out rather than
    # copied: every exit path below clears currentTransaction anyway.
    let transaction = move(b.currentTransaction.get)
    # The text the rollback is known to give back, if any.
    let backTo =
      if b.pendingSnapshot.isSome:
        b.pendingSnapshotTextId
      elif transaction.chained and transaction.lastTextId == b.textId:
        transaction.startTextId
      else:
        UnknownTextId

    if b.pendingSnapshot.isSome:
      # PieceTable: O(1) restore from snapshot
      b.storage.pieceTable.restoreSnapshot(b.pendingSnapshot.get)
      b.lineMarkers = b.pendingSnapshotMarkers
      b.modifiedLines = b.pendingSnapshotModifiedLines
      b.namedMarks = b.pendingSnapshotNamedMarks
      b.bookmarks = b.pendingSnapshotBookmarks
      b.followBack(b.pendingSnapshotEdits, {efDiagnostics})
    else:
      for i in countdown(transaction.changes.len - 1, 0):
        let r = b.undoChange(transaction.changes[i])
        if r.isErr:
          # Clean up transaction state even if rollback partially fails
          b.lastVisual = transaction.lastVisualBefore
          b.foldState.restoreSnapshot(transaction.foldsBefore)
          b.inTransaction = false
          b.currentTransaction = none(BufferTransaction)
          b.discardPendingSnapshot()
          return err("Failed to rollback transaction: " & r.error)
    b.lastVisual = transaction.lastVisualBefore
    # As if it never happened: an undo would keep what fold commands did since.
    b.foldState.restoreSnapshot(transaction.foldsBefore)

    # Drop every pending-snapshot artifact, matching the commit path, so a later
    # capture/edit never reuses a stale pre-transaction base. Required for the
    # non-PieceTable backends too: beginTransaction captured the hasPending*
    # flags, and a zero-change rollback must clear them or the next
    # pushUndoChange attaches a stale pre-mutation snapshot.
    b.discardPendingSnapshot()

    # Restore changeSeq to its value at transaction start
    b.changeSeq = transaction.startSeq
    b.advanceContentVersion()
    if backTo != UnknownTextId:
      b.textId = backTo

    # Mark highlight as needing update after rollback
    if transaction.changes.len > 0:
      var minLine = int.high
      for change in transaction.changes:
        minLine = min(minLine, getChangePosition(change).line)
      if minLine != int.high:
        b.markLineChanged(minLine)
      else:
        b.highlightNeedsUpdate = true

    b.inTransaction = false
    b.currentTransaction = none(BufferTransaction)
    return ok(())

type UndoJoinPoint* = object ## Where the entries `joinUndoSince` joins begin.
  changeId: int64

proc undoJoinPoint*(b: TextBuffer): UndoJoinPoint =
  UndoJoinPoint(changeId: b.currentChangeId)

proc joinedMarkChanges(b: TextBuffer, first: int): seq[NamedMarkChange] =
  ## The marks the undo entries from `first` on changed, from before the first
  ## to after the last.
  for k in first ..< b.undoStack.len:
    for change in b.undoStack[k].namedMarkChanges:
      var found = false
      for joined in result.mitems:
        if joined.name == change.name:
          joined.after = change.after
          found = true
          break
      if not found:
        result.add change

proc joinedSnapshot(b: TextBuffer, first: int): BufferChange =
  ## One ckSnapshot entry for the undo entries from `first` on, the newest of
  ## which leads to the buffer as it is: the first's state before, the edits of
  ## all. It reads them where they are, so a raise leaves them be.
  template entry(i: int): untyped =
    b.undoStack[first + i]

  let count = b.undoStack.len - first
  var before = b.modifiedLines
  for i in countdown(count - 1, 0):
    applyUndo(before, entry(i).modifiedLinesDelta)
  var
    edits = entry(0).snapshotEdits
    rows = entry(0).snapshotRows
    noted = entry(0).snapshotNotedRows
  for k in 1 ..< count:
    for i in 0 ..< entry(k).snapshotEdits.len:
      edits.add entry(k).snapshotEdits[i]
    for i in 0 ..< entry(k).snapshotRows.len:
      rows.add entry(k).snapshotRows[i]
    for i in 0 ..< entry(k).snapshotNotedRows.len:
      noted.add entry(k).snapshotNotedRows[i]
  let head = entry(0)
  BufferChange(
    startSeq: head.startSeq,
    endSeq: entry(count - 1).endSeq,
    id: entry(count - 1).id,
    textIdBefore: head.textIdBefore,
    textIdAfter: entry(count - 1).textIdAfter,
    kind: ckSnapshot,
    snapshotData: head.snapshotData,
    snapshotCursorPos: head.snapshotCursorPos,
    snapshotLineMarkers: head.snapshotLineMarkers,
    modifiedLinesDelta: computeDelta(before, b.modifiedLines),
    snapshotBookmarks: head.snapshotBookmarks,
    snapshotEdits: edits,
    snapshotRows: rows,
    snapshotNotedRows: noted,
    namedMarkChanges: b.joinedMarkChanges(first),
    visualAcross: head.visualAcross,
  )

proc joinedTransaction(entries: sink seq[BufferChange]): BufferChange =
  ## One ckTransaction entry holding `entries`, undone and redone in turn.
  var before = entries[0].textIdBefore
  for i in 1 ..< entries.len:
    if entries[i].textIdBefore != entries[i - 1].textIdAfter:
      before = UnknownTextId
  BufferChange(
    startSeq: entries[0].startSeq,
    endSeq: entries[^1].endSeq,
    id: entries[^1].id,
    textIdBefore: before,
    textIdAfter: entries[^1].textIdAfter,
    kind: ckTransaction,
    transactionChanges: entries,
    visualAcross: entries[0].visualAcross,
  )

proc joinUndoSince*(b: TextBuffer, point: UndoJoinPoint) =
  ## Fold the undo entries added since `point` into one, as Vim's `:undojoin`
  ## makes one undo block. The changelist is left as the entries made it: a
  ## `withChangeListBlock` around them gives it one position. Entries a reload
  ## added, which move the changelist by their own spans, stay apart, as do
  ## snapshot and plain entries mixed.
  var first = b.undoStack.len
  while first > 0 and b.undoStack[first - 1].id > point.changeId:
    first.dec
  let count = b.undoStack.len - first
  if count < 2:
    return
  var snapshots = 0
  for i in first ..< b.undoStack.len:
    let entry = b.undoStack[i]
    if entry.isReload:
      return
    if entry.kind == ckSnapshot:
      snapshots.inc
  if snapshots notin [0, count]:
    return

  var joined: BufferChange
  if snapshots > 0:
    # Built before the entries leave the stack: if building raises, they stay.
    joined = b.joinedSnapshot(first)
    for _ in 0 ..< count:
      discard b.undoStack.popLast()
  else:
    # Moved, not copied, as each holds its modifiedLines; nothing here raises.
    var entries = newSeq[BufferChange](count)
    for i in countdown(count - 1, 0):
      entries[i] = b.undoStack.popLast()
    joined = joinedTransaction(move entries)
  b.undoStack.addLast(joined)

proc firstChangedLine(change: BufferChange): int =
  ## The topmost row `change` touched, where re-highlighting starts; int.high
  ## for an empty transaction. A joined snapshot is placed at its first change,
  ## which a later one may sit above.
  case change.kind
  of ckTransaction:
    result = int.high
    for inner in change.transactionChanges:
      result = min(result, inner.firstChangedLine)
  of ckSnapshot:
    result = change.snapshotCursorPos.line
    for i in 0 ..< change.snapshotEdits.len:
      result = min(result, change.snapshotEdits[i].start.line)
  else:
    result = getChangePosition(change).line

proc undo*(b: TextBuffer, count: int = 1): Result[BufferPosition, string] =
  ## Undo the last 'count' changes (or all changes in a transaction group)
  ## Returns the suggested cursor position for the first undone change
  ## Returns error if nothing to undo or if the undo operation fails
  if b.readOnly:
    return Result[BufferPosition, string].err "Buffer is read-only"
  if b.inTransaction:
    return Result[BufferPosition, string].err "Cannot undo during a transaction"
  if b.undoStack.len == 0:
    return Result[BufferPosition, string].err "Nothing to undo"
  # The changes move the folds only after them, or after a whole transaction.
  defer:
    b.remakeAllIndentFolds()

  var undoneChanges: seq[BufferChange] = @[]
  var poppedOriginals: seq[BufferChange] = @[]
  let initialChangeSeq = b.changeSeq
  let initialChangeList = b.changeListState
  let initialLastVisual = b.lastVisual

  # Undo 'count' changes
  for i in 0 ..< count:
    if b.undoStack.len == 0:
      break

    let change = b.undoStack.popLast()

    # For snapshot undo: capture current (post) tree/markers before
    # restoring. modifiedLinesDelta is bidirectional, so the same delta drives
    # the redo entry — no full-array recapture needed.
    var redoEntry =
      if change.kind == ckSnapshot:
        b.makeInverseSnapshotEntry(change)
      else:
        change
    # A snapshot gives its text back whole; replaying the inverse gives the
    # text before only from the text the entry left.
    let exact = change.kind == ckSnapshot or b.textId == change.textIdAfter
    if change.kind == ckSnapshot:
      redoEntry.textIdBefore = change.textIdBefore
      redoEntry.textIdAfter = b.textId
    # For non-snapshot: save current modifiedLines and lineMarkers so redo can undo back
    if change.kind != ckSnapshot:
      redoEntry.savedModifiedLines = b.modifiedLines
      redoEntry.savedLineMarkers = b.lineMarkers

    let visualBefore = b.lastVisual
    let r = b.undoChange(change)
    if r.isErr:
      # Roll forward the already-undone changes so the buffer returns to the
      # pre-call state, then restore the originals to undoStack. The in-flight
      # redo entries carry post-mutation savedModifiedLines/savedLineMarkers,
      # so they must not be reused as undoStack entries.
      for j in countdown(undoneChanges.len - 1, 0):
        let rr = b.redoChange(undoneChanges[j])
        if rr.isErr:
          logError(
            "buffer", "Failed to roll forward after partial undo(count): " & rr.error
          )
      b.changeSeq = initialChangeSeq
      b.advanceContentVersion()
      b.restoreChangeListState(initialChangeList)
      b.lastVisual = initialLastVisual
      b.undoStack.addLast(change)
      for j in countdown(poppedOriginals.len - 1, 0):
        b.undoStack.addLast(poppedOriginals[j])
      # Whatever the backend left keeps the new id it wrote with.
      return err("Undo failed: " & r.error)

    if change.reloadChangeList != nil:
      b.moveChangeListAcrossReload(change.reloadChangeList[], undone = true)
    b.noteUndoRows(change, redone = false)

    if change.visualAcross != nil:
      redoEntry.visualAcross = visualBefore.boxed
      b.lastVisual = some(change.visualAcross[])

    undoneChanges.add(redoEntry)
    poppedOriginals.add(change)

    # Restore changeSeq to the pre-mutation value. For transactions this
    # collapses N inc'd changes back to the saved value in one step, fixing
    # the stale isModified-after-multi-change-undo bug.
    b.changeSeq = change.startSeq
    b.advanceContentVersion()
    if exact and change.textIdBefore != UnknownTextId:
      b.textId = change.textIdBefore

  # Add all undone changes to redo stack in the order they were undone
  # This ensures redo applies them in the correct reverse order
  for change in undoneChanges:
    b.redoStack.addLast(change)

  # Mark highlight as needing update after undo
  if undoneChanges.len > 0:
    # Compute first changed line from undone changes for incremental highlighting
    var minLine = int.high
    for change in undoneChanges:
      minLine = min(minLine, change.firstChangedLine)

    if minLine != int.high:
      b.markLineChanged(minLine)
    else:
      b.highlightNeedsUpdate = true

  # If undo brought us back to saved state, clear all modification markers
  b.clearMarkersIfAtSavedState()

  # Return suggested cursor position for the last undone change (Vim behavior)
  if undoneChanges.len > 0:
    return ok(getChangePosition(undoneChanges[^1]))
  else:
    return ok(BufferPosition(line: 0, column: 0))

proc discardRedoEntry*(b: TextBuffer, changeId: int64): bool =
  ## Remove the newest redo entry when it matches changeId, without applying
  ## it. Used to keep the user from redoing a rolled-back trim.
  if b.redoStack.len > 0 and b.redoStack.peekLast.id == changeId:
    b.refundReloadUndoBudget(b.redoStack.popLast())
    return true

proc redoChange(b: TextBuffer, change: BufferChange): Result[(), string] =
  ## Re-apply a single change (internal helper)
  ## Returns error if the operation fails
  try:
    case change.kind
    of ckInsertText:
      # Use insertTextWithNewlines to handle newlines correctly during redo
      b.insertTextWithNewlines(change.insertPos, change.insertText)
    of ckDeleteText:
      b.backendDeleteAtLineCol(
        change.deletePos.line, change.deleteByteOffset, change.deletedText.len
      )
    of ckInsertLine:
      b.backendInsertLine(change.insertLineIdx, change.insertLineText)
    of ckDeleteLine:
      b.backendDeleteLine(change.deleteLineIdx)
    of ckDeleteRange:
      # The bytes recorded, from the byte recorded, as ckDeleteText.
      b.backendDeleteAtLineCol(
        change.deleteStartPos.line, change.deleteRangeByteOffset,
        change.deletedRangeText.len,
      )
    of ckReplaceLine:
      b.backendReplaceLine(change.replaceLineIdx, change.replaceLineNewText)
    of ckReplaceLines:
      for hunk in change.replaceLinesHunks:
        b.backendReplaceLines(hunk.start, hunk.oldText.len, hunk.newText)
    of ckTransaction:
      # Redo all changes in transaction in forward order. On partial failure,
      # roll back (undo) the inner changes we already applied so the buffer is
      # restored to the pre-redo state.
      let n = change.transactionChanges.len
      var i = 0
      b.holdingRows(change):
        while i < n:
          let r = b.redoChange(change.transactionChanges[i])
          if r.isErr:
            for j in countdown(i - 1, 0):
              let rr = b.undoChange(change.transactionChanges[j])
              if rr.isErr:
                logError(
                  "buffer",
                  "Failed to roll back after partial transaction redo: " & rr.error,
                )
            return r
          inc i
    of ckSnapshot:
      b.storage.pieceTable.restoreSnapshot(change.snapshotData)
      b.lineMarkers = change.snapshotLineMarkers
      # b.modifiedLines currently holds the pre-mutation state; re-apply it.
      applyRedo(b.modifiedLines, change.modifiedLinesDelta)
      b.bookmarks = change.snapshotBookmarks
      b.lastChangedLines = 0

    # Move followers forward; symmetric to undoChange.
    if change.kind != ckTransaction:
      b.followChange(change, change.undoFollowers)
    b.rowsAcrossUndo(change, undone = false)
    b.namedMarks.applyNamedMarkChanges(change.namedMarkChanges, useAfter = true)

    # For non-snapshot: restore modifiedLines from pre-mutation snapshot
    if change.kind != ckSnapshot and change.savedModifiedLines.len > 0:
      b.modifiedLines = change.savedModifiedLines

    # For non-snapshot: restore lineMarkers from pre-mutation snapshot
    if change.kind != ckSnapshot and change.savedLineMarkers.len > 0:
      b.lineMarkers = change.savedLineMarkers

    # Ensure lineMarkers and modifiedLines stay in sync after redo operations
    b.ensureMarkersSize()
    b.ensureModifiedLinesSize()
    return ok(())
  except CatchableError, Defect:
    # Defect is included so that backend IndexDefect (out-of-range line/col)
    # surfaces as a Result err and triggers the ckTransaction roll-back path,
    # instead of crashing the editor mid-redo.
    let e = getCurrentException()
    logError("buffer", "Redo operation failed: " & e.msg)
    return err("Failed to redo change: " & e.msg)

proc redo*(b: TextBuffer, count: int = 1): Result[BufferPosition, string] =
  ## Redo the last 'count' undone changes
  ## Returns the suggested cursor position for the first redone change
  ## Returns error if nothing to redo or if the redo operation fails
  if b.readOnly:
    return Result[BufferPosition, string].err "Buffer is read-only"
  if b.inTransaction:
    return Result[BufferPosition, string].err "Cannot redo during a transaction"
  if b.redoStack.len == 0:
    return Result[BufferPosition, string].err "Nothing to redo"
  # The changes move the folds only after them, or after a whole transaction.
  defer:
    b.remakeAllIndentFolds()

  var redoneChanges: seq[BufferChange] = @[]
  var poppedOriginals: seq[BufferChange] = @[]
  let initialChangeSeq = b.changeSeq
  let initialChangeList = b.changeListState
  let initialLastVisual = b.lastVisual

  # Redo 'count' changes
  for i in 0 ..< count:
    if b.redoStack.len == 0:
      break

    let change = b.redoStack.popLast()

    # For snapshot redo: capture current (pre) tree/markers before
    # re-applying. modifiedLinesDelta is bidirectional, so the same delta drives
    # the undo entry — no full-array recapture needed.
    var undoEntry =
      if change.kind == ckSnapshot:
        b.makeInverseSnapshotEntry(change)
      else:
        change
    let exact = change.kind == ckSnapshot or b.textId == change.textIdBefore
    if change.kind == ckSnapshot:
      undoEntry.textIdBefore = b.textId
      undoEntry.textIdAfter = change.textIdAfter
    # For non-snapshot: save current modifiedLines and lineMarkers so undo can restore
    if change.kind != ckSnapshot:
      undoEntry.savedModifiedLines = b.modifiedLines
      undoEntry.savedLineMarkers = b.lineMarkers

    let visualBefore = b.lastVisual
    let r = b.redoChange(change)
    if r.isErr:
      # Roll back the already-redone changes so the buffer returns to the
      # pre-call state, then restore the originals to redoStack. The in-flight
      # undo entries carry pre-mutation savedModifiedLines/savedLineMarkers,
      # so they must not be reused as redoStack entries.
      for j in countdown(redoneChanges.len - 1, 0):
        let rr = b.undoChange(redoneChanges[j])
        if rr.isErr:
          logError(
            "buffer", "Failed to roll back after partial redo(count): " & rr.error
          )
      b.changeSeq = initialChangeSeq
      b.advanceContentVersion()
      b.restoreChangeListState(initialChangeList)
      b.lastVisual = initialLastVisual
      b.redoStack.addLast(change)
      for j in countdown(poppedOriginals.len - 1, 0):
        b.redoStack.addLast(poppedOriginals[j])
      return err("Redo failed: " & r.error)

    if change.reloadChangeList != nil:
      b.moveChangeListAcrossReload(change.reloadChangeList[], undone = false)
    b.noteUndoRows(change, redone = true)

    if change.visualAcross != nil:
      undoEntry.visualAcross = visualBefore.boxed
      b.lastVisual = some(change.visualAcross[])

    redoneChanges.add(undoEntry)
    poppedOriginals.add(change)

    # Restore changeSeq to the post-mutation value (symmetric with undo()).
    b.changeSeq = change.endSeq
    b.advanceContentVersion()
    if exact and change.textIdAfter != UnknownTextId:
      b.textId = change.textIdAfter

  # Symmetric with undo(): push in the order the changes were redone so the
  # last-applied change sits on top of undoStack.
  for change in redoneChanges:
    b.undoStack.addLast(change)

  # Mark highlight as needing update after redo
  if redoneChanges.len > 0:
    # Compute first changed line from redone changes for incremental highlighting
    var minLine = int.high
    for change in redoneChanges:
      minLine = min(minLine, change.firstChangedLine)
    if minLine != int.high:
      b.markLineChanged(minLine)
    else:
      b.highlightNeedsUpdate = true

  # If redo landed back on the saved state, clear all modification markers
  # (symmetric with undo(); the delta restore otherwise leaves stale markers).
  b.clearMarkersIfAtSavedState()

  # Return suggested cursor position for the last redone change (Vim behavior)
  if redoneChanges.len > 0:
    return ok(getChangePosition(redoneChanges[^1]))
  else:
    return ok(BufferPosition(line: 0, column: 0))
