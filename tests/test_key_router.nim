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

## Tests for KeyRouter (`src/moepkg/key_router.nim`).
##
## Runtime-mapping decisions on the keys at the head of the typeahead
## (`routeHead`, `flushTimeout`). Built-in
## command resolution is still owned by mode-specific dispatchers via
## `KeyBindingRegistry.processKey` and is covered by `test_key_bindings.nim`.

import std/[unittest, deques]

import ../src/moepkg/key_bindings {.all.}
import ../src/moepkg/key_router {.all.}
import ../src/moepkg/modes
import ../src/moepkg/types

proc newRouter(): KeyRouter =
  let reg = newKeyBindingRegistry()
  newKeyRouter(reg, TimeoutPolicy(timeoutlen: 100, enabled: true))

proc feedKey(
    router: KeyRouter, mode: EditorMode, key: KeyInput, literal: bool
): RouteResult =
  ## `key` comes after the typeahead, and the router decides on its head. A
  ## key it leaves to run as it is runs, off the typeahead.
  router.typeahead.addLast QueuedKey(kind: qkKey, input: key)
  result = router.routeHead(mode, literal)
  if result.kind == rrUnhandled:
    router.typeahead.popFirst()

proc feedKey(router: KeyRouter, mode: EditorMode, combo: KeyCombo): RouteResult =
  ## A key mappings may take, which no command being built reads as it is.
  router.feedKey(mode, KeyInput(combo: combo, remap: true), literal = false)

proc holdAnother(router: KeyRouter, combo: KeyCombo) =
  ## One more key held, as if it came before the router decided.
  router.typeahead.addLast QueuedKey(
    kind: qkKey, input: KeyInput(combo: combo, remap: true)
  )
  router.held += 1

proc left(router: KeyRouter): seq[KeyInput] =
  ## The keys left in the typeahead.
  for queued in router.typeahead:
    result.add queued.input

proc addKeySeqMapping(reg: KeyBindingRegistry, mode: EditorMode, lhs, rhs: string) =
  ## Register a runtime key-sequence mapping (lhs → rhs key string).
  discard reg.addRuntimeMapping(mode, lhs, rhs)

