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

## Configuration-driven editor mode policy.

import std/[deques, monotimes, options, times]

import pkg/results

import types/editor_types, buffer, logger, insert_record
import command_handlers/mode_dispatchers
import command_handlers/insert_commands
from command_handlers/insert_handler import closeInsertPopups
from key_router/types as router_types import QueuedKind
from pending_input import cancelAll

func forceInsertMode*(e: Editor): bool =
  not e.isNil and not e.config.isNil and e.config.standard.forceInsertMode

proc awaitsInsertResume(e: Editor): bool =
  ## Whether Insert or Replace waits to resume, also set aside in the typeahead
  ## (`setInsertResumeAside`). Looked for from the back, as it is behind all
  ## the keys of a macro.
  if e.state.resumesInsert:
    return true
  for i in countdown(e.keyRouter.typeahead.len - 1, 0):
    if e.keyRouter.typeahead[i].kind == qkResumeInsert:
      return true
  false

proc restsInInsert(e: Editor): bool =
  ## Whether forced Insert takes Normal mode's place. Not while Insert or Replace
  ## waits to resume: the command it waits for runs in Normal mode.
  e.forceInsertMode and not e.awaitsInsertResume

proc canForceInsertMode(e: Editor): bool =
  e.restsInInsert and e.state.overlay.isNone and not e.activeBuffer.readOnly

proc effectiveMode*(e: Editor, requestedMode: EditorMode): EditorMode =
  ## Resolve a requested mode through the configured editing policy.
  if requestedMode == EditorMode.Normal and e.canForceInsertMode:
    EditorMode.Insert
  else:
    requestedMode

proc clearInsertSessionTracking(e: Editor) =
  e.state.endInsertRecord()
  e.state.editState.visualBlockInsertContext = none(types.VisualBlockInsertContext)

proc endTypingSession(e: Editor, oldBuffer: TextBuffer) =
  ## End the Insert or Replace session typed into `oldBuffer`: close the Insert
  ## popups, commit its transaction and clear all Insert tracking state. `.`
  ## still repeats what was typed.
  if not e.handlerManager.isNil:
    e.handlerManager.insertHandler.closeInsertPopups()

  # Abort snippet and auto-indent inside the transaction so `replaceLine`
  # joins the same undo group.
  e.state.snippetSession.active = false
  clearAutoIndentIfUnedited(oldBuffer, e.state)

  if oldBuffer.inTransaction:
    let commitResult = oldBuffer.commitTransaction()
    if commitResult.isErr:
      logError "handler", "Failed to commit transaction: " & commitResult.error
      e.state.statusMessage = "Failed to commit transaction: " & commitResult.error

  # Clear all Insert tracking state regardless of entry path.
  e.state.endInsertRecord()
  e.state.editState.replaceHistory = @[]
  e.state.editState.visualBlockInsertContext = none(types.VisualBlockInsertContext)
  e.state.editState.autoIndentedLine = none(AutoIndentedLine)

proc leaveTypingSession(e: Editor, oldBuffer: TextBuffer): bool =
  ## End the Insert or Replace session typed into `oldBuffer` for a move of the
  ## focus or of the active window's buffer, as Vim's start_arrow ends the
  ## insert for a cursor move: what `.` repeats ends, the untouched auto-indent
  ## comes off, and a Visual-block insert is not copied. The mode goes on, and
  ## the next key typed starts a session where the cursor then is
  ## (`openTypingSession`). False when the session cannot commit, which the
  ## status line then says.
  if not e.handlerManager.isNil:
    e.handlerManager.insertHandler.closeInsertPopups()
  let finalized = finalizeInsertExit(oldBuffer, e.state, bieMove)
  e.state.editState.replaceHistory = @[]
  e.state.editState.autoIndentedLine = none(AutoIndentedLine)
  if finalized.isErr:
    logError "handler", finalized.error
    e.state.statusMessage = finalized.error
    return false
  if finalized.get.len > 0:
    e.state.statusMessage = finalized.get
  true

proc endTyping(e: Editor, typesOn: bool): bool =
  ## End the Insert or Replace session of the state's window, before the move
  ## that takes the focus or the buffer from it. The mode waits for where the
  ## move lands unless `typesOn` is false or the session cannot commit; then
  ## it ends in Normal mode and true is returned. A no-op when no Insert
  ## session is active. Insert waiting after Ctrl-o has no session to end; it
  ## resumes in the window moved to, as in Vim.
  if e.state.mode notin {EditorMode.Insert, EditorMode.Replace}:
    return false
  let buffer = e.state.activeWindow.buffer
  if typesOn:
    if e.leaveTypingSession(buffer):
      return false
  else:
    e.endTypingSession(buffer)
  e.state.previousMode = e.state.mode
  e.state.mode = EditorMode.Normal
  true

