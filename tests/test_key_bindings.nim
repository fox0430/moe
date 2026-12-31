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

## Tests for key_bindings.nim

import std/[unittest, options, tables, strutils]

import ../src/moepkg/[modes, types]
import ../src/moepkg/key_bindings {.all.}

# Note: eventToKeyCombo is not tested here due to celina.KeyModifier
# namespace conflicts. The function is tested indirectly through integration
# tests when the editor processes actual keyboard events.

suite "KeyCombo - toKeyCombo":
  test "Create simple character KeyCombo":
    let combo = toKeyCombo('a')
    check combo.isSpecial == false
    check combo.char == "a"
    check combo.modifiers == {}

  test "Create KeyCombo with Ctrl modifier":
    let combo = toKeyCombo('x', ctrl = true)
    check combo.isSpecial == false
    check combo.char == "x"
    check kmCtrl in combo.modifiers

  test "Create KeyCombo with Alt modifier":
    let combo = toKeyCombo('m', alt = true)
    check combo.isSpecial == false
    check combo.char == "m"
    check kmAlt in combo.modifiers

  test "Create KeyCombo with Shift modifier":
    let combo = toKeyCombo('s', shift = true)
    check combo.isSpecial == false
    check combo.char == "s"
    check kmShift in combo.modifiers

  test "Create KeyCombo with multiple modifiers":
    let combo = toKeyCombo('c', ctrl = true, shift = true)
    check combo.isSpecial == false
    check combo.char == "c"
    check kmCtrl in combo.modifiers
    check kmShift in combo.modifiers

suite "KeyCombo - toSpecialKeyCombo":
  test "Create Enter key combo":
    let combo = toSpecialKeyCombo(skEnter)
    check combo.isSpecial == true
    check combo.special == skEnter
    check combo.modifiers == {}

  test "Create Escape key combo":
    let combo = toSpecialKeyCombo(skEscape)
    check combo.isSpecial == true
    check combo.special == skEscape

  test "Create arrow key combo with Ctrl":
    let combo = toSpecialKeyCombo(skUp, ctrl = true)
    check combo.isSpecial == true
    check combo.special == skUp
    check kmCtrl in combo.modifiers

  test "Create function key combo":
    let combo = toSpecialKeyCombo(skFunction, fnNum = 5)
    check combo.isSpecial == true
    check combo.special == skFunction
    check combo.fnNum == 5

suite "KeyCombo - equality and hash":
  test "Equal character combos":
    let a = toKeyCombo('a')
    let b = toKeyCombo('a')
    check a == b

  test "Different character combos":
    let a = toKeyCombo('a')
    let b = toKeyCombo('b')
    check a != b

  test "Same char different modifiers":
    let a = toKeyCombo('a')
    let b = toKeyCombo('a', ctrl = true)
    check a != b

  test "Equal special key combos":
    let a = toSpecialKeyCombo(skEnter)
    let b = toSpecialKeyCombo(skEnter)
    check a == b

  test "Different special key combos":
    let a = toSpecialKeyCombo(skEnter)
    let b = toSpecialKeyCombo(skEscape)
    check a != b

  test "Hash consistency for equal combos":
    let a = toKeyCombo('x', ctrl = true)
    let b = toKeyCombo('x', ctrl = true)
    check hash(a) == hash(b)

  test "Character vs special key":
    let a = toKeyCombo('a')
    let b = toSpecialKeyCombo(skEnter)
    check a != b

suite "KeyCombo - parseKeyCombo":
  test "Parse single character":
    let result = parseKeyCombo("a")
    check result.isSome
    let combo = result.get
    check combo.isSpecial == false
    check combo.char == "a"
    check combo.modifiers == {}

  test "Parse Ctrl modifier":
    let result = parseKeyCombo("C-x")
    check result.isSome
    let combo = result.get
    check combo.char == "x"
    check kmCtrl in combo.modifiers

  test "Parse CTRL long form":
    let result = parseKeyCombo("CTRL-a")
    check result.isSome
    let combo = result.get
    check kmCtrl in combo.modifiers

  test "Parse Meta/Alt modifier":
    let result = parseKeyCombo("M-w")
    check result.isSome
    let combo = result.get
    check kmAlt in combo.modifiers

  test "Parse multiple modifiers":
    let result = parseKeyCombo("C-M-x")
    check result.isSome
    let combo = result.get
    check kmCtrl in combo.modifiers
    check kmAlt in combo.modifiers

  test "Parse special key Enter":
    let result = parseKeyCombo("Enter")
    check result.isSome
    let combo = result.get
    check combo.isSpecial == true
    check combo.special == skEnter

  test "Parse special key Escape":
    let result = parseKeyCombo("Escape")
    check result.isSome
    let combo = result.get
    check combo.special == skEscape

  test "Parse special key Tab":
    let result = parseKeyCombo("Tab")
    check result.isSome
    let combo = result.get
    check combo.special == skTab

  test "Parse arrow keys":
    check parseKeyCombo("Up").get.special == skUp
    check parseKeyCombo("Down").get.special == skDown
    check parseKeyCombo("Left").get.special == skLeft
    check parseKeyCombo("Right").get.special == skRight

  test "Parse PageUp/PageDown":
    check parseKeyCombo("PageUp").get.special == skPageUp
    check parseKeyCombo("PageDown").get.special == skPageDown

  test "Parse Home/End":
    check parseKeyCombo("Home").get.special == skHome
    check parseKeyCombo("End").get.special == skEnd

  test "Parse function keys":
    let f1 = parseKeyCombo("F1")
    check f1.isSome
    check f1.get.special == skFunction
    check f1.get.fnNum == 1

    let f12 = parseKeyCombo("F12")
    check f12.isSome
    check f12.get.fnNum == 12

  test "Parse Space":
    let result = parseKeyCombo("Space")
    check result.isSome
    let combo = result.get
    check combo.isSpecial == false
    check combo.char == " "

  test "Invalid function key number":
    check parseKeyCombo("F0").isNone
    check parseKeyCombo("F13").isNone

  test "Invalid modifier":
    check parseKeyCombo("X-a").isNone

  test "Ctrl + digit is invalid":
    check parseKeyCombo("C-0").isNone
    check parseKeyCombo("C-1").isNone
    check parseKeyCombo("C-9").isNone

  test "Ctrl + symbol is invalid":
    check parseKeyCombo("C-!").isNone
    check parseKeyCombo("C-@").isNone

  test "C-/ is the same key as C-_":
    let slash = parseKeyCombo("C-/")
    check slash.isSome
    check slash.get.char == "_"
    check slash == parseKeyCombo("C-_")
    check parseKeyCombo("C-M-/").isSome
    check parseKeyCombo("C-M-/") == parseKeyCombo("C-M-_")

  test "Parse multibyte character as one combo":
    let result = parseKeyCombo("\u3042")
    check result.isSome
    let combo = result.get
    check combo.isSpecial == false
    check combo.char == "\u3042"
    check combo.modifiers == {}

  test "Ctrl + multibyte character is invalid":
    check parseKeyCombo("C-\u3042").isNone

  test "Shift + multibyte character is invalid":
    check parseKeyCombo("S-\u3042").isNone

  test "Parse modifier with multibyte character":
    let result = parseKeyCombo("M-\u3042")
    check result.isSome
    let combo = result.get
    check combo.isSpecial == false
    check combo.char == "\u3042"
    check combo.modifiers == {kmAlt}

  test "Ctrl + multi-character input is invalid":
    # "ab" is len 2, so asciiChar is none -> must be rejected
    check parseKeyCombo("C-ab").isNone

  test "Shift + multi-character input is invalid":
    check parseKeyCombo("S-ab").isNone

  test "Ctrl + empty key is invalid":
    check parseKeyCombo("C-").isNone

  test "Ctrl + é (2-byte) is invalid":
    check parseKeyCombo("C-\u00e9").isNone

  test "Shift + é is invalid":
    check parseKeyCombo("S-\u00e9").isNone

suite "KeyCombo - keyComboToString":
  test "Simple character":
    let combo = toKeyCombo('a')
    check keyComboToString(combo) == "a"

  test "Character with Ctrl modifier":
    let combo = toKeyCombo('x', ctrl = true)
    check keyComboToString(combo) == "<C-x>"

  test "Character with multiple modifiers":
    let combo = toKeyCombo('s', ctrl = true, alt = true)
    let result = keyComboToString(combo)
    check "<C-" in result
    check "<M-" in result or "M-" in result

  test "Special key Enter":
    let combo = toSpecialKeyCombo(skEnter)
    check keyComboToString(combo) == "<Enter>"

  test "Special key Escape":
    let combo = toSpecialKeyCombo(skEscape)
    check keyComboToString(combo) == "<Escape>"

  test "Function key":
    let combo = toSpecialKeyCombo(skFunction, fnNum = 5)
    check keyComboToString(combo) == "<F5>"

  test "Arrow keys":
    check keyComboToString(toSpecialKeyCombo(skUp)) == "<Up>"
    check keyComboToString(toSpecialKeyCombo(skDown)) == "<Down>"
    check keyComboToString(toSpecialKeyCombo(skLeft)) == "<Left>"
    check keyComboToString(toSpecialKeyCombo(skRight)) == "<Right>"

