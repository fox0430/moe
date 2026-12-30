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

## Keybinding management system
##
## Dispatch logic (`processKey`, runtime mappings, default-binding setup, and
## event-to-keycombo conversion). The underlying types and primitives
## (`Command`, `KeyBindingRegistry`, `registerCommand`, `bindKey`, ...) live
## in `key_bindings/registry.nim` and are re-exported below, so external
## importers can continue to `import key_bindings` unchanged.

import std/[tables, strutils, options, sequtils]

import celina_backend as celina

import modes, logger, unicode_utils, register_names, vim_key_notation
import key_bindings/registry
export registry

# Default `Command` definitions and the per-mode binding tables. Importing them
# here populates the registry side-effect-free at compile time; their entry
# procs (`registerAllCommands`, `bindNormalMode`, ...) are invoked from
# `setupDefaultBindings` below.
import
  key_bindings/
    [commands, normal_bindings, visual_bindings, insert_bindings, view_bindings]

const MaxNumericPrefix* = 1_000_000
  ## Cap on the count prefix. Iterative motions loop `count` times even when
  ## the cursor is stuck, so an unbounded value (e.g. `99999999w`) locks up.

proc countTimes*(a, b: int): int =
  ## `a` times `b`, two counts that are not negative, capped at
  ## `MaxNumericPrefix` before the product can overflow (`2d3w` deletes six
  ## words)
  if a > 0 and b > MaxNumericPrefix div a:
    MaxNumericPrefix
  else:
    a * b

const RegisterSelect = "register-select"

proc unbindKey*(registry: KeyBindingRegistry, mode: EditorMode, combo: KeyCombo) =
  ## Remove a key binding
  if mode in registry.bindings:
    registry.bindings[mode].keepItIf(it.combo != combo)

proc typedPrefix(registry: KeyBindingRegistry): string =
  ## The count and register held for the next command (`3"a2`).
  registry.sequenceState.registerKeys & registry.sequenceState.numericPrefix

proc typedSequence(registry: KeyBindingRegistry): string =
  ## The keys of the sequence so far.
  for key in registry.sequenceState.keys:
    result.add(key.keyComboLabel)

proc typedKeys*(registry: KeyBindingRegistry): string =
  ## The keys typed for the command being built, as Vim's showcmd shows them.
  registry.typedPrefix & registry.sequenceState.pendingKeys & registry.typedSequence

proc clearSequence*(registry: KeyBindingRegistry) =
  ## Clear the current key sequence
  registry.sequenceState.keys = @[]
  registry.sequenceState.possibleSequences = @[]
  registry.sequenceState.pendingCommand = none(Command)
  registry.sequenceState.pendingKeys = ""
  registry.sequenceState.waitingForChar = false
  registry.sequenceState.numericPrefix = ""
  registry.sequenceState.register = none(char)
  registry.sequenceState.registerCount = 0
  registry.sequenceState.registerKeys = ""

proc hasPendingKeys*(registry: KeyBindingRegistry): bool =
  ## A sequence prefix or an operand wait is pending, so the next key ends it.
  ## A count alone does not count.
  registry.sequenceState.keys.len > 0 or registry.sequenceState.waitingForChar

proc hasActiveSequence*(registry: KeyBindingRegistry): bool =
  ## A command is being built: keys of a sequence, an operand wait, a count or
  ## a `"x` register name typed before the command.
  registry.hasPendingKeys or registry.sequenceState.numericPrefix.len > 0 or
    registry.sequenceState.register.isSome

proc clearNumericPrefix*(registry: KeyBindingRegistry) =
  ## Clear the accumulated count prefix once a command has consumed it.
  ## Every command `processKey` emits passes through `applyCountToCommand`,
  ## which calls this — the prefix never outlives the command that consumed
  ## it, so command execution never needs to clear it remotely.
  registry.sequenceState.numericPrefix = ""

proc isWaitingForChar*(registry: KeyBindingRegistry): bool =
  ## True while `processKey` holds a pending command waiting for its operand
  ## character (`f`/`t`/`r`, ...). Named API for the same reason as
  ## `clearNumericPrefix`.
  registry.sequenceState.waitingForChar

proc operandCommand*(registry: KeyBindingRegistry): Option[Command] =
  ## The command waiting for its operand key (`f`, `r`, `"`), if any.
  if registry.sequenceState.waitingForChar:
    registry.sequenceState.pendingCommand
  else:
    none(Command)

proc lastKeyUnbound*(registry: KeyBindingRegistry): bool =
  ## True when the key `processKey` last took had no binding. A count or a
  ## register typed before it is kept for the caller to drop.
  registry.sequenceState.unbound

proc isMidSequence*(registry: KeyBindingRegistry): bool =
  ## True while `processKey` holds the first keys of a multi-key sequence
  ## (the `g` of `gg`). Named API for the same reason as `clearNumericPrefix`.
  registry.sequenceState.keys.len > 0

proc continuesCount*(registry: KeyBindingRegistry, combo: KeyCombo): bool =
  ## `combo` is a `0` after the first digits of a count (`10j`), which Vim
  ## reads without mappings (no_zero_mapping).
  not combo.isSpecial and combo.modifiers == {} and combo.char == "0" and
    registry.sequenceState.numericPrefix.len > 0

proc awaitOperand*(registry: KeyBindingRegistry, command: Command, typedKeys: string) =
  ## Make the next key the operand of `command`, for a command that takes one
  ## only sometimes (`q` takes a register unless it stops a recording).
  ## `typedKeys` gave it.
  registry.sequenceState.keys = @[]
  registry.sequenceState.possibleSequences = @[]
  registry.sequenceState.pendingCommand = some(command)
  registry.sequenceState.pendingKeys = typedKeys
  registry.sequenceState.waitingForChar = true

