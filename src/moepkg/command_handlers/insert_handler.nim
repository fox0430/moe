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

## Insert mode handler
##
## This module handles commands specific to Insert mode, including:
## - Character insertion
## - Backspace and delete
## - Navigation within insert mode
## - Mode switching (Escape)
## - Auto-completion (Ctrl+N/Ctrl+P to navigate, Tab to commit)
## - Macro recording support

import std/[options, unicode, sequtils, strutils, monotimes, tables]

import pkg/results

import
  ../[
    types, buffer, config, modes, key_bindings, motion, command_registry, unicode_utils,
    completion, signature_help, lsp_integration, lsp_request_context, key_router,
    macro_recording, auto_pair, render_utils,
  ]
import command_passthrough, handler_types, insert_commands, smart_indent
import ../fold_open
import ../insert_record
import ../types/editor_types
export handler_types

type
  InsertModeResultKind* = enum
    imrHandled
    imrUnhandled
    imrExecCommand
      ## Command mode command alias bridge — run `:<alias>` via the
      ## command-line parser
    imrPassthrough ## A command the editor runs (`KeepsTyping`, `LeavesTyping`)
    imrTypeAgain ## Type what was inserted last again (Ctrl-A, Ctrl-@)
    imrError

  InsertModeResult* = object ## Result of insert mode command execution
    case kind*: InsertModeResultKind
    of imrHandled:
      modeTransition*: Option[EditorMode]
      overlayTransition*: Option[OverlayKind]
      isCtrlOExit*: bool # Leaves for one Normal mode command (Ctrl-o)
      typedBefore*: seq[TypedInput]
        # What the key did that typing it again would not (a completion taken,
        # a placeholder replaced), recorded for `.` before the key
      keyConsumed*: bool # The key did only that, so it is not recorded
      moves*: bool
        # A move that ends what `.` repeats even where the cursor stays put
        # (Home, End)
    of imrUnhandled:
      discard
    of imrPassthrough:
      passthroughKind*: PassthroughKind
    of imrTypeAgain:
      thenLeave*: bool # Leave Insert after it, as Ctrl-@ does
    of imrExecCommand:
      execLine*: ExecLine
        ## Insert mode has no count prefix, so the dispatcher always
        ## forwards count = 1 to the command-line parser.
    of imrError:
      errorMessage*: string

proc newInsertModeHandler*(
    keyBindingRegistry: KeyBindingRegistry,
    motionController: MotionController,
    commandRegistry: CommandRegistry,
    lsp: LspIntegration = nil,
): InsertModeHandler =
  ## NotificationConfig is pulled live from `state.config` via CommandContext getter.
  let completionManager = newCompletionManager()
  if not lsp.isNil:
    completionManager.cancelLspRequest = proc(requestId: int) =
      lsp.cancelRequest(requestId)
  InsertModeHandler(
    keyBindingRegistry: keyBindingRegistry,
    motionController: motionController,
    commandRegistry: commandRegistry,
    completionManager: completionManager,
    signatureHelpManager: newSignatureHelpManager(),
    lsp: lsp,
  )

proc executeCommand*(
    handler: InsertModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    commandId: string,
    args: seq[string] = @[],
): InsertModeResult =
  ## Execute a command using the CommandRegistry
  let ctx = CommandContext(
    buffer: buffer,
    state: state,
    viewport: viewport,
    motionController: handler.motionController,
    keyBindingRegistry: handler.keyBindingRegistry,
  )

  let cmdResult = handler.commandRegistry.execute(ctx, commandId, args)
  if cmdResult.isOk:
    return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))
  else:
    return InsertModeResult(kind: imrError, errorMessage: cmdResult.error)

proc trackParenDepth(handler: InsertModeHandler, text: string) =
  ## Keep the signature help's paren depth on what was typed; a `)` stepped
  ## over closes the call too.
  if text.len == 1:
    if text[0] == '(':
      handler.signatureHelpManager.incrementParenDepth()
    elif text[0] == ')':
      handler.signatureHelpManager.decrementParenDepth()

proc autoPairActionAt(
    state: EditorState, buffer: TextBuffer, text: string
): AutoPairAction =
  # Any other key is told apart before the line is copied.
  if state.autoCloseParen and text.isPairChar:
    autoPairAction(
      buffer.getLine(state.cursor.line), state.cursor.column, text, buffer.language
    )
  else:
    apNone

proc stepOver(state: EditorState, buffer: TextBuffer) =
  state.cursor.column = buffer.getLine(state.cursor.line).stepRight(state.cursor.column)

const TypedClosers = [")", "]", "}"]

proc mayReindent*(buffer: TextBuffer, text: string): bool =
  ## Whether typing `text` can change the line's indent: a closer, or, with
  ## block words, anything that ends one or goes on past it.
  text in TypedClosers or buffer.language in BlockWordLanguages

proc typedPair(
    buffer: TextBuffer, action: AutoPairAction, text: string
): seq[TypedInput] =
  ## What `.` types again for a bracket or quote: what it did, not the key,
  ## which would be judged again where it is typed. The indent of the
  ## line is judged again, as Vim types the key again.
  case action
  of apNone:
    discard
  of apInsert, apPair:
    result = @[TypedInput(kind: tiText, text: action.insertedText(text), cursorAt: 1)]
    if buffer.mayReindent(text):
      result.add TypedInput(kind: tiReindent)
  of apStepOver:
    result = @[TypedInput(kind: tiRight)]

proc handleCharacterInsertion*(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState, text: string
): InsertModeResult =
  ## Handle regular character insertion with auto-close paren support
  let pos = state.cursor
  handler.trackParenDepth(text)

  let action = state.autoPairActionAt(buffer, text)
  if action == apStepOver:
    state.stepOver(buffer)
  else:
    # The cursor goes after the text typed, between a pair.
    let moved = buffer.takeReindentedWord(state)
    let insertResult =
      buffer.insertTextEnd(pos, action.insertedText(text), cursorByte = text.len)
    if insertResult.isErr:
      return InsertModeResult(kind: imrError, errorMessage: insertResult.error)
    state.cursor.column = insertResult.get.cursor.column
    buffer.keepReindentedWord(state, moved)
    if buffer.mayReindent(text):
      let reindented = buffer.reindentTyped(state)
      if reindented.isErr:
        state.statusMessage = reindented.error

  InsertModeResult(
    kind: imrHandled,
    modeTransition: none(EditorMode),
    typedBefore: buffer.typedPair(action, text),
    keyConsumed: action != apNone,
  )

proc backspace(
    buffer: TextBuffer, state: EditorState, key: KeyCombo, edit: var BackspaceEdit
): InsertModeResult =
  ## Backspace, pressed as `key`, with what it did in `edit`. One that took the
  ## closer too is recorded as such.
  buffer.keepingReindentedWord(state):
    let r = deleteBeforeCursor(buffer, state)
    if r.isErr:
      return InsertModeResult(kind: imrError, errorMessage: r.error)
    edit = r.get
  result = InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))
  if edit.tookCloser:
    result.typedBefore = @[TypedInput(kind: tiKey, key: key, tookCloser: true)]
    result.keyConsumed = true

proc handleBackspace*(
    handler: InsertModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    key = KeyCombo(isSpecial: true, special: skBackspace),
): InsertModeResult =
  ## Handle backspace key, pressed as `key`.
  var edit: BackspaceEdit
  buffer.backspace(state, key, edit)

proc handleDelete*(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState
): InsertModeResult =
  ## Handle delete key
  buffer.keepingReindentedWord(state):
    let r = deleteAtCursor(buffer, state)
    if r.isErr:
      return InsertModeResult(kind: imrError, errorMessage: r.error)
  InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

proc linesAddedAtOrAbove(edits: openArray[TextEdit], line: int): int =
  ## Lines `edits` add at or above `line`, in the coordinates they were made in.
  for e in edits:
    if e.range.start.line <= line:
      result += e.newText.count('\n') - (e.range.`end`.line - e.range.start.line)

proc shiftTypingStart(state: EditorState, edits: openArray[TextEdit]) =
  ## Keep where typing started on its text when `edits` add lines above it.
  let start = state.insertStart
  state.insertStart.at.line += edits.linesAddedAtOrAbove(start.at.line)
  state.insertStart.stop.line += edits.linesAddedAtOrAbove(start.stop.line)