suite "KeyCombo - stringToKeyCombo":
  test "Simple character":
    let result = stringToKeyCombo("a")
    check result.isSome
    check result.get.char == "a"

  test "Special key with angle brackets":
    let result = stringToKeyCombo("<Enter>")
    check result.isSome
    check result.get.isSpecial == true
    check result.get.special == skEnter

  test "Ctrl modifier in angle brackets":
    let result = stringToKeyCombo("<C-x>")
    check result.isSome
    check result.get.char == "x"
    check kmCtrl in result.get.modifiers

  test "Function key":
    let result = stringToKeyCombo("<F3>")
    check result.isSome
    check result.get.special == skFunction
    check result.get.fnNum == 3

  test "Empty string returns none":
    check stringToKeyCombo("").isNone

  test "Roundtrip conversion":
    let original = toKeyCombo('z', ctrl = true)
    let str = keyComboToString(original)
    let parsed = stringToKeyCombo(str)
    check parsed.isSome
    check parsed.get == original

  test "stringToKeyCombo <S-Tab> resolves to BackTab (#2597)":
    let result = stringToKeyCombo("<S-Tab>")
    check result.isSome
    check result.get.isSpecial
    check result.get.special == skBackTab
    check kmShift notin result.get.modifiers

  test "stringToKeyCombo <C-Up> resolves to skUp + Ctrl (#2597)":
    let result = stringToKeyCombo("<C-Up>")
    check result.isSome
    check result.get.isSpecial
    check result.get.special == skUp
    check kmCtrl in result.get.modifiers

  test "stringToKeyCombo <M-F3> resolves to F3 + Alt (#2597)":
    let result = stringToKeyCombo("<M-F3>")
    check result.isSome
    check result.get.isSpecial
    check result.get.special == skFunction
    check result.get.fnNum == 3
    check kmAlt in result.get.modifiers

  test "keyComboToString emits modifiers on special keys (#2597)":
    let ctrlUp = KeyCombo(isSpecial: true, special: skUp, fnNum: 0, modifiers: {kmCtrl})
    check keyComboToString(ctrlUp) == "<C-Up>"
    let altF3 =
      KeyCombo(isSpecial: true, special: skFunction, fnNum: 3, modifiers: {kmAlt})
    check keyComboToString(altF3) == "<M-F3>"

  test "keyComboToString skBackTab serializes as <S-Tab> (#2597)":
    let bt = KeyCombo(isSpecial: true, special: skBackTab, fnNum: 0, modifiers: {})
    check keyComboToString(bt) == "<S-Tab>"

  test "stringToKeyCombo round-trip preserves modifier+special (#2597)":
    let cases =
      @["<S-Tab>", "<C-Up>", "<M-F3>", "<C-M-Right>", "<S-PageDown>", "<C-Enter>"]
    for s in cases:
      let parsed = stringToKeyCombo(s)
      check parsed.isSome
      check keyComboToString(parsed.get) == s

  test "stringToKeyCombo <Space> resolves to literal space (#2597)":
    # parseKeyCombo accepts SPACE; parseAngleBracketBody must as well so
    # `<Space>` parses to the same combo as a bare " ".
    let result = stringToKeyCombo("<Space>")
    check result.isSome
    check not result.get.isSpecial
    check result.get.char == " "

  test "stringToKeyCombo rejects out-of-range function keys (#2597)":
    # parseKeyCombo limits to F1..F12. parseAngleBracketBody must follow suit
    # so both parsers agree on what counts as a valid function key.
    check stringToKeyCombo("<F0>").isNone
    check stringToKeyCombo("<F13>").isNone
    check stringToKeyCombo("<F99>").isNone
    check stringToKeyCombo("<F1>").isSome
    check stringToKeyCombo("<F12>").isSome

  test "stringToKeyCombo rejects <S-Space>/<C-Space> like parseKeyCombo":
    # Symmetry: terminals deliver shifted space without a Shift modifier, and
    # Ctrl+non-letter is not detectable at all. `parseKeyCombo` rejects both
    # — `stringToKeyCombo` must too, otherwise these silently never match.
    check stringToKeyCombo("<S-Space>").isNone
    check parseKeyCombo("S-Space").isNone
    check stringToKeyCombo("<C-Space>").isNone
    check parseKeyCombo("C-Space").isNone
    # `<Space>` (no modifier) and `<M-Space>` are reliably reported and stay
    # accepted by both parsers.
    check stringToKeyCombo("<Space>").isSome
    check stringToKeyCombo("<M-Space>").isSome
    check parseKeyCombo("M-Space").isSome

suite "KeyBindingRegistry - basic operations":
  test "Create new registry":
    let registry = newKeyBindingRegistry()
    check registry != nil
    check registry.bindings.len > 0

  test "Register command":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "test-cmd", description: "Test command", kind: ctMotion, motion: Motion.Left
    )
    registry.registerCommand(cmd)
    check "test-cmd" in registry.commandRegistry
    check registry.commandRegistry["test-cmd"].name == "test-cmd"

  test "Bind key to command":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "my-cmd", description: "My command", kind: ctMotion, motion: Motion.Right
    )
    let combo = toKeyCombo('z')
    registry.bindKey(EditorMode.Normal, combo, cmd)

    let found = registry.findSingleBinding(EditorMode.Normal, combo)
    check found.isSome
    check found.get.name == "my-cmd"

  test "Unbind key":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "temp-cmd", description: "Temporary", kind: ctMotion, motion: Motion.Up
    )
    let combo = toKeyCombo('q')
    registry.bindKey(EditorMode.Normal, combo, cmd)

    # Verify it's bound
    check registry.findSingleBinding(EditorMode.Normal, combo).isSome

    # Unbind
    registry.unbindKey(EditorMode.Normal, combo)
    check registry.findSingleBinding(EditorMode.Normal, combo).isNone

  test "Bind key overwrites existing binding":
    let registry = newKeyBindingRegistry()
    let cmd1 =
      Command(name: "cmd1", description: "First", kind: ctMotion, motion: Motion.Left)
    let cmd2 =
      Command(name: "cmd2", description: "Second", kind: ctMotion, motion: Motion.Right)
    let combo = toKeyCombo('x')

    registry.bindKey(EditorMode.Normal, combo, cmd1)
    registry.bindKey(EditorMode.Normal, combo, cmd2)

    let found = registry.findSingleBinding(EditorMode.Normal, combo)
    check found.isSome
    check found.get.name == "cmd2"

suite "KeyBindingRegistry - key sequences":
  test "Bind key sequence":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "seq-cmd",
      description: "Sequence command",
      kind: ctMotion,
      motion: Motion.FirstLine,
    )
    let seq = @[toKeyCombo('g'), toKeyCombo('g')]
    registry.bindSequence(EditorMode.Normal, seq, cmd)

    check EditorMode.Normal in registry.sequences
    check seq in registry.sequences[EditorMode.Normal]

  test "Process key sequence":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "goto-start",
      description: "Go to start",
      kind: ctMotion,
      motion: Motion.FirstLine,
    )
    registry.registerCommand(cmd)
    let seq = @[toKeyCombo('g'), toKeyCombo('g')]
    registry.bindSequence(EditorMode.Normal, seq, cmd)

    # First key should return none (waiting for more)
    let result1 = registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    check result1.isNone

    # Second key should complete the sequence
    let result2 = registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    check result2.isSome
    check result2.get.name == "goto-start"

  test "Clear sequence on Escape":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "seq-cmd", description: "Test", kind: ctMotion, motion: Motion.FirstLine
    )
    let seq = @[toKeyCombo('g'), toKeyCombo('g')]
    registry.bindSequence(EditorMode.Normal, seq, cmd)

    # Start sequence
    discard registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    check registry.sequenceState.keys.len > 0

    # Cancel with Escape
    discard registry.processKey(EditorMode.Normal, toSpecialKeyCombo(skEscape))
    check registry.sequenceState.keys.len == 0

