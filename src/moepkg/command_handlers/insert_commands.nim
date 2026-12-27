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

## Insert mode command implementations
##
## This module provides Insert mode specific command implementations
## that are independent of CommandContext for better testability

import std/[options, strutils, unicode]

import pkg/results

import
  ../[
    cursor_util, types, modes, unicode_utils, char_class, insert_record, render_utils,
    wanted_column,
  ]
import ../buffer/[core, edit, undo]
import ../fold_open
import ../syntax/tokenizer
import smart_indent, line_indent

proc beginInsertModeSession*(
    buffer: TextBuffer, state: EditorState
): Result[bool, string] =
  ## Begin the transaction an Insert session types into, true when it begins
  ## here: an open one belongs to an entry command that edited first (`cw`).
  if buffer.inTransaction:
    return ok(false)
  let begun =
    buffer.beginTransaction("Insert mode edit", cursorPos = some(state.cursor))
  if begun.isErr:
    return err(begun.error)
  ok(true)

proc beginReplaceModeSession*(
    buffer: TextBuffer, state: EditorState
): Result[(), string] =
  ## Begin the transaction a Replace session types into. An open one, which a
  ## failed commit left, carries on.
  if buffer.inTransaction:
    return ok(())
  buffer.beginTransaction("Replace mode edit", cursorPos = some(state.cursor))

proc openTypingSession*(buffer: TextBuffer, state: EditorState): string =
  ## Begin the transaction of the Insert or Replace going on when none is open:
  ## a move or an undo boundary ended the last, and typing starts a session
  ## where the cursor now is, as Vim's stop_arrow saves for undo there. While
  ## nothing is changed yet, an open one follows the cursor, so undo goes back
  ## to where typing began. Returns an error message, or "".
  if buffer.readOnly:
    return ""
  if buffer.inTransaction:
    buffer.moveUnchangedTransaction(state.cursor)
    buffer.beginTyping()
    return ""
  let error =
    if state.mode == EditorMode.Replace:
      beginReplaceModeSession(buffer, state).errorOr("")
    else:
      beginInsertModeSession(buffer, state).errorOr("")
  if error.len > 0:
    "Failed to begin transaction: " & error
  else:
    buffer.beginTyping()
    ""

proc markAutoIndented(
    buffer: TextBuffer, state: EditorState, line: int, indented: bool
) =
  ## Note that Insert indented `line` by itself, as Vim's did_ai: with
  ## 'autoindent' even when the indent came out empty.
  state.editState.autoIndentedLine =
    if indented:
      some(AutoIndentedLine(line: line, version: buffer.contentVersion))
    else:
      none(AutoIndentedLine)

proc getLineIndent*(line: string): string =
  ## Extract leading whitespace (spaces and tabs) from a line
  ## Returns the indentation string (empty if no indentation)
  result = ""
  for ch in line:
    if ch == ' ' or ch == '\t':
      result.add(ch)
    else:
      break

proc linewiseChangeStart*(buffer: TextBuffer, line: int): BufferPosition =
  ## Where undo of a linewise change from `line` puts the cursor, as Vim: the
  ## first non-blank there.
  let line = clamp(line, 0, max(0, buffer.len - 1))
  BufferPosition(line: line, column: firstNonBlankColumn(buffer.getLine(line)))

proc emptyLinesForChange*(
    buffer: TextBuffer, state: EditorState, startLine, endLine: int
): Result[(), string] =
  ## Empty `startLine .. endLine` down to one line to type on, as a linewise
  ## change (`cc`, `S`, `Vc`) does, and put the cursor there. Under autoindent
  ## the line keeps its indent, which comes off again when nothing is typed.
  if startLine < 0 or startLine >= buffer.len:
    return err("Line out of range: " & $startLine)
  if endLine < startLine:
    return err("Line range is reversed: " & $startLine & ".." & $endLine)
  let autoIndent = state.autoIndent and buffer.allowsTextTransforms
  let indent =
    if autoIndent:
      getLineIndent(buffer.getLine(startLine))
    else:
      ""
  # The rest of the lines go first, on their own, as Vim's op_delete saves
  # them: undo keeps what is on the line left.
  let rest = min(endLine, buffer.len - 1) - startLine
  if rest > 0:
    let dropped = buffer.replaceLines(startLine + 1, rest, [])
    if dropped.isErr:
      return err(dropped.error)
  let emptied = buffer.replaceLines(startLine, 1, [indent], column = indent.len)
  if emptied.isErr:
    return err(emptied.error)
  buffer.markAutoIndented(state, startLine, autoIndent)
  state.cursor = BufferPosition(line: startLine, column: indent.len)
  if buffer.currentTransaction.isSome:
    # Where typing starts, which `g;` goes back to.
    buffer.currentTransaction.get.changedAt = some(state.cursor)
  ok(())

proc indentSteps(state: EditorState, buffer: TextBuffer): tuple[tabStop, shift: int] =
  ## 'tabstop' and the effective 'shiftwidth' of `buffer`, at least 1 each.
  (max(1, state.tabStop(buffer)), max(1, state.effectiveShiftWidth(buffer)))

