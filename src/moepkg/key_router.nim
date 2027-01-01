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

## KeyRouter: single owner of the key-dispatch decision pipeline.
##
## The router handles runtime-mapping dispatch decisions (`routeHead`, which
## reads the keys at the head of the typeahead). Built-in command resolution
## (multi-key sequences, single bindings, numeric prefix, f/t/r operand waits)
## lives in `KeyBindingRegistry.processKey`; `resolveBuiltin` (below) wraps it
## into a `RouteResult` via the `rrCommand` variant and is the single decode
## entry shared by every mode dispatcher (Normal/Visual/Replace/Insert).
## Sequence resolution is exercised by Normal (counts, gg/operators) and Visual
## (gg/ge/zf, the `r` operand); Replace/Insert carry no built-in sequences but
## still route through it so a user `:rmap`/`:imap` multi-key command binding
## (which `addRuntimeMapping` stores in `sequences[mode]`) resolves correctly.
##
## Keys a runtime mapping may yet take stay at the head of the typeahead, as
## in Vim's typebuf; the router only counts them (`held`). The built-in sequence
## accumulator (`KeyBindingRegistry.sequenceState`) is *deliberately*
## registry-owned — this split is the intended end state, not a pending
## migration:
##
## - `processKey`'s sequence FSM lives in `key_bindings` and is the only writer;
##   every other toucher goes through named registry APIs (`isWaitingForChar`,
##   `clearSequence`, `hasActiveSequence`). The one exception is `heldKeysRun`,
##   which tries the held keys through `processKey` and puts the state back, so
##   `processKey` must keep no state of a sequence outside `sequenceState`.
## - All of those callers (the Normal dispatcher included) hold the registry but
##   not the router. Relocating the storage into the router would force
##   either router wiring into `NormalModeHandler`/`CommandExecutionContext`/
##   `VisualModeHandler` (shotgun surgery) or a registry back-reference to
##   router state (a cosmetic move).
## - The router already fronts the accumulator where dispatch needs it
##   (`hasActiveBuiltinSequence`/`clearBuiltinSequence`/`cancel` below), so
##   "router = single decode entry point" holds at the API level as-is.

import std/[tables, deques, sequtils]

import key_router/types
import key_bindings except Command
import modes

export types

proc newKeyRouter*(registry: KeyBindingRegistry, policy: TimeoutPolicy): KeyRouter =
  KeyRouter(registry: registry, policy: policy, mapExpandDepth: 0)

proc updatePolicy*(router: KeyRouter, policy: TimeoutPolicy) {.inline.} =
  ## Update the timeout policy (call when config reloads).
  router.policy = policy

proc isHoldingKeys*(router: KeyRouter): bool =
  ## True while runtime-mapping keys wait for the rest of a mapping.
  router.held > 0

proc putInTypeahead*(router: KeyRouter, items: openArray[QueuedKey]) =
  ## Put `items` in front of the typeahead, in their order.
  for i in countdown(items.high, 0):
    router.typeahead.addFirst items[i]

proc putInTypeahead*(
    router: KeyRouter, keys: openArray[KeyInput], depths: ReplayDepths, stuffed = false
) =
  ## Put `keys` in front of the typeahead, in their order, to run at `depths`.
  for i in countdown(keys.high, 0):
    router.typeahead.addFirst QueuedKey(
      kind: qkKey, input: keys[i], depths: depths, stuffed: stuffed
    )

proc dropHeldKeys*(router: KeyRouter) =
  ## Drop the keys held for a mapping, which then run nothing.
  for _ in 0 ..< router.held:
    discard router.typeahead.popFirst()
  router.held = 0
  router.mapExpandDepth = 0

proc heldKeysLabel*(router: KeyRouter): string =
  ## The held keys, as Vim's showcmd shows them.
  for i in 0 ..< router.held:
    result.add(router.typeahead[i].input.combo.keyComboLabel)

proc cancel*(router: KeyRouter): bool {.discardable.} =
  ## Cancel pending dispatch state that Escape should clear. Currently this
  ## is the built-in multi-key sequence accumulator only; the keys held for a
  ## runtime mapping have already run by the time Escape reaches the
  ## handlers. Returns true iff something was cleared.
  router.registry.clearAllPending()