proc handleNewline*(
    handler: InsertModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    key = KeyCombo(isSpecial: true, special: skEnter),
): InsertModeResult =
  ## Handle newline insertion with auto-indentation, for the key pressed as
  ## `key`. One that split a pair is recorded as such.
  let
    splits = buffer.newlineSplitsPair(state)
    versionBefore = buffer.contentVersion
  # Call the insert_commands implementation which has auto-indent logic
  insertNewline(buffer, state)

  result = InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))
  if splits and buffer.contentVersion != versionBefore:
    result.typedBefore = @[TypedInput(kind: tiKey, key: key, splitPair: true)]
    result.keyConsumed = true

proc handleTab*(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState
): InsertModeResult =
  ## Handle tab key insertion
  ## Inserts either a tab character or spaces based on expandTab setting
  ## When expandTab is true, aligns to the next softTabStop boundary
  let pos = state.cursor

  if state.expandTab(buffer):
    # Insert spaces to align to next softTabStop boundary
    let sts = state.effectiveSoftTabStop(buffer)
    let tabWidth = max(1, sts) # Ensure at least 1 space
    let column = displayWidthUpToWithTabs(
      buffer.getLine(pos.line), pos.column, state.tabStop(buffer)
    )
    let spacesToInsert = tabWidth - (column mod tabWidth)
    let spaces = " ".repeat(spacesToInsert)

    let insertResult = buffer.insertText(pos, spaces)
    if insertResult.isErr:
      return InsertModeResult(
        kind: imrError, errorMessage: "Failed to insert spaces: " & insertResult.error
      )

    # Move cursor right by number of spaces inserted
    state.cursor.column += spacesToInsert
  else:
    # Insert actual tab character
    let insertResult = buffer.insertText(pos, "\t")
    if insertResult.isErr:
      return InsertModeResult(
        kind: imrError, errorMessage: "Failed to insert tab: " & insertResult.error
      )

    # Move cursor right after tab (1 character)
    state.cursor.column += 1

  return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

proc handleMotion*(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState, motion: Motion
): InsertModeResult =
  ## Handle motion commands in insert mode
  let motionCmd = MotionCommand(motion: motion, count: 1)
  state.openFoldsForTypingMotion(buffer, motion)

  # At an edge Vim beeps, but the keys after it still run (ins_left).
  discard handler.motionController.moveCursorByMotion(state, motionCmd)
  return InsertModeResult(
    kind: imrHandled,
    modeTransition: none(EditorMode),
    moves: motion in {Motion.Home, Motion.End},
  )

proc closeInsertPopups*(handler: InsertModeHandler) =
  ## Leaving Insert mode ends completion and signature help.
  handler.completionManager.cancelCompletion()
  handler.signatureHelpManager.hide()

proc handleModeSwitch*(
    handler: InsertModeHandler, targetMode: EditorMode
): InsertModeResult =
  ## Handle mode switching from insert mode
  handler.closeInsertPopups()
  return InsertModeResult(kind: imrHandled, modeTransition: some(targetMode))

proc charOffsetToBufferPos(
    insertText: string, charOffset: int, startLine, startCol: int
): BufferPosition =
  ## Translate a flat character offset within `insertText` (inserted at
  ## (startLine, startCol)) into a buffer position, walking newlines.
  var lineDelta = 0
  var colInLine = 0
  var seen = 0
  for (r, _) in insertText.chars:
    if seen >= charOffset:
      break
    if r == Rune('\n'):
      inc lineDelta
      colInLine = 0
    else:
      inc colInLine
    inc seen
  BufferPosition(
    line: startLine + lineDelta,
    column:
      if lineDelta == 0:
        startCol + colInLine
      else:
        colInLine,
  )

proc remapAfterEdit*(
    session: var SnippetSession, editStart, oldEnd, newEnd: BufferPosition
) =
  ## Shift the session's tabstop coordinates after a buffer edit that replaced
  ## the range [editStart, oldEnd) with text ending at newEnd (both ends
  ## exclusive). Stops before the edit are untouched, stops swallowed by it
  ## clamp to its start (this keeps the current stop anchored when its own
  ## default is replaced), and stops after it shift by the size delta (the
  ## column delta only applies to stops that shared the old end's line).
  for stop in session.stops.mitems:
    if stop.pos < editStart:
      continue
    if stop.pos < oldEnd:
      stop.pos = editStart
      # The content the stop covered was deleted or replaced by this edit; a
      # stale length would make a later Tab land past the real content and a
      # wholesale-replace delete unrelated text (e.g. the inner stop of a
      # nested `${1:${2:x}}` after the outer default is replaced).
      stop.len = 0
    else:
      if stop.pos.line == oldEnd.line:
        stop.pos.column += newEnd.column - oldEnd.column
      stop.pos.line += newEnd.line - oldEnd.line

proc remapIndentChange*(session: var SnippetSession, line, before, after: int) =
  ## Shift the session's tabstops after `line`'s indent went from `before` to
  ## `after` columns. A stop in the indent stays in it, and keeps the text past
  ## the indent it covered.
  let delta = after - before
  for stop in session.stops.mitems:
    if stop.pos.line != line:
      continue
    if stop.pos.column >= before:
      stop.pos.column += delta
    else:
      let stopEnd = stop.pos.column + stop.len
      stop.pos.column = min(stop.pos.column, after)
      stop.len =
        if stopEnd > before:
          stopEnd + delta - stop.pos.column
        else:
          max(0, min(stopEnd, after) - stop.pos.column)

proc reindentInSession(buffer: TextBuffer, state: EditorState) =
  ## reindentTyped, with the tabstops of a snippet session kept on their text.
  let reindented = buffer.reindentTyped(state)
  if reindented.isErr:
    state.statusMessage = reindented.error
  elif reindented.get.isSome and state.snippetSession.active:
    let (before, after) = reindented.get.get
    remapIndentChange(state.snippetSession, state.cursor.line, before, after)

proc deletePendingDefault(
    buffer: TextBuffer, state: EditorState
): Result[seq[TypedInput], string] =
  ## Selection-delete the current stop's pending placeholder default: wipe the
  ## whole range, collapse the stop to zero length and clear the pending flag.
  ## A no-op when nothing is pending. Returns the removal as `.` records it.
  let cur = state.snippetSession.stops[state.snippetSession.index]
  var removal: seq[TypedInput]
  if state.snippetSession.defaultPending and cur.len > 0:
    let before = state.cursor
    var deleteError = ""
    var deleted = 0
    buffer.keepingReindentedWord(state):
      state.cursor = cur.pos
      for _ in 0 ..< cur.len:
        let deleteResult = buffer.deleteChar(state.cursor)
        if deleteResult.isErr:
          deleteError = deleteResult.error
          break
        inc deleted
    if deleted > 0:
      # Remap with the range that actually went through so the stop
      # coordinates stay in sync with the buffer on a partial failure too:
      # the remap collapses the stop to zero length and the pending flag is
      # cleared below, so the next keystroke cannot re-run the wholesale
      # delete against stale coordinates and eat following text.
      remapAfterEdit(
        state.snippetSession,
        cur.pos,
        BufferPosition(line: cur.pos.line, column: cur.pos.column + deleted),
        cur.pos,
      )
      state.snippetSession.defaultPending = false
      let removedBefore =
        if before.line == cur.pos.line:
          clamp(before.column - cur.pos.column, 0, deleted)
        else:
          0
      removal.add TypedInput(
        kind: tiText, removeBefore: removedBefore, removeAfter: deleted - removedBefore
      )
    if deleteError.len > 0:
      return err(deleteError)
  state.snippetSession.defaultPending = false
  ok(removal)

