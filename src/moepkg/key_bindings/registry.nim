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

## Keybinding type definitions and registry primitives.
##
## Holds the bare minimum that the default-binding tables in this directory
## (`commands.nim`, `normal_bindings.nim`, ...) need so they don't have to
## import the full `key_bindings.nim` and create a cycle. Higher-level dispatch
## logic (`processKey`, runtime mappings, `setupDefaultBindings`, ...) lives
## in the parent module.

import std/[tables, strutils, options, sequtils, hashes]

import ../[types, modes, logger, unicode_utils]
import ../types/key_combo_types
from ../command_line/types import ExecLine

export key_combo_types, ExecLine

const ExecCmdlinePrefix* = "exec.cmdline."
  ## commandId prefix for Command mode command alias bridge entries (see
  ## `keyMappableCommandModeAliases`). At dispatch time, a Command with
  ## `commandId = ExecCmdlinePrefix & <alias>` is rewritten into an
  ## `hrExecCommand` / `nmrExecCommand` carrying `<alias>` as the command-line
  ## text and the mapping's arguments whole, so the full `:`-parser (and its
  ## safety checks) runs.

type
  ## Types of commands that can be bound
  CommandType* = enum
    ctMotion ## Basic cursor movement
    ctAction ## Editor actions (save, quit, etc)
    ctModeSwitch ## Switch editor modes
    ctOverlaySwitch ## Switch to overlay modes (command, search, rename)
    ctTextObject ## Text object operations
    ctOperator ## Vim-style operators (delete, yank, etc)
    ctOperatorPending ## Operators that require additional input (f, t, r, etc)
    ctCustom ## User-defined commands

  ## A command that can be executed
  Command* = object
    name*: string
    description*: string
    count*: int ## Numeric prefix (e.g., 2 in "2w"), defaults to 1
    hasCount*: bool ## True iff the user typed a numeric prefix; lets `1G` mean line 1.
    register*: Option[char] ## Register named by a `"x` prefix
    typedKeys*: string
      ## The keys that gave the command, its count and register included, as
      ## Vim's showcmd shows them. Empty when no key did.
    case kind*: CommandType
    of ctMotion:
      motion*: Motion
    of ctModeSwitch:
      targetMode*: EditorMode
    of ctOverlaySwitch:
      targetOverlay*: OverlayKind
    of ctOperatorPending:
      operatorType*: string ## "find", "till", "replace", etc
      reverse*: bool ## For F, T (backwards versions)
      targetChar*: string ## The character to find/till/replace
    of ctAction, ctTextObject, ctOperator, ctCustom:
      commandId*: string # Will be converted to CommandId in command_registry
      args*: seq[string]

  ## Keybinding maps keys to commands
  KeyBinding* = object
    combo*: KeyCombo
    command*: Command
    context*: EditorMode ## Which mode this binding is active in

  ## Key sequence state for tracking multi-key combinations
  KeySequenceState* = object
    keys*: seq[KeyCombo] ## Keys pressed so far
    possibleSequences*: seq[seq[KeyCombo]] ## Sequences that match current prefix
    pendingCommand*: Option[Command] ## Command waiting for additional input
    pendingKeys*: string
      ## The keys that gave `pendingCommand`, as shown. The count and register
      ## the next command takes are not in it.
    waitingForChar*: bool ## Whether we're waiting for an arbitrary character
    numericPrefix*: string
      ## For building numeric prefixes like "2", "23", etc.
      ## Non-empty iff a count prefix is active — there is deliberately no
      ## separate bool; "0" alone is never accumulated (vim treats it as a
      ## command), so `len > 0` is the single source of truth.
    register*: Option[char] ## Register named by `"x` for the next command
    registerKeys*: string ## The keys typed up to the last `"x`, as shown (`2"a3"b`)
    registerCount*: int
      ## Count typed before `"x`, 0 when none. Multiplies the count typed
      ## after it, as Vim's opcount does (`3"a2x` deletes 6).
    unbound*: bool ## The last key had no binding and ran nothing

  ## Kind of runtime key mapping
  RuntimeMappingKind* = enum
    rmkCommand ## Maps to a command name (handled via existing bindings)
    rmkKeySequence ## Maps to a key sequence (replayed via playbackMacro)

  ## A runtime key mapping entry
  RuntimeKeyMapping* = object
    triggerKeys*: seq[KeyCombo] ## LHS (trigger key sequence)
    targetStr*: string ## RHS as written
    noremap*: bool
      ## When true, the RHS keys are replayed non-recursively (`:noremap`); when
      ## false the RHS is re-expanded through the mapping table (`:map`). Only
      ## meaningful for rmkKeySequence; rmkCommand is terminal.
    ofView*: bool
      ## Made for one listing: its right-hand side reaches the listing's built-in
      ## keys even with `noremap`, as it reaches the built-in keys of a mode.
    case kind*: RuntimeMappingKind
    of rmkCommand:
      command*: Command
        ## Resolved command, run and re-bound verbatim: its name cannot
        ## round-trip synthetic commands (mode_switch / overlay_switch are
        ## absent from commandRegistry) or the arguments the mapping gives.
    of rmkKeySequence:
      targetKeys*: seq[KeyCombo] ## Parsed RHS keys, ready for replay

  ## A key on its way to the mappings, with where it came from.
  KeyInput* = object
    combo*: KeyCombo
    remap*: bool
      ## Mappings may take it: false for a key a `:noremap` produced or one let
      ## go unmapped. Such a key ends the keys held before it, as in Vim.
    meetsViewKeys*: bool
      ## A listing's built-in keys may take it though `remap` is false.
    typed*: bool
      ## Typed by the user, not produced by a mapping or a register. An error
      ## drops the keys mappings produced but keeps these, as in Vim.
    records*: bool
      ## A recording takes it when it is read, as Vim's gotchars. Not `typed`:
      ## an interrupting Ctrl-C and the typed key a prompt's Ctrl-V stuffs back
      ## are recorded already. Keys taken back with `unfetchTypedKeys` keep it,
      ## to be recorded again.
    interrupts*: bool
      ## A typed Ctrl-C no mapping takes, as Vim's got_int: the command it
      ## ends stops short of repeating what was typed.

  ## Registry for all key_bindings
  KeyBindingRegistry* = ref object
    bindings*: Table[EditorMode, seq[KeyBinding]]
    sequences*: Table[EditorMode, Table[seq[KeyCombo], Command]] ## Multi-key sequences
    defaultBindings*: Table[EditorMode, seq[KeyBinding]]
      ## Pristine snapshot of `bindings`/`sequences` taken at the end of
      ## `setupDefaultBindings`, before any TOML or runtime mapping is applied.
      ## `rebuildEffectiveBindings` restores the effective tables from these so
      ## `:unmap`/`:mapclear` fall back to built-in defaults. Snapshotting relies
      ## on `KeyBinding`/`Command`/`KeyCombo` being value types (table assignment
      ## deep-copies); adding a ref field to any of them would break it.
    defaultSequences*: Table[EditorMode, Table[seq[KeyCombo], Command]]
    defaultsOnly*: bool
      ## Keys are looked up in the default tables, as with no mapping to a command.
    commandRegistry*: Table[string, Command]
    sequenceState*: KeySequenceState ## Current built-in sequence being built
    runtimeMappings*: Table[EditorMode, seq[RuntimeKeyMapping]]
    viewDefaults*: array[ModeStateKind, seq[RuntimeKeyMapping]]
      ## The built-in keys of each listing shown in Normal mode, which hide the
      ## Normal mode ones, as Vim's `<buffer>` mappings of its help and netrw.
    viewMappings*: array[ModeStateKind, seq[RuntimeKeyMapping]]
      ## The user's mappings for one listing, ahead of `viewDefaults`.
    leader*: seq[KeyCombo]
      ## What `<leader>` stands for in a mapping defined from now on, as Vim's mapleader.

