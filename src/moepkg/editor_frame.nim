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

## Per-frame pipeline for the editor: background processing (`tick`: LSP, file
## watching, config reload, autosave, notifications), per-frame state
## advancement (`updateForFrame`: animation, highlight, viewport/layout), and a
## read-only draw (`draw` / `render`, main content + overlay popups). Also the
## debug-buffer refresher, notification routing, and editor shutdown.

import std/[options, strutils, monotimes, times, tables]

import celina_backend as celina

import
  types/editor_types,
  editor_reload,
  editor_config_reload,
  editor_mode,
  editor_file,
  editor_lsp,
  editor_codelens,
  editor_selectionrange,
  editor_documentsymbol,
  editor_documentlink,
  editor_signaturehelp,
  editor_hover,
  editor_callhierarchy,
  editor_navigation,
  editor_render,
  visual_selection

from command_handlers/insert_handler import runAutoTrigger

import
  config, git_cache, render_utils, logger, message_log, debug_viewer, completion,
  signature_help, hover_popup, modes, notification_popup, unicode_utils, motion, buffer,
  lsp_integration, editor_window_layout, editor_notify, macro_recording, page_scroll,
  search_ops, fold_open
import picker/[render, layout, preview, files]

export editor_notify

proc shutdown*(e: Editor) =
  ## Shutdown editor and clean up resources (including LSP servers)
  e.lsp.shutdown()

proc maybeUpdateDebugBuffer*(e: Editor) =
  ## Refresh every Debug viewer's listing periodically (auto-refresh). A
  ## window is one by its state, so a `:split` copy refreshes too.
  var debugWindows: seq[EditorWindow]
  for window in e.windowManager.windows:
    if window.modeState.kind == mskDebug:
      debugWindows.add window
  if debugWindows.len == 0:
    return

  # Check if enough time has passed since last update
  let now = getMonoTime()
  let elapsed = now - e.state.timing.lastDebugUpdate
  let threshold = initDuration(milliseconds = e.state.timing.debugUpdateInterval)

  if elapsed < threshold:
    return

  # Generate fresh debug info based on config settings
  var debugLines: seq[string] = @[]
  let debugConfig = e.config.debug

  for i, window in e.windowManager.windows:
    generateWindowInfo(
      debugLines,
      i,
      i == e.windowManager.activeWindowIndex,
      window.tabBufferId,
      window.viewport.x,
      window.viewport.y,
      window.viewport.width,
      window.viewport.height,
      window.viewport.topLine,
      window.viewport.leftCell,
      window.cursor.line,
      window.cursor.column,
      debugConfig.windowNode.enable,
    )

  for buf in e.buffers:
    generateBufferInfo(
      debugLines,
      buf.id,
      (if buf.fullPath.isSome: some($buf.fullPath.get)
      else: none(string)),
      buf.displayName,
      buf.isModified,
      buf.readOnly,
      $buf.language,
      $buf.encoding,
      buf.len,
      buf.changeSeq,
      debugConfig.bufferStatus.enable,
    )

  generateEditorStateInfo(
    debugLines, e.state.mode, e.state.previousMode, e.activeWindow.cursor.line,
    e.cursor.column, e.state.commandLine, e.state.statusMessage,
    debugConfig.editorView.enable,
  )

  generateSearchInfo(
    debugLines,
    e.state.searchLine,
    e.state.input.search.last.pattern,
    $e.state.input.search.last.direction,
    e.state.input.search.history.len,
    e.state.input.search.ignorecase,
    e.state.input.search.smartcase,
    e.state.input.search.incsearch,
    e.state.input.search.hlsearch,
    e.state.input.search.hlsearchTempDisabled,
    debugConfig.search.enable,
  )

  generateDisplayInfo(
    debugLines, e.showStatusLine, e.multiStatusLine, e.showLineNumbers,
    e.showCursorLine, e.showSyntax, e.showIndentationLines, e.showSidebar,
    e.scrollbarWidth, e.showModifiedLines, e.lineWrap, e.tabStop,
    debugConfig.editorView.enable,
  )

  generateMacroInfo(
    debugLines, e.state.pendingInput.macroState.recordingRegister,
    e.state.pendingInput.macroState.registers.len,
    e.state.pendingInput.macroState.playbackDepth,
    e.state.pendingInput.macroState.executingDepth, debugConfig.macroState.enable,
  )

  let sel = e.activeWindow.visualSelection
  generateVisualInfo(
    debugLines,
    sel.active,
    $sel.kind,
    sel.start.line,
    sel.start.column,
    sel.current.line,
    sel.current.column,
    debugConfig.visual.enable,
  )

  generateJumpListInfo(
    debugLines, e.state.jumpList.list.len, e.state.jumpList.index,
    debugConfig.jumpList.enable,
  )

  generateLspInfo(
    debugLines, e.state.lspCache.codeLensCache.itemsByLine.len,
    e.state.lspCache.locations.isSome, e.state.lspCache.codeLensCache.isValid,
    debugConfig.lsp.enable,
  )

  for window in debugWindows:
    let debugState = window.modeState.debug
    debugState.items = debugLines
    # Reclamp the selection after the item set shrinks so syncSelectionCursor
    # does not push cursor.line past the new buffer's last row.
    debugState.selectedIndex =
      clamp(debugState.selectedIndex, 0, max(0, debugLines.high))
    let newDebugBuffer = debugState.createDebugTextBuffer()

    # Preserve scroll position
    let savedTopLine = window.viewport.topLine
    let savedLeftCell = window.viewport.leftCell

    # Replace buffer in the window.
    # Debug windows hold no Insert session, so no finalization is needed.
    window.setView(newDebugBuffer)

    # Restore scroll position (clamped to valid range)
    window.viewport.resetViewportTop(min(savedTopLine, max(0, newDebugBuffer.len - 1)))
    window.viewport.leftCell = savedLeftCell
  e.state.timing.lastDebugUpdate = now

