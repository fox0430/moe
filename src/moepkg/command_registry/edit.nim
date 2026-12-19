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

## Edit operations: operator / text_object / paste / delete / substitute /
## yank / join / case / increment / decrement handlers and registration.

import std/[options, strutils, unicode]

import pkg/results

import
  ../[
    types, motion, modes, registers, logger, unicode_utils, visual_selection,
    visual_block, fold_open, cursor_util,
  ]
import ../buffer/[core, edit, fold, undo]
import ../command_handlers/[number_increment, put_text, visual_commands]

import core, operator_engine, operator_driver, insert_entry

proc pasteSource(ctx: CommandContext): Result[Register, string] =
  ## What `p`/`P` put: the register this command names, else the unnamed one.
  let name = ctx.register.get('"')
  if ctx.register.isSome:
    ctx.state.statusMessage = ""
  let source = ?ctx.buffer.putSource(ctx.state, name, ctx.clipboardConfig)
  if source.isEmpty:
    return err(nothingInRegister(name))
  logDebug("paste", "Using register '" & $name & "', kind=" & $source.kind)
  ok(source)

proc handlePut*(
    ctx: CommandContext, count: int, forward: bool, cursorEnd = false
): Result[(), string] =
  ## `p` (`forward`), `P`, and `gp`/`gP` (`cursorEnd`): put the register this
  ## command names, else the unnamed one, `count` times. Undo puts the cursor
  ## back where it was.
  if ctx.register.isSome and ctx.register.get.isBlackHoleRegisterName:
    # The black hole register reads as nothing, and nothing is put.
    return ok(())
  if ctx.register == some('.'):
    return ctx.putInserted(forward, count, cursorEnd)
  let count = max(1, count)
  let source = ?ctx.pasteSource()
  let flags =
    if cursorEnd:
      {pfCursorEnd}
    else:
      {}
  template put() =
    ctx.buffer.putText(ctx.state, source, forward, count, flags).isOkOr:
      return err(error)

  if ctx.buffer.inTransaction:
    # A live session's transaction takes the put in as one of its changes.
    put()
  else:
    let txr = withTransaction(ctx.buffer, "put", some(ctx.cursor)):
      put()
    discard ?txr
  ctx.recordChange(
    LastEditCommand(
      kind: lecPaste,
      pasteCount: count,
      pasteBefore: not forward,
      pasteCursorAfter: cursorEnd,
    )
  )
  ok(())

proc isOnCollapsedFold(ctx: CommandContext): bool =
  ctx.buffer.foldState.getCollapsedFoldAt(ctx.cursor.line).isSome

proc operateOverChar(
    registry: CommandRegistry,
    ctx: CommandContext,
    operatorType: OperatorType,
    count: int,
): Result[(), string] =
  ## x and s on a closed fold, as `dl` and `cl`: the operator takes in the fold
  ## as Vim's do_pending_operator does.
  ctx.startOperator(operatorType)
  registry.finishOperator(
    ctx,
    Operand(
      kind: odMotion, motion: Motion.Right, count: max(1, count), countGiven: true
    ),
  )

proc replaceChars*(
    ctx: CommandContext, replaceChar: string, count: int
): Result[(), string] =
  ## `r`: replace `count` characters from the cursor with `replaceChar` and
  ## leave the cursor on the last. Short of characters it changes nothing and
  ## beeps, as Vim's nv_replace.
  let count = max(1, count)
  if ctx.buffer.getLine(ctx.cursor.line).charLen - ctx.cursor.column < count:
    ctx.state.beep()
    return ok(())

  # transformRange refuses raw buffers.
  let repeatTarget = proc(text: string): string =
    replaceChar.repeat(text.charLen)
  let
    startPos = ctx.cursor
    endPos =
      BufferPosition(line: ctx.cursor.line, column: ctx.cursor.column + count - 1)
  let txr =
    try:
      withTransaction(ctx.buffer, "replace " & $count & " char(s)"):
        let res = ctx.buffer.transformRange(
          startPos, endPos, "replace characters", repeatTarget
        )
        if res.isErr:
          return err(res.error)
    except TransactionRollbackError as exc:
      # Surface a failed rollback (untrustworthy buffer) as a status message.
      return err(exc.msg & " (buffer state may be inconsistent)")
  if txr.isErr:
    return err(txr.error)

  ctx.recordChange(
    LastEditCommand(kind: lecReplaceChar, replaceChar: replaceChar, replaceCount: count)
  )
  ctx.cursor.column += count - 1
  ok(())

proc settleAfterDeleteChar(ctx: CommandContext) =
  ## Keep the cursor on the line, except while Insert waits to resume: there it
  ## may rest past the end.
  if not ctx.state.resumesInsert:
    ctx.cursor.clampCursorToLastChar(ctx.buffer.getLine(ctx.cursor.line).charLen)