const DefaultLeader* = "\\"

proc isExecCmdline*(command: Command): bool =
  ## Runs a `:` command through the command line (`ExecCmdlinePrefix`).
  command.kind == ctAction and command.commandId.startsWith(ExecCmdlinePrefix)

proc execLine*(command: Command): ExecLine =
  ## The line an `isExecCmdline` command runs: its alias and then the arguments
  ## the mapping gives it, so `"Space w" = "w out.txt"` runs `:w out.txt`.
  ExecLine(text: command.commandId[ExecCmdlinePrefix.len ..^ 1], args: command.args)

proc `==`*(a, b: KeyCombo): bool =
  if a.isSpecial != b.isSpecial:
    return false
  if a.isSpecial:
    result = a.special == b.special and a.fnNum == b.fnNum
  else:
    result = a.char == b.char
  result = result and a.modifiers == b.modifiers

proc hash*(k: KeyCombo): Hash =
  var h: Hash = 0
  if k.isSpecial:
    h = h !& hash(k.special)
    h = h !& hash(k.fnNum)
  else:
    h = h !& hash(k.char)
  h = h !& hash(k.modifiers)
  result = !$h

proc toKeyCombo*(
    ch: char, ctrl = false, alt = false, shift = false, meta = false
): KeyCombo =
  ## Create a key combination from a character and modifiers
  result = KeyCombo(isSpecial: false, char: $ch)
  if ctrl:
    result.modifiers.incl(kmCtrl)
  if alt:
    result.modifiers.incl(kmAlt)
  if shift:
    result.modifiers.incl(kmShift)
  if meta:
    result.modifiers.incl(kmMeta)