proc clearBuiltinSequence*(router: KeyRouter): bool {.discardable.} =
  ## Clear only the built-in sequence accumulator. Returns true iff something
  ## was cleared. Used by handlers that need to reset operator-pending state
  ## after dispatching a command without going through Escape.
  if router.registry.hasActiveSequence():
    router.registry.clearSequence()
    return true
  return false

proc hasActiveBuiltinSequence*(router: KeyRouter): bool {.inline.} =
  ## True iff a built-in multi-key sequence, numeric prefix, or operand wait
  ## (f/t/r) is currently in progress.
  router.registry.hasActiveSequence()

proc mappingsFor(
    router: KeyRouter, mode: EditorMode, view: ModeStateKind
): seq[RuntimeKeyMapping] =
  ## Pick the appropriate mapping table for `mode`. File-edit modes and the
  ## Command overlay only consider key-sequence mappings (rmkCommand bindings
  ## are reached through the normal `findBinding` path in those modes);
  ## special modes also expose rmkCommand mappings so users can `nmap` editor
  ## commands while a viewer is focused. The mappings of the listing `view`
  ## come first, commands included, so they win over the mode's for the same
  ## keys, as Vim's `<buffer>` ones. The mode's command mappings that go on from
  ## one of them are added too, or the shorter one would always run first.
  let
    ofView = router.registry.viewMappings[view] & router.registry.viewDefaults[view]
    keySeqOnly = mode.isFileEditMode or mode == EditorMode.Command
  if keySeqOnly and ofView.len == 0:
    # Runs for every key, so do not copy the command mappings to drop them.
    return router.registry.getRuntimeKeySeqMappings(mode)
  result = ofView
  if keySeqOnly:
    for m in router.registry.getAllRuntimeMappings(mode):
      if m.kind == rmkKeySequence or
          ofView.anyIt(
            m.triggerKeys.len > it.triggerKeys.len and
              m.triggerKeys.startsWith(it.triggerKeys)
          ):
        result.add m
  else:
    result.add router.registry.getAllRuntimeMappings(mode)

proc startsMapping*(
    router: KeyRouter, mode: EditorMode, key: KeyCombo, view = mskNone
): bool =
  ## True when a mapping of `mode` starts with `key`, as the router matches
  ## keys. A typed Ctrl-C one does is a key, not an interrupt, as Vim's
  ## mapped_ctrl_c. The command line runs only key-sequence mappings; the
  ## modes with key bindings also run command mappings through them, and the
  ## Visual Line and Visual Block ones Visual's as well. `view` is as in
  ## `routeHead`.
  proc starts(mode: EditorMode, kinds: set[RuntimeMappingKind]): bool =
    router.registry.runtimeMappings.withValue(mode, mappings):
      for m in mappings[]:
        if m.kind in kinds and m.triggerKeys.len > 0 and m.triggerKeys[0] == key:
          return true

  for mappings in [
    router.registry.viewMappings[view], router.registry.viewDefaults[view]
  ]:
    for m in mappings:
      if m.triggerKeys[0] == key:
        return true

  case mode
  of EditorMode.Command:
    starts(mode, {rmkKeySequence})
  of EditorMode.VisualLine, EditorMode.VisualBlock:
    starts(mode, {rmkKeySequence, rmkCommand}) or starts(
      EditorMode.Visual, {rmkCommand}
    )
  else:
    starts(mode, {rmkKeySequence, rmkCommand})

proc keysAtHead(router: KeyRouter, limit: int): tuple[keys: seq[KeyInput], ends: bool] =
  ## The keys at the head of the typeahead mappings may take, up to `limit`,
  ## and whether something follows them that ends them: an input that is not
  ## a key, or a key mappings may not take, as Vim reads a noremap key. The
  ## Insert Ctrl-o waits for is one: Vim puts it back as noremap keys
  ## (put_reedit_in_typebuf).
  ## Keys only a listing's built-in keys may take (`meetsViewKeys`) do not mix
  ## with those either.
  ## `limit` is the longest left-hand side: no key past it changes the
  ## decision, so a long replay is not read whole for each key.
  let remap = router.typeahead.peekFirst.input.remap
  for queued in router.typeahead:
    if result.keys.len == limit:
      return
    if queued.kind != qkKey or queued.input.remap != remap or
        not (remap or queued.input.meetsViewKeys):
      result.ends = true
      return
    result.keys.add queued.input

