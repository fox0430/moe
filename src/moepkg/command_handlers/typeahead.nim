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

import std/[options, deques]

import ../[editor, modes, types, key_bindings, key_router, macro_recording, hit_enter]

type ReplayOutcome* = enum
  ## Outcome from a single replayed key, after full processResult side effects.
  roContinue
  roQuit ## hrQuit / hrCquit — main loop terminates
  roAbort ## Error, beep or queued host result — loop stops, app continues

type TypeaheadFlush* = enum
  ## How much of the typeahead `flushTypeahead` drops.
  tfReplayed ## At an error: what replays left.
  tfAll ## At a quit, an exception or an interrupt.

const MaxMacroRecursionDepth* = 100
  ## Macro recursion depth guard (@a inside @a...) before abort.

proc showsMorePrompt*(e: Editor): bool =
  ## Vim's more-prompt is up over the temporary messages.
  e.state.ui.morePromptUp()

proc replayDepths*(e: Editor): ReplayDepths =
  ReplayDepths(
    mapExpand: e.keyRouter.mapExpandDepth,
    playback: e.state.pendingInput.macroState.playbackDepth,
    executing: e.state.pendingInput.macroState.executingDepth,
    repeating: e.state.editState.typing.repeating,
  )

proc `replayDepths=`*(e: Editor, depths: ReplayDepths) =
  e.keyRouter.mapExpandDepth = depths.mapExpand
  e.state.pendingInput.macroState.playbackDepth = depths.playback
  e.state.pendingInput.macroState.executingDepth = depths.executing
  e.state.editState.typing.repeating = depths.repeating

proc stopRecursiveMacro*(e: Editor): ReplayOutcome =
  e.state.statusMessage =
    "Macro recursion limit exceeded (max " & $MaxMacroRecursionDepth & ")"
  roAbort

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
  of qkBreak, qkClick, qkError, qkRegister, qkExecLine, qkResumeInsert, qkRepeatInsert:
    false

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
  var kept: seq[QueuedKey]
  while router.typeahead.len > 0:
    let queued = router.typeahead.popFirst()
    if flush == tfReplayed and queued.isTyped:
      kept.add queued
      continue
    # Vim records typed keys as it reads them, whatever comes of them: the
    # keys a replayed key stands for were read, the typed keys left were not.
    if queued.kind == qkKey and not queued.input.typed:
      e.state.pendingInput.macroState.recordTypedKeys(queued.input.standsFor)
  router.putInTypeahead(kept)
  if flush == tfAll:
    discard e.endsHeldMapping()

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
  ## them.
  if e.state.pendingInput.macroState.playbackDepth >= MaxMacroRecursionDepth:
    return e.stopRecursiveMacro()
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
    e: Editor, outcome: ReplayOutcome, step: proc(): ReplayOutcome, settle: proc()
): ReplayOutcome =
  ## Run the typeahead with `step`, which runs what is at its head, after the
  ## input before it ended with `outcome`. An error drops what replays left in
  ## it but keeps the typed input, which then runs as ever, as Vim flushes its
  ## typeahead; a quit drops it all. `roAbort` if any input erred. `settle`
  ## resumes the Insert Ctrl-o waits for, if it may.
  ## Vim's more-prompt reads typed keys before the typeahead, which waits
  ## behind it. Keys held for a mapping run on: they are typed input still
  ## being read. The drain ends when the router holds the keys left, for
  ## more.
  result = outcome
  let router = e.keyRouter
  if result == roAbort:
    e.flushTypeahead(tfReplayed)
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
      case ran
      of roContinue:
        discard
      of roAbort:
        result = roAbort
        e.flushTypeahead(tfReplayed)
      of roQuit:
        result = roQuit
      if router.isHoldingKeys and result != roQuit:
        break draining
  when not defined(release):
    # Only the drain leaves input in the typeahead, and only these two wait.
    let more = e.showsMorePrompt
    assert router.typeahead.len == 0 or router.isHoldingKeys or more,
      "input left in the typeahead with nothing to wait for"
    assert not (router.isHoldingKeys and more),
      "keys held for a mapping under the more-prompt"
