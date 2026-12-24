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

## Mode-specific dispatchers
##
## Houses the per-mode dispatchers that translate sub-handler results into
## HandlerResult values. These are the non-recursive part of the dispatcher
## layer: each proc here calls into a single sub-handler and converts its
## result kind to a HandlerResult. The recursive cluster (Normal mode +
## handleKeyCombo, macro playback and runtime mappings) lives in
## handler_manager.nim and result_processor.nim.
##
## dispatchSubStateMode is also kept here because it only forwards to the
## sub-state-mode dispatchers in this file.

import std/[options, strutils]

import pkg/results

when not defined(moe.embedded):
  import pkg/celina

import
  ../[
    render_utils, types, buffer, modes, key_bindings, keybind_config, filer, filetree,
    diff_viewer, recent_file_mode, command_line, visual_selection, insert_record,
    wanted_column, visual_block, fold_open, auto_pair, search_ops, cursor_util,
  ]

when not defined(moe.embedded):
  import ../terminal_mode
import ../lsp/protocol/types as lspTypes
import ../types/editor_types
# The per-mode key handlers this module forwards to come from handler_modules
# (the shared re-export surface). See handler_modules.nim for why the list is
# centralized there rather than duplicated per importer.
import handler_modules, command_passthrough

proc commitInsertModeBoundary*(
    buffer: TextBuffer, state: EditorState
): Result[void, string] =
  ## Commit one Insert-mode undo group without leaving Insert mode: snippet and
  ## auto-indent state stay active, and what `.` repeats goes on.
  if buffer.inTransaction:
    let transactionResult = buffer.commitTransaction()
    if transactionResult.isErr:
      return err("Failed to commit transaction: " & transactionResult.error)

  ok()

type BlockInsertEnd* = enum
  ## How an Insert session ends, for where a Visual-block insert leaves the
  ## cursor
  bieTyping ## Insert goes on where the cursor is (an undo step)
  bieResume ## Insert goes on after a Normal command or a command line (Ctrl-o)
  bieMove ## Insert goes on where a move of the focus or buffer lands
  bieLeave ## Insert ends, and leaving it steps back

proc gainedText(
    ctx: types.VisualBlockInsertContext, line: string, tabStop: int
): string =
  ## What `line`, the first line of a Visual-block insert, gained from where
  ## typing started, which an indent changed or rebuilt meanwhile moves, as in
  ## Vim's op_insert and op_change. Past the indent, `c` goes along with the
  ## text, and so do `I` and `A` when the indent gained characters. Otherwise
  ## `I` and `A` stay at their screen cell, so spaces turned into a tab can
  ## copy text of the line too.
  let
    before = ctx.lineBefore
    indentLen = getLineIndent(before).len
    pastIndent = ctx.area.topLeft.column > indentLen
    indentGrowth = getLineIndent(line).len - indentLen
    start =
      if line.charSubStr(0, ctx.insertColumn) == before.charSubStr(0, ctx.insertColumn):
        # Not by cell, which would skip a zero-width character typed first.
        ctx.insertColumn
      elif pastIndent and (indentGrowth > 0 or ctx.kind == vbiChange):
        ctx.insertColumn + indentGrowth
      elif ctx.kind == vbiChange:
        ctx.insertColumn
      else:
        let cell = displayWidthUpToWithTabs(before, ctx.insertColumn, tabStop)
        screenXToCharIndex(line, 0, cell, tabStop)
    gained = (line.charLen - start) - (before.charLen - ctx.insertColumn)
  if gained > 0:
    line.charSubStr(start, gained)
  else:
    ""

proc replicateBlockInsert*(
    buffer: TextBuffer, state: EditorState, ending = bieLeave
): string =
  ## End a Visual-block insert: copy what the first line gained, from where
  ## typing started, onto the block's other lines, as Vim does. Nothing is
  ## copied when the cursor left the first line or a typed Ctrl-C interrupts
  ## (Vim's op_insert and op_change). An `I` or `A` that typed
  ## something then puts the cursor on the block's top left, as Vim's
  ## op_insert, unless Insert goes on where it is (`bieTyping`), and the step
  ## back of leaving Insert leaves it there. A move (`bieMove`) takes the
  ## cursor off the block's window, so nothing is copied. Returns an error
  ## message, or "".
  if state.editState.visualBlockInsertContext.isNone:
    return ""
  let ctx = state.editState.visualBlockInsertContext.get
  state.editState.visualBlockInsertContext = none(types.VisualBlockInsertContext)
  if ending == bieMove:
    return ""
  let area = ctx.area
  if state.cursor.line != area.firstLine or area.firstLine >= buffer.len or
      state.interrupted:
    return ""
  let
    typed = ctx.gainedText(buffer.getLine(area.firstLine), state.tabStop)
    lastLine = min(area.lastLine, buffer.len - 1)
  if typed.len == 0:
    return ""
  if lastLine > area.firstLine:
    let kind = ctx.kind
    var below = area
    below.firstLine.inc
    below.lastLine = lastLine
    let replicated = buffer.rewriteBlock(
      below,
      state.tabStop,
      kind.copyUse,
      proc(area: BlockArea, text: string, cut: BlockLine): string =
        area.typedInto(cut, text, typed, kind),
    )
    if replicated.isErr:
      return replicated.error
  if ctx.kind != vbiChange and ending != bieTyping:
    let aimed = state.aim
    state.cursor = area.topLeft
    if ending == bieResume:
      # Vim's op_insert leaves curswant where typing ended.
      state.wanted = aimed
    else:
      state.activeWindow.placeCursorOnInsertExit()

