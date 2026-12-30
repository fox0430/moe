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

when not defined(posix):
  {.error: "moe supports POSIX platforms only".}

import std/[strformat, os, options, tables, monotimes]

import pkg/[celina, results, chronos]
from std/posix import
  EINTR, FD_SET, FD_ZERO, STDERR_FILENO, STDIN_FILENO, STDOUT_FILENO, SIGTTOU, Sigset,
  TFdSet, Timeval, errno, isatty, select
from std/termios import tcFlush, TCIFLUSH

import
  moepkg/[
    editor, editor_window_layout, handler, logger, cmdline, lsp_integration, config,
    config_loader, deadly_signals, emergency, key_router, terminal_mode,
    recovery_format, recovery_index, recovery_notice, signal_watcher, terminal_command,
    editor_file_jobs, editor_persist, editor_redraw, piped_stdin, restart_exec,
  ]
import moepkg/command_handlers/[command_mode_handler, startup_commands, startup_files]
from moepkg/picker/matching import setMainBusy

when defined(moeRedrawCheck):
  import moepkg/redraw_check

  var frameCheck = newRedrawCheck()

proc toCursorStyle(ct: CursorType): CursorStyle =
  ## Convert config CursorType to celina CursorStyle
  case ct
  of ctTerminalDefault: CursorStyle.Default
  of ctBlinkBlock: CursorStyle.BlinkingBlock
  of ctBlinkIbeam: CursorStyle.BlinkingBar
  of ctNonBlinkBlock: CursorStyle.SteadyBlock
  of ctNonBlinkIbeam: CursorStyle.SteadyBar

proc isBrowsed(e: Editor, id: BufferId): bool =
  ## Whether the session parked on `id` is in Terminal-Normal with a window on
  ## it, counting one a viewer covers in place: closing the viewer resumes it.
  ## A viewer's own split only copied the tab. Without one the session goes as
  ## Vim's 'nohidden' unloads a finished terminal.
  if not e.terminalStates[id].inTerminalNormal:
    return false
  for window in e.allWindows:
    if window.tabBufferId == id and
        (window.viewerEntry.isNone or window.viewerEntry.get.placement == vpInPlace):
      return true
  false

proc pollTerminalSessions*(e: Editor) =
  ## Drain every live Terminal session's PTY, resize the ones on screen and
  ## tear down the ones that exited. Called on every frame.
  ##
  ## Follows `e.terminalStates`, not the windows: a backgrounded session is in
  ## no window of the current tab page, and a child whose output nobody drains
  ## blocks in write().
  var exited: seq[BufferId]
  for id, session in e.terminalStates:
    let printed = session.pollOutput()

    # A session that exited takes its tab, on screen or not, as Vim wipes out a
    # finished shell — but not while a window browses it in Terminal-Normal.
    if session.exitCode.isSome and not e.isBrowsed(id):
      # After the loop: teardown mutates the table this one is walking.
      exited.add(id)
      continue

    # Size to the smallest window showing the session; layout order says
    # nothing about which size fits them all.
    let dimensions = e.minimumTerminalAreaDimensions(id)
    if dimensions.isNone:
      # Backgrounded: no size to follow, nothing to draw.
      continue
    if printed:
      e.requestRedraw(rrTerminal)

    # Sizing follows the window, not the sub-mode.
    let (expectedCols, expectedRows) = dimensions.get
    if expectedCols > 0 and expectedRows > 0 and
        (expectedCols != session.grid.cols or expectedRows != session.grid.rows):
      session.resize(expectedCols, expectedRows)
      e.requestRedraw(rrTerminal)

  for id in exited:
    e.closeTerminalBuffer(id)
    e.requestRedraw(rrTerminal)

proc handleStartUpWindows(e: Editor, termWidth, termHeight: int) =
  ## Execute startup window actions on the first frame, when the terminal size
  ## is known.
  ## Called once; guards itself with `startUpWindowsDone`.
  if e.state.startUpWindowsDone:
    return
  e.state.startUpWindowsDone = true

  # Apply the real terminal size to the startup window layout and sync
  # screenSize so the subsequent render does not re-trigger resizeWindows.
  e.applyStartUpScreenSize(termWidth, termHeight)

  # Open file tree sidebar if configured
  if e.config.startUpFileTree.enable:
    # The file opened stays focused, as `NERDTree | wincmd p` does
    e.toggleFileTree(none(string), e.activeBuffer(), focus = false)