proc parkTyping*(e: Editor) =
  ## The state's window, which holds the mode, stops taking typing: the focus
  ## leaves it, it shows another buffer, or a viewer covers it. Its Insert or
  ## Replace session ends as Vim's start_arrow ends one for a cursor move, and
  ## the mode waits in the editor for `landTyping`, so no window but the
  ## focused one holds it. The window goes to Normal mode with its cursor
  ## where it is, as Vim's start_arrow leaves it. A session that cannot commit
  ## ends typing instead.
  let win = e.state.activeWindow
  if win.isNil or win.mode notin {EditorMode.Insert, EditorMode.Replace}:
    return
  let typing = ParkedTyping(mode: win.mode, insertStart: win.insertStart, window: win)
  if e.endTyping(typesOn = true):
    win.adjustCursorAfterInsertExit()
    return
  win.setMode(EditorMode.Normal)
  e.state.parkedTyping = some(typing)

proc finalizeModeForFocusMove*(e: Editor, typesOn = true) =
  ## Exit the current mode before the focus is handed to another window.
  ## Insert or Replace waits for where the focus lands (`parkTyping`) unless
  ## `typesOn` is false, which ends it in the window or in the wait.
  ## pendingOperator carries no buffer identity and an open transaction is
  ## per-buffer, so either would misfire on the new buffer. Visual ends as in Vim.
  let waited = e.state.parkedTyping
  if typesOn:
    e.parkTyping()
  else:
    e.state.parkedTyping = none(ParkedTyping)
    if e.endTyping(typesOn = false):
      # The finalizer leaves the cursor alone; Insert/Replace parks it one left.
      e.activeWindow.adjustCursorAfterInsertExit()

  e.activeWindow.dropSelection()

  e.state.pendingInput.cancelAll(e.keyRouter.registry)

  if typesOn and e.state.parkedTyping != waited:
    # Typing waits, and the mode it left is the one before.
    return

  # state.mode aliases activeWindow.mode; the subsequent swap re-aliases to
  # the target window's own saved mode. Only an edit mode is rewound: Normal
  # in a Terminal or viewer window would disagree with its modeState.
  e.state.previousMode = e.state.mode
  if e.state.mode.isFileEditMode:
    e.state.mode = EditorMode.Normal

proc suspendTypingForSelection*(e: Editor) =
  ## Leave the mode for a selection the mouse starts. Insert or Replace resumes
  ## after the Visual command, as Vim's do_mouse puts a Ctrl-o in front of it.
  ## What waits for another window ends.
  if e.state.mode in {EditorMode.Insert, EditorMode.Replace}:
    if not e.handlerManager.isNil:
      e.handlerManager.insertHandler.closeInsertPopups()
    let suspended = suspendInsert(e.activeBuffer, e.state)
    if suspended.isOk:
      # The selection places the cursor, not where Insert was left.
      e.state.insertResume.lineEnd = none(int)
      # The selection is the command it waits for.
      e.state.insertResume.stage = irArmed
      e.state.mode = EditorMode.Normal
      if suspended.get.len > 0:
        e.state.statusMessage = suspended.get
  # Also a session that could not commit, which it reports.
  e.finalizeModeForFocusMove(typesOn = false)

proc takesTyping(win: EditorWindow): bool =
  ## Whether Insert or Replace can go on in `win`: it shows its own text, of a
  ## buffer that can change.
  win.modeState.kind == mskNone and win.viewerEntry.isNone and not win.buffer.isNil and
    not win.buffer.readOnly

proc typingToLand(e: Editor, win: EditorWindow): Option[ParkedTyping] =
  ## What a move that lands in `win` types on in: the Insert or Replace
  ## waiting, or the Insert the configuration rests in, which has typed nothing
  ## for Ctrl-W and Ctrl-U to stop at.
  if e.state.parkedTyping.isSome:
    e.state.parkedTyping
  elif e.restsInInsert and win.mode == EditorMode.Normal:
    const nowhere = BufferPosition(line: -1, column: -1)
    some(
      ParkedTyping(
        mode: EditorMode.Insert, insertStart: InsertStart(at: nowhere, stop: nowhere)
      )
    )
  else:
    none(ParkedTyping)

proc isTypedIn*(e: Editor, buf: TextBuffer): bool =
  ## Whether a window showing `buf` is in Insert or Replace. After a move no
  ## transaction is open until the next input that types.
  for win in e.allWindows:
    if win.buffer == buf and win.mode in {EditorMode.Insert, EditorMode.Replace}:
      return true
  false