proc routeHead*(
    router: KeyRouter, mode: EditorMode, literal: bool, ends = false, view = mskNone
): RouteResult =
  ## Decide on the key at the head of the typeahead, a key, against the
  ## mappings of `mode`, as Vim's handle_mapping reads its typebuf: hold it
  ## and the keys after it while they start a longer mapping and nothing ends
  ## them, else take the longest left-hand side they start with off the
  ## typeahead, else leave the key to run as it is. `ends` when no more keys
  ## are to come (the timeout). Every key comes here before the layers that
  ## run it, so none runs ahead of the keys held before it.
  ## `literal` is true when the command being built reads the key as it is
  ## (an operand, an Escape that ends it). That is the command before the
  ## held keys, so it counts only while none are held.
  ## `view` is the listing whose own mappings come ahead of the mode's.
  let head = router.typeahead.peekFirst.input
  if router.held == 0 and literal:
    return RouteResult(kind: rrUnhandled, key: head.combo)
  let mappings =
    if head.remap:
      router.mappingsFor(mode, view)
    elif head.meetsViewKeys:
      router.registry.viewDefaults[view]
    else:
      @[]
  router.held = 0
  if mappings.len == 0:
    return RouteResult(kind: rrUnhandled, key: head.combo)
  var longest = 0
  for m in mappings:
    longest = max(longest, m.triggerKeys.len)
  let (keys, broken) = router.keysAtHead(longest)
  let combos = keys.combos
  if not (ends or broken):
    for m in mappings:
      if m.triggerKeys.len > combos.len and m.triggerKeys.startsWith(combos):
        # If no key comes within timeoutlen, the timeout decides, unless the
        # held keys would run nothing (`nextTimeoutMs`).
        router.held = keys.len
        return RouteResult(kind: rrWaiting, waitsForTimeout: true)
  var taken = none(RuntimeKeyMapping)
  for m in mappings:
    let n = m.triggerKeys.len
    if n <= combos.len and combos.startsWith(m.triggerKeys) and
        (taken.isNone or n > taken.get.triggerKeys.len):
      taken = some(m)
  if taken.isNone:
    return RouteResult(kind: rrUnhandled, key: head.combo)
  result = RouteResult(kind: rrRunMapping, mapping: taken.get)
  while result.lhsKeys.len < taken.get.triggerKeys.len:
    let queued = router.typeahead.popFirst()
    result.lhsKeys.add queued.input
    result.depths = queued.depths

proc flushTimeout*(router: KeyRouter, mode: EditorMode, view = mskNone): RouteResult =
  ## Called when the key-mapping timeout fires: decide on the held keys as if
  ## nothing came after them (see `routeHead`).
  if not router.isHoldingKeys:
    return RouteResult(kind: rrCancelled)
  router.routeHead(mode, literal = false, ends = true, view = view)

