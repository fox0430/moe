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

## Tests for runtime key mapping (:map, :nmap, etc.)

import std/[unittest, tables, strutils, options, deques, sequtils]

import
  ../src/moepkg/[
    keybind_config, key_router, modes, command_line, command_config, buffer,
    key_bindings, types, config, motion, command_registry, registers,
  ]
import
  ../src/moepkg/command_handlers/[
    command_handler, handler_result, handler_manager, result_processor, visual_handler,
    insert_handler,
  ]
from ../src/moepkg/types/editor_types import Editor

import editor_test_helper
import visual_test_helper

proc holdKeys(router: KeyRouter, keys: seq[KeyInput]) =
  ## Leave `keys` in the typeahead held for a mapping, as the router does.
  for k in keys:
    router.typeahead.addLast QueuedKey(kind: qkKey, input: k)
  router.held = keys.len

const AllEditModes = {
  EditorMode.Normal, EditorMode.Insert, EditorMode.Visual, EditorMode.VisualBlock,
  EditorMode.VisualLine, EditorMode.Replace,
}

suite "parseLhs":
  let space = @[toKeyCombo(' ')]

  test "<leader> is the leader's keys, in any case":
    for lhs in ["<leader>w", "<Leader>w", "<LEADER> w"]:
      check parseLhs(lhs, space) == @[toKeyCombo(' '), toKeyCombo('w')]
    check parseLhs("<leader>ff", space) == parseKeyString("Space f f")
    check parseLhs("<leader><leader>", space) == parseKeyString("Space Space")
    check parseLhs("g<leader>", space) == parseKeyString("g Space")
    check parseLhs("<leader>-", space) == parseKeyString("Space -")

  test "<...> keys are the ones moe's notation names":
    for (lhs, keys) in {
      "<Space>w": "Space w",
      "<C-w>x": "C-w x",
      "<C-w><C-x>": "C-w C-x",
      "<C-W>x": "C-w x",
      "<A-j>": "M-j",
      "<M-Left>": "M-Left",
      "<S-Tab>": "S-Tab",
      "<CR>": "Enter",
      "<C-CR>": "C-Enter",
      "<Esc><BS><Del>": "Escape Backspace Delete",
      "<f5>": "F5",
      "<Bslash>w": "\\ w",
      "<lt>a": "< a",
      "<Bar>": "|",
    }:
      checkpoint lhs
      check parseLhs(lhs, space) == parseKeyString(keys)

  test "a < that starts no <...> is the key":
    for (lhs, keys) in {
      "<": "<", "<<": "< <", "<>": "< >", "<a": "< a", "a>": "a >", "<j j": "< j j"
    }:
      checkpoint lhs
      check parseLhs(lhs, space) == parseKeyString(keys)
    check parseLhs("<<leader>", space) == parseKeyString("< Space")

  test "a <...> that names no key is an error":
    for lhs in [
      "<laeder>w", "<x>", "<silent>", "<C-1>", "<leader>C-w", "<C->", "<->", "<A->"
    ]:
      checkpoint lhs
      check parseLhs(lhs, space).len == 0

  test "a run of C, M and S after a <...> is a typo, as without one":
    check parseLhs("CS", space).len == 0
    check parseLhs("<leader>CS", space).len == 0
    check parseLhs("<leader>MC<CR>", space).len == 0
    check parseLhs("<leader>S", space) == parseKeyString("Space S")

  test "a key name of moe's notation after a <...> is an error":
    for lhs in ["<leader>Enter", "<leader>Up", "<C-w>F1", "<leader>Space"]:
      checkpoint lhs
      check parseLhs(lhs, space).len == 0
    check parseLhs("<leader><Enter>", space) == parseKeyString("Space Enter")
    # Lowercase stays letters, as in Vim.
    check parseLhs("<leader>up", space) == parseKeyString("Space u p")
    check parseLhs("<leader>Ff", space) == parseKeyString("Space F f")

  test "any whitespace separates keys":
    check parseLhs("g\td", space) == parseKeyString("g d")
    check parseLhs(" <leader>\tw ", space) == parseKeyString("Space w")

  test "the notation without <...> is parseKeyString's":
    for lhs in ["jj", "C-s", "g d", "Space w", "CC", "", "C-1"]:
      checkpoint lhs
      check parseLhs(lhs, space) == parseKeyString(lhs)

  test "parseLeader takes keys, but not itself":
    check parseLeader("Space") == space
    check parseLeader("<Space>") == space
    check parseLeader("\\") == @[toKeyCombo('\\')]
    check parseLeader("<leader>").len == 0

  test "an empty leader is the default, as Vim's empty mapleader":
    check parseLeader("") == @[toKeyCombo('\\')]

  test "a leader of one space is Space, as Vim's mapleader":
    check parseLeader(" ") == space
    check parseLeader("  ").len == 0

  test "ctrlShiftedChar finds Ctrl with an uppercase letter or Shift":
    for (lhs, found) in {
      "C-S": "C-S",
      "<C-S>x": "",
      "g <C-W>": "",
      "<C-W> C-W": "C-W",
      "M-C-V": "M-C-V",
      "C-s": "",
      "C-S-s": "C-S-s",
      "C-S-Left": "",
      "C-S-_": "C-S-_",
      "C-S-/": "C-S-/",
      "C-S-\\": "C-S-\\",
      "C-S-]": "C-S-]",
      "C-S-^": "C-S-^",
      "C-]": "",
      "C-/": "",
      "C-_": "",
      "C-\\": "",
      "<C-S-S>": "",
      "S": "",
      "M-S": "",
      "<leader>S": "",
    }:
      checkpoint lhs
      check ctrlShiftedChar(lhs) == found

suite "<leader> in mappings":
  proc newRegistry(): KeyBindingRegistry =
    result = newKeyBindingRegistry()
    result.setupDefaultBindings()

  proc lhsOf(registry: KeyBindingRegistry): seq[seq[KeyCombo]] =
    for m in registry.runtimeMappings[Normal]:
      result.add m.triggerKeys

  test "it is a backslash by default":
    let registry = newRegistry()
    check registry.addRuntimeMappingExpanded(Normal, "<leader>w", "g g") == ""
    check registry.lhsOf == @[parseKeyString("\\ w")]

  test "a leader that names no key keeps the one before":
    let registry = newRegistry()
    registry.setLeader("Space")
    registry.setLeader("C-1")
    check registry.addRuntimeMappingExpanded(Normal, "<leader>w", "g g") == ""
    check registry.lhsOf == @[parseKeyString("Space w")]

  test "a mapping keeps the leader it was defined with":
    let registry = newRegistry()
    registry.setLeader("Space")
    check registry.addRuntimeMappingExpanded(Normal, "<leader>w", "g g") == ""
    registry.setLeader(",")
    check registry.addRuntimeMappingExpanded(Normal, "<leader>w", "G") == ""
    check registry.lhsOf == @[parseKeyString("Space w"), parseKeyString(", w")]
    check registry.listRuntimeMappings(Normal) == @["<Space>w -> gg", ",w -> G"]

  test "every kind of right-hand side takes it":
    let registry = newRegistry()
    registry.setLeader("Space")
    check registry.addRuntimeMappingExpanded(Normal, "<leader>a", "save") == ""
    check registry.addRuntimeMappingExpanded(Normal, "<leader>b", "mode_switch insert") ==
      ""
    check registry.addRuntimeMappingExpanded(Normal, "<leader>c", "dd", form = rfKeys) ==
      ""
    check registry.lhsOf ==
      @[parseKeyString("Space a"), parseKeyString("Space b"), parseKeyString("Space c")]

  test "the same keys written another way are the same mapping":
    let registry = newRegistry()
    registry.setLeader("Space")
    check registry.addRuntimeMappingExpanded(Normal, "Space w", "g g") == ""
    check registry.addRuntimeMappingExpanded(Normal, "<leader>w", "G") == ""
    check registry.lhsOf.len == 1
    check registry.removeRuntimeMapping(Normal, "<Space>w") == ""
    check registry.lhsOf.len == 0

  test "the listing finds a prefix by its keys":
    let registry = newRegistry()
    registry.setLeader("Space")
    check registry.addRuntimeMappingExpanded(Normal, "Space w", "g g") == ""
    check registry.addRuntimeMappingExpanded(Normal, "g x", "G") == ""
    for prefix in ["<leader>", "<Space>", "Space"]:
      check registry.listRuntimeMappings(Normal, prefix) == @["<Space>w -> gg"]

  test "a <...> that names no key is refused":
    let registry = newRegistry()
    check registry.addRuntimeMappingExpanded(Normal, "<laeder>w", "g g") ==
      "Invalid key: <laeder>w"

suite "Vim's <...> in the right-hand side of a mapping":
  proc newRegistry(): KeyBindingRegistry =
    result = newKeyBindingRegistry()
    result.setupDefaultBindings()

  proc last(registry: KeyBindingRegistry): RuntimeKeyMapping =
    registry.runtimeMappings[Normal][^1]

  test "a command name with a <...> key after it is keys, not its argument":
    let registry = newRegistry()
    check registry.addRuntimeMappingExpanded(Normal, "Q", "save <CR>") == ""
    check registry.last.kind == rmkKeySequence
    check registry.last.targetKeys == parseKeyString("s a v e Space Enter")

  test "a `:` command name before <CR> is keys in :map as in [KeyMapping]":
    let registry = newRegistry()
    for exNamesAsKeys in [false, true]:
      check registry.addRuntimeMappingExpanded(
        Normal, "Q", "w<CR>", exNamesAsKeys = exNamesAsKeys
      ) == ""
      check registry.last.kind == rmkKeySequence
      check registry.last.targetKeys == parseKeyString("w Enter")

  test "an argument with <...> in it stays an argument":
    let registry = newRegistry()
    check registry.addRuntimeMappingExpanded(Normal, "Q", "save", args = @["<CR>"]) == ""
    check registry.last.kind == rmkCommand

  test "command = is never read as keys":
    let registry = newRegistry()
    check registry.addRuntimeMappingExpanded(Normal, "Q", "save<CR>", form = rfCommand) ==
      "unknown command 'save<CR>' (write { keys = ... } for keys)"
    check registry.addRuntimeMappingExpanded(Normal, "Q", "save", form = rfCommand) == ""
    check registry.last.kind == rmkCommand

  test "command = with keys points to keys =":
    let registry = newRegistry()
    check registry.addRuntimeMappingExpanded(Normal, "Q", "dd", form = rfCommand) ==
      "unknown command 'dd' (write { keys = ... } for keys)"
    # Neither a name that is no keys nor one with arguments.
    check registry.addRuntimeMappingExpanded(Normal, "Q", "C-foo", form = rfCommand) ==
      "unknown command 'C-foo'"
    check registry.addRuntimeMappingExpanded(
      Normal, "Q", "dd", args = @["a"], form = rfCommand
    ) == "unknown command 'dd'"

  test "command = keeps a <...> in an argument":
    let registry = newRegistry()
    check registry.addRuntimeMappingExpanded(
      Normal, "Q", "terminal tmux send-keys <Enter>", form = rfCommand
    ) == ""
    check registry.last.kind == rmkCommand
    check registry.last.command.args == @["tmux", "send-keys", "<Enter>"]

  test "a :map command drops the blanks around a command":
    let registry = newRegistry()
    for (rhs, kind) in {
      "save": rmkCommand,
      "save ": rmkCommand,
      "save\n": rmkCommand,
      "save\r": rmkCommand,
      "save\r<Esc>": rmkKeySequence,
      "w ": rmkKeySequence,
    }:
      checkpoint rhs
      check registry.addRuntimeMappingExpanded(Normal, "Q", rhs, exNamesAsKeys = true) ==
        ""
      check registry.last.kind == kind

  test "keys = reads them too":
    let registry = newRegistry()
    check registry.addRuntimeMappingExpanded(Normal, "Q", "<Nop>", form = rfKeys) == ""
    check registry.last.targetKeys.len == 0