proc clearAllPending*(registry: KeyBindingRegistry): bool {.discardable.} =
  ## Clear all key-dispatch pending state that Escape should cancel. Currently
  ## this only covers the built-in multi-key sequence accumulator; the keys
  ## held for a runtime mapping are left alone, since the router lets them go
  ## before an Escape reaches the handlers, as Vim does.
  ## Returns true iff something was cleared. Centralising this call lets
  ## handler.nim stop reaching into registry internals; future phases extend
  ## the body without revisiting handler.nim.
  if registry.hasActiveSequence():
    registry.clearSequence()
    return true
  return false

proc parseKeyString*(s: string): seq[KeyCombo] =
  ## Parse a key string into a sequence of KeyCombos.
  ## Supports space-separated tokens (e.g., "C-s Enter", "g g") and
  ## Vim-style concatenated characters (e.g., "jj" = two j presses).
  ## Returns empty seq on parse error.
  let parts = s.strip().split(' ')
  for part in parts:
    if part.len == 0:
      continue
    let combo = parseKeyCombo(part)
    if combo.isSome:
      result.add(combo.get)
    elif part.len > 1 and '-' notin part:
      # Reject uppercase modifier-letter runs — "CC" is almost always a typo
      # for "C-C", so silently treating it as two Shift+C presses is worse
      # than surfacing an error at the caller.
      if part.allIt(it in {'C', 'M', 'S'}):
        return @[]
      # Vim-style concat (e.g. "jj"); iterate by char to keep multi-byte intact.
      for (r, _) in part.chars:
        let charCombo = parseKeyCombo($r)
        if charCombo.isNone:
          return @[]
        result.add(charCombo.get)
    else:
      return @[]

proc parseBracketKey(body: string): Option[KeyCombo] =
  ## The key `<body>` names in a mapping, as Vim's key notation: a named
  ## key or one with modifiers. Vim's own names are read as well as moe's.
  let
    nameStart = body.rfind('-') + 1
    name = body[nameStart ..^ 1]
  if name.len == 0 or nameStart == 0 and name.charLen == 1:
    return none(KeyCombo)
  let moeName =
    case name.toLowerAscii
    of "cr":
      "Enter"
    of "bs":
      "Backspace"
    of "del":
      "Delete"
    of "lt":
      "<"
    of "bar":
      "|"
    of "bslash":
      "\\"
    of "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12":
      name.toUpperAscii
    else:
      name
  parseKeyCombo(body[0 ..< nameStart] & moeName)

proc parseBracketToken(token: string, leader: seq[KeyCombo]): seq[KeyCombo] =
  ## Parse a token with `<...>` keys in it, such as `<leader>ff`. Empty when
  ## one names no key.
  var i = 0
  while i < token.len:
    if token[i] == '<':
      let close = token.find('>', i)
      # `<>` and a `<` another one follows first are the keys themselves.
      if close > i + 1 and token.find('<', i + 1) notin i + 1 .. close:
        let body = token[i + 1 ..< close]
        if cmpIgnoreCase(body, "leader") == 0:
          if leader.len == 0:
            return @[]
          result.add leader
        else:
          let combo = parseBracketKey(body)
          if combo.isNone:
            return @[]
          result.add combo.get
        i = close + 1
        continue
    let next = token.find('<', i + 1)
    let text = token[i ..< (if next < 0: token.len else: next)]
    # As without `<...>`: `C-w` among other keys is more likely a typo.
    if '-' in text and text.len > 1:
      return @[]
    # As `parseKeyString`: `CS` is more likely a typo for `C-s`.
    if text.len > 1 and text.allIt(it in {'C', 'M', 'S'}):
      return @[]
    # `Enter` or `F1` here is more likely the named key than its letters.
    if text.charLen > 1 and text[0] in {'A' .. 'Z'} and parseKeyCombo(text).isSome:
      return @[]
    for (r, _) in text.chars:
      result.add KeyCombo(isSpecial: false, char: $r)
    i += text.len

proc parseLhs*(s: string, leader: seq[KeyCombo]): seq[KeyCombo] =
  ## Parse the left-hand side of a mapping: `parseKeyString`'s notation, with
  ## `<leader>` and Vim's `<C-w>` and `<Space>` as well. Empty on an error.
  for token in strutils.splitWhitespace(s):
    let keys =
      if token.len > 1 and '<' in token and parseKeyCombo(token).isNone:
        parseBracketToken(token, leader)
      else:
        parseKeyString(token)
    if keys.len == 0:
      return @[]
    result.add keys

proc parseLeader*(s: string): seq[KeyCombo] =
  ## The keys the `leader` setting names. Empty on an error. `" "` is Space,
  ## as Vim's `let mapleader = " "`, and `""` the default, as an empty mapleader.
  if s.len == 0:
    return @[KeyCombo(isSpecial: false, char: DefaultLeader)]
  if s == " ":
    return @[KeyCombo(isSpecial: false, char: " ")]
  parseLhs(s, leader = @[])

proc charKey*(c: string): KeyCombo =
  ## The key that types the character `c`, whose bytes it keeps. DEL is itself.
  case c[0]
  of '\t':
    KeyCombo(isSpecial: true, special: skTab)
  of '\r':
    KeyCombo(isSpecial: true, special: skEnter)
  of '\e':
    KeyCombo(isSpecial: true, special: skEscape)
  of '\0':
    # Ctrl-@, which arrives as Ctrl-Space.
    KeyCombo(isSpecial: false, char: " ", modifiers: {kmCtrl})
  of '\x01' .. '\x08', '\x0a' .. '\x0c', '\x0e' .. '\x1a', '\x1c' .. '\x1f':
    KeyCombo(
      isSpecial: false, char: $chr(c[0].ord + 0x40).toLowerAscii, modifiers: {kmCtrl}
    )
  else:
    KeyCombo(isSpecial: false, char: c)

