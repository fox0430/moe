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

## No command opens a tab page yet: `addTabPage` makes one as `:tabnew` would
## leave it, behind the current one, to check that what the editor does to a
## buffer reaches the windows of every tab page.

import std/[unittest, options, strutils]

import pkg/results

import ../src/moepkg/[editor, types, buffer, modes, window_manager, jump_list]
import ../src/moepkg/editor_window {.all.}
import ../src/moepkg/handler {.all.}
import ../src/moepkg/[editor_window_tab, editor_reload, editor_buffers]
import ../src/moepkg/[frontend_input, completion, visual_selection]
import
  ../src/moepkg/[editor_command_output, viewer_mode, buffer_manager, buffer_listings]
import ../src/moepkg/[editor_window_layout, help_viewer]
import ../src/moepkg/[editor_open, editor_frame]
import ../src/moepkg/command_handlers/[editor_ops, handler_result, result_processor]
import vim_like_test_helper

proc addTabPage(e: Editor, bufs: varargs[TextBuffer]): seq[EditorWindow] =
  ## A tab page right of the others with a window on each of `bufs`, the first
  ## its current window, left unvisited.
  for buf in bufs:
    result.add tabWindow(buf, ViewPort(width: 80, height: 24))
  e.tabPages.add EditorWindowManager(windows: result)

proc addTabPage(e: Editor, buf: TextBuffer): EditorWindow =
  e.addTabPage([buf])[0]

proc typeKeys(e: Editor, spec: string): bool =
  ## Type `spec` as the user would, `<Name>` as one key. False on quit.
  for key in keysOf(spec):
    if not e.handleKeyCombo(key):
      return false
  true

proc tenLines(): Editor =
  var lines: seq[string]
  for i in 1 .. 10:
    lines.add "line " & $i
  result = newVimLikeEditor(lines, 0, 0)
  # Registered, so its edits reach the windows.
  result.addBuffer(result.activeBuffer)