proc toSpecialKeyCombo*(
    special: SpecialKey,
    fnNum = 0,
    ctrl = false,
    alt = false,
    shift = false,
    meta = false,
): KeyCombo =
  ## Create a key combination from a special key and modifiers
  result = KeyCombo(isSpecial: true, special: special, fnNum: fnNum)
  if ctrl:
    result.modifiers.incl(kmCtrl)
  if alt:
    result.modifiers.incl(kmAlt)
  if shift:
    result.modifiers.incl(kmShift)
  if meta:
    result.modifiers.incl(kmMeta)

func canonicalKey*(key: KeyCombo): KeyCombo =
  ## The one form of the keys a terminal sends as the same bytes: Ctrl-I is Tab,
  ## Ctrl-M is Enter, Ctrl-/ is Ctrl-_, Shift-Tab is BackTab, and Ctrl with a
  ## character has neither case nor Shift. A key typed and a key named in a
  ## mapping both go through it, so that they match. Ctrl-H and Ctrl-J stay apart
  ## from Backspace and Enter, as in Vim.
  result = key
  if key.isSpecial:
    if key.special in {skTab, skBackTab} and kmShift in key.modifiers:
      result.special = skBackTab
      result.modifiers.excl(kmShift)
    return
  if kmCtrl notin key.modifiers:
    return
  result.modifiers.excl(kmShift)
  result.char = key.char.toLowerAscii
  let others = result.modifiers - {kmCtrl}
  case result.char
  of "i":
    result = KeyCombo(isSpecial: true, special: skTab, modifiers: others)
  of "m":
    result = KeyCombo(isSpecial: true, special: skEnter, modifiers: others)
  of "/":
    result.char = "_"
  else:
    discard

const CtrlChars* = {'a' .. 'z', '\\', ']', '^', '_'}
  ## The characters Ctrl takes. Ctrl + non-letter is undetectable, except for
  ## Ctrl-\ (0x1C), Ctrl-] (0x1D), Ctrl-^ (0x1E) and Ctrl-_ (0x1F), which have
  ## their own control characters.

