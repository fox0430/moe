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

import std/[options, strutils]

when not defined(moe.embedded):
  import std/sequtils

import pkg/results

import ../[editor, types, viewer_mode, window_manager, fold_open]

import editor_ops, handler_result

when not defined(moe.embedded):
  proc closeSessionOutOfView(e: Editor, id: BufferId, force: bool): bool =
    ## A Terminal session outlives its windows as a buffer does. As in Vim, one
    ## that has ended goes with the last of them, and `:q!` ends a running one.
    ## Returns whether a running job was ended.
    if not e.isTerminalBuffer(id) or (e.isJobRunning(id) and not force):
      return false
    let buffer = e.bufferById(id)
    if buffer.isSome and e.holderCount(buffer.get) > 0:
      return false
    result = e.isJobRunning(id)
    e.closeTerminalBuffer(id)

  proc closeSessionsOutOfView(e: Editor, tabs: seq[BufferId]) =
    ## `closeSessionOutOfView` for the `tabs` of windows closed together.
    for tab in tabs:
      discard e.closeSessionOutOfView(tab, force = false)

type GaveUp = object ## What `giveUp` let go of.
  lost: seq[string] ## Each change dropped and job ended, as the status says it.
  failed: string ## Why a change could not be dropped, or "".

proc discardChangesOutOfView(e: Editor, held: seq[TextBuffer], gave: var GaveUp) =
  ## As Vim's `:q!`, which unloads the buffer of the window it gives up:
  ## changes no other window holds are lost. A file is read back from disk and
  ## its undo history goes, as `:e!`; a buffer with no file goes, as `:bd!`.
  for buf in held:
    if not buf.isModified or buf.isUtilityBuffer or e.isTerminalBuffer(buf.id) or
        e.bufferIndexById(buf.id) < 0 or e.holderCount(buf) > 0:
      continue
    let name = buf.bufferName.get(
      if buf.fullPath.isSome:
        $buf.fullPath.get
      else:
        "[No Name]"
    )
    if buf.fullPath.isNone:
      discard e.deleteBufferById(buf.id)
      gave.lost.add "Discarded changes to \"" & name & "\""
      continue
    let reloaded = e.reloadBuffer(buf, roUser)
    if reloaded.isErr:
      # The changes stay rather than go with nothing read in their place.
      if gave.failed.len > 0:
        gave.failed.add "; "
      gave.failed.add "Cannot discard changes to " & name & ": " & reloaded.error
    else:
      gave.lost.add "Discarded changes to \"" & name & "\""

proc giveUp(
    e: Editor, held: seq[TextBuffer], tab: BufferId, endsTabJob, discardChanges: bool
): GaveUp =
  ## As Vim's unload of the buffer a window gave up, once no window holds it:
  ## a session that has ended goes, `endsTabJob` ends the job of `tab`, and
  ## `discardChanges`, that of `:q!`, drops the changes of `held`.
  when not defined(moe.embedded):
    let buffer = e.bufferById(tab)
    let name =
      if buffer.isSome:
        buffer.get.displayName.get("")
      else:
        ""
    if e.closeSessionOutOfView(tab, endsTabJob):
      result.lost.add "Ended the job in \"" & name & "\""
  if discardChanges:
    e.discardChangesOutOfView(held, result)

proc refuseQuit*(e: Editor, verdict: CloseVerdict, discardChanges: bool) =
  ## Refuse the close as `verdict` says. When the refusal takes the window to
  ## what refused, the window gives up what it held as Vim unloads its buffer:
  ## a session that has ended goes, and on `:q!` (`discardChanges`) the job it
  ## showed ends and its changes go, which the status line then says.
  let win = e.activeWindow
  let held = e.heldBuffers(win)
  let tab = win.tabBufferId
  var endsTabJob = false
  when not defined(moe.embedded):
    endsTabJob = discardChanges and e.isShowingTab(win, tab)
  # As on `:b`, the move ends the Insert session and the viewer of the window
  # (`moveWindowToTab`), so neither is left on what is read back.
  e.refuseClose(verdict)
  let gave = e.giveUp(held, tab, endsTabJob, discardChanges)
  if gave.lost.len > 0:
    e.appendStatus(gave.lost.join("; "))
  if gave.failed.len > 0:
    e.appendStatus(gave.failed)

