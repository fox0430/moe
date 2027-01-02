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

## Tests for Terminal-mode tab integration: moveWindowToTab and
## closeTerminalBuffer keep `e.terminalStates`, the buffer list, and the
## active window's mode in sync as Terminal buffers come and go.

import
  std/[
    monotimes, unittest, options, os, posix, sequtils, strutils, tables, tempfiles,
    times,
  ]

import pkg/results
import pkg/celina

import
  ../src/moepkg/[
    editor, config, types, modes, terminal_mode, editor_window, editor_window_tab,
    handler, key_bindings, viewer_mode, buffer_manager, window_manager,
    editor_render_views, editor_command_output, render_utils, filetree, highlight,
    editor_window_layout, unicode_utils, frontend_input, config_mode, job_lanes,
  ]
import ../src/moepkg/terminal/[pty, ansi_parser]
import ../src/moepkg/tab_line {.all.}
import ../src/moepkg/picker/[catalog, preview, sources]
import config_test_helper
from ../src/moepkg/editor_window_state import isSidebar
from ../src/moepkg/config_sources import configFilePath
import ../src/moepkg/buffer/[core, edit, fold]
import
  ../src/moepkg/command_handlers/
    [editor_ops, handler_result, result_processor, visual_handler]

proc createFreshEditor(): Editor =
  ## The editor as started: one empty `[No Name]` buffer.
  result = newEditor(newEditorConfig())
  result.syncActiveWindow()

proc createTestEditor(): Editor =
  ## Give the start buffer saved text, so a new session keeps it instead of
  ## reusing it as Vim reuses an empty `[No Name]` buffer.
  result = createFreshEditor()
  discard result.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "start")
  result.activeBuffer.markSaved

proc fakeTerminalState(): TerminalState =
  ## Build a TerminalState whose PTY is pre-closed so cleanup() is a no-op.
  ## Lets tests drive the tab/state lifecycle without spawning a real shell.
  TerminalState(
    pty: PtyHandle(masterFd: -1, childPid: Pid(0), closed: true),
    grid: newTerminalGrid(80, 24),
    exitCode: none(int),
    waitingForCtrlN: false,
  )

proc safeOpenFakeTerminalState(): TerminalState =
  ## Build a TerminalState whose PTY looks "open" but is safe to tear down
  ## without a real shell, so a test can observe cleanup()/closePty() actually
  ## running (the `closed` flag flips false -> true):
  ## - masterFd is a throwaway /dev/null fd, so closePty()'s close() is harmless.
  ## - childPid is a positive pid the test never forked, so closePty()'s
  ##   waitpid() returns ECHILD (-1) and the SIGTERM branch is skipped.
  ## NEVER use Pid(0) here: waitpid(0)/kill(0) target the whole process group
  ## and could signal the test runner itself.
  TerminalState(
    pty: PtyHandle(
      masterFd: posix.open("/dev/null".cstring, O_RDONLY),
      childPid: Pid(999999),
      closed: false,
    ),
    grid: newTerminalGrid(80, 24),
    exitCode: none(int),
    waitingForCtrlN: false,
  )

proc registerFakeTerminal(
    e: Editor, command: string = "bash", state: TerminalState = nil
): TextBuffer =
  ## Open a Terminal tab through the real `installTerminalSession` path,
  ## without touching real PTY plumbing. `state` defaults to a pre-closed fake
  ## (cleanup() is a no-op); pass a `safeOpenFakeTerminalState()` to exercise
  ## teardown.
  e.installTerminalSession(
    if state != nil:
      state
    else:
      fakeTerminalState(),
    command,
  )

proc endJob(e: Editor, id: BufferId) =
  ## Mark the session's job as ended, as the poll does once the shell exits.
  e.terminalStates[id].exitCode = some(0)

proc enterNormal(e: Editor): TextBuffer =
  ## Ctrl-\ Ctrl-N through the real key path: the dispatcher sets the sub-mode,
  ## the result epilogue derives the views from it. Returns the session's
  ## text the windows end up showing.
  discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: "\\", modifiers: {kmCtrl}))
  discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: "n", modifiers: {kmCtrl}))
  e.activeWindow.modeState.terminal.text.buffer

proc charKey(c: string): KeyCombo =
  KeyCombo(isSpecial: false, char: c, modifiers: {})

proc runCommand(e: Editor, command: string) =
  discard e.handleKeyCombo(charKey(":"))
  for ch in command:
    discard e.handleKeyCombo(charKey($ch))
  discard e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEnter))

template checkOnSession(e: Editor, win: EditorWindow, termBuf: TextBuffer) =
  ## `win` is parked on `termBuf`'s session and shows what its sub-mode says.
  check win.tabBufferId == termBuf.id
  check win.modeState.kind == mskTerminal
  if win.modeState.kind == mskTerminal:
    check win.modeState.terminal == e.terminalStates[termBuf.id]
    case win.modeState.terminalSubMode
    of tsmNormal:
      check win.mode == EditorMode.Normal
      check win.buffer == termBuf
    of tsmInput:
      check win.mode == EditorMode.Terminal
      check win.buffer == termBuf

proc focusWindow(e: Editor, win: EditorWindow) =
  for i, w in e.windowManager.windows:
    if w == win:
      e.windowManager.activateWindow(i)
  e.syncActiveWindow()

proc twoWindowsOnSession(
    e: Editor, textBuf, termBuf: TextBuffer
): tuple[first, second: EditorWindow] =
  ## Split, then put both windows on `termBuf`'s session. `second` is active.
  require e.tryActivateBuffer(textBuf.id).isOk
  require e.vsplit().isOk
  result.second = e.activeWindow
  for w in e.windowManager.windows:
    if w != result.second:
      result.first = w
  require e.tryActivateBuffer(termBuf.id).isOk
  e.focusWindow(result.first)
  require e.tryActivateBuffer(termBuf.id).isOk
  e.focusWindow(result.second)

suite "Terminal tabs - moveWindowToTab":
  test "Activating a Terminal buffer restores Terminal mode":
    let e = createTestEditor()
    let originalBuf = e.activeWindow.buffer
    let termBuf = registerFakeTerminal(e, "bash")

    # Force the window into Normal first so we can confirm moveWindowToTab
    # promotes it back to Terminal on its own.
    e.activeWindow.mode = EditorMode.Normal
    e.activeWindow.modeState = ModeState(kind: mskNone)

    discard e.moveWindowToTab(e.activeWindow, termBuf)

    check e.activeWindow.mode == EditorMode.Terminal
    check e.activeWindow.modeState.kind == mskTerminal
    # The original file buffer is untouched.
    check originalBuf != termBuf

  test "Activating a non-Terminal buffer from Terminal mode resets to Normal":
    let e = createTestEditor()
    let originalBuf = e.activeWindow.buffer
    discard registerFakeTerminal(e, "bash")

    discard e.moveWindowToTab(e.activeWindow, originalBuf)

    check e.activeWindow.mode == EditorMode.Normal
    check e.activeWindow.modeState.kind == mskNone

suite "Terminal tabs - a new session reuses an empty [No Name] buffer":
  test "the session replaces the start buffer":
    let e = createFreshEditor()
    let empty = e.activeBuffer
    let termBuf = registerFakeTerminal(e, "bash")
    check e.bufferById(empty.id).isNone
    check e.buffers.len == 1
    check e.listedBuffers.mapIt(it.id) == @[termBuf.id]
    check e.activeWindow.alternateBufferId == BufferId(0)
    checkOnSession(e, e.activeWindow, termBuf)

  test "the empty buffer goes, and the alternate stays":
    let e = createTestEditor()
    let text = e.activeBuffer
    check e.enew().isOk
    let empty = e.activeBuffer
    let termBuf = registerFakeTerminal(e, "bash")
    check e.bufferById(empty.id).isNone
    check e.listedBuffers.mapIt(it.id) == @[text.id, termBuf.id]
    check e.activeWindow.alternateBufferId == text.id

  test "a buffer with text is kept":
    let e = createTestEditor()
    let text = e.activeBuffer
    discard registerFakeTerminal(e, "bash")
    check e.bufferById(text.id).isSome
    check e.activeWindow.alternateBufferId == text.id

  test "an empty buffer another window shows is kept":
    let e = createFreshEditor()
    let empty = e.activeBuffer
    require e.vsplit().isOk
    discard registerFakeTerminal(e, "bash")
    check e.bufferById(empty.id).isSome

  test "a second session keeps the first":
    let e = createFreshEditor()
    let first = registerFakeTerminal(e, "bash")
    let second = registerFakeTerminal(e, "bash")
    check e.bufferById(first.id).isSome
    check e.listedBuffers.mapIt(it.id) == @[first.id, second.id]

suite "Terminal tabs - :bnext reaches every session":
  proc textAndTerminal(): tuple[e: Editor, text, term: TextBuffer] =
    ## One window on a text buffer, with a Terminal session in the list.
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk
    (e, textBuf, termBuf)

  test ":bnext onto a Terminal session resumes it in the window":
    let (e, _, term) = textAndTerminal()
    let win = e.activeWindow

    e.runCommand("bnext")

    check e.activeWindow == win
    checkOnSession(e, win, term)
    check e.state.mode == EditorMode.Terminal

  test "the session of a closed window is reached":
    let (e, text, term) = textAndTerminal()
    require e.vsplit().isOk
    require e.tryActivateBuffer(term.id).isOk
    check not e.closeWindow()
    require e.windowManager.windows.len == 1
    require e.activeWindow.tabBufferId == text.id

    e.runCommand("bnext")

    checkOnSession(e, e.activeWindow, term)

  test "a browsing Terminal is browsed again when :bnext comes back":
    let (e, _, term) = textAndTerminal()
    let win = e.activeWindow
    e.runCommand("bnext")
    require win.tabBufferId == term.id
    discard e.enterNormal()

    e.runCommand("bnext")
    check win.tabBufferId != term.id
    e.runCommand("bnext")
    check win.tabBufferId == term.id
    check win.isBrowsingTerminal

suite "Terminal tabs - :tgterm":
  test "it goes to the terminal shown last, and back":
    let e = createTestEditor()
    let file = e.activeBuffer
    let first = e.registerFakeTerminal()
    let second = e.registerFakeTerminal()
    discard e.switchToBuffer($first.id.int)
    discard e.switchToBuffer($file.id.int)

    e.runCommand("tgterm")
    e.checkOnSession(e.activeWindow, first)

    discard e.enterNormal()
    e.runCommand("tgterm")
    check e.activeWindow.tabBufferId == file.id
    check e.activeWindow.mode == EditorMode.Normal
    check second.id in e.terminalStates

  test "it goes back past another terminal":
    let e = createTestEditor()
    let file = e.activeBuffer
    discard e.registerFakeTerminal()
    discard e.registerFakeTerminal()
    check e.isTerminalBuffer(e.activeWindow.alternateBufferId)

    discard e.enterNormal()
    e.runCommand("tgterm")
    check e.activeWindow.tabBufferId == file.id

  test "it goes back to what the window showed, not another window":
    let e = createTestEditor()
    let file = e.activeBuffer
    require e.vsplit().isOk
    let win = e.activeWindow
    discard e.registerFakeTerminal()
    discard e.registerFakeTerminal()
    e.switchToNextWindow()
    let other = newTextBuffer("other")
    e.addBuffer(other)
    discard e.switchToBuffer($other.id.int)
    e.focusWindow(win)

    discard e.enterNormal()
    e.runCommand("tgterm")
    check win.tabBufferId == file.id

  test "it goes back to the terminal the window left, not a later one elsewhere":
    let e = createTestEditor()
    let file = e.activeBuffer
    require e.vsplit().isOk
    let win = e.activeWindow
    let own = e.registerFakeTerminal()
    e.switchToNextWindow()
    discard e.registerFakeTerminal()
    e.focusWindow(win)

    discard e.enterNormal()
    e.runCommand("tgterm")
    check win.tabBufferId == file.id
    e.runCommand("tgterm")
    e.checkOnSession(win, own)

  test "a window that showed no terminal goes to the one shown last":
    let e = createTestEditor()
    require e.vsplit().isOk
    let win = e.activeWindow
    e.switchToNextWindow()
    discard e.registerFakeTerminal()
    let last = e.registerFakeTerminal()
    e.focusWindow(win)

    e.runCommand("tgterm")
    e.checkOnSession(win, last)

  test "it does not go back to a file split off the terminal":
    let e = createTestEditor()
    let file = e.activeBuffer
    discard e.registerFakeTerminal()
    let win = e.activeWindow
    discard e.enterNormal()
    e.runCommand("vsplit moe_tgterm_split.txt")
    require e.activeWindow != win
    let split = e.activeWindow.tabBufferId
    require win.alternateBufferId == split
    e.focusWindow(win)

    e.runCommand("tgterm")
    check win.tabBufferId == file.id

  test "a terminal left in Terminal-Normal is browsed again":
    let e = createTestEditor()
    let term = e.registerFakeTerminal()
    discard e.enterNormal()
    e.runCommand("tgterm")
    e.runCommand("tgterm")
    e.checkOnSession(e.activeWindow, term)
    check e.activeWindow.isBrowsingTerminal

  test "from a viewer over a terminal it goes to that terminal":
    let e = createTestEditor()
    let term = e.registerFakeTerminal()
    discard e.enterNormal()
    e.runCommand("ls")
    require e.activeWindow.viewerEntry.isSome
    let win = e.activeWindow
    # Another window shows a terminal later.
    require e.vsplit().isOk
    discard e.registerFakeTerminal()
    e.focusWindow(win)
    require e.toggleTerminal().isOk
    check e.activeWindow.viewerEntry.isNone
    e.checkOnSession(e.activeWindow, term)

  test "from a viewer in a split it closes the split":
    for overTerminal in [true, false]:
      let e = createTestEditor()
      let file = e.activeBuffer
      let term = e.registerFakeTerminal()
      if not overTerminal:
        discard e.switchToBuffer($file.id.int)
      let win = e.activeWindow
      discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
      require e.windowManager.windows.len == 2
      require e.activeWindow.viewerEntry.isSome
      require e.toggleTerminal().isOk
      check e.windowManager.windows == @[win]
      e.checkOnSession(win, term)

  test "from a viewer in a split it stays on the terminal of the window focused":
    let e = createTestEditor()
    let origin = e.activeWindow
    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
    let viewer = e.activeWindow
    require viewer.viewerEntry.isSome
    e.focusWindow(origin)
    require e.hsplit().isOk
    # Closing the viewer focuses the upper window, not the origin.
    let upper = e.activeWindow
    discard e.registerFakeTerminal()
    let shown = e.registerFakeTerminal()
    e.focusWindow(viewer)
    require e.toggleTerminal().isOk
    check viewer notin e.windowManager.windows
    check e.activeWindow == upper
    e.checkOnSession(upper, shown)

  test "from a viewer in a split it goes to the window showing the terminal":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    let origin = e.activeWindow
    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
    let viewer = e.activeWindow
    require viewer.viewerEntry.isSome
    e.focusWindow(origin)
    require e.hsplit().isOk
    let upper = e.activeWindow
    require e.tryActivateBuffer(file.id).isOk
    e.focusWindow(viewer)
    require e.toggleTerminal().isOk
    check viewer notin e.windowManager.windows
    check upper.tabBufferId == file.id
    check e.activeWindow == origin
    e.checkOnSession(origin, term)

  proc addFile(e: Editor, text: string): TextBuffer =
    result = newTextBuffer(text)
    e.addBuffer(result)

  proc showLaterElsewhere(e: Editor, win, other: EditorWindow): TextBuffer =
    ## A file shown in `other` after all else, the focus then back on `win`.
    result = e.addFile("later")
    e.focusWindow(other)
    discard e.switchToBuffer($result.id.int)
    e.focusWindow(win)

  proc longFile(e: Editor): TextBuffer =
    result = e.addFile("0123456789\n".repeat(200))
    discard e.switchToBuffer($result.id.int)
    e.activeWindow.viewport.height = 24

  test "it goes back to the column and the view it left":
    let e = createTestEditor()
    let
      file = e.longFile()
      win = e.activeWindow
    e.cursor = BufferPosition(line: 120, column: 7)
    win.viewport.resetViewportTop(118)
    discard e.registerFakeTerminal()

    for _ in 0 .. 1:
      require e.toggleTerminal().isOk
      check win.tabBufferId == file.id
      check win.cursor == BufferPosition(line: 120, column: 7)
      check win.viewport.topLine == 118
      require e.toggleTerminal().isOk

    # `:b` still comes back as Vim's 'startofline' has it.
    discard e.switchToBuffer($file.id.int)
    check win.cursor == BufferPosition(line: 120, column: 0)

  test "it goes back to a view scrolled away from the cursor":
    let e = createTestEditor()
    let
      file = e.longFile()
      win = e.activeWindow
    # The first frame fits the window to the screen, which scrolls it.
    var screen = newBuffer(120, 40)
    e.render(screen)
    e.cursor = BufferPosition(line: 10, column: 7)
    win.viewport.resetViewportTop(150)
    win.viewport.detachedFromCursor = true
    discard e.registerFakeTerminal()

    require e.toggleTerminal().isOk
    e.render(screen)
    check win.tabBufferId == file.id
    check win.cursor == BufferPosition(line: 10, column: 7)
    check win.viewport.topLine == 150

  test "the view it goes back to moves with lines added above":
    let e = createTestEditor()
    let
      file = e.longFile()
      win = e.activeWindow
    e.cursor = BufferPosition(line: 120, column: 7)
    win.viewport.resetViewportTop(118)
    discard e.registerFakeTerminal()
    discard file.insertText(BufferPosition(line: 0, column: 0), "a\nb\n")

    require e.toggleTerminal().isOk
    check win.cursor == BufferPosition(line: 122, column: 7)
    check win.viewport.topLine == 120

  test "it goes back inside a file that got shorter":
    let e = createTestEditor()
    let
      file = e.longFile()
      win = e.activeWindow
    e.cursor = BufferPosition(line: 120, column: 7)
    win.viewport.resetViewportTop(118)
    discard e.registerFakeTerminal()
    discard file.deleteRange(
      BufferPosition(line: 120, column: 3), BufferPosition(line: 120, column: 9)
    )

    require e.toggleTerminal().isOk
    check win.cursor.line == 120
    check win.cursor.column < file.getLineLen(120)

  test "a new window with two terminals goes back to the file it was split from":
    let e = createTestEditor()
    let
      file = e.activeBuffer
      origin = e.activeWindow
    e.runCommand("new")
    let win = e.activeWindow
    require win != origin
    discard e.registerFakeTerminal()
    discard e.registerFakeTerminal()
    discard e.showLaterElsewhere(win, origin)

    require e.toggleTerminal().isOk
    check win.tabBufferId == file.id

  test "a split of a window on its second terminal goes back to its file":
    let e = createTestEditor()
    let
      file = e.activeBuffer
      origin = e.activeWindow
    discard e.registerFakeTerminal()
    discard e.registerFakeTerminal()
    require e.vsplit().isOk
    let win = e.activeWindow
    discard e.showLaterElsewhere(win, origin)

    require e.toggleTerminal().isOk
    check win.tabBufferId == file.id

  test "it goes back to the file that replaced the empty buffer it left":
    for inSplit in [true, false]:
      let e = createFreshEditor()
      var other = e.activeWindow
      require e.vsplit().isOk
      var win = e.activeWindow
      if not inSplit:
        swap(win, other)
        e.focusWindow(win)
      discard e.registerFakeTerminal()
      discard e.registerFakeTerminal()
      e.focusWindow(other)
      e.runCommand("e moe_tgterm_a.txt")
      let first = other.tabBufferId
      e.runCommand("e moe_tgterm_b.txt")
      require other.tabBufferId != first
      e.focusWindow(win)

      require e.toggleTerminal().isOk
      check win.tabBufferId == first

  test "it goes back to the command output that replaced the one it left":
    let e = createTestEditor()
    let other = e.activeWindow
    require e.showCommandOutput(@["one"], keepFocus = false)
    let win = e.activeWindow
    require win != other
    discard e.registerFakeTerminal()
    discard e.registerFakeTerminal()
    e.focusWindow(other)
    require e.showCommandOutput(@["two"], keepFocus = true)
    e.focusWindow(win)

    require e.toggleTerminal().isOk
    check win.tabBufferId == e.state.commandOutputBufferId

  test "a split off a terminal goes to the terminal shown last":
    let e = createTestEditor()
    let origin = e.activeWindow
    discard e.registerFakeTerminal()
    discard e.enterNormal()
    e.runCommand("vsplit moe_tgterm_split.txt")
    let win = e.activeWindow
    require win != origin
    e.focusWindow(origin)
    let last = e.registerFakeTerminal()
    e.focusWindow(win)

    e.runCommand("tgterm")
    e.checkOnSession(win, last)

  test "it goes back past a deleted file to the one before":
    let e = createTestEditor()
    let
      file = e.activeBuffer
      win = e.activeWindow
      gone = e.addFile("gone")
    discard e.switchToBuffer($gone.id.int)
    discard e.registerFakeTerminal()
    require e.vsplit().isOk
    let split = e.activeWindow
    discard e.showLaterElsewhere(win, split)
    require e.closeBuffer(gone.id).isOk

    require e.toggleTerminal().isOk
    check win.tabBufferId == file.id

  test "it goes to a file shown elsewhere, not to later command output":
    let e = createFreshEditor()
    discard e.registerFakeTerminal()
    let win = e.activeWindow
    require e.vsplit().isOk
    let file = e.addFile("file")
    discard e.switchToBuffer($file.id.int)
    require e.showCommandOutput(@["built"], keepFocus = true)
    e.focusWindow(win)

    require e.toggleTerminal().isOk
    check win.tabBufferId == file.id

  test "it goes to command output when no file is left":
    let e = createFreshEditor()
    discard e.registerFakeTerminal()
    let win = e.activeWindow
    require e.showCommandOutput(@["built"], keepFocus = true)
    e.focusWindow(win)

    require e.toggleTerminal().isOk
    check win.tabBufferId == e.state.commandOutputBufferId

  test "from a viewer in a split over a file it goes to the window of the file":
    let e = createTestEditor()
    let origin = e.activeWindow
    let term = e.registerFakeTerminal()
    require e.toggleTerminal().isOk
    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
    let viewer = e.activeWindow
    e.focusWindow(origin)
    require e.hsplit().isOk
    # Closing the viewer focuses the upper window, not the origin.
    let
      upper = e.activeWindow
      other = e.addFile("other")
    discard e.switchToBuffer($other.id.int)
    e.focusWindow(viewer)

    require e.toggleTerminal().isOk
    check viewer notin e.windowManager.windows
    check upper.tabBufferId == other.id
    check e.activeWindow == origin
    e.checkOnSession(origin, term)

  test "from a viewer in a split another viewer is not turned into a terminal":
    for command in ["tgterm", "termnext", "termprevious"]:
      let e = createTestEditor()
      let origin = e.activeWindow
      let term = e.registerFakeTerminal()
      require e.toggleTerminal().isOk
      discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
      let help = e.activeWindow
      discard
        e.processResult(HandlerResult(kind: hrEnterRecoveryManager), e.activeBuffer)
      let recovery = e.activeWindow
      require help != recovery
      require help.viewerEntry.isSome and recovery.viewerEntry.isSome

      e.runCommand(command)
      check recovery notin e.windowManager.windows
      # The other listing is not over, or it closed with its split.
      check help notin e.windowManager.windows or help.viewerEntry.isSome
      check e.activeWindow == origin
      e.checkOnSession(origin, term)

  test "from a viewer in a split a plain window is taken before another viewer":
    for command in ["tgterm", "termnext", "termprevious"]:
      let e = createTestEditor()
      let origin = e.activeWindow
      let term = e.registerFakeTerminal()
      require e.toggleTerminal().isOk
      discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
      let help = e.activeWindow
      discard
        e.processResult(HandlerResult(kind: hrEnterRecoveryManager), e.activeBuffer)
      let recovery = e.activeWindow
      # No window shows the file both viewers are over any more.
      e.focusWindow(origin)
      discard e.switchToBuffer($e.addFile("other").id.int)
      e.focusWindow(recovery)
      require help.viewerEntry.isSome and recovery.viewerEntry.isSome

      e.runCommand(command)
      check recovery notin e.windowManager.windows
      check help in e.windowManager.windows and help.viewerEntry.isSome
      check e.activeWindow == origin
      e.checkOnSession(origin, term)

  test "without a terminal it opens one":
    let e = createTestEditor()
    defer:
      e.cleanupAllTerminals()
    e.runCommand("tgterm")
    check e.terminalStates.len == 1
    check e.activeWindow.mode == EditorMode.Terminal

  test "with nothing to go back to it shows an empty buffer, and toggles on":
    let e = createFreshEditor()
    let term = e.registerFakeTerminal()
    require e.buffers.len == 1
    for mode in [EditorMode.Normal, EditorMode.Terminal]:
      require e.keyBindingRegistry.addRuntimeMapping(mode, "C-t", "tgterm") == ""
    let key = KeyCombo(isSpecial: false, char: "t", modifiers: {kmCtrl})

    let beeps = e.state.beepCount
    discard e.handleKeyCombo(key)
    let empty = e.activeBuffer
    check empty.id != term.id
    check empty.fullPath.isNone
    check e.state.mode == EditorMode.Normal
    for _ in 0 ..< 2:
      discard e.handleKeyCombo(key)
      e.checkOnSession(e.activeWindow, term)
      discard e.handleKeyCombo(key)
      check e.activeWindow.tabBufferId == empty.id
    # The same empty buffer each time.
    check e.buffers.len == 2
    check e.state.beepCount == beeps

  test "a key mapped to it in Normal and Terminal toggles":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    for mode in [EditorMode.Normal, EditorMode.Terminal]:
      require e.keyBindingRegistry.addRuntimeMapping(mode, "C-t", "tgterm") == ""
    let key = KeyCombo(isSpecial: false, char: "t", modifiers: {kmCtrl})

    discard e.handleKeyCombo(key)
    check e.activeWindow.tabBufferId == file.id
    check e.state.mode == EditorMode.Normal
    discard e.handleKeyCombo(key)
    e.checkOnSession(e.activeWindow, term)

