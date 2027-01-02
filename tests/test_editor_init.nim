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

import std/[unittest, options, tables, os, sequtils, strutils]

import pkg/parsetoml

import
  ../src/moepkg/[
    key_bindings, modes, config, config_loader, command_config, command_line, editor,
    editor_init, handler, buffer, types,
  ]

proc entry(rhs: string): KeyMappingEntry =
  KeyMappingEntry(rhs: rhs, noremap: true)

proc keysEntry(keys: string): KeyMappingEntry =
  ## `{ keys = "..." }`
  KeyMappingEntry(rhs: keys, rhsForm: rfKeys, noremap: true)

suite "editor_init: applyKeyMappings":
  test "\"All\" applies to every mode except Command":
    let registry = newKeyBindingRegistry()
    var km = newEditorConfig().keyMapping
    km.all["a"] = entry("b")
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    # Registered for ordinary modes ...
    check registry.runtimeMappings[Normal].len == 1
    check registry.runtimeMappings[Normal][0].kind == rmkKeySequence
    check registry.runtimeMappings[Insert].len == 1
    check registry.runtimeMappings[Config].len == 1
    # ... but explicitly skipped for Command.
    check registry.runtimeMappings[EditorMode.Command].len == 0

  test "\"VisualAll\" applies to the three visual modes only":
    let registry = newKeyBindingRegistry()
    var km = newEditorConfig().keyMapping
    km.visualAll["x"] = entry("y")
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check registry.runtimeMappings[Visual].len == 1
    check registry.runtimeMappings[VisualBlock].len == 1
    check registry.runtimeMappings[VisualLine].len == 1
    check registry.runtimeMappings[Normal].len == 0

  test "per-mode mapping overrides VisualAll for that mode":
    let registry = newKeyBindingRegistry()
    var km = newEditorConfig().keyMapping
    km.visualAll["g"] = entry("0") # g -> 0 in every visual mode
    km.perMode[Visual]["g"] = entry("$") # g -> $ only in Visual (applied later, wins)
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    # Visual: the per-mode mapping replaced the VisualAll one.
    check registry.runtimeMappings[Visual].len == 1
    check registry.runtimeMappings[Visual][0].targetStr == "$"
    # VisualBlock / VisualLine: only the VisualAll mapping remains.
    check registry.runtimeMappings[VisualBlock].len == 1
    check registry.runtimeMappings[VisualBlock][0].targetStr == "0"
    check registry.runtimeMappings[VisualLine][0].targetStr == "0"

  test "per-mode section overrides All for the same key (documented precedence)":
    # Mirrors the configfile.md "Application order" example: [All] x = commandA
    # and [Normal] x = commandB resolve to commandB in Normal, because the
    # per-mode section (step 4) overrides All (step 2) — independent of origin.
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    var km = newEditorConfig().keyMapping
    km.all["x"] = entry("save") # commandA via [KeyMapping.All]
    km.perMode[Normal]["x"] = entry("undo") # commandB via [Normal]
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    var target = ""
    for m in registry.runtimeMappings[Normal]:
      if m.triggerKeys == parseKeyString("x"):
        target = m.targetStr
    check target == "undo" # per-mode wins over All

  test "an RHS in Vim's notation is keys, an unread key reported":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    registry.setLeader(",")
    var km = newEditorConfig().keyMapping
    km.perMode[Normal]["<leader>w"] = entry(":w<CR>")
    km.perMode[Normal]["x"] = entry("<Nop>")
    km.perMode[Normal]["y"] = entry("<Plug>(foo)")
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    let mappings = registry.runtimeMappings[Normal]
    check mappings.len == 2
    check mappings[0].triggerKeys == parseKeyString(", w")
    check mappings[0].targetKeys == parseKeyString(": w Enter")
    check mappings[1].targetKeys.len == 0
    check vr.errors.len == 1
    check vr.errors[0].name == "Normal.y"

  test "a command name made keys by a <...> key is reported with how to run it":
    for (rhs, advice) in [
      ("terminal htop <CR>", "{ command = \"terminal\", args = [...] } to run"),
      ("terminal<CR>", "{ command = \"terminal\" } to run"),
      # A motion takes no arguments.
      ("move-down<CR>", "{ command = \"move-down\" } to run"),
      ("move-down <CR>", "{ command = \"move-down\" } to run"),
      ("mode_switch <CR>", "\"mode_switch <target>\" with no <...> key"),
    ]:
      checkpoint rhs
      let registry = newKeyBindingRegistry()
      registry.setupDefaultBindings()
      var km = newEditorConfig().keyMapping
      km.all["Q"] = entry(rhs)
      var vr = newValidationResult()
      registry.applyKeyMappings(km, vr)
      check registry.runtimeMappings[Normal][0].kind == rmkKeySequence
      # Once, not for each mode.
      check vr.errors.len == 1
      check vr.errors[0].name == "All.Q"
      check advice in vr.toErrorMessages[0]

