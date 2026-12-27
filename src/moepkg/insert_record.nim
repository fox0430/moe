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

## The record of an Insert session that `.`, `[count]i` and Ctrl-A type again:
## the command that entered Insert, its count and what was typed. A key that
## changed the text goes on it; one that only moved the cursor ends it, as Vim's
## arrow keys do, and takes the untouched auto-indent with it.

import std/[options, strutils]

import pkg/results

import types, buffer, unicode_utils

const NoInsertedText* = "E29: No inserted text yet" ## Vim's, before any Insert

proc repeatsTyped*(entry: InsertEntry): bool =
  ## Whether the entry's count types the text again (`3ifoo`, `2o`) rather than
  ## going to the command (`3s`, `3cw`).
  entry.kind in
    {ieInsert, ieAppend, ieAppendEnd, ieInsertNonBlank, ieOpenBelow, ieOpenAbove}

proc settleTyping*(state: EditorState) =
  ## Note where the last judged key left the cursor and the text, so the next
  ## key can tell whether anything else moved them (a click, a server edit).
  ## Ctrl-W and Ctrl-U stop where the typed text starts again, unless a move
  ## kept where they stopped.
  let buffer = state.activeWindow.buffer
  state.editState.typing.lastCursor = state.cursor
  state.editState.typing.lastVersion = if buffer.isNil: 0 else: buffer.contentVersion
  if not state.insertStart.keepStop:
    state.insertStart.stop = state.insertStart.at

proc keepTypingOver*(state: EditorState, buffer: TextBuffer, before: int) =
  ## The editor's own edit took `buffer` from the contentVersion `before` to
  ## the one it has: it is no typing and no outside change, so what was noted of
  ## the text as it was still holds. Where typing starts comes back onto a line
  ## the edit shortened.
  if buffer != state.activeWindow.buffer:
    return
  let now = buffer.contentVersion
  if state.editState.typing.lastVersion == before:
    state.editState.typing.lastVersion = now
  if state.editState.autoIndentedLine.isSome and
      state.editState.autoIndentedLine.get.version == before:
    state.editState.autoIndentedLine.get.version = now
  template ontoText(pos: var BufferPosition) =
    if pos.line in 0 ..< buffer.len:
      pos.column = min(pos.column, buffer.getLineLen(pos.line))

  state.insertStart.at.ontoText
  state.insertStart.stop.ontoText

proc stopArrow*(state: EditorState, at: BufferPosition) =
  ## A change at `at` after the cursor moved starts the typed text there, as
  ## Vim's stop_arrow does. Moved right of where Ctrl-W and Ctrl-U stop, once
  ## something was changed, they keep stopping there.
  if state.insertStart.moved:
    state.insertStart.moved = false
    state.insertStart.at = at
    if at.column > state.insertStart.stop.column and state.insertStart.changed:
      state.insertStart.keepStop = true
  state.insertStart.changed = true

proc resumeTyping*(state: EditorState, at: BufferPosition) =
  ## Typing starts at `at` again after a Ctrl-o command, as Vim's edit() with
  ## restart_edit: the resume counts as a cursor move (arrow_used).
  state.insertStart = InsertStart(at: at, stop: at, moved: true)

proc keepChangeBefore(state: EditorState) =
  ## Keep what `.` repeats as the change before the record that starts now.
  state.editState.changeBefore =
    (state.editState.lastEditCommand, state.editState.insertRecord)

proc swapChangeBefore*(state: EditorState) =
  ## Trade what `.` repeats for the change before it and back, which `.` typed
  ## during the Ctrl-o pause reads.
  swap(state.editState.lastEditCommand, state.editState.changeBefore.command)
  swap(state.editState.insertRecord, state.editState.changeBefore.record)

proc startInsertRecord*(
    state: EditorState, entry: InsertEntry, count: int, register = none(char)
) =
  ## Begin recording the Insert session `entry` starts. Call once the command
  ## has moved the cursor and made its own edits.
  let count = max(1, count)
  state.keepChangeBefore()
  state.editState.insertRecord = InsertRecord(entry: entry, count: count)
  let repeats =
    if entry.repeatsTyped:
      count - 1
    else:
      0
  let buffer = state.activeWindow.buffer
  state.editState.typing = InsertTyping(
    open: true,
    repeatsLeft: repeats,
    linesBelow:
      if buffer.isNil:
        0
      else:
        buffer.len - 1 - state.cursor.line,
  )
  state.settleTyping()
  state.editState.lastEditCommand =
    some(LastEditCommand(kind: lecInsert, register: register))

