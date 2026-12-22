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

## Tests for pollTerminalSessions: every live session is drained, whether or
## not it is on screen, and one terminal exiting must not skip the remaining
## sessions in the same frame.

import std/[unittest, options, posix, tables, strutils]

import pkg/results
from pkg/celina import Rect

import ../src/moe {.all.}
import
  ../src/moepkg/[
    editor, config, types, modes, handler, key_bindings, viewer_mode, buffer_manager,
    window_manager,
  ]
import ../src/moepkg/terminal/[pty, ansi_parser]
import ../src/moepkg/buffer/core

proc createTestEditor(): Editor =
  let config = newEditorConfig()
  result = newEditor(config)
  result.syncActiveWindow()

proc exitedTerminalState(): TerminalState =
  ## Fake TerminalState whose PTY is pre-closed and whose shell already exited.
  ## `pollOutput` short-circuits on a closed PTY, so pollTerminalSessions
  ## observes the pre-set `exitCode` and triggers closeTerminalBuffer without
  ## going through a real PTY.
  TerminalState(
    pty: PtyHandle(masterFd: -1, childPid: Pid(0), closed: true),
    grid: newTerminalGrid(80, 24),
    exitCode: some(0),
    waitingForCtrlN: false,
    needsBufferRefresh: false,
  )

proc registerExitedTerminalInWindow(
    e: Editor, window: EditorWindow, command: string
): TextBuffer =
  ## Attach a pre-exited terminal buffer to `window` and register it in
  ## `e.terminalStates`, mirroring the state pollTerminalSessions sees when a
  ## shell has just quit.
  result = newTextBuffer("")
  result.displayName = some("[Terminal: " & command & "]")
  e.addBuffer(result)
  e.terminalStates[result.id] = exitedTerminalState()
  e.terminalStates[result.id].text = result
  window.setTab(result)
  window.modeState = ModeState(kind: mskTerminal, terminal: e.terminalStates[result.id])
  window.mode = EditorMode.Terminal

proc addSecondWindow(e: Editor): EditorWindow =
  ## Add a second window sharing the first window's viewport dimensions so
  ## `calculateTerminalAreaDimensions` returns positive values for both.
  let first = e.windowManager.windows[0]
  result = EditorWindow(
    viewBuffer: first.buffer,
    tabBufferId: first.buffer.id,
    viewport: ViewPort(topLine: 0, leftCell: 0, width: 80, height: 12, x: 0, y: 12),
    cursor: BufferPosition(line: 0, column: 0),
    mode: EditorMode.Normal,
    previousMode: EditorMode.Normal,
    screenCursor: CursorPosition(x: 0, y: 0),
    wrapCountCache: WrapCountCache(),
  )
  e.windowManager.windows.add(result)

proc idleTerminalState(): TerminalState =
  ## Closed PTY without exit code: resizable without I/O, never seen as exited.
  TerminalState(
    pty: PtyHandle(masterFd: -1, childPid: Pid(0), closed: true),
    grid: newTerminalGrid(80, 24),
    exitCode: none(int),
    waitingForCtrlN: false,
    needsBufferRefresh: false,
  )

proc registerIdleTerminalInWindow(
    e: Editor, window: EditorWindow, command: string
): TextBuffer =
  ## Attach an idle session to `window`, as a live tab would look to the poll.
  result = newTextBuffer("")
  result.displayName = some("[Terminal: " & command & "]")
  e.addBuffer(result)
  e.terminalStates[result.id] = idleTerminalState()
  e.terminalStates[result.id].text = result
  window.setTab(result)
  window.modeState = ModeState(kind: mskTerminal, terminal: e.terminalStates[result.id])
  window.mode = EditorMode.Terminal

proc parkSession(window: EditorWindow, termBuf: TextBuffer, session: TerminalState) =
  ## Share an already registered session with `window`, as `:b N` does.
  window.setTab(termBuf)
  window.modeState = ModeState(kind: mskTerminal, terminal: session)
  window.mode = EditorMode.Terminal