proc indentOfWidth(state: EditorState, buffer: TextBuffer, width: int): string =
  ## An indent `width` columns wide: tabs and then spaces, or only spaces with
  ## 'expandtab', as Vim's set_indent.
  if state.expandTab(buffer):
    return " ".repeat(width)
  let tabStop = state.indentSteps(buffer).tabStop
  "\t".repeat(width div tabStop) & " ".repeat(width mod tabStop)

proc rebuiltIndent*(
    state: EditorState, buffer: TextBuffer, indent: string, steps = 0
): string =
  ## `indent` rebuilt from its width, as Vim's open_line without 'copyindent',
  ## and `steps` 'shiftwidth's wider (narrower when negative, down to none).
  let (tabStop, shift) = state.indentSteps(buffer)
  let width = displayWidthWithTabs(indent, tabStop) + steps * shift
  state.indentOfWidth(buffer, max(0, width))

proc smartRebuiltIndent(
    state: EditorState, buffer: TextBuffer, base: string, steps = 0
): string =
  ## `base` rebuilt as `rebuiltIndent` for 'smartindent' and 'bracketSplit', but
  ## of spaces only in YAML, which allows no tab there; and kept in Python, where
  ## one block's indent has to start with that of the block around it.
  let (tabStop, shift) = state.indentSteps(buffer)
  if buffer.language == SourceLanguage.langPython and steps >= 0 and base.len > 0:
    let added = steps * shift
    # A tab would fall short of its width off a tab stop.
    if '\t' notin base or displayWidthWithTabs(base, tabStop) mod tabStop != 0:
      return base & " ".repeat(added)
    return base & state.indentOfWidth(buffer, added)
  result = state.rebuiltIndent(buffer, base, steps)
  if buffer.language == SourceLanguage.langYaml:
    result = " ".repeat(displayWidthWithTabs(result, tabStop))

proc smartIndentOf(
    state: EditorState, buffer: TextBuffer, line, split: int, indent: string
): string =
  ## The indent 'smartindent' gives the line Enter opens at byte `split` of
  ## `line`, where autoindent gives `indent`.
  let (steps, alignTo, column) = buffer.enterIndent(line, split)
  if alignTo < 0 and steps == 0:
    return indent
  let base =
    if alignTo < 0:
      indent
    elif column > 0:
      buffer.getLine(alignTo)[0 ..< column]
    else:
      getLineIndent(buffer.getLine(alignTo))
  state.smartRebuiltIndent(buffer, base, steps)

proc insertChar*(buffer: TextBuffer, state: EditorState, ch: char) =
  ## Insert a character at cursor position
  let pos = state.cursor
  let insertResult = buffer.insertText(pos, $ch)
  if insertResult.isErr:
    state.statusMessage = insertResult.error
    return
  # Move cursor right after insertion
  state.cursor.column += 1

proc insertTab*(buffer: TextBuffer, state: EditorState) =
  ## Insert a tab character at cursor position
  let pos = state.cursor
  let insertResult = buffer.insertText(pos, "\t")
  if insertResult.isErr:
    state.statusMessage = insertResult.error
    return
  # Move cursor right after insertion
  state.cursor.column += 1

proc passStop(state: EditorState, reached: BufferPosition) =
  ## Deleting back to `reached`, past where Ctrl-W and Ctrl-U stop, takes the
  ## stop along, as Vim's Insstart_orig.
  let stop = state.insertStart.stop
  if reached.line == stop.line and reached.column < stop.column:
    state.insertStart.stop.column = reached.column

proc joinLineAbove(buffer: TextBuffer, state: EditorState): Result[void, string] =
  ## Backspace at the start of a line joins it to the line above. Typing that
  ## started on the line starts where the two meet, as Vim's Insstart does,
  ## and a stop right of there comes back to it.
  let line = state.cursor.line
  var joined: Result[BufferPosition, string]
  if state.insertStart.at.line == line:
    joined = buffer.joinWithNextLine(line - 1)
  else:
    # Vim's ins_bs saves only on the line typing started on.
    buffer.withoutSavingRows:
      joined = buffer.joinWithNextLine(line - 1)
  if joined.isErr:
    return err(joined.error)
  state.cursor = joined.get
  if state.insertStart.at.line == line:
    state.insertStart.at = joined.get
  state.passStop(state.cursor)
  ok()

type BackspaceEdit* = object
  ## What Backspace did: the text of [start, oldEnd) gave way to that of
  ## [start, newEnd), which is empty unless a tab was cut short.
  start*, oldEnd*, newEnd*: BufferPosition
  tookCloser*: bool ## A closer after the cursor went too

