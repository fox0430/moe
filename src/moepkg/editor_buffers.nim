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

## Buffer-list management for the editor: the global buffer list, per-window
## tab lists, buffer switching (:b/:bnext/:bprev/...), deletion, terminal
## teardown, and file opening into buffers (:e and friends).

import std/[math, strutils, strformat, options, os]

when not defined(moe.embedded):
  import std/[sequtils, tables]

import pkg/results

import
  types/editor_types,
  editor_mode,
  editor_hooks,
  editor_persist,
  editor_window,
  editor_window_state,
  editor_window_tab,
  window_manager,
  viewer_mode,
  buffer_listings,
  git_cache,
  buffer_load_config,
  highlight,
  logger,
  path_key,
  buffer,
  lsp_integration

when not defined(moe.embedded):
  import terminal_mode

export buffer_listings

type OpenBufferInfo* = object
  ## Frontend-neutral information about a buffer in the active window.
  id*: BufferId
  title*: string
  shownName*: Option[string]
    ## The name shown, as Vim's `bufname()`: relative when opened so, and
    ## changed by `:cd`. Not for saying which file; that is `fullPath`.
  fullPath*: Option[string]
    ## Absolute, directories followed through symlinks: which file it is.
  modified*: bool
  readOnly*: bool
  active*: bool

proc filePath*(
    info: OpenBufferInfo
): Option[string] {.
    deprecated: "use fullPath to say which file, or shownName to show it"
.} =
  info.fullPath

proc bufferTitle(buffer: TextBuffer): string =
  ## Title for a tab line: the last path component when the buffer has a path.
  buffer.canonicalLabel(baseNameOnly = true)

proc toOpenBufferInfo(buffer, activeBuffer: TextBuffer): OpenBufferInfo =
  OpenBufferInfo(
    id: buffer.id,
    title: buffer.bufferTitle,
    shownName: buffer.bufferName,
    fullPath:
      if buffer.fullPath.isSome:
        some($buffer.fullPath.get)
      else:
        none(string),
    modified: buffer.isModified,
    readOnly: buffer.readOnly,
    active: buffer == activeBuffer,
  )

proc activeWindowBuffers*(e: Editor): seq[OpenBufferInfo] =
  ## Return ordered buffer snapshots for the active window.
  ## Stale ids are ignored. The active buffer is appended when it has not yet
  ## been registered in the window's buffer list.
  let activeBuffer = e.activeBuffer
  var includesActiveBuffer = false
  for id in e.activeWindow.bufferIds:
    let buffer = e.bufferById(id)
    if buffer.isSome:
      includesActiveBuffer = includesActiveBuffer or buffer.get == activeBuffer
      result.add buffer.get.toOpenBufferInfo(activeBuffer)
  if not includesActiveBuffer:
    result.add activeBuffer.toOpenBufferInfo(activeBuffer)

proc deleteBufferAt*(e: Editor, idx: int) =
  ## Remove the buffer at `idx` from `e.buffers` and drop it from
  ## `bufferIdIndex`. Use this instead of `e.buffers.delete`.
  ## Also sends LSP didClose so a later re-open doesn't collide with stale
  ## server state (no-op for non-file buffers and untracked paths).
  if e.lsp != nil:
    e.lsp.onBufferClose(e.buffers[idx])
  e.deleteBufferAtNoLsp(idx)

proc findBufferByPath*(e: Editor, path: string): int =
  ## Buffer index for `path`, or -1 if not found.
  indexOfBufferHoldingPath(e.buffers, path)

proc shortenNames*(e: Editor, dir: string, force = true) =
  ## As Vim's shorten_fnames: names under `dir` relative to it, others full.
  ## Without `force` only a name given as a full path changes.
  for buf in e.buffers:
    if not buf.isUtilityBuffer:
      buf.shortenName(dir, force)

proc addBufferToWindowList*(e: Editor, buffer: TextBuffer) =
  ## Append `buffer.id` to the active window's per-window tab list if absent.
  if buffer.id notin e.activeWindow.bufferIds:
    e.activeWindow.bufferIds.add(buffer.id)

proc activateBufferInWindow(e: Editor, targetBuffer: TextBuffer): TabMove =
  ## Point the active window at `targetBuffer`, on the line it left there.
  ## No-op when already on this tab (preserves position).
  result = e.moveWindowToTab(e.activeWindow, targetBuffer)
  if result != tabMoved:
    return

  # syncActiveWindow also updates state.windowDisplay.currentBufferId for the Jump List anchor.
  e.syncActiveWindow()
  e.setActiveWindowScreenCursor(e.activeWindow)