proc resolveBuiltin*(
    registry: KeyBindingRegistry, mode: EditorMode, combo: KeyCombo
): RouteResult =
  ## Resolve a built-in binding/sequence/operand to a `RouteResult`. Thin
  ## wrapper over `KeyBindingRegistry.processKey`: a resolved command becomes
  ## `rrCommand`; the `none` cases are classified by observing the registry's
  ## sequence state — an active sequence means "still accumulating" (`rrWaiting`),
  ## an Escape that ended pending keys or an operand wait is `rrCancelled`, and
  ## anything else is `rrUnhandled`. A key with no binding is `rrUnhandled` even
  ## after a count or a `"x` register name (Escape after them included): those
  ## stay in the registry until the caller, finding nothing else that runs the
  ## key, drops them.
  ##
  ## Built-in sequence prefixes never time out (Vim spec), so `rrWaiting`
  ## carries `waitsForTimeout = false` — unlike runtime-mapping prefixes.
  ##
  ## NOTE: `rrUnhandled` here is *not* a pure pass-through. `combo` may already
  ## have been consumed by `processKey` as the terminator of an invalid sequence
  ## (e.g. `z` after `g` when only `gg` is bound) or as bad operand input. Every
  ## mode dispatcher collapses each non-`rrCommand` result to "handled / fall
  ## through to char input", so this is harmless today; a caller must NOT feed
  ## `route.key` back into built-in processing or it would double-handle the
  ## terminator key. The one place that re-routes — the VisualBlock/VisualLine
  ## fallback to shared Visual bindings — gates on `rrUnhandled` for a key that
  ## ended no pending keys (`hasPendingKeys`), so it never drives `processKey`
  ## twice over one key.
  ##
  ## Lives in the router module (not `key_bindings`) because it returns the
  ## router-owned `RouteResult`; moving it into `key_bindings` would require
  ## that module to import `key_router/types`, which already imports
  ## `key_bindings` — a cycle. It takes a `KeyBindingRegistry` (not a
  ## `KeyRouter`) by design: the built-in accumulator is registry-owned and the
  ## mode dispatchers hold the registry, not the router (see the module
  ## docstring for why that ownership split is the intended end state).
  let wasEscapeOnActive =
    combo.isSpecial and combo.special == skEscape and registry.hasPendingKeys()
  let cmdOpt = registry.processKey(mode, combo)
  if cmdOpt.isSome:
    return RouteResult(kind: rrCommand, command: cmdOpt.get)
  if wasEscapeOnActive:
    return RouteResult(kind: rrCancelled)
  if registry.lastKeyUnbound:
    return RouteResult(kind: rrUnhandled, key: combo)
  if registry.hasActiveSequence():
    return RouteResult(kind: rrWaiting, waitsForTimeout: false)
  return RouteResult(kind: rrUnhandled, key: combo)

proc heldKeysRun(router: KeyRouter, mode: EditorMode, view: ModeStateKind): bool =
  ## True unless the held keys, let go with no command being built, would
  ## surely run nothing, as Space in Normal, which only starts built-in
  ## sequences. Only Normal and Visual have such keys. Walks the keys as the
  ## mode handlers resolve them, on a scratch sequence state.
  if mode notin {
    EditorMode.Normal, EditorMode.Visual, EditorMode.VisualLine, EditorMode.VisualBlock
  }:
    return true
  let
    registry = router.registry
    mappings = router.mappingsFor(mode, view)
    saved = registry.sequenceState
  var keys: seq[KeyCombo]
  for i in 0 ..< router.held:
    keys.add router.typeahead[i].input.combo
  registry.clearSequence()
  defer:
    registry.sequenceState = saved
  for i, key in keys:
    # A key in the middle of a sequence is used up by it, mapped or not.
    let startsCommand = not registry.hasPendingKeys
    if startsCommand:
      if key.isEscOrCtrlC:
        return true
      for m in mappings:
        if keys.toOpenArray(i, keys.high).startsWith(m.triggerKeys):
          return true
    var route = registry.resolveBuiltin(mode, key)
    if route.kind == rrUnhandled and startsCommand and
        mode in {EditorMode.VisualLine, EditorMode.VisualBlock}:
      # They run Visual's bindings as well.
      route = registry.resolveBuiltin(EditorMode.Visual, key)
    if route.kind == rrCommand:
      return true
    if registry.hasActiveSequence and not registry.isMidSequence:
      # A count, or a command that waits for its operand.
      return true
  false

proc nextTimeoutMs*(
    router: KeyRouter, mode: EditorMode, alwaysRuns: bool, view = mskNone
): int =
  ## Return the milliseconds the main loop should arm an application timeout
  ## for, with the mappings of `mode`. Zero means no timeout is needed: no keys
  ## are held, or they would run nothing. `alwaysRuns` is true when even an
  ## unbound key does something where the editor is.
  if not router.policy.enabled or router.policy.timeoutlen <= 0 or router.held == 0:
    return 0
  if alwaysRuns or router.heldKeysRun(mode, view):
    return router.policy.timeoutlen
  return 0