suite "pollTerminalSessions - multi-window regression":
  test "One terminal exit does not skip a second terminal's teardown":
    ## Regression for the `return`-inside-the-loop bug. When two windows are
    ## each showing a Terminal buffer and both shells have exited by the time
    ## pollTerminalSessions runs, both must be torn down in this frame — not
    ## just the first one the loop visits.
    let e = createTestEditor()

    let w1 = e.windowManager.windows[0]
    let w2 = e.addSecondWindow()

    let t1 = e.registerExitedTerminalInWindow(w1, "bash")
    let t2 = e.registerExitedTerminalInWindow(w2, "htop")
    let t1Id = t1.id
    let t2Id = t2.id

    check e.terminalStates.hasKey(t1Id)
    check e.terminalStates.hasKey(t2Id)
    check w1.mode == EditorMode.Terminal
    check w2.mode == EditorMode.Terminal

    e.pollTerminalSessions()

    # Both terminals must be torn down. With the previous `return`, only the
    # first would be, and t2's state would linger until the next frame.
    check not e.terminalStates.hasKey(t1Id)
    check not e.terminalStates.hasKey(t2Id)
    # As :bd, the first teardown closes its window and the second keeps the
    # last one, which leaves Terminal mode.
    check e.windowManager.windows.len == 1
    check e.activeWindow.mode != EditorMode.Terminal

suite "pollTerminalSessions - tab pages":
  test "An exited shell stays while a window in another tab page browses it":
    let e = createTestEditor()
    let first = e.windowManager.windows[0]
    let browsing = EditorWindow(
      viewBuffer: first.buffer,
      tabBufferId: first.buffer.id,
      viewport: ViewPort(width: 80, height: 24),
      mode: EditorMode.Normal,
      previousMode: EditorMode.Normal,
      wrapCountCache: WrapCountCache(),
    )
    e.tabPages.add EditorWindowManager(windows: @[browsing])
    let termBuf = e.registerExitedTerminalInWindow(browsing, "bash")
    browsing.modeState.terminal.inTerminalNormal = true

    e.pollTerminalSessions()

    check e.terminalStates.hasKey(termBuf.id)
    check e.tabPages.len == 2

suite "pollTerminalSessions - sub-mode round trip":
  proc singleTerminalEditor(): Editor =
    result = createTestEditor()
    discard
      result.registerExitedTerminalInWindow(result.windowManager.windows[0], "bash")
    result.state.mode = EditorMode.Terminal
    result.syncActiveWindow()

  test "Teardown still finds the session after a Normal-Input round trip":
    ## The sub-mode transitions swap `window.buffer`, so keying teardown off
    ## the window's current buffer left an exited shell's tab open for good.
    let e = singleTerminalEditor()
    let w = e.windowManager.windows[0]
    let termBufId = w.buffer.id
    let session = w.modeState.terminal
    let exitCode = session.exitCode
    session.exitCode = none(int)

    discard
      e.handleKeyCombo(KeyCombo(isSpecial: false, char: "\\", modifiers: {kmCtrl}))
    discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: "n", modifiers: {kmCtrl}))
    check w.modeState.terminalSubMode == tsmNormal

    discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: "i", modifiers: {}))
    check w.modeState.terminalSubMode == tsmInput
    # The window is back on the registered buffer, not a fresh one.
    check w.buffer.id == termBufId

    session.exitCode = exitCode
    e.pollTerminalSessions()

    check not e.terminalStates.hasKey(termBufId)
    check w.mode != EditorMode.Terminal

  test "q in Terminal-Normal closes the tab of an exited shell":
    let e = singleTerminalEditor()
    let w = e.windowManager.windows[0]
    let termBufId = w.buffer.id

    discard
      e.handleKeyCombo(KeyCombo(isSpecial: false, char: "\\", modifiers: {kmCtrl}))
    discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: "n", modifiers: {kmCtrl}))
    check w.modeState.terminalSubMode == tsmNormal

    discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: "q", modifiers: {}))

    check not e.terminalStates.hasKey(termBufId)
    check w.mode != EditorMode.Terminal

  test "An exited shell stays while a window selects in its scrollback":
    let e = createTestEditor()
    let w = e.windowManager.windows[0]
    let termBuf = e.registerExitedTerminalInWindow(w, "bash")
    w.modeState.terminal.inTerminalNormal = true
    w.mode = EditorMode.Visual

    e.pollTerminalSessions()

    check e.terminalStates.hasKey(termBuf.id)

  test "An exited shell stays while any window on it browses the scrollback":
    let e = createTestEditor()
    let w1 = e.windowManager.windows[0]
    let termBuf = e.registerExitedTerminalInWindow(w1, "bash")
    let w2 = e.addSecondWindow()
    w2.modeState = ModeState(kind: mskTerminal, terminal: e.terminalStates[termBuf.id])
    w2.modeState.terminal.inTerminalNormal = true
    w2.mode = EditorMode.Terminal

    e.pollTerminalSessions()

    check e.terminalStates.hasKey(termBuf.id)

    w2.modeState.terminal.inTerminalNormal = false
    e.pollTerminalSessions()

    check not e.terminalStates.hasKey(termBuf.id)

  test "An exited shell stays while a viewer covers the window browsing it":
    ## Closing the viewer goes back to the scrollback the window was browsing.
    let e = createTestEditor()
    let w = e.windowManager.windows[0]
    let termBuf = e.registerExitedTerminalInWindow(w, "bash")
    w.modeState.terminal.inTerminalNormal = true
    w.mode = EditorMode.Normal
    e.syncActiveWindow()
    let bmState = newBufferManagerState()
    require e.enterViewerMode(
      EditorMode.BufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpInPlace,
    ).isOk

    e.pollTerminalSessions()
    check e.terminalStates.hasKey(termBuf.id)

    e.closeLiveViewer()
    check w.isBrowsingTerminal
    e.pollTerminalSessions()
    check e.terminalStates.hasKey(termBuf.id)

  test "A viewer's own split does not keep an exited shell":
    ## It only copied the tab of the window it split from.
    let e = createTestEditor()
    let textBuf = e.buffers[0]
    let w = e.windowManager.windows[0]
    let termBuf = e.registerExitedTerminalInWindow(w, "bash")
    w.modeState.terminal.inTerminalNormal = true
    w.mode = EditorMode.Normal
    e.syncActiveWindow()
    let bmState = newBufferManagerState()
    require e.enterViewerMode(
      EditorMode.BufferManager,
      ModeState(kind: mskBufferManager, bufferManager: bmState),
      bmState.createBufferManagerTextBuffer(),
      vpVSplit,
    ).isOk
    require e.activeWindow != w
    require e.activeWindow.tabBufferId == termBuf.id
    e.windowManager.activateWindow(e.windowManager.windows.find(w))
    e.syncActiveWindow()
    require e.tryActivateBuffer(textBuf.id).isOk

    e.pollTerminalSessions()

    check not e.terminalStates.hasKey(termBuf.id)