proc landTyping*(e: Editor) =
  ## Go on in the Insert or Replace waiting in the editor, or in forced Insert,
  ## if the focused window can take it, once a move lands there or its viewer
  ## closes. The cursor is placed after this, by the rules of the mode. The
  ## move ended what was typed, so the next input that types starts a session
  ## where the cursor then is (`openTypingSession`), as Vim's stop_arrow. Where
  ## Ctrl-W and Ctrl-U stop comes along, as Vim's Insstart is the editor's. A
  ## window in Terminal mode ends the wait, as a terminal job in Vim takes
  ## Insert's place.
  let win = e.activeWindow
  let waiting = e.typingToLand(win)
  if waiting.isNone:
    return
  when not defined(moe.embedded):
    if win.modeState.kind == mskTerminal and not win.isBrowsingTerminal:
      e.state.parkedTyping = none(ParkedTyping)
      return
  if win.mode in {EditorMode.Insert, EditorMode.Replace}:
    # Forced Insert has typing going on already.
    e.state.parkedTyping = none(ParkedTyping)
    return
  if not win.takesTyping:
    return
  let typing = waiting.get
  e.state.parkedTyping = none(ParkedTyping)
  # What the move ended may have shortened the line under a cursor copied
  # before it (a split's, when an auto-indent comes off): Insert rests at most
  # just past the end, as Vim's split copies the cursor Ctrl-o left.
  let
    line = clamp(win.cursor.line, 0, max(0, win.buffer.len - 1))
    column = min(win.cursor.column, win.buffer.getLineLen(line))
  if line != win.cursor.line or column != win.cursor.column:
    win.moveCursorKeepingWanted(BufferPosition(line: line, column: column))
  # Entering Insert drops the column vertical moves want, which Vim's curswant
  # keeps where typing only goes on.
  let wanted = win.wanted
  e.setMode(typing.mode)
  win.wanted = wanted
  win.insertStart = typing.insertStart
  win.insertStart.moved = true
  e.state.settleTyping()

proc enforceModePolicy*(e: Editor) =
  ## Keep an editable window in Insert when Normal mode is disabled. The next
  ## input that types starts its session (`openTypingSession`), so undo goes
  ## back to where that typing began.
  if not e.forceInsertMode or e.state.overlay.isSome:
    return

  if e.activeBuffer.readOnly:
    if e.currentMode == EditorMode.Insert:
      if e.activeBuffer.inTransaction:
        let commitResult = e.activeBuffer.commitTransaction()
        if commitResult.isErr:
          e.state.statusMessage = "Failed to commit transaction: " & commitResult.error
      e.clearInsertSessionTracking()
      e.setMode(EditorMode.Normal)
    return

  if e.currentMode == EditorMode.Normal and e.restsInInsert:
    e.setMode(EditorMode.Insert)

proc commitForcedInsertBoundary*(e: Editor): Result[void, string] =
  ## Commit the active forced-Insert transaction for undo/save boundaries. The
  ## next input that types starts another.
  if not e.forceInsertMode or e.currentMode != EditorMode.Insert or
      e.activeBuffer.readOnly:
    return ok()

  # The undo step ends what `.` repeats, so the record does not grow for the
  # whole session.
  e.state.closeInsertRecord()
  let commitResult =
    if e.state.editState.visualBlockInsertContext.isSome:
      let finalizeResult = finalizeInsertExit(e.activeBuffer, e.state, bieTyping)
      if finalizeResult.isErr:
        err(finalizeResult.error)
      else:
        ok()
    else:
      commitInsertModeBoundary(e.activeBuffer, e.state)
  if commitResult.isErr:
    return err(commitResult.error)

  ok()

proc tickForcedInsertBoundary*(e: Editor) =
  ## End a typing undo group after a short idle period, then keep Insert active.
  const UndoIdleMilliseconds = 500

  if not e.canForceInsertMode or e.currentMode != EditorMode.Insert or
      not e.activeBuffer.inTransaction or e.activeBuffer.currentTransaction.isNone or
      e.activeBuffer.currentTransaction.get.changes.len == 0 or
      e.state.editState.visualBlockInsertContext.isSome:
    return

  let idle = getMonoTime() - e.state.timing.lastInputTime
  if idle.inMilliseconds < UndoIdleMilliseconds:
    return

  let boundaryResult = e.commitForcedInsertBoundary()
  if boundaryResult.isErr:
    e.state.statusMessage = boundaryResult.error