proc insertCharInSession(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState, text: string
): InsertModeResult =
  ## Insert a typed character during a snippet session. A pending placeholder
  ## default is replaced wholesale by the first keystroke (selection
  ## semantics), and the remaining tabstop coordinates are remapped across
  ## both edits. Auto-close paren applies as in handleCharacterInsertion, judged
  ## once the default is gone: the pair is still a single insertion at the
  ## cursor, so the remap covers both characters while the cursor lands between
  ## them. A step over a closing character out of the current stop ends the
  ## session, as a move does.
  let pendingResult = deletePendingDefault(buffer, state)
  if pendingResult.isErr:
    return InsertModeResult(kind: imrError, errorMessage: pendingResult.error)

  handler.trackParenDepth(text)

  let idx = state.snippetSession.index
  let action = state.autoPairActionAt(buffer, text)
  if action == apStepOver:
    state.stepOver(buffer)
    let stop = state.snippetSession.stops[idx]
    if state.cursor.line != stop.pos.line or state.cursor.column < stop.pos.column or
        state.cursor.column > stop.pos.column + stop.len:
      state.snippetSession.active = false
    return InsertModeResult(
      kind: imrHandled,
      modeTransition: none(EditorMode),
      typedBefore: pendingResult.get & buffer.typedPair(action, text),
      keyConsumed: true,
    )
  let toInsert = action.insertedText(text)

  let before = state.cursor
  # The current stop grows to cover the inserted text instead of being pushed
  # ahead of it: when it starts at the insertion point the generic remap would
  # shift it along with the later stops, so restore its start and extend its
  # length. Cycling back to it then re-selects exactly what was typed.
  let stopStartsHere = state.snippetSession.stops[idx].pos == before
  # The cursor sits between an auto-closed pair, after the text otherwise; the
  # remap's new end is always the insertion end, not the cursor.
  let moved = buffer.takeReindentedWord(state)
  let insertResult = buffer.insertTextEnd(before, toInsert, cursorByte = text.len)
  if insertResult.isErr:
    return InsertModeResult(kind: imrError, errorMessage: insertResult.error)
  let insertEnd = insertResult.get.insertEnd
  # The stop covers the columns the line actually gained, which is not the
  # length of what was typed when the insertion completed a split character:
  # the line can gain nothing, or lose columns.
  let gained = insertEnd.column - before.column
  state.cursor.column = insertResult.get.cursor.column
  remapAfterEdit(state.snippetSession, before, before, insertEnd)
  if stopStartsHere:
    state.snippetSession.stops[idx].pos = before
  state.snippetSession.stops[idx].len =
    max(0, state.snippetSession.stops[idx].len + gained)
  buffer.keepReindentedWord(state, moved)
  if buffer.mayReindent(text):
    buffer.reindentInSession(state)
  return InsertModeResult(
    kind: imrHandled,
    modeTransition: none(EditorMode),
    typedBefore: pendingResult.get & buffer.typedPair(action, text),
    keyConsumed: action != apNone,
  )

proc backspaceInSession(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState, key: KeyCombo
): InsertModeResult =
  ## Backspace during a snippet session: a pending placeholder default is
  ## wiped wholesale (selection semantics); otherwise a plain backspace with
  ## the stop coordinates remapped by the edit it made. Shared by the session
  ## key handling and the completion popup's Backspace path, which runs before
  ## it.
  template session(): untyped =
    state.snippetSession

  let cur = session.stops[session.index]
  if session.defaultPending and cur.len > 0:
    let pendingResult = deletePendingDefault(buffer, state)
    if pendingResult.isErr:
      return InsertModeResult(kind: imrError, errorMessage: pendingResult.error)
    return InsertModeResult(
      kind: imrHandled,
      modeTransition: none(EditorMode),
      typedBefore: pendingResult.get,
      keyConsumed: true,
    )
  let stopsBefore = session.stops
  var edit: BackspaceEdit
  let res = buffer.backspace(state, key, edit)
  if res.kind != imrHandled:
    # The edit did not land; remapping against a range that was never deleted
    # would corrupt the stop coordinates.
    return res
  remapAfterEdit(session, edit.start, edit.oldEnd, edit.newEnd)
  # The generic remap shifts later stops but never resizes the stop the edit
  # happened inside: take the deleted columns within its typed content off the
  # current stop and add those put in their place, so its recorded length stays
  # in sync (Shift-Tab re-selection / highlight). Deleting at the stop's start
  # lands in the remap's swallowed-stop branch, which already zeroed the
  # length: the len > 0 guard keeps this from shrinking it again.
  if edit.oldEnd.line == edit.start.line and cur.pos.line == edit.start.line and
      cur.pos.column <= edit.start.column and session.stops[session.index].len > 0:
    let overlap = min(edit.oldEnd.column, cur.pos.column + cur.len) - edit.start.column
    if overlap > 0:
      session.stops[session.index].len = max(
        0,
        session.stops[session.index].len - overlap + edit.newEnd.column -
          edit.start.column,
      )
  # The remap leaves swallowed stops before the spaces that replaced a tab cut
  # short. They belong to a stop only when it held the tab.
  if edit.newEnd != edit.start:
    for i, old in stopsBefore:
      if old.pos < edit.start or old.pos >= edit.oldEnd:
        continue
      let rest = max(0, old.pos.column + old.len - edit.oldEnd.column)
      if old.pos > edit.start:
        session.stops[i].pos = edit.newEnd
        session.stops[i].len = rest
      elif old.len > 0:
        session.stops[i].len = edit.newEnd.column - edit.start.column + rest
  return res

proc landOnCurrentStop(buffer: TextBuffer, state: EditorState) =
  ## Place the cursor at the end of the current stop's content (selection-end
  ## semantics) and re-select the content when there is any: its placeholder
  ## default, or whatever was typed into it, so the next keystroke replaces
  ## the whole range (VSCode-style). Bare stops (len 0) just place the cursor.
  let stop = state.snippetSession.stops[state.snippetSession.index]
  state.cursor = BufferPosition(line: stop.pos.line, column: stop.pos.column + stop.len)
  state.snippetSession.defaultPending = stop.len > 0
  state.openCursorLineFolds(buffer)