proc maybeCleanupTimedOutLspRequests(e: Editor) =
  ## Sweep timed-out LSP requests whose consumer stopped polling (e.g. a
  ## completion request left in flight when Insert mode is exited: the poller
  ## is mode-gated and never calls checkResponse again). Without this, such
  ## requests linger in activeRequests/pendingResponses for the rest of the
  ## session on features that have no cancelRequest reclaim path.
  ##
  ## Throttled to once per second: the sweep only ever removes entries already
  ## past their timeout, and active consumers reclaim their own responses via
  ## checkResponse each frame, so a high-frequency sweep buys nothing.
  ##
  ## Must run after the pollLsp* helpers so an active consumer observes its own
  ## lrsTimeout (and clears its pending id) before the sweep would drop the entry.
  let now = getMonoTime()
  let threshold = initDuration(milliseconds = e.state.timing.lspCleanupInterval)
  if now - e.state.timing.lastLspCleanup < threshold:
    return
  e.state.timing.lastLspCleanup = now

  e.lsp.cleanupTimedOutRequests()

proc tickLsp(e: Editor) =
  ## Per-frame LSP processing: poll the server, surface its messages, push
  ## buffer changes, then drain all response caches/pollers.
  ##
  ## Ordering within this phase matters: `maybeUpdateLsp` notifies the server of
  ## the latest buffer state, and the `pollLsp*` helpers below read the resulting
  ## responses, so the update must run before the polls.

  # Poll LSP for messages (non-blocking). This is the single per-frame poll:
  # the pollLspXxx helpers below rely on this and must not poll again themselves.
  e.lsp.poll(0)

  # Cleanup stale progress entries (handles missing 'end' notifications)
  e.lsp.cleanupStaleProgress()

  # Update LSP progress display
  let progressOpt = e.lsp.getLatestActiveProgress()
  if progressOpt.isSome:
    e.state.ui.lspProgressText = getProgressText(progressOpt.get)
  else:
    e.state.ui.lspProgressText = ""

  # Display any pending LSP status messages
  let lspMessages = e.lsp.getAndClearMessages()
  if lspMessages.len > 0:
    # Store LSP messages for the log viewer
    addLspMessageLog(lspMessages)
    if e.config.notification.lspForcePopup:
      # Force all LSP messages to popup notifications
      for msg in lspMessages:
        let level =
          if msg.startsWith("[LSP Error]"):
            nlError
          elif msg.startsWith("[LSP Warning]"):
            nlWarning
          else:
            nlInfo
        e.state.notificationPopup.addNotification(msg, level)
    elif e.config.notification.screenNotifications and
        e.config.notification.lspScreenNotify:
      e.notify(lspMessages[^1])
    if e.config.notification.logNotifications and e.config.notification.lspLogNotify:
      for msg in lspMessages:
        logInfo("lsp", msg)

  # Update LSP if buffer was modified
  e.maybeUpdateLsp()

  # Update LSP caches
  e.updateCodeLensCache()
  e.updateDocumentHighlightCache()
  e.updateInlayHintCache()
  # Note: updateSemanticTokensCache is called in updateForFrame after updateHighlight
  e.requestSignatureHelpFromLsp()
  # After maybeUpdateLsp, so a completion request sees the typed text.
  e.handlerManager.insertHandler.runAutoTrigger(e.activeBuffer, e.state)
  e.pollLspCompletion()
  e.pollLspHover()
  e.maybeAutoHoverDiagnostic()
  # A response that jumps ends the command that asked for it.
  e.asCommand:
    e.pollLspLocationRequest()
    e.pollLspCallHierarchy()
    e.pollLspSelectionRange()
    e.pollLspDocumentSymbols()
    e.pollLspDocumentLinks()
    e.pollLspDocumentLinkResolve()

  # Reclaim abandoned (timed-out, no longer polled) requests. Runs last so
  # active consumers process their own responses above before the sweep.
  e.maybeCleanupTimedOutLspRequests()