suite "pollTerminalSessions - PTY size":
  test "the PTY follows the smallest window showing the session":
    ## Several windows can share one session; the size must fit them all.
    let e = createTestEditor()
    e.state.showTabLine = false
    let w1 = e.windowManager.windows[0]
    let termBuf = e.registerIdleTerminalInWindow(w1, "bash")
    let session = e.terminalStates[termBuf.id]

    # Narrower window below: bottom one is 12 - steady(1), w1 keeps 20 rows.
    let w2 = e.addSecondWindow()
    w2.viewport.width = 60
    parkSession(w2, termBuf, session)

    e.pollTerminalSessions()

    check session.grid.cols == 60
    check session.grid.rows == 11

  test "a browsing window keeps voting, so Ctrl-\\ Ctrl-N sends no SIGWINCH":
    let e = createTestEditor()
    e.state.showTabLine = false
    let w1 = e.windowManager.windows[0]
    let termBuf = e.registerIdleTerminalInWindow(w1, "bash")
    let session = e.terminalStates[termBuf.id]

    let w2 = e.addSecondWindow()
    w2.viewport.width = 60
    parkSession(w2, termBuf, session)

    e.pollTerminalSessions()
    check session.grid.cols == 60
    check session.grid.rows == 11

    # w2 enters Terminal-Normal. Were browsing windows skipped, the size
    # would jump to 80x20 on every sub-mode round trip.
    w2.modeState.terminal.inTerminalNormal = true
    e.pollTerminalSessions()
    check session.grid.cols == 60
    check session.grid.rows == 11