suite "Terminal tabs - :termnext and :termprevious":
  test "they go through the terminals only, wrapping around":
    let e = createTestEditor()
    let file = e.activeBuffer
    let first = e.registerFakeTerminal()
    let other = newTextBuffer("other")
    e.addBuffer(other)
    let second = e.registerFakeTerminal()
    discard e.switchToBuffer($file.id.int)

    for expected in [first, second, first]:
      require e.cycleTerminals(1).isOk
      e.checkOnSession(e.activeWindow, expected)
    for expected in [second, first]:
      require e.cycleTerminals(-1).isOk
      e.checkOnSession(e.activeWindow, expected)

    discard e.switchToBuffer($other.id.int)
    e.runCommand("termnext")
    e.checkOnSession(e.activeWindow, second)
    discard e.switchToBuffer($other.id.int)
    e.runCommand("termprevious")
    e.checkOnSession(e.activeWindow, first)

  test "without a terminal they fail":
    let e = createTestEditor()
    for command in ["termnext", "termprevious"]:
      let beeps = e.state.beepCount
      e.runCommand(command)
      check e.state.statusMessage == "No terminals"
      check e.state.beepCount == beeps + 1

  test "they take no argument and no !":
    let e = createTestEditor()
    discard e.registerFakeTerminal()
    discard e.enterNormal()
    for command in ["tgterm", "terms", "termnext", "termprevious"]:
      e.runCommand(command & " x")
      check e.state.statusMessage == "E488: Trailing characters: x"
      e.runCommand(command & "!")
      check e.state.statusMessage == "E477: No ! allowed"

  test "from a viewer in a split they close the split, or fail and leave it":
    let e = createTestEditor()
    let win = e.activeWindow
    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
    require e.windowManager.windows.len == 2
    check e.cycleTerminals(1).isErr
    check e.windowManager.windows.len == 2
    check e.activeWindow.viewerEntry.isSome

    e.focusWindow(win)
    let first = e.registerFakeTerminal()
    let second = e.registerFakeTerminal()
    e.focusWindow(e.windowManager.windows.filterIt(it != win)[0])
    require e.activeWindow.viewerEntry.isSome
    require e.cycleTerminals(1).isOk
    check e.windowManager.windows == @[win]
    e.checkOnSession(win, first)
    check second.id != first.id

  test "from a viewer in a split they go on from the terminal it was over":
    # Closing the viewer focuses the upper window, not the origin.
    for upperOnTerminal in [false, true]:
      for step in [1, -1]:
        let e = createTestEditor()
        let file = e.activeBuffer
        let first = e.registerFakeTerminal()
        let second = e.registerFakeTerminal()
        let third = e.registerFakeTerminal()
        discard e.switchToBuffer($second.id.int)
        let origin = e.activeWindow
        discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
        let viewer = e.activeWindow
        require viewer.viewerEntry.isSome
        e.focusWindow(origin)
        require e.hsplit().isOk
        let upper = e.activeWindow
        let above = if upperOnTerminal: third else: file
        require e.tryActivateBuffer(above.id).isOk
        e.focusWindow(viewer)
        require e.cycleTerminals(step).isOk
        check viewer notin e.windowManager.windows
        check upper.tabBufferId == above.id
        check e.activeWindow == origin
        e.checkOnSession(origin, if step > 0: third else: first)

  test "from a viewer in a split they go on from a terminal no window shows":
    for step in [1, -1]:
      let e = createTestEditor()
      let file = e.activeBuffer
      let first = e.registerFakeTerminal()
      let second = e.registerFakeTerminal()
      let third = e.registerFakeTerminal()
      discard e.switchToBuffer($second.id.int)
      let origin = e.activeWindow
      discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
      let viewer = e.activeWindow
      require viewer != origin
      e.focusWindow(origin)
      discard e.switchToBuffer($file.id.int)
      e.focusWindow(viewer)
      require e.cycleTerminals(step).isOk
      check e.windowManager.windows == @[origin]
      e.checkOnSession(origin, if step > 0: third else: first)

suite "Terminal tabs - :terms":
  test "it lists the terminals only, the last shown first and the current last":
    let e = createTestEditor()
    let file = e.activeBuffer
    let first = e.registerFakeTerminal()
    let second = e.registerFakeTerminal()
    let third = e.registerFakeTerminal()
    discard e.switchToBuffer($first.id.int)

    proc listed(): seq[BufferId] =
      let spec = PickerSpec(source: some(psTerms))
      e.collectPickerItems(spec).get.items.mapIt(it.target.buffer)

    check listed() == @[third.id, second.id, first.id]
    discard e.switchToBuffer($file.id.int)
    check listed() == @[first.id, third.id, second.id]

  test "Enter goes to the selected terminal, as with :picker terms":
    for command in ["terms", "picker terms"]:
      let e = createTestEditor()
      let file = e.activeBuffer
      let term = e.registerFakeTerminal()
      discard e.switchToBuffer($file.id.int)
      e.runCommand(command)
      require e.state.isPickerOverlay
      check e.state.picker.title == "Terminals"
      discard e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEnter))
      e.checkOnSession(e.activeWindow, term)

  test "a key mapped to it opens it over a running job":
    let e = createTestEditor()
    discard e.registerFakeTerminal()
    require e.keyBindingRegistry.addRuntimeMapping(EditorMode.Terminal, "C-t", "terms") ==
      ""
    discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: "t", modifiers: {kmCtrl}))
    check e.state.isPickerOverlay

  test "without a terminal it says so":
    let e = createTestEditor()
    e.runCommand("terms")
    require e.state.isPickerOverlay
    check e.state.picker.message == "No terminals"

  proc screenText(e: Editor): string =
    ## A frame drawn, as text.
    var screen = newBuffer(120, 40)
    e.render(screen)
    for y in 0 ..< 40:
      for x in 0 ..< 120:
        result.add screen[x, y].symbol
      result.add "\n"

  proc rest(e: Editor) =
    ## The selection stays where a frame found it for `PreviewSettle`.
    discard e.screenText
    e.advancePickerPreview(getMonoTime() + PreviewSettle, onScreen = true)

  test "the preview shows a terminal never browsed as it is now":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    let grid = e.terminalStates[term.id].grid
    grid.processOutput("first output\r\n")
    discard e.switchToBuffer($file.id.int)
    e.runCommand("terms")
    check "first output" notin e.screenText
    e.rest()
    check "first output" in e.screenText

    discard e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEscape))
    if e.state.isPickerOverlay:
      discard e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEscape))
    require not e.state.isPickerOverlay
    grid.processOutput("second output\r\n")
    e.runCommand("terms")
    e.rest()
    check "second output" in e.screenText

  test "the preview follows a terminal that prints":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    let session = e.terminalStates[term.id]
    discard e.switchToBuffer($file.id.int)
    e.runCommand("terms")
    discard e.screenText
    let read = getMonoTime() + PreviewSettle
    e.advancePickerPreview(read, onScreen = true)

    # As pollOutput does.
    session.grid.processOutput("later output\r\n")
    e.advancePickerPreview(read + initDuration(milliseconds = 1), onScreen = true)
    template shown(): TextBuffer =
      e.pickerPreviewView(10).buffer

    check "later output" notin shown.getLine(0)
    e.advancePickerPreview(read + PreviewTerminalInterval, onScreen = true)
    check "later output" in shown.getLine(0)
    # Nothing printed since: nothing is read again.
    let version = shown.contentVersion
    e.advancePickerPreview(read + PreviewTerminalInterval * 3, onScreen = true)
    check shown.contentVersion == version
    # The session's own text is for Terminal-Normal to refresh.
    check term.len == 1
    check term.getLine(0) == ""

  test "the preview starts at the terminal's last rows":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    for i in 0 ..< 200:
      e.terminalStates[term.id].grid.processOutput("row " & $i & ".\r\n")
    discard e.switchToBuffer($file.id.int)
    e.runCommand("terms")
    e.rest()
    let text = e.screenText
    check "row 199." in text
    check "row 0." notin text

  test "the preview leaves a terminal in Terminal-Normal as it is browsed":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    let grid = e.terminalStates[term.id].grid
    grid.processOutput("browsed\r\n")
    discard e.enterNormal()
    discard e.switchToBuffer($file.id.int)
    grid.processOutput("later\r\n")
    e.runCommand("terms")
    e.rest()
    let text = e.screenText
    check "browsed" in text
    check "later" notin text

  test "a preview scrolled before the terminal is read starts from its last rows":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    for i in 0 ..< 200:
      e.terminalStates[term.id].grid.processOutput("row " & $i & ".\r\n")
    discard e.switchToBuffer($file.id.int)
    e.runCommand("terms")
    discard e.screenText
    e.scrollPickerPreview(-3, getMonoTime(), 10)
    let view = e.pickerPreviewView(10)
    check view.topLine == view.buffer.len - 13
    check "row 0." notin e.screenText

  test "a scrolled preview stays on its rows as the scrollback is cut":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    let session = e.terminalStates[term.id]
    session.grid.maxScrollback = 100
    for i in 0 ..< 200:
      session.grid.processOutput("row " & $i & ".\r\n")
    discard e.switchToBuffer($file.id.int)
    e.runCommand("terms")
    e.rest()
    e.scrollPickerPreview(-30, getMonoTime(), 10)
    proc topRow(): string =
      let view = e.pickerPreviewView(10)
      view.buffer.getLine(view.topLine)

    let top = topRow()
    require top.startsWith("row ")

    proc print(count: int, at: MonoTime) =
      for i in 0 ..< count:
        session.grid.processOutput("later " & $i & "\r\n")
      e.advancePickerPreview(at, onScreen = true)

    let later = getMonoTime() + PreviewSettle + PreviewTerminalInterval
    print(5, later)
    check topRow() == top
    # Scrolling on goes from there.
    e.scrollPickerPreview(1, later, 10)
    e.scrollPickerPreview(-1, later, 10)
    print(5, later + PreviewTerminalInterval)
    check topRow() == top
    # Its rows cut, the first ones left show.
    print(300, later + PreviewTerminalInterval * 2)
    check e.pickerPreviewView(10).topLine == 0

  test "the preview of a shorter screen keeps the marks past it":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    let grid = e.terminalStates[term.id].grid
    grid.processOutput("one\r\ntwo\r\nthree")
    discard e.enterNormal()
    e.activeWindow.cursor = BufferPosition(line: 2, column: 0)
    discard e.handleKeyCombo(charKey("m"))
    discard e.handleKeyCombo(charKey("z"))
    let mark = term.namedMarks['z']
    require mark == some(BufferPosition(line: 2, column: 0))
    discard e.handleKeyCombo(charKey("i"))
    discard e.switchToBuffer($file.id.int)

    grid.processOutput("\x1b[?1049h\x1b[Hx")
    e.runCommand("terms")
    e.rest()
    require e.pickerPreviewView(10).buffer.len == 1
    check term.namedMarks['z'] == mark
    grid.processOutput("\x1b[?1049l")
    e.terminalStates[term.id].refreshText()
    check term.getLine(2) == "three"
    check term.namedMarks['z'] == mark

  test "the preview of a shorter screen keeps the bookmarks and folds past it":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    let grid = e.terminalStates[term.id].grid
    grid.processOutput("one\r\ntwo\r\nthree\r\nfour")
    discard e.enterNormal()
    term.toggleBookmark(3)
    require term.foldState.addFold(1, 2, collapsed = true)
    let folds = term.foldState.folds
    discard e.handleKeyCombo(charKey("i"))
    discard e.switchToBuffer($file.id.int)

    grid.processOutput("\x1b[?1049h\x1b[Hx")
    e.runCommand("terms")
    e.rest()
    require e.pickerPreviewView(10).buffer.len == 1
    check term.bookmarks == @[3]
    check term.foldState.folds == folds

  test "a preview scrolled back to the end follows the terminal again":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    let session = e.terminalStates[term.id]
    for i in 0 ..< 200:
      session.grid.processOutput("row " & $i & ".\r\n")
    discard e.switchToBuffer($file.id.int)
    e.runCommand("terms")
    e.rest()
    let later = getMonoTime() + PreviewSettle + PreviewTerminalInterval
    e.scrollPickerPreview(-3, later, 10)
    e.scrollPickerPreview(3, later, 10)
    session.grid.processOutput("later 1\r\nlater 2\r\n")
    e.advancePickerPreview(later, onScreen = true)
    let view = e.pickerPreviewView(10)
    check view.topLine == view.buffer.len - 10
    check view.buffer.getLine(view.buffer.len - 1) == "later 2"

  test "a scrolled preview follows the terminal again once its text shrank":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    let session = e.terminalStates[term.id]
    for i in 0 ..< 30:
      session.grid.processOutput("row " & $i & ".\r\n")
    discard e.switchToBuffer($file.id.int)
    e.runCommand("terms")
    e.rest()
    let later = getMonoTime() + PreviewSettle + PreviewTerminalInterval
    e.scrollPickerPreview(-5, later, 10)
    let before = e.pickerPreviewView(10).buffer.len
    session.grid.processOutput("\e[2J\e[H$ ")
    e.advancePickerPreview(later, onScreen = true)
    e.followPreviewEnd(10)
    var view = e.pickerPreviewView(10)
    require view.buffer.len < before
    check view.topLine == max(0, view.buffer.len - 10)
    for i in 0 ..< 40:
      session.grid.processOutput("later " & $i & "\r\n")
    e.advancePickerPreview(later + PreviewTerminalInterval, onScreen = true)
    view = e.pickerPreviewView(10)
    check view.topLine == view.buffer.len - 10

  test "asking for a taller view keeps the scroll of a preview":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    for i in 0 ..< 200:
      e.terminalStates[term.id].grid.processOutput("row " & $i & ".\r\n")
    discard e.switchToBuffer($file.id.int)
    e.runCommand("terms")
    e.rest()
    e.scrollPickerPreview(-5, getMonoTime(), 10)
    let top = e.pickerPreviewView(10).topLine
    discard e.pickerPreviewView(50)
    check e.pickerPreviewView(10).topLine == top

  test "closing the picker drops the terminal read, and a resume reads it again":
    let e = createTestEditor()
    let file = e.activeBuffer
    let term = e.registerFakeTerminal()
    e.terminalStates[term.id].grid.processOutput("output\r\n")
    discard e.switchToBuffer($file.id.int)
    e.runCommand("terms")
    e.rest()
    require not e.state.picker.preview.terminal.buffer.isNil
    e.state.exitOverlay(okPicker)
    check e.state.lastPicker.preview.terminal.buffer.isNil
    e.runCommand("picker resume")
    require e.state.isPickerOverlay
    e.rest()
    check "output" in e.screenText

  test "from the FileTree sidebar the terminal of the window it serves is last":
    let e = createTestEditor()
    let first = e.registerFakeTerminal()
    let second = e.registerFakeTerminal()
    e.runCommand("b " & $second.id.int)
    e.toggleFileTree(some(getTempDir()), e.activeBuffer)
    require e.focusFileTreeWindow()
    let items = e.collectPickerItems(PickerSpec(source: some(psTerms))).get.items
    check items.mapIt(it.target.buffer) == @[first.id, second.id]
    check "%" in items[1].display

  test "from a lone FileTree sidebar no terminal is the current one":
    let e = createTestEditor()
    let win = e.activeWindow
    let first = e.registerFakeTerminal()
    let second = e.registerFakeTerminal()
    e.toggleFileTree(some(getTempDir()), e.activeBuffer)
    e.focusWindow(win)
    require not e.closeWindow()
    require e.windowManager.windows.len == 1
    require e.activeWindow.isSidebar
    let items = e.collectPickerItems(PickerSpec(source: some(psTerms))).get.items
    check items.mapIt(it.target.buffer) == @[second.id, first.id]
    check items.allIt("%" notin it.display)
    let buffers = e.collectPickerItems(PickerSpec(source: some(psBuffers))).get.items
    check buffers.len == e.buffers.len
    check buffers.allIt("%" notin it.display)