suite "editor_init: newEditorRegistries":
  test "creates and initializes all four registries":
    let cfg = newEditorConfig()
    var vr = newValidationResult()
    let (cmdRegistry, keyRegistry, cmdConfig, cmdLineParser) =
      newEditorRegistries(cfg, vr)

    check not cmdRegistry.isNil
    check not keyRegistry.isNil
    check not cmdConfig.isNil
    check not cmdLineParser.isNil

    # setupDefaultBindings populated default bindings and the command registry.
    check keyRegistry.bindings[Normal].len > 0
    check keyRegistry.commandRegistry.len > 0
    # loadDefaultConfig registered command aliases.
    check cmdConfig.aliases.len > 0

  test "applies [KeyMapping] overrides from config":
    # The full pipeline may also load the user's keybindings file, so assert the
    # configured mapping is present rather than that it is the only one.
    let cfg = newEditorConfig()
    cfg.keyMapping.perMode[Normal]["a"] = entry("b")
    var vr = newValidationResult()
    let (_, keyRegistry, _, _) = newEditorRegistries(cfg, vr)

    var found = false
    for m in keyRegistry.runtimeMappings[Normal]:
      if m.triggerKeys == parseKeyString("a"):
        found = true
        break
    check found

suite "editor_init: applyCommandConfig":
  test "DisabledCommandAliases removes built-in default aliases":
    let cfg = newEditorConfig()
    cfg.disabledCommandAliases = @["q", "w"]
    var vr = newValidationResult()
    let (_, _, cmdConfig, cmdLineParser) = newEditorRegistries(cfg, vr)

    check "q" notin cmdConfig.aliases
    check "w" notin cmdConfig.aliases
    check "q" notin cmdLineParser.aliases
    check "w" notin cmdLineParser.aliases
    # Other defaults are untouched.
    check "wq" in cmdLineParser.aliases

  test "User alias may reuse a disabled default's name":
    let cfg = newEditorConfig()
    cfg.disabledCommandAliases = @["q"]
    cfg.commandAliases["q"] = UserCommandEntry(command: "quitall")
    var vr = newValidationResult()
    let (_, _, _, cmdLineParser) = newEditorRegistries(cfg, vr)

    check cmdLineParser.aliases["q"] == claQuitAll

  test "Rebuild resets session-level alias changes":
    let cfg = newEditorConfig()
    var vr = newValidationResult()
    let (_, _, cmdConfig, cmdLineParser) = newEditorRegistries(cfg, vr)

    # Session-level changes: add a custom alias, remove a default one.
    cmdConfig.addAlias("zz", claQuit)
    cmdConfig.removeAlias("q")
    cmdConfig.applyToParser(cmdLineParser)
    check "zz" in cmdLineParser.aliases
    check "q" notin cmdLineParser.aliases

    # A reload-style rebuild from the same config restores the declared state.
    cmdConfig.applyCommandConfig(cfg, cmdLineParser)
    check "zz" notin cmdLineParser.aliases
    check "zz" notin cmdConfig.aliases
    check "q" in cmdLineParser.aliases

  test "Rebuild picks up config edits (live reload path)":
    let cfg = newEditorConfig()
    var vr = newValidationResult()
    let (_, _, cmdConfig, cmdLineParser) = newEditorRegistries(cfg, vr)

    # Simulate a live reload with edited aliases/shell commands.
    cfg.commandAliases["zz"] = UserCommandEntry(command: "quit")
    cfg.shellCommands["gitlog"] = UserCommandEntry(command: "git log")
    cfg.disabledCommandAliases = @["q"]
    cmdConfig.applyCommandConfig(cfg, cmdLineParser)

    check cmdLineParser.aliases["zz"] == claQuit
    check "q" notin cmdLineParser.aliases
    check "gitlog" in cmdLineParser.shellCommands