type RhsBracketKind = enum
  rbText ## Not a key: `<b>` types its letters, as Vim.
  rbKey
  rbLeader
  rbUnread ## Vim reads a key moe cannot: `<Cmd>`, `<Insert>`.

proc rhsBracketEnd(s: string, start: int): int =
  ## The `>` that closes the `<` at `start`, or -1. After modifiers, any one
  ## character is the key: `<C->>`.
  let keyStart = vimModifiersEnd(s, start + 1)
  if keyStart > start + 1:
    let next = keyStart + s.runeLenAt(keyStart)
    if next < s.len and s[next] == '>':
      return next
  result = s.find('>', keyStart)
  if result >= 0 and s.find('<', start + 1) in start + 1 ..< result:
    result = -1

proc rhsBracketKind(body: string): RhsBracketKind =
  if cmpIgnoreCase(body, "leader") == 0:
    rbLeader
  elif body.len > 0 and parseBracketKey(body).isSome:
    rbKey
  elif vimMappingReadsAsKey(body):
    rbUnread
  else:
    rbText

proc isNopRhs(rhs: string): bool =
  ## Vim reads `<Nop>` only as a whole right-hand side: `a<Nop>b` is its letters.
  cmpIgnoreCase(rhs, "<Nop>") == 0

proc rhsIsVimNotation*(rhs: string): bool =
  ## `rhs` is read as Vim reads it, not by `parseKeyString`: it is `<Nop>`, or
  ## has a `<...>` Vim or `parseLhs` reads as keys. Nothing else counts, not a
  ## raw control character either.
  if rhs.isNopRhs:
    return true
  var i = rhs.find('<')
  while i >= 0:
    let close = rhsBracketEnd(rhs, i)
    if close > i and rhsBracketKind(rhs[i + 1 ..< close]) != rbText:
      return true
    i = rhs.find('<', i + 1)

proc parseVimRhs(
    s: string, leader: seq[KeyCombo]
): tuple[keys: seq[KeyCombo], unread: string] =
  ## Read `s`, valid UTF-8, as Vim does: each character is a key, a space too,
  ## and `<...>` names one. A raw Ctrl-V is not a key but quotes the character
  ## after it: the `<` of `^V<CR>` is a `<`. `unread` is the first `<...>` Vim
  ## reads as a key and moe cannot, such as `<Cmd>`.
  if s.isNopRhs:
    return
  var i = 0
  while i < s.len:
    if s[i] == '<':
      let close = rhsBracketEnd(s, i)
      if close > i:
        let body = s[i + 1 ..< close]
        let kind = rhsBracketKind(body)
        case kind
        of rbKey:
          result.keys.add parseBracketKey(body).get
        of rbLeader:
          result.keys.add leader
        of rbUnread:
          return (@[], s[i .. close])
        of rbText:
          discard
        if kind != rbText:
          i = close + 1
          continue
    elif s[i] == '\x16':
      inc i
      if i == s.len:
        break
    let n = s.runeLenAt(i)
    result.keys.add charKey(s[i ..< i + n])
    i += n

const InvalidRhsError* = "Invalid mapping target"
  ## The error of a right-hand side that names no keys. It leaves out which.

proc parseRhsKeys*(
    rhs: string, leader: seq[KeyCombo]
): tuple[keys: seq[KeyCombo], error: string] =
  ## The keys of a right-hand side that is keys, in Vim's notation or moe's, or
  ## why it cannot be read, for a caller that shows `rhs` itself. `<Nop>` is no
  ## keys and no error.
  if validateUtf8(rhs) >= 0:
    return (@[], InvalidRhsError & ": not valid UTF-8")
  if not rhs.isNopRhs and rhs.strip.isNopRhs:
    # Vim types its letters, which nobody means.
    return (@[], "<Nop> must be the whole right-hand side, with no space around it")
  if rhsIsVimNotation(rhs):
    let (keys, unread) = parseVimRhs(rhs, leader)
    if unread.len > 0:
      return (@[], "Vim's " & unread & " is not read in a right-hand side yet")
    return (keys, "")
  result.keys = parseKeyString(rhs)
  if result.keys.len == 0:
    result.error = InvalidRhsError

proc setLeader*(registry: KeyBindingRegistry, s: string) =
  ## Use `s` for the `<leader>` of the mappings defined from now on. A leader
  ## `s` names no key of keeps the one before.
  let leader = parseLeader(s)
  if leader.len > 0:
    registry.leader = leader

proc ctrlShiftedChar*(lhs: string): string =
  ## The first bare Ctrl with an uppercase letter or Shift in `lhs`, such as
  ## `C-V` or `C-S-v`, or "": neither makes another key. So is Shift with the
  ## other characters Ctrl takes, as in `C-S-/`. Vim's `<C-V>` is its usual
  ## spelling of Ctrl-v, not reported.
  for token in strutils.splitWhitespace(lhs):
    if token.startsWith('<'):
      continue
    let parts = token.split('-')
    if parts.len < 2 or parts[^1].len != 1 or
        parts[^1][0] notin CtrlChars + {'A' .. 'Z', '/'}:
      continue
    let mods = parts[0 ..^ 2].mapIt(it.toUpperAscii)
    if ("C" in mods or "CTRL" in mods) and
        (parts[^1][0] in {'A' .. 'Z'} or "S" in mods or "SHIFT" in mods):
      return token
  ""

proc keysNotation*(keys: seq[KeyCombo]): string =
  ## `keys` as a listing shows them and `parseLhs` reads them back: joined, as
  ## Vim's `:map` does, or space-separated where that would name other keys
  ## (`U p`).
  let names = keys.mapIt(it.keyNotation)
  result = names.join
  if parseLhs(result, leader = @[]) != keys:
    result = names.join(" ")