proc deleteCharsBefore(
    buffer: TextBuffer, state: EditorState
): Result[BackspaceEdit, string] =
  ## Delete the adjacent matching brackets or quotes around the cursor, back to
  ## a soft tab stop or one character before the cursor, which is past the
  ## start of the line.
  let pos = state.cursor
  if state.autoDeleteParen:
    let currentLine = buffer.getLine(pos.line)

    try:
      # Auto-delete adjacent pairs only: cursor must be between open and close
      # e.g., (|), [|], {|}, "|", '|'
      if isAdjacentPair(currentLine, pos.column - 1):
        # Delete the opening char first; the closing char then shifts into the
        # same column. Move the cursor only after both edits succeed.
        let pairPos = BufferPosition(line: pos.line, column: pos.column - 1)
        let openResult = buffer.deleteChar(pairPos)
        if openResult.isErr:
          return err(openResult.error)
        let closeResult = buffer.deleteChar(pairPos)
        if closeResult.isErr:
          return err(closeResult.error)
        state.cursor.column -= 1
        return ok(
          BackspaceEdit(
            start: pairPos,
            oldEnd: BufferPosition(line: pos.line, column: pos.column + 1),
            newEnd: pairPos,
            tookCloser: true,
          )
        )
    except IndexDefect, CatchableError:
      # If accessing rune fails, fall through to normal backspace
      discard

  # In leading whitespace under 'expandtab', back to the previous soft tab stop
  # on screen; elsewhere one character.
  var
    deleteCount = 1
    fill = 0
  if state.expandTab(buffer):
    let upToCursor = buffer.getLine(pos.line).charSubStr(0, pos.column)
    if upToCursor.len == pos.column and upToCursor.allCharsInSet({' ', '\t'}):
      let
        tabStop = max(1, state.tabStop(buffer))
        softStop = max(1, state.effectiveSoftTabStop(buffer))
        width = displayWidthWithTabs(upToCursor, tabStop)
        target = (width - 1) div softStop * softStop
      var kept = pos.column - 1
      while displayWidthUpToWithTabs(upToCursor, kept, tabStop) > target:
        dec kept
      deleteCount = pos.column - kept
      # A tab that reached across the stop gives back the columns before it.
      fill = target - displayWidthUpToWithTabs(upToCursor, kept, tabStop)
  # Delete from the top down so each position is stable, and move the
  # cursor only after each edit succeeds.
  for i in 0 ..< deleteCount:
    let deletePos = BufferPosition(line: pos.line, column: pos.column - 1 - i)
    let deleteResult = buffer.deleteChar(deletePos)
    if deleteResult.isErr:
      return err(deleteResult.error)
    state.cursor.column -= 1
  let start = state.cursor
  if fill > 0:
    let filled = buffer.insertText(start, " ".repeat(fill))
    if filled.isErr:
      return err(filled.error)
    state.cursor.column += fill
  ok(BackspaceEdit(start: start, oldEnd: pos, newEnd: state.cursor))

proc deleteBeforeCursor*(
    buffer: TextBuffer, state: EditorState
): Result[BackspaceEdit, string] =
  ## Backspace in Insert mode: adjacent matching brackets or quotes around
  ## the cursor, a soft tab stop, a character, or the line break before the line.
  let pos = state.cursor
  if pos.line == 0 and pos.column == 0:
    return ok(BackspaceEdit(start: pos, oldEnd: pos, newEnd: pos))
  state.stopArrow(pos)
  if pos.column == 0:
    let joined = buffer.joinLineAbove(state)
    if joined.isErr:
      return err(joined.error)
    return ok(BackspaceEdit(start: state.cursor, oldEnd: pos, newEnd: state.cursor))
  result = buffer.deleteCharsBefore(state)
  # The cursor is past the spaces a tab cut short gave back.
  state.passStop(if result.isOk: result.get.start else: state.cursor)

proc insertBackspace*(buffer: TextBuffer, state: EditorState) =
  ## Handle backspace key in insert mode
  let r = deleteBeforeCursor(buffer, state)
  if r.isErr:
    state.statusMessage = r.error

proc deleteAtCursor*(
    buffer: TextBuffer, state: EditorState
): Result[Option[BufferPosition], string] =
  ## Delete in Insert mode; at the end of a line it joins the next line, as
  ## Vim's does with "eol" in 'backspace'. The end of what was deleted, none at
  ## the end of the last line.
  let pos = state.cursor
  if pos.line >= 0 and pos.line < buffer.len and
      pos.column >= buffer.getLine(pos.line).charLen:
    if pos.line + 1 >= buffer.len:
      return ok(none(BufferPosition))
    let joined = buffer.joinWithNextLine(pos.line)
    if joined.isErr:
      return err(joined.error)
    state.cursor = joined.get
    return ok(some(BufferPosition(line: pos.line + 1, column: 0)))
  let r = buffer.deleteChar(pos)
  if r.isErr:
    return err(r.error)
  ok(some(BufferPosition(line: pos.line, column: pos.column + 1)))

proc insertDelete*(buffer: TextBuffer, state: EditorState) =
  ## Handle delete key in insert mode
  let r = deleteAtCursor(buffer, state)
  if r.isErr:
    state.statusMessage = r.error

proc newlineSplitsPair*(buffer: TextBuffer, state: EditorState): bool =
  ## Whether Enter at the cursor, between () [] {}, puts the closer on a line of
  ## its own too ('bracketSplit').
  if state.bracketSplit == bsmDisable or state.cursor.column <= 0:
    return false
  let line = buffer.getLine(state.cursor.line)
  state.cursor.column < line.charLen and
    isAdjacentBracketPair(line, state.cursor.column - 1)