suite "KeyBindingRegistry - numeric prefix":
  test "isDigitKey for digits":
    check isDigitKey(toKeyCombo('0')) == true
    check isDigitKey(toKeyCombo('5')) == true
    check isDigitKey(toKeyCombo('9')) == true

  test "isDigitKey for non-digits":
    check isDigitKey(toKeyCombo('a')) == false
    check isDigitKey(toKeyCombo('x')) == false
    check isDigitKey(toSpecialKeyCombo(skEnter)) == false

  test "isDigitKey with modifiers":
    check isDigitKey(toKeyCombo('5', ctrl = true)) == false

  test "isDigitKey rejects multi-character and multibyte input":
    check isDigitKey(KeyCombo(isSpecial: false, char: "1b", modifiers: {})) == false
    check isDigitKey(KeyCombo(isSpecial: false, char: "あ", modifiers: {})) == false

  test "Build numeric prefix":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "move-down", description: "Move down", kind: ctMotion, motion: Motion.Down
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, toKeyCombo('j'), cmd)

    # Enter numeric prefix
    discard registry.processKey(EditorMode.Normal, toKeyCombo('5'))
    check registry.sequenceState.numericPrefix == "5"

    # Execute command with prefix
    let result = registry.processKey(EditorMode.Normal, toKeyCombo('j'))
    check result.isSome
    check result.get.count == 5

  test "Multi-digit numeric prefix":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "move-down", description: "Move down", kind: ctMotion, motion: Motion.Down
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, toKeyCombo('j'), cmd)

    discard registry.processKey(EditorMode.Normal, toKeyCombo('2'))
    discard registry.processKey(EditorMode.Normal, toKeyCombo('3'))
    check registry.sequenceState.numericPrefix == "23"

    let result = registry.processKey(EditorMode.Normal, toKeyCombo('j'))
    check result.isSome
    check result.get.count == 23

  test "Leading zero is not a prefix":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "line-home",
      description: "Go to beginning of line",
      kind: ctMotion,
      motion: Motion.Home,
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, toKeyCombo('0'), cmd)

    # Standalone 0 should execute command, not be a prefix
    let result = registry.processKey(EditorMode.Normal, toKeyCombo('0'))
    check result.isSome
    check result.get.name == "line-home"

  test "getNumericPrefix default is 1":
    let registry = newKeyBindingRegistry()
    check registry.getNumericPrefix() == 1

  test "getNumericPrefix clamps counts above MaxNumericPrefix":
    let registry = newKeyBindingRegistry()
    registry.sequenceState.numericPrefix = "99999999"
    check registry.getNumericPrefix() == MaxNumericPrefix

  test "countTimes caps the product without overflowing":
    check countTimes(2, 3) == 6
    check countTimes(0, MaxNumericPrefix) == 0
    check countTimes(999, 1001) == 999_999
    check countTimes(1000, 1000) == MaxNumericPrefix
    check countTimes(1001, 1000) == MaxNumericPrefix
    check countTimes(high(int), 2) == MaxNumericPrefix

  test "getNumericPrefix returns 1 on parseInt overflow":
    let registry = newKeyBindingRegistry()
    registry.sequenceState.numericPrefix = "9".repeat(30)
    check registry.getNumericPrefix() == 1

  test "hasCount distinguishes bare command from explicit 1 prefix":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "last-line",
      description: "Go to last line",
      kind: ctMotion,
      motion: Motion.LastLine,
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, toKeyCombo('G'), cmd)

    let bare = registry.processKey(EditorMode.Normal, toKeyCombo('G'))
    check bare.isSome
    check bare.get.count == 1
    check bare.get.hasCount == false

    discard registry.processKey(EditorMode.Normal, toKeyCombo('1'))
    let withOne = registry.processKey(EditorMode.Normal, toKeyCombo('G'))
    check withOne.isSome
    check withOne.get.count == 1
    check withOne.get.hasCount == true

suite "KeyBindingRegistry - operator pending":
  test "Find char command waits for character":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "find-char",
      description: "Find character",
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "",
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, toKeyCombo('f'), cmd)

    # Press 'f' - should wait for next char
    let result1 = registry.processKey(EditorMode.Normal, toKeyCombo('f'))
    check result1.isNone
    check registry.sequenceState.waitingForChar == true

    # Press target character
    let result2 = registry.processKey(EditorMode.Normal, toKeyCombo('x'))
    check result2.isSome
    check result2.get.targetChar == "x"
    check registry.sequenceState.waitingForChar == false

  test "Operator pending cancelled by special key":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "find-char",
      description: "Find character",
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "",
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, toKeyCombo('f'), cmd)

    discard registry.processKey(EditorMode.Normal, toKeyCombo('f'))
    check registry.sequenceState.waitingForChar == true

    # Press Escape - should cancel
    let result = registry.processKey(EditorMode.Normal, toSpecialKeyCombo(skEscape))
    check result.isNone
    check registry.sequenceState.waitingForChar == false

suite "KeyBindingRegistry - clearSequence":
  test "clearSequence resets all state":
    let registry = newKeyBindingRegistry()

    # Set up some state
    registry.sequenceState.keys = @[toKeyCombo('g')]
    registry.sequenceState.numericPrefix = "42"
    registry.sequenceState.waitingForChar = true

    registry.clearSequence()

    check registry.sequenceState.keys.len == 0
    check registry.sequenceState.numericPrefix == ""
    check registry.sequenceState.waitingForChar == false
    check registry.sequenceState.pendingCommand.isNone

suite "KeyBindingRegistry - clearNumericPrefix / isWaitingForChar":
  test "clearNumericPrefix clears only the count prefix":
    let registry = newKeyBindingRegistry()

    registry.sequenceState.keys = @[toKeyCombo('g')]
    registry.sequenceState.numericPrefix = "42"
    registry.sequenceState.waitingForChar = true

    registry.clearNumericPrefix()

    check registry.sequenceState.numericPrefix == ""
    # Other sequence state must be untouched
    check registry.sequenceState.keys.len == 1
    check registry.sequenceState.waitingForChar == true

  test "isWaitingForChar reflects sequenceState.waitingForChar":
    let registry = newKeyBindingRegistry()

    check registry.isWaitingForChar == false

    registry.sequenceState.waitingForChar = true
    check registry.isWaitingForChar == true

    registry.clearSequence()
    check registry.isWaitingForChar == false

suite "KeyBindingRegistry - bindKey string overload":
  test "Bind single key with string":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "test-cmd", description: "Test", kind: ctMotion, motion: Motion.Left
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, "h", "test-cmd")

    let combo = toKeyCombo('h')
    let found = registry.findSingleBinding(EditorMode.Normal, combo)
    check found.isSome
    check found.get.name == "test-cmd"

  test "Bind key sequence with string":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "goto-first",
      description: "Go to first line",
      kind: ctMotion,
      motion: Motion.FirstLine,
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, "g g", "goto-first")

    let seq = @[toKeyCombo('g'), toKeyCombo('g')]
    check seq in registry.sequences[EditorMode.Normal]

  test "Bind with Ctrl modifier string":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "page-up",
      description: "Page up",
      kind: ctAction,
      commandId: "scroll.page.up",
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, "C-b", "page-up")

    let combo = toKeyCombo('b', ctrl = true)
    let found = registry.findSingleBinding(EditorMode.Normal, combo)
    check found.isSome
    check found.get.name == "page-up"

suite "KeyBindingRegistry - setupDefaultBindings":
  test "Default bindings are set up":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    # Check some basic motion bindings
    let h = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('h'))
    check h.isSome
    check h.get.name == "move-left"

    let j = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('j'))
    check j.isSome
    check j.get.name == "move-down"

    let k = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('k'))
    check k.isSome
    check k.get.name == "move-up"

    let l = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('l'))
    check l.isSome
    check l.get.name == "move-right"

  test "Mode switch bindings are set up":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let v = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('v'))
    check v.isSome
    check v.get.name == "switch-to-visual"

  test "Sequence bindings are set up":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    # Test gg sequence
    registry.clearSequence()
    discard registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    let result = registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    check result.isSome
    check result.get.name == "goto-first-line"

  test "gp/gP sequence bindings are set up":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    registry.clearSequence()
    discard registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    let gpAfter = registry.processKey(EditorMode.Normal, toKeyCombo('p'))
    check gpAfter.isSome
    check gpAfter.get.name == "paste-after-end"

    registry.clearSequence()
    discard registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    let gpBefore = registry.processKey(EditorMode.Normal, toKeyCombo('P'))
    check gpBefore.isSome
    check gpBefore.get.name == "paste-before-end"

    for mode in [EditorMode.Visual, EditorMode.VisualLine, EditorMode.VisualBlock]:
      registry.clearSequence()
      discard registry.processKey(mode, toKeyCombo('g'))
      let visPasteAfter = registry.processKey(mode, toKeyCombo('p'))
      check visPasteAfter.isSome
      check visPasteAfter.get.name == "visual-paste-end"

      registry.clearSequence()
      discard registry.processKey(mode, toKeyCombo('g'))
      let visPasteBefore = registry.processKey(mode, toKeyCombo('P'))
      check visPasteBefore.isSome
      check visPasteBefore.get.name == "visual-paste-before-end"

  test "Visual mode bindings exist":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let d = registry.findSingleBinding(EditorMode.Visual, toKeyCombo('d'))
    check d.isSome
    check d.get.name == "visual-delete"

    let y = registry.findSingleBinding(EditorMode.Visual, toKeyCombo('y'))
    check y.isSome
    check y.get.name == "visual-yank"

  test "Find/Till commands are registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let f = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('f'))
    check f.isSome
    check f.get.kind == ctOperatorPending
    check f.get.operatorType == "find"

    let t = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('t'))
    check t.isSome
    check t.get.kind == ctOperatorPending
    check t.get.operatorType == "till"

  test "Command mode command aliases are registered as Commands (#2597)":
    # Each alias from keyMappableCommandModeAliases must be a registered
    # Command so keymap RHS like `K = "bdelete"` resolves correctly. Aliases
    # whose names collide with a pre-existing registered Command (e.g. "save")
    # are intentionally left untouched so they keep their original commandId.
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let aliases = @[
      "bn", "bnext", "bp", "bprev", "bprevious", "bf", "bfirst", "bl", "blast", "bd",
      "bdelete", "q", "qa", "quit", "quitall", "w", "wa", "save", "saveall", "wq", "wqa",
    ]
    for alias in aliases:
      check registry.commandRegistry.hasKey(alias)
      check registry.commandRegistry[alias].kind == ctAction

    # Fresh registrations (no pre-existing collision) route through the
    # exec.cmdline.* bridge.
    let freshAliases = @[
      "bn", "bnext", "bp", "bprev", "bprevious", "bf", "bfirst", "bl", "blast", "bd",
      "bdelete", "q", "qa", "quit", "quitall", "w", "wa", "wq", "wqa",
    ]
    for alias in freshAliases:
      check registry.commandRegistry[alias].commandId == "exec.cmdline." & alias

    # TOML-only long forms have no runnable `:<name>`, so they dispatch the
    # short form of the same action.
    check registry.commandRegistry["saveall"].commandId == "exec.cmdline.wa"

    # "save" predates the alias loop and keeps its original commandId.
    check registry.commandRegistry["save"].commandId == "file.save"