proc closeInsertRecord*(state: EditorState) =
  ## End what the session adds to the record: Ctrl-A types it from now on and
  ## Escape no longer types it again. What Replace typed ends the same way.
  if state.editState.typing.open:
    state.editState.typing.open = false
    state.editState.lastInserted = some(state.editState.insertRecord.typed)
  if state.editState.replaceTyped.isSome:
    state.editState.lastInserted = move state.editState.replaceTyped
    state.editState.replaceTyped = none(seq[TypedInput])
  state.editState.typing.repeatsLeft = 0

proc startReplaceRecord*(state: EditorState) =
  ## Begin noting what Replace types, the last inserted text once it ends.
  state.editState.replaceTyped = some(newSeq[TypedInput]())
  state.settleTyping()

proc noteReplaced(state: EditorState, typed: TypedInput) =
  if state.editState.replaceTyped.isNone:
    state.editState.replaceTyped = some(newSeq[TypedInput]())
  state.editState.replaceTyped.get.add typed

proc endInsertRecord*(state: EditorState) =
  state.closeInsertRecord()
  state.editState.typing.repeating = false

proc dropInsertRecord*(state: EditorState) =
  ## Take back the record a command just opened when nothing will be typed in
  ## it: the last inserted text stays, and `.` repeats the change before.
  if not state.editState.typing.open or state.editState.insertRecord.typed.len > 0:
    return
  state.editState.typing.open = false
  state.editState.typing.repeatsLeft = 0
  state.editState.lastEditCommand = state.editState.changeBefore.command
  state.editState.insertRecord = state.editState.changeBefore.record

proc addTyped(record: var InsertRecord, typed: TypedInput) =
  ## Add `typed` to the record. Text that replaces the whole of the text put in
  ## just before it (a completion cycled through) takes its place, so `.` types
  ## only the last.
  if typed.kind == tiText and record.typed.len == 0 and typed.text.len == 0 and
      not typed.isBackspace:
    return
  if typed.kind == tiText and record.typed.len > 0:
    let last = record.typed[^1]
    if last.kind == tiText and last.cursorAt == last.text.charLen and
        typed.removeBefore >= last.cursorAt:
      record.typed[^1] = TypedInput(
        kind: tiText,
        removeBefore: last.removeBefore + typed.removeBefore - last.cursorAt,
        removeAfter: last.removeAfter + typed.removeAfter,
        isBackspace: last.isBackspace or typed.isBackspace,
        text: typed.text,
        cursorAt: typed.cursorAt,
        foldJoin: typed.foldJoin,
      )
      return
  record.typed.add typed

proc openTypedRecord(state: EditorState) =
  ## Start recording what is typed as a plain insert when nothing is being
  ## recorded.
  if not state.editState.typing.open:
    state.keepChangeBefore()
    state.editState.insertRecord =
      InsertRecord(entry: InsertEntry(kind: ieInsert), count: 1)
    state.editState.typing.open = true
    state.editState.lastEditCommand = some(LastEditCommand(kind: lecInsert))

proc noteTyped*(state: EditorState, typed: openArray[TypedInput], at: BufferPosition) =
  ## Add what a key typed at `at`, as a plain insert when nothing is being
  ## recorded. The count's repeats type what is recorded already.
  if state.editState.typing.repeating:
    return
  state.stopArrow(at)
  state.openTypedRecord()
  for t in typed:
    state.editState.insertRecord.addTyped(t)

proc noteReindent*(state: EditorState) =
  ## Add that the closer just typed has its indent judged again. The judgement
  ## changes nothing by itself: a reindent it makes moved where typing starts
  ## already.
  if state.editState.typing.repeating:
    return
  state.openTypedRecord()
  state.editState.insertRecord.addTyped(TypedInput(kind: tiReindent))

proc noteRight*(state: EditorState) =
  ## Add a step right that stays in the typing, as Vim's <C-g>U<Right>: it is
  ## no change and no move, so where typing starts stays put. After a move it
  ## is not added, as the change that follows starts the typing anew. With no
  ## record open (after a forced Insert boundary) it starts one as noteTyped
  ## does, as Vim's `i` takes over `.` even when nothing is typed.
  if state.editState.typing.repeating or state.insertStart.moved:
    return
  state.openTypedRecord()
  state.editState.insertRecord.addTyped(TypedInput(kind: tiRight))