proc commitCompletion*(
    handler: InsertModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    keepPopupOpen: bool = false,
): InsertModeResult =
  ## Commit the currently selected completion item.
  ##
  ## Replaces the range [start, cursor) in one edit: `start` is the LSP textEdit
  ## start (else the trigger column) and the end is always widened to the cursor,
  ## so re-committing after a cycling preview cleanly removes the previous insert.
  ##
  ## `keepPopupOpen` = cycling preview: insert the candidate as plain text with
  ## the cursor at its end, skip additionalTextEdits, and leave the popup open.
  ## The final commit (Enter / typing) instead expands snippets to $0 and applies
  ## additionalTextEdits (e.g. auto-imports). All edits join the Insert-mode
  ## transaction and undo together.
  let entryOpt = handler.completionManager.getSelectedEntry()
  if entryOpt.isNone or entryOpt.get.word.len == 0:
    if not keepPopupOpen:
      handler.completionManager.cancelCompletion()
    return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

  let entry = entryOpt.get
  let menu = handler.completionManager.menu

  # Resolve the replacement range (rune coords) and the raw text to insert. The
  # range is [(startLine, startCol), (endLine, endCol)): both ends come from the
  # LSP textEdit when present (otherwise the word the popup was triggered on),
  # and the end is later widened to the current cursor so we also swallow any
  # characters typed after the request was sent. Honoring the textEdit end keeps
  # replace-mode completions (whose range extends past the cursor, e.g.
  # completing in the middle of an identifier) from leaving a dangling suffix,
  # and multi-line ranges are deleted wholesale rather than leaving a tail.
  var startLine: int
  var startCol: int
  var endLine: int
  var endCol: int
  var rawText: string
  if entry.textEdit.isSome:
    let edit = entry.textEdit.get
    startLine = edit.range.start.line
    startCol = utf16ToCharIndex(buffer.getLine(startLine), edit.range.start.character)
    endLine = edit.range.`end`.line
    endCol = utf16ToCharIndex(buffer.getLine(endLine), edit.range.`end`.character)
    rawText = edit.newText
  else:
    startLine = menu.triggerLine
    startCol = menu.triggerCol
    endLine = startLine
    endCol = startCol
    # For path completion, strip the trailing '/' from directories so the user
    # can explicitly type '/' to drill in.
    rawText =
      if handler.completionManager.isPathCompletion and entry.word.endsWith("/"):
        entry.word[0 ..^ 2]
      else:
        entry.word

  # Expand snippets to plain text plus the in-text cursor offset (in runes). A
  # cycling preview forces the cursor to the end (not $0) so the next cycle's
  # widen-to-cursor deletion swallows the whole preview. A final commit keeps
  # the full tabstop list: when there is something to cycle to or a default to
  # replace, a snippet session starts and the cursor lands at the end of the
  # first stop's default (selection-end semantics); otherwise the cursor falls
  # back to $0 / the lowest stop / the end, matching expandSnippet.
  var snippetStops: seq[SnippetStopOffset] = @[]
  let (insertText, cursorCharOffset) =
    if entry.isSnippet:
      if keepPopupOpen:
        let (text, _) = expandSnippet(rawText)
        (text, text.charLen)
      else:
        let (text, stops) = expandSnippetWithStops(rawText)
        snippetStops = stops
        let offset =
          if stops.len > 0 and stops[0].num >= 1 and (
            stops.len >= 2 or stops[0].len > 0
          ):
            stops[0].offset + stops[0].len
          elif stops.len > 0 and stops[^1].num == 0:
            stops[^1].offset
          elif stops.len > 0:
            stops[0].offset
          else:
            text.charLen
        (text, offset)
    else:
      (rawText, rawText.charLen)

  # The change starts the typed text at the cursor, before any edit moves it.
  state.stopArrow(state.cursor)
  let moved = buffer.takeReindentedWord(state)
  if entry.additionalTextEdits.isSome and not keepPopupOpen:
    # Apply additionalTextEdits (auto-imports etc.) FIRST, while the buffer still
    # matches the coordinates the server computed them against. Edits inserted at
    # or above the completion site push it down, so shift the start/end lines and
    # the live cursor (which tracks the same text) by the net lines they add.
    # Only line shifts are compensated: real servers emit whole-line insertions
    # (imports), never edits that change columns on the completion's own line, so
    # an intra-line column shift is intentionally not handled here.
    let adds = entry.additionalTextEdits.get
    var appliedAdds: seq[TextEdit]
    let addResult = buffer.applyTextEdits(adds, appliedEdits = appliedAdds)
    if addResult.isErr:
      # Some edits may have partially applied: shift tracked coordinates by
      # the ones that DID apply, then abort the completion.
      let appliedShift = appliedAdds.linesAddedAtOrAbove(startLine)
      state.cursor.line += appliedShift
      state.shiftTypingStart(appliedAdds)
      if state.snippetSession.active:
        for stop in state.snippetSession.stops.mitems:
          stop.pos.line += appliedShift
      handler.completionManager.cancelCompletion()
      return InsertModeResult(
        kind: imrError, errorMessage: addResult.error & " (completion aborted)"
      )
    let lineShift = adds.linesAddedAtOrAbove(startLine)
    startLine += lineShift
    endLine += lineShift
    state.cursor.line += lineShift
    state.shiftTypingStart(adds)
    if state.snippetSession.active:
      # Session stops live at the completion site, below whole-line imports,
      # so they shift down with it.
      for stop in state.snippetSession.stops.mitems:
        stop.pos.line += lineShift

  # Widen the deletion end to the cursor when it sits past the textEdit end
  # (characters typed after the request was sent). Positions are compared as
  # (line, column) so this also covers the cursor trailing onto a later line.
  var delEndLine = endLine
  var delEndCol = endCol
  if state.cursor.line > delEndLine or
      (state.cursor.line == delEndLine and state.cursor.column > delEndCol):
    delEndLine = state.cursor.line
    delEndCol = state.cursor.column

  let startNotAfterEnd =
    startLine < delEndLine or (startLine == delEndLine and startCol <= delEndCol)
  let cursorSane =
    not (startLine == state.cursor.line and state.cursor.column < startCol)
  # The replaced range's old exclusive end, for remapping an active snippet
  # session's stops across this edit (set per delete path below).
  var oldEditEnd = BufferPosition(line: delEndLine, column: delEndCol)
  # What `.` types: the replaced characters around the cursor and the text.
  var removeBefore, removeAfter: int
  if startNotAfterEnd and cursorSane:
    removeBefore = buffer.charsBetween(
      BufferPosition(line: startLine, column: startCol), state.cursor
    )
    removeAfter = buffer.charsBetween(state.cursor, oldEditEnd)
    # Delete the replaced range [(startLine, startCol), (delEndLine, delEndCol)).
    if delEndLine == startLine:
      state.cursor = BufferPosition(line: startLine, column: startCol)
      for _ in 0 ..< delEndCol - startCol:
        let deleteResult = buffer.deleteChar(state.cursor)
        if deleteResult.isErr:
          return InsertModeResult(kind: imrError, errorMessage: deleteResult.error)
    else:
      let deleteResult = buffer.deleteBetween(
        BufferPosition(line: startLine, column: startCol), oldEditEnd
      )
      if deleteResult.isErr:
        return InsertModeResult(kind: imrError, errorMessage: deleteResult.error)
      state.cursor = BufferPosition(line: startLine, column: startCol)
  else:
    # Inconsistent state (cursor before the start, or start past the end): fall
    # back to deleting the tracked prefix backward from the cursor.
    oldEditEnd = state.cursor
    let prefixLen = menu.prefix.charLen
    for _ in 0 ..< prefixLen:
      if state.cursor.column == 0:
        break
      # Delete the char before the cursor, then move back, so a failure cannot
      # desync cursor and buffer.
      let deletePos =
        BufferPosition(line: state.cursor.line, column: state.cursor.column - 1)
      let deleteResult = buffer.deleteChar(deletePos)
      if deleteResult.isErr:
        return InsertModeResult(kind: imrError, errorMessage: deleteResult.error)
      state.cursor.column -= 1
      inc removeBefore
    startLine = state.cursor.line
    startCol = state.cursor.column

  # Insert the (expanded) text at the start position, asking for the cursor at
  # cursorCharOffset within it: the insertion measures against the line it
  # produced, where walking the text on its own would miscount a seam.
  let insertResult = buffer.insertTextEnd(
    state.cursor, insertText, cursorByte = insertText.charToBytePos(cursorCharOffset)
  )
  if insertResult.isErr:
    return InsertModeResult(kind: imrError, errorMessage: insertResult.error)

  state.cursor = insertResult.get.cursor

  if state.snippetSession.active:
    # This commit landed inside an active session (e.g. completing a word in a
    # placeholder, or a cycling preview): remap the stops across the
    # replacement. The current default can no longer be pending.
    let editStart = BufferPosition(line: startLine, column: startCol)
    let newEnd = insertResult.get.insertEnd
    let curBefore = state.snippetSession.stops[state.snippetSession.index]
    remapAfterEdit(state.snippetSession, editStart, oldEditEnd, newEnd)
    # The generic remap clamps swallowed stops and shifts later ones, but
    # never resizes the stop the edit happened inside. When the replaced
    # range sat within the current stop's content (completing the word typed
    # into a placeholder), restore the stop over the inserted text so
    # Shift-Tab re-selection and the highlight match the buffer.
    if curBefore.pos.line == editStart.line and oldEditEnd.line == editStart.line and
        newEnd.line == editStart.line and curBefore.pos.column <= editStart.column and
        oldEditEnd.column <= curBefore.pos.column + curBefore.len:
      state.snippetSession.stops[state.snippetSession.index] = SnippetStop(
        num: curBefore.num,
        pos: curBefore.pos,
        len: curBefore.len + newEnd.column - oldEditEnd.column,
      )
    state.snippetSession.defaultPending = false

  # Start a snippet session when the commit expanded tabstops worth cycling:
  # more than one stop, or a single placeholder whose default should be
  # replaced by typing. A lone bare `$n` / `$0` adds nothing over the plain
  # cursor placement above.
  if snippetStops.len > 0 and snippetStops[0].num >= 1 and
      (snippetStops.len >= 2 or snippetStops[0].len > 0):
    var resolved = newSeq[SnippetStop](snippetStops.len)
    for i, s in snippetStops:
      let pos = charOffsetToBufferPos(insertText, s.offset, startLine, startCol)
      # `len` is a single-line column span. A default that wraps across lines
      # cannot be represented that way (pos.column + len would overshoot), so
      # treat it as a bare stop with no selectable default: the cursor still
      # lands at its end, but it is not highlighted or replaced wholesale.
      let endPos =
        charOffsetToBufferPos(insertText, s.offset + s.len, startLine, startCol)
      let lineLen = if endPos.line == pos.line: s.len else: 0
      resolved[i] = SnippetStop(num: s.num, pos: pos, len: lineLen)
    state.snippetSession = SnippetSession(
      active: true, stops: resolved, index: 0, defaultPending: resolved[0].len > 0
    )

  # What `.` types. The text goes in as it is, without the completion's extra
  # edits (imports).
  var typedBefore = @[
    TypedInput(
      kind: tiText,
      removeBefore: removeBefore,
      removeAfter: removeAfter,
      text: insertText,
      cursorAt: cursorCharOffset,
    )
  ]
  if '\n' notin insertText:
    buffer.keepReindentedWord(state, moved)
    # As Vim's KEY_COMPLETE in 'indentkeys', once the completion is done.
    if not keepPopupOpen and buffer.language in BlockWordLanguages:
      buffer.reindentInSession(state)
      typedBefore.add TypedInput(kind: tiReindent)

  if keepPopupOpen:
    # Cycling preview: keep the popup open and track the inserted text as the
    # prefix for the fallback delete path and popup rendering. Multi-line inserts
    # are left untracked (the single-line fallback cannot represent them; the
    # main range-delete path is what actually runs during cycling).
    if '\n' notin insertText:
      handler.completionManager.menu.prefix = insertText
    handler.previewEnd = (buffer.id, state.cursor, buffer.contentVersion)
  else:
    handler.completionManager.cancelCompletion()
  return InsertModeResult(
    kind: imrHandled,
    modeTransition: none(EditorMode),
    typedBefore: typedBefore,
    keyConsumed: true,
  )