suite "Tab pages: the windows of the others":
  test "allWindows and tabPageOf reach the other tab page":
    let e = tenLines()
    let other = e.addTabPage(e.activeBuffer)
    var seen: seq[EditorWindow]
    for win in e.allWindows:
      seen.add win
    check seen == @[e.activeWindow, other]
    check e.tabPageOf(other) == e.tabPages[1]
    check e.tabPageOf(e.activeWindow) == e.windowManager
    check e.tabPageOf(EditorWindow()).isNil

  test "allWindows goes nearest first: the current window, its tab page, then the rest":
    let e = tenLines()
    let first = e.activeWindow
    let page2 = e.addTabPage(e.activeBuffer, e.activeBuffer, e.activeBuffer)
    let page3 = e.addTabPage(e.activeBuffer)
    check e.goToWindow(page2[2])
    var seen: seq[EditorWindow]
    for win in e.allWindows:
      seen.add win
    check seen == @[page2[2], page2[0], page2[1], first, page3]

  test "A window of a tab page laid out at another size keeps its own bottom rows":
    let e = tenLines()
    e.state.multiStatusLine = false
    let page = e.addTabPage(e.activeBuffer, e.activeBuffer)
    page[0].viewport.height = 12
    page[1].viewport.y = 12
    page[1].viewport.height = 12
    e.activeWindow.viewport.height = 40
    check e.steadyReservedLines(page[0]) == e.steadyReservedLines(false)
    check e.steadyReservedLines(page[1]) == e.steadyReservedLines(true)
    check e.steadyReservedLines(true) != e.steadyReservedLines(false)

  test "A line deleted above moves the cursor of a window in another tab page":
    let e = tenLines()
    let other = e.addTabPage(e.activeBuffer)
    other.cursor = BufferPosition(line: 9, column: 2)
    check e.typeKeys("ggdd")
    check other.cursor.line == 8
    # The window typed in places its own cursor.
    check e.cursor == BufferPosition(line: 0, column: 0)

  test "A jump in another tab page's window follows the lines":
    let e = tenLines()
    let other = e.addTabPage(e.activeBuffer)
    other.cursor = BufferPosition(line: 5, column: 0)
    other.jumps.addJump(JumpPosition(bufferId: e.activeBuffer.id, line: 5))
    check e.typeKeys("ggdd")
    check other.jumps.list == @[JumpPosition(bufferId: e.activeBuffer.id, line: 4)]

  test "A window in another tab page holds its buffer":
    let e = tenLines()
    discard e.addTabPage(e.activeBuffer)
    check e.holderCount(e.activeBuffer) == 2

  test "Insert in another tab page's window keeps a reload away":
    let e = tenLines()
    let other = e.addTabPage(e.activeBuffer)
    check not e.isBeingEdited(e.activeBuffer)
    other.setMode(EditorMode.Insert)
    check e.isBeingEdited(e.activeBuffer)

  test ":bd closes a tab page whose only window shows the buffer, as Vim":
    let e = tenLines()
    let shown = newTextBuffer("other\n")
    e.addBuffer(shown)
    discard e.addTabPage(shown)
    check e.deleteBufferByArg($shown.id.int).isOk
    check e.bufferById(shown.id).isNone
    check e.tabPages.len == 1

  test ":bd closes the buffer's windows in another tab page and keeps the rest":
    let e = tenLines()
    let shown = newTextBuffer("other\n")
    e.addBuffer(shown)
    let page = e.addTabPage(shown, e.activeBuffer)
    check e.deleteBufferByArg($shown.id.int).isOk
    check e.tabPages.len == 2
    check e.tabPages[1].windows == @[page[1]]

  test ":bd closes the current tab page whose only window shows the buffer, as Vim":
    let e = tenLines()
    let deleted = e.activeBuffer
    let kept = newTextBuffer("other\n")
    e.addBuffer(kept)
    let other = e.addTabPage(kept)
    check e.deleteBufferByArg($deleted.id.int).isOk
    check e.tabPages.len == 1
    check e.activeWindow == other
    check other.tabBufferId == kept.id

  test ":bd of the buffer every window shows leaves the last tab page's window, as Vim":
    let e = tenLines()
    let other = e.addTabPage(e.activeBuffer)
    let shown = e.activeBuffer
    e.addBuffer(newTextBuffer("other\n"))
    check e.deleteBufferByArg($shown.id.int).isOk
    check e.tabPages.len == 1
    check e.windowManager.windows == @[other]
    check e.activeWindow == other
    check other.tabBufferId != shown.id

  test ":bd keeps the window when the other tab pages hold the FileTree sidebar alone":
    let e = tenLines()
    let first = e.activeWindow
    let deleted = e.activeBuffer
    e.addBuffer(newTextBuffer("other\n"))
    let side = e.addTabPage(newTextBuffer("tree\n"))
    side.fixedWidth = some(30)
    check e.deleteBufferByArg($deleted.id.int).isOk
    check e.tabPages.len == 2
    check e.activeWindow == first
    check first.tabBufferId != deleted.id

  test "The nearest window on a buffer gives its cursor":
    let e = tenLines()
    let elsewhere = newTextBuffer("x\n")
    e.addBuffer(elsewhere)
    e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
    let page = e.addTabPage(elsewhere, e.activeBuffer)
    page[1].cursor = BufferPosition(line: 7, column: 0)
    check e.goToWindow(page[0])
    check e.lastCursorIn(e.tabPages[0].windows[0].buffer) ==
      some(BufferPosition(line: 7, column: 0))

  test ":bd from the FileTree sidebar alone keeps the last window standing elsewhere":
    let e = tenLines()
    let side = e.activeWindow
    side.fixedWidth = some(30)
    let deleted = newTextBuffer("x\n")
    e.addBuffer(deleted)
    let other = e.addTabPage(deleted)
    check e.deleteBufferByArg($deleted.id.int).isOk
    check e.tabPages.len == 2
    check e.activeWindow == side
    check other.tabBufferId != deleted.id