suite "parseRhsKeys":
  # Measured in Vim 9.2: the keys `:nnoremap x {rhs}` lists.
  let comma = parseLhs(",", leader = @[])

  proc rhs(s: string): tuple[keys: seq[KeyCombo], error: string] =
    parseRhsKeys(s, comma)

  proc read(spec: string): tuple[keys: seq[KeyCombo], error: string] =
    ## All of `spec` read, no error.
    (parseKeyString(spec), "")

  test "each character is a key, a space and a tab too":
    check rhs(":w<cr>") == read(": w Enter")
    check rhs("a b<Esc>") == read("a Space b Escape")
    check rhs("<Esc>foo  ") == read("Escape f o o Space Space")
    check rhs("a\tb<CR>") == read("a Tab b Enter")
    check rhs("é<CR>") == read("é Enter")

  test "moe's key names are letters":
    check rhs("iEnter C-w<C-w>") == read("i E n t e r Space C - w C-w")

  test "<lt> is a < and a name Vim does not know its letters":
    check rhs("<lt>CR><b>") == read("< C R > < b >")
    check rhs("<<CR>") == read("< Enter")

  test "<leader> is the leader at definition, a lone <Nop> no key":
    check rhs("<leader>q") == read(", q")
    check rhs("<Nop>") == read("")
    check rhs("<nop>") == read("")

  test "<Nop> inside other text is its letters":
    check rhs("a<Nop>b") == read("a < N o p > b")
    check rhs("a<Nop>b<CR>") == read("a < N o p > b Enter")

  test "a name or a modifier in any case":
    check rhs("<C-S>") == rhs("<c-s>")
    check rhs("<c-s>").error == ""
    check rhs("<ESC>") == read("Escape")

  test "a raw CR, LF or ESC is that key, as Vim":
    check rhs(":w\r<Esc>") == read(": w Enter Escape")
    check rhs("ia\nb\e<CR>") == read("i a C-j b Escape Enter")

  test "a raw control character beside a <...> is its Ctrl key":
    check rhs("\x17w<CR>") == read("C-w w Enter")
    check rhs("\x1c\x1f<CR>") == read("C-\\ C-_ Enter")

  test "a raw control character alone is its byte, as a Terminal mapping sends":
    for c in ["\0", "\x16", "\x17", "\e"]:
      checkpoint c.escape
      check rhs(c) == (@[KeyCombo(isSpecial: false, char: c)], "")

  test "without a <...> key it is parseKeyString's notation":
    const Parts = [
      "a", " ", "\t", "\n", "\r", "\e", "\0", "\x16", "\x17", "\x7f", "Escape", "C-w",
      ":w", "<b>", "é", "dd",
    ]
    var differ: seq[string]
    for a in Parts:
      for b in Parts:
        for c in Parts:
          let
            s = a & b & c
            (keys, error) = rhs(s)
          if keys != parseKeyString(s) or (error.len == 0) != (keys.len > 0):
            differ.add s.escape
    check differ.len == 0

  test "a raw Ctrl-V quotes the next character":
    check rhs("a\x16<CR>b") == read("a < C R > b")
    check rhs("a\x16<Cmd>b") == read("a < C m d > b")
    check rhs("a\x16\x16<CR>b") == read("a C-v Enter b")
    check rhs("a\x16\rb<CR>") == read("a Enter b Enter")
    check rhs("\x16é<CR>") == read("é Enter")
    # At the end it is dropped.
    check rhs("<CR>\x16") == read("Enter")

  test "<Nop> with a space around it is refused":
    for s in ["<Nop> ", " <nop>", "<Nop>\t"]:
      check rhs(s).error.startsWith("<Nop> must be the whole right-hand side")

  test "<C-M> is Enter, as a raw CR is":
    check rhs(":w<C-M>") == read(": w Enter")
    check rhs("<c-m><Esc>") == rhs("\r<Esc>")

  test "<C-I> is Tab, as a raw tab is":
    check rhs("a<C-I>") == read("a Tab")
    check rhs("<c-i><CR>") == rhs("\t<CR>")

  test "<C-]> and <C-^> are the keys of their raw characters":
    check rhs("<C-]><C-^><CR>") == rhs("\x1d\x1e<CR>")
    check rhs("<C-]>").error == ""

  test "a raw DEL is itself, as Vim":
    check rhs("a\x7f<CR>").keys[1] == KeyCombo(isSpecial: false, char: "\x7f")

  test "broken UTF-8 is an error":
    for s in ["<CR>\xE9", "\xE3<CR>", "<C-\xE3", "a\xE9"]:
      check rhs(s).error == "Invalid mapping target: not valid UTF-8"

  test "a key Vim reads and moe does not is reported":
    for (rhs, unread) in [
      ("<localleader>a", "<localleader>"),
      ("<SID>a", "<SID>"),
      ("<Cmd>echo 1<CR>", "<Cmd>"),
      ("<Plug>(foo)", "<Plug>"),
      ("a<Insert>", "<Insert>"),
      ("<C-[>", "<C-[>"),
      ("<F13>", "<F13>"),
      ("<Char-65>", "<Char-65>"),
      ("<kEnter>", "<kEnter>"),
      ("<Undo>", "<Undo>"),
      ("<LeftMouse>", "<LeftMouse>"),
      ("<2-LeftMouse>dd", "<2-LeftMouse>"),
      ("<4-RightMouse>", "<4-RightMouse>"),
      ("a<t_kb>b", "<t_kb>"),
      ("<C-t_ku>", "<C-t_ku>"),
    ]:
      checkpoint rhs
      check parseRhsKeys(rhs, comma).error ==
        "Vim's " & unread & " is not read in a right-hand side yet"

  test "only an RHS with a key in <...> is read so":
    for rhs in [":w<CR>", "<leader>w", "<Nop>", "<Cmd>x", "<Insert>", "<Escape>"]:
      checkpoint rhs
      check rhsIsVimNotation(rhs)
    for rhs in [
      "Escape", ":w Enter", "i<b>", "<>", "<silent>", "<C-xy>", "a<", "a<Nop>b", "a\tb",
      ":w\r", "Escape\n", "\x16",
    ]:
      checkpoint rhs
      check not rhsIsVimNotation(rhs)

suite "parseKeyString":
  test "Single character key":
    let keys = parseKeyString("a")
    check keys.len == 1
    check keys[0].isSpecial == false
    check keys[0].char == "a"

  test "Single modifier key":
    let keys = parseKeyString("C-s")
    check keys.len == 1
    check keys[0].isSpecial == false
    check keys[0].char == "s"
    check kmCtrl in keys[0].modifiers

  test "Multi-key sequence":
    let keys = parseKeyString("j j")
    check keys.len == 2
    check keys[0].char == "j"
    check keys[1].char == "j"

  test "Special key":
    let keys = parseKeyString("Escape")
    check keys.len == 1
    check keys[0].isSpecial == true
    check keys[0].special == skEscape

  test "Multi-key with special key":
    let keys = parseKeyString("g g")
    check keys.len == 2
    check keys[0].char == "g"
    check keys[1].char == "g"

  test "Invalid key returns empty":
    let keys = parseKeyString("C-1")
    check keys.len == 0

  test "Empty string returns empty":
    let keys = parseKeyString("")
    check keys.len == 0

  test "Space key":
    let keys = parseKeyString("Space")
    check keys.len == 1
    check keys[0].isSpecial == false
    check keys[0].char == " "

  test "Alt modifier":
    let keys = parseKeyString("M-x")
    check keys.len == 1
    check kmAlt in keys[0].modifiers

  test "Function key":
    let keys = parseKeyString("F1")
    check keys.len == 1
    check keys[0].isSpecial == true
    check keys[0].special == skFunction
    check keys[0].fnNum == 1

  test "Multibyte key is one combo":
    let keys = parseKeyString("\u3042")
    check keys.len == 1
    check keys[0].isSpecial == false
    check keys[0].char == "\u3042"

  test "Concatenated characters keep a multibyte key whole":
    let keys = parseKeyString("r\u3042")
    check keys.len == 2
    check keys[0].char == "r"
    check keys[1].char == "\u3042"

  test "Vim-style concatenated characters (jj)":
    let keys = parseKeyString("jj")
    check keys.len == 2
    check keys[0].char == "j"
    check keys[1].char == "j"

  test "Vim-style concatenated characters (gg)":
    let keys = parseKeyString("gg")
    check keys.len == 2
    check keys[0].char == "g"
    check keys[1].char == "g"

  test "Vim-style mixed characters (gd)":
    let keys = parseKeyString("gd")
    check keys.len == 2
    check keys[0].char == "g"
    check keys[1].char == "d"

  test "Vim-style three characters (abc)":
    let keys = parseKeyString("abc")
    check keys.len == 3
    check keys[0].char == "a"
    check keys[1].char == "b"
    check keys[2].char == "c"

  test "Vim-style concatenated followed by space-separated":
    let keys = parseKeyString("jj Escape")
    check keys.len == 3
    check keys[0].char == "j"
    check keys[1].char == "j"
    check keys[2].isSpecial == true
    check keys[2].special == skEscape

  test "Space-separated then Vim-style concatenated":
    let keys = parseKeyString("C-x jj")
    check keys.len == 3
    check keys[0].char == "x"
    check kmCtrl in keys[0].modifiers
    check keys[1].char == "j"
    check keys[2].char == "j"

  test "Modifier key is not treated as Vim-style":
    # "C-s" contains '-' so should be parsed as modifier, not Vim-style
    let keys = parseKeyString("C-s")
    check keys.len == 1
    check keys[0].char == "s"
    check kmCtrl in keys[0].modifiers

  test "Invalid modifier returns empty":
    # "C-1" is invalid modifier syntax
    let keys = parseKeyString("C-1")
    check keys.len == 0

  test "Uppercase modifier-letter run rejected (CC is typo for C-C)":
    check parseKeyString("CC").len == 0
    check parseKeyString("MM").len == 0
    check parseKeyString("SS").len == 0
    check parseKeyString("CM").len == 0
    check parseKeyString("SC").len == 0
    check parseKeyString("CMS").len == 0

  test "Lowercase Vim-style doubled letters still accepted":
    # "cc" (change line), "mm" (set mark m), "ss" — real Vim mappings.
    check parseKeyString("cc").len == 2
    check parseKeyString("mm").len == 2
    check parseKeyString("ss").len == 2

  test "Vim-style with uppercase non-modifier letter still accepted":
    # "gT" (previous tab), "zM" (foldlevel 0), etc.
    let gT = parseKeyString("gT")
    check gT.len == 2
    check gT[0].char == "g"
    check gT[1].char == "T"

  test "Whitespace only returns empty":
    let keys = parseKeyString("   ")
    check keys.len == 0

  test "Multiple spaces between tokens":
    let keys = parseKeyString("a   b")
    check keys.len == 2
    check keys[0].char == "a"
    check keys[1].char == "b"

  test "Vim-style same as space-separated equivalent":
    let vjj = parseKeyString("jj")
    let sjj = parseKeyString("j j")
    check vjj.len == sjj.len
    check vjj[0] == sjj[0]
    check vjj[1] == sjj[1]

  test "Shift+lowercase letter normalizes to uppercase without Shift (#2597)":
    # Terminals deliver Shift+j as bare 'J' without a Shift modifier, so the
    # parsed form has to match that representation.
    let keys = parseKeyString("S-j")
    check keys.len == 1
    check keys[0].isSpecial == false
    check keys[0].char == "J"
    check kmShift notin keys[0].modifiers

  test "Shift+uppercase letter equals uppercase letter alone (#2597)":
    let sj = parseKeyString("S-J")
    let j = parseKeyString("J")
    check sj.len == 1
    check sj[0] == j[0]

  test "Shift+lowercase equals Shift+uppercase equals uppercase (#2597)":
    let sLower = parseKeyString("S-k")
    let sUpper = parseKeyString("S-K")
    let upper = parseKeyString("K")
    check sLower[0] == sUpper[0]
    check sUpper[0] == upper[0]