proc endCompletion(handler: InsertModeHandler, buffer: TextBuffer, state: EditorState) =
  ## End the completion as it stands. A candidate picked is judged as typed, as
  ## Vim's KEY_COMPLETE whichever key ends it, unless the cursor left it (a click)
  ## or something else changed the text.
  let picked =
    if handler.completionManager.menu.hasSelection:
      handler.completionManager.getSelectedEntry()
    else:
      none(CompletionEntry)
  handler.completionManager.cancelCompletion()
  if picked.isNone or buffer.language notin BlockWordLanguages or
      handler.previewEnd != (buffer.id, state.cursor, buffer.contentVersion):
    return
  let text =
    if picked.get.textEdit.isSome: picked.get.textEdit.get.newText else: picked.get.word
  if text.len == 0 or '\n' in text:
    return
  buffer.reindentInSession(state)
  state.noteReindent()
  # The key that ended it may change nothing (Ctrl-A), and is then not settled.
  state.settleTyping()
  handler.keyStart = (state.cursor, buffer.contentVersion)

proc lspCompletionAllowed(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState
): bool =
  ## While recording, LSP candidates would arrive between the typed keys and
  ## change what the next key picks, which a replay cannot reproduce. Buffer
  ## words are collected at once, so they stay.
  not handler.lsp.isNil and handler.lsp.isEnabled and
    handler.lsp.lspFeatureEnabled(state.config.lsp, buffer, completion) and
    not state.pendingInput.macroState.isRecording

proc triggerLspCompletionRequest*(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState
) =
  ## Trigger completion with LSP support
  ## Shows buffer completions immediately, then switches to LSP when response arrives

  # Skip if autocomplete is disabled
  if not state.config.autocomplete.enable:
    return

  # Extract prefix for debounce/skip check
  let prefix = prefixBeforeCursor(buffer, state.cursor.line, state.cursor.column)
  handler.completionManager.updateCompletionContext(
    buffer,
    state.cursor.line,
    state.cursor.column,
    state.config.autocomplete.lspOnlyAfterDot and
      handler.lspCompletionAllowed(buffer, state) and
      handler.lsp.hasCompletionSupport(buffer),
  )

  if handler.lspCompletionAllowed(buffer, state):
    # Check whether the LSP request can be skipped and filtered client-side
    # before the fallback triggerCompletion below starts the list over.
    if handler.completionManager.shouldSkipLspRequest(prefix):
      if handler.completionManager.lspItems.len > 0:
        # Keep server items; local candidates still depend on the cursor.
        handler.completionManager.refreshLocalCandidates(
          buffer, state.cursor.line, state.cursor.column, buffer.language
        )
        handler.completionManager.menu.prefix = prefix
        handler.completionManager.menu.setEntries(
          handler.completionManager.filterAndSortEntries(prefix)
        )
        handler.completionManager.menu.selectedIndex = 0
        handler.completionManager.menu.scrollOffset = 0
        handler.completionManager.menu.hasSelection = false
        if handler.completionManager.menu.entries.len > 0:
          handler.completionManager.state = csActive
      else:
        # LSP response not yet arrived; refresh buffer completions in place so
        # menu.prefix, the trigger position and the visible entries stay in sync
        # with the cursor while we wait.
        handler.completionManager.triggerCompletion(
          buffer, state.cursor.line, state.cursor.column, buffer.language
        )
      return

  # Without LSP (as while recording) the candidates it gave earlier go too.
  if not handler.lspCompletionAllowed(buffer, state):
    handler.completionManager.dropLspState()

  # First, show buffer completions immediately for instant feedback
  handler.completionManager.triggerCompletion(
    buffer, state.cursor.line, state.cursor.column, buffer.language
  )

  # Cancel the in-flight request; its answer is stale. Also when no new request
  # follows: recording must not take candidates a replay will not get.
  handler.completionManager.clearLspRequestPending()

  if handler.lspCompletionAllowed(buffer, state) and
      # If LSP completion is available and the server advertises completion support,
      # start an async request in background. The capability gate lives here (not in
      # the skip branch above) because that branch only filters already-received
      # lspItems client-side and never issues a fresh request.
      handler.lsp.hasCompletionSupport(buffer):
    # Sync first; skip if behind (automatic trigger, no respawn on keystroke).
    if handler.lsp.requestSyncGate(buffer, lrfCompletion, lrtAutomatic).isSome:
      return

    let reqResult =
      handler.lsp.startCompletionRequest(buffer, state.cursor.line, state.cursor.column)

    if reqResult.isOk:
      handler.completionManager.setLspRequestPending(reqResult.get, buffer.id)
    else:
      logLspDegraded("Completion request failed", reqResult.error)

proc markAutoTrigger(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState
) =
  handler.autoTrigger = some(
    AutoTriggerMark(
      window: state.activeWindow,
      bufferId: buffer.id,
      cursor: state.cursor,
      contentVersion: buffer.contentVersion,
    )
  )

proc completeTypedWord(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState
): bool =
  ## Offer candidates for the path or word before the cursor, as typing does.
  ## False when the word is too short to offer any.
  # Read in a scope of its own, so a long line is not held through the scan.
  var isPath, isShort: bool
  block:
    let line = buffer.getLine(state.cursor.line)
    isPath = extractPathPrefixBeforeCursor(line, state.cursor.column).len > 0
    isShort =
      extractPrefixBeforeCursor(line, state.cursor.column).len < AutoTriggerPrefixLength
  if isPath:
    handler.completionManager.triggerPathCompletion(
      buffer, state.cursor.line, state.cursor.column
    )
    return true
  if isShort:
    return false
  # Show buffer completions immediately, LSP will update when ready
  handler.triggerLspCompletionRequest(buffer, state)
  true

proc runAutoTrigger*(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState
) =
  ## Open the popup for the last typed character once all pending keys are
  ## processed, like Vim's TextChangedI. A replay runs within one key, so it
  ## never meets a popup it opened; recording opens none, so the replay of a
  ## recorded key does what it did then.
  let mark = handler.autoTrigger
  handler.autoTrigger = none(AutoTriggerMark)
  if mark.isNone or not state.config.autocomplete.enable or
      state.pendingInput.macroState.isRecording:
    return
  if state.mode != EditorMode.Insert or handler.completionManager.isActive():
    return
  if state.activeWindow != mark.get.window or buffer.id != mark.get.bufferId or
      buffer.contentVersion != mark.get.contentVersion or state.cursor != mark.get.cursor:
    return

  discard handler.completeTypedWord(buffer, state)

proc pollLspCompletion*(handler: InsertModeHandler, state: EditorState) =
  ## Poll for pending LSP completion response
  if handler.lsp.isNil or not handler.lsp.isEnabled:
    return

  let reqIdOpt = handler.completionManager.getLspRequestId
  if reqIdOpt.isNone:
    return

  # Responses were already drained by the single per-frame poll at the top of
  # tick(); this only reads them.
  #
  # Check for response. The raw result string is parsed directly into typed
  # CompletionItems with jsony (parseCompletionResponse), avoiding an
  # intermediate JsonNode tree for what can be a very large completion list.
  let (status, rawOpt, errorOpt) = handler.lsp.checkResponseRaw(reqIdOpt.get)
  if status == lrsPending or (status == lrsSuccess and rawOpt.isNone):
    return
  if status != lrsSuccess:
    logLspDegraded("Completion", status, errorOpt.get(""))

  if handler.completionManager.menu.hasSelection:
    # The user already picks from the list on screen: the answer must not
    # change it under them. It is answered, so there is nothing to cancel.
    handler.completionManager.lspRequestId = none(int)
    return

  # A fresh completion list obsoletes any resolve targeted at the previous
  # list's selection: without this cancel, a slow resolve response could be
  # applied to whatever entry now occupies `resolvedIndex`.
  cancelPendingRequest(handler.lsp, state.lspCache, lrfCompletionResolve)
  if status == lrsSuccess:
    let (items, isIncomplete) = parseCompletionResponse(rawOpt.get)
    handler.completionManager.setLspItems(items, isIncomplete)
  else:
    handler.completionManager.setLspItems(@[], successful = false)