suite "KeyRouter - routeHead runtime key-sequence mapping":
  test "single-key trigger fires immediately (rrRunMapping)":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "j", "Escape")

    let route = router.feedKey(EditorMode.Insert, toKeyCombo('j'))

    check route.kind == rrRunMapping and route.mapping.kind == rmkKeySequence
    check route.mapping.targetKeys == @[toSpecialKeyCombo(skEscape)]
    check router.held == 0

  test "multi-key prefix waits, then fires on exact match":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "jj", "Escape")

    let first = router.feedKey(EditorMode.Insert, toKeyCombo('j'))
    check first.kind == rrWaiting
    check first.waitsForTimeout == true
    check router.held > 0

    let second = router.feedKey(EditorMode.Insert, toKeyCombo('j'))
    check second.kind == rrRunMapping and second.mapping.kind == rmkKeySequence
    check second.mapping.targetKeys == @[toSpecialKeyCombo(skEscape)]
    check router.held == 0

  test "non-prefix key in middle of sequence lets the held key go":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "jj", "Escape")

    discard router.feedKey(EditorMode.Insert, toKeyCombo('j')) # rrWaiting
    let route = router.feedKey(EditorMode.Insert, toKeyCombo('k'))

    check route.kind == rrUnhandled
    check route.key == toKeyCombo('j')
    check router.left.combos == @[toKeyCombo('k')]
    check router.held == 0

  test "a key that breaks a longer mapping hands over the one the held keys complete":
    # Vim 9.2 with `nmap a …` and `nmap abc …`: `abx` runs the `a` mapping,
    # then b and x.
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "a", "Escape")
    router.registry.addKeySeqMapping(EditorMode.Normal, "abc", "Escape")

    discard router.feedKey(EditorMode.Normal, toKeyCombo('a')) # rrWaiting
    discard router.feedKey(EditorMode.Normal, toKeyCombo('b')) # rrWaiting
    let route = router.feedKey(EditorMode.Normal, toKeyCombo('x'))

    check route.kind == rrRunMapping
    check route.lhsKeys.combos == @[toKeyCombo('a')]
    check router.left.combos == @[toKeyCombo('b'), toKeyCombo('x')]

  test "the longest mapping the held keys complete is handed over":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "a", "Escape")
    router.registry.addKeySeqMapping(EditorMode.Normal, "ab", "Escape")
    router.registry.addKeySeqMapping(EditorMode.Normal, "abcd", "Escape")

    for c in "abc":
      discard router.feedKey(EditorMode.Normal, toKeyCombo(c)) # rrWaiting
    let route = router.feedKey(EditorMode.Normal, toKeyCombo('x'))

    check route.kind == rrRunMapping
    check route.lhsKeys.combos == @[toKeyCombo('a'), toKeyCombo('b')]
    check router.left.combos == @[toKeyCombo('c'), toKeyCombo('x')]

  test "the keys past the longest left-hand side are not read":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "ab", "Escape")
    for i in 0 ..< 1002:
      let c = if i == 1: 'b' else: 'a'
      router.typeahead.addLast QueuedKey(
        kind: qkKey, input: KeyInput(combo: toKeyCombo(c), remap: true)
      )

    check router.keysAtHead(2).keys.combos == @[toKeyCombo('a'), toKeyCombo('b')]

    let route = router.routeHead(EditorMode.Normal, literal = false)

    check route.kind == rrRunMapping
    check route.lhsKeys.combos == @[toKeyCombo('a'), toKeyCombo('b')]
    check router.typeahead.len == 1000

  test "a key mappings may not take ends the held keys and completes none":
    # Vim 9.2 with `nmap j …` and `nmap ja …`: a held j and a noremap a run the
    # j mapping, then a.
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "j", "Escape")
    router.registry.addKeySeqMapping(EditorMode.Normal, "ja", "Escape")

    discard router.feedKey(EditorMode.Normal, toKeyCombo('j')) # rrWaiting
    let route = router.feedKey(
      EditorMode.Normal, KeyInput(combo: toKeyCombo('a'), remap: false), literal = false
    )

    check route.kind == rrRunMapping
    check route.lhsKeys.combos == @[toKeyCombo('j')]
    check router.left.combos == @[toKeyCombo('a')]
    check not router.left[0].remap
    check not router.isHoldingKeys

  test "a key mappings may not take passes through when nothing is held":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "ja", "Escape")

    let route = router.feedKey(
      EditorMode.Normal, KeyInput(combo: toKeyCombo('j'), remap: false), literal = false
    )

    check route.kind == rrUnhandled
    check not router.isHoldingKeys

  test "a key a command reads as it is meets the mappings while keys are held":
    # The command is the one before the held keys, so it does not read this key.
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "ja", "Escape")

    let alone = router.feedKey(
      EditorMode.Normal, KeyInput(combo: toKeyCombo('j'), remap: true), literal = true
    )
    check alone.kind == rrUnhandled
    check not router.isHoldingKeys

    discard router.feedKey(EditorMode.Normal, toKeyCombo('j')) # rrWaiting
    let route = router.feedKey(
      EditorMode.Normal, KeyInput(combo: toKeyCombo('a'), remap: true), literal = true
    )
    check route.kind == rrRunMapping and route.mapping.kind == rmkKeySequence

  test "key with no mapping passes through (rrUnhandled)":
    let router = newRouter()
    # No mappings at all
    let route = router.feedKey(EditorMode.Insert, toKeyCombo('x'))
    check route.kind == rrUnhandled
    check route.key == toKeyCombo('x')

  test "single key matching no mapping after empty accumulator passes through":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "jj", "Escape")
    # 'x' is not a prefix of "jj" so it passes through with accumulator len==1
    let route = router.feedKey(EditorMode.Insert, toKeyCombo('x'))
    check route.kind == rrUnhandled
    check router.held == 0

suite "KeyRouter - routeHead mode separation":
  test "Insert mode mapping does not fire in Normal mode":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "jj", "Escape")

    let route = router.feedKey(EditorMode.Normal, toKeyCombo('j'))
    check route.kind == rrUnhandled # no Insert mapping reaches Normal

  test "different mappings per mode resolve independently":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "jj", "Escape")
    router.registry.addKeySeqMapping(EditorMode.Normal, "kk", "i")

    let r1 = router.feedKey(EditorMode.Normal, toKeyCombo('k'))
    check r1.kind == rrWaiting
    let r2 = router.feedKey(EditorMode.Normal, toKeyCombo('k'))
    check r2.kind == rrRunMapping and r2.mapping.kind == rmkKeySequence
    check r2.mapping.targetKeys == @[toKeyCombo('i')]