proc rebuildEffectiveBindings*(registry: KeyBindingRegistry, mode: EditorMode) =
  ## Rebuild the effective `bindings`/`sequences` tables for `mode` from the
  ## pristine default snapshot plus the user's rmkCommand runtime mappings. Run
  ## after every runtime-mapping mutation so removing/clearing a mapping falls
  ## back to the built-in default. rmkKeySequence mappings dispatch through the
  ## KeyRouter and never touch these tables, so they are skipped. Only config
  ## mutations call this; the hot path (`processKey`) just reads the tables.
  registry.bindings[mode] = registry.defaultBindings.getOrDefault(mode)
  registry.sequences[mode] = registry.defaultSequences.getOrDefault(mode)
  for m in registry.runtimeMappings.getOrDefault(mode):
    if m.kind == rmkCommand:
      if m.triggerKeys.len == 1:
        registry.bindKey(mode, m.triggerKeys[0], m.command)
      else:
        registry.bindSequence(mode, m.triggerKeys, m.command)

proc insertBuiltinKeyError(mode: EditorMode, lhsKeys: seq[KeyCombo]): string =
  ## Reject Insert-mode C-a / C-p mappings, handled before `resolveBuiltin`
  ## and so never dispatched. C-@ needs no check (parsed as Ctrl-Space).
  if mode != EditorMode.Insert or lhsKeys.len == 0:
    return ""
  for combo in lhsKeys:
    if combo.isSpecial or kmCtrl notin combo.modifiers:
      continue
    if combo.char.toLowerAscii in ["a", "p"]:
      return "C-a / C-p are built-in in Insert mode and cannot be remapped"
  ""

proc storeMapping(
    registry: KeyBindingRegistry,
    mode: EditorMode,
    view: ModeStateKind,
    mapping: sink RuntimeKeyMapping,
): string =
  ## Record `mapping` in place of one with the same left-hand side. Returns ""
  ## on success.
  if view != mskNone:
    if mode != EditorMode.Normal:
      return "A listing's mappings are for Normal mode only"
    mapping.ofView = true
    registry.viewMappings[view].keepItIf(it.triggerKeys != mapping.triggerKeys)
    registry.viewMappings[view].add mapping
  else:
    registry.runtimeMappings[mode].keepItIf(it.triggerKeys != mapping.triggerKeys)
    registry.runtimeMappings[mode].add mapping
    registry.rebuildEffectiveBindings(mode)
  ""

proc addRuntimeMapping*(
    registry: KeyBindingRegistry,
    mode: EditorMode,
    lhsStr: string,
    rhsStr: string,
    noremap = true,
    asKeys = false,
    view = mskNone,
): string =
  ## Add a runtime key mapping. Returns empty string on success, error message on failure.
  ## If RHS is a known command name, registers as key→command.
  ## Otherwise, parses RHS as key sequence and registers as key→key-sequence.
  ## `asKeys` skips the command lookup and always takes RHS as keys.
  ## `noremap` defaults to true. False, which expands RHS recursively, comes
  ## from the `:map` family or from a config entry with `noremap = false`.
  ## With `view`, the mapping is only for that listing, and `mode` must be Normal.
  let lhsKeys = parseLhs(lhsStr, registry.leader)
  if lhsKeys.len == 0:
    return "Invalid key: " & lhsStr

  # if/else (not early return) so the command branch can never fall through to
  # the key-sequence branch even if a trailing `return ""` is stripped.
  if not asKeys and rhsStr in registry.commandRegistry:
    let builtinErr = insertBuiltinKeyError(mode, lhsKeys)
    if builtinErr.len > 0:
      return builtinErr
    # Key → command mapping. Recorded in runtimeMappings only; the effective
    # bindings/sequences tables are derived by rebuildEffectiveBindings.
    let command = registry.commandRegistry[rhsStr]
    let mapping = RuntimeKeyMapping(
      triggerKeys: lhsKeys,
      targetStr: rhsStr,
      noremap: noremap,
      kind: rmkCommand,
      command: command,
    )
    registry.storeMapping(mode, view, mapping)
  else:
    # Otherwise, parse RHS as a key sequence.
    let (rhsKeys, err) = parseRhsKeys(rhsStr, registry.leader)
    if err.len > 0:
      return err

    let mapping = RuntimeKeyMapping(
      triggerKeys: lhsKeys,
      targetStr: rhsStr,
      noremap: noremap,
      kind: rmkKeySequence,
      targetKeys: rhsKeys,
    )
    registry.storeMapping(mode, view, mapping)

proc setRuntimeCommandMapping*(
    registry: KeyBindingRegistry,
    mode: EditorMode,
    lhsStr: string,
    rhsStr: string,
    command: Command,
    noremap = true,
    view = mskNone,
): string =
  ## Record (or replace) a runtime key→command mapping from a pre-resolved
  ## Command. Used for complex RHS targets (mode_switch / overlay_switch /
  ## command-with-args) that addRuntimeMapping's RHS parser cannot express;
  ## the resolver lives in keybind_config (it needs parseModes/parseOverlay).
  ## `rhsStr` is kept verbatim for listing/display. Returns "" on success.
  ## `view` is as in `addRuntimeMapping`.
  let lhsKeys = parseLhs(lhsStr, registry.leader)
  if lhsKeys.len == 0:
    return "Invalid key: " & lhsStr
  let builtinErr = insertBuiltinKeyError(mode, lhsKeys)
  if builtinErr.len > 0:
    return builtinErr
  let mapping = RuntimeKeyMapping(
    triggerKeys: lhsKeys,
    targetStr: rhsStr,
    noremap: noremap,
    kind: rmkCommand,
    command: command,
  )
  registry.storeMapping(mode, view, mapping)