proc parseKeyCombo*(s: string): Option[KeyCombo] =
  ## Parse a string like "C-x" or "M-w" into a KeyCombo
  ## C = Ctrl, M or A = Meta/Alt, S = Shift

  # Single character (incl. "-" and multi-byte) stays as one combo.
  if s.charLen == 1:
    return some(KeyCombo(isSpecial: false, char: s, modifiers: {}))

  var parts = s.split('-')
  if parts.len == 0:
    return none(KeyCombo)

  var modifiers: set[KeyModifier] = {}

  # Process modifiers (all parts except the last one)
  for i in 0 ..< parts.len - 1:
    case parts[i].toUpperAscii
    of "C", "CTRL":
      modifiers.incl(kmCtrl)
    of "M", "META", "ALT", "A":
      modifiers.incl(kmAlt)
    of "S", "SHIFT":
      modifiers.incl(kmShift)
    else:
      return none(KeyCombo)

  # Process the key (last part)
  let keyStr = parts[^1]
  var combo: KeyCombo

  if keyStr.charLen == 1:
    combo = KeyCombo(isSpecial: false, char: keyStr)
  else:
    # Handle special keys
    case keyStr.toUpperAscii
    of "SPACE":
      combo = KeyCombo(isSpecial: false, char: " ")
    of "ENTER", "RETURN":
      combo = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0)
    of "TAB":
      combo = KeyCombo(isSpecial: true, special: skTab, fnNum: 0)
    of "BACKSPACE":
      combo = KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0)
    of "DELETE":
      combo = KeyCombo(isSpecial: true, special: skDelete, fnNum: 0)
    of "ESC", "ESCAPE":
      combo = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0)
    of "UP":
      combo = KeyCombo(isSpecial: true, special: skUp, fnNum: 0)
    of "DOWN":
      combo = KeyCombo(isSpecial: true, special: skDown, fnNum: 0)
    of "LEFT":
      combo = KeyCombo(isSpecial: true, special: skLeft, fnNum: 0)
    of "RIGHT":
      combo = KeyCombo(isSpecial: true, special: skRight, fnNum: 0)
    of "PAGEUP":
      combo = KeyCombo(isSpecial: true, special: skPageUp, fnNum: 0)
    of "PAGEDOWN":
      combo = KeyCombo(isSpecial: true, special: skPageDown, fnNum: 0)
    of "HOME":
      combo = KeyCombo(isSpecial: true, special: skHome, fnNum: 0)
    of "END":
      combo = KeyCombo(isSpecial: true, special: skEnd, fnNum: 0)
    else:
      # Try function keys
      if keyStr.startsWith("F") and keyStr.len > 1:
        try:
          let num = parseInt(keyStr[1 ..^ 1])
          if num >= 1 and num <= 12:
            combo = KeyCombo(isSpecial: true, special: skFunction, fnNum: num)
          else:
            return none(KeyCombo)
        except ValueError:
          return none(KeyCombo)
      else:
        return none(KeyCombo)

  # The checks below are of the key itself, not of how it was written.
  combo.modifiers = modifiers
  combo = combo.canonicalKey

  # Multi-byte counts as non-letter.
  if kmCtrl in combo.modifiers and not combo.isSpecial:
    let ch = combo.char.asciiChar
    if ch.isNone or ch.get notin CtrlChars:
      return none(KeyCombo)

  # Shift+letter: terminals send uppercase without Shift (see eventToKeyCombo).
  if kmShift in combo.modifiers and not combo.isSpecial:
    let ch = combo.char.asciiChar
    if ch.isSome and ch.get in {'a' .. 'z', 'A' .. 'Z'}:
      combo.char = combo.char.toUpperAscii
      combo.modifiers.excl(kmShift)
    else:
      # Shift+non-letter (incl. multi-byte) has no shifted form; reject so
      # caller uses the literal char (e.g. "!" not "S-1").
      return none(KeyCombo)

  # Note: `S-<other special>` (e.g. `S-Enter`, `S-Backspace`, `S-Up`) is
  # accepted here, but most terminals do *not* distinguish the shifted form
  # from the unshifted one (only Shift+Arrow and Shift+Function keys are
  # widely reported with the Shift modifier). Such bindings may silently never
  # fire depending on the terminal. We accept them rather than rejecting like
  # `S-<digit/symbol>` because for arrows/function keys the Shift modifier
  # *is* genuinely available via `eventToKeyCombo`.

  return some(combo)

proc specialKeyBodyString(keyCombo: KeyCombo): string =
  ## Body portion of `keyComboToString` for special keys (without modifier
  ## prefix or angle brackets). `skNone` returns the empty string.
  ## Note: skBackTab returns "Tab" here; the caller (`keyComboToString`) adds
  ## the `S-` prefix to distinguish it from skTab.
  case keyCombo.special
  of skEnter:
    "Enter"
  of skTab:
    "Tab"
  of skBackTab:
    "Tab"
  of skBackspace:
    "Backspace"
  of skDelete:
    "Delete"
  of skEscape:
    "Escape"
  of skUp:
    "Up"
  of skDown:
    "Down"
  of skLeft:
    "Left"
  of skRight:
    "Right"
  of skPageUp:
    "PageUp"
  of skPageDown:
    "PageDown"
  of skHome:
    "Home"
  of skEnd:
    "End"
  of skFunction:
    "F" & $keyCombo.fnNum
  of skNone:
    ""

