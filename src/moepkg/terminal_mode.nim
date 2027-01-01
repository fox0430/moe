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

## Terminal mode state management.
## Integrates PTY handle with ANSI parser grid and manages sub-modes.

import std/[options, os]

import pkg/results

import celina_backend as celina

import terminal/[pty, ansi_parser]
import buffer/[core, edit, line_diff]
import color, highlight, logger, theme, unicode_utils

import types/terminal_mode_types
export terminal_mode_types

proc colorFgBg*(colors: ThemeColors): Option[string] =
  ## `COLORFGBG` for a session, as Vim sets it for its terminal's job: the
  ## session draws its default colors in the theme's, so a program choosing
  ## colors for the background must see the theme's, not the host's. None when
  ## the theme's background is the host's own, or `colorMode = "none"` draws
  ## the host's. The value is fixed at spawn: a later theme change cannot reach
  ## the running programs' environment. In 8/16 color modes the host's palette
  ## draws it, so the theme's own RGB stands in for it.
  let theme = colors[EditorColorPairIndex.default].background.rgb
  if theme.isTermDefaultColor or globalColorMode == cmkNone:
    return none(string)
  let bg = theme.drawnRgb.get(theme)
  if isLightColor(bg):
    some("0;15")
  else:
    some("15;0")

proc reportedColor(rgb: Rgb): Option[ReportedRgb] =
  ## What OSC 10/11 answer for a theme color: the RGB drawn, none when only
  ## the host knows it.
  let drawn = rgb.drawnRgb
  if drawn.isSome:
    some((drawn.get.red.uint8, drawn.get.green.uint8, drawn.get.blue.uint8))
  else:
    none(ReportedRgb)

proc syncReportedColors*(grid: TerminalGrid, colors: ThemeColors) =
  ## Keep the colors OSC 10/11 report the ones the session is drawn in. Read
  ## per poll, so a program querying again after `:theme` sees the new ones.
  let pair = colors[EditorColorPairIndex.default]
  grid.reportedFg = reportedColor(pair.foreground.rgb)
  grid.reportedBg = reportedColor(pair.background.rgb)

proc newTerminalState*(
    command: string = "", cols: int = 80, rows: int = 24
): Result[TerminalState, string] =
  ## Create a new terminal state: open PTY, spawn shell, initialize grid.
  ##
  ## When a command is given (e.g. `:terminal ls`) it is run first and then the
  ## session hands control to an interactive shell via `exec`, so the terminal
  ## keeps running instead of exiting once the command finishes.
  let spawnCommand =
    if command.len > 0:
      command & "; exec " & defaultShell()
    else:
      ""
  var env: seq[(string, string)]
  let fgBg = colorFgBg(drawnThemeColors())
  if fgBg.isSome:
    env.add ("COLORFGBG", fgBg.get)
  let ptyResult = openPtyAndSpawn(spawnCommand, cols, rows, env)
  if ptyResult.isErr:
    return err(ptyResult.error)

  let state = TerminalState(
    pty: ptyResult.get,
    grid: newTerminalGrid(cols, rows),
    exitCode: none(int),
    waitingForCtrlN: false,
  )

  ok(state)

proc defaultShellName*(): string =
  ## Base name of the shell a session with no command runs. Names such a
  ## session, since `:b` needs something its alias can carry.
  defaultShell().extractFilename

proc flushWrites(state: TerminalState, budget: var int) =
  ## Push the queue a little further, spending `budget` - what one poll may
  ## write in total, across all the flushes it makes.
  if budget <= 0:
    return
  let pending = state.pty.pendingWriteBytes
  let flushResult = state.pty.flushWrites(budget)
  budget -= pending - state.pty.pendingWriteBytes
  if flushResult.isErr:
    logError "terminal", flushResult.error

proc flushWrites*(state: TerminalState) =
  ## Push the queue a little further on a budget of its own, for the callers
  ## outside a poll.
  var budget = maxPtyWriteBytesPerFlush
  state.flushWrites(budget)

proc queueBytes(state: TerminalState, data: string, kind: WriteChunkKind): bool =
  ## Queue bytes for the child. Returns whether they were queued.
  let writeResult = state.pty.queueWrite(data, kind)
  if writeResult.isErr:
    logError "terminal", writeResult.error
    return false
  true