suite "Command types":
  test "Motion command":
    let cmd = Command(
      name: "test-motion",
      description: "Test motion",
      kind: ctMotion,
      motion: Motion.Left,
    )
    check cmd.kind == ctMotion
    check cmd.motion == Motion.Left

  test "Action command":
    let cmd = Command(
      name: "test-action",
      description: "Test action",
      kind: ctAction,
      commandId: "test.action",
      args: @["arg1", "arg2"],
    )
    check cmd.kind == ctAction
    check cmd.commandId == "test.action"
    check cmd.args.len == 2

  test "ModeSwitch command":
    let cmd = Command(
      name: "to-insert",
      description: "Switch to insert",
      kind: ctModeSwitch,
      targetMode: EditorMode.Insert,
    )
    check cmd.kind == ctModeSwitch
    check cmd.targetMode == EditorMode.Insert

  test "OverlaySwitch command":
    let cmd = Command(
      name: "to-command",
      description: "Switch to command",
      kind: ctOverlaySwitch,
      targetOverlay: okCommand,
    )
    check cmd.kind == ctOverlaySwitch
    check cmd.targetOverlay == okCommand

  test "OperatorPending command":
    let cmd = Command(
      name: "find-char",
      description: "Find char",
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "",
    )
    check cmd.kind == ctOperatorPending
    check cmd.operatorType == "find"
    check cmd.reverse == false

suite "KeyCombo - edge cases":
  test "Parse case insensitive modifiers":
    let upper = parseKeyCombo("C-A")
    let lower = parseKeyCombo("c-A")
    check upper.isSome
    check lower.isSome
    check kmCtrl in upper.get.modifiers
    check kmCtrl in lower.get.modifiers

  test "Ctrl+letter has neither case nor Shift":
    for (other, key) in {
      "C-S": "C-s", "C-M-S": "C-M-s", "C-S-s": "C-s", "C-M-S-s": "C-M-s"
    }:
      check parseKeyCombo(other) == parseKeyCombo(key)
    check parseKeyCombo("M-S").get.char == "S"

  test "A is Alt, as in Vim's notation":
    check parseKeyCombo("A-j") == parseKeyCombo("M-j")

  test "Parse Backspace":
    let result = parseKeyCombo("Backspace")
    check result.isSome
    check result.get.special == skBackspace

  test "Parse Delete":
    let result = parseKeyCombo("Delete")
    check result.isSome
    check result.get.special == skDelete

  test "stringToKeyCombo handles all special keys":
    check stringToKeyCombo("<Tab>").get.special == skTab
    check stringToKeyCombo("<Backspace>").get.special == skBackspace
    check stringToKeyCombo("<Delete>").get.special == skDelete
    check stringToKeyCombo("<PageUp>").get.special == skPageUp
    check stringToKeyCombo("<PageDown>").get.special == skPageDown
    check stringToKeyCombo("<Home>").get.special == skHome
    check stringToKeyCombo("<End>").get.special == skEnd

suite "KeyBindingRegistry - findBinding":
  test "findBinding delegates to processKey":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "test-cmd", description: "Test", kind: ctMotion, motion: Motion.Left
    )
    registry.bindKey(EditorMode.Normal, toKeyCombo('z'), cmd)

    let result = registry.findBinding(EditorMode.Normal, toKeyCombo('z'))
    check result.isSome
    check result.get.name == "test-cmd"

suite "KeyBindingRegistry - mode isolation":
  test "Bindings are mode-specific":
    let registry = newKeyBindingRegistry()
    let normalCmd = Command(
      name: "normal-cmd",
      description: "Normal mode command",
      kind: ctMotion,
      motion: Motion.Left,
    )
    let insertCmd = Command(
      name: "insert-cmd",
      description: "Insert mode command",
      kind: ctAction,
      commandId: "insert.action",
      args: @[],
    )

    let combo = toKeyCombo('x')
    registry.bindKey(EditorMode.Normal, combo, normalCmd)
    registry.bindKey(EditorMode.Insert, combo, insertCmd)

    let normalResult = registry.findSingleBinding(EditorMode.Normal, combo)
    let insertResult = registry.findSingleBinding(EditorMode.Insert, combo)

    check normalResult.isSome
    check normalResult.get.name == "normal-cmd"
    check insertResult.isSome
    check insertResult.get.name == "insert-cmd"

  test "Binding in one mode does not affect another":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "my-cmd", description: "Command", kind: ctMotion, motion: Motion.Right
    )

    registry.bindKey(EditorMode.Normal, toKeyCombo('q'), cmd)

    let normalResult = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('q'))
    let visualResult = registry.findSingleBinding(EditorMode.Visual, toKeyCombo('q'))

    check normalResult.isSome
    check visualResult.isNone

suite "KeyBindingRegistry - count with sequences":
  test "Numeric prefix applies to sequence commands":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "goto-first",
      description: "Go to first line",
      kind: ctMotion,
      motion: Motion.FirstLine,
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, "g g", "goto-first")

    # Enter count
    discard registry.processKey(EditorMode.Normal, toKeyCombo('5'))

    # Execute sequence
    discard registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    let result = registry.processKey(EditorMode.Normal, toKeyCombo('g'))

    check result.isSome
    check result.get.count == 5

  test "Numeric prefix applies to operator pending":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "find-char",
      description: "Find char",
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "",
    )
    registry.registerCommand(cmd)
    registry.bindKey(EditorMode.Normal, toKeyCombo('f'), cmd)

    # Enter count
    discard registry.processKey(EditorMode.Normal, toKeyCombo('3'))

    # Execute f command
    discard registry.processKey(EditorMode.Normal, toKeyCombo('f'))
    let result = registry.processKey(EditorMode.Normal, toKeyCombo('x'))

    check result.isSome
    check result.get.count == 3
    check result.get.targetChar == "x"

suite "KeyCombo - parseKeyCombo additional cases":
  test "Parse RETURN as Enter":
    let result = parseKeyCombo("RETURN")
    check result.isSome
    check result.get.special == skEnter

  test "Parse ESC as Escape":
    let result = parseKeyCombo("ESC")
    check result.isSome
    check result.get.special == skEscape

  test "Parse Shift modifier normalizes to uppercase (#2597)":
    # Terminals deliver Shift+a as bare 'A' without a Shift modifier, so the
    # parsed form is normalized to match.
    let result = parseKeyCombo("S-a")
    check result.isSome
    check result.get.char == "A"
    check kmShift notin result.get.modifiers

  test "Parse SHIFT long form normalizes to uppercase (#2597)":
    let result = parseKeyCombo("SHIFT-x")
    check result.isSome
    check result.get.char == "X"
    check kmShift notin result.get.modifiers

  test "Parse all three modifiers normalizes Shift (#2597)":
    let result = parseKeyCombo("C-M-S-x")
    check result.isSome
    check kmCtrl in result.get.modifiers
    check kmAlt in result.get.modifiers
    check kmShift notin result.get.modifiers
    check result.get.char == "x"

  test "Parse Shift+Tab collapses to BackTab (#2597)":
    # Terminals report Shift+Tab as the dedicated BackTab keycode, so
    # `parseKeyCombo("S-Tab")` must produce skBackTab without a Shift modifier.
    let result = parseKeyCombo("S-Tab")
    check result.isSome
    check result.get.isSpecial
    check result.get.special == skBackTab
    check kmShift notin result.get.modifiers

  test "Parse Shift+digit is rejected (#2597)":
    # Shift+digit is layout-dependent; terminals deliver the shifted character
    # without a Shift modifier, so accepting "S-1" would silently never match.
    check parseKeyCombo("S-1").isNone
    check parseKeyCombo("S-9").isNone

  test "Parse Shift+symbol is rejected (#2597)":
    check parseKeyCombo("S-/").isNone

  test "Parse empty string returns none":
    check parseKeyCombo("").isNone

  test "Parse key with only modifiers returns none":
    check parseKeyCombo("C-").isNone

  test "Parse uppercase special keys":
    check parseKeyCombo("ENTER").get.special == skEnter
    check parseKeyCombo("TAB").get.special == skTab
    check parseKeyCombo("BACKSPACE").get.special == skBackspace
    check parseKeyCombo("DELETE").get.special == skDelete
    check parseKeyCombo("UP").get.special == skUp
    check parseKeyCombo("DOWN").get.special == skDown
    check parseKeyCombo("LEFT").get.special == skLeft
    check parseKeyCombo("RIGHT").get.special == skRight
    check parseKeyCombo("PAGEUP").get.special == skPageUp
    check parseKeyCombo("PAGEDOWN").get.special == skPageDown
    check parseKeyCombo("HOME").get.special == skHome
    check parseKeyCombo("END").get.special == skEnd

  test "Parse unknown key returns none":
    check parseKeyCombo("UNKNOWNKEY").isNone