suite "keysNotation":
  test "keys are written as Vim's :map lists them":
    for (keys, notation) in {
      "a": "a",
      "j j": "jj",
      "C-s": "<C-S>",
      "C-w x": "<C-W>x",
      "C-S-s": "<C-S>",
      "M-x": "<M-x>",
      "M-X": "<M-X>",
      "M->": "M->",
      "S-j": "J",
      "Space w": "<Space>w",
      "M-Space": "<M-Space>",
      "Space C-Left": "<Space><C-Left>",
      "S-Tab": "<S-Tab>",
      "F5": "<F5>",
      "PageUp": "<PageUp>",
      "Escape Backspace Delete Enter": "<Esc><BS><Del><CR>",
      "\\ w": "\\w",
    }:
      checkpoint keys
      check keysNotation(parseKeyString(keys)) == notation

  test "keys that would read as others when joined are spaced":
    for keys in ["U p", "F 1", "C - w", "C C", ", -", "< a >", "M-> w"]:
      checkpoint keys
      check keysNotation(parseKeyString(keys)) == keys

  test "what it writes reads back as the same keys":
    let keys = [
      "C", "S", "w", "U", "p", "F", "1", "-", "<", ">", "Space", "\\", "l", "t",
      "Enter", "Backspace", "C-w", "C-S-w", "C-M-w", "C-\\", "C-Left", "M->", "M-<",
      "M-Space", "S-Tab", "F5", "\u3042",
    ].mapIt(parseKeyCombo(it).get)
    var bad: seq[string]
    proc add(lhs: seq[KeyCombo]) =
      let notation = keysNotation(lhs)
      if parseLhs(notation, leader = @[]) != lhs:
        bad.add notation

    for a in keys:
      add(@[a])
      for b in keys:
        add(@[a, b])
        for c in keys:
          add(@[a, b, c])
    check bad.len == 0

suite "addRuntimeMapping - key to command":
  test "Map to known command":
    var registry = newKeyBindingRegistry()
    # Register a command so it can be mapped to
    let cmd = Command(
      name: "file.save",
      description: "Save file",
      count: 1,
      kind: ctAction,
      commandId: "file.save",
    )
    registry.registerCommand(cmd)

    let err = registry.addRuntimeMapping(Normal, "C-s", "file.save")
    check err == ""
    check registry.runtimeMappings[Normal].len == 1
    check registry.runtimeMappings[Normal][0].kind == rmkCommand
    check registry.runtimeMappings[Normal][0].command.name == "file.save"

  test "Map S-j to bnext resolves as command, not key sequence (#2597)":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let err = registry.addRuntimeMapping(Normal, "S-j", "bnext")
    check err == ""
    check registry.runtimeMappings[Normal].len == 1
    let m = registry.runtimeMappings[Normal][0]
    check m.kind == rmkCommand
    check m.command.name == "bnext"
    # S-j must normalize to 'J' (no Shift modifier) so it matches actual
    # terminal events for Shift+j.
    check m.triggerKeys.len == 1
    check m.triggerKeys[0].char == "J"
    check kmShift notin m.triggerKeys[0].modifiers

  test "Map J to bprev resolves as command (#2597)":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let err = registry.addRuntimeMapping(Normal, "K", "bprev")
    check err == ""
    let m = registry.runtimeMappings[Normal][^1]
    check m.kind == rmkCommand
    check m.command.name == "bprev"

  test "Map D to bdelete resolves as command (#2597)":
    # Issue #2597 follow-up: `bdelete` must be a registered alias so it stops
    # silently falling through to the Vim concat `b,d,e,l,e,t,e` sequence.
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let err = registry.addRuntimeMapping(Normal, "D", "bdelete")
    check err == ""
    let m = registry.runtimeMappings[Normal][^1]
    check m.kind == rmkCommand
    check m.command.name == "bdelete"

  test "Map Q to q resolves as command (#2597)":
    # Single-letter alias `q` is registered so `Q = "q"` reaches the
    # command-line parser's modified-buffer safety check instead of being
    # recorded as a 1-key sequence target.
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let err = registry.addRuntimeMapping(Normal, "Q", "q")
    check err == ""
    let m = registry.runtimeMappings[Normal][^1]
    check m.kind == rmkCommand
    check m.command.name == "q"

  test "Map F2 to wq resolves as command (#2597)":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    let err = registry.addRuntimeMapping(Normal, "F2", "wq")
    check err == ""
    let m = registry.runtimeMappings[Normal][^1]
    check m.kind == rmkCommand
    check m.command.name == "wq"

  test "Map overwrites existing":
    var registry = newKeyBindingRegistry()
    let cmd1 = Command(
      name: "file.save",
      description: "Save file",
      count: 1,
      kind: ctAction,
      commandId: "file.save",
    )
    let cmd2 = Command(
      name: "file.quit",
      description: "Quit",
      count: 1,
      kind: ctAction,
      commandId: "file.quit",
    )
    registry.registerCommand(cmd1)
    registry.registerCommand(cmd2)

    discard registry.addRuntimeMapping(Normal, "C-s", "file.save")
    discard registry.addRuntimeMapping(Normal, "C-s", "file.quit")
    check registry.runtimeMappings[Normal].len == 1
    check registry.runtimeMappings[Normal][0].command.name == "file.quit"

suite "addRuntimeMapping - Insert mode built-in keys":
  # `handleInsertModeKey` answers C-a / C-p / C-@ before `resolveBuiltin`, so a
  # command mapping on them would register and then never run.
  proc registryWithCommand(): KeyBindingRegistry =
    var registry = newKeyBindingRegistry()
    registry.registerCommand(
      Command(
        name: "insert-backspace",
        description: "Delete the character before the cursor",
        count: 1,
        kind: ctAction,
        commandId: "insert.backspace",
      )
    )
    registry

  test "C-a on a command target is rejected":
    let registry = registryWithCommand()
    let err = registry.addRuntimeMapping(Insert, "C-a", "insert-backspace")
    check err != ""
    check "built-in" in err
    check registry.runtimeMappings.getOrDefault(Insert).len == 0

  test "C-A is rejected case-insensitively":
    let registry = registryWithCommand()
    let err = registry.addRuntimeMapping(Insert, "C-A", "insert-backspace")
    check "built-in" in err
    check registry.runtimeMappings.getOrDefault(Insert).len == 0

  test "C-p on a command target is rejected":
    # Regression: C-p became a completion trigger ahead of resolveBuiltin, so a
    # command mapping on it would be shadowed at dispatch instead of running.
    let registry = registryWithCommand()
    let err = registry.addRuntimeMapping(Insert, "C-p", "insert-backspace")
    check "built-in" in err
    check registry.runtimeMappings.getOrDefault(Insert).len == 0

  test "C-Space is rejected before the built-in guard":
    # C-@ arrives as Ctrl-Space, but `parseKeyString` cannot express it, so the
    # rejection happens at parse time, not in insertBuiltinKeyError.
    let registry = registryWithCommand()
    let err = registry.addRuntimeMapping(Insert, "C-Space", "insert-backspace")
    check "Invalid key" in err
    check registry.runtimeMappings.getOrDefault(Insert).len == 0

  test "setRuntimeCommandMapping rejects C-a and C-p":
    let registry = registryWithCommand()
    let cmd = registry.commandRegistry["insert-backspace"]
    check registry.setRuntimeCommandMapping(Insert, "C-a", "insert-backspace", cmd) != ""
    check registry.setRuntimeCommandMapping(Insert, "C-p", "insert-backspace", cmd) != ""
    check registry.runtimeMappings.getOrDefault(Insert).len == 0

  test "A multi-key trigger starting with a built-in key is rejected too":
    # The built-in answers the first key, so the whole sequence is unreachable.
    let registry = registryWithCommand()
    check registry.addRuntimeMapping(Insert, "C-a x", "insert-backspace") != ""
    check registry.addRuntimeMapping(Insert, "C-p x", "insert-backspace") != ""
    check registry.runtimeMappings.getOrDefault(Insert).len == 0

  test "A multi-key trigger with a built-in key after the first key is rejected":
    # `handleInsertModeKey` answers C-a / C-p before `resolveBuiltin` without
    # consulting the pending built-in sequence, so `j C-a` would register and
    # then never dispatch, leaving `j` in `sequenceState.keys`.
    let registry = registryWithCommand()
    let errA = registry.addRuntimeMapping(Insert, "j C-a", "insert-backspace")
    check "built-in" in errA
    let errP = registry.addRuntimeMapping(Insert, "j C-p", "insert-backspace")
    check "built-in" in errP
    check registry.runtimeMappings.getOrDefault(Insert).len == 0

  test "Built-in key check is case-insensitive after the first key":
    let registry = registryWithCommand()
    check "built-in" in registry.addRuntimeMapping(Insert, "j C-A", "insert-backspace")
    check "built-in" in registry.addRuntimeMapping(Insert, "j C-P", "insert-backspace")
    check registry.runtimeMappings.getOrDefault(Insert).len == 0

  test "setRuntimeCommandMapping rejects a built-in key after the first key":
    let registry = registryWithCommand()
    let cmd = registry.commandRegistry["insert-backspace"]
    check registry.setRuntimeCommandMapping(Insert, "j C-a", "insert-backspace", cmd) !=
      ""
    check registry.setRuntimeCommandMapping(Insert, "j C-p", "insert-backspace", cmd) !=
      ""
    check registry.runtimeMappings.getOrDefault(Insert).len == 0

  test "Other keys and other modes stay remappable":
    let registry = registryWithCommand()
    check registry.addRuntimeMapping(Insert, "C-y", "insert-backspace") == ""
    check registry.addRuntimeMapping(Normal, "C-a", "insert-backspace") == ""
    check registry.addRuntimeMapping(Normal, "C-p", "insert-backspace") == ""
    check registry.runtimeMappings.getOrDefault(Insert).len == 1
    check registry.runtimeMappings.getOrDefault(Normal).len == 2

  test "Non-builtin second position stays remappable":
    let registry = registryWithCommand()
    check registry.addRuntimeMapping(Insert, "j C-y", "insert-backspace") == ""
    check registry.runtimeMappings.getOrDefault(Insert).len == 1

  test "Built-in second position stays remappable outside Insert mode":
    let registry = registryWithCommand()
    check registry.addRuntimeMapping(Normal, "j C-a", "insert-backspace") == ""
    check registry.addRuntimeMapping(Normal, "j C-p", "insert-backspace") == ""
    check registry.runtimeMappings.getOrDefault(Normal).len == 2

  test "A key sequence target on C-a / C-p is still accepted":
    # rmkKeySequence mappings are routed by the KeyRouter before the Insert
    # mode dispatcher runs, so only the command targets were shadowed.
    var registry = newKeyBindingRegistry()
    check registry.addRuntimeMapping(Insert, "C-a", "Escape") == ""
    check registry.addRuntimeMapping(Insert, "C-p", "Escape") == ""
    check registry.runtimeMappings[Insert][^1].kind == rmkKeySequence