proc keyComboToString*(keyCombo: KeyCombo): string =
  ## Convert a KeyCombo to a string representation for macro recording
  ## This is the inverse of stringToKeyCombo
  if keyCombo.isSpecial:
    if keyCombo.special == skNone:
      return ""
    var prefix = ""
    if kmCtrl in keyCombo.modifiers:
      prefix.add("C-")
    if kmAlt in keyCombo.modifiers:
      prefix.add("M-")
    # skBackTab serializes as `<S-Tab>` regardless of explicit kmShift; for the
    # other specials kmShift is preserved (e.g. shift+arrow).
    if keyCombo.special == skBackTab:
      prefix.add("S-")
    elif kmShift in keyCombo.modifiers:
      prefix.add("S-")
    return "<" & prefix & specialKeyBodyString(keyCombo) & ">"
  else:
    # Handle modifiers
    var prefix = ""
    if kmCtrl in keyCombo.modifiers:
      prefix.add("C-")
    if kmAlt in keyCombo.modifiers:
      prefix.add("M-")
    if kmShift in keyCombo.modifiers:
      prefix.add("S-")
    if prefix.len > 0:
      return "<" & prefix & keyCombo.char & ">"
    else:
      return keyCombo.char

const ShortKeyNames = {"Backspace": "BS", "Delete": "Del", "Escape": "Esc"}
  ## Vim's names of the keys `keyComboToString` writes out.

proc keyNotation*(keyCombo: KeyCombo): string =
  ## A key as Vim's `:map` lists it: `<C-W>`, `<Space>`, `<CR>`.
  if keyCombo.isSpecial:
    return keyComboToString(keyCombo).multiReplace(ShortKeyNames).multiReplace(
        ("Enter", "CR")
      )
  var named = keyCombo
  if named.char == " ":
    if named.modifiers == {}:
      return "<Space>"
    named.char = "Space"
  elif kmCtrl in named.modifiers:
    named.char = named.char.toUpperAscii
  result = keyComboToString(named)
  if named.modifiers != {} and named.char in ["<", ">"]:
    # `<M->>` is not read.
    result = result[1 ..^ 2]

proc keyComboLabel*(keyCombo: KeyCombo): string =
  ## A key as Vim's showcmd shows it: `^W` for Ctrl-w, `<20>` for a space. Keys
  ## Vim has no readable form for take a short name.
  if keyCombo.isSpecial:
    if keyCombo.modifiers == {}:
      case keyCombo.special
      of skEnter:
        return "^M"
      of skTab:
        return "^I"
      of skEscape:
        return "^["
      else:
        discard
    keyComboToString(keyCombo).multiReplace(ShortKeyNames).multiReplace(
      ("PageUp", "PgUp"), ("PageDown", "PgDn")
    )
  elif keyCombo.modifiers == {kmCtrl} and keyCombo.char == " ":
    "^@"
  elif keyCombo.modifiers == {kmCtrl} and keyCombo.char.len == 1:
    "^" & keyCombo.char.toUpperAscii
  elif keyCombo.modifiers != {}:
    var named = keyCombo
    if named.char == " ":
      named.char = "Space"
    keyComboToString(named)
  elif keyCombo.char == " ":
    "<20>"
  else:
    keyCombo.char