proc insertNewline*(buffer: TextBuffer, state: EditorState) =
  ## Handle newline insertion with optional auto-indentation
  let unkeyed = state.anchorUnkeyedEdits(buffer)
  defer:
    if unkeyed:
      state.openFoldsOfEdits(buffer)
  let pos = state.cursor

  # Get current line content for indent detection
  let currentLineText = buffer.getLine(pos.line)

  # Split bracket pair onto three lines when cursor sits between () [] {}
  if buffer.newlineSplitsPair(state):
    let indented = state.bracketSplit == bsmIndent
    # Raw buffer: copied indent is unintended edit.
    let autoIndent = state.autoIndent and buffer.allowsTextTransforms
    let baseIndent =
      if autoIndent:
        getLineIndent(currentLineText)
      else:
        ""
    # Both new lines are rebuilt, so they agree on tabs and spaces; Python keeps
    # the indent the line has.
    let middleIndent =
      if indented:
        state.smartRebuiltIndent(buffer, baseIndent, steps = 1)
      else:
        ""
    let closeIndent =
      if indented:
        state.smartRebuiltIndent(buffer, baseIndent)
      else:
        ""
    let textToInsert = "\n" & middleIndent & "\n" & closeIndent
    var insertResult: Result[(), string]
    buffer.withoutSavingRows:
      insertResult =
        buffer.insertText(pos, textToInsert, foldJoin = state.typedJoin(fjPasted))
    if insertResult.isErr:
      state.statusMessage = insertResult.error
      return
    state.cursor.line += 1
    state.cursor.column = middleIndent.charLen
    # Register the middle line for auto-indent cleanup on Esc — if the user
    # leaves Insert mode without typing anything, the whitespace we just
    # inserted is removed (the bracket pair itself stays intact).
    buffer.markAutoIndented(
      state, state.cursor.line, autoIndent or middleIndent.len > 0
    )
    return

  # As Vim's open_line: the text Enter leaves gives the indent, and the blanks
  # it carries down give way to it. Auto-indent skipped for raw buffers.
  let
    autoIndent = state.autoIndent and buffer.allowsTextTransforms
    leftText = currentLineText.charSubStr(0, pos.column)
  var newLineIndent = ""
  var last = pos.column
  if autoIndent:
    let carried = currentLineText.charSubStr(pos.column)
    newLineIndent = getLineIndent(leftText)
    if state.smartIndent:
      newLineIndent = state.smartIndentOf(buffer, pos.line, leftText.len, newLineIndent)
    last += getLineIndent(carried).len

  # An untouched auto-indent comes off the text Enter leaves; the new line
  # still gets it.
  var first = pos.column
  if buffer.untouchedAutoIndent(state) == some(pos.line):
    first -= leftText.len - leftText.strip(leading = false, chars = {' ', '\t'}).len

  let at = BufferPosition(line: pos.line, column: first)
  if last > first:
    let cut = buffer.deleteRange(at, BufferPosition(line: pos.line, column: last - 1))
    if cut.isErr:
      state.statusMessage = cut.error
      return
  var insertResult: Result[(), string]
  buffer.withoutSavingRows:
    insertResult =
      buffer.insertText(at, "\n" & newLineIndent, foldJoin = state.typedJoin(fjTyped))
  if insertResult.isErr:
    state.statusMessage = insertResult.error
    return

  state.cursor.line += 1
  state.cursor.column = newLineIndent.len

  buffer.markAutoIndented(state, state.cursor.line, autoIndent)

proc insertLineBelow*(buffer: TextBuffer, state: EditorState): Result[(), string] =
  ## Handle 'o' command - insert line below and enter insert mode with auto-indent
  let currentLine = state.cursor.line
  let lineContent = buffer.getLine(currentLine)

  let insertPos = BufferPosition(line: currentLine, column: lineContent.charLen)

  var textToInsert = "\n"
  var indentLen = 0
  var newLineIndent = ""

  # Auto-indent skipped for raw buffers.
  let autoIndent = state.autoIndent and buffer.allowsTextTransforms
  if autoIndent:
    newLineIndent = getLineIndent(lineContent)
    if state.smartIndent:
      newLineIndent =
        state.smartIndentOf(buffer, currentLine, lineContent.len, newLineIndent)

    if newLineIndent.len > 0:
      textToInsert = "\n" & newLineIndent
      indentLen = newLineIndent.len

  let insertResult = buffer.insertText(insertPos, textToInsert, openLine = olBelow)
  if insertResult.isErr:
    return err(insertResult.error)

  state.cursor.line = currentLine + 1
  state.cursor.column = indentLen

  buffer.markAutoIndented(state, currentLine + 1, autoIndent)

  state.mode = EditorMode.Insert
  ok(())

proc insertLineAbove*(buffer: TextBuffer, state: EditorState): Result[(), string] =
  ## Handle 'O' command - insert line above and enter insert mode with auto-indent
  let currentLine = state.cursor.line
  let lineContent = buffer.getLine(currentLine)

  # Use "indent\n" (not "\nindent") — inserting "\nindent" at column 0 would
  # concatenate the indent with the original line content.
  var textToInsert = "\n"
  var indent = ""

  # Auto-indent skipped for raw buffers.
  let autoIndent = state.autoIndent and buffer.allowsTextTransforms
  if autoIndent:
    indent = getLineIndent(lineContent)
    if state.smartIndent:
      let above = buffer.aboveIndent(currentLine)
      if above.alignTo >= 0:
        indent = getLineIndent(buffer.getLine(above.alignTo))
      if above.alignTo >= 0 or above.steps > 0:
        indent = state.smartRebuiltIndent(buffer, indent, above.steps)
    if indent.len > 0:
      textToInsert = indent & "\n"

  let insertResult = buffer.insertText(
    BufferPosition(line: currentLine, column: 0), textToInsert, openLine = olAbove
  )
  if insertResult.isErr:
    return err(insertResult.error)

  state.cursor.line = currentLine
  state.cursor.column = indent.len

  buffer.markAutoIndented(state, currentLine, autoIndent)

  state.mode = EditorMode.Insert
  ok(())