suite "addRuntimeMapping - key to key sequence":
  test "Map key to Escape":
    var registry = newKeyBindingRegistry()
    let err = registry.addRuntimeMapping(Insert, "j j", "Escape")
    check err == ""
    check registry.runtimeMappings[Insert].len == 1
    check registry.runtimeMappings[Insert][0].kind == rmkKeySequence
    check registry.runtimeMappings[Insert][0].targetKeys.len == 1

  test "Map Vim-style jj to Escape":
    var registry = newKeyBindingRegistry()
    let err = registry.addRuntimeMapping(Insert, "jj", "Escape")
    check err == ""
    check registry.runtimeMappings[Insert].len == 1
    check registry.runtimeMappings[Insert][0].kind == rmkKeySequence
    check registry.runtimeMappings[Insert][0].triggerKeys.len == 2
    check registry.runtimeMappings[Insert][0].targetKeys.len == 1

  test "Map single key to key sequence":
    var registry = newKeyBindingRegistry()
    let err = registry.addRuntimeMapping(Normal, "C-a", "g g")
    check err == ""
    check registry.runtimeMappings[Normal].len == 1
    check registry.runtimeMappings[Normal][0].kind == rmkKeySequence
    check registry.runtimeMappings[Normal][0].targetKeys.len == 2

  test "Map to multi-key RHS":
    var registry = newKeyBindingRegistry()
    let err = registry.addRuntimeMapping(Normal, "C-a", "d d")
    check err == ""
    check registry.runtimeMappings[Normal][0].targetKeys.len == 2

  test "Mapping in different modes are independent":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "C-a", "Escape")
    discard registry.addRuntimeMapping(Insert, "C-a", "Enter")
    check registry.runtimeMappings[Normal].len == 1
    check registry.runtimeMappings[Insert].len == 1
    check registry.runtimeMappings[Normal][0].targetStr == "Escape"
    check registry.runtimeMappings[Insert][0].targetStr == "Enter"

  test "Invalid LHS returns error":
    var registry = newKeyBindingRegistry()
    let err = registry.addRuntimeMapping(Normal, "C-1", "Escape")
    check err.len > 0
    check "Invalid key" in err

  test "Invalid RHS returns error":
    var registry = newKeyBindingRegistry()
    let err = registry.addRuntimeMapping(Normal, "C-s", "C-1")
    check err.len > 0
    check "Invalid mapping target" in err

  test "an RHS with Vim's <...> keys is read as Vim reads it":
    var registry = newKeyBindingRegistry()
    registry.setLeader(",")
    check registry.addRuntimeMapping(Normal, "Q", "a b<Esc>") == ""
    check registry.runtimeMappings[Normal][^1].targetKeys ==
      parseKeyString("a Space b Escape")
    check registry.addRuntimeMapping(Normal, "Q", "<leader>w") == ""
    check registry.runtimeMappings[Normal][^1].targetKeys == parseKeyString(", w")

  test "<Nop> maps to no keys":
    var registry = newKeyBindingRegistry()
    check registry.addRuntimeMapping(Normal, "Space", "<Nop>") == ""
    check registry.runtimeMappings[Normal][^1].kind == rmkKeySequence
    check registry.runtimeMappings[Normal][^1].targetKeys.len == 0

  test "a key Vim reads and moe does not is an error, not text":
    var registry = newKeyBindingRegistry()
    for rhs in ["<Cmd>w<CR>", "<Plug>(foo)", "i<Insert>", "<localleader>a", "<F13>"]:
      checkpoint rhs
      let err = registry.addRuntimeMapping(Normal, "Q", rhs)
      check "is not read in a right-hand side" in err
    check registry.getAllRuntimeMappings(Normal).len == 0

  test "a <...> that names no key in an RHS stays text":
    var registry = newKeyBindingRegistry()
    for rhs in ["i<b>", "i<div>", "<>"]:
      checkpoint rhs
      check registry.addRuntimeMapping(Normal, "Q", rhs) == ""
      check registry.runtimeMappings[Normal][^1].targetKeys == parseKeyString(rhs)

  test "Empty LHS returns error":
    var registry = newKeyBindingRegistry()
    let err = registry.addRuntimeMapping(Normal, "", "Escape")
    check err.len > 0
    check "Invalid key" in err

  test "Empty RHS returns error":
    var registry = newKeyBindingRegistry()
    let err = registry.addRuntimeMapping(Normal, "C-a", "")
    check err.len > 0
    check "Invalid mapping target" in err

suite "removeRuntimeMapping":
  test "Remove existing mapping":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "C-a", "g g")
    check registry.runtimeMappings[Normal].len == 1

    let err = registry.removeRuntimeMapping(Normal, "C-a")
    check err == ""
    check registry.runtimeMappings[Normal].len == 0

  test "keys separated by a tab remove the mapping":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "g d", "w")
    check registry.removeRuntimeMapping(Normal, "g\td") == ""
    check registry.getAllRuntimeMappings(Normal).len == 0

  test "Remove non-existing mapping returns error":
    var registry = newKeyBindingRegistry()
    let err = registry.removeRuntimeMapping(Normal, "C-a")
    check err.len > 0
    check "No mapping found" in err

  test "Remove command mapping also unbinds":
    var registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "file.save",
      description: "Save file",
      count: 1,
      kind: ctAction,
      commandId: "file.save",
    )
    registry.registerCommand(cmd)
    discard registry.addRuntimeMapping(Normal, "C-s", "file.save")
    check registry.runtimeMappings[Normal].len == 1

    let err = registry.removeRuntimeMapping(Normal, "C-s")
    check err == ""
    check registry.runtimeMappings[Normal].len == 0

  test "Remove invalid LHS returns error":
    var registry = newKeyBindingRegistry()
    let err = registry.removeRuntimeMapping(Normal, "C-1")
    check err.len > 0
    check "Invalid key" in err

  test "Remove only affects specified mode":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "C-a", "Escape")
    discard registry.addRuntimeMapping(Insert, "C-a", "Escape")

    let err = registry.removeRuntimeMapping(Normal, "C-a")
    check err == ""
    check registry.runtimeMappings[Normal].len == 0
    check registry.runtimeMappings[Insert].len == 1

  test "Remove Vim-style mapping":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Insert, "jj", "Escape")
    check registry.runtimeMappings[Insert].len == 1

    let err = registry.removeRuntimeMapping(Insert, "jj")
    check err == ""
    check registry.runtimeMappings[Insert].len == 0

  test "Remove one mapping leaves others intact":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "C-a", "Escape")
    discard registry.addRuntimeMapping(Normal, "C-b", "Enter")
    check registry.runtimeMappings[Normal].len == 2

    discard registry.removeRuntimeMapping(Normal, "C-a")
    check registry.runtimeMappings[Normal].len == 1
    check registry.runtimeMappings[Normal][0].triggerKeys == parseKeyString("C-b")

suite "clearRuntimeMappings":
  test "Clear all mappings for mode":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "C-a", "g g")
    discard registry.addRuntimeMapping(Normal, "C-b", "Escape")
    check registry.runtimeMappings[Normal].len == 2

    registry.clearRuntimeMappings(Normal)
    check registry.runtimeMappings[Normal].len == 0

  test "Clear empty mode":
    var registry = newKeyBindingRegistry()
    registry.clearRuntimeMappings(Normal) # Should not raise

  test "Clear one mode does not affect another":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "C-a", "Escape")
    discard registry.addRuntimeMapping(Insert, "C-b", "Escape")

    registry.clearRuntimeMappings(Normal)
    check registry.runtimeMappings[Normal].len == 0
    check registry.runtimeMappings[Insert].len == 1

suite "Two-layer default restoration":
  test "removeRuntimeMapping restores the built-in single-key binding":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let xKey = KeyCombo(isSpecial: false, char: "x", modifiers: {})
    # Built-in default: x -> delete-char
    let original = registry.findSingleBinding(Normal, xKey)
    check original.isSome
    check original.get.name == "delete-char"

    # User override shadows the default
    let cmd = Command(
      name: "test.cmd", description: "", count: 1, kind: ctAction, commandId: "test.cmd"
    )
    registry.registerCommand(cmd)
    discard registry.addRuntimeMapping(Normal, "x", "test.cmd")
    check registry.findSingleBinding(Normal, xKey).get.name == "test.cmd"

    # Removing the mapping falls back to the built-in default
    discard registry.removeRuntimeMapping(Normal, "x")
    let restored = registry.findSingleBinding(Normal, xKey)
    check restored.isSome
    check restored.get.name == "delete-char"

  test "overwriting a command mapping with a key sequence purges the stale binding":
    # Regression: the rmkKeySequence branch of addRuntimeMapping must rebuild so
    # an earlier rmkCommand binding for the same trigger does not linger in
    # bindings/sequences (it would surface during :noremap replay, when the
    # KeyRouter precheck is skipped).
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let cmd = Command(
      name: "test.cmd", description: "", count: 1, kind: ctAction, commandId: "test.cmd"
    )
    registry.registerCommand(cmd)
    let xKey = KeyCombo(isSpecial: false, char: "x", modifiers: {})

    # 1) command mapping binds x -> test.cmd
    discard registry.addRuntimeMapping(Normal, "x", "test.cmd")
    check registry.findSingleBinding(Normal, xKey).get.name == "test.cmd"

    # 2) overwrite with a key-sequence mapping (rhs is not a command name)
    discard registry.addRuntimeMapping(Normal, "x", "j")
    check registry.runtimeMappings[Normal][^1].kind == rmkKeySequence
    # The stale command binding must be gone; the built-in default is restored in
    # bindings (the key sequence dispatches via the KeyRouter, not findBinding).
    check registry.findSingleBinding(Normal, xKey).get.name == "delete-char"

  test "clearRuntimeMappings restores all built-ins and keeps built-in sequences":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let gKey = KeyCombo(isSpecial: false, char: "g", modifiers: {})
    let xKey = KeyCombo(isSpecial: false, char: "x", modifiers: {})

    # Built-in sequence: g g -> goto-first-line
    discard registry.processKey(Normal, gKey)
    let gg = registry.processKey(Normal, gKey)
    check gg.isSome
    check gg.get.name == "goto-first-line"

    let cmd = Command(
      name: "test.cmd", description: "", count: 1, kind: ctAction, commandId: "test.cmd"
    )
    registry.registerCommand(cmd)
    discard registry.addRuntimeMapping(Normal, "x", "test.cmd")
    check registry.findSingleBinding(Normal, xKey).get.name == "test.cmd"

    registry.clearRuntimeMappings(Normal)

    # Single-key default restored
    check registry.findSingleBinding(Normal, xKey).get.name == "delete-char"
    # Built-in sequence still resolves (mode was not wiped)
    discard registry.processKey(Normal, gKey)
    let gg2 = registry.processKey(Normal, gKey)
    check gg2.isSome
    check gg2.get.name == "goto-first-line"

suite "listRuntimeMappings":
  test "List mappings":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "C-a", "g g")
    discard registry.addRuntimeMapping(Normal, "C-b", "Escape")

    let listings = registry.listRuntimeMappings(Normal)
    check listings.len == 2
    check "<C-A> -> gg" in listings
    check "<C-B> -> <Esc>" in listings

  test "raw control characters show as their keys, or as ^X":
    var registry = newKeyBindingRegistry()
    check registry.addRuntimeMapping(Normal, "x", ":w\r<Esc>") == ""
    check registry.addRuntimeMapping(Normal, "y", "\x17\0") == ""
    check registry.addRuntimeMapping(Normal, "z", "a\x7f<CR>") == ""
    check registry.listRuntimeMappings(Normal) ==
      @["x -> :w<CR><Esc>", "y -> ^W^@", "z -> a^?<CR>"]

  test "the keys show as they were read, however they were written":
    for (rhs, shown) in {
      "a\x16<CR>b": "a<lt>CR>b",
      "a<lt>CR>b": "a<lt>CR>b",
      "a<b>": "a<b>",
      "\x16\x16<CR>": "<C-V><CR>",
      "a b<Esc>": "a<Space>b<Esc>",
      "<leader>q": "\\q",
      "E n t e r": "E n t e r",
      "C-s Enter": "<C-S><CR>",
      "a<M->>": "a<M->>",
      "<Nop>": "<Nop>",
    }:
      checkpoint rhs
      var registry = newKeyBindingRegistry()
      check registry.addRuntimeMapping(Normal, "x", rhs) == ""
      check registry.listRuntimeMappings(Normal) == @["x -> " & shown]
      let keys = registry.getAllRuntimeMappings(Normal)[0].targetKeys
      check parseRhsKeys(shown, @[]) == (keys, "")

  test "Empty mode returns empty list":
    var registry = newKeyBindingRegistry()
    let listings = registry.listRuntimeMappings(Normal)
    check listings.len == 0

  test "List Vim-style mapping":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Insert, "jj", "Escape")
    let listings = registry.listRuntimeMappings(Insert)
    check listings.len == 1
    check "jj -> <Esc>" in listings

  test "List does not include other modes":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "C-a", "Escape")
    discard registry.addRuntimeMapping(Insert, "C-b", "Enter")
    let normalList = registry.listRuntimeMappings(Normal)
    let insertList = registry.listRuntimeMappings(Insert)
    check normalList.len == 1
    check insertList.len == 1
    check "<C-A> -> <Esc>" in normalList
    check "<C-B> -> <CR>" in insertList

  test "Prefix filter keeps only lhs that start with the prefix":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "<leader>ab", "Escape")
    discard registry.addRuntimeMapping(Normal, "<leader>ac", "Escape")
    discard registry.addRuntimeMapping(Normal, "C-b", "Escape")

    let filtered = registry.listRuntimeMappings(Normal, "<leader>a")
    check filtered.len == 2
    check "\\ab -> <Esc>" in filtered
    check "\\ac -> <Esc>" in filtered

    let miss = registry.listRuntimeMappings(Normal, "zz")
    check miss.len == 0

  test "Prefix filter compares keys, not how they are written":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "C-s", "Escape")
    for prefix in ["C-s", "C-S", "<C-s>"]:
      checkpoint prefix
      check registry.listRuntimeMappings(Normal, prefix) == @["<C-S> -> <Esc>"]
    for prefix in ["C", "<C", "<laeder>"]:
      checkpoint prefix
      check registry.listRuntimeMappings(Normal, prefix).len == 0

  test "modified special keys are told apart":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(Normal, "<leader><C-Left>", "Escape")
    discard registry.addRuntimeMapping(Normal, "<leader><Left>", "Enter")
    check registry.listRuntimeMappings(Normal) ==
      @["\\<C-Left> -> <Esc>", "\\<Left> -> <CR>"]

