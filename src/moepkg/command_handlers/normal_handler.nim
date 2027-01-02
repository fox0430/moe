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

## Normal mode command handler
##
## This module handles commands specific to Normal mode.

import std/[options, tables]

import pkg/results

import
  ../[
    types, buffer, modes, motion, key_bindings, command_registry, uri_utils, key_router,
    unicode_utils, visual_selection, pending_input, insert_record, fold_open,
    macro_recording,
  ]
import handler_types, handler_result, visual_handler, command_passthrough
from insert_commands import stepToAppend
from visual_commands import reselectVisual
from ../render_utils import motionReservedLines
from ../visible_rows import showsPosition
from ../filer import entryAt, entryInfo, isDirectory, pathOf
from ../help_viewer import nextSection, previousSection
from ../buffer_manager import entryAt
from ../bookmark_manager import entryAt
from ../backup_manager import entryAt
from ../recovery_manager import entryAt
from ../recent_file_mode import entryAt
from ../references_viewer import entryAt
from ../documentsymbol_viewer import entryAt
from ../callhierarchy_viewer import entryAt
import ../types/editor_types
export handler_types

type
  NormalModeResultKind* = enum
    nmrHandled
    nmrUnhandled
    nmrError
    nmrPlaybackMacro # Signal to handler_manager to playback a macro
    nmrRepeatInsert # `.` entered Insert again: type the record there
    nmrExecCommand # Signal to handler_manager to execute a Command mode command
    nmrJumpToBuffer # Signal to handler_manager to jump to buffer and position
    nmrOpenUri # Signal to handler_manager to open URI/file under cursor
    nmrListingResult # What a command of a listing asks the editor for
    nmrPassthrough
      # Trivial 1:1 forward to a HandlerResult — payload is the canonical
      # PassthroughKind from command_passthrough.nim.

  NormalModeResult* = object ## Result of normal mode command execution
    case kind*: NormalModeResultKind
    of nmrHandled:
      modeTransition*: Option[EditorMode]
      overlayTransition*: Option[OverlayKind]
      insertEntry*: Option[InsertEntry]
        # The command entering Insert, for handler_manager to start its record;
        # none for Insert resumed after Ctrl-o.
      insertCount*: int
      resumes*: bool # Insert or Replace goes on after Ctrl-o, so no record starts.
    of nmrUnhandled:
      discard
    of nmrError:
      errorMessage*: string
    of nmrPlaybackMacro:
      macroKeys*: seq[string] # Keys to playback
      macroCount*: int # Number of times to playback (default 1)
    of nmrRepeatInsert:
      repeatTyped*: seq[TypedInput]
    of nmrExecCommand:
      execLine*: ExecLine
      execCommandCount*: int # Number of times to execute (default 1)
      execAsRegister*: bool # `@:`'s, which runs as register `:`
    of nmrJumpToBuffer:
      nmrJumpBufferId*: BufferId # Target BufferId
      nmrJumpLine*: int # Target line number
      nmrJumpColumn*: int # Target column number
    of nmrOpenUri:
      openUri*: string
    of nmrListingResult:
      listingResult*: HandlerResult
    of nmrPassthrough:
      passthroughKind*: PassthroughKind
      passthroughCount*: int ## The count typed, 0 for none

proc updateCursorToJumpPosition(
    handler: NormalModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    pos: JumpPosition,
): NormalModeResult =
  ## Update cursor position to a jump list position in the same buffer
  ## Returns error result if buffer is empty, or handled result on success
  if buffer.len == 0:
    return
      NormalModeResult(kind: nmrError, errorMessage: "Cannot jump: buffer is empty")

  let fromLine = state.cursor.line
  state.cursor.line = min(pos.line, buffer.len - 1)
  let line = buffer.getLine(state.cursor.line)
  let lineCharLen = line.charLen
  state.cursor.column =
    if lineCharLen == 0:
      0
    else:
      min(pos.column, max(0, lineCharLen - 1))

  if state.cursor.line != fromLine:
    state.openCursorFolds()
  handler.motionController.viewportManager.updateViewport(state, buffer, state.cursor)
  return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))