proc handleDeleteChar*(
    registry: CommandRegistry, ctx: CommandContext, count: int = 1
): Result[(), string] =
  ## Delete character(s) at cursor position (x command)
  ## count: number of characters to delete (default: 1)
  ## With autoDeleteParen enabled, deleting the first of two adjacent matching
  ## brackets or quotes with a count of 1 deletes both.

  logDebug("delete", "handleDeleteChar called with count=" & $count)
  let actualCount = max(1, count)
  # What `.` repeats after every path that succeeds, with the typed count:
  # Vim repeats `5x` as `5dl`.
  let change =
    LastEditCommand(kind: lecDeleteChar, deleteCount: actualCount, deleteForward: true)
  if ctx.isOnCollapsedFold:
    discard ?registry.operateOverChar(ctx, OpDelete, count)
    # `.` still repeats an `x`, not a `dl`.
    ctx.recordChange(change)
    return ok(())
  # Read what is needed from the line in a scope of its own, so the copy is
  # gone before the deletion: a long line is costly to hold twice.
  var
    lineLen = 0
    isPair = false
    pairText = ""
    deletedText = ""
  block:
    let lineContent = ctx.buffer.getLine(ctx.cursor.line)
    lineLen = lineContent.charLen
    if ctx.cursor.column < lineLen:
      deletedText = lineContent.charSubStr(
        ctx.cursor.column, min(actualCount, lineLen - ctx.cursor.column)
      )
    if ctx.state.autoDeleteParen and actualCount == 1 and ctx.cursor.column < lineLen:
      # Guard only the probe: keep withTransaction's untrustworthy-state raise visible.
      try:
        isPair = isAdjacentPair(lineContent, ctx.cursor.column)
      except CatchableError:
        discard
      if isPair:
        pairText = lineContent.charSubStr(ctx.cursor.column, 2)

  # At or past the end of the line, Vim's `dl` deletes nothing, without a
  # beep, but still drops curswant and is the change `.` repeats.
  if ctx.cursor.column >= lineLen:
    ctx.state.preferredColumn = -1
    ctx.recordChange(change)
    return ok(())
  if ctx.refusesRegister():
    ctx.recordChange(change)
    return ok(())

  # Auto-delete adjacent matching brackets or quotes only (e.g., [] () {} "" '')
  if ctx.state.autoDeleteParen and actualCount == 1:
    let cursorCol = ctx.cursor.column

    if isPair:
      let txr =
        try:
          withTransaction(ctx.buffer, "delete paren pair"):
            # Delete opening char, then closing char (now at same position)
            for i in 0 ..< 2:
              let delResult = ctx.buffer.deleteRange(
                BufferPosition(line: ctx.cursor.line, column: cursorCol),
                BufferPosition(line: ctx.cursor.line, column: cursorCol),
              )
              if delResult.isErr:
                # Raise instead of returning so a failed rollback keeps this
                # original error in the TransactionRollbackError message.
                raise newException(ValueError, delResult.error)
        except ValueError as exc:
          if exc of TransactionRollbackError:
            return err(exc.msg & " (buffer state may be inconsistent)")
          return err(exc.msg)
      if txr.isErr:
        return err(txr.error)

      # Both chars were deleted, so both go in the register
      storeDeletedText(ctx, pairText, false)
      ctx.recordChange(change)

      ctx.settleAfterDeleteChar()

      return Result[(), string].ok ()

  # Normal delete logic
  # Calculate how many characters we can actually delete
  let charsAvailable = lineLen - ctx.cursor.column
  let charsToDelete = min(actualCount, charsAvailable)

  if charsToDelete > 1:
    let txr = withTransaction(ctx.buffer, "delete " & $charsToDelete & " chars"):
      for i in 0 ..< charsToDelete:
        let endPos = ctx.cursor
        let delResult = ctx.buffer.deleteRange(ctx.cursor, endPos)
        if delResult.isErr:
          return err(delResult.error)
    if txr.isErr:
      return err(txr.error)
  else:
    let endPos = ctx.cursor
    let delResult = ctx.buffer.deleteRange(ctx.cursor, endPos)
    if delResult.isErr:
      return err(delResult.error)

  # Store in register only after the buffer change succeeded (registers are not
  # covered by the buffer transaction, so a rollback would not undo them)
  storeDeletedText(ctx, deletedText, false)

  ctx.recordChange(change)

  ctx.settleAfterDeleteChar()

  return Result[(), string].ok ()

proc handleDeleteCharBefore*(ctx: CommandContext, count: int = 1): Result[(), string] =
  ## Delete character(s) before cursor position (X command)
  ## count: number of characters to delete (default: 1)
  ## With autoDeleteParen enabled, deleting between two adjacent matching
  ## brackets or quotes with a count of 1 deletes both.

  logDebug("delete", "handleDeleteCharBefore called with count=" & $count)
  let actualCount = max(1, count)
  # What `.` repeats, as for `x`.
  let change =
    LastEditCommand(kind: lecDeleteChar, deleteCount: actualCount, deleteForward: false)
  # At the beginning of the line, as `x` at the end (Vim's `dh`).
  if ctx.cursor.column == 0:
    ctx.state.preferredColumn = -1
    ctx.recordChange(change)
    return ok(())

  if ctx.refusesRegister():
    # The cursor goes where `dh` would have started, as Vim's
    # do_pending_operator.
    ctx.cursor.column -= min(actualCount, ctx.cursor.column)
    ctx.recordChange(change)
    return ok(())

  let lineContent = ctx.buffer.getLine(ctx.cursor.line)

  # Auto-delete adjacent matching brackets or quotes only (e.g., [] () {} "" '')
  if ctx.state.autoDeleteParen and actualCount == 1:
    let cursorCol = ctx.cursor.column

    # Guard only the probe: keep withTransaction's untrustworthy-state raise visible.
    var isPair = false
    try:
      # X deletes char before cursor; check if char at cursorCol-1 and cursorCol form a pair
      isPair = isAdjacentPair(lineContent, cursorCol - 1)
    except CatchableError:
      discard

    if isPair:
      let txr =
        try:
          withTransaction(ctx.buffer, "delete paren pair"):
            # Delete opening char, then closing char (now at same position)
            for i in 0 ..< 2:
              let delResult = ctx.buffer.deleteRange(
                BufferPosition(line: ctx.cursor.line, column: cursorCol - 1),
                BufferPosition(line: ctx.cursor.line, column: cursorCol - 1),
              )
              if delResult.isErr:
                # Raise instead of returning so a failed rollback keeps this
                # original error in the TransactionRollbackError message.
                raise newException(ValueError, delResult.error)
        except ValueError as exc:
          if exc of TransactionRollbackError:
            return err(exc.msg & " (buffer state may be inconsistent)")
          return err(exc.msg)
      if txr.isErr:
        return err(txr.error)

      # Both chars were deleted, so both go in the register
      storeDeletedText(ctx, lineContent.charSubStr(cursorCol - 1, 2), false)
      ctx.recordChange(change)
      ctx.cursor.column = cursorCol - 1
      # The character under the cursor went too, so this may be past the end.
      ctx.settleAfterDeleteChar()

      return Result[(), string].ok ()

  # Normal delete logic
  # Calculate how many characters we can actually delete
  let charsAvailable = ctx.cursor.column
  let charsToDelete = min(actualCount, charsAvailable)

  # Calculate the start position for deletion
  let startColumn = ctx.cursor.column - charsToDelete

  let deletedText = lineContent.charSubStr(startColumn, charsToDelete)

  if charsToDelete > 1:
    let txr = withTransaction(ctx.buffer, "delete " & $charsToDelete & " chars"):
      for i in 0 ..< charsToDelete:
        let startPos = BufferPosition(line: ctx.cursor.line, column: startColumn)
        let endPos = startPos
        let delResult = ctx.buffer.deleteRange(startPos, endPos)
        if delResult.isErr:
          return err(delResult.error)
    if txr.isErr:
      return err(txr.error)
  else:
    let startPos = BufferPosition(line: ctx.cursor.line, column: startColumn)
    let delResult = ctx.buffer.deleteRange(startPos, startPos)
    if delResult.isErr:
      return err(delResult.error)

  # Store in register only after the buffer change succeeded (registers are not
  # covered by the buffer transaction, so a rollback would not undo them)
  storeDeletedText(ctx, deletedText, false)

  # Move cursor to the position where deletion started
  ctx.cursor.column = startColumn

  ctx.recordChange(change)

  return Result[(), string].ok ()

