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

## Tab pages: `addTabPage` makes one behind the current one, to check that what
## the editor does to a buffer reaches the windows of every tab page; the
## commands and keys on tab pages are at the end.

import std/[unittest, options, os, strutils, tables]

import pkg/results

import ../src/moepkg/[editor, types, buffer, modes, window_manager, jump_list]
import ../src/moepkg/editor_window {.all.}
import ../src/moepkg/handler {.all.}
import ../src/moepkg/[editor_window_tab, editor_reload, editor_buffers]
import ../src/moepkg/[frontend_input, completion, visual_selection, key_bindings]
import
  ../src/moepkg/
    [editor_command_output, viewer_mode, buffer_manager, buffer_listings, log_viewer]
import ../src/moepkg/[editor_window_layout, editor_window_state, help_viewer]
import ../src/moepkg/[editor_open, editor_frame]
import ../src/moepkg/[tab_line, hover_popup, editor_codelens, lsp_request_context]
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
    check viewer.viewerEntry.get.kind == mskFiler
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

  test "Insert completion takes no words from a listing in Normal":
    let e = tenLines()
    let listing = newTextBuffer("someLongIdentifier\n")
    let win = e.addTabPage(e.activeBuffer)
    win.setView(listing)
    win.modeState = ModeState(kind: mskLogViewer, logViewer: newLogViewerState())
    require win.mode == EditorMode.Normal
    e.syncCompletionOtherBuffers(e.activeBuffer)
    check listing notin e.handlerManager.insertHandler.completionManager.otherBuffers

proc ex(e: Editor, line: string) =
  e.state.statusMessage = ""
  check e.typeKeys(":" & line & "<Enter>")

proc at(e: Editor): string =
  $(e.tabPageIndex + 1) & "/" & $e.tabPages.len

proc fourTabPages(): Editor =
  ## At the first of four.
  result = tenLines()
  for _ in 1 .. 3:
    result.ex("tabnew")
  result.ex("tabfirst")
  check result.at == "1/4"