suite "Tab pages: closing and going":
  test "goToWindow goes to the tab page of the window":
    let e = tenLines()
    let other = e.addTabPage(e.activeBuffer)
    check e.goToWindow(other)
    check e.windowManager == e.tabPages[1]
    check e.tabPageIndex == 1
    check e.activeWindow == other
    check not e.goToWindow(EditorWindow())

  test "Insert goes on in the tab page gone to":
    let e = tenLines()
    let left = e.activeWindow
    let other = e.addTabPage(newTextBuffer("other"))
    check e.typeKeys("ix")
    check e.goToWindow(other)
    check left.mode == EditorMode.Normal
    check other.mode == EditorMode.Insert
    check e.typeKeys("y")
    check left.buffer.getLine(0) == "xline 1"
    check other.buffer.getLine(0) == "yother"

  test "Closing the last window of a tab page goes to the one on its right":
    let e = tenLines()
    let first = e.activeWindow
    let second = e.addTabPage(e.activeBuffer)
    let third = e.addTabPage(e.activeBuffer)
    check e.goToWindow(second)
    check not e.closeWindowOf(second)
    check e.tabPages.len == 2
    check e.activeWindow == third
    check not e.closeWindowOf(third)
    check e.activeWindow == first
    check e.closeWindowOf(first)

  test "Closing a window of another tab page keeps the focus":
    let e = tenLines()
    let first = e.activeWindow
    let page = e.addTabPage(e.activeBuffer, e.activeBuffer)
    check not e.closeWindowOf(page[1])
    check e.tabPages[1].windows == @[page[0]]
    check not e.closeWindowOf(page[0])
    check e.tabPages.len == 1
    check e.activeWindow == first

  test ":q! in the last window of a tab page closes it, not the session":
    let e = tenLines()
    e.activeBuffer.markSaved()
    let changed = newTextBuffer("a\n")
    e.addBuffer(changed)
    discard changed.insertText(BufferPosition(line: 0, column: 0), "!")
    let other = e.addTabPage(changed)
    check e.typeKeys(":q!<Enter>")
    check e.tabPages.len == 1
    check e.activeWindow == other
    check changed.isModified

  test "A tab page with more than the FileTree sidebar keeps the session":
    let e = tenLines()
    let side = e.addTabPage(newTextBuffer("tree\n"))
    side.fixedWidth = some(30)
    check e.isLastSessionWindow()
    # A tab page of Help alone stands, as in Vim, though Help does not keep
    # the session within a tab page.
    let help = e.addTabPage(newHelpViewerState().createHelpTextBuffer())
    help.modeState = ModeState(kind: mskHelp, help: newHelpViewerState())
    check not e.isLastSessionWindow()

  proc loneSplitViewer(e: Editor): Option[EditorWindow] =
    ## The buffer manager in a split, the window it was opened from closed.
    ## None if it could not be set up.
    let first = e.activeWindow
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.activeBuffer.id))
    if e.enterViewerMode(
      EditorMode.BufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpHSplit,
    ).isErr:
      return none(EditorWindow)
    let viewer = e.activeWindow
    if viewer == first or e.closeWindowOf(first) or e.windowManager.windows != @[viewer]:
      return none(EditorWindow)
    some(viewer)

  test "Closing a split viewer alone in its tab page closes the tab page":
    let e = tenLines()
    let other = e.addTabPage(e.activeBuffer)
    require e.loneSplitViewer().isSome
    e.closeLiveViewer()
    check e.tabPages.len == 1
    check e.activeWindow == other

  test "An item picked in a split viewer alone in its tab page is shown there":
    let e = tenLines()
    let target = newTextBuffer("target\n")
    e.addBuffer(target)
    let other = e.addTabPage(e.activeBuffer)
    let otherTab = other.tabBufferId
    let opened = e.loneSplitViewer()
    require opened.isSome
    let viewer = opened.get
    check e.processResult(
      HandlerResult(kind: hrBufferManagerSelectBuffer, selectBufferId: target.id),
      e.activeBuffer,
    )
    check e.tabPages.len == 2
    check e.activeWindow == viewer
    check viewer.viewerEntry.isNone
    check viewer.tabBufferId == target.id
    check other.tabBufferId == otherTab

  test "A viewer taking over a split viewer alone in its tab page stays there":
    let e = tenLines()
    let other = e.addTabPage(e.activeBuffer)
    let opened = e.loneSplitViewer()
    require opened.isSome
    let viewer = opened.get
    check e.processResult(
      HandlerResult(kind: hrEnterFiler, enterFilerPath: some("tests")), e.activeBuffer
    )
    check e.tabPages.len == 2
    check e.activeWindow == viewer
    check viewer.viewerEntry.get.mode == EditorMode.Filer
    check other.viewerEntry.isNone

  test "A failed open from the FileTree sidebar alone keeps its tab page":
    let e = tenLines()
    let side = e.addTabPage(newTextBuffer("tree\n"))
    side.fixedWidth = some(30)
    check e.goToWindow(side)
    let missing = JumpSubject(isBuffer: true, id: BufferId(999_999))
    check e.jumpTo(missing, none(TargetPosition), vpInPlace).isErr
    check e.tabPages.len == 2
    check e.windowManager.windows == @[side]
    check e.activeWindow == side

  test "The Debug viewer lists the windows of every tab page":
    let e = tenLines()
    e.config.debug.windowNode.enable = true
    discard e.addTabPage(e.activeBuffer, e.activeBuffer)
    var lines: seq[string]
    e.addWindowsInfo(lines)
    var pages, active: seq[string]
    for line in lines:
      let field = line.strip()
      if field.startsWith("tabPage"):
        pages.add field.split(": ")[^1]
      elif field.startsWith("active"):
        active.add field.split(": ")[^1]
    check pages == @["1", "2", "2"]
    check active.len == 3
    check active[0] != active[1]
    check active[1] == active[2]

  test "Ctrl-w c in the last window of a tab page closes it":
    let e = tenLines()
    let other = e.addTabPage(e.activeBuffer)
    check e.typeKeys("<C-w>c")
    check e.tabPages.len == 1
    check e.activeWindow == other

  test ":close beside a tab page of the FileTree sidebar alone goes to it":
    # `:close` counts the sidebar as a window, as it leaves one alone in a
    # single tab page; `:q` does not count it.
    let e = tenLines()
    e.activeBuffer.markSaved()
    let first = e.activeWindow
    let side = e.addTabPage(newTextBuffer("tree\n"))
    side.fixedWidth = some(30)
    check e.closeVerdict(force = false, asQuit = false).kind == cvClose
    check e.closeVerdict(force = false, asQuit = true).kind == cvEndSession
    check not e.closeWindowOf(first)
    check e.tabPages.len == 1
    check e.activeWindow == side

  test "Closing the FileTree sidebar alone in its tab page closes the tab page":
    let e = tenLines()
    let first = e.activeWindow
    let side = e.addTabPage(newTextBuffer("tree\n"))
    side.fixedWidth = some(30)
    check e.goToWindow(side)
    e.closeFileTree()
    check e.tabPages.len == 1
    check e.activeWindow == first

  test "The FileTree sidebar is replaced when the others hold a sidebar alone":
    let e = tenLines()
    let first = e.activeWindow
    let tab = first.tabBufferId
    let side = e.addTabPage(newTextBuffer("tree\n"))
    side.fixedWidth = some(30)
    let otherSide = e.addTabPage(newTextBuffer("tree\n"))
    otherSide.fixedWidth = some(30)
    check e.goToWindow(side)
    check not e.closeWindowOf(first)
    e.closeFileTree()
    check e.tabPages.len == 2
    check e.windowManager == e.tabPages[0]
    check e.windowManager.windows == @[e.activeWindow]
    check e.activeWindow.fixedWidth.isNone
    check e.activeWindow.tabBufferId == tab
    check e.tabPages[1].windows == @[otherSide]

  test "Output shown only in another tab page opens in the current one too":
    let e = tenLines()
    let first = e.activeWindow
    let stale = newTextBuffer("old\n")
    e.addBuffer(stale)
    e.state.commandOutputBufferId = stale.id
    let other = e.addTabPage(stale)
    check e.showCommandOutput(@["new"], keepFocus = false)
    check e.windowManager == e.tabPages[0]
    check e.windowManager.windows.len == 2
    check e.activeWindow != first
    check e.activeWindow.tabBufferId == e.state.commandOutputBufferId
    check other.tabBufferId == e.state.commandOutputBufferId