proc untouchedAutoIndent*(buffer: TextBuffer, state: EditorState): Option[int] =
  ## The line Insert indented, while nothing has changed the buffer since. Text
  ## Enter carried down may follow the indent. Typing there keeps the indent,
  ## even when deleted again.
  let marked = state.editState.autoIndentedLine
  if marked.isSome and marked.get.version == buffer.contentVersion and
      marked.get.line < buffer.len:
    some(marked.get.line)
  else:
    none(int)

proc clearUntouchedAutoIndent*(buffer: TextBuffer, line: int): Result[bool, string] =
  ## Take the untouched auto-indent off `line` as Vim's stop_insert does: only
  ## when nothing follows it, so text Enter carried down keeps it. True when
  ## it came off.
  let text = buffer.getLine(line)
  if text.len == 0 or not text.allCharsInSet({' ', '\t'}):
    return ok(false)
  # Vim's stop_insert opens no fold.
  let anchor = buffer.editAnchor
  let cleared = buffer.replaceLine(line, "")
  buffer.editAnchor = anchor
  if cleared.isErr:
    return err(cleared.error)
  ok(true)

proc noteMove(state: EditorState) =
  ## The cursor moved without typing: the record ends, and the auto-indent
  ## nothing was typed after comes off the line if the cursor left it. What is
  ## typed next saves rows of its own for undo. That is settled here, not in
  ## stopArrow, which can run after the edit.
  state.closeInsertRecord()
  state.insertStart.moved = true
  let buffer = state.activeWindow.buffer
  if not buffer.isNil:
    buffer.settleRows()
    let untouched = buffer.untouchedAutoIndent(state)
    if untouched.isSome and untouched.get != state.cursor.line:
      let cleared = buffer.clearUntouchedAutoIndent(untouched.get)
      if cleared.isErr:
        state.statusMessage = cleared.error
  state.editState.autoIndentedLine = none(AutoIndentedLine)

proc noteOutsideChange*(state: EditorState) =
  ## End the record when something other than the keys moved the cursor or the
  ## text since the last key (a click, a server edit).
  let
    typing = state.editState.typing
    buffer = state.activeWindow.buffer
  if not typing.repeating and (
    state.cursor != typing.lastCursor or
    (not buffer.isNil and buffer.contentVersion != typing.lastVersion)
  ):
    state.noteMove()

proc noteKey*(
    state: EditorState,
    buffer: TextBuffer,
    key: KeyCombo,
    typedBefore: openArray[TypedInput],
    keyConsumed, moves: bool,
    cursorBefore: BufferPosition,
    versionBefore: int,
) =
  ## Record what a key did: what it typed, the key itself when it changed the
  ## text, or the end of the record when it only moved the cursor.
  if state.editState.typing.repeating:
    return
  if typedBefore.len > 0:
    for typed in typedBefore:
      case typed.kind
      of tiRight:
        state.noteRight()
      of tiReindent:
        state.noteReindent()
      else:
        state.noteTyped([typed], cursorBefore)
    if not keyConsumed:
      state.noteTyped([TypedInput(kind: tiKey, key: key)], cursorBefore)
  elif buffer.contentVersion != versionBefore:
    state.noteTyped([TypedInput(kind: tiKey, key: key)], cursorBefore)
  elif moves or state.cursor != cursorBefore:
    state.noteMove()

proc noteReplaceKey*(
    state: EditorState,
    buffer: TextBuffer,
    key: KeyCombo,
    reindents, moves: bool,
    cursorBefore: BufferPosition,
    versionBefore: int,
) =
  ## Note what a key did in Replace, not the key, which Insert would pair or
  ## delete a pair for when it is typed again. `reindents` if the character may
  ## change the line's indent there. A Backspace counts even where it only
  ## moved the cursor, as in Vim.
  let
    edits = buffer.contentVersion != versionBefore
    erases = key.isSpecial and key.special == skBackspace
  if edits or (erases and state.cursor != cursorBefore):
    if erases:
      state.noteReplaced(TypedInput(kind: tiText, removeBefore: 1, isBackspace: true))
    elif key.isSpecial:
      state.noteReplaced(TypedInput(kind: tiKey, key: key))
    else:
      state.noteReplaced(
        TypedInput(kind: tiText, text: key.char, cursorAt: key.char.charLen)
      )
      if reindents:
        state.noteReplaced(TypedInput(kind: tiReindent))
  elif moves or state.cursor != cursorBefore:
    state.noteMove()
  state.settleTyping()

proc noteTypedText*(
    state: EditorState, text: string, at: BufferPosition, foldJoin: FoldJoin
) =
  state.noteTyped(
    [TypedInput(kind: tiText, text: text, cursorAt: text.charLen, foldJoin: foldJoin)],
    at,
  )
  state.settleTyping()
