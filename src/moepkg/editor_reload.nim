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

## File reload handling: detect external edits and reload (live reload / `:e!`),
## post-reload bookkeeping (cursor clamp, git gutter, conflict rescan, LSP
## re-open), and debounced conflict-marker scanning.

import std/[options, monotimes, times]

import pkg/results

import
  types/editor_types,
  editor_buffers,
  editor_file,
  editor_hooks,
  editor_lsp,
  editor_mode,
  motion,
  editor_codelens,
  editor_notify,
  editor_substitute,
  editorconfig_helper,
  git_cache,
  git_conflict,
  key_router,
  logger,
  pending_input,
  buffer

proc isBeingEdited*(e: Editor, buf: TextBuffer): bool =
  ## True while an edit group is open on `buf`: an Insert or Replace session, or
  ## a multi-step command that began a transaction. Replacing the contents
  ## under one is unrecoverable: the reload clears the undo state while the
  ## session still holds a start position into text that is gone.
  if buf.inTransaction:
    return true
  # A live `:s` preview opens no transaction and leaves the base mode showing;
  # its Esc takes back lines a reload underneath it would have replaced.
  if e.state.ui.substitutePreview.isActive and e.state.ui.substitutePreview.buffer == buf:
    return true
  e.isTypedIn(buf)

proc invalidatePositionStateForBuffer*(e: Editor, buf: TextBuffer) =
  ## Drop or re-clamp every editor-level state naming a position in `buf`,
  ## whose contents were just replaced wholesale. Nothing is remapped across
  ## such a replacement: a position is either clamped or abandoned.
  ##
  ## Driven by the buffer at the end of every load, so `:e!`, the
  ## external-change watcher and a backup restore all reach it. Decorations
  ## living on the buffer (undo, folds, bookmarks, diagnostics) are reset by
  ## `loadFile`; position-keyed state outside it belongs here.
  let
    isActive = buf == e.activeBuffer()
    endsSelection = isActive and e.state.mode.isVisualAllMode

  # The preview's swap describes the replaced text; taking it back would write
  # into the new one. Put the cursor and view back where the preview began.
  template preview(): untyped =
    e.state.ui.substitutePreview

  if preview.isActive and preview.buffer == buf:
    if isActive:
      e.cursor = preview.originalCursor
      e.activeWindow.viewport.restoreViewState(preview.originalView)
    preview = SubstitutePreview()

  for window in e.allWindows:
    if window.buffer != buf:
      continue

    # Insert may rest one past the last character, so each window is clamped
    # with its own mode.
    let clamped = e.motionController.cursorManager.clampPosition(
      CursorPosition(x: window.cursor.column, y: window.cursor.line),
      buf,
      some(window.mode),
    )
    window.cursor = BufferPosition(line: clamped.y, column: clamped.x)
    window.preferredColumn = -1

    # The selection anchor names text the reload dropped and cannot be
    # re-derived, so the mode goes with it.
    if window.mode.isVisualAllMode:
      window.mode = EditorMode.Normal
      window.previousMode = EditorMode.Normal

    # A viewport past the new end renders an empty window that no cursor
    # movement scrolls back into view.
    if window.viewport.topLine >= buf.len:
      window.viewport.resetViewportTop(window.cursor.line)

  if isActive:
    e.state.snippetSession.active = false
    # Drop the marks with their key so none points past the new end until the
    # next frame finds them again.
    e.state.cursorMarksKey = none(CursorMarksKey)
    e.state.matchingParenPos = none(BufferPosition)
    e.state.matchingParenOrigin = none(BufferPosition)
    e.state.currentWord = ""
    # A search under way still goes back on Esc to where it began, kept in the
    # new text as the windows are above.
    let start = e.motionController.cursorManager.clampPosition(
      CursorPosition(
        x: e.state.input.search.startPos.column, y: e.state.input.search.startPos.line
      ),
      buf,
      some(EditorMode.Normal),
    )
    e.state.input.search.startPos = BufferPosition(line: start.y, column: start.x)
    if e.state.input.search.startView.isSome and
        e.state.input.search.startView.get.topLine >= buf.len:
      e.state.input.search.startView =
        some((start.y, 0, e.state.input.search.startView.get.leftCell))
    # An operator waiting for its motion anchors at the position it was typed
    # on, and would build a range from text that is gone.
    e.state.pendingInput.cancelOperatorPending()

  if endsSelection:
    # Keys typed for a command on the selection must not run without it.
    e.state.pendingInput.cancelAll(e.keyRouter.registry)
    # Those held under a prompt are the prompt's.
    if e.keyRouter.isHoldingKeys and not e.state.hasOverlay:
      e.keyRouter.dropHeldKeys()
      # Nothing is left of a mapping that kept Insert from resuming.
      e.state.insertResumeHeld = false

  # The gesture anchors into the buffer it started on, whichever is active now.
  if e.state.pointerSelection.active and e.state.pointerSelection.bufferId == buf.id:
    e.state.pointerSelection.reset()

  # Jump entries still point at this file, but a line may be gone or shorter.
  let cursorManager = e.motionController.cursorManager
  for window in e.allWindows:
    window.jumps.clampJumps(
      buf.id,
      proc(line, column: int): tuple[line, column: int] =
        let clamped = cursorManager.clampPosition(
          CursorPosition(x: column, y: line), buf, some(EditorMode.Normal)
        )
        (clamped.y, clamped.x),
    )