proc finalizeInsertExit*(
    buffer: TextBuffer, state: EditorState, ending = bieLeave
): Result[string, string] =
  ## Shared leaving-Insert cleanup: snippet/auto-indent teardown, the end of what
  ## `.` repeats, visual-block replication and transaction commit.
  ## `bieTyping` is for a boundary that goes on in Insert, where no Escape
  ## keeps the column after the auto-indent taken off.
  ##
  ## ok carries a non-fatal warning to surface (empty when clean), which must
  ## not block the mode transition. err is a fatal commit failure.
  state.snippetSession.active = false
  state.endInsertRecord()

  clearAutoIndentIfUnedited(buffer, state, keepColumn = ending != bieTyping)

  # Not typed, so `.` repeats what was typed, not the copies.
  let replicationError = replicateBlockInsert(buffer, state, ending)

  if buffer.inTransaction:
    let transactionResult = buffer.commitTransaction()
    if transactionResult.isErr:
      return err("Failed to commit transaction: " & transactionResult.error)

  if replicationError.len > 0:
    # A replication edit failed partway; the transaction was still committed
    # above (rolling the session back would also lose the user's typed text),
    # so report the partial replication after the commit as a warning only.
    return ok("Failed to replicate visual block insert: " & replicationError)

  ok("")

proc leaveInsertForCtrlO(state: EditorState, buffer: TextBuffer) =
  ## Vim's Ctrl-o keeps for vertical motions the column the cursor showed on
  ## in Insert, a tab's first cell. Past the end of the line, it puts the
  ## cursor on the last character for the Normal command, and Insert goes back
  ## past the end if it resumes there (ins_at_eol). Elsewhere the cursor stays
  ## where it is.
  let
    wanted = state.aim
    lineLen = buffer.getLine(state.cursor.line).charLen
  if state.cursor.column < lineLen:
    state.insertResumeLineEnd = none(int)
  else:
    state.insertResumeLineEnd = some(state.cursor.line)
    state.cursor.column = max(0, lineLen - 1)
  state.wanted = wanted

proc leaveInsert*(
    manager: HandlerManager, editor: Editor, target = EditorMode.Normal
): HandlerResult =
  ## Leave Insert as Escape does. A count types the record again first
  ## (`3ifoo`, `2o`), unless a typed Ctrl-C interrupts, as Vim's ins_esc.
  let buffer = editor.activeBuffer
  let state = editor.state
  manager.insertHandler.closeInsertPopups()
  let times = state.editState.typing.repeatsLeft
  if state.interrupted:
    state.editState.typing.repeatsLeft = 0
  elif target == EditorMode.Normal and state.editState.typing.open and times > 0:
    state.editState.typing.repeatsLeft = 0
    let record = state.editState.insertRecord
    return HandlerResult(
      kind: hrRepeatInsert,
      repeatTyped: record.typed,
      repeatTimes: times,
      repeatNewLine:
        if record.entry.kind in {ieOpenBelow, ieOpenAbove}:
          some(state.editState.typing.linesBelow)
        else:
          none(int),
      repeatLeave: true,
    )
  let finalizeResult = finalizeInsertExit(buffer, state)
  # Even on failure, allow the mode transition so the user is not stuck in Insert.
  HandlerResult(
    kind: hrHandled,
    modeTransition: some(target),
    statusMessage:
      if finalizeResult.isErr: finalizeResult.error else: finalizeResult.get,
  )

proc typeText*(
    manager: HandlerManager, editor: Editor, typed: TypedInput
): HandlerResult =
  ## Put text in at the cursor as typed (a paste, or text `.` types again).
  let state = editor.state
  state.noteOutsideChange()
  let at = state.cursor
  state.anchorEdits(editor.activeBuffer)
  let r = typeTextAgain(editor.activeBuffer, state, typed)
  if r.isErr:
    editor.activeBuffer.dropEditAnchor()
    return HandlerResult(kind: hrError, errorMessage: r.error)
  state.openFoldsOfEdits(editor.activeBuffer)
  state.noteTyped([typed], at)
  state.settleTyping()
  HandlerResult(kind: hrHandled, modeTransition: none(EditorMode), statusMessage: "")

proc typeReindent*(manager: HandlerManager, editor: Editor): HandlerResult =
  ## Give the cursor's line its closer's indent again, as typing the closer
  ## first on the line did (`.` judges it where it types).
  let state = editor.state
  state.noteOutsideChange()
  state.anchorEdits(editor.activeBuffer)
  let r = reindentTyped(editor.activeBuffer, state)
  if r.isErr:
    editor.activeBuffer.dropEditAnchor()
    return HandlerResult(kind: hrError, errorMessage: r.error)
  state.openFoldsOfEdits(editor.activeBuffer)
  state.noteReindent()
  state.settleTyping()
  HandlerResult(kind: hrHandled, modeTransition: none(EditorMode), statusMessage: "")

proc typeRight*(manager: HandlerManager, editor: Editor): HandlerResult =
  ## Step right as typed (a closing character `.` steps over again), unless at
  ## the end of the line. Recorded only when the cursor moved, as Vim's
  ## ins_right.
  let state = editor.state
  state.noteOutsideChange()
  let line = editor.activeBuffer.getLine(state.cursor.line)
  if state.cursor.column < line.charLen:
    state.cursor.column = line.stepRight(state.cursor.column)
    state.noteRight()
  state.settleTyping()
  HandlerResult(kind: hrHandled, modeTransition: none(EditorMode), statusMessage: "")