suite "Tab pages: what is held across a change of tab page":
  test "A drag does not go on in the same place of another tab page":
    let e = tenLines()
    e.config.standard.mouse = true
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    let first = e.activeWindow
    let other = e.addTabPage(e.activeBuffer)
    check e.handlePointerInput(initPointerInput(0, 1))
    check e.state.pointerSelection.window == first
    check e.goToWindow(other)
    check not e.handlePointerInput(initPointerInput(2, 3, action = paDrag))
    check not e.activeWindow.visualSelection.active
    check e.state.mode == EditorMode.Normal
    # Nothing keeps the window once the drag is over.
    check e.state.pointerSelection.window.isNil

  test "A picker's item opens in the window it was over, in its tab page":
    let e = tenLines()
    let first = e.activeWindow
    let shown = newTextBuffer("b\n")
    e.addBuffer(shown)
    let other = e.addTabPage(e.activeBuffer)
    check e.goToWindow(other)
    discard e.processResult(
      HandlerResult(
        kind: hrPickerOpen,
        pickerTarget: PickerTarget(kind: ptkBuffer, buffer: shown.id),
        pickerPlacement: vpInPlace,
        pickerOrigin: first,
      ),
      e.activeBuffer,
    )
    check e.activeWindow == first
    check first.tabBufferId == shown.id
    check other.tabBufferId != shown.id

  test "Insert completion takes words from a buffer in another tab page":
    let e = tenLines()
    let words = newTextBuffer("someLongIdentifier\n")
    e.addBuffer(words)
    discard e.addTabPage(words)
    e.syncCompletionOtherBuffers(e.activeBuffer)
    check e.handlerManager.insertHandler.completionManager.otherBuffers == @[words]