proc tickFileAndConfig(e: Editor) =
  ## Detect external edits and config changes and reload them.
  ## `maybeReloadExternallyModifiedFile` refreshes the conflict scan state that
  ## `tickGitAndDebug` later consumes, and `maybeReloadConfig` may rewrite
  ## `e.config`, which `tickAutoSave` reads — so this phase must run before both.
  e.maybeReloadExternallyModifiedFile()
  e.maybeReloadConfig()

proc tickGitCache(e: Editor) =
  ## Own the whole git-cache lifecycle: reap in-flight pipelines for every
  ## cached buffer (so hidden buffers don't leak child/tempfile/fd), schedule
  ## refreshes for the buffers currently on screen, then hand the newest diff
  ## to the sidebar gutter. Rendering only reads the cache.
  e.state.git.reapGitPipelines()

  # Refresh only what is displayed or explicitly requested by an embedding
  # frontend: diffs and branch lookups spawn subprocesses, so neither should
  # run without a consumer.
  let
    sl = e.config.statusLine
    frontendWantsGit = e.state.frontendSubscriptions.gitStatus
  let setup = if e.showStatusLine: sl.effectiveSetupText else: ""
  let wantsDiff =
    frontendWantsGit or e.showGitDiff or (e.showStatusLine and sl.gitChangedLines) or
    "{gitChanges}" in setup
  let wantsBranch =
    frontendWantsGit or (e.showStatusLine and sl.gitBranchName) or "{gitBranch}" in setup

  # A live `:s` preview rewrites its buffer on every key, and a diff reads the
  # buffer when scheduled: hold that buffer's refresh until the preview ends.
  let previewed =
    if e.state.ui.substitutePreview.isActive:
      e.state.ui.substitutePreview.buffer
    else:
      nil

  for i, window in e.windowManager.windows:
    # Inactive windows show git info only under showGitInactive — except
    # through setupText placeholders, which that flag does not gate.
    let isActive = i == e.windowManager.activeWindowIndex
    if wantsDiff and (isActive or sl.showGitInactive or "{gitChanges}" in setup) and
        window.buffer != previewed:
      e.state.git.scheduleGitRefresh(window.buffer)
    if wantsBranch and (isActive or sl.showGitInactive or "{gitBranch}" in setup):
      e.state.git.refreshGitBranch(window.buffer)

  if e.showGitDiff:
    e.state.git.applyPendingGitMarkers(e.activeBuffer())