suite "Tab pages: opening":
  test ":tabnew opens an empty buffer right of the current tab page":
    let e = tenLines()
    let first = e.activeWindow
    first.cursor = BufferPosition(line: 4, column: 1)
    e.ex("tabnew")
    check e.at == "2/2"
    check e.activeBuffer.len <= 1
    check e.activeWindow.alternateBufferId == first.tabBufferId
    check e.lastTabPage == e.tabPages[0]
    # The window left keeps its place and its alternate.
    check first.cursor == BufferPosition(line: 4, column: 1)
    check first.alternateBufferId == BufferId(0)
    check e.typeKeys("<C-o>")
    check e.activeWindow.tabBufferId == first.tabBufferId
    check e.cursor.line == 4
    e.ex("tabfirst")
    e.ex("tabnew")
    check e.at == "2/3"

  test "The window of a new tab page fills the area":
    let e = tenLines()
    let area = e.windowArea
    e.windowManager.area = area
    e.ex("vsplit")
    e.ex("tabnew")
    check e.windowManager.area == area
    let v = e.activeWindow.viewport
    check (v.x, v.y, v.width, v.height) == (0, area.top, area.width, area.height)

  test ":tabedit opens a file, and a directory in the filer":
    let e = tenLines()
    let dir = getTempDir() / "moe_test_tab_pages"
    createDir(dir)
    defer:
      removeDir(dir)
    writeFile(dir / "a.txt", "one\ntwo\n")
    e.ex("tabedit " & dir / "a.txt")
    check e.at == "2/2"
    check e.activeBuffer.getLine(1) == "two"
    e.ex("tabe " & dir)
    check e.at == "3/3"
    check e.state.mode == EditorMode.Filer

  test "The file already shown opens at the cursor":
    let e = tenLines()
    let dir = getTempDir() / "moe_test_tab_pages_same"
    createDir(dir)
    defer:
      removeDir(dir)
    writeFile(dir / "a.txt", "one\ntwo\nthree\n")
    e.ex("e " & dir / "a.txt")
    check e.typeKeys("G")
    e.ex("tabnew " & dir / "a.txt")
    check e.at == "2/2"
    check e.cursor.line == 2

  test "The file already shown opens at the same row of a wrapped line":
    let e = tenLines()
    let dir = getTempDir() / "moe_test_tab_pages_wrap"
    createDir(dir)
    defer:
      removeDir(dir)
    writeFile(dir / "a.txt", repeat('x', 4000) & "\n")
    e.ex("e " & dir / "a.txt")
    e.activeWindow.viewport.restoreViewportTop(0, 5)
    e.ex("tabnew " & dir / "a.txt")
    check e.at == "2/2"
    check e.activeWindow.viewport.topWrapOffset == 5

    # From a viewer over the file as well.
    e.ex("filer")
    e.ex("tabnew " & dir / "a.txt")
    check e.at == "3/3"
    check e.activeWindow.viewport.topWrapOffset == 5

  test ":tabnew from the FileTree sidebar takes after the window it serves":
    let e = tenLines()
    let main = e.activeWindow
    let side = EditorWindow(
      viewBuffer: newTextBuffer("tree\n"),
      viewport: ViewPort(width: 30, height: 24),
      fixedWidth: some(30),
      wrapCountCache: WrapCountCache(),
    )
    e.windowManager.windows.insert(side, 0)
    e.windowManager.activeWindowIndex = 1
    e.focusWindow(0)
    check e.newTabPage().isOk
    check e.windowManager.windows.len == 1
    check e.activeWindow.fixedWidth.isNone
    check e.activeWindow.alternateBufferId == main.tabBufferId
    check e.tabPages[0].windows == @[side, main]

  test "A failed :tabnew opens nothing and beeps, ending the mapping":
    let dir = getTempDir() / "moe_test_tab_pages_failed_open"
    createDir(dir)
    defer:
      removeDir(dir)
    let path = dir / "a.txt"
    writeFile(path, "one\n")
    setFilePermissions(path, {})
    var f: File
    if f.open(path):
      f.close()
      skip() # root reads it all the same
    else:
      let e = tenLines()
      let beeps = e.state.beepCount
      e.ex("tabnew " & path)
      check e.at == "1/1"
      check e.state.statusMessage.startsWith("Error: ")
      check e.state.beepCount == beeps + 1

  test "A tab page opened from the FileTree sidebar alone takes nothing from it":
    let dir = getTempDir() / "moe_test_tab_pages_lone_sidebar"
    createDir(dir)
    defer:
      removeDir(dir)
    writeFile(dir / "a.txt", "one\ntwo\n")
    for line in ["tabnew", "tabnew " & dir / "a.txt", "tabnew " & dir]:
      checkpoint line
      let e = tenLines()
      let tree = newTextBuffer("tree\nfile\n")
      let side = e.addTabPage(tree)
      side.fixedWidth = some(30)
      check e.goToWindow(side)
      side.jumps.addJump(side.jumpHere)
      e.ex(line)
      check e.at == "3/3"
      check e.activeWindow.fixedWidth.isNone
      check e.activeWindow.alternateBufferId == BufferId(0)
      for jump in e.activeWindow.jumps.list:
        check jump.bufferId != tree.id
      check e.typeKeys("<C-o>")
      check e.state.statusMessage != "Buffer no longer available"

  test "A directory opened from the FileTree sidebar alone uses no buffer number":
    let e = tenLines()
    let side = e.addTabPage(newTextBuffer("tree\n"))
    side.fixedWidth = some(30)
    check e.goToWindow(side)
    let before = newTextBuffer().id
    e.splitToTabPage()
    check e.at == "3/3"
    check newTextBuffer().id.int == before.int + 1