suite "getRuntimeKeySeqMappings":
  test "Returns only key-sequence mappings":
    var registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "test.cmd",
      description: "Test",
      count: 1,
      kind: ctAction,
      commandId: "test.cmd",
    )
    registry.registerCommand(cmd)
    discard registry.addRuntimeMapping(Normal, "C-a", "test.cmd")
    discard registry.addRuntimeMapping(Normal, "C-b", "Escape")

    let keySeqMappings = registry.getRuntimeKeySeqMappings(Normal)
    check keySeqMappings.len == 1
    check keySeqMappings[0].triggerKeys == parseKeyString("C-b")

  test "Returns empty for mode with no mappings":
    var registry = newKeyBindingRegistry()
    let mappings = registry.getRuntimeKeySeqMappings(Normal)
    check mappings.len == 0

suite "Command mode command parsing - map commands":
  setup:
    let parser = newCommandLineParser()
    let config = newCommandConfig()
    config.loadDefaultConfig()
    config.applyToParser(parser)

  test "Parse :nmap C-s file.save":
    let result = parser.parseAndExecute(":nmap C-s file.save")
    check result.kind == claNmap
    check result.mapLhs == "C-s"
    check result.mapRhs == "file.save"

  test "a raw control character starts or is the RHS":
    for rhs in ["\x0c", "\rdd", "\x0b\x0c", "dd\r"]:
      checkpoint rhs.escape
      let result = parser.parseAndExecute(":nnoremap x \t" & rhs)
      check result.kind == claNmap
      check result.mapLhs == "x"
      check result.mapRhs == rhs

  test "blanks after the LHS alone still list":
    let result = parser.parseAndExecute(":nmap x  ")
    check result.kind == claNmap
    check result.mapLhs == "x"
    check result.mapRhs == ""

  test "Parse :imap j j Escape":
    let result = parser.parseAndExecute(":imap j j Escape")
    check result.kind == claImap
    check result.mapLhs == "j"
    check result.mapRhs == "j Escape"

  test "Parse :map C-s file.save":
    let result = parser.parseAndExecute(":map C-s file.save")
    check result.kind == claMap
    check result.mapLhs == "C-s"
    check result.mapRhs == "file.save"
    check result.noremap == false

  test "Parse :vmap d visual.delete":
    let result = parser.parseAndExecute(":vmap d visual.delete")
    check result.kind == claVmap
    check result.mapLhs == "d"
    check result.mapRhs == "visual.delete"

  test "Parse :noremap C-s file.save (folds to claMap, noremap=true)":
    let result = parser.parseAndExecute(":noremap C-s file.save")
    check result.kind == claMap
    check result.mapLhs == "C-s"
    check result.noremap == true

  test "Parse :nnoremap C-s file.save (folds to claNmap, noremap=true)":
    let result = parser.parseAndExecute(":nnoremap C-s file.save")
    check result.kind == claNmap
    check result.mapLhs == "C-s"
    check result.noremap == true

  test "Parse :nmap without args returns list request":
    let result = parser.parseAndExecute(":nmap")
    check result.kind == claNmap
    check result.mapLhs == ""
    check result.mapRhs == ""

  test "Parse :map without args returns list request":
    let result = parser.parseAndExecute(":map")
    check result.kind == claMap
    check result.mapLhs == ""
    check result.mapRhs == ""

  test "Parse :imap without args returns list request":
    let result = parser.parseAndExecute(":imap")
    check result.kind == claImap
    check result.mapLhs == ""
    check result.mapRhs == ""

  test "Parse :vmap without args returns list request":
    let result = parser.parseAndExecute(":vmap")
    check result.kind == claVmap
    check result.mapLhs == ""
    check result.mapRhs == ""

  test "Parse :rmap without args returns list request":
    let result = parser.parseAndExecute(":rmap")
    check result.kind == claRmap
    check result.mapLhs == ""
    check result.mapRhs == ""

  test "Parse :nmap with only LHS returns prefix list request":
    let result = parser.parseAndExecute(":nmap C-s")
    check result.kind == claNmap
    check result.mapLhs == "C-s"
    check result.mapRhs == ""

  test "Parse :rmap C-a Escape":
    let result = parser.parseAndExecute(":rmap C-a Escape")
    check result.kind == claRmap
    check result.mapLhs == "C-a"
    check result.mapRhs == "Escape"

  test "Parse :imap jj Escape (Vim-style LHS)":
    let result = parser.parseAndExecute(":imap jj Escape")
    check result.kind == claImap
    check result.mapLhs == "jj"
    check result.mapRhs == "Escape"

  test "Parse :nmap with multi-key RHS":
    let result = parser.parseAndExecute(":nmap C-a d d")
    check result.kind == claNmap
    check result.mapLhs == "C-a"
    check result.mapRhs == "d d"

  test "Parse :inoremap (folds to claImap, noremap=true)":
    let result = parser.parseAndExecute(":inoremap jj Escape")
    check result.kind == claImap
    check result.mapLhs == "jj"
    check result.mapRhs == "Escape"
    check result.noremap == true

  test "Parse :vnoremap (folds to claVmap, noremap=true)":
    let result = parser.parseAndExecute(":vnoremap d Escape")
    check result.kind == claVmap
    check result.mapLhs == "d"
    check result.mapRhs == "Escape"
    check result.noremap == true

  test "Parse :nmap preserves tab inside RHS":
    let result = parser.parseAndExecute(":nmap C-a foo\tbar")
    check result.kind == claNmap
    check result.mapLhs == "C-a"
    check result.mapRhs == "foo\tbar"

  test "Parse :nmap preserves multiple tabs and spaces inside RHS":
    let result = parser.parseAndExecute(":nmap C-a a\t\tb  c")
    check result.kind == claNmap
    check result.mapLhs == "C-a"
    check result.mapRhs == "a\t\tb  c"

suite "Command mode command parsing - unmap commands":
  setup:
    let parser = newCommandLineParser()
    let config = newCommandConfig()
    config.loadDefaultConfig()
    config.applyToParser(parser)

  test "Parse :nunmap C-s":
    let result = parser.parseAndExecute(":nunmap C-s")
    check result.kind == claNunmap
    check result.unmapLhs == "C-s"

  test "Parse :nunmap with spaced keys":
    check parser.parseAndExecute(":nunmap g d ").unmapLhs == "g d"

  test "Parse :unmap C-s":
    let result = parser.parseAndExecute(":unmap C-s")
    check result.kind == claUnmap
    check result.unmapLhs == "C-s"

  test "Parse :nunmap without args returns error":
    let result = parser.parseAndExecute(":nunmap")
    check result.kind == claUnknown
    check "Usage" in result.errorMessage

  test "Parse :iunmap C-a":
    let result = parser.parseAndExecute(":iunmap C-a")
    check result.kind == claIunmap
    check result.unmapLhs == "C-a"

  test "Parse :vunmap d":
    let result = parser.parseAndExecute(":vunmap d")
    check result.kind == claVunmap
    check result.unmapLhs == "d"

  test "Parse :runmap C-a":
    let result = parser.parseAndExecute(":runmap C-a")
    check result.kind == claRunmap
    check result.unmapLhs == "C-a"

suite "Command mode command parsing - mapclear commands":
  setup:
    let parser = newCommandLineParser()
    let config = newCommandConfig()
    config.loadDefaultConfig()
    config.applyToParser(parser)

  test "Parse :nmapclear":
    let result = parser.parseAndExecute(":nmapclear")
    check result.kind == claNmapclear

  test "Parse :mapclear":
    let result = parser.parseAndExecute(":mapclear")
    check result.kind == claMapclear

  test "Parse :imapclear":
    let result = parser.parseAndExecute(":imapclear")
    check result.kind == claImapclear

  test "Parse :vmapclear":
    let result = parser.parseAndExecute(":vmapclear")
    check result.kind == claVmapclear

  test "Parse :rmapclear":
    let result = parser.parseAndExecute(":rmapclear")
    check result.kind == claRmapclear

suite "CommandModeHandler - map commands":
  setup:
    let parser = newCommandLineParser()
    let config = newCommandConfig()
    config.loadDefaultConfig()
    config.applyToParser(parser)
    let commandRegistry = newCommandRegistry()
    let handler = newCommandModeHandler(parser, config, commandRegistry)

  test "handleCommandModeInput :nmap returns hrMapAdd":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":nmap C-s file.save")
    check result.kind == hrMapAdd
    check result.mapAddLhs == "C-s"
    check result.mapAddRhs == "file.save"
    check EditorMode.Normal in result.mapAddModes
    check result.mapAddModes.len == 1
    check result.mapAddNoremap == false

  test "handleCommandModeInput :nnoremap returns hrMapAdd with noremap=true":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":nnoremap C-s file.save")
    check result.kind == hrMapAdd
    check EditorMode.Normal in result.mapAddModes
    check result.mapAddNoremap == true

  test "handleCommandModeInput :imap returns hrMapAdd for Insert":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":imap j Escape")
    check result.kind == hrMapAdd
    check EditorMode.Insert in result.mapAddModes

  test "handleCommandModeInput :vmap returns hrMapAdd for Visual modes":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":vmap d visual.delete")
    check result.kind == hrMapAdd
    check EditorMode.Visual in result.mapAddModes
    check EditorMode.VisualBlock in result.mapAddModes
    check EditorMode.VisualLine in result.mapAddModes

  test "handleCommandModeInput :map returns hrMapAdd for all modes":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":map C-s file.save")
    check result.kind == hrMapAdd
    check result.mapAddModes.len == AllEditModes.len

  test "handleCommandModeInput :nunmap returns hrMapRemove":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":nunmap C-s")
    check result.kind == hrMapRemove
    check result.mapRemoveLhs == "C-s"
    check EditorMode.Normal in result.mapRemoveModes

  test "handleCommandModeInput :nmapclear returns hrMapClear":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":nmapclear")
    check result.kind == hrMapClear
    check EditorMode.Normal in result.mapClearModes

  test "handleCommandModeInput :rmap returns hrMapAdd for Replace":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":rmap C-a Escape")
    check result.kind == hrMapAdd
    check EditorMode.Replace in result.mapAddModes
    check result.mapAddModes.len == 1

  test "handleCommandModeInput :unmap returns hrMapRemove for all modes":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":unmap C-s")
    check result.kind == hrMapRemove
    check result.mapRemoveLhs == "C-s"
    check result.mapRemoveModes.len == AllEditModes.len

  test "handleCommandModeInput :iunmap returns hrMapRemove for Insert":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":iunmap C-a")
    check result.kind == hrMapRemove
    check EditorMode.Insert in result.mapRemoveModes
    check result.mapRemoveModes.len == 1

  test "handleCommandModeInput :vunmap returns hrMapRemove for Visual modes":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":vunmap d")
    check result.kind == hrMapRemove
    check EditorMode.Visual in result.mapRemoveModes
    check EditorMode.VisualBlock in result.mapRemoveModes
    check EditorMode.VisualLine in result.mapRemoveModes

  test "handleCommandModeInput :mapclear returns hrMapClear for all modes":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":mapclear")
    check result.kind == hrMapClear
    check result.mapClearModes.len == AllEditModes.len

  test "handleCommandModeInput :imapclear returns hrMapClear for Insert":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":imapclear")
    check result.kind == hrMapClear
    check EditorMode.Insert in result.mapClearModes
    check result.mapClearModes.len == 1

  test "handleCommandModeInput :imap jj Escape (Vim-style)":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":imap jj Escape")
    check result.kind == hrMapAdd
    check result.mapAddLhs == "jj"
    check result.mapAddRhs == "Escape"
    check EditorMode.Insert in result.mapAddModes