type Death = object ## Why the editor is leaving without the user asking it to.
  exception: ref Exception ## What ended the loop, if anything did.
  case kind: ContinuityKind
  of ckSignal:
    signal: cint
  of ckCrash, ckUnknown:
    discard

proc isIoFailure(e: ref Exception): bool =
  ## What a terminal that is gone raises.
  e of IOError or e of OSError or e of TerminalError

proc crashDeath(e: ref Exception): Death =
  ## Prefer a taken signal as the cause: a closed terminal fails tty I/O often
  ## before SIGHUP arrives, so an I/O crash waits briefly for one.
  var sig = takenSignal()
  if sig == 0 and e.isIoFailure and signalWatcherRunning():
    sig = waitForTakenSignal(200.milliseconds)
  if sig == 0:
    Death(kind: ckCrash, exception: e)
  else:
    Death(kind: ckSignal, signal: sig, exception: e)

proc detail(death: Death): string =
  case death.kind
  of ckSignal:
    if death.exception.isNil:
      signalName(death.signal)
    else:
      signalName(death.signal) & ": " & death.exception.msg
  of ckCrash, ckUnknown:
    if death.exception.isNil: "" else: death.exception.msg

proc leave(death: Death) {.noreturn.} =
  ## Die of the signal so the parent sees `WIFSIGNALED`; otherwise `quit(1)`.
  if death.kind == ckSignal:
    reraiseAsDeath(death.signal)
  quit(1)

proc writeExitReports(editor: Editor, first = 0) =
  ## Print the reports from `first` on once the screen is gone: the owed work's
  ## before teardown (which may block), then those teardown added. SIGPIPE is
  ## ignored, so a closed stderr only raises.
  try:
    for i in first ..< editor.state.exitReports.len:
      stderr.writeLine "moe: " & editor.state.exitReports[i]
  except IOError:
    discard

const DrainLimit = 5.seconds
  ## How long an exit waits for a stalled terminal. Well inside the watcher's
  ## finish deadline, so the report and the teardown still run.

proc waitUntilWritable(fd: cint, limit: Duration, answered: cint = 0): bool =
  ## Whether `fd` takes output, or can never take any, within `limit`. A taken
  ## signal ends the wait, unless it is `answered`, the one being died of.
  let deadline = Moment.now() + limit
  while true:
    var
      fds: TFdSet
      slice = Timeval(tv_usec: 50_000)
    FD_ZERO(fds)
    FD_SET(fd, fds)
    # Not `poll`: Darwin's `poll` rejects ttys.
    let ready = select(fd + 1, nil, fds.addr, nil, slice.addr)
    if ready > 0 or (ready < 0 and errno != EINTR):
      return true
    if takenSignal() != answered or Moment.now() >= deadline:
      return false

var preserving = none(Death)
  ## Set once, so a nested death cannot restart the sequence or change the exit.

