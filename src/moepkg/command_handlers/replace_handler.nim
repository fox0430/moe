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

## Replace mode handler

import std/[options, strutils]

import pkg/results

import
  ../[types, modes, key_bindings, motion, command_registry, key_router, unicode_utils]
import ../buffer/[core, edit]
import ../types/editor_types
import command_passthrough, handler_types
import ../fold_open
export handler_types

type
  ReplaceModeResultKind* = enum
    rmrHandled
    rmrUnhandled
    rmrExecCommand
    rmrPassthrough ## A command the editor runs (`KeepsTyping`, `LeavesTyping`)
    rmrError

  ReplaceModeResult* = object ## Result of replace mode command execution
    case kind*: ReplaceModeResultKind
    of rmrHandled:
      modeTransition*: Option[EditorMode]
      moves*: bool
        # A move that ends what the `.` register holds even where the cursor
        # stays put (Home, End)
    of rmrUnhandled:
      discard
    of rmrExecCommand:
      execLine*: ExecLine
    of rmrPassthrough:
      passthroughKind*: PassthroughKind
    of rmrError:
      errorMessage*: string

proc newReplaceModeHandler*(
    keyBindingRegistry: KeyBindingRegistry,
    motionController: MotionController,
    commandRegistry: CommandRegistry,
): ReplaceModeHandler =
  ## Create a new Replace mode handler
  ReplaceModeHandler(
    keyBindingRegistry: keyBindingRegistry,
    motionController: motionController,
    commandRegistry: commandRegistry,
  )

proc replaceRefusal*(buffer: TextBuffer, state: EditorState, text: string): string =
  ## Why `text` cannot be typed over what is at the cursor, or "". To be asked
  ## before any of it is typed: a line break typed first would stay.
  let pos = state.cursor
  if not buffer.allowsTextTransforms and pos.line in 0 ..< buffer.len and
      pos.column < buffer.getLineLen(pos.line) and not text.allCharsInSet({'\n'}):
    rawBytesRejection("replace")
  else:
    ""

proc handleCharacterReplacement*(
    handler: ReplaceModeHandler, buffer: TextBuffer, state: EditorState, text: string
): ReplaceModeResult =
  ## Type `text`, which holds no line break, over as many characters from the
  ## cursor on. What runs past the end of the line is inserted.
  let
    pos = state.cursor
    line = buffer.getLine(pos.line)
    over = line.charSubStr(pos.column, text.charLen)
    overLen = over.charLen

  if overLen > 0:
    # Byte size needs decoding so refused for raw buffers.
    # Append past end remains allowed.
    if not buffer.allowsTextTransforms:
      return
        ReplaceModeResult(kind: rmrError, errorMessage: rawBytesRejection("replace"))
    let deleteResult = buffer.deleteRange(
      pos, BufferPosition(line: pos.line, column: pos.column + overLen - 1)
    )
    if deleteResult.isErr:
      return ReplaceModeResult(
        kind: rmrError, errorMessage: "Failed to delete text: " & deleteResult.error
      )

  let insertResult = buffer.insertTextEnd(pos, text)
  if insertResult.isErr:
    return ReplaceModeResult(
      kind: rmrError, errorMessage: "Failed to insert text: " & insertResult.error
    )

  # Backspace gives the characters back one by one, nothing for one typed past
  # the end of the line.
  var
    column = pos.column
    at = 0
  for _ in text.chars:
    var original = ""
    if at < over.len:
      let size = over.runeSizeAt(at)
      original = over[at ..< at + size]
      at += size
    state.editState.replaceHistory.add(
      ReplaceHistoryEntry(
        kind: rheReplace,
        pos: BufferPosition(line: pos.line, column: column),
        originalChar: original,
      )
    )
    inc column

  state.cursor.column = insertResult.get.cursor.column

  return ReplaceModeResult(kind: rmrHandled, modeTransition: none(EditorMode))