proc switchToBufferByIndex*(e: Editor, index: int) =
  ## Switch the current window to display the buffer at the given index in e.buffers.
  ## Also registers the target buffer in the active window's per-window tab list.
  if index < 0 or index >= e.buffers.len:
    return

  let targetBuffer = e.buffers[index]

  # Register even when already on it (so :b <name> from another tab makes the
  # buffer show up in this window's tabs), but not in a window that refused it.
  if e.activateBufferInWindow(targetBuffer) != tabSwitchRefused:
    e.addBufferToWindowList(targetBuffer)

proc tryActivateBuffer*(e: Editor, id: BufferId): Result[void, string] =
  ## Activate a buffer by stable id and register it with the active window.
  let index = e.bufferIndexById(id)
  if index < 0:
    return err("Buffer no longer available")
  ?e.activeWindow.checkTabSwitch()
  e.switchToBufferByIndex(index)
  ok()

proc activateBuffer*(e: Editor, id: BufferId): bool =
  ## Whether the active window now shows `id`. Kept at `bool` because
  ## `moepkg/frontend` exports this name; `tryActivateBuffer` reports the reason.
  tryActivateBuffer(e, id).isOk

proc currentBufferIndex*(e: Editor): int =
  ## Get the position of the active buffer in e.buffers.
  ## Returns -1 if not found.
  e.bufferIndexById(e.activeBuffer().id)

proc refuseTabSwitch(e: Editor): bool =
  ## True when the active window keeps its own tab, leaving the reason in the
  ## status message.
  let switchable = e.activeWindow.checkTabSwitch()
  if switchable.isErr:
    e.state.statusMessage = switchable.error
    return true
  false

proc switchToDrawnTab*(e: Editor, tab: TextBuffer) =
  ## Switch the active window to a tab from `drawnTabs`. The tab line falls
  ## back to the window's view, which may be no buffer of the editor.
  if e.bufferById(tab.id).isNone or e.refuseTabSwitch():
    return
  discard e.activateBufferInWindow(tab)

proc switchToWindowBuffer*(e: Editor, windowIndex: int): bool =
  ## Switch to a buffer in the active window's tab list by tab position.
  ## Silently drops the call if the entry is stale (buffer was deleted).
  ## Returns false when the window refuses another tab, leaving the refusal
  ## reason in the status message.
  if windowIndex < 0 or windowIndex >= e.activeWindow.bufferIds.len:
    return true

  # A refused window keeps its tab, so its own entry is not stale either.
  if e.refuseTabSwitch():
    return false

  let id = e.activeWindow.bufferIds[windowIndex]
  let bufOpt = e.bufferById(id)
  if bufOpt.isNone:
    # Stale entry — buffer was bdelete'd; drop it.
    e.activeWindow.bufferIds.delete(windowIndex)
    return true

  discard e.activateBufferInWindow(bufOpt.get)
  return true