proc preserveAndExit(
    editor: Editor,
    app: AsyncApp,
    death: Death,
    cmdLineConfig: CmdLineConfig,
    log: Logger,
) {.noreturn.} =
  ## Save unsaved buffers to recovery files, restore the terminal and leave.
  ## The single exit for both crashes and signals. Nothing is saved once the
  ## user quit, and the user's own files are never written. Recovery files are
  ## not fsynced: the process is dying, not the kernel.
  ##
  ## Every step is guarded, Defects included: callers are `raises: []`
  ## callbacks, and an escape would leave the terminal in raw mode.
  if preserving.isSome:
    # Safety net: a nested crash must not hide the first death's signal.
    preserving.get.leave()
  preserving = some(death)

  # In the background, touching the terminal would stop moe; with SIGTTOU
  # blocked, writes still go through under `stty tostop`.
  let background = inBackground()
  if background:
    var previous: Sigset
    discard blockSignal(SIGTTOU, previous)

  var savedPaths: seq[string]
  if not editor.state.quitDecided and beginPreserving():
    try:
      # `raises: []` does not cover Defects.
      savedPaths = editor.emergencySaveBuffers(death.kind, death.detail)
    except Exception as ex:
      logError("moe", "emergency save failed: " & ex.msg)

  # Record the owed work before teardown stops it silently.
  try:
    editor.abandonExitWait()
  except Exception as ex:
    logError("moe", "stopping owed work failed: " & ex.msg)

  # Before teardown: `releaseExternalResources` may block on wedged threads,
  # and the user must not wait in raw mode.
  try:
    if not app.isNil and not background:
      # Aborts an escape sequence a cut frame write left open, then restores.
      # Before the wait, as it turns raw mode off even on a stalled terminal.
      app.emergencyRestore()
      # There it gives up with modes still on: try again once it drains.
      let answered = if death.kind == ckSignal: death.signal else: 0
      if waitUntilWritable(STDOUT_FILENO, DrainLimit, answered):
        app.emergencyRestore()

    if not background or isatty(STDERR_FILENO) != 1:
      if death.kind == ckSignal:
        stderr.writeLine "moe: caught deadly signal " & signalName(death.signal)
      if not death.exception.isNil:
        stderr.writeLine "moe: fatal error: " & death.exception.msg
        stderr.writeLine death.exception.getStackTrace()
      if savedPaths.len > 0:
        stderr.writeLine "Recovery files saved to: " & savedPaths[0].parentDir
      editor.writeExitReports()
  except Exception as ex:
    logError("moe", "terminal restore/report failed: " & ex.msg)

  # Teardown below is capped by the watcher's finish deadline; after settle
  # the next signal ends the process at once.
  settle()

  try:
    if cmdLineConfig.debugEnabled:
      case death.kind
      of ckSignal:
        logInfo("moe", "Caught deadly signal " & death.detail)
      else:
        logError("moe", "Fatal: " & death.detail)

    let reported = editor.state.exitReports.len
    editor.releaseExternalResources()
    if not background or isatty(STDERR_FILENO) != 1:
      editor.writeExitReports(first = reported)

    if cmdLineConfig.debugEnabled:
      log.close()
  except Exception as ex:
    logError("moe", "cleanup failed: " & ex.msg)

  death.leave()

proc answerDeadlySignals(
    editor: Editor, app: AsyncApp, cmdLineConfig: CmdLineConfig, log: Logger
) {.async: (raises: []).} =
  ## Preserve on the first signal, unless the user already quit: teardown then
  ## re-raises it.
  try:
    await signalForwarded()
  except CancelledError:
    return
  if editor.state.quitDecided:
    beginWindingDown()
    # Stop the hooks the quit is waiting for, so the loop ends on its own.
    editor.abandonExitWait()
  else:
    {.cast(gcsafe).}:
      editor.preserveAndExit(
        app, Death(kind: ckSignal, signal: takenSignal()), cmdLineConfig, log
      )

proc windDown(editor: Editor, cmdLineConfig: CmdLineConfig, log: Logger) =
  ## Tear down after the user quit, then die of a signal that came meanwhile.
  # Teardown can block on a wedged language server; it is capped by the
  # watcher's finish deadline, and from here the next signal ends moe.
  settle()

  # After Ctrl-C, record the owed work before teardown stops it silently.
  editor.abandonExitWait()
  editor.writeExitReports()
  let reported = editor.state.exitReports.len
  editor.releaseExternalResources()
  editor.writeExitReports(first = reported)

  if cmdLineConfig.debugEnabled:
    logInfo("moe", "Editor shutting down")
    log.close()

  let lateSignal = takenSignal()
  if lateSignal != 0:
    reraiseAsDeath(lateSignal)

template editorCallback(
    ed: Editor, app: AsyncApp, clc: CmdLineConfig, lg: Logger, body: untyped
): untyped =
  ## Wrap callback body with gcsafe/raises casts and emergency save on crash.
  ## Marks the main thread busy, for the picker's matching to wait on a lone
  ## CPU. An await in `body` counts too: it only hands the terminal to a
  ## foreground program.
  {.cast(gcsafe).}:
    {.cast(raises: []).}:
      setMainBusy(true)
      try:
        body
      except Exception as e:
        ed.preserveAndExit(app, crashDeath(e), clc, lg)
      finally:
        setMainBusy(false)