# --- Integration test helpers ---

proc createTestState(mode: EditorMode = EditorMode.Normal): EditorState =
  result = EditorState(
    activeWindow: EditorWindow(
      cursor: BufferPosition(line: 0, column: 0),
      mode: mode,
      previousMode: EditorMode.Normal,
    ),
    config: newEditorConfig(),
    pendingInput: PendingInputState(
      macroState: MacroState(
        registers: initTable[char, seq[string]](),
        lastRegister: none(char),
        playbackDepth: 0,
      )
    ),
    registers: initRegisters(),
  )

proc createTestViewport(): ViewPort =
  ViewPort(topLine: 0, leftCell: 0, height: 24, width: 80)

proc createTestManager(): HandlerManager =
  let keyBindingRegistry = newKeyBindingRegistry()
  keyBindingRegistry.setupDefaultBindings()

  let commandRegistry = newCommandRegistry()
  commandRegistry.registerBuiltinCommands()

  let motionController = MotionController()

  let normalHandler = NormalModeHandler(
    keyBindingRegistry: keyBindingRegistry,
    commandRegistry: commandRegistry,
    motionController: motionController,
  )

  let insertHandler =
    newInsertModeHandler(keyBindingRegistry, motionController, commandRegistry)

  let visualHandler = VisualModeHandler(
    keyBindingRegistry: keyBindingRegistry,
    commandRegistry: commandRegistry,
    motionController: motionController,
  )

  let replaceHandler = ReplaceModeHandler(keyBindingRegistry: keyBindingRegistry)

  HandlerManager(
    keyBindingRegistry: keyBindingRegistry,
    commandRegistry: commandRegistry,
    motionController: motionController,
    normalHandler: normalHandler,
    insertHandler: insertHandler,
    visualHandler: visualHandler,
    replaceHandler: replaceHandler,
  )

# --- Integration tests ---

suite "Integration - handleKeyCombo with runtime key-seq mapping":
  test "Multi-key mapping accumulates then triggers":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # Map j j → Escape in Insert mode
    let err = manager.keyBindingRegistry.addRuntimeMapping(Insert, "j j", "Escape")
    check err == ""

    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    # First 'j' should be accumulated (waiting for more keys)
    let j1 = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    let r1 = manager.runKeyCombo(editor, j1)
    check r1.kind == hrHandled
    check editor.keyRouter.held == 1

    # Second 'j' should trigger the mapping (Escape → Normal mode)
    let j2 = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    let r2 = manager.runKeyCombo(editor, j2)
    check r2.kind == hrHandled
    # Accumulator should be cleared after match
    check editor.keyRouter.held == 0

  test "Non-matching key after accumulation flushes":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # Map j j → Escape in Insert mode
    let err = manager.keyBindingRegistry.addRuntimeMapping(Insert, "j j", "Escape")
    check err == ""

    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    # First 'j' accumulates
    let j1 = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    let r1 = manager.runKeyCombo(editor, j1)
    check r1.kind == hrHandled

    # 'k' does not match 'j j' → flush 'j' and process 'k' normally
    let k = KeyCombo(isSpecial: false, char: "k", modifiers: {})
    discard manager.runKeyCombo(editor, k)
    # Accumulator should be cleared after flush
    check editor.keyRouter.held == 0

  test "No mappings registered passes through immediately":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # No runtime mappings registered. 'a' should pass through normally.
    let a = KeyCombo(isSpecial: false, char: "a", modifiers: {})
    let r = manager.runKeyCombo(
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager), a
    )
    # Should be handled by insert mode handler, not blocked by mapping precheck
    check r.kind == hrHandled

  test "Single-key mapping in Insert mode triggers":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # Map C-a → Escape in Insert mode
    let err = manager.keyBindingRegistry.addRuntimeMapping(Insert, "C-a", "Escape")
    check err == ""

    # Pressing C-a should be consumed by the mapping and Escape replayed
    let keyCombo = KeyCombo(isSpecial: false, char: "a", modifiers: {kmCtrl})
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)
    let r = manager.runKeyCombo(editor, keyCombo)
    check r.kind == hrHandled
    # Accumulator should be cleared
    check editor.keyRouter.held == 0

suite "Integration - noremap verification":
  test "Mapping A→B does not recursively expand B→C":
    ## Register two key-seq mappings in Insert mode:
    ##   C-a → C-b, C-b → Escape
    ## Pressing C-a should replay C-b literally (as if typed),
    ## but since the replayed keys run unmapped,
    ## C-b should NOT be expanded to Escape.
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # Map C-a → C-b (key sequence) in Insert mode
    let err1 = manager.keyBindingRegistry.addRuntimeMapping(Insert, "C-a", "C-b")
    check err1 == ""

    # Map C-b → Escape (key sequence) in Insert mode
    let err2 = manager.keyBindingRegistry.addRuntimeMapping(Insert, "C-b", "Escape")
    check err2 == ""

    # Press C-a: should expand to C-b only, NOT further to Escape
    let keyA = KeyCombo(isSpecial: false, char: "a", modifiers: {kmCtrl})
    let r = manager.runKeyCombo(
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager),
      keyA,
    )
    check r.kind == hrHandled
    # If C-b were recursively expanded to Escape, mode would have switched to Normal.
    # Since noremap prevents that, we should still be in Insert mode.
    check state.mode == EditorMode.Insert

  test "a key run with remap = false skips the mapping precheck":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # Register a mapping in Insert mode
    let err = manager.keyBindingRegistry.addRuntimeMapping(Insert, "C-a", "Escape")
    check err == ""

    let keyA = KeyCombo(isSpecial: false, char: "a", modifiers: {kmCtrl})
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)
    discard manager.runKeyCombo(editor, keyA, remap = false)
    # The key should have been processed normally (not consumed by mapping)
    check state.mode == EditorMode.Insert
    check editor.keyRouter.held == 0

  test "Mapping does not expand in wrong mode":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # Map C-a → Escape only in Normal mode (not Insert)
    let err = manager.keyBindingRegistry.addRuntimeMapping(Normal, "C-a", "Escape")
    check err == ""

    # Press C-a in Insert mode: should NOT trigger the Normal mapping
    let keyA = KeyCombo(isSpecial: false, char: "a", modifiers: {kmCtrl})
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)
    discard manager.runKeyCombo(editor, keyA)
    # Accumulator should be empty (no key-seq mappings registered for Insert)
    check editor.keyRouter.held == 0

suite "Integration - recursive map (noremap=false)":
  test "Mapping A→B→Escape recursively expands when noremap=false":
    ## Counterpart to the noremap test above: with noremap=false the replayed
    ## C-b *is* re-expanded to Escape, switching Insert→Normal.
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    check manager.keyBindingRegistry.addRuntimeMapping(
      Insert, "C-a", "C-b", noremap = false
    ) == ""
    check manager.keyBindingRegistry.addRuntimeMapping(
      Insert, "C-b", "Escape", noremap = false
    ) == ""

    let keyA = KeyCombo(isSpecial: false, char: "a", modifiers: {kmCtrl})
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)
    let r = manager.runKeyCombo(editor, keyA)
    check r.kind == hrHandled
    # C-a → C-b → Escape: recursion reaches Escape, so we land in Normal mode.
    check state.mode == EditorMode.Normal
    check editor.keyRouter.mapExpandDepth == 0

  test "Cyclic mapping A→B→A errors at the depth limit without hanging":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # Not A→A: Vim leaves the first key of a right-hand side that starts with
    # the left-hand side unmapped.
    check manager.keyBindingRegistry.addRuntimeMapping(
      Insert, "C-a", "C-b", noremap = false
    ) == ""
    check manager.keyBindingRegistry.addRuntimeMapping(
      Insert, "C-b", "C-a", noremap = false
    ) == ""

    let keyA = KeyCombo(isSpecial: false, char: "a", modifiers: {kmCtrl})
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)
    let r = manager.runKeyCombo(editor, keyA)
    check r.kind == hrError
    check "recursive mapping" in r.errorMessage
    # The depth counter must unwind to zero even on the error path.
    check editor.keyRouter.mapExpandDepth == 0

suite "addRuntimeMappingExpanded - complex command targets":
  test "mode_switch resolves to a ctModeSwitch command binding":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let err = registry.addRuntimeMappingExpanded(Normal, "C-y", "mode_switch insert")
    check err == ""
    let m = registry.runtimeMappings[Normal][^1]
    check m.kind == rmkCommand
    check m.command.kind == ctModeSwitch
    check m.command.targetMode == EditorMode.Insert
    # Effective binding resolves to the synthetic command.
    let combo = KeyCombo(isSpecial: false, char: "y", modifiers: {kmCtrl})
    let b = registry.findSingleBinding(Normal, combo)
    check b.isSome
    check b.get.kind == ctModeSwitch
    check b.get.targetMode == EditorMode.Insert

  test "overlay_switch resolves to a ctOverlaySwitch command":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let err =
      registry.addRuntimeMappingExpanded(Normal, "C-y", "overlay_switch command")
    check err == ""
    let m = registry.runtimeMappings[Normal][^1]
    check m.command.kind == ctOverlaySwitch
    check m.command.targetOverlay == okCommand

  test "command with args attaches the arguments":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let cmd = Command(
      name: "test.args",
      description: "",
      count: 1,
      kind: ctCustom,
      commandId: "test.args",
      args: @[],
    )
    registry.registerCommand(cmd)
    let err = registry.addRuntimeMappingExpanded(Normal, "C-y", "test.args foo bar")
    check err == ""
    let m = registry.runtimeMappings[Normal][^1]
    check m.command.kind == ctCustom
    check m.command.args == @["foo", "bar"]

  test "save with arguments is :w with them, and without stays a command":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    check registry.addRuntimeMappingExpanded(Normal, "C-y", "save out.txt") == ""
    let withArgs = registry.runtimeMappings[Normal][^1].command
    check withArgs.isExecCmdline
    check withArgs.execLine == ExecLine(text: "w", args: @["out.txt"])

    check registry.addRuntimeMappingExpanded(Normal, "C-u", "save") == ""
    check registry.runtimeMappings[Normal][^1].command.commandId == "file.save"

  test "A : command refuses arguments it would refuse when run":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    check registry.addRuntimeMappingExpanded(Normal, "C-y", "w a b") ==
      "':w' with [\"a\", \"b\"]: Only one file name allowed"
    check registry.addRuntimeMappingExpanded(Normal, "C-y", "save", args = @["a", "b"]) ==
      "':w' with [\"a\", \"b\"]: Only one file name allowed"
    check registry.runtimeMappings[Normal].len == 0

  test "A : command takes each of `args` whole, spaces and all":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    check registry.addRuntimeMappingExpanded(
      Normal, "C-y", "w", args = @["My Notes.txt"]
    ) == ""
    check registry.runtimeMappings[Normal][^1].command.execLine ==
      ExecLine(text: "w", args: @["My Notes.txt"])
    check registry.addRuntimeMappingExpanded(
      Normal, "C-y", "tabnew", args = @["My Notes.txt"]
    ) == ""
    check registry.runtimeMappings[Normal][^1].command.execLine ==
      ExecLine(text: "tabnew", args: @["My Notes.txt"])

  test "complex mapping survives a rebuild triggered by another mapping":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    discard registry.addRuntimeMappingExpanded(Normal, "C-y", "mode_switch insert")
    # A second runtime mapping forces rebuildEffectiveBindings to re-apply all.
    discard registry.addRuntimeMappingExpanded(Normal, "C-u", "delete-char")
    let combo = KeyCombo(isSpecial: false, char: "y", modifiers: {kmCtrl})
    let b = registry.findSingleBinding(Normal, combo)
    check b.isSome
    check b.get.kind == ctModeSwitch
    check b.get.targetMode == EditorMode.Insert

  test "invalid target mode returns an error":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let err = registry.addRuntimeMappingExpanded(Normal, "C-y", "mode_switch bogus")
    check err.len > 0
    check registry.runtimeMappings[Normal].len == 0

  test "invalid overlay returns an error":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let err = registry.addRuntimeMappingExpanded(Normal, "C-y", "overlay_switch bogus")
    check err.len > 0

  test "a removed command is refused, not typed as the keys of its name":
    # `gt` / `gT` turned the window's own tabs, which went with the one tab line.
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    for name in ["buffer-next-tab", "buffer-prev-tab"]:
      check registry.addRuntimeMappingExpanded(Normal, "g t", name) ==
        "unknown command '" & name & "'"
    check registry.runtimeMappings[Normal].len == 0

  test "bare command name still falls back to addRuntimeMapping":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let err = registry.addRuntimeMappingExpanded(Normal, "C-y", "delete-char")
    check err == ""
    let m = registry.runtimeMappings[Normal][^1]
    check m.kind == rmkCommand
    check m.command.name == "delete-char"

  test "non-command multi-key RHS still falls back to a key sequence":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let err = registry.addRuntimeMappingExpanded(Insert, "C-y", "g g")
    check err == ""
    let m = registry.runtimeMappings[Insert][^1]
    check m.kind == rmkKeySequence