suite "Terminal tabs - jumps":
  let ctrlO = KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl})

  proc onTerminal(): tuple[e: Editor, text, term: TextBuffer] =
    ## One window on a session with three lines of output, after a text buffer.
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    e.terminalStates[termBuf.id].grid.processOutput("one\r\ntwo\r\nthree")
    (e, textBuf, termBuf)

  test "Ctrl-o comes back to where Terminal-Normal was left":
    let (e, text, term) = onTerminal()
    let win = e.activeWindow
    discard e.enterNormal()
    win.cursor = BufferPosition(line: 1, column: 2)

    e.runCommand("b " & $text.id.int)
    check win.tabBufferId == text.id
    # In the session's lines, which the copy shows.
    check e.state.jumpList.list[^1] ==
      JumpPosition(bufferId: term.id, line: 1, column: 2)

    discard e.handleKeyCombo(ctrlO)
    check win.tabBufferId == term.id
    check win.isBrowsingTerminal
    check win.cursor == BufferPosition(line: 1, column: 2)

  test "Ctrl-o onto a running job leaves the cursor to the job, as Vim's terminal_loop":
    let (e, text, term) = onTerminal()
    let win = e.activeWindow
    require win.mode == EditorMode.Terminal
    # Lines in the session's tab buffer too, which the cursor is not to go to.
    discard term.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\n")

    # As a click on the tab line.
    check e.tryActivateBuffer(text.id).isOk
    # The last line of the copy Terminal-Normal would take, as Vim keeps the
    # cursor of a window over a job there.
    check e.state.jumpList.list[^1] == JumpPosition(bufferId: term.id, line: 2)

    discard e.handleKeyCombo(ctrlO)
    check win.tabBufferId == term.id
    check win.mode == EditorMode.Terminal
    check win.cursor == BufferPosition(line: 0, column: 0)

suite "Terminal tabs - closeTerminalBuffer":
  test "Closing the terminal removes its state and falls back to a sibling tab":
    let e = createTestEditor()
    let originalBuf = e.activeWindow.buffer
    let termBuf = registerFakeTerminal(e, "bash")
    let termBufId = termBuf.id

    check e.terminalStates.hasKey(termBufId)
    check e.bufferById(termBufId).isSome

    e.closeTerminalBuffer(termBufId)

    check not e.terminalStates.hasKey(termBufId)
    check e.bufferById(termBufId).isNone
    check e.bufferIndexById(termBufId) == -1
    # Fell back to the file tab that was already in this window.
    check e.activeWindow.buffer == originalBuf
    check e.activeWindow.mode == EditorMode.Normal
    check e.activeWindow.modeState.kind == mskNone

  test "Closing the last terminal in a fresh window spawns a No Name buffer":
    let e = createTestEditor()
    # Wipe the seed buffer so the only tab is the terminal we register next.
    let seed = e.activeWindow.buffer
    let seedIdx = e.bufferIndexById(seed.id)
    if seedIdx >= 0:
      e.deleteBufferAt(seedIdx)

    let termBuf = registerFakeTerminal(e, "htop")
    check e.listedBuffers.mapIt(it.id) == @[termBuf.id]

    e.closeTerminalBuffer(termBuf.id)

    check e.listedBuffers.len == 1
    check e.activeWindow.buffer != nil
    check e.activeWindow.buffer.displayName.isNone
    check e.activeWindow.mode == EditorMode.Normal

  test "Closing a session that took the start buffer lands on a configured blank":
    let e = createFreshEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    check e.buffers.len == 1

    e.closeTerminalBuffer(termBuf.id)

    let blank = e.activeWindow.buffer
    check e.listedBuffers.mapIt(it.id) == @[blank.id]
    check blank.displayName.isNone
    check blank.reservedWords.len == e.config.highlight.reservedWord.len

  test "Closing one terminal leaves siblings intact":
    let e = createTestEditor()
    let t1 = registerFakeTerminal(e, "bash")
    let t2 = registerFakeTerminal(e, "htop")
    let t1Id = t1.id
    let t2Id = t2.id

    check e.terminalStates.hasKey(t1Id)
    check e.terminalStates.hasKey(t2Id)

    e.closeTerminalBuffer(t2Id)

    check e.terminalStates.hasKey(t1Id)
    check not e.terminalStates.hasKey(t2Id)
    check e.bufferById(t1Id).isSome
    check e.bufferById(t2Id).isNone
    # The surviving terminal becomes active and Terminal mode is restored.
    check e.activeWindow.buffer.id == t1Id
    check e.activeWindow.mode == EditorMode.Terminal
    check e.activeWindow.modeState.kind == mskTerminal

suite "Terminal tabs - deleteCurrentBuffer":
  test ":bd! on a Terminal buffer routes through closeTerminalBuffer":
    let e = createTestEditor()
    let originalBuf = e.activeWindow.buffer
    let termBuf = registerFakeTerminal(e, "bash")
    let termBufId = termBuf.id

    check e.deleteCurrentBuffer(force = true).isOk

    # PTY state and buffer registration were torn down.
    check not e.terminalStates.hasKey(termBufId)
    check e.bufferById(termBufId).isNone
    # Active buffer rolled back to the file tab in Normal mode.
    check e.activeWindow.buffer == originalBuf
    check e.activeWindow.mode == EditorMode.Normal

  test ":bd refuses a running job, as Vim's E948":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")

    let deleted = e.deleteCurrentBuffer()

    check deleted.isErr
    check deleted.error == "Job still running (add ! to end the job)"
    check e.terminalStates.hasKey(termBuf.id)
    checkOnSession(e, e.activeWindow, termBuf)

  test ":bd N refuses a running job out of view":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk

    let beeps = e.state.beepCount

    e.runCommand("bd " & $termBuf.id.int)

    check e.state.statusMessage == "Job still running (add ! to end the job)"
    check e.state.beepCount == beeps + 1
    check e.terminalStates.hasKey(termBuf.id)
    check e.activeWindow.tabBufferId == textBuf.id

    e.runCommand("bd! " & $termBuf.id.int)

    check not e.terminalStates.hasKey(termBuf.id)
    check e.bufferById(termBuf.id).isNone

  test "a refused :bd drops the rest of the mapping":
    let e = createFreshEditor()
    let textBuf = e.buffers[0]
    check textBuf.insertText(BufferPosition(line: 0, column: 0), "ab").isOk
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk
    let keys = ": b d Space " & ($termBuf.id.int).mapIt($it).join(" ") & " Enter x"
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q", keys, noremap = true
    ).len == 0

    check e.handleKeyCombo(charKey("Q"))

    check e.state.statusMessage == "Job still running (add ! to end the job)"
    check e.terminalStates.hasKey(termBuf.id)
    check textBuf.getLine(0) == "ab"

  test ":bd closes a session whose job has ended":
    let e = createTestEditor()
    let originalBuf = e.activeWindow.buffer
    let termBuf = registerFakeTerminal(e, "bash")
    e.endJob(termBuf.id)

    check e.deleteCurrentBuffer().isOk

    check not e.terminalStates.hasKey(termBuf.id)
    check e.activeWindow.buffer == originalBuf

suite "Terminal tabs - closing a session closes its windows, as :bd":
  test "a window showing an ended session closes and the focus stays":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    check e.vsplit().isOk
    let textWindow = e.activeWindow
    e.windowManager.activateWindow(
      (e.windowManager.activeWindowIndex + 1) mod e.windowManager.windows.len
    )
    e.syncActiveWindow()
    let termBuf = registerFakeTerminal(e, "bash")
    e.windowManager.activateWindow(e.windowManager.windows.find(textWindow))
    e.syncActiveWindow()
    require e.windowManager.windows.len == 2

    e.closeTerminalBuffer(termBuf.id)

    check not e.terminalStates.hasKey(termBuf.id)
    check e.windowManager.windows.len == 1
    check e.activeWindow == textWindow
    check e.activeWindow.tabBufferId == textBuf.id

  test "closing the active window on it moves the focus as :q does":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    check e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    require e.windowManager.windows.len == 2

    e.closeTerminalBuffer(termBuf.id)

    check e.windowManager.windows.len == 1
    check e.activeWindow.tabBufferId == textBuf.id
    check e.activeWindow.mode == EditorMode.Normal

suite "Terminal tabs - cleanupAllTerminals":
  test "Tears down every live terminal PTY and clears the state map":
    let e = createTestEditor()
    # Two "open" terminals plus the seed file buffer in the active window.
    let t1 = registerFakeTerminal(e, "bash", safeOpenFakeTerminalState())
    let t2 = registerFakeTerminal(e, "htop", safeOpenFakeTerminalState())
    let s1 = e.terminalStates[t1.id]
    let s2 = e.terminalStates[t2.id]
    check not s1.pty.closed
    check not s2.pty.closed
    check e.terminalStates.len == 2

    e.cleanupAllTerminals()

    # cleanup() ran on each session (master fd closed) and the map is empty.
    check s1.pty.closed
    check s2.pty.closed
    check e.terminalStates.len == 0
    # Unlike closeTerminalBuffer, exit-time teardown only releases the PTYs —
    # the buffers themselves are left in place (the editor is exiting anyway).
    check e.bufferIndexById(t1.id) >= 0
    check e.bufferIndexById(t2.id) >= 0

  test "Is a no-op on an editor with no terminals":
    let e = createTestEditor()
    check e.terminalStates.len == 0
    e.cleanupAllTerminals() # must not raise
    check e.terminalStates.len == 0

  test "Is idempotent — a second call after teardown stays safe":
    let e = createTestEditor()
    discard registerFakeTerminal(e, "bash", safeOpenFakeTerminalState())
    e.cleanupAllTerminals()
    check e.terminalStates.len == 0
    e.cleanupAllTerminals() # second call: still safe, still empty
    check e.terminalStates.len == 0

  test "Skips cleanup branches safely for an already-closed PTY":
    # The default fake is pre-closed; cleanupAllTerminals must treat it as a
    # no-op teardown and still clear the map.
    let e = createTestEditor()
    let t = registerFakeTerminal(e, "bash") # pre-closed fake
    let s = e.terminalStates[t.id]
    check s.pty.closed

    e.cleanupAllTerminals()

    check s.pty.closed
    check e.terminalStates.len == 0

proc closeWindowWithCtrlW(e: Editor) =
  check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl}))
  check e.handleKeyCombo(charKey("c"))

proc coverWithViewer(e: Editor) =
  ## An in-place viewer over the active window's tab.
  let bmState = newBufferManagerState()
  bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
  discard e.enterViewerMode(
    mskBufferManager,
    ModeState(kind: mskBufferManager, bufferManager: bmState),
    bmState.createBufferManagerTextBuffer(),
    vpInPlace,
  )
  require e.activeWindow.viewerEntry.isSome

template checkSessionKept(e: Editor, termBuf: TextBuffer) =
  check e.terminalStates.hasKey(termBuf.id)
  check e.bufferById(termBuf.id).isSome
  check e.windowManager.windows.len == 1
  check e.activeWindow.mode != EditorMode.Terminal
  # Back in a window with :b N, as from any buffer a window was closed on.
  require e.tryActivateBuffer(termBuf.id).isOk
  checkOnSession(e, e.activeWindow, termBuf)

suite "Terminal tabs - closing a window keeps its session":
  test ":close! hides the job, where :q! ends it":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    e.runCommand("close!")

    e.checkSessionKept(termBuf)

  test "a forced close that is not a :quit hides the job too":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check e.processResult(HandlerResult(kind: hrCloseWindow, forceClose: true), termBuf)

    e.checkSessionKept(termBuf)

  test "Ctrl-w c in Terminal-Input":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    require e.activeWindow.modeState.terminalSubMode == tsmInput

    e.closeWindowWithCtrlW()

    e.checkSessionKept(termBuf)
    check e.activeWindow.modeState.terminalSubMode == tsmInput

  test "Ctrl-w c in Terminal-Normal":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    e.closeWindowWithCtrlW()

    e.checkSessionKept(termBuf)

  test ":q":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    e.runCommand("q")

    e.checkSessionKept(termBuf)

  test "another window on the session stays live":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (other, closing) = e.twoWindowsOnSession(textBuf, termBuf)
    require e.activeWindow == closing

    e.closeWindowWithCtrlW()

    check e.windowManager.windows == @[other]
    checkOnSession(e, other, termBuf)
    check other.modeState.terminalSubMode == tsmInput

  test "an ended session goes with its last window":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    e.terminalStates[termBuf.id].exitCode = some(0)

    e.closeWindowWithCtrlW()

    check not e.terminalStates.hasKey(termBuf.id)
    check e.bufferById(termBuf.id).isNone
    check e.windowManager.windows.len == 1
    check e.activeWindow.mode != EditorMode.Terminal

  test "an ended session another window shows stays":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (other, _) = e.twoWindowsOnSession(textBuf, termBuf)
    e.terminalStates[termBuf.id].exitCode = some(0)

    e.closeWindowWithCtrlW()

    check e.windowManager.windows == @[other]
    checkOnSession(e, other, termBuf)

  test ":q! ends a running session":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    e.runCommand("q!")

    check not e.terminalStates.hasKey(termBuf.id)
    check e.bufferById(termBuf.id).isNone
    check e.windowManager.windows.len == 1

  test ":q! leaves a running session a viewer covers":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    e.coverWithViewer()

    e.runCommand("q!")

    check e.windowManager.windows.len == 1
    check e.terminalStates.hasKey(termBuf.id)
    check e.bufferById(termBuf.id).isSome

  test ":q! leaves a session another window shows":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (other, _) = e.twoWindowsOnSession(textBuf, termBuf)
    discard e.enterNormal()

    e.runCommand("q!")

    check e.windowManager.windows == @[other]
    checkOnSession(e, other, termBuf)

  test ":only takes an ended session with the windows it closes":
    let e = createTestEditor()
    let fileWin = e.activeWindow
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    e.terminalStates[termBuf.id].exitCode = some(0)
    e.focusWindow(fileWin)

    e.runCommand("only")

    check e.windowManager.windows == @[fileWin]
    check not e.terminalStates.hasKey(termBuf.id)
    check e.bufferById(termBuf.id).isNone

  test ":only leaves a running session in the background":
    let e = createTestEditor()
    let fileWin = e.activeWindow
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    e.focusWindow(fileWin)

    e.runCommand("only")

    e.checkSessionKept(termBuf)

suite "Terminal tabs - tab pages":
  for command in ["tabclose 2", "tabonly"]:
    test ":" & command & " takes an ended session and leaves a running one":
      for ended in [true, false]:
        let e = createTestEditor()
        let fileWin = e.activeWindow
        require e.newTabPage().isOk
        let termBuf = registerFakeTerminal(e, "bash")
        if ended:
          e.endJob(termBuf.id)
        require e.goToWindow(fileWin)

        e.runCommand(command)

        check e.tabPages.len == 1
        check e.activeWindow == fileWin
        check e.terminalStates.hasKey(termBuf.id) == not ended
        check e.bufferById(termBuf.id).isSome == not ended

  test ":tabclose leaves the session the current tab page shows":
    let e = createTestEditor()
    let fileWin = e.activeWindow
    require e.newTabPage().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    e.runCommand("tabclose")

    check e.tabPages.len == 1
    check e.activeWindow == fileWin
    check e.state.mode == EditorMode.Normal
    check e.terminalStates.hasKey(termBuf.id)

  test "Ctrl-w g t goes from a running job, and coming back resumes it":
    let e = createTestEditor()
    let fileWin = e.activeWindow
    require e.newTabPage().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    let termWin = e.activeWindow
    for key in ["C-w", "g", "t"]:
      discard e.handleKeyCombo(parseKeyCombo(key).get)
    check e.activeWindow == fileWin
    check e.state.mode == EditorMode.Normal
    for key in ["g", "t"]:
      discard e.handleKeyCombo(parseKeyCombo(key).get)
    check e.activeWindow == termWin
    e.checkOnSession(termWin, termBuf)
    check e.state.mode == EditorMode.Terminal

  test "Ctrl-w T moves a running job's window":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    let termWin = e.activeWindow
    for key in ["C-w", "T"]:
      discard e.handleKeyCombo(parseKeyCombo(key).get)
    check e.tabPages.len == 2
    check e.activeWindow == termWin
    e.checkOnSession(termWin, termBuf)
    check e.state.mode == EditorMode.Terminal

