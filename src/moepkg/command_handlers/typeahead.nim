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

## The typeahead: inputs waiting to run, as Vim's typebuf. Replays (a
## mapping's right-hand side, a register, `@:`) go in front of it, typed keys
## behind them. What an error, a quit, an exception or an interrupt keeps of
## it is decided here, and so is the drain loop; running each input is the
## caller's.

import std/[options, deques, monotimes, times, sequtils]

import
  ../[
    editor, modes, types, key_bindings, key_router, macro_recording, hit_enter,
    quick_run_utils, lsp_integration,
  ]

type ReplayOutcome* = enum
  ## Outcome from a single replayed key, after full processResult side effects.
  roContinue
  roQuit ## hrQuit / hrCquit — main loop terminates
  roAbort ## Error, beep or queued host result — loop stops, app continues

type TypeaheadFlush* = enum
  ## How much of the typeahead `flushTypeahead` drops.
  tfReplayed ## At an error: what replays left.
  tfAll ## At a quit, an exception or an interrupt.

const UninterruptibleReplayDepth* = 100
  ## How deep replays may go where no Ctrl-C can stop them: a host that gives
  ## `Editor.blockingWait` no `breakcheck`, and the tests. A mapping's
  ## right-hand side goes to `MaxMapDepth` instead, for E223 to come first; a
  ## chain that mixes it with registers, repeats or stuffed keys stops at
  ## whichever limit it reaches first. Past it, any replay also stops for what
  ## it piles up (see `stopsTooDeep`): one that deep runs itself, where a
  ## count's repeats, which end, are no deeper than the first.

const MaxQueuedInputs* = 100_000
  ## How long the typeahead may be for a replay past the depth limit to go
  ## deeper, counting what waited before the replay began: one that leaves keys
  ## behind each time it runs itself would take all the memory before a Ctrl-C
  ## comes.

proc looksForBreaks(e: Editor): bool =
  ## A host that takes input in a breakcheck gives it back in its finish.
  not e.blockingWait.breakcheck.isNil and not e.blockingWait.finish.isNil

proc queuedByReplay(e: Editor): int =
  ## Commands and unanswered LSP requests this drain queued. Work that was
  ## already waiting when the drain began does not stop an unrelated input.
  if e.state.replayScope.active:
    let lspPending = e.lsp.pendingRequestCount
    if e.state.pending.len < e.state.replayScope.pendingBase:
      e.state.replayScope.pendingBase = e.state.pending.len
    if lspPending < e.state.replayScope.lspBase:
      e.state.replayScope.lspBase = lspPending
    (e.state.pending.len - e.state.replayScope.pendingBase) +
      (lspPending - e.state.replayScope.lspBase)
  else:
    e.state.pending.len + e.lsp.pendingRequestCount

proc stopsTooDeep*(e: Editor, depth: int, limit = UninterruptibleReplayDepth): bool =
  ## Whether a replay `depth` deep stops, with a message: past `limit` for want
  ## of a Ctrl-C to stop it, or, whatever its `limit`, for what piled up, which
  ## a Ctrl-C may come too late for: the event loop, which clears it, does not
  ## run meanwhile. That counts the pending commands and LSP requests this drain
  ## queued, and the keys still in the typeahead. Only from
  ## UninterruptibleReplayDepth on, so a long register and a count run out.
  if depth < UninterruptibleReplayDepth:
    return false
  if depth >= limit and not e.looksForBreaks:
    e.state.statusMessage = "Replay recursion limit exceeded (max " & $limit & ")"
  elif e.keyRouter.typeahead.len >= MaxQueuedInputs:
    e.state.statusMessage = "Replay leaves too many keys to run"
  elif e.queuedByReplay >= UninterruptibleReplayDepth:
    e.state.statusMessage = "Replay queues too many commands"
  else:
    return false
  true

proc showsMorePrompt*(e: Editor): bool =
  ## Vim's more-prompt is up over the temporary messages.
  e.state.ui.morePromptUp()

proc replayDepths*(e: Editor): ReplayDepths =
  ReplayDepths(
    playback: e.state.pendingInput.macroState.playbackDepth,
    executing: e.state.pendingInput.macroState.executingDepth,
    repeating: e.state.editState.typing.repeating,
    stuffed: e.keyRouter.stuffedDepth,
  )

proc `replayDepths=`*(e: Editor, depths: ReplayDepths) =
  e.state.pendingInput.macroState.playbackDepth = depths.playback
  e.state.pendingInput.macroState.executingDepth = depths.executing
  e.state.editState.typing.repeating = depths.repeating
  e.keyRouter.stuffedDepth = depths.stuffed

proc setInsertResumeAside*(e: Editor) =
  ## Set the Insert Ctrl-o waits for aside, behind what goes in front of the
  ## typeahead after it, as Vim's put_reedit_in_typebuf, so none of that
  ## resumes it.
  if e.state.insertResume != irNone:
    e.keyRouter.typeahead.addFirst QueuedKey(
      kind: qkResumeInsert, resume: e.state.insertResume
    )
    e.state.insertResume = irNone