proc removeRuntimeMapping*(
    registry: KeyBindingRegistry, mode: EditorMode, lhsStr: string
): string =
  ## Remove a runtime key mapping. Returns empty string on success, error message on failure.
  let lhsKeys = parseLhs(lhsStr, registry.leader)
  if lhsKeys.len == 0:
    return "Invalid key: " & lhsStr

  if mode notin registry.runtimeMappings:
    return "No mapping found: " & lhsKeys.keysNotation

  var removedMapping: Option[RuntimeKeyMapping] = none(RuntimeKeyMapping)

  for m in registry.runtimeMappings[mode]:
    if m.triggerKeys == lhsKeys:
      removedMapping = some(m)
      break

  if removedMapping.isNone:
    return "No mapping found: " & lhsKeys.keysNotation

  registry.runtimeMappings[mode].keepItIf(it.triggerKeys != lhsKeys)
  # Rebuild restores the built-in default for this trigger (if any).
  registry.rebuildEffectiveBindings(mode)

proc clearRuntimeMappings*(registry: KeyBindingRegistry, mode: EditorMode) =
  ## Clear all runtime mappings for the given mode, restoring built-in defaults.
  if mode in registry.runtimeMappings:
    registry.runtimeMappings[mode] = @[]
    registry.rebuildEffectiveBindings(mode)

proc clearViewMappings*(registry: KeyBindingRegistry) =
  ## Clear the user's mappings of every listing, leaving the built-in keys.
  for mappings in registry.viewMappings.mitems:
    mappings = @[]

proc startsWith*(keys, prefix: openArray[KeyCombo]): bool =
  ## True when `keys` begin with `prefix`.
  if prefix.len > keys.len:
    return false
  for i in 0 ..< prefix.len:
    if keys[i] != prefix[i]:
      return false
  true

proc rhsKeyNotation(key: KeyCombo): string =
  if not key.isSpecial and key.modifiers != {} and key.char in ["<", ">"]:
    # `<M->>` is read here, unlike on the left.
    key.keyComboToString
  else:
    key.keyNotation

proc rhsKeysNotation*(keys: seq[KeyCombo]): string =
  ## `keys` as a listing shows a right-hand side, in Vim's notation. Where that
  ## would name other keys, a `<` is `<lt>`, or a space separates the keys.
  if keys.len == 0:
    return "<Nop>"
  let names = keys.mapIt(it.rhsKeyNotation)
  result = names.join
  if parseRhsKeys(result, leader = @[]).keys != keys:
    result =
      if "<" in names:
        names.mapIt(if it == "<": "<lt>" else: it).join
      else:
        names.join(" ")
  # A line cannot show a control character.
  for c in {'\0' .. '\x1f', '\x7f'}:
    result = result.replace($c, "^" & chr(c.ord xor 0x40))

proc rhsNotation*(mapping: RuntimeKeyMapping): string =
  ## The right-hand side of `mapping` as a listing shows it.
  case mapping.kind
  of rmkCommand: mapping.targetStr
  of rmkKeySequence: mapping.targetKeys.rhsKeysNotation

proc listRuntimeMappings*(
    registry: KeyBindingRegistry, mode: EditorMode, prefix: string = ""
): seq[string] =
  ## List runtime mappings for the given mode as human-readable strings.
  ## When `prefix` is non-empty, only mappings whose left-hand side starts with
  ## its keys are returned (Vim-compat: `:nmap <prefix>` filters the listing).
  if mode notin registry.runtimeMappings:
    return @[]
  let prefixKeys = parseLhs(prefix, registry.leader)
  for m in registry.runtimeMappings[mode]:
    if prefix.len == 0 or (prefixKeys.len > 0 and m.triggerKeys.startsWith(prefixKeys)):
      result.add(m.triggerKeys.keysNotation & " -> " & m.rhsNotation)

proc getRuntimeKeySeqMappings*(
    registry: KeyBindingRegistry, mode: EditorMode
): seq[RuntimeKeyMapping] =
  ## Get all key-sequence runtime mappings for the given mode
  if mode notin registry.runtimeMappings:
    return @[]
  for m in registry.runtimeMappings[mode]:
    if m.kind == rmkKeySequence:
      result.add(m)

proc getAllRuntimeMappings*(
    registry: KeyBindingRegistry, mode: EditorMode
): seq[RuntimeKeyMapping] =
  ## Get all runtime mappings for the given mode (both rmkCommand and rmkKeySequence)
  if mode notin registry.runtimeMappings:
    return @[]
  return registry.runtimeMappings[mode]

proc combos*(keys: openArray[KeyInput]): seq[KeyCombo] =
  ## The keys alone, without where they came from.
  for k in keys:
    result.add(k.combo)

proc typedKey*(combo: KeyCombo): KeyInput =
  ## A key the user typed, which mappings may take.
  KeyInput(combo: combo, remap: true, typed: true, records: true)

proc recorded*(keys: openArray[KeyInput]): seq[KeyCombo] =
  ## The keys of `keys` a recording takes when they are read.
  for k in keys:
    if k.records:
      result.add(k.combo)

proc isDigitKey*(combo: KeyCombo): bool =
  ## Check if the key combination is a digit (0-9)
  if combo.isSpecial or combo.modifiers != {}:
    return false
  let ch = combo.char.asciiChar
  ch.isSome and ch.get in '0' .. '9'

proc isCtrl*(combo: KeyCombo, letter: char): bool =
  ## Ctrl with `letter`, with Shift or not: Vim takes Ctrl-Shift-C as the same
  ## key as Ctrl-C. Not with Alt.
  not combo.isSpecial and combo.modifiers - {kmShift} == {kmCtrl} and
    combo.char.toLowerAscii == $letter