proc handleSubstituteChar*(
    registry: CommandRegistry, ctx: CommandContext, count: int = 1
): Result[(), string] =
  ## Substitute character(s) at cursor position (s command)
  ## Deletes character(s) and enters Insert mode
  ## count: number of characters to substitute (default: 1)

  logDebug("substitute", "handleSubstituteChar called with count=" & $count)
  if ctx.isOnCollapsedFold:
    return registry.operateOverChar(ctx, OpChange, count)
  let actualCount = max(1, count)
  let lineContent = ctx.buffer.getLine(ctx.cursor.line)

  # Check if we're at or past the end of the line
  if ctx.cursor.column >= lineContent.charLen:
    # At end of line, just enter insert mode
    return ctx.beginInsert(InsertEntry(kind: ieSubstitute), count)

  if ctx.refusesRegister():
    return ctx.changeRefused(InsertEntry(kind: ieSubstitute))

  # Calculate how many characters we can actually delete
  let charsAvailable = lineContent.charLen - ctx.cursor.column
  let charsToDelete = min(actualCount, charsAvailable)

  let deletedText = lineContent.charSubStr(ctx.cursor.column, charsToDelete)

  # One undo takes back the delete and what Insert types.
  let txr = withTransactionForInsert(
    ctx.buffer, "substitute " & $charsToDelete & " char(s)", ctx.cursor
  ):
    let last = BufferPosition(
      line: ctx.cursor.line, column: ctx.cursor.column + charsToDelete - 1
    )
    let delResult = ctx.buffer.deleteRange(ctx.cursor, last)
    if delResult.isErr:
      return err(delResult.error)
  if txr.isErr:
    return err("Failed to begin transaction: " & txr.error)

  # Store in register only after the buffer change succeeded (registers are not
  # covered by the buffer transaction, so a rollback would not undo them)
  storeDeletedText(ctx, deletedText, false)

  # The transaction stays open for what is typed in Insert mode.
  ctx.beginInsert(InsertEntry(kind: ieSubstitute), count)

proc handleToggleCase*(ctx: CommandContext, count: int = 1): Result[(), string] =
  ## Toggle case of character(s) at cursor position (~ command)
  ## Changes uppercase to lowercase and vice versa, then moves cursor right
  ## count: number of characters to toggle (default: 1)

  logDebug("toggle", "handleToggleCase called with count=" & $count)

  # Refused for raw buffers.
  if not ctx.buffer.allowsTextTransforms:
    return err(rawBytesRejection("toggle case"))

  let actualCount = max(1, count)
  let lineContent = ctx.buffer.getLine(ctx.cursor.line)

  # Check if we're at or past the end of the line
  if ctx.cursor.column >= lineContent.charLen:
    return err("Nothing to toggle")

  # Calculate how many characters we can actually toggle
  let charsAvailable = lineContent.charLen - ctx.cursor.column
  let charsToToggle = min(actualCount, charsAvailable)

  # Sliced byte-exactly, so a byte that does not decode keeps the bytes it had.
  let
    target = lineContent.charSubStr(ctx.cursor.column, charsToToggle)
    toggled = target.toggleAsciiCase

  if toggled != target:
    let
      startPos = BufferPosition(line: ctx.cursor.line, column: ctx.cursor.column)
      endPos = BufferPosition(
        line: ctx.cursor.line, column: ctx.cursor.column + charsToToggle - 1
      )
    let txr = withTransaction(ctx.buffer, "toggle " & $charsToToggle & " char(s)"):
      let res =
        ctx.buffer.transformRange(startPos, endPos, "toggle case", toggleAsciiCase)
      if res.isErr:
        return err(res.error)
    if txr.isErr:
      return err(txr.error)

  # Move cursor to the right by the number of characters toggled
  ctx.cursor.column += charsToToggle

  # Keep cursor within line bounds (in Normal mode, cursor can't be on newline)
  let finalLineContent = ctx.buffer.getLine(ctx.cursor.line)
  if ctx.cursor.column >= finalLineContent.charLen:
    ctx.cursor.column = max(0, finalLineContent.charLen - 1)

  # Record this command for repeat (.)
  ctx.recordChange(LastEditCommand(kind: lecToggleCase, toggleCaseCount: charsToToggle))

  return Result[(), string].ok ()