when not defined(moe.embedded):
  proc closeTerminalBuffer*(e: Editor, bufId: BufferId) =
    ## Tear down a Terminal session: free its PTY, drop the buffer from all
    ## bookkeeping, and move every window that was displaying it to a sibling
    ## tab (or to a fresh No Name buffer when the window has no tabs left).
    ## No-op when `bufId` is not a registered terminal — non-terminal buffers
    ## must go through `deleteCurrentBuffer`/`removeBufferAt` instead.
    if not e.terminalStates.hasKey(bufId):
      return
    let copy = e.terminalStates[bufId].lastSnapshot
    if copy != nil:
      e.state.tabLines.keepItIf(it.bufferId != copy.id)
    e.terminalStates[bufId].cleanup()
    e.terminalStates.del(bufId)

    # Snapshot which windows had this buffer active, plus their tab-list index,
    # before we mutate the lists.
    var followups: seq[tuple[winIdx: int, tabIdx: int]] = @[]
    for wi, w in e.windowManager.windows:
      if w.buffer != nil and w.tabBufferId == bufId:
        var idx = -1
        for i, bid in w.bufferIds:
          if bid == bufId:
            idx = i
            break
        followups.add((wi, idx))

    e.pruneBufferIdFromAllWindows(bufId)
    let bidx = e.bufferIndexById(bufId)
    if bidx >= 0:
      # Mirror removeBufferAt: evict before delete so the buffer's pointer can't
      # alias a future buffer via a leftover cache entry.
      e.state.git.evictGitCacheForBuffer(e.buffers[bidx])
      e.deleteBufferAt(bidx)

    let prevActive = e.windowManager.activeWindowIndex
    for fu in followups:
      let w = e.windowManager.windows[fu.winIdx]
      if w.bufferIds.len > 0:
        # Prefer the tab that took the closed terminal's slot (formerly
        # tabIdx+1); fall back to the previous tab when the closed terminal
        # was the rightmost. Matches Vim's `:bd` "next-then-prev" preference.
        # The `tabIdx < 0` branch is defensive — it only triggers if the
        # window displayed the terminal without registering it in bufferIds,
        # which shouldn't happen but would otherwise leave `w.buffer`
        # dangling at the just-deleted buffer.
        let newIdx =
          if fu.tabIdx >= 0 and fu.tabIdx < w.bufferIds.len:
            fu.tabIdx
          else:
            w.bufferIds.len - 1
        let target = e.bufferById(w.bufferIds[newIdx])
        if w.viewerEntry.isNone and fu.winIdx == prevActive:
          # Shared transition finalizes Insert and reapplies forceInsertMode.
          discard e.switchToWindowBuffer(newIdx)
        elif target.isSome:
          e.moveTabUnder(w, target.get)
        else:
          w.bufferIds.delete(newIdx)
      else:
        # No tabs left: adopt a global survivor, else a blank.
        let target =
          if e.buffers.len > 0:
            e.buffers[min(max(bidx, 0), e.buffers.len - 1)]
          else:
            let blank = newTextBuffer("")
            e.addBuffer(blank)
            blank
        w.bufferIds.add(target.id)
        e.moveTabUnder(w, target)
    # Re-anchor to the active window and refresh its cursor.
    e.syncActiveWindow()
    e.setActiveWindowScreenCursor(e.activeWindow)

  proc cleanupAllTerminals*(e: Editor) =
    ## Tear down every live Terminal session's PTY on editor exit/crash.
    ##
    ## `closeTerminalBuffer` only runs on an explicit tab close, so any shell
    ## spawned by `:terminal` and still open when moe quits or crashes would
    ## otherwise be reaped only via the kernel closing the master fd at process
    ## exit — which merely raises SIGHUP on the foreground process group. A shell
    ## (or foreground child) that ignores SIGHUP, was disowned, or sits in its
    ## own process group survives as an orphan, and the fd/zombie linger.
    ##
    ## `cleanup()` closes each PTY's master fd and sends SIGTERM to (and reaps)
    ## the shell's process group deterministically. Unlike `closeTerminalBuffer`,
    ## this does not rewire windows or buffer lists: the editor is exiting, so
    ## only the OS resources need releasing. Idempotent and safe on an empty map.
    for termState in e.terminalStates.values:
      termState.cleanup()
    e.terminalStates.clear()

type
  BufferStop = tuple[window: int, tab: BufferId, focusOnly: bool]
    ## `focusOnly`: the stop takes the focus and turns no tab.

  CycleScope = enum
    csActiveWindow ## The active window's tabs (gt).
    csConfigured ## What `bufferCycleAcrossWindows` says (:bnext).

proc crossesWindows(e: Editor, scope: CycleScope): bool =
  ## Whether the cycle has a file window to cross to: a second one, or any one
  ## from the sidebar.
  if scope != csConfigured or not e.config.standard.bufferCycleAcrossWindows:
    return false
  let fileWindows = e.mainWindowCount()
  fileWindows > 1 or (fileWindows == 1 and e.activeWindow.isSidebar)

proc bufferStops(e: Editor, scope: CycleScope): seq[BufferStop] =
  ## The stops of a cycle, window by window. Only the active window's tabs can
  ## turn; any other window is one stop on what it shows, as is a window
  ## under a viewer when crossing.
  let
    crossing = e.crossesWindows(scope)
    activeIndex = e.windowManager.activeWindowIndex
  for i, win in e.windowManager.windows:
    if i == activeIndex and (not crossing or e.isShowingTab(win, win.tabBufferId)):
      for id in win.bufferIds:
        if e.bufferById(id).isSome:
          result.add (i, id, false)
      if win.tabBufferId notin win.bufferIds and e.bufferById(win.tabBufferId).isSome:
        result.add (i, win.tabBufferId, false)
    elif crossing and not win.isSidebar:
      result.add (i, win.tabBufferId, true)

proc currentStop(e: Editor, stops: seq[BufferStop]): int =
  ## Position of the active window's stop in `stops`, or -1.
  for i, stop in stops:
    if stop.window == e.windowManager.activeWindowIndex and
        (stop.focusOnly or stop.tab == e.activeWindow.tabBufferId):
      return i
  -1

proc isOnStop(e: Editor, stop: BufferStop): bool =
  stop.window == e.windowManager.activeWindowIndex and
    (stop.focusOnly or e.isShowingTab(e.activeWindow, stop.tab))