proc handleInsertMode*(
    manager: HandlerManager, editor: Editor, keyCombo: KeyCombo
): HandlerResult =
  ## Handle Insert mode input
  let buffer = editor.activeBuffer
  let state = editor.state
  state.noteOutsideChange()
  let r = manager.insertHandler.handleInsertModeKey(buffer, state, keyCombo)
  case r.kind
  of imrHandled:
    # Check if we're leaving Insert mode
    if r.modeTransition.isSome and r.modeTransition.get != EditorMode.Insert:
      # Forced Insert mode uses Ctrl-o as its built-in route to Command mode.
      # It ends a Visual-block insert, as in Vim.
      if state.config.standard.forceInsertMode and r.isCtrlOExit:
        state.closeInsertRecord()
        let replicationError = replicateBlockInsert(buffer, state, bieResume)
        # Insert goes on after the command line, as Ctrl-o resumes it.
        state.resumeTyping(state.cursor)
        return HandlerResult(
          kind: hrHandled,
          modeTransition: none(EditorMode),
          overlayTransition: some(OverlayKind.okCommand),
          statusMessage:
            if replicationError.len > 0:
              "Failed to replicate visual block insert: " & replicationError
            else:
              "",
        )

      # Ctrl-o ends Insert for one Normal command, as Vim's does, and Insert
      # resumes with a new session once it is done (settleInsertResume). A
      # session that cannot commit leaves Insert as Escape does, cursor and
      # all, without the wait, so Insert does not resume over the open
      # transaction. The count is not typed again.
      if r.isCtrlOExit:
        let inChange = state.editState.typing.open
        let finalizeResult = finalizeInsertExit(buffer, state, bieResume)
        if finalizeResult.isOk:
          state.leaveInsertForCtrlO(buffer)
          state.insertResume = irWaiting
          state.insertResumeInChange = inChange
        return HandlerResult(
          kind: hrHandled,
          modeTransition: r.modeTransition,
          statusMessage:
            if finalizeResult.isErr: finalizeResult.error else: finalizeResult.get,
        )

      return manager.leaveInsert(editor, r.modeTransition.get)
    state.noteKey(
      buffer, keyCombo, r.typedBefore, r.keyConsumed, r.moves,
      manager.insertHandler.keyStart.cursor, manager.insertHandler.keyStart.version,
    )
    state.settleTyping()
    return HandlerResult(
      kind: hrHandled,
      modeTransition: r.modeTransition,
      overlayTransition: r.overlayTransition,
      statusMessage: "",
    )
  of imrTypeAgain:
    if state.editState.lastInserted.isNone:
      # Vim's E29; Ctrl-@ still leaves Insert.
      if not r.thenLeave:
        return HandlerResult(kind: hrError, errorMessage: NoInsertedText)
      state.statusMessage = NoInsertedText
      return manager.leaveInsert(editor)
    return HandlerResult(
      kind: hrRepeatInsert,
      repeatTyped: state.editState.lastInserted.get,
      repeatTimes: 1,
      repeatAsTyping: true,
      repeatLeave: r.thenLeave,
    )
  of imrPassthrough:
    return toHandlerResult(r.passthroughKind)
  of imrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of imrExecCommand:
    # `imap K = "bdelete"`: the line runs as by `<Esc>:bdelete<CR>`, Insert
    # being left when it runs (processReplayedResult).
    return HandlerResult(kind: hrExecCommand, execLine: r.execLine, execCommandCount: 1)
  of imrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleCommandMode*(
    manager: HandlerManager,
    buffer: TextBuffer,
    cmdResult: CommandLineResult,
    isSharedBuffer: bool = false,
    currentLine: int = 0,
    otherModifiedCount: int = 0,
): HandlerResult =
  ## Handle an already parsed Command mode input.
  ## isSharedBuffer: true if the buffer is shared across multiple windows.
  ## currentLine: 0-based cursor line, used for range substitution with '.'.
  ## otherModifiedCount: modified buffers other than `buffer` (for :qa).
  ## Map ops (hrMap*) need access to `manager.keyBindingRegistry`, so they are
  ## executed here and folded onto hrHandled/hrError; every other kind is
  ## returned as-is to the caller.
  let r = manager.commandHandler.handleCommandModeInput(
    buffer, cmdResult, isSharedBuffer, currentLine, otherModifiedCount
  )
  case r.kind
  of hrMapAdd:
    var firstError = ""
    var modeNames: seq[string] = @[]
    var rhs = ""
    for mode in r.mapAddModes:
      let err = manager.keyBindingRegistry.addRuntimeMappingExpanded(
        mode, r.mapAddLhs, r.mapAddRhs, noremap = r.mapAddNoremap, exNamesAsKeys = true
      )
      if err.len > 0:
        if firstError.len == 0:
          firstError = err
      else:
        modeNames.add(modeLabel(mode))
        rhs = manager.keyBindingRegistry.getAllRuntimeMappings(mode)[^1].rhsNotation
    if firstError.len > 0:
      if firstError == InvalidRhsError:
        firstError.add ": " & r.mapAddRhs
      return HandlerResult(kind: hrError, errorMessage: firstError)
    # Show the keys, as `:nmap` lists them, not the typed spelling.
    let lhs = parseLhs(r.mapAddLhs, manager.keyBindingRegistry.leader).keysNotation
    let note = manager.keyBindingRegistry.mapReadAsKeysNote(r.mapAddRhs)
    var msg = "Mapped in " & modeNames.join(", ") & ": " & lhs & " -> " & rhs
    if note.len > 0:
      msg.add " (" & note & ")"
    return HandlerResult(
      kind: hrHandled, modeTransition: some(EditorMode.Normal), statusMessage: msg
    )
  of hrMapRemove:
    var firstError = ""
    var modeNames: seq[string] = @[]
    for mode in r.mapRemoveModes:
      let err = manager.keyBindingRegistry.removeRuntimeMapping(mode, r.mapRemoveLhs)
      if err.len > 0:
        if firstError.len == 0:
          firstError = err
      else:
        modeNames.add(modeLabel(mode))
    if firstError.len > 0:
      return HandlerResult(kind: hrError, errorMessage: firstError)
    let lhs = parseLhs(r.mapRemoveLhs, manager.keyBindingRegistry.leader).keysNotation
    let msg = "Unmapped in " & modeNames.join(", ") & ": " & lhs
    return HandlerResult(
      kind: hrHandled, modeTransition: some(EditorMode.Normal), statusMessage: msg
    )
  of hrMapClear:
    var modeNames: seq[string] = @[]
    for mode in r.mapClearModes:
      manager.keyBindingRegistry.clearRuntimeMappings(mode)
      modeNames.add(modeLabel(mode))
    let msg = "Cleared " & modeNames.join(", ") & " mode mappings"
    return HandlerResult(
      kind: hrHandled, modeTransition: some(EditorMode.Normal), statusMessage: msg
    )
  of hrMapList:
    let prefixKeys = parseLhs(r.mapListPrefix, manager.keyBindingRegistry.leader)
    if r.mapListPrefix.len > 0 and prefixKeys.len == 0:
      return
        HandlerResult(kind: hrError, errorMessage: "Invalid key: " & r.mapListPrefix)
    var lines: seq[string] = @[]
    for mode in r.mapListModes:
      let label = modeLabel(mode)
      for m in manager.keyBindingRegistry.listRuntimeMappings(mode, r.mapListPrefix):
        lines.add(label & "  " & m)
    let msg =
      if lines.len > 0:
        lines.join("\n")
      elif r.mapListPrefix.len > 0:
        "No mapping found: " & prefixKeys.keysNotation
      else:
        "No mapping"
    return HandlerResult(
      kind: hrHandled, modeTransition: some(EditorMode.Normal), statusMessage: msg
    )
  else:
    return r

