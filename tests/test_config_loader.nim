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

import std/[unittest, os, strutils, tables, options, sequtils, json]

import pkg/results

import
  ../src/moepkg/[config_loader, config, config_dir, config_sources, color, theme, modes]

import config_test_helper

when defined(moe.matter) or defined(features.moe.matter):
  import ../src/moepkg/syntax/[matter_backend, tokenizer]
  import matter_test_grammars

var testFileCounter {.global.} = 0

# Helper proc to load config from a TOML string using a temp file
proc loadFromTomlString(tomlStr: string): (EditorConfig, ValidationResult) =
  inc testFileCounter
  let testFile = getTempDir() / "moe_test_config_" & $testFileCounter & ".toml"
  writeFile(testFile, tomlStr)
  defer:
    removeFile(testFile)

  let loadResult = loadConfigFromToml(testFile)
  if loadResult.isOk:
    return loadResult.get
  else:
    # Return defaults with an error in validation result
    var vr = newValidationResult()
    vr.addError("parse", loadResult.error, "valid TOML")
    return (newEditorConfig(), vr)

suite "Config Validation - SettingIssue and ValidationResult":
  test "Empty validation result has no errors":
    let vr = newValidationResult()
    check not vr.hasErrors

  test "Adding error creates error entry":
    var vr = newValidationResult()
    vr.addError("Standard.tabStop", "0", "integer >= 1")
    check vr.hasErrors
    check vr.errors.len == 1
    check vr.errors[0].name == "Standard.tabStop"
    check vr.errors[0].val == "0"
    check vr.errors[0].expected == "integer >= 1"

  test "toMessage generates readable message":
    let item =
      SettingIssue(name: "Standard.tabStop", val: "invalid", expected: "integer >= 1")
    let msg = item.toMessage
    check "Standard.tabStop" in msg
    check "invalid" in msg
    check "integer >= 1" in msg

suite "Config Validation - Standard section validKeys completeness":
  test "All StandardConfig fields are accepted in TOML":
    ## Every field in StandardConfig should be loadable from TOML without
    ## triggering an "unknown key" warning. The validKeys list is derived from
    ## the type by generateConfigLoader, so adding a field keeps this passing;
    ## this test guards against the macro/type wiring regressing.
    let tomlStr = """
[Standard]
number = true
statusLine = true
syntax = true
indentationLines = true
tabStop = 4
shiftWidth = 0
softTabStop = 0
expandTab = false
sidebar = true
autoCloseParen = true
autoIndent = true
ignorecase = true
smartcase = true
forceInsertMode = false
disableChangeCursor = false
defaultCursor = "terminalDefault"
normalModeCursor = "blinkBlock"
insertModeCursor = "blinkIbeam"
liveReloadOfConf = false
incrementalSearch = true
popupWindowInExmode = true
autoDeleteParen = true
liveReloadOfFile = true
colorMode = "24bit"
mouse = false
mouseScrollMovesCursor = true
lineWrap = true
timeoutlen = 1000
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors

  test "All StandardConfig fields round-trip through save/load":
    ## Set every field to a non-default value, save, reload, and verify.
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_standard_roundtrip_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.standard.number = false
    config.standard.statusLine = false
    config.standard.syntax = false
    config.standard.indentationLines = false
    config.standard.tabStop = 8
    config.standard.shiftWidth = 4
    config.standard.softTabStop = 4
    config.standard.expandTab = true
    config.standard.sidebar = false
    config.standard.autoCloseParen = false
    config.standard.autoIndent = false
    config.standard.ignorecase = false
    config.standard.smartcase = false
    config.standard.forceInsertMode = true
    config.standard.disableChangeCursor = true
    config.standard.liveReloadOfConf = true
    config.standard.incrementalSearch = false
    config.standard.popupWindowInExmode = false
    config.standard.autoDeleteParen = false
    config.standard.liveReloadOfFile = false
    config.standard.mouse = true
    config.standard.mouseScrollMovesCursor = false
    config.standard.lineWrap = false
    config.standard.timeoutlen = 500
    config.theme.kind = tkDefault
    config.theme.path = ""

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors

    check loaded.standard.number == false
    check loaded.standard.statusLine == false
    check loaded.standard.syntax == false
    check loaded.standard.indentationLines == false
    check loaded.standard.tabStop == 8
    check loaded.standard.shiftWidth == 4
    check loaded.standard.softTabStop == 4
    check loaded.standard.expandTab == true
    check loaded.standard.sidebar == false
    check loaded.standard.autoCloseParen == false
    check loaded.standard.autoIndent == false
    check loaded.standard.ignorecase == false
    check loaded.standard.smartcase == false
    check loaded.standard.forceInsertMode == true
    check loaded.standard.disableChangeCursor == true
    check loaded.standard.liveReloadOfConf == true
    check loaded.standard.incrementalSearch == false
    check loaded.standard.popupWindowInExmode == false
    check loaded.standard.autoDeleteParen == false
    check loaded.standard.liveReloadOfFile == false
    check loaded.standard.mouse == true
    check loaded.standard.mouseScrollMovesCursor == false
    check loaded.standard.lineWrap == false
    check loaded.standard.timeoutlen == 500

suite "Config Validation - Standard section":
  test "Valid Standard config passes validation":
    let tomlStr = """
[Standard]
number = true
tabStop = 4
colorMode = "24bit"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.number == true
    check config.standard.tabStop == 4
    check config.standard.colorMode == cm24bit

  test "lineWrap loads from TOML":
    let tomlStr = """
[Standard]
lineWrap = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.lineWrap == false

  test "lineWrap defaults to true when not specified":
    let tomlStr = """
[Standard]
number = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.lineWrap == true

  test "mouseScrollMovesCursor defaults to true and loads from TOML":
    check loadFromTomlString("[Standard]\nnumber = true\n")[0].standard.mouseScrollMovesCursor
    let (config, vr) =
      loadFromTomlString("[Standard]\nmouseScrollMovesCursor = false\n")
    check not vr.hasErrors
    check not config.standard.mouseScrollMovesCursor

  test "timeoutlen loads from TOML":
    let tomlStr = """
[Standard]
timeoutlen = 500
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.timeoutlen == 500

  test "timeoutlen defaults to 1000 when not specified":
    let tomlStr = """
[Standard]
number = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.timeoutlen == 1000

  test "timeoutlen = 0 is valid (no timeout)":
    let tomlStr = """
[Standard]
timeoutlen = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.timeoutlen == 0

  test "leader loads from TOML, a backslash by default":
    check newEditorConfig().standard.leader == "\\"
    let (config, vr) = loadFromTomlString("[Standard]\nleader = \"Space\"\n")
    check not vr.hasErrors
    check config.standard.leader == "Space"

  test "a leader that names no key is reported and the default kept":
    for leader in ["C-1", "<leader>"]:
      checkpoint leader
      let (config, vr) = loadFromTomlString("[Standard]\nleader = \"" & leader & "\"\n")
      check vr.errors.len == 1
      check vr.errors[0].name == "Standard.leader"
      check config.standard.leader == "\\"

  test "<leader> is taken in [KeyMapping], a mistyped one reported":
    let (config, vr) = loadFromTomlString(
      "[KeyMapping.Normal]\n\"<leader>w\" = \"save\"\n\"<laeder>q\" = \"quit\"\n"
    )
    check "<leader>w" in config.keyMapping.perMode[EditorMode.Normal]
    check vr.errors.len == 1
    check vr.errors[0].name == "KeyMapping.Normal.<laeder>q"

  test "an empty leader is the default, as in Vim":
    let (_, vr) = loadFromTomlString("[Standard]\nleader = \"\"\n")
    check not vr.hasErrors

  test "Vim's <C-S> in [KeyMapping], as the listing shows it, is not reported":
    for lhs in ["<C-S>", "<C-S>w"]:
      let (_, vr) =
        loadFromTomlString("[KeyMapping.Normal]\n\"" & lhs & "\" = \"save\"\n")
      check not vr.hasErrors
      check vr.toDeprecationMessages.len == 0

  test "Ctrl with an uppercase letter in [KeyMapping] is reported, still taken":
    let (config, vr) = loadFromTomlString("[KeyMapping.Normal]\n\"C-S\" = \"save\"\n")
    check "C-S" in config.keyMapping.perMode[EditorMode.Normal]
    check not vr.hasErrors
    check vr.toDeprecationMessages ==
      @["Deprecated key 'KeyMapping.Normal.C-S': C-S is the same key as C-s"]

  test "Ctrl with Shift and a letter in [KeyMapping] is reported, still taken":
    let (config, vr) = loadFromTomlString("[KeyMapping.Normal]\n\"C-S-v\" = \"save\"\n")
    check "C-S-v" in config.keyMapping.perMode[EditorMode.Normal]
    check vr.toDeprecationMessages ==
      @["Deprecated key 'KeyMapping.Normal.C-S-v': C-S-v is the same key as C-v"]

  test "the key a [KeyMapping] name is reported as keeps its Alt":
    for (name, key) in {
      "C-M-S-s": "C-M-s", "M-C-V": "C-M-v", "C-S-i": "Tab", "C-S-/": "C-_"
    }:
      checkpoint name
      let (_, vr) =
        loadFromTomlString("[KeyMapping.Normal]\n\"" & name & "\" = \"save\"\n")
      check vr.toDeprecationMessages ==
        @[
          "Deprecated key 'KeyMapping.Normal." & name & "': " & name &
            " is the same key as " & key
        ]

  test "timeoutlen negative value is detected":
    let tomlStr = """
[Standard]
timeoutlen = -1
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Standard.timeoutlen" in vr.errors[0].name
    check config.standard.timeoutlen == 1000 # Default value

  test "Invalid bool type is detected":
    let tomlStr = """
[Standard]
number = "true"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.len == 1
    check "Standard.number" in vr.errors[0].name

  test "shiftWidth loads from TOML":
    let tomlStr = """
[Standard]
shiftWidth = 4
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.shiftWidth == 4

  test "softTabStop loads from TOML":
    let tomlStr = """
[Standard]
softTabStop = 4
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.softTabStop == 4

  test "shiftWidth defaults to 0 when not specified":
    let tomlStr = """
[Standard]
number = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.shiftWidth == 0

  test "softTabStop defaults to 0 when not specified":
    let tomlStr = """
[Standard]
number = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.softTabStop == 0

  test "Invalid shiftWidth (negative) is detected":
    let tomlStr = """
[Standard]
shiftWidth = -1
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check config.standard.shiftWidth == 0 # Default value

  test "Invalid softTabStop (negative) is detected":
    let tomlStr = """
[Standard]
softTabStop = -1
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check config.standard.softTabStop == 0 # Default value

  test "Invalid tabStop (zero) is detected":
    let tomlStr = """
[Standard]
tabStop = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Standard.tabStop" in vr.errors[0].name
    # Invalid value should be skipped, default used
    check config.standard.tabStop == 2 # Default value

  test "Invalid tabStop (negative) is detected":
    let tomlStr = """
[Standard]
tabStop = -1
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Standard.tabStop" in vr.errors[0].name
    check config.standard.tabStop == 2 # Default value

  test "Invalid colorMode enum is detected":
    let tomlStr = """
[Standard]
colorMode = "invalid"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Standard.colorMode" in vr.errors[0].name
    check config.standard.colorMode == cm24bit # Default value

  test "Invalid cursorType enum is detected":
    let tomlStr = """
[Standard]
defaultCursor = "invalid"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Standard.defaultCursor" in vr.errors[0].name
    check config.standard.defaultCursor == ctTerminalDefault # Default value

suite "Config Validation - BufferBackend section":
  test "Valid bufferBackend auto":
    let tomlStr = """
[BufferBackend]
kind = "auto"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.bufferBackend.kind == bbcAuto

  test "Valid bufferBackend gapBuffer":
    let tomlStr = """
[BufferBackend]
kind = "gapBuffer"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.bufferBackend.kind == bbcGapBuffer

  test "Valid bufferBackend sqrtDecomp":
    let tomlStr = """
[BufferBackend]
kind = "sqrtDecomp"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.bufferBackend.kind == bbcSqrtDecomp

  test "Valid bufferBackend rope":
    let tomlStr = """
[BufferBackend]
kind = "rope"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.bufferBackend.kind == bbcRope

  test "Valid bufferBackend pieceTable":
    let tomlStr = """
[BufferBackend]
kind = "pieceTable"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.bufferBackend.kind == bbcPieceTable

  test "Invalid bufferBackend enum is detected":
    let tomlStr = """
[BufferBackend]
kind = "invalid"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "BufferBackend.kind" in vr.errors[0].name
    check config.bufferBackend.kind == bbcAuto # Default value

suite "Config Validation - Clipboard section":
  test "Valid Clipboard config passes validation":
    let tomlStr = """
[Clipboard]
enable = true
tool = "xsel"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.clipboard.enable == true
    check config.clipboard.tool == cbtXsel

  test "Invalid clipboard tool is detected":
    let tomlStr = """
[Clipboard]
tool = "invalid"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Clipboard.tool" in vr.errors[0].name
    # Default value depends on system (detectClipboardTool), just check it's a valid enum
    check config.clipboard.tool in {cbtXsel, cbtXclip, cbtWlClipboard}

suite "Config Validation - AutoBackup section":
  test "Valid AutoBackup config passes validation":
    let tomlStr = """