proc feedInput*(
    state: TerminalState, data: string, kind = wcEssential
): bool {.discardable.} =
  ## Queue raw bytes for the child (keystrokes) and push what we can now.
  ## False if the queue refused them; a child that exited takes none, which is
  ## no refusal.
  if state.pty.closed:
    return true
  result = state.queueBytes(data, kind)
  state.flushWrites()

proc flushPendingResponses(
    state: TerminalState, budget: var int
): bool {.discardable.} =
  ## Queue any pending terminal query responses back to the PTY, ahead of the
  ## droppable bytes already queued. Returns false if one was refused; it and
  ## the answers after it stay queued, since the child pairs answers with its
  ## queries by order.
  if state.pty.closed:
    return true
  if state.pty.writeFailed:
    # Nothing can reach the child any more, so stop retrying these forever.
    state.grid.clearPendingResponses()
    state.responseFlushBlocked = false
    return true

  var sent = 0
  result = true
  for response in state.grid.pendingResponses:
    # The queue takes an answer whole or not at all, so a refusal leaves the
    # child owed all of it and there is no prefix to account for.
    let queued = state.pty.queueResponse(response)
    if queued.isErr:
      if not state.responseFlushBlocked:
        logError "terminal", queued.error
        state.responseFlushBlocked = true
      result = false
      break
    sent.inc
  state.grid.dropSentResponses(sent)
  if sent > 0:
    state.flushWrites(budget)
  if result:
    state.responseFlushBlocked = false

proc pollOutput*(state: TerminalState): bool =
  ## Drain the PTY through the ANSI parser (up to maxPtyReadBytesPerPoll
  ## bytes; remainder drains next tick). Returns true if the grid changed.
  if state.pty.closed:
    return false

  var writeBudget = maxPtyWriteBytesPerFlush
  state.flushWrites(writeBudget)

  # Answers kept by a failed flush are only sent from here: a child waiting on
  # them produces no output to drive a flush.
  var flushBlocked = false
  if state.grid.pendingResponses.len > 0:
    flushBlocked = not state.flushPendingResponses(writeBudget)

  state.grid.syncReportedColors(drawnThemeColors())

  var updated = false
  var bytesRead = 0
  while bytesRead < maxPtyReadBytesPerPoll:
    let data = state.pty.readFromPty()
    if data.len == 0:
      break
    state.grid.processOutput(data)
    bytesRead += data.len
    updated = true
    # Flush inside the loop: a query flood answered only after the drain would
    # hit MaxPendingResponseBytes and drop answers the child waits on. Once a
    # flush fails nothing frees up within this poll, so stop retrying.
    if not flushBlocked and state.grid.pendingResponses.len > 0:
      flushBlocked = not state.flushPendingResponses(writeBudget)

  if updated:
    return true

  # Check if process exited (use checkExitStatus which reaps and stores in one call)
  if state.exitCode.isNone:
    let code = state.pty.checkExitStatus()
    if code.isSome:
      # Drain remaining output
      var remaining = state.pty.readFromPty()
      while remaining.len > 0:
        state.grid.processOutput(remaining)
        remaining = state.pty.readFromPty()

      state.flushPendingResponses(writeBudget)
      state.exitCode = code
      return true

  false

proc releaseHeldQuit*(state: TerminalState): bool {.discardable.} =
  ## Send the Ctrl-\ that a pending Terminal-Normal switch is holding back,
  ## under the kind of the key that held it. False if the queue refused it.
  result = true
  if state.waitingForCtrlN:
    state.waitingForCtrlN = false
    result = state.feedInput(TtyQuitChar, state.heldQuitKind)

proc sendInput*(
    state: TerminalState, data: string, kind = wcEssential
): bool {.discardable.} =
  ## Forward keystroke bytes, releasing a held Ctrl-\ ahead of them. When both
  ## have the same kind they go in one queued write, so a refused key does not
  ## leave the Ctrl-\ to reach the child alone. Different kinds keep their own
  ## budget and cancellation: the typed one stays when a replayed key is
  ## dropped. False if the queue refused the key bytes.
  if state.waitingForCtrlN:
    let heldKind = state.heldQuitKind
    state.waitingForCtrlN = false
    if data.len == 0:
      return state.feedInput(TtyQuitChar, heldKind)
    state.flushWrites()
    if heldKind == kind:
      return state.feedInput(TtyQuitChar & data, kind)
    discard state.feedInput(TtyQuitChar, heldKind)
    return state.feedInput(data, kind)
  if data.len == 0:
    return true
  state.feedInput(data, kind)