proc isOnlyStop(e: Editor, stops: seq[BufferStop]): bool =
  ## True when no stop leads anywhere but the active window.
  stops.len == 0 or
    (stops.len == 1 and stops[0].window == e.windowManager.activeWindowIndex)

proc landOnStop(e: Editor, stop: BufferStop) =
  e.state.statusMessage = ""
  if stop.focusOnly:
    e.focusWindow(stop.window)
  else:
    discard e.activateBufferInWindow(e.bufferById(stop.tab).get)

proc refuseCycle(e: Editor, scope: CycleScope): bool =
  ## Crossing takes the focus away and turns no tab of the active window, so
  ## only a cycle inside it can be refused.
  not e.crossesWindows(scope) and e.refuseTabSwitch()

proc cycleStops(e: Editor, scope: CycleScope, step: int) =
  ## Land `step` (1 or -1) stops on, wrapping around.
  if e.refuseCycle(scope):
    return
  let stops = e.bufferStops(scope)
  if e.isOnlyStop(stops):
    e.state.statusMessage = "E88: There is only one buffer"
    return

  let curIdx = e.currentStop(stops)
  # An unknown tab reads as "outside the list", so either way wraps to its end.
  e.landOnStop(
    stops[
      if curIdx < 0:
        (if step > 0: 0 else: stops.high)
      else:
        floorMod(curIdx + step, stops.len)
    ]
  )

proc landOnEndStop(e: Editor, last: bool) =
  if e.refuseCycle(csConfigured):
    return
  let stops = e.bufferStops(csConfigured)
  if not e.isOnlyStop(stops):
    let stop =
      if last:
        stops[^1]
      else:
        stops[0]
    if not e.isOnStop(stop):
      e.landOnStop(stop)
      return
  e.state.statusMessage = "Already at " & (if last: "last" else: "first") & " buffer"

proc switchToNextBuffer*(e: Editor) =
  ## Move to the next tab (:bnext). With `bufferCycleAcrossWindows`, the focus
  ## goes on from a window's last tab to what the next window shows.
  e.cycleStops(csConfigured, 1)

proc switchToPrevBuffer*(e: Editor) =
  ## Move to the previous tab (:bprev). With `bufferCycleAcrossWindows`, the
  ## focus goes back from a window's first tab to what the previous window shows.
  e.cycleStops(csConfigured, -1)

proc switchToFirstBuffer*(e: Editor) =
  ## Move to the first stop (:bfirst): the first window with
  ## `bufferCycleAcrossWindows`, else the active window's first tab.
  e.landOnEndStop(last = false)

proc switchToLastBuffer*(e: Editor) =
  ## Move to the last stop (:blast): the last window with
  ## `bufferCycleAcrossWindows`, else the active window's last tab.
  e.landOnEndStop(last = true)

proc switchToNextTab*(e: Editor) =
  ## Switch to the next tab in the active window's tab list (gt).
  e.cycleStops(csActiveWindow, 1)

proc switchToPrevTab*(e: Editor) =
  ## Switch to the previous tab in the active window's tab list (gT).
  e.cycleStops(csActiveWindow, -1)

proc commandAlternate(e: Editor): Option[TextBuffer] =
  ## The alternate buffer of the active window, or from the FileTree sidebar
  ## that of the window it serves.
  var win = e.activeWindow
  if win.isSidebar:
    let target = e.sidebarTarget()
    if target < 0:
      return none(TextBuffer)
    win = e.windowManager.windows[target]
  e.bufferById(win.alternateBufferId)