suite "KeyRouter - flushTimeout":
  test "empty accumulator returns rrCancelled":
    let router = newRouter()
    let route = router.flushTimeout(EditorMode.Insert)
    check route.kind == rrCancelled

  test "exact match fires the mapping":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "jj", "Escape")
    discard router.feedKey(EditorMode.Insert, toKeyCombo('j')) # rrWaiting

    # Manually accumulate the second 'j' so timeout finds an exact match
    router.holdAnother(toKeyCombo('j'))

    let route = router.flushTimeout(EditorMode.Insert)
    check route.kind == rrRunMapping and route.mapping.kind == rmkKeySequence
    check route.mapping.targetKeys == @[toSpecialKeyCombo(skEscape)]
    check router.held == 0

  test "no exact match lets the held keys go (rrUnhandled)":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "jjk", "Escape")
    discard router.feedKey(EditorMode.Insert, toKeyCombo('j')) # rrWaiting

    let route = router.flushTimeout(EditorMode.Insert)
    check route.kind == rrUnhandled
    check route.key == toKeyCombo('j')
    check router.left.combos == @[toKeyCombo('j')]
    check router.held == 0

  test "timeout hands over the mapping the held keys complete":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "a", "Escape")
    router.registry.addKeySeqMapping(EditorMode.Normal, "abc", "Escape")
    discard router.feedKey(EditorMode.Normal, toKeyCombo('a')) # rrWaiting
    discard router.feedKey(EditorMode.Normal, toKeyCombo('b')) # rrWaiting

    let route = router.flushTimeout(EditorMode.Normal)
    check route.kind == rrRunMapping
    check route.lhsKeys.combos == @[toKeyCombo('a')]
    check router.left.combos == @[toKeyCombo('b')]

  test "noremap flag propagates through immediate match and flushTimeout":
    let router = newRouter()
    # noremap=false (:map) on an immediate single-key match
    discard router.registry.addRuntimeMapping(
      EditorMode.Insert, "x", "Escape", noremap = false
    )
    let immediate = router.feedKey(EditorMode.Insert, toKeyCombo('x'))
    check immediate.kind == rrRunMapping and immediate.mapping.kind == rmkKeySequence
    check immediate.mapping.noremap == false

    # noremap=true (:noremap) fired via the timeout-flush path
    discard router.registry.addRuntimeMapping(
      EditorMode.Insert, "yy", "Escape", noremap = true
    )
    discard router.feedKey(EditorMode.Insert, toKeyCombo('y')) # rrWaiting
    router.holdAnother(toKeyCombo('y'))
    let flushed = router.flushTimeout(EditorMode.Insert)
    check flushed.kind == rrRunMapping and flushed.mapping.kind == rmkKeySequence
    check flushed.mapping.noremap == true

suite "KeyRouter - cancel and accessors":
  test "cancel clears the built-in sequence accumulator":
    let router = newRouter()
    router.registry.sequenceState.keys = @[toKeyCombo('g')]
    check router.hasActiveBuiltinSequence() == true

    let cleared = router.cancel()
    check cleared == true
    check router.hasActiveBuiltinSequence() == false

  test "cancel returns false when nothing was pending":
    let router = newRouter()
    let cleared = router.cancel()
    check cleared == false

  test "nextTimeoutMs returns 0 when no mapping prefix pending":
    let router = newRouter()
    check router.nextTimeoutMs(EditorMode.Insert, alwaysRuns = false) == 0

  test "nextTimeoutMs returns timeoutlen while runtime mapping prefix pending":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "jj", "Escape")
    discard router.feedKey(EditorMode.Insert, toKeyCombo('j'))

    check router.nextTimeoutMs(EditorMode.Insert, alwaysRuns = false) == 100

  test "nextTimeoutMs returns 0 when policy disabled":
    let router = newRouter()
    router.updatePolicy(TimeoutPolicy(timeoutlen: 100, enabled: false))
    router.registry.addKeySeqMapping(EditorMode.Insert, "jj", "Escape")
    discard router.feedKey(EditorMode.Insert, toKeyCombo('j'))

    check router.nextTimeoutMs(EditorMode.Insert, alwaysRuns = false) == 0

  test "updatePolicy changes the timeoutlen reflected by nextTimeoutMs":
    let router = newRouter() # initial timeoutlen: 100
    router.registry.addKeySeqMapping(EditorMode.Insert, "jj", "Escape")
    discard router.feedKey(EditorMode.Insert, toKeyCombo('j'))

    check router.nextTimeoutMs(EditorMode.Insert, alwaysRuns = false) == 100
    router.updatePolicy(TimeoutPolicy(timeoutlen: 500, enabled: true))
    check router.nextTimeoutMs(EditorMode.Insert, alwaysRuns = false) == 500