suite "editor_init: applyKeyMappings inline entries":
  test "a per-mode key sequence replaces the one from \"All\"":
    let registry = newKeyBindingRegistry()
    var km = newEditorConfig().keyMapping
    km.all["Q"] = keysEntry("dd")
    km.perMode[Normal]["Q"] = keysEntry("yy")
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check not vr.hasErrors
    check registry.listRuntimeMappings(Normal) == @["Q -> yy"]
    check registry.listRuntimeMappings(Insert) == @["Q -> dd"]

  test "a key sequence replaces a command mapping":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    let key = parseKeyCombo("Q").get
    var km = newEditorConfig().keyMapping
    km.all["Q"] = entry("save")
    km.perMode[Normal]["Q"] = keysEntry("yy")
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check not vr.hasErrors
    check registry.listRuntimeMappings(Normal) == @["Q -> yy"]
    check registry.findBinding(Normal, key).isNone
    check registry.findBinding(Visual, key).isSome

  test "typing the key runs the per-mode key sequence":
    let cfg = newEditorConfig()
    cfg.keyMapping.all["Q"] = keysEntry("x")
    cfg.keyMapping.perMode[Normal]["Q"] = keysEntry("l")
    let e = newEditor(cfg)
    e.windowManager.windows[0].setTab(newTextBuffer("abc"))
    e.syncActiveWindow()

    check e.handleKeyCombo(parseKeyCombo("Q").get)

    check e.activeBuffer.getLine(0) == "abc"
    check e.state.cursor.column == 1

  test "a command name read as keys for its <...> is reported":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    var km = newEditorConfig().keyMapping
    km.perMode[Normal]["a"] = entry("terminal tmux send-keys <Enter>")
    km.perMode[Normal]["b"] = entry("save<CR>")
    km.perMode[Normal]["c"] = entry("dd<Esc>")
    km.perMode[Normal]["d"] = entry(":save<CR>")
    km.perMode[Normal]["e"] = keysEntry("save<CR>")
    km.perMode[Normal]["f"] = entry("mode_switch insert<CR>")
    km.perMode[Normal]["g"] = entry("overlay_switch command <CR>")
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check registry.runtimeMappings[Normal].allIt(it.kind == rmkKeySequence)
    check vr.errors.mapIt(it.name) == @["Normal.a", "Normal.b", "Normal.f", "Normal.g"]
    check "command = \"terminal\"" in vr.errors[0].expected
    check "mode_switch <target>" in vr.errors[2].expected
    check "args" notin vr.errors[2].expected

  test "rfKeys with noremap=false records a recursive key sequence":
    let registry = newKeyBindingRegistry()
    var km = newEditorConfig().keyMapping
    km.perMode[Normal]["x"] =
      KeyMappingEntry(rhs: "dd", rhsForm: rfKeys, noremap: false)
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check not vr.hasErrors
    check registry.runtimeMappings[Normal].len == 1
    let m = registry.runtimeMappings[Normal][0]
    check m.kind == rmkKeySequence
    check m.targetStr == "dd"
    check m.noremap == false

  test "command with spaced args attaches them verbatim (not split)":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    registry.registerCommand(
      Command(
        name: "test.args",
        description: "",
        count: 1,
        kind: ctCustom,
        commandId: "test.args",
        args: @[],
      )
    )
    var km = newEditorConfig().keyMapping
    km.perMode[Normal]["C-p"] =
      KeyMappingEntry(rhs: "test.args", args: @["foo bar"], noremap: true)
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check not vr.hasErrors
    var cmd: RuntimeKeyMapping
    var found = false
    for m in registry.runtimeMappings[Normal]:
      if m.triggerKeys == parseKeyString("C-p"):
        cmd = m
        found = true
    check found
    check cmd.kind == rmkCommand
    # The whitespace-bearing arg stays a single element (no re-tokenization).
    check cmd.command.args == @["foo bar"]

  test "unknown command with args is reported in vr":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    var km = newEditorConfig().keyMapping
    km.perMode[Normal]["C-p"] =
      KeyMappingEntry(rhs: "no-such-command", args: @["x"], noremap: true)
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check vr.hasErrors