proc invalidateForReplacedContent*(e: Editor, buf: TextBuffer) =
  ## Everything the editor owes a buffer whose contents were just replaced
  ## wholesale. Installed as `Editor.onBufferContentReplaced`, so it runs off
  ## the load itself instead of off a caller remembering to ask.
  ##
  ## Every buffer is registered before its first load, so no load path can
  ## bypass this.
  e.invalidatePositionStateForBuffer(buf)
  # The overlay caches are keyed by line, so the ones built from `buf` now
  # describe text that is gone.
  e.invalidateLspCachesForBuffer(buf)

proc refreshBufferGitAndConflicts*(e: Editor, buf: TextBuffer) =
  ## Refresh the git-diff gutter and rescan conflict markers for `buf` after its
  ## on-disk content was replaced out-of-band (e.g. a backup restore). Operates
  ## on an arbitrary, possibly non-active buffer, so it deliberately leaves the
  ## active-buffer conflict-scan throttle (`noteConflictScan`) untouched.
  e.state.git.requestGitRefresh(buf)
  buf.refreshConflicts()

proc finishReload*(
    e: Editor, buf: TextBuffer, filePath: string, origin: ReadOrigin, announce: bool
) =
  ## Shared post-reload bookkeeping for every disk reload (watcher, `:e!`,
  ## `:q!`): refresh the git gutter, rescan conflicts, re-open the document for
  ## fresh LSP diagnostics, and announce the read as `origin`. Positions and
  ## overlays are handled by the load.
  ##
  ## `buf` need not be the active buffer; the status message and conflict-scan
  ## throttle are skipped when it is not. `announce = false` leaves the status
  ## line alone, for a reload no keystroke asked for.
  let isActive = buf == e.activeBuffer()

  # `:e` and `:e!` are the way back from `:set` to .editorconfig. A reload the
  # user did not ask for leaves what `:set` gave the buffer.
  if origin == roUser:
    buf.localIndent = LocalIndent()
  applyEditorConfigToBuffer(buf, e.config)

  if isActive:
    if announce:
      e.state.statusMessage = "File reloaded: " & buf.bufferName.get(filePath)
    e.refreshGitDiff()
    buf.refreshConflicts()
    e.noteConflictScan()
  else:
    e.refreshBufferGitAndConflicts(buf)

  e.resyncBufferAfterReload(buf)
  e.noteBufferRead(buf, origin)

proc reportExternalChange(e: Editor, buf: TextBuffer, msg: string, isError: bool) =
  ## Report something about `buf` that no keystroke asked for. The buffer in
  ## front of the user gets a status message; anything else goes through the
  ## notification path, which carries a level. Both reach `:messages`.
  if buf == e.activeBuffer():
    e.state.statusMessage = msg
  else:
    e.notify(msg, if isError: nlError else: nlInfo)

proc actOnExternalChange(e: Editor, buf: TextBuffer, filePath: string) =
  ## Handle a detected external change on `buf`: a buffer with unsaved changes
  ## is never overwritten, only warned about once; anything else is reloaded.
  ##
  ## The reload is announced as `roExternal`, which fires no `BufReadPost`:
  ## unlike `:e!`, a read hook that rewrites its file would retrigger itself,
  ## indistinguishable from another program's change.
  if buf.isModified:
    if not buf.externalModWarned:
      e.reportExternalChange(
        buf,
        "Warning: " & buf.bufferName.get(filePath) &
          " changed on disk (buffer has unsaved changes)",
        isError = false,
      )
      buf.externalModWarned = true
    return

  logInfo("editor", "File externally modified, reloading: " & filePath)
  # A reload that changes lines drops Visual mode. Saved first, the area
  # follows the new lines.
  let window = if buf == e.activeBuffer(): e.activeWindow else: nil
  let replacedArea =
    if window != nil:
      window.saveLastVisualAhead()
    else:
      none(VisualArea)
  let reloadResult =
    try:
      buf.reloadFileIfContentChanged()
    finally:
      if window != nil:
        window.settleLastVisual(replacedArea)
  if reloadResult.isErr:
    e.reportExternalChange(
      buf, "Failed to reload file: " & reloadResult.error, isError = true
    )
    return
  if not reloadResult.get:
    # Only the stat moved; `reloadFileIfContentChanged` re-baselined it.
    return

  e.finishReload(buf, filePath, roExternal, announce = buf == e.activeBuffer())