suite "Tab pages: going":
  test "gt and gT wrap around and take a count, as Vim":
    let e = fourTabPages()
    for (keys, expected) in {
      "gt": "2/4",
      "3gt": "3/4",
      "2gT": "1/4",
      "gT": "4/4",
      "gt": "1/4",
      "4gt": "4/4",
      "9gT": "3/4",
      "<C-PageDown>": "4/4",
      "2<C-PageDown>": "2/4",
      "<C-PageUp>": "1/4",
      "3<C-w>gt": "3/4",
      "<C-w>gT": "2/4",
      "g<Tab>": "3/4",
      "<C-w>g<Tab>": "2/4",
    }:
      check e.typeKeys(keys)
      checkpoint keys
      check e.at == expected

  test "A count past the last tab page beeps and stays":
    let e = fourTabPages()
    let beeps = e.state.beepCount
    check e.typeKeys("9gt")
    check e.at == "1/4"
    check e.state.beepCount == beeps + 1

  test "With one tab page the keys do nothing":
    let e = tenLines()
    check e.typeKeys("gtgT<C-PageDown>")
    check e.at == "1/1"
    check e.state.beepCount == 0
    check e.typeKeys("vlgt")
    check e.state.mode == EditorMode.Visual

  test "An operator before gt is cancelled and nothing goes":
    let e = fourTabPages()
    check e.typeKeys("dgt")
    check e.at == "1/4"
    check e.activeBuffer.len == 10
    check e.state.pendingInput.pendingOperator.isNone

  test ":tabnext and the like take the arguments Vim's do":
    let e = fourTabPages()
    const E475 = "E475: Invalid argument: "
    for (line, expected, message) in [
      ("tabnext", "2/4", ""),
      ("tabnext +2", "4/4", ""),
      ("tabnext +1", "4/4", E475 & "+1"),
      ("tabnext -1", "3/4", ""),
      ("tabnext -", "2/4", ""),
      ("tabnext $", "4/4", ""),
      ("tabnext +", "4/4", E475 & "+"),
      ("tabnext #", "2/4", ""),
      ("tabnext 0", "2/4", E475 & "0"),
      ("tabnext 9", "2/4", E475 & "9"),
      ("tabnext +99999999999", "2/4", E475 & "+99999999999"),
      ("tabnext x", "2/4", E475 & "x"),
      ("tabnext 1x", "2/4", E475 & "1x"),
      ("tabnext 2 3", "2/4", E475 & "2 3"),
      ("tabprevious 2", "4/4", ""),
      ("tabprevious 0", "4/4", E475 & "0"),
      ("tabprevious 9", "3/4", ""),
      ("tabprevious -1", "3/4", E475 & "-1"),
      ("tabprevious $", "3/4", E475 & "$"),
      ("tabfirst 2", "3/4", "E488: Trailing characters: 2"),
      ("tabn2", "2/4", ""),
      ("tabp", "1/4", ""),
      ("tablast", "4/4", ""),
      ("tabn", "1/4", ""),
      ("tabN", "4/4", ""),
      ("tabN 2", "2/4", ""),
      ("tabN1", "1/4", ""),
      ("tabNe", "4/4", ""),
      ("tabNex 3", "1/4", ""),
      ("tabNext", "4/4", ""),
      ("tabNext!", "4/4", "E477: No ! allowed"),
      ("tabnext", "1/4", ""),
      ("tabnext! 2", "1/4", "E477: No ! allowed"),
      ("tabnext 99999999999999999999", "1/4", E475 & "99999999999999999999"),
    ]:
      e.ex(line)
      checkpoint line
      check e.at == expected
      check e.state.statusMessage == message

  test "Visual ends when gt goes to another tab page":
    let e = fourTabPages()
    let first = e.activeWindow
    check e.typeKeys("vlgt")
    check e.at == "2/4"
    check e.state.mode == EditorMode.Normal
    check first.mode == EditorMode.Normal

  test "Insert goes on in the tab page <C-PageDown> goes to, as Vim":
    let e = tenLines()
    let first = e.activeBuffer
    e.ex("tabnew")
    let second = e.activeBuffer
    check e.typeKeys("ifoo<C-PageUp>BAR")
    check e.at == "1/2"
    check e.state.mode == EditorMode.Insert
    check second.getLine(0) == "foo"
    check first.getLine(0) == "BARline 1"
    check e.typeKeys("<Esc>u")
    check first.getLine(0) == "line 1"
    check second.getLine(0) == "foo"
    check not first.inTransaction
    check not second.inTransaction

  test "Insert goes on in the tab page a key mapped to tab-page-last-used goes to":
    let e = tenLines()
    e.ex("tabnew")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Insert, "F5", "tab-page-last-used"
    ) == ""
    check e.typeKeys("ifoo<F5>BAR")
    check e.at == "1/2"
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(0) == "BARline 1"

  test "Replace goes on in the tab page <C-PageDown> goes to":
    let e = tenLines()
    e.ex("tabnew")
    check e.typeKeys("ixyz<Esc>0RQ<C-PageDown>ZZ")
    check e.at == "1/2"
    check e.activeBuffer.getLine(0) == "ZZne 1"
    check e.state.mode == EditorMode.Replace
    check e.typeKeys("<Esc>u")
    check e.activeBuffer.getLine(0) == "line 1"

  test "Insert goes on in the window :tabnew opens, as in a split":
    let e = tenLines()
    let first = e.activeBuffer
    e.config.standard.forceInsertMode = true
    check e.typeKeys("foo<C-o>:tabnew<Enter>bar")
    check e.at == "2/2"
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(0) == "bar"
    check first.getLine(0) == "fooline 1"
    check e.tabPages[0].windows[0].mode == EditorMode.Normal
    check not first.inTransaction

  test "Insert goes on in the tab page left when :tabclose closes one":
    let e = tenLines()
    let first = e.activeBuffer
    e.ex("tabnew")
    e.config.standard.forceInsertMode = true
    check e.typeKeys("foo<C-o>:tabclose<Enter>bar")
    check e.at == "1/1"
    check e.state.mode == EditorMode.Insert
    check first.getLine(0) == "barline 1"

  test "Ctrl-o gt keeps inserting in the tab page gone to":
    let e = tenLines()
    e.ex("tabnew")
    check e.typeKeys("ia<C-o>gtb")
    check e.at == "1/2"
    check e.activeBuffer.getLine(0) == "bline 1"
    check e.state.mode == EditorMode.Insert

  test "The keys go from a viewer too":
    let e = tenLines()
    e.ex("tabnew")
    e.ex("help")
    check e.state.mode == EditorMode.Help
    let help = e.activeWindow
    check e.typeKeys("<C-w>gt")
    check e.at == "1/2"
    check e.state.mode == EditorMode.Normal
    check e.typeKeys("gt")
    check e.activeWindow == help
    check e.state.mode == EditorMode.Help
    check e.typeKeys("<C-PageUp>")
    check e.at == "1/2"
    check e.typeKeys("gt<C-w>g<Esc>")
    check e.state.pendingInput.pendingCommand == PendingNone

  test "gt, gT and g<Tab> go from a viewer, as Vim":
    for viewer in ["help", "log", "config", "filer", "ls", "recent", "filetree"]:
      checkpoint viewer
      let e = fourTabPages()
      e.ex("tabnext 3")
      e.ex("tabnext 2")
      e.ex(viewer)
      let win = e.activeWindow
      check not e.state.mode.isFileEditMode
      for (key, to) in {"gt": "3/4", "gT": "1/4", "g<Tab>": "3/4"}:
        checkpoint key
        e.ex("tabnext 3")
        e.ex("tabnext 2")
        check e.activeWindow == win
        check e.typeKeys(key)
        check e.at == to

  test "A tab page key ends the g a viewer waits after":
    for viewer in ["help", "log", "config"]:
      for key in ["<C-PageDown>", "<C-w>g<Esc>"]:
        checkpoint viewer & " " & key
        let e = tenLines()
        e.ex(viewer)
        check e.typeKeys("g")
        check e.activeWindow.waitsForG
        check e.typeKeys(key)
        check not e.activeWindow.waitsForG

  test "The key after g in a viewer is read without mappings, as in Normal":
    for (viewer, mode) in {"help": EditorMode.Help, "filer": EditorMode.Filer}:
      for (key, to) in {"t": "3/4", "T": "1/4", "Tab": "3/4"}:
        checkpoint viewer & " " & key
        let e = fourTabPages()
        e.ex("tabnext 3")
        e.ex("tabnext 2")
        e.ex(viewer)
        check e.keyBindingRegistry.addRuntimeMapping(mode, key, "j", asKeys = true) == ""
        check e.typeKeys(
          if key == "Tab":
            "g<Tab>"
          else:
            "g" & key
        )
        check e.at == to

  test "Leaving a viewer or a mouse press ends the g it waits after":
    for viewer in ["help", "log", "filer"]:
      checkpoint viewer
      let e = tenLines()
      e.config.standard.mouse = true
      e.ex("tabnew")
      e.ex("vsplit")
      e.ex(viewer)
      let win = e.activeWindow
      check e.typeKeys("g")
      check win.waitsForG
      let other = e.windowManager.nextWindowIndex
      e.focusWindow(other)
      check e.activeWindow != win
      check not win.waitsForG
      check e.goToWindow(win)
      check e.typeKeys("g")
      check win.waitsForG
      discard
        e.handlePointerInput(initPointerInput(win.viewport.y + 1, win.viewport.x + 1))
      check not win.waitsForG

  test "A paste ends the g a viewer waits after":
    for viewer in ["help", "log", "config", "filer"]:
      checkpoint viewer
      let e = fourTabPages()
      e.ex("tabnext 2")
      e.ex(viewer)
      check e.typeKeys("g")
      check e.activeWindow.waitsForG
      check e.handlePasteText("text")
      check not e.activeWindow.waitsForG
      check e.typeKeys("T")
      check e.at == "2/4"