suite "KeyCombo - keyComboToString additional cases":
  test "BackTab returns S-Tab":
    let combo = toSpecialKeyCombo(skBackTab)
    check keyComboToString(combo) == "<S-Tab>"

  test "skNone returns empty string":
    let combo = toSpecialKeyCombo(skNone)
    check keyComboToString(combo) == ""

  test "PageUp/PageDown":
    check keyComboToString(toSpecialKeyCombo(skPageUp)) == "<PageUp>"
    check keyComboToString(toSpecialKeyCombo(skPageDown)) == "<PageDown>"

  test "Home/End":
    check keyComboToString(toSpecialKeyCombo(skHome)) == "<Home>"
    check keyComboToString(toSpecialKeyCombo(skEnd)) == "<End>"

  test "Tab":
    check keyComboToString(toSpecialKeyCombo(skTab)) == "<Tab>"

  test "Backspace/Delete":
    check keyComboToString(toSpecialKeyCombo(skBackspace)) == "<Backspace>"
    check keyComboToString(toSpecialKeyCombo(skDelete)) == "<Delete>"

  test "Shift modifier only":
    let combo = toKeyCombo('a', shift = true)
    check keyComboToString(combo) == "<S-a>"

suite "KeyCombo - stringToKeyCombo additional cases":
  test "Unknown special key returns none":
    check stringToKeyCombo("<Unknown>").isNone

  test "Malformed angle brackets":
    # Single "<" or ">" are treated as regular characters
    let lt = stringToKeyCombo("<")
    check lt.isSome
    check lt.get.char == "<"

    let gt = stringToKeyCombo(">")
    check gt.isSome
    check gt.get.char == ">"

  test "Multiple modifiers in string":
    let result = stringToKeyCombo("<C-M-x>")
    check result.isSome
    check kmCtrl in result.get.modifiers
    check kmAlt in result.get.modifiers
    check result.get.char == "x"

  test "Shift modifier in string":
    let result = stringToKeyCombo("<S-a>")
    check result.isSome
    check kmShift in result.get.modifiers

  test "Multi-char regular string":
    let result = stringToKeyCombo("ab")
    check result.isSome
    check result.get.char == "ab"

suite "KeyBindingRegistry - processKey additional cases":
  test "Invalid sequence falls back to single key":
    let registry = newKeyBindingRegistry()
    let singleCmd = Command(
      name: "single-cmd",
      description: "Single key command",
      kind: ctMotion,
      motion: Motion.Left,
    )
    registry.bindKey(EditorMode.Normal, toKeyCombo('x'), singleCmd)

    # Start what looks like a sequence but isn't registered
    discard registry.processKey(EditorMode.Normal, toKeyCombo('q'))

    # Should clear and return none (no binding for 'q')
    check registry.sequenceState.keys.len == 0

  test "Longer sequence can be executed":
    let registry = newKeyBindingRegistry()
    let shortCmd = Command(
      name: "short-cmd",
      description: "Short sequence",
      kind: ctMotion,
      motion: Motion.Left,
    )
    let longCmd = Command(
      name: "long-cmd",
      description: "Long sequence",
      kind: ctMotion,
      motion: Motion.Right,
    )

    # Bind both 'g a' and 'g a b'
    registry.bindSequence(
      EditorMode.Normal, @[toKeyCombo('g'), toKeyCombo('a')], shortCmd
    )
    registry.bindSequence(
      EditorMode.Normal, @[toKeyCombo('g'), toKeyCombo('a'), toKeyCombo('b')], longCmd
    )

    # Type 'g a' - the implementation returns the short command immediately
    # when it matches a complete sequence
    discard registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    let result1 = registry.processKey(EditorMode.Normal, toKeyCombo('a'))
    # Current implementation returns matching sequence immediately
    check result1.isSome
    check result1.get.name == "short-cmd"

    registry.clearSequence()

    # The longer sequence 'g a b' won't work as intended because 'g a'
    # completes first. This is a known limitation of the current implementation.
    # Test verifies the actual behavior.
    discard registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    let result2 = registry.processKey(EditorMode.Normal, toKeyCombo('a'))
    check result2.isSome
    check result2.get.name == "short-cmd"

  test "Three-key sequence":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "triple-cmd",
      description: "Triple sequence",
      kind: ctAction,
      commandId: "triple.action",
      args: @[],
    )
    registry.bindSequence(
      EditorMode.Normal, @[toKeyCombo('a'), toKeyCombo('b'), toKeyCombo('c')], cmd
    )

    discard registry.processKey(EditorMode.Normal, toKeyCombo('a'))
    check registry.sequenceState.keys.len == 1

    discard registry.processKey(EditorMode.Normal, toKeyCombo('b'))
    check registry.sequenceState.keys.len == 2

    let result = registry.processKey(EditorMode.Normal, toKeyCombo('c'))
    check result.isSome
    check result.get.name == "triple-cmd"

  test "Escape after only a count is a key of its own":
    # As Vim's nv_esc, which ends Visual mode after a count. The caller drops
    # the count when nothing runs the key.
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "move-down", description: "Move down", kind: ctMotion, motion: Motion.Down
    )
    registry.bindKey(EditorMode.Normal, toKeyCombo('j'), cmd)

    discard registry.processKey(EditorMode.Normal, toKeyCombo('5'))
    check registry.sequenceState.numericPrefix == "5"

    check registry.processKey(EditorMode.Normal, toSpecialKeyCombo(skEscape)).isNone
    check registry.lastKeyUnbound

  test "Digits do not accumulate numeric prefix in Insert mode":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    # In Insert mode, digit keys should NOT be treated as numeric prefix
    discard registry.processKey(EditorMode.Insert, toKeyCombo('8'))
    # processKey returns none (no binding for '8' in Insert mode) but
    # numeric prefix must NOT be set
    check registry.sequenceState.numericPrefix == ""

  test "Digits do not accumulate numeric prefix in Replace mode":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    discard registry.processKey(EditorMode.Replace, toKeyCombo('5'))
    check registry.sequenceState.numericPrefix == ""

  test "Escape after digit in Insert mode triggers switch-to-normal":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    # Type a digit in Insert mode - should not set numeric prefix
    discard registry.processKey(EditorMode.Insert, toKeyCombo('8'))
    registry.clearSequence()

    # ESC should find the switch-to-normal binding, not be consumed by prefix cancel
    let result = registry.processKey(EditorMode.Insert, toSpecialKeyCombo(skEscape))
    check result.isSome
    check result.get.name == "switch-to-normal"

  test "Operator pending with special key cancels":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "find-char",
      description: "Find char",
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "",
    )
    registry.bindKey(EditorMode.Normal, toKeyCombo('f'), cmd)

    # Press 'f' to enter operator pending
    discard registry.processKey(EditorMode.Normal, toKeyCombo('f'))
    check registry.sequenceState.waitingForChar == true

    # Press a special key (like Enter) - should cancel
    let result = registry.processKey(EditorMode.Normal, toSpecialKeyCombo(skEnter))
    check result.isNone
    check registry.sequenceState.waitingForChar == false

  test "Operator pending with modified key cancels":
    let registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "find-char",
      description: "Find char",
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "",
    )
    registry.bindKey(EditorMode.Normal, toKeyCombo('f'), cmd)

    discard registry.processKey(EditorMode.Normal, toKeyCombo('f'))
    check registry.sequenceState.waitingForChar == true

    # Press Ctrl+x - has modifiers, should cancel
    let result = registry.processKey(EditorMode.Normal, toKeyCombo('x', ctrl = true))
    check result.isNone
    check registry.sequenceState.waitingForChar == false

suite "KeyBindingRegistry - updatePossibleSequences":
  test "Updates possible sequences correctly":
    let registry = newKeyBindingRegistry()
    let cmd1 = Command(
      name: "cmd1", description: "Command 1", kind: ctMotion, motion: Motion.Left
    )
    let cmd2 = Command(
      name: "cmd2", description: "Command 2", kind: ctMotion, motion: Motion.Right
    )

    registry.bindSequence(EditorMode.Normal, @[toKeyCombo('g'), toKeyCombo('a')], cmd1)
    registry.bindSequence(EditorMode.Normal, @[toKeyCombo('g'), toKeyCombo('b')], cmd2)

    # After pressing 'g', both sequences should be possible
    registry.sequenceState.keys = @[toKeyCombo('g')]
    registry.updatePossibleSequences(EditorMode.Normal)

    check registry.sequenceState.possibleSequences.len == 2