proc resolveBufferArg*(e: Editor, arg: string): Result[BufferId, string] =
  ## Resolve a `:b`-style argument — a stable buffer number (`BufferId`, as
  ## shown by `:ls`), `#` for the alternate buffer or the best name match — to a
  ## registered buffer id.
  if arg.len == 0:
    return err("E94: No matching buffer for " & arg)

  if arg == "#":
    let alternate = e.commandAlternate()
    if alternate.isNone:
      return err("E23: No alternate file")
    return ok(alternate.get.id)

  # A number is not a position in the list: deleting a buffer never renumbers
  # the others.
  try:
    let bufNum = parseInt(arg)
    for buf in e.buffers:
      if buf.id.int == bufNum:
        return ok(buf.id)
    return err("E86: Buffer " & $bufNum & " does not exist")
  except ValueError:
    discard # Not a number, try matching by name

  # Take the first attempt, strictest first, that leaves a single buffer; at
  # each one a session name goes before a file name. Several buffers for one
  # file count once.
  let cwd =
    try:
      normalizedPath(getCurrentDir())
    except OSError:
      ""
  var names = newSeq[seq[string]](e.buffers.len)
  var paths = newSeq[string](e.buffers.len)
  for i, buf in e.buffers:
    names[i] = buf.fileMatchNames(cwd)
    if buf.fullPath.isSome:
      paths[i] = $buf.fullPath.get

  var ambiguous = false
  for attempt in BufferMatchAttempt:
    for bySession in [true, false]:
      var found = -1
      for i, buf in e.buffers:
        let hit =
          if bySession:
            buf.matchAliases.matchesAt(arg, attempt)
          else:
            names[i].matchesAt(arg, attempt)
        if not hit:
          continue
        if found >= 0:
          if paths[i].len > 0 and
              (paths[i] == paths[found] or sameFileEntity(paths[i], paths[found])):
            continue
          found = -2
          break
        found = i
      if found >= 0:
        return ok(e.buffers[found].id)
      if found == -2:
        ambiguous = true

  if ambiguous:
    return err("E93: More than one match for " & arg)
  err("E94: No matching buffer for " & arg)

proc switchToBuffer*(e: Editor, arg: string): bool =
  ## Switch to a buffer by number or name (:b N, :b # or :b name)
  ## Returns true if successful, false otherwise
  ## Uses the buffer list (not windows) like Vim

  logDebug("editor", "switchToBuffer called with arg: " & arg)
  logDebug("editor", "buffers.len: " & $e.buffers.len)
  # Log each buffer's path for debugging
  for i, buf in e.buffers:
    logDebug("editor", "  buffer[" & $i & "]: " & buf.canonicalLabel)

  let switchable = e.activeWindow.checkTabSwitch()
  if switchable.isErr:
    e.state.statusMessage = switchable.error
    return false

  let resolved = e.resolveBufferArg(arg)
  if resolved.isErr:
    e.state.statusMessage = resolved.error
    return false

  let targetId = resolved.get
  if e.isShowingTab(e.activeWindow, targetId):
    # An overlay covering the tab does not count as showing it
    logDebug("editor", "Already showing this buffer")
    return true

  logDebug("editor", "Switching to buffer id: " & $targetId)
  discard e.tryActivateBuffer(targetId)
  e.state.statusMessage = ""
  return true

proc isBufferShared*(e: Editor, buffer: TextBuffer): bool =
  ## Whether more than one window holds `buffer`, so closing one loses nothing.
  e.holderCount(buffer) > 1

proc removeBufferAt*(e: Editor, idx: int): TextBuffer =
  ## Drop the buffer at `idx` from `e.buffers`, evict its git diff/branch cache
  ## entries, and prune its id from every window's per-window tab list. Returns
  ## the deleted `TextBuffer` ref so callers can still use it to identify which
  ## windows were displaying it.
  ##
  ## Caller is responsible for repointing those windows at a survivor buffer
  ## (see `redirectWindowsFromBuffer`); this proc does not touch
  ## `window.buffer`.
  result = e.buffers[idx]
  # Evict before removal so any in-flight async `git diff` is terminated and
  # the buffer's pointer can't alias a future buffer via leftover Table entries.
  e.state.git.evictGitCacheForBuffer(result)
  e.deleteBufferAt(idx)
  e.pruneBufferIdFromAllWindows(result.id)

proc redirectWindowsFromBuffer*(
    e: Editor, deletedBuffer: TextBuffer, newBuf: TextBuffer
) =
  ## Move every window parked on `deletedBuffer` to `newBuf` and register
  ## `newBuf.id` in its tab list. Only tabs move: a view other than the tab is
  ## never a registered buffer (a listing, a Terminal snapshot), and a viewer
  ## derives the tab's view again when it ends.
  for window in e.windowManager.windows:
    if window.tabBufferId != deletedBuffer.id:
      continue
    e.moveTabUnder(window, newBuf)
    if newBuf.id notin window.bufferIds:
      window.bufferIds.add(newBuf.id)