proc isCtrlO*(combo: KeyCombo): bool =
  ## Ctrl-O, which runs one Normal mode command from Insert mode.
  combo.isCtrl('o')

const CtrlC* = KeyCombo(isSpecial: false, char: "c", modifiers: {kmCtrl})

proc isPlainKey*(combo: KeyCombo): bool =
  ## A character key with no modifier but Shift, which is part of the character.
  not combo.isSpecial and combo.modifiers - {kmShift} == {}

proc isPlainChar*(combo: KeyCombo, ch: string): bool =
  ## The character `ch`, with no modifier but Shift.
  combo.isPlainKey and combo.char == ch

proc withVimCtrlAlias*(combo: KeyCombo): KeyCombo =
  ## Ctrl-J (<NL>) and Ctrl-N as `j`, Ctrl-P as `k` and Ctrl-H as <BS>, as
  ## Vim's Normal mode takes them. Any other key is returned as is.
  if combo.isCtrl('j') or combo.isCtrl('n'):
    KeyCombo(isSpecial: false, char: "j")
  elif combo.isCtrl('p'):
    KeyCombo(isSpecial: false, char: "k")
  elif combo.isCtrl('h'):
    KeyCombo(isSpecial: true, special: skBackspace)
  else:
    combo

proc isCtrlC*(combo: KeyCombo): bool =
  ## Ctrl-C as a key. A typed one is also an interrupt, unless a mapping takes
  ## it (`Editor.dispatchKeyCombo`).
  combo.isCtrl('c')

proc isEscOrCtrlC*(combo: KeyCombo): bool =
  ## Esc or Ctrl-C, which close a prompt or a popup alike.
  (combo.isSpecial and combo.special == skEscape) or combo.isCtrlC

proc isCtrlH*(combo: KeyCombo): bool =
  combo.isCtrl('h')

proc getNumericPrefix*(registry: KeyBindingRegistry): int =
  ## Get the numeric prefix as integer, defaulting to 1
  logDebug(
    "keybind", "getNumericPrefix: prefix='" & registry.sequenceState.numericPrefix & "'"
  )
  if registry.sequenceState.numericPrefix.len > 0:
    try:
      let num = parseInt(registry.sequenceState.numericPrefix)
      let prefixValue =
        if num <= 0:
          1
        elif num > MaxNumericPrefix:
          MaxNumericPrefix
        else:
          num
      logDebug("keybind", "getNumericPrefix returning: " & $prefixValue)
      return prefixValue
    except ValueError:
      logDebug("keybind", "getNumericPrefix returning 1 (parse error)")
      return 1
  else:
    logDebug("keybind", "getNumericPrefix returning 1 (no prefix)")
    return 1

proc applyCountToCommand*(registry: KeyBindingRegistry, cmd: Command): Command =
  ## Give a command the count and the register typed before it, and clear them
  result = cmd
  let countBefore = registry.sequenceState.registerCount
  result.hasCount = registry.sequenceState.numericPrefix.len > 0 or countBefore > 0
  result.count =
    if countBefore > 0:
      countTimes(countBefore, registry.getNumericPrefix())
    else:
      registry.getNumericPrefix()
  result.register = registry.sequenceState.register
  result.typedKeys = registry.typedKeys
  registry.clearNumericPrefix()
  registry.sequenceState.register = none(char)
  registry.sequenceState.registerCount = 0
  registry.sequenceState.registerKeys = ""
  logDebug("keybind", "Applied count=" & $result.count & " to command: " & cmd.name)

proc holdRegister(registry: KeyBindingRegistry, name: char) =
  ## Keep `"x` for the next command, as a count is kept. The count typed
  ## before it carries over, as Vim's nv_regname keeps it in opcount.
  if registry.sequenceState.numericPrefix.len > 0:
    let count = registry.getNumericPrefix()
    let before = registry.sequenceState.registerCount
    registry.sequenceState.registerCount =
      if before > 0:
        countTimes(before, count)
      else:
        count
  registry.sequenceState.registerKeys = registry.typedKeys & name
  registry.sequenceState.register = some(name)
  registry.sequenceState.numericPrefix = ""
  registry.sequenceState.keys = @[]
  registry.sequenceState.possibleSequences = @[]
  registry.sequenceState.pendingCommand = none(Command)
  registry.sequenceState.pendingKeys = ""
  registry.sequenceState.waitingForChar = false

proc activeBindings(
    registry: KeyBindingRegistry
): lent Table[EditorMode, seq[KeyBinding]] =
  ## Lent, as a key looks its table up several times.
  if registry.defaultsOnly:
    return registry.defaultBindings
  return registry.bindings

proc activeSequences(
    registry: KeyBindingRegistry
): lent Table[EditorMode, Table[seq[KeyCombo], Command]] =
  if registry.defaultsOnly:
    return registry.defaultSequences
  return registry.sequences

proc updatePossibleSequences*(registry: KeyBindingRegistry, mode: EditorMode) =
  ## Update the list of possible sequences based on current keys
  registry.sequenceState.possibleSequences = @[]

  if mode in registry.activeSequences:
    for seq, _ in registry.activeSequences[mode]:
      if seq.len >= registry.sequenceState.keys.len:
        # Check if current keys match the beginning of this sequence
        var matches = true
        for i, key in registry.sequenceState.keys:
          if i >= seq.len or seq[i] != key:
            matches = false
            break
        if matches:
          registry.sequenceState.possibleSequences.add(seq)

proc findSingleBinding*(
    registry: KeyBindingRegistry, mode: EditorMode, combo: KeyCombo
): Option[Command] =
  ## Find the command bound to a single key combination
  if mode notin registry.activeBindings:
    return none(Command)

  for binding in registry.activeBindings[mode]:
    if binding.combo == combo:
      return some(binding.command)

  return none(Command)