suite "editor_init: two names of one key":
  proc apply(
      toml: string, leader = "\\", keyFile = "", parser = newBuiltinCommandLineParser()
  ): tuple[registry: KeyBindingRegistry, km: KeyMappingConfig, vr: ValidationResult] =
    result.registry = newKeyBindingRegistry()
    result.registry.setupDefaultBindings
    result.registry.setLeader(leader)
    result.vr = newValidationResult()
    loadKeyMappingConfig(
      parseString(toml).getTable(), result.km, result.vr, section = ""
    )
    var fileMappings: KeyMappingConfig
    if keyFile.len > 0:
      loadKeyMappingConfig(
        parseString(keyFile).getTable(), fileMappings, result.vr, section = ""
      )
    result.registry.applyKeyMappings(result.km, result.vr, fileMappings, parser)

  proc targets(registry: KeyBindingRegistry, mode = EditorMode.Normal): seq[string] =
    for mapping in registry.runtimeMappings.getOrDefault(mode):
      result.add mapping.targetStr

  test "a right-hand side is a command, keys or an error, whatever is around it":
    # What the mapping shows (an error when empty), and a part of the one
    # message, if any. In this order: bare, `command =`, `keys =`.
    type
      Read = tuple[shown, message: string]
      Row = tuple[text: string, bare, command, keys: Read]

    const
      Unknown: Read = ("", "unknown command")
      AsKeys = "treated as a key sequence for its"
    const Rows: seq[Row] = @[
      ("save", ("save", ""), ("save", ""), ("save", "")),
      (
        "terminal htop",
        ("terminal htop", ""),
        ("terminal htop", ""),
        ("terminalhtop", ""),
      ),
      (
        "mode_switch insert",
        ("mode_switch insert", ""),
        ("mode_switch insert", ""),
        ("mode_switchinsert", ""),
      ),
      ("terminl", ("terminl", "possible command typo"), Unknown, ("terminl", "")),
      ("terminl htop", ("terminlhtop", ""), Unknown, ("terminlhtop", "")),
      ("dd", ("dd", ""), Unknown, ("dd", "")),
      ("save<CR>", ("save<CR>", AsKeys), Unknown, ("save<CR>", "")),
      (":w<CR>", (":w<CR>", ""), Unknown, (":w<CR>", "")),
    ]
    for (text, bare, command, keys) in Rows:
      for (before, after) in [
        ("", ""),
        (" ", ""),
        ("", " "),
        ("", "\\n"),
        ("", "\\r\\n"),
        ("\\r\\n  ", "\\r\\n"),
        ("\\t", " \\n"),
      ]:
        let value = "\"" & before & text & after & "\""
        for (toml, want, isKeys) in [
          (value, bare, bare.shown == keys.shown and text != "save"),
          ("{ command = " & value & " }", command, false),
          ("{ keys = " & value & " }", keys, true),
        ]:
          checkpoint toml
          let
            (registry, _, vr) = apply("[Normal]\n\"Q\" = " & toml & "\n")
            shown = registry.listRuntimeMappings(EditorMode.Normal)
          if want.shown.len == 0:
            check shown.len == 0
          elif isKeys:
            # The blanks around keys may be keys too.
            check shown.len == 1
            let mapping = registry.runtimeMappings[EditorMode.Normal][0]
            check mapping.kind == rmkKeySequence
            if before.len == 0 and after.len == 0:
              check shown == @["Q -> " & want.shown]
          else:
            check shown == @["Q -> " & want.shown]
            check registry.runtimeMappings[EditorMode.Normal][0].kind == rmkCommand
          if want.message.len == 0:
            check vr.errors.len == 0
          else:
            check vr.errors.len == 1
            check want.message in vr.toErrorMessages[0]

  test "an entry every mode of a section refuses is reported once":
    for (section, rhs, names) in [
      ("All", "{ command = \"terminl\" }", @["All.Q"]),
      ("VisualAll", "{ command = \"dd\" }", @["VisualAll.Q"]),
      ("All", "\"a<Insert>\"", @["All.Q"]),
      ("Normal", "{ command = \"dd\" }", @["Normal.Q"]),
    ]:
      checkpoint section & " " & rhs
      let (_, _, vr) = apply("[" & section & "]\n\"Q\" = " & rhs & "\n")
      check vr.errors.mapIt(it.name) == names
    # One only Insert refuses names the mode.
    let (_, _, vr) = apply("[All]\n\"C-a\" = { command = \"save\" }\n")
    check vr.errors.mapIt(it.name) == @["All.Insert.C-a"]

  test "a command taken out is refused, whatever is around it":
    for value in ["buffer-next-tab", "buffer-next-tab\\n", " buffer-next-tab 2"]:
      for toml in ["\"" & value & "\"", "{ command = \"" & value & "\" }"]:
        checkpoint toml
        let (registry, _, vr) = apply("[Normal]\n\"Q\" = " & toml & "\n")
        check registry.listRuntimeMappings(EditorMode.Normal).len == 0
        check "unknown command 'buffer-next-tab'" in vr.toErrorMessages[0]

  test "a line break around keys is a key only beside a <...>":
    for (value, shown) in {
      "\"Escape\\n\"": "<Esc>",
      "{ keys = \"C-w w\\r\\n\" }": "<C-W>w",
      "{ keys = \"save\\n\" }": "save",
      "\":w<CR>\\n\"": ":w<CR><C-J>",
    }:
      checkpoint value
      let (registry, _, _) = apply("[Normal]\n\"Q\" = " & value & "\n")
      check registry.listRuntimeMappings(EditorMode.Normal) == @["Q -> " & shown]

  test "the last is used and the other reported":
    for (leader, first, last) in [
      ("\\", "Tab", "C-i"),
      ("\\", "<leader>w", "\\w"),
      ("Space", "<leader>w", "Space w"),
    ]:
      checkpoint first & " " & last
      let (registry, km, vr) = apply(
        "[Normal]\n'" & first & "' = \"save\"\n'" & last & "' = { command = \"quit\" }\n",
        leader,
      )
      check registry.targets == @["quit"]
      check vr.toErrorMessages ==
        @[
          "Invalid value for 'Normal." & first & "': got 'save', expected " &
            "one entry for a key: " & last & " is the same key and is used"
        ]
      check toSeq(km.perMode[EditorMode.Normal].keys) == @[first, last]

  test "one that does not apply leaves the other in use":
    let bad = "\"C-i\" = \"mode_switch nosuch\"\n"
    for (toml, keyFile) in [
      ("[Normal]\n\"Tab\" = \"save\"\n" & bad, ""),
      ("[Normal]\n\"Tab\" = \"save\"\n", "[Normal]\n" & bad),
    ]:
      let (registry, km, vr) = apply(toml, keyFile = keyFile)
      check registry.targets == @["save"]
      check vr.errors.len == 1
      check vr.errors[0].name == "Normal.C-i"
      check "Tab" in km.perMode[EditorMode.Normal]

  test "a likely command typo does not replace another name of the key":
    for toml in [
      "[Normal]\n\"Tab\" = \"save\"\n\"C-i\" = \"sav\"\n",
      "[Normal]\n\"C-i\" = \"sav\"\n\"Tab\" = \"save\"\n",
    ]:
      checkpoint toml
      let (registry, _, vr) = apply(toml)
      check registry.targets == @["save"]
      check vr.errors.len == 1
      check vr.errors[0].name == "Normal.C-i"
      check "Tab is the same key and is used" in vr.toErrorMessages[0]

  test "a likely command typo in keybindings.toml wins over moerc.toml":
    let (registry, _, vr) = apply(
      "[Normal]\n\"Tab\" = \"save\"\n", keyFile = "[Normal]\n\"C-i\" = \"ggVG\"\n"
    )
    check registry.targets == @["ggVG"]
    check vr.errors.len == 1
    check vr.errors[0].name == "Normal.C-i"
    check "treated as a key sequence" in vr.toErrorMessages[0]

  test "a likely command typo does not replace another of keybindings.toml":
    let (registry, _, vr) = apply(
      "[Normal]\n\"<Tab>\" = \"save\"\n",
      keyFile = "[Normal]\n\"Tab\" = \"quit\"\n\"C-i\" = \"sav\"\n",
    )
    check registry.targets == @["quit"]
    check vr.errors.len == 1
    check vr.errors[0].name == "Normal.C-i"

  test "a likely command typo is reported with the name in use":
    # The typo of keybindings.toml takes the key from the valid "Tab".
    let (registry, _, vr) = apply(
      "[Normal]\n\"Tab\" = \"save\"\n\"C-i\" = \"sav\"\n",
      keyFile = "[Normal]\n\"<Tab>\" = \"ggVG\"\n",
    )
    check registry.targets == @["ggVG"]
    check vr.errors.mapIt(it.name) == @["Normal.C-i", "Normal.<Tab>"]
    check "<Tab> is the same key and is used" in vr.toErrorMessages[0]

  test "a likely command typo in All is reported once":
    for toml in [
      "[All]\n\"Tab\" = \"save\"\n\"C-i\" = \"sav\"\n", "[All]\n\"C-i\" = \"sav\"\n"
    ]:
      checkpoint toml
      let (_, _, vr) = apply(toml)
      check vr.errors.len == 1
      check vr.errors[0].name == "All.C-i"

  test "a likely command typo does not take the key where the other is refused":
    # Insert refuses a command on C-a, but takes keys.
    const
      Valid = "\"C-a\" = \"save\"\n"
      Typo = "\"<C-a>\" = \"sav\"\n"
    for (toml, keyFile) in [
      ("[All]\n" & Valid & Typo, ""),
      ("[All]\n" & Typo & Valid, ""),
      ("[All]\n" & Typo, "[All]\n" & Valid),
    ]:
      checkpoint toml & keyFile
      let (registry, _, vr) = apply(toml, keyFile = keyFile)
      check registry.targets == @["save"]
      check registry.targets(EditorMode.Insert).len == 0
      check vr.errors.mapIt(it.name) == @["All.Insert.C-a", "All.<C-a>"]
      check "C-a is the same key and is used" in vr.toErrorMessages[1]

  test "the same thing written in another form is not reported":
    for (first, last) in [
      ("\"g g\"", "{ keys = \"g g\" }"),
      ("\"save\"", "{ command = \"save\", noremap = false }"),
      ("\"save out.txt\"", "{ command = \"save\", args = [\"out.txt\"] }"),
      ("\"save out.txt\"", "\"w out.txt\""),
      ("\"save\"", "\"w\""),
      ("\"w\"", "\"save\""),
      ("\"switch-to-visual\"", "\"mode_switch visual\""),
      ("\"mode_switch insert\"", "\"mode_switch Insert\""),
      ("\"switch-to-insert\"", "\"mode_switch insert\""),
      ("\"switch-to-search\"", "\"overlay_switch search\""),
      ("\"q\"", "\"quit\""),
      ("\"bn\"", "\"bnext\""),
      ("\"save-and-quit\"", "\"wq\""),
      ("\"file-close\"", "\"bd\""),
      ("\"save-if-modified-and-quit\"", "\"x\""),
      ("\"window-quit\"", "\"q\""),
      ("\"file-open\"", "\"filer-open\""),
      ("\"terminal make test\"", "{ command = \"terminal\", args = [\"make test\"] }"),
      ("\"bd My Notes.txt\"", "{ command = \"bd\", args = [\"My Notes.txt\"] }"),
      ("\"move-right\"", "\"visual-move-right\""),
    ]:
      checkpoint last
      check apply("[Normal]\n\"Tab\" = " & first & "\n\"C-i\" = " & last & "\n").vr.errors.len ==
        0

  test "a difference in what it does is reported":
    for (first, last) in [
      ("\"g g\"", "{ keys = \"g g\", noremap = false }"),
      ("\"save a\"", "\"save b\""),
      ("\"mode_switch insert\"", "\"mode_switch visual\""),
      ("\"save\"", "{ keys = \"save\" }"),
      ("\"q\"", "\"qa\""),
      ("\"save\"", "\"w a\""),
      ("\"close-window\"", "\"q\""),
      ("\"terminal make test\"", "\"terminal make\""),
      ("\"bd a b\"", "\"bd a\""),
      ("\"move-right\"", "\"visual-move-left\""),
      ("\"switch-to-search-backward\"", "\"overlay_switch search\""),
    ]:
      checkpoint last
      check apply("[Normal]\n\"Tab\" = " & first & "\n\"C-i\" = " & last & "\n").vr.errors.len ==
        1

  test "switch-to-visual and mode_switch visual differ in Visual mode":
    for section in ["Visual", "VisualAll", "All"]:
      checkpoint section
      let (_, _, vr) = apply(
        "[" & section &
          "]\n\"Tab\" = \"switch-to-visual\"\n\"C-i\" = \"mode_switch visual\"\n"
      )
      check vr.errors.mapIt(it.name) == @[section & ".Tab"]

  test "switch-to-visual* and mode_switch differ only where the first ends the mode":
    for (section, target, errors) in [
      ("VisualLine", "visual", 0),
      ("VisualBlock", "visual", 0),
      ("VisualLine", "visual-line", 1),
      ("VisualBlock", "visual-line", 0),
      # VisualLine falls back to the mappings of Visual.
      ("Visual", "visual-line", 1),
    ]:
      checkpoint section & " " & target
      let (_, _, vr) = apply(
        "[" & section & "]\n\"Tab\" = \"switch-to-" & target &
          "\"\n\"C-i\" = \"mode_switch " & target.replace("-") & "\"\n"
      )
      check vr.errors.len == errors

  test "save and w differ in Insert and Replace mode":
    # They run only the `:` form.
    for section in ["Insert", "Replace"]:
      for (first, last) in [("w", "save"), ("save", "w"), ("wq", "save-and-quit")]:
        checkpoint section & " " & first & " " & last
        let (_, _, vr) = apply(
          "[" & section & "]\n\"Tab\" = \"" & first & "\"\n\"C-i\" = \"" & last & "\"\n"
        )
        check vr.errors.mapIt(it.name) == @[section & ".Tab"]

  test "the configured aliases tell what a `:` command runs":
    let parser = newBuiltinCommandLineParser()
    parser.addAlias("q", claQuitAll)
    parser.removeAlias("w")
    for (first, last, errors) in [
      ("quit", "q", 1), ("qa", "q", 0), ("save", "w", 1), ("w", "w", 0)
    ]:
      checkpoint first & " " & last
      let (_, _, vr) = apply(
        "[Normal]\n\"Tab\" = \"" & first & "\"\n\"C-i\" = \"" & last & "\"\n",
        parser = parser,
      )
      check vr.errors.len == errors

  test "newEditorRegistries compares mappings with the configured aliases":
    var cfg = newEditorConfig()
    cfg.commandAliases["q"] = UserCommandEntry(command: "quitall")
    cfg.keyMapping.perMode[EditorMode.Normal]["Tab"] = entry("quit")
    cfg.keyMapping.perMode[EditorMode.Normal]["C-i"] = entry("q")
    var vr = newValidationResult()
    discard newEditorRegistries(cfg, vr)
    check vr.errors.mapIt(it.name) == @["Normal.Tab"]

  test "a likely command typo is reported under a same name in keybindings.toml":
    let (registry, _, vr) =
      apply("[Normal]\n\"Tab\" = \"sav\"\n", keyFile = "[Normal]\n\"Tab\" = \"quit\"\n")
    check registry.targets == @["quit"]
    check vr.errors.mapIt(it.name) == @["Normal.Tab"]
    check "the entry of keybindings.toml is used" in vr.toErrorMessages[0]

  test "a refused entry of keybindings.toml leaves the same name of moerc.toml":
    let (registry, _, vr) = apply(
      "[Normal]\n\"Tab\" = \"save\"\n",
      keyFile = "[Normal]\n\"Tab\" = \"mode_switch nosuch\"\n",
    )
    check registry.targets == @["save"]
    check vr.errors.mapIt(it.name) == @["Normal.Tab"]

  test "a refused entry of moerc.toml is not reported where keybindings.toml wins":
    for lhs in ["Tab", "C-i"]:
      checkpoint lhs
      let (registry, _, vr) = apply(
        "[Normal]\n\"" & lhs & "\" = \"buffer-next-tab\"\n",
        keyFile = "[Normal]\n\"Tab\" = \"bnext\"\n",
      )
      check registry.targets == @["bnext"]
      check vr.errors.len == 0

  test "a refused entry of moerc.toml is reported where keybindings.toml is refused":
    let (_, _, vr) = apply(
      "[Normal]\n\"Tab\" = \"buffer-next-tab\"\n",
      keyFile = "[Normal]\n\"Tab\" = \"mode_switch nosuch\"\n",
    )
    check vr.errors.mapIt(it.name) == @["Normal.Tab", "Normal.Tab"]

  test "a refused entry is reported when the same file maps the key too":
    let (registry, _, vr) =
      apply("[Normal]\n\"Tab\" = \"buffer-next-tab\"\n\"C-i\" = \"bnext\"\n")
    check registry.targets == @["bnext"]
    check vr.errors.mapIt(it.name) == @["Normal.Tab"]

  test "mapped to the same thing is not reported":
    let (registry, _, vr) =
      apply("[Normal]\n\"Tab\" = \"jump-forward\"\n\"C-i\" = \"jump-forward\"\n")
    check registry.targets == @["jump-forward"]
    check vr.errors.len == 0

  test "keybindings.toml wins over moerc.toml without a report":
    let (registry, km, vr) = apply(
      "[Normal]\n\"Tab\" = \"save\"\n\"C-i\" = \"jump-forward\"\n",
      keyFile = "[Normal]\n\"Tab\" = \"quit\"\n",
    )
    check registry.targets == @["quit"]
    check vr.errors.len == 0
    check toSeq(km.perMode[EditorMode.Normal].keys) == @["Tab", "C-i"]

  test "in All it is reported once":
    let (registry, _, vr) = apply("[All]\n\"Tab\" = \"save\"\n\"C-i\" = \"quit\"\n")
    check registry.targets == @["quit"]
    check registry.targets(EditorMode.Insert) == @["quit"]
    check vr.errors.len == 1
    check vr.errors[0].name == "All.Tab"

  test "one still used in a mode of All is kept":
    # Insert refuses a command on C-a, but takes keys.
    let (registry, km, vr) = apply("[All]\n\"C-a\" = \"Home\"\n\"<C-a>\" = \"save\"\n")
    check registry.targets == @["save"]
    check registry.targets(EditorMode.Insert) == @["Home"]
    check km.all.len == 2
    check vr.errors.len == 1
    check vr.errors[0].name == "All.Insert.<C-a>"

  test "entries of different sections or keys are not reported":
    check apply("[All]\n\"Tab\" = \"save\"\n[Normal]\n\"C-i\" = \"quit\"\n").vr.errors.len ==
      0
    check apply(
      "[Normal]\n\"<leader>w\" = \"save\"\n'\\w' = \"quit\"\n", leader = "Space"
    ).vr.errors.len == 0