proc deleteBufferById*(e: Editor, id: BufferId): Result[(), string] =
  when not defined(moe.embedded):
    if e.terminalStates.hasKey(id):
      # Terminal sessions need PTY cleanup; delegate to the dedicated path
      # so the state map stays in sync.
      e.closeTerminalBuffer(id)
      return ok(())

  let bufferIndex = e.bufferIndexById(id)
  if bufferIndex < 0:
    return err("Buffer does not exist")
  e.rememberBookmarks(e.buffers[bufferIndex])
  e.saveBufferCursorPosition(e.buffers[bufferIndex])
  let deletedBuffer = e.removeBufferAt(bufferIndex)

  let newBuf =
    if e.buffers.len == 0:
      # Last buffer just went away: the windows on it move to a fresh
      # `[No Name]` buffer, whichever window is active.
      e.addEmptyBuffer()
    else:
      # Same index now refers to what used to be the next buffer, clamped.
      e.buffers[min(bufferIndex, e.buffers.len - 1)]

  e.redirectWindowsFromBuffer(deletedBuffer, newBuf)
  # `syncActiveWindow` realigns `state.windowDisplay.currentBufferId` to the active window's
  # buffer, so no explicit currentBufferId reassignment is needed here.
  e.syncActiveWindow()
  e.setActiveWindowScreenCursor(e.activeWindow)
  ok(())

proc isTerminalBuffer*(e: Editor, id: BufferId): bool =
  ## Whether `id` names a live Terminal session rather than editable text.
  ## Its buffer is an empty placeholder, so the session table is the only
  ## record.
  when defined(moe.embedded):
    false
  else:
    id in e.terminalStates

proc isJobRunning*(e: Editor, id: BufferId): bool =
  ## Whether `id` names a Terminal session whose job has not ended.
  when defined(moe.embedded):
    false
  else:
    let session = e.terminalStates.getOrDefault(id)
    session != nil and session.exitCode.isNone

proc closeBuffer*(e: Editor, id: BufferId, force = false): Result[(), string] =
  ## Close a buffer by stable id while preserving editor lifecycle invariants.
  ## Modified buffers and running Terminal jobs are rejected, as Vim's `:bd`
  ## does, unless `force` discards the changes or ends the job as `:bd!`. A
  ## Terminal session uses terminal teardown.
  let buffer = e.bufferById(id)
  if buffer.isNone:
    return err("Buffer does not exist")
  if not force:
    if e.isJobRunning(id):
      return err("Job still running (add ! to end the job)")
    if not e.isTerminalBuffer(id) and buffer.get.isModified:
      return err("No write since last change (add ! to override)")
  e.deleteBufferById(id)

proc deleteBufferByArg*(
    e: Editor, arg: string, force: bool = false
): Result[(), string] =
  ## Delete a buffer named by a `:b`-style argument: a stable number as shown
  ## by `:ls`, `#` for the alternate buffer, or the best name match (`:bd N`,
  ## `:bd #`, `:bd name`). `force` skips the modified and running-job checks as
  ## `:bd!` does. Refusals come back as `err`, not a status message, so an
  ## embedding caller can tell a refusal from a deletion.
  let resolved = e.resolveBufferArg(arg)
  if resolved.isErr:
    return err(resolved.error)
  e.closeBuffer(resolved.get, force)

proc moveBuffer*(e: Editor, id: BufferId, destination: Natural): bool =
  ## Move a buffer to a zero-based position in the active window's ordering.
  ## Returns false when the id or destination is not in that ordering.
  let destinationIndex = destination.int
  if destinationIndex >= e.activeWindow.bufferIds.len:
    return false

  var source = -1
  for index, bufferId in e.activeWindow.bufferIds:
    if bufferId == id:
      source = index
      break
  if source < 0:
    return false
  if source == destinationIndex:
    return true

  e.activeWindow.bufferIds.delete(source)
  e.activeWindow.bufferIds.insert(id, destinationIndex)
  true

proc deleteCurrentBuffer*(e: Editor, force: bool = false): Result[(), string] =
  ## `:bd`: end the active window's viewer or FileTree if it shows one, else
  ## delete the buffer it is parked on. `ok` therefore does not always mean a
  ## buffer went; a host closing a tab by id uses `closeBuffer`.
  ## Every window that was showing it switches to another buffer — windows
  ## themselves stay open. If this was the only buffer, a fresh empty
  ## `[No Name]` buffer takes its place.
  ##
  ## The target is the window's tab, not `activeBuffer()` — they differ in
  ## Terminal-Normal. `force` skips the modified and running-job checks as
  ## `:bd!` does.
  ##
  ## Refusals come back as `err`, not a status message, so an embedding caller
  ## can tell a refusal from a deletion.
  let win = e.activeWindow
  if win.viewerEntry.isSome:
    e.closeLiveViewer()
    return ok(())
  if win.isSidebar:
    e.closeFileTree()
    return ok(())
  e.closeBuffer(e.tabBuffer(win).id, force)

