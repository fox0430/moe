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

import std/[algorithm, math, strutils, strformat, options, os]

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
  lsp_integration,
  unicode_utils

when not defined(moe.embedded):
  import terminal_mode

export buffer_listings

type
  ColumnUnit* = enum
    cuChar ## Characters, as the cursor counts them.
    cuUtf16 ## UTF-16 code units, as LSP positions count them.

  TargetPosition* = object
    ## Where a jump puts the cursor. The column is read in the opened buffer,
    ## since a UTF-16 offset needs the line's text.
    line*, column*: int
    unit*: ColumnUnit

type Landing* = object
  ## A move of the active window that nothing can refuse any more, found by
  ## `resolveBuffer` or `resolveFile` for `land` to make. In between is where
  ## a jump is recorded, as Vim's setpcmark: the move cannot fail after it.
  buffer: TextBuffer
  emptyTab: TextBuffer # The empty [No Name] the file takes the place of, or nil
  listed: bool # Whether the window listed `buffer` before the move
  alternate: BufferId # The window's alternate before the move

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

proc addToJumpList*(e: Editor, jumpPos: JumpPosition) =
  ## Add `jumpPos`, where a jump started, to the jump list.
  e.state.jumpList.addJump(jumpPos)

proc markLeaving(e: Editor, to: BufferId) =
  ## Record where the active window stands as a jump before it goes to `to`,
  ## as Vim's set_curbuf for `:b`: Ctrl-o comes back to it. Called once
  ## nothing can refuse the move and before it, so an empty [No Name] `to`
  ## takes the place of hands the jump on. Going to what the window shows
  ## already is no move, as Vim's `:b` on the current buffer.
  if e.isShowingTab(e.activeWindow, to):
    return
  e.addToJumpList(e.state.jumpHere)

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

proc resolveBuffer*(e: Editor, id: BufferId): Result[Landing, string] =
  ## The move of the active window to buffer `id`. The error says why not: a
  ## buffer that no longer exists, or the FileTree sidebar refusing another
  ## tab.
  let buffer = e.bufferById(id)
  if buffer.isNone:
    return err("Buffer no longer available")
  ?e.activeWindow.checkTabSwitch()
  ok(Landing(buffer: buffer.get))

proc tryActivateBuffer*(e: Editor, id: BufferId, asJump = true): Result[void, string] =
  ## Go to buffer `id` in the active window and register it there, as `:b`
  ## does: with `asJump`, going to another buffer is a jump, and Ctrl-o comes
  ## back. The error says why not, as `resolveBuffer`'s.
  discard ?e.resolveBuffer(id)
  if asJump:
    e.markLeaving(id)
  e.switchToBufferByIndex(e.bufferIndexById(id))
  ok()

proc activateBuffer*(e: Editor, id: BufferId, asJump = true): bool =
  ## Whether `tryActivateBuffer` went to `id`.
  e.tryActivateBuffer(id, asJump).isOk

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
  e.markLeaving(tab.id)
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

proc listedBufferIds(e: Editor): seq[BufferId] =
  ## Every buffer of the list, by buffer number, as `:bnext` walks them.
  for buf in e.buffers:
    result.add buf.id
  result.sort(
    proc(x, y: BufferId): int =
      cmp(x.int, y.int)
  )

proc bufferAfterDelete(e: Editor, win: EditorWindow, id: BufferId): Option[TextBuffer] =
  ## The buffer `win`, left on `id`, shows once `id` goes, as Vim's `:bd`
  ## picks it from that window's jump list: the most recent one there, else
  ## the next by number, else the previous. None when `id` is the only buffer.
  let n = win.jumps.len
  if n > 0:
    # Walk back from where the list is being navigated, wrapping around
    # unless it is not (Vim's w_jumplistidx).
    let at = if win.jumps.index < 0: n else: win.jumps.index
    var i = (at - 1 + n) mod n
    while i != at:
      let candidate = win.jumps.list[i].bufferId
      if candidate != id:
        let buf = e.bufferById(candidate)
        if buf.isSome:
          return buf
      if i == 0 and at == n:
        break
      i = (i - 1 + n) mod n

  let ids = e.listedBufferIds()
  for other in ids:
    if other.int > id.int:
      return e.bufferById(other)
  for i in countdown(ids.high, 0):
    if ids[i].int < id.int:
      return e.bufferById(ids[i])
  none(TextBuffer)

proc closesOnDelete(win: EditorWindow, id: BufferId): bool =
  ## Whether `:bd` of `id` closes `win`. A viewer covering the buffer stays
  ## for what it shows, and the FileTree shows no buffer.
  win.tabBufferId == id and win.viewerEntry.isNone and not win.isSidebar