[AutoBackup]
enable = true
idleTime = 10
interval = 5
dirToExclude = ["/etc", "/tmp"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.autoBackup.enable == true
    check config.autoBackup.idleTime == 10
    check config.autoBackup.interval == 5
    check config.autoBackup.dirToExclude == @["/etc", "/tmp"]

  test "Invalid idleTime (zero) is detected":
    let tomlStr = """
[AutoBackup]
idleTime = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "AutoBackup.idleTime" in vr.errors[0].name
    check config.autoBackup.idleTime == 10 # Default value

  test "Invalid dirToExclude type (not array) is detected":
    let tomlStr = """
[AutoBackup]
dirToExclude = "/etc"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "AutoBackup.dirToExclude" in vr.errors[0].name

suite "Config Validation - SmoothScroll section":
  test "Valid SmoothScroll config passes validation":
    let tomlStr = """
[SmoothScroll]
enable = true
friction = 80.0
airDrag = 2.0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.smoothScroll.enable == true
    check config.smoothScroll.friction == 80.0
    check config.smoothScroll.airDrag == 2.0

  test "Negative friction is detected":
    let tomlStr = """
[SmoothScroll]
friction = -1.0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "SmoothScroll.friction" in vr.errors[0].name
    check config.smoothScroll.friction == 80.0 # Default value

suite "Config Validation - Highlight section":
  test "matter backend loads from TOML":
    let content = """
[Highlight]
backend = "matter"
"""
    let (config, vr) = loadFromTomlString(content)
    check not vr.hasErrors
    check config.highlight.backend == hbMatter

  test "uri loads from TOML":
    let content = """
[Highlight]
uri = false
"""
    let (config, vr) = loadFromTomlString(content)
    check not vr.hasErrors
    check config.highlight.uri == false

  test "invalid backend is rejected":
    let content = """
[Highlight]
backend = "unknown"
"""
    let (_, vr) = loadFromTomlString(content)
    check vr.hasErrors

  when defined(moe.matter) or defined(features.moe.matter):
    test "Matter grammar files resolve from the moerc directory":
      inc testFileCounter
      let
        directory = getTempDir() / "moe_matter_config_" & $testFileCounter
        grammarPath = directory / "nim.tmLanguage.json"
        configPath = directory / "moerc.toml"
      createDir(directory)
      defer:
        removeFile(configPath)
        removeFile(grammarPath)
        removeDir(directory)
      writeFile(grammarPath, NimMatterGrammar)
      writeFile(
        configPath,
        """
[Highlight]
backend = "matter"
matterGrammarFiles = ["nim.tmLanguage.json"]
""",
      )

      let loaded = loadConfigFromToml(configPath)
      require loaded.isOk
      let (config, vr) = loaded.get
      check not vr.hasErrors
      check config.highlight.backend == hbMatter
      check config.highlight.matterGrammarSet.matterSupports(langNim)
      check not config.highlight.matterGrammarSet.matterSupports(langRust)

    test "Matter grammar paths cannot escape the moerc directory":
      inc testFileCounter
      let
        directory = getTempDir() / "moe_matter_escape_" & $testFileCounter
        configPath = directory / "moerc.toml"
      createDir(directory)
      defer:
        removeFile(configPath)
        removeDir(directory)
      writeFile(
        configPath,
        """
[Highlight]
backend = "matter"
matterGrammarFiles = ["../outside.tmLanguage.json"]
""",
      )

      let loaded = loadConfigFromToml(configPath)
      require loaded.isOk
      let (_, vr) = loaded.get
      check vr.hasErrors
      check vr.errors.anyIt(it.name == "Highlight.matterGrammarFiles")

  test "Valid Highlight config passes validation":
    let tomlStr = """
[Highlight]
currentLine = true
reservedWord = ["TODO", "FIXME"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.highlight.currentLine == true
    check config.highlight.reservedWord == @["TODO", "FIXME"]

  test "findCharHighlight loads from TOML":
    let tomlStr = """
[Highlight]
findCharHighlight = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.highlight.findCharHighlight == false

  test "Invalid reservedWord (not array) is detected":
    let tomlStr = """
[Highlight]
reservedWord = "TODO"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Highlight.reservedWord" in vr.errors[0].name

  test "colorCodeHighlight loads true from TOML":
    let tomlStr = """
[Highlight]
colorCodeHighlight = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.highlight.colorCodeHighlight == true

  test "colorCodeHighlight loads false from TOML":
    let tomlStr = """
[Highlight]
colorCodeHighlight = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.highlight.colorCodeHighlight == false

  test "colorCodeHighlight defaults to true":
    let tomlStr = """
[Highlight]
currentLine = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.highlight.colorCodeHighlight == true

suite "Config Validation - LSP section":
  test "Valid LSP config passes validation":
    let tomlStr = """
[Lsp]
enable = true
timeout = 5000

[Lsp.Completion]
enable = true

[Lsp.Definition]
enable = true
openWindow = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.lsp.enable == true
    check config.lsp.timeout == 5000
    check config.lsp.completion.enable == true
    check config.lsp.definition.enable == true
    check config.lsp.definition.openWindow == false

  test "Invalid LSP timeout is detected":
    let tomlStr = """
[Lsp]
timeout = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Lsp.timeout" in vr.errors[0].name
    check config.lsp.timeout == 30000 # Default value

  test "Negative LSP timeout is rejected":
    let tomlStr = """
[Lsp]
timeout = -1
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Lsp.timeout" in vr.errors[0].name
    check config.lsp.timeout == 30000 # Default value

  test "Loader accepts any positive LSP timeout (no upper bound)":
    # timeout has no upper bound anywhere: only correctness matters (> 0), and
    # any positive value is safe (no overflow/crash).
    for v in [1, 60001, 600000]:
      let tomlStr =
        """
[Lsp]
timeout = """ & $v & "\n"
      let (config, vr) = loadFromTomlString(tomlStr)
      check not vr.hasErrors
      check config.lsp.timeout == v

  test "Language server config validation":
    let tomlStr = """
[Lsp.nim]
extensions = [".nim"]
command = "nimlsp"
trace = "verbose"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.lsp.servers.hasKey("nim")
    check config.lsp.servers["nim"].extensions == @[".nim"]
    check config.lsp.servers["nim"].command == "nimlsp"
    check config.lsp.servers["nim"].trace == ltVerbose

  test "Invalid LSP trace level is detected":
    let tomlStr = """
[Lsp.nim]
trace = "invalid"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Lsp.nim.trace" in vr.errors[0].name
    check config.lsp.servers["nim"].trace == ltOff # Default value

  test "clientCommands loads in any language table":
    let tomlStr = """
[Lsp.rustdev]
command = "rust-analyzer"
clientCommands = ["rust-analyzer.runSingle", "rust-analyzer.debugSingle"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.len == 0
    check config.lsp.servers["rustdev"].clientCommands ==
      @["rust-analyzer.runSingle", "rust-analyzer.debugSingle"]

  test "a clientCommands entry moe cannot run is rejected":
    let tomlStr = """
[Lsp.rust]
clientCommands = ["rust-analyzer.showReferences", "rust-analyzer.runSingle"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.len == 1
    check vr.errors[0].kind == sikInvalidValue
    check vr.errors[0].name == "Lsp.rust.clientCommands[0]"
    check config.lsp.servers["rust"].clientCommands.len == 0

  test "deprecated rust-analyzer keys still add their client command":
    ## `false` is left alone: `:putConfigFile` used to write it for every language.
    let tomlStr = """
[Lsp.rust]
rustAnalyzerRunSingle = true
rustAnalyzerDebugSingle = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check vr.errors.len == 1
    check vr.errors[0].kind == sikDeprecated
    check vr.errors[0].name == "Lsp.rust.rustAnalyzerRunSingle"
    check config.lsp.servers["rust"].clientCommands == @["rust-analyzer.runSingle"]

  test "every deprecated key's notice suggests the same clientCommands":
    let tomlStr = """
[Lsp.rust]
rustAnalyzerRunSingle = true
rustAnalyzerDebugSingle = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    const suggestion =
      """use clientCommands = ["rust-analyzer.runSingle", "rust-analyzer.debugSingle"] instead"""
    check vr.errors.len == 2
    check vr.errors.allIt(it.kind == sikDeprecated and it.expected == suggestion)
    check config.lsp.servers["rust"].clientCommands ==
      @["rust-analyzer.runSingle", "rust-analyzer.debugSingle"]

  test "clientCommands, even empty, wins over the deprecated keys":
    let tomlStr = """
[Lsp.rust]
clientCommands = []
rustAnalyzerRunSingle = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.len == 1
    check vr.errors[0].kind == sikDeprecated
    check vr.errors[0].expected == "ignored because clientCommands is set"
    check config.lsp.servers["rust"].clientCommands.len == 0

  test "an invalid clientCommands still wins over the deprecated keys":
    let tomlStr = """
[Lsp.rust]
clientCommands = ["rust-analyzer.debugSingle", "typo"]
rustAnalyzerRunSingle = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.len == 2
    check vr.errors.countIt(it.kind == sikInvalidValue) == 1
    check vr.errors.countIt(it.kind == sikDeprecated) == 1
    check config.lsp.servers["rust"].clientCommands.len == 0

  test "a deprecated rust-analyzer key with a non-bool value is invalid":
    let tomlStr = """
[Lsp.rust]
rustAnalyzerRunSingle = "yes"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.len == 1
    check vr.errors[0].kind == sikInvalidValue
    check config.lsp.servers["rust"].clientCommands.len == 0

  test "Every feature sub-table is loaded":
    ## Every table must be accepted and must drive its own `enable`. Both
    ## values are exercised: one feature defaults to false, so a single pass
    ## cannot tell "loaded" from "left at its default".
    for want in [false, true]:
      var tomlStr = "[Lsp]\nenable = true\n"
      for name in LspFeatureTableNames:
        tomlStr &= "\n[Lsp." & name & "]\nenable = " & $want & "\n"

      let (config, vr) = loadFromTomlString(tomlStr)
      check not vr.hasErrors
      for name, value in fieldPairs(config.lsp):
        when value is LspFeatureConfig or value is LspOpenWindowConfig or
            value is LspDiagnosticsConfig or value is LspPopupConfig or
            value is LspSignatureHelpConfig:
          if value.enable != want:
            echo "Lsp feature table not loaded: " & name
          check value.enable == want

  test "Scalar value where a feature sub-table is expected is reported":
    ## `getTable` returns an empty default for a non-table and the name is a
    ## known key, so without a kind check the line would vanish with no notice.
    let tomlStr = """
[Lsp]
Hover = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.anyIt(
      it.kind == sikInvalidValue and it.name == "Lsp.Hover" and it.expected == "table"
    )
    check config.lsp.hover.enable # Default kept

  test "Unknown key inside a feature sub-table is reported under that table":
    let tomlStr = """
[Lsp.Hover]
enabel = true
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.anyIt(it.kind == sikUnknownKey and it.name == "Lsp.Hover.enabel")

  test "Misspelled feature table is not absorbed as a language server":
    ## `[Lsp.Completin]` has no language-server key, so it must surface as an
    ## unknown key rather than silently becoming a server entry.
    let tomlStr = """
[Lsp.Completin]
enable = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.anyIt(it.kind == sikUnknownKey and it.name == "Lsp.Completin")
    check not config.lsp.servers.hasKey("Completin")

  test "Negative Lsp.Diagnostics.autoHoverDelay is rejected":
    let tomlStr = """
[Lsp.Diagnostics]
autoHoverDelay = -1
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Lsp.Diagnostics.autoHoverDelay" in vr.errors[0].name
    check config.lsp.diagnostics.autoHoverDelay == 300 # Default value

suite "Config Validation - Lsp per-language feature tables":
  test "Feature tables under a language load as overrides":
    let tomlStr = """
[Lsp.rust.CodeLens]
enable = true

[Lsp.nim.Completion]
enable = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.lsp.languageFeatures["rust"] == {"CodeLens": true}.toTable
    check config.lsp.languageFeatures["nim"] == {"Completion": false}.toTable
    # No server key, so the server launch config is left alone.
    check not config.lsp.servers.hasKey("rust")
    check not config.lsp.servers.hasKey("nim")
    check not config.lsp.codeLens.enable

  test "Every feature name is accepted under a language":
    var tomlStr = ""
    for name in LspFeatureTableNames:
      tomlStr &= "[Lsp.rust." & name & "]\nenable = false\n\n"
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.lsp.languageFeatures["rust"].len == LspFeatureTableNames.len

  test "Server keys and feature tables share a language entry":
    let tomlStr = """
[Lsp.rust]
command = "ra"

[Lsp.rust.CodeLens]
enable = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.lsp.servers["rust"].command == "ra"
    check config.lsp.languageFeatures["rust"] == {"CodeLens": true}.toTable

  test "Feature tables under an unknown language are reported":
    let tomlStr = """
[Lsp.rsut.CodeLens]
enable = true

[Lsp.Rust.Hover]
enable = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.anyIt(it.kind == sikUnknownKey and it.name == "Lsp.rsut")
    check vr.errors.anyIt(it.kind == sikUnknownKey and it.name == "Lsp.Rust")
    check config.lsp.languageFeatures.len == 0
    check config.lsp.servers.len == 0

  test "Feature tables under a language with its own server load":
    let tomlStr = """
[Lsp.zig]
command = "zls"
extensions = ["zig"]

[Lsp.zig.Hover]
enable = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.lsp.languageFeatures["zig"] == {"Hover": false}.toTable

  test "Misspelled feature name under a language is reported":
    let tomlStr = """
[Lsp.rust.Completin]
enable = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.anyIt(it.kind == sikUnknownKey and it.name == "Lsp.rust.Completin")
    check not config.lsp.languageFeatures.hasKey("rust")
    check not config.lsp.servers.hasKey("rust")

  test "Keys other than enable are global only":
    let tomlStr = """
[Lsp.rust.Definition]
enable = false
openWindow = true

[Lsp.rust.Diagnostics]
autoHover = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.anyIt(
      it.kind == sikUnknownKey and it.name == "Lsp.rust.Definition.openWindow"
    )
    check vr.errors.anyIt(
      it.kind == sikUnknownKey and it.name == "Lsp.rust.Diagnostics.autoHover"
    )
    check config.lsp.languageFeatures["rust"] == {"Definition": false}.toTable

  test "Non-boolean enable is reported and sets nothing":
    let tomlStr = """
[Lsp.rust.Hover]
enable = "no"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.anyIt(
      it.kind == sikInvalidValue and it.name == "Lsp.rust.Hover.enable"
    )
    check not config.lsp.languageFeatures.hasKey("rust")

  test "Scalar where a feature table is expected is reported":
    let tomlStr = """
[Lsp.rust]
command = "ra"
Hover = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.anyIt(
      it.kind == sikInvalidValue and it.name == "Lsp.rust.Hover" and
        it.expected == "table"
    )
    check not config.lsp.languageFeatures.hasKey("rust")

  test "Unknown scalar beside a feature table is reported under the language":
    let tomlStr = """
[Lsp.rust]
extension = ["rs"]

[Lsp.rust.Hover]
enable = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.anyIt(it.kind == sikUnknownKey and it.name == "Lsp.rust.extension")
    check config.lsp.languageFeatures["rust"] == {"Hover": false}.toTable

suite "Config Validation - Multiple errors":
  test "Multiple errors are collected":
    let tomlStr = """
[Standard]
tabStop = 0
colorMode = "invalid"
number = "not_bool"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.len == 3

  test "Error messages are generated for all errors":
    let tomlStr = """
[Standard]
tabStop = 0
colorMode = "invalid"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    let messages = vr.toErrorMessages
    check messages.len == 2

suite "Config Loading - Integration":
  test "loadConfigFromToml with valid config":
    let testFile = getTempDir() / "moe_test_valid_config.toml"
    writeFile(
      testFile,
      """
[Standard]
number = true
tabStop = 4
colorMode = "24bit"

[Clipboard]
enable = true
tool = "xsel"
""",
    )
    defer:
      removeFile(testFile)

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (config, vr) = loadResult.get
    check not vr.hasErrors
    check config.standard.number == true
    check config.standard.tabStop == 4
    check config.standard.colorMode == cm24bit
    check config.clipboard.enable == true
    check config.clipboard.tool == cbtXsel

  test "loadConfigFromToml with invalid values uses defaults":
    let testFile = getTempDir() / "moe_test_invalid_config.toml"
    writeFile(
      testFile,
      """
[Standard]
tabStop = 0
colorMode = "invalid"
""",
    )
    defer:
      removeFile(testFile)

    # Should still load successfully, using defaults for invalid values
    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (config, vr) = loadResult.get
    check vr.hasErrors # Has validation errors
    check vr.errors.len == 2 # tabStop and colorMode
    check config.standard.tabStop == 2 # Default value (invalid value skipped)
    check config.standard.colorMode == cm24bit # Default value

  test "loadConfigFromToml with non-existent file returns defaults":
    let loadResult = loadConfigFromToml("/nonexistent/path/config.toml")
    check loadResult.isOk
    let (config, vr) = loadResult.get
    check not vr.hasErrors # No errors for non-existent file
    check config.standard.tabStop == 2 # Default value

suite "Config Validation - BuildOnSave section":
  test "Valid BuildOnSave config passes validation":
    let tomlStr = """
[BuildOnSave]
enable = true
command = "make build"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.buildOnSave.enable == true
    check config.buildOnSave.command == some("make build")

  test "Invalid enable type is detected":
    let tomlStr = """
[BuildOnSave]
enable = "true"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "BuildOnSave.enable" in vr.errors[0].name

  test "Invalid command type is detected":
    let tomlStr = """
[BuildOnSave]
command = 123
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "BuildOnSave.command" in vr.errors[0].name

  test "timeout is loaded and zero means no timeout":
    let tomlStr = """
[BuildOnSave]
timeout = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.buildOnSave.timeout == 0

  test "Invalid timeout (negative) is detected":
    let tomlStr = """
[BuildOnSave]
timeout = -5
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "BuildOnSave.timeout" in vr.errors[0].name
    check config.buildOnSave.timeout == 300 # Default value

suite "Config Validation - removed bufferCycleAcrossWindows":
  test "A saved true passes silently":
    let (_, vr) = loadFromTomlString("[Standard]\nbufferCycleAcrossWindows = true\n")
    check vr.errors.len == 0

  test "false is reported as removed":
    let (_, vr) = loadFromTomlString("[Standard]\nbufferCycleAcrossWindows = false\n")
    check not vr.hasErrors
    check vr.errors.len == 1
    check vr.errors[0].kind == sikDeprecated
    check vr.errors[0].name == "Standard.bufferCycleAcrossWindows"

  test "A value that is not a bool is an error":
    let (_, vr) = loadFromTomlString("[Standard]\nbufferCycleAcrossWindows = 1\n")
    check vr.hasErrors
    check vr.errors.len == 1
    check vr.errors[0].kind == sikInvalidValue

suite "Config Validation - StatusLine section":
  test "fullPath is read":
    let (config, vr) = loadFromTomlString("[StatusLine]\nfullPath = true\n")
    check vr.errors.len == 0
    check config.statusLine.fullPath == true

  test "A saved merge = true is read as multipleStatusLine = false":
    let tomlStr = """
[StatusLine]
multipleStatusLine = true
merge = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check vr.errors.len == 1
    check vr.errors[0].kind == sikDeprecated
    check vr.errors[0].name == "StatusLine.merge"
    check vr.errors[0].expected == "use multipleStatusLine = false instead"
    check config.statusLine.multipleStatusLine == false

  test "A saved merge = true alone also gives one status line":
    let tomlStr = """
[StatusLine]
merge = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.statusLine.multipleStatusLine == false

  test "A saved merge = false passes silently":
    let tomlStr = """
[StatusLine]
multipleStatusLine = true
merge = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.len == 0
    check config.statusLine.multipleStatusLine == true

  test "A merge that is not a bool is an error":
    let tomlStr = """
[StatusLine]
merge = 1
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.len == 1
    check vr.errors[0].kind == sikInvalidValue
    check vr.errors[0].name == "StatusLine.merge"
    check vr.errors[0].val == "1"
    check vr.errors[0].expected == "boolean (true/false)"
    check config.statusLine.multipleStatusLine == true

  test "Valid StatusLine config passes validation":
    let tomlStr = """
[StatusLine]
multipleStatusLine = true
mode = true
filename = true
changedMark = true
directory = true
gitChangedLines = true
gitBranchName = true
showGitInactive = false
showModeInactive = false
setupText = "{lineNumber}/{totalLines}"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.statusLine.multipleStatusLine == true
    check config.statusLine.mode == true
    check config.statusLine.setupText == "{lineNumber}/{totalLines}"

  test "Invalid setupText type is detected":
    let tomlStr = """
[StatusLine]
setupText = 123
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "StatusLine.setupText" in vr.errors[0].name

suite "Config Validation - Git section":
  test "Valid Git config passes validation":
    let tomlStr = """
[Git]
showChangedLine = true
updateInterval = 500
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.git.showChangedLine == true
    check config.git.updateInterval == 500

  test "Invalid updateInterval (zero) is detected":
    let tomlStr = """
[Git]
updateInterval = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Git.updateInterval" in vr.errors[0].name
    check config.git.updateInterval == 1000 # Default value

  test "Invalid updateInterval (negative) is detected":
    let tomlStr = """
[Git]
updateInterval = -1
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Git.updateInterval" in vr.errors[0].name
    check config.git.updateInterval == 1000 # Default value

suite "Config Validation - SyntaxChecker section":
  test "Valid SyntaxChecker config passes validation":
    let tomlStr = """
[SyntaxChecker]
enable = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.syntaxChecker.enable == true

  test "Invalid enable type is detected":
    let tomlStr = """
[SyntaxChecker]
enable = "yes"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "SyntaxChecker.enable" in vr.errors[0].name

  test "timeout is loaded and zero means no timeout":
    let tomlStr = """
[SyntaxChecker]
timeout = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.syntaxChecker.timeout == 0

  test "Invalid timeout (negative) is detected":
    let tomlStr = """
[SyntaxChecker]
timeout = -5
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "SyntaxChecker.timeout" in vr.errors[0].name
    check config.syntaxChecker.timeout == 60 # Default value

suite "Config Validation - Theme section":
  test "Valid Theme config with default kind passes validation":
    let tomlStr = """
[Theme]
kind = "default"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.theme.kind == tkDefault

  test "Invalid theme kind is detected":
    let tomlStr = """
[Theme]
kind = "invalid"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Theme.kind" in vr.errors[0].name
    check config.theme.kind == tkConfig # Default value

  test "A relative theme path is kept as written and taken from the config dir":
    withTempHome(tmpDir):
      let configFile = tmpDir / ".config" / "moe" / "moerc.toml"
      createDir(configFile.parentDir)
      writeFile(configFile, "[Theme]\nkind = \"config\"\npath = \"themes/dark.toml\"\n")
      let (config, _) = loadConfigFromToml(configFile).get
      check config.theme.path == "themes/dark.toml"
      check resolveThemePath(config.theme.path, configFile.parentDir) ==
        tmpDir / ".config" / "moe" / "themes" / "dark.toml"
      # A save writes it back as written.
      check saveConfigToToml(config, configFile).isOk
      check "path = \"themes/dark.toml\"" in readFile(configFile)

  test "A save to a relative path takes a relative theme path from its dir":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      let cwd = getCurrentDir()
      setCurrentDir(configDir)
      defer:
        setCurrentDir(cwd)
      let config = newEditorConfig()
      config.theme = ThemeConfig(kind: tkConfig, path: "themes/dark.toml")
      check saveConfigToToml(config, ConfigFileName).isOk
      check fileExists(configDir / ConfigFileName)

  test "A relative theme path stays put while moerc.toml is missing":
    withTempHome(tmpDir):
      let configFile = tmpDir / ".config" / "moe" / "moerc.toml"
      createDir(configFile.parentDir)
      writeFile(configFile, "[Theme]\n")
      # The XDG dir is searched first but has no moerc.toml.
      putEnv("XDG_CONFIG_HOME", tmpDir / "xdg")
      let sources = loadConfigSources().sources
      let expected = tmpDir / ".config" / "moe" / "themes" / "dark.toml"
      check resolveThemePath("themes/dark.toml", sources.configDir) == expected
      # As an editor that deletes before writing leaves it.
      removeFile(configFile)
      check resolveThemePath("themes/dark.toml", sources.configDir) == expected

  test "An absolute or home-relative theme path is kept as written":
    withTempHome(tmpDir):
      let configFile = tmpDir / "moerc.toml"
      writeFile(configFile, "[Theme]\nkind = \"config\"\npath = \"~/dark.toml\"\n")
      check loadConfigFromToml(configFile).get[0].theme.path == "~/dark.toml"

suite "Config Validation - AutoSave section":
  test "Valid AutoSave config passes validation":
    let tomlStr = """
[AutoSave]
enable = true
interval = 10
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.autoSave.enable == true
    check config.autoSave.interval == 10

  test "Invalid interval (zero) is detected":
    let tomlStr = """
[AutoSave]
interval = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "AutoSave.interval" in vr.errors[0].name
    check config.autoSave.interval == 5 # Default value

suite "Config Validation - Notification section":
  test "Valid Notification config passes validation":
    let tomlStr = """
[Notification]
screenNotifications = true
logNotifications = false
autoBackupScreenNotify = true
autoBackupLogNotify = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.notification.screenNotifications == true
    check config.notification.logNotifications == false
    check config.notification.autoBackupScreenNotify == true
    check config.notification.autoBackupLogNotify == false

  test "lspForcePopup config loads correctly":
    let tomlStr = """
[Notification]
lspForcePopup = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.notification.lspForcePopup == true

  test "lspForcePopup disabled":
    let tomlStr = """
[Notification]
lspForcePopup = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.notification.lspForcePopup == false

  test "Invalid bool type is detected":
    let tomlStr = """
[Notification]
screenNotifications = "yes"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Notification.screenNotifications" in vr.errors[0].name

suite "Config Validation - Filer section":
  test "Valid Filer config passes validation":
    let tomlStr = """
[Filer]
showIcons = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.filer.showIcons == true

  test "Invalid showIcons type is detected":
    let tomlStr = """
[Filer]
showIcons = "yes"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Filer.showIcons" in vr.errors[0].name

suite "Config Validation - Autocomplete section":
  test "Valid Autocomplete config passes validation":
    let tomlStr = """
[Autocomplete]
enable = true
windowBorder = false
lspOnlyAfterDot = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.autocomplete.enable == true
    check config.autocomplete.windowBorder == false
    check config.autocomplete.lspOnlyAfterDot == true

  test "Invalid enable type is detected":
    let tomlStr = """
[Autocomplete]
enable = 1
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Autocomplete.enable" in vr.errors[0].name

  test "Invalid after-dot completion option type is detected":
    let (_, vr) = loadFromTomlString("[Autocomplete]\nlspOnlyAfterDot = 1\n")
    check vr.hasErrors
    check "Autocomplete.lspOnlyAfterDot" in vr.errors[0].name

  test "Completion window sizes take cells or a share, and round-trip":
    let (config, vr) = loadFromTomlString(
      "[Autocomplete]\nwindowMaxHeight = \"50%\"\nwindowMinWidth = 40\nwindowMaxWidth = 40\n"
    )
    check not vr.hasErrors
    check config.autocomplete.windowMaxHeight == percentSize(50)
    check config.autocomplete.windowMinWidth == cellSize(40)
    check config.autocomplete.windowMaxWidth == cellSize(40)

    let path = getTempDir() / "moe_test_popup_size.toml"
    defer:
      removeFile(path)
    require saveConfigToToml(config, path).isOk
    let (again, againVr) = loadFromTomlString(readFile(path))
    check not againVr.hasErrors
    check again.autocomplete.windowMaxHeight == percentSize(50)
    check again.autocomplete.windowMinWidth == cellSize(40)
    check again.autocomplete.windowMaxWidth == cellSize(40)

  test "Invalid completion window sizes keep the defaults":
    for value in ["-1", "1.5", "true", "\"0%\"", "\"120%\"", "\"10\"", "\"x\""]:
      let (config, vr) =
        loadFromTomlString("[Autocomplete]\nwindowMaxHeight = " & value)
      check vr.hasErrors
      check "Autocomplete.windowMaxHeight" in vr.errors[0].name
      check config.autocomplete.windowMaxHeight == cellSize(0)

  test "A quoted number of cells is told to drop the quotes":
    let (_, vr) = loadFromTomlString("[Autocomplete]\nwindowMaxHeight = \"10\"")
    require vr.hasErrors
    check "unquoted integer" in vr.errors[0].expected

suite "Config Validation - Persist section":
  test "Valid Persist config passes validation":
    let tomlStr = """
[Persist]
commandHistory = true
commandHistoryLimit = 500
search = true
searchHistoryLimit = 500
cursorPosition = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.persist.commandHistory == true
    check config.persist.commandHistoryLimit == 500
    check config.persist.search == true
    check config.persist.searchHistoryLimit == 500
    check config.persist.cursorPosition == true

  test "Invalid commandHistoryLimit (zero) is detected":
    let tomlStr = """
[Persist]
commandHistoryLimit = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Persist.commandHistoryLimit" in vr.errors[0].name
    check config.persist.commandHistoryLimit == 1000 # Default value

  test "Invalid searchHistoryLimit (negative) is detected":
    let tomlStr = """
[Persist]
searchHistoryLimit = -10
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Persist.searchHistoryLimit" in vr.errors[0].name
    check config.persist.searchHistoryLimit == 1000 # Default value

suite "Config Validation - QuickRun section":
  test "Valid QuickRun config passes validation":
    let tomlStr = """
[QuickRun]
saveBufferWhenQuickRun = true
timeout = 60
nimAdvancedCommand = "c"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.quickRun.saveBufferWhenQuickRun == true
    check config.quickRun.timeout == 60
    check config.quickRun.nimAdvancedCommand == some("c")

  test "timeout of zero is accepted and means no timeout":
    let tomlStr = """
[QuickRun]
timeout = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.quickRun.timeout == 0

  test "Invalid timeout (negative) is detected":
    let tomlStr = """
[QuickRun]
timeout = -1
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "QuickRun.timeout" in vr.errors[0].name
    check config.quickRun.timeout == 30 # Default value

  test "Invalid nimOptions type is detected":
    let tomlStr = """
[QuickRun]
NimOptions = 123
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "QuickRun.NimOptions" in vr.errors[0].name

suite "Config Validation - TabLine section":
  test "Valid TabLine config passes validation":
    let tomlStr = """
[TabLine]
enable = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.tabLine.enable == false

  test "Invalid enable type is detected":
    let tomlStr = """
[TabLine]
enable = "no"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "TabLine.enable" in vr.errors[0].name

suite "Config Validation - StartUp.FileOpen section":
  test "Valid StartUp.FileOpen config passes validation":
    let tomlStr = """
[StartUp.FileOpen]
autoSplit = true
splitType = "horizontal"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.startUpFileOpen.autoSplit == true
    check config.startUpFileOpen.splitType == stHorizontal

  test "Invalid splitType is detected":
    let tomlStr = """
[StartUp.FileOpen]
splitType = "diagonal"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "StartUp.FileOpen.splitType" in vr.errors[0].name
    check config.startUpFileOpen.splitType == stVertical # Default value

suite "Config Validation - Picker section":
  test "sortOrder is read":
    let tomlStr = """
[Picker]
sortOrder = "descending"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.picker.sortOrder == psoDescending

  test "Invalid sortOrder is detected":
    let tomlStr = """
[Picker]
sortOrder = "random"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Picker.sortOrder" in vr.errors[0].name
    check config.picker.sortOrder == psoAscending # Default value

  test "showHiddenFiles is read":
    let tomlStr = """
[Picker]
showHiddenFiles = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.picker.showHiddenFiles
    check not newEditorConfig().picker.showHiddenFiles

  test "showIgnoredFiles is read":
    let tomlStr = """
[Picker]
showIgnoredFiles = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.picker.showIgnoredFiles
    check not newEditorConfig().picker.showIgnoredFiles

  test "followSymlinks is read":
    let tomlStr = """
[Picker]
followSymlinks = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.picker.followSymlinks
    check not newEditorConfig().picker.followSymlinks

  test "ignore is read":
    let tomlStr = """
[Picker]
ignore = ["build/", "*.min.js", "{dist,vendor}/"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.picker.ignore == @["build/", "*.min.js", "{dist,vendor}/"]
    check newEditorConfig().picker.ignore.len == 0

  test "Invalid ignore globs are reported and left out":
    let tomlStr = """
[Picker]
ignore = ["build/", "[abc", "", "!keep.txt", "\\!literal", "#h.txt", "*.log"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.len == 3
    check vr.errors[0].kind == sikRefused
    check vr.errors[0].name == "Picker.ignore[1]"
    check vr.errors[0].expected == "unclosed character class; missing ']'"
    check vr.errors[1].kind == sikRefused
    check vr.errors[1].name == "Picker.ignore[2]"
    check vr.errors[1].expected == "the glob is empty"
    check vr.errors[2].kind == sikRefused
    check vr.errors[2].name == "Picker.ignore[3]"
    check vr.errors[2].expected.startsWith("a leading '!' is not allowed")
    check "in TOML" in vr.errors[2].expected
    check config.picker.ignore == @["build/", "\\!literal", "#h.txt", "*.log"]

  test "Ignore globs that leave no pattern are reported and left out":
    let tomlStr = """
[Picker]
ignore = ["build/", " ", "/", "{}", "//", "\\/", "\\/ ", "{,}", "*.log"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.len == 7
    for i, idx in [1, 2, 3, 4, 5, 6, 7]:
      check vr.errors[i].kind == sikRefused
      check vr.errors[i].name == "Picker.ignore[" & $idx & "]"
      check vr.errors[i].expected == "no pattern to match"
    check config.picker.ignore == @["build/", "*.log"]

  test "Ignore globs over the combined limit are reported and the rest kept":
    let many = "{" & "a,".repeat(32768) & "a}"
    let tomlStr = "[Picker]\nignore = [\"" & many & "\", \"" & many & "\", \"*.log\"]\n"
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.len == 1
    check vr.errors[0].kind == sikRefused
    check vr.errors[0].name == "Picker.ignore[1]"
    check "globs together" in vr.errors[0].expected
    check config.picker.ignore == @[many, "*.log"]

  test "Ignore globs over the combined limit keep a later glob that still fits":
    let many = "{" & "a,".repeat(32768) & "a}"
    let tomlStr =
      "[Picker]\nignore = [\"" & many & "\", \"" & many & "\", \"" & many &
      "\", \"*.log\"]\n"
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.len == 2
    check vr.errors[0].kind == sikRefused
    check vr.errors[0].name == "Picker.ignore[1]"
    check "globs together" in vr.errors[0].expected
    check vr.errors[1].kind == sikRefused
    check vr.errors[1].name == "Picker.ignore[2]"
    check "globs together" in vr.errors[1].expected
    check config.picker.ignore == @[many, "*.log"]

  test "Ignore globs over the combined byte limit are refused from the first one over it":
    let
      part = "{" & "a".repeat(90) & "," & "a".repeat(90) & "}"
      big = part.repeat(11)
      tomlStr =
        "[Picker]\nignore = [\"" & big & "\", \"" & big & "\", \"" & big & "\", \"" & big &
        "\", \"*.log\"]\n"
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.len == 3
    for i, error in vr.errors:
      check error.name == "Picker.ignore[" & $(i + 2) & "]"
      check "globs together" in error.expected
    check config.picker.ignore == @[big, big]

  test "Ignore globs over both combined limits keep those that fit before the byte limit":
    let
      part = "{" & "a".repeat(90) & "," & "a".repeat(90) & "}"
      big = part.repeat(11)
      many = "{" & "a,".repeat(64999) & "a}"
      globs = @[big, many, "*.log", big, big, "*.tmp"]
    var quoted: seq[string] = @[]
    for glob in globs:
      quoted.add "\"" & glob & "\""
    let (config, vr) =
      loadFromTomlString("[Picker]\nignore = [" & quoted.join(", ") & "]\n")
    check vr.errors.len == 3
    for i, at in [1, 4, 5]:
      check vr.errors[i].name == "Picker.ignore[" & $at & "]"
    check config.picker.ignore == @[big, "*.log", big]

  test "Ignore globs over the combined limit do not reparse kept globs per later glob":
    let many = "{" & "a,".repeat(64999) & "a}"
    var entries = @["\"" & many & "\""]
    for i in 0 ..< 3000:
      entries.add "\"z" & $i & "\""
    let tomlStr = "[Picker]\nignore = [" & entries.join(", ") & "]\n"
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check vr.errors.len == 2464
    check vr.errors[0].name == "Picker.ignore[537]"
    for error in vr.errors:
      check "globs together" in error.expected
    check config.picker.ignore.len == 537
    check config.picker.ignore[0] == many
    check config.picker.ignore[1] == "z0"
    check config.picker.ignore[536] == "z535"

suite "Config Validation - StartUp.FileTree section":
  test "Valid StartUp.FileTree config passes validation":
    let tomlStr = """
[StartUp.FileTree]
enable = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.startUpFileTree.enable == true

  test "Default StartUp.FileTree config":
    let tomlStr = ""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.startUpFileTree.enable == false

  test "StartUp.FileTree enable = false":
    let tomlStr = """
[StartUp.FileTree]
enable = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.startUpFileTree.enable == false

  test "Unknown key in StartUp.FileTree is detected":
    let tomlStr = """
[StartUp.FileTree]
enable = true
unknownKey = true
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "StartUp.FileTree.unknownKey":
        found = true
    check found

  test "Unknown key in StartUp section is detected":
    let tomlStr = """
[StartUp.Unknown]
enable = true
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "StartUp.Unknown":
        found = true
    check found

suite "Config Validation - Debug section":
  test "Valid Debug.WindowNode config passes validation":
    let tomlStr = """
[Debug.WindowNode]
enable = true
currentWindow = true
index = false
windowIndex = true
bufferIndex = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.debug.windowNode.enable == true
    check config.debug.windowNode.currentWindow == true
    check config.debug.windowNode.index == false
    check config.debug.windowNode.windowIndex == true
    check config.debug.windowNode.bufferIndex == false

  test "Valid Debug.EditorView config passes validation":
    let tomlStr = """
[Debug.EditorView]
enable = false
widthOfLineNum = true
height = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.debug.editorView.enable == false
    check config.debug.editorView.widthOfLineNum == true
    check config.debug.editorView.height == false

  test "Valid Debug.BufferStatus config passes validation":
    let tomlStr = """
[Debug.BufferStatus]
enable = true
bufferIndex = false
path = true
openDir = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.debug.bufferStatus.enable == true
    check config.debug.bufferStatus.bufferIndex == false
    check config.debug.bufferStatus.path == true
    check config.debug.bufferStatus.openDir == false

  test "Valid Debug.Search config passes validation":
    let tomlStr = """
[Debug.Search]
enable = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.debug.search.enable == false

  test "Valid Debug.MacroState config passes validation":
    let tomlStr = """
[Debug.MacroState]
enable = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.debug.macroState.enable == true

  test "Valid Debug.Visual config passes validation":
    let tomlStr = """
[Debug.Visual]
enable = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.debug.visual.enable == false

  test "Valid Debug.JumpList config passes validation":
    let tomlStr = """
[Debug.JumpList]
enable = true
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.debug.jumpList.enable == true

  test "Valid Debug.Lsp config passes validation":
    let tomlStr = """
[Debug.Lsp]
enable = false
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.debug.lsp.enable == false

  test "Invalid Debug.WindowNode bool type is detected":
    let tomlStr = """
[Debug.WindowNode]
enable = "yes"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Debug.WindowNode.enable" in vr.errors[0].name

suite "Config Validation - Standard section extended":
  test "Valid cursor types pass validation":
    let tomlStr = """
[Standard]
normalModeCursor = "blinkBlock"
insertModeCursor = "blinkIbeam"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.normalModeCursor == ctBlinkBlock
    check config.standard.insertModeCursor == ctBlinkIbeam

  test "All valid colorMode values pass validation":
    for mode in ["8", "16", "256", "24bit", "none"]:
      let tomlStr = "[Standard]\ncolorMode = \"" & mode & "\""
      let (_, vr) = loadFromTomlString(tomlStr)
      check not vr.hasErrors

  test "Invalid integer type (string) is detected":
    let tomlStr = """
[Standard]
tabStop = "four"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "Standard.tabStop" in vr.errors[0].name

suite "Config Validation - scrollbarWidth":
  test "Valid scrollbarWidth 0":
    let tomlStr = """
[Standard]
scrollbarWidth = 0
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.scrollbarWidth == 0

  test "Valid scrollbarWidth 1":
    let tomlStr = """
[Standard]
scrollbarWidth = 1
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.scrollbarWidth == 1

  test "Valid scrollbarWidth 3":
    let tomlStr = """
[Standard]
scrollbarWidth = 3
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.standard.scrollbarWidth == 3

  test "Invalid scrollbarWidth negative":
    let tomlStr = """
[Standard]
scrollbarWidth = -1
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors

  test "Invalid scrollbarWidth string type":
    let tomlStr = """
[Standard]
scrollbarWidth = "wide"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors

  test "Default scrollbarWidth is 1":
    let config = newEditorConfig()
    check config.standard.scrollbarWidth == 1

suite "Config - configFilePath":
  test "Path ends with moerc.toml":
    let path = ConfigSources().configFilePath
    check path.endsWith("moerc.toml")

  test "Path contains moe directory":
    let path = ConfigSources().configFilePath
    check "moe" in path

  test "Path is not empty":
    let path = ConfigSources().configFilePath
    check path.len > 0

suite "Config - loadConfig":
  test "loadConfig returns Ok":
    let result = loadConfig()
    check result.isOk

  test "loadConfig returns default values":
    let result = loadConfig()
    check result.isOk
    let (config, _) = result.get
    # tabStop default is 2
    check config.standard.tabStop == 2
    check config.standard.number == true

suite "Config - loadThemeFromToml":
  test "Non-existent file returns error with 'not found'":
    let result = loadThemeFromToml("/nonexistent/path/theme.toml")
    check result.isErr
    check "not found" in result.error.toLowerAscii

  test "Invalid TOML returns error with 'parse'":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_invalid_" & $testFileCounter & ".toml"
    writeFile(testFile, "this is not valid = = = toml [[[")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isErr
    check "parse" in result.error.toLowerAscii

  test "Missing [Colors] section returns error":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_nocolor_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Other]\nkey = \"value\"\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isErr
    check "Colors" in result.error

  test "Non-table [Colors] section returns error":
    ## Regression: `getTable` on a non-table yields an empty default, so without
    ## a kind check a scalar `Colors` silently loaded the bundled defaults.
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_nontable_" & $testFileCounter & ".toml"
    writeFile(testFile, "Colors = \"x\"\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isErr
    check "Colors" in result.error

  test "Valid [Colors] section returns Ok":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_valid_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nforeground = \"#ff0000\"\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk

  test "Foreground color override":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_fg_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nforeground = \"#ff0000\"\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk
    let colors = result.get
    check colors[EditorColorPairIndex.default].foreground.rgb.red == 255
    check colors[EditorColorPairIndex.default].foreground.rgb.green == 0
    check colors[EditorColorPairIndex.default].foreground.rgb.blue == 0

  test "Background color override":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_bg_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nbackground = \"#00ff00\"\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk
    let colors = result.get
    check colors[EditorColorPairIndex.default].background.rgb.green == 255

  test "Keyword foreground via inline table":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_kw_" & $testFileCounter & ".toml"
    writeFile(
      testFile, "[Colors]\nforeground = \"#ffffff\"\nkeyword = { fg = \"#0000ff\" }\n"
    )
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk
    let colors = result.get
    check colors[EditorColorPairIndex.keyword].foreground.rgb.blue == 255
    check colors[EditorColorPairIndex.keyword].foreground.rgb.red == 0

  test "Keyword background-only via inline table":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_kwbg_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nkeyword = { bg = \"#112233\" }\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk
    let colors = result.get
    check colors[EditorColorPairIndex.keyword].background.rgb.red == 0x11
    check colors[EditorColorPairIndex.keyword].background.rgb.green == 0x22
    check colors[EditorColorPairIndex.keyword].background.rgb.blue == 0x33

  test "Inline table with fg and bg":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_pair_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nlineNum = { fg = \"#aabbcc\", bg = \"#112233\" }\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk
    let colors = result.get
    check colors[EditorColorPairIndex.lineNum].foreground.rgb.red == 0xaa
    check colors[EditorColorPairIndex.lineNum].foreground.rgb.green == 0xbb
    check colors[EditorColorPairIndex.lineNum].foreground.rgb.blue == 0xcc
    check colors[EditorColorPairIndex.lineNum].background.rgb.red == 0x11
    check colors[EditorColorPairIndex.lineNum].background.rgb.green == 0x22
    check colors[EditorColorPairIndex.lineNum].background.rgb.blue == 0x33

  test "currentLine sets background of currentLineBg enum":
    # The bg-only enum `currentLineBg` is keyed as `currentLine` in TOML
    # because the new inline-table format expresses bg explicitly.
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_curln_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\ncurrentLine = { bg = \"#3e4452\" }\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk
    let colors = result.get
    check colors[EditorColorPairIndex.currentLineBg].background.rgb.red == 0x3e
    check colors[EditorColorPairIndex.currentLineBg].background.rgb.green == 0x44
    check colors[EditorColorPairIndex.currentLineBg].background.rgb.blue == 0x52

  test "currentColumn sets background of currentColumnBg enum":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_curcol_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\ncurrentColumn = { bg = \"#3e4452\" }\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk
    let colors = result.get
    check colors[EditorColorPairIndex.currentColumnBg].background.rgb.red == 0x3e
    check colors[EditorColorPairIndex.currentColumnBg].background.rgb.green == 0x44
    check colors[EditorColorPairIndex.currentColumnBg].background.rgb.blue == 0x52

  test "configModePopup sets both fg and bg of configModePopupBg enum":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_cmpop_" & $testFileCounter & ".toml"
    writeFile(
      testFile, "[Colors]\nconfigModePopup = { fg = \"#ffffff\", bg = \"#323232\" }\n"
    )
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk
    let colors = result.get
    check colors[EditorColorPairIndex.configModePopupBg].foreground.rgb.red == 0xff
    check colors[EditorColorPairIndex.configModePopupBg].background.rgb.red == 0x32

  test "Bare string for non-default entry is rejected":
    # Pre-rewrite themes used `key = "#hex"`; the new parser requires inline tables.
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_bare_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nkeyword = \"#0000ff\"\n")
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let result = loadThemeFromToml(testFile, vr)
    check result.isOk
    check vr.hasErrors
    check vr.errors[0].kind == sikInvalidValue
    check "keyword" in vr.errors[0].name

  test "Unknown sub-key inside inline table is reported":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_unksub_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nkeyword = { fg = \"#0000ff\", bogus = \"x\" }\n")
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let result = loadThemeFromToml(testFile, vr)
    check result.isOk
    # fg is still applied; bogus is reported as unknown
    let colors = result.get
    check colors[EditorColorPairIndex.keyword].foreground.rgb.blue == 255
    check vr.errors.len == 1
    check vr.errors[0].kind == sikUnknownKey
    check "keyword.bogus" in vr.errors[0].name

  test "Empty inline table is reported":
    # `keyword = {}` is a no-op (defaults are already applied) and almost
    # always a typo; surface it as an invalid value rather than silently
    # accepting it.
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_empty_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nkeyword = {}\n")
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let result = loadThemeFromToml(testFile, vr)
    check result.isOk
    check vr.errors.len == 1
    check vr.errors[0].kind == sikInvalidValue
    check vr.errors[0].name == "Theme.Colors.keyword"
    check vr.errors[0].val == "{}"

  test "Non-string sub-value is reported":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_nonstr_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nkeyword = { fg = 123 }\n")
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let result = loadThemeFromToml(testFile, vr)
    check result.isOk
    check vr.errors.len == 1
    check vr.errors[0].kind == sikInvalidValue
    check vr.errors[0].name == "Theme.Colors.keyword.fg"
    # The error message should mention "string" so the user knows the value
    # type is wrong (not just the format).
    check "string" in vr.errors[0].expected

  test "termDefault color is processed (rgb.red == -1)":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_td_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nforeground = \"termDefault\"\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk
    let colors = result.get
    check colors[EditorColorPairIndex.default].foreground.rgb.red == -1

  test "Unknown color key is ignored and returns Ok":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_unk_" & $testFileCounter & ".toml"
    writeFile(
      testFile, "[Colors]\nforeground = \"#ffffff\"\nnonExistentKey = \"#123456\"\n"
    )
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    check result.isOk

  test "Unknown color key is reported in ValidationResult":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_unk_vr_" & $testFileCounter & ".toml"
    writeFile(
      testFile, "[Colors]\nforeground = \"#ffffff\"\nnonExistentKey = \"#123456\"\n"
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let result = loadThemeFromToml(testFile, vr)
    check result.isOk
    check vr.hasErrors
    check vr.errors.len == 1
    check vr.errors[0].kind == sikUnknownKey
    check "nonExistentKey" in vr.errors[0].name

  test "Invalid color value is reported in ValidationResult":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_badcolor_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nkeyword = { fg = \"notacolor\" }\n")
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let result = loadThemeFromToml(testFile, vr)
    check result.isOk
    check vr.hasErrors
    check vr.errors.len == 1
    check vr.errors[0].kind == sikInvalidValue
    check "keyword.fg" in vr.errors[0].name
    check vr.errors[0].val == "notacolor"

  test "Invalid foreground/background values are reported":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_badfgbg_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nforeground = \"badfg\"\nbackground = \"badbg\"\n")
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let result = loadThemeFromToml(testFile, vr)
    check result.isOk
    check vr.errors.len == 2
    let names = vr.errors.mapIt(it.name)
    check names.anyIt("foreground" in it)
    check names.anyIt("background" in it)

  test "Valid theme produces no validation errors":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_valid_vr_" & $testFileCounter & ".toml"
    writeFile(
      testFile, "[Colors]\nforeground = \"#ffffff\"\nkeyword = { fg = \"#0000ff\" }\n"
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let result = loadThemeFromToml(testFile, vr)
    check result.isOk
    check not vr.hasErrors

  test "Inactive status line colors a theme leaves out take the active ones":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_inactive_fallback_" & $testFileCounter & ".toml"
    writeFile(
      testFile,
      """
[Colors]
statusLineNormalMode = { fg = "#111111", bg = "#222222" }
statusLineInsertMode = { fg = "#333333", bg = "#444444" }
statusLineInsertModeInactive = { bg = "#555555" }
statusLineVisualModeInactive = { fg = "#666666" }
""",
    )
    defer:
      removeFile(testFile)

    let loaded = loadThemeFromToml(testFile)
    check loaded.isOk
    let colors = loaded.get
    template checkPair(index: EditorColorPairIndex, fg, bg: Rgb) =
      check colors[index].foreground.rgb == fg
      check colors[index].background.rgb == bg

    checkPair EditorColorPairIndex.statusLineNormalModeInactive,
      rgb("#111111"), rgb("#222222")
    checkPair EditorColorPairIndex.statusLineInsertModeInactive,
      rgb("#333333"), rgb("#555555")
    # The theme leaves the active color alone: keep the bundled one
    let visual = EditorColorPairIndex.statusLineVisualModeInactive
    checkPair visual, rgb("#666666"), DefaultColors[visual].background.rgb
    let filer = EditorColorPairIndex.statusLineFilerModeInactive
    check colors[filer] == DefaultColors[filer]

  test "A filled in Inactive channel does not match the one a theme sets":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_inactive_inverted_" & $testFileCounter & ".toml"
    writeFile(
      testFile,
      """
[Colors]
statusLineNormalMode = { fg = "#ffffff", bg = "#61afef" }
statusLineNormalModeInactive = { fg = "#61afef" }
statusLineInsertMode = { fg = "#ffffff", bg = "#61afef" }
statusLineInsertModeInactive = { bg = "#ffffff" }
statusLineVisualMode = { fg = "#ffffff", bg = "termDefault" }
statusLineVisualModeInactive = { fg = "termDefault" }
statusLineFilerMode = { fg = "termDefault", bg = "#000000" }
statusLineFilerModeInactive = { fg = "#000000" }
statusLineHelpMode = { fg = "#ffffff", bg = "termDefault" }
statusLineHelpModeInactive = { bg = "#ffffff" }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get
    for index in [
      EditorColorPairIndex.statusLineNormalModeInactive,
      EditorColorPairIndex.statusLineInsertModeInactive,
    ]:
      check colors[index].foreground.rgb == rgb("#61afef")
      check colors[index].background.rgb == rgb("#ffffff")
    # The terminal's default fg and bg are different colors
    let visual = EditorColorPairIndex.statusLineVisualModeInactive
    check colors[visual].background.rgb == TerminalDefaultRgb
    # The terminal's default would be an unknown color: use a contrasting one
    check colors[EditorColorPairIndex.statusLineFilerModeInactive].background.rgb ==
      rgb("#ffffff")
    check colors[EditorColorPairIndex.statusLineHelpModeInactive].foreground.rgb ==
      rgb("#000000")

    # A save keeps the filled in channels out
    colors[EditorColorPairIndex.comment].foreground = ThemeColor(rgb: rgb("#777777"))
    require saveThemeToToml(colors, testFile, source).isOk
    check "statusLineNormalModeInactive = { fg = \"#61afef\" }" in readFile(testFile)
    check loadThemeFromToml(testFile).get == colors

  test "A save keeps the Inactive colors a theme leaves out":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_inactive_save_" & $testFileCounter & ".toml"
    writeFile(
      testFile,
      """
[Colors]
statusLineNormalMode = { fg = "#111111", bg = "#222222" }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get

    # Still loads as the active color: stays out
    colors[EditorColorPairIndex.comment].foreground = ThemeColor(rgb: rgb("#777777"))
    require saveThemeToToml(colors, testFile, source).isOk
    check "statusLineNormalModeInactive" notin readFile(testFile)
    check loadThemeFromToml(testFile).get == colors

    # Would follow the edited active color: written
    colors[EditorColorPairIndex.statusLineNormalMode].background =
      ThemeColor(rgb: rgb("#888888"))
    # Would stop loading as the bundled color once the active one is written
    colors[EditorColorPairIndex.statusLineFilerMode].background =
      ThemeColor(rgb: rgb("#999999"))
    require saveThemeToToml(colors, testFile, source).isOk
    check "statusLineNormalModeInactive = { bg = \"#222222\" }" in readFile(testFile)
    check loadThemeFromToml(testFile).get == colors

  test "Old Filer keys set the entries the theme has no key for":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_old_filer_" & $testFileCounter & ".toml"
    # A new key wins as a whole entry, wherever it is in the file.
    writeFile(
      testFile,
      "[Palette]\nlink = \"#222222\"\n[Colors]\nforeground = \"#777777\"\n" &
        "background = \"#888888\"\ndir = { fg = \"#111111\", bg = \"#121212\" }\n" &
        "pcLink = { fg = \"link\", bg = \"#232323\" }\n" &
        "filerSymlink = { fg = \"#333333\" }\n",
    )
    let savedFile = testFile & ".saved"
    defer:
      removeFile(testFile)
      removeFile(savedFile)

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    check not vr.hasErrors
    let (colors, source) = loaded.get
    check colors[EditorColorPairIndex.filerDirectory].foreground.rgb == rgb("#111111")
    check colors[EditorColorPairIndex.filerDirectory].background.rgb == rgb("#121212")
    check colors[EditorColorPairIndex.filerSymlink].foreground.rgb == rgb("#333333")
    check colors[EditorColorPairIndex.filerSymlink].background.rgb == rgb("#888888")
    check colors[EditorColorPairIndex.filerSymlinkDir].foreground.rgb == rgb("#222222")
    check colors[EditorColorPairIndex.filerSymlinkDir].background.rgb == rgb("#232323")
    # `file` left out takes the theme's own foreground and background.
    check colors[EditorColorPairIndex.file] == colors[EditorColorPairIndex.default]

    require saveThemeToToml(colors, savedFile, source).isOk
    let saved = readFile(savedFile)
    check "\ndir = " notin saved
    check "\npcLink = " notin saved
    check "filerSymlinkDir = { fg = \"link\"" in saved
    let reloaded = loadThemeFromToml(savedFile)
    require reloaded.isOk
    check reloaded.get == colors

  test "Old Filer keys leave the entries a new key sets":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_old_filer_edges_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    # A new key before the old one still wins.
    writeFile(
      testFile,
      "[Colors]\nforeground = \"#777777\"\nbackground = \"#888888\"\n" &
        "filerDirectory = { fg = \"#010101\", bg = \"#020202\" }\n" &
        "dir = { fg = \"#030303\", bg = \"#040404\" }\n",
    )
    var colors = loadThemeFromToml(testFile)
    require colors.isOk
    check colors.get[EditorColorPairIndex.filerDirectory].foreground.rgb ==
      rgb("#010101")
    check colors.get[EditorColorPairIndex.filerDirectory].background.rgb ==
      rgb("#020202")

    # pcLink fills only the entry the theme leaves out.
    writeFile(
      testFile,
      "[Colors]\nforeground = \"#777777\"\nbackground = \"#888888\"\n" &
        "pcLink = { fg = \"#111111\", bg = \"#121212\" }\n" &
        "filerSymlinkDir = { fg = \"#131313\", bg = \"#141414\" }\n",
    )
    colors = loadThemeFromToml(testFile)
    require colors.isOk
    check colors.get[EditorColorPairIndex.filerSymlink].foreground.rgb == rgb("#111111")
    check colors.get[EditorColorPairIndex.filerSymlink].background.rgb == rgb("#121212")
    check colors.get[EditorColorPairIndex.filerSymlinkDir].foreground.rgb ==
      rgb("#131313")
    check colors.get[EditorColorPairIndex.filerSymlinkDir].background.rgb ==
      rgb("#141414")

    # One side of `file` falls back on its own.
    writeFile(
      testFile,
      "[Colors]\nforeground = \"#777777\"\nbackground = \"#888888\"\n" &
        "file = { fg = \"#123456\" }\n",
    )
    colors = loadThemeFromToml(testFile)
    require colors.isOk
    check colors.get[EditorColorPairIndex.file].foreground.rgb == rgb("#123456")
    check colors.get[EditorColorPairIndex.file].background.rgb == rgb("#888888")

    writeFile(
      testFile,
      "[Colors]\nforeground = \"#777777\"\nbackground = \"#888888\"\n" &
        "file = { bg = \"#123456\" }\n",
    )
    colors = loadThemeFromToml(testFile)
    require colors.isOk
    check colors.get[EditorColorPairIndex.file].foreground.rgb == rgb("#777777")
    check colors.get[EditorColorPairIndex.file].background.rgb == rgb("#123456")

  test "gitConflictMarker with only a bg takes the theme's foreground":
    const marker = EditorColorPairIndex.gitConflictMarker
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_marker_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")
    const Top = "[Colors]\nforeground = \"#111111\"\nbackground = \"#ffffff\"\n"

    writeFile(testFile, Top & "gitConflictMarker = { bg = \"#ffe0e0\" }\n")
    var vr = newValidationResult()
    let (colors, source) = loadThemeWithSource(testFile, vr).get
    check colors[marker].foreground.rgb == rgb("#111111")
    check colors[marker].background.rgb == rgb("#ffe0e0")
    # Still left out when saved
    require saveThemeToToml(colors, testFile, source).isOk
    check "gitConflictMarker = { bg = \"#ffe0e0\" }" in readFile(testFile)

    # Left out as a whole, or given a fg, it is not touched.
    writeFile(testFile, Top)
    check loadThemeFromToml(testFile).get[marker] == DefaultColors[marker]
    writeFile(testFile, Top & "gitConflictMarker = { fg = \"#222222\" }\n")
    check loadThemeFromToml(testFile).get[marker].foreground.rgb == rgb("#222222")

  test "A live top-level edit keeps the omitted entries omitted when saved":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_live_fallback_" & $testFileCounter & ".toml"
    let savedFile = testFile & ".saved"
    defer:
      removeFile(testFile)
      removeFile(savedFile)

    writeFile(
      testFile, "[Colors]\nforeground = \"#777777\"\nbackground = \"#888888\"\n"
    )
    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var
      colors = loaded.get[0]
      source = loaded.get[1]

    # As the config view does for a top-level foreground edit.
    colors[EditorColorPairIndex.default].foreground = ThemeColor(rgb: rgb("#999999"))
    colors.noteThemeColorEdited(source, EditorColorPairIndex.default, isFg = true)
    check colors[EditorColorPairIndex.file].foreground.rgb == rgb("#999999")

    require saveThemeToToml(colors, savedFile, source).isOk
    let saved = readFile(savedFile)
    check "file = " notin saved
    let reloaded = loadThemeFromToml(savedFile)
    require reloaded.isOk
    check reloaded.get[EditorColorPairIndex.default].foreground.rgb == rgb("#999999")
    check reloaded.get[EditorColorPairIndex.file].foreground.rgb == rgb("#999999")

  test "Picker keys a theme leaves out take the popup's, per channel":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_picker_fallback_" & $testFileCounter & ".toml"
    let savedFile = testFile & ".saved"
    defer:
      removeFile(testFile)
      removeFile(savedFile)

    writeFile(
      testFile,
      "[Colors]\nforeground = \"#777777\"\nbackground = \"#888888\"\n" &
        "popupWindow = { fg = \"#111111\", bg = \"#121212\" }\n" &
        "popupWinCurrentLine = { fg = \"#222222\", bg = \"#232323\" }\n" &
        "picker = { fg = \"#333333\" }\n",
    )
    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    check not vr.hasErrors
    var
      colors = loaded.get[0]
      source = loaded.get[1]
    check colors[EditorColorPairIndex.picker].foreground.rgb == rgb("#333333")
    check colors[EditorColorPairIndex.picker].background.rgb == rgb("#121212")
    check colors[EditorColorPairIndex.pickerSelection] ==
      colors[EditorColorPairIndex.popupWinCurrentLine]
    for (picker, popup) in PickerColorFallbacks:
      if picker != EditorColorPairIndex.picker:
        check colors[picker] == colors[popup]

    # Saved, the picker keys stay linked to the popup's.
    require saveThemeToToml(colors, savedFile, source).isOk
    let saved = readFile(savedFile)
    check "picker = { fg = \"#333333\" }" in saved
    check "pickerSelection" notin saved
    writeFile(
      savedFile,
      saved.replace(
        "popupWinCurrentLine = { fg = \"#222222\", bg = \"#232323\" }",
        "popupWinCurrentLine = { fg = \"#444444\", bg = \"#454545\" }",
      ),
    )
    let reloaded = loadThemeFromToml(savedFile)
    require reloaded.isOk
    check reloaded.get[EditorColorPairIndex.pickerSelection].foreground.rgb ==
      rgb("#444444")
    check reloaded.get[EditorColorPairIndex.pickerSelection].background.rgb ==
      rgb("#454545")
    check reloaded.get[EditorColorPairIndex.picker].background.rgb == rgb("#121212")

  test "The picker's title takes the picker's border, not the popup's":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_picker_title_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    writeFile(
      testFile,
      "[Colors]\npopupWindowBorder = { fg = \"#111111\", bg = \"#121212\" }\n" &
        "pickerBorder = { fg = \"#222222\" }\n",
    )
    let loaded = loadThemeFromToml(testFile)
    require loaded.isOk
    let title = loaded.get[EditorColorPairIndex.pickerTitle]
    check title.foreground.rgb == rgb("#222222")
    check title.background.rgb == rgb("#121212")

  test "The picker's preview takes the picker's background":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_picker_preview_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    writeFile(
      testFile,
      "[Colors]\npopupWindow = { fg = \"#111111\", bg = \"#121212\" }\n" &
        "picker = { bg = \"#222222\" }\n",
    )
    let loaded = loadThemeFromToml(testFile)
    require loaded.isOk
    let preview = loaded.get[EditorColorPairIndex.pickerPreview]
    check preview.background.rgb == rgb("#222222")
    check preview.foreground.rgb == rgb("#111111")

  test "A popup edit reaches the picker in the default theme":
    var config = newEditorConfig()
    config.theme.kind = tkDefault
    var vr = newValidationResult()
    let loaded = loadThemeWithSource(config, vr)
    require loaded.isOk
    var
      colors = loaded.get[0]
      source = loaded.get[1]
    colors[EditorColorPairIndex.popupWinCurrentLine].background =
      ThemeColor(rgb: rgb("#ff0000"))
    colors.noteThemeColorEdited(
      source, EditorColorPairIndex.popupWinCurrentLine, isFg = false
    )
    check colors[EditorColorPairIndex.pickerSelection].background.rgb == rgb("#ff0000")

  test "Markdown keys a theme leaves out take the keys they replace":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_markdown_fallback_" & $testFileCounter & ".toml"
    writeFile(
      testFile,
      "[Colors]\n" & "builtin = { fg = \"#111111\" }\n" &
        "specialVar = { fg = \"#222222\" }\n" & "operator = { fg = \"#333333\" }\n" &
        "preprocessor = { fg = \"#444444\" }\n" & "markdownCode = { fg = \"#555555\" }\n",
    )
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    require result.isOk
    let colors = result.get
    check colors[EditorColorPairIndex.markdownHeading].foreground.rgb == rgb("#111111")
    check colors[EditorColorPairIndex.markdownLinkUrl].foreground.rgb == rgb("#222222")
    check colors[EditorColorPairIndex.markdownListMarker].foreground.rgb ==
      rgb("#333333")
    check colors[EditorColorPairIndex.markdownFrontmatter].foreground.rgb ==
      rgb("#444444")
    check colors[EditorColorPairIndex.markdownCode].foreground.rgb == rgb("#555555")

  test "builtinType falls back to builtin":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_builtin_type_fallback_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\n" & "builtin = { fg = \"#0067c0\" }\n")
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    require result.isOk
    check result.get[EditorColorPairIndex.builtinType].foreground.rgb == rgb("#0067c0")

  test "yankHighlight does not follow searchResult":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_theme_yank_" & $testFileCounter & ".toml"
    writeFile(
      testFile, "[Colors]\n" & "searchResult = { fg = \"#111111\", bg = \"#222222\" }\n"
    )
    defer:
      removeFile(testFile)

    let result = loadThemeFromToml(testFile)
    require result.isOk
    check result.get[EditorColorPairIndex.yankHighlight] ==
      DefaultColors[EditorColorPairIndex.yankHighlight]

  test "Markdown keys without a valid fg take the replaced key's fg":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_theme_markdown_partial_" & $testFileCounter & ".toml"
    writeFile(
      testFile,
      "[Colors]\n" & "builtin = { fg = \"#111111\", bg = \"#121212\" }\n" &
        "specialVar = { fg = \"#222222\", bg = \"#232323\" }\n" &
        "operator = { fg = \"#333333\" }\n" & "markdownHeading = { bg = \"#f0f0f0\" }\n" &
        "markdownCode = {}\n" & "markdownLinkUrl = { fg = \"#55555\" }\n" &
        "markdownListMarker = { fg = \"#666666\" }\n",
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let result = loadThemeFromToml(testFile, vr)
    require result.isOk
    check vr.hasErrors
    let colors = result.get

    check colors[EditorColorPairIndex.markdownHeading].foreground.rgb == rgb("#111111")
    check colors[EditorColorPairIndex.markdownHeading].background.rgb == rgb("#f0f0f0")

    check colors[EditorColorPairIndex.markdownCode].foreground.rgb == rgb("#222222")
    check colors[EditorColorPairIndex.markdownCode].background.rgb == rgb("#232323")

    check colors[EditorColorPairIndex.markdownLinkUrl].foreground.rgb == rgb("#222222")

    check colors[EditorColorPairIndex.markdownListMarker].foreground.rgb ==
      rgb("#666666")
    check colors[EditorColorPairIndex.markdownListMarker].background ==
      colors[EditorColorPairIndex.operator].background

proc writeItalicTheme(name, content: string): string =
  ## Write a temp theme file for the italic tests and return its path.
  inc testFileCounter
  result =
    getTempDir() / ("moe_test_theme_italic_" & name & "_" & $testFileCounter & ".toml")
  writeFile(result, content)

suite "Config - theme italic":
  test "Italic is loaded on the entries that set it":
    let testFile = writeItalicTheme(
      "load",
      """
[Colors]
comment = { fg = "#636d83", italic = true }
keyword = { italic = true }
""",
    )
    defer:
      removeFile(testFile)

    let loaded = loadThemeFromToml(testFile)
    require loaded.isOk
    let colors = loaded.get
    check colors[EditorColorPairIndex.comment].italic
    check colors[EditorColorPairIndex.keyword].italic
    check colors[EditorColorPairIndex.keyword].foreground ==
      DefaultColors[EditorColorPairIndex.keyword].foreground
    check colors[EditorColorPairIndex.keyword].background ==
      DefaultColors[EditorColorPairIndex.keyword].background
    check not colors[EditorColorPairIndex.stringLit].italic

  test "Italic false and omitted are both upright":
    let testFile = writeItalicTheme(
      "upright",
      """
[Colors]
comment = { italic = false }
keyword = { fg = "#111111" }
""",
    )
    defer:
      removeFile(testFile)

    let loaded = loadThemeFromToml(testFile)
    require loaded.isOk
    check not loaded.get[EditorColorPairIndex.comment].italic
    check not loaded.get[EditorColorPairIndex.keyword].italic

  test "A non-boolean italic is an error":
    let testFile = writeItalicTheme(
      "bad_type",
      """
[Colors]
comment = { italic = "yes" }
""",
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(testFile, vr)
    require loaded.isOk
    check vr.errors.anyIt(
      it.kind == sikInvalidValue and it.name == "Theme.Colors.comment.italic"
    )
    check not loaded.get[EditorColorPairIndex.comment].italic

  test "Italic on an entry that draws no text is an error":
    let testFile = writeItalicTheme(
      "bg_only",
      """
[Colors]
currentLine = { bg = "#112233", italic = true }
currentColumn = { italic = true }
diffViewerAddedLineBg = { italic = true }
diffViewerDeletedLineBg = { italic = true }
diffViewerAddedWord = { italic = true }
diffViewerDeletedWord = { italic = true }
diffViewerFiller = { italic = true }
selectArea = { italic = true }
snippetTabStop = { italic = true }
highlightTrailingSpaces = { italic = true }
highlightFullWidthSpace = { italic = true }
scrollBarThumb = { italic = true }
scrollBarTrack = { italic = true }
indentationLine = { italic = true }
popupWindowBorder = { italic = true }
notificationPopupInfoBorder = { italic = true }
notificationPopupWarningBorder = { italic = true }
notificationPopupErrorBorder = { italic = true }
tempMessageBorder = { italic = true }
whitespace = { italic = true }
""",
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(testFile, vr)
    require loaded.isOk
    for key in [
      "currentLine", "currentColumn", "diffViewerAddedLineBg",
      "diffViewerDeletedLineBg", "diffViewerAddedWord", "diffViewerDeletedWord",
      "diffViewerFiller", "selectArea", "snippetTabStop", "highlightTrailingSpaces",
      "highlightFullWidthSpace", "scrollBarThumb", "scrollBarTrack", "indentationLine",
      "popupWindowBorder", "notificationPopupInfoBorder",
      "notificationPopupWarningBorder", "notificationPopupErrorBorder",
      "tempMessageBorder", "whitespace",
    ]:
      check vr.errors.anyIt(
        it.kind == sikInvalidValue and it.name == "Theme.Colors." & key & ".italic"
      )
    for index in EditorColorPairIndex:
      check not loaded.get[index].italic
    # The background the entry does use is still applied.
    check loaded.get[EditorColorPairIndex.currentLineBg].background.rgb == rgb(
      "#112233"
    )
    check not loaded.get[EditorColorPairIndex.currentLineBg].italic
    check not loaded.get[EditorColorPairIndex.diffViewerAddedLineBg].italic

  test "Italic on the default color pair is an error":
    let testFile = writeItalicTheme(
      "default",
      """
[Colors]
default = { italic = true }
""",
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(testFile, vr)
    require loaded.isOk
    check vr.errors.anyIt(
      it.kind == sikInvalidValue and it.name == "Theme.Colors.default.italic"
    )
    check not loaded.get[EditorColorPairIndex.default].italic

  test "Italic on a key shared by every mode is an unknown key":
    let testFile = writeItalicTheme(
      "shared",
      """
[Colors]
statusLineMode = { italic = true }
""",
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(testFile, vr)
    require loaded.isOk
    check vr.errors.anyIt(
      it.kind == sikUnknownKey and it.name == "Theme.Colors.statusLineMode.italic"
    )
    check not loaded.get[EditorColorPairIndex.statusLineNormalMode].italic

  test "Italic on a legacy Filer key is an unknown key":
    let testFile = writeItalicTheme(
      "legacy_filer",
      """
[Colors]
dir = { italic = true }
pcLink = { italic = true }
""",
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(testFile, vr)
    require loaded.isOk
    for key in ["dir", "pcLink"]:
      check vr.errors.anyIt(
        it.kind == sikUnknownKey and it.name == "Theme.Colors." & key & ".italic"
      )
    check not loaded.get[EditorColorPairIndex.filerDirectory].italic
    check not loaded.get[EditorColorPairIndex.filerSymlink].italic
    check not loaded.get[EditorColorPairIndex.filerSymlinkDir].italic

  test "Italic alone on a new Filer key keeps the legacy key's colors":
    let testFile = writeItalicTheme(
      "legacy_filer_colors",
      """
[Colors]
filerDirectory = { italic = true }
dir = { fg = "#030303", bg = "#040404" }
pcLink = { fg = "#050505", bg = "#060606" }
filerSymlink = { italic = false }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    check not vr.hasErrors
    let (colors, source) = loaded.get
    let directory = colors[EditorColorPairIndex.filerDirectory]
    check directory.foreground.rgb == rgb("#030303")
    check directory.background.rgb == rgb("#040404")
    check directory.italic
    for index in [
      EditorColorPairIndex.filerSymlink, EditorColorPairIndex.filerSymlinkDir
    ]:
      check colors[index].foreground.rgb == rgb("#050505")
      check colors[index].background.rgb == rgb("#060606")
      check not colors[index].italic

    require saveThemeToToml(colors, testFile, source).isOk
    check "filerDirectory = { fg = \"#030303\", bg = \"#040404\", italic = true }" in
      readFile(testFile)
    check loadThemeFromToml(testFile).get == colors

  test "A Markdown key without italic takes the replaced key's italic":
    let testFile = writeItalicTheme(
      "markdown",
      """
[Colors]
builtin = { fg = "#111111", italic = true }
specialVar = { fg = "#222222", italic = true }
operator = { fg = "#333333" }
preprocessor = { fg = "#444444", italic = true }
markdownHeading = { bg = "#f0f0f0" }
markdownCode = { italic = false }
""",
    )
    defer:
      removeFile(testFile)

    let loaded = loadThemeFromToml(testFile)
    require loaded.isOk
    let colors = loaded.get
    check colors[EditorColorPairIndex.markdownHeading].italic
    check colors[EditorColorPairIndex.markdownFrontmatter].italic
    # The replaced key is upright.
    check not colors[EditorColorPairIndex.markdownListMarker].italic
    # An explicit false is not overridden by the replaced key.
    check not colors[EditorColorPairIndex.markdownCode].italic

  test "A save writes italic = true and reloads the same":
    let testFile = writeItalicTheme(
      "save_true",
      """
[Colors]
comment = { fg = "#636d83", italic = true }
keyword = { italic = true }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get
    colors[EditorColorPairIndex.stringLit].foreground = ThemeColor(rgb: rgb("#abcdef"))
    require saveThemeToToml(colors, testFile, source).isOk

    let saved = readFile(testFile)
    check "comment = { fg = \"#636d83\", italic = true }" in saved
    check "keyword = { italic = true }" in saved
    check loadThemeFromToml(testFile).get == colors

  test "A save writes no italic for an upright entry":
    let testFile = writeItalicTheme(
      "save_omit",
      """
[Colors]
keyword = { fg = "#111111" }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get
    colors[EditorColorPairIndex.comment].foreground = ThemeColor(rgb: rgb("#abcdef"))
    require saveThemeToToml(colors, testFile, source).isOk

    # The header comment mentions italic; no entry may.
    for line in readFile(testFile).splitLines:
      if not line.startsWith("#"):
        check "italic" notin line
    check loadThemeFromToml(testFile).get == colors

  test "A save keeps a Markdown key upright against an italic replaced key":
    let testFile = writeItalicTheme(
      "save_markdown_false",
      """
[Colors]
builtin = { fg = "#111111", italic = true }
markdownHeading = { fg = "#222222", italic = false }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get
    colors[EditorColorPairIndex.comment].foreground = ThemeColor(rgb: rgb("#abcdef"))
    require saveThemeToToml(colors, testFile, source).isOk

    check "markdownHeading = { fg = \"#222222\", italic = false }" in readFile(testFile)
    check loadThemeFromToml(testFile).get == colors

  test "An inherited italic stays left out of a save":
    let testFile = writeItalicTheme(
      "save_inherited",
      """
[Colors]
builtin = { fg = "#111111", italic = true }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get
    require colors[EditorColorPairIndex.markdownHeading].italic
    colors[EditorColorPairIndex.comment].foreground = ThemeColor(rgb: rgb("#abcdef"))
    require saveThemeToToml(colors, testFile, source).isOk

    for line in readFile(testFile).splitLines:
      check not line.startsWith("markdownHeading")
    check loadThemeFromToml(testFile).get == colors

    # Once loaded back, it still follows the key it is inherited from.
    writeFile(
      testFile, readFile(testFile).replace("italic = true }", "italic = false }")
    )
    check not loadThemeFromToml(testFile).get[EditorColorPairIndex.markdownHeading].italic

  test "An explicit italic equal to the inherited one is kept by a save":
    let testFile = writeItalicTheme(
      "save_explicit",
      """
[Colors]
builtin = { italic = true }
markdownHeading = { italic = true }
comment = { italic = false }
markdownCode = { italic = false }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get
    colors[EditorColorPairIndex.stringLit].foreground = ThemeColor(rgb: rgb("#abcdef"))
    require saveThemeToToml(colors, testFile, source).isOk

    let saved = readFile(testFile)
    for key in [
      "markdownHeading = { italic = true }", "comment = { italic = false }",
      "markdownCode = { italic = false }",
    ]:
      check key in saved
    check loadThemeFromToml(testFile).get == colors

  test "An inactive status line takes the active one's italic":
    let testFile = writeItalicTheme(
      "inactive",
      """
[Colors]
statusLineNormalMode = { fg = "#ffffff", bg = "#61afef", italic = true }
statusLineInsertMode = { italic = true }
statusLineInsertModeInactive = { italic = false }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get
    check colors[EditorColorPairIndex.statusLineNormalModeInactive].italic
    check not colors[EditorColorPairIndex.statusLineInsertModeInactive].italic
    colors[EditorColorPairIndex.comment].foreground = ThemeColor(rgb: rgb("#abcdef"))
    require saveThemeToToml(colors, testFile, source).isOk
    for line in readFile(testFile).splitLines:
      if line.startsWith("statusLineNormalModeInactive"):
        check "italic" notin line
    check loadThemeFromToml(testFile).get == colors

suite "Config - theme bold":
  test "Bold is loaded on the entries that set it, apart from italic":
    let testFile = writeItalicTheme(
      "bold_load",
      """
[Colors]
comment = { fg = "#636d83", bold = true }
keyword = { bold = true, italic = true }
stringLit = { bold = false }
""",
    )
    defer:
      removeFile(testFile)

    let loaded = loadThemeFromToml(testFile)
    require loaded.isOk
    let colors = loaded.get
    check colors[EditorColorPairIndex.comment].bold
    check not colors[EditorColorPairIndex.comment].italic
    check colors[EditorColorPairIndex.keyword].bold
    check colors[EditorColorPairIndex.keyword].italic
    check colors[EditorColorPairIndex.keyword].foreground ==
      DefaultColors[EditorColorPairIndex.keyword].foreground
    check not colors[EditorColorPairIndex.stringLit].bold
    check not colors[EditorColorPairIndex.identifier].bold

  test "A non-boolean bold is an error":
    let testFile = writeItalicTheme(
      "bold_bad_type",
      """
[Colors]
comment = { bold = 1 }
""",
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(testFile, vr)
    require loaded.isOk
    check vr.errors.anyIt(
      it.kind == sikInvalidValue and it.name == "Theme.Colors.comment.bold"
    )
    check not loaded.get[EditorColorPairIndex.comment].bold

  test "Bold on an entry that draws no text is an error":
    const keys = [
      "currentLine", "currentColumn", "diffViewerAddedLineBg",
      "diffViewerDeletedLineBg", "diffViewerAddedWord", "diffViewerDeletedWord",
      "diffViewerFiller", "selectArea", "snippetTabStop", "highlightTrailingSpaces",
      "highlightFullWidthSpace", "scrollBarThumb", "scrollBarTrack", "whitespace",
      "default",
    ]
    var content = "[Colors]\ncurrentLine = { bg = \"#112233\", bold = true }\n"
    for key in keys[1 .. ^1]:
      content.add key & " = { bold = true }\n"
    let testFile = writeItalicTheme("bold_no_text", content)
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(testFile, vr)
    require loaded.isOk
    for key in keys:
      check vr.errors.anyIt(
        it.kind == sikInvalidValue and it.name == "Theme.Colors." & key & ".bold"
      )
    for index in EditorColorPairIndex:
      check not loaded.get[index].bold
    check loaded.get[EditorColorPairIndex.currentLineBg].background.rgb == rgb(
      "#112233"
    )

  test "Bold on frames and guides is allowed":
    let testFile = writeItalicTheme(
      "bold_frames",
      """
[Colors]
indentationLine = { bold = true }
popupWindowBorder = { bold = true }
notificationPopupInfoBorder = { bold = true }
notificationPopupWarningBorder = { bold = true }
notificationPopupErrorBorder = { bold = true }
tempMessageBorder = { bold = true }
""",
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(testFile, vr)
    require loaded.isOk
    check not vr.hasErrors
    let colors = loaded.get

    let pickerFile = writeItalicTheme(
      "bold_picker_border",
      """
[Colors]
pickerBorder = { bold = true }
pickerTitle = { bold = false }
picker = { bold = true }
""",
    )
    defer:
      removeFile(pickerFile)
    var pickerVr = newValidationResult()
    let picker = loadThemeFromToml(pickerFile, pickerVr)
    require picker.isOk
    check not pickerVr.hasErrors
    check picker.get[EditorColorPairIndex.pickerBorder].bold
    check not picker.get[EditorColorPairIndex.pickerTitle].bold
    check not picker.get[EditorColorPairIndex.popupWindowBorder].bold
    # The preview draws only a background, so it does not take picker's bold.
    check not picker.get[EditorColorPairIndex.pickerPreview].bold
    for index in [
      EditorColorPairIndex.indentationLine, EditorColorPairIndex.popupWindowBorder,
      EditorColorPairIndex.notificationPopupInfoBorder,
      EditorColorPairIndex.notificationPopupWarningBorder,
      EditorColorPairIndex.notificationPopupErrorBorder,
      EditorColorPairIndex.tempMessageBorder,
    ]:
      check colors[index].bold
    # The picker's frame and titles follow the pop-up window's frame.
    check colors[EditorColorPairIndex.pickerBorder].bold
    check colors[EditorColorPairIndex.pickerTitle].bold

  test "An entry that draws no text does not take italic from its fallback":
    let testFile = writeItalicTheme(
      "italic_picker_preview",
      """
[Colors]
picker = { italic = true }
""",
    )
    defer:
      removeFile(testFile)
    var vr = newValidationResult()
    let colors = loadThemeFromToml(testFile, vr)
    require colors.isOk
    check not vr.hasErrors
    check colors.get[EditorColorPairIndex.picker].italic
    check not colors.get[EditorColorPairIndex.pickerPreview].italic

  test "Bold on a key shared by every mode or a legacy key is an unknown key":
    let testFile = writeItalicTheme(
      "bold_unknown",
      """
[Colors]
statusLineMode = { bold = true }
dir = { bold = true }
""",
    )
    defer:
      removeFile(testFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(testFile, vr)
    require loaded.isOk
    for key in ["statusLineMode", "dir"]:
      check vr.errors.anyIt(
        it.kind == sikUnknownKey and it.name == "Theme.Colors." & key & ".bold"
      )
    check not loaded.get[EditorColorPairIndex.statusLineNormalMode].bold
    check not loaded.get[EditorColorPairIndex.filerDirectory].bold

  test "Bold alone on a new Filer key keeps the legacy key's colors":
    let testFile = writeItalicTheme(
      "bold_legacy_filer",
      """
[Colors]
filerDirectory = { bold = true }
dir = { fg = "#030303", bg = "#040404" }
""",
    )
    defer:
      removeFile(testFile)

    let loaded = loadThemeFromToml(testFile)
    require loaded.isOk
    let directory = loaded.get[EditorColorPairIndex.filerDirectory]
    check directory.foreground.rgb == rgb("#030303")
    check directory.background.rgb == rgb("#040404")
    check directory.bold

  test "A Markdown key and an inactive status line take their fallback's bold":
    let testFile = writeItalicTheme(
      "bold_fallback",
      """
[Colors]
builtin = { fg = "#111111", bold = true }
specialVar = { bold = true }
markdownCode = { bold = false }
statusLineNormalMode = { bold = true }
statusLineInsertMode = { bold = true }
statusLineInsertModeInactive = { bold = false }
""",
    )
    defer:
      removeFile(testFile)

    let loaded = loadThemeFromToml(testFile)
    require loaded.isOk
    let colors = loaded.get
    check colors[EditorColorPairIndex.markdownHeading].bold
    check colors[EditorColorPairIndex.markdownLinkUrl].bold
    check not colors[EditorColorPairIndex.markdownCode].bold
    check not colors[EditorColorPairIndex.markdownHeading].italic
    check colors[EditorColorPairIndex.statusLineNormalModeInactive].bold
    check not colors[EditorColorPairIndex.statusLineInsertModeInactive].bold

  test "A save writes explicit bold, leaves out inherited bold and reloads the same":
    let testFile = writeItalicTheme(
      "bold_save",
      """
[Colors]
comment = { fg = "#636d83", bold = true }
builtin = { bold = true, italic = true }
markdownCode = { bold = false }
specialVar = { bold = true }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get
    require colors[EditorColorPairIndex.markdownHeading].bold
    colors[EditorColorPairIndex.stringLit].foreground = ThemeColor(rgb: rgb("#abcdef"))
    require saveThemeToToml(colors, testFile, source).isOk

    let saved = readFile(testFile)
    check "comment = { fg = \"#636d83\", bold = true }" in saved
    check "builtin = { italic = true, bold = true }" in saved
    check "markdownCode = { bold = false }" in saved
    for line in saved.splitLines:
      check not line.startsWith("markdownHeading")
      if line.startsWith("keyword") or line.startsWith("stringLit"):
        check "bold" notin line
    check loadThemeFromToml(testFile).get == colors

  test "A bold edit that differs from the fallback is written by a save":
    let testFile = writeItalicTheme(
      "bold_save_edit",
      """
[Colors]
builtin = { bold = true }
""",
    )
    defer:
      removeFile(testFile)
      removeFile(testFile & ".bac")

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(testFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get
    colors[EditorColorPairIndex.markdownHeading].bold = false
    colors[EditorColorPairIndex.keyword].bold = true
    require saveThemeToToml(colors, testFile, source).isOk

    let saved = readFile(testFile)
    check "markdownHeading = { bold = false }" in saved
    check "keyword = { bold = true }" in saved
    check loadThemeFromToml(testFile).get == colors

suite "Config - loadTheme":
  test "tkDefault returns the default theme":
    var config = newEditorConfig()
    config.theme.kind = tkDefault
    let result = loadTheme(config)
    check result.isOk
    let colors = result.get
    check colors == OneDarkColors

  test "tkConfig with valid file returns Ok":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_loadtheme_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nforeground = \"#aabbcc\"\n")
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = testFile
    let result = loadTheme(config)
    check result.isOk

  test "tkConfig with non-existent file returns error":
    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = "/nonexistent/theme.toml"
    let result = loadTheme(config)
    check result.isErr

proc useBuiltinTheme() =
  var config = newEditorConfig()
  config.theme = ThemeConfig(kind: tkDefault)
  initTheme(config)

suite "Config - initTheme":
  test "tkDefault does not crash":
    var config = newEditorConfig()
    config.theme.kind = tkDefault
    initTheme(config)

  test "A VS Code theme that cannot be found is a load failure of Theme.kind":
    withTempHome(tmpHome):
      let settings = tmpHome / ".config" / "Code" / "User" / "settings.json"
      createDir(settings.parentDir)
      writeFile(settings, $(%*{"workbench.colorTheme": "No Such Theme"}))

      var config = newEditorConfig()
      config.theme.kind = tkVscode
      var vr = newValidationResult()
      initTheme(config, vr)

      require vr.errors.len == 1
      check vr.errors[0].kind == sikLoadFailed
      check vr.errors[0].toMessage.startsWith(
        "Theme.kind = 'vscode': theme 'No Such Theme' not found"
      )
      check themeColors == OneDarkColors

  test "A theme file that cannot be parsed is a load failure of Theme.path":
    inc testFileCounter
    let themeFile = getTempDir() / "moe_test_inittheme_unparsable_" & $testFileCounter
    writeFile(themeFile, "[Colors\n")
    defer:
      removeFile(themeFile)

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = themeFile
    var vr = newValidationResult()
    initTheme(config, vr)

    require vr.errors.len == 1
    check vr.errors[0].kind == sikLoadFailed
    check vr.errors[0].toMessage.startsWith(
      "Theme.path = '" & themeFile & "': Failed to parse theme file"
    )

  test "Bootstrap: the missing dark.toml is seeded with DefaultColors":
    withTempHome(tmpHome):
      let themeFile = tmpHome / ".config" / "moe" / "themes" / "dark.toml"

      check not fileExists(themeFile)

      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = themeFile
      var vr = newValidationResult()
      initTheme(config, vr)

      check not vr.hasErrors
      check fileExists(themeFile)
      check themeFileColors.isSome

      let loaded = loadThemeFromToml(themeFile)
      require loaded.isOk
      check loaded.get == DefaultColors

  test "A missing theme file of another name is an error, not a copy of the default":
    withTempHome(tmpHome):
      let themeFile = tmpHome / ".config" / "moe" / "themes" / "monokai_classic.toml"
      for path in [themeFile, "~/.config/moe/themes/monokai_classic.toml"]:
        var config = newEditorConfig()
        config.theme = ThemeConfig(kind: tkConfig, path: path)
        var vr = newValidationResult()
        initTheme(config, vr)

        require vr.errors.len == 1
        check vr.errors[0].name == "Theme.path"
        check vr.errors[0].expected == "existing theme file at " & themeFile
        check not fileExists(themeFile)
        check themeColors == OneDarkColors
        check themeFileColors.isNone

        # Nor does a save write the colors fallen back to.
        check saveConfigToToml(config, tmpHome / "moerc.toml").isOk
        check not fileExists(themeFile)

  test "Only the dark.toml of the themes directory is seeded":
    withTempHome(tmpHome):
      let moeDir = tmpHome / ".config" / "moe"
      for path in ["themes/gruvbox/dark.toml", "dark.toml"]:
        var config = newEditorConfig()
        config.theme = ThemeConfig(kind: tkConfig, path: moeDir / path)
        var vr = newValidationResult()
        initTheme(config, vr)
        check vr.errors.anyIt(it.name == "Theme.path")
        check not fileExists(moeDir / path)
      check seedsMissingTheme("~/.config/moe/themes/dark.toml")
      check seedsMissingTheme(moeDir / "themes" / ".." / "themes" / "dark.toml")

  test "Picking a missing theme file keeps the theme in use":
    withTempHome(tmpHome):
      let themes = tmpHome / ".config" / "moe" / "themes"
      createDir(themes)
      writeFile(themes / "red.toml", "[Colors]\nforeground = \"#ff0000\"\n")
      let config = newEditorConfig()
      var
        sources = ConfigSources()
        vr = newValidationResult()
      let red = ThemeConfig(kind: tkConfig, path: themes / "red.toml")
      require config.setTheme(sources, red, vr)
      let colors = themeColors

      let missing = ThemeConfig(kind: tkConfig, path: themes / "monokai_classic.toml")
      check not config.setTheme(sources, missing, vr)
      check vr.hasErrors
      check config.theme == red
      check themeColors == colors
      check not fileExists(missing.path)

  test "Setting the default theme draws it over colors another editor set":
    withTempHome(tmpHome):
      let themeFile = tmpHome / "red.toml"
      writeFile(themeFile, "[Colors]\nforeground = \"#ff0000\"\n")
      let config = newEditorConfig()
      config.theme.kind = tkDefault
      var other = newEditorConfig()
      other.theme = ThemeConfig(kind: tkConfig, path: themeFile)
      initTheme(other)
      require themeColors != OneDarkColors

      var
        sources = ConfigSources()
        vr = newValidationResult()
      check config.setTheme(sources, ThemeConfig(kind: tkDefault), vr)
      check themeColors == OneDarkColors

  test "Bootstrap: the seeded file keeps fallback colors linked":
    withTempHome(tmpHome):
      let themeFile = tmpHome / ".config" / "moe" / "themes" / "dark.toml"
      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = themeFile
      var vr = newValidationResult()
      initTheme(config, vr)
      check not vr.hasErrors

      let seeded = readFile(themeFile)
      check "\npicker = " notin seeded
      check "pickerSelection" notin seeded
      check "popupWinCurrentLine = " in seeded
      let reloaded = loadThemeFromToml(themeFile)
      require reloaded.isOk
      check reloaded.get == DefaultColors

      # The picker follows an edit of the popup in the file.
      var lines = seeded.splitLines
      for line in lines.mitems:
        if line.startsWith("popupWinCurrentLine = "):
          line = "popupWinCurrentLine = { fg = \"#111111\", bg = \"#121212\" }"
      writeFile(themeFile, lines.join("\n"))
      let edited = loadThemeFromToml(themeFile)
      require edited.isOk
      check edited.get[EditorColorPairIndex.pickerSelection].foreground.rgb ==
        rgb("#111111")
      check edited.get[EditorColorPairIndex.pickerSelection].background.rgb ==
        rgb("#121212")

  test "Bootstrap failure (unwritable path) falls back to default":
    withTempHome(tmpHome):
      let notADir = tmpHome / ".config" / "moe" / "themes"
      createDir(parentDir(notADir))
      writeFile(notADir, "sentinel")
      let themeFile = notADir / "dark.toml"

      # Must pass containment so the save-failure branch is exercised.
      check isThemePathAllowed(themeFile)

      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = themeFile
      initTheme(config)
      check themeFileColors.isNone

  test "Bootstrap failure (unwritable path) is reported in ValidationResult":
    withTempHome(tmpHome):
      let notADir = tmpHome / ".config" / "moe" / "themes"
      createDir(parentDir(notADir))
      writeFile(notADir, "sentinel")
      let themeFile = notADir / "dark.toml"

      # Must pass containment so the save-failure branch is exercised.
      check isThemePathAllowed(themeFile)

      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = themeFile
      var vr = newValidationResult()
      initTheme(config, vr)
      check vr.hasErrors
      check vr.errors.anyIt("Theme.path" in it.name)

  test "Invalid keys in theme file are reported via initTheme":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_inittheme_bad_" & $testFileCounter & ".toml"
    writeFile(testFile, "[Colors]\nforeground = \"#ffffff\"\nbogusKey = \"#abcdef\"\n")
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = testFile
    var vr = newValidationResult()
    initTheme(config, vr)
    check vr.hasErrors
    check vr.errors.anyIt(it.kind == sikUnknownKey and "bogusKey" in it.name)
    # Should not crash; falls back to default theme

suite "Config - saveConfigToToml":
  test "Save default config to file":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    let result = saveConfigToToml(config, testFile)
    check result.isOk
    check fileExists(testFile)

  test "Saved config is valid TOML and can be reloaded":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_reload_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk

  test "tabStop value round-trips":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_tabstop_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.standard.tabStop = 8
    config.theme.kind = tkDefault
    config.theme.path = ""
    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.standard.tabStop == 8

  test "shiftWidth value round-trips":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_sw_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.standard.shiftWidth = 4
    config.theme.kind = tkDefault
    config.theme.path = ""
    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.standard.shiftWidth == 4

  test "softTabStop value round-trips":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_sts_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.standard.softTabStop = 4
    config.theme.kind = tkDefault
    config.theme.path = ""
    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.standard.softTabStop == 4

  test "Boolean setting round-trips":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_bool_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.standard.number = false
    config.standard.syntax = false
    config.theme.kind = tkDefault
    config.theme.path = ""
    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.standard.number == false
    check loaded.standard.syntax == false

  test "Parent directory is created automatically":
    inc testFileCounter
    let testDir = getTempDir() / "moe_test_save_dir_" & $testFileCounter
    let testFile = testDir / "subdir" / "config.toml"
    defer:
      removeDir(testDir)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    let result = saveConfigToToml(config, testFile)
    check result.isOk
    check fileExists(testFile)

  test "Output contains expected section headers":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_sections_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    let result = saveConfigToToml(config, testFile)
    check result.isOk

    let content = readFile(testFile)
    check "[Standard]" in content
    check "[Clipboard]" in content
    check "[StatusLine]" in content
    check "[Highlight]" in content
    check "[AutoBackup]" in content
    check "[Notification]" in content
    check "[Lsp]" in content

  test "bookmarkMarker containing a double quote round-trips":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_quote_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.standard.bookmarkMarker = "a\"b"
    config.theme.kind = tkDefault
    config.theme.path = ""
    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.standard.bookmarkMarker == "a\"b"

  test "bookmarkMarker containing a backslash round-trips":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_save_backslash_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.standard.bookmarkMarker = "a\\b"
    config.theme.kind = tkDefault
    config.theme.path = ""
    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.standard.bookmarkMarker == "a\\b"

  test "bookmarkMarker containing a newline and tab round-trips":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_newline_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.standard.bookmarkMarker = "a\n\tb"
    config.theme.kind = tkDefault
    config.theme.path = ""
    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.standard.bookmarkMarker == "a\n\tb"

  test "Saved config with special chars in string is still valid TOML":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_special_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    # A pathological value mixing every character class that needs escaping.
    config.standard.bookmarkMarker = "\"\\\t\n\r"
    config.theme.kind = tkDefault
    config.theme.path = ""
    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    # The whole file must still parse back without errors.
    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.standard.bookmarkMarker == "\"\\\t\n\r"

suite "Config - escapeTomlBasicString":
  test "Leaves ordinary characters untouched":
    check escapeTomlBasicString("hello world") == "hello world"
    check escapeTomlBasicString("♥ ") == "♥ "

  test "Escapes double quote and backslash":
    check escapeTomlBasicString("a\"b") == "a\\\"b"
    check escapeTomlBasicString("a\\b") == "a\\\\b"

  test "Escapes common control characters":
    check escapeTomlBasicString("\t") == "\\t"
    check escapeTomlBasicString("\n") == "\\n"
    check escapeTomlBasicString("\r") == "\\r"
    check escapeTomlBasicString("\b") == "\\b"
    check escapeTomlBasicString("\f") == "\\f"

  test "Escapes other control characters as \\uXXXX":
    check escapeTomlBasicString("\x00") == "\\u0000"
    check escapeTomlBasicString("\x01") == "\\u0001"
    check escapeTomlBasicString("\x7f") == "\\u007F"

suite "Config - integers out of range":
  const TooBig = ["9223372036854775808", "-9223372036854775809", "0x8000000000000000"]

  test "moerc.toml fails to load instead of crashing":
    for value in TooBig:
      let (_, vr) = loadFromTomlString("[Standard]\ntabStop = " & value & "\n")
      check vr.errors.len == 1
      check vr.errors[0].name == "parse"

  test "The error says where the integer is":
    const Value = "9223372036854775808"
    for (content, at) in [
      ("a = 1\nb = " & Value & "\nc = 2\n", "(2:24)"),
      ("a = 1\r\nb = " & Value & "\r\n", "(2:24)"),
      ("a = 1\nb = " & Value, "(2:24)"),
      ("b = [" & Value & "]\n", "(1:25)"),
    ]:
      checkpoint content
      var message = ""
      try:
        discard parseTomlText(content, "moerc.toml")
      except ValueError as e:
        message = e.msg
      check message == "moerc.toml" & at & " integer out of range"

  test "A theme file fails to load instead of crashing":
    for value in TooBig:
      var vr = newValidationResult()
      let loaded =
        loadThemeText("theme.toml", "[Colors]\nforeground = " & value & "\n", vr)
      check loaded.isErr

suite "Config - Lsp language names that need quotes":
  test "A language's server and features survive a save":
    for name in ["c#", "vue.js", "objective-c"]:
      inc testFileCounter
      let testFile = getTempDir() / "moe_test_lsp_quoted_" & $testFileCounter & ".toml"
      defer:
        removeFile(testFile)

      let (config, vr) = loadFromTomlString(
        "[Lsp.\"" & name & "\"]\ncommand = \"server\"\nextensions = [\"ext\"]\n\n" &
          "[Lsp.\"" & name & "\".Hover]\nenable = false\n"
      )
      check not vr.hasErrors
      check config.saveConfigToToml(testFile).isOk

      let reloaded = loadConfigFromToml(testFile)
      check reloaded.isOk
      if reloaded.isOk:
        let lsp = reloaded.get[0].lsp
        check lsp.servers == config.lsp.servers
        check lsp.languageFeatures == config.lsp.languageFeatures
        check name in lsp.servers
        check name in lsp.languageFeatures

suite "Config - saveConfigToToml round-trip completeness":
  # Recursively modify all fields to non-default values via fieldPairs.
  # When a new field is added to any config type, fieldPairs automatically
  # includes it, so if saveConfigToToml doesn't save it, the round-trip
  # comparison will fail.
  template modifyAllFields(obj: typed) =
    for name, value in fieldPairs(obj):
      when value is bool:
        value = not value
      elif value is int:
        value += 1
      elif value is float:
        value += 1.0
      elif value is string:
        value = value & "_test"
      elif value is Option[string]:
        value = some("test_value")
      elif value is seq[string]:
        value.add("test_entry")
      elif value is Table[string, LspServerConfig] or
          value is Table[string, Table[string, bool]]:
        discard # handled separately
      elif value is enum:
        if ord(value) < ord(high(typeof(value))):
          value = succ(value)
        else:
          value = pred(value)
      elif value is object:
        modifyAllFields(value)

  test "All config fields round-trip through save/load":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_roundtrip_all_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()

    # Modify all fields to non-default values
    modifyAllFields(config.standard)
    modifyAllFields(config.clipboard)
    modifyAllFields(config.buildOnSave)
    modifyAllFields(config.tabLine)
    modifyAllFields(config.statusLine)
    modifyAllFields(config.highlight)
    modifyAllFields(config.autoBackup)
    modifyAllFields(config.quickRun)
    modifyAllFields(config.notification)
    modifyAllFields(config.filer)
    modifyAllFields(config.fileTree)
    modifyAllFields(config.picker)
    modifyAllFields(config.autocomplete)
    modifyAllFields(config.autoSave)
    modifyAllFields(config.persist)
    modifyAllFields(config.git)
    modifyAllFields(config.syntaxChecker)
    modifyAllFields(config.smoothScroll)
    modifyAllFields(config.startUpFileOpen)
    modifyAllFields(config.startUpFileTree)
    modifyAllFields(config.editorConfig)
    modifyAllFields(config.log)
    modifyAllFields(config.debug)
    modifyAllFields(config.theme)
    modifyAllFields(config.lsp)

    # Override Option[string] dir paths with real directories
    # (loadOptionDirPath validates directory existence)
    config.buildOnSave.workspaceRoot = some("/tmp")
    config.autoBackup.backupDir = some("/tmp")

    # popupPosition is validated against allowed values on load
    config.notification.popupPosition = "topLeft"

    # Theme: kind = tkDefault keeps `initTheme` from bootstrapping a file at
    # the round-trip test path.
    config.theme.kind = tkDefault
    config.theme.path = "test_theme_path"

    # Add a test LSP server
    config.lsp.servers["testLang"] = LspServerConfig(
      extensions: @[".test"],
      command: "test-lsp",
      trace: ltMessages,
      clientCommands: @["rust-analyzer.runSingle", "rust-analyzer.debugSingle"],
    )

    config.lsp.languageFeatures["testLang"] = {"Hover": false}.toTable
    config.lsp.languageFeatures["go"] = {"CodeLens": true}.toTable

    # Add command aliases and shell commands
    config.commandAliases["x"] = UserCommandEntry(command: "quit")
    config.shellCommands["nimbuild"] = UserCommandEntry(command: "nimble build")
    config.disabledCommandAliases = @["q"]

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, _) = loadResult.get

    check config.standard == loaded.standard
    check config.clipboard == loaded.clipboard
    check config.buildOnSave == loaded.buildOnSave
    check config.tabLine == loaded.tabLine
    check config.statusLine == loaded.statusLine
    check config.highlight == loaded.highlight
    check config.autoBackup == loaded.autoBackup
    check config.quickRun == loaded.quickRun
    check config.notification == loaded.notification
    check config.filer == loaded.filer
    check config.fileTree == loaded.fileTree
    check config.picker == loaded.picker
    check config.autocomplete == loaded.autocomplete
    check config.autoSave == loaded.autoSave
    check config.persist == loaded.persist
    check config.git == loaded.git
    check config.syntaxChecker == loaded.syntaxChecker
    check config.smoothScroll == loaded.smoothScroll
    check config.startUpFileOpen == loaded.startUpFileOpen
    check config.startUpFileTree == loaded.startUpFileTree
    check config.editorConfig == loaded.editorConfig
    check config.log == loaded.log
    check config.debug == loaded.debug
    check config.theme == loaded.theme
    check config.lsp == loaded.lsp
    check config.commandAliases == loaded.commandAliases
    check config.shellCommands == loaded.shellCommands
    check config.disabledCommandAliases == loaded.disabledCommandAliases

suite "Config - saveConfig":
  test "Default config does not crash":
    withTempHome(tmpDir):
      let config = newEditorConfig()
      let result = saveConfig(config, ConfigSources())
      check result.isOk

suite "Config Validation - Unknown keys":
  test "Unknown top-level section is detected":
    let tomlStr = """
[Standard]
number = true

[Standrd]
number = false
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "Standrd":
        found = true
    check found

  test "Scalar value where a top-level section is expected is reported":
    ## A known section name bound to a scalar passes the unknown-key check, so
    ## the section dispatch has to reject the kind itself.
    let tomlStr = """
Standard = 5
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check vr.errors.anyIt(
      it.kind == sikInvalidValue and it.name == "Standard" and it.expected == "table"
    )
    check config.standard.tabStop == 2 # Default kept

  test "Unknown key in Standard section is detected":
    let tomlStr = """
[Standard]
number = true
tabStp = 4
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "Standard.tabStp":
        found = true
    check found

  test "Unknown key in Highlight section is detected":
    let tomlStr = """
[Highlight]
currentLine = true
colorCodse = true
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "Highlight.colorCodse":
        found = true
    check found

  test "Unknown key in Clipboard section is detected":
    let tomlStr = """
[Clipboard]
enable = true
unknownKey = "value"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "Clipboard.unknownKey":
        found = true
    check found

  test "Unknown key in Notification section is detected":
    let tomlStr = """
[Notification]
screenNotifications = true
typoKey = true
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "Notification.typoKey":
        found = true
    check found

  test "Lsp dynamic language server (Table type) is not an error":
    let tomlStr = """
[Lsp]
enable = true

[Lsp.nim]
extensions = [".nim"]
command = "nimlsp"
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.lsp.servers.hasKey("nim")

  test "Lsp non-Table unknown key is detected":
    let tomlStr = """
[Lsp]
enable = true
unknownFlag = true
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "Lsp.unknownFlag":
        found = true
    check found

  test "Unknown Debug sub-section is detected":
    let tomlStr = """
[Debug.WindowNode]
enable = true

[Debug.UnknownSection]
enable = true
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "Debug.UnknownSection":
        found = true
    check found

  test "Unknown key in Debug.WindowNode is detected":
    let tomlStr = """
[Debug.WindowNode]
enable = true
unknownField = true
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "Debug.WindowNode.unknownField":
        found = true
    check found

  test "Unknown key in StartUp section is detected":
    let tomlStr = """
[StartUp.FileOpen]
autoSplit = true

[StartUp.UnknownSub]
key = true
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    var found = false
    for e in vr.errors:
      if e.kind == sikUnknownKey and e.name == "StartUp.UnknownSub":
        found = true
    check found

  test "Valid full config has no unknown key errors":
    let tomlStr = """
[Standard]
number = true
tabStop = 4

[Clipboard]
enable = true
tool = "xsel"

[StatusLine]
multipleStatusLine = true

[Git]
showChangedLine = true
updateInterval = 500

[Lsp]
enable = true

[Lsp.Completion]
enable = true

[Lsp.nim]
extensions = [".nim"]
command = "nimlsp"

[Debug.WindowNode]
enable = true

[StartUp.FileOpen]
autoSplit = true
splitType = "vertical"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors

  test "toMessage for unknown key":
    let item = SettingIssue(kind: sikUnknownKey, name: "Standard.typo")
    let msg = item.toMessage
    check "Unknown key" in msg
    check "Standard.typo" in msg

  test "toMessage for invalid value (backward compat)":
    let item = SettingIssue(
      kind: sikInvalidValue,
      name: "Standard.tabStop",
      val: "0",
      expected: "integer >= 1",
    )
    let msg = item.toMessage
    check "Invalid value" in msg
    check "Standard.tabStop" in msg

  test "toMessage for a load failure names the setting, not a bad value":
    let item = SettingIssue(
      kind: sikLoadFailed, name: "Theme.kind", val: "vscode", expected: "why"
    )
    check item.toMessage == "Theme.kind = 'vscode': why"

  test "toMessage for a file that cannot be read keeps the whole reason":
    let reason = "Failed to parse config file: " & "x".repeat(80) & "(5:1) bad key"
    let item = SettingIssue(kind: sikLoadFailed, name: "config", expected: reason)
    check item.toMessage == "config: " & reason

suite "Config Validation - Hand-dispatched section types":
  test "Scalar where a hand-dispatched top-level table is expected is reported":
    ## Regression: `getTable` on a non-table yields an empty default, so without
    ## `expectTable` these known keys loaded nothing and reported nothing.
    let fresh = newEditorConfig()
    let wrongTypes = [
      ("Theme = \"x\"\n", "Theme"),
      ("StartUp = \"x\"\n", "StartUp"),
      ("[StartUp]\nFileOpen = \"x\"\n", "StartUp.FileOpen"),
      ("[StartUp]\nFileTree = \"x\"\n", "StartUp.FileTree"),
      ("Lsp = \"x\"\n", "Lsp"),
      ("Debug = \"x\"\n", "Debug"),
      ("KeyMapping = \"x\"\n", "KeyMapping"),
      ("CommandAliases = \"x\"\n", "CommandAliases"),
      ("ShellCommands = \"x\"\n", "ShellCommands"),
      ("Hook = \"x\"\n", "Hook"),
      ("DisabledCommandAliases = \"x\"\n", "DisabledCommandAliases"),
      ("Filetype = \"x\"\n", "Filetype"),
      ("[Filetype]\nExtension = \"x\"\n", "Filetype.Extension"),
    ]
    for (tomlStr, wantName) in wrongTypes:
      let (config, vr) = loadFromTomlString(tomlStr)
      check vr.errors.anyIt(
        it.kind == sikInvalidValue and it.name == wantName and it.expected == "table"
      )
      # Invalid value is skipped, defaults kept
      case wantName
      of "Theme":
        check config.theme.kind == fresh.theme.kind
        check config.theme.path == fresh.theme.path
      of "StartUp":
        check config.startUpFileOpen.autoSplit == fresh.startUpFileOpen.autoSplit
        check config.startUpFileTree.enable == fresh.startUpFileTree.enable
      of "StartUp.FileOpen":
        check config.startUpFileOpen.autoSplit == fresh.startUpFileOpen.autoSplit
        check config.startUpFileOpen.splitType == fresh.startUpFileOpen.splitType
      of "StartUp.FileTree":
        check config.startUpFileTree.enable == fresh.startUpFileTree.enable
      of "Lsp":
        check config.lsp.enable == fresh.lsp.enable
        check config.lsp.servers.len == 0
      of "Debug":
        check config.debug.windowNode.enable == fresh.debug.windowNode.enable
        check config.debug.lsp.enable == fresh.debug.lsp.enable
      of "KeyMapping":
        check config.keyMapping.all.len == 0
        check config.keyMapping.visualAll.len == 0
      of "CommandAliases":
        check config.commandAliases.len == 0
      of "ShellCommands":
        check config.shellCommands.len == 0
      of "Hook":
        check config.hooks.enable == fresh.hooks.enable
        check config.hooks.entries.len == 0
      of "DisabledCommandAliases":
        check config.disabledCommandAliases.len == 0
      of "Filetype", "Filetype.Extension":
        check config.filetypeExtensions.len == 0
      else:
        check false

  test "Scalar where a [Debug.*] sub-table is expected is reported":
    let fresh = newEditorConfig()
    let wrongTypes = [
      ("[Debug]\nWindowNode = \"x\"\n", "Debug.WindowNode"),
      ("[Debug]\nEditorView = \"x\"\n", "Debug.EditorView"),
      ("[Debug]\nBufferStatus = \"x\"\n", "Debug.BufferStatus"),
      ("[Debug]\nSearch = \"x\"\n", "Debug.Search"),
      ("[Debug]\nMacroState = \"x\"\n", "Debug.MacroState"),
      ("[Debug]\nVisual = \"x\"\n", "Debug.Visual"),
      ("[Debug]\nJumpList = \"x\"\n", "Debug.JumpList"),
      ("[Debug]\nLsp = \"x\"\n", "Debug.Lsp"),
    ]
    for (tomlStr, wantName) in wrongTypes:
      let (config, vr) = loadFromTomlString(tomlStr)
      check vr.errors.anyIt(
        it.kind == sikInvalidValue and it.name == wantName and it.expected == "table"
      )
      case wantName
      of "Debug.WindowNode":
        check config.debug.windowNode.enable == fresh.debug.windowNode.enable
      of "Debug.EditorView":
        check config.debug.editorView.enable == fresh.debug.editorView.enable
      of "Debug.BufferStatus":
        check config.debug.bufferStatus.enable == fresh.debug.bufferStatus.enable
      of "Debug.Search":
        check config.debug.search.enable == fresh.debug.search.enable
      of "Debug.MacroState":
        check config.debug.macroState.enable == fresh.debug.macroState.enable
      of "Debug.Visual":
        check config.debug.visual.enable == fresh.debug.visual.enable
      of "Debug.JumpList":
        check config.debug.jumpList.enable == fresh.debug.jumpList.enable
      of "Debug.Lsp":
        check config.debug.lsp.enable == fresh.debug.lsp.enable
      else:
        check false

suite "Config - saveThemeToToml":
  test "Save DefaultColors to file":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_theme_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    let result = saveThemeToToml(DefaultColors, testFile)
    check result.isOk
    check fileExists(testFile)

  test "Saved theme file contains [Colors] section":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_save_theme_section_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    let result = saveThemeToToml(DefaultColors, testFile)
    check result.isOk

    let content = readFile(testFile)
    check "[Colors]" in content
    check "foreground = " in content
    check "background = " in content

  test "Saved theme can be reloaded":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_save_theme_reload_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    let saveResult = saveThemeToToml(DefaultColors, testFile)
    check saveResult.isOk

    let loadResult = loadThemeFromToml(testFile)
    check loadResult.isOk

  test "Color values round-trip":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_theme_rt_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    let saveResult = saveThemeToToml(DefaultColors, testFile)
    check saveResult.isOk

    let loadResult = loadThemeFromToml(testFile)
    check loadResult.isOk
    let loaded = loadResult.get

    # Check all color pairs match
    for index in EditorColorPairIndex:
      check DefaultColors[index].foreground.rgb == loaded[index].foreground.rgb
      check DefaultColors[index].background.rgb == loaded[index].background.rgb

  test "Custom colors round-trip":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_save_theme_custom_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var colors = DefaultColors
    colors[EditorColorPairIndex.keyword].foreground =
      ThemeColor(rgb: Rgb(red: 0x12, green: 0x34, blue: 0x56))
    colors[EditorColorPairIndex.keyword].background =
      ThemeColor(rgb: Rgb(red: 0xab, green: 0xcd, blue: 0xef))

    let saveResult = saveThemeToToml(colors, testFile)
    check saveResult.isOk

    let loadResult = loadThemeFromToml(testFile)
    check loadResult.isOk
    let loaded = loadResult.get

    check loaded[EditorColorPairIndex.keyword].foreground.rgb ==
      Rgb(red: 0x12, green: 0x34, blue: 0x56)
    check loaded[EditorColorPairIndex.keyword].background.rgb ==
      Rgb(red: 0xab, green: 0xcd, blue: 0xef)

  test "termDefault color round-trip":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_save_theme_td_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var colors = DefaultColors
    colors[EditorColorPairIndex.default].foreground =
      ThemeColor(rgb: TerminalDefaultRgb)
    colors[EditorColorPairIndex.default].background =
      ThemeColor(rgb: TerminalDefaultRgb)

    let saveResult = saveThemeToToml(colors, testFile)
    check saveResult.isOk

    let content = readFile(testFile)
    check "\"termDefault\"" in content

    let loadResult = loadThemeFromToml(testFile)
    check loadResult.isOk
    let loaded = loadResult.get
    check loaded[EditorColorPairIndex.default].foreground.rgb == TerminalDefaultRgb
    check loaded[EditorColorPairIndex.default].background.rgb == TerminalDefaultRgb

  test "Parent directory is created automatically":
    inc testFileCounter
    let testDir = getTempDir() / "moe_test_save_theme_dir_" & $testFileCounter
    let testFile = testDir / "subdir" / "theme.toml"
    defer:
      removeDir(testDir)

    let result = saveThemeToToml(DefaultColors, testFile)
    check result.isOk
    check fileExists(testFile)

  test "Backup file is created when original exists":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_save_theme_bac_" & $testFileCounter & ".toml"
    let backupFile = testFile & ".bac"
    defer:
      removeFile(testFile)
      removeFile(backupFile)

    # Write initial theme file
    let firstResult = saveThemeToToml(DefaultColors, testFile)
    check firstResult.isOk
    check fileExists(testFile)
    check not fileExists(backupFile)

    let originalContent = readFile(testFile)

    # Save again with different colors - should create backup
    var colors = DefaultColors
    colors[EditorColorPairIndex.keyword].foreground =
      ThemeColor(rgb: Rgb(red: 0xff, green: 0x00, blue: 0x00))

    let secondResult = saveThemeToToml(colors, testFile)
    check secondResult.isOk
    check fileExists(backupFile)

    # Backup should contain the original content
    check readFile(backupFile) == originalContent
    # New file should differ
    check readFile(testFile) != originalContent

  test "No backup file when original does not exist":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_save_theme_nobac_" & $testFileCounter & ".toml"
    let backupFile = testFile & ".bac"
    defer:
      removeFile(testFile)
      if fileExists(backupFile):
        removeFile(backupFile)

    let result = saveThemeToToml(DefaultColors, testFile)
    check result.isOk
    check fileExists(testFile)
    check not fileExists(backupFile)

suite "Config - saveConfigToToml saves theme file":
  test "Theme file is saved when kind is tkConfig with path":
    withTempHome(tmpHome):
      inc testFileCounter
      let configFile =
        tmpHome / ".config" / "moe" /
        ("moe_test_save_cfg_theme_" & $testFileCounter & ".toml")
      let themeFile = tmpHome / ".config" / "moe" / "themes" / "dark.toml"

      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = themeFile
      initTheme(config)
      var colors = themeColors
      colors[EditorColorPairIndex.keyword].foreground = ThemeColor(rgb: rgb("#0a0b0c"))
      setThemeColors(colors)

      let result = saveConfigToToml(config, configFile)
      check result.isOk
      let loadResult = loadThemeFromToml(themeFile)
      require loadResult.isOk
      check loadResult.get == colors

  test "Theme file is not saved when kind is tkDefault":
    inc testFileCounter
    let configFile =
      getTempDir() / "moe_test_save_cfg_no_theme_" & $testFileCounter & ".toml"
    let themeFile =
      getTempDir() / "moe_test_save_cfg_no_theme_colors_" & $testFileCounter & ".toml"
    defer:
      removeFile(configFile)
      if fileExists(themeFile):
        removeFile(themeFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = themeFile

    let result = saveConfigToToml(config, configFile)
    check result.isOk
    check not fileExists(themeFile)

  test "Theme file is not saved when path is empty":
    inc testFileCounter
    let configFile =
      getTempDir() / "moe_test_save_cfg_empty_path_" & $testFileCounter & ".toml"
    defer:
      removeFile(configFile)

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = ""

    let result = saveConfigToToml(config, configFile)
    check result.isOk

  test "Existing theme file is preserved when initTheme fell back to defaults":
    # Regression: pre-fix, saveConfigToToml unconditionally overwrote the
    # user's theme file with DefaultColors after any tkConfig load failure.
    inc testFileCounter
    let configFile =
      getTempDir() / "moe_test_save_cfg_theme_survive_" & $testFileCounter & ".toml"
    let themeFile =
      getTempDir() / "moe_test_save_cfg_theme_survive_colors_" & $testFileCounter &
      ".toml"
    defer:
      removeFile(configFile)
      removeFile(themeFile)
      if fileExists(themeFile & ".bac"):
        removeFile(themeFile & ".bac")

    let userThemeToml = """
[Colors]
foreground = "#abcdef"
background = "#123456"
"""
    writeFile(themeFile, userThemeToml)

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = themeFile

    setThemeColors(DefaultColors)
    themeFileColors = none(ThemeColors)

    let result = saveConfigToToml(config, configFile)
    check result.isOk
    check readFile(themeFile) == userThemeToml

  test "Existing theme file outside config dir is overwritten when loaded":
    # Containment blocks implicit creation only; once the theme file exists
    # (e.g. it was loaded by initTheme), an explicit save must still
    # overwrite it.
    inc testFileCounter
    let configFile =
      getTempDir() / "moe_test_save_cfg_theme_found_" & $testFileCounter & ".toml"
    let themeFile =
      getTempDir() / "moe_test_save_cfg_theme_found_colors_" & $testFileCounter & ".toml"
    defer:
      removeFile(configFile)
      if fileExists(themeFile):
        removeFile(themeFile)
      if fileExists(themeFile & ".bac"):
        removeFile(themeFile & ".bac")

    let userThemeToml = """
[Colors]
foreground = "#abcdef"
background = "#123456"
"""
    writeFile(themeFile, userThemeToml)

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = themeFile

    # A successful load makes `themeFileColors` some, so the save below
    # takes the overwrite branch for the pre-existing file.
    initTheme(config)
    check themeFileColors.isSome

    setThemeColors(DefaultColors)

    let result = saveConfigToToml(config, configFile)
    check result.isOk
    check readFile(themeFile) != userThemeToml
    check loadThemeFromToml(themeFile).isOk

  test "A save creates no theme file the colors did not come from":
    withTempHome(tmpHome):
      inc testFileCounter
      let configFile =
        tmpHome / ".config" / "moe" /
        ("moe_test_save_cfg_theme_bootstrap_" & $testFileCounter & ".toml")
      let themeFile = tmpHome / ".config" / "moe" / "themes" / "dark.toml"

      check not fileExists(themeFile)

      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = themeFile

      useBuiltinTheme()

      let result = saveConfigToToml(config, configFile)
      check result.isOk
      check not fileExists(themeFile)

suite "Config - theme file is written only when colors changed":
  setup:
    let themeBefore = snapshotTheme()

  teardown:
    restoreTheme(themeBefore)

  let userThemeToml = """
# Hand-written layout saveThemeToToml would not reproduce.
[Colors]
foreground = "#abcdef"

background = "#123456"
keyword = { fg = "#010203" }
"""

  proc initLoadedTheme(): tuple[config: EditorConfig, configFile, themeFile: string] =
    inc testFileCounter
    result.configFile =
      getTempDir() / "moe_test_theme_unchanged_cfg_" & $testFileCounter & ".toml"
    result.themeFile =
      getTempDir() / "moe_test_theme_unchanged_colors_" & $testFileCounter & ".toml"
    writeFile(result.themeFile, userThemeToml)

    result.config = newEditorConfig()
    result.config.theme.kind = tkConfig
    result.config.theme.path = result.themeFile
    initTheme(result.config)

  test "Saving other settings leaves the theme file byte-identical":
    let (config, configFile, themeFile) = initLoadedTheme()
    defer:
      removeFile(configFile)
      removeFile(themeFile)
      if fileExists(themeFile & ".bac"):
        removeFile(themeFile & ".bac")

    check themeFileColors.isSome
    check not themeColorsEdited()

    check saveConfigToToml(config, configFile).isOk
    check readFile(themeFile) == userThemeToml
    check not fileExists(themeFile & ".bac")

  test "Diff tint adaptation does not count as a change":
    inc testFileCounter
    let configFile =
      getTempDir() / "moe_test_theme_unchanged_light_cfg_" & $testFileCounter & ".toml"
    let themeFile =
      getTempDir() / "moe_test_theme_unchanged_light_colors_" & $testFileCounter &
      ".toml"
    defer:
      removeFile(configFile)
      removeFile(themeFile)
      if fileExists(themeFile & ".bac"):
        removeFile(themeFile & ".bac")

    let lightThemeToml = """
[Colors]
foreground = "#111111"
background = "#f0f0f0"
"""
    writeFile(themeFile, lightThemeToml)

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = themeFile
    initTheme(config)

    # The light background swapped the bundled dark diff tints; that must be
    # recorded as the loaded state rather than look like a user edit.
    check themeColors[EditorColorPairIndex.diffViewerAddedLineBg] ==
      LightColors[EditorColorPairIndex.diffViewerAddedLineBg]
    check not themeColorsEdited()

    check saveConfigToToml(config, configFile).isOk
    check readFile(themeFile) == lightThemeToml

  test "A changed color rewrites the file, then a second save is a no-op":
    let (config, configFile, themeFile) = initLoadedTheme()
    defer:
      removeFile(configFile)
      removeFile(themeFile)
      if fileExists(themeFile & ".bac"):
        removeFile(themeFile & ".bac")

    var colors = themeColors
    colors[EditorColorPairIndex.keyword].foreground =
      ThemeColor(rgb: Rgb(red: 0x0a, green: 0x0b, blue: 0x0c))
    setThemeColors(colors)
    check themeColorsEdited()

    check saveConfigToToml(config, configFile).isOk
    let afterFirstSave = readFile(themeFile)
    check afterFirstSave != userThemeToml
    check "#0a0b0c" in afterFirstSave
    check not themeColorsEdited()

    # The file now mirrors the in-memory colors, so saving again must not
    # rewrite it (and must not rotate the backup).
    check readFile(themeFile & ".bac") == userThemeToml
    check saveConfigToToml(config, configFile).isOk
    check readFile(themeFile) == afterFirstSave
    check readFile(themeFile & ".bac") == userThemeToml

  proc editKeyword(red: int16) =
    var colors = themeColors
    colors[EditorColorPairIndex.keyword].foreground =
      ThemeColor(rgb: Rgb(red: red, green: 0x0b, blue: 0x0c))
    setThemeColors(colors)

  test "A deleted theme file is recreated even when the colors are unchanged":
    withTempHome(tmpHome):
      let themeFile = tmpHome / ".config" / "moe" / "themes" / "deleted.toml"
      createDir(parentDir(themeFile))
      writeFile(themeFile, userThemeToml)

      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = themeFile
      initTheme(config)
      removeFile(themeFile)

      check not themeColorsEdited()
      check saveConfigToToml(config, tmpHome / "moerc.toml").isOk
      check fileExists(themeFile)

  test "Colors that did not come from the theme file are never saved to it":
    withTempHome(tmpHome):
      let
        configFile = tmpHome / "moerc.toml"
        themeFile = tmpHome / ".config" / "moe" / "themes" / "broken.toml"
      createDir(parentDir(themeFile))
      writeFile(themeFile, "[Colors\n")

      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = themeFile
      initTheme(config)
      check themeFileColors.isNone

      editKeyword(0x01)
      check saveConfigToToml(config, configFile).isOk
      check readFile(themeFile) == "[Colors\n"

      removeFile(themeFile)
      check saveConfigToToml(config, configFile).isOk
      check not fileExists(themeFile)

  test "Edited colors of another theme file are an error, not saved":
    withTempHome(tmpHome):
      let themes = tmpHome / ".config" / "moe" / "themes"
      createDir(themes)
      writeFile(themes / "a.toml", userThemeToml)
      writeFile(themes / "b.toml", userThemeToml)
      var config = newEditorConfig()
      config.theme = ThemeConfig(kind: tkConfig, path: themes / "a.toml")
      initTheme(config)
      editKeyword(0x0a)

      config.theme.path = themes / "b.toml"
      let saved = saveConfigToToml(config, tmpHome / "moerc.toml")
      require saved.isErr
      check saved.error.startsWith("Theme colors not saved")
      check readFile(themes / "a.toml") == userThemeToml
      check readFile(themes / "b.toml") == userThemeToml

  test "A failed load or another theme kind forgets the loaded colors":
    let (config, _, themeFile) = initLoadedTheme()
    check themeFileColors.isSome

    config.theme.kind = tkDefault
    initTheme(config)
    check themeFileColors.isNone

    config.theme.kind = tkConfig
    initTheme(config)
    check themeFileColors.isSome

    # Missing, outside the moe config dir.
    removeFile(themeFile)
    initTheme(config)
    check themeFileColors.isNone

  test "A failed write keeps the file and the colors still owed":
    let (config, configFile, themeFile) = initLoadedTheme()
    defer:
      setFilePermissions(themeFile, {fpUserRead, fpUserWrite})
      removeFile(configFile)
      removeFile(themeFile)
      if fileExists(themeFile & ".bac"):
        removeFile(themeFile & ".bac")

    editKeyword(0x0a)
    setFilePermissions(themeFile, {fpUserRead})
    check saveConfigToToml(config, configFile).isErr
    check readFile(themeFile) == userThemeToml
    check themeColorsEdited()

    setFilePermissions(themeFile, {fpUserRead, fpUserWrite})
    check saveConfigToToml(config, configFile).isOk
    check "#0a0b0c" in readFile(themeFile)

  test "Saving through a symlink keeps the link":
    let (config, configFile, themeFile) = initLoadedTheme()
    let link = themeFile & ".link"
    createSymlink(themeFile, link)
    defer:
      for f in [configFile, themeFile, link, link & ".bac"]:
        removeFile(f)

    config.theme.path = link
    initTheme(config)
    editKeyword(0x0a)
    check saveConfigToToml(config, configFile).isOk
    check symlinkExists(link)
    check "#0a0b0c" in readFile(themeFile)

  test "Saving through a link leaves a neighboring ~ file alone":
    for hard in [false, true]:
      let (config, configFile, themeFile) = initLoadedTheme()
      let link = themeFile & ".link"
      if hard:
        createHardlink(themeFile, link)
      else:
        createSymlink(themeFile, link)
      writeFile(link & "~", "editor backup")
      defer:
        for f in [configFile, themeFile, link, link & ".bac", link & "~"]:
          removeFile(f)

      config.theme.path = link
      initTheme(config)
      editKeyword(0x0a)
      check saveConfigToToml(config, configFile).isOk
      check "#0a0b0c" in readFile(themeFile)
      check readFile(link & ".bac") == userThemeToml
      check fileExists(link & "~")
      if fileExists(link & "~"):
        check readFile(link & "~") == "editor backup"

suite "Config - Theme palette":
  setup:
    let
      savedThemeColors = themeColors
      savedThemeFileColors = themeFileColors
      savedThemeSource = themeSource
    setThemeColors(DefaultColors)
    themeFileColors = none(ThemeColors)
    themeSource = ThemeSource()

  teardown:
    setThemeColors(savedThemeColors)
    themeFileColors = savedThemeFileColors
    themeSource = savedThemeSource

  proc writePaletteTheme(content: string): string =
    inc testFileCounter
    result = getTempDir() / "moe_test_theme_palette_" & $testFileCounter & ".toml"
    writeFile(result, content)

  test "Names resolve in fg, bg, foreground and background":
    let themeFile = writePaletteTheme(
      """
[Palette]
dimmed1 = "#3b3c35"
dimmed2 = "112233"
term = "termDefault"

[Colors]
foreground = "dimmed1"
background = "dimmed2"
keyword = { fg = "dimmed1", bg = "term" }
"""
    )
    defer:
      removeFile(themeFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(themeFile, vr)
    require loaded.isOk
    check vr.errors.len == 0
    check loaded.get[EditorColorPairIndex.default].foreground.rgb == rgb("#3b3c35")
    check loaded.get[EditorColorPairIndex.default].background.rgb == rgb("#112233")
    check loaded.get[EditorColorPairIndex.keyword].foreground.rgb == rgb("#3b3c35")
    check loaded.get[EditorColorPairIndex.keyword].background.rgb == TerminalDefaultRgb

  test "[Palette] may come after [Colors]":
    let themeFile = writePaletteTheme(
      """
[Colors]
keyword = { fg = "accent" }

[Palette]
accent = "#123456"
"""
    )
    defer:
      removeFile(themeFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(themeFile, vr)
    require loaded.isOk
    check vr.errors.len == 0
    check loaded.get[EditorColorPairIndex.keyword].foreground.rgb == rgb("#123456")

  test "Literal colors still load without [Palette]":
    let themeFile = writePaletteTheme(
      """
[Colors]
keyword = { fg = "#123456" }
"""
    )
    defer:
      removeFile(themeFile)

    let loaded = loadThemeFromToml(themeFile)
    require loaded.isOk
    check loaded.get[EditorColorPairIndex.keyword].foreground.rgb == rgb("#123456")

  test "An undefined name is reported and other entries still load":
    let themeFile = writePaletteTheme(
      """
[Palette]
accent = "#123456"

[Colors]
keyword = { fg = "missing" }
lineNum = { fg = "accent" }
"""
    )
    defer:
      removeFile(themeFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(themeFile, vr)
    require loaded.isOk
    require vr.errors.len == 1
    check vr.errors[0].name == "Theme.Colors.keyword.fg"
    check vr.errors[0].val == "missing"
    check loaded.get[EditorColorPairIndex.lineNum].foreground.rgb == rgb("#123456")

  test "Invalid palette entries are reported and skipped":
    let themeFile = writePaletteTheme(
      """
[Palette]
notAColor = "nope"
abcdef = "#123456"
termDefault = "#123456"
"not a name" = "#123456"

[Colors]
keyword = { fg = "#abcdef" }
lineNum = { fg = "notAColor" }
"""
    )
    defer:
      removeFile(themeFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(themeFile, vr)
    require loaded.isOk
    # notAColor, abcdef, termDefault, "not a name", and lineNum's unresolved
    # reference are all reported; the literal color and the other entry load.
    require vr.errors.len == 5
    check vr.errors.countIt(it.name == "Theme.Palette.notAColor") == 1
    check vr.errors.countIt(it.name == "Theme.Palette.abcdef") == 1
    check vr.errors.countIt(it.name == "Theme.Palette.termDefault") == 1
    check vr.errors.countIt(it.name == "Theme.Palette.not a name") == 1
    check vr.errors.countIt(it.name == "Theme.Colors.lineNum.fg") == 1
    check loaded.get[EditorColorPairIndex.keyword].foreground.rgb == rgb("#abcdef")

  test "A palette value cannot reference another palette name":
    let themeFile = writePaletteTheme(
      """
[Palette]
a = "b"
b = "#123456"

[Colors]
keyword = { fg = "b" }
"""
    )
    defer:
      removeFile(themeFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(themeFile, vr)
    require loaded.isOk
    require vr.errors.len == 1
    check vr.errors[0].name == "Theme.Palette.a"
    check vr.errors[0].expected == themePaletteValueExpected
    check loaded.get[EditorColorPairIndex.keyword].foreground.rgb == rgb("#123456")

  test "A non-table [Palette] is reported and [Colors] still loads":
    let themeFile = writePaletteTheme(
      """
Palette = "#123456"

[Colors]
keyword = { fg = "#abcdef" }
"""
    )
    defer:
      removeFile(themeFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(themeFile, vr)
    require loaded.isOk
    require vr.errors.len == 1
    check vr.errors[0].name == "Theme.Palette"
    check loaded.get[EditorColorPairIndex.keyword].foreground.rgb == rgb("#abcdef")

  test "Loading records the palette and the channels written by name":
    let themeFile = writePaletteTheme(
      """
[Palette]
dimmed1 = "#3b3c35"
dimmed2 = "#112233"

[Colors]
foreground = "dimmed1"
keyword = { fg = "dimmed2", bg = "#445566" }
lineNum = { fg = "#777777", bg = "dimmed2" }
"""
    )
    defer:
      removeFile(themeFile)

    var vr = newValidationResult()
    let loaded = loadThemeWithSource(themeFile, vr)
    require loaded.isOk
    check vr.errors.len == 0
    let source = loaded.get[1]
    check source.palette.len == 2
    check source.palette["dimmed1"] == rgb("#3b3c35")
    check source.refs[(index: EditorColorPairIndex.default, isFg: true)] == "dimmed1"
    check source.refs[(index: EditorColorPairIndex.keyword, isFg: true)] == "dimmed2"
    check (index: EditorColorPairIndex.keyword, isFg: false) notin source.refs
    check source.refs[(index: EditorColorPairIndex.lineNum, isFg: false)] == "dimmed2"
    check (index: EditorColorPairIndex.lineNum, isFg: true) notin source.refs

  test "Saving keeps references and the palette, except for the changed channel":
    let themeFile = writePaletteTheme(
      """
# Hand-written layout saveThemeToToml would not reproduce.
[Palette]
unused = "#999999"
dimmed1 = "#3b3c35"
dimmed2 = "#112233"

[Colors]
foreground = "dimmed1"
background = "#000000"
keyword = { fg = "dimmed2", bg = "#445566" }
lineNum = { fg = "#777777", bg = "dimmed2" }
"""
    )
    inc testFileCounter
    let configFile =
      getTempDir() / "moe_test_theme_palette_cfg_" & $testFileCounter & ".toml"
    defer:
      removeFile(themeFile)
      removeFile(configFile)
      if fileExists(themeFile & ".bac"):
        removeFile(themeFile & ".bac")

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = themeFile
    initTheme(config)
    require not themeColorsEdited()

    # Nothing changed: the hand-written layout survives byte for byte.
    let originalTheme = readFile(themeFile)
    check saveConfigToToml(config, configFile).isOk
    check readFile(themeFile) == originalTheme

    # Change one referenced channel only.
    var colors = themeColors
    colors[EditorColorPairIndex.lineNum].foreground = ThemeColor(rgb: rgb("#0a0b0c"))
    setThemeColors(colors)
    check saveConfigToToml(config, configFile).isOk

    let saved = readFile(themeFile)
    check saved.contains "\n[Palette]\n"
    check saved.contains "unused = \"#999999\""
    check saved.contains "dimmed1 = \"#3b3c35\""
    check saved.contains "dimmed2 = \"#112233\""
    check saved.contains "foreground = \"dimmed1\""
    check saved.contains "keyword = { fg = \"dimmed2\", bg = \"#445566\" }"
    check saved.contains "lineNum = { fg = \"#0a0b0c\", bg = \"dimmed2\" }"
    # An unused name keeps its place in the original order.
    check saved.find("unused") < saved.find("dimmed1")
    check saved.find("dimmed1") < saved.find("dimmed2")

    # The saved file reloads to the same colors.
    let reloaded = loadThemeFromToml(themeFile)
    require reloaded.isOk
    check reloaded.get == colors

  test "Saving keeps a termDefault palette value and a bg-only name":
    let themeFile = writePaletteTheme(
      """
[Palette]
term = "termDefault"
accent = "#123456"

[Colors]
currentLine = { bg = "accent" }
currentColumn = { bg = "accent" }
keyword = { fg = "term" }
"""
    )
    inc testFileCounter
    let configFile =
      getTempDir() / "moe_test_theme_palette_term_cfg_" & $testFileCounter & ".toml"
    defer:
      removeFile(themeFile)
      removeFile(configFile)
      if fileExists(themeFile & ".bac"):
        removeFile(themeFile & ".bac")

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = themeFile
    initTheme(config)
    require not themeColorsEdited()

    # Change a channel written as a literal to force a rewrite.
    var colors = themeColors
    colors[EditorColorPairIndex.lineNum].foreground = ThemeColor(rgb: rgb("#0a0b0c"))
    setThemeColors(colors)
    check saveConfigToToml(config, configFile).isOk

    let saved = readFile(themeFile)
    check saved.contains "term = \"termDefault\""
    check saved.contains "currentLine = { bg = \"accent\" }"
    check saved.contains "currentColumn = { bg = \"accent\" }"
    check saved.contains "keyword = { fg = \"term\" }"

    # The saved file reloads to the same colors.
    let reloaded = loadThemeFromToml(themeFile)
    require reloaded.isOk
    check reloaded.get == colors

  test "Hex-like names with an underscore are names":
    let themeFile = writePaletteTheme(
      """
[Palette]
face_1 = "#112233"
abc_de = "#445566"

[Colors]
keyword = { fg = "face_1", bg = "abc_de" }
lineNum = { fg = "dead_b" }
"""
    )
    defer:
      removeFile(themeFile)

    var vr = newValidationResult()
    let loaded = loadThemeFromToml(themeFile, vr)
    require loaded.isOk
    require vr.errors.len == 1
    check vr.errors[0].name == "Theme.Colors.lineNum.fg"
    check loaded.get[EditorColorPairIndex.keyword].foreground.rgb == rgb("#112233")
    check loaded.get[EditorColorPairIndex.keyword].background.rgb == rgb("#445566")

  proc loadForSave(content: string): tuple[config: EditorConfig, themeFile: string] =
    result.themeFile = writePaletteTheme(content)
    result.config = newEditorConfig()
    result.config.theme.kind = tkConfig
    result.config.theme.path = result.themeFile
    initTheme(result.config)

  proc editColor(index: EditorColorPairIndex, isFg: bool, hex: string) =
    var colors = themeColors
    if isFg:
      colors[index].foreground = ThemeColor(rgb: rgb(hex))
    else:
      colors[index].background = ThemeColor(rgb: rgb(hex))
    setThemeColors(colors)

  template checkSaveRoundTrip(config: EditorConfig, themeFile: string) =
    check saveConfigToToml(config, themeFile & ".cfg").isOk
    let want = themeColors
    var vr = newValidationResult()
    let reloaded = loadTheme(config, vr)
    require reloaded.isOk
    check not vr.hasErrors
    check reloaded.get == want

  template removeSaved(themeFile: string) =
    for f in [themeFile, themeFile & ".bac", themeFile & ".cfg"]:
      removeFile(f)

  test "Entries that inherit the background follow the palette after a save":
    let (config, themeFile) = loadForSave(
      """
[Palette]
base = "#112233"

[Colors]
background = "base"
lineNum = { fg = "#777777" }
"""
    )
    defer:
      removeSaved(themeFile)

    editColor(EditorColorPairIndex.keyword, true, "#0a0b0c")
    checkSaveRoundTrip(config, themeFile)
    let saved = readFile(themeFile)
    check "keyword = { fg = \"#0a0b0c\" }" in saved
    check "lineNum = { fg = \"#777777\" }" in saved

    writeFile(themeFile, saved.replace("base = \"#112233\"", "base = \"#223344\""))
    let recolored = loadThemeFromToml(themeFile)
    require recolored.isOk
    check recolored.get[EditorColorPairIndex.lineNum].background.rgb == rgb("#223344")
    check recolored.get[EditorColorPairIndex.keyword].background.rgb == rgb("#223344")

  test "Changing what entries inherit from keeps their current colors":
    let (config, themeFile) = loadForSave(
      """
[Colors]
background = "#112233"
builtin = { fg = "#445566" }
"""
    )
    defer:
      removeSaved(themeFile)

    editColor(EditorColorPairIndex.default, false, "#221133")
    editColor(EditorColorPairIndex.builtin, true, "#0a0b0c")
    check themeColors[EditorColorPairIndex.markdownHeading].foreground.rgb ==
      rgb("#445566")
    checkSaveRoundTrip(config, themeFile)

  test "Changing part of an adapted diff tint keeps the rest":
    let (config, themeFile) = loadForSave(
      """
[Colors]
foreground = "#111111"
background = "#f0f0f0"
"""
    )
    defer:
      removeSaved(themeFile)

    editColor(EditorColorPairIndex.diffViewerAddedWord, true, "#0a0b0c")
    checkSaveRoundTrip(config, themeFile)

  test "A background turned light keeps the diff tints that were saved":
    for tints in ["", "diffViewerAddedLineBg = { bg = \"#17301c\" }\n"]:
      let (config, themeFile) =
        loadForSave("[Colors]\nforeground = \"#dadada\"\n" & tints)
      defer:
        removeSaved(themeFile)

      editColor(EditorColorPairIndex.default, false, "#f0f0f0")
      checkSaveRoundTrip(config, themeFile)

  test "Only the diff tints a light theme leaves out are adapted":
    let (_, themeFile) = loadForSave(
      """
[Colors]
background = "#f0f0f0"
diffViewerAddedLineBg = { bg = "#17301c" }
"""
    )
    defer:
      removeSaved(themeFile)

    check themeColors[EditorColorPairIndex.diffViewerAddedLineBg] ==
      DefaultColors[EditorColorPairIndex.diffViewerAddedLineBg]
    check themeColors[EditorColorPairIndex.diffViewerDeletedLineBg] ==
      LightColors[EditorColorPairIndex.diffViewerDeletedLineBg]

  test "A name replaced by a saved color does not come back":
    let (config, themeFile) = loadForSave(
      """
[Palette]
dimmed1 = "#3b3c35"

[Colors]
lineNum = { fg = "dimmed1" }
"""
    )
    defer:
      removeSaved(themeFile)

    editColor(EditorColorPairIndex.lineNum, true, "#0a0b0c")
    checkSaveRoundTrip(config, themeFile)
    editColor(EditorColorPairIndex.lineNum, true, "#3b3c35")
    checkSaveRoundTrip(config, themeFile)
    check "lineNum = { fg = \"#3b3c35\" }" in readFile(themeFile)

  test "Switching to a theme without a palette drops the old one":
    let paletteTheme = writePaletteTheme(
      """
[Palette]
dimmed1 = "#3b3c35"

[Colors]
foreground = "dimmed1"
"""
    )
    let plainTheme = writePaletteTheme(
      """
[Colors]
keyword = { fg = "#123456" }
"""
    )
    inc testFileCounter
    let configFile =
      getTempDir() / "moe_test_theme_palette_switch_cfg_" & $testFileCounter & ".toml"
    defer:
      removeFile(paletteTheme)
      removeFile(plainTheme)
      removeFile(configFile)
      if fileExists(plainTheme & ".bac"):
        removeFile(plainTheme & ".bac")

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = paletteTheme
    initTheme(config)
    check not themeSource.isEmpty

    config.theme.path = plainTheme
    initTheme(config)
    check themeSource.isEmpty

    var colors = themeColors
    colors[EditorColorPairIndex.lineNum].foreground = ThemeColor(rgb: rgb("#0a0b0c"))
    setThemeColors(colors)
    check saveConfigToToml(config, configFile).isOk
    check "\n[Palette]\n" notin readFile(plainTheme)

  test "A fallback to defaults drops the palette":
    withTempHome(tmpHome):
      let paletteTheme = writePaletteTheme(
        """
[Palette]
dimmed1 = "#3b3c35"

[Colors]
foreground = "dimmed1"
"""
      )
      let brokenTheme = writePaletteTheme("[Colors\n")
      inc testFileCounter
      let configFile =
        getTempDir() / "moe_test_theme_palette_fallback_cfg_" & $testFileCounter &
        ".toml"
      # Only the default theme file is created when missing.
      let missingTheme = tmpHome / ".config" / "moe" / "themes" / "dark.toml"
      defer:
        removeFile(paletteTheme)
        removeFile(brokenTheme)
        removeFile(configFile)
        if fileExists(missingTheme):
          removeFile(missingTheme)
        if fileExists(missingTheme & ".bac"):
          removeFile(missingTheme & ".bac")

      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = paletteTheme
      initTheme(config)
      check not themeSource.isEmpty

      config.theme.path = brokenTheme
      initTheme(config)
      check themeSource.isEmpty
      check themeFileColors.isNone

      # The missing file is bootstrapped without the previous palette.
      config.theme.path = missingTheme
      initTheme(config)
      check fileExists(missingTheme)
      check "\n[Palette]\n" notin readFile(missingTheme)
      check "\nstatusLineMode = " in readFile(missingTheme)
      check "statusLineNormalMode" notin readFile(missingTheme)
      check themeSource.statusLineModes.len > 0

suite "Config - Status line colors shared by all modes":
  setup:
    let
      savedThemeColors = themeColors
      savedThemeFileColors = themeFileColors
      savedThemeSource = themeSource

  teardown:
    setThemeColors(savedThemeColors)
    themeFileColors = savedThemeFileColors
    themeSource = savedThemeSource

  proc writeTheme(content: string): string =
    inc testFileCounter
    result = getTempDir() / "moe_test_theme_status_" & $testFileCounter & ".toml"
    writeFile(result, content)

  proc pair(fg, bg: string): ColorPair =
    ColorPair(
      foreground: ThemeColor(rgb: rgb(fg)), background: ThemeColor(rgb: rgb(bg))
    )

  const sharedTheme = """
[Palette]
accent = "#123456"

[Colors]
statusLineInsertMode = { bg = "#0a0b0c" }
statusLineMode = { fg = "accent", bg = "#010203" }
statusLineModeLabel = { bg = "#040506" }
statusLineModeInactive = { fg = "#070809" }
"""

  test "Each key covers every mode":
    for kind in StatusLineModeColor:
      check StatusLineModeEntries[kind].card == 21
    check StatusLineModeEntries[slmLine] * StatusLineModeEntries[slmLabel] == {}
    check EditorColorPairIndex.statusLineNormalModeInactive in
      StatusLineModeEntries[slmInactive]

  test "They set what the per-mode keys leave out":
    let themeFile = writeTheme(sharedTheme)
    defer:
      removeFile(themeFile)
    var vr = newValidationResult()
    let loaded = loadThemeFromToml(themeFile, vr)
    require loaded.isOk
    check vr.errors.len == 0
    let c = loaded.get
    check c[EditorColorPairIndex.statusLineNormalMode] == pair("#123456", "#010203")
    # fg and bg are resolved separately
    check c[EditorColorPairIndex.statusLineInsertMode] == pair("#123456", "#0a0b0c")
    check c[EditorColorPairIndex.statusLineFileTreeModeLabel].background.rgb ==
      rgb("#040506")
    check c[EditorColorPairIndex.statusLineFileTreeModeLabel].foreground ==
      DefaultColors[EditorColorPairIndex.statusLineFileTreeModeLabel].foreground
    check c[EditorColorPairIndex.statusLineVisualModeInactive].foreground.rgb ==
      rgb("#070809")
    check c[EditorColorPairIndex.statusLineGitBranch] ==
      DefaultColors[EditorColorPairIndex.statusLineGitBranch]

  test "Inactive colors they set are not filled in from the active ones":
    let themeFile = writeTheme(
      """
[Colors]
statusLineInsertMode = { fg = "#111111", bg = "#222222" }
statusLineModeInactive = { fg = "#333333", bg = "#444444" }
"""
    )
    defer:
      removeFile(themeFile)
    let loaded = loadThemeFromToml(themeFile)
    require loaded.isOk
    for index in StatusLineModeEntries[slmInactive]:
      check loaded.get[index] == pair("#333333", "#444444")

  test "Inactive colors no key sets take the shared active ones":
    let themeFile = writeTheme(
      """
[Colors]
statusLineMode = { fg = "#111111", bg = "#222222" }
statusLineVisualModeInactive = { fg = "#222222" }
"""
    )
    defer:
      removeFile(themeFile)
      removeFile(themeFile & ".bac")
    var vr = newValidationResult()
    let loaded = loadThemeWithSource(themeFile, vr)
    require loaded.isOk
    var (colors, source) = loaded.get
    check colors[EditorColorPairIndex.statusLineNormalModeInactive] ==
      pair("#111111", "#222222")
    check colors[EditorColorPairIndex.statusLineVisualModeInactive] ==
      pair("#222222", "#111111")

    # A save keeps the filled in colors out
    colors[EditorColorPairIndex.comment].foreground = ThemeColor(rgb: rgb("#777777"))
    require saveThemeToToml(colors, themeFile, source).isOk
    check "statusLineNormalModeInactive" notin readFile(themeFile)
    check loadThemeFromToml(themeFile).get == colors

  test "Invalid values are reported":
    let themeFile = writeTheme(
      """
[Colors]
statusLineMode = { fg = "nope", other = "#000000" }
statusLineModeLabel = {}
statusLineModeInactive = "#000000"
"""
    )
    defer:
      removeFile(themeFile)
    var vr = newValidationResult()
    let loaded = loadThemeFromToml(themeFile, vr)
    require loaded.isOk
    check vr.errors.len == 4
    check loaded.get == DefaultColors

  test "Saving keeps them and writes only the mode that was changed":
    let themeFile = writeTheme(sharedTheme)
    defer:
      removeFile(themeFile)
      removeFile(themeFile & ".bac")
    var vr = newValidationResult()
    let config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = themeFile
    initTheme(config, vr)
    var colors = themeColors
    colors[EditorColorPairIndex.statusLineVisualMode].foreground =
      ThemeColor(rgb: rgb("#0d0e0f"))
    check saveThemeToToml(colors, themeFile, themeSource).isOk

    let saved = readFile(themeFile)
    check "statusLineMode = { fg = \"accent\", bg = \"#010203\" }" in saved
    check "statusLineModeLabel = { bg = \"#040506\" }" in saved
    check "statusLineModeInactive = { fg = \"#070809\" }" in saved
    check "statusLineInsertMode = { bg = \"#0a0b0c\" }" in saved
    check "statusLineVisualMode = { fg = \"#0d0e0f\" }" in saved
    check "statusLineNormalMode" notin saved
    let reloaded = loadThemeFromToml(themeFile)
    require reloaded.isOk
    check reloaded.get == colors

  test "A seeded theme file uses them":
    inc testFileCounter
    let themeFile = getTempDir() / "moe_test_theme_status_" & $testFileCounter & ".toml"
    defer:
      removeFile(themeFile)
    check saveThemeToToml(
      DefaultColors, themeFile, sharedStatusLineSource(DefaultColors)
    ).isOk
    let saved = readFile(themeFile)
    check "statusLineMode = " in saved
    check "statusLineNormalMode" notin saved
    let reloaded = loadThemeFromToml(themeFile)
    require reloaded.isOk
    check reloaded.get == DefaultColors

suite "Config - Theme path containment (regression)":
  test "isThemePathAllowed accepts only files inside moe config dir":
    withTempHome(tmpHome):
      let inside = tmpHome / ".config" / "moe" / "themes" / "dark.toml"
      check isThemePathAllowed(inside)
      check not isThemePathAllowed("")
      check not isThemePathAllowed(getTempDir() / "moe_escape.toml")
      check not isThemePathAllowed(
        tmpHome / ".config" / "moe" / "themes" / ".." / ".." / "evil.toml"
      )
      # The base dir itself is not a theme file.
      check not isThemePathAllowed(tmpHome / ".config" / "moe")

  when defined(windows):
    test "isThemePathAllowed rejects paths on another root":
      # `relativePath` cannot relate these to the config dir (different
      # drive / UNC root), so containment must not accept them through
      # its unchanged-absolute fallback.
      check not isThemePathAllowed("Q:/moe_theme_escape/theme.toml")
      check not isThemePathAllowed("\\moe_theme_escape\\theme.toml")
      check not isThemePathAllowed("\\\\moe-test\\share\\theme.toml")

  test "An empty or relative XDG_CONFIG_HOME is ignored":
    withTempHome(tmpHome):
      let
        homeDir = tmpHome / ".config" / "moe"
        project = tmpHome / "project"
        origDir = getCurrentDir()
      for dir in [project / "moe", project / "rel" / "moe"]:
        createDir(dir)
        writeFile(dir / "moerc.toml", "")
        writeFile(dir / "keybindings.toml", "")
      createDir(homeDir)
      setCurrentDir(project)
      defer:
        setCurrentDir(origDir)

      for xdg in ["", "rel"]:
        putEnv("XDG_CONFIG_HOME", xdg)
        check ConfigSources().configFilePath == homeDir / "moerc.toml"
        check getKeyMappingFilePath() == ""
        check isThemePathAllowed(homeDir / "themes" / "dark.toml")
        check not isThemePathAllowed(project / xdg / "moe" / "themes" / "dark.toml")

      writeFile(homeDir / "keybindings.toml", "")
      for xdg in ["", "rel"]:
        putEnv("XDG_CONFIG_HOME", xdg)
        check getKeyMappingFilePath() == homeDir / "keybindings.toml"

  when defined(posix):
    test "A relative HOME never makes the working directory a config dir":
      withTempHome(tmpHome):
        let
          gone = tmpHome / "gone"
          origDir = getCurrentDir()
        createDir(gone / "rel" / ".config" / "moe")
        writeFile(gone / "rel" / ".config" / "moe" / "keybindings.toml", "")
        setCurrentDir(gone)
        defer:
          setCurrentDir(origDir)
        putEnv("HOME", "rel")

        let dirs = moeConfigDirs()
        check dirs.len == 1
        check dirs[0].isAbsolute
        check not dirs[0].startsWith(gone)
        check not getKeyMappingFilePath().startsWith("rel")

        when defined(linux):
          removeDir(gone)
          check moeConfigDirs() == dirs
          check not isThemePathAllowed(gone / "rel/.config/moe/themes/dark.toml")
          check isThemePathAllowed(dirs[0] / "themes" / "dark.toml")

  when defined(linux):
    test "A missing theme file is created after the working directory was deleted":
      withTempHome(tmpHome):
        let
          themeFile = tmpHome / ".config" / "moe" / "themes" / "dark.toml"
          gone = tmpHome / "gone"
          origDir = getCurrentDir()
        var config = newEditorConfig()
        config.theme.kind = tkConfig
        config.theme.path = themeFile
        createDir(gone)
        setCurrentDir(gone)
        defer:
          setCurrentDir(origDir)
        removeDir(gone)

        check isThemePathAllowed(themeFile)
        # Relative to the config dir, never the working directory.
        check isThemePathAllowed(
          resolveThemePath("themes" / "dark.toml", ConfigSources().configDir)
        )

        var vr = newValidationResult()
        initTheme(config, vr)
        check not vr.hasErrors
        check fileExists(themeFile)

  test "Theme files under XDG_CONFIG_HOME are allowed and bootstrapped":
    withTempHome(tmpHome):
      let xdgDir = tmpHome / "xdg"
      let origXdg = getEnv("XDG_CONFIG_HOME")
      putEnv("XDG_CONFIG_HOME", xdgDir)
      defer:
        if origXdg.len > 0:
          putEnv("XDG_CONFIG_HOME", origXdg)
        else:
          delEnv("XDG_CONFIG_HOME")

      let themeFile = xdgDir / "moe" / "themes" / "dark.toml"
      check isThemePathAllowed(themeFile)

      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = themeFile
      var vr = newValidationResult()
      initTheme(config, vr)

      check not vr.hasErrors
      check fileExists(themeFile)
      check themeFileColors.isSome

  test "initTheme does not create dirs/files outside config dir (absolute)":
    inc testFileCounter
    let baseDir = getTempDir() / "moe_test_theme_escape_" & $testFileCounter
    # The name of the one file seeded, so that only its directory refuses it.
    let themeFile = baseDir / "subdir" / "dark.toml"
    defer:
      if dirExists(baseDir):
        removeDir(baseDir)

    check not dirExists(baseDir)

    # Seed a non-default theme so the fallback to OneDarkColors is observable.
    var seededColors = DefaultColors
    seededColors[EditorColorPairIndex.keyword].foreground =
      ThemeColor(rgb: Rgb(red: 0x12, green: 0x34, blue: 0x56))
    setThemeColors(seededColors)
    check themeColors != DefaultColors

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = themeFile
    var vr = newValidationResult()
    initTheme(config, vr)

    check vr.hasErrors
    check vr.errors.anyIt("Theme.path" in it.name)
    check not dirExists(baseDir)
    check not fileExists(themeFile)
    check themeFileColors.isNone
    check themeColors == OneDarkColors

  test "initTheme does not create via ../ traversal":
    withTempHome(tmpHome):
      let themeFile = tmpHome / ".config" / "moe" / "themes" / ".." / ".." / "dark.toml"
      let resolved = normalizedPath(absolutePath(expandTilde(themeFile)))

      check not isThemePathAllowed(themeFile)
      check not fileExists(resolved)

      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = themeFile
      var vr = newValidationResult()
      initTheme(config, vr)

      check vr.hasErrors
      check vr.errors.anyIt("Theme.path" in it.name)
      check not fileExists(resolved)
      check themeFileColors.isNone

  test "saveConfigToToml does not bootstrap outside config dir":
    inc testFileCounter
    let configFile =
      getTempDir() / "moe_test_save_cfg_escape_" & $testFileCounter & ".toml"
    let baseDir = getTempDir() / "moe_test_save_theme_escape_" & $testFileCounter
    let themeFile = baseDir / "subdir" / "theme.toml"
    defer:
      if fileExists(configFile):
        removeFile(configFile)
      if dirExists(baseDir):
        removeDir(baseDir)

    check not dirExists(baseDir)

    var config = newEditorConfig()
    config.theme.kind = tkConfig
    config.theme.path = themeFile

    setThemeColors(DefaultColors)
    themeFileColors = none(ThemeColors)

    let result = saveConfigToToml(config, configFile)
    check result.isErr
    # The rejection happens before any write, so neither the config file
    # nor the theme file may be left behind.
    check not fileExists(configFile)
    check not dirExists(baseDir)
    check not fileExists(themeFile)

suite "Config Validation - KeyMapping section":
  test "Normal key mappings":
    let toml = """
[KeyMapping.Normal]
"C-s" = "save"
"jj" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Normal].len == 2
    check config.keyMapping.perMode[Normal]["C-s"].rhs == "save"
    check config.keyMapping.perMode[Normal]["jj"].rhs == "Escape"

  test "Removed QuickRun mode is rejected; BookmarkManager/FileTree mappable (parity)":
    # BookmarkManager/FileTree were mappable via the old keybindings.toml
    # [[keybinding]] surface; the unified [KeyMapping] surface must accept
    # them too. The QuickRun mode no longer exists, so its section is now
    # rejected as an unknown key.
    let toml = """
[KeyMapping.QuickRun]
"q" = "Escape"

[KeyMapping.BookmarkManager]
"d" = "Escape"

[KeyMapping.FileTree]
"r" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check vr.hasErrors
    check vr.errors.anyIt(it.kind == sikUnknownKey and it.name == "KeyMapping.QuickRun")
    check config.keyMapping.perView[mskBookmarkManager]["d"].rhs == "Escape"
    check config.keyMapping.perMode[FileTree]["r"].rhs == "Escape"

  test "All modes":
    let toml = """
[KeyMapping.Normal]
"C-s" = "save"

[KeyMapping.Insert]
"jj" = "Escape"

[KeyMapping.Visual]
"C-c" = "Escape"

[KeyMapping.VisualAll]
"C-a" = "Escape"

[KeyMapping.VisualLine]
"C-c" = "Escape"

[KeyMapping.VisualBlock]
"C-c" = "Escape"

[KeyMapping.Replace]
"C-c" = "Escape"

[KeyMapping.Command]
"C-a" = "Home"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Normal].len == 1
    check config.keyMapping.perMode[Insert].len == 1
    check config.keyMapping.perMode[Visual].len == 1
    check config.keyMapping.visualAll.len == 1
    check config.keyMapping.perMode[VisualLine].len == 1
    check config.keyMapping.perMode[VisualBlock].len == 1
    check config.keyMapping.perMode[Replace].len == 1
    check config.keyMapping.perMode[Command].len == 1
    check config.keyMapping.perMode[Normal]["C-s"].rhs == "save"
    check config.keyMapping.perMode[Insert]["jj"].rhs == "Escape"
    check config.keyMapping.perMode[Visual]["C-c"].rhs == "Escape"
    check config.keyMapping.visualAll["C-a"].rhs == "Escape"
    check config.keyMapping.perMode[VisualLine]["C-c"].rhs == "Escape"
    check config.keyMapping.perMode[VisualBlock]["C-c"].rhs == "Escape"
    check config.keyMapping.perMode[Replace]["C-c"].rhs == "Escape"
    check config.keyMapping.perMode[Command]["C-a"].rhs == "Home"

  test "Empty KeyMapping section":
    let toml = """
[KeyMapping]
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.all.len == 0
    check config.keyMapping.perMode[Normal].len == 0
    check config.keyMapping.perMode[Insert].len == 0
    check config.keyMapping.perMode[Visual].len == 0
    check config.keyMapping.visualAll.len == 0
    check config.keyMapping.perMode[VisualLine].len == 0
    check config.keyMapping.perMode[VisualBlock].len == 0
    check config.keyMapping.perMode[Replace].len == 0
    check config.keyMapping.perMode[Command].len == 0

  test "No KeyMapping section uses defaults":
    let toml = """
[Standard]
number = true
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.all.len == 0
    check config.keyMapping.perMode[Normal].len == 0
    check config.keyMapping.perMode[Insert].len == 0
    check config.keyMapping.perMode[Visual].len == 0
    check config.keyMapping.visualAll.len == 0
    check config.keyMapping.perMode[VisualLine].len == 0
    check config.keyMapping.perMode[VisualBlock].len == 0
    check config.keyMapping.perMode[Replace].len == 0
    check config.keyMapping.perMode[Command].len == 0
    check config.keyMapping.perView[mskFiler].len == 0
    check config.keyMapping.perView[mskLogViewer].len == 0
    check config.keyMapping.perView[mskHelp].len == 0
    check config.keyMapping.perView[mskBufferManager].len == 0
    check config.keyMapping.perView[mskBackupManager].len == 0
    check config.keyMapping.perView[mskDiffViewer].len == 0
    check config.keyMapping.perMode[Config].len == 0
    check config.keyMapping.perView[mskReferences].len == 0
    check config.keyMapping.perView[mskDocumentSymbol].len == 0
    check config.keyMapping.perView[mskCallHierarchy].len == 0
    check config.keyMapping.perView[mskRecentFile].len == 0
    check config.keyMapping.perView[mskDebug].len == 0
    check config.keyMapping.perMode[Terminal].len == 0

  test "Unknown mode name reports error":
    let toml = """
[KeyMapping.Unknown]
"C-s" = "save"
"""
    let (_, vr) = loadFromTomlString(toml)
    check vr.hasErrors
    let errorNames = vr.errors.mapIt(it.name)
    check "KeyMapping.Unknown" in errorNames

  test "Non-string value reports error":
    let toml = """
[KeyMapping.Normal]
"C-s" = 42
"""
    let (_, vr) = loadFromTomlString(toml)
    check vr.hasErrors
    let errorNames = vr.errors.mapIt(it.name)
    check "KeyMapping.Normal.C-s" in errorNames

  test "Invalid LHS key reports error":
    let toml = """
[KeyMapping.Normal]
"C-1" = "save"
"""
    let (_, vr) = loadFromTomlString(toml)
    check vr.hasErrors
    let errorNames = vr.errors.mapIt(it.name)
    check "KeyMapping.Normal.C-1" in errorNames

  test "Bare unknown RHS is accepted (validated at apply time)":
    # Command existence is no longer checked at load; the RHS is stored verbatim
    # and resolved against the real registry when applyKeyMappings runs.
    let toml = """
[KeyMapping.Normal]
"C-s" = "not-a-command"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Normal]["C-s"].rhs == "not-a-command"

  test "Valid command name RHS passes validation":
    let toml = """
[KeyMapping.Normal]
"C-s" = "save"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Normal]["C-s"].rhs == "save"

  test "Valid key sequence RHS passes validation":
    let toml = """
[KeyMapping.Insert]
"jj" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Insert]["jj"].rhs == "Escape"

  test "S-j to bnext passes validation (#2597)":
    let toml = """
[KeyMapping.Normal]
"S-j" = "bnext"
"S-k" = "bprev"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Normal]["S-j"].rhs == "bnext"
    check config.keyMapping.perMode[Normal]["S-k"].rhs == "bprev"

  test "J to bnext passes validation (#2597)":
    let toml = """
[KeyMapping.Normal]
"J" = "bnext"
"K" = "bprev"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Normal]["J"].rhs == "bnext"
    check config.keyMapping.perMode[Normal]["K"].rhs == "bprev"

  test "Unknown identifier-like RHS is accepted verbatim (#2597 policy)":
    # The load-time vim-concat heuristic was removed: an unknown identifier-like
    # RHS such as "bnxt" is stored as-is and resolved at apply time (where it
    # falls through to a key sequence) rather than rejected here.
    let toml = """
[KeyMapping.Normal]
"S-j" = "bnxt"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Normal]["S-j"].rhs == "bnxt"

  test "Vim-style 2-char concat (jj/gd) still allowed as key sequence":
    let toml = """
[KeyMapping.Insert]
"C-a" = "jj"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Insert]["C-a"].rhs == "jj"

  test "Short Command mode command aliases bd/q/wq pass validation (#2597)":
    # PR #2598 had registered only bnext/bprev/bprevious, so 1-2 char aliases
    # like `bd`, `q`, `wq` silently fell through to Vim concat. They are now
    # registered as Commands and must be accepted as command-name targets.
    let toml = """
[KeyMapping.Normal]
"D" = "bd"
"Q" = "q"
"F2" = "wq"
"X" = "bdelete"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Normal]["D"].rhs == "bd"
    check config.keyMapping.perMode[Normal]["Q"].rhs == "q"
    check config.keyMapping.perMode[Normal]["F2"].rhs == "wq"
    check config.keyMapping.perMode[Normal]["X"].rhs == "bdelete"

  test "Unknown 2-char RHS is still accepted as key sequence (#2597 policy)":
    # Policy decision: 2-char Vim concat (`jj`, `gd` etc.) is preserved for
    # backwards compat. Unknown 2-char tokens like `bx` therefore still pass
    # validation as a key sequence (`b` then `x`). Only 3+ char identifier-
    # like unknown tokens are rejected so users notice command typos.
    let toml = """
[KeyMapping.Normal]
"K" = "bx"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Normal]["K"].rhs == "bx"

  test "All key mappings":
    let toml = """
[KeyMapping.All]
"C-s" = "save"
"C-q" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.all.len == 2
    check config.keyMapping.all["C-s"].rhs == "save"
    check config.keyMapping.all["C-q"].rhs == "Escape"

  test "All with mode-specific coexistence":
    let toml = """
[KeyMapping.All]
"C-s" = "save"

[KeyMapping.Normal]
"C-n" = "Escape"

[KeyMapping.Insert]
"jj" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.all.len == 1
    check config.keyMapping.all["C-s"].rhs == "save"
    check config.keyMapping.perMode[Normal].len == 1
    check config.keyMapping.perMode[Normal]["C-n"].rhs == "Escape"
    check config.keyMapping.perMode[Insert].len == 1
    check config.keyMapping.perMode[Insert]["jj"].rhs == "Escape"

  test "Empty All section":
    let toml = """
[KeyMapping.All]
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.all.len == 0

  test "VisualLine key mappings":
    let toml = """
[KeyMapping.VisualLine]
"C-c" = "Escape"
"C-y" = "visual-yank"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[VisualLine].len == 2
    check config.keyMapping.perMode[VisualLine]["C-c"].rhs == "Escape"
    check config.keyMapping.perMode[VisualLine]["C-y"].rhs == "visual-yank"

  test "VisualBlock key mappings":
    let toml = """
[KeyMapping.VisualBlock]
"C-c" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[VisualBlock].len == 1
    check config.keyMapping.perMode[VisualBlock]["C-c"].rhs == "Escape"

  test "VisualAll key mappings":
    let toml = """
[KeyMapping.VisualAll]
"C-c" = "Escape"
"C-y" = "visual-yank"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.visualAll.len == 2
    check config.keyMapping.visualAll["C-c"].rhs == "Escape"
    check config.keyMapping.visualAll["C-y"].rhs == "visual-yank"

  test "VisualAll with mode-specific coexistence":
    let toml = """
[KeyMapping.VisualAll]
"C-c" = "Escape"

[KeyMapping.Visual]
"C-v" = "save"

[KeyMapping.VisualLine]
"C-l" = "Escape"

[KeyMapping.VisualBlock]
"C-b" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.visualAll.len == 1
    check config.keyMapping.visualAll["C-c"].rhs == "Escape"
    check config.keyMapping.perMode[Visual].len == 1
    check config.keyMapping.perMode[Visual]["C-v"].rhs == "save"
    check config.keyMapping.perMode[VisualLine].len == 1
    check config.keyMapping.perMode[VisualLine]["C-l"].rhs == "Escape"
    check config.keyMapping.perMode[VisualBlock].len == 1
    check config.keyMapping.perMode[VisualBlock]["C-b"].rhs == "Escape"

  test "Bare unknown RHS is accepted in VisualAll/VisualLine/VisualBlock":
    # Like Normal, command existence is not checked at load for these modes.
    let toml = """
[KeyMapping.VisualAll]
"C-s" = "not-a-command"

[KeyMapping.VisualLine]
"C-l" = "not-a-command"

[KeyMapping.VisualBlock]
"C-b" = "not-a-command"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.visualAll["C-s"].rhs == "not-a-command"
    check config.keyMapping.perMode[VisualLine]["C-l"].rhs == "not-a-command"
    check config.keyMapping.perMode[VisualBlock]["C-b"].rhs == "not-a-command"

  test "Filer key mappings":
    let toml = """
[KeyMapping.Filer]
"C-s" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perView[mskFiler].len == 1
    check config.keyMapping.perView[mskFiler]["C-s"].rhs == "Escape"

  test "Multiple special mode key mappings":
    let toml = """
[KeyMapping.Filer]
"C-s" = "Escape"

[KeyMapping.LogViewer]
"C-c" = "Escape"

[KeyMapping.Help]
"C-c" = "Escape"

[KeyMapping.BufferManager]
"C-c" = "Escape"

[KeyMapping.BackupManager]
"C-c" = "Escape"

[KeyMapping.DiffViewer]
"C-c" = "Escape"

[KeyMapping.Config]
"C-c" = "Escape"

[KeyMapping.References]
"C-c" = "Escape"

[KeyMapping.DocumentSymbol]
"C-c" = "Escape"

[KeyMapping.CallHierarchy]
"C-c" = "Escape"

[KeyMapping.RecentFile]
"C-c" = "Escape"

[KeyMapping.Debug]
"C-c" = "Escape"

[KeyMapping.Terminal]
"C-c" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perView[mskFiler].len == 1
    check config.keyMapping.perView[mskLogViewer].len == 1
    check config.keyMapping.perView[mskHelp].len == 1
    check config.keyMapping.perView[mskBufferManager].len == 1
    check config.keyMapping.perView[mskBackupManager].len == 1
    check config.keyMapping.perView[mskDiffViewer].len == 1
    check config.keyMapping.perMode[Config].len == 1
    check config.keyMapping.perView[mskReferences].len == 1
    check config.keyMapping.perView[mskDocumentSymbol].len == 1
    check config.keyMapping.perView[mskCallHierarchy].len == 1
    check config.keyMapping.perView[mskRecentFile].len == 1
    check config.keyMapping.perView[mskDebug].len == 1
    check config.keyMapping.perMode[Terminal].len == 1

  test "Empty special mode KeyMapping section":
    let toml = """
[KeyMapping]
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perView[mskFiler].len == 0
    check config.keyMapping.perView[mskLogViewer].len == 0
    check config.keyMapping.perView[mskHelp].len == 0
    check config.keyMapping.perView[mskBufferManager].len == 0
    check config.keyMapping.perView[mskBackupManager].len == 0
    check config.keyMapping.perView[mskDiffViewer].len == 0
    check config.keyMapping.perMode[Config].len == 0
    check config.keyMapping.perView[mskReferences].len == 0
    check config.keyMapping.perView[mskDocumentSymbol].len == 0
    check config.keyMapping.perView[mskCallHierarchy].len == 0
    check config.keyMapping.perView[mskRecentFile].len == 0
    check config.keyMapping.perView[mskDebug].len == 0
    check config.keyMapping.perMode[Terminal].len == 0

  test "Bare unknown RHS is accepted in special modes":
    let toml = """
[KeyMapping.Filer]
"C-s" = "not-a-command"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perView[mskFiler]["C-s"].rhs == "not-a-command"

  test "Valid command name RHS in special mode":
    let toml = """
[KeyMapping.Filer]
"C-s" = "save"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perView[mskFiler]["C-s"].rhs == "save"

  test "Valid key sequence RHS in special mode":
    let toml = """
[KeyMapping.Terminal]
"jj" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perMode[Terminal]["jj"].rhs == "Escape"

  test "Special mode does not affect editing modes":
    let toml = """
[KeyMapping.Filer]
"C-s" = "save"

[KeyMapping.Normal]
"C-n" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    check config.keyMapping.perView[mskFiler].len == 1
    check config.keyMapping.perMode[Normal].len == 1
    check config.keyMapping.perMode[Insert].len == 0
    check config.keyMapping.perMode[Visual].len == 0
    check config.keyMapping.perView[mskLogViewer].len == 0

  test "Terse string entry defaults (noremap, rfAuto, no args)":
    let toml = """
[KeyMapping.Insert]
"jj" = "Escape"
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    let e = config.keyMapping.perMode[Insert]["jj"]
    check e.rhs == "Escape"
    check e.noremap == true
    check e.rhsForm == rfAuto
    check e.args.len == 0

  test "Inline table: forced key sequence with noremap = false":
    let toml = """
[KeyMapping.Normal]
"x" = { keys = "dd", noremap = false }
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    let e = config.keyMapping.perMode[Normal]["x"]
    check e.rhs == "dd"
    check e.rhsForm == rfKeys
    check e.noremap == false

  test "Inline table: keys that cannot be read say why":
    let (_, vr) =
      loadFromTomlString("[KeyMapping.Normal]\n\"x\" = { keys = \"C-invalid\" }\n")
    check vr.toErrorMessages ==
      @[
        "Invalid value 'C-invalid' for 'KeyMapping.Normal.x.keys': " &
          "Invalid mapping target"
      ]

  test "Inline table: command with spaced args":
    let toml = """
[KeyMapping.Normal]
"C-s" = { command = "save", args = ["a b"] }
"""
    let (config, vr) = loadFromTomlString(toml)
    check not vr.hasErrors
    let e = config.keyMapping.perMode[Normal]["C-s"]
    check e.rhs == "save"
    check e.args == @["a b"]
    check e.rhsForm == rfCommand

  test "Inline table: command + keys is mutually exclusive":
    let toml = """
[KeyMapping.Normal]
"x" = { command = "save", keys = "dd" }
"""
    let (_, vr) = loadFromTomlString(toml)
    check vr.hasErrors

  test "Inline table: non-bool noremap reports error":
    let toml = """
[KeyMapping.Normal]
"x" = { keys = "dd", noremap = 1 }
"""
    let (_, vr) = loadFromTomlString(toml)
    check vr.hasErrors

  test "Inline table: keys + args is rejected":
    let toml = """
[KeyMapping.Normal]
"x" = { keys = "dd", args = ["a"] }
"""
    let (_, vr) = loadFromTomlString(toml)
    check vr.hasErrors

  test "Inline table: keys in Vim's notation, an unread key reported":
    let toml = """
[KeyMapping.Normal]
"x" = { keys = ":w<CR>" }
"y" = { keys = "<Nop>" }
"z" = { keys = "<Cmd>w<CR>" }
"""
    let (config, vr) = loadFromTomlString(toml)
    check config.keyMapping.perMode[Normal]["x"].rhs == ":w<CR>"
    check config.keyMapping.perMode[Normal]["y"].rhs == "<Nop>"
    check "z" notin config.keyMapping.perMode[Normal]
    check vr.errors.len == 1
    check vr.errors[0].name == "KeyMapping.Normal.z.keys"
    check "<Cmd>" in vr.errors[0].expected

suite "Config - saveConfigToToml with KeyMapping":
  test "KeyMapping round-trip":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_keymap_save_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.keyMapping.perMode[Normal]["C-s"] =
      KeyMappingEntry(rhs: "save", noremap: true)
    config.keyMapping.perMode[Insert]["jj"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perMode[Command]["C-a"] =
      KeyMappingEntry(rhs: "Home", noremap: true)

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.keyMapping.all.len == 0
    check loaded.keyMapping.perMode[Normal].len == 1
    check loaded.keyMapping.perMode[Normal]["C-s"].rhs == "save"
    check loaded.keyMapping.perMode[Insert].len == 1
    check loaded.keyMapping.perMode[Insert]["jj"].rhs == "Escape"
    check loaded.keyMapping.perMode[Visual].len == 0
    check loaded.keyMapping.visualAll.len == 0
    check loaded.keyMapping.perMode[VisualLine].len == 0
    check loaded.keyMapping.perMode[VisualBlock].len == 0
    check loaded.keyMapping.perMode[Replace].len == 0
    check loaded.keyMapping.perMode[Command].len == 1
    check loaded.keyMapping.perMode[Command]["C-a"].rhs == "Home"

  test "KeyMapping.All round-trip":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_keymap_all_save_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.keyMapping.all["C-s"] = KeyMappingEntry(rhs: "save", noremap: true)
    config.keyMapping.perMode[Normal]["C-n"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.keyMapping.all.len == 1
    check loaded.keyMapping.all["C-s"].rhs == "save"
    check loaded.keyMapping.perMode[Normal].len == 1
    check loaded.keyMapping.perMode[Normal]["C-n"].rhs == "Escape"

  test "VisualAll/VisualLine/VisualBlock round-trip":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_keymap_visual_save_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.keyMapping.visualAll["C-c"] = KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perMode[Visual]["C-v"] =
      KeyMappingEntry(rhs: "save", noremap: true)
    config.keyMapping.perMode[VisualLine]["C-l"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perMode[VisualBlock]["C-b"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.keyMapping.visualAll.len == 1
    check loaded.keyMapping.visualAll["C-c"].rhs == "Escape"
    check loaded.keyMapping.perMode[Visual].len == 1
    check loaded.keyMapping.perMode[Visual]["C-v"].rhs == "save"
    check loaded.keyMapping.perMode[VisualLine].len == 1
    check loaded.keyMapping.perMode[VisualLine]["C-l"].rhs == "Escape"
    check loaded.keyMapping.perMode[VisualBlock].len == 1
    check loaded.keyMapping.perMode[VisualBlock]["C-b"].rhs == "Escape"

  test "Special mode KeyMapping round-trip":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_keymap_special_save_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.keyMapping.perView[mskFiler]["C-s"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perView[mskLogViewer]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perView[mskHelp]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perView[mskBufferManager]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perView[mskBackupManager]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perView[mskDiffViewer]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perMode[Config]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perView[mskReferences]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perView[mskDocumentSymbol]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perView[mskCallHierarchy]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perView[mskRecentFile]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perView[mskDebug]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)
    config.keyMapping.perMode[Terminal]["C-c"] =
      KeyMappingEntry(rhs: "Escape", noremap: true)

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.keyMapping.perView[mskFiler].len == 1
    check loaded.keyMapping.perView[mskFiler]["C-s"].rhs == "Escape"
    check loaded.keyMapping.perView[mskLogViewer].len == 1
    check loaded.keyMapping.perView[mskHelp].len == 1
    check loaded.keyMapping.perView[mskBufferManager].len == 1
    check loaded.keyMapping.perView[mskBackupManager].len == 1
    check loaded.keyMapping.perView[mskDiffViewer].len == 1
    check loaded.keyMapping.perMode[Config].len == 1
    check loaded.keyMapping.perView[mskReferences].len == 1
    check loaded.keyMapping.perView[mskDocumentSymbol].len == 1
    check loaded.keyMapping.perView[mskCallHierarchy].len == 1
    check loaded.keyMapping.perView[mskRecentFile].len == 1
    check loaded.keyMapping.perView[mskDebug].len == 1
    check loaded.keyMapping.perMode[Terminal].len == 1

  test "Inline entry round-trip (keys = + noremap=false)":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_keymap_inline_save_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.keyMapping.perMode[Normal]["x"] =
      KeyMappingEntry(rhs: "dd", rhsForm: rfKeys, noremap: false)

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    let e = loaded.keyMapping.perMode[Normal]["x"]
    check e.rhs == "dd"
    check e.rhsForm == rfKeys
    check e.noremap == false

  test "Inline command entry round-trip keeps command =":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_keymap_command_save_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.keyMapping.perMode[Normal]["x"] =
      KeyMappingEntry(rhs: "save", rhsForm: rfCommand, noremap: true)

    check saveConfigToToml(config, testFile).isOk
    check "command = \"save\"" in readFile(testFile)

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.keyMapping.perMode[Normal]["x"].rhsForm == rfCommand

  test "Empty KeyMapping not saved":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_keymap_empty_save_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let content = readFile(testFile)
    check "KeyMapping" notin content

suite "Config Validation - CommandAliases section":
  test "Valid CommandAliases config":
    let tomlStr = """
[CommandAliases]
x = { command = "quit" }
ww = { command = "saveall" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.commandAliases["x"].command == "quit"
    check config.commandAliases["ww"].command == "saveall"

  test "Names of tab page commands are the commands they are on the command line":
    let tomlStr = """
[CommandAliases]
gb = { command = "tabNext" }
gf = { command = "tabnext" }
te = { command = "tabedit" }
tf = { command = "tabn" }
tc = { command = "tabc" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.commandAliases["gb"].command == "tabprevious"
    check config.commandAliases["gf"].command == "tabnext"
    check config.commandAliases["te"].command == "tabnew"
    check config.commandAliases["tf"].command == "tabnext"
    check config.commandAliases["tc"].command == "tabclose"

  test "An alias named tabN is kept apart from tabprevious and tabnext":
    let tomlStr = """
[CommandAliases]
tabN = { command = "tabclose" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.commandAliases.len == 1
    check config.commandAliases["tabNext"].command == "tabclose"

  test "An abbreviated command is saved with the full name":
    let tomlStr = """
[CommandAliases]
x = { command = "noh" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.commandAliases["x"].command == "nohlsearch"

  test "With description":
    let tomlStr = """
[CommandAliases]
x = { command = "quit", description = "Exit editor" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.commandAliases["x"].command == "quit"
    check config.commandAliases["x"].description == "Exit editor"

  test "Without description":
    let tomlStr = """
[CommandAliases]
x = { command = "quit" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.commandAliases["x"].description == ""

  test "Invalid command name is detected":
    let tomlStr = """
[CommandAliases]
x = { command = "nonexistent" }
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "CommandAliases.x" in vr.errors[0].name

  test "Non-table value is detected":
    let tomlStr = """
[CommandAliases]
x = 42
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "CommandAliases.x" in vr.errors[0].name

  test "Missing command key is detected":
    let tomlStr = """
[CommandAliases]
x = { description = "test" }
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "CommandAliases.x" in vr.errors[0].name

  test "Keys are lowercased":
    let tomlStr = """
[CommandAliases]
MyAlias = { command = "quit" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check "myalias" in config.commandAliases
    check config.commandAliases["myalias"].command == "quit"

  test "Command values are case-insensitive":
    let tomlStr = """
[CommandAliases]
x = { command = "Quit" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.commandAliases["x"].command == "quit"

suite "Config Validation - ShellCommands section":
  test "Valid ShellCommands config":
    let tomlStr = """
[ShellCommands]
nimbuild = { command = "nimble build" }
nimtest = { command = "nimble test" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.shellCommands["nimbuild"].command == "nimble build"
    check config.shellCommands["nimtest"].command == "nimble test"

  test "With description":
    let tomlStr = """
[ShellCommands]
nimbuild = { command = "nimble build", description = "Build project" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.shellCommands["nimbuild"].command == "nimble build"
    check config.shellCommands["nimbuild"].description == "Build project"

  test "Without description":
    let tomlStr = """
[ShellCommands]
nimbuild = { command = "nimble build" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.shellCommands["nimbuild"].description == ""

  test "Non-table value is detected":
    let tomlStr = """
[ShellCommands]
cmd = 42
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "ShellCommands.cmd" in vr.errors[0].name

  test "Missing command key is detected":
    let tomlStr = """
[ShellCommands]
cmd = { description = "test" }
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "ShellCommands.cmd" in vr.errors[0].name

  test "Keys are lowercased":
    let tomlStr = """
[ShellCommands]
NimBuild = { command = "nimble build" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check "nimbuild" in config.shellCommands

  test "Empty command string is rejected":
    let tomlStr = """
[ShellCommands]
cmd = { command = "" }
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "ShellCommands.cmd.command" in vr.errors[0].name

  test "Shell command value is preserved as-is":
    let tomlStr = """
[ShellCommands]
cmd = { command = "Make -C /opt/project BUILD_TYPE=Release" }
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.shellCommands["cmd"].command ==
      "Make -C /opt/project BUILD_TYPE=Release"

suite "Config Validation - DisabledCommandAliases section":
  test "Valid DisabledCommandAliases config":
    let tomlStr = """
[DisabledCommandAliases]
aliases = ["q", "w"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.disabledCommandAliases == @["q", "w"]

  test "Names are lowercased":
    let tomlStr = """
[DisabledCommandAliases]
aliases = ["Q"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.disabledCommandAliases == @["q"]

  test "tabN disables tabNext, not tabn or tabprevious":
    let tomlStr = """
[DisabledCommandAliases]
aliases = ["tabN"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.disabledCommandAliases == @["tabNext"]

  test "An abbreviation disables the command it stands for":
    let tomlStr = """
[DisabledCommandAliases]
aliases = ["noh"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.disabledCommandAliases == @["nohlsearch"]

  test "Unknown key is detected":
    let tomlStr = """
[DisabledCommandAliases]
unknown = ["q"]
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "DisabledCommandAliases.unknown" in vr.errors[0].name

  test "Non-array value is detected":
    let tomlStr = """
[DisabledCommandAliases]
aliases = "q"
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "DisabledCommandAliases.aliases" in vr.errors[0].name

  test "Non-string element is detected":
    let tomlStr = """
[DisabledCommandAliases]
aliases = [42]
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "DisabledCommandAliases.aliases[0]" in vr.errors[0].name

  test "Non-default alias name is detected":
    let tomlStr = """
[DisabledCommandAliases]
aliases = ["nosuchalias"]
"""
    let (_, vr) = loadFromTomlString(tomlStr)
    check vr.hasErrors
    check "DisabledCommandAliases.aliases[0]" in vr.errors[0].name

  test "Duplicate entries are loaded once":
    let tomlStr = """
[DisabledCommandAliases]
aliases = ["q", "q"]
"""
    let (config, vr) = loadFromTomlString(tomlStr)
    check not vr.hasErrors
    check config.disabledCommandAliases == @["q"]

suite "Config - saveConfigToToml with CommandAliases and ShellCommands":
  test "CommandAliases round-trip":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_aliases_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.commandAliases["x"] = UserCommandEntry(command: "quit")
    config.commandAliases["ww"] = UserCommandEntry(command: "saveall")

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.commandAliases.len == 2
    check loaded.commandAliases["x"].command == "quit"
    check loaded.commandAliases["ww"].command == "saveall"

  test "CommandAliases round-trip with description":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_aliases_desc_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.commandAliases["x"] =
      UserCommandEntry(command: "quit", description: "Exit editor")

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.commandAliases["x"].command == "quit"
    check loaded.commandAliases["x"].description == "Exit editor"

  test "ShellCommands round-trip":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_shellcmds_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.shellCommands["nimbuild"] = UserCommandEntry(command: "nimble build")
    config.shellCommands["gitlog"] = UserCommandEntry(command: "git log --oneline -20")

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.shellCommands.len == 2
    check loaded.shellCommands["nimbuild"].command == "nimble build"
    check loaded.shellCommands["gitlog"].command == "git log --oneline -20"

  test "ShellCommands round-trip with description":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_shellcmds_desc_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.shellCommands["nimbuild"] =
      UserCommandEntry(command: "nimble build", description: "Build project")

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.shellCommands["nimbuild"].command == "nimble build"
    check loaded.shellCommands["nimbuild"].description == "Build project"

  test "DisabledCommandAliases round-trip":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_disabled_aliases_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.disabledCommandAliases = @["w", "q"]

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    # Serialized in sorted order
    check loaded.disabledCommandAliases == @["q", "w"]

  test "Empty CommandAliases and ShellCommands not saved":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_empty_cmds_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let content = readFile(testFile)
    check "CommandAliases" notin content
    check "ShellCommands" notin content
    check "DisabledCommandAliases" notin content

suite "Config - Lsp feature tables round-trip":
  test "Every feature sub-table is written and reloads unchanged":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_lsp_features_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    # Flip every feature away from its default so a table dropped by the
    # serializer shows up as a value reverting on reload.
    for name, value in fieldPairs(config.lsp):
      when value is LspFeatureConfig or value is LspOpenWindowConfig or
          value is LspDiagnosticsConfig or value is LspPopupConfig or
          value is LspSignatureHelpConfig:
        value.enable = not value.enable
    config.lsp.definition.openWindow = true
    config.lsp.diagnostics.autoHoverDelay = 42

    check saveConfigToToml(config, testFile).isOk

    let content = readFile(testFile)
    for name in LspFeatureTableNames:
      check "[Lsp." & name & "]" in content

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    for name, saved, reloaded in fieldPairs(config.lsp, loaded.lsp):
      when saved is LspFeatureConfig or saved is LspOpenWindowConfig or
          saved is LspDiagnosticsConfig or saved is LspPopupConfig or
          saved is LspSignatureHelpConfig:
        if saved != reloaded:
          echo "Lsp feature table did not round-trip: " & name
        check saved == reloaded

suite "Config - Lsp per-language feature tables round-trip":
  test "Written per language, after its server block, sorted":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_lsp_lang_features_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.lsp.servers["rust"] = LspServerConfig(command: "ra")
    config.lsp.languageFeatures["rust"] = {"Hover": false, "CodeLens": true}.toTable
    config.lsp.languageFeatures["nim"] = {"Completion": false}.toTable

    check saveConfigToToml(config, testFile).isOk

    let content = readFile(testFile)
    let
      nimCompletion = content.find("[Lsp.nim.Completion]\nenable = false\n")
      rustServer = content.find("[Lsp.rust]\n")
      rustCodeLens = content.find("[Lsp.rust.CodeLens]\nenable = true\n")
      rustHover = content.find("[Lsp.rust.Hover]\nenable = false\n")
    check nimCompletion >= 0
    check nimCompletion < rustServer
    check rustServer < rustCodeLens
    check rustCodeLens < rustHover
    check "[Lsp.nim]\n" notin content

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.lsp.languageFeatures == config.lsp.languageFeatures
    check not loaded.lsp.servers.hasKey("nim")

suite "Config - Lsp clientCommands round-trip":
  test "Saved only where set, never as the deprecated keys":
    inc testFileCounter
    let testFile =
      getTempDir() / "moe_test_lsp_client_commands_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.lsp.servers["nim"] = LspServerConfig(command: "nimlsp")
    config.lsp.servers["rust"] =
      LspServerConfig(clientCommands: @["rust-analyzer.runSingle"])
    check saveConfigToToml(config, testFile).isOk
    let content = readFile(testFile)
    check content.count("clientCommands") == 1
    check "rustAnalyzer" notin content

    let (loaded, vr) = loadConfigFromToml(testFile).get
    check vr.errors.len == 0
    check loaded.lsp.servers["rust"].clientCommands == @["rust-analyzer.runSingle"]

suite "Config - Lsp server settings round-trip":
  proc roundTripSettings(settingsJson: string): string =
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_lsp_settings_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.lsp.servers["nim"] = LspServerConfig(
      extensions: @[".nim"], command: "nimlsp", trace: ltOff, settings: settingsJson
    )

    let saveResult = saveConfigToToml(config, testFile)
    check saveResult.isOk

    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.lsp.servers.hasKey("nim")
    return loaded.lsp.servers["nim"].settings

  test "Bare keys round-trip unchanged":
    let result = roundTripSettings("""{"rust": {"analyzer": true}}""")
    check parseJson(result) == parseJson("""{"rust": {"analyzer": true}}""")

  test "Keys with spaces are quoted and preserved":
    let result = roundTripSettings("""{"foo bar": 1}""")
    check parseJson(result) == parseJson("""{"foo bar": 1}""")

  test "Keys with dots stay flat instead of becoming nested tables":
    let result = roundTripSettings("""{"foo.bar": 1}""")
    check parseJson(result) == parseJson("""{"foo.bar": 1}""")

  test "Null-valued keys are omitted on save":
    let result = roundTripSettings("""{"keep": 1, "drop": null}""")
    let parsed = parseJson(result)
    check parsed{"keep"} == newJInt(1)
    check parsed{"drop"} == nil

suite "Config Validation - Filetype section":
  test "[Filetype.Extension] maps extensions to canonical filetype names":
    let (config, vr) = loadFromTomlString(
      "[Filetype.Extension]\nfoo = \"java\"\nbar = \"C++\"\nh = \"none\"\n"
    )
    check not vr.hasErrors
    check config.filetypeExtensions.len == 3
    check config.filetypeExtensions["foo"] == "java"
    check config.filetypeExtensions["bar"] == "cpp"
    check config.filetypeExtensions["h"] == "none"

  test "Invalid entries are reported and skipped":
    let (config, vr) = loadFromTomlString(
      "[Filetype.Extension]\n" & "\".foo\" = \"java\"\n" & "\"tar.gz\" = \"java\"\n" &
        "baz = 1\n" & "qux = \"nosuchlang\"\n" & "\"a\\\\b\" = \"java\"\n" &
        "\" \" = \"java\"\n" & "\"foo \" = \"java\"\n" & "\"f\\u001Bo\" = \"java\"\n" &
        "ok = \"nim\"\n"
    )
    check vr.errors.anyIt(it.name == "Filetype.Extension..foo")
    check vr.errors.anyIt(it.name == "Filetype.Extension.tar.gz")
    check vr.errors.anyIt(it.name == "Filetype.Extension.baz")
    check vr.errors.anyIt(it.name == "Filetype.Extension.qux")
    check vr.errors.anyIt(it.name == "Filetype.Extension.a\\b")
    check vr.errors.anyIt(it.name == "Filetype.Extension. ")
    check vr.errors.anyIt(it.name == "Filetype.Extension.foo ")
    check config.filetypeExtensions.len == 1
    check config.filetypeExtensions["ok"] == "nim"

  test "Unknown [Filetype] sub-table is reported":
    let (_, vr) = loadFromTomlString("[Filetype.Pattern]\nx = \"java\"\n")
    check vr.errors.anyIt(it.kind == sikUnknownKey and it.name == "Filetype.Pattern")

  test "recommendedIndent loads, beside [Filetype.Extension]":
    check newEditorConfig().filetype.recommendedIndent
    let (config, vr) = loadFromTomlString(
      "[Filetype]\nrecommendedIndent = false\n[Filetype.Extension]\nfoo = \"java\"\n"
    )
    check not vr.hasErrors
    check not config.filetype.recommendedIndent
    check config.filetypeExtensions["foo"] == "java"

    let (kept, wrong) = loadFromTomlString("[Filetype]\nrecommendedIndent = 1\n")
    check wrong.errors.anyIt(it.name == "Filetype.recommendedIndent")
    check kept.filetype.recommendedIndent

  test "[Filetype.Extension] round-trip":
    inc testFileCounter
    let testFile = getTempDir() / "moe_test_filetype_" & $testFileCounter & ".toml"
    defer:
      removeFile(testFile)

    var config = newEditorConfig()
    config.theme.kind = tkDefault
    config.theme.path = ""
    config.filetypeExtensions["foo"] = "java"
    config.filetypeExtensions["h"] = "none"
    config.filetype.recommendedIndent = false

    check saveConfigToToml(config, testFile).isOk
    check "\nfoo = \"java\"\n" in readFile(testFile)
    let loadResult = loadConfigFromToml(testFile)
    check loadResult.isOk
    let (loaded, vr) = loadResult.get
    check not vr.hasErrors
    check loaded.filetypeExtensions == config.filetypeExtensions
    check not loaded.filetype.recommendedIndent