suite "Tab pages: closing by command":
  test ":tabclose goes right, else left, and keeps the last":
    let e = fourTabPages()
    e.ex("tabnext 2")
    let third = e.tabPages[2]
    e.ex("tabclose")
    check e.at == "2/3"
    check e.windowManager == third
    e.ex("tabclose $")
    check e.at == "2/2"
    e.ex("tabc")
    check e.at == "1/1"
    e.ex("tabclose")
    check e.at == "1/1"
    check e.state.statusMessage == "E784: Cannot close last tab page"

  test ":tabclose names another tab page and refuses a bad one":
    let e = fourTabPages()
    let current = e.windowManager
    e.ex("tabclose +1")
    check e.at == "1/3"
    e.ex("tabclose 9")
    check e.state.statusMessage == "E475: Invalid argument: 9"
    check e.at == "1/3"
    check e.windowManager == current

  test "Closing onto the tab page last gone from leaves none, as Vim":
    let e = fourTabPages()
    e.ex("tabnext 3")
    e.ex("tabnext 2")
    e.ex("tabclose")
    check e.at == "2/3"
    check e.lastTabPage.isNil
    e.ex("tabclose #")
    check e.at == "2/3"
    check e.state.statusMessage == "E475: Invalid value for argument #"
    let beeps = e.state.beepCount
    check e.typeKeys("g<Tab>")
    check e.at == "2/3"
    check e.state.beepCount == beeps + 1

  test "g<Tab> still goes to where the closed tab page was entered from":
    let e = fourTabPages()
    e.ex("tabnext 2")
    e.ex("tabnext 4")
    e.ex("tabclose")
    check e.at == "3/3"
    check e.typeKeys("g<Tab>")
    check e.at == "2/3"
    # Now the third is the last one; closed, there is none.
    e.ex("tabclose 3")
    let beeps = e.state.beepCount
    check e.typeKeys("g<Tab>")
    check e.at == "2/2"
    check e.state.beepCount == beeps + 1
    e.ex("tabnext #")
    check e.state.statusMessage == "E475: Invalid value for argument #"

  test ":tabclose keeps changed buffers in the list":
    let e = tenLines()
    e.ex("tabnew")
    let changed = e.activeBuffer
    check e.typeKeys("ix<Esc>")
    e.ex("tabclose")
    check e.at == "1/1"
    check e.bufferById(changed.id).isSome
    check changed.isModified

  test ":tabonly closes the others, keeping the one named":
    let e = fourTabPages()
    let second = e.tabPages[1]
    e.ex("tabonly 2")
    check e.tabPages == @[second]
    check e.windowManager == second
    check e.lastTabPage.isNil
    e.ex("tabonly")
    check e.state.statusMessage == "Already only one tab page"

  test "A value changed in the Config viewer applies when a mapping leaves it":
    for (line, at) in {
      "tabclose": "1/1", "tabonly 1": "1/1", "tabnext": "1/2", "tabnew": "3/3"
    }:
      checkpoint line
      let e = tenLines()
      e.ex("tabnew")
      e.ex("config")
      let win = e.activeWindow
      require win.modeState.kind == mskConfig
      let config = win.modeState.config
      for i, item in config.items:
        if item.kind == cvkBool and item.displayName == "ignorecase":
          config.selectedIndex = i
      let ignorecase = e.config.standard.ignorecase
      # One mapping, so that no key loop runs between the edit and the close.
      var keys = "Right :"
      for c in line:
        keys.add(
          if c == ' ':
            " Space"
          else:
            " " & c
        )
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Config, "Q", keys & " Enter", asKeys = true
      ) == ""
      check e.typeKeys("Q")
      check e.config.standard.ignorecase != ignorecase
      check e.at == at
      check e.state.input.search.ignorecase == e.config.standard.ignorecase