proc tickGitAndDebug(e: Editor) =
  ## Git and debug updates.
  ## Depends on `tickFileAndConfig` having refreshed the conflict scan first.
  e.tickGitCache()
  e.maybeUpdateConflicts()
  e.maybeUpdateDebugBuffer()

proc tickAutoSave(e: Editor) =
  ## Auto save/backup. Reads `e.config`, so it must run after
  ## `tickFileAndConfig` has applied any reloaded config.
  e.autoSave()
  e.autoBackup()

proc tickBufferNotes(e: Editor) =
  ## Report the pending notices of every buffer on screen. Notices belong to
  ## the buffer, so an unshown buffer keeps them until some window shows it.
  var bufs: seq[TextBuffer]
  for w in e.windowManager.windows:
    if w.buffer != nil and w.buffer.pendingNotices.len > 0:
      bufs.add w.buffer
  if bufs.len > 0:
    e.drainNotices(bufs)

proc tickNotifications(e: Editor) =
  ## Dismiss expired popup notifications.
  e.state.notificationPopup.tick()

const
  PickerBudget = initDuration(milliseconds = 4)
    ## A frame's share for the picker (`advancePickerItems`).
  PickerSpareTime = initDuration(milliseconds = 12)
    ## A frame's time for the picker while no input waits, of the 16.7 ms
    ## between frames at 60 fps; the rest is for the draw.

proc tickPicker(e: Editor) =
  if e.state.isPickerOverlay:
    let started = getMonoTime()
    e.advancePickerItems(PickerBudget)
    e.advancePickerInSpareTime(PickerBudget, started + PickerSpareTime)

proc tick*(e: Editor) =
  ## Background processing: LSP, file watching, autosave, etc.
  ## Called each frame, drawn or not, before `updateForFrame`.
  ##
  ## Each phase is a self-contained proc; the call order below is significant
  ## (see the per-phase docs for the dependencies between them) and must match
  ## the original sequence.
  ##
  ## Only notifications run once the user quit: the frames left show the
  ## wait for the hooks the quit owes, and auto save must not write what `:q!`
  ## threw away. Nor while a write waits for its `BufWritePre` command: a
  ## reload, an LSP edit or an auto save would land in the middle of it.
  if e.state.quitDecided or e.waitingInPlace:
    e.tickNotifications()
    return
  e.tickLsp()
  e.tickFileAndConfig()
  e.tickGitAndDebug()
  e.tickForcedInsertBoundary()
  e.tickAutoSave()
  e.tickBufferNotes()
  e.tickNotifications()
  e.tickPicker()

proc activeIsDebugViewer(e: Editor): bool =
  ## The active window shows the debug viewer, which gets no highlight.
  e.activeWindow.modeState.kind == mskDebug

proc updateCursorMarks(e: Editor) =
  ## Find the paren matching the one under the cursor (or just before it in
  ## Insert and Replace) and the word under it,
  ## unless their inputs are those of the last answer.
  let
    buffer = e.activeBuffer()
    isDebugBuffer = e.activeIsDebugViewer()
    # Nothing on a line hidden in a closed fold shows.
    cursorShown = buffer.foldState.getCollapsedFoldAt(e.cursor.line).isNone
    wantParen = e.config.highlight.pairOfParen and not isDebugBuffer and cursorShown
    wantWord = e.config.highlight.currentWord and not isDebugBuffer and cursorShown
    parenLooksBefore = e.state.mode in {EditorMode.Insert, EditorMode.Replace}
    marksKey = CursorMarksKey(
      bufferId: buffer.id,
      contentVersion: buffer.contentVersion,
      cursor: e.cursor,
      wantParen: wantParen,
      wantWord: wantWord,
      parenLooksBefore: parenLooksBefore,
    )
  if e.state.cursorMarksKey == some(marksKey):
    return
  e.state.cursorMarksKey = some(marksKey)
  e.state.matchingParenPos = none(BufferPosition)
  e.state.matchingParenOrigin = none(BufferPosition)
  e.state.currentWord = ""
  if (wantParen or wantWord) and e.cursor.line >= 0 and e.cursor.line < buffer.len:
    let shared = buffer.sharedLine(e.cursor.line)
    template cursorLine(): untyped =
      shared.text

    if wantParen:
      let pair = buffer.findMatchingParenPair(
        e.cursor, cursorLine, lookBefore = parenLooksBefore
      )
      if pair.isSome:
        e.state.matchingParenPos = some(pair.get.match)
        # The Insert cursor sits between cells and does not show the bracket
        # it is on; in Normal the block cursor does.
        if parenLooksBefore:
          e.state.matchingParenOrigin = some(pair.get.origin)
    if wantWord:
      e.state.currentWord = cursorLine.getWordAtPosition(e.cursor.column)