suite "addRuntimeMappingExpanded - the :map commands read : command names as keys":
  # Vim's `:map` takes its right-hand side as keys, so `:nnoremap Q w` moves by
  # a word. The `[KeyMapping]` config keeps running `:w` for `"Q" = "w"`.
  test "a : command name, alone or followed by more keys, is keys":
    for rhs in ["w", "x", "q", "wq", "bd", "quit", "bdelete", "bnext", "bd w"]:
      var registry = newKeyBindingRegistry()
      registry.setupDefaultBindings()

      let err = registry.addRuntimeMappingExpanded(
        Normal, "Q", rhs, noremap = true, exNamesAsKeys = true
      )

      checkpoint(rhs)
      check err == ""
      let m = registry.runtimeMappings[Normal][^1]
      check m.kind == rmkKeySequence
      check m.targetKeys == parseKeyString(rhs)

  test "moe's own command names stay commands":
    # `saveall` runs `:wa` but is not a `:` command name itself.
    for rhs in [
      "save", "saveall", "undo", "delete-char", "mode_switch insert", "move-right",
      "switch-to-insert", "switch-to-command", "mark-set",
    ]:
      var registry = newKeyBindingRegistry()
      registry.setupDefaultBindings()

      let err = registry.addRuntimeMappingExpanded(
        Normal, "Q", rhs, noremap = true, exNamesAsKeys = true
      )

      checkpoint(rhs)
      check err == ""
      check registry.runtimeMappings[Normal][^1].kind == rmkCommand

  test "keys replace a command mapped to the same key before":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    check registry.addRuntimeMappingExpanded(
      Normal, "Q", "delete-char", exNamesAsKeys = true
    ) == ""

    check registry.addRuntimeMappingExpanded(Normal, "Q", "w", exNamesAsKeys = true) ==
      ""

    check registry.runtimeMappings[Normal].len == 1
    check registry.runtimeMappings[Normal][0].kind == rmkKeySequence
    let q = registry.findSingleBinding(
      Normal, KeyCombo(isSpecial: false, char: "Q", modifiers: {})
    )
    check q.isNone or q.get.name != "delete-char"

  test "the [KeyMapping] config still runs the : command":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    check registry.addRuntimeMappingExpanded(Normal, "Q", "w") == ""

    let m = registry.runtimeMappings[Normal][^1]
    check m.kind == rmkCommand
    check m.command.name == "w"

suite "Integration - mode_switch into Visual":
  test "starts the selection at the cursor, not at an old anchor":
    # The switch reaches the mode transition with nothing but a target mode.
    for mode in [EditorMode.Insert, EditorMode.Replace]:
      let manager = createTestManager()
      let buffer = newTextBuffer("aaa\nbbb\nccc")
      let state = createTestState(mode)
      check manager.keyBindingRegistry.addRuntimeMappingExpanded(
        mode, "C-v", "mode_switch visual"
      ) == ""
      let editor = createTestEditor(
        buffer, state, createTestViewport(), manager.keyBindingRegistry, manager
      )
      state.visualAnchor = BufferPosition(line: 0, column: 0)
      state.cursor = BufferPosition(line: 2, column: 1)

      discard manager.runKeyCombo(editor, parseKeyCombo("C-v").get)

      check state.mode == EditorMode.Visual
      check state.visualSelection.start == BufferPosition(line: 2, column: 1)

  test "leaving it lands in Normal, not in an Insert session that has ended":
    # Entering Visual ended the Insert session; Escape, the command line and a
    # focus change must not put the window back in Insert without one.
    for mode in [EditorMode.Insert, EditorMode.Replace]:
      for leave in ["Escape", "overlay", "window"]:
        let manager = createTestManager()
        let buffer = newTextBuffer("aaa\nbbb")
        let state = createTestState(mode)
        check manager.keyBindingRegistry.addRuntimeMappingExpanded(
          mode, "C-v", "mode_switch visualblock"
        ) == ""
        let editor = createTestEditor(
          buffer, state, createTestViewport(), manager.keyBindingRegistry, manager
        )
        discard manager.runKeyCombo(editor, parseKeyCombo("C-v").get)
        check state.mode == EditorMode.VisualBlock

        case leave
        of "Escape":
          discard manager.runKeyCombo(editor, parseKeyCombo("Escape").get)
        of "overlay":
          state.enterCommandOverlay()
        else:
          state.activeWindow.leaveVisual()

        check state.activeWindow.mode == EditorMode.Normal

suite "Integration - mode_switch out of Visual":
  test "Normal brings the cursor back off the end `$` left it at":
    # `v$` then the mapping, then `vd`, must not take the newline with it.
    let manager = createTestManager()
    let buffer = newTextBuffer("abc\ndef")
    let state = createTestState(EditorMode.Normal)
    check manager.keyBindingRegistry.addRuntimeMappingExpanded(
      Visual, "q", "mode_switch normal"
    ) == ""
    let editor = createTestEditor(
      buffer, state, createTestViewport(), manager.keyBindingRegistry, manager
    )
    # `$` moves through the motion controller, so it needs the buffer.
    manager.visualHandler.motionController =
      newMotionController(buffer, state, createTestViewport())

    for key in ["v", "$", "q"]:
      discard manager.runKeyCombo(editor, parseKeyCombo(key).get)

    check state.mode == EditorMode.Normal
    check state.cursor == BufferPosition(line: 0, column: 2)

suite "Integration - Vim-style jj mapping":
  test "Vim-style jj accumulates then triggers":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # Map jj → Escape in Insert mode (Vim-style notation)
    let err = manager.keyBindingRegistry.addRuntimeMapping(Insert, "jj", "Escape")
    check err == ""

    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    # First 'j' should accumulate
    let j1 = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    let r1 = manager.runKeyCombo(editor, j1)
    check r1.kind == hrHandled
    check editor.keyRouter.held == 1

    # Second 'j' should trigger the mapping
    let j2 = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    let r2 = manager.runKeyCombo(editor, j2)
    check r2.kind == hrHandled
    check editor.keyRouter.held == 0

  test "Vim-style jj and space-separated j j produce same trigger":
    ## Both notations should create mappings with identical trigger keys
    var reg1 = newKeyBindingRegistry()
    var reg2 = newKeyBindingRegistry()
    discard reg1.addRuntimeMapping(Insert, "jj", "Escape")
    discard reg2.addRuntimeMapping(Insert, "j j", "Escape")
    check reg1.runtimeMappings[Insert][0].triggerKeys ==
      reg2.runtimeMappings[Insert][0].triggerKeys

suite "Integration - Normal mode key-seq mapping":
  test "Normal mode single-key mapping matches immediately":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let state = createTestState(EditorMode.Normal)
    let viewport = createTestViewport()

    # Map C-a → Escape in Normal mode (simple key that won't cause nil access)
    let err = manager.keyBindingRegistry.addRuntimeMapping(Normal, "C-a", "Escape")
    check err == ""

    let keyCombo = KeyCombo(isSpecial: false, char: "a", modifiers: {kmCtrl})
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)
    let r = manager.runKeyCombo(editor, keyCombo)
    check r.kind == hrHandled
    check editor.keyRouter.held == 0

  test "Normal mode multi-key mapping accumulates":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let state = createTestState(EditorMode.Normal)
    let viewport = createTestViewport()

    # Map z z → Escape in Normal mode
    let err = manager.keyBindingRegistry.addRuntimeMapping(Normal, "zz", "Escape")
    check err == ""

    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    # First 'z' should accumulate
    let z1 = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    let r1 = manager.runKeyCombo(editor, z1)
    check r1.kind == hrHandled
    check editor.keyRouter.held == 1

    # Second 'z' should trigger
    let z2 = KeyCombo(isSpecial: false, char: "z", modifiers: {})
    let r2 = manager.runKeyCombo(editor, z2)
    check r2.kind == hrHandled
    check editor.keyRouter.held == 0

suite "Integration - mapping removal and clear":
  test "Removed mapping no longer triggers":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # Add and then remove mapping
    discard manager.keyBindingRegistry.addRuntimeMapping(Insert, "C-a", "Escape")
    discard manager.keyBindingRegistry.removeRuntimeMapping(Insert, "C-a")

    # Verify no key-seq mappings remain
    let mappings = manager.keyBindingRegistry.getRuntimeKeySeqMappings(Insert)
    check mappings.len == 0

    # Key should pass through to normal insert handler
    let keyA = KeyCombo(isSpecial: false, char: "a", modifiers: {kmCtrl})
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)
    discard manager.runKeyCombo(editor, keyA)
    check editor.keyRouter.held == 0

  test "Cleared mappings no longer trigger":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")

    # Add mappings then clear
    discard manager.keyBindingRegistry.addRuntimeMapping(Insert, "C-a", "Escape")
    discard manager.keyBindingRegistry.addRuntimeMapping(Insert, "C-b", "Enter")
    manager.keyBindingRegistry.clearRuntimeMappings(Insert)

    # Verify no key-seq mappings remain
    let mappings = manager.keyBindingRegistry.getRuntimeKeySeqMappings(Insert)
    check mappings.len == 0

  test "Clear one mode leaves other modes intact":
    let manager = createTestManager()
    discard manager.keyBindingRegistry.addRuntimeMapping(Normal, "C-a", "Escape")
    discard manager.keyBindingRegistry.addRuntimeMapping(Insert, "C-b", "Escape")

    manager.keyBindingRegistry.clearRuntimeMappings(Normal)

    check manager.keyBindingRegistry.getRuntimeKeySeqMappings(Normal).len == 0
    check manager.keyBindingRegistry.getRuntimeKeySeqMappings(Insert).len == 1

  test "Mappings cleared mid-sequence: accumulator flushed, no input lost":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    discard manager.keyBindingRegistry.addRuntimeMapping(Insert, "jk", "Escape")
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    let j = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    discard manager.runKeyCombo(editor, j)
    check editor.keyRouter.held == 1

    manager.keyBindingRegistry.clearRuntimeMappings(Insert)

    let x = KeyCombo(isSpecial: false, char: "x", modifiers: {})
    let r = manager.runKeyCombo(editor, x)
    check r.kind == hrHandled
    check editor.keyRouter.held == 0
    let line = buffer.getLine(0)
    check $line == "jxhello"

