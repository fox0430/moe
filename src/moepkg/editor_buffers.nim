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

## Buffer-list management for the editor: the global buffer list, buffer
## switching (:b/:bnext/:bprev/...), deletion, terminal teardown, and file
## opening into buffers (:e and friends).

import std/[strutils, strformat, options, os, monotimes, sequtils]

when not defined(moe.embedded):
  import std/tables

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
  git_conflict,
  buffer_load_config,
  highlight,
  logger,
  piped_stdin,
  path_key,
  buffer,
  lsp_integration,
  unicode_utils

from signal_watcher import takenSignal

when not defined(moe.embedded):
  import terminal_mode

export buffer_listings
export editor_window_tab.isTerminalBuffer

type
  ColumnUnit* = enum
    cuChar ## Characters, as the cursor counts them.
    cuUtf16 ## UTF-16 code units, as LSP positions count them.
    cuByte ## Bytes, as a search tool counts them.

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
  emptyTab: TextBuffer # The empty [No Name] the file replaces, or nil
  alternate: BufferId # The window's alternate before the move

type OpenBufferInfo* = object ## Frontend-neutral information about a listed buffer.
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

proc toOpenBufferInfo(buffer: TextBuffer, active: bool): OpenBufferInfo =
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
    active: active,
  )

proc listedBufferInfos*(e: Editor): seq[OpenBufferInfo] =
  ## Snapshots of every buffer of the list, by buffer number, as the tab line
  ## shows them. The active one is the active window's tab while it shows it,
  ## its Terminal-Normal copy included: none while a viewer covers it.
  let win = e.activeWindow
  for buffer in e.listedBuffers:
    result.add buffer.toOpenBufferInfo(e.isShowingTab(win, buffer.id))

proc activeWindowBuffers*(
    e: Editor
): seq[OpenBufferInfo] {.deprecated: "use listedBufferInfos".} =
  ## Every buffer of the list by number, as old hosts expect: the active
  ## buffer is marked, and appended when unlisted (a viewer or the FileTree).
  let active = e.activeBuffer
  var seen = false
  for buffer in e.listedBuffers:
    seen = seen or buffer == active
    result.add buffer.toOpenBufferInfo(buffer == active)
  if not seen:
    result.add active.toOpenBufferInfo(true)

proc moveBuffer*(
    e: Editor, id: BufferId, destination: Natural
): bool {.deprecated: "buffers are listed by number and cannot be moved".} =
  ## Always false: the list is in buffer-number order, as `:bnext` walks it.
  false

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
  if index < 0 or index >= e.buffers.len:
    return
  discard e.activateBufferInWindow(e.buffers[index])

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
  ## Go to buffer `id` in the active window, as `:b` does: with `asJump`,
  ## going to another buffer is a jump, and Ctrl-o comes back. The error says
  ## why not, as `resolveBuffer`'s.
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

proc listedBufferIds(e: Editor): seq[BufferId] =
  ## The ids of `listedBuffers`, as `:bnext` walks them.
  for buf in e.listedBuffers:
    result.add buf.id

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
  ## Close the windows showing `id` as Vim's `:bd`. The active window goes
  ## first, unless it is the last of the last tab page (do_buffer), so the
  ## focus moves where closing it sends it. Of the others, closing which keeps
  ## the focus, all but the last go in the current tab page and every one in
  ## the others (close_windows); a tab page left without one closes with it.
  ## The FileTree is not counted: it cannot be left alone. `keepActive` keeps
  ## the active window instead, as Vim's empty_curbuf when no buffer is left
  ## to show.
  if not keepActive:
    while e.activeWindow.closesOnDelete(id) and e.othersStand(e.activeWindow):
      e.finalizeModeForFocusMove()
      discard e.closeWindowOf(e.activeWindow)
  while true:
    var target: EditorWindow = nil
    for win in e.allWindows:
      if win == e.activeWindow or not win.closesOnDelete(id):
        continue
      let page = e.tabPageOf(win)
      if (page == e.windowManager and page.standsWithout(win)) or
          (page != e.windowManager and e.othersStand(win)):
        target = win
        break
    if target.isNil:
      break
    discard e.closeWindowOf(target)