proc handleJoinLines*(ctx: CommandContext, count: int = 1): Result[(), string] =
  ## Join `count` lines, at least two, from the cursor line (J command), and
  ## leave the cursor at the last join, as Vim's nv_join and do_join: a count
  ## past the last line is cut to the lines left, and fails only below three.
  # J is not an operator: on a closed fold it joins from the cursor line, so
  # the range is deliberately not widened.
  var lines = max(2, count)
  let left = ctx.buffer.len - ctx.cursor.line
  if lines > left:
    if lines <= 2:
      return err("No line to join with")
    lines = left
  ctx.cursor = ?ctx.buffer.joinLines(ctx.cursor.line, lines, some(ctx.cursor))
  ctx.state.preferredColumn = -1
  ctx.recordChange(LastEditCommand(kind: lecJoinLines, joinLinesCount: lines))
  return ok(())

proc handleShowCharInfo*(ctx: CommandContext): Result[(), string] =
  ## Show ASCII/Unicode value of character under cursor (ga command)
  ## Displays character info in status message

  logDebug("charinfo", "handleShowCharInfo called")
  let lineContent = ctx.buffer.getLine(ctx.cursor.line)

  # Check if cursor is at valid position
  if ctx.cursor.column >= lineContent.charLen:
    ctx.state.statusMessage = "No character under cursor"
    return Result[(), string].ok ()

  # Get the character at cursor position
  let at = lineContent.charToBytePos(ctx.cursor.column)
  if ctx.cursor.column >= 0 and at < lineContent.len:
    let ch = lineContent.charAtByte(at)[0]
    # An undecodable byte has no code point: show the byte itself, the way
    # vim does, rather than a replacement character's value.
    let
      codepoint = if ch.isInvalidByteRune: ch.invalidByteValue.int32 else: ch.int32
      shown =
        if ch.isInvalidByteRune:
          invalidByteText(ch)
        else:
          "<" & $ch & ">"

    # As Vim's :ascii (without digraphs): ASCII as `<a>  97,  Hex 61,  Octal
    # 141`, anything else as `<日> 26085, Hex 65e5, Octal 62745`, the hex in
    # four digits or eight past U+FFFF and the octal unpadded.
    var octal = ""
    var n = codepoint
    while n > 0 or octal.len == 0:
      octal.insert($(n mod 8))
      n = n div 8
    ctx.state.statusMessage =
      if codepoint < 0x80:
        shown & "  " & $codepoint & ",  Hex " & toHex(codepoint, 2).toLowerAscii &
          ",  Octal " & align(octal, 3, '0')
      else:
        let digits = if codepoint < 0x10000: 4 else: 8
        shown & " " & $codepoint & ", Hex " & toHex(codepoint, digits).toLowerAscii &
          ", Octal " & octal
  else:
    ctx.state.statusMessage = "No character under cursor"

  return Result[(), string].ok ()

proc handleDeleteToEnd*(
    registry: CommandRegistry, ctx: CommandContext, count = 1
): Result[(), string] =
  ## D: delete to the end of the line, or over the count's lines (`2D`), as
  ## `d$` does.
  ctx.startOperator(OpDelete)
  registry.finishOperator(
    ctx, Operand(kind: odMotion, motion: Motion.End, count: count, countGiven: true)
  )

proc handleChangeToEnd*(
    registry: CommandRegistry, ctx: CommandContext, count = 1
): Result[(), string] =
  ## C: change to the end of the line, or over the count's lines (`2C`), as
  ## `c$` does.
  ctx.startOperator(OpChange)
  registry.finishOperator(
    ctx, Operand(kind: odMotion, motion: Motion.End, count: count, countGiven: true)
  )

## Text object command handlers

proc selectWords(
    ctx: CommandContext, kind: TextObjectKind, textObj: PendingTextObject
) =
  ## iw aw iW aW in Visual mode, as Vim's current_word: a selection of one
  ## character takes the object under the cursor, and a wider one grows by the
  ## count toward the cursor. Linewise Visual turns charwise.
  let o = ctx.buffer.currentWord(
    ctx.cursor,
    textObj.count,
    kind,
    textObj.modifier,
    ctx.state.mode,
    some(ctx.state.activeWindow.clampedAnchor),
  )
  if not o.found:
    # The selection keeps what was found before the words ran out.
    ctx.state.selectVisualRange(o.start, o.cursor)
    ctx.state.beep()
  elif ctx.state.mode == EditorMode.VisualLine:
    ctx.state.enterVisual(vskChar, o.start, o.cursor)
  else:
    ctx.state.selectVisualRange(o.start, o.cursor)

proc handleTextObjectInner*(
    ctx: CommandContext, count: int = 1, countGiven = false
): Result[(), string] =
  ## Handle inner text object (iw, i", i(, etc.) or enter Insert mode.
  ## `count` is the [count] prefix; plain `i` types the text that many times.

  # Check if we have a pending operator
  if ctx.state.pendingInput.pendingOperator.isSome:
    # We have a pending operator - set text object modifier
    ctx.state.pendingInput.pendingTextObject = some(
      PendingTextObject(
        modifier: tomInner,
        count: max(1, count),
        countGiven: countGiven,
        typedKeys: ctx.typedKeys,
      )
    )
    return ok(())
  elif isVisualAllMode(ctx.state.mode):
    # In Visual mode - set text object modifier for visual selection
    ctx.state.pendingInput.pendingTextObject = some(
      PendingTextObject(
        modifier: tomInner,
        count: max(1, count),
        countGiven: countGiven,
        typedKeys: ctx.typedKeys,
      )
    )
    return ok(())
  else:
    # No pending operator - enter Insert mode
    return ctx.handleInsertAt(ieInsert, count)

proc handleTextObjectAround*(
    ctx: CommandContext, count: int = 1, countGiven = false
): Result[(), string] =
  ## Handle around text object (aw, a", a(, etc.) or enter Append mode.
  ## `count` is the [count] prefix; plain `a` types the text that many times.

  # Check if we have a pending operator
  if ctx.state.pendingInput.pendingOperator.isSome:
    # We have a pending operator - set text object modifier
    ctx.state.pendingInput.pendingTextObject = some(
      PendingTextObject(
        modifier: tomAround,
        count: max(1, count),
        countGiven: countGiven,
        typedKeys: ctx.typedKeys,
      )
    )
    return ok(())
  elif isVisualAllMode(ctx.state.mode):
    # In Visual mode - set text object modifier for visual selection
    ctx.state.pendingInput.pendingTextObject = some(
      PendingTextObject(
        modifier: tomAround,
        count: max(1, count),
        countGiven: countGiven,
        typedKeys: ctx.typedKeys,
      )
    )
    return ok(())
  else:
    # No pending operator - append after the cursor
    return ctx.handleInsertAt(ieAppend, count)