proc triggerResolveRequest*(
    handler: InsertModeHandler, buffer: TextBuffer, state: EditorState
) =
  ## Trigger a completionItem/resolve request for the selected item
  if handler.lsp.isNil or
      not handler.lsp.lspFeatureEnabled(state.config.lsp, buffer, completion):
    return
  if not handler.completionManager.needsResolve():
    return

  let rawJsonOpt = handler.completionManager.getSelectedRawJson()
  if rawJsonOpt.isNone:
    return

  let ctxRes = startContextualRequestOnCache(
    handler.lsp,
    state.lspCache,
    lrfCompletionResolve,
    buffer,
    proc(): Result[int, string] =
      handler.lsp.startCompletionResolveRequest(buffer, rawJsonOpt.get),
    validModes = {EditorMode.Insert},
    trigger = lrtUserAction,
  )
  if ctxRes.isOk:
    handler.completionManager.resolvedIndex =
      handler.completionManager.menu.selectedIndex

proc pollLspResolve*(handler: InsertModeHandler, state: EditorState) =
  ## Poll for pending completionItem/resolve response
  if handler.lsp.isNil or not handler.lsp.isEnabled:
    return

  if not state.lspCache.pending.hasKey(lrfCompletionResolve):
    return

  let ctx = state.lspCache.pending[lrfCompletionResolve]

  # Responses were already drained by the single per-frame poll at the top of
  # tick(); this only reads them.
  let (status, resultOpt, errorOpt) = handler.lsp.checkResponse(ctx.requestId)

  case status
  of lrsPending:
    discard
  of lrsSuccess:
    state.lspCache.pending.del(lrfCompletionResolve)
    # updateResolvedEntry gates on entry identity (menu word == resolved word);
    # a version drift while resolve is in flight doesn't invalidate that item.
    let buf = state.activeWindow.buffer
    if buf.isNil or buf.id != ctx.bufferId:
      return
    if state.mode != EditorMode.Insert:
      return
    if resultOpt.isSome:
      let resolved = parseCompletionItem(resultOpt.get)
      handler.completionManager.updateResolvedEntry(resolved)
      handler.completionManager.updateDocPanel()
  of lrsError, lrsTimeout:
    state.lspCache.pending.del(lrfCompletionResolve)
    logLspDegraded("Completion resolve", status, errorOpt.get(""))