suite "KeyBindingRegistry - edge cases":
  test "Bind to non-existent command does nothing":
    let registry = newKeyBindingRegistry()
    registry.bindKey(EditorMode.Normal, "x", "non-existent-command")

    let result = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('x'))
    check result.isNone

  test "Unbind non-existent binding does not crash":
    let registry = newKeyBindingRegistry()
    # Should not crash
    registry.unbindKey(EditorMode.Normal, toKeyCombo('z'))

  test "Find binding in empty mode":
    let registry = newKeyBindingRegistry()
    let result = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('q'))
    check result.isNone

  test "Process key with no bindings returns none":
    let registry = newKeyBindingRegistry()
    let result = registry.processKey(EditorMode.Normal, toKeyCombo('q'))
    check result.isNone

  test "Sequence state is independent per registry":
    let registry1 = newKeyBindingRegistry()
    let registry2 = newKeyBindingRegistry()

    registry1.sequenceState.numericPrefix = "5"

    check registry2.sequenceState.numericPrefix == ""

suite "Command - count field":
  test "Default count is 0":
    let cmd =
      Command(name: "test", description: "Test", kind: ctMotion, motion: Motion.Left)
    check cmd.count == 0

  test "Count can be set explicitly":
    var cmd =
      Command(name: "test", description: "Test", kind: ctMotion, motion: Motion.Left)
    cmd.count = 5
    check cmd.count == 5

suite "KeyModifier enum":
  test "All modifiers are distinct":
    check kmNone != kmCtrl
    check kmCtrl != kmAlt
    check kmAlt != kmShift
    check kmShift != kmMeta

  test "Modifiers can be combined in set":
    var mods: set[KeyModifier] = {kmCtrl, kmAlt}
    check kmCtrl in mods
    check kmAlt in mods
    check kmShift notin mods

suite "SpecialKey enum":
  test "All special keys are defined":
    check skNone != skEnter
    check skEnter != skTab
    check skTab != skBackTab
    check skBackspace != skDelete
    check skEscape != skUp
    check skUp != skDown
    check skDown != skLeft
    check skLeft != skRight
    check skPageUp != skPageDown
    check skHome != skEnd
    check skFunction != skNone

suite "CommandType enum":
  test "All command types are distinct":
    check ctMotion != ctAction
    check ctAction != ctModeSwitch
    check ctModeSwitch != ctOverlaySwitch
    check ctOverlaySwitch != ctTextObject
    check ctTextObject != ctOperator
    check ctOperator != ctOperatorPending
    check ctOperatorPending != ctCustom

suite "KeyBinding structure":
  test "KeyBinding holds combo, command and context":
    let combo = toKeyCombo('x')
    let cmd =
      Command(name: "test", description: "Test", kind: ctMotion, motion: Motion.Left)
    let binding = KeyBinding(combo: combo, command: cmd, context: EditorMode.Normal)

    check binding.combo == combo
    check binding.command.name == "test"
    check binding.context == EditorMode.Normal

suite "KeySequenceState structure":
  test "Initial state is empty":
    let state = KeySequenceState()
    check state.keys.len == 0
    check state.possibleSequences.len == 0
    check state.pendingCommand.isNone
    check state.waitingForChar == false
    check state.numericPrefix == ""

suite "Default bindings coverage":
  test "Arrow keys are bound in Normal mode":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let left = registry.findSingleBinding(EditorMode.Normal, toSpecialKeyCombo(skLeft))
    let right =
      registry.findSingleBinding(EditorMode.Normal, toSpecialKeyCombo(skRight))
    let up = registry.findSingleBinding(EditorMode.Normal, toSpecialKeyCombo(skUp))
    let down = registry.findSingleBinding(EditorMode.Normal, toSpecialKeyCombo(skDown))

    check left.isSome
    check right.isSome
    check up.isSome
    check down.isSome

  test "Page navigation keys are bound":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let pageUp =
      registry.findSingleBinding(EditorMode.Normal, toSpecialKeyCombo(skPageUp))
    let pageDown =
      registry.findSingleBinding(EditorMode.Normal, toSpecialKeyCombo(skPageDown))
    let home = registry.findSingleBinding(EditorMode.Normal, toSpecialKeyCombo(skHome))
    let endKey = registry.findSingleBinding(EditorMode.Normal, toSpecialKeyCombo(skEnd))

    check pageUp.isSome
    check pageDown.isSome
    check home.isSome
    check endKey.isSome

  test "Ctrl+key bindings are set up":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let ctrlB =
      registry.findSingleBinding(EditorMode.Normal, toKeyCombo('b', ctrl = true))
    let ctrlF =
      registry.findSingleBinding(EditorMode.Normal, toKeyCombo('f', ctrl = true))
    let ctrlU =
      registry.findSingleBinding(EditorMode.Normal, toKeyCombo('u', ctrl = true))
    let ctrlD =
      registry.findSingleBinding(EditorMode.Normal, toKeyCombo('d', ctrl = true))
    let ctrlE =
      registry.findSingleBinding(EditorMode.Normal, toKeyCombo('e', ctrl = true))
    let ctrlY =
      registry.findSingleBinding(EditorMode.Normal, toKeyCombo('y', ctrl = true))

    check ctrlB.isSome
    check ctrlB.get.name == "page-up"
    check ctrlF.isSome
    check ctrlF.get.name == "page-down"
    check ctrlU.isSome
    check ctrlU.get.name == "half-page-up"
    check ctrlD.isSome
    check ctrlD.get.name == "half-page-down"
    check ctrlE.isSome
    check ctrlE.get.name == "scroll-line-down"
    check ctrlY.isSome
    check ctrlY.get.name == "scroll-line-up"

  test "Word motion bindings":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let w = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('w'))
    let b = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('b'))
    let e = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('e'))

    check w.isSome
    check w.get.name == "word-forward"
    check b.isSome
    check b.get.name == "word-backward"
    check e.isSome
    check e.get.name == "word-end"

  test "Line motion bindings":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let zero = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('0'))
    let caret = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('^'))
    let dollar = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('$'))
    let pipe = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('|'))

    check zero.isSome
    check zero.get.name == "line-home"
    check caret.isSome
    check caret.get.name == "line-first-non-blank"
    check dollar.isSome
    check dollar.get.name == "line-end"
    check pipe.isSome
    check pipe.get.name == "goto-column"

  test "Undo/redo bindings":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let u = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('u'))
    let ctrlR =
      registry.findSingleBinding(EditorMode.Normal, toKeyCombo('r', ctrl = true))

    check u.isSome
    check u.get.name == "undo"
    check ctrlR.isSome
    check ctrlR.get.name == "redo"

  test "Search bindings":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let n = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('n'))
    let N = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('N'))
    let star = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('*'))
    let hash = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('#'))

    check n.isSome
    check n.get.name == "search-next"
    check N.isSome
    check N.get.name == "search-prev"
    check star.isSome
    check star.get.name == "search-word-forward"
    check hash.isSome
    check hash.get.name == "search-word-backward"

    for mode in [EditorMode.Normal, EditorMode.Visual]:
      let sequences = registry.sequences[mode]
      check sequences[@[toKeyCombo('g'), toKeyCombo('*')]].name ==
        "search-word-forward-partial"
      check sequences[@[toKeyCombo('g'), toKeyCombo('#')]].name ==
        "search-word-backward-partial"

  test "Operator bindings":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let d = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('d'))
    let c = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('c'))
    let y = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('y'))

    check d.isSome
    check d.get.name == "operator-delete"
    check c.isSome
    check c.get.name == "operator-change"
    check y.isSome
    check y.get.name == "operator-yank"

  test "Insert mode transition bindings":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let I = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('I'))
    let A = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('A'))
    let o = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('o'))
    let O = registry.findSingleBinding(EditorMode.Normal, toKeyCombo('O'))

    check I.isSome
    check I.get.name == "insert-first-non-blank"
    check A.isSome
    check A.get.name == "append-end"
    check o.isSome
    check o.get.name == "open-line-below"
    check O.isSome
    check O.get.name == "open-line-above"

  test "Visual mode bindings in VisualBlock and VisualLine":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    # VisualBlock mode
    let vbDelete = registry.findSingleBinding(EditorMode.VisualBlock, toKeyCombo('d'))
    let vbYank = registry.findSingleBinding(EditorMode.VisualBlock, toKeyCombo('y'))

    check vbDelete.isSome
    check vbDelete.get.name == "visual-delete"
    check vbYank.isSome
    check vbYank.get.name == "visual-yank"

    # VisualLine mode
    let vlDelete = registry.findSingleBinding(EditorMode.VisualLine, toKeyCombo('d'))
    let vlYank = registry.findSingleBinding(EditorMode.VisualLine, toKeyCombo('y'))

    check vlDelete.isSome
    check vlDelete.get.name == "visual-delete"
    check vlYank.isSome
    check vlYank.get.name == "visual-yank"

  test "Insert and Replace mode Escape bindings":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    # Note: These are bound as string "Escape" which may not match
    # Let's check if they exist via the string parsing path
    discard registry.findSingleBinding(EditorMode.Insert, toSpecialKeyCombo(skEscape))
    discard registry.findSingleBinding(EditorMode.Replace, toSpecialKeyCombo(skEscape))

    # The bindings are done via string, need to verify the implementation
    # For now, just check the registry has entries for these modes
    check EditorMode.Insert in registry.bindings
    check EditorMode.Replace in registry.bindings