proc handleCommandMode*(
    manager: HandlerManager,
    buffer: TextBuffer,
    commandText: string,
    isSharedBuffer: bool = false,
    currentLine: int = 0,
    otherModifiedCount: int = 0,
): HandlerResult =
  ## Parse and dispatch Command mode text, including an empty `:` overlay.
  if commandText.len <= 1:
    return manager.commandHandler.handleCommandModeInput(
      buffer, commandText, isSharedBuffer, currentLine, otherModifiedCount
    )
  manager.handleCommandMode(
    buffer,
    manager.commandHandler.parser.parseAndExecute(commandText),
    isSharedBuffer,
    currentLine,
    otherModifiedCount,
  )

proc handleVisualMode*(
    manager: HandlerManager, editor: Editor, keyCombo: KeyCombo
): HandlerResult =
  ## Handle Visual mode input
  let buffer = editor.activeBuffer
  let state = editor.state
  let r =
    manager.visualHandler.handleVisualModeKey(buffer, state, editor.viewport, keyCombo)
  case r.kind
  of vmrHandled:
    # Check if we're entering Insert mode (e.g., visual block I command)
    if r.modeTransition.isSome and r.modeTransition.get == EditorMode.Insert:
      # Begin a transaction so commitTransaction() succeeds when leaving Insert mode
      # visualChange leaves its delete transaction open for Insert to type into.
      if not buffer.inTransaction:
        let transactionResult = buffer.beginTransaction(
          "Visual to insert mode", cursorPos = some(state.cursor)
        )
        if transactionResult.isErr:
          return HandlerResult(
            kind: hrError,
            errorMessage: "Failed to begin transaction: " & transactionResult.error,
          )
    return HandlerResult(
      kind: hrHandled, modeTransition: r.modeTransition, statusMessage: ""
    )
  of vmrWaitingForInput:
    # Waiting for additional character input (e.g., visual replace char)
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of vmrPassthrough:
    return toHandlerResult(r.passthroughKind, r.passthroughCount)
  of vmrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of vmrExecCommand:
    # Command mode command alias bridge fired from a Visual mode
    # (`xnoremap K = "bdelete"`). Visual mode has no buffer transaction; just
    # forward the alias.
    return HandlerResult(kind: hrExecCommand, execLine: r.execLine, execCommandCount: 1)
  of vmrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc leaveReplace*(editor: Editor, target = EditorMode.Normal): HandlerResult =
  ## Leave Replace as Escape does, what it typed being one change.
  let buffer = editor.activeBuffer
  editor.state.closeInsertRecord()
  var message = ""
  if buffer.inTransaction:
    let transactionResult = buffer.commitTransaction()
    if transactionResult.isErr:
      message = "Failed to commit transaction: " & transactionResult.error
  # Even on failure, allow the mode transition so the user is not stuck in Replace.
  HandlerResult(kind: hrHandled, modeTransition: some(target), statusMessage: message)

proc handleReplaceMode*(
    manager: HandlerManager, editor: Editor, keyCombo: KeyCombo
): HandlerResult =
  ## Handle Replace mode input
  let buffer = editor.activeBuffer
  let state = editor.state
  var keyCombo = keyCombo
  if not keyCombo.isSpecial:
    # Committed GUI text may break lines with CR or CRLF.
    keyCombo.char = buffer.normalizeNewlines(keyCombo.char)
  state.noteOutsideChange()
  let
    cursorBefore = state.cursor
    versionBefore = buffer.contentVersion
    r = manager.replaceHandler.handleReplaceModeKey(buffer, state, keyCombo)
  case r.kind
  of rmrHandled:
    if r.modeTransition.isSome and r.modeTransition.get != EditorMode.Replace:
      return editor.leaveReplace(r.modeTransition.get)
    state.noteReplaceKey(
      buffer,
      keyCombo,
      reindents = not keyCombo.isSpecial and buffer.mayReindent(keyCombo.char),
      moves = r.moves,
      cursorBefore,
      versionBefore,
    )
    return HandlerResult(
      kind: hrHandled, modeTransition: r.modeTransition, statusMessage: ""
    )
  of rmrPassthrough:
    return toHandlerResult(r.passthroughKind)
  of rmrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of rmrExecCommand:
    # `[KeyMapping.Replace] "C-s" = "w"`: the line runs as by `<Esc>:w<CR>`,
    # Replace being left when it runs (processReplayedResult).
    return HandlerResult(kind: hrExecCommand, execLine: r.execLine, execCommandCount: 1)
  of rmrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc replaceWithText*(manager: HandlerManager, editor: Editor, text: string): string =
  ## Type `text` over what is at the cursor in Replace mode, as Vim's
  ## middle click there: a character over each one, and a line break splits
  ## the line. Text that ends in a line break is put as whole lines above the
  ## cursor's instead. Returns an error message, or "".
  let
    buffer = editor.activeBuffer
    state = editor.state
  if text.endsWith('\n'):
    state.noteOutsideChange()
    state.anchorEdits(buffer)
    let inserted = buffer.insertTextEnd(
      BufferPosition(line: state.cursor.line, column: 0), text, openLine = olAbove
    )
    if inserted.isErr:
      buffer.dropEditAnchor()
      return inserted.error
    state.cursor = inserted.get.cursor
    # Its positions are those before the lines were put.
    state.editState.replaceHistory = @[]
    state.openFoldsOfEdits(buffer)
    return ""

  let lines = text.split('\n')
  let refusal = buffer.replaceRefusal(state, text)
  if refusal.len > 0:
    return refusal
  state.noteOutsideChange()
  state.anchorEdits(buffer)

  proc typeOver(key: KeyCombo): string =
    ## Returns an error message, or "".
    let
      cursorBefore = state.cursor
      versionBefore = buffer.contentVersion
      r =
        if key.isSpecial:
          manager.replaceHandler.handleNewline(buffer, state)
        else:
          manager.replaceHandler.handleCharacterReplacement(buffer, state, key.char)
    if r.kind == rmrError:
      return r.errorMessage
    state.noteReplaceKey(
      buffer, key, reindents = false, moves = r.moves, cursorBefore, versionBefore
    )

  # A line at a time: each edit costs the length of the line.
  var first = true
  for line in lines:
    if not first:
      result = typeOver(KeyCombo(isSpecial: true, special: skEnter))
    first = false
    if result.len == 0 and line.len > 0:
      result = typeOver(KeyCombo(isSpecial: false, char: line))
    if result.len > 0:
      break
  state.openFoldsOfEdits(buffer)