proc moveBySection(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  let
    win = state.activeWindow
    forward = cmd.commandId == "help.section.next"
    count = max(1, cmd.count)
    line =
      if forward:
        win.modeState.help.nextSection(state.cursor.line, count)
      else:
        win.modeState.help.previousSection(state.cursor.line, count)
  # Failing stops a register or mapping, as Vim's beep does.
  if line == state.cursor.line:
    return NormalModeResult(
      kind: nmrError,
      errorMessage: if forward: "No next section" else: "No previous section",
    )
  # A jump, as Vim's `}`.
  recordJump(state)
  handler.updateCursorToJumpPosition(
    buffer, state, JumpPosition(bufferId: win.shownBufferId, line: line, column: 0)
  )

proc actOnListedBuffer(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  # A closed fold shows its first row.
  let
    row = buffer.foldStart(state.cursor.line)
    entry = state.activeWindow.modeState.bufferManager.entryAt(row)
  if entry.isNone:
    return NormalModeResult(kind: nmrError, errorMessage: "No buffer under the cursor")
  let id = BufferId(entry.get.number)
  NormalModeResult(
    kind: nmrListingResult,
    listingResult:
      if cmd.commandId == "buffer.manager.select":
        HandlerResult(kind: hrBufferManagerSelectBuffer, selectBufferId: id)
      else:
        HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: id),
  )

proc actOnListedBookmark(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  # A closed fold shows its first row.
  let
    row = buffer.foldStart(state.cursor.line)
    entry = state.activeWindow.modeState.bookmarkManager.entryAt(row)
  if entry.isNone:
    return
      NormalModeResult(kind: nmrError, errorMessage: "No bookmark under the cursor")
  let bookmark = entry.get
  NormalModeResult(
    kind: nmrListingResult,
    listingResult:
      if cmd.commandId == "bookmark.manager.select":
        HandlerResult(
          kind: hrBookmarkManagerJump,
          bookmarkJumpBufferId: bookmark.bufferId,
          bookmarkJumpLine: bookmark.line,
        )
      else:
        HandlerResult(
          kind: hrBookmarkManagerDelete,
          bookmarkDeleteBufferId: bookmark.bufferId,
          bookmarkDeleteLine: bookmark.line,
        ),
  )

proc actOnListedBackup(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  # A closed fold shows its first row.
  let
    row = buffer.foldStart(state.cursor.line)
    entry = state.activeWindow.modeState.backupManager.entryAt(row)
  if entry.isNone:
    return NormalModeResult(kind: nmrError, errorMessage: "No backup under the cursor")
  let path = entry.get.fullPath
  NormalModeResult(
    kind: nmrListingResult,
    listingResult:
      case cmd.commandId
      of "backup.manager.select":
        HandlerResult(kind: hrBackupManagerOpenDiff, diffBackupPath: path)
      of "backup.manager.restore":
        HandlerResult(kind: hrBackupManagerRestore, restoreBackupPath: path)
      else:
        HandlerResult(kind: hrBackupManagerDelete, deleteBackupPath: path),
  )

proc refreshBackups(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  NormalModeResult(
    kind: nmrListingResult, listingResult: HandlerResult(kind: hrBackupManagerRefresh)
  )

proc actOnListedCopy(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  # A closed fold shows its first row.
  let
    row = buffer.foldStart(state.cursor.line)
    rcState = state.activeWindow.modeState.recoveryManager
    entry = rcState.entryAt(row)
  if entry.isNone:
    return NormalModeResult(
      kind: nmrError, errorMessage: "No preserved copy under the cursor"
    )
  let path = entry.get.copyPath
  if cmd.commandId == "recovery.manager.discard":
    # The next key answers, and none but an unmapped `D` discards.
    rcState.askedDiscard = path
    handler.keyBindingRegistry.awaitOperand(AnswerDiscard, cmd.typedKeys)
    return NormalModeResult(kind: nmrHandled)
  NormalModeResult(
    kind: nmrListingResult,
    listingResult:
      case cmd.commandId
      of "recovery.manager.restore":
        HandlerResult(kind: hrRecoveryManagerRestore, restoreRecoveryPath: path)
      else:
        HandlerResult(kind: hrRecoveryManagerToggleReviewed, reviewRecoveryPath: path),
  )

proc answerDiscard(
    buffer: TextBuffer, state: EditorState, answer: string
): NormalModeResult =
  ## The key after `D` in the recovery manager.
  result = NormalModeResult(kind: nmrHandled)
  let modeState = state.activeWindow.modeState
  if answer != "D" or modeState.kind != mskRecoveryManager:
    return
  let entry = modeState.recoveryManager.entryAt(buffer.foldStart(state.cursor.line))
  if entry.isSome and entry.get.copyPath == modeState.recoveryManager.askedDiscard:
    result = NormalModeResult(
      kind: nmrListingResult,
      listingResult: HandlerResult(
        kind: hrRecoveryManagerDiscard, discardRecoveryPath: entry.get.copyPath
      ),
    )

proc refreshCopies(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  NormalModeResult(
    kind: nmrListingResult, listingResult: HandlerResult(kind: hrRecoveryManagerRefresh)
  )

proc openRecentFile(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  # A closed fold shows its first row.
  let
    row = buffer.foldStart(state.cursor.line)
    entry = state.activeWindow.modeState.recentFile.entryAt(row)
  if entry.isNone:
    return NormalModeResult(kind: nmrError, errorMessage: "No file under the cursor")
  NormalModeResult(
    kind: nmrListingResult,
    listingResult:
      HandlerResult(kind: hrRecentFileOpenFile, recentFilePath: entry.get.path),
  )

proc jumpToReference(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  # A closed fold shows its first row.
  let
    row = buffer.foldStart(state.cursor.line)
    item = state.activeWindow.modeState.references.entryAt(row)
  if item.isNone:
    return
      NormalModeResult(kind: nmrError, errorMessage: "No location under the cursor")
  NormalModeResult(
    kind: nmrListingResult,
    listingResult: HandlerResult(
      kind: hrReferencesJumpTo,
      jumpToPath: item.get.path,
      jumpToLine: item.get.line,
      jumpToColumn: item.get.column,
    ),
  )

proc jumpToSymbol(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  # A closed fold shows its first row.
  let
    row = buffer.foldStart(state.cursor.line)
    item = state.activeWindow.modeState.documentSymbol.entryAt(row)
  if item.isNone:
    return NormalModeResult(kind: nmrError, errorMessage: "No symbol under the cursor")
  NormalModeResult(
    kind: nmrListingResult,
    listingResult: HandlerResult(
      kind: hrDocumentSymbolJumpTo,
      symbolLine: item.get.line,
      symbolColumn: item.get.column,
    ),
  )

proc actOnListedCall(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  # A closed fold shows its first row.
  let
    row = buffer.foldStart(state.cursor.line)
    entry = state.activeWindow.modeState.callHierarchy.entryAt(row)
  if entry.isNone:
    return NormalModeResult(kind: nmrError, errorMessage: "No call under the cursor")
  let item = entry.get
  NormalModeResult(
    kind: nmrListingResult,
    listingResult:
      case cmd.commandId
      of "call.hierarchy.select":
        HandlerResult(
          kind: hrCallHierarchyJumpTo,
          callHierarchyJumpUri: item.uri,
          callHierarchyJumpLine: item.selectionRange.start.line,
          callHierarchyJumpColumn: item.selectionRange.start.character,
        )
      of "call.hierarchy.incoming":
        HandlerResult(
          kind: hrCallHierarchyRequestIncoming, callHierarchyIncomingItem: item
        )
      else:
        HandlerResult(
          kind: hrCallHierarchyRequestOutgoing, callHierarchyOutgoingItem: item
        ),
  )

proc toggleDiffView(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  NormalModeResult(
    kind: nmrListingResult,
    listingResult:
      if cmd.commandId == "diff.viewer.toggle.view":
        HandlerResult(kind: hrDiffViewerToggleView)
      else:
        HandlerResult(kind: hrDiffViewerToggleWord),
  )

proc actOnListedFile(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  proc failed(message: string): NormalModeResult =
    NormalModeResult(kind: nmrError, errorMessage: message)

  # A closed fold shows its first row.
  let
    row = buffer.foldStart(state.cursor.line)
    filer = state.activeWindow.modeState.filer
    listed = filer.entryAt(row)
  if listed.isNone:
    return failed("No file under the cursor")
  let
    entry = listed.get
    path = filer.pathOf(entry)
  var r: HandlerResult
  case cmd.commandId
  of "filer.vsplit", "filer.hsplit":
    if entry.isDirectory:
      return failed("Only a file opens in a split")
    r =
      if cmd.commandId == "filer.vsplit":
        HandlerResult(kind: hrFilerOpenFileVSplit, filerFilePath: path)
      else:
        HandlerResult(kind: hrFilerOpenFileHSplit, filerFilePath: path)
  of "filer.delete":
    if entry.name == "..":
      return failed("Cannot delete the parent directory")
    r = HandlerResult(kind: hrFilerDeleteFile, filerDeletePath: path)
  of "filer.info":
    r = HandlerResult(kind: hrFilerShowInfo, filerFileInfo: entry.entryInfo)
  else:
    # `filer.select`
    r =
      if entry.isDirectory:
        HandlerResult(kind: hrFilerOpenDirectory, filerDirPath: path)
      else:
        HandlerResult(kind: hrFilerOpenFile, filerFilePath: path)
  NormalModeResult(kind: nmrListingResult, listingResult: r)

proc toggleHiddenFiles(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  NormalModeResult(
    kind: nmrListingResult, listingResult: HandlerResult(kind: hrFilerToggleHidden)
  )

type ListingCommand =
  tuple
    commandId: string
    view: ModeStateKind
    elsewhere: string ## The error in a window that does not show `view`
    counted: string ## The error with a count; empty for a command that takes one
    onRow: bool ## It acts on the row under the cursor
    run: proc(
      handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
    ): NormalModeResult {.nimcall.}

const
  DeleteCountError = "A delete count is not supported"
  ToggleCountError = "A toggle count is not supported"

const ListingCommands: seq[ListingCommand] = @[
  (
    "filer.select", mskFiler, "Not in the filer", "A select count is not supported",
    true, actOnListedFile,
  ),
  (
    "filer.vsplit", mskFiler, "Not in the filer", "A split count is not supported",
    true, actOnListedFile,
  ),
  (
    "filer.hsplit", mskFiler, "Not in the filer", "A split count is not supported",
    true, actOnListedFile,
  ),
  (
    "filer.info", mskFiler, "Not in the filer", "An information count is not supported",
    true, actOnListedFile,
  ),
  (
    "filer.delete", mskFiler, "Not in the filer", DeleteCountError, true,
    actOnListedFile,
  ),
  (
    "filer.toggle.hidden", mskFiler, "Not in the filer", ToggleCountError, false,
    toggleHiddenFiles,
  ),
  ("help.section.next", mskHelp, "Not in the help", "", false, moveBySection),
  ("help.section.prev", mskHelp, "Not in the help", "", false, moveBySection),
  (
    "buffer.manager.select", mskBufferManager, "Not in the buffer manager",
    "A select count is not supported", true, actOnListedBuffer,
  ),
  (
    "buffer.manager.delete", mskBufferManager, "Not in the buffer manager",
    DeleteCountError, true, actOnListedBuffer,
  ),
  (
    "bookmark.manager.select", mskBookmarkManager, "Not in the bookmark manager",
    "A select count is not supported", true, actOnListedBookmark,
  ),
  (
    "bookmark.manager.delete", mskBookmarkManager, "Not in the bookmark manager",
    DeleteCountError, true, actOnListedBookmark,
  ),
  (
    "backup.manager.select", mskBackupManager, "Not in the backup manager",
    "A select count is not supported", true, actOnListedBackup,
  ),
  (
    "backup.manager.restore", mskBackupManager, "Not in the backup manager",
    "A restore count is not supported", true, actOnListedBackup,
  ),
  (
    "backup.manager.delete", mskBackupManager, "Not in the backup manager",
    DeleteCountError, true, actOnListedBackup,
  ),
  (
    "backup.manager.refresh", mskBackupManager, "Not in the backup manager", "", false,
    refreshBackups,
  ),
  (
    "recovery.manager.restore", mskRecoveryManager, "Not in the recovery manager",
    "A restore count is not supported", true, actOnListedCopy,
  ),
  (
    "recovery.manager.toggle.reviewed", mskRecoveryManager,
    "Not in the recovery manager", ToggleCountError, true, actOnListedCopy,
  ),
  (
    "recovery.manager.discard", mskRecoveryManager, "Not in the recovery manager",
    "A discard count is not supported", true, actOnListedCopy,
  ),
  (
    "recovery.manager.refresh", mskRecoveryManager, "Not in the recovery manager", "",
    false, refreshCopies,
  ),
  (
    "recent.file.select", mskRecentFile, "Not in the recent files",
    "A select count is not supported", true, openRecentFile,
  ),
  (
    "diff.viewer.toggle.view", mskDiffViewer, "Not in the diff viewer",
    ToggleCountError, false, toggleDiffView,
  ),
  (
    "diff.viewer.toggle.word", mskDiffViewer, "Not in the diff viewer",
    ToggleCountError, false, toggleDiffView,
  ),
  (
    "references.select", mskReferences, "Not in the references",
    "A select count is not supported", true, jumpToReference,
  ),
  (
    "document.symbols.select", mskDocumentSymbol, "Not in the document symbols",
    "A select count is not supported", true, jumpToSymbol,
  ),
  (
    "call.hierarchy.select", mskCallHierarchy, "Not in the call hierarchy",
    "A select count is not supported", true, actOnListedCall,
  ),
  (
    "call.hierarchy.incoming", mskCallHierarchy, "Not in the call hierarchy",
    "An incoming calls count is not supported", true, actOnListedCall,
  ),
  (
    "call.hierarchy.outgoing", mskCallHierarchy, "Not in the call hierarchy",
    "An outgoing calls count is not supported", true, actOnListedCall,
  ),
] ## The commands of one listing, which fail in a window without it.

proc bringsCursorBack(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState
): bool =
  ## Scroll to the cursor. Whether the wheel had left its row out of view: a
  ## window that only got smaller since the last frame scrolls too, and so does
  ## one that shows only the first rows of the cursor's line.
  let
    viewport = state.activeWindow.viewport
    height = max(1, viewport.height - state.motionReservedLines())
  result =
    viewport.cursorLeftBehind and
    not handler.motionController.rowLayout.showsPosition(viewport, height, state.cursor)
  handler.motionController.viewportManager.updateViewport(state, buffer, state.cursor)

proc runListingCommand(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): Option[NormalModeResult] =
  ## Run `cmd` if it is one of `ListingCommands`.
  proc failed(message: string): Option[NormalModeResult] =
    some(NormalModeResult(kind: nmrError, errorMessage: message))

  for listing in ListingCommands:
    if listing.commandId != cmd.commandId:
      continue
    if state.activeWindow.modeState.kind != listing.view:
      return failed(listing.elsewhere)
    if cmd.hasCount and listing.counted.len > 0:
      return failed(listing.counted)
    # Nobody sees which entry it would act on, or delete.
    if listing.onRow and handler.bringsCursorBack(buffer, state):
      return failed("The cursor was out of view")
    return some(listing.run(handler, buffer, state, cmd))

proc runAs(
    handler: NormalModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    cmd: Command,
    commandId: string,
): NormalModeResult =
  ## Run the listing command `commandId` for `cmd`, a key of Normal mode.
  var command = cmd
  command.commandId = commandId
  handler.runListingCommand(buffer, state, command).get

proc bookmarkKeyInManager(
    handler: NormalModeHandler, buffer: TextBuffer, state: EditorState, cmd: Command
): NormalModeResult =
  ## The bookmark commands in the bookmark manager. Its own rows take none, so
  ## the toggle is for the one listed.
  if cmd.commandId != "bookmark.toggle":
    NormalModeResult(
      kind: nmrError, errorMessage: "Not available in the bookmark manager"
    )
  else:
    handler.runAs(buffer, state, cmd, "bookmark.manager.delete")

proc newNormalModeHandler*(
    motionController: MotionController,
    keyBindingRegistry: KeyBindingRegistry,
    commandRegistry: CommandRegistry,
): NormalModeHandler =
  ## Create a new Normal mode handler. Config sections are pulled live from
  ## `state.config` via CommandContext getters, so no snapshot fields here.
  NormalModeHandler(
    motionController: motionController,
    keyBindingRegistry: keyBindingRegistry,
    commandRegistry: commandRegistry,
  )

proc newContext(
    handler: NormalModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    register = none(char),
): CommandContext =
  ## Context for a command `"x` named `register` for, on this handler's parts.
  newCommandContext(
    buffer, state, viewport, handler.motionController, handler.keyBindingRegistry,
    register,
  )

proc executeCommand*(
    handler: NormalModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    commandId: string,
    args: seq[string] = @[],
): NormalModeResult =
  ## Execute a command using the CommandRegistry
  let ctx = handler.newContext(buffer, state, viewport)

  let r = handler.commandRegistry.execute(ctx, commandId, args)
  if r.isOk:
    return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
  else:
    return NormalModeResult(kind: nmrError, errorMessage: r.error)

proc searchMatchAndSelect(
    buffer: TextBuffer, state: EditorState, forward: bool, count: int
): NormalModeResult =
  ## Find a search match and enter Visual mode selecting it.
  ## Used by both gn (forward=true) and gN (forward=false).
  let match = findGnMatch(buffer, state, forward, count)
  if match.isErr:
    return NormalModeResult(kind: nmrError, errorMessage: match.error)
  let area = gnArea(match.get, forward)
  recordJump(state)
  state.enterVisual(vskChar, area.start, area.cursor)
  return NormalModeResult(kind: nmrHandled, modeTransition: some(EditorMode.Visual))

proc handleModeSwitchToOverlay*(
    handler: NormalModeHandler, overlay: OverlayKind, state: EditorState
): NormalModeResult =
  ## Handle overlay mode switching commands
  case overlay
  of okCommand:
    return NormalModeResult(kind: nmrHandled, overlayTransition: some(okCommand))
  of okSearch:
    # `/` and `?` open through the command registry, as in Visual.
    return NormalModeResult(kind: nmrHandled)
  of okRename, okPicker:
    # Rename opens from the LSP rename command and a picker from `:picker`,
    # not from a mode switch
    return NormalModeResult(kind: nmrHandled)

const DoubledByOwnKey = [
  (OpLowerCase, "u", "operator-lowercase"),
  (OpUpperCase, "U", "operator-uppercase"),
  (OpSwapCase, "~", "operator-togglecase"),
]
  ## Operators whose doubled form ends in a key of its own (`guu`, `gUU`,
  ## `g~~`), which acts as the operator's command (`gugu`), as Vim's nv_undo,
  ## nv_Undo and nv_tilde pass it to nv_operator. The router would run the key
  ## as undo or a one-character toggle.

proc opensSearch(cmd: Command): bool =
  ## `/` or `?`, which a waiting operator acts over (`d/foo`).
  cmd.kind == ctOverlaySwitch and cmd.targetOverlay == okSearch

proc handleModeSwitch*(
    handler: NormalModeHandler,
    targetMode: EditorMode,
    state: EditorState,
    buffer: TextBuffer,
    commandName: string = "",
    count: int = 1,
): NormalModeResult =
  ## Handle mode switching commands
  case targetMode
  of EditorMode.Insert:
    if buffer.readOnly:
      state.statusMessage = "Buffer is read-only"
      return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
    # Plain `i`: the count types the text that many times.
    return NormalModeResult(
      kind: nmrHandled,
      modeTransition: some(EditorMode.Insert),
      insertEntry: some(InsertEntry(kind: ieInsert)),
      insertCount: count,
    )
  of EditorMode.Visual, EditorMode.VisualBlock, EditorMode.VisualLine:
    # Entering the mode starts the selection at the cursor.
    return NormalModeResult(kind: nmrHandled, modeTransition: some(targetMode))
  of EditorMode.Replace:
    if buffer.readOnly:
      state.statusMessage = "Buffer is read-only"
      return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
    return NormalModeResult(kind: nmrHandled, modeTransition: some(EditorMode.Replace))
  of EditorMode.Config:
    return NormalModeResult(kind: nmrHandled, modeTransition: some(EditorMode.Config))
  of EditorMode.Terminal:
    return NormalModeResult(kind: nmrHandled, modeTransition: some(EditorMode.Terminal))
  of EditorMode.FileTree:
    return NormalModeResult(kind: nmrHandled, modeTransition: some(EditorMode.FileTree))
  of EditorMode.Command:
    # Command mode is handled via overlay, not direct mode switch
    return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
  of EditorMode.Normal:
    # Already in Normal mode
    return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))

proc resumeInsert*(
    handler: NormalModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    append: bool,
    mode = EditorMode.Insert,
): NormalModeResult =
  ## Insert or Replace again after Ctrl-o, at the cursor or after it (`a` on the
  ## last character). Nothing is recorded until something is typed.
  if buffer.readOnly:
    state.statusMessage = "Buffer is read-only"
    return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
  if append:
    buffer.stepToAppend(state)
  NormalModeResult(kind: nmrHandled, modeTransition: some(mode), resumes: true)

# All text manipulation (delete, yank, change) is now handled by the
# operator+motion system in command_registry.nim

proc fromPassthrough(k: PassthroughKind, count = 0): NormalModeResult {.inline.} =
  ## Wrap a PassthroughKind in NormalModeResult. handler_manager will unwrap
  ## it back to a HandlerResult via command_passthrough.toHandlerResult.
  NormalModeResult(kind: nmrPassthrough, passthroughKind: k, passthroughCount: count)

when not defined(moe.embedded):
  proc browsingCommand(
      handler: NormalModeHandler, state: EditorState, cmd: Command
  ): Option[NormalModeResult] =
    ## What a command does otherwise in Terminal-Normal: back to the job, ahead
    ## of an operator (`yA`) as Vim's nv_edit is. `q` closes the window of a
    ## session that has ended, which leaves nothing to go back to.
    if state.goesToTerminalJob(cmd):
      handler.keyBindingRegistry.clearSequence()
      state.pendingInput.cancelOperatorPending()
      discard state.returnToTerminalJob()
      return some(NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode)))
    let win = state.activeWindow
    if win.isBrowsingTerminal and win.modeState.terminal.exitCode.isSome and
        cmd.kind in {ctAction, ctOperator, ctTextObject, ctCustom} and
        cmd.commandId == "macro.record" and state.pendingInput.pendingOperator.isNone and
        not state.pendingInput.macroState.isRecording:
      return some(fromPassthrough(ptTerminalQuit))

proc repeatLastChange(
    handler: NormalModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    cmd: Command,
): NormalModeResult =
  ## `.`: an Insert-mode change runs the command that entered Insert again and
  ## types the record after it. Under Ctrl-o, `.` repeats the change before it.
  let before = state.insertResume.inChange
  if before:
    state.swapChangeBefore()
  let last = state.editState.lastEditCommand
  let typed =
    if last.isSome and last.get.kind == lecInsert:
      some(state.editState.insertRecord.typed)
    else:
      none(seq[TypedInput])
  when not defined(moe.embedded):
    # What was typed stays behind: it was for a buffer, not the job.
    if typed.isSome and
        state.editState.insertRecord.entry.kind in
        {ieInsert, ieAppend, ieAppendEnd, ieInsertNonBlank} and
        state.returnToTerminalJob():
      return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
  let ctx = handler.newContext(buffer, state, viewport, cmd.register)
  let repeated = handler.commandRegistry.executeCommand(ctx, cmd)
  if repeated.isErr:
    if before:
      state.swapChangeBefore()
    return NormalModeResult(kind: nmrError, errorMessage: repeated.error)
  if typed.isSome and state.mode == EditorMode.Insert:
    return NormalModeResult(kind: nmrRepeatInsert, repeatTyped: typed.get)
  NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))

proc requestMacroPlayback(keys: seq[string], count: int = 1): NormalModeResult =
  ## Request macro playback - actual playback is done by handler_manager
  ## This returns the keys to be played back, and handler_manager will
  ## dispatch each key to the appropriate mode handler
  NormalModeResult(kind: nmrPlaybackMacro, macroKeys: keys, macroCount: count)

proc cancelPendingCommand*(state: EditorState, registry: KeyBindingRegistry): bool =
  ## End the command being built (an operator, a count, a register), as
  ## Escape and Ctrl-C do in Normal mode. True when there was one.
  # A message under a question has not been seen yet.
  let asked = registry.question.len > 0
  result = state.pendingInput.cancelAll(registry)
  if result and not asked:
    state.statusMessage = ""

proc ctrlCInNormal*(state: EditorState, registry: KeyBindingRegistry) =
  ## Ctrl-C in Normal mode, typed or replayed, as Vim's nv_esc: it ends the
  ## command being built and the wait Ctrl-o set to resume Insert. One that
  ## ends neither tells how to quit.
  let cancelled = state.cancelPendingCommand(registry)
  if state.resumesInsert:
    state.giveUpInsertResume()
  elif not cancelled:
    state.statusMessage = "Type :qa and press <Enter> to exit"

proc runCommand(
  handler: NormalModeHandler,
  buffer: TextBuffer,
  state: EditorState,
  viewport: ViewPort,
  cmd: Command,
): NormalModeResult

proc handleNormalModeKey*(
    handler: NormalModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    keyCombo: KeyCombo,
): NormalModeResult =
  ## Main entry point for handling Normal mode key presses

  # Handle pending text object - waiting for text object kind (w, ", (, etc.)
  # This handles the second part of commands like 'diw', 'da"', 'ci(' etc.
  # IMPORTANT: This must be checked BEFORE the '"' register selection handling below,
  # so that ci" works correctly (the " is the text object, not a register selection)
  if state.pendingInput.pendingTextObject.isSome:
    if not keyCombo.isSpecial and keyCombo.modifiers == {}:
      # Map key to text object kind command (shared with the Visual handler)
      let textObjectCommandId = textObjectCommandIdFor(keyCombo.char)

      if textObjectCommandId.len > 0:
        let ctx = handler.newContext(buffer, state, viewport)

        let cmdResult = handler.commandRegistry.execute(ctx, textObjectCommandId, @[])
        if cmdResult.isOk:
          return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
        else:
          return NormalModeResult(kind: nmrError, errorMessage: cmdResult.error)
      else:
        # Not a text object key - cancel pending state with feedback (no silent
        # drop of the pending operator).
        state.pendingInput.cancelOperatorPending()
        state.statusMessage = "Not a text object: " & keyCombo.char
        return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
    else:
      # Special key or key with modifiers: not a text object either, and used
      # up by the operator it ends, as in Vim (`di<Left>` does not move).
      state.pendingInput.cancelOperatorPending()
      state.statusMessage = ""
      return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))

  # The last key of `guu` / `gUU` / `g~~`. A key the router waits for
  # (`gufu`, `gu'u`) or one in a sequence is not it.
  let pendingOp = state.pendingInput.pendingOperator
  if pendingOp.isSome and not keyCombo.isSpecial and keyCombo.modifiers == {} and
      not handler.keyBindingRegistry.hasPendingKeys:
    for (operatorType, key, name) in DoubledByOwnKey:
      if pendingOp.get.operatorType == operatorType and keyCombo.char == key:
        # It takes a count typed between the halves (gu3u), as the router
        # gives one to the command it runs.
        let cmd = handler.keyBindingRegistry.applyCountToCommand(
          handler.keyBindingRegistry.commandRegistry[name]
        )
        handler.keyBindingRegistry.clearSequence()
        let ctx = handler.newContext(buffer, state, viewport, cmd.register)
        let cmdResult = handler.commandRegistry.executeCommand(ctx, cmd)
        if cmdResult.isOk:
          return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
        else:
          return NormalModeResult(kind: nmrError, errorMessage: cmdResult.error)

  # Resolve the key through the router (numeric prefixes, sequences, f/t/r, etc.)
  let endsPendingKeys = handler.keyBindingRegistry.hasPendingKeys
  let route = handler.keyBindingRegistry.resolveBuiltin(EditorMode.Normal, keyCombo)
  when not defined(moe.embedded):
    if route.kind == rrCommand:
      let browsing = handler.browsingCommand(state, route.command)
      if browsing.isSome:
        return browsing.get
  if route.kind == rrUnhandled:
    # A key that runs nothing ends the command being built, as Vim's
    # clearopbeep does: the count, the register and the operator go. Escape
    # and Ctrl-C end it without the beep (nv_esc). A Ctrl-C taken as the key
    # after `f` or `g` is not a command of its own.
    if keyCombo.isCtrlC and not endsPendingKeys:
      ctrlCInNormal(state, handler.keyBindingRegistry)
    else:
      handler.keyBindingRegistry.clearSequence()
      state.pendingInput.cancelOperatorPending()
      if not keyCombo.isEscOrCtrlC:
        state.beep()
  elif state.pendingInput.pendingOperator.isSome:
    let operand = handler.keyBindingRegistry.operandCommand
    let cancels =
      if route.kind == rrCommand:
        not (
          handler.commandRegistry.endsOperator(route.command) or
          route.command.opensSearch
        )
      else:
        operand.isSome and not handler.commandRegistry.endsOperator(operand.get)
    if cancels:
      # A command the operator cannot act over cancels it and does not run,
      # as Vim's checkclearop: `dx`, `dI`, `dv`. One that waits for a key
      # (`"`, `r`, `m`) takes none, so the next key starts a command of its
      # own (`d"aw` appends). The command line still opens: moe applies no
      # operator over `:`, and the keys typed for it must not run as commands.
      handler.keyBindingRegistry.clearSequence()
      state.pendingInput.cancelOperatorPending()
      if route.kind != rrCommand or route.command.kind != ctOverlaySwitch:
        # Ending the command is what `end-command` is for: no failure.
        if route.kind != rrCommand or route.command.name != "end-command":
          state.beep()
        return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
  if route.kind != rrCommand:
    return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
  handler.runCommand(buffer, state, viewport, route.command)

proc runCommand(
    handler: NormalModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    cmd: Command,
): NormalModeResult =
  ## Run a command its keys gave.
  # Not all of them go through the command registry, which clears it too.
  state.clearFindCharHighlight(cmd)
  if state.pendingInput.pendingOperator.isSome or cmd.opensSearch:
    # The command ends the operator: a motion it acts over, a text object or
    # an operator (`dd`, or another that cancels it). `/` and `?` open the
    # search as in Visual, and an operator waits on until Enter (`d/foo`).
    let ctx = handler.newContext(buffer, state, viewport, cmd.register)
    let cmdResult = handler.commandRegistry.executeCommand(ctx, cmd)
    if cmdResult.isOk:
      return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
    else:
      return NormalModeResult(kind: nmrError, errorMessage: cmdResult.error)

  case cmd.kind
  of ctMotion:
    # Execute all motions through CommandRegistry to handle numeric prefixes
    let ctx = handler.newContext(buffer, state, viewport, cmd.register)

    # Execute the motion command directly through CommandRegistry
    let cmdResult = handler.commandRegistry.executeCommand(ctx, cmd)
    if cmdResult.isOk:
      return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
    else:
      return NormalModeResult(kind: nmrError, errorMessage: cmdResult.error)
  of ctModeSwitch:
    return handler.handleModeSwitch(cmd.targetMode, state, buffer, cmd.name, cmd.count)
  of ctOverlaySwitch:
    return handler.handleModeSwitchToOverlay(cmd.targetOverlay, state)
  of ctAction:
    # Command mode command alias bridge: `exec.cmdline.<alias>` runs
    # `:<alias>` via the full command-line parser, so safety checks
    # (modified-buffer guard etc.) fire.
    if cmd.isExecCmdline:
      return NormalModeResult(
        kind: nmrExecCommand, execLine: cmd.execLine, execCommandCount: 1
      )
    # Trivial passthrough commands (window.*, file.*, buffer.*.tab) share
    # their commandId table with executeCommandDirect via command_passthrough.
    let ptAction = lookupPassthrough(cmd.commandId)
    if ptAction.isSome:
      if cmd.hasCount and ptAction.get.countError.len > 0:
        return NormalModeResult(kind: nmrError, errorMessage: ptAction.get.countError)
      return fromPassthrough(ptAction.get, if cmd.hasCount: cmd.count else: 0)
    let listed = handler.runListingCommand(buffer, state, cmd)
    if listed.isSome:
      return listed.get
    if state.activeWindow.modeState.kind == mskBookmarkManager and
        cmd.commandId in
        ["bookmark.toggle", "bookmark.next", "bookmark.prev", "bookmark.clear"]:
      return handler.bookmarkKeyInManager(buffer, state, cmd)
    # Handle various actions based on command ID
    case cmd.commandId
    of "edit.repeat":
      return handler.repeatLastChange(buffer, state, viewport, cmd)
    # dd, yy, cc are handled by operator doubling in command_registry
    of "changelist.prev", "changelist.next":
      # g; / g, - As Vim's get_changelist: `count` steps, stopping at the ends.
      let live = buffer.changeList.len
      if live == 0:
        return
          NormalModeResult(kind: nmrError, errorMessage: "E664: Changelist is empty")
      let
        current = min(buffer.changeListPos, live)
        step = max(1, cmd.count)
        target =
          if cmd.commandId == "changelist.prev":
            current - step
          else:
            current + step
      if target < 0 and current == 0:
        return
          NormalModeResult(kind: nmrError, errorMessage: "E662: At start of changelist")
      if target >= live and current == live - 1:
        return
          NormalModeResult(kind: nmrError, errorMessage: "E663: At end of changelist")
      let landing = clamp(target, 0, live - 1)
      let pos = buffer.changeList[landing]
      let jumpPos = JumpPosition(
        bufferId: state.activeWindow.shownBufferId, line: pos.line, column: pos.column
      )
      let jumped = handler.updateCursorToJumpPosition(buffer, state, jumpPos)
      if jumped.kind != nmrError:
        buffer.changeListPos = landing
      return jumped
    of "bookmark.toggle":
      buffer.toggleBookmark(state.cursor.line)
      return NormalModeResult(kind: nmrHandled)
    of "bookmark.next":
      let next = buffer.findNextBookmark(state.cursor.line)
      if next.isNone:
        return NormalModeResult(kind: nmrError, errorMessage: "No bookmarks")
      let jumpPos = JumpPosition(
        bufferId: state.activeWindow.shownBufferId, line: next.get, column: 0
      )
      # A jump, as Vim's `]'`.
      recordJump(state)
      return handler.updateCursorToJumpPosition(buffer, state, jumpPos)
    of "bookmark.prev":
      let prev = buffer.findPrevBookmark(state.cursor.line)
      if prev.isNone:
        return NormalModeResult(kind: nmrError, errorMessage: "No bookmarks")
      let jumpPos = JumpPosition(
        bufferId: state.activeWindow.shownBufferId, line: prev.get, column: 0
      )
      # A jump, as Vim's `['`.
      recordJump(state)
      return handler.updateCursorToJumpPosition(buffer, state, jumpPos)
    of "bookmark.clear":
      buffer.clearBookmarks()
      return NormalModeResult(kind: nmrHandled)
    of "jump.back", "jump.forward":
      # Ctrl-o / Ctrl-i - Step along the jump list
      let walk =
        if cmd.commandId == "jump.back":
          state.jumpList.walkBack(state.jumpHere, max(1, cmd.count))
        else:
          state.jumpList.walkForward(max(1, cmd.count))
      # Nothing past either end, as Vim's movemark: failing stops a register
      # or mapping, as Vim's beep does.
      let message =
        case walk
        of jwMoved: ""
        of jwEmpty: "Jump list is empty"
        of jwNotWalking: "No newer jump position"
        of jwAtOldest: "Already at oldest jump position"
        of jwAtNewest: "Already at newest jump position"
      if walk != jwMoved:
        return NormalModeResult(kind: nmrError, errorMessage: message)
      let pos = state.jumpList.walked

      # Check if we need to switch buffers
      if pos.bufferId != state.activeWindow.shownBufferId:
        return NormalModeResult(
          kind: nmrJumpToBuffer,
          nmrJumpBufferId: pos.bufferId,
          nmrJumpLine: pos.line,
          nmrJumpColumn: pos.column,
        )

      # Same buffer - update cursor position
      return handler.updateCursorToJumpPosition(buffer, state, pos)
    of "search.next.select":
      return searchMatchAndSelect(buffer, state, forward = true, max(1, cmd.count))
    of "search.prev.select":
      return searchMatchAndSelect(buffer, state, forward = false, max(1, cmd.count))
    of "visual.reselect":
      let r = reselectVisual(buffer, state)
      if r.isErr:
        return NormalModeResult(kind: nmrError, errorMessage: r.error)
      return NormalModeResult(kind: nmrHandled, modeTransition: some(r.get))
    else:
      # With the count for a command that takes one (`3n`, `3A`).
      let ctx = handler.newContext(buffer, state, viewport, cmd.register)
      let cmdResult = handler.commandRegistry.executeCommand(ctx, cmd)
      if cmdResult.isOk:
        return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
      else:
        return NormalModeResult(kind: nmrError, errorMessage: cmdResult.error)
  of ctOperatorPending:
    case cmd.operatorType
    of AnswerDiscard.operatorType:
      return answerDiscard(buffer, state, cmd.targetChar)
    of "macro-play":
      let registerOpt = cmd.targetChar.asciiChar
      if registerOpt.isNone:
        state.statusMessage = "Invalid register (use a-z, @, or :)"
        return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
      let registerChar = registerOpt.get
      let count = if cmd.count > 0: cmd.count else: 1
      if registerChar == '@':
        # @@ - repeat last macro
        if state.pendingInput.macroState.lastRegister.isSome:
          let reg = state.pendingInput.macroState.lastRegister.get
          if state.pendingInput.macroState.registers.hasKey(reg):
            let keys = state.pendingInput.macroState.registers[reg]
            return requestMacroPlayback(keys, count)
          else:
            state.statusMessage = "Register @" & $reg & " is empty"
            return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
        else:
          state.statusMessage = "No previous macro"
          return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
      elif registerChar == ':':
        # @: - repeat last Command mode command
        if state.input.commandState.lastRun.len > 0:
          let lastCmd = state.input.commandState.lastRun
          return NormalModeResult(
            kind: nmrExecCommand,
            execLine: ExecLine(text: lastCmd),
            execCommandCount: count,
            execAsRegister: true,
          )
        else:
          state.statusMessage = "No previous Command mode command"
          return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
      elif registerChar >= 'a' and registerChar <= 'z':
        if state.pendingInput.macroState.registers.hasKey(registerChar):
          state.pendingInput.macroState.lastRegister = some(registerChar)
          let keys = state.pendingInput.macroState.registers[registerChar]
          return requestMacroPlayback(keys, count)
        else:
          state.statusMessage = "Register @" & $registerChar & " is empty"
          return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
      else:
        state.statusMessage = "Invalid register (use a-z, @, or :)"
        return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
    else:
      # Handle operators that require additional input (f, t, r, etc)
      let ctx = handler.newContext(buffer, state, viewport, cmd.register)
      let cmdResult = handler.commandRegistry.executeCommand(ctx, cmd)
      if cmdResult.isOk:
        return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
      else:
        return NormalModeResult(kind: nmrError, errorMessage: cmdResult.error)
  of ctCustom, ctTextObject, ctOperator:
    # Trivial passthrough LSP commands share their commandId table with
    # executeCommandDirect via command_passthrough.
    let ptCustom = lookupPassthrough(cmd.commandId)
    if ptCustom.isSome:
      return fromPassthrough(ptCustom.get)
    if cmd.commandId == "editor.open.uri":
      if state.activeWindow.modeState.kind == mskFiler:
        # The rows hold bare names, which are no paths from anywhere else.
        return handler.runAs(buffer, state, cmd, "filer.select")
      let line = buffer.getLine(state.cursor.line)
      let uriOpt = extractUriAtPosition(line, state.cursor.column)
      if uriOpt.isSome:
        return NormalModeResult(kind: nmrOpenUri, openUri: uriOpt.get)
      let pathOpt = extractFilePathAtPosition(line, state.cursor.column)
      if pathOpt.isSome:
        return NormalModeResult(kind: nmrOpenUri, openUri: pathOpt.get)
      return NormalModeResult(
        kind: nmrError, errorMessage: "No URI or file path under cursor"
      )

    # Execute custom commands and operators through command registry
    let ctx = handler.newContext(buffer, state, viewport, cmd.register)
    # Use executeCommand to handle numeric prefixes properly
    let cmdResult = handler.commandRegistry.executeCommand(ctx, cmd)
    if cmdResult.isOk:
      return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
    else:
      return NormalModeResult(kind: nmrError, errorMessage: cmdResult.error)

proc runMappedCommand*(
    handler: NormalModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    command: Command,
    keys: seq[KeyCombo],
): NormalModeResult =
  ## Run `command`, which a listing maps `keys` to, with the count and the
  ## register typed before them. One that takes an operand key waits for it.
  let cmd = handler.keyBindingRegistry.processMapped(command, keys)
  if cmd.isNone:
    return NormalModeResult(kind: nmrHandled, modeTransition: none(EditorMode))
  handler.runCommand(buffer, state, viewport, cmd.get)

proc isHandled*(nmResult: NormalModeResult): bool =
  ## Check if the command was handled
  nmResult.kind == nmrHandled

proc hasError*(nmResult: NormalModeResult): bool =
  ## Check if there was an error
  nmResult.kind == nmrError

proc getModeTransition*(nmResult: NormalModeResult): Option[EditorMode] =
  ## Get the mode transition if any
  if nmResult.kind == nmrHandled:
    nmResult.modeTransition
  else:
    none(EditorMode)

proc getOverlayTransition*(nmResult: NormalModeResult): Option[OverlayKind] =
  ## Get the overlay transition if any
  if nmResult.kind == nmrHandled:
    nmResult.overlayTransition
  else:
    none(OverlayKind)