proc parseAngleBracketBody(key: string): Option[KeyCombo] =
  ## Parse the body inside `<...>` (modifier prefix already stripped) into a
  ## KeyCombo. Most names map to special keys (`Enter`, `Tab`, `F3`...), but
  ## `Space` is intentionally returned as a non-special char-combo so the
  ## resulting KeyCombo equals a literal space keypress. Returns `none` for
  ## unknown names.
  ##
  ## Kept in sync with the special-key table in `parseKeyCombo`: function key
  ## range is `F1..F12`, and `Space` round-trips with `keyComboToString`/event
  ## paths that emit the same form. Note: BackTab is intentionally NOT accepted
  ## here — write `<S-Tab>` instead, which `parseKeyCombo` also handles and
  ## which is what `keyComboToString(skBackTab)` emits.
  case key
  of "Space":
    some(KeyCombo(isSpecial: false, char: " ", modifiers: {}))
  of "Enter":
    some(KeyCombo(isSpecial: true, special: skEnter, fnNum: 0))
  of "Tab":
    some(KeyCombo(isSpecial: true, special: skTab, fnNum: 0))
  of "Backspace":
    some(KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0))
  of "Delete":
    some(KeyCombo(isSpecial: true, special: skDelete, fnNum: 0))
  of "Escape":
    some(KeyCombo(isSpecial: true, special: skEscape, fnNum: 0))
  of "Up":
    some(KeyCombo(isSpecial: true, special: skUp, fnNum: 0))
  of "Down":
    some(KeyCombo(isSpecial: true, special: skDown, fnNum: 0))
  of "Left":
    some(KeyCombo(isSpecial: true, special: skLeft, fnNum: 0))
  of "Right":
    some(KeyCombo(isSpecial: true, special: skRight, fnNum: 0))
  of "PageUp":
    some(KeyCombo(isSpecial: true, special: skPageUp, fnNum: 0))
  of "PageDown":
    some(KeyCombo(isSpecial: true, special: skPageDown, fnNum: 0))
  of "Home":
    some(KeyCombo(isSpecial: true, special: skHome, fnNum: 0))
  of "End":
    some(KeyCombo(isSpecial: true, special: skEnd, fnNum: 0))
  else:
    if key.len >= 2 and key.startsWith("F"):
      try:
        let num = parseInt(key[1 ..^ 1])
        if num >= 1 and num <= 12:
          some(KeyCombo(isSpecial: true, special: skFunction, fnNum: num))
        else:
          none(KeyCombo)
      except ValueError:
        none(KeyCombo)
    else:
      none(KeyCombo)

proc stringToKeyCombo*(s: string): Option[KeyCombo] =
  ## Convert a string back to a KeyCombo for macro playback
  ## This is the inverse of keyComboToString
  if s.len == 0:
    return none(KeyCombo)

  if s.startsWith("<") and s.endsWith(">"):
    # Special key or modifier key combination
    var key = s[1 ..< s.len - 1]

    # Parse modifiers (C-, M-, S-)
    var modifiers: set[KeyModifier] = {}
    while true:
      if key.startsWith("C-"):
        modifiers.incl(kmCtrl)
        key = key[2 ..^ 1]
      elif key.startsWith("M-"):
        modifiers.incl(kmAlt)
        key = key[2 ..^ 1]
      elif key.startsWith("S-"):
        modifiers.incl(kmShift)
        key = key[2 ..^ 1]
      else:
        break

    # Try special key names first so `<C-Up>` / `<S-Tab>` round-trip with the
    # right keycode rather than collapsing to a `char: "Up"` text combo.
    # Note: `parseAngleBracketBody("Space")` returns a non-special combo
    # (`char: " "`), so guard `.special` access with `isSpecial`.
    let specialOpt = parseAngleBracketBody(key)
    if specialOpt.isSome:
      var combo = specialOpt.get
      combo.modifiers = modifiers
      # Reject unreliable Space combinations to stay aligned with
      # `parseKeyCombo`:
      # - `<S-Space>` is layout-dependent — terminals deliver shifted space
      #   as plain space without a Shift modifier.
      # - `<C-Space>` is not detectable in terminals at all (Ctrl + non-letter
      #   collapses to NUL or similar).
      # `<M-Space>` is fine because Alt+Space is reliably reported.
      if not combo.isSpecial and combo.char == " " and
          (kmShift in combo.modifiers or kmCtrl in combo.modifiers):
        return none(KeyCombo)
      return some(combo.canonicalKey)

    # Fall back to modifier + character key (e.g. `<C-a>`, `<M-w>`).
    if modifiers != {}:
      return
        some(canonicalKey(KeyCombo(isSpecial: false, char: key, modifiers: modifiers)))
    return none(KeyCombo)
  else:
    # Regular character
    return some(KeyCombo(isSpecial: false, char: s, modifiers: {}))