proc addToNumberAtCursor(ctx: CommandContext, delta: int): Result[(), string] =
  if ctx.cursor.line >= ctx.buffer.len:
    return err("Cursor out of bounds")

  let
    line = ctx.buffer.getLine(ctx.cursor.line)
    startByte = numberStartAt(line, charToBytePos(line, ctx.cursor.column))
    change = addToNumber(line, startByte, line.len, delta)
  if change.isNone:
    # Vim's nv_addsub prepares the redo before looking for a number.
    ctx.recordChange(LastEditCommand(kind: lecAddToNumber, addDelta: delta))
    return err("No number found")

  if change.get.line != line:
    # Undo puts the cursor back where Ctrl-A was typed, as Vim's.
    let txr = withTransaction(ctx.buffer, "add to number", some(ctx.cursor)):
      let replaceResult = ctx.buffer.replaceLine(ctx.cursor.line, change.get.line)
      if replaceResult.isErr:
        return err(replaceResult.error)
    if txr.isErr:
      return err(txr.error)
  ctx.recordChange(LastEditCommand(kind: lecAddToNumber, addDelta: delta))

  # On the last digit, as Vim leaves it.
  ctx.cursor.column = byteToCharPos(change.get.line, change.get.numberEnd - 1)
  return ok(())

proc handleIncrementNumber*(
    ctx: CommandContext, args: seq[string]
): Result[(), string] =
  ## Add [count] to the number at or after cursor (Ctrl-A command), times a
  ## mapping's own amount
  addToNumberAtCursor(ctx, ctx.amountTimesCount(args))

proc handleDecrementNumber*(
    ctx: CommandContext, args: seq[string]
): Result[(), string] =
  ## Subtract [count] from the number at or after cursor (Ctrl-X command),
  ## times a mapping's own amount
  addToNumberAtCursor(ctx, -ctx.amountTimesCount(args))

proc repeatedArea(
    ctx: CommandContext, shape: VisualShape
): Result[tuple[sel: VisualSelection, area: BlockArea], string] =
  ## The area `.` acts on again, as big as `shape` at the cursor, as Vim's
  ## redo_VIsual: closed folds or not, and the area `gv` selects stays.
  if ctx.cursor.line notin 0 ..< ctx.buffer.len:
    return err("Nothing to repeat")
  ok(
    ctx.buffer.repeatedSelection(
      ctx.cursor, shape, ctx.state.tabStop, ctx.state.activeWindow.cursorOnTabEnd
    )
  )

proc repeatVisualInsert(ctx: CommandContext, entry: InsertEntry): Result[(), string] =
  ## `.` of a Visual c, or a Visual-block I or A.
  if ctx.buffer.readOnly:
    return err("Buffer is read-only")
  let (sel, area) = ?ctx.repeatedArea(entry.shape)
  ctx.state.statusMessage = ""
  case entry.kind
  of ieVisualInsert:
    visualToInsertMode(ctx.buffer, ctx.state, sel, area)
  of ieVisualAppend:
    visualBlockAppend(ctx.buffer, ctx.state, sel, area)
  of ieVisualChange:
    if ctx.refusesRegister(sel, area, change = true):
      return ctx.changeRefused(entry, sel.changedBlock(area))
    visualChange(ctx.buffer, ctx.state, sel, area, ctx.register)
  else:
    return err("Not a Visual change: " & $entry.kind)
  if ctx.state.mode != EditorMode.Insert:
    return err(
      if ctx.state.statusMessage.len > 0:
        ctx.state.statusMessage
      else:
        "Nothing to repeat"
    )
  result = ctx.beginInsert(entry, 1)
  if result.isErr:
    ctx.state.editState.visualBlockInsertContext = none(VisualBlockInsertContext)
    ctx.state.mode = EditorMode.Normal