proc quits(e: Editor, command: string): bool =
  ## Whether the Command line `command` ends the editor.
  discard e.handleKeyCombo(charKey(":"))
  for ch in command:
    discard e.handleKeyCombo(charKey($ch))
  not e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEnter))

proc canRestart(e: Editor) =
  ## As the moe frontend, which can start moe again.
  e.state.restartBlocker = proc(): string =
    ""

proc hiddenJob(e: Editor): TextBuffer =
  ## A running session behind the buffer the last window shows.
  let fileBuf = e.activeBuffer
  result = registerFakeTerminal(e, "bash")
  require e.tryActivateBuffer(fileBuf.id).isOk
  require e.activeWindow.mode == EditorMode.Normal

const
  JobRunning = "Job still running in buffer \"[Terminal: bash]\""
  QuitHint = " (use :qa! to end it)"
  InputQuitHint = " (use Ctrl-\\ Ctrl-n, then :qa! to end it)"

proc editedFile(e: Editor, dir: string): tuple[path: string, buffer: TextBuffer] =
  ## `dir`/a.txt holding "orig", opened and edited to "A:orig".
  result.path = dir / "a.txt"
  writeFile(result.path, "orig\n")
  require e.loadFile(result.path).isOk
  result.buffer = e.activeBuffer
  check result.buffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk

template checkRefusedShowing(e: Editor, termBuf: TextBuffer, hint: string, wrote = "") =
  check e.state.statusMessage == wrote & JobRunning & hint
  check e.terminalStates.hasKey(termBuf.id)
  checkOnSession(e, e.activeWindow, termBuf)

suite "Terminal tabs - a running job keeps the editor open":
  for command in ["q", "qa", "x", "x!", "q!", "restart"]:
    test ":" & command & " is refused and shows the job":
      let e = createTestEditor()
      e.canRestart()
      let termBuf = e.hiddenJob()

      check not e.quits(command)

      # The hint names the command that does what was asked.
      let hint =
        if command == "restart":
          " (use Ctrl-\\ Ctrl-n, then :restart! to end it)"
        else:
          InputQuitHint
      e.checkRefusedShowing(termBuf, hint)
      check not e.state.restartRequested

  test "Ctrl-w c on the last window is refused, not going to the job":
    let e = createTestEditor()
    let termBuf = e.hiddenJob()
    let shown = e.activeBuffer

    e.closeWindowWithCtrlW()

    check e.windowManager.windows.len == 1
    check e.activeBuffer == shown
    check e.activeBuffer != termBuf
    check e.state.statusMessage == "E444: Cannot close last window"

  test "ZQ is refused":
    let e = createTestEditor()
    let termBuf = e.hiddenJob()

    check e.handleKeyCombo(charKey("Z"))
    check e.handleKeyCombo(charKey("Q"))

    e.checkRefusedShowing(termBuf, InputQuitHint)

  test "ZQ on the window the job runs in ends it":
    let e = createTestEditor()
    discard registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    e.state.statusMessage = ""

    check e.handleKeyCombo(charKey("Z"))
    check not e.handleKeyCombo(charKey("Q"))
    check e.state.statusMessage == ""

  test "ZQ in a split ends the job its window shows":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check e.handleKeyCombo(charKey("Z"))
    check e.handleKeyCombo(charKey("Q"))

    check e.windowManager.windows.len == 1
    check not e.terminalStates.hasKey(termBuf.id)

  for command in ["x!", "x", "wq!", "wq"]:
    test ":" & command & " in a split is refused on the job its window shows":
      let e = createTestEditor()
      require e.vsplit().isOk
      let termBuf = registerFakeTerminal(e, "bash")
      discard e.enterNormal()

      check not e.quits(command)

      check e.state.statusMessage == JobRunning & " (use :q! to end it)"
      check e.windowManager.windows.len == 2
      check e.terminalStates.hasKey(termBuf.id)

  test ":wq {file} in a split writes the job's output and closes the window":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    let path = dir / "out.txt"

    check not e.quits("wq " & path)

    check fileExists(path)
    check e.windowManager.windows.len == 1
    check e.terminalStates.hasKey(termBuf.id)

  test ":x {file} in a split writes the job's output, as a running job counts as changed":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    let path = dir / "out.txt"

    check not e.quits("x " & path)

    check fileExists(path)
    check e.windowManager.windows.len == 1
    check e.terminalStates.hasKey(termBuf.id)

  test ":wq where another window shows the job names :bd!, as :q! leaves it running":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    require e.vsplit().isOk
    discard e.enterNormal()

    check not e.quits("wq")

    check e.state.statusMessage == JobRunning & " (use :bd! to end it)"
    check e.windowManager.windows.len == 2
    check e.terminalStates.hasKey(termBuf.id)

  test "ZQ ends the job beside a split Help viewer opened from its window":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    let termWin = e.activeWindow
    check e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    require e.windowManager.windows.len == 3
    e.focusWindow(e.windowManager.windows.find(termWin))
    require e.activeWindow == termWin

    check e.handleKeyCombo(charKey("Z"))
    check e.handleKeyCombo(charKey("Q"))

    # The Help split only copied the window's tab; it does not keep the job.
    check e.windowManager.windows.len == 2
    check not e.terminalStates.hasKey(termBuf.id)

  test ":wq! {file} in a split writes the job's output and keeps the job":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    let path = dir / "out.txt"
    writeFile(path, "old\n")

    check not e.quits("wq! " & path)

    check readFile(path) != "old\n"
    check e.windowManager.windows.len == 1
    check e.terminalStates.hasKey(termBuf.id)

  test ":wq! {file} on the last window writes, then is refused for the job it shows":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    let path = dir / "out.txt"
    writeFile(path, "old\n")

    check not e.quits("wq! " & path)

    check readFile(path) != "old\n"
    check e.terminalStates.hasKey(termBuf.id)
    check e.state.statusMessage.startsWith("Saved a copy: " & path & "; " & JobRunning)

  test "ZZ in a split is refused on the job its window shows":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check e.handleKeyCombo(charKey("Z"))
    check e.handleKeyCombo(charKey("Z"))

    check e.state.statusMessage == JobRunning & " (use :q! to end it)"
    check e.windowManager.windows.len == 2
    check e.terminalStates.hasKey(termBuf.id)

  test "a quit-force key in a split is refused for the job":
    let e = createTestEditor()
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Terminal, "C-q", "quit-force"
    ) == ""
    require e.vsplit().isOk
    let termBuf = registerFakeTerminal(e, "bash")

    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "q", modifiers: {kmCtrl}))

    e.checkRefusedShowing(termBuf, InputQuitHint)
    check e.windowManager.windows.len == 2

  test ":q on the window the job runs in is refused":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check not e.quits("q")

    check e.state.statusMessage == JobRunning & QuitHint
    checkOnSession(e, e.activeWindow, termBuf)

  test ":q! on the window the job runs in ends it":
    let e = createTestEditor()
    discard registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check e.quits("q!")

  test ":q! on the last window refuses for the job a viewer covers":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    e.coverWithViewer()

    check not e.quits("q!")

    check e.state.statusMessage.startsWith(JobRunning)
    check e.terminalStates.hasKey(termBuf.id)
    checkOnSession(e, e.activeWindow, termBuf)

  test ":q on the last window stays on the job it shows over a hidden change, as Vim":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    let edited = e.editedFile(dir).buffer
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check not e.quits("q")

    check e.state.statusMessage.startsWith(JobRunning)
    checkOnSession(e, e.activeWindow, termBuf)
    check edited.isModified

  test ":q! on the last window ends the job it shows and goes to a hidden change, as Vim":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    let edited = e.editedFile(dir).buffer
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check not e.quits("q!")

    check e.state.statusMessage.startsWith("No write since last change for buffer")
    check e.activeBuffer == edited
    check edited.isModified
    check not e.terminalStates.hasKey(termBuf.id)

  for jobFirst in [true, false]:
    test ":q on the last window goes to the first by number of a hidden job and change (job first: " &
      $jobFirst & ")":
      let dir = createTempDir("moe_quit_job", "")
      defer:
        removeDir(dir)
      let e = createTestEditor()
      let start = e.activeBuffer
      var termBuf: TextBuffer
      if jobFirst:
        termBuf = registerFakeTerminal(e, "bash")
        require e.tryActivateBuffer(start.id).isOk
      writeFile(dir / "b.txt", "b\n")
      e.runCommand("e " & dir / "b.txt")
      let edited = e.activeBuffer
      require edited != start
      check edited.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
      if not jobFirst:
        termBuf = registerFakeTerminal(e, "bash")
      require e.tryActivateBuffer(start.id).isOk
      require e.activeWindow.mode == EditorMode.Normal

      check not e.quits("q")

      if jobFirst:
        check e.state.statusMessage.startsWith(JobRunning)
        checkOnSession(e, e.activeWindow, termBuf)
      else:
        check e.state.statusMessage.startsWith("No write since last change for buffer")
        check e.activeBuffer == edited

  test ":q on the last window leaves an ended session for a hidden change, which closes it":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    let edited = e.editedFile(dir).buffer
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    e.endJob(termBuf.id)

    check not e.quits("q")

    check e.state.statusMessage.startsWith("No write since last change for buffer")
    check e.activeBuffer == edited
    check not e.terminalStates.hasKey(termBuf.id)

  test ":q! refused over a hidden job says it discarded the window's changes":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    let (path, edited) = e.editedFile(dir)
    let termBuf = e.hiddenJob()

    check not e.quits("q!")

    let lines = e.state.statusMessage.splitLines
    check lines.len == 2
    check lines[0].startsWith(JobRunning)
    check lines[1] == "Discarded changes to \"" & path & "\""
    checkOnSession(e, e.activeWindow, termBuf)
    check not edited.isModified

  test ":q! refused over a hidden change says it ended the job the window showed":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    discard e.editedFile(dir)
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check not e.quits("q!")

    check e.state.statusMessage.splitLines[^1] == "Ended the job in \"[Terminal: bash]\""
    check not e.terminalStates.hasKey(termBuf.id)

  test ":q! still refuses for a job another session runs":
    let e = createTestEditor()
    let hidden = registerFakeTerminal(e, "bash")
    discard registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check not e.quits("q!")

    check e.state.statusMessage.splitLines ==
      @[
        "Job still running in buffer \"[Terminal: bash]\"" & InputQuitHint,
        "Ended the job in \"[Terminal: bash (1)]\"",
      ]
    check e.activeWindow.tabBufferId == hidden.id

  for command in ["qa!", "wqa!", "cq", "restart!"]:
    test ":" & command & " ends the job":
      let e = createTestEditor()
      e.canRestart()
      discard e.hiddenJob()

      check e.quits(command)
      check e.state.restartRequested == (command == "restart!")

  test ":wqa writes, then is refused without showing the job":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    let (path, fileBuf) = e.editedFile(dir)
    discard e.hiddenJob()

    check not e.quits("wqa")

    check e.state.statusMessage == "Saved: " & path & "; " & JobRunning & QuitHint
    check e.activeWindow.tabBufferId == fileBuf.id
    check readFile(path) == "A:orig\n"
    check not fileBuf.isModified

  for command in ["wq", "wq!", "x"]:
    test ":" & command & " writes, then is refused and shows the job":
      let dir = createTempDir("moe_quit_job", "")
      defer:
        removeDir(dir)
      let e = createTestEditor()
      let (path, fileBuf) = e.editedFile(dir)
      let termBuf = e.hiddenJob()

      check not e.quits(command)

      e.checkRefusedShowing(termBuf, InputQuitHint, "Saved: " & path & "; ")
      check readFile(path) == "A:orig\n"
      check not fileBuf.isModified

  test ":wq after Ctrl-o writes, then shows the job without a typing group left open":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    let (path, fileBuf) = e.editedFile(dir)
    let termBuf = e.hiddenJob()
    check e.handleKeyCombo(charKey("i"))
    check e.handleKeyCombo(charKey("B"))
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl}))

    check not e.quits("wq")

    e.checkRefusedShowing(termBuf, InputQuitHint, "Saved: " & path & "; ")
    check readFile(path) == "BA:orig\n"
    check not fileBuf.inTransaction
    check not fileBuf.isModified

  test ":wq on the last window showing a job names :q!, which ends it, while another job runs":
    let e = createTestEditor()
    discard registerFakeTerminal(e, "bash")
    discard registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check not e.quits("wq")

    check e.state.statusMessage.endsWith(" (use :q! to end it)")

  test "ZZ writes, then is refused and shows the job":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    let (path, _) = e.editedFile(dir)
    let termBuf = e.hiddenJob()

    check e.handleKeyCombo(charKey("Z"))
    check e.handleKeyCombo(charKey("Z"))

    e.checkRefusedShowing(termBuf, InputQuitHint, "Saved: " & path & "; ")
    check readFile(path) == "A:orig\n"

  for command in ["wq", "x"]:
    test ":" & command & " in a split closes the window and keeps the job":
      let dir = createTempDir("moe_quit_job", "")
      defer:
        removeDir(dir)
      let e = createTestEditor()
      let (path, _) = e.editedFile(dir)
      let termBuf = e.hiddenJob()
      require e.vsplit().isOk

      check not e.quits(command)

      check e.windowManager.windows.len == 1
      check readFile(path) == "A:orig\n"
      check e.terminalStates.hasKey(termBuf.id)

  test ":wq in Config on the last window saves and leaves the viewer, as :q there":
    withTempHome(tmpDir):
      let e = createTestEditor()
      let termBuf = e.hiddenJob()
      let fileWin = e.activeWindow
      check e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
      let configWin = e.activeWindow
      e.focusWindow(e.windowManager.windows.find(fileWin))
      require not e.closeWindow()
      require e.activeWindow == configWin
      require e.state.mode == EditorMode.Config

      check not e.quits("wq")

      check e.state.statusMessage.startsWith("Config saved: ")
      check fileExists(e.state.timing.configSources.configFilePath)
      check e.state.mode != EditorMode.Config
      check e.terminalStates.hasKey(termBuf.id)

  test ":wq refused starts the build a :w would":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    defer:
      discard e.jobLanes.stopAll()
    e.config.buildOnSave.enable = true
    e.config.buildOnSave.command = some("true")
    let (path, _) = e.editedFile(dir)
    let termBuf = e.hiddenJob()

    check not e.quits("wq")

    check toSeq(e.jobLanes.jobs).anyIt(it.label == "Build" and it.path == path)
    e.checkRefusedShowing(termBuf, InputQuitHint, "Saved: " & path & "; ")

  test "a modified buffer is reported before the job":
    let e = createTestEditor()
    let fileBuf = e.activeBuffer
    check fileBuf.insertText(BufferPosition(line: 0, column: 0), "edit").isOk
    discard e.hiddenJob()

    check not e.quits("qa")

    check e.state.statusMessage.startsWith("No write since last change")
    check e.activeWindow.tabBufferId == fileBuf.id

  test "an ended job does not hold the quit":
    let e = createTestEditor()
    let termBuf = e.hiddenJob()
    e.terminalStates[termBuf.id].exitCode = some(0)

    check e.quits("q")

  test "the job another window shows is gone to, before a hidden one":
    let e = createTestEditor()
    let fileBuf = e.activeBuffer
    discard registerFakeTerminal(e, "top")
    require e.tryActivateBuffer(fileBuf.id).isOk
    require e.vsplit().isOk
    let fileWin = e.activeWindow
    let termWin = e.windowManager.windows.filterIt(it != fileWin)[0]
    e.focusWindow(termWin)
    let termBuf = registerFakeTerminal(e, "bash")
    e.focusWindow(fileWin)

    check not e.quits("qa")

    check e.activeWindow == termWin
    check fileWin.tabBufferId == fileBuf.id
    e.checkRefusedShowing(termBuf, InputQuitHint)

  test "a job a viewer covers waits behind one on screen":
    let e = createTestEditor()
    require e.vsplit().isOk
    let coveredWin = e.activeWindow
    let termWin = e.windowManager.windows.filterIt(it != coveredWin)[0]
    e.focusWindow(termWin)
    let termBuf = registerFakeTerminal(e, "bash")
    e.focusWindow(coveredWin)
    discard registerFakeTerminal(e, "top")
    discard e.enterNormal()
    e.coverWithViewer()

    check not e.quits("qa")

    check e.activeWindow == termWin
    e.checkRefusedShowing(termBuf, InputQuitHint)
    check coveredWin.viewerEntry.isSome

  test "a job the file tree cannot show is still named":
    let e = createTestEditor()
    discard e.hiddenJob()
    e.toggleFileTree(none(string), e.activeBuffer)
    require e.focusFileTreeWindow()
    let tree = e.activeWindow

    check not e.quits("qa")

    check e.activeWindow == tree
    check e.state.statusMessage ==
      JobRunning & QuitHint & "; E1513: Cannot switch buffer in the file tree"

  test "a refused quit stops the repeats of @:":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    discard e.editedFile(dir)
    discard e.hiddenJob()
    check not e.quits("wqa")
    let beeps = e.state.beepCount

    for key in "3@:":
      check e.handleKeyCombo(charKey($key))

    check e.state.beepCount == beeps + 1

  test "a refused quit drops the rest of the mapping":
    let dir = createTempDir("moe_quit_job", "")
    defer:
      removeDir(dir)
    let e = createTestEditor()
    let (path, fileBuf) = e.editedFile(dir)
    discard e.hiddenJob()
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q", ": w q a Enter x", noremap = true
    ).len == 0

    check e.handleKeyCombo(charKey("Q"))

    check e.state.statusMessage == "Saved: " & path & "; " & JobRunning & QuitHint
    check fileBuf.getLine(0) == "A:orig"

proc browsing(e: Editor, output: string): tuple[termBuf, snapshot: TextBuffer] =
  ## Terminal-Normal over a screen `output` drew.
  let state = fakeTerminalState()
  state.grid.processOutput(output)
  let termBuf = registerFakeTerminal(e, "bash", state)
  (termBuf, e.enterNormal())

proc press(e: Editor, keys: string) =
  for ch in keys:
    discard e.handleKeyCombo(charKey($ch))

proc pressEscape(e: Editor) =
  discard e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEscape))