suite "KeyRouter - held keys that run nothing do not time out":
  proc newBuiltinRouter(): KeyRouter =
    result = newRouter()
    result.registry.setupDefaultBindings()

  proc timeoutAfter(router: KeyRouter, mode: EditorMode, keys: string): int =
    for c in keys:
      let route = router.feedKey(mode, toKeyCombo(c))
      doAssert route.kind == rrWaiting
    router.nextTimeoutMs(mode, alwaysRuns = false)

  test "Space in Normal, which only starts built-in sequences":
    let router = newBuiltinRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "Space f w", "g g")

    check router.timeoutAfter(EditorMode.Normal, " ") == 0
    check router.timeoutAfter(EditorMode.Normal, "f") == 0

    let route = router.feedKey(EditorMode.Normal, toKeyCombo('w'))
    check route.kind == rrRunMapping

  test "Space in the Visual modes, which is not bound":
    for mode in [EditorMode.Visual, EditorMode.VisualLine, EditorMode.VisualBlock]:
      let router = newBuiltinRouter()
      router.registry.addKeySeqMapping(mode, "Space x", "g g")
      check router.timeoutAfter(mode, " ") == 0

  test "a key that runs alone times out":
    let router = newBuiltinRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "j k", "g g")
    check router.timeoutAfter(EditorMode.Normal, "j") == 100

  test "a Visual binding VisualLine runs times out":
    let router = newBuiltinRouter()
    router.registry.addKeySeqMapping(EditorMode.VisualLine, "j k", "g g")
    check router.timeoutAfter(EditorMode.VisualLine, "j") == 100

  test "a count times out":
    let router = newBuiltinRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "1 x", "g g")
    check router.timeoutAfter(EditorMode.Normal, "1") == 100

  test "a completed built-in sequence times out":
    let router = newBuiltinRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "g g x", "G")
    check router.timeoutAfter(EditorMode.Normal, "g") == 0
    check router.timeoutAfter(EditorMode.Normal, "g") == 100

  test "a completed shorter mapping times out":
    let router = newBuiltinRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "Space f", "g g")
    router.registry.addKeySeqMapping(EditorMode.Normal, "Space f w", "G")
    check router.timeoutAfter(EditorMode.Normal, " ") == 0
    check router.timeoutAfter(EditorMode.Normal, "f") == 100

  test "a completed shorter command mapping times out":
    let router = newBuiltinRouter()
    discard
      router.registry.addRuntimeMapping(EditorMode.Normal, "Space f", "goto-last-line")
    router.registry.addKeySeqMapping(EditorMode.Normal, "Space f w", "G")
    check router.timeoutAfter(EditorMode.Normal, " ") == 0
    check router.timeoutAfter(EditorMode.Normal, "f") == 100

  test "a key that runs after unbound ones are dropped times out":
    let visual = newBuiltinRouter()
    visual.registry.addKeySeqMapping(EditorMode.Visual, "Space j x", "g g")
    check visual.timeoutAfter(EditorMode.Visual, " ") == 0
    check visual.timeoutAfter(EditorMode.Visual, "j") == 100

    # `Space f` is no built-in sequence, which uses the f up.
    let normal = newBuiltinRouter()
    normal.registry.addKeySeqMapping(EditorMode.Normal, "Space f j k", "g g")
    check normal.timeoutAfter(EditorMode.Normal, " f") == 0
    check normal.timeoutAfter(EditorMode.Normal, "j") == 100

  test "a mapping that starts after an unbound key times out":
    let router = newBuiltinRouter()
    router.registry.addKeySeqMapping(EditorMode.Visual, "Space Q x", "g g")
    router.registry.addKeySeqMapping(EditorMode.Visual, "Q", "G")
    check router.timeoutAfter(EditorMode.Visual, " ") == 0
    check router.timeoutAfter(EditorMode.Visual, "Q") == 100

  test "a key that waits for its operand times out":
    let router = newBuiltinRouter()
    router.registry.addKeySeqMapping(EditorMode.Visual, "Space f w", "g g")
    check router.timeoutAfter(EditorMode.Visual, " ") == 0
    check router.timeoutAfter(EditorMode.Visual, "f") == 100

  test "a sequence of Visual alone does not run in Visual Line":
    let router = newBuiltinRouter()
    discard
      router.registry.addRuntimeMapping(EditorMode.Visual, "Space f", "goto-last-line")
    router.registry.addKeySeqMapping(EditorMode.VisualLine, "Space f w", "g g")
    check router.timeoutAfter(EditorMode.VisualLine, " f") == 0

  test "alwaysRuns times out keys that run nothing alone":
    let router = newBuiltinRouter()
    check router.nextTimeoutMs(EditorMode.Normal, alwaysRuns = true) == 0
    router.registry.addKeySeqMapping(EditorMode.Normal, "Space x", "g g")
    check router.timeoutAfter(EditorMode.Normal, " ") == 0
    check router.nextTimeoutMs(EditorMode.Normal, alwaysRuns = true) == 100

  test "asking for the timeout keeps the command being built":
    let router = newBuiltinRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "Space x", "g g")
    discard router.registry.resolveBuiltin(EditorMode.Normal, toKeyCombo('3'))
    check router.timeoutAfter(EditorMode.Normal, " ") == 0
    check router.registry.sequenceState.numericPrefix == "3"
    check not router.registry.hasPendingKeys

  test "a key typed in Insert or sent to a terminal times out":
    let router = newBuiltinRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "Space x", "Escape")
    check router.timeoutAfter(EditorMode.Insert, " ") == 100

    let terminal = newBuiltinRouter()
    terminal.registry.addKeySeqMapping(EditorMode.Terminal, "Escape Escape", "C-\\ C-n")
    let escape = toSpecialKeyCombo(skEscape)
    check terminal.feedKey(EditorMode.Terminal, escape).kind == rrWaiting
    check terminal.nextTimeoutMs(EditorMode.Terminal, alwaysRuns = false) == 100