proc listSearchAnchor(buffer: TextBuffer, line: int, backward: bool): BufferPosition =
  ## Where /, ?, n and N in a listing of names (Filer, Buffer manager) search
  ## from: the selected row's end (its start, going back), so the selected
  ## entry is passed over.
  let column =
    if backward:
      0
    else:
      max(0, buffer.getLine(line).charLen - 1)
  BufferPosition(line: line, column: column)

proc enterListSearch(
    state: EditorState, buffer: TextBuffer, selected: int, backward: bool
): HandlerResult =
  ## Open the search prompt over a listing of names from its selected row.
  state.cursor = BufferPosition(line: selected, column: 0)
  state.enterSearchOverlay(if backward: Backward else: Forward)
  state.input.search.startPos = buffer.listSearchAnchor(selected, backward)
  HandlerResult(kind: hrHandled, overlayTransition: some(okSearch), statusMessage: "")

proc repeatListSearch(
    state: EditorState, buffer: TextBuffer, selected: var int, reverse: bool
): HandlerResult =
  ## n, or N when `reverse`, over a listing of names: select the row found.
  let
    backward = repeatDirection(state.input.search.last.direction, reverse) == Backward
    anchor = buffer.listSearchAnchor(selected, backward)
    found = state.searchLast(buffer, anchor, reverse, count = 1)
  if found.isErr:
    return HandlerResult(kind: hrError, errorMessage: state.statusMessage)
  state.cursor = BufferPosition(line: found.get.line, column: 0)
  selected = found.get.line
  HandlerResult(kind: hrHandled, modeTransition: none(EditorMode), statusMessage: "")

