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

## Buffer / window switching and layout side effects, split out of
## result_processor.nim.

import std/options

when not defined(moe.embedded):
  import std/sequtils

import pkg/results

import ../[editor, types, viewer_mode, window_manager, fold_open]

import editor_ops, handler_result

when not defined(moe.embedded):
  proc closeSessionOutOfView(e: Editor, id: BufferId, force: bool) =
    ## A Terminal session outlives its windows as a buffer does. As in Vim, one
    ## that has ended goes with the last of them, and `:q!` ends a running one.
    if not e.isTerminalBuffer(id) or (e.isJobRunning(id) and not force):
      return
    let buffer = e.bufferById(id)
    if buffer.isSome and e.holderCount(buffer.get) > 0:
      return
    e.closeTerminalBuffer(id)

proc discardChangesOutOfView(e: Editor, held: seq[TextBuffer]): string =
  ## As Vim's `:q!`, which unloads the buffer of the window it gives up:
  ## changes no other window holds are lost. A file is read back from disk and
  ## its undo history goes, as `:e!`; a buffer with no file goes, as `:bd!`.
  ## Returns why a change could not be dropped, or "".
  for buf in held:
    if not buf.isModified or buf.isUtilityBuffer or e.isTerminalBuffer(buf.id) or
        e.bufferIndexById(buf.id) < 0 or e.holderCount(buf) > 0:
      continue
    if buf.fullPath.isNone:
      discard e.deleteBufferById(buf.id)
      continue
    let reloaded = e.reloadBuffer(buf, roUser)
    if reloaded.isErr:
      # The changes stay rather than go with nothing read in their place.
      if result.len > 0:
        result.add "; "
      result.add "Cannot discard changes to " & buf.bufferName.get($buf.fullPath.get) &
        ": " & reloaded.error

proc abandonToHiddenChange*(e: Editor, hidden: BufferId): string =
  ## As Vim's `:q!` in the last window while `hidden`, a buffer no window
  ## shows, has changes: the session stays, and the window goes to `hidden`
  ## and drops the changes it held, as a closed one does. Returns why a change
  ## could not be dropped, or "".
  let held = e.heldBuffers(e.activeWindow)
  # As on `:b`, the move ends the Insert session and the viewer of the window
  # (`moveWindowToTab`), so neither is left on what is read back.
  if e.tryActivateBuffer(hidden).isErr:
    # The FileTree sidebar keeps its tab, and what it holds with it.
    return ""
  e.discardChangesOutOfView(held)

proc applyClose*(e: Editor, force: bool, discardChanges = false): bool =
  ## Close the active window that `closeVerdict` lets close with the session
  ## going on. `force` is the `!` that ends the job the window shows;
  ## `discardChanges`, that of `:q!`, also drops the changes no other window
  ## holds. Returns true to continue.
  let activeWin = e.activeWindow
  when not defined(moe.embedded):
    # `:q!` ends the job its window shows, not one a viewer covers.
    let endsTabJob = force and e.isShowingTab(activeWin, activeWin.tabBufferId)
  # As a focus move, the mode ends with the window: Insert typed from with
  # Normal mode off leaves no popup or session behind.
  e.finalizeModeForFocusMove()
  e.closeLiveViewer()
  if e.activeWindow != activeWin:
    # A split viewer closed its own window as part of teardown.
    return true
  if e.state.mode in {EditorMode.Insert, EditorMode.Replace}:
    # An in-place viewer's teardown resumed the Insert it covered.
    e.finalizeModeForFocusMove()
  when not defined(moe.embedded):
    let tab = activeWin.tabBufferId
  let held = e.heldBuffers(activeWin)
  if e.closeWindow():
    return false
  when not defined(moe.embedded):
    e.closeSessionOutOfView(tab, endsTabJob)
  if discardChanges:
    let failed = e.discardChangesOutOfView(held)
    if failed.len > 0:
      e.state.statusMessage = failed
      e.state.beep()
  true