proc isBareMove(event: Event): bool =
  ## The mouse moving with no button down, which `handleEvent` drops.
  event.kind == EventKind.Mouse and event.mouse.kind == MouseEventKind.Move

type HeldInput = ref object
  ## Input read while the editor waited in place, until the wait is over. It has
  ## no limit: only the user adds to it, and a Ctrl-C drops it.
  events: seq[Event]
  interrupted: bool ## Ctrl-C came: everything held is dropped.
  closed: bool ## No more input comes.

proc take(held: HeldInput, app: AsyncApp) =
  ## Hold the input that arrived, noting a Ctrl-C, after which all is dropped.
  try:
    for event in app.readAvailableEvents():
      # celina reads Ctrl-C, as a byte or as CSI u, as `Quit`.
      case event.kind
      of EventKind.Quit:
        held.interrupted = true
      of EventKind.InputClosed:
        held.closed = true
      else:
        # A replay runs as long as it likes, and the mouse moves on meanwhile.
        if not held.interrupted and not event.isBareMove:
          held.events.add event
  except Exception as e:
    logWarn("moe", "reading input failed: " & e.msg)
    if e.isIoFailure:
      held.closed = true

proc finish(held: HeldInput, app: AsyncApp) =
  if held.interrupted:
    held.events.setLen(0)
  if held.closed:
    held.events.add Event(kind: EventKind.InputClosed)
  app.unreadEvents(held.events)
  held.events.setLen(0)
  held.interrupted = false
  held.closed = false