proc closeWindowsOn(e: Editor, id: BufferId, keepActive: bool) =
  ## Close the windows showing `id` but the last one, as Vim's `:bd`. The
  ## FileTree is not counted: it cannot be left alone. The active window goes
  ## first, so the focus moves where closing it sends it; closing the others
  ## keeps the focus. `keepActive` keeps the active window instead, as Vim's
  ## empty_curbuf when no buffer is left to show.
  if not keepActive:
    while e.activeWindow.closesOnDelete(id) and e.mainWindowCount > 1:
      e.finalizeModeForFocusMove()
      discard e.closeWindowOf(e.activeWindow)
  while e.mainWindowCount > 1:
    var target: EditorWindow = nil
    for win in e.windowManager.windows:
      if win != e.activeWindow and win.closesOnDelete(id):
        target = win
        break
    if target.isNil:
      break
    discard e.closeWindowOf(target)

proc parkTabOn(e: Editor, window: EditorWindow, buf: TextBuffer) =
  ## Move `window`, whose tab goes away, to `buf` and register `buf.id` in its
  ## tab list. Only tabs move: a view other than the tab is never a
  ## registered buffer (a listing, a Terminal snapshot), and a viewer derives
  ## the tab's view again when it ends.
  e.moveTabUnder(window, buf)
  if buf.id notin window.bufferIds:
    window.bufferIds.add(buf.id)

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

proc dropBuffer(e: Editor, id: BufferId) =
  ## Remove `id` as Vim's `:bd` does: close the windows showing it but the
  ## last, and show in each window left on it the buffer its own jump list
  ## picks (`bufferAfterDelete`), else a fresh `[No Name]`.
  let onlyBuffer = e.buffers.len == 1 and e.buffers[0].id == id
  e.closeWindowsOn(id, keepActive = onlyBuffer)
  # Picked once the windows are closed and before the jumps into `id` go, as
  # Vim picks from the window left.
  var staying: seq[tuple[window: EditorWindow, successor: Option[TextBuffer]]]
  for window in e.windowManager.windows:
    if window.tabBufferId == id:
      staying.add (window, e.bufferAfterDelete(window, id))
  let index = e.bufferIndexById(id)
  if index >= 0:
    discard e.removeBufferAt(index)
  else:
    e.pruneBufferIdFromAllWindows(id)
  # No successor only when no buffer is left.
  let blank =
    if e.buffers.len == 0:
      e.addEmptyBuffer()
    else:
      nil
  for (window, successor) in staying:
    e.parkTabOn(window, successor.get(blank))
  # Rebinds the motion controller and checks the cursor of the window entered.
  e.syncActiveWindow()
  e.setActiveWindowScreenCursor(e.activeWindow)

when not defined(moe.embedded):
  proc closeTerminalBuffer*(e: Editor, bufId: BufferId) =
    ## Tear down a Terminal session: free its PTY and remove its buffer as
    ## `:bd` does (`dropBuffer`). No-op when `bufId` is not a registered
    ## terminal — non-terminal buffers must go through
    ## `deleteCurrentBuffer`/`deleteBufferById` instead.
    if not e.terminalStates.hasKey(bufId):
      return
    let copy = e.terminalStates[bufId].lastSnapshot
    if copy != nil:
      e.state.tabLines.keepItIf(it.bufferId != copy.id)
    e.terminalStates[bufId].cleanup()
    e.terminalStates.del(bufId)
    e.dropBuffer(bufId)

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

proc landOnBuffer(e: Editor, id: BufferId) =
  ## Show `id` in the active window, as `:b N` does: a jump. The callers have
  ## refused a window that keeps its tab.
  e.state.statusMessage = ""
  let buf = e.bufferById(id).get
  e.markLeaving(id)
  if e.activateBufferInWindow(buf) != tabSwitchRefused:
    e.addBufferToWindowList(buf)

proc cycleBuffers(e: Editor, step: int) =
  ## Show the buffer `step` (1 or -1) numbers on from the active window's, in
  ## the active window, wrapping around (Vim's `:bnext`/`:bprevious`). With one
  ## buffer it stays, as Vim does.
  if e.refuseTabSwitch():
    return
  let ids = e.listedBufferIds()
  if ids.len == 0:
    return
  let current = e.activeWindow.tabBufferId.int
  var target = -1
  if step > 0:
    for i, id in ids:
      if id.int > current:
        target = i
        break
    if target < 0:
      target = 0
  else:
    for i in countdown(ids.high, 0):
      if ids[i].int < current:
        target = i
        break
    if target < 0:
      target = ids.high
  e.landOnBuffer(ids[target])