proc isTyped(queued: QueuedKey): bool =
  ## Typed input, which is all an error leaves in the typeahead, as Vim's
  ## flush_buffers; the rest is replayed, as what Vim's tb_maplen counts.
  case queued.kind
  of qkKey:
    queued.input.typed
  of qkPaste:
    true
  of qkBreak, qkClick, qkSelection, qkError, qkRegister, qkExecLine, qkResumeInsert,
      qkRepeatInsert:
    false

proc holdsMapped*(e: Editor): bool =
  ## Whether a register or a mapping left input in the typeahead, as Vim's
  ## tb_maplen > 0: not what goes through its stuff buffer.
  e.keyRouter.typeahead.anyIt(
    not it.isTyped and not it.stuffed and it.kind notin {qkResumeInsert, qkRepeatInsert}
  )

proc holdsOnlyTyped*(e: Editor): bool =
  ## No replayed input is in the typeahead (Vim's typebuf_maplen() == 0).
  for queued in e.keyRouter.typeahead:
    if not queued.isTyped:
      return false
  true

proc endsHeldMapping(e: Editor): bool =
  ## No replayed input is left of the mapping typed in Visual mode that kept
  ## Insert from resuming, as Vim's old_mapped_len comes to 0.
  if not e.state.insertResumeHeld or not e.holdsOnlyTyped:
    return false
  e.state.insertResumeHeld = false
  true

proc flushTypeahead*(e: Editor, flush: TypeaheadFlush) =
  ## Drop input from the typeahead, as Vim's flush_buffers. An error drops
  ## what replays left, what waited behind the more-prompt too, so none of it
  ## runs after the error. A quit, an exception or an interrupt drops it all.
  let router = e.keyRouter
  router.held = 0
  router.mapExpandDepth = 0
  var
    kept: seq[QueuedKey]
    dropsResume = false
  while router.typeahead.len > 0:
    let queued = router.typeahead.popFirst()
    if flush == tfReplayed and queued.isTyped:
      kept.add queued
    elif queued.kind == qkResumeInsert:
      dropsResume = true
  router.putInTypeahead(kept)
  if dropsResume and not e.state.resumesInsert:
    # The cursor may still be past the end, where Insert would have resumed.
    e.state.giveUpInsertResume()
  if flush == tfAll:
    discard e.endsHeldMapping()

proc dropPendingOps(e: Editor, first: int): int =
  ## Drop the commands queued for the event loop from `first` on, and return
  ## how many there were.
  result = max(0, e.state.pending.len - first)
  for i in first ..< e.state.pending.len:
    let op = e.state.pending[i]
    if op.kind == paoQuickRun:
      removeQuickRunWorkDir(op.quickRun.workDir)
  if first < e.state.pending.len:
    e.state.pending.setLen(first)

template drainingTypeahead*(e: Editor, body: untyped): ReplayOutcome =
  ## `body`, which drains the typeahead. An exception drops what it left.
  block:
    var drained = false
    try:
      let outcome = body
      drained = true
      outcome
    finally:
      if not drained:
        e.flushTypeahead(tfAll)

proc putRegisterInTypeahead*(e: Editor, keys: seq[string], times: int) =
  ## Put a register's recorded `keys` in front of the typeahead to run `times`
  ## times, as Vim's do_execreg.
  e.keyRouter.typeahead.addFirst QueuedKey(
    kind: qkRegister, register: keys, registerTimes: times, depths: e.replayDepths
  )

proc registerInputs(keys: seq[string], depths: ReplayDepths): seq[QueuedKey] =
  ## The inputs a register's recorded `keys` stand for, up to one that is no
  ## input, which stops the register there.
  for keyStr in keys:
    if keyStr == BreakMark:
      result.add QueuedKey(kind: qkBreak, depths: depths)
      continue
    if keyStr == SelectionMark:
      result.add QueuedKey(kind: qkSelection, depths: depths)
      return
    let click = parseClickMark(keyStr)
    if click.isSome:
      result.add QueuedKey(
        kind: qkClick, row: click.get.row, cell: click.get.cell, depths: depths
      )
      continue
    let combo = stringToKeyCombo(keyStr)
    if combo.isNone:
      result.add QueuedKey(
        kind: qkError, message: "Invalid key in macro: " & keyStr, depths: depths
      )
      return
    result.add QueuedKey(
      kind: qkKey,
      input: KeyInput(combo: combo.get, remap: true, typed: false),
      depths: depths,
    )