proc blockingWait(app: AsyncApp): BlockingWait =
  ## Draw and read input through `app` while its loop is held up by a handler.
  ## A wait entered during a replay shares its buffer: a Ctrl-C there drops what
  ## the replay read before it too, and what the wait gives back the replay's
  ## next look reads again.
  let held = HeldInput()
  BlockingWait(
    render: proc(): bool {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        try:
          when defined(moeRedrawCheck):
            var drawn = false
            frameCheck.forcing:
              drawn = app.renderNow()
            drawn
          else:
            app.renderNow()
        except Exception:
          false,
    interrupted: proc(): bool {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        held.take(app)
        if takenSignal() != 0 or held.closed:
          # A deadly signal or the end of input stops a wait too, for the loop
          # to answer it in time; nothing typed runs before it does.
          held.interrupted = true
        held.interrupted,
    breakcheck: proc(): Breakcheck {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        held.take(app)
        if takenSignal() != 0 or held.closed:
          # Nothing typed runs before the loop answers it.
          held.interrupted = true
          bcLeave
        elif held.interrupted:
          bcInterrupt
        else:
          bcNone,
    finish: proc() {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        held.finish(app),
  )

proc inputArrived(app: AsyncApp): proc(): bool {.closure, gcsafe, raises: [].} =
  ## Whether input waits for `app`'s loop, a bare mouse move aside. What it
  ## reads goes back to the loop, to be read next as if never taken.
  proc(): bool {.gcsafe, raises: [].} =
    {.cast(gcsafe).}:
      try:
        let events = app.readAvailableEvents()
        if events.len == 0:
          return false
        app.unreadEvents(events)
        for ev in events:
          if not ev.isBareMove:
            return true
        return false
      except Exception:
        discard
      true

proc applyFrontendRequests(editor: Editor, app: AsyncApp) =
  ## Drain editor-core requests that need concrete Celina app side effects.
  let mouseCapture = editor.state.takeMouseCaptureRequest()
  if mouseCapture.isSome:
    if mouseCapture.get:
      app.enableMouse()
    else:
      app.disableMouse()
  if editor.state.takeRepaintRequest():
    app.invalidate()

proc runFrame(e: Editor, area: Rect): bool =
  ## Everything a frame does before it is drawn, drawn or not. Returns whether
  ## the frontend may act on the editor's requests now.
  ##
  ## While a write waits in place, only `stepFrame` runs (and holds back what
  ## could land in the middle of the write): a terminal that exits must not
  ## close its window, and the frontend must not change, before the write is
  ## done.
  let frameStart = getMonoTime()
  if e.waitingInPlace:
    e.stepFrame(area, frameStart)
    return false
  if not e.state.startUpWindowsDone:
    e.handleStartUpWindows(area.width, area.height)
  e.pollTerminalSessions()
  e.stepFrame(area, frameStart)
  true

proc runEditor(
    editor: Editor, app: AsyncApp, cmdLineConfig: CmdLineConfig, log: Logger
) {.async.} =
  ## Async entry point for the editor main loop

  proc suspendFrontend(): Future[void] {.async.} =
    await app.suspendAsync()

  proc resumeFrontend(): Future[void] {.async.} =
    await app.resumeAsync()

  let frontendHooks = FrontendHooks(suspend: suspendFrontend, resume: resumeFrontend)
  editor.blockingWait = app.blockingWait()
  editor.inputArrived = app.inputArrived()

  {.cast(gcsafe).}:
    app.onEventAsync proc(e: Event, app: AsyncApp): Future[EventResult] {.async.} =
      editorCallback(editor, app, cmdLineConfig, log):
        when defined(moeRedrawCheck):
          frameCheck.noteInput()
        if e.kind == EventKind.Resize:
          # celina's async_app already updates the terminal size and clears
          # the screen; the next frame redraws against the cleared screen.
          return erContinue

        case editor.exitWaitAction(e.kind == EventKind.Quit)
        of ewaQuitNow:
          return erQuit
        of ewaIgnore:
          # Waiting for the hooks the quit owes: no key reaches the editor.
          return erContinue
        of ewaHandle:
          discard # The editor is not quitting; fall through to the event.

        if e.kind == EventKind.InputClosed:
          # No key can come any more, to save or to quit. The SIGHUP of a closed
          # terminal may still be on its way.
          editor.preserveAndExit(
            app,
            crashDeath((ref IOError)(msg: "the terminal closed the input")),
            cmdLineConfig,
            log,
          )

        let shouldContinue = editor.handleEvent(e)
        editor.applyFrontendRequests(app)

        # Drain unconditionally: detached async tasks can set pending fields
        # after handleEvent returns; a guard here would skip that drain. A quit
        # drains too, so a `:!` queued ahead of it in one mapping still runs.
        await editor.handlePendingAsyncOperations(frontendHooks)

        if not shouldContinue:
          app.setApplicationTimeout(0)
          # Otherwise the tick ends the session once the owed hooks are done.
          return if editor.exitWaitState == ewsReady: erQuit else: erContinue

        # Armed while the router holds keys that would run something if let go.
        app.setApplicationTimeout(editor.keyMappingTimeoutMs())

        return erContinue

    app.onTimeoutAsync proc(app: AsyncApp): Future[TickResult] {.async.} =
      editorCallback(editor, app, cmdLineConfig, log):
        discard editor.handleKeyMappingTimeout()
        editor.applyFrontendRequests(app)
        # Keys let go can be held again, and they wait anew.
        app.setApplicationTimeout(editor.keyMappingTimeoutMs())
        await editor.handlePendingAsyncOperations(frontendHooks)
        if editor.exitWaitState == ewsReady:
          return trQuit
        return trContinue

    app.onTickAsync proc(app: AsyncApp): Future[TickResult] {.async.} =
      editorCallback(editor, app, cmdLineConfig, log):
        editor.lsp.poll(0)
        editor.lsp.cleanupStaleProgress()
        await editor.handlePendingAsyncOperations(frontendHooks)
        case editor.exitWaitState
        of ewsReady:
          return trQuit
        of ewsWaiting:
          editor.showExitWait()
        of ewsNotQuitting:
          discard
      return trContinue

    app.onFrameAsync proc(area: Rect) =
      editorCallback(editor, app, cmdLineConfig, log):
        if editor.runFrame(area):
          editor.applyFrontendRequests(app)
        if editor.wantsRedraw():
          app.requestRender()
        when defined(moeRedrawCheck):
          frameCheck.noteFrame(app.renderRequested(), editor.redrawCause())

    app.onRenderAsync proc(buffer: var Buffer) =
      editorCallback(editor, app, cmdLineConfig, log):
        editor.draw(buffer)

        # Here, not in the frame handler: Config's cursor is known only once
        # the draw has placed its rows.
        if not editor.config.standard.disableChangeCursor:
          # Set cursor style based on editor mode (unless disabled)
          let cursorStyle =
            if editor.state.showsInsertCursor:
              toCursorStyle(editor.config.standard.insertModeCursor)
            else:
              toCursorStyle(editor.config.standard.normalModeCursor)
          app.setCursorStyle(cursorStyle)

        if editor.state.cursorVisible:
          # Set cursor position and visibility
          app.setCursorPosition(
            editor.state.screenCursor.x, editor.state.screenCursor.y
          )
          app.showCursor()
        else:
          app.hideCursor()

        editor.noteDrawn()
        when defined(moeRedrawCheck):
          let (x, y) = app.getCursorPosition()
          frameCheck.checkDrawn(
            buffer, (x, y, app.isCursorVisible(), app.getCursorStyle())
          )

    # Not before the loop runs: until then the default action is better.
    if signalWatcherRunning():
      loopAnswers()
      asyncSpawn editor.answerDeadlySignals(app, cmdLineConfig, log)
    elif signalWatcherSupported:
      editor.appendStatus(
        "Warning: unsaved buffers will not be preserved if moe is terminated"
      )

    try:
      # Run the async main loop
      # Note: Bracketed Paste Mode is enabled via AppConfig(bracketedPaste: true)
      await app.runAsync()
    except Exception as e:
      editor.preserveAndExit(app, crashDeath(e), cmdLineConfig, log)

    # On a stalled terminal `runAsync` gives up with modes still on: try again
    # once it drains. Only a signal that comes during the wait ends it early.
    if waitUntilWritable(STDOUT_FILENO, DrainLimit, takenSignal()):
      app.restoreTerminal()

    if not editor.config.standard.disableChangeCursor:
      # Restore cursor to default style on exit
      let cursorStyle = toCursorStyle(editor.config.standard.defaultCursor)
      app.setCursorStyle(cursorStyle)

    editor.windDown(cmdLineConfig, log)

proc takePipedText(hasFiles: bool): Option[PipedText] =
  ## The text piped into moe, empty if the command printed none, leaving the
  ## terminal on stdin. None when nothing was piped in. Stdin that gives only
  ## an error ends moe, unless it `hasFiles` to open.
  if not stdinIsPiped():
    return none(PipedText)

  proc giveUp(reason: string) {.noreturn.} =
    stderr.writeLine "moe: " & reason
    quit(1)

  # `openTerminal` would find keys elsewhere, but the screen goes to stdout.
  if isatty(STDOUT_FILENO) != 1:
    giveUp("stdout is not a terminal")
  # Before the read, so that a missing terminal is not found out only once the
  # text has been taken from the pipe.
  let terminal = openTerminal()
  if terminal < 0:
    giveUp("no terminal to read keys from")
  if terminal == STDIN_FILENO:
    # Stdin was closed, which left its number to the terminal.
    return none(PipedText)
  let onSlow =
    if isatty(STDERR_FILENO) == 1:
      # Else a pipe that is never closed looks like a hang.
      proc() =
        stderr.writeLine "moe: reading from stdin... (Ctrl-C quits)"
    else:
      nil
  var piped = readAllFrom(STDIN_FILENO, 1000, onSlow)
  if piped.error.len > 0 and piped.text.len == 0 and not hasFiles:
    giveUp("cannot read stdin: " & piped.error)
  if not putOnStdin(terminal):
    giveUp("cannot read keys from the terminal")
  some(move piped)

proc startSession(
    editor: Editor,
    app: AsyncApp,
    cmdLineConfig: CmdLineConfig,
    log: Logger,
    pipedText: sink Option[PipedText],
) =
  ## Open what moe was started on and run the `+` commands. A crash preserves
  ## unsaved buffers, as one in the loop does, and so does a signal left to
  ## the startup (see `startupAnswers`).
  try:
    let opened = editor.openStartupFiles(
      cmdLineConfig.filePaths, pipedText, cmdLineConfig.pipedTextFirst,
      cmdLineConfig.isReadonly,
    )
    if opened.isErr:
      echo fmt"Error: {opened.error}"
      quit(1)

    # As Vim's exe_commands, once every file is open, in the first window: on
    # the filer or the empty buffer too, so `moe +/pat` still sets the last
    # search.
    editor.runStartupCommands(cmdLineConfig.startupCommands)

    let signal = takenSignal()
    # After a `+q` the loop winds down instead.
    if signal != 0 and not editor.state.quitDecided:
      editor.preserveAndExit(
        app, Death(kind: ckSignal, signal: signal), cmdLineConfig, log
      )

    # After the startup files are open, so the count can tell them apart from
    # work no open buffer shows.
    editor.noteRecoveryAtStartup()
  except Exception as e:
    editor.preserveAndExit(app, crashDeath(e), cmdLineConfig, log)

proc preservePipedText(
    piped: sink PipedText, cause: ref Exception, cmdLineConfig: CmdLineConfig
) {.noreturn.} =
  ## Leave a recovery copy of text no editor holds yet, after a crash. With the
  ## default settings: the user's may be what crashed. The built-in theme too, not
  ## a dark.toml of the user's.
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  let editor = newEditor(config, newValidationResult())
  editor.openPipedText(piped, show = true, readonly = cmdLineConfig.isReadonly)
  editor.preserveAndExit(
    nil, crashDeath(cause), cmdLineConfig, initLogger(enabled = false)
  )

proc setUpEditor(
    cmdLineConfig: CmdLineConfig, restartPlan: RestartPlan
): tuple[editor: Editor, app: AsyncApp, log: Logger] =
  ## The editor and its frontend as configured, with nothing opened yet.

  # Load configuration. A config file that fails to parse is among the
  # issues, with the defaults.
  let loaded = loadConfigSources()
  var
    editorConfig = loaded.config
    validationResult = loaded.vr

  # Apply command-line overrides on top of the TOML-loaded config.
  if cmdLineConfig.bufferBackend.isSome:
    editorConfig.bufferBackend.kind = cmdLineConfig.bufferBackend.get

  # Initialize file logging system for debugging
  # clearOnStart is enabled if set via command line or config file
  let clearLog = cmdLineConfig.clearLog or editorConfig.log.clearOnStart
  let log = initLogger(
    LogLevel.Debug, enabled = cmdLineConfig.debugEnabled, clearOnStart = clearLog
  )
  setGlobalLogger(log)
  if cmdLineConfig.debugEnabled:
    logInfo("moe", "Editor starting with debug logging enabled")

  # Create editor with loaded configuration and validation result
  var editor = newEditor(editorConfig, validationResult, loaded.sources)
  editor.state.restartBlocker = proc(): string {.gcsafe, raises: [].} =
    restartPlan.restartBlocker()
  # The last search comes back as Vim's viminfo brings `@/` back. Not in
  # newEditor: tests construct editors and must not read the user's state.
  editor.restoreLastSearch()
  editor.migratePersistedRecords()
  # Pruned first so the index never lists what is about to go.
  for dir in newRecoveryStore(getCrashRecoveryBaseDir()).pruneSettledSessions():
    logInfo("moe", "Pruned settled recovery session " & dir.lastPathPart)
  editor.recovery = some(newRecoveryIndex(getCrashRecoveryBaseDir()))

  # Always capture mouse events so the terminal doesn't convert wheel events
  # to arrow key sequences. When mouse is disabled in config, events are
  # ignored in handleMouseEvent instead.
  let appConfig = AppConfig(
    title: "moe",
    alternateScreen: true,
    mouseCapture: false,
    rawMode: true,
    windowMode: false,
    bracketedPaste: true,
    # `signal_watcher` owns the deadly signals.
    installSignalHandler: false,
    # The check build draws every frame to compare it against the requests.
    renderMode:
      when defined(moeContinuousRender) or defined(moeRedrawCheck):
        rmContinuous
      else:
        rmOnDemand,
  )
  var app = newAsyncApp(appConfig)

  # Apply initial frontend requests queued by newEditor/applyConfigSettings.
  editor.applyFrontendRequests(app)

  # Set up LSP diagnostics callback to update buffer markers. Route to the
  # buffer matching the URI (not only the active one) so diagnostics for
  # background buffers aren't dropped.
  editor.lsp.setDiagnosticsCallback(
    proc(
        langId: string, uri: string, diagnostics: seq[Diagnostic], version: Option[int]
    ) {.gcsafe.} =
      editor.applyDiagnosticsForUri(langId, uri, diagnostics, version)
  )

  # Re-open buffers automatically when a language server recovers from a crash,
  # so its diagnostics/completion come back without a manual `:lspRestart`.
  editor.lsp.setServerRestartCallback(
    proc(langId: string) {.gcsafe.} =
      editor.onLspServerRestart(langId)
  )

  # A server that went away leaves no one to replace its diagnostics.
  editor.lsp.setServerLostCallback(
    proc(langId: string) {.gcsafe, raises: [].} =
      editor.onLspServerLost(langId)
  )

  # Apply server-initiated workspace/applyEdit requests (e.g. rust-analyzer
  # refactors delivered via executeCommand) to the editor's buffers.
  # applyWorkspaceEditFromServer re-clamps window cursors itself after any edit.
  editor.lsp.setApplyEditCallback(
    proc(edit: WorkspaceEdit): ApplyWorkspaceEditResult {.gcsafe.} =
      {.cast(gcsafe).}:
        editor.applyWorkspaceEditFromServer(edit)
  )

  # Before the startup files and `+` commands, so a split measures its room
  # against the terminal, not the placeholder size.
  let termSize = app.getTerminalSize()
  editor.applyStartUpScreenSize(termSize.width, termSize.height)

  (editor, app, log)

proc main() {.used.} =
  # Parse command line arguments
  let cmdLineConfig = parseCmdLine()
  # Before the wait for a pipe, during which moe may be upgraded.
  let restartPlan = captureRestartPlan()

  # Before the signal watcher, which notes how the terminal on stdin was set
  # and would keep Ctrl-C from ending a wait for a slow pipe.
  var pipedText = takePipedText(hasFiles = cmdLineConfig.filePaths.len > 0)
  let holdsText = pipedText.isSome and pipedText.get.text.len > 0

  # Before any thread exists: threads inherit their creator's signal mask.
  discard startSignalWatcher()
  if holdsText:
    # The pipe cannot be read again.
    startupAnswers()

  let (editor, app, log) =
    try:
      setUpEditor(cmdLineConfig, restartPlan)
    except Exception as e:
      if holdsText:
        preservePipedText(move pipedText.get, e, cmdLineConfig)
      raise

  editor.startSession(app, cmdLineConfig, log, move pipedText)

  # Run the async editor main loop
  waitFor runEditor(editor, app, cmdLineConfig, log)

  if editor.state.restartRequested:
    # The terminal is restored and the session torn down by now.
    var proceed = true
    if editor.state.exitReports.len > 0 and isatty(STDERR_FILENO) == 1 and
        isatty(STDIN_FILENO) == 1:
      # The new screen would hide the reports. Ctrl-D, or a terminal gone,
      # leaves moe as a quit would.
      # Keys typed while the session was ending must not answer it.
      discard tcFlush(STDIN_FILENO, TCIFLUSH)
      try:
        stderr.write "Press ENTER to restart moe (Ctrl-D quits)"
        discard stdin.readLine()
      except IOError, EOFError:
        proceed = false
        try:
          stderr.write "\n"
        except IOError:
          discard
    if proceed:
      let error = execAgain(restartPlan)
      try:
        stderr.writeLine "moe: restart failed, moe was not started again: " & error
      except IOError:
        discard
      quit(1)

  if editor.state.exitCode != 0:
    quit(editor.state.exitCode)

when isMainModule:
  main()