proc isCtrlN(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+N
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    keyCombo.char.toLowerAscii == "n"

proc isCtrlP(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+P
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    keyCombo.char.toLowerAscii == "p"

proc isCtrlA(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+A
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    keyCombo.char.toLowerAscii == "a"

proc isCtrlAt(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+@ (arrives as Ctrl+Space).
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and keyCombo.char == " "

proc isCtrlW(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+W (delete word backward)
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    keyCombo.char.toLowerAscii == "w"

proc isCtrlU(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+U (delete to line start)
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    keyCombo.char.toLowerAscii == "u"

proc isCtrlT(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+T (indent line)
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    keyCombo.char.toLowerAscii == "t"

proc isCtrlD(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+D (dedent line)
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    keyCombo.char.toLowerAscii == "d"

proc isCtrlE(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+E (insert char from below)
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    keyCombo.char.toLowerAscii == "e"

proc isCtrlY(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+Y (insert char from above)
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    keyCombo.char.toLowerAscii == "y"

proc isCtrlR(keyCombo: KeyCombo): bool =
  ## Check if key is Ctrl+R (signature help)
  not keyCombo.isSpecial and kmCtrl in keyCombo.modifiers and
    keyCombo.char.toLowerAscii == "r"

proc shouldTriggerSignatureHelp*(keyCombo: KeyCombo): bool =
  ## Check if the typed character should trigger signature help
  if keyCombo.isSpecial or keyCombo.modifiers != {}:
    return false
  let ch = keyCombo.char.asciiChar
  ch.isSome and isTriggerChar(ch.get)

proc shouldRetriggerSignatureHelp*(keyCombo: KeyCombo): bool =
  ## Check if the typed character should retrigger signature help
  if keyCombo.isSpecial or keyCombo.modifiers != {}:
    return false
  let ch = keyCombo.char.asciiChar
  ch.isSome and isRetriggerChar(ch.get)

proc doing(
    res: sink InsertModeResult,
    handler: InsertModeHandler,
    buffer: TextBuffer,
    key: KeyCombo,
    does: SpecialKey,
): InsertModeResult =
  ## `res` of the edit `does` makes, recorded as `key`, which is bound to it.
  ## `.` types `key` again, and the `.` register reads what it did.
  result = res
  if result.kind != imrHandled or buffer.contentVersion == handler.keyStart.version:
    return
  result.typedBefore = @[
    TypedInput(
      kind: tiKey,
      key: key,
      does: some(does),
      tookCloser: result.typedBefore.anyIt(it.kind == tiKey and it.tookCloser),
      splitPair: result.typedBefore.anyIt(it.kind == tiKey and it.splitPair),
    )
  ]
  result.keyConsumed = true

proc handleInsertModeKey*(
    handler: InsertModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    keyCombo: KeyCombo,
): InsertModeResult =
  ## Main entry point for handling Insert mode key presses.
  ## Macro recording is captured centrally in `handler.handleKeyCombo`.

  # Only the last key of a batch counts for the frame's auto-trigger.
  handler.autoTrigger = none(AutoTriggerMark)
  handler.keyStart = (state.cursor, buffer.contentVersion)
  # A completion under way sees every key first. It takes the keys that pick
  # from what it shows or edit the word; while a request is still in flight it
  # shows nothing, so there is nothing to pick.
  if handler.completionManager.isActive():
    let shown = handler.completionManager.menu.entries.len > 0

    # Ctrl+N, Down, or Tab - highlight the next item and preview it into the
    # buffer (replacing any previous preview). The final commit (Enter / typing)
    # re-applies the textEdit range and additionalTextEdits.
    if shown and (
      keyCombo.isCtrlN or (keyCombo.isSpecial and keyCombo.special == skDown) or (
        keyCombo.isSpecial and keyCombo.special == skTab and
        kmShift notin keyCombo.modifiers
      )
    ):
      # First Tab activates selection mode (highlights item 0)
      if not handler.completionManager.menu.hasSelection:
        handler.completionManager.menu.hasSelection = true
      else:
        handler.completionManager.selectNext()
      let res = handler.commitCompletion(buffer, state, keepPopupOpen = true)
      handler.completionManager.updateDocPanel()
      handler.triggerResolveRequest(buffer, state)
      return res

    if shown and (
      keyCombo.isCtrlP or (keyCombo.isSpecial and keyCombo.special == skUp) or (
        keyCombo.isSpecial and keyCombo.special == skTab and
        kmShift in keyCombo.modifiers
      ) or (keyCombo.isSpecial and keyCombo.special == skBackTab)
    ):
      # Ctrl+P, Up, or Shift+Tab/BackTab - highlight the previous item and preview
      # it into the buffer (same as forward cycling).
      # First Shift+Tab activates selection mode (highlights item 0)
      if not handler.completionManager.menu.hasSelection:
        handler.completionManager.menu.hasSelection = true
      else:
        handler.completionManager.selectPrevious()
      let res = handler.commitCompletion(buffer, state, keepPopupOpen = true)
      handler.completionManager.updateDocPanel()
      handler.triggerResolveRequest(buffer, state)
      return res

    if shown and handler.completionManager.menu.hasSelection and keyCombo.isSpecial and
        keyCombo.special == skEnter:
      # Enter confirms the highlighted item. With none highlighted it ends the
      # completion below and breaks the line, as in Vim.
      return handler.commitCompletion(buffer, state)

    if not shown and handler.completionManager.isPendingLsp and
        (keyCombo.isCtrlN or keyCombo.isCtrlP):
      # The completion Ctrl+N/Ctrl+P would start is already under way.
      return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

    if keyCombo.isSpecial and keyCombo.special == skBackspace:
      # Backspace - update filter or cancel if prefix is empty. This popup
      # branch runs before the snippet session block below, so an active
      # session must remap its stop coordinates across the edit here too
      # (typing into a placeholder re-opens the popup, making this the
      # common in-session Backspace path).
      let backspaceResult =
        if state.snippetSession.active:
          handler.backspaceInSession(buffer, state, keyCombo)
        else:
          handler.handleBackspace(buffer, state, keyCombo)
      if handler.completionManager.isPathCompletion:
        # Re-check path context after backspace
        if pathPrefixBeforeCursor(buffer, state.cursor.line, state.cursor.column).len > 0:
          handler.completionManager.triggerPathCompletion(
            buffer, state.cursor.line, state.cursor.column
          )
        else:
          handler.completionManager.cancelCompletion()
      elif handler.completionManager.completeAfterBackspace(
        buffer,
        state.cursor.line,
        state.cursor.column,
        canTrigger = state.config.autocomplete.enable,
      ):
        handler.triggerLspCompletionRequest(buffer, state)
      return backspaceResult

    if not keyCombo.isSpecial and keyCombo.modifiers == {}:
      # Regular character input while completion is active
      let hasSelection = handler.completionManager.menu.hasSelection
      let wasPathCompletion = handler.completionManager.isPathCompletion
      var typedBefore: seq[TypedInput]

      if hasSelection and not wasPathCompletion:
        # Confirm the highlighted item, then type the new character after it.
        # Path completion keeps filtering as you type, so it is not committed.
        let commitResult = handler.commitCompletion(buffer, state)
        if commitResult.kind != imrHandled:
          return commitResult
        typedBefore.add commitResult.typedBefore

      # Insert the new character. When a snippet session is active (possibly
      # just started by the commit above), the session insert replaces a
      # pending placeholder default and keeps the stops remapped.
      let versionBefore = buffer.contentVersion
      let insertResult =
        if state.snippetSession.active:
          handler.insertCharInSession(buffer, state, keyCombo.char)
        else:
          handler.handleCharacterInsertion(buffer, state, keyCombo.char)
      if insertResult.kind != imrHandled:
        return insertResult
      typedBefore.add insertResult.typedBefore

      # Re-trigger completion with new prefix. A closing character stepped
      # over changes nothing and ends it, as an arrow does.
      if buffer.contentVersion == versionBefore or
          not handler.completeTypedWord(buffer, state):
        handler.completionManager.cancelCompletion()
      return InsertModeResult(
        kind: imrHandled,
        modeTransition: none(EditorMode),
        typedBefore: typedBefore,
        keyConsumed: insertResult.keyConsumed,
      )

    # Any other key ends the completion and is handled as if no popup were
    # open, as in Vim.
    handler.endCompletion(buffer, state)

  if state.snippetSession.active:
    # Snippet tabstop session. The completion popup's keys above take
    # precedence while it is open; here Tab/Shift-Tab navigate the stops,
    # typed characters replace a pending placeholder default, and remappable
    # edits (Backspace, Delete, Enter) keep the stop coordinates in sync. Any
    # other key ends the session and falls through to the normal handling.
    template session(): untyped =
      state.snippetSession

    if keyCombo.isSpecial and keyCombo.special == skTab and
        kmShift notin keyCombo.modifiers:
      if session.index + 1 < session.stops.len:
        inc session.index
        landOnCurrentStop(buffer, state)
        # Landing on the last stop with nothing left to replace (typically
        # $0) finishes the snippet; with a default the session stays alive so
        # the next keystroke can still replace it.
        if session.index == session.stops.high and session.stops[session.index].len == 0:
          session.active = false
        return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))
      # No stop left to jump to: end the session and fall through to the
      # normal Tab handling (indentation), the "jumpable ? jump : tab"
      # fallback convention of vsnip/LuaSnip-style snippet plugins.
      session.active = false

    if keyCombo.isSpecial and (
      keyCombo.special == skBackTab or
      (keyCombo.special == skTab and kmShift in keyCombo.modifiers)
    ):
      if session.index > 0:
        dec session.index
        landOnCurrentStop(buffer, state)
      return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

    if not keyCombo.isSpecial and keyCombo.modifiers == {}:
      let versionBefore = buffer.contentVersion
      let insertResult = handler.insertCharInSession(buffer, state, keyCombo.char)
      if insertResult.kind != imrHandled:
        return insertResult
      # Mirror the normal character path's auto-completion trigger so the
      # popup keeps working inside placeholders.
      if buffer.contentVersion != versionBefore:
        handler.markAutoTrigger(buffer, state)
      return insertResult

    if keyCombo.isSpecial and keyCombo.special == skBackspace:
      return handler.backspaceInSession(buffer, state, keyCombo)

    if keyCombo.isSpecial and keyCombo.special == skDelete:
      if session.defaultPending and session.stops[session.index].len > 0:
        # Selection-delete semantics: Delete on a pending default wipes it,
        # matching Backspace and the typed-char path.
        let pendingResult = deletePendingDefault(buffer, state)
        if pendingResult.isErr:
          return InsertModeResult(kind: imrError, errorMessage: pendingResult.error)
        return InsertModeResult(
          kind: imrHandled,
          modeTransition: none(EditorMode),
          typedBefore: pendingResult.get,
          keyConsumed: true,
        )
      let curBefore = session.stops[session.index]
      var deleted: Result[Option[BufferPosition], string]
      buffer.keepingReindentedWord(state):
        deleted = deleteAtCursor(buffer, state)
      if deleted.isErr:
        return InsertModeResult(kind: imrError, errorMessage: deleted.error)
      let res = InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))
      if deleted.get.isNone:
        # The last line had no break to take; nothing moved.
        return res
      let oldEnd = deleted.get.get
      remapAfterEdit(session, state.cursor, oldEnd, state.cursor)
      # Shrink the current stop if the deleted character sat inside it (see the
      # backspace path). handleDelete leaves the cursor in place, so the deleted
      # column is the cursor column itself. The len > 0 guard skips the case
      # where the remap's swallowed-stop branch already zeroed the length
      # (deleting at the stop's start).
      if oldEnd.line == state.cursor.line and oldEnd.column == state.cursor.column + 1 and
          curBefore.pos.line == state.cursor.line and
          curBefore.pos.column <= state.cursor.column and
          state.cursor.column < curBefore.pos.column + curBefore.len and
          session.stops[session.index].len > 0:
        dec session.stops[session.index].len
      return res

    if keyCombo.isSpecial and keyCombo.special == skEnter:
      # A pending default is selected, so Enter replaces it before splitting
      # the line (same selection semantics as typing or Backspace).
      let pendingResult = deletePendingDefault(buffer, state)
      if pendingResult.isErr:
        return InsertModeResult(kind: imrError, errorMessage: pendingResult.error)
      let before = state.cursor
      let curBefore = session.stops[session.index]
      # Bracket-pair splitting inserts a second newline past the cursor plus
      # reindentation on both lines, an edit shape the [before, cursor) remap
      # below cannot represent: suppress it for this newline.
      let savedBracketSplit = state.bracketSplit
      state.bracketSplit = bsmDisable
      var res = handler.handleNewline(buffer, state)
      res.typedBefore = pendingResult.get
      state.bracketSplit = savedBracketSplit
      remapAfterEdit(session, before, before, state.cursor)
      # A newline struck inside the current stop's typed content splits it
      # across lines, which the single-line `len` cannot represent: collapse it
      # to a bare stop (the same treatment a multi-line default gets at commit).
      if curBefore.pos.line == before.line and curBefore.pos.column < before.column and
          before.column < curBefore.pos.column + curBefore.len:
        session.stops[session.index].len = 0
      return res

    if keyCombo.isCtrlN or keyCombo.isCtrlP:
      # Manual completion trigger: keep the session alive, matching the
      # auto-trigger in the typed-char path above — committing the result
      # remaps the stops. (The popup is not open here: open-popup keys are
      # handled before this block.)
      handler.triggerLspCompletionRequest(buffer, state)
      return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

    # Anything else (Escape, motions, edit commands, mode switches) ends the
    # session and is handled normally below.
    session.active = false

  if keyCombo.isCtrlN:
    # Ctrl+N - start a completion
    # Show buffer completions immediately, LSP will update when ready
    handler.triggerLspCompletionRequest(buffer, state)
    return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

  if keyCombo.isCtrlP:
    # Ctrl+P - trigger completion like Ctrl+N
    # Show buffer completions immediately, LSP will update when ready
    handler.triggerLspCompletionRequest(buffer, state)
    return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

  if keyCombo.isCtrlW:
    # Ctrl+W - delete word backward
    handler.completionManager.cancelCompletion()
    deleteWordBackward(buffer, state)
    return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

  if keyCombo.isCtrlU:
    # Ctrl+U - delete to line start
    handler.completionManager.cancelCompletion()
    deleteToLineStart(buffer, state)
    return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

  if keyCombo.isCtrlT or keyCombo.isCtrlD:
    # Ctrl+T - indent line, Ctrl+D - dedent line
    handler.completionManager.cancelCompletion()
    let indentRes = buffer.changeIndent(state, deeper = keyCombo.isCtrlT)
    if indentRes.isErr:
      state.statusMessage = indentRes.error
    return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

  if keyCombo.isCtrlE or keyCombo.isCtrlY:
    # Ctrl+E / Ctrl+Y - insert the character from the line below / above; `.`
    # types that character again, not the one at its own place.
    handler.completionManager.cancelCompletion()
    let before = state.cursor
    let copied =
      if keyCombo.isCtrlE:
        insertCharFromBelow(buffer, state)
      else:
        insertCharFromAbove(buffer, state)
    if not copied:
      return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))
    let line = buffer.getLine(before.line)
    let text = line.charSubStr(before.column, state.cursor.column - before.column)
    return InsertModeResult(
      kind: imrHandled,
      modeTransition: none(EditorMode),
      typedBefore: @[TypedInput(kind: tiText, text: text, cursorAt: text.charLen)],
      keyConsumed: true,
    )

  if keyCombo.isCtrlR:
    # Ctrl+R - trigger signature help (LSP)
    handler.completionManager.cancelCompletion()
    if not handler.lsp.isNil and
        handler.lsp.lspFeatureEnabled(state.config.lsp, buffer, signatureHelp):
      let cursorLine = state.cursor.line
      let cursorCol = state.cursor.column
      let ctxRes = startContextualRequestOnCache(
        handler.lsp,
        state.lspCache,
        lrfSignatureHelp,
        buffer,
        proc(): Result[int, string] =
          handler.lsp.startSignatureHelpRequest(buffer, cursorLine, cursorCol),
        validModes = {EditorMode.Insert},
        cursor = some(BufferPosition(line: cursorLine, column: cursorCol)),
        ignoreContentVersion = true,
        trigger = lrtUserAction,
      )
      if ctxRes.isOk:
        # Sync the auto-poll tracker so requestSignatureHelpFromLsp does not
        # fire a redundant follow-up request for the same position/contentVersion
        # once this response arrives.
        state.lspCache.signatureHelpPoll.markRequestIssued(
          cursorLine, cursorCol, buffer.contentVersion, getMonoTime()
        )
    return InsertModeResult(kind: imrHandled, modeTransition: none(EditorMode))

  if keyCombo.isCtrlO:
    # Ctrl+O - execute one Normal mode command then return to Insert mode
    handler.closeInsertPopups()
    return InsertModeResult(
      kind: imrHandled, modeTransition: some(EditorMode.Normal), isCtrlOExit: true
    )

  if keyCombo.isCtrlA or keyCombo.isCtrlAt:
    # Ctrl+A - type what was inserted last again; Ctrl+@ - and leave Insert
    handler.completionManager.cancelCompletion()
    return InsertModeResult(kind: imrTypeAgain, thenLeave: keyCombo.isCtrlAt)

  # Resolve through the shared built-in decode entry (`resolveBuiltin`), the
  # same path Normal/Visual/Replace use. Insert has no built-in sequences, but a
  # user `:imap` may bind a multi-key command, so the FSM-backed entry (not a
  # plain single-key lookup) is still required. Only `rrCommand` carries a
  # binding to dispatch; every other result falls through to character insert,
  # matching the previous `findBinding` `none` path exactly.
  let route = handler.keyBindingRegistry.resolveBuiltin(EditorMode.Insert, keyCombo)
  if route.kind == rrCommand:
    let cmd = route.command
    case cmd.kind
    of ctModeSwitch:
      return handler.handleModeSwitch(cmd.targetMode)
    of ctOverlaySwitch:
      # Overlay switches not supported in insert mode
      return InsertModeResult(kind: imrUnhandled)
    of ctMotion:
      # Cancel completion on motion
      handler.completionManager.cancelCompletion()
      return handler.handleMotion(buffer, state, cmd.motion)
    of ctAction, ctCustom:
      # Handle action commands (e.g., from :imap)
      handler.completionManager.cancelCompletion()
      # Command mode command alias bridge: `exec.cmdline.<alias>` runs
      # `:<alias>` via the full command-line parser, so safety checks
      # (modified-buffer guard etc.) fire. The editor leaves Insert as Escape
      # does before the line runs (`processReplayedResult`).
      if cmd.isExecCmdline:
        return InsertModeResult(kind: imrExecCommand, execLine: cmd.execLine)
      case cmd.commandId
      of "insert.backspace":
        return handler.handleBackspace(buffer, state).doing(
            handler, buffer, keyCombo, skBackspace
          )
      of "insert.delete":
        return
          handler.handleDelete(buffer, state).doing(handler, buffer, keyCombo, skDelete)
      of "insert.newline":
        return
          handler.handleNewline(buffer, state).doing(handler, buffer, keyCombo, skEnter)
      else:
        let passthrough = lookupPassthrough(cmd.commandId)
        if passthrough.isSome and passthrough.get in KeepsTyping + LeavesTyping:
          return
            InsertModeResult(kind: imrPassthrough, passthroughKind: passthrough.get)
        return InsertModeResult(kind: imrUnhandled)
    else:
      # Other command types not supported in insert mode
      return InsertModeResult(kind: imrUnhandled)

  if not keyCombo.isSpecial and keyCombo.modifiers == {}:
    # Handle regular character insertion; the frame opens the popup for it
    # when the text changed, as Vim's TextChangedI.
    let versionBefore = buffer.contentVersion
    let insertResult = handler.handleCharacterInsertion(buffer, state, keyCombo.char)
    if insertResult.kind != imrHandled:
      return insertResult
    if buffer.contentVersion != versionBefore:
      handler.markAutoTrigger(buffer, state)
    return insertResult

  # Handle special keys
  if keyCombo.isSpecial:
    case keyCombo.special
    of skBackspace:
      return handler.handleBackspace(buffer, state, keyCombo)
    of skDelete:
      return handler.handleDelete(buffer, state)
    of skEnter:
      return handler.handleNewline(buffer, state, keyCombo)
    of skTab:
      return handler.handleTab(buffer, state)
    of skLeft:
      handler.completionManager.cancelCompletion()
      return handler.handleMotion(buffer, state, Motion.Left)
    of skRight:
      handler.completionManager.cancelCompletion()
      return handler.handleMotion(buffer, state, Motion.Right)
    of skUp:
      return handler.handleMotion(buffer, state, Motion.Up)
    of skDown:
      return handler.handleMotion(buffer, state, Motion.Down)
    of skHome:
      handler.completionManager.cancelCompletion()
      return handler.handleMotion(buffer, state, Motion.Home)
    of skEnd:
      handler.completionManager.cancelCompletion()
      return handler.handleMotion(buffer, state, Motion.End)
    of skPageUp, skPageDown:
      handler.completionManager.cancelCompletion()
      # A page as Ctrl-B/Ctrl-F, as Vim's ins_pageup/ins_pagedown.
      return handler.executeCommand(
        buffer,
        state,
        handler.motionController.viewportManager.viewport,
        if keyCombo.special == skPageUp:
          $bcScrollPageUp
        else:
          $bcScrollPageDown,
      )
    else:
      return InsertModeResult(kind: imrUnhandled)

  # Unhandled key combination
  return InsertModeResult(kind: imrUnhandled)

proc isHandled*(imResult: InsertModeResult): bool =
  ## Check if the command was handled
  imResult.kind == imrHandled

proc hasError*(imResult: InsertModeResult): bool =
  ## Check if there was an error
  imResult.kind == imrError

proc getModeTransition*(imResult: InsertModeResult): Option[EditorMode] =
  ## Get the mode transition if any
  if imResult.kind == imrHandled:
    imResult.modeTransition
  else:
    none(EditorMode)

proc getOverlayTransition*(imResult: InsertModeResult): Option[OverlayKind] =
  ## Get the overlay transition if any
  if imResult.kind == imrHandled:
    imResult.overlayTransition
  else:
    none(OverlayKind)