suite "Terminal tabs - Terminal-Normal is Normal mode over the snapshot":
  test "the tab line marks the session's tab":
    # The snapshot is the session's own view, as Vim's Terminal-Normal is the
    # terminal buffer.
    let e = createTestEditor()
    let (termBuf, snapshot) = e.browsing("one")
    require e.activeWindow.buffer == snapshot

    check e.tabLineCurrent == some(termBuf.id)
    check e.tabLineCenter == some(termBuf.id)

  test "motions run on the snapshot":
    let e = createTestEditor()
    let (termBuf, _) = e.browsing("one\r\ntwo\r\nthree")
    let win = e.activeWindow
    check win.cursor.line == 2

    e.press("k")
    check win.cursor.line == 1
    e.press("gg")
    check win.cursor.line == 0
    e.press("G$")
    check win.cursor == BufferPosition(line: 2, column: 4)
    e.checkOnSession(win, termBuf)

  test "motions follow the snapshot back after a look at the shell":
    let e = createTestEditor()
    let (_, _) = e.browsing("one\r\ntwo\r\nthree")
    e.press("i")
    e.activeWindow.modeState.terminal.grid.processOutput("\r\nfour\r\nfive")
    discard e.enterNormal()

    e.press("gg")
    e.press("4j")
    check e.activeWindow.cursor.line == 4

  test "a key inside a command is the command's":
    let e = createTestEditor()
    let (termBuf, _) = e.browsing("foo bar")
    let win = e.activeWindow

    e.press("0fa")
    check win.cursor.column == 5
    e.press("yiw")
    e.press("2l")
    e.checkOnSession(win, termBuf)
    check win.modeState.terminalSubMode == tsmNormal

  test "the window is in Normal mode, and back in Terminal on the job":
    let e = createTestEditor()
    let (termBuf, _) = e.browsing("foo")
    let win = e.activeWindow

    check win.mode == EditorMode.Normal
    check win.shownMode == EditorMode.Terminal
    e.press("v")
    check win.shownMode == EditorMode.Visual
    e.pressEscape()
    e.press("i")
    check win.mode == EditorMode.Terminal
    e.checkOnSession(win, termBuf)

  test "every way into Insert goes back to the job, with a count or from Visual":
    for keys in ["i", "a", "I", "A", "3i", "2A", "vI", "vA", "VI", "VA"]:
      let e = createTestEditor()
      let (termBuf, _) = e.browsing("foo bar")
      let win = e.activeWindow

      e.press(keys)

      checkpoint(keys)
      check win.modeState.terminalSubMode == tsmInput
      e.checkOnSession(win, termBuf)

  test "over an ended session Insert is refused and the output stays":
    for keys in ["i", "a", "A", "I", "3i", "yA", "vI", "vA", "."]:
      let e = createTestEditor()
      e.press("ix")
      e.pressEscape()
      let (termBuf, _) = e.browsing("foo")
      let win = e.activeWindow
      win.modeState.terminal.exitCode = some(0)

      e.press(keys)

      checkpoint(keys)
      check win.isBrowsingTerminal
      e.pressEscape()
      e.checkOnSession(win, termBuf)

  test "marks and the last Visual area stay across a look at the job":
    let e = createTestEditor()
    discard e.browsing("one\r\ntwo\r\nthree")
    e.press("ggmavl")
    e.pressEscape()
    let win = e.activeWindow

    e.press("i")
    discard e.enterNormal()
    require win.cursor.line == 2

    e.press("'a")
    check win.cursor.line == 0
    e.press("Ggv")
    check e.state.mode == EditorMode.Visual
    check win.cursor.line == 0

  test "a mark past a shorter snapshot goes":
    let e = createTestEditor()
    let (_, _) = e.browsing("one\r\ntwo\r\nthree")
    e.press("mz")
    let win = e.activeWindow
    e.press("i")
    win.modeState.terminal.grid.processOutput("\x1b[?1049h\x1b[Hx")

    let snapshot = e.enterNormal()

    check snapshot.len == 1
    check snapshot.namedMarks['z'].isNone

  test "an underlined blank shows":
    let e = createTestEditor()
    let (_, snapshot) = e.browsing("a\x1b[4m  \x1b[0m\r\n\x1b[9m \x1b[0m")

    check snapshot.getLine(0) == "a  "
    check snapshot.getLine(1) == " "

  test "the block Visual A and I go back to the job too":
    for key in ["A", "I"]:
      let e = createTestEditor()
      discard e.browsing("foo bar")

      discard
        e.handleKeyCombo(KeyCombo(isSpecial: false, char: "v", modifiers: {kmCtrl}))
      require e.state.mode == EditorMode.VisualBlock
      e.press(key)

      check e.activeWindow.modeState.terminalSubMode == tsmInput

  test "after an operator I and A go back to the job, i and a are text objects":
    for keys in ["yA", "yI", "dA", "2yA"]:
      let e = createTestEditor()
      discard e.browsing("foo bar")

      e.press(keys)

      checkpoint(keys)
      check e.activeWindow.modeState.terminalSubMode == tsmInput
      check e.state.pendingInput.pendingOperator.isNone

    let e = createTestEditor()
    discard e.browsing("foo bar")
    e.press("0yiw")
    check e.activeWindow.modeState.terminalSubMode == tsmNormal
    check e.state.mode == EditorMode.Normal

  test "an edit operator takes its keys whole and is refused at the end":
    for keys in ["diw", "ciw", "da(", "gUiw", ">ip", "dd", "cc", "dw", "d2j"]:
      let e = createTestEditor()
      let (termBuf, snapshot) = e.browsing("foo (bar)\r\nbaz\r\nend")
      let win = e.activeWindow
      win.cursor = BufferPosition(line: 0, column: 5)

      e.press(keys)

      checkpoint(keys)
      e.checkOnSession(win, termBuf)
      check win.modeState.terminalSubMode == tsmNormal
      check e.state.pendingInput.pendingOperator.isNone
      check snapshot.getLine(0) == "foo (bar)"
      check snapshot.len == 3

  test "an operator waiting is refused only after its keys, and a search is its operand":
    let e = createTestEditor()
    let (_, snapshot) = e.browsing("foo bar")
    e.press("0d")
    check e.state.pendingInput.pendingOperator.isSome
    check e.state.statusMessage != "Buffer is read-only"

    e.press("/bar")
    check e.state.hasOverlay
    discard e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEnter))

    check snapshot.getLine(0) == "foo bar"
    check e.state.statusMessage == "Buffer is read-only"
    check e.state.pendingInput.pendingOperator.isNone

  test "Ctrl-\\ Ctrl-N ends an operator without a failure":
    let e = createTestEditor()
    discard e.browsing("foo")

    e.press("d")
    discard e.enterNormal()

    check e.state.pendingInput.pendingOperator.isNone
    check e.state.beepCount == 0

  test "Ctrl-\\ Ctrl-N ends Visual over the snapshot":
    let e = createTestEditor()
    discard e.browsing("foo")
    e.press("v")

    discard e.enterNormal()

    check e.state.mode == EditorMode.Normal
    check e.activeWindow.modeState.terminalSubMode == tsmNormal
    check e.state.beepCount == 0

  test "Ctrl-\\ Ctrl-N again is no failure, in a macro either":
    let e = createTestEditor()
    let (_, _) = e.browsing("one\r\ntwo\r\nthree")
    let win = e.activeWindow

    discard e.enterNormal()
    check e.state.beepCount == 0
    check win.modeState.terminalSubMode == tsmNormal

    e.press("qa")
    discard e.enterNormal()
    e.press("ggqG")
    check win.cursor.line == 2

    e.press("@a")
    check win.cursor.line == 0

    e.runCommand("nnoremap X C-\\ C-n G")
    e.press("X")
    check win.cursor.line == 2

  test "a Visual binding that switches to Insert goes back to the job":
    let e = createTestEditor()
    discard e.browsing("foo")
    let cmd =
      Command(name: "to-insert", kind: ctModeSwitch, targetMode: EditorMode.Insert)
    check e.state.goesToTerminalJob(cmd)
    e.press("v")
    check e.state.goesToTerminalJob(cmd)

  test "Normal mode mappings apply":
    let e = createTestEditor()
    let (_, _) = e.browsing("one\r\ntwo\r\nthree")
    e.runCommand("nnoremap X gg")

    e.press("X")

    check e.activeWindow.cursor.line == 0

  test "q records a macro while the job runs":
    let e = createTestEditor()
    let (termBuf, _) = e.browsing("one\r\ntwo\r\nthree")
    let win = e.activeWindow

    e.press("qakq")
    e.checkOnSession(win, termBuf)
    check win.modeState.terminalSubMode == tsmNormal
    check win.cursor.line == 1

    e.press("@a")
    check win.cursor.line == 0

  test "q closes the window of a session that has ended":
    let e = createTestEditor()
    let (_, _) = e.browsing("foo")
    let win = e.activeWindow
    win.modeState.terminal.exitCode = some(0)

    # Only as a command's first key.
    e.press("fq")
    check win.modeState.kind == mskTerminal
    e.press("dq")
    check win.modeState.kind == mskTerminal

    e.press("q")
    check win.modeState.kind == mskNone

  test "forced Insert leaves it alone":
    let e = createTestEditor()
    e.config.standard.forceInsertMode = true
    let (termBuf, _) = e.browsing("foo")

    e.checkOnSession(e.activeWindow, termBuf)
    check e.state.mode == EditorMode.Normal

    e.press("vl")
    e.pressEscape()
    e.checkOnSession(e.activeWindow, termBuf)
    check e.state.mode == EditorMode.Normal

  test "the wheel and a click work as in Visual over it":
    let e = createTestEditor()
    var output = "x"
    for _ in 0 ..< 100:
      output.add("\r\nx")
    discard e.browsing(output)
    let win = e.activeWindow
    let top = win.viewport.topLine
    e.config.standard.mouse = true

    check e.handleScrollInput(initScrollInput(1, 1, -3)).handled
    check win.viewport.topLine == top - 3

    let before = win.cursor
    check e.handlePointerInput(initPointerInput(2, 0))
    check win.cursor != before
    check win.modeState.terminalSubMode == tsmNormal

  test ". of typed text goes back to the job and sends nothing":
    let e = createTestEditor()
    e.press("ix")
    e.pressEscape()
    let (termBuf, snapshot) = e.browsing("foo")

    e.press(".")

    check snapshot == termBuf
    check termBuf.getLine(0) == "foo"
    check e.state.mode == EditorMode.Terminal
    check e.activeWindow.modeState.terminalSubMode == tsmInput

  test "leaving Visual returns to the session without opening another":
    let e = createTestEditor()
    let (termBuf, _) = e.browsing("foo bar")
    let win = e.activeWindow

    e.press("0vl")
    check win.mode == EditorMode.Visual
    e.pressEscape()
    e.checkOnSession(win, termBuf)
    check win.modeState.terminalSubMode == tsmNormal

    e.press("vy")
    e.checkOnSession(win, termBuf)
    check win.modeState.terminalSubMode == tsmNormal
    check e.terminalStates.len == 1

  test "edits are refused and stay on the session":
    let e = createTestEditor()
    let (termBuf, snapshot) = e.browsing("foo\r\nbar")
    let win = e.activeWindow

    e.press("dd")
    e.press("x")
    e.press("o")
    e.press("R")
    e.pressEscape()
    e.press("Vd")
    e.pressEscape()

    check snapshot.getLine(0) == "foo"
    check snapshot.len == 2
    e.checkOnSession(win, termBuf)
    check win.modeState.terminalSubMode == tsmNormal

  test "a window moved to a text tab from Visual leaves the session":
    let e = createTestEditor()
    let textBuf = e.activeBuffer()
    let (_, _) = e.browsing("foo")
    let win = e.activeWindow

    e.press("v")
    discard e.moveWindowToTab(win, textBuf)

    check win.mode == EditorMode.Normal
    check win.modeState.kind == mskNone
    check win.buffer == textBuf

  test "a window in Visual keeps its say in the PTY size":
    let e = createTestEditor()
    let (termBuf, _) = e.browsing("foo")

    e.press("v")

    check e.minimumTerminalAreaDimensions(termBuf.id).isSome

  test "the cursor shows though the program had hidden it":
    let e = createTestEditor()
    let (_, _) = e.browsing("foo")
    e.state.cursorVisible = false

    var buffer = newBuffer(80, 24)
    buffer.area = Rect(x: 0, y: 0, width: 80, height: 24)
    e.advanceLayoutForFrame(buffer)
    e.renderSplitView(buffer)

    check e.state.cursorVisible