suite "Tab pages: arranging":
  test ":tabmove goes where Vim's does":
    let e = fourTabPages()
    let page = e.windowManager
    const E475 = "E475: Invalid argument: "
    for (line, expected, message) in [
      ("tabmove", "4/4", ""),
      ("tabmove 0", "1/4", ""),
      ("tabmove $", "4/4", ""),
      ("tabmove 1", "2/4", ""),
      ("tabmove +1", "3/4", ""),
      ("tabmove -1", "2/4", ""),
      ("tabmove -", "1/4", ""),
      ("tabmove -1", "1/4", E475 & "-1"),
      ("tabmove 9", "1/4", E475 & "9"),
      ("tabmove x", "1/4", E475 & "x"),
      ("tabm+2", "3/4", ""),
      ("tabm0", "1/4", ""),
    ]:
      e.ex(line)
      checkpoint line
      check e.at == expected
      check e.state.statusMessage == message
      check e.windowManager == page

  test "Ctrl-w T moves the window with its jumps":
    let e = tenLines()
    let first = e.activeWindow
    check e.typeKeys("G")
    e.ex("vsplit")
    let moved = e.activeWindow
    let jumps = moved.jumps.list
    check e.typeKeys("<C-w>T")
    check e.at == "2/2"
    check e.tabPages[0].windows == @[first]
    check e.windowManager.windows == @[moved]
    check e.activeWindow.jumps.list == jumps
    check e.lastTabPage == e.tabPages[0]
    check e.tabPages[0].activeWindowIndex == 0
    # Vim says so with no error, which would end a mapping.
    let beeps = e.state.beepCount
    check e.typeKeys("<C-w>T")
    check e.at == "2/2"
    check e.state.statusMessage == "Already only one window"
    check e.state.beepCount == beeps

  test "Ctrl-w T ends Visual only when the window moves, as Vim":
    let e = tenLines()
    check e.typeKeys("vll<C-w>T")
    check e.state.statusMessage == "Already only one window"
    check e.state.mode == EditorMode.Visual
    check e.typeKeys("<Esc>")
    e.ex("split")
    check e.typeKeys("vl<C-w>T")
    check e.at == "2/2"
    check e.state.mode == EditorMode.Normal

  test "Ctrl-w T on the FileTree sidebar says it cannot move":
    let e = tenLines()
    let side = EditorWindow(
      viewBuffer: newTextBuffer("tree\n"),
      viewport: ViewPort(width: 30, height: 24),
      fixedWidth: some(30),
      wrapCountCache: WrapCountCache(),
    )
    e.windowManager.windows.insert(side, 0)
    e.windowManager.activeWindowIndex = 0
    check e.moveWindowToTabPage().error ==
      "Cannot move the file tree to another tab page"
    check e.at == "1/1"
    check e.windowManager.windows.len == 2

  test "A count before Ctrl-w T places the tab page":
    let e = tenLines()
    e.ex("split")
    let moved = e.activeWindow
    check e.typeKeys("1<C-w>T")
    check e.at == "1/2"
    check e.activeWindow == moved

  test ":tabs lists the windows of every tab page":
    let e = tenLines()
    e.activeBuffer.markSaved()
    e.ex("tabnew")
    check e.typeKeys("ix<Esc>")
    e.ex("split")
    e.ex("tabs")
    check e.state.ui.tempMessages ==
      @["Tab page 1", "    [No Name]", "Tab page 2", "> + [No Name]", "  + [No Name]"]