proc registerRmkCommand(
    reg: KeyBindingRegistry, mode: EditorMode, lhs, rhs, commandId: string
) =
  ## Register a no-op `Command` and a runtime rmkCommand mapping `lhs -> rhs`.
  let cmd =
    Command(name: rhs, description: "", count: 1, kind: ctAction, commandId: commandId)
  reg.registerCommand(cmd)
  discard reg.addRuntimeMapping(mode, lhs, rhs)

suite "KeyRouter - rmkCommand routing":
  test "feedKey single-key rmkCommand fires immediately in Filer mode":
    let router = newRouter()
    router.registry.registerRmkCommand(
      EditorMode.Filer, "C-j", "window-prev", "window.prev"
    )

    let r = router.feedKey(EditorMode.Filer, toKeyCombo('j', ctrl = true))
    check r.kind == rrRunMapping and r.mapping.kind == rmkCommand
    check r.mapping.command.name == "window-prev"

  test "feedKey multi-key rmkCommand waits then fires on exact match":
    let router = newRouter()
    router.registry.registerRmkCommand(
      EditorMode.Filer, "g d", "go-to-definition", "lsp.goto-definition"
    )

    let waiting = router.feedKey(EditorMode.Filer, toKeyCombo('g'))
    check waiting.kind == rrWaiting

    let fired = router.feedKey(EditorMode.Filer, toKeyCombo('d'))
    check fired.kind == rrRunMapping and fired.mapping.kind == rmkCommand
    check fired.mapping.command.name == "go-to-definition"

  test "flushTimeout fires exact-match rmkCommand (prefix becomes exact)":
    let router = newRouter()
    # Two mappings: "g" alone is a prefix of "g d"; flushing at "g" matches it.
    router.registry.registerRmkCommand(
      EditorMode.Filer, "g", "go-back", "navigate.back"
    )
    router.registry.registerRmkCommand(
      EditorMode.Filer, "g d", "go-to-definition", "lsp.goto-definition"
    )
    let waiting = router.feedKey(EditorMode.Filer, toKeyCombo('g'))
    check waiting.kind == rrWaiting

    let r = router.flushTimeout(EditorMode.Filer)
    check r.kind == rrRunMapping and r.mapping.kind == rmkCommand
    check r.mapping.command.name == "go-back"

  test "rmkCommand in Normal mode is invisible to KeyRouter (file-edit mode)":
    # File-edit modes use getRuntimeKeySeqMappings, which filters out
    # rmkCommand. The command is reached via the normal findBinding path,
    # so the router reports rrUnhandled here.
    let router = newRouter()
    router.registry.registerRmkCommand(
      EditorMode.Normal, "C-j", "window-prev", "window.prev"
    )

    let r = router.feedKey(EditorMode.Normal, toKeyCombo('j', ctrl = true))
    check r.kind == rrUnhandled

  test "rmkCommand in Command overlay is invisible to KeyRouter":
    let router = newRouter()
    router.registry.registerRmkCommand(
      EditorMode.Command, "C-j", "window-prev", "window.prev"
    )

    let r = router.feedKey(EditorMode.Command, toKeyCombo('j', ctrl = true))
    check r.kind == rrUnhandled