proc checkBufferForExternalChange(e: Editor, buf: TextBuffer) =
  ## One buffer's half of the poll sweep: detect a deletion, a change, or an
  ## appearing file, then warn, owe the reload until the edit group closes, or
  ## act on it now.
  # A viewer's buffer holds rendered content, not the file it came from.
  if buf.isUtilityBuffer or buf.fullPath.isNone:
    return

  let change = buf.diskChangeSince
  let filePath = $buf.fullPath.get

  if change == diskVanished:
    if not buf.externalDeleteWarned:
      e.reportExternalChange(
        buf,
        "Warning: " & buf.bufferName.get(filePath) & " was deleted on disk",
        isError = false,
      )
      buf.externalDeleteWarned = true
      # Treat the deletion as the change already reported; the return path
      # clears both flags when the file is back.
      buf.externalModWarned = true
    return

  # The file is back after a reported deletion; a later deletion or change
  # must warn again.
  if change in {diskChanged, diskAppeared, diskUnchanged} and buf.externalDeleteWarned:
    buf.externalDeleteWarned = false
    buf.externalModWarned = false

  if change notin {diskChanged, diskAppeared}:
    return

  # Mid-edit: keep the text the session started on, warn now rather than let
  # the user type against a file that moved, and owe the reload.
  if e.isBeingEdited(buf):
    buf.reloadDeferred = true
    if not buf.externalModWarned:
      e.reportExternalChange(
        buf,
        "Warning: " & buf.bufferName.get(filePath) &
          " changed on disk (not reloaded while editing)",
        isError = false,
      )
      buf.externalModWarned = true
    return

  e.actOnExternalChange(buf, filePath)

proc maybeReloadExternallyModifiedFile*(e: Editor) =
  ## Poll every file buffer for an external change and act on it: warn about a
  ## deleted file, reload a clean buffer, warn about a modified one, and owe
  ## the reload while an edit group is open. Background splits are polled too,
  ## so a `git checkout` that rewrites several open files is picked up in all
  ## of them.
  ##
  ## Enabled by `liveReloadOfFile`. The `stat` sweep is rate-limited by
  ## `fileModCheckInterval`; an owed reload is not, and runs on the first frame
  ## after the edit group closes.
  if not e.config.standard.liveReloadOfFile:
    return

  for buf in e.buffers:
    if buf.reloadDeferred and not e.isBeingEdited(buf):
      buf.reloadDeferred = false
      if buf.fullPath.isSome and buf.isExternallyModified():
        e.actOnExternalChange(buf, $buf.fullPath.get)

  let now = getMonoTime()
  let elapsed = now - e.state.timing.lastFileModCheck
  let threshold = initDuration(milliseconds = e.state.timing.fileModCheckInterval)

  if elapsed < threshold:
    return

  e.state.timing.lastFileModCheck = now

  for buf in e.buffers:
    e.checkBufferForExternalChange(buf)

proc reloadBuffer*(
    e: Editor, buf: TextBuffer, origin: ReadOrigin
): Result[void, string] =
  ## Read `buf` back from disk, its changes and undo history gone, as `:e!`
  ## does. `roUser` is a reload the user asked for, which announces itself on
  ## the status line and fires `BufReadPost`; any other origin reloads quietly.
  if buf.isUtilityBuffer:
    # Its `fullPath` is the directory it lists, not a file to read back.
    return err("Cannot reload a listing")
  if buf.fullPath.isNone:
    return err("No file name")

  let filePath = $buf.fullPath.get
  let reloadResult = buf.reloadFile()
  if reloadResult.isErr:
    return err(reloadResult.error)

  e.finishReload(buf, filePath, origin, announce = origin == roUser)
  ok()

proc reloadCurrentFile*(e: Editor, origin: ReadOrigin = roUser): Result[void, string] =
  ## Reload the current buffer from disk (for :e! command). See `reloadBuffer`.
  e.reloadBuffer(e.activeBuffer(), origin)

proc maybeUpdateConflicts*(e: Editor) =
  ## Rescan the active buffer for git conflict markers when it has been
  ## modified since the last scan. Debounced by `conflictScanInterval` to
  ## keep editing responsive on very large files.
  let activeBuffer = e.activeBuffer()
  # A terminal's output or a listing may show markers, but has no conflict.
  if e.isListing(activeBuffer):
    return
  if activeBuffer.conflictsScannedAt == some(activeBuffer.contentVersion):
    return
  # A `:s` preview's lines are not the user's text.
  if e.previewIsOn(activeBuffer):
    return
  let now = getMonoTime()
  let threshold = initDuration(milliseconds = e.state.timing.conflictScanInterval)
  if now - e.state.timing.lastConflictScan < threshold:
    return
  activeBuffer.refreshConflicts()
  e.noteConflictScan()