proc expandRegister*(e: Editor, register: QueuedKey): ReplayOutcome =
  ## Put the inputs of `register` in front of the typeahead, to run one replay
  ## deeper as a running register (Vim's reg_executing), and its repeats after
  ## them. A register that runs itself goes on until it fails or a Ctrl-C
  ## stops it, as in Vim.
  if e.stopsTooDeep(register.depths.playback):
    return roAbort
  if register.registerTimes > 1:
    var rest = register
    rest.registerTimes -= 1
    e.keyRouter.typeahead.addFirst rest
  var depths = e.replayDepths
  depths.playback += 1
  depths.executing += 1
  e.keyRouter.putInTypeahead(registerInputs(register.register, depths))
  roContinue

proc drainTypeahead*(
    e: Editor,
    outcome: ReplayOutcome,
    step: proc(): ReplayOutcome,
    settle: proc(),
    interrupt: proc(),
    letsHeldGo = false,
    onStop: proc() = nil,
): ReplayOutcome =
  ## Run the typeahead with `step`, which runs what is at its head, after the
  ## input before it ended with `outcome`. An error drops what replays left in
  ## it but keeps the typed input, which then runs as ever, as Vim flushes its
  ## typeahead; a quit drops it all. `roAbort` if any input erred. `settle`
  ## resumes the Insert Ctrl-o waits for, if it may.
  ## Vim's more-prompt reads typed keys before the typeahead, which waits
  ## behind it. Keys held for a mapping run on: they are typed input still
  ## being read. The drain ends when the router holds the keys left, for
  ## more, unless `letsHeldGo`: `step` then lets go of them.
  ##
  ## A long drain looks for a typed Ctrl-C now and then where it is, as Vim's
  ## ui_breakcheck, through `Editor.blockingWait.breakcheck`: nothing else runs
  ## meanwhile, and nothing is drawn, so a replay does not depend on how fast
  ## it runs. `interrupt` then drops the typeahead and puts the Ctrl-C in it.
  ## What the event loop is to answer (`bcLeave`) drops it all and ends the
  ## drain. Either drops the commands the drain queued for the event loop too,
  ## and calls `onStop`, for an input that waits outside the typeahead. After a
  ## Ctrl-C a message tells how many commands that were.
  ## What else came is read once the drain is over.
  result = outcome
  let
    router = e.keyRouter
    pendingBefore = e.state.pending.len
  let previousScope = e.state.replayScope
  e.state.replayScope = ReplayScope(
    active: true, pendingBase: pendingBefore, lspBase: e.lsp.pendingRequestCount
  )
  defer:
    e.state.replayScope = previousScope
  if result == roAbort:
    e.flushTypeahead(tfReplayed)
  var
    lookedAt = getMonoTime()
    ranSinceLook = false
    tookInput = false
    notRun = 0
  defer:
    if tookInput:
      e.blockingWait.finish()
  block draining:
    while true:
      if result == roQuit:
        if router.typeahead.len > 0:
          e.flushTypeahead(tfAll)
        break draining
      if not router.isHoldingKeys and e.showsMorePrompt:
        break draining
      # Insert may resume once the mapping no longer holds it, as after a key.
      if e.endsHeldMapping():
        settle()
      if router.typeahead.len == 0:
        break draining
      if ranSinceLook and not router.isHoldingKeys and e.looksForBreaks and
          getMonoTime() - lookedAt >=
          initDuration(milliseconds = router.breakcheckSliceMs):
        tookInput = true
        let found = e.blockingWait.breakcheck()
        lookedAt = getMonoTime()
        ranSinceLook = false
        if found != bcNone:
          # The input taken goes with the typeahead, as Vim's FLUSH_INPUT.
          e.blockingWait.finish()
          tookInput = false
          let dropped = e.dropPendingOps(pendingBefore)
          if found != bcLeave:
            notRun += dropped
          if not onStop.isNil:
            onStop()
        case found
        of bcNone:
          discard
        of bcInterrupt:
          interrupt()
          if router.typeahead.len == 0:
            break draining
        of bcLeave:
          e.flushTypeahead(tfAll)
          result = roAbort
          break draining
      if router.typeahead.peekFirst.kind == qkResumeInsert:
        e.state.insertResume = router.typeahead.popFirst().resume
        settle()
        continue
      let depths = e.replayDepths
      let ran =
        try:
          step()
        finally:
          e.replayDepths = depths
      ranSinceLook = true
      case ran
      of roContinue:
        discard
      of roAbort:
        result = roAbort
        e.flushTypeahead(tfReplayed)
      of roQuit:
        result = roQuit
      if router.isHoldingKeys and result != roQuit and not letsHeldGo:
        break draining
  # Last, as the Ctrl-C sets a message of its own.
  if notRun > 0:
    e.state.statusMessage =
      "Interrupted: " & $notRun & " queued command" & (if notRun == 1: "" else: "s") &
      " not run"
  when not defined(release):
    # Only the drain leaves input in the typeahead, and only these two wait.
    let more = e.showsMorePrompt
    assert router.typeahead.len == 0 or router.isHoldingKeys or more,
      "input left in the typeahead with nothing to wait for"
    assert not (router.isHoldingKeys and more),
      "keys held for a mapping under the more-prompt"