suite "Terminal tabs - the snapshot draws like the screen":
  test "no line numbers":
    let e = createTestEditor()
    let (_, snapshot) = e.browsing("foo")

    check calculateLineNumOffset(snapshot, true) == 0

  test "colors and attributes stay on their characters":
    let e = createTestEditor()
    let (_, snapshot) = e.browsing("\x1b[31mred\x1b[0m \x1b[1;42mgo\x1b[0m")
    let hl = snapshot.highlight

    check hl.literalStyleAt(0, 0).fg == ColorValue(kind: Indexed256, indexed256: 1'u8)
    check hl.literalStyleAt(0, 3).fg.kind == Default
    check hl.getSegmentBg(0, 4) == some(ColorValue(kind: Indexed256, indexed256: 2'u8))
    check StyleModifier.Bold in hl.getSegmentModifiers(0, 4)
    check StyleModifier.Bold notin hl.getSegmentModifiers(0, 0)

  test "painted blanks are text, in their colors":
    let e = createTestEditor()
    let (_, snapshot) = e.browsing("\x1b[41mfoo   \x1b[42m   \x1b[0m   \r\nplain   ")
    let hl = snapshot.highlight

    check snapshot.getLine(0) == "foo      "
    check hl.literalStyleAt(0, 4).bg == ColorValue(kind: Indexed256, indexed256: 1'u8)
    check hl.literalStyleAt(0, 7).bg == ColorValue(kind: Indexed256, indexed256: 2'u8)
    check snapshot.getLine(1) == "plain"

  test "reverse video blanks are text too":
    let e = createTestEditor()
    let (_, snapshot) = e.browsing("\x1b[7mbar  \x1b[0m")

    check snapshot.getLine(0) == "bar  "

  test "a row of painted blanks at the bottom stays":
    let e = createTestEditor()
    let (_, snapshot) = e.browsing("a\r\n\x1b[44m  \x1b[0m")

    check snapshot.len == 2
    check snapshot.getLine(1) == "  "

  test "a wide character takes one column of the line":
    let e = createTestEditor()
    let (_, snapshot) = e.browsing("\x1b[31m\xe6\xbc\xa2\x1b[32mx\x1b[0m")

    check snapshot.getLine(0).charLen == 2
    check snapshot.highlight.literalStyleAt(0, 1).fg ==
      ColorValue(kind: Indexed256, indexed256: 2'u8)

  test "an empty row keeps the rows after it in place":
    let e = createTestEditor()
    let (_, snapshot) = e.browsing("\x1b[31ma\x1b[0m\r\n\r\n\x1b[32mb\x1b[0m")

    check snapshot.getLine(1) == ""
    check snapshot.highlight.literalStyleAt(1, 0).fg.kind == Default
    check snapshot.highlight.literalStyleAt(2, 0).fg ==
      ColorValue(kind: Indexed256, indexed256: 2'u8)

  test "scrollback rows keep their colors":
    let e = createTestEditor()
    var output = "\x1b[31mtop\x1b[0m"
    for _ in 0 ..< 30:
      output.add("\r\nx")
    let (_, snapshot) = e.browsing(output)

    check snapshot.getLine(0) == "top"
    check snapshot.highlight.literalStyleAt(0, 0).fg.kind != Default

suite "Terminal tabs - Terminal-Normal browses the session's tab":
  test "bdelete closes the session while Terminal-Normal browses its text":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let termBufId = termBuf.id
    let snapshot = e.enterNormal()
    e.endJob(termBufId)

    check snapshot.id == termBufId

    # A terminal buffer is exempt from the modified check, so the text the
    # window is showing must not make `:bd` refuse.
    check e.deleteCurrentBuffer().isOk

    check not e.terminalStates.hasKey(termBufId)
    check e.activeWindow.mode != EditorMode.Terminal

  test "enew from Terminal-Normal detaches the window from the session":
    # Regression: the window's tab identity used to be derived from
    # `modeState.kind`, which `enew` leaves on mskTerminal, so `:bd` killed
    # the shell instead of the buffer the window had moved to.
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let termBufId = termBuf.id
    discard e.enterNormal()

    discard e.enew()
    let newBufId = e.activeBuffer().id
    check newBufId != termBufId
    check e.activeWindow.tabBufferId == newBufId

    check e.deleteCurrentBuffer().isOk

    check e.terminalStates.hasKey(termBufId)
    check e.bufferById(newBufId).isNone

  test "A second terminal detaches the window from the previous session":
    # Regression: the window's tab identity used to be guessed from
    # `originalBuffer`, which still pointed at the session the window was
    # browsing, so every teardown path (PTY close, `:bd`, `Ctrl-w c`) hit the
    # wrong session.
    let e = createTestEditor()
    let termA = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    # Browsing the scrollback is a view swap, so the tab does not move.
    check e.activeWindow.tabBufferId == termA.id

    let termB = registerFakeTerminal(e, "bash")

    check e.activeWindow.tabBufferId == termB.id

    # The shell in B exits: only B's tab and state go away.
    e.closeTerminalBuffer(e.activeWindow.tabBufferId)

    check not e.terminalStates.hasKey(termB.id)
    check e.terminalStates.hasKey(termA.id)

  test "The tab line still finds the session's tab":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()

    check termBuf in e.listedBuffers
    # What the tab line marks as the current tab.
    check e.tabBuffer(e.activeWindow) == termBuf
    # A host's tab bar marks it too, though the window draws the copy.
    check e.listedBufferInfos.filterIt(it.active).mapIt(it.id) == @[termBuf.id]

suite "Terminal tabs - a session takes the window over":
  test "The viewer bookkeeping the window was carrying is dropped":
    # A viewer entry would undo its placement on top of the live session.
    let e = createTestEditor()
    e.activeWindow.viewerEntry = some(
      ViewerEntry(
        kind: mskBufferManager, placement: vpInPlace, returnMode: EditorMode.Normal
      )
    )

    discard registerFakeTerminal(e, "bash")

    check e.activeWindow.viewerEntry.isNone
    check e.activeWindow.mode == EditorMode.Terminal

suite "Terminal tabs - the view is derived from the sub-mode":
  proc plainKey(c: string): KeyCombo =
    KeyCombo(isSpecial: false, char: c, modifiers: {})

  test "the sub-mode round trip swaps the view, not the tab":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    check e.activeWindow.buffer == termBuf

    let snapshot = e.enterNormal()
    check e.activeWindow.modeState.terminalSubMode == tsmNormal
    check e.activeWindow.buffer == snapshot
    check e.activeWindow.tabBufferId == termBuf.id

    # `i` returns to Terminal-Input; the session's own tab buffer comes back
    # under the live grid.
    discard e.handleKeyCombo(plainKey("i"))
    check e.activeWindow.modeState.terminalSubMode == tsmInput
    check e.activeWindow.buffer == termBuf
    check e.activeWindow.tabBufferId == termBuf.id

  test "a backgrounded Terminal-Normal tab resumes in Terminal-Normal":
    # Vim keeps Terminal-Normal on the terminal buffer across `:b`. The view
    # comes back with the sub-mode, not a TERMINAL mode over neither.
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let snapshot = e.enterNormal()
    require e.activeWindow.modeState.terminalSubMode == tsmNormal

    let other = newTextBuffer("")
    e.addBuffer(other)
    check e.tryActivateBuffer(other.id).isOk

    check e.activeWindow.modeState.kind == mskNone
    check e.activeWindow.mode == EditorMode.Normal

    check e.tryActivateBuffer(termBuf.id).isOk
    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.modeState.terminalSubMode == tsmNormal
    check e.activeWindow.buffer == snapshot
    check e.activeWindow.tabBufferId == termBuf.id

  test "coming back to Terminal-Normal keeps the cursor line":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    e.terminalStates[termBuf.id].grid.processOutput("one\r\ntwo\r\nthree")
    let snapshot = e.enterNormal()
    require snapshot.len >= 2
    e.activeWindow.cursor = BufferPosition(line: 1, column: 0)

    require e.tryActivateBuffer(textBuf.id).isOk
    require e.tryActivateBuffer(termBuf.id).isOk

    check e.activeWindow.modeState.terminalSubMode == tsmNormal
    check e.activeWindow.cursor.line == 1

  test "a backgrounded Terminal-Normal tab resumes live after i":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    require e.tryActivateBuffer(textBuf.id).isOk
    require e.tryActivateBuffer(termBuf.id).isOk

    discard e.handleKeyCombo(plainKey("i"))

    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.modeState.terminalSubMode == tsmInput
    check e.activeWindow.buffer == termBuf

  test "a viewer whose tab closed under it resumes Terminal-Normal at its line":
    let e = createTestEditor()
    let termA = registerFakeTerminal(e, "bash")
    e.terminalStates[termA.id].grid.processOutput("one\r\ntwo\r\nthree")
    discard e.enterNormal()
    e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
    let termB = registerFakeTerminal(e, "bash")
    require e.activeWindow.tabBufferId == termB.id
    discard e.enterNormal()
    e.runCommand("ls")
    require e.activeWindow.modeState.kind == mskBufferManager

    e.closeTerminalBuffer(termB.id)
    require e.activeWindow.tabBufferId == termA.id
    discard e.handleKeyCombo(charKey("q"))

    checkOnSession(e, e.activeWindow, termA)
    check e.activeWindow.modeState.terminalSubMode == tsmNormal
    check e.activeWindow.cursor.line == 1

  test "another window comes to a session in Terminal-Normal":
    # The sub-mode is the session's, as Vim's is the terminal buffer's.
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let snapshot = e.enterNormal()
    let first = e.activeWindow
    require e.tryActivateBuffer(textBuf.id).isOk
    require e.vsplit().isOk
    let second = e.activeWindow
    require second != first

    require e.tryActivateBuffer(termBuf.id).isOk

    checkOnSession(e, second, termBuf)
    check second.modeState.terminalSubMode == tsmNormal
    check second.buffer == snapshot

  test "Ctrl-\\ Ctrl-n in one window browses in every window on the session":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (other, active) = e.twoWindowsOnSession(textBuf, termBuf)
    require other.mode == EditorMode.Terminal

    let snapshot = e.enterNormal()

    for win in [other, active]:
      checkOnSession(e, win, termBuf)
      check win.mode == EditorMode.Normal
      check win.buffer == snapshot
      check win.cursor.line == snapshot.len - 1

  test "i in one window takes every window on the session back to the job":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (other, active) = e.twoWindowsOnSession(textBuf, termBuf)
    let snapshot = e.enterNormal()
    other.setMode(EditorMode.Visual)

    discard e.handleKeyCombo(plainKey("i"))

    for win in [other, active]:
      checkOnSession(e, win, termBuf)
      check win.mode == EditorMode.Terminal
      check win.buffer == termBuf
    # The Visual area is saved in the session's text, as in Vim.
    check snapshot == termBuf
    check termBuf.lastVisual.isSome

  test "a window that left the job comes back to a browsed session at its end":
    # Nothing came after it left: the job's last line is still the end.
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    e.terminalStates[termBuf.id].grid.processOutput("one\r\ntwo\r\nthree")
    let (other, active) = e.twoWindowsOnSession(textBuf, termBuf)
    e.focusWindow(other)
    require e.tryActivateBuffer(textBuf.id).isOk
    e.focusWindow(active)
    let snapshot = e.enterNormal()
    require snapshot.len >= 3
    e.focusWindow(other)

    require e.tryActivateBuffer(termBuf.id).isOk

    check other.modeState.terminalSubMode == tsmNormal
    check other.cursor.line == snapshot.len - 1

  test "a window that left the job comes back to the job's line it left":
    # As Vim, the line the job's cursor stood on, not the end it has since
    # moved to.
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let grid = e.terminalStates[termBuf.id].grid
    grid.processOutput("one\r\ntwo\r\nthree")
    let (other, active) = e.twoWindowsOnSession(textBuf, termBuf)
    e.focusWindow(other)
    require e.tryActivateBuffer(textBuf.id).isOk
    grid.processOutput("\r\nfour\r\nfive")
    e.focusWindow(active)
    let snapshot = e.enterNormal()
    require snapshot.len >= 5
    require snapshot.getLine(2) == "three"
    e.focusWindow(other)

    require e.tryActivateBuffer(termBuf.id).isOk

    check other.modeState.terminalSubMode == tsmNormal
    check other.cursor.line == 2

  test "a window that comes back to the running job stands at its top":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    e.terminalStates[termBuf.id].grid.processOutput("one\r\ntwo\r\nthree")
    let (other, _) = e.twoWindowsOnSession(textBuf, termBuf)
    # The text holds the job's lines, for the one left to land on.
    require e.enterNormal().len >= 3
    discard e.handleKeyCombo(plainKey("i"))
    e.focusWindow(other)
    require e.tryActivateBuffer(textBuf.id).isOk

    require e.tryActivateBuffer(termBuf.id).isOk

    check other.mode == EditorMode.Terminal
    check other.cursor == BufferPosition(line: 0, column: 0)
    check other.viewport.topLine == 0

  test "a split from a viewer over Terminal-Normal starts at the covered line":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    e.terminalStates[termBuf.id].grid.processOutput("one\r\ntwo\r\nthree")
    discard e.enterNormal()
    e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
    e.runCommand("ls")
    require e.activeWindow.modeState.kind == mskBufferManager

    let origin = e.activeWindow
    require e.vsplit().isOk

    var opened: EditorWindow
    for w in e.windowManager.windows:
      if w != origin:
        opened = w
    checkOnSession(e, opened, termBuf)
    check opened.modeState.terminalSubMode == tsmNormal
    check opened.cursor.line == 1

  test "a host taking the result still sees every window browse":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrHandled

    let snapshot = e.enterNormal()

    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.mode == EditorMode.Normal
    check e.activeWindow.buffer == snapshot

  test "a viewer over the job comes back to a browsed session at its end":
    # The covered position is on the job's screen, not in the copy.
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    e.terminalStates[termBuf.id].grid.processOutput("one\r\ntwo\r\nthree")
    let (covered, browsing) = e.twoWindowsOnSession(textBuf, termBuf)
    e.focusWindow(covered)
    e.coverWithViewer()
    e.focusWindow(browsing)
    let snapshot = e.enterNormal()
    require snapshot.len >= 3
    e.focusWindow(covered)
    require e.tryActivateBuffer(textBuf.id).isOk

    require e.tryActivateBuffer(termBuf.id).isOk

    check covered.modeState.terminalSubMode == tsmNormal
    check covered.cursor.line == snapshot.len - 1

  test "a line left in Terminal-Normal is taken back after the job ran again":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    e.terminalStates[termBuf.id].grid.processOutput("one\r\ntwo\r\nthree")
    let (left, other) = e.twoWindowsOnSession(textBuf, termBuf)
    discard e.enterNormal()
    e.focusWindow(left)
    left.cursor = BufferPosition(line: 1, column: 0)
    require e.tryActivateBuffer(textBuf.id).isOk
    e.focusWindow(other)
    discard e.handleKeyCombo(plainKey("i"))
    let snapshot = e.enterNormal()
    require snapshot.len >= 3
    e.focusWindow(left)

    require e.tryActivateBuffer(termBuf.id).isOk

    check left.buffer == snapshot
    check left.cursor.line == 1

  test "a viewer closed after the job ran again goes back to the covered line":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    e.terminalStates[termBuf.id].grid.processOutput("one\r\ntwo\r\nthree")
    let (covered, other) = e.twoWindowsOnSession(textBuf, termBuf)
    discard e.enterNormal()
    e.focusWindow(covered)
    covered.cursor = BufferPosition(line: 1, column: 0)
    e.coverWithViewer()
    e.focusWindow(other)
    discard e.handleKeyCombo(plainKey("i"))
    let snapshot = e.enterNormal()
    require snapshot.len >= 3
    e.focusWindow(covered)

    discard e.handleKeyCombo(charKey("q"))

    checkOnSession(e, covered, termBuf)
    check covered.buffer == snapshot
    check covered.cursor.line == 1

  test "a window opened beside a lone sidebar keeps the line in the copy":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    e.terminalStates[termBuf.id].grid.processOutput("one\r\ntwo\r\nthree")
    discard e.enterNormal()
    let fileWin = e.activeWindow
    fileWin.cursor = BufferPosition(line: 1, column: 0)
    e.toggleFileTree(none(string), e.activeBuffer())
    require e.focusFileTreeWindow()
    e.focusWindow(fileWin)
    require not e.closeWindow()
    require e.windowManager.windows.len == 1

    require e.openWindowBesideSidebar(termBuf).isOk

    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.modeState.terminalSubMode == tsmNormal
    check e.activeWindow.cursor.line == 1

  test "enew from Terminal-Normal keeps it for the way back":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let snapshot = e.enterNormal()
    require e.activeWindow.modeState.terminalSubMode == tsmNormal

    discard e.enew()

    check e.activeWindow.modeState.kind == mskNone
    # The session is still alive, just not on screen.
    check e.terminalStates.hasKey(termBuf.id)

    require e.tryActivateBuffer(termBuf.id).isOk

    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.buffer == snapshot

  test "a viewer closed over a later copy leaves the order of use alone":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (covered, other) = e.twoWindowsOnSession(textBuf, termBuf)
    e.focusWindow(covered)
    e.coverWithViewer()
    e.focusWindow(other)
    let snapshot = e.enterNormal()
    require e.tryActivateBuffer(textBuf.id).isOk
    e.focusWindow(covered)
    let before = e.bufferUse.shown.getOrDefault(termBuf.id)
    require before < e.bufferUse.shown.getOrDefault(textBuf.id)

    discard e.handleKeyCombo(charKey("q"))

    require covered.buffer == snapshot
    check e.bufferUse.shown.getOrDefault(termBuf.id) == before

  test "going back to the job keeps the lines left in the session's text":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (left, other) = e.twoWindowsOnSession(textBuf, termBuf)
    let snapshot = e.enterNormal()
    e.focusWindow(left)
    require e.tryActivateBuffer(textBuf.id).isOk
    require e.state.tabLines.anyIt(it.bufferId == snapshot.id)
    e.focusWindow(other)

    discard e.handleKeyCombo(plainKey("i"))

    check snapshot == termBuf
    check e.state.tabLines.anyIt(it.bufferId == termBuf.id)

  test "a viewer over Terminal-Normal leaves its line once the session left it":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (covered, other) = e.twoWindowsOnSession(textBuf, termBuf)
    let snapshot = e.enterNormal()
    e.focusWindow(covered)
    e.coverWithViewer()
    e.focusWindow(other)
    discard e.handleKeyCombo(plainKey("i"))
    e.focusWindow(covered)

    require e.tryActivateBuffer(textBuf.id).isOk

    check snapshot == termBuf
    check e.state.tabLines.anyIt(it.bufferId == termBuf.id)

  test "a split of a viewer retabbed onto a browsed session starts at the copy's end":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    var output = ""
    for i in 1 .. 200:
      output &= $i & "\r\n"
    e.terminalStates[termBuf.id].grid.processOutput(output)
    require e.tryActivateBuffer(termBuf.id).isOk
    let snapshot = e.enterNormal()
    require snapshot.len >= 200
    require e.tryActivateBuffer(textBuf.id).isOk
    e.coverWithViewer()
    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: textBuf.id)
    discard e.processResult(r, textBuf)
    require e.activeWindow.tabBufferId == termBuf.id
    require e.activeWindow.viewerEntry.isSome

    require e.vsplit().isOk

    check e.activeWindow.buffer == snapshot
    check e.activeWindow.cursor.line == snapshot.len - 1
    # Centered, as any arrival on the copy.
    check e.activeWindow.viewport.topLine > 0

  test "closing the only Terminal tab under a viewer leaves it on the survivor":
    # Only-tab case: after prune the window has no sibling to switch to. The
    # viewer stays up, and leaving it must not resume the deleted tab.
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let termId = termBuf.id
    let bmState = newBufferManagerState()
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    require e.activeWindow.tabBufferId == termId

    e.closeTerminalBuffer(termId)

    check not e.terminalStates.hasKey(termId)
    check e.activeWindow.viewerEntry.isSome
    check e.activeWindow.tabBufferId == textBuf.id

    e.leaveViewerMode(mskBufferManager)

    check e.activeWindow.viewerEntry.isNone
    check e.state.mode == EditorMode.Normal
    check e.activeWindow.buffer == textBuf

  test "BufferManager delete of a Terminal tears down the PTY session":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termState = safeOpenFakeTerminalState()
    let termBuf = registerFakeTerminal(e, "bash", termState)
    let termId = termBuf.id
    require e.terminalStates.hasKey(termId)
    require not termState.pty.closed
    require e.buffers.len >= 2

    require e.bufferById(termId).isSome

    e.endJob(termId)
    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: termId)
    discard e.processResult(r, textBuf)

    check not e.terminalStates.hasKey(termId)
    check e.bufferById(termId).isNone
    check termState.pty.closed

  test "BufferManager delete refuses a running job as :bd does":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termState = safeOpenFakeTerminalState()
    let termBuf = registerFakeTerminal(e, "bash", termState)
    defer:
      termState.cleanup()

    let beeps = e.state.beepCount
    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: termBuf.id)
    discard e.processResult(r, textBuf)

    check e.state.statusMessage ==
      "Job still running (use :bd! " & $termBuf.id.int & " to end it)"
    check e.state.beepCount == beeps + 1
    check e.terminalStates.hasKey(termBuf.id)
    check not termState.pty.closed

  test "a host's closeBuffer with force ends a running job":
    let e = createTestEditor()
    let termState = safeOpenFakeTerminalState()
    let termBuf = registerFakeTerminal(e, "bash", termState)
    require e.closeBuffer(termBuf.id).isErr

    check e.closeBuffer(termBuf.id, force = true).isOk

    check not e.terminalStates.hasKey(termBuf.id)
    check e.bufferById(termBuf.id).isNone
    check termState.pty.closed

  test "BufferManager overlay survives delete of its origin Terminal tab":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termState = safeOpenFakeTerminalState()
    let termBuf = registerFakeTerminal(e, "bash", termState)
    let termId = termBuf.id
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    require e.activeWindow.tabBufferId == termId
    require e.activeWindow.modeState.kind == mskBufferManager
    require e.bufferById(termId).isSome

    e.endJob(termId)
    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: termId)
    discard e.processResult(r, textBuf)

    check not e.terminalStates.hasKey(termId)
    check termState.pty.closed
    check e.activeWindow.modeState.kind == mskBufferManager
    check e.activeWindow.viewerEntry.isSome

  test "closing the window's Terminal tab shows the next listed buffer":
    let e = createTestEditor()
    let textId = e.buffers[0].id
    let termBuf = registerFakeTerminal(e, "bash")
    let termId = termBuf.id
    e.activeWindow.setTab(termBuf)

    e.closeTerminalBuffer(termId)

    check not e.terminalStates.hasKey(termId)
    check e.bufferById(termId).isNone
    check e.bufferById(textId).isSome
    check e.activeWindow.tabBufferId == textId

  test "leaving the viewer after deleting its origin Terminal tab restores the retabbed survivor":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termState = safeOpenFakeTerminalState()
    let termBuf = registerFakeTerminal(e, "bash", termState)
    let termId = termBuf.id
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    require e.activeWindow.tabBufferId == termId
    require e.bufferById(termId).isSome

    e.endJob(termId)
    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: termId)
    discard e.processResult(r, textBuf)
    require e.bufferById(termId).isNone

    e.leaveViewerMode(mskBufferManager)

    check e.activeWindow.tabBufferId != termId
    check e.activeWindow.buffer.id != termId
    check e.bufferById(e.activeWindow.tabBufferId).isSome

  test "closing the window's Terminal tab onto a live Terminal re-enters Terminal mode":
    let e = createTestEditor()
    let termBuf1 = registerFakeTerminal(e, "bash")
    let termId1 = termBuf1.id
    let termBuf2 = registerFakeTerminal(e, "bash")
    let termId2 = termBuf2.id
    require termId1 != termId2
    discard e.moveWindowToTab(e.activeWindow, termBuf1)
    require e.state.mode == EditorMode.Terminal

    e.closeTerminalBuffer(termId1)

    check not e.terminalStates.hasKey(termId1)
    check e.bufferById(termId1).isNone
    check e.terminalStates.hasKey(termId2)
    check e.activeWindow.tabBufferId == termId2
    check e.state.mode == EditorMode.Terminal
    check e.activeWindow.modeState.kind == mskTerminal

suite "Terminal tabs - the window's mode follows its tab":
  test ":bd onto a Terminal successor resumes the session":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk
    require e.state.mode == EditorMode.Normal

    check e.deleteCurrentBuffer().isOk

    check e.bufferById(textBuf.id).isNone
    checkOnSession(e, e.activeWindow, termBuf)
    check e.state.mode == EditorMode.Terminal

  test "closing a lone FileTree sidebar onto a Terminal tab resumes the session":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let termWin = e.activeWindow
    e.toggleFileTree(some(getTempDir()), e.activeBuffer())
    require e.focusFileTreeWindow()
    let tree = e.activeWindow
    focusWindow(e, termWin)
    require not e.closeWindow()
    require e.activeWindow == tree

    discard e.processResult(HandlerResult(kind: hrFileTreeQuit), e.activeBuffer())

    check e.windowManager.windows.len == 1
    checkOnSession(e, e.activeWindow, termBuf)
    check e.state.mode == EditorMode.Terminal

  test "leaving a viewer whose tab was deleted underneath it lands on the Terminal successor":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: textBuf.id)
    discard e.processResult(r, e.activeBuffer)
    require e.bufferById(textBuf.id).isNone
    require e.activeWindow.modeState.kind == mskBufferManager

    e.leaveViewerMode(mskBufferManager)

    checkOnSession(e, e.activeWindow, termBuf)
    check e.state.mode == EditorMode.Terminal

  test "leaving a viewer whose Terminal tab was closed underneath it drops Terminal mode":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    e.closeTerminalBuffer(termBuf.id)
    require e.activeWindow.tabBufferId == textBuf.id
    require e.activeWindow.modeState.kind == mskBufferManager

    e.leaveViewerMode(mskBufferManager)

    check e.state.mode == EditorMode.Normal
    check e.activeWindow.modeState.kind == mskNone

  test "closing a viewer opened from Terminal-Normal returns to Terminal-Normal":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    e.runCommand("ls")
    require e.activeWindow.modeState.kind == mskBufferManager

    discard e.handleKeyCombo(charKey("q"))

    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.modeState.terminalSubMode == tsmNormal

    discard e.handleKeyCombo(charKey("i"))

    check e.activeWindow.modeState.terminalSubMode == tsmInput
    check e.activeWindow.buffer == termBuf

  test "picking another tab from a viewer over Terminal-Normal keeps it for the way back":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let snapshot = e.enterNormal()
    e.runCommand("ls")
    require e.activeWindow.modeState.kind == mskBufferManager

    let r = HandlerResult(kind: hrBufferManagerSelectBuffer, selectBufferId: textBuf.id)
    discard e.processResult(r, e.activeBuffer)
    require e.activeWindow.tabBufferId == textBuf.id

    require e.tryActivateBuffer(termBuf.id).isOk

    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.buffer == snapshot

  test "switching tabs while a viewer holds a Terminal-Normal tab keeps it for the way back":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let snapshot = e.enterNormal()
    e.runCommand("ls")
    require e.activeWindow.modeState.kind == mskBufferManager

    require e.tryActivateBuffer(textBuf.id).isOk

    check e.state.mode == EditorMode.Normal

    require e.tryActivateBuffer(termBuf.id).isOk

    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.buffer == snapshot

  test "a split opened from a Filer over Terminal-Normal leaves the origin window on the session":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let path = getTempDir() / "moe_test_terminal_tabs_split.txt"
    writeFile(path, "hello\n")
    try:
      discard e.enterNormal()
      e.runCommand("e .")
      require e.activeWindow.modeState.kind == mskFiler

      let r = HandlerResult(kind: hrFilerOpenFileVSplit, filerFilePath: path)
      discard e.processResult(r, e.activeBuffer)
      require e.windowManager.windows.len == 2

      var origin: EditorWindow
      for w in e.windowManager.windows:
        if w.tabBufferId == termBuf.id:
          origin = w
      require origin != nil
      checkOnSession(e, origin, termBuf)
    finally:
      removeFile(path)

  test "leaving a viewer over Terminal-Normal whose session was closed underneath it shows the text tab":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    var output = ""
    for i in 1 .. 30:
      output.add "line " & $i & "\r\n"
    e.terminalStates[termBuf.id].grid.processOutput(output)
    let snapshot = e.enterNormal()
    # Deep in the scrollback, past the end of the text tab.
    let deepLine = snapshot.len - 1
    require deepLine >= textBuf.len
    e.activeWindow.cursor = BufferPosition(line: deepLine, column: 0)
    e.activeWindow.viewport.resetViewportTop(deepLine)
    e.runCommand("ls")
    require e.activeWindow.modeState.kind == mskBufferManager

    e.endJob(termBuf.id)
    let r = HandlerResult(kind: hrBufferManagerDeleteBuffer, deleteBufferId: termBuf.id)
    discard e.processResult(r, e.activeBuffer)
    require e.bufferById(termBuf.id).isNone
    require e.activeWindow.tabBufferId == textBuf.id
    require e.activeWindow.modeState.kind == mskBufferManager

    discard e.handleKeyCombo(charKey("q"))

    check e.state.mode == EditorMode.Normal
    check e.activeWindow.modeState.kind == mskNone
    check e.activeWindow.buffer == textBuf
    check e.activeWindow.cursor.line < textBuf.len
    check e.activeWindow.viewport.topLine < textBuf.len

  test "a jump out of a viewer over Terminal-Normal whose session was closed lands on the text tab":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    e.runCommand("e .")
    require e.activeWindow.modeState.kind == mskFiler
    e.closeTerminalBuffer(termBuf.id)
    require e.activeWindow.tabBufferId == textBuf.id

    # What an Enter on a file that then fails to open leaves behind.
    discard e.leaveViewerModeForJump(mskFiler)

    check e.state.mode == EditorMode.Normal
    check e.activeWindow.modeState.kind == mskNone
    check e.activeWindow.buffer == textBuf
    check e.activeWindow.cursor.line < textBuf.len

  test "closing a window in Terminal-Normal leaves the session in it":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk
    require e.vsplit().isOk
    require e.tryActivateBuffer(termBuf.id).isOk
    discard e.enterNormal()
    require e.activeWindow.modeState.terminalSubMode == tsmNormal

    require not e.closeWindow()
    require e.activeWindow.tabBufferId == textBuf.id

    require e.tryActivateBuffer(termBuf.id).isOk

    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.modeState.terminalSubMode == tsmNormal
    check e.activeWindow.buffer == termBuf

  test ":only closing a window in Terminal-Normal leaves the session in it":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk
    require e.vsplit().isOk
    require e.tryActivateBuffer(termBuf.id).isOk
    discard e.enterNormal()
    require e.activeWindow.modeState.terminalSubMode == tsmNormal
    for i, w in e.windowManager.windows:
      if w.tabBufferId == textBuf.id:
        e.windowManager.activateWindow(i)
    e.syncActiveWindow()
    require e.activeWindow.tabBufferId == textBuf.id

    discard e.processResult(HandlerResult(kind: hrOnlyWindow), e.activeBuffer)
    require e.windowManager.windows.len == 1

    require e.tryActivateBuffer(termBuf.id).isOk

    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.modeState.terminalSubMode == tsmNormal
    check e.activeWindow.buffer == termBuf

  test "closing a session takes it off a Buffer Manager":
    let e = createTestEditor()
    let termBuf = e.registerFakeTerminal()
    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer())
    let win = e.activeWindow
    require win.modeState.kind == mskBufferManager

    require termBuf.id.int in win.modeState.bufferManager.items.mapIt(it.number)

    e.closeTerminalBuffer(termBuf.id)
    e.syncBufferListings()

    check termBuf.id.int notin win.modeState.bufferManager.items.mapIt(it.number)

  test ":bd in a split viewer over a session closes it and keeps the session":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let origWin = e.activeWindow
    let windowCount = e.windowManager.windows.len
    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
    let helpWin = e.activeWindow
    require helpWin.viewerEntry.isSome
    require helpWin.tabBufferId == termBuf.id

    discard e.processResult(HandlerResult(kind: hrBufferDelete), e.activeBuffer)

    check helpWin notin e.windowManager.windows
    check e.windowManager.windows.len == windowCount
    check e.terminalStates.hasKey(termBuf.id)
    checkOnSession(e, origWin, termBuf)

  test ":bd in a split viewer as the only window resumes the session":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
    let helpWin = e.activeWindow
    discard e.processResult(HandlerResult(kind: hrOnlyWindow), e.activeBuffer)
    require e.windowManager.windows.len == 1

    discard e.processResult(HandlerResult(kind: hrBufferDelete), e.activeBuffer)

    check e.activeWindow == helpWin
    check helpWin.viewerEntry.isNone
    check e.terminalStates.hasKey(termBuf.id)
    checkOnSession(e, helpWin, termBuf)

  test "a split viewer whose only tab is the session survives the shell exiting":
    # The split is on the session, so its close moves the viewer's tab.
    for viewerActive in [false, true]:
      let e = createTestEditor()
      let termBuf = registerFakeTerminal(e, "bash")
      let origWin = e.activeWindow
      discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
      let helpWin = e.activeWindow
      let listing = helpWin.buffer
      require helpWin.tabBufferId == termBuf.id
      if not viewerActive:
        e.focusWindow(origWin)

      e.closeTerminalBuffer(termBuf.id)

      check helpWin.viewerEntry.isSome
      check helpWin.modeState.kind == mskHelp
      check helpWin.buffer == listing
      check helpWin.tabBufferId != termBuf.id
      check e.bufferById(helpWin.tabBufferId).isSome

      # Ending it as the only window lands on the tab it was moved to.
      e.focusWindow(helpWin)
      discard e.processResult(HandlerResult(kind: hrOnlyWindow), e.activeBuffer)
      discard e.processResult(HandlerResult(kind: hrHelpViewerQuit), e.activeBuffer)
      check helpWin.viewerEntry.isNone
      check helpWin.mode == EditorMode.Normal
      check helpWin.buffer == e.tabBuffer(helpWin)