suite "KeyRouter - startsMapping":
  test "a mapping starts with a key as the router matches it":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Normal, "C-c x", "d l")
    router.registry.registerRmkCommand(
      EditorMode.Insert, "C-c", "window-prev", "window.prev"
    )
    router.registry.addKeySeqMapping(EditorMode.Visual, "x C-c", "d")
    let ctrlShiftC = KeyCombo(isSpecial: false, char: "c", modifiers: {kmCtrl, kmShift})

    check router.startsMapping(EditorMode.Normal, CtrlC)
    check not router.startsMapping(EditorMode.Normal, ctrlShiftC)
    check router.startsMapping(EditorMode.Insert, CtrlC)
    check not router.startsMapping(EditorMode.Visual, CtrlC)
    check not router.startsMapping(EditorMode.Replace, CtrlC)

  test "Visual Line and Visual Block count Visual's command mappings":
    # The Visual handler runs them there too.
    let router = newRouter()
    router.registry.registerRmkCommand(
      EditorMode.Visual, "C-c", "window-prev", "window.prev"
    )
    check router.startsMapping(EditorMode.VisualLine, CtrlC)
    check router.startsMapping(EditorMode.VisualBlock, CtrlC)

    let keySeq = newRouter()
    keySeq.registry.addKeySeqMapping(EditorMode.Visual, "C-c", "d")
    check not keySeq.startsMapping(EditorMode.VisualLine, CtrlC)

  test "the command line counts only the mappings it runs":
    let router = newRouter()
    router.registry.registerRmkCommand(
      EditorMode.Command, "C-c", "window-prev", "window.prev"
    )
    check not router.startsMapping(EditorMode.Command, CtrlC)

    router.registry.addKeySeqMapping(EditorMode.Command, "C-c", "a")
    check router.startsMapping(EditorMode.Command, CtrlC)

suite "KeyRouter - stale accumulator":
  test "held keys go when the mappings table becomes empty":
    let router = newRouter()
    router.registry.addKeySeqMapping(EditorMode.Insert, "jk", "Escape")
    let waiting = router.feedKey(EditorMode.Insert, toKeyCombo('j'))
    check waiting.kind == rrWaiting
    router.registry.clearRuntimeMappings(EditorMode.Insert)
    let flushed = router.feedKey(EditorMode.Insert, toKeyCombo('x'))
    check flushed.kind == rrUnhandled
    check flushed.key == toKeyCombo('j')
    check router.left.combos == @[toKeyCombo('x')]
    check router.held == 0