proc startsSequence*(
    registry: KeyBindingRegistry, mode: EditorMode, combo: KeyCombo
): bool =
  ## True when a multi-key binding of `mode` starts with `combo`.
  if mode in registry.activeSequences:
    for keys in registry.activeSequences[mode].keys:
      if keys[0] == combo:
        return true

proc takeCommand(registry: KeyBindingRegistry, command: Command): Option[Command] =
  ## `command`, which the keys of the sequence gave, with the count and the
  ## register typed before it. `none` when it waits for its operand key.
  if command.kind == ctOperatorPending:
    registry.sequenceState.pendingCommand = some(command)
    registry.sequenceState.pendingKeys = registry.typedSequence
    registry.sequenceState.waitingForChar = true
    registry.sequenceState.keys = @[] # Clear keys but keep pending state
    return none(Command)
  result = some(registry.applyCountToCommand(command))
  registry.sequenceState.keys = @[]
  registry.sequenceState.possibleSequences = @[]

proc processMapped*(
    registry: KeyBindingRegistry, command: Command, keys: seq[KeyCombo]
): Option[Command] =
  ## As `processKey` for `keys` bound to `command`, for a mapping kept out of
  ## the binding tables.
  registry.sequenceState.unbound = false
  registry.sequenceState.keys = keys
  registry.takeCommand(command)

proc processKey*(
    registry: KeyBindingRegistry, mode: EditorMode, combo: KeyCombo
): Option[Command] =
  ## Process a key press, handling both single keys and sequences

  logDebug(
    "keybind",
    "processKey: mode=" & $mode & " combo.isSpecial=" & $combo.isSpecial & " combo.char=" &
      (if not combo.isSpecial: combo.char else: "<special>") & " combo.modifiers=" &
      $combo.modifiers & " seqKeys.len=" & $registry.sequenceState.keys.len,
  )

  registry.sequenceState.unbound = false

  # Check if we're waiting for an arbitrary character (f, t, r commands)
  if registry.sequenceState.waitingForChar and
      registry.sequenceState.pendingCommand.isSome:
    let pendingCmd = registry.sequenceState.pendingCommand.get

    # Create the final command with the character
    if not combo.isSpecial and combo.modifiers == {}:
      # A valid register name is a prefix of the next command. An invalid one
      # comes out as `register-select`, which reports it and runs nothing.
      if pendingCmd.kind == ctOperatorPending and
          pendingCmd.operatorType == RegisterSelect:
        let name = combo.char.asciiChar
        if name.isSome and name.get.isValidRegisterName:
          registry.holdRegister(name.get)
          return none(Command)
      # Set the target character
      var finalCommand = pendingCmd
      finalCommand.targetChar = combo.char
      # Apply numeric prefix count before clearing
      let cmdWithCount = registry.applyCountToCommand(finalCommand)
      registry.clearSequence()
      return some(cmdWithCount)
    else:
      # Invalid input for character-waiting commands
      registry.clearSequence()
      return none(Command)

  # Handle numeric prefix input (only when no keys are in sequence and not waiting for char)
  # Skip numeric prefix accumulation in Insert/Replace modes where digits are text input
  if mode notin {EditorMode.Insert, EditorMode.Replace} and
      registry.sequenceState.keys.len == 0 and not registry.sequenceState.waitingForChar and
      isDigitKey(combo):
    # Special case: ignore leading zero unless it's standalone
    if combo.char == "0" and registry.sequenceState.numericPrefix.len == 0:
      # Standalone 0 is not allowed as count prefix in vim, treat as regular key
      discard
    else:
      # Add digit to numeric prefix
      registry.sequenceState.numericPrefix.add(combo.char)
      return none(Command) # Wait for command key

  # Escape is used up by the sequence it cancels. After only a count or a
  # register it is a command of its own (Vim's nv_esc ends Visual), so it goes
  # on as a normal key.
  if combo.isSpecial and combo.special == skEscape and registry.hasPendingKeys():
    registry.clearSequence()
    return none(Command)

  # Add current key to sequence
  registry.sequenceState.keys.add(combo)

  # Update possible sequences based on current keys
  registry.updatePossibleSequences(mode)

  logDebug(
    "keybind",
    "processKey: after update, seqKeys.len=" & $registry.sequenceState.keys.len &
      " possibleSequences.len=" & $registry.sequenceState.possibleSequences.len,
  )

  # Log current keys in sequence for debugging
  var keysStr = ""
  for i, k in registry.sequenceState.keys:
    if i > 0:
      keysStr.add(", ")
    keysStr.add(
      if k.isSpecial:
        "<special>"
      else:
        "'" & k.char & "'" & " mods=" & $k.modifiers
    )
  logDebug("keybind", "processKey: current keys=[" & keysStr & "]")

  # Check if this completes a sequence
  if mode in registry.activeSequences:
    logDebug(
      "keybind",
      "processKey: checking sequences for mode, numSequences=" &
        $registry.activeSequences[mode].len,
    )
    if registry.sequenceState.keys in registry.activeSequences[mode]:
      return registry.takeCommand(
        registry.activeSequences[mode][registry.sequenceState.keys]
      )

  # Check if we have any possible sequences that could continue
  if registry.sequenceState.possibleSequences.len > 0:
    # Check if any sequence exactly matches current length + still continuing
    var hasLongerSequence = false
    for seq in registry.sequenceState.possibleSequences:
      if seq.len > registry.sequenceState.keys.len:
        hasLongerSequence = true
        break

    if hasLongerSequence:
      logDebug("keybind", "processKey: waiting for more keys (hasLongerSequence)")
      # Wait for more keys
      return none(Command)

  logDebug(
    "keybind",
    "processKey: no sequence match, possibleSequences=" &
      $registry.sequenceState.possibleSequences.len,
  )

  # No valid sequence continuation, try single key binding
  if registry.sequenceState.keys.len == 1:
    let singleKeyResult = registry.findSingleBinding(mode, combo)
    logDebug(
      "keybind", "processKey: single key lookup, found=" & $singleKeyResult.isSome
    )

    if singleKeyResult.isSome:
      return registry.takeCommand(singleKeyResult.get)
    else:
      # No binding found. A count or register typed before the key stays for
      # the caller, which may look the key up in another mode first.
      logDebug("keybind", "processKey: no single binding found for key")
      registry.sequenceState.keys = @[]
      registry.sequenceState.possibleSequences = @[]
      registry.sequenceState.unbound = true
      return none(Command)

  # Invalid sequence
  logDebug(
    "keybind",
    "processKey: invalid sequence, clearing. seqKeys.len=" &
      $registry.sequenceState.keys.len,
  )
  registry.clearSequence()
  return none(Command)