proc handleBackspace*(
    handler: ReplaceModeHandler, buffer: TextBuffer, state: EditorState
): ReplaceModeResult =
  ## Handle backspace in Replace mode
  ##
  ## In Vim's Replace mode, backspace restores the original character and moves cursor left.
  ## This is achieved by using the replace history.

  # Check if there's any replace history to undo
  if state.editState.replaceHistory.len == 0:
    # No history, just move cursor back (beginning of replace session)
    if state.cursor.column > 0:
      state.cursor.column -= 1
      state.openCursorLineFolds(buffer)
    elif state.cursor.line > 0:
      let prevLine = buffer.getLine(state.cursor.line - 1)
      state.cursor.line -= 1
      state.cursor.column = prevLine.charLen
    return ReplaceModeResult(kind: rmrHandled, modeTransition: none(EditorMode))

  # Pop last replace entry
  let lastEntry = state.editState.replaceHistory.pop()

  case lastEntry.kind
  of rheNewline:
    # Rejoin the split lines (raw concat — not a Vim J).
    let splitLine = lastEntry.pos.line
    if splitLine + 1 >= buffer.len:
      # Buffer shape no longer matches the marker; just restore the cursor.
      state.cursor = lastEntry.pos
      return ReplaceModeResult(kind: rmrHandled, modeTransition: none(EditorMode))

    let joinResult = buffer.joinWithNextLine(splitLine)
    if joinResult.isErr:
      state.editState.replaceHistory.add(lastEntry)
      return ReplaceModeResult(
        kind: rmrError, errorMessage: "Failed to undo newline: " & joinResult.error
      )

    state.cursor = lastEntry.pos
  of rheReplace:
    # Move cursor to the position where the character was replaced
    state.cursor = lastEntry.pos

    # Restore original character if there was one
    if lastEntry.originalChar.len > 0:
      # Delete the replacement character and restore original
      let deleteResult = buffer.deleteChar(state.cursor)
      if deleteResult.isErr:
        # Restore history entry on error
        state.editState.replaceHistory.add(lastEntry)
        return ReplaceModeResult(
          kind: rmrError,
          errorMessage: "Failed to delete character: " & deleteResult.error,
        )

      let insertResult = buffer.insertText(state.cursor, lastEntry.originalChar)
      if insertResult.isErr:
        # Restore history entry on error
        state.editState.replaceHistory.add(lastEntry)
        return ReplaceModeResult(
          kind: rmrError,
          errorMessage: "Failed to restore character: " & insertResult.error,
        )
    else:
      # Was an insertion at end of line, just delete it
      let deleteResult = buffer.deleteChar(state.cursor)
      if deleteResult.isErr:
        # Restore history entry on error
        state.editState.replaceHistory.add(lastEntry)
        return ReplaceModeResult(
          kind: rmrError,
          errorMessage: "Failed to delete character: " & deleteResult.error,
        )

  return ReplaceModeResult(kind: rmrHandled, modeTransition: none(EditorMode))

proc handleNewline*(
    handler: ReplaceModeHandler, buffer: TextBuffer, state: EditorState
): ReplaceModeResult =
  ## Handle newline in Replace mode
  ##
  ## Insert newline and move to next line
  let pos = state.cursor
  let insertResult = buffer.insertText(pos, "\n", foldJoin = fjTyped)
  if insertResult.isErr:
    return ReplaceModeResult(
      kind: rmrError, errorMessage: "Failed to insert newline: " & insertResult.error
    )

  # Anchor a marker at the split so Backspace can undo the Enter by
  # rejoining the two lines.
  state.editState.replaceHistory.add(ReplaceHistoryEntry(kind: rheNewline, pos: pos))

  # Move cursor to start of new line
  state.cursor.line += 1
  state.cursor.column = 0

  return ReplaceModeResult(kind: rmrHandled, modeTransition: none(EditorMode))

proc handleMotion*(
    handler: ReplaceModeHandler, buffer: TextBuffer, state: EditorState, motion: Motion
): ReplaceModeResult =
  ## Handle motion commands in replace mode
  let motionCmd = MotionCommand(motion: motion, count: 1)
  state.openFoldsForTypingMotion(buffer, motion)

  # At an edge Vim beeps, but the keys after it still run (ins_left).
  discard handler.motionController.moveCursorByMotion(state, motionCmd)
  return ReplaceModeResult(
    kind: rmrHandled,
    modeTransition: none(EditorMode),
    moves: motion in {Motion.Home, Motion.End},
  )

proc handleModeSwitch*(
    handler: ReplaceModeHandler, targetMode: EditorMode
): ReplaceModeResult =
  ## Handle mode switching from replace mode
  return ReplaceModeResult(kind: rmrHandled, modeTransition: some(targetMode))