proc updateForFrame*(
    e: Editor, area: Rect, frameStart: MonoTime = getMonoTime()
): bool =
  ## Advance per-frame editor state for a frame drawn at `area`: smooth-scroll
  ## animation, matching-paren / current-word, syntax + semantic highlight,
  ## viewport size, window layout (viewport scroll, selection-cursor sync,
  ## screen cursor) and the hover popup's size. `frameStart` is when the
  ## frame's work began, `tick` included; the highlight's extra time counts
  ## from it.
  ## No drawing — the draw pass (`draw`) is a read-only projection of the state
  ## this produces. Returns true if the viewport was resized.

  # Input since the last frame, whose result this one shows. Not on the first.
  # A frame drawn while a command is waited for in place comes before the
  # key's result, so it does not count.
  let showsInput =
    e.state.timing.lastFrameStart != MonoTime() and
    e.state.timing.lastInputTime > e.state.timing.lastFrameStart
  if not e.waitingInPlace:
    e.state.timing.lastFrameStart = frameStart

  # Indent options changed outside a key, as by a reloaded .editorconfig,
  # before anything lays the rows out.
  for window in e.windowManager.windows:
    e.state.syncIndentFolds(window.buffer)

  # Walk a smooth page scroll on. A resize puts the top where the cursor
  # shows, so the scroll ends first, as one in Vim would have.
  if area.width != e.screenSize.width or area.height != e.screenSize.height:
    e.state.windowDisplay.scrollAnimation.finishPageScroll()
  elif e.state.windowDisplay.scrollAnimation.active:
    e.state.windowDisplay.scrollAnimation.advancePageScroll(
      e.motionController.rowLayout()
    )
    e.state.redraw.request(rrScroll)

  # Update highlight state (skip for the debug viewer)
  let isDebugBuffer = e.activeIsDebugViewer()

  # Update syntax highlight before rendering (so semantic tokens can be applied
  # on top). The debug buffer is skipped below; the sweep after it still runs.
  let activeBuffer = e.activeBuffer()
  if not isDebugBuffer:
    # Captured before `updateHighlight` clears it, and before `followSyntax`
    # asks for colors again over the same text.
    let hadEdit = activeBuffer.highlightNeedsUpdate
    let syntaxFlipped = activeBuffer.followSyntax(e.showSyntax)
    # Budgeted re-parse per frame: a line-count change re-parses to EOF,
    # which on a large file must not block the frame; unfinished flights
    # resume below on later frames. Invalidate the LSP overlay caches only
    # on a fresh trigger (a completed flight changes no content).
    var contentChanged = false
    let hadFlight =
      activeBuffer.incrementalHighlight != nil and
      activeBuffer.incrementalHighlight.pendingReparse != nil
    # Budget for the active buffer's first slices (the inactive-buffer sweep
    # below has its own cap), charged by the ACTUAL lines each call consumed.
    # The timed loop after them goes past it.
    const ActiveFrameBudget = 4000
    var activeBudget = ActiveFrameBudget
    var consumed = 0
    let reparseOngoing = activeBuffer.updateHighlight(min(1000, activeBudget), consumed)
    activeBudget -= consumed
    if hadEdit:
      contentChanged = true
    # Continue a budgeted re-parse left in flight; completion must not
    # invalidate the LSP overlay caches (content is unchanged, and cancelling
    # the pending request would re-fetch the same content).
    if not reparseOngoing and hadFlight and activeBudget > 0:
      consumed = 0
      discard
        activeBuffer.continueIncrementalHighlight(min(1000, activeBudget), consumed)
      activeBudget -= consumed
    # Continue progressive initial highlighting. Skipped while a re-parse is
    # in flight: the delegation inside would advance it a second time within
    # the first slices.
    if activeBudget > 0 and (
      activeBuffer.incrementalHighlight == nil or
      activeBuffer.incrementalHighlight.pendingReparse == nil
    ):
      consumed = 0
      discard activeBuffer.continueInitialHighlight(min(1000, activeBudget), consumed)
      activeBudget -= consumed
    # Then more slices while the frame has time left: a slice of C costs under
    # 1 ms, and one a frame left the end of a 270k-line file uncolored for
    # seconds. Each advances the flight first, as the load waits for it, and
    # has no line cap. Input that comes meanwhile ends it, and the time the
    # frame already spent (terminal output, the picker's search in `tick`) is
    # not left for it. A frame that shows input stops sooner. Input is looked
    # for only while there is something left to color. Without a way to look
    # for it, the frame keeps to its share.
    template highlightLeft(): bool =
      let ih = activeBuffer.incrementalHighlight
      not activeBuffer.isUtilityBuffer and ih != nil and
        (ih.pendingReparse != nil or ih.parsedUpTo < activeBuffer.len - 1)

    let
      frameMs =
        if showsInput:
          min(e.state.timing.highlightInputFrameMs, e.state.timing.highlightFrameMs)
        else:
          e.state.timing.highlightFrameMs
      sliceTime = initDuration(milliseconds = frameMs)
    # Keys read during a wait in place are held where `inputArrived` does not
    # look, so that frame keeps to its share.
    while not e.inputArrived.isNil and not e.waitingInPlace and highlightLeft() and
        getMonoTime() - frameStart < sliceTime and not e.inputArrived():
      consumed = 0
      discard activeBuffer.continueInitialHighlight(1000, consumed)
      if consumed == 0:
        break
      activeBudget -= consumed
    # Colors went on, or an overlay was made again that counts no lines.
    # A utility buffer keeps its request.
    if hadFlight or syntaxFlipped or (hadEdit and not activeBuffer.isUtilityBuffer) or
        activeBudget < ActiveFrameBudget:
      e.state.redraw.request(rrHighlight)
    # If the content changed, re-apply semantic tokens
    if contentChanged:
      invalidateSemanticTokensCache(e.lsp, e.state.lspCache)
      # Inlay hints are keyed by absolute line number and rendered straight from
      # the cache, so an edit would otherwise leave stale hints on now-shifted
      # lines until the next debounced response. Drop the cache and cancel any
      # in-flight request, matching semantic tokens.
      invalidateInlayHintCache(e.lsp, e.state.lspCache)
    # Apply semantic tokens after local highlight is ready
    e.updateSemanticTokensCache()

  # Also advance re-parses and initial loads of the other open buffers: they
  # have no frame of their own, and a stale load frontier would leave tail
  # rows uncolored until the buffer reactivates. The rotating start index
  # serves every buffer at least once per `e.buffers.len` frames. Runs even
  # while the debug viewer is active.
  const InactiveFrameBudget = 2000
  var
    frameBudget = InactiveFrameBudget
    # An overlay made again or a flight ended may count no lines.
    shownAdvanced = false
  let previewed = e.state.previewedBuffer
  let bufCount = e.buffers.len
  if bufCount > 0:
    let startIdx = e.state.inactiveHighlightScanIndex mod bufCount
    e.state.inactiveHighlightScanIndex =
      (e.state.inactiveHighlightScanIndex + 1) mod bufCount
    for offset in 0 ..< bufCount:
      let buf = e.buffers[(startIdx + offset) mod bufCount]
      if buf.id == activeBuffer.id or buf.isUtilityBuffer:
        continue
      # Every buffer, the budget spent or not: another window may show it.
      buf.followSyntax(e.showSyntax)
      if frameBudget <= 0:
        continue
      let awaited = buf.highlightAwaited
      let charged = buf.advanceUndrawnHighlight(frameBudget)
      frameBudget -= charged
      if (awaited or charged > 0) and not shownAdvanced:
        # Only another window or the picker's preview showing it needs a
        # frame.
        if previewed == some(buf.id):
          shownAdvanced = true
        for window in e.windowManager.windows:
          if window.buffer == buf:
            shownAdvanced = true
            break
    if shownAdvanced:
      e.state.redraw.request(rrHighlight)

  # The preview of an open picker: a file it read is a buffer of no window.
  if e.state.isPickerOverlay:
    let layout = e.state.pickerScreenLayout(area.width, area.height)
    e.advancePickerPreview(getMonoTime(), onScreen = layout.previewShown)

  result = e.updateViewportSize(area)
  e.advanceLayoutForFrame(area)
  # After the layout, which may move the cursor onto a list's selection or
  # show the window another view.
  e.updateCursorMarks()
  e.state.updateSearchCount(e.activeBuffer())
  for window in e.windowManager.windows:
    window.viewport.noteHeight()

  # After the layout: the size follows the screen cursor.
  if e.state.lspCache.hoverPopup.isActive():
    e.state.lspCache.hoverPopup.fitHoverPopup(
      e.state.screenCursor.y,
      area.width,
      area.height,
      e.state.bottomAreaHeight(area.width),
    )