proc findBinding*(
    registry: KeyBindingRegistry, mode: EditorMode, combo: KeyCombo
): Option[Command] =
  ## Find the command bound to a key combination (delegates to processKey)
  return registry.processKey(mode, combo)

proc setupDefaultBindings*(registry: KeyBindingRegistry) =
  ## Set up default key bindings (can be overridden by config)

  registry.registerAllCommands()

  registry.bindNormalMode()

  registry.bindVisualModes()

  registry.bindInsertAndReplaceModes()

  registry.bindViews()

  # Snapshot the pristine default tables before any TOML/runtime mapping is
  # applied. `rebuildEffectiveBindings` restores from these so `:unmap`/
  # `:mapclear` fall back to built-in defaults. Value-type assignment deep-copies.
  registry.defaultBindings = registry.bindings
  registry.defaultSequences = registry.sequences

func ctrlCharOf(ch: string): string =
  ## celina names the bytes 0x1c-0x1f Ctrl-4 to Ctrl-7, but a terminal sends
  ## the same bytes for Ctrl-\, Ctrl-], Ctrl-^ and Ctrl-_, after ESC with Alt too.
  case ch
  of "4": "\\"
  of "5": "]"
  of "6": "^"
  of "7": "_"
  else: ch

proc eventToKeyCombo*(event: celina.Event): Option[KeyCombo] =
  ## Convert a Celina event to a key combination
  if event.kind != celina.EventKind.Key:
    return none(KeyCombo)

  var combo: KeyCombo

  # Check if it's a character key
  if event.key.code == celina.KeyCode.Char:
    let ch = $event.key.char
    let ctrl = celina.KeyModifier.Ctrl in event.key.modifiers
    combo = KeyCombo(isSpecial: false, char: if ctrl: ch.ctrlCharOf else: ch)
  else:
    # Map special keys
    case event.key.code
    of celina.KeyCode.Enter:
      combo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0)
    of celina.KeyCode.Tab:
      combo = KeyCombo(isSpecial: true, special: skTab, fnNum: 0)
    of celina.KeyCode.BackTab:
      combo = KeyCombo(isSpecial: true, special: skBackTab, fnNum: 0)
    of celina.KeyCode.Backspace:
      combo = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0)
    of celina.KeyCode.Delete:
      combo = KeyCombo(isSpecial: true, special: skDelete, fnNum: 0)
    of celina.KeyCode.Escape:
      combo = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0)
    of celina.KeyCode.ArrowUp:
      combo = KeyCombo(isSpecial: true, special: skUp, fnNum: 0)
    of celina.KeyCode.ArrowDown:
      combo = KeyCombo(isSpecial: true, special: skDown, fnNum: 0)
    of celina.KeyCode.ArrowLeft:
      combo = KeyCombo(isSpecial: true, special: skLeft, fnNum: 0)
    of celina.KeyCode.ArrowRight:
      combo = KeyCombo(isSpecial: true, special: skRight, fnNum: 0)
    of celina.KeyCode.PageUp:
      combo = KeyCombo(isSpecial: true, special: skPageUp, fnNum: 0)
    of celina.KeyCode.PageDown:
      combo = KeyCombo(isSpecial: true, special: skPageDown, fnNum: 0)
    of celina.KeyCode.Home:
      combo = KeyCombo(isSpecial: true, special: skHome, fnNum: 0)
    of celina.KeyCode.End:
      combo = KeyCombo(isSpecial: true, special: skEnd, fnNum: 0)
    of celina.KeyCode.Space:
      combo = KeyCombo(isSpecial: false, char: " ")
    of celina.KeyCode.F1 .. celina.KeyCode.F12:
      combo = KeyCombo(
        isSpecial: true,
        special: skFunction,
        fnNum: ord(event.key.code) - ord(celina.KeyCode.F1) + 1,
      )
    else:
      return none(KeyCombo)

  # Extract modifiers from event
  combo.modifiers = {}
  if celina.KeyModifier.Ctrl in event.key.modifiers:
    combo.modifiers.incl(kmCtrl)
  if celina.KeyModifier.Alt in event.key.modifiers:
    combo.modifiers.incl(kmAlt)
  if celina.KeyModifier.Shift in event.key.modifiers:
    # For character keys, the shift state is already reflected in the character
    # itself (e.g., 'T' vs 't', '!' vs '1'). Only include Shift modifier for
    # special keys (arrows, function keys, etc.) where shift changes behavior.
    if combo.isSpecial:
      combo.modifiers.incl(kmShift)

  combo = combo.canonicalKey

  logDebug(
    "keybind",
    "eventToKeyCombo: isSpecial=" & $combo.isSpecial & " char=" &
      (if not combo.isSpecial: combo.char else: "<special>") & " modifiers=" &
      $combo.modifiers & " event.key.modifiers=" & $event.key.modifiers,
  )

  return some(combo)