suite "Timeout flush - exact match with longer match pending":
  test "Exact match and longer match: keys accumulate (wait state)":
    ## When both "j" (exact) and "jj" (longer) are mapped,
    ## pressing 'j' should accumulate (hasLongerMatch = true)
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    # Map both "j" → "a" and "jj" → Escape in Insert mode
    let err1 = manager.keyBindingRegistry.addRuntimeMapping(Insert, "j", "a")
    check err1 == ""
    let err2 = manager.keyBindingRegistry.addRuntimeMapping(Insert, "jj", "Escape")
    check err2 == ""

    # Press 'j': should accumulate because both exact and longer match exist
    let j = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)
    let r = manager.runKeyCombo(editor, j)
    check r.kind == hrHandled
    check editor.keyRouter.held == 1

  test "Timeout flush finds exact match for accumulated keys":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    let err1 = manager.keyBindingRegistry.addRuntimeMapping(Insert, "j", "a")
    check err1 == ""
    let err2 = manager.keyBindingRegistry.addRuntimeMapping(Insert, "jj", "Escape")
    check err2 == ""

    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    let j = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    editor.keyRouter.holdKeys(@[KeyInput(combo: j, remap: true)])

    let rr = editor.keyRouter.flushTimeout(state.mode)
    check rr.kind == rrRunMapping and rr.mapping.kind == rmkKeySequence
    check rr.mapping.targetKeys == @[toKeyCombo('a')]

    let r = playbackKeyCombos(editor, rr.mapping.targetKeys, remap = false)
    check r.kind == hrHandled
    check state.mode == EditorMode.Insert

  test "Timeout flush executes exact match that causes mode transition":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    let err1 = manager.keyBindingRegistry.addRuntimeMapping(Insert, "j", "Escape")
    check err1 == ""
    let err2 = manager.keyBindingRegistry.addRuntimeMapping(Insert, "jj", "a")
    check err2 == ""

    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    let j = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    editor.keyRouter.holdKeys(@[KeyInput(combo: j, remap: true)])

    let rr = editor.keyRouter.flushTimeout(state.mode)
    check rr.kind == rrRunMapping and rr.mapping.kind == rmkKeySequence

    discard playbackKeyCombos(editor, rr.mapping.targetKeys, remap = false)

    check state.mode == EditorMode.Normal

  test "Timeout flush replays keys when no exact match":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")
    let state = createTestState(EditorMode.Insert)
    let viewport = createTestViewport()

    let err = manager.keyBindingRegistry.addRuntimeMapping(Insert, "jj", "Escape")
    check err == ""

    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    let j = KeyCombo(isSpecial: false, char: "j", modifiers: {})
    editor.keyRouter.holdKeys(@[KeyInput(combo: j, remap: true)])

    check manager.timeOutHeldKeys(editor) == roContinue

    check state.mode == EditorMode.Insert
    let line = buffer.getLine(0)
    check $line == "jhello"

  test "Empty accumulated keys: timeout flush is no-op":
    let manager = createTestManager()
    let router = newKeyRouter(
      manager.keyBindingRegistry, TimeoutPolicy(timeoutlen: 1000, enabled: true)
    )
    check router.held == 0
    let rr = router.flushTimeout(EditorMode.Insert)
    check rr.kind == rrCancelled

suite "Nested playback mini processor":
  test "processReplayedResult on hrError sets statusMessage and returns roAbort":
    # Pre-fix, the held-key release broke on hrError but never routed
    # errorMessage onto state.statusMessage; the user saw no diagnostic.
    let manager = createTestManager()
    let buffer = newTextBuffer()
    let state = createTestState(EditorMode.Normal)
    let viewport = createTestViewport()
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    let r = HandlerResult(kind: hrError, errorMessage: "boom")
    let outcome = processReplayedResult(editor, r, buffer)
    check outcome == roAbort
    check state.statusMessage == "boom"

  test "processReplayedResult on hrQuit returns roQuit":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    let state = createTestState(EditorMode.Normal)
    let viewport = createTestViewport()
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    let outcome = processReplayedResult(editor, HandlerResult(kind: hrQuit), buffer)
    check outcome == roQuit

  test "processReplayedResult on hrHandled returns roContinue":
    let manager = createTestManager()
    let buffer = newTextBuffer()
    let state = createTestState(EditorMode.Normal)
    let viewport = createTestViewport()
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    let r = HandlerResult(
      kind: hrHandled, modeTransition: none(EditorMode), statusMessage: ""
    )
    check processReplayedResult(editor, r, buffer) == roContinue

  test "a register's invalid key aborts and records statusMessage":
    # Pre-fix, playbackMacro dropped the invalid-key hrError silently past the
    # replay boundary; post-fix, the mini processor routes it to statusMessage.
    let manager = createTestManager()
    let buffer = newTextBuffer()
    let state = createTestState(EditorMode.Normal)
    let viewport = createTestViewport()
    let editor =
      createTestEditor(buffer, state, viewport, manager.keyBindingRegistry, manager)

    let r = playbackMacro(editor, @["<not-a-real-key>"])
    check r.kind == hrError
    check state.statusMessage.startsWith("Invalid key in macro")

suite "All mapping commands are valid":
  test "All BuiltinCommandId values are registered in CommandRegistry":
    let cmdRegistry = newCommandRegistry()
    cmdRegistry.registerBuiltinCommands()

    var missing: seq[string] = @[]
    for id in BuiltinCommandId:
      if id == bcNone:
        continue
      let cmd = cmdRegistry.findCommand(builtin(id))
      if cmd.isNone or cmd.get.handler.isNil:
        missing.add($id)

    if missing.len > 0:
      echo "Missing commands: ", missing
    check missing.len == 0

  test "All commands from setupDefaultBindings are valid mapping targets":
    var registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    for commandName in registry.commandRegistry.keys:
      let err = registry.addRuntimeMapping(Normal, "C-t", commandName)
      check err == ""
      # Clean up by removing the mapping for the next iteration
      discard registry.removeRuntimeMapping(Normal, "C-t")

suite "Command mode command parsing - cmap commands":
  setup:
    let parser = newCommandLineParser()
    let config = newCommandConfig()
    config.loadDefaultConfig()
    config.applyToParser(parser)

  test "Parse :cmap C-a Home":
    let result = parser.parseAndExecute(":cmap C-a Home")
    check result.kind == claCmap
    check result.mapLhs == "C-a"
    check result.mapRhs == "Home"

  test "Parse :cnoremap C-a Home (alias)":
    let result = parser.parseAndExecute(":cnoremap C-a Home")
    check result.kind == claCmap
    check result.mapLhs == "C-a"
    check result.mapRhs == "Home"

  test "Parse :cmap without args returns list request":
    let result = parser.parseAndExecute(":cmap")
    check result.kind == claCmap
    check result.mapLhs == ""
    check result.mapRhs == ""

  test "Parse :cmap with only LHS returns prefix list request":
    let result = parser.parseAndExecute(":cmap C-a")
    check result.kind == claCmap
    check result.mapLhs == "C-a"
    check result.mapRhs == ""

  test "Parse :cunmap C-a":
    let result = parser.parseAndExecute(":cunmap C-a")
    check result.kind == claCunmap
    check result.unmapLhs == "C-a"

  test "Parse :cunmap without args returns error":
    let result = parser.parseAndExecute(":cunmap")
    check result.kind == claUnknown
    check "Usage" in result.errorMessage

  test "Parse :cmapclear":
    let result = parser.parseAndExecute(":cmapclear")
    check result.kind == claCmapclear

suite "CommandModeHandler - cmap commands":
  setup:
    let parser = newCommandLineParser()
    let config = newCommandConfig()
    config.loadDefaultConfig()
    config.applyToParser(parser)
    let commandRegistry = newCommandRegistry()
    let handler = newCommandModeHandler(parser, config, commandRegistry)

  test "handleCommandModeInput :cmap returns hrMapAdd with CommandLine mode":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":cmap C-a Home")
    check result.kind == hrMapAdd
    check result.mapAddLhs == "C-a"
    check result.mapAddRhs == "Home"
    check EditorMode.Command in result.mapAddModes
    check result.mapAddModes.len == 1

  test "handleCommandModeInput :cmap without args returns hrMapList":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":cmap")
    check result.kind == hrMapList
    check EditorMode.Command in result.mapListModes

  test "handleCommandModeInput :cunmap returns hrMapRemove with CommandLine mode":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":cunmap C-a")
    check result.kind == hrMapRemove
    check result.mapRemoveLhs == "C-a"
    check EditorMode.Command in result.mapRemoveModes
    check result.mapRemoveModes.len == 1

  test "handleCommandModeInput :cmapclear returns hrMapClear with CommandLine mode":
    let buffer = newTextBuffer()
    let result = handler.handleCommandModeInput(buffer, ":cmapclear")
    check result.kind == hrMapClear
    check EditorMode.Command in result.mapClearModes
    check result.mapClearModes.len == 1

suite "addRuntimeMapping - CommandLine mode":
  test "Add mapping for CommandLine mode":
    var registry = newKeyBindingRegistry()
    let err = registry.addRuntimeMapping(EditorMode.Command, "C-a", "Home")
    check err == ""
    check registry.runtimeMappings[EditorMode.Command].len == 1

  test "CommandLine mapping is independent from Normal":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(EditorMode.Command, "C-a", "Home")
    discard registry.addRuntimeMapping(EditorMode.Normal, "C-a", "Escape")
    check registry.runtimeMappings[EditorMode.Command].len == 1
    check registry.runtimeMappings[EditorMode.Normal].len == 1

  test "Remove CommandLine mapping":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(EditorMode.Command, "C-a", "Home")
    let err = registry.removeRuntimeMapping(EditorMode.Command, "C-a")
    check err == ""
    check registry.runtimeMappings[EditorMode.Command].len == 0

  test "Clear CommandLine mappings":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(EditorMode.Command, "C-a", "Home")
    discard registry.addRuntimeMapping(EditorMode.Command, "C-b", "End")
    registry.clearRuntimeMappings(EditorMode.Command)
    check registry.runtimeMappings[EditorMode.Command].len == 0

  test "List CommandLine mappings":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(EditorMode.Command, "C-a", "Home")
    let listings = registry.listRuntimeMappings(EditorMode.Command)
    check listings.len == 1
    check "<C-A> -> <Home>" in listings

  test "getRuntimeKeySeqMappings for CommandLine mode":
    var registry = newKeyBindingRegistry()
    discard registry.addRuntimeMapping(EditorMode.Command, "C-a", "Home")
    let mappings = registry.getRuntimeKeySeqMappings(EditorMode.Command)
    check mappings.len == 1
    check mappings[0].triggerKeys == parseKeyString("C-a")

suite "rmkCommand mapping - findBinding integration":
  test "C-j rmkCommand mapping found by processKey in Normal mode":
    var registry = newKeyBindingRegistry()
    # Register the command
    let cmd = Command(
      name: "window-prev",
      description: "Switch to previous window",
      count: 1,
      kind: ctAction,
      commandId: "window.prev",
    )
    registry.registerCommand(cmd)

    # Add runtime mapping: C-j -> window-prev
    let err = registry.addRuntimeMapping(EditorMode.Normal, "C-j", "window-prev")
    check err == ""

    # Verify it's in runtimeMappings as rmkCommand
    check registry.runtimeMappings[EditorMode.Normal].len == 1
    check registry.runtimeMappings[EditorMode.Normal][0].kind == rmkCommand

    # Verify it's also in bindings (via bindKey)
    let ctrlJ = KeyCombo(isSpecial: false, char: "j", modifiers: {kmCtrl})
    let binding = registry.findSingleBinding(EditorMode.Normal, ctrlJ)
    check binding.isSome
    check binding.get.name == "window-prev"
    check binding.get.commandId == "window.prev"

    # Verify processKey finds it too
    let cmdResult = registry.processKey(EditorMode.Normal, ctrlJ)
    check cmdResult.isSome
    check cmdResult.get.name == "window-prev"

  test "C-j rmkCommand mapping found by getAllRuntimeMappings for Filer mode":
    var registry = newKeyBindingRegistry()
    let cmd = Command(
      name: "window-prev",
      description: "Switch to previous window",
      count: 1,
      kind: ctAction,
      commandId: "window.prev",
    )
    registry.registerCommand(cmd)

    let err = registry.addRuntimeMapping(EditorMode.Filer, "C-j", "window-prev")
    check err == ""

    # getRuntimeKeySeqMappings should NOT include rmkCommand
    let seqMappings = registry.getRuntimeKeySeqMappings(EditorMode.Filer)
    check seqMappings.len == 0

    # getAllRuntimeMappings SHOULD include rmkCommand
    let allMappings = registry.getAllRuntimeMappings(EditorMode.Filer)
    check allMappings.len == 1
    check allMappings[0].kind == rmkCommand
    check allMappings[0].command.name == "window-prev"