proc applyClose*(e: Editor, force: bool, discardChanges = false): bool =
  ## Close the active window that `closeVerdict` lets close with the session
  ## going on. `force` is the `!` that ends the job the window shows;
  ## `discardChanges`, that of `:q!`, also drops the changes no other window
  ## holds. Returns true to continue.
  let activeWin = e.activeWindow
  when not defined(moe.embedded):
    # `:q!` ends the job its window shows, not one a viewer covers.
    let endsTabJob = force and e.isShowingTab(activeWin, activeWin.tabBufferId)
  # As a focus move, the session ends with the window: Insert typed from with
  # Normal mode off leaves no popup or session behind. Typing goes on in the
  # window the focus goes to.
  e.finalizeModeForFocusMove()
  e.closeLiveViewer()
  if e.activeWindow != activeWin:
    # A split viewer closed its own window as part of teardown.
    return true
  if e.state.mode in {EditorMode.Insert, EditorMode.Replace}:
    # An in-place viewer's teardown may have put forced Insert back on.
    e.finalizeModeForFocusMove()
  let tab = activeWin.tabBufferId
  let held = e.heldBuffers(activeWin)
  if e.closeWindow():
    return false
  var endsJob = false
  when not defined(moe.embedded):
    endsJob = endsTabJob
  let failed = e.giveUp(held, tab, endsJob, discardChanges).failed
  if failed.len > 0:
    e.state.failCommand(failed)
  true

proc closeTabPage*(e: Editor, page: EditorWindowManager) =
  ## Close `page`, not the only one, and its windows: changed buffers and
  ## running jobs stay, hidden.
  if page == e.windowManager:
    e.finalizeModeForFocusMove()
  when not defined(moe.embedded):
    let tabs = page.windows.mapIt(it.tabBufferId)
  e.removeTabPage(page)
  when not defined(moe.embedded):
    e.closeSessionsOutOfView(tabs)

proc processWindowResult*(e: Editor, r: HandlerResult, activeBuffer: TextBuffer): bool =
  ## Handle buffer / window switching and layout kinds. Returns true to continue.
  case r.kind
  of hrJumpToBuffer:
    # Handle jump to buffer with position (Ctrl-o/Ctrl-i across files)
    let landing = e.resolveBuffer(r.jumpBufferId)
    if landing.isErr:
      # The walk stays where it stepped, as Vim's movemark when getfile fails.
      e.state.failCommand(landing.error)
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
  of hrSwitchTerminal:
    let switched =
      case r.terminalSwitch
      of tsToggle:
        e.toggleTerminal()
      of tsNext:
        e.cycleTerminals(1)
      of tsPrev:
        e.cycleTerminals(-1)
    if switched.isErr:
      e.state.failCommand(switched.error)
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
    e.closeOtherWindows()
    when not defined(moe.embedded):
      e.closeSessionsOutOfView(closedTabs)
    return true
  of hrBufferDelete:
    let deleteResult =
      if r.deleteBufferArg.len == 0:
        e.deleteCurrentBuffer(r.forceBufferDelete)
      else:
        e.deleteBufferByArg(r.deleteBufferArg, r.forceBufferDelete)
    if deleteResult.isErr:
      e.state.failCommand(deleteResult.error)
    return true
  of hrTerminalQuit:
    when defined(moe.embedded):
      e.state.failCommand(TerminalUnavailable)
    else:
      # Close the session as :bd does: its windows close, and one that has to stay
      # shows another buffer and leaves Terminal mode.
      e.closeTerminalBuffer(e.activeWindow.tabBufferId)
    return true
  of hrFileTreeQuit:
    e.closeFileTree()
    return true
  else:
    return true # Not a window kind; caller misrouted (defensive)