proc landOnEndBuffer(e: Editor, last: bool) =
  ## Show the buffer with the lowest or highest number (Vim's `:bfirst` /
  ## `:blast`). Silent when the window already shows it.
  if e.refuseTabSwitch():
    return
  let ids = e.listedBufferIds()
  if ids.len == 0:
    return
  let id =
    if last:
      ids[^1]
    else:
      ids[0]
  if e.isShowingTab(e.activeWindow, id):
    e.state.statusMessage = ""
  else:
    e.landOnBuffer(id)

proc switchToNextBuffer*(e: Editor) =
  ## Show the next buffer by number in the active window (:bnext).
  e.cycleBuffers(1)

proc switchToPrevBuffer*(e: Editor) =
  ## Show the previous buffer by number in the active window (:bprev).
  e.cycleBuffers(-1)

proc switchToFirstBuffer*(e: Editor) =
  ## Show the buffer with the lowest number in the active window (:bfirst).
  e.landOnEndBuffer(last = false)

proc switchToLastBuffer*(e: Editor) =
  ## Show the buffer with the highest number in the active window (:blast).
  e.landOnEndBuffer(last = true)

proc windowTabs(e: Editor): seq[BufferId] =
  ## The active window's tabs that still name a buffer, in order.
  let win = e.activeWindow
  for id in win.bufferIds:
    if e.bufferById(id).isSome:
      result.add id
  if win.tabBufferId notin win.bufferIds and e.bufferById(win.tabBufferId).isSome:
    result.add win.tabBufferId

proc cycleWindowTabs(e: Editor, step: int) =
  ## Land `step` (1 or -1) tabs on in the active window, wrapping around. With
  ## one tab it stays silently, as Vim's `gt` with one tab page.
  if e.refuseTabSwitch():
    return
  let tabs = e.windowTabs()
  if tabs.len < 2:
    e.state.statusMessage = ""
    return
  let curIdx = tabs.find(e.activeWindow.tabBufferId)
  let next =
    if curIdx < 0:
      (if step > 0: 0 else: tabs.high)
    else:
      floorMod(curIdx + step, tabs.len)
  e.state.statusMessage = ""
  # Another buffer in the window, as Vim's set_curbuf: a jump. Vim's `gt` moves
  # to another tab page, which moe's window tabs are not.
  e.markLeaving(tabs[next])
  discard e.activateBufferInWindow(e.bufferById(tabs[next]).get)

proc switchToNextTab*(e: Editor) =
  ## Switch to the next tab in the active window's tab list (gt).
  e.cycleWindowTabs(1)

proc switchToPrevTab*(e: Editor) =
  ## Switch to the previous tab in the active window's tab list (gT).
  e.cycleWindowTabs(-1)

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

proc redirectWindowsFromBuffer*(
    e: Editor, deletedBuffer: TextBuffer, newBuf: TextBuffer
) =
  ## Move every window parked on `deletedBuffer` to `newBuf` (`parkTabOn`).
  for window in e.windowManager.windows:
    if window.tabBufferId == deletedBuffer.id:
      e.parkTabOn(window, newBuf)

proc deleteBufferById*(e: Editor, id: BufferId): Result[(), string] =
  ## Remove `id` as Vim's `:bd` does, closing the windows showing it but the
  ## last (`dropBuffer`).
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
  e.dropBuffer(id)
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
  ## The windows showing it close but the last, which shows another buffer,
  ## as Vim's `:bd` (`dropBuffer`). If this was the only buffer, a fresh empty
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

proc isReusableEmptyTab*(e: Editor, win: EditorWindow, buf: TextBuffer): bool =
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

proc replaceEmptyTab*(
    e: Editor, oldTab, buffer: TextBuffer, listed: bool, alternate: BufferId
): BufferId =
  ## After the active window moved from `oldTab` to `buffer`, delete `oldTab`
  ## and let `buffer` take its place, as Vim reuses the buffer. The caller must
  ## have checked `isReusableEmptyTab` before the move. `listed` tells whether
  ## `buffer` was in the window's list and `alternate` is the window's
  ## alternate, both from before the move. Returns the deleted id, else
  ## `BufferId(0)`.
  let win = e.activeWindow
  if buffer == oldTab or win.tabBufferId != buffer.id or
      not e.isReusableEmptyTab(win, oldTab):
    return BufferId(0)
  let slot = win.bufferIds.find(oldTab.id)
  if not listed and slot >= 0:
    discard e.moveBuffer(buffer.id, slot)
  # Where Vim reuses the buffer number, moe keeps the new buffer's own id and
  # moves what pointed at the empty buffer to it, before deleting it drops
  # the jumps into it. The delete cannot fail: `isReusableEmptyTab` found it.
  for window in e.windowManager.windows:
    window.jumps.retargetJumps(oldTab.id, buffer.id)
  discard e.deleteBufferById(oldTab.id)
  e.moveAlternates(oldTab.id, buffer)
  # The empty buffer was never a file to go back to.
  win.alternateBufferId =
    if alternate != buffer.id and e.bufferById(alternate).isSome:
      alternate
    else:
      BufferId(0)
  oldTab.id