proc removeBufferAt*(e: Editor, idx: int): TextBuffer =
  ## Drop the buffer at `idx` from `e.buffers` and evict its git diff/branch
  ## cache entries. Returns the deleted `TextBuffer` ref so callers can still
  ## use it to identify which windows were displaying it.
  ##
  ## Caller is responsible for repointing those windows at a survivor buffer
  ## (see `redirectWindowsFromBuffer`); this proc does not touch
  ## `window.buffer`.
  result = e.buffers[idx]
  # Evict before removal so any in-flight async `git diff` is terminated and
  # the buffer's pointer can't alias a future buffer via leftover Table entries.
  e.state.git.evictGitCacheForBuffer(result)
  e.deleteBufferAt(idx)

proc dropBuffer(e: Editor, id: BufferId) =
  ## Remove `id` as Vim's `:bd` does: close the windows showing it
  ## (`closeWindowsOn`), and show in each window left on it the buffer its own
  ## jump list picks (`bufferAfterDelete`), else a fresh `[No Name]`.
  let onlyBuffer = e.buffers.len == 1 and e.buffers[0].id == id
  e.closeWindowsOn(id, keepActive = onlyBuffer)
  # Picked once the windows are closed and before the jumps into `id` go, as
  # Vim picks from the window left.
  var staying: seq[tuple[window: EditorWindow, successor: Option[TextBuffer]]]
  for window in e.allWindows:
    if window.tabBufferId == id:
      staying.add (window, e.bufferAfterDelete(window, id))
  let index = e.bufferIndexById(id)
  if index >= 0:
    discard e.removeBufferAt(index)
  # No successor only when no buffer is left.
  let blank =
    if e.buffers.len == 0:
      e.addEmptyBuffer()
    else:
      nil
  for (window, successor) in staying:
    # Only tabs move: a view other than the tab is never a registered
    # buffer (a listing, a Terminal snapshot), and a viewer derives the tab's
    # view again when it ends.
    e.moveTabUnder(window, successor.get(blank))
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
  discard e.activateBufferInWindow(buf)

proc cycleThrough(e: Editor, ids: seq[BufferId], start: BufferId, step: int) =
  ## Show the one of `ids`, in ascending order, `step` (1 or -1) on from
  ## `start`, which need not be among them, wrapping around.
  if ids.len == 0:
    return
  let current = start.int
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

proc cycleBuffers(e: Editor, step: int) =
  ## Show the buffer `step` (1 or -1) numbers on from the active window's, in
  ## the active window, wrapping around (Vim's `:bnext`/`:bprevious`). With one
  ## buffer it stays, as Vim does.
  if e.refuseTabSwitch():
    return
  e.cycleThrough(e.listedBufferIds(), e.activeWindow.tabBufferId, step)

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
  ## Move every window parked on `deletedBuffer` to `newBuf`.
  for window in e.allWindows:
    if window.tabBufferId == deletedBuffer.id:
      e.moveTabUnder(window, newBuf)

proc deleteBufferById*(e: Editor, id: BufferId): Result[(), string] =
  ## Remove `id` as Vim's `:bd` does, closing the windows showing it
  ## (`dropBuffer`).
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

proc hasTerminal*(e: Editor): bool =
  for buf in e.buffers:
    if e.isTerminalBuffer(buf.id):
      return true

