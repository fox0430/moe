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

## i, a, A, I, o and O, and the Insert session every one of them starts.

import std/options

import pkg/results

import ../[types, modes, insert_record, unicode_utils]
import ../buffer/[core, fold]
import ../command_handlers/insert_commands

import core, operator_engine

proc enterInsert*(ctx: CommandContext, entry: InsertEntry, count: int) =
  ## Enter Insert for `entry` once its command has made its own edits, and
  ## record what is typed for `.`.
  ctx.state.mode = EditorMode.Insert
  # As in Vim, the mode message replaces what a mapping showed before it.
  ctx.state.statusMessage = ""
  if entry.kind in {ieOpenBelow, ieOpenAbove}:
    # The typed text starts at the line start, indent and all, as Vim's edit()
    # with startln.
    ctx.state.insertStart.at.column = 0
    ctx.state.insertStart.stop.column = 0
  ctx.state.startInsertRecord(entry, count, ctx.register)

proc beginInsert*(
    ctx: CommandContext, entry: InsertEntry, count: int
): Result[(), string] =
  ## Enter Insert at the cursor for `entry`.
  let begun = beginInsertModeSession(ctx.buffer, ctx.state)
  if begun.isErr:
    return err("Failed to begin transaction: " & begun.error)
  ctx.enterInsert(entry, count)
  ok(())

proc changedBlock*(sel: VisualSelection, area: BlockArea): Option[BlockArea] =
  ## The block a change of `sel` is over, none when it is not blockwise.
  if sel.kind == vskBlock:
    some(area)
  else:
    none(BlockArea)

proc changeRefused*(
    ctx: CommandContext, entry: InsertEntry, changed = none(BlockArea)
): Result[(), string] =
  ## Go on into Insert for a change whose register refused the delete, as
  ## Vim's op_change after op_delete: nothing goes, and typing starts at the
  ## cursor, where the operator put it. What is typed still goes on every line
  ## of the block `changed`.
  if ctx.buffer.readOnly:
    return err("Buffer is read-only")
  result = ctx.beginInsert(entry, 1)
  if result.isOk and changed.isSome:
    ctx.state.editState.visualBlockInsertContext = some(
      VisualBlockInsertContext(
        kind: vbiChange,
        area: changed.get,
        insertColumn: ctx.cursor.column,
        lineBefore: ctx.buffer.getLine(ctx.cursor.line),
      )
    )

proc handleInsertAt*(
    ctx: CommandContext, kind: InsertEntryKind, count = 1
): Result[(), string] =
  ## Move the cursor where typing goes and enter Insert; the count types the
  ## text that many times (`3ifoo`, `2o`).
  if ctx.buffer.readOnly:
    ctx.state.statusMessage = "Buffer is read-only"
    return ok(())
  let line = ctx.buffer.getLine(ctx.cursor.line)
  case kind
  of ieInsert:
    discard
  of ieAppend:
    ctx.buffer.stepToAppend(ctx.state)
  of ieAppendEnd:
    ctx.cursor.column = line.charLen
  of ieInsertNonBlank:
    ctx.cursor.column = getLineIndent(line).len
  of ieOpenBelow, ieOpenAbove:
    let before = ctx.cursor
    ctx.cursor.line =
      if kind == ieOpenBelow:
        ctx.buffer.foldEnd(ctx.cursor.line)
      else:
        ctx.buffer.foldStart(ctx.cursor.line)
    let begun = beginInsertModeSession(ctx.buffer, ctx.state)
    if begun.isErr:
      ctx.cursor = before
      return err("Failed to begin transaction: " & begun.error)
    let opened =
      if kind == ieOpenBelow:
        insertLineBelow(ctx.buffer, ctx.state)
      else:
        insertLineAbove(ctx.buffer, ctx.state)
    if opened.isErr:
      ctx.cursor = before
      if begun.get:
        return rollbackAndPropagate(ctx, opened.error)
      return err(opened.error)
    # The session began before the line went in, so the line is part of it.
    ctx.enterInsert(InsertEntry(kind: kind), count)
    return ok(())
  of ieSubstitute, ieChange, ieVisualChange, ieVisualInsert, ieVisualAppend:
    return err("Not an insert command: " & $kind)
  ctx.beginInsert(InsertEntry(kind: kind), count)

proc putInserted*(
    ctx: CommandContext, forward: bool, count: int, cursorEnd = false
): Result[(), string] =
  ## `".p` and `".P`: type the last inserted text again `count` times after the
  ## cursor or before it, as Vim's stuff_inserted. `gp` and `gP` step past it
  ## after, unless the line had no character under the cursor.
  if ctx.state.editState.lastInserted.isNone:
    return err(NoInsertedText)
  let underCursor = ctx.cursor.column < ctx.buffer.getLine(ctx.cursor.line).charLen
  # The Insert is a plain `a` or `i`, which `.` repeats with no register.
  ctx.register = none(char)
  let entered = ctx.handleInsertAt(if forward: ieAppend else: ieInsert)
  if entered.isErr:
    return entered
  if ctx.state.mode != EditorMode.Insert:
    return ok(())
  ctx.state.stuffedInserts = max(1, count)
  if cursorEnd and underCursor:
    ctx.state.stuffedKeys.add (KeyCombo(isSpecial: false, char: "l"), false)
  ok(())