suite "pollTerminalSessions - a backgrounded session keeps running":
  proc openTerminalState(): TerminalState =
    ## A session whose PTY looks open but is safe to poll: the fd is /dev/null,
    ## so `pollOutput` reads EOF rather than blocking on a real child.
    TerminalState(
      pty: PtyHandle(
        masterFd: posix.open("/dev/null".cstring, O_RDONLY),
        childPid: Pid(999999),
        closed: false,
      ),
      grid: newTerminalGrid(80, 24),
      exitCode: none(int),
      waitingForCtrlN: false,
      needsBufferRefresh: false,
    )

  test "a session on a background tab is still drained":
    ## Backgrounded sessions still need `pollOutput`, or a queued paste
    ## strands and eventually blocks the child in write().
    let e = createTestEditor()
    let w = e.windowManager.windows[0]

    let termBuf = newTextBuffer("")
    termBuf.displayName = some("[Terminal: bash]")
    e.addBuffer(termBuf)
    let session = openTerminalState()
    e.terminalStates[termBuf.id] = session
    w.setTab(termBuf)
    w.modeState = ModeState(kind: mskTerminal, terminal: session)
    w.mode = EditorMode.Terminal
    e.state.mode = EditorMode.Terminal
    e.syncActiveWindow()
    defer:
      session.pty.closePty()

    # Move the window to another tab; the session stays alive in the map.
    let other = newTextBuffer("")
    e.addBuffer(other)
    check e.tryActivateBuffer(other.id).isOk
    check e.terminalStates.hasKey(termBuf.id)
    check w.mode != EditorMode.Terminal

    # Queue more than one flush can push out, the way a large paste does.
    let payload = "x".repeat(maxPtyWriteBytesPerFlush * 2)
    require session.pty.queueWrite(payload, wcDroppable).isOk
    let pendingBefore = session.pty.pendingWriteBytes
    require pendingBefore > 0

    e.pollTerminalSessions()

    check session.pty.pendingWriteBytes < pendingBefore

  test "a backgrounded session that exited is torn down":
    ## As Vim wipes out a hidden shell that exits, rather than keeping a tab
    ## that a visit would only close.
    let e = createTestEditor()
    let w = e.windowManager.windows[0]
    let termBuf = e.registerExitedTerminalInWindow(w, "bash")
    let termBufId = termBuf.id

    let other = newTextBuffer("")
    e.addBuffer(other)
    check e.tryActivateBuffer(other.id).isOk

    e.pollTerminalSessions()

    check not e.terminalStates.hasKey(termBufId)
    check e.bufferIndexById(termBufId) < 0
    check w.tabBufferId == other.id

  test "leaving the scrollback of an exited shell tears it down":
    ## As Vim's 'nohidden' unloads a finished terminal no window shows.
    let e = createTestEditor()
    let w = e.windowManager.windows[0]
    let termBuf = e.registerExitedTerminalInWindow(w, "bash")
    let termBufId = termBuf.id
    w.modeState.terminal.inTerminalNormal = true
    w.mode = EditorMode.Normal
    e.syncActiveWindow()

    e.pollTerminalSessions()
    require e.terminalStates.hasKey(termBufId)

    let other = newTextBuffer("")
    e.addBuffer(other)
    check e.tryActivateBuffer(other.id).isOk

    e.pollTerminalSessions()

    check not e.terminalStates.hasKey(termBufId)
    check e.bufferById(termBufId).isNone
    check w.tabBufferId == other.id

  test "a backgrounded session is not resized":
    ## No window shows the session, so the grid must stay as it was.
    let e = createTestEditor()
    let w = e.windowManager.windows[0]

    let termBuf = newTextBuffer("")
    termBuf.displayName = some("[Terminal: bash]")
    e.addBuffer(termBuf)
    let session = TerminalState(
      pty: PtyHandle(masterFd: -1, childPid: Pid(0), closed: true),
      grid: newTerminalGrid(80, 24),
      exitCode: none(int),
      waitingForCtrlN: false,
      needsBufferRefresh: false,
    )
    e.terminalStates[termBuf.id] = session
    w.setTab(termBuf)
    w.modeState = ModeState(kind: mskTerminal, terminal: session)
    w.mode = EditorMode.Terminal
    e.state.mode = EditorMode.Terminal
    e.syncActiveWindow()

    # Move the window to another tab; the session stays alive in the map.
    let other = newTextBuffer("")
    e.addBuffer(other)
    check e.tryActivateBuffer(other.id).isOk
    check e.terminalStates.hasKey(termBuf.id)
    check w.mode != EditorMode.Terminal

    e.pollTerminalSessions()

    check e.terminalStates.hasKey(termBuf.id)
    check session.grid.cols == 80
    check session.grid.rows == 24

suite "runFrame - a write waiting in place":
  test "a frame while a write waits leaves the terminals, the start-up windows and the frontend alone":
    let e = createTestEditor()
    let window = e.windowManager.windows[0]
    let termBuf = e.registerExitedTerminalInWindow(window, "bash")
    e.state.startUpWindowsDone = false
    e.waitingInPlace = true

    check not e.runFrame(Rect(x: 0, y: 0, width: 80, height: 24))
    check e.terminalStates.hasKey(termBuf.id)
    check not e.state.startUpWindowsDone

    e.waitingInPlace = false

    check e.runFrame(Rect(x: 0, y: 0, width: 80, height: 24))
    check not e.terminalStates.hasKey(termBuf.id)
    check e.state.startUpWindowsDone