proc shiftLines*(
    buffer: TextBuffer, state: EditorState, first, last: int, left: bool, amount = 1
): Result[(), string] =
  ## `>` or `<` on lines `first` to `last` as one change, as Vim's op_shift
  ## with 'noshiftround': each indent moves by `amount` 'shiftwidth's and is
  ## rebuilt with tabs, or spaces with 'expandtab'. Empty lines stay empty.
  ## Unlike Vim with 'smartindent', lines starting with `#` move too: `#`
  ## starts a comment in Nim, Python and shells, not a C directive. The cursor
  ## does not move.
  if not buffer.allowsTextTransforms:
    return err(rawBytesRejection(if left: "dedent" else: "indent"))
  let
    (tabStop, step) = state.indentSteps(buffer)
    shift = step * amount
  var spans: seq[LineEdit]
  for row in max(0, first) .. min(last, buffer.len - 1):
    let text = buffer.getLine(row)
    if text.len == 0:
      continue
    let
      indent = getLineIndent(text)
      width = displayWidthWithTabs(indent, tabStop)
      newWidth =
        if left:
          max(0, width - shift)
        else:
          width + shift
      newIndent = state.indentOfWidth(buffer, newWidth)
    if newIndent == indent:
      continue
    let shifted = newIndent & text[indent.len .. ^1]
    if spans.len > 0 and spans[^1].start + spans[^1].delete == row:
      inc spans[^1].delete
      spans[^1].insert.add shifted
    else:
      spans.add LineEdit(start: row, delete: 1, insert: @[shifted])
  buffer.replaceLineSpans(spans)

proc reindented(state: EditorState, buffer: TextBuffer, line: int): string =
  ## The indent `==` gives `line`: by the language's rules with or without
  ## 'smartindent', and where it has none, that of the nearest line above. One
  ## already as wide stays as it is written.
  let
    text = buffer.getLine(line)
    indent = getLineIndent(text)
  let to = buffer.lineIndent(line)
  case to.kind
  of likKeep:
    return indent
  of likNoRules:
    if indent.len == text.len:
      return ""
    for l in countdown(line - 1, 0):
      let above = buffer.getLine(l)
      if not above.isEmptyOrWhitespace:
        return getLineIndent(above)
    return indent
  of likAt:
    proc base(at: NewLineIndent): string =
      if at.alignTo < 0:
        ""
      elif at.column > 0:
        buffer.getLine(at.alignTo)[0 ..< at.column]
      else:
        getLineIndent(buffer.getLine(at.alignTo))

    result = state.smartRebuiltIndent(buffer, to.at.base, to.at.steps)
    let
      (tabStop, shift) = state.indentSteps(buffer)
      width = displayWidthWithTabs(indent, tabStop)
      past = width - displayWidthWithTabs(result, tabStop)
    if past == 0 or (past > 0 and ilDeeper in to.leeway) or
        (past in 1 .. 2 * shift and ilTwoDeeper in to.leeway) or
        (past < 0 and ilShallower in to.leeway) or
        (past in -shift .. -1 and ilStepBack in to.leeway):
      return indent
    for other in to.others:
      if width == displayWidthWithTabs(other.base, tabStop) + other.steps * shift:
        return indent
    if to.below >= 0:
      let below = getLineIndent(buffer.getLine(to.below))
      if width == displayWidthWithTabs(below, tabStop) and
          state.reindented(buffer, to.below) == below:
        return indent

proc reindentLine*(
    buffer: TextBuffer, state: EditorState, line: int
): Result[(), string] =
  ## Give `line` the indent its place in the code asks for. The cursor does not
  ## move.
  if not buffer.allowsTextTransforms:
    return err(rawBytesRejection("auto indent"))
  let
    text = buffer.getLine(line)
    indent = getLineIndent(text)
    newIndent = state.reindented(buffer, line)
  if newIndent == indent:
    return ok(())
  buffer.replaceLineSpans(
    @[LineEdit(start: line, delete: 1, insert: @[newIndent & text[indent.len .. ^1]])]
  )