proc sanitizePastedText*(text: string): string =
  ## Drop C0/C1 controls and normalize newlines to CR. The CRs are kept: a
  ## child without bracketed paste runs those lines.
  result = newStringOfCap(text.len)
  var i = 0
  while i < text.len:
    let (r, size) = text.charAtByte(i)
    case r.int
    of '\r'.ord:
      result.add('\r')
      if i + 1 < text.len and text[i + 1] == '\n':
        inc i
    of '\n'.ord:
      result.add('\r')
    of '\t'.ord:
      result.add('\t')
    else:
      if not (r.isC0Control or r.isC1Control):
        for j in i ..< i + size:
          result.add(text[j])
    i += size

proc pasteInput*(
    state: TerminalState, text: string
): Result[void, string] {.discardable.} =
  ## Queue pasted text for the child, bracketed when it enabled DECSET 2004.
  ## Queued in one piece, so no later keystroke lands in the middle of it.
  ## Returns err when the paste was refused before queuing, and then none of it
  ## was queued, or when the fd died flushing it - the queue is dropped then,
  ## though a head of the paste may already have reached the child.
  ## A paste releases a held Ctrl-\ even when it queues nothing.
  state.releaseHeldQuit()

  if state.pty.closed:
    return err("Terminal has exited")

  let payload = sanitizePastedText(text)
  if payload.len == 0:
    return ok()

  let
    openMarker = if state.grid.bracketedPaste: "\x1b[200~" else: ""
    closeMarker = if state.grid.bracketedPaste: "\x1b[201~" else: ""

  # Queued whole: cutting a paste to fit would split a UTF-8 sequence and hand
  # the child a half-typed command it may well run.
  let queued = state.pty.queueWrite(
    openMarker & payload & closeMarker,
    wcDroppable,
    headBytes = openMarker.len,
    tailBytes = closeMarker.len,
  )
  if queued.isErr:
    return err("Paste refused: " & queued.error)

  let flushResult = state.pty.flushWrites()
  if flushResult.isErr:
    # The queue took the bytes, but the fd died trying to send them.
    return err("Paste dropped: the terminal is no longer reachable")

  ok()

proc cancelReplayedKeys*(state: TerminalState) =
  ## Drop the keys a replay sent that the child has yet to read, and the
  ## Ctrl-\ it left held. A held Ctrl-\ of a typed key stays: a typed key lets
  ## go of one typed before it runs.
  if state.waitingForCtrlN and state.heldQuitKind == wcReplayed:
    state.waitingForCtrlN = false
  state.pty.cancelDroppable({wcReplayed})

proc cancelQueuedInput*(state: TerminalState) =
  ## Drop the pastes and the replayed keys still queued, so what a Ctrl-C
  ## stops ends here. What the user typed - a held Ctrl-\ included - and the
  ## answers the child asked for stay queued. A bracketed paste gets its closing
  ## marker; an unbracketed one has no marker to close, so the child is sent
  ## Ctrl-U to kill the half-pasted line instead.
  state.pty.cancelDroppable()

proc interrupt*(state: TerminalState) =
  ## Ctrl-C: drop what the interrupt is allowed to drop, then send it.
  state.cancelQueuedInput()
  state.sendInput("\x03")

proc terminalColorToColorValue(tc: TerminalColor): ColorValue =
  ## Convert ansi_parser TerminalColor to celina ColorValue.
  case tc.kind
  of ckDefault:
    ColorValue(kind: Default)
  of ckIndexed:
    ColorValue(kind: Indexed256, indexed256: tc.index)
  of ckRgb:
    ColorValue(kind: celina.Rgb, rgb: RgbColor(r: tc.r, g: tc.g, b: tc.b))