proc registerEditCommands*(registry: CommandRegistry) =
  ## Register all edit-category commands (delete/substitute/paste/yank/operator/text_object/increment).
  # Note: delete.word is now handled by operator+motion system (d+w)
  # The operator.delete handler sets pendingOperator, then Motion.WordForward
  # is executed, and executeOperatorOnRange is called automatically

  registry.register(
    custom("delete.line"),
    "Delete Line",
    "Delete current line(s)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operateOnLines(ctx, OpDelete, ctx.givenCount(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("delete.char"),
    "Delete Character",
    "Delete character(s) at cursor (x command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      let count = ctx.givenCount(args)
      handleDeleteChar(registry, ctx, count),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("delete.char.before"),
    "Delete Character Before",
    "Delete character(s) before cursor (X command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      let count = ctx.givenCount(args)
      handleDeleteCharBefore(ctx, count),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("substitute.char"),
    "Substitute Character",
    "Substitute character(s) at cursor (s command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      let count = ctx.givenCount(args)
      handleSubstituteChar(registry, ctx, count),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("substitute.line"),
    "Substitute Line",
    "Substitute line(s) (S command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operateOnLines(ctx, OpChange, ctx.givenCount(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("toggle.case"),
    "Toggle Case",
    "Toggle case of character(s) at cursor (~ command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      let count = ctx.givenCount(args)
      handleToggleCase(ctx, count),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("yank.line"),
    "Yank Line",
    "Yank (copy) current line(s) to the selected register",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operateOnLines(ctx, OpYank, ctx.givenCount(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("paste.after"),
    "Paste After",
    "Paste clipboard content after cursor (p command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handlePut(ctx, ctx.givenCount(args), forward = true),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("paste.before"),
    "Paste Before",
    "Paste clipboard content before cursor (P command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handlePut(ctx, ctx.givenCount(args), forward = false),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("paste.after.end"),
    "Paste After End",
    "Paste clipboard content after cursor and leave cursor after pasted text (gp)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handlePut(ctx, ctx.givenCount(args), forward = true, cursorEnd = true),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("paste.before.end"),
    "Paste Before End",
    "Paste clipboard content before cursor and leave cursor after pasted text (gP)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handlePut(ctx, ctx.givenCount(args), forward = false, cursorEnd = true),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("indent.line"),
    "Indent Line",
    "Indent current line (>> command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      # Count is a line count, like vim's [count]>>
      registry.operateOnLines(ctx, OpIndent, ctx.givenCount(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("dedent.line"),
    "Dedent Line",
    "Dedent current line (<< command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operateOnLines(ctx, OpOutdent, ctx.givenCount(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("autoindent.line"),
    "Auto Indent Line",
    "Auto indent current line to match previous line (== command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      let currentLine = ctx.cursor.line

      # Can't auto indent first line or empty line
      if currentLine == 0:
        return Result[(), string].ok ()

      let lineContent = ctx.buffer.getLine(currentLine)
      if lineContent.len == 0:
        return Result[(), string].ok ()

      # Get previous line indent (leading spaces and tabs)
      let prevLine = ctx.buffer.getLine(currentLine - 1)
      var prevIndent = 0
      for i in 0 ..< prevLine.len:
        if prevLine[i] == ' ' or prevLine[i] == '\t':
          inc prevIndent
        else:
          break

      # Count current line's leading whitespace
      var currentIndent = 0
      for i in 0 ..< lineContent.len:
        if lineContent[i] == ' ' or lineContent[i] == '\t':
          inc currentIndent
        else:
          break

      # No change needed if the indents are identical (compare the whitespace
      # itself, so "\t\t" vs "  " counts as a change)
      if prevLine[0 ..< prevIndent] == lineContent[0 ..< currentIndent]:
        return Result[(), string].ok ()

      # Rebuild the line with the previous line's indent (copied verbatim to
      # keep tabs) in front of the current line's non-whitespace content.
      let newIndent = prevLine[0 ..< prevIndent]
      let reindent = proc(text: string): string =
        newIndent & text[min(currentIndent, text.len) ..^ 1]

      let lineStart = BufferPosition(line: currentLine, column: 0)
      let lineEnd = BufferPosition(line: currentLine, column: lineContent.charLen - 1)

      let txr = withTransaction(ctx.buffer, "auto indent line"):
        let res = ctx.buffer.transformRange(lineStart, lineEnd, "auto indent", reindent)
        if res.isErr:
          return err(res.error)
      if txr.isErr:
        return err(txr.error)

      # Move cursor to first non-blank character
      ctx.cursor.column = prevIndent

      return Result[(), string].ok (),
    0,
    0, # No arguments
  )

  registry.register(
    custom("join.lines"),
    "Join Lines",
    "Join count lines, at least two, from the current line (J command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      let count = ctx.givenCount(args)
      handleJoinLines(ctx, count),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("show.char.info"),
    "Show Character Info",
    "Show ASCII/Unicode value of character under cursor (ga command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleShowCharInfo(ctx),
    0,
    0, # No arguments
  )

  # Note: change.word is now handled by operator+motion system (c+w)
  # The operator.change handler sets pendingOperator, then Motion.WordForward
  # is executed, and executeOperatorOnRange is called automatically

  # Undo/Redo commands
  proc clampCursorToBuffer(ctx: CommandContext) =
    ## Clamp cursor position to valid buffer range (delegates to CursorManager)
    let mgr = ctx.motionController.cursorManager
    let pos = CursorPosition(y: ctx.cursor.line, x: ctx.cursor.column)
    let clamped = mgr.clampPosition(pos, ctx.buffer)
    ctx.cursor = BufferPosition(line: clamped.y, column: clamped.x)

  registry.register(
    builtin(bcEditUndo),
    "Undo",
    "Undo the last change(s)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      let r = ctx.buffer.undo(ctx.givenCount(args))
      if r.isErr:
        return err(r.error)

      ctx.cursor = r.value
      ctx.cursor.line = min(ctx.cursor.line, max(0, ctx.buffer.len - 1))
      ctx.state.openCursorFolds()
      clampCursorToBuffer(ctx)

      return Result[(), string].ok (),
    0,
    1, # A mapping's own count
  )

  registry.register(
    builtin(bcEditRedo),
    "Redo",
    "Redo the last undone change(s)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      let r = ctx.buffer.redo(ctx.givenCount(args))
      if r.isErr:
        return err(r.error)

      ctx.cursor = r.value
      ctx.cursor.line = min(ctx.cursor.line, max(0, ctx.buffer.len - 1))
      ctx.state.openCursorFolds()
      clampCursorToBuffer(ctx)

      return Result[(), string].ok (),
    0,
    1, # A mapping's own count
  )

  # Increment/Decrement number commands
  registry.register(
    builtin(bcEditIncrementNumber),
    "Increment Number",
    "Add [count] times the argument (1 if none) to the number at or after cursor (Ctrl-A)",
    handleIncrementNumber,
    0,
    1, # A mapping's own amount
  )

  registry.register(
    builtin(bcEditDecrementNumber),
    "Decrement Number",
    "Subtract [count] times the argument (1 if none) from the number at or after cursor (Ctrl-X)",
    handleDecrementNumber,
    0,
    1, # A mapping's own amount
  )

  registry.register(
    custom("edit.end.command"),
    "End Command",
    "End the command being built, Visual and Ctrl-o (Ctrl-\\ Ctrl-N)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      if ctx.state.mode.isVisualAllMode:
        ctx.state.leaveVisual()
      # Vim's nv_normal clears restart_edit: Ctrl-o does not bring Insert back.
      ctx.state.insertResume = irNone
      ok(()),
    0,
    0,
  )

  registry.register(
    custom("view.redraw"),
    "Redraw",
    "Clear and redraw the screen (Ctrl-L)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      ctx.state.requestRepaint()
      ok(()),
    0,
    0,
  )

  # Repeat last change command (.)
  registry.register(
    custom("edit.repeat"),
    "Repeat Last Change",
    "Repeat the last change command (. command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      # Check if we have a last edit command
      if ctx.state.editState.lastEditCommand.isNone:
        return err("No previous change to repeat")

      var lastCmd = ctx.state.editState.lastEditCommand.get
      # The change goes to the register it used again, a numbered one counting
      # up (`"1p..` puts "1, "2, "3), as Vim's. One that used none takes the
      # register named before `.` and keeps it for the next `.`.
      if lastCmd.register.isSome:
        var name = lastCmd.register.get
        if name in '1' .. '8':
          name = succ(name)
        ctx.register = some(name)
      lastCmd.register = ctx.register
      # A count given to `.` replaces the change's own, and the next `.` keeps
      # it: `dw` then `3.` is `3dw`. A mapping's own count
      # (`repeat-last-change 3`) is used over a typed one. An Insert change
      # takes it below.
      let typedCount = ctx.givenCount(args, default = 0)
      if typedCount > 0:
        case lastCmd.kind
        of lecOperatorMotion:
          lastCmd.operand.count = typedCount
          lastCmd.operand.countGiven = true
        of lecReplaceChar:
          lastCmd.replaceCount = typedCount
        of lecDeleteChar:
          lastCmd.deleteCount = typedCount
        of lecPaste:
          lastCmd.pasteCount = typedCount
        of lecToggleCase:
          lastCmd.toggleCaseCount = typedCount
        of lecJoinLines:
          lastCmd.joinLinesCount = typedCount
        of lecAddToNumber:
          lastCmd.addDelta =
            if lastCmd.addDelta < 0:
              -typedCount
            else:
              typedCount
        of lecInsert, lecVisualReplace, lecVisualOperator:
          discard
      ctx.state.editState.lastEditCommand = some(lastCmd)

      case lastCmd.kind
      of lecOperatorMotion:
        # The operator acts again over what its operand finds from here (`dw`,
        # `diw`, `dn` then `.`).
        return registry.repeatOperator(ctx, lastCmd.operator, lastCmd.operand)
      of lecDeleteChar:
        # Repeat character deletion (x or X)
        if lastCmd.deleteForward:
          # x command - delete forward
          return handleDeleteChar(registry, ctx, lastCmd.deleteCount)
        else:
          # X command - delete backward
          return handleDeleteCharBefore(ctx, lastCmd.deleteCount)
      of lecPaste:
        return handlePut(
          ctx, lastCmd.pasteCount, not lastCmd.pasteBefore, lastCmd.pasteCursorAfter
        )
      of lecToggleCase:
        # Repeat toggle case (~)
        return handleToggleCase(ctx, lastCmd.toggleCaseCount)
      of lecInsert:
        # The command that entered Insert runs again, with the count given to
        # `.`, and the caller types the record after it.
        let record = ctx.state.editState.insertRecord
        let count = if typedCount > 0: typedCount else: record.count
        case record.entry.kind
        of ieInsert, ieAppend, ieAppendEnd, ieInsertNonBlank, ieOpenBelow, ieOpenAbove:
          return ctx.handleInsertAt(record.entry.kind, count)
        of ieSubstitute:
          return handleSubstituteChar(registry, ctx, count)
        of ieChange:
          var operand = record.entry.operand
          if typedCount > 0:
            operand.count = count
            operand.countGiven = true
          return registry.repeatOperator(ctx, OpChange, operand)
        of ieVisualChange, ieVisualInsert, ieVisualAppend:
          return ctx.repeatVisualInsert(record.entry)
      of lecVisualOperator:
        let (sel, area) = ?ctx.repeatedArea(lastCmd.visualShape)
        if lastCmd.visualOperator == voDelete and ctx.refusesRegister(sel, area):
          return ok(())
        # With the count the operator had.
        return runVisualOperator(
          ctx.buffer, ctx.state, lastCmd.visualOperator, sel, area, lastCmd.visualCount,
          ctx.register,
        )
      of lecVisualReplace:
        let (sel, area) = ctx.repeatedArea(lastCmd.visualReplaceShape).valueOr:
          return err("Nothing to replace")
        try:
          return
            visualReplace(ctx.buffer, ctx.state, sel, area, lastCmd.visualReplaceChar)
        except TransactionRollbackError as exc:
          return err(exc.msg & " (buffer state may be inconsistent)")
      of lecReplaceChar:
        return ctx.replaceChars(lastCmd.replaceChar, lastCmd.replaceCount)
      of lecJoinLines:
        # Repeat join lines (J command)
        return handleJoinLines(ctx, lastCmd.joinLinesCount)
      of lecAddToNumber:
        return addToNumberAtCursor(ctx, lastCmd.addDelta),
    0,
    1, # A mapping's own count
  )

  # Operator commands (d, c, y) - these wait for motion/text object
  registry.register(
    custom("operator.delete"),
    "Delete Operator",
    "Delete operator - waits for motion (d2w, d$, etc.) or dd for line",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operatorKey(ctx, OpDelete, ctx.givenCount(args), ctx.countGiven(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("operator.change"),
    "Change Operator",
    "Change operator - waits for motion (c2w, c$, etc.) or cc for line",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operatorKey(ctx, OpChange, ctx.givenCount(args), ctx.countGiven(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("operator.yank"),
    "Yank Operator",
    "Yank operator - waits for motion (y2w, y$, etc.) or yy for line",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operatorKey(ctx, OpYank, ctx.givenCount(args), ctx.countGiven(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("operator.indent"),
    "Indent Operator",
    "Indent operator - waits for motion (>w, >$, etc.) or >> for line",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operatorKey(ctx, OpIndent, ctx.givenCount(args), ctx.countGiven(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("operator.outdent"),
    "Outdent Operator",
    "Outdent operator - waits for motion (<w, <$, etc.) or << for line",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operatorKey(ctx, OpOutdent, ctx.givenCount(args), ctx.countGiven(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("operator.lowercase"),
    "Lowercase Operator",
    "Lowercase operator - waits for motion (guw, gu$, etc.)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operatorKey(ctx, OpLowerCase, ctx.givenCount(args), ctx.countGiven(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("operator.uppercase"),
    "Uppercase Operator",
    "Uppercase operator - waits for motion (gUw, gU$, etc.)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operatorKey(ctx, OpUpperCase, ctx.givenCount(args), ctx.countGiven(args)),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("operator.togglecase"),
    "Toggle Case Operator",
    "Toggle case operator - waits for motion (g~w, g~$, etc.)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.operatorKey(ctx, OpSwapCase, ctx.givenCount(args), ctx.countGiven(args)),
    0,
    1, # A mapping's own count
  )

  # D - Delete to end of line (equivalent to d$)
  registry.register(
    custom("operator.delete.to.end"),
    "Delete To End Of Line",
    "Delete from cursor to end of line (D command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.handleDeleteToEnd(ctx, ctx.givenCount(args)),
    0,
    1,
  )

  # C - Change to end of line (equivalent to c$)
  registry.register(
    custom("operator.change.to.end"),
    "Change To End Of Line",
    "Change from cursor to end of line (C command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      registry.handleChangeToEnd(ctx, ctx.givenCount(args)),
    0,
    1,
  )

  # Text object commands (i, a) - wait for text object kind
  registry.register(
    custom("textobject.inner"),
    "Inner Text Object",
    "Select inner text object (iw, i\", i(, etc.) or enter Insert mode",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      # Plain `i` replays the count; as a text object it is the object's
      # count (`v2iw`, `d2i(`).
      handleTextObjectInner(
        ctx, ctx.givenCount(args), countGiven = ctx.countGiven(args)
      ),
    0,
    1,
  )

  registry.register(
    custom("textobject.around"),
    "Around Text Object",
    "Select around text object (aw, a\", a(, etc.) or enter Append mode",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleTextObjectAround(
        ctx, ctx.givenCount(args), countGiven = ctx.countGiven(args)
      ),
    0,
    1,
  )

  # Text object kind commands (w, ", (, etc.)
  proc registerTextObjectKind(
      reg: CommandRegistry, id: string, name: string, desc: string, kind: TextObjectKind
  ) =
    reg.register(
      custom(id),
      name,
      desc,
      proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
        # Check if we have a pending text object modifier
        if ctx.state.pendingInput.pendingTextObject.isNone:
          # No text object modifier - ignore this key press
          # (In the future, we should fallback to the key's normal function)
          return ok(())

        let textObj = ctx.state.pendingInput.pendingTextObject.get
        let op = ctx.state.pendingInput.pendingOperator
        if op.isSome:
          return reg.finishOperator(
            ctx,
            Operand(
              count: op.get.operandCount(textObj.count),
              countGiven: op.get.countGiven or textObj.countGiven,
              kind: odTextObject,
              textObjectModifier: textObj.modifier,
              textObjectKind: kind,
            ),
          )
        ctx.state.pendingInput.pendingTextObject = none(PendingTextObject)

        if isVisualAllMode(ctx.state.mode) and kind in {toWord, toWideWord}:
          ctx.selectWords(kind, textObj)
          return ok(())

        let rangeResult = calculateTextObjectRange(
          ctx.buffer, ctx.cursor, kind, textObj.modifier, textObj.count
        )
        if rangeResult.isErr:
          return err(rangeResult.error)
        let toRange = rangeResult.value

        if isVisualAllMode(ctx.state.mode):
          if toRange.isEmpty:
            # Empty object (e.g. vit on <a></a>): nothing to select, so leave
            # the current selection untouched like vim.
            return ok(())
          # In Visual mode - update selection to text object range
          ctx.state.selectVisualRange(toRange.start, toRange.lastCell(ctx.buffer))
          return ok(())
        else:
          return err("Text objects require an operator or Visual mode"),
      0,
      0,
    )

  # Register text object kinds
  registerTextObjectKind(
    registry, "textobject.word", "Word Text Object", "Word text object (iw/aw)", toWord
  )
  registerTextObjectKind(
    registry, "textobject.wideword", "WORD Text Object",
    "WORD text object - space-separated (iW/aW)", toWideWord,
  )
  registerTextObjectKind(
    registry, "textobject.quote.double", "Double Quote Text Object",
    "Double-quoted string (i\"/a\")", toQuotedDouble,
  )
  registerTextObjectKind(
    registry, "textobject.quote.single", "Single Quote Text Object",
    "Single-quoted string (i'/a')", toQuotedSingle,
  )
  registerTextObjectKind(
    registry, "textobject.quote.backtick", "Backtick Text Object",
    "Backtick string (i`/a`)", toQuotedBacktick,
  )
  registerTextObjectKind(
    registry, "textobject.paren", "Parenthesis Text Object", "Parentheses (i(/a()",
    toParenthesis,
  )
  registerTextObjectKind(
    registry, "textobject.bracket", "Bracket Text Object", "Square brackets (i[/a[)",
    toBracket,
  )
  registerTextObjectKind(
    registry, "textobject.brace", "Brace Text Object", "Curly braces (i{/a{)", toBrace
  )
  registerTextObjectKind(
    registry, "textobject.angle", "Angle Bracket Text Object", "Angle brackets (i</a<)",
    toAngleBracket,
  )
  registerTextObjectKind(
    registry, "textobject.tag", "Tag Text Object", "HTML/XML tag (it/at)", toTag
  )
  registerTextObjectKind(
    registry, "textobject.sentence", "Sentence Text Object", "Sentence (is/as)",
    toSentence,
  )
  registerTextObjectKind(
    registry, "textobject.paragraph", "Paragraph Text Object", "Paragraph (ip/ap)",
    toParagraph,
  )