proc handleReplaceModeKey*(
    handler: ReplaceModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    keyCombo: KeyCombo,
): ReplaceModeResult =
  ## Main entry point for handling Replace mode key presses.
  ## Macro recording is captured centrally in `handler.handleKeyCombo`.

  # Resolve through the shared built-in decode entry (`resolveBuiltin`), the
  # same path Normal/Visual/Insert use. Replace has no built-in sequences, but a
  # user `:rmap` may bind a multi-key command, so the FSM-backed entry (not a
  # plain single-key lookup) is still required. Only `rrCommand` carries a
  # binding to dispatch; every other result falls through to character replace,
  # matching the previous `findBinding` `none` path exactly.
  let route = handler.keyBindingRegistry.resolveBuiltin(EditorMode.Replace, keyCombo)
  if route.kind == rrCommand:
    let cmd = route.command
    case cmd.kind
    of ctModeSwitch:
      return handler.handleModeSwitch(cmd.targetMode)
    of ctOverlaySwitch:
      # Overlay switches not supported in replace mode
      return ReplaceModeResult(kind: rmrUnhandled)
    of ctMotion:
      return handler.handleMotion(buffer, state, cmd.motion)
    of ctAction:
      # A `:` command runs through the command line, as in Insert.
      if cmd.isExecCmdline:
        return ReplaceModeResult(kind: rmrExecCommand, execLine: cmd.execLine)
      let passthrough = lookupPassthrough(cmd.commandId)
      if passthrough.isSome and passthrough.get in KeepsTyping + LeavesTyping:
        return ReplaceModeResult(kind: rmrPassthrough, passthroughKind: passthrough.get)
      return ReplaceModeResult(kind: rmrUnhandled)
    else:
      # Other command types not supported in replace mode
      return ReplaceModeResult(kind: rmrUnhandled)

  # Handle regular character replacement. Committed GUI text may hold more than
  # one rune, and a line break types as Enter does.
  if not keyCombo.isSpecial and keyCombo.modifiers == {}:
    let refusal = buffer.replaceRefusal(state, keyCombo.char)
    if refusal.len > 0:
      return ReplaceModeResult(kind: rmrError, errorMessage: refusal)
    var first = true
    for line in keyCombo.char.split('\n'):
      if not first:
        let newlineResult = handler.handleNewline(buffer, state)
        if newlineResult.kind != rmrHandled:
          return newlineResult
      first = false
      if line.len > 0:
        let replaceResult = handler.handleCharacterReplacement(buffer, state, line)
        if replaceResult.kind != rmrHandled:
          return replaceResult
    return ReplaceModeResult(kind: rmrHandled, modeTransition: none(EditorMode))

  # Handle special keys
  if keyCombo.isSpecial:
    case keyCombo.special
    of skBackspace:
      return handler.handleBackspace(buffer, state)
    of skEnter:
      return handler.handleNewline(buffer, state)
    of skLeft:
      return handler.handleMotion(buffer, state, Motion.Left)
    of skRight:
      return handler.handleMotion(buffer, state, Motion.Right)
    of skUp:
      return handler.handleMotion(buffer, state, Motion.Up)
    of skDown:
      return handler.handleMotion(buffer, state, Motion.Down)
    of skHome:
      return handler.handleMotion(buffer, state, Motion.Home)
    of skEnd:
      return handler.handleMotion(buffer, state, Motion.End)
    of skPageUp, skPageDown:
      # A page as Ctrl-B/Ctrl-F, as Vim's ins_pageup/ins_pagedown.
      let ctx = CommandContext(
        buffer: buffer,
        state: state,
        viewport: handler.motionController.viewportManager.viewport,
        motionController: handler.motionController,
        keyBindingRegistry: handler.keyBindingRegistry,
      )
      let r = handler.commandRegistry.execute(
        ctx,
        if keyCombo.special == skPageUp:
          $bcScrollPageUp
        else:
          $bcScrollPageDown,
      )
      if r.isErr:
        return ReplaceModeResult(kind: rmrError, errorMessage: r.error)
      return ReplaceModeResult(kind: rmrHandled, modeTransition: none(EditorMode))
    else:
      return ReplaceModeResult(kind: rmrUnhandled)

  # Unhandled key combination
  return ReplaceModeResult(kind: rmrUnhandled)

proc isHandled*(rmResult: ReplaceModeResult): bool =
  ## Check if the command was handled
  rmResult.kind == rmrHandled

proc hasError*(rmResult: ReplaceModeResult): bool =
  ## Check if there was an error
  rmResult.kind == rmrError

proc getModeTransition*(rmResult: ReplaceModeResult): Option[EditorMode] =
  ## Get the mode transition if any
  if rmResult.kind == rmrHandled:
    rmResult.modeTransition
  else:
    none(EditorMode)