proc loadOrCreateBuffer*(
    e: Editor, path: string, origin = roUser
): Result[TextBuffer, string] =
  ## Return the buffer for `path`: reuse an existing one from the global
  ## buffer list, or create, initialise, and register a new buffer.
  ## New buffers are loaded from disk when the file exists, otherwise created
  ## empty with its name set (for saving later), then have EditorConfig and
  ## reserved-word highlighting applied. `origin` is as for `initLoadedBuffer`.
  let existingIndex = e.findBufferByPath(path)
  if existingIndex >= 0:
    return ok(e.buffers[existingIndex])

  let newBuffer = newTextBuffer()
  newBuffer.loadWithConfig(e.config):
    # Register before loading so the load announces itself through the hook
    # `addBuffer` installs. A failed load is unregistered again.
    e.addBuffer(newBuffer)
    # Stamp before the existence check, as loadFile does.
    var stamp = captureFileStamp(path)
    if fileExists(path):
      let loadResult = newBuffer.loadFile(path)
      if loadResult.isErr:
        e.unregisterBufferNoLsp(newBuffer)
        return err(loadResult.error)
    else:
      let full = fullNameOf(path)
      if full.isErr:
        e.unregisterBufferNoLsp(newBuffer)
        return err(full.error)
      newBuffer.takeName(full.get, path)
      newBuffer.language = detectLanguage(path)
      if stamp.observed == fileObservedPresent:
        # File vanished between stat and check; fail closed so unread bytes are not truncated.
        let again = captureFileStamp(path)
        stamp =
          if again.observed == fileObservedPresent:
            FileStamp(observed: fileNeverObserved)
          else:
            again
      # Baseline absent so a later appearing file reads as created externally.
      newBuffer.applyFileStamp(stamp)

  # Mirror loadFile's per-buffer initialisation (bookmarks, git diff, conflict
  # markers, LSP didOpen) so files reached via :e, the FileTree opener and
  # multi-file startup get the same setup as the first file. Shared with the
  # split startup path (registerSplitBuffer) so the file looks identical however
  # it is opened.
  e.initLoadedBuffer(newBuffer, origin)
  ok(newBuffer)

proc openFileInBackground*(e: Editor, path: string): Result[TextBuffer, string] =
  ## Open `path` as a buffer without showing it anywhere: it joins the global
  ## buffer list but no window's tab list, so nothing on screen moves.
  ##
  ## Gives a file an undoable editing history before it is rewritten on the
  ## user's behalf.
  e.loadOrCreateBuffer(path, roInternal)

proc moveAlternates*(editor: Editor, stale: BufferId, buf: TextBuffer) =
  ## Let a window whose alternate was `stale`, a buffer `buf` replaced, go to
  ## `buf` with `:b #`.
  for window in editor.windowManager.windows:
    if window.alternateBufferId == stale and window.tabBufferId != buf.id:
      window.alternateBufferId = buf.id

proc isReusableEmptyTab(e: Editor, win: EditorWindow, buf: TextBuffer): bool =
  ## Vim's `curbuf_reusable`: an unnamed, unchanged, empty buffer that no other
  ## window holds or lists. Listings and command output are not files to
  ## replace, as Vim keeps a 'buftype' buffer.
  if buf.fullPath.isSome or buf.isModified or buf.len != 1 or buf[0].len != 0:
    return false
  if e.bufferById(buf.id).isNone or buf.isUtilityBuffer or
      buf.id == e.state.commandOutputBufferId or e.isTerminalBuffer(buf.id):
    return false
  # Asked before and after `win` leaves it, so `win` itself is not counted.
  for other in e.windowManager.windows:
    if other != win and (e.holds(other, buf) or buf.id in other.bufferIds):
      return false
  true

proc openFileInActiveWindow*(
    e: Editor, path: string, replaced: var BufferId
): Result[TextBuffer, string] =
  ## Open `path` in the active window, as `:e` does, and return the buffer now
  ## shown there: the one already holding the file, or a freshly loaded one.
  ## Either way it joins the window's tab list. An empty `[No Name]` tab left
  ## behind goes away and the file takes its place, as Vim reuses it; its id
  ## goes to `replaced`, else `BufferId(0)`.
  replaced = BufferId(0)
  let win = e.activeWindow
  ?win.checkTabSwitch()
  let
    oldTab = e.tabBuffer(win)
    reuse = e.isReusableEmptyTab(win, oldTab)
    alternate = win.alternateBufferId
  let buffer = ?e.loadOrCreateBuffer(path)
  let listed = buffer.id in win.bufferIds
  e.switchToBufferByIndex(e.bufferIndexById(buffer.id))
  if reuse and buffer != oldTab and win.tabBufferId == buffer.id and
      e.isReusableEmptyTab(win, oldTab):
    let slot = win.bufferIds.find(oldTab.id)
    if not listed and slot >= 0:
      discard e.moveBuffer(buffer.id, slot)
    if e.deleteBufferById(oldTab.id).isErr:
      return ok(buffer)
    replaced = oldTab.id
    # Where Vim reuses the buffer number, moe keeps the file's own id and moves
    # what pointed at the empty buffer to it.
    for jump in e.state.jumpList.list.mitems:
      if jump.bufferId == oldTab.id:
        jump.bufferId = buffer.id
    e.moveAlternates(oldTab.id, buffer)
    # The empty buffer was never a file to go back to.
    win.alternateBufferId =
      if alternate != buffer.id and e.bufferById(alternate).isSome:
        alternate
      else:
        BufferId(0)
  ok(buffer)