proc newKeyBindingRegistry*(): KeyBindingRegistry =
  ## Create a new keybinding registry with default bindings
  result = KeyBindingRegistry(
    bindings: initTable[EditorMode, seq[KeyBinding]](),
    sequences: initTable[EditorMode, Table[seq[KeyCombo], Command]](),
    defaultBindings: initTable[EditorMode, seq[KeyBinding]](),
    defaultSequences: initTable[EditorMode, Table[seq[KeyCombo], Command]](),
    commandRegistry: initTable[string, Command](),
    sequenceState: KeySequenceState(
      keys: @[],
      possibleSequences: @[],
      pendingCommand: none(Command),
      waitingForChar: false,
      numericPrefix: "",
    ),
    runtimeMappings: initTable[EditorMode, seq[RuntimeKeyMapping]](),
    leader: @[KeyCombo(isSpecial: false, char: DefaultLeader)],
  )

  # Initialize empty binding lists for each mode
  for mode in EditorMode:
    result.bindings[mode] = @[]
    result.sequences[mode] = initTable[seq[KeyCombo], Command]()
    result.defaultBindings[mode] = @[]
    result.defaultSequences[mode] = initTable[seq[KeyCombo], Command]()
    result.runtimeMappings[mode] = @[]

proc registerCommand*(registry: KeyBindingRegistry, command: Command) =
  ## Register a command that can be bound to keys
  registry.commandRegistry[command.name] = command

proc bindKey*(
    registry: KeyBindingRegistry, mode: EditorMode, combo: KeyCombo, command: Command
) =
  ## Bind a key combination to a command in a specific mode
  let binding = KeyBinding(combo: combo, command: command, context: mode)

  if mode notin registry.bindings:
    registry.bindings[mode] = @[]

  # Remove any existing binding for this key combo
  registry.bindings[mode].keepItIf(it.combo != combo)

  # Add new binding
  registry.bindings[mode].add(binding)

proc bindSequence*(
    registry: KeyBindingRegistry,
    mode: EditorMode,
    sequence: seq[KeyCombo],
    command: Command,
) =
  ## Bind a key sequence to a command in a specific mode
  if mode notin registry.sequences:
    registry.sequences[mode] = initTable[seq[KeyCombo], Command]()

  var seqStr = ""
  for i, k in sequence:
    if i > 0:
      seqStr.add(", ")
    seqStr.add(
      if k.isSpecial:
        "<special>"
      else:
        "'" & k.char & "'" & " mods=" & $k.modifiers
    )
  logDebug(
    "keybind",
    "bindSequence: mode=" & $mode & " seq=[" & seqStr & "] cmd=" & command.name,
  )

  registry.sequences[mode][sequence] = command

proc bindKey*(
    registry: KeyBindingRegistry, mode: EditorMode, keyStr: string, commandName: string
) =
  ## Convenience method to bind using string representations
  ## Supports both single keys and sequences (e.g., "g g" for goto first line)

  # Check if this is a key sequence (contains spaces)
  if ' ' in keyStr:
    # Parse as sequence
    let parts = keyStr.split(' ')
    var sequence: seq[KeyCombo] = @[]

    for part in parts:
      let combo = parseKeyCombo(part)
      if combo.isNone:
        return # Invalid key in sequence
      sequence.add(combo.get)

    if commandName in registry.commandRegistry:
      let command = registry.commandRegistry[commandName]
      registry.bindSequence(mode, sequence, command)
  else:
    # Parse as single key
    let combo = parseKeyCombo(keyStr)
    if combo.isNone:
      return

    if commandName in registry.commandRegistry:
      let command = registry.commandRegistry[commandName]
      registry.bindKey(mode, combo.get, command)

proc bindViewKey*(
    registry: KeyBindingRegistry, view: ModeStateKind, keyStr, commandName: string
) =
  ## Make `keyStr` a built-in key of the listing `view`.
  registry.viewDefaults[view].add RuntimeKeyMapping(
    triggerKeys: @[parseKeyCombo(keyStr).get],
    targetStr: commandName,
    noremap: true,
    kind: rmkCommand,
    command: registry.commandRegistry[commandName],
  )