when not defined(moe.embedded):
  proc leaveViewerForTerminal(e: Editor): Result[Option[BufferId], string] =
    ## End the viewer over the active window, as picking a terminal does, so one
    ## in a split of its own gives the window back. The buffer it was over is
    ## focused where a window shows it, but for a file a terminal focused by the
    ## close stays. Returns the terminal to go on from: the one the active window
    ## now shows, else the one the viewer was over, which no window may show any
    ## more. Without a viewer it only returns the window's own.
    let covered = e.activeWindow.tabBufferId
    while e.activeWindow.viewerEntry.isSome:
      e.leaveLiveViewerForJump()
      # Closing the split may focus the sidebar.
      discard ?e.leaveSidebar()
      # Or a window the viewer was not opened from, even one in another viewer,
      # which ends too only when no window is out of a viewer.
      let shown = e.activeWindow.tabBufferId
      if e.isShowingTab(e.activeWindow, shown) and (
        shown == covered or
        (e.isTerminalBuffer(shown) and not e.isTerminalBuffer(covered))
      ):
        break
      for i, win in e.windowManager.windows:
        if e.isShowingTab(win, covered):
          e.focusWindow(i)
          break
      if e.activeWindow.viewerEntry.isSome:
        for i, win in e.windowManager.windows:
          if not win.isSidebar and e.isShowingTab(win, win.tabBufferId):
            e.focusWindow(i)
            break
    for id in [e.activeWindow.tabBufferId, covered]:
      if e.isTerminalBuffer(id):
        return ok(some(id))
    ok(none(BufferId))

  proc lastShown(e: Editor, terminal: bool): Option[BufferId] =
    ## The buffer a window started showing last, among the Terminal sessions or
    ## among the others. Command output, which may open on its own, only when
    ## nothing else is left.
    var last = -1
    for buf in e.buffers:
      if buf.id == e.state.commandOutputBufferId:
        if result.isNone and not terminal:
          result = some(buf.id)
        continue
      let used = e.bufferUse.shown.getOrDefault(buf.id)
      if e.isTerminalBuffer(buf.id) == terminal and used > last:
        last = used
        result = some(buf.id)

  proc lastShownIn(e: Editor, win: EditorWindow, terminal: bool): Option[BufferId] =
    ## What `win` left last among the Terminal sessions or among the others, else
    ## what any window showed last. Not the alternate: `:split file` makes it a
    ## file `win` never showed.
    result = e.lastLeftIn(win, terminal)
    if result.isNone:
      result = e.lastShown(terminal)

proc cycleTerminals*(e: Editor, step: int): Result[void, string] =
  ## `cycleBuffers` through the Terminal sessions only.
  ?e.activeWindow.checkTabSwitch()
  when defined(moe.embedded):
    err(TerminalUnavailable)
  else:
    let ids = e.listedBufferIds().filterIt(e.isTerminalBuffer(it))
    if ids.len == 0:
      return err("No terminals")
    let start = ?e.leaveViewerForTerminal()
    e.cycleThrough(ids, start.get(e.activeWindow.tabBufferId), step)
    ok()

proc enew*(e: Editor): Result[(), string]

proc toggleTerminal*(e: Editor): Result[void, string] =
  ## Show the terminal the active window left last, else the one shown last
  ## anywhere, or from a terminal what the window showed before: a new empty
  ## buffer when only terminals are left, as after one took the place of the
  ## `[No Name]` moe starts with. From a viewer, go to the terminal it was over,
  ## but stay on one the window it gives back shows. Unlike `:b`, going back
  ## restores the column and the view too.
  ?e.activeWindow.checkTabSwitch()
  when defined(moe.embedded):
    err(TerminalUnavailable)
  else:
    if e.activeWindow.viewerEntry.isSome:
      if not e.hasTerminal:
        return err("No terminals")
      let terminal = ?e.leaveViewerForTerminal()
      if terminal.isSome:
        e.landOnBuffer(terminal.get)
        return ok()

    let
      leaving = e.isTerminalBuffer(e.activeWindow.tabBufferId)
      target = e.lastShownIn(e.activeWindow, terminal = not leaving)
    if target.isNone:
      if not leaving:
        return err("No terminals")
      e.state.statusMessage = ""
      discard ?e.enew()
      return ok()
    e.landOnBuffer(target.get)
    if leaving:
      e.restoreLeftView(e.activeWindow)
      e.setActiveWindowScreenCursor(e.activeWindow)
    ok()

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