proc updateForFrame*(e: Editor, buffer: Buffer): bool =
  ## `updateForFrame` for the area of `buffer`.
  e.updateForFrame(buffer.area)

proc renderMainContent(e: Editor, buffer: var Buffer) =
  ## Paint the main editor view (always uses split view since we always have at
  ## least one window). Read-only.
  e.renderSplitView(buffer)
  e.renderBottomLines(buffer)
  e.renderTempMessages(buffer)

proc renderOverlays(e: Editor, buffer: var Buffer) =
  ## Render overlay popups (completion, signature help, CodeLens picker, hover popup).

  if e.state.mode == EditorMode.Insert:
    let completionMgr = e.handlerManager.insertHandler.completionManager
    if completionMgr.isActive() and not e.hostPopupMenus:
      # Anchor the popup to the start of the word being completed, not the
      # current cursor position. This prevents the popup from shifting when
      # cycling through candidates of different lengths.
      let anchorX = e.state.screenCursor.x - displayWidth(completionMgr.menu.prefix)
      let bottomReserve = e.state.bottomAreaHeight(buffer.area.width)
      let popupPos = calculatePopupPosition(
        anchorX, e.state.screenCursor.y, buffer.area.width, buffer.area.height,
        completionMgr.menu.entries, completionMgr.menu.maxVisible,
        e.config.autocomplete.windowBorder, bottomReserve,
      )
      renderCompletionPopup(
        buffer, completionMgr.menu, popupPos, e.config.autocomplete.windowBorder
      )

      # Render documentation panel next to completion popup. Anchor it to the
      # highlighted candidate's row (popup border + position within the visible
      # window) so it tracks the selection as you cycle, instead of pinning to
      # the popup's first row.
      if completionMgr.docPanel.visible:
        let borderOffset = if e.config.autocomplete.windowBorder: 1 else: 0
        let selectedRowOffset =
          borderOffset +
          (completionMgr.menu.selectedIndex - completionMgr.menu.scrollOffset)
        let docPos = calculateDocPanelPosition(
          popupPos, buffer.area.width, buffer.area.height, completionMgr.docPanel,
          bottomReserve, selectedRowOffset,
        )
        renderDocPanel(buffer, completionMgr.docPanel, docPos)

    let sigHelpMgr = e.handlerManager.insertHandler.signatureHelpManager
    if sigHelpMgr.isActive():
      let
        window = e.activeWindow
        cursor = window.cursor
        # Read, not taken: `getLine` would hand over the kept long line and
        # make the next frame copy it again.
        line = e.activeBuffer.sharedLine(cursor.line)
        # Measure both columns where the renderer draws them, so the gap
        # between them survives tabs and horizontal scrolling.
        trigger = e.renderedCellPos(window, line.text, sigHelpMgr.triggerCol)
        caret =
          e.renderedCellPos(window, line.text, cursor.column, window.cursorOnTabEnd)
      let anchorX =
        if trigger.row != caret.row:
          # Wrapped onto different rows: the horizontal gap says nothing about
          # where the trigger is drawn, so pin to the caret.
          e.state.screenCursor.x
        else:
          # A trigger scrolled off the left pins the popup to the text start.
          calculateSignatureHelpAnchorX(
            e.state.screenCursor.x,
            sigHelpMgr.triggerLine,
            sigHelpMgr.triggerCol,
            cursor.line,
            cursor.column,
            max(0, trigger.cellX),
            caret.cellX,
          )
      let bottomReserve = e.state.bottomAreaHeight(buffer.area.width)
      let popupPos = calculateSignatureHelpPosition(
        anchorX, e.state.screenCursor.y, buffer.area.width, buffer.area.height,
        sigHelpMgr.display.signature.len, bottomReserve,
      )
      renderSignatureHelpPopup(buffer, sigHelpMgr.display, popupPos, true)

  if e.state.lspCache.codeLensPicker.isActive:
    e.renderCodeLensPicker(buffer)

  # Render hover popup (Normal mode)
  if e.state.lspCache.hoverPopup.isActive():
    let hoverMgr = e.state.lspCache.hoverPopup
    let bottomReserve = e.state.bottomAreaHeight(buffer.area.width)
    let popupPos = calculateHoverPopupPosition(
      e.state.screenCursor.x, e.state.screenCursor.y, buffer.area.width,
      buffer.area.height, hoverMgr, bottomReserve,
    )
    renderHoverPopup(buffer, hoverMgr, popupPos, true)

  if e.state.isPickerOverlay:
    let
      layout = e.state.pickerScreenLayout(buffer.area.width, buffer.area.height)
      preview = e.pickerPreviewView(layout.preview.height)
    buffer.renderPicker(layout, e.state.pickerView(layout.list.height), preview.title)
    if layout.shown:
      e.renderPickerPreview(buffer, layout.preview, preview)

  # Render notification popups: float above the (possibly grown)
  # command-line area and the status line
  if e.state.notificationPopup.hasActiveNotifications():
    let bottomReserve = e.state.bottomAreaHeight(buffer.area.width)
    let rects = e.state.notificationPopup.calculateNotificationPositions(
      buffer.area.width, buffer.area.height, bottomReserve
    )
    for rect in rects:
      renderNotificationPopup(buffer, rect)