proc applyIndent(
    buffer: TextBuffer, state: EditorState, newIndent: string, column: int
): Result[(), string] =
  ## Give the cursor's line `newIndent`, the cursor at `column` after it. The
  ## typed text on the line starts as far along as the indent moved the text,
  ## or at the start of the line when the cursor was in the indent or at its
  ## end.
  let
    pos = state.cursor
    autoIndented = buffer.untouchedAutoIndent(state) == some(pos.line)
    indent = getLineIndent(buffer.getLine(pos.line))
    offset = pos.column - indent.len
  var same = 0
  while same < min(indent.len, newIndent.len) and indent[same] == newIndent[same]:
    inc same
  # The indent the line has now: short of `newIndent` when an edit fails.
  var
    have = indent
    failure = ""
  if same < indent.len:
    let removed = buffer.deleteRange(
      BufferPosition(line: pos.line, column: same),
      BufferPosition(line: pos.line, column: indent.len - 1),
    )
    if removed.isErr:
      return err(removed.error)
    have = indent[0 ..< same]
  if same < newIndent.len:
    let added = buffer.insertText(
      BufferPosition(line: pos.line, column: same), newIndent[same ..^ 1]
    )
    if added.isOk:
      have = newIndent
    else:
      failure = added.error
  if failure.len > 0 and have == indent:
    return err(failure)

  # After a failed edit, the cursor stays on its character.
  state.cursor.column =
    if failure.len == 0:
      column
    elif offset >= 0:
      have.len + offset
    else:
      min(pos.column, have.len)
  let at = state.insertStart.at
  if at.line == pos.line and at.column != 0:
    state.insertStart.at.column =
      if offset <= 0:
        0
      else:
        max(0, at.column + have.len - indent.len)
  # As Vim's ins_shift, the indent stays an auto-indent while nothing follows.
  if autoIndented:
    buffer.markAutoIndented(
      state, pos.line, buffer.getLine(pos.line).allCharsInSet({' ', '\t'})
    )
  if failure.len > 0:
    return err(failure)
  ok(())

proc changeIndent*(
    buffer: TextBuffer, state: EditorState, deeper: bool
): Result[(), string] =
  ## Ctrl-T or Ctrl-D in Insert mode, as Vim's change_indent: the indent goes to
  ## the next or previous multiple of 'shiftwidth'. The cursor stays on its
  ## character, or as many screen columns before the first non-blank.
  let pos = state.cursor
  if pos.line < 0 or pos.line >= buffer.len:
    return ok(())
  state.stopArrow(pos)
  if not buffer.allowsTextTransforms:
    return err(rawBytesRejection(if deeper: "indent" else: "dedent"))

  let
    (tabStop, shift) = state.indentSteps(buffer)
    indent = getLineIndent(buffer.getLine(pos.line))
    width = displayWidthWithTabs(indent, tabStop)
    shifts =
      if deeper:
        width div shift + 1
      elif width mod shift != 0:
        width div shift
      else:
        max(0, width div shift - 1)
    newWidth = shifts * shift
    offset = pos.column - indent.len
  var
    newIndent = state.indentOfWidth(buffer, newWidth)
    # The cursor's column once the line has `newIndent`.
    column = newIndent.len + offset
  if offset < 0:
    # Keep the screen distance to the first non-blank. Inside a tab, spaces go
    # in before it so the cursor can stand there.
    let target =
      max(0, newWidth - width + displayWidthUpToWithTabs(indent, pos.column, tabStop))
    column = screenXToCharIndex(newIndent, 0, target, tabStop)
    let padding = target - displayWidthUpToWithTabs(newIndent, column, tabStop)
    newIndent.insert(" ".repeat(padding), column)
    column += padding

  buffer.applyIndent(state, newIndent, column)

proc takeReindentedWord*(
    buffer: TextBuffer, state: EditorState
): Option[ReindentedWord] =
  ## The block word before the cursor that moved its line's indent, none when
  ## anything else changed or moved since.
  result = state.editState.reindentedWord
  state.editState.reindentedWord = none(ReindentedWord)
  if result.isSome and (
    result.get.buffer != buffer.id or result.get.version != buffer.contentVersion or
    result.get.cursor != state.cursor
  ):
    result = none(ReindentedWord)

proc keepReindentedWord*(
    buffer: TextBuffer, state: EditorState, moved: Option[ReindentedWord]
) =
  ## Remember `moved`, taken before text was typed or deleted after the indent
  ## of the cursor's line.
  state.editState.reindentedWord = moved
  if moved.isSome:
    state.editState.reindentedWord.get.version = buffer.contentVersion
    state.editState.reindentedWord.get.cursor = state.cursor

template keepingReindentedWord*(buffer: TextBuffer, state: EditorState, body: untyped) =
  ## Run `body`, which deletes text, and keep the block word remembered while
  ## the cursor's line and its indent stay as they were.
  block:
    let
      moved = buffer.takeReindentedWord(state)
      line = state.cursor.line
      indent = getLineIndent(buffer.getLine(line))
    body
    if state.cursor.line == line and getLineIndent(buffer.getLine(line)) == indent:
      buffer.keepReindentedWord(state, moved)