proc toStyle(fg, bg: TerminalColor, attrs: set[TerminalAttr]): Style =
  ## Convert terminal colors and attributes to a celina Style.
  var modifiers: set[StyleModifier] = {}
  if taBold in attrs:
    modifiers.incl(StyleModifier.Bold)
  if taDim in attrs:
    modifiers.incl(StyleModifier.Dim)
  if taItalic in attrs:
    modifiers.incl(StyleModifier.Italic)
  if taUnderline in attrs:
    modifiers.incl(StyleModifier.Underline)
  if taReverse in attrs:
    modifiers.incl(StyleModifier.Reversed)
  if taStrikethrough in attrs:
    modifiers.incl(StyleModifier.Crossed)

  Style(
    fg: terminalColorToColorValue(fg),
    bg: terminalColorToColorValue(bg),
    modifiers: modifiers,
  )

proc terminalCellToStyle*(cell: TerminalCell): Style =
  toStyle(cell.fg, cell.bg, cell.attrs)

proc addRowSegments(segments: var seq[ColorSegment], row: TerminalRow, line: int) =
  ## One segment per style run of `row`, positioned in the characters of its
  ## text.
  var column = 0
  for run in row.runs:
    segments.add(
      ColorSegment(
        firstRow: line,
        firstColumn: column,
        lastRow: line,
        lastColumn: column + run.chars.int - 1,
        color: EditorColorPairIndex.default,
        style: toStyle(run.fg, run.bg, run.attrs),
      )
    )
    column += run.chars.int

proc refresh*(shown: var TerminalText, grid: TerminalGrid) =
  ## Bring `shown` up to the scrollback and screen of `grid`, in the colors they
  ## were drawn, as Neovim's refresh_terminal: the rows cut from the scrollback
  ## since the last refresh go from the top, moving what sits on rows with them,
  ## and the rows that were the screen are replaced where they stand. No undo,
  ## and no change to save.
  let
    text = shown.buffer
    dropped = grid.scrollbackDropped - shown.dropped
    # The rows cut since, as far as the text holds them: its scrollback, then
    # rows that were its screen. All in the one span, so that what the edit
    # moves goes as far as what `dropRowsAbove` moves.
    cut = min(dropped, text.len)
    # Of the scrollback the text holds, the rows still at the head of the
    # grid's.
    kept = max(0, shown.scrollback - dropped)

  var
    lines: seq[string]
    segments: seq[ColorSegment]
  if not text.highlight.isNil:
    for segment in text.highlight.colorSegments:
      if segment.firstRow >= cut and segment.firstRow < shown.scrollback:
        var moved = segment
        moved.firstRow -= cut
        moved.lastRow -= cut
        segments.add moved
  template addRow(row: TerminalRow) =
    segments.addRowSegments(row, kept + lines.len)
    lines.add(row.text)

  for row in grid.scrollbackRows(kept):
    addRow(row)
  for row in grid.screenRows:
    addRow(row)
  if kept == 0 and lines.len == 0:
    lines.add ""

  var spans: seq[LineEdit]
  if cut > 0:
    spans.add LineEdit(start: 0, delete: cut)
  let rest = max(cut, shown.scrollback)
  spans.add LineEdit(start: rest, delete: max(0, text.len - rest), insert: lines)
  # Before anything moves: a refused refresh leaves the text and what is kept
  # by row as they were, for the next one to retry.
  let refreshed = text.refreshRows(spans)
  if refreshed.isErr:
    logError "terminal", "Cannot refresh the session's text: " & refreshed.error
    return
  text.dropRowsAbove(dropped)
  for mark in text.namedMarks.mitems:
    if mark.isSome and mark.get.line >= text.len:
      mark = none(BufferPosition)
  text.highlightNeedsUpdate = false
  text.highlight =
    Highlight(colorSegments: segments, literalColors: true, ownColors: true)
  shown.dropped = grid.scrollbackDropped
  shown.scrollback = grid.scrollbackBuffer.len
  shown.changes = grid.changes

proc refreshText*(state: TerminalState) =
  ## Bring the session's tab up to its scrollback and screen for Terminal-Normal.
  state.text.refresh(state.grid)

proc resize*(state: TerminalState, cols, rows: int) =
  ## Resize the terminal grid and notify the PTY.
  state.grid.resize(cols, rows)
  state.pty.resizePty(cols, rows)

proc cleanup*(state: TerminalState) =
  ## Close PTY and release resources.
  if not state.pty.closed:
    state.pty.closePty()