proc deleteCurrentBuffer*(e: Editor, force: bool = false): Result[(), string] =
  ## `:bd`: end the active window's viewer or FileTree if it shows one, else
  ## delete the buffer it is parked on. `ok` therefore does not always mean a
  ## buffer went; a host closing a tab by id uses `closeBuffer`.
  ## The windows showing it close as Vim's `:bd` (`dropBuffer`), which can close
  ## the current tab page; the last window of the last tab page stays and shows
  ## another buffer. If this was the only buffer, a fresh empty `[No Name]`
  ## buffer takes its place.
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
  ## buffer list but no window shows it, so nothing on screen moves.
  ##
  ## Gives a file an undoable editing history before it is rewritten on the
  ## user's behalf.
  e.loadOrCreateBuffer(path, roInternal)

proc moveLeftTabs*(editor: Editor, stale: BufferId, buf: TextBuffer) =
  ## Let a window that left `stale`, a buffer `buf` replaced, go to `buf` with
  ## `:b #` and `:tgterm`.
  for window in editor.allWindows:
    # A terminal is not the file that was there.
    if stale in window.leftTabs and not editor.isTerminalBuffer(buf.id):
      window.leftTabs =
        window.leftTabs.mapIt(if it == stale: buf.id else: it).deduplicate()
    if window.alternateBufferId == stale and window.tabBufferId != buf.id:
      window.alternateBufferId = buf.id

proc isReusableEmptyTab*(e: Editor, win: EditorWindow, buf: TextBuffer): bool =
  ## Vim's `curbuf_reusable`: an unnamed, unchanged, empty buffer that no other
  ## window holds. Listings and command output are not files to replace, as
  ## Vim keeps a 'buftype' buffer.
  if buf.fullPath.isSome or buf.isModified or buf.len != 1 or buf[0].len != 0:
    return false
  if e.bufferById(buf.id).isNone or buf.isUtilityBuffer or
      buf.id == e.state.commandOutputBufferId or e.isTerminalBuffer(buf.id):
    return false
  # Asked before and after `win` leaves it, so `win` itself is not counted.
  for other in e.allWindows:
    if other != win and e.holds(other, buf):
      return false
  true

proc replaceEmptyTab*(
    e: Editor, oldTab, buffer: TextBuffer, alternate: BufferId
): BufferId =
  ## After the active window moved from `oldTab` to `buffer`, delete `oldTab`,
  ## as Vim reuses the buffer. `buffer` keeps its own number, so it is listed
  ## by that rather than where `oldTab` was. The caller must have checked
  ## `isReusableEmptyTab` before the move. `alternate` is the window's
  ## alternate from before the move. Returns the deleted id, else
  ## `BufferId(0)`.
  let win = e.activeWindow
  if buffer == oldTab or win.tabBufferId != buffer.id or
      not e.isReusableEmptyTab(win, oldTab):
    return BufferId(0)
  # Where Vim reuses the buffer number, moe keeps the new buffer's own id and
  # moves what pointed at the empty buffer to it, before deleting it drops
  # the jumps into it. The delete cannot fail: `isReusableEmptyTab` found it.
  for window in e.allWindows:
    window.jumps.retargetJumps(oldTab.id, buffer.id)
  discard e.deleteBufferById(oldTab.id)
  e.moveLeftTabs(oldTab.id, buffer)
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
      buffer: buffer, emptyTab: (if reuse: oldTab else: nil), alternate: alternate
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
    of cuByte:
      byteToCharPos(text, min(at.column, text.len))
  let last = maxCursorColumn(text.charLen, e.state.mode)
  e.activeWindow.cursor = BufferPosition(line: line, column: clamp(column, 0, last))

proc placesJumpCursor*(win: EditorWindow): bool =
  ## Whether a jump that lands in `win` puts its cursor: not on a running job,
  ## whose cursor is the job's, as Vim's terminal_loop puts it back there.
  win.mode != EditorMode.Terminal