proc press(e: Editor, row, column: int): bool =
  e.handlePointerInput(initPointerInput(row, column))

proc withTabLine(e: Editor) =
  ## Lay the windows out below the tab line, 80 cells wide, with the mouse on.
  e.config.standard.mouse = true
  e.state.showTabLine = true
  e.screenSize.width = 80
  e.screenSize.height = 24
  e.windowManager.fitArea(e.windowArea, e.windowStatus)

suite "Tab pages: the numbers in the tab line":
  test "A click on a number goes to that tab page":
    let e = tenLines()
    e.withTabLine()
    # No numbers with only one.
    check e.tabLinePageAt(0, 79).isNone
    e.ex("tabnew")
    e.ex("tabnew")
    check e.at == "3/3"
    # " 1  2  3 " in the last nine cells.
    check e.press(0, 71)
    check e.at == "1/3"
    check e.lastTabPage == e.tabPages[2]
    check e.press(0, 76)
    check e.at == "2/3"
    # The current one again.
    check e.press(0, 74)
    check e.at == "2/3"
    check e.lastTabPage == e.tabPages[0]
    check e.tabLinePageAt(0, 70).isNone
    check e.tabLinePageAt(1, 71).isNone

  test "No numbers with the tab line off":
    let e = tenLines()
    e.withTabLine()
    e.ex("tabnew")
    check e.tabLinePageAt(0, 79).isSome
    e.state.showTabLine = false
    check e.tabLinePageAt(0, 79).isNone

  test "Insert goes on in the tab page clicked, as with Ctrl-PageDown":
    let e = tenLines()
    e.withTabLine()
    e.ex("tabnew")
    check e.typeKeys("ix")
    check e.press(0, 75)
    check e.at == "1/2"
    check e.state.mode == EditorMode.Insert

  test "A click closes the LSP popups of the tab page left":
    let e = tenLines()
    e.withTabLine()
    e.ex("tabnew")
    e.state.lspCache.hoverPopup.show("doc", 0, 0)
    e.showCodeLensPicker(@[CodeLensItem()])
    # The current one leaves nothing.
    check e.press(0, 78)
    check e.state.lspCache.hoverPopup.isActive
    check e.state.lspCache.codeLensPicker.isActive
    check e.press(0, 75)
    check e.at == "1/2"
    check not e.state.lspCache.hoverPopup.isActive
    check not e.state.lspCache.codeLensPicker.isActive

  test "A click drops the hover on its way to the tab page left":
    let e = tenLines()
    e.withTabLine()
    e.ex("tabnew")
    e.state.lspCache.storeContextualRequest(lrfHover, e.activeBuffer, 0)
    e.state.lspCache.autoHoverPoll.cursorLine = 0
    e.state.lspCache.autoHoverPoll.cursorColumn = 0
    # The current one leaves nothing.
    check e.press(0, 78)
    check lrfHover in e.state.lspCache.pending
    check e.press(0, 75)
    check e.at == "1/2"
    check lrfHover notin e.state.lspCache.pending
    # The automatic popup looks again, even at the same position.
    check e.state.lspCache.autoHoverPoll.requestTargetChanged(0, 0, -1)

  test "A click ends the g a viewer waits after":
    let e = tenLines()
    e.withTabLine()
    e.ex("tabnew")
    e.ex("filer")
    let win = e.activeWindow
    check e.typeKeys("g")
    check win.waitsForG
    check e.press(0, 75)
    check e.at == "1/2"
    check e.press(0, 78)
    check e.at == "2/2"
    check e.activeWindow == win
    check not win.waitsForG
    check e.typeKeys("T")
    check e.at == "2/2"

  test "A buffer's tab is not found under the numbers":
    let e = tenLines()
    e.withTabLine()
    for i in 1 .. 12:
      e.addBuffer(newTextBuffer("b" & $i & "\n"))
    e.ex("tabnew")
    for column in 74 .. 79:
      check e.tabLineTabAt(0, column).isNone
      check e.tabLinePageAt(0, column).isSome