proc reindentTyped*(
    buffer: TextBuffer, state: EditorState
): Result[Option[tuple[before, after: int]], string] =
  ## After a closer typed as the first non-blank of its line, or a word that
  ## closes a block, the line takes the indent of the line with the opener it
  ## closes, as Vim's 'smartindent' does for `}` and Neovim's indent scripts
  ## for the rest. Typed on, one that is none after all (`find`, `done)` as
  ## a pattern) gives the indent back, for which the typing keeps the word (see
  ## keepReindentedWord). The lengths of the indent before and after, when it
  ## changed.
  const Unchanged = none(tuple[before, after: int])
  if not (state.smartIndent and state.autoIndent and buffer.allowsTextTransforms):
    return ok(Unchanged)
  # A block insert copies what was typed to the other lines; Vim's can_si is
  # off there too.
  if state.editState.visualBlockInsertContext.isSome:
    return ok(Unchanged)
  let
    pos = state.cursor
    text = buffer.getLine(pos.line)
    indent = getLineIndent(text)
    moved = buffer.takeReindentedWord(state)
  if pos.column <= indent.len:
    return ok(Unchanged)
  # Only words, all ASCII, are matched past the indent.
  let alignTo = buffer.typedAlignment(pos.line, pos.column)
  var
    newIndent = indent
    aligned = alignTo.line >= 0
  if aligned:
    newIndent = state.smartRebuiltIndent(
      buffer, getLineIndent(buffer.getLine(alignTo.line)), alignTo.steps
    )
  elif moved.isSome:
    # With more typed after it, the word is still one.
    aligned = buffer.leadingWordAlignLine(pos.line) >= 0
    if not aligned:
      newIndent = moved.get.indent
  if newIndent == indent:
    if aligned:
      buffer.keepReindentedWord(state, moved)
    return ok(Unchanged)
  # The typed text starts at the character, so the indent change moves it along.
  state.stopArrow(BufferPosition(line: pos.line, column: pos.column - 1))
  let applied =
    buffer.applyIndent(state, newIndent, newIndent.len + pos.column - indent.len)
  if applied.isErr:
    return err(applied.error)
  if alignTo.line >= 0 and buffer.isBlockWord(text[indent.len ..< pos.column]):
    state.editState.reindentedWord = some(
      ReindentedWord(
        buffer: buffer.id,
        version: buffer.contentVersion,
        cursor: state.cursor,
        indent: indent,
      )
    )
  ok(some((indent.len, newIndent.len)))

proc stepToAppend*(buffer: TextBuffer, state: EditorState) =
  ## Put the cursor after the character under it, where `a` types.
  if state.cursor.column < buffer.getLine(state.cursor.line).charLen:
    state.cursor.column += 1

proc deleteBetween*(
    buffer: TextBuffer, first, stop: BufferPosition
): Result[void, string] =
  ## Delete from `first` up to `stop`, across lines too: deleteRange's end is
  ## inclusive, and past a line's last character it takes the line break.
  if first == stop:
    return ok()
  let last =
    if stop.column > 0:
      BufferPosition(line: stop.line, column: stop.column - 1)
    else:
      BufferPosition(line: stop.line - 1, column: buffer.getLine(stop.line - 1).charLen)
  let removed = buffer.deleteRange(first, last)
  if removed.isErr:
    return err(removed.error)
  ok()

type BackspaceUnit = enum
  buWord ## Ctrl-W: the word before the cursor
  buLine ## Ctrl-U: all before the cursor

proc deleteTypedBefore(
    buffer: TextBuffer, state: EditorState, unit: BackspaceUnit
): Result[void, string] =
  ## Ctrl-W and Ctrl-U in Insert mode, as Vim's: delete the word or all before
  ## the cursor, stopping once where the typed text starts. Ctrl-U keeps the
  ## auto-indent, and at the start of a line both join it to the line above.
  let pos = state.cursor
  if pos.line == 0 and pos.column == 0:
    return ok()
  state.stopArrow(pos)
  if pos.column == 0:
    return buffer.joinLineAbove(state)
  let
    line = buffer.getLine(pos.line)
    stop = state.insertStart.stop
    keepsIndent = unit == buLine and state.autoIndent and buffer.allowsTextTransforms
    indent =
      if keepsIndent:
        getLineIndent(line).len
      else:
        0
    floor = if indent < pos.column: indent else: 0
  # Walk the bytes up to the cursor and back from there, keeping the column:
  # a decode of the line would allocate four bytes a character.
  var
    b = 0
    col = 0
  while col < pos.column and b < line.len:
    b += line.runeSizeAt(b)
    inc col
  let last = BufferPosition(line: pos.line, column: col)
  if last.column == 0:
    return ok()
  var class = none(int) # The class of the word being deleted
  while true:
    # Back over a whole character, with its composing ones, as Vim's dec_cursor
    let (after, afterByte) = (col, b)
    let (base, back) = line.baseCharStart(line.prevCharStart(b))
    b = base
    col -= back + 1
    if unit == buWord:
      let r = line.charAtByte(b)[0]
      if class.isNone:
        if not r.isVimSpace:
          class = some(mbClass(r))
      elif r.isVimSpace or mbClass(r) != class.get:
        (col, b) = (after, afterByte)
        break
    if col <= floor or (pos.line == stop.line and col == stop.column):
      break
  let deleted = buffer.deleteBetween(BufferPosition(line: pos.line, column: col), last)
  if deleted.isErr:
    return err(deleted.error)
  state.cursor.column = col
  state.passStop(state.cursor)
  ok()

proc deleteWordBackward*(buffer: TextBuffer, state: EditorState) =
  ## Ctrl-W in Insert mode
  buffer.keepingReindentedWord(state):
    let r = buffer.deleteTypedBefore(state, buWord)
    if r.isErr:
      state.statusMessage = r.error

proc deleteToLineStart*(buffer: TextBuffer, state: EditorState) =
  ## Ctrl-U in Insert mode
  buffer.keepingReindentedWord(state):
    let r = buffer.deleteTypedBefore(state, buLine)
    if r.isErr:
      state.statusMessage = r.error