suite "editor_init: reapplyKeyMappings (config reload)":
  test "resets to the configured state, dropping session :nmap and removed entries":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()

    # A session-style runtime mapping (as if added via :nmap) ...
    discard registry.addRuntimeMapping(Normal, "Z", "save")
    # ... plus an initial config mapping.
    var km1 = newEditorConfig().keyMapping
    km1.perMode[Normal]["C-s"] = entry("save")
    var vr1 = newValidationResult()
    registry.applyKeyMappings(km1, vr1)

    # Reload with a different config: C-s removed, C-q added.
    var km2 = newEditorConfig().keyMapping
    km2.perMode[Normal]["C-q"] = entry("quit-force")
    var vr2 = newValidationResult()
    registry.reapplyKeyMappings(km2, vr2)
    check not vr2.hasErrors

    var hasCq, hasCs, hasZ = false
    for m in registry.runtimeMappings[Normal]:
      if m.triggerKeys == parseKeyString("C-q"):
        hasCq = true
      if m.triggerKeys == parseKeyString("C-s"):
        hasCs = true
      if m.triggerKeys == parseKeyString("Z"):
        hasZ = true
    check hasCq # newly configured mapping is present
    check not hasCs # removed from config -> gone after reload
    check not hasZ # session :nmap -> reset to configured state