proc openFileInActiveWindow*(e: Editor, path: string): Result[TextBuffer, string] =
  ## `openFileInActiveWindow` for a caller that keeps no reference to the
  ## replaced buffer.
  var replaced: BufferId
  e.openFileInActiveWindow(path, replaced)

proc editFile*(e: Editor, path: string): Result[(), string] =
  ## Load a file and switch to it (like :e in Vim)
  ## If the buffer already exists in the buffer list, switch to it
  ## If the file doesn't exist, create an empty buffer with the path set (new file)

  logDebug("editor", "editFile called with path: " & path)
  logDebug("editor", "Current buffers.len: " & $e.buffers.len)

  discard ?e.openFileInActiveWindow(path)
  logDebug("editor", "editFile completed, buffers.len: " & $e.buffers.len)
  ok(())

proc openFileInNewRightWindow*(e: Editor, path: string): Result[(), string] =
  ## Create a new editor window to the right of the currently active FileTree
  ## window and load the given file into it. Used when FileTree is the only
  ## window open.
  # Check the room first so a refused open loads nothing.
  discard ?e.roomBesideSidebar()
  let bufferResult = e.loadOrCreateBuffer(path)
  if bufferResult.isErr:
    return err(bufferResult.error)
  ?e.openWindowBesideSidebar(bufferResult.get)
  ok(())

proc openAdditionalStartupFiles*(
    e: Editor, filePaths: openArray[string], readonly: bool
) =
  ## Open the extra command-line files (everything after the first, which
  ## loadFile already loaded into the active buffer). With auto-split each file
  ## opens in its own split window, in argument order below (right of) the one
  ## before, as Vim's `-o`/`-O`; the files left without room for a window, and
  ## every file without auto-split, are registered as separate buffers (like :badd)
  ## in the first window's tab list so :bnext/:bprev can reach them.
  ## Missing files are skipped. Sharing one loop keeps the split and no-split
  ## startup paths in sync. The focus stays on the first file, as after Vim's
  ## edit_buffers.
  let
    first = e.activeWindow
    firstAlternate = first.alternateBufferId
    splitType = e.config.startUpFileOpen.splitType
  var
    opened: seq[EditorWindow]
    unsplit: seq[TextBuffer]
    splitting = e.config.startUpFileOpen.autoSplit
  for i in 1 ..< filePaths.len:
    let filePath = filePaths[i]
    if not fileExists(filePath):
      continue

    if splitting:
      let splitResult =
        case splitType
        of stVertical:
          e.vsplit(some(filePath), right = true)
        of stHorizontal:
          e.hsplit(some(filePath), below = true)
      if splitResult.isOk:
        opened.add e.activeWindow
        if readonly:
          e.activeBuffer().readOnly = true
          e.enforceModePolicy()
        continue
      if splitResult.error != NotEnoughRoom:
        # The file could not be read: the buffer list would fail on it too.
        logError("moe", fmt"Failed to split for {filePath}: {splitResult.error}")
        continue
      # As Vim's make_windows, open only the windows that fit.
      splitting = false

    let bufResult = e.loadOrCreateBuffer(filePath)
    if bufResult.isErr:
      logError("moe", fmt"Failed to open {filePath}: {bufResult.error}")
    else:
      unsplit.add bufResult.get
      if readonly:
        bufResult.get.readOnly = true
  # As Vim's edit_buffers, every window comes from the first file, not from the
  # window before it as `:split file` would.
  first.alternateBufferId = firstAlternate
  for win in opened:
    win.alternateBufferId =
      if win.tabBufferId == first.tabBufferId:
        BufferId(0)
      else:
        first.tabBufferId
  # Each split shrank the windows before it, so centre them at their final size.
  if e.windowManager.windows.len > 1:
    for win in e.windowManager.windows:
      e.centerCursorLine(win)
  e.focusWindow(e.windowManager.windows.find(first))
  for buf in unsplit:
    e.addBufferToWindowList(buf)