proc charsBetween*(buffer: TextBuffer, a, b: BufferPosition): int =
  ## Characters from `a` up to `b`, a line break counting as one. 0 when `b`
  ## is not after `a`.
  if b.line < a.line or (b.line == a.line and b.column <= a.column):
    return 0
  if a.line == b.line:
    return b.column - a.column
  result = buffer.getLine(a.line).charLen - a.column + 1
  for line in a.line + 1 ..< b.line:
    result += buffer.getLine(line).charLen + 1
  result += b.column

proc stepChars(buffer: TextBuffer, pos: BufferPosition, n: int): BufferPosition =
  ## The position `n` characters after `pos` (before it when negative), a line
  ## break counting as one, stopping at the ends of the buffer.
  result = pos
  var left = n
  while left > 0:
    let lineLen = buffer.getLine(result.line).charLen
    if result.column + left <= lineLen:
      result.column += left
      left = 0
    elif result.line + 1 < buffer.len:
      left -= lineLen - result.column + 1
      inc result.line
      result.column = 0
    else:
      result.column = lineLen
      left = 0
  while left < 0:
    if result.column + left >= 0:
      result.column += left
      left = 0
    elif result.line > 0:
      left += result.column + 1
      dec result.line
      result.column = buffer.getLine(result.line).charLen
    else:
      result.column = 0
      left = 0

proc typeTextAgain*(
    buffer: TextBuffer, state: EditorState, typed: TypedInput
): Result[void, string] =
  ## Put the text `.` recorded in at the cursor, in place of the characters it
  ## replaced, as it came in: no indent or pair is added.
  let
    moved = buffer.takeReindentedWord(state)
    first = buffer.stepChars(state.cursor, -typed.removeBefore)
    removed =
      buffer.deleteBetween(first, buffer.stepChars(state.cursor, typed.removeAfter))
  if removed.isErr:
    return removed
  state.cursor = first
  if typed.text.len > 0:
    let inserted = buffer.insertTextEnd(
      first,
      typed.text,
      cursorByte = typed.text.charToBytePos(typed.cursorAt),
      foldJoin = typed.foldJoin,
    )
    if inserted.isErr:
      return err(inserted.error)
    state.cursor = inserted.get.cursor
  if '\n' notin typed.text:
    buffer.keepReindentedWord(state, moved)
  ok()

proc insertCharFromAbove*(buffer: TextBuffer, state: EditorState): bool =
  ## Insert character from the line above at the same column (Ctrl-Y in insert mode)
  ## Returns true if a character was inserted, false otherwise
  let pos = state.cursor

  if pos.line == 0:
    return false # No line above

  let aboveLine = buffer.getLine(pos.line - 1)
  # Strip trailing newline if present
  let lineContent =
    if aboveLine.len > 0 and aboveLine[^1] == '\n':
      aboveLine[0 ..< ^1]
    else:
      aboveLine
  if pos.column >= lineContent.charLen:
    return false # No character at this column in the line above

  # Sliced, not re-encoded: an undecodable byte would widen into the
  # replacement character and copy something the line above lacks.
  let ch = lineContent.charSubStr(pos.column, 1)
  let
    moved = buffer.takeReindentedWord(state)
    insertResult = buffer.insertTextEnd(pos, ch)
  if insertResult.isErr:
    state.statusMessage = insertResult.error
    return false
  state.cursor = insertResult.get.cursor
  buffer.keepReindentedWord(state, moved)
  return true

proc insertCharFromBelow*(buffer: TextBuffer, state: EditorState): bool =
  ## Insert character from the line below at the same column (Ctrl-E in insert mode)
  ## Returns true if a character was inserted, false otherwise
  let pos = state.cursor

  if pos.line >= buffer.len - 1:
    return false # No line below

  let belowLine = buffer.getLine(pos.line + 1)
  # Strip trailing newline if present
  let lineContent =
    if belowLine.len > 0 and belowLine[^1] == '\n':
      belowLine[0 ..< ^1]
    else:
      belowLine
  if pos.column >= lineContent.charLen:
    return false # No character at this column in the line below

  let ch = lineContent.charSubStr(pos.column, 1)
  let
    moved = buffer.takeReindentedWord(state)
    insertResult = buffer.insertTextEnd(pos, ch)
  if insertResult.isErr:
    state.statusMessage = insertResult.error
    return false
  state.cursor = insertResult.get.cursor
  buffer.keepReindentedWord(state, moved)
  return true

proc clearAutoIndentIfUnedited*(
    buffer: TextBuffer, state: EditorState, keepColumn = true
) =
  ## Remove auto-indent whitespace when leaving Insert mode without editing.
  ## When it comes off under the cursor, vertical moves still aim after it, as
  ## Vim's ins_esc keeps curswant, unless `keepColumn` is false.
  let untouched = buffer.untouchedAutoIndent(state)
  if untouched.isSome:
    let
      aimed = state.aimedColumn
      cleared = buffer.clearUntouchedAutoIndent(untouched.get)
    if cleared.isErr:
      state.statusMessage = cleared.error
    elif cleared.get and state.cursor.line == untouched.get:
      state.cursor.column = 0
      if keepColumn:
        state.activeWindow.keepColumnAfterIndent(aimed)
  state.editState.autoIndentedLine = none(AutoIndentedLine)