proc handleFilerMode*(
    manager: HandlerManager,
    filerState: FilerState,
    buffer: TextBuffer,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Filer mode input
  let r = handleFilerModeKey(
    filerState, viewportHeight, keyCombo, state.motionReservedLines()
  )
  case r.kind
  of frHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of frOpenFile:
    return HandlerResult(kind: hrFilerOpenFile, filerFilePath: r.filePath)
  of frOpenFileVSplit:
    return HandlerResult(kind: hrFilerOpenFileVSplit, filerFilePath: r.filePath)
  of frOpenFileHSplit:
    return HandlerResult(kind: hrFilerOpenFileHSplit, filerFilePath: r.filePath)
  of frOpenDirectory:
    # Directory navigation is handled within the filer state
    discard filerState.enterDirectory(r.dirPath)
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of frEnterCommand:
    # Enter command mode from filer
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of frDeleteFile:
    return HandlerResult(kind: hrFilerDeleteFile, filerDeletePath: r.deletePath)
  of frShowInfo:
    return HandlerResult(kind: hrFilerShowInfo, filerFileInfo: r.fileInfo)
  of frEnterSearch, frEnterSearchBackward:
    return state.enterListSearch(
      buffer, filerState.selectedIndex, r.kind == frEnterSearchBackward
    )
  of frRepeatSearch:
    return state.repeatListSearch(buffer, filerState.selectedIndex, r.reverse)
  of frClearSearchHighlight:
    state.hideSearchMatches()
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of frUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of frError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleFileTreeMode*(
    manager: HandlerManager,
    fileTreeState: FileTreeState,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle FileTree mode input
  let r = handleFileTreeModeKey(fileTreeState, viewportHeight, keyCombo)

  # Transfer any error from fileTree operations to the status message
  if fileTreeState.lastError.len > 0:
    state.statusMessage = fileTreeState.lastError
    fileTreeState.lastError = ""
  elif fileTreeState.isSearching:
    # Display search prompt when there is no operation error to report.
    state.statusMessage = "/" & fileTreeState.searchText
  else:
    state.statusMessage = r.statusMessage

  case r.kind
  of ftrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of ftrOpenFile:
    return HandlerResult(kind: hrFileTreeOpenFile, fileTreeFilePath: r.filePath)
  of ftrEnterCommand:
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of ftrClearSearchHighlight:
    # Double-Escape: clear the persisted search highlight. FileTree search is
    # self-contained (its own match list, not the global hlsearch gate), so the
    # clear is applied here rather than through state.input.search.
    fileTreeState.clearSearch()
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of ftrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of ftrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleLogViewerMode*(
    manager: HandlerManager,
    logState: LogViewerState,
    buffer: TextBuffer,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Log Viewer mode input
  let r = handleLogViewerModeKey(logState, buffer, state, viewportHeight, keyCombo)
  case r.kind
  of lvrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of lvrEnterCommand:
    # Enter command mode from log viewer
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of lvrEnterSearchForward:
    # Enter search overlay (forward) from log viewer
    state.enterSearchOverlay(Forward)
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of lvrEnterSearchBackward:
    # Enter search overlay (backward) from log viewer
    state.enterSearchOverlay(Backward)
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of lvrEnterVisual:
    # Enter the requested Visual variant, which starts the selection at the
    # cursor. The log buffer stays readOnly, so destructive commands are
    # blocked in the command registry. `y` / Esc / Ctrl-C return through
    # `leaveVisual`, which lands on LogViewer because processResult sets
    # previousMode here.
    return HandlerResult(
      kind: hrHandled, modeTransition: some(r.visualKind.visualMode), statusMessage: ""
    )
  of lvrQuit:
    return HandlerResult(kind: hrLogViewerQuit)
  of lvrRefresh:
    return HandlerResult(kind: hrLogViewerRefresh)
  of lvrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of lvrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleReferencesMode*(
    manager: HandlerManager,
    refState: ReferencesViewerState,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle References Viewer mode input
  let r = handleReferencesModeKey(refState, viewportHeight, keyCombo)
  case r.kind
  of rvrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of rvrEnterCommand:
    # Enter command mode from references viewer
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of rvrJumpToReference:
    return HandlerResult(
      kind: hrReferencesJumpTo,
      jumpToPath: r.targetItem.path,
      jumpToLine: r.targetItem.line,
      jumpToColumn: r.targetItem.column,
    )
  of rvrQuit:
    return HandlerResult(kind: hrReferencesQuit)
  of rvrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of rvrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleDocumentSymbolMode*(
    manager: HandlerManager,
    symState: DocumentSymbolViewerState,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Document Symbol Viewer mode input
  let r = handleDocumentSymbolModeKey(symState, viewportHeight, keyCombo)
  case r.kind
  of dsvrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of dsvrEnterCommand:
    # Enter command mode from document symbol viewer
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of dsvrQuit:
    return HandlerResult(kind: hrDocumentSymbolQuit)
  of dsvrJumpToSymbol:
    return HandlerResult(
      kind: hrDocumentSymbolJumpTo,
      symbolLine: r.targetItem.line,
      symbolColumn: r.targetItem.column,
    )
  of dsvrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of dsvrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleCallHierarchyMode*(
    manager: HandlerManager,
    chState: CallHierarchyViewerState,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Call Hierarchy Viewer mode input
  let r = handleCallHierarchyModeKey(chState, viewportHeight, keyCombo)
  case r.kind
  of chvrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of chvrEnterCommand:
    # Enter command mode from call hierarchy viewer
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of chvrQuit:
    return HandlerResult(kind: hrCallHierarchyQuit)
  of chvrJumpToItem:
    return HandlerResult(
      kind: hrCallHierarchyJumpTo,
      callHierarchyJumpUri: r.targetItem.uri,
      callHierarchyJumpLine: r.targetItem.selectionRange.start.line,
      callHierarchyJumpColumn: r.targetItem.selectionRange.start.character,
    )
  of chvrRequestIncoming:
    return HandlerResult(
      kind: hrCallHierarchyRequestIncoming, callHierarchyIncomingItem: r.targetItem
    )
  of chvrRequestOutgoing:
    return HandlerResult(
      kind: hrCallHierarchyRequestOutgoing, callHierarchyOutgoingItem: r.targetItem
    )
  of chvrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of chvrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleHelpViewerMode*(
    manager: HandlerManager,
    helpState: HelpViewerState,
    buffer: TextBuffer,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Help Viewer mode input
  let lineBefore = helpState.selectedIndex
  let r = handleHelpViewerModeKey(helpState, viewportHeight, keyCombo)
  if helpState.selectedIndex != lineBefore:
    state.cursor.column = 0
  case r.kind
  of hvrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of hvrEnterCommand:
    # Enter command mode from help viewer
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of hvrEnterSearch:
    # Enter search mode (forward) from help viewer.
    # The prompt's line is reset by enterSearchOverlay on transition.
    state.input.search.direction = Forward
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okSearch), statusMessage: ""
    )
  of hvrEnterSearchBackward:
    # Enter search mode (backward) from help viewer
    state.input.search.direction = Backward
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okSearch), statusMessage: ""
    )
  of hvrRepeatSearch:
    # As in any buffer: the help text is one, and selectedIndex its cursor line.
    let line = helpState.selectedIndex
    var pos = BufferPosition(line: line, column: state.cursor.column)
    pos.clampCursorToLastChar(buffer.getLine(line).charLen)
    let found = state.jumpToLastSearch(buffer, pos, r.reverse, count = 1)
    if found.isErr:
      return HandlerResult(kind: hrError, errorMessage: state.statusMessage)
    state.cursor = found.get
    helpState.selectedIndex = found.get.line
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of hvrClearSearchHighlight:
    # Double-Escape: clear search highlight in help viewer
    state.hideSearchMatches()
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of hvrQuit:
    return HandlerResult(kind: hrHelpViewerQuit)
  of hvrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of hvrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleBufferManagerMode*(
    manager: HandlerManager,
    bmState: BufferManagerState,
    buffer: TextBuffer,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Buffer Manager mode input
  let r = handleBufferManagerModeKey(bmState, viewportHeight, keyCombo)
  case r.kind
  of bmrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of bmrSelectBuffer:
    return
      HandlerResult(kind: hrBufferManagerSelectBuffer, selectBufferId: r.bufferNumber)
  of bmrDeleteBuffer:
    return HandlerResult(
      kind: hrBufferManagerDeleteBuffer, deleteBufferId: r.deleteBufferNumber
    )
  of bmrEnterCommand:
    # Enter command mode from buffer manager
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of bmrEnterSearch, bmrEnterSearchBackward:
    return state.enterListSearch(
      buffer, bmState.selectedIndex, r.kind == bmrEnterSearchBackward
    )
  of bmrRepeatSearch:
    return state.repeatListSearch(buffer, bmState.selectedIndex, r.reverse)
  of bmrQuit:
    return HandlerResult(kind: hrBufferManagerQuit)
  of bmrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of bmrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleBookmarkManagerMode*(
    manager: HandlerManager,
    bmState: BookmarkManagerState,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Bookmark Manager mode input
  let r = handleBookmarkManagerModeKey(bmState, viewportHeight, keyCombo)
  case r.kind
  of bkmrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of bkmrJumpToBookmark:
    return HandlerResult(
      kind: hrBookmarkManagerJump,
      bookmarkJumpBufferId: r.jumpBufferId,
      bookmarkJumpLine: r.jumpLine,
    )
  of bkmrDeleteBookmark:
    return HandlerResult(
      kind: hrBookmarkManagerDelete, bookmarkDeleteEntryIndex: r.deleteEntryIndex
    )
  of bkmrEnterCommand:
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of bkmrQuit:
    return HandlerResult(kind: hrBookmarkManagerQuit)
  of bkmrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of bkmrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleBackupManagerMode*(
    manager: HandlerManager,
    bkState: BackupManagerState,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Backup Manager mode input
  let r = handleBackupManagerModeKey(bkState, viewportHeight, keyCombo)
  case r.kind
  of bkmrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of bkmrRestore:
    return
      HandlerResult(kind: hrBackupManagerRestore, restoreBackupIndex: r.restoreIndex)
  of bkmrDelete:
    return HandlerResult(kind: hrBackupManagerDelete, deleteBackupIndex: r.deleteIndex)
  of bkmrOpenDiff:
    return HandlerResult(kind: hrBackupManagerOpenDiff, diffBackupIndex: r.diffIndex)
  of bkmrRefresh:
    return HandlerResult(kind: hrBackupManagerRefresh)
  of bkmrEnterCommand:
    # Enter command mode from backup manager
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of bkmrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of bkmrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleRecoveryManagerMode*(
    manager: HandlerManager,
    rcState: RecoveryManagerState,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Recovery Manager mode input
  let r = handleRecoveryManagerModeKey(rcState, viewportHeight, keyCombo)
  case r.kind
  of rcmrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of rcmrRestore:
    return HandlerResult(
      kind: hrRecoveryManagerRestore, restoreRecoveryIndex: r.restoreIndex
    )
  of rcmrToggleReviewed:
    return HandlerResult(
      kind: hrRecoveryManagerToggleReviewed, reviewRecoveryIndex: r.reviewIndex
    )
  of rcmrDiscard:
    return HandlerResult(
      kind: hrRecoveryManagerDiscard, discardRecoveryIndex: r.discardIndex
    )
  of rcmrArmDiscard:
    return HandlerResult(
      kind: hrHandled,
      modeTransition: none(EditorMode),
      statusMessage:
        "Discard this preserved copy? It is unsaved work. Press D again to confirm",
    )
  of rcmrRefresh:
    return HandlerResult(kind: hrRecoveryManagerRefresh)
  of rcmrEnterCommand:
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of rcmrUnhandled:
    return HandlerResult(kind: hrUnhandled)

proc handleDiffViewerMode*(
    manager: HandlerManager,
    diffState: DiffViewerState,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Diff Viewer mode input
  let r = handleDiffViewerModeKey(diffState, viewportHeight, keyCombo)
  case r.kind
  of dvrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of dvrEnterCommand:
    # Enter command mode from diff viewer
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of dvrQuit:
    return HandlerResult(kind: hrDiffViewerQuit)
  of dvrToggleView:
    return HandlerResult(kind: hrDiffViewerToggleView)
  of dvrToggleWord:
    return HandlerResult(kind: hrDiffViewerToggleWord)
  of dvrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of dvrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleConfigMode*(
    manager: HandlerManager,
    configState: ConfigModeState,
    state: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Configuration mode input
  let r = handleConfigModeKey(configState, state, viewportHeight, keyCombo)
  case r.kind
  of cmrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of cmrEnterCommand:
    # Enter command mode from config mode
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of cmrEnterSearch:
    # Enter search mode (forward) from config mode.
    # The prompt's line is reset by enterSearchOverlay on transition;
    # searchStartIndex is the config-specific anchor for the upcoming search.
    state.input.search.direction = Forward
    configState.searchStartIndex = configState.selectedIndex
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okSearch), statusMessage: ""
    )
  of cmrEnterSearchBackward:
    # Enter search mode (backward) from config mode
    state.input.search.direction = Backward
    configState.searchStartIndex = configState.selectedIndex
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okSearch), statusMessage: ""
    )
  of cmrRepeatSearch:
    # n/N jumped to a match: re-enable the global hlsearch gate (like Vim's n
    # after :noh) so the highlight comes back across all windows/modes.
    state.showSearchMatches()
    return HandlerResult(
      kind: hrHandled,
      modeTransition: none(EditorMode),
      statusMessage: "Found: " & configState.searchQuery,
    )
  of cmrClearSearchHighlight:
    # Double-Escape: clear search highlight. Disable the global hlsearch gate
    # so every window/mode (buffers, Help, other Config windows) hides matches.
    state.hideSearchMatches()
    return HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
  of cmrSaveConfig:
    return HandlerResult(kind: hrConfigSaveConfig)
  of cmrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of cmrSearchNotFound:
    state.showSearchMatches()
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)
  of cmrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

proc handleRecentFileMode*(
    manager: HandlerManager,
    state: RecentFileModeState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): HandlerResult =
  ## Handle Recent File mode input
  let r = handleRecentFileModeKey(state, viewportHeight, keyCombo)
  case r.kind
  of rfmrHandled:
    return HandlerResult(
      kind: hrHandled, modeTransition: r.modeTransition, statusMessage: ""
    )
  of rfmrOpenFile:
    return HandlerResult(kind: hrRecentFileOpenFile, recentFilePath: r.filePath)
  of rfmrEnterCommand:
    return HandlerResult(
      kind: hrHandled, overlayTransition: some(okCommand), statusMessage: ""
    )
  of rfmrUnhandled:
    return HandlerResult(kind: hrUnhandled)
  of rfmrError:
    return HandlerResult(kind: hrError, errorMessage: r.errorMessage)

when not defined(moe.embedded):
  proc handleTerminalMode*(
      manager: HandlerManager,
      termState: TerminalState,
      state: EditorState,
      keyCombo: KeyCombo,
  ): HandlerResult =
    ## Handle Terminal mode input
    case handleTerminalModeKey(termState, keyCombo, state.keyTyped)
    of trHandled:
      return HandlerResult(
        kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
      )
    of trSwitchToNormal:
      # Terminal-Normal: bring the session's tab up to its grid, for the whole
      # session. Terminal windows hold no Insert session, so no finalization
      # is needed. `syncTerminalWindows` derives every window's mode and
      # placement.
      termState.refreshText()
      termState.inTerminalNormal = true
      return HandlerResult(
        kind: hrHandled,
        modeTransition: none(EditorMode),
        statusMessage: "-- TERMINAL NORMAL --",
      )
    of trRefused:
      # An error, so the replay stops instead of losing keys on the way.
      return HandlerResult(
        kind: hrError,
        errorMessage:
          if termState.pty.writeFailed:
            "Terminal is no longer reachable"
          else:
            "Terminal is not reading the replayed keys",
      )

template dispatchSubState(
    variantKind: ModeStateKind,
    variantField: untyped,
    handlerProc: untyped,
    modeName: string,
): untyped {.dirty.} =
  ## Sub-state mode dispatcher helper. Expands to an early-return in the
  ## caller: forwards to `manager.handlerProc(...)` when the active
  ## window's ModeState variant matches `variantKind`, otherwise returns
  ## an `hrError` HandlerResult with the message
  ## "<modeName> state not initialized".
  ## Requires `manager`, `activeWindow`, `state`, `viewport`, `keyCombo`
  ## to be bound in the caller's scope. Marked `{.dirty.}` so that those
  ## names are resolved at the call site (avoids clashes with same-named
  ## procs such as `editor_types.activeWindow` and `worker.state`).
  if activeWindow.modeState.kind == variantKind:
    return manager.handlerProc(
      activeWindow.modeState.variantField, state, viewport.height, keyCombo
    )
  else:
    return
      HandlerResult(kind: hrError, errorMessage: modeName & " state not initialized")

proc dispatchSubStateMode*(
    manager: HandlerManager, editor: Editor, keyCombo: KeyCombo
): HandlerResult =
  ## Dispatch sub-state modes — modes that carry their own per-window state
  ## object on `EditorWindow` (via the `modeState` variant). Called from the
  ## Editor-based handleKeyCombo for any mode it does not handle directly.
  ##
  ## 9 sub-state modes (FileTree, BookmarkManager, BackupManager,
  ## RecoveryManager, DiffViewer, Config, References, DocumentSymbol,
  ## CallHierarchy) share the same dispatch shape and use the
  ## `dispatchSubState` template. Filer, BufferManager, LogViewer, Help and
  ## Terminal have non-standard handler signatures and remain as explicit
  ## branches.
  let buffer = editor.activeBuffer
  let state = editor.state
  let viewport = editor.viewport
  let activeWindow = editor.activeWindow

  case state.mode
  of EditorMode.Normal, EditorMode.Insert, EditorMode.Visual, EditorMode.VisualBlock,
      EditorMode.VisualLine, EditorMode.Replace:
    # Migrated modes are handled by the Editor-based handleKeyCombo and
    # never reach this dispatcher.
    return HandlerResult(kind: hrUnhandled)
  of EditorMode.Filer:
    if activeWindow.modeState.kind == mskFiler:
      return manager.handleFilerMode(
        activeWindow.modeState.filer, buffer, state, viewport.height, keyCombo
      )
    else:
      return HandlerResult(kind: hrError, errorMessage: "Filer state not initialized")
  of EditorMode.FileTree:
    dispatchSubState(mskFileTree, fileTree, handleFileTreeMode, "FileTree")
  of EditorMode.LogViewer:
    # Non-standard handler signature: takes the buffer directly because log
    # content lives in the TextBuffer. LogViewerState is threaded for the
    # per-window key-sequence flags (waitingForG).
    if activeWindow.modeState.kind == mskLogViewer:
      return manager.handleLogViewerMode(
        activeWindow.modeState.logViewer, buffer, state, viewport.height, keyCombo
      )
    else:
      return
        HandlerResult(kind: hrError, errorMessage: "Log viewer state not initialized")
  of EditorMode.Help:
    if activeWindow.modeState.kind == mskHelp:
      return manager.handleHelpViewerMode(
        activeWindow.modeState.help, buffer, state, viewport.height, keyCombo
      )
    else:
      return
        HandlerResult(kind: hrError, errorMessage: "Help viewer state not initialized")
  of EditorMode.BufferManager:
    if activeWindow.modeState.kind == mskBufferManager:
      return manager.handleBufferManagerMode(
        activeWindow.modeState.bufferManager, buffer, state, viewport.height, keyCombo
      )
    else:
      return HandlerResult(
        kind: hrError, errorMessage: "Buffer manager state not initialized"
      )
  of EditorMode.BookmarkManager:
    dispatchSubState(
      mskBookmarkManager, bookmarkManager, handleBookmarkManagerMode, "Bookmark manager"
    )
  of EditorMode.BackupManager:
    dispatchSubState(
      mskBackupManager, backupManager, handleBackupManagerMode, "Backup manager"
    )
  of EditorMode.RecoveryManager:
    dispatchSubState(
      mskRecoveryManager, recoveryManager, handleRecoveryManagerMode, "Recovery manager"
    )
  of EditorMode.DiffViewer:
    dispatchSubState(mskDiffViewer, diffViewer, handleDiffViewerMode, "Diff viewer")
  of EditorMode.Config:
    dispatchSubState(mskConfig, config, handleConfigMode, "Config mode")
  of EditorMode.References:
    dispatchSubState(
      mskReferences, references, handleReferencesMode, "References viewer"
    )
  of EditorMode.DocumentSymbol:
    dispatchSubState(
      mskDocumentSymbol, documentSymbol, handleDocumentSymbolMode,
      "Document symbol viewer",
    )
  of EditorMode.CallHierarchy:
    dispatchSubState(
      mskCallHierarchy, callHierarchy, handleCallHierarchyMode, "Call hierarchy viewer"
    )
  of EditorMode.Terminal:
    when defined(moe.embedded):
      return HandlerResult(
        kind: hrError, errorMessage: "Terminal mode is unavailable in embedded builds"
      )
    else:
      if activeWindow.modeState.kind == mskTerminal:
        return
          manager.handleTerminalMode(activeWindow.modeState.terminal, state, keyCombo)
      else:
        return
          HandlerResult(kind: hrError, errorMessage: "Terminal state not initialized")
  of EditorMode.Command, EditorMode.RecentFile, EditorMode.Debug:
    # Command: handled via overlay in handler.nim.
    # RecentFile: requires its own state, handled at a higher level.
    # Debug: handled at a higher level in handler.nim.
    return HandlerResult(kind: hrUnhandled)