proc processWindowResult*(e: Editor, r: HandlerResult, activeBuffer: TextBuffer): bool =
  ## Handle buffer / window switching and layout kinds. Returns true to continue.
  case r.kind
  of hrJumpToBuffer:
    # Handle jump to buffer with position (Ctrl-o/Ctrl-i across files)
    let landing = e.resolveBuffer(r.jumpBufferId)
    if landing.isErr:
      # The walk stays where it stepped, as Vim's movemark when getfile fails.
      e.state.statusMessage = landing.error
      return true
    # Ctrl-o walks the list, so this is no new jump.
    e.land(landing.get, some(TargetPosition(line: r.jumpLine, column: r.jumpColumn)))
    if e.activeWindow.placesJumpCursor:
      e.state.openCursorFolds()
      e.updateViewportForCursor(e.cursor)
    return true
  of hrBufferNext, hrBufferPrev, hrBufferFirst, hrBufferLast:
    # As a Vim error, the refusal ends the mapping that ran it.
    let refused = e.activeWindow.checkTabSwitch().isErr
    case r.kind
    of hrBufferNext:
      e.switchToNextBuffer()
    of hrBufferPrev:
      e.switchToPrevBuffer()
    of hrBufferFirst:
      e.switchToFirstBuffer()
    else:
      e.switchToLastBuffer()
    if refused:
      e.state.beep()
    return true
  of hrBuffer:
    if not e.switchToBuffer(r.bufferArg):
      # As a Vim error, the refusal ends the mapping that ran it.
      e.state.beep()
    return true
  of hrNextWindow:
    e.switchToNextWindow()
    return true
  of hrPrevWindow:
    e.switchToPrevWindow()
    return true
  of hrMoveWindowLeft:
    e.moveToWindowDirection(wdLeft)
    return true
  of hrMoveWindowDown:
    e.moveToWindowDirection(wdDown)
    return true
  of hrMoveWindowUp:
    e.moveToWindowDirection(wdUp)
    return true
  of hrMoveWindowRight:
    e.moveToWindowDirection(wdRight)
    return true
  of hrMaximizeWindowHeight:
    e.maximizeWindowHeight()
    return true
  of hrIncreaseWindowHeight:
    e.increaseWindowHeight()
    return true
  of hrDecreaseWindowHeight:
    e.decreaseWindowHeight()
    return true
  of hrIncreaseWindowWidth:
    e.increaseWindowWidth()
    return true
  of hrDecreaseWindowWidth:
    e.decreaseWindowWidth()
    return true
  of hrEqualizeWindows:
    e.equalizeWindowSizes()
    return true
  of hrSwapWindow:
    e.swapWindow()
    return true
  of hrOnlyWindow:
    when not defined(moe.embedded):
      let closedTabs =
        e.windowManager.windows.filterIt(it != e.activeWindow).mapIt(it.tabBufferId)
    for win in e.windowManager.windows:
      if win != e.activeWindow:
        e.releaseTabLines(win)
    e.windowManager.onlyWindow()
    e.syncActiveWindow()
    if e.windowManager.windows.len > 0:
      e.setActiveWindowScreenCursor(e.activeWindow)
    when not defined(moe.embedded):
      for tab in closedTabs:
        e.closeSessionOutOfView(tab, force = false)
    return true
  of hrBufferDelete:
    let deleteResult =
      if r.deleteBufferArg.len == 0:
        e.deleteCurrentBuffer(r.forceBufferDelete)
      else:
        e.deleteBufferByArg(r.deleteBufferArg, r.forceBufferDelete)
    if deleteResult.isErr:
      e.state.statusMessage = deleteResult.error
      # As a Vim error, the refusal ends the mapping that ran it.
      e.state.beep()
    return true
  of hrTerminalQuit:
    when defined(moe.embedded):
      e.state.statusMessage = "Terminal mode is unavailable in embedded builds"
    else:
      # Close the session as :bd does: its windows close but the last, which
      # shows another buffer and leaves Terminal mode.
      e.closeTerminalBuffer(e.activeWindow.tabBufferId)
    return true
  of hrFileTreeQuit:
    e.closeFileTree()
    return true
  else:
    return true # Not a window kind; caller misrouted (defensive)