suite "Clipboard commands registration":
  test "clipboard-copy is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "clipboard-copy" in registry.commandRegistry
    check registry.commandRegistry["clipboard-copy"].name == "clipboard-copy"
    check registry.commandRegistry["clipboard-copy"].kind == ctAction
    check registry.commandRegistry["clipboard-copy"].commandId == "edit.copy"

  test "clipboard-paste is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "clipboard-paste" in registry.commandRegistry
    check registry.commandRegistry["clipboard-paste"].name == "clipboard-paste"
    check registry.commandRegistry["clipboard-paste"].kind == ctAction
    check registry.commandRegistry["clipboard-paste"].commandId == "edit.paste"

  test "clipboard-cut is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "clipboard-cut" in registry.commandRegistry
    check registry.commandRegistry["clipboard-cut"].name == "clipboard-cut"
    check registry.commandRegistry["clipboard-cut"].kind == ctAction
    check registry.commandRegistry["clipboard-cut"].commandId == "edit.cut"

suite "LSP call hierarchy outgoing command":
  test "lsp-call-hierarchy-outgoing is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "lsp-call-hierarchy-outgoing" in registry.commandRegistry
    check registry.commandRegistry["lsp-call-hierarchy-outgoing"].commandId ==
      "lsp.callhierarchy.outgoing"

  test "gH sequence is bound to lsp-call-hierarchy-outgoing":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    registry.clearSequence()
    discard registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    let result = registry.processKey(EditorMode.Normal, toKeyCombo('H'))
    check result.isSome
    check result.get.name == "lsp-call-hierarchy-outgoing"

suite "File operation commands registration":
  test "file-open is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "file-open" in registry.commandRegistry
    check registry.commandRegistry["file-open"].kind == ctAction
    check registry.commandRegistry["file-open"].commandId == "filer.open"

  test "file-new is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "file-new" in registry.commandRegistry
    check registry.commandRegistry["file-new"].kind == ctAction
    check registry.commandRegistry["file-new"].commandId == "file.new"

  test "file-close is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "file-close" in registry.commandRegistry
    check registry.commandRegistry["file-close"].kind == ctAction
    check registry.commandRegistry["file-close"].commandId == "file.close"

  test "filer-open is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "filer-open" in registry.commandRegistry
    check registry.commandRegistry["filer-open"].kind == ctAction
    check registry.commandRegistry["filer-open"].commandId == "filer.open"

suite "Insert mode internal commands registration":
  test "insert-backspace is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "insert-backspace" in registry.commandRegistry
    check registry.commandRegistry["insert-backspace"].kind == ctAction
    check registry.commandRegistry["insert-backspace"].commandId == "insert.backspace"

  test "insert-delete is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "insert-delete" in registry.commandRegistry
    check registry.commandRegistry["insert-delete"].kind == ctAction
    check registry.commandRegistry["insert-delete"].commandId == "insert.delete"

  test "insert-newline is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "insert-newline" in registry.commandRegistry
    check registry.commandRegistry["insert-newline"].kind == ctAction
    check registry.commandRegistry["insert-newline"].commandId == "insert.newline"

suite "Macro/Register/Window commands registration":
  test "macro-record is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "macro-record" in registry.commandRegistry
    check registry.commandRegistry["macro-record"].kind == ctAction
    check registry.commandRegistry["macro-record"].commandId == "macro.record"

  test "macro-play is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "macro-play" in registry.commandRegistry
    check registry.commandRegistry["macro-play"].kind == ctOperatorPending
    check registry.commandRegistry["macro-play"].operatorType == "macro-play"

  test "register-select is registered":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "register-select" in registry.commandRegistry
    check registry.commandRegistry["register-select"].kind == ctOperatorPending
    check registry.commandRegistry["register-select"].operatorType == "register-select"

  test "window-next is registered with C-w w binding":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "window-next" in registry.commandRegistry
    check registry.commandRegistry["window-next"].kind == ctAction
    check registry.commandRegistry["window-next"].commandId == "window.next"

  test "window-prev is registered with C-w p binding":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check "window-prev" in registry.commandRegistry
    check registry.commandRegistry["window-prev"].kind == ctAction
    check registry.commandRegistry["window-prev"].commandId == "window.prev"

suite "hasActiveSequence":
  test "false when no sequence active":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check registry.hasActiveSequence() == false

  test "true when keys in sequence":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    # Press 'g' (starts a sequence like g g)
    discard registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    check registry.hasActiveSequence() == true

  test "true when waitingForChar":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    # Press 'f' (operator pending, waiting for char)
    discard registry.processKey(EditorMode.Normal, toKeyCombo('f'))
    check registry.hasActiveSequence() == true

  test "true when numeric prefix active":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    # Press '3' (numeric prefix)
    discard registry.processKey(EditorMode.Normal, toKeyCombo('3'))
    check registry.hasActiveSequence() == true

  test "false after clearSequence":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    discard registry.processKey(EditorMode.Normal, toKeyCombo('g'))
    check registry.hasActiveSequence() == true

    registry.clearSequence()
    check registry.hasActiveSequence() == false

# Note: eventToKeyCombo tests are omitted due to celina.KeyModifier namespace
# conflicts with key_bindings.KeyModifier. The function is tested indirectly
# through integration tests when the editor processes keyboard events.

import pkg/celina

suite "eventToKeyCombo - special key normalization (#2597)":
  test "Shift+Tab event collapses to skBackTab without kmShift":
    # Terminals deliver Shift+Tab as a dedicated BackTab keycode and may set
    # the Shift modifier redundantly. The event path must drop kmShift so
    # parsed `S-Tab` (`parseKeyCombo`) and event-derived combos match.
    let ev = celina.Event(
      kind: celina.EventKind.Key,
      key: celina.KeyEvent(
        code: celina.KeyCode.BackTab, char: "", modifiers: {celina.KeyModifier.Shift}
      ),
    )
    let combo = eventToKeyCombo(ev)
    check combo.isSome
    check combo.get.isSpecial
    check combo.get.special == skBackTab
    check kmShift notin combo.get.modifiers

  test "Shift+Tab event without Shift modifier still resolves to skBackTab":
    # Some terminals deliver BackTab keycode but omit the Shift modifier.
    let ev = celina.Event(
      kind: celina.EventKind.Key,
      key: celina.KeyEvent(code: celina.KeyCode.BackTab, char: "", modifiers: {}),
    )
    let combo = eventToKeyCombo(ev)
    check combo.isSome
    check combo.get.special == skBackTab
    check kmShift notin combo.get.modifiers

  test "Shift+Arrow event preserves kmShift (non-Tab specials)":
    # Other special keys keep Shift because event.char doesn't reflect it.
    let ev = celina.Event(
      kind: celina.EventKind.Key,
      key: celina.KeyEvent(
        code: celina.KeyCode.ArrowUp, char: "", modifiers: {celina.KeyModifier.Shift}
      ),
    )
    let combo = eventToKeyCombo(ev)
    check combo.isSome
    check combo.get.special == skUp
    check kmShift in combo.get.modifiers

  test "parseKeyCombo(\"S-Tab\") matches eventToKeyCombo(Shift+BackTab)":
    # End-to-end consistency: the keymap LHS `S-Tab` must produce the same
    # KeyCombo as the event from a Shift+Tab keypress, otherwise the binding
    # never fires.
    let parsed = parseKeyCombo("S-Tab")
    let ev = celina.Event(
      kind: celina.EventKind.Key,
      key: celina.KeyEvent(
        code: celina.KeyCode.BackTab, char: "", modifiers: {celina.KeyModifier.Shift}
      ),
    )
    let evCombo = eventToKeyCombo(ev)
    check parsed.isSome
    check evCombo.isSome
    check parsed.get == evCombo.get

  test "Tab+Shift event (non-BackTab keycode) also normalizes to skBackTab":
    # Some terminals deliver Shift+Tab as `KeyCode.Tab + Shift modifier`
    # instead of the dedicated BackTab keycode. The event path must collapse
    # this to skBackTab so it still matches `parseKeyCombo("S-Tab")`.
    let ev = celina.Event(
      kind: celina.EventKind.Key,
      key: celina.KeyEvent(
        code: celina.KeyCode.Tab, char: "", modifiers: {celina.KeyModifier.Shift}
      ),
    )
    let combo = eventToKeyCombo(ev)
    check combo.isSome
    check combo.get.isSpecial
    check combo.get.special == skBackTab
    check kmShift notin combo.get.modifiers

  test "F2 event matches parseKeyCombo(\"F2\")":
    let ev = celina.Event(
      kind: celina.EventKind.Key,
      key: celina.KeyEvent(code: celina.KeyCode.F2, char: ""),
    )
    let combo = eventToKeyCombo(ev)
    check combo.isSome
    check combo.get.isSpecial
    check combo.get.special == skFunction
    check kmShift notin combo.get.modifiers
    check combo.get == parseKeyCombo("F2").get

  test "F1..F12 events match parseKeyCombo":
    for code in celina.KeyCode.F1 .. celina.KeyCode.F12:
      let n = ord(code) - ord(celina.KeyCode.F1) + 1
      let ev = celina.Event(
        kind: celina.EventKind.Key, key: celina.KeyEvent(code: code, char: "")
      )
      check eventToKeyCombo(ev) == parseKeyCombo("F" & $n)

  test "Shift+F2 event matches parseKeyCombo(\"S-F2\")":
    let ev = celina.Event(
      kind: celina.EventKind.Key,
      key: celina.KeyEvent(
        code: celina.KeyCode.F2, char: "", modifiers: {celina.KeyModifier.Shift}
      ),
    )
    let combo = eventToKeyCombo(ev)
    check combo.isSome
    check combo.get.isSpecial
    check combo.get.special == skFunction
    check kmShift in combo.get.modifiers
    check combo.get == parseKeyCombo("S-F2").get

  test "Ctrl+Shift+F2 event matches parseKeyCombo":
    for (mods, name) in [
      ({celina.KeyModifier.Ctrl, celina.KeyModifier.Shift}, "C-S-F2")
    ]:
      let ev = celina.Event(
        kind: celina.EventKind.Key,
        key: celina.KeyEvent(code: celina.KeyCode.F2, char: "", modifiers: mods),
      )
      check eventToKeyCombo(ev) == parseKeyCombo(name)

  test "Ctrl+Shift+Alt+F2 event matches parseKeyCombo":
    for (mods, name) in [
      (
        {celina.KeyModifier.Ctrl, celina.KeyModifier.Shift, celina.KeyModifier.Alt},
        "C-S-M-F2",
      )
    ]:
      let ev = celina.Event(
        kind: celina.EventKind.Key,
        key: celina.KeyEvent(code: celina.KeyCode.F2, char: "", modifiers: mods),
      )
      check eventToKeyCombo(ev) == parseKeyCombo(name)

  test "nothing/Ctrl/Alt/Shift+F5 events match parseKeyCombo":
    for (mods, name) in [
      ({}, "F5"),
      ({celina.KeyModifier.Ctrl}, "C-F5"),
      ({celina.KeyModifier.Alt}, "M-F5"),
      ({celina.KeyModifier.Shift}, "S-F5"),
      ({celina.KeyModifier.Ctrl, celina.KeyModifier.Alt}, "C-M-F5"),
      ({celina.KeyModifier.Ctrl, celina.KeyModifier.Shift}, "C-S-F5"),
      ({celina.KeyModifier.Shift, celina.KeyModifier.Alt}, "S-M-F5"),
      (
        {celina.KeyModifier.Ctrl, celina.KeyModifier.Shift, celina.KeyModifier.Alt},
        "C-S-M-F5",
      ),
    ]:
      let ev = celina.Event(
        kind: celina.EventKind.Key,
        key: celina.KeyEvent(code: celina.KeyCode.F5, char: "", modifiers: mods),
      )
      check eventToKeyCombo(ev) == parseKeyCombo(name)