suite "editor_init: bare RHS command-typo warning":
  test "identifier-like unknown RHS warns but is still applied as a key sequence":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    var km = newEditorConfig().keyMapping
    km.perMode[Normal]["S-j"] = entry("bnxt") # looks like a command, unregistered
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check vr.hasErrors # warning surfaced
    # ... but the mapping is still applied (as a key sequence), not dropped.
    var found = false
    for m in registry.runtimeMappings[Normal]:
      if m.triggerKeys == parseKeyString("S-j"):
        found = true
        check m.kind == rmkKeySequence
    check found

  test "special-key RHS does not warn":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    var km = newEditorConfig().keyMapping
    km.perMode[Normal]["C-x"] = entry("Escape")
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check not vr.hasErrors

  test "registered command RHS does not warn":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    var km = newEditorConfig().keyMapping
    km.perMode[Normal]["C-x"] = entry("save")
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check not vr.hasErrors

  test "apply error labels use the section name, not a KeyMapping prefix":
    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    var km = newEditorConfig().keyMapping
    km.perMode[Normal]["S-j"] = entry("bnxt") # per-mode -> label "Normal.S-j"
    km.all["S-k"] = entry("bnyt") # All section -> label "All.<mode>.S-k"
    var vr = newValidationResult()
    registry.applyKeyMappings(km, vr)

    check vr.hasErrors
    var hasNormalLabel, hasAllLabel = false
    for e in vr.errors:
      check not e.name.startsWith("KeyMapping") # no phantom prefix
      if e.name == "Normal.S-j":
        hasNormalLabel = true
      if e.name.startsWith("All.") and e.name.endsWith(".S-k"):
        hasAllLabel = true
    check hasNormalLabel
    check hasAllLabel