proc newBuiltinRegistry(): KeyBindingRegistry =
  ## Registry seeded with a few Normal-mode built-in bindings so resolveBuiltin
  ## can be exercised: 'j' (single binding), 'gg' (sequence), 'f' (operand wait).
  result = newKeyBindingRegistry()

  let down =
    Command(name: "move-down", description: "", kind: ctMotion, motion: Motion.Down)
  result.registerCommand(down)
  result.bindKey(EditorMode.Normal, toKeyCombo('j'), down)

  let gotoStart = Command(
    name: "goto-start", description: "", kind: ctMotion, motion: Motion.FirstLine
  )
  result.registerCommand(gotoStart)
  result.bindSequence(EditorMode.Normal, @[toKeyCombo('g'), toKeyCombo('g')], gotoStart)

  let findChar = Command(
    name: "find-char",
    description: "",
    kind: ctOperatorPending,
    operatorType: "find",
    reverse: false,
    targetChar: "",
  )
  result.registerCommand(findChar)
  result.bindKey(EditorMode.Normal, toKeyCombo('f'), findChar)

suite "KeyRouter - resolveBuiltin":
  test "single-key binding resolves to rrCommand":
    let reg = newBuiltinRegistry()
    let route = reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('j'))
    check route.kind == rrCommand
    check route.command.name == "move-down"

  test "two-key sequence waits (no timeout) then resolves":
    let reg = newBuiltinRegistry()
    let first = reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('g'))
    check first.kind == rrWaiting
    # Built-in sequences never time out (Vim spec), unlike runtime mappings.
    check first.waitsForTimeout == false

    let second = reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('g'))
    check second.kind == rrCommand
    check second.command.name == "goto-start"

  test "numeric prefix is carried into the resolved command's count":
    let reg = newBuiltinRegistry()
    check reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('2')).kind == rrWaiting
    check reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('3')).kind == rrWaiting
    let route = reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('j'))
    check route.kind == rrCommand
    check route.command.count == 23

  test "operator-pending waits then resolves with the operand char":
    let reg = newBuiltinRegistry()
    let waiting = reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('f'))
    check waiting.kind == rrWaiting
    check waiting.waitsForTimeout == false

    let fired = reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('x'))
    check fired.kind == rrCommand
    check fired.command.targetChar == "x"

  test "Escape on an active sequence resolves to rrCancelled":
    let reg = newBuiltinRegistry()
    check reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('g')).kind == rrWaiting
    let route = reg.resolveBuiltin(EditorMode.Normal, toSpecialKeyCombo(skEscape))
    check route.kind == rrCancelled

  test "unbound single key resolves to rrUnhandled":
    let reg = newBuiltinRegistry()
    let route = reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('z'))
    check route.kind == rrUnhandled
    check route.key == toKeyCombo('z')

  test "invalid second key terminates the sequence as rrUnhandled":
    # Only `gg` is bound, so `gz` is invalid. processKey consumes `z` as the
    # sequence terminator and returns none; resolveBuiltin reports rrUnhandled
    # even though `z` was *consumed* (not a pure pass-through — see its note).
    let reg = newBuiltinRegistry()
    check reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('g')).kind == rrWaiting
    let route = reg.resolveBuiltin(EditorMode.Normal, toKeyCombo('z'))
    check route.kind == rrUnhandled
    check route.key == toKeyCombo('z')

  test "Escape with no active sequence is rrUnhandled, not rrCancelled":
    # rrCancelled is reserved for an Escape that consumed pending state; a bare
    # Escape with nothing accumulated falls through as rrUnhandled.
    let reg = newBuiltinRegistry()
    let route = reg.resolveBuiltin(EditorMode.Normal, toSpecialKeyCombo(skEscape))
    check route.kind == rrUnhandled
    check route.key == toSpecialKeyCombo(skEscape)

suite "KeyRouter - typeahead":
  proc input(c: char): KeyInput =
    KeyInput(combo: toKeyCombo(c), remap: false)

  proc combos(router: KeyRouter): string =
    for queued in router.typeahead:
      result.add queued.input.combo.char

  test "keys put in go in front of the keys there, in their order":
    let router = newRouter()
    let outer = ReplayDepths(mapExpand: 1, playback: 3, executing: 0)
    let inner = ReplayDepths(mapExpand: 2, playback: 4, executing: 1)
    router.putInTypeahead([input('c'), input('d')], outer)
    router.putInTypeahead([input('a'), input('b')], inner)
    check router.combos == "abcd"
    check router.typeahead.peekFirst.depths == inner
    check router.typeahead.peekLast.depths == outer