suite "Vim parity - CTRL-J (<NL>) down motion":
  # Holding Ctrl through a `<C-v>` j gesture sends CTRL-J (0x0a = <NL>), which
  # Vim treats as a down motion in Normal and every Visual mode. celina maps the
  # byte to a Char "j" event carrying the Ctrl modifier, so the binding lives
  # under `C-j` (not a special keycode). These checks pin the end-to-end path:
  # the event normalizes to the same combo as `parseKeyCombo("C-j")`, and that
  # combo resolves to the down command.
  test "CTRL-J event normalizes to the C-j combo":
    let ev = celina.Event(
      kind: celina.EventKind.Key,
      key: celina.KeyEvent(
        code: celina.KeyCode.Char, char: "j", modifiers: {celina.KeyModifier.Ctrl}
      ),
    )
    let evCombo = eventToKeyCombo(ev)
    let parsed = parseKeyCombo("C-j")
    check evCombo.isSome
    check parsed.isSome
    check evCombo.get == parsed.get

  test "C-j resolves to the down motion in Normal and Visual modes":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let ctrlJ = toKeyCombo('j', ctrl = true)

    let n = registry.findBinding(EditorMode.Normal, ctrlJ)
    check n.isSome
    check n.get.name == "move-down"

    for mode in [EditorMode.Visual, EditorMode.VisualBlock, EditorMode.VisualLine]:
      let v = registry.findBinding(mode, ctrlJ)
      check v.isSome
      check v.get.name == "move-down"

suite "eventToKeyCombo - control bytes celina names as digits":
  proc charEvent(ch: string, mods: set[celina.KeyModifier]): celina.Event =
    celina.Event(
      kind: celina.EventKind.Key,
      key: celina.KeyEvent(code: celina.KeyCode.Char, char: ch, modifiers: mods),
    )

  test "Ctrl-4 to Ctrl-7 are the keys a terminal sends those bytes for":
    for (digit, name) in [("4", "\\"), ("5", "]"), ("6", "^"), ("7", "_")]:
      let combo = eventToKeyCombo(charEvent(digit, {celina.KeyModifier.Ctrl})).get
      check combo.char == name
      check kmCtrl in combo.modifiers

  test "Ctrl-/ sent as CSI u is the key of C-/":
    let event = charEvent("/", {celina.KeyModifier.Ctrl})
    check eventToKeyCombo(event) == parseKeyCombo("C-/")

  test "Other digits stay digits":
    check eventToKeyCombo(charEvent("4", {})).get.char == "4"
    check eventToKeyCombo(charEvent("3", {celina.KeyModifier.Ctrl})).get.char == "3"

  test "Alt+Ctrl-4 to Alt+Ctrl-7 are the keys a terminal sends those bytes for":
    for (digit, name) in [("4", "\\"), ("5", "]"), ("6", "^"), ("7", "_")]:
      let combo = eventToKeyCombo(
        charEvent(digit, {celina.KeyModifier.Ctrl, celina.KeyModifier.Alt})
      ).get
      check combo.char == name
      check kmAlt in combo.modifiers

suite "canonicalKey":
  test "a key named in a mapping is the key a terminal gives for it":
    const
      Ctrl = celina.KeyModifier.Ctrl
      Alt = celina.KeyModifier.Alt
      Shift = celina.KeyModifier.Shift
    for (name, code, ch, modifiers) in [
      ("C-i", celina.KeyCode.Tab, "\t", {}),
      ("C-m", celina.KeyCode.Enter, "\r", {}),
      ("C-M-i", celina.KeyCode.Tab, "\t", {Alt}),
      ("C-M-m", celina.KeyCode.Enter, "\r", {Alt}),
      ("C-S-w", celina.KeyCode.Char, "w", {Ctrl, Shift}),
      ("C-S-i", celina.KeyCode.Char, "i", {Ctrl, Shift}),
      ("C-M-\\", celina.KeyCode.Char, "4", {Ctrl, Alt}),
      ("C-M-_", celina.KeyCode.Char, "7", {Ctrl, Alt}),
    ]:
      checkpoint name
      let event = celina.Event(
        kind: celina.EventKind.Key,
        key: celina.KeyEvent(code: code, char: ch, modifiers: modifiers),
      )
      check eventToKeyCombo(event) == parseKeyCombo(name)

  test "a Shift left on by a frontend is dropped where the key implies it":
    let backTab = KeyCombo(isSpecial: true, special: skBackTab, modifiers: {kmShift})
    check some(backTab.canonicalKey) == parseKeyCombo("S-Tab")
    for ch in ["_", "/"]:
      let key = KeyCombo(isSpecial: false, char: ch, modifiers: {kmCtrl, kmShift})
      check some(key.canonicalKey) == parseKeyCombo("C-_")
    let quit = KeyCombo(isSpecial: false, char: "\\", modifiers: {kmCtrl, kmShift})
    check some(quit.canonicalKey) == parseKeyCombo("C-\\")

  test "a BackTab event with Shift is the key S-Tab names":
    let event = celina.Event(
      kind: celina.EventKind.Key,
      key: celina.KeyEvent(
        code: celina.KeyCode.BackTab, modifiers: {celina.KeyModifier.Shift}
      ),
    )
    check eventToKeyCombo(event) == parseKeyCombo("S-Tab")

  test "a recorded key reads back as the same key":
    for name in ["C-i", "C-m", "C-S-w", "S-Tab", "C-M-i"]:
      checkpoint name
      let key = parseKeyCombo(name).get
      check stringToKeyCombo(keyComboToString(key)).get == key

  test "Ctrl-N, Ctrl-P and Ctrl-H move in Normal and Visual modes as in Vim":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    for mode in [
      EditorMode.Normal, EditorMode.Visual, EditorMode.VisualLine,
      EditorMode.VisualBlock,
    ]:
      for (key, same) in {"C-n": "j", "C-p": "k", "C-h": "Backspace"}:
        checkpoint $mode & " " & key
        let
          found = registry.findBinding(mode, parseKeyCombo(key).get)
          wanted = registry.findBinding(mode, parseKeyCombo(same).get)
        require found.isSome
        check found.get.name == wanted.get.name

  test "Ctrl-H and Ctrl-J are not Backspace and Enter":
    check parseKeyCombo("C-h") != parseKeyCombo("Backspace")
    check parseKeyCombo("C-j") != parseKeyCombo("Enter")