suite "config_loader: shipped example keybindings.toml":
  test "example/keybindings.toml loads and applies cleanly":
    # The dedicated keymap file format example must stay valid (no load errors,
    # no unknown commands / typos at apply time). Replaces the deleted #2851
    # check for the old [[keybinding]] example.
    let path = currentSourcePath().parentDir.parentDir / "example" / "keybindings.toml"
    check fileExists(path)

    var km = newEditorConfig().keyMapping
    var vr = newValidationResult()
    # A dedicated keymap file is the whole top-level table (mode sections).
    loadKeyMappingConfig(parseFile(path).getTable(), km, vr)
    check not vr.hasErrors

    let registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    registry.applyKeyMappings(km, vr)
    check not vr.hasErrors

suite "config_loader: dedicated keymap file":
  test "loadKeyMappingFile reads top-level mode sections from the XDG path":
    let tmp = getTempDir() / "moe_keymap_file_test"
    removeDir(tmp)
    createDir(tmp / "moe")
    writeFile(
      tmp / "moe" / "keybindings.toml",
      "[Normal]\njj = \"Escape\"\nx = { keys = \"dd\", noremap = false }\n",
    )
    let
      hadXdg = existsEnv("XDG_CONFIG_HOME")
      oldXdg = getEnv("XDG_CONFIG_HOME")
    putEnv("XDG_CONFIG_HOME", tmp)
    try:
      var km = newEditorConfig().keyMapping
      var vr = newValidationResult()
      loadKeyMappingFile(km, vr)
      check not vr.hasErrors
      check km.perMode[Normal]["jj"].rhs == "Escape"
      check km.perMode[Normal]["x"].rhsForm == rfKeys
      check km.perMode[Normal]["x"].noremap == false
    finally:
      if hadXdg:
        putEnv("XDG_CONFIG_HOME", oldXdg)
      else:
        delEnv("XDG_CONFIG_HOME")
      removeDir(tmp)

  test "loadKeyMappingFile ignores keybindings.toml in the current directory":
    # A cloned repository must not be able to inject key mappings.
    let
      tmp = getTempDir() / "moe_keymap_cwd_test"
      configHome = tmp / "home"
      projectDir = tmp / "project"
    removeDir(tmp)
    createDir(configHome)
    createDir(projectDir)
    writeFile(projectDir / "keybindings.toml", "[Normal]\njj = \"Escape\"\n")
    let
      hadXdg = existsEnv("XDG_CONFIG_HOME")
      oldXdg = getEnv("XDG_CONFIG_HOME")
      oldHome = getEnv("HOME")
      oldDir = getCurrentDir()
    putEnv("XDG_CONFIG_HOME", configHome / ".config")
    putEnv("HOME", configHome)
    setCurrentDir(projectDir)
    try:
      check getKeyMappingFilePath() == ""
      var km = newEditorConfig().keyMapping
      var vr = newValidationResult()
      loadKeyMappingFile(km, vr)
      check not vr.hasErrors
      check "jj" notin km.perMode[Normal]
    finally:
      setCurrentDir(oldDir)
      putEnv("HOME", oldHome)
      if hadXdg:
        putEnv("XDG_CONFIG_HOME", oldXdg)
      else:
        delEnv("XDG_CONFIG_HOME")
      removeDir(tmp)

  test "dedicated-file error labels match top-level sections (no KeyMapping prefix)":
    let toml = parseString(
      """
[Normal]
"C-1" = "save"

[Bogus]
"x" = "y"
"""
    )
    var km = newEditorConfig().keyMapping
    var vr = newValidationResult()
    loadKeyMappingConfig(toml.getTable(), km, vr, section = "")

    check vr.hasErrors
    var foundBogus, foundNormalC1 = false
    for e in vr.errors:
      check not e.name.startsWith("KeyMapping") # no phantom prefix
      if e.name == "Bogus":
        foundBogus = true
      if e.name == "Normal.C-1":
        foundNormalC1 = true
    check foundBogus # unknown top-level section
    check foundNormalC1 # bad LHS reported at its real path

  test "every EditorMode member is accepted as a [KeyMapping.<mode>] section":
    # Guards against the pre-refactor drift where the section allowlist was
    # a hand-written array parallel to EditorMode: a new enum member had to be
    # mirrored into the allowlist or its section would be silently rejected as
    # an unknown key.
    var lines: seq[string]
    for m in EditorMode:
      lines.add "[" & $m & "]"
      lines.add "\"j\" = \"down\""
    let toml = parseString(lines.join("\n"))
    var km = newEditorConfig().keyMapping
    var vr = newValidationResult()
    loadKeyMappingConfig(toml.getTable(), km, vr, section = "")

    check not vr.hasErrors
    for m in EditorMode:
      check km.perMode[m].getOrDefault("j").rhs == "down"