suite "Terminal tabs - browsing belongs to the session":
  test "browsing in one window browses in another window on the session":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (live, browsing) = e.twoWindowsOnSession(textBuf, termBuf)
    discard e.enterNormal()
    require browsing.modeState.terminalSubMode == tsmNormal

    checkOnSession(e, live, termBuf)
    check live.modeState.terminalSubMode == tsmNormal

    require e.tryActivateBuffer(textBuf.id).isOk
    e.focusWindow(live)

    checkOnSession(e, live, termBuf)
    check live.modeState.terminalSubMode == tsmNormal

  test "leaving a session another window browses keeps that browsing":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (live, browsing) = e.twoWindowsOnSession(textBuf, termBuf)
    let snapshot = e.enterNormal()
    e.focusWindow(live)

    require e.tryActivateBuffer(textBuf.id).isOk

    checkOnSession(e, browsing, termBuf)
    check browsing.buffer == snapshot

  test "closing a viewer while another window browses the session resumes browsing":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (covered, browsing) = e.twoWindowsOnSession(textBuf, termBuf)
    e.focusWindow(covered)
    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer)
    require covered.modeState.kind == mskBufferManager
    e.focusWindow(browsing)
    discard e.enterNormal()
    e.focusWindow(covered)

    discard e.handleKeyCombo(charKey("q"))

    checkOnSession(e, covered, termBuf)
    check covered.modeState.terminalSubMode == tsmNormal

suite "Terminal tabs - cursor belongs to the active window":
  proc createTestBuffer(): Buffer =
    result = newBuffer(80, 24)
    result.area = Rect(x: 0, y: 0, width: 80, height: 24)

  test "an inactive live window does not place the screen cursor":
    # Both windows are live on the session and `twoWindowsOnSession` leaves the
    # lower-index window active, so the later-painted window is the inactive one.
    # Its grid render must not overwrite the cursor placed for the active window.
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (inactive, active) = e.twoWindowsOnSession(textBuf, termBuf)
    require e.activeWindow == active
    require e.windowManager.activeWindowIndex == 0
    require inactive.modeState.terminalSubMode == tsmInput
    require active.modeState.terminalSubMode == tsmInput
    # The assertion below only proves the fix while the two windows place the
    # grid at different screen coordinates.
    require active.viewport.x != inactive.viewport.x

    let grid = active.modeState.terminal.grid
    grid.cursorRow = 3
    grid.cursorCol = 7
    grid.cursorVisible = true

    var buffer = createTestBuffer()
    e.advanceLayoutForFrame(buffer)
    e.renderSplitView(buffer)

    check e.state.screenCursor.x == active.viewport.x + grid.cursorCol
    check e.state.screenCursor.y == active.viewport.y + grid.cursorRow
    check e.state.cursorVisible

  test "the frame places the grid's cursor before the draw":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (_, active) = e.twoWindowsOnSession(textBuf, termBuf)
    require e.activeWindow == active
    let grid = active.modeState.terminal.grid
    grid.cursorRow = 2
    grid.cursorCol = 5
    grid.cursorVisible = true
    e.state.cursorVisible = false

    e.advanceLayoutForFrame(Rect(x: 0, y: 0, width: 80, height: 24))

    check e.state.screenCursor.x == active.viewport.x + grid.cursorCol
    check e.state.screenCursor.y == active.viewport.y + grid.cursorRow
    check e.state.cursorVisible

    grid.cursorVisible = false
    e.advanceLayoutForFrame(Rect(x: 0, y: 0, width: 80, height: 24))

    check not e.state.cursorVisible

  test "an inactive live window with a hidden grid cursor keeps the cursor visible":
    # The active window is a normal text tab; the live terminal sharing the
    # frame hides its grid cursor. Only the active window's visibility may stand.
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    let (inactive, active) = e.twoWindowsOnSession(textBuf, termBuf)
    require e.tryActivateBuffer(textBuf.id).isOk
    require e.activeWindow == active
    require active.mode == EditorMode.Normal
    require inactive.modeState.terminalSubMode == tsmInput
    inactive.modeState.terminal.grid.cursorVisible = false

    var buffer = createTestBuffer()
    e.advanceLayoutForFrame(buffer)
    e.renderSplitView(buffer)

    check e.state.cursorVisible

  test "a later-painted inactive Config window keeps the live terminal's cursor":
    let e = createTestEditor()
    require e.vsplit().isOk
    let termWin = e.activeWindow
    discard registerFakeTerminal(e, "bash")
    e.switchToNextWindow()
    let configWin = e.activeWindow
    require configWin != termWin
    require e.enterViewerMode(
      mskConfig,
      ModeState(kind: mskConfig, config: newConfigModeState(e.config)),
      newTextBuffer(""),
      vpInPlace,
    ).isOk
    e.focusWindow(termWin)
    require e.activeWindow == termWin
    require e.windowManager.windows.find(termWin) <
      e.windowManager.windows.find(configWin)

    let grid = termWin.modeState.terminal.grid
    grid.cursorVisible = true

    var buffer = createTestBuffer()
    e.advanceLayoutForFrame(buffer)
    e.renderSplitView(buffer)

    check e.state.cursorVisible

suite "Terminal tabs - splitting off a session":
  test "a vertical split opens the session browsing, as the origin is":
    # Regression: the split used `e.activeBuffer` (then a browsing copy), so
    # the copy was registered as a real buffer and the new window came up
    # in Normal mode, showing neither the grid nor the session.
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let snapshot = e.enterNormal()
    let origin = e.activeWindow
    require origin.modeState.terminalSubMode == tsmNormal
    let buffersBefore = e.buffers.len

    e.runCommand("vs")

    require e.windowManager.windows.len == 2
    # The session's text is its tab: the split registers nothing new.
    check e.buffers.len == buffersBefore
    check snapshot == termBuf

    let opened = e.activeWindow
    check opened != origin
    checkOnSession(e, opened, termBuf)
    check opened.modeState.terminalSubMode == tsmNormal

    # The origin window keeps its tab and its browsing position.
    check origin.tabBufferId == termBuf.id
    check origin.modeState.terminalSubMode == tsmNormal
    check origin.buffer == snapshot

  test "a horizontal split opens the session browsing, as the origin is":
    # Same regression as the vertical split above, through `hsplit` (which
    # also takes `e.multiStatusLine`): no buffer is registered, and the new
    # window browses the session too.
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let snapshot = e.enterNormal()
    let origin = e.activeWindow
    require origin.modeState.terminalSubMode == tsmNormal
    let buffersBefore = e.buffers.len

    e.runCommand("sp")

    require e.windowManager.windows.len == 2
    # The session's text is its tab: the split registers nothing new.
    check e.buffers.len == buffersBefore
    check snapshot == termBuf

    let opened = e.activeWindow
    check opened != origin
    checkOnSession(e, opened, termBuf)
    check opened.modeState.terminalSubMode == tsmNormal

    # The origin window keeps its tab and its browsing position.
    check origin.tabBufferId == termBuf.id
    check origin.modeState.terminalSubMode == tsmNormal
    check origin.buffer == snapshot

  test "reselecting the browsed session keeps the scroll position":
    # `:b` (and the BufferManager) used to compare the view, so re-picking the
    # tab the window was already on reset the scrollback to the top.
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    var output = ""
    for i in 1 .. 40:
      output.add "line " & $i & "\r\n"
    e.terminalStates[termBuf.id].grid.processOutput(output)
    let snapshot = e.enterNormal()
    require snapshot.len > 5
    let deepLine = snapshot.len - 2
    e.activeWindow.cursor = BufferPosition(line: deepLine, column: 0)
    e.activeWindow.viewport.resetViewportTop(deepLine - 2)

    check e.tryActivateBuffer(termBuf.id).isOk

    check e.activeWindow.tabBufferId == termBuf.id
    check e.activeWindow.modeState.terminalSubMode == tsmNormal
    check e.activeWindow.buffer == snapshot
    check e.activeWindow.cursor.line == deepLine
    check e.activeWindow.viewport.topLine == deepLine - 2

  test "reselecting the session a viewer covers ends the viewer":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    e.runCommand("ls")
    require e.activeWindow.modeState.kind == mskBufferManager

    check e.tryActivateBuffer(termBuf.id).isOk

    check e.activeWindow.viewerEntry.isNone
    checkOnSession(e, e.activeWindow, termBuf)
    check e.activeWindow.modeState.terminalSubMode == tsmNormal

suite "Terminal tabs - a session with no command":
  test "The shell it runs names the session":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "")

    check termBuf.displayName == some("[Terminal: " & defaultShellName() & "]")
    check termBuf.matchAliases == @[defaultShellName()]

  test ":b finds it by the shell name":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "")
    require e.tryActivateBuffer(textBuf.id).isOk

    check e.switchToBuffer(defaultShellName())
    check e.activeWindow.tabBufferId == termBuf.id

  test "An empty arg still matches nothing":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    discard registerFakeTerminal(e, "")
    require e.tryActivateBuffer(textBuf.id).isOk

    check not e.switchToBuffer("")
    check e.activeWindow.tabBufferId == textBuf.id
    check e.state.statusMessage == "E94: No matching buffer for "

  test "An explicit command keeps naming the session":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "htop")

    check termBuf.displayName == some("[Terminal: htop]")
    check termBuf.matchAliases == @["htop"]

  test "A second session of the same command gets its own name":
    let e = createTestEditor()
    let first = registerFakeTerminal(e, "htop")
    let second = registerFakeTerminal(e, "htop")
    let third = registerFakeTerminal(e, "htop")

    check second.displayName == some("[Terminal: htop (1)]")
    check second.matchAliases == @["htop (1)"]
    check third.matchAliases == @["htop (2)"]

    check e.switchToBuffer("htop")
    check e.activeWindow.tabBufferId == first.id
    check e.switchToBuffer("htop (1)")
    check e.activeWindow.tabBufferId == second.id

  test "A new session never reuses a number below a live one":
    let e = createTestEditor()
    let first = registerFakeTerminal(e, "htop")
    let second = registerFakeTerminal(e, "htop")
    check e.deleteBufferById(first.id).isOk

    let third = registerFakeTerminal(e, "htop")
    check second.matchAliases == @["htop (1)"]
    check third.matchAliases == @["htop (2)"]

  test "defaultShell falls back to /bin/sh when SHELL is unset or empty":
    let savedShell = getEnv("SHELL")
    defer:
      if savedShell.len > 0:
        putEnv("SHELL", savedShell)
      else:
        delEnv("SHELL")

    delEnv("SHELL")
    check defaultShell() == "/bin/sh"
    check defaultShellName() == "sh"

    putEnv("SHELL", "/usr/bin/zsh")
    check defaultShell() == "/usr/bin/zsh"
    check defaultShellName() == "zsh"

    putEnv("SHELL", "")
    check defaultShell() == "/bin/sh"

  test "A SHELL that does not exist is reported and opens no session":
    let
      hadShell = existsEnv("SHELL")
      savedShell = getEnv("SHELL")
    defer:
      if hadShell:
        putEnv("SHELL", savedShell)
      else:
        delEnv("SHELL")
    putEnv("SHELL", "/nonexistent/moe-shell")

    for command in ["", "ls"]:
      let
        e = createTestEditor()
        textBuf = e.buffers[0]
      e.enterTerminalInActiveWindow(command)

      check e.state.statusMessage ==
        "Terminal error: cannot run shell '/nonexistent/moe-shell': " &
        "No such file or directory"
      check e.terminalStates.len == 0
      check e.buffers.len == 1
      check e.activeWindow.tabBufferId == textBuf.id