proc land*(e: Editor, landing: Landing, at = none(TargetPosition)) =
  ## Make the move `landing` found: the active window shows its buffer, with
  ## the cursor `at` a position unless `placesJumpCursor` says otherwise. An
  ## empty `[No Name]` tab left behind goes away, as Vim reuses it. Not a jump
  ## by itself.
  e.switchToBufferByIndex(e.bufferIndexById(landing.buffer.id))
  if landing.emptyTab != nil:
    discard e.replaceEmptyTab(landing.emptyTab, landing.buffer, landing.alternate)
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

proc noteConflictScan*(e: Editor) =
  ## The active buffer was just scanned for conflict markers.
  e.state.timing.lastConflictScan = getMonoTime()

proc openPipedText*(
    e: Editor, piped: sink PipedText, show, readonly: bool
): TextBuffer {.discardable.} =
  ## Put the text piped into moe in a buffer without a name: the empty one moe
  ## starts with when `show`, else one only listed. As in Vim, it is unsaved
  ## work unless `readonly`.
  let buffer =
    if show:
      e.activeBuffer
    else:
      e.addEmptyBuffer()
  buffer.loadWithConfig(e.config):
    buffer.loadUnnamedText(move piped.text)
  if piped.error.len > 0:
    buffer.noteReadError(piped.error)
  buffer.refreshConflicts()
  if buffer == e.activeBuffer:
    e.noteConflictScan()
  if readonly:
    buffer.markSaved()
    buffer.readOnly = true
  if buffer == e.activeBuffer:
    e.enforceModePolicy()
  buffer

proc listStartupFiles*(
    e: Editor, filePaths: openArray[string], readonly: bool
): seq[string] =
  ## Register the command-line files as buffers without showing one, for when
  ## the piped text is shown instead. Returns a message for each one left out.
  ## Stops at a deadly signal, for the caller to answer.
  for filePath in filePaths:
    if takenSignal() != 0:
      break
    if dirExists(filePath):
      result.add fmt"Not opened: {filePath} is a directory"
      continue
    let buffer = e.loadOrCreateBuffer(filePath)
    if buffer.isErr:
      result.add fmt"Failed to open {filePath}: {buffer.error}"
    elif readonly:
      buffer.get.readOnly = true

proc openAdditionalStartupFiles*(
    e: Editor, filePaths: openArray[string], readonly: bool
) =
  ## Open the extra command-line files (everything after the first, which
  ## loadFile already loaded into the active buffer). With auto-split each file
  ## opens in its own split window, in argument order below (right of) the one
  ## before, as Vim's `-o`/`-O`; the files left without room for a window, and
  ## every file without auto-split, are registered as separate buffers (like
  ## :badd) so :bnext/:bprev can reach them.
  ## Missing files are skipped. Sharing one loop keeps the split and no-split
  ## startup paths in sync. The focus stays on the first file, as after Vim's
  ## edit_buffers. Stops at a deadly signal, for the caller to answer.
  let
    first = e.activeWindow
    splitType = e.config.startUpFileOpen.splitType
  var
    opened: seq[EditorWindow]
    splitting = e.config.startUpFileOpen.autoSplit
  for i in 1 ..< filePaths.len:
    if takenSignal() != 0:
      break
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
    elif readonly:
      bufResult.get.readOnly = true
  # As Vim's edit_buffers, every window comes from the first file, not from the
  # window before it as `:split file` would.
  for win in opened:
    if win.tabBufferId == first.tabBufferId:
      win.alternateBufferId = BufferId(0)
      win.leftTabs = @[]
    else:
      win.alternateBufferId = first.tabBufferId
      win.leftTabs = @[first.tabBufferId]
  # Each split shrank the windows before it, so centre them at their final size.
  if e.windowManager.windows.len > 1:
    for win in e.windowManager.windows:
      e.centerCursorLine(win)
  e.focusWindow(e.windowManager.windows.find(first))