proc resolveFile*(e: Editor, path: string): Result[Landing, string] =
  ## The move of the active window to the file `path`, as `:e`: the buffer
  ## already holding it, or one loaded or created now. Refused before anything
  ## loads by a window that keeps its tab.
  let win = e.activeWindow
  ?win.checkTabSwitch()
  let
    oldTab = e.tabBuffer(win)
    reuse = e.isReusableEmptyTab(win, oldTab)
    alternate = win.alternateBufferId
  let buffer = ?e.loadOrCreateBuffer(path)
  ok(
    Landing(
      buffer: buffer,
      emptyTab: (if reuse: oldTab else: nil),
      listed: buffer.id in win.bufferIds,
      alternate: alternate,
    )
  )

proc placeCursor*(e: Editor, at: TargetPosition) =
  ## Put the active window's cursor at `at`, clamped to its buffer.
  let buffer = e.activeBuffer()
  let line = clamp(at.line, 0, max(0, buffer.len - 1))
  let text =
    if buffer.len > 0:
      buffer.getLine(line)
    else:
      ""
  let column =
    case at.unit
    of cuChar:
      at.column
    of cuUtf16:
      utf16ToCharIndex(text, at.column)
  # Insert mode allows the cursor at charLen (append position)
  let last =
    if e.state.mode == EditorMode.Insert:
      text.charLen
    else:
      max(0, text.charLen - 1)
  e.activeWindow.cursor = BufferPosition(line: line, column: clamp(column, 0, last))

proc placesJumpCursor*(win: EditorWindow): bool =
  ## Whether a jump that lands in `win` puts its cursor: not on a running job,
  ## whose cursor is the job's, as Vim's terminal_loop puts it back there.
  win.mode != EditorMode.Terminal

proc land*(e: Editor, landing: Landing, at = none(TargetPosition)) =
  ## Make the move `landing` found: the active window shows its buffer, which
  ## joins the window's tab list, with the cursor `at` a position unless
  ## `placesJumpCursor` says otherwise. An empty `[No Name]` tab left behind
  ## goes away and the file takes its place, as Vim reuses it. Not a jump by
  ## itself.
  e.switchToBufferByIndex(e.bufferIndexById(landing.buffer.id))
  if landing.emptyTab != nil:
    discard e.replaceEmptyTab(
      landing.emptyTab, landing.buffer, landing.listed, landing.alternate
    )
  if at.isSome and e.activeWindow.placesJumpCursor:
    e.placeCursor(at.get)

proc openFileInActiveWindow*(e: Editor, path: string): Result[TextBuffer, string] =
  ## Open `path` in the active window, as `:e` does but not as a jump, and
  ## return the buffer now shown there.
  let landing = ?e.resolveFile(path)
  e.land(landing)
  ok(landing.buffer)

proc enew*(e: Editor): Result[(), string] =
  ## `:enew`: create a new empty buffer, add it to the buffer list and go to
  ## it, a jump as Vim's.
  ?e.activeWindow.checkTabSwitch()
  let newBuffer = e.addEmptyBuffer()
  e.markLeaving(newBuffer.id)
  # Register in active window's per-window tab list
  if newBuffer.id notin e.activeWindow.bufferIds:
    e.activeWindow.bufferIds.add(newBuffer.id)
  logDebug("editor", "enew: buffer added, buffers.len: " & $e.buffers.len)

  # Shared tab transition.
  discard e.moveWindowToTab(e.activeWindow, newBuffer)

  e.syncActiveWindow()

  ok(())

proc editFile*(e: Editor, path: string): Result[(), string] =
  ## Load a file and switch to it (like :e in Vim)
  ## If the buffer already exists in the buffer list, switch to it
  ## If the file doesn't exist, create an empty buffer with the path set (new file)
  ## It is a jump.

  logDebug("editor", "editFile called with path: " & path)
  logDebug("editor", "Current buffers.len: " & $e.buffers.len)

  let landing = ?e.resolveFile(path)
  # Even onto the file shown, as Vim's do_exedit, unlike `:b`.
  e.addToJumpList(e.state.jumpHere)
  e.land(landing)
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
          e.vsplitFile(filePath, right = true)
        of stHorizontal:
          e.hsplitFile(filePath, below = true)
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