suite "Terminal tabs - display integration":
  test "BufferManager names the session and marks its tab active in Normal":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    require e.activeWindow.modeState.terminalSubMode == tsmNormal
    require e.activeBuffer() == termBuf

    let infos = e.getBufferInfos(e.commandTab().id)
    require infos.len == 2
    let termIdx = e.bufferIndexById(termBuf.id)
    require termIdx >= 0
    check infos[termIdx].displayName == some("[Terminal: bash]")
    check infos[termIdx].isActive

    let entries = initBufferManagerEntries(infos)
    check entries[termIdx].name == "[Terminal: bash]"
    check entries[termIdx].active

  test ":b matches a session by its command, not by its display label":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk

    check e.switchToBuffer("bash")
    check e.activeWindow.tabBufferId == termBuf.id

    # Presentation is not identity: the label never becomes a `:b` key.
    require e.tryActivateBuffer(textBuf.id).isOk
    termBuf.displayName = some("session-1")
    check not e.switchToBuffer("session-1")
    check e.activeWindow.tabBufferId == textBuf.id

  test ":b still matches a session by its command after the label is rewritten":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let termBuf = registerFakeTerminal(e, "bash")
    termBuf.displayName = some("session-1")
    require e.tryActivateBuffer(textBuf.id).isOk

    check e.switchToBuffer("bash")
    check e.activeWindow.tabBufferId == termBuf.id

  test ":b matches a file by a substring of its own label":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    textBuf.takeName("/tmp/[Terminal: bash].log")
    require e.tryActivateBuffer(textBuf.id).isOk
    discard registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk

    # The label is not a key; only the file's own path contains the argument.
    check e.switchToBuffer("[Terminal: bash].log")
    check e.activeWindow.tabBufferId == textBuf.id

  test ":b prefers an exact session name over an exact file name":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    textBuf.takeName("/tmp/bash")
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk

    check e.switchToBuffer("bash")
    check e.activeWindow.tabBufferId == termBuf.id

  test ":b prefers a file exact match over a session partial match":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    textBuf.takeName("/tmp/bash")
    let termBuf = registerFakeTerminal(e, "bash_backup")
    require e.tryActivateBuffer(termBuf.id).isOk

    check e.switchToBuffer("bash")
    check e.activeWindow.tabBufferId == textBuf.id

  test ":b prefers a session partial match over a file partial match":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    textBuf.takeName("/tmp/bash_backup.log")
    let termBuf = registerFakeTerminal(e, "bash_backup")
    require e.tryActivateBuffer(textBuf.id).isOk

    check e.switchToBuffer("bash")
    check e.activeWindow.tabBufferId == termBuf.id

  test ":b with an empty arg keeps the tab and reports E94":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    discard registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk

    check not e.switchToBuffer("")
    check e.activeWindow.tabBufferId == textBuf.id
    check e.state.statusMessage == "E94: No matching buffer for "

  test "only the window tab is marked active":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    require e.activeWindow.modeState.terminalSubMode == tsmNormal

    let infos = e.getBufferInfos(e.commandTab().id)
    require infos.len == 2
    var activeCount = 0
    for info in infos:
      if info.isActive:
        inc activeCount
    check activeCount == 1
    let termIdx = e.bufferIndexById(termBuf.id)
    require termIdx >= 0
    check infos[termIdx].isActive

  test ":b to the tab under an in-place viewer closes the viewer (name)":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    textBuf.takeName("/tmp/viewer_covered.txt")
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    require e.activeWindow.viewerEntry.isSome
    require e.activeWindow.tabBufferId == textBuf.id

    check e.switchToBuffer("viewer_covered.txt")
    check e.activeWindow.viewerEntry.isNone
    check e.activeWindow.tabBufferId == textBuf.id
    check e.activeBuffer == textBuf

  test ":b <number> to the tab under an in-place viewer closes the viewer":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    require e.activeWindow.viewerEntry.isSome
    require e.activeWindow.tabBufferId == textBuf.id

    check e.switchToBuffer($textBuf.id.int)
    check e.activeWindow.viewerEntry.isNone
    check e.activeWindow.tabBufferId == textBuf.id

  test ":bfirst closes an in-place viewer covering the first tab":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    discard registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(textBuf.id).isOk
    require e.activeWindow.tabBufferId == textBuf.id
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    require e.activeWindow.viewerEntry.isSome
    require e.listedBuffers.len == 2

    e.switchToFirstBuffer()

    check e.activeWindow.viewerEntry.isNone
    check e.activeWindow.tabBufferId == textBuf.id

suite ":restart and the frontend":
  test ":restart quits to start again":
    let e = createTestEditor()
    e.canRestart()
    check e.quits("restart")
    check e.state.restartRequested

  test ":restart keeps the session when moe cannot start again":
    let e = createTestEditor()
    e.state.restartBlocker = proc(): string =
      "the start directory is unknown"
    for command in ["restart", "restart!"]:
      let beeps = e.state.beepCount
      check not e.quits(command)
      check e.state.statusMessage == "Cannot restart: the start directory is unknown"
      check not e.state.restartRequested
      # The refusal fails the command, so a mapping stops there.
      check e.state.beepCount > beeps

  test ":restart with no frontend to start moe again is E319":
    let e = createTestEditor()
    for command in ["restart", "restart!"]:
      check not e.quits(command)
      check e.state.statusMessage ==
        "E319: Sorry, the command is not available in this version"
      check not e.state.restartRequested

  test "A host taking quits does not get a :restart moe cannot do":
    let e = createTestEditor()
    var quits = 0
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      if r.kind == hrQuit:
        inc quits
        return true
    for command in ["restart", "restart!"]:
      let beeps = e.state.beepCount
      discard e.quits(command)
      check e.state.statusMessage ==
        "E319: Sorry, the command is not available in this version"
      check e.state.beepCount > beeps
    check quits == 0

suite "WindowView - what a window draws":
  test "a plain window draws its tab":
    let e = createTestEditor()
    let win = e.activeWindow
    let textBuf = e.buffers[0]
    check e.isShowingTab(win, win.tabBufferId)

    # A window parked on one tab does not present another.
    discard registerFakeTerminal(e, "bash")
    let termBuf = e.buffers[^1]
    require win.tabBufferId == termBuf.id
    check not e.isShowingTab(win, textBuf.id)

  test "an in-place viewer covers the tab, so the tab is not being shown":
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    )
    let win = e.activeWindow
    require win.viewerEntry.isSome
    # Parked on the tab, yet the tab's own view is not what is on screen.
    require win.tabBufferId == textBuf.id
    check not e.isShowingTab(win, textBuf.id)

  test "a split viewer covers its tab as an in-place one does":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpVSplit,
    )
    let win = e.activeWindow
    require win.viewerEntry.isSome
    require win.viewerEntry.get.placement == vpVSplit
    # The split is on the session's tab, but the listing is what is on screen.
    require win.tabBufferId == termBuf.id
    check not e.isShowingTab(win, termBuf.id)

  test "a live session is its tab, and so is its scrollback snapshot":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(termBuf.id).isOk
    let win = e.activeWindow

    # Live (tsmInput): the grid stands for the tab.
    require win.modeState.terminalSubMode == tsmInput
    check e.isShowingTab(win, termBuf.id)

    # Browsing (tsmNormal): still the tab's own content, so re-select keeps it.
    discard e.enterNormal()
    require win.modeState.terminalSubMode == tsmNormal
    check e.isShowingTab(win, termBuf.id)

  test "a foreign mode over its own tab is not showing the tab":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(termBuf.id).isOk
    let win = e.activeWindow
    require win.viewerEntry.isNone
    require win.tabBufferId == termBuf.id

    # A FileTree pane draws the tree, not the tab underneath it.
    win.modeState =
      ModeState(kind: mskFileTree, fileTree: newFileTreeState(getTempDir()))
    check not e.isShowingTab(win, termBuf.id)

  test ":b at the tab under a foreign mode switches instead of reporting already-there":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    require e.tryActivateBuffer(termBuf.id).isOk
    require e.activeWindow.tabBufferId == termBuf.id
    e.activeWindow.modeState =
      ModeState(kind: mskFileTree, fileTree: newFileTreeState(getTempDir()))
    require not e.isShowingTab(e.activeWindow, termBuf.id)

    # The tab is not what is drawn, so the command must run and rebuild the mode.
    check e.switchToBuffer("bash")
    check e.activeWindow.tabBufferId == termBuf.id
    check e.activeWindow.modeState.kind != mskFileTree

  test "moveWindowToTab onto the tab a split viewer covers ends the viewer":
    let e = createTestEditor()
    let termBuf = registerFakeTerminal(e, "bash")
    let bmState = newBufferManagerState()
    bmState.updateEntries(e.getBufferInfos(e.commandTab().id))
    discard e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpVSplit,
    )
    let win = e.activeWindow
    require win.viewerEntry.isSome
    require win.tabBufferId == termBuf.id

    # The session is covered, not drawn, so the move runs as it would in place.
    check e.moveWindowToTab(win, termBuf) == tabMoved

    check win.viewerEntry.isNone
    check win.mode == EditorMode.Terminal
    check win.modeState.kind == mskTerminal

suite "Terminal tabs - the status line names the session":
  proc drawnScreen(e: Editor): seq[string] =
    ## The rows of the frame, without the tab lines.
    e.showTabLine = false
    var buffer = newBuffer(120, 24)
    buffer.area = Rect(x: 0, y: 0, width: 120, height: 24)
    e.advanceLayoutForFrame(buffer)
    e.renderSplitView(buffer)
    e.renderBottomLines(buffer)
    for y in 0 ..< 24:
      var row = ""
      for x in 0 ..< 120:
        row.add buffer[x, y].symbol
      result.add row

  proc names(e: Editor, name: string): bool =
    e.drawnScreen.anyIt(name in it)

  test "in Terminal-Input, Terminal-Normal and Visual, with either status line":
    for multiple in [true, false]:
      let e = createTestEditor()
      e.multiStatusLine = multiple
      discard registerFakeTerminal(e, "bash")
      discard registerFakeTerminal(e, "bash")
      check e.names("[Terminal: bash (1)]")
      discard e.enterNormal()
      check e.names("[Terminal: bash (1)]")
      e.press("v")
      check e.names("[Terminal: bash (1)]")
      check not e.names("[No Name]")

  test "each window names its own session":
    let e = createTestEditor()
    discard registerFakeTerminal(e, "bash")
    require e.hsplit().isOk
    discard registerFakeTerminal(e, "bash")
    check e.names("[Terminal: bash]")
    check e.names("[Terminal: bash (1)]")

  test "the command line names Terminal but not Terminal-Normal, as in Neovim":
    let e = createTestEditor()
    discard registerFakeTerminal(e, "bash")
    check e.modeMessage == "-- TERMINAL --"
    discard e.enterNormal()
    check e.modeMessage == ""
    check e.state.statusMessage == ""
    e.press("v")
    check e.modeMessage == "-- VISUAL --"

  test "Visual in Terminal-Normal names the session":
    let e = createTestEditor()
    discard registerFakeTerminal(e, "bash")
    discard e.enterNormal()
    e.press("v")
    check e.activeWindow.buffer == e.tabBuffer(e.activeWindow)
    let buffers = e.statusBuffers(e.activeWindow)
    check buffers.view == e.activeWindow.buffer
    check buffers.shown == e.tabBuffer(e.activeWindow)

  test "not under the FileTree sidebar":
    let e = createTestEditor()
    discard registerFakeTerminal(e, "bash")
    e.toggleFileTree(none(string), e.activeBuffer)
    require e.focusFileTreeWindow()
    check e.statusBuffers(e.activeWindow).shown.displayName.isNone

suite "Terminal tabs - the default colors are the theme's":
  proc themedEditor(): Editor =
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    result = newEditor(config)
    result.syncActiveWindow()

  proc drawn(e: Editor): Buffer =
    e.showTabLine = false
    result = newBuffer(80, 24)
    result.area = Rect(x: 0, y: 0, width: 80, height: 24)
    e.advanceLayoutForFrame(result)
    e.renderSplitView(result)

  test "Terminal-Input: on the text and past it":
    let e = themedEditor()
    require normalStyle().bg.kind != Default
    let state = fakeTerminalState()
    state.grid.processOutput("plain \x1b[41mred\x1b[0m")
    discard registerFakeTerminal(e, "bash", state)
    let buffer = e.drawn

    check buffer[0, 0].style.bg == normalStyle().bg
    check buffer[0, 0].style.fg == normalStyle().fg
    check buffer[6, 0].style.bg == ColorValue(kind: Indexed256, indexed256: 1'u8)
    check buffer[40, 0].style.bg == normalStyle().bg
    check buffer[0, 5].style.bg == normalStyle().bg

  test "Terminal-Normal: on the text and past it":
    let e = themedEditor()
    e.state.showCursorLine = false
    require normalStyle().bg.kind != Default
    discard e.browsing("plain \x1b[41mred\x1b[0m\r\nnext")
    let buffer = e.drawn

    check buffer[2, 1].style.bg == normalStyle().bg
    check buffer[2, 1].style.fg == normalStyle().fg
    check buffer[6, 0].style.bg == ColorValue(kind: Indexed256, indexed256: 1'u8)
    check buffer[40, 1].style.bg == normalStyle().bg

suite "Terminal tabs - rows cut from the scrollback":
  proc lines(prefix: string, count: int): string =
    for i in 0 ..< count:
      result.add "\r\n" & prefix & $i

  test "a jump and a mark in Terminal-Normal stay on their row as the scrollback is cut":
    ## The rows a full scrollback cut go from the top of the session's text on
    ## the next Terminal-Normal, moving what sits on rows, as in Neovim.
    let e = createTestEditor()
    let text = e.buffers[0]
    let term = registerFakeTerminal(e, "bash")
    let session = e.terminalStates[term.id]
    session.grid.maxScrollback = 30
    # 40 rows on a 24-row screen: 16 go into the scrollback.
    session.grid.processOutput(lines("R", 40)[2 .. ^1])
    let win = e.activeWindow
    discard e.enterNormal()
    require term.getLine(20) == "R20"
    win.cursor = BufferPosition(line: 3, column: 0)
    e.press("mb")
    win.cursor = BufferPosition(line: 20, column: 0)
    e.press("ma")
    e.runCommand("b " & $text.id.int)
    e.runCommand("b " & $term.id.int)
    require win.isBrowsingTerminal
    e.press("i")
    require win.mode == EditorMode.Terminal

    # 30 more rows: the scrollback passes 30 and its first 16 rows go.
    session.grid.processOutput(lines("S", 30))
    require session.grid.scrollbackDropped == 16
    discard e.enterNormal()

    check term.getLine(0) == "R16"
    check term.getLine(4) == "R20"
    check term.namedMarks['a'] == some(BufferPosition(line: 4, column: 0))
    # Its row was cut.
    check term.namedMarks['b'].isNone
    check e.state.jumpList.list.anyIt(
      it == JumpPosition(bufferId: term.id, line: 4, column: 0)
    )
    check not term.isModified

  test "a bookmark moves with the marks when more rows are cut than were scrollback":
    ## Past the scrollback the text held, the rows cut were its screen's: what
    ## the text's edits move goes as far as the marks and jumps.
    let e = createTestEditor()
    let term = registerFakeTerminal(e, "bash")
    let session = e.terminalStates[term.id]
    session.grid.maxScrollback = 30
    # 30 rows on a 24-row screen: 6 go into the scrollback.
    session.grid.processOutput(lines("R", 30)[2 .. ^1])
    let win = e.activeWindow
    discard e.enterNormal()
    require term.getLine(20) == "R20"
    win.cursor = BufferPosition(line: 20, column: 0)
    e.press("ma")
    term.toggleBookmark(3)
    term.toggleBookmark(20)
    e.press("i")
    require win.mode == EditorMode.Terminal

    # 40 more rows: 16 go from the top, 10 more than the 6 of scrollback.
    session.grid.processOutput(lines("S", 40))
    require session.grid.scrollbackDropped == 16
    discard e.enterNormal()

    check term.getLine(4) == "R20"
    check term.namedMarks['a'] == some(BufferPosition(line: 4, column: 0))
    # The one on a row cut goes.
    check term.bookmarks == @[4]

  test "every row the text held can be cut":
    let e = createTestEditor()
    let term = registerFakeTerminal(e, "bash")
    let session = e.terminalStates[term.id]
    session.grid.maxScrollback = 30
    session.grid.processOutput(lines("R", 30)[2 .. ^1])
    let win = e.activeWindow
    discard e.enterNormal()
    require term.len == 30
    win.cursor = BufferPosition(line: 20, column: 0)
    e.press("ma")
    term.toggleBookmark(20)
    e.press("i")
    require win.mode == EditorMode.Terminal

    # 100 more rows: 76 go, past the 30 the text held.
    session.grid.processOutput(lines("S", 100))
    require session.grid.scrollbackDropped == 76
    discard e.enterNormal()

    check term.len == 54
    check term.getLine(0) == "S46"
    check term.getLine(53) == "S99"
    check term.namedMarks['a'].isNone
    check term.bookmarks.len == 0
    check not term.isModified

  test "a jump from the running job lands on the job's last line after the cut":
    let e = createTestEditor()
    let text = e.buffers[0]
    let term = registerFakeTerminal(e, "bash")
    let session = e.terminalStates[term.id]
    session.grid.maxScrollback = 30
    session.grid.processOutput(lines("R", 40)[2 .. ^1])
    let win = e.activeWindow
    require win.mode == EditorMode.Terminal
    check e.tryActivateBuffer(text.id).isOk
    require e.state.jumpList.list[^1] == JumpPosition(bufferId: term.id, line: 39)
    check e.tryActivateBuffer(term.id).isOk
    require win.mode == EditorMode.Terminal

    session.grid.processOutput(lines("S", 30))
    discard e.enterNormal()

    check term.getLine(23) == "R39"
    check e.state.jumpList.list.anyIt(
      it == JumpPosition(bufferId: term.id, line: 23, column: 0)
    )

  test "Terminal-Normal over the alternate screen shows the scrollback above it":
    let e = createTestEditor()
    let term = registerFakeTerminal(e, "bash")
    let session = e.terminalStates[term.id]
    session.grid.processOutput(lines("R", 30)[2 .. ^1])
    let scrollback = session.grid.scrollbackBuffer.len
    require scrollback > 0
    session.grid.processOutput("\x1b[?1049h\x1b[HALT")

    discard e.enterNormal()

    check term.getLine(0) == "R0"
    check term.len == scrollback + 1
    check term.getLine(term.len - 1) == "ALT"