proc draw*(e: Editor, buffer: var Buffer) =
  ## Read-only projection of editor state onto the render buffer, after
  ## `stepFrame` for the same area. The one state write left is Config's screen
  ## cursor, which follows the rows it draws; see renderConfig. Caches that
  ## check their own keys (wrap counts, the recovery index) may fill in, and
  ## the long line kept for the windows goes once none of them shows it.
  beginSharedLineFrame()
  if buffer.area.width > 0 and buffer.area.height > 0:
    clearBuffer(buffer)

    # Always use split view rendering - each window renders based on its own mode
    e.renderMainContent(buffer)

    e.renderOverlays(buffer)
  endSharedLineFrame()

proc stepFrame*(e: Editor, area: Rect, frameStart: MonoTime = getMonoTime()) =
  ## The work of one frame, drawn or not: background processing (`tick`), then
  ## per-frame state advancement (`updateForFrame`) for a frame at `area`.
  ## `frameStart` is when the frame's work began, before what the caller ran
  ## ahead of this.
  ## A frame of no size still runs `tick`: LSP, watchers and auto save must
  ## not stall while the terminal reports zero rows or columns.
  e.tick()
  if area.width <= 0 or area.height <= 0:
    return
  discard e.updateForFrame(area, frameStart)

proc render*(e: Editor, buffer: var Buffer) =
  ## One whole frame: `stepFrame`, then a read-only draw (`draw`).
  e.stepFrame(buffer.area)
  e.draw(buffer)
