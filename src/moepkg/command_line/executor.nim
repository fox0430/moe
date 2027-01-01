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

## Executes a ParsedCommand and returns a CommandLineResult variant. The
## large case dispatch lives here; pure pattern parsing lives in
## substitute_parser, while string -> ParsedCommand conversion lives in
## parser.

import std/[options, strutils]

import pkg/results

import types, substitute_parser
import ../command_line_commands
import ../picker/catalog

proc optionsIgnoreCaseOf*(
    parser: CommandLineParser, pattern: string, noSmartcase: bool
): bool =
  ## What 'ignorecase' and 'smartcase' (unless `noSmartcase`) make of `pattern`.
  parser.optionsIgnoreCase != nil and parser.optionsIgnoreCase(pattern, noSmartcase)

proc substituteFlags*(
    parser: CommandLineParser, pattern, text: string, noSmartcase: bool
): SubstituteFlags =
  ## The flags `text` of a :s of `pattern`.
  text.parseSubstituteFlags(parser.optionsIgnoreCaseOf(pattern, noSmartcase))

proc substitutePattern*(parser: CommandLineParser, typed: string): SubstitutePattern =
  ## What a :s given `typed` looks for. An empty one is the last search, as
  ## Vim's do_sub. Empty when there is none.
  if typed.len > 0:
    SubstitutePattern(pattern: typed)
  elif parser.lastSearch != nil:
    var last = parser.lastSearch()
    last.reused = true
    last
  else:
    SubstitutePattern()

proc typedSubstitutePattern*(
    parser: CommandLineParser, parsed: SubstituteParseResult
): SubstitutePattern =
  ## What a :s being typed as `parsed` looks for so far. An empty pattern is the
  ## last search once its delimiter ends it, as Vim's incsearch uses the last
  ## pattern. Empty when it looks for nothing yet.
  if parsed.isValid and (parsed.pattern.len > 0 or parsed.hasReplacement):
    parser.substitutePattern(parsed.pattern)
  else:
    SubstitutePattern()

proc argumentError*(cmd: ParsedCommand): string =
  ## The error `execute` gives `cmd` for its arguments whatever the editor
  ## holds, empty when none: Vim's E172 for a second file name, as the rest of
  ## the name would be dropped, or a source `:picker` has not.
  let action = cmd.abbreviatedAction.get(cmd.action)
  if action == claSubstitute and "force" in cmd.flags:
    # Vim delimits a pattern with `!` too.
    "Only / is supported as the :s delimiter"
  elif action in {
    claDeleteLines, claRegisters, claTabNext, claTabPrevious, claTabFirst, claTabLast,
    claTabMove, claTabs, claTheme, claTerminalToggle, claTerminals, claTerminalNext,
    claTerminalPrev,
  } and "force" in cmd.flags:
    "E477: No ! allowed"
  elif action == claDeleteLines and cmd.args.len > 0:
    # Vim takes a register and a count, which are not supported.
    "E488: Trailing characters: " & cmd.args.join(" ")
  elif action == claClose and cmd.args.len == 1 and cmd.args[0].allCharsInSet(Digits):
    # Vim's window number, which must not close the active window instead.
    WindowNumberUnsupported
  elif action in {
    claClose, claTabFirst, claTabLast, claTabs, claTerminalToggle, claTerminals,
    claTerminalNext, claTerminalPrev,
  } and cmd.args.len > 0:
    "E488: Trailing characters: " & cmd.args.join(" ")
  elif action in FileNameActions and cmd.args.len > 1:
    "Only one file name allowed"
  elif action == claPicker:
    let spec = parsePickerCommand(cmd.argText, cmd.args)
    if spec.isErr: spec.error else: ""
  else:
    ""

const NoPreviousCommand =
  CommandLineResult(kind: claUnknown, errorMessage: "E34: No previous command")

func expandBang(command: string): Option[string] =
  ## The `:!` command with `\!` as a literal `!`. Vim replaces any other `!`
  ## with the previous command; none is kept, so that is none (E34).
  var expanded = newStringOfCap(command.len)
  var i = 0
  while i < command.len:
    if command[i] == '\\' and i + 1 < command.len and command[i + 1] == '!':
      expanded.add '!'
      i += 2
    elif command[i] == '!':
      return none(string)
    else:
      expanded.add command[i]
      inc i
  some(expanded)

proc execute*(parser: CommandLineParser, cmd: ParsedCommand): CommandLineResult =
  ## Execute a parsed command and return the result
  let argError = cmd.argumentError
  if argError.len > 0:
    return CommandLineResult(kind: claUnknown, errorMessage: argError)
  var cmd = cmd
  cmd.action = cmd.abbreviatedAction.get(cmd.action)
  # A local, so a branch can construct with it as the discriminator.
  let action = cmd.action
  case action
  of claQuit:
    return CommandLineResult(kind: claQuit, forceQuit: "force" in cmd.flags)
  of claClose:
    return CommandLineResult(kind: claClose)
  of claQuitAll:
    return CommandLineResult(kind: claQuitAll, forceQuitAll: "force" in cmd.flags)
  of claSave, claSaveAs:
    return CommandLineResult(
      kind: action,
      filename:
        if cmd.args.len > 0:
          some(cmd.args[0])
        else:
          none(string),
      forceSave: "force" in cmd.flags,
    )
  of claSaveAll:
    return CommandLineResult(kind: claSaveAll, forceSaveAll: "force" in cmd.flags)
  of claSaveAndQuit, claSaveIfModifiedAndQuit:
    return CommandLineResult(
      kind: action,
      saveFilename:
        if cmd.args.len > 0:
          some(cmd.args[0])
        else:
          none(string),
      forceSaveAndQuit: "force" in cmd.flags,
    )
  of claSaveAllAndQuit:
    return CommandLineResult(
      kind: claSaveAllAndQuit, forceSaveAllAndQuit: "force" in cmd.flags
    )
  of claEdit:
    return CommandLineResult(
      kind: claEdit,
      editFilename:
        if cmd.args.len > 0:
          some(cmd.args[0])
        else:
          none(string),
      forceEdit: "force" in cmd.flags,
    )
  of claEnew:
    return CommandLineResult(kind: claEnew)
  of claUndo:
    return CommandLineResult(kind: claUndo)
  of claRedo:
    return CommandLineResult(kind: claRedo)
  of claGoto:
    if cmd.range.kind != erkAddresses:
      return
        CommandLineResult(kind: claUnknown, errorMessage: "No line number specified")
    # `:1,5` moves to the last address, as in vim.
    return CommandLineResult(
      kind: claGoto, gotoAddress: cmd.range.last, gotoFirst: cmd.range.first
    )
  of claSet:
    if cmd.args.len == 0:
      return CommandLineResult(kind: claUnknown, errorMessage: "No option specified")
    let option = cmd.args[0]
    # One option per `:set`. A second word goes on as the value, which
    # executeSet takes only for `:set syntax off`.
    if cmd.args.len > 2 or (cmd.args.len == 2 and "=" in option):
      return CommandLineResult(
        kind: claUnknown, errorMessage: "E474: Invalid argument: " & cmd.args.join(" ")
      )
    if cmd.args.len == 2:
      return CommandLineResult(
        kind: claSet, option: option, value: some(cmd.args[1]), valueAfterSpace: true
      )
    if "=" in option:
      let parts = option.split("=", 1)
      return CommandLineResult(kind: claSet, option: parts[0], value: some(parts[1]))
    return CommandLineResult(kind: claSet, option: option, value: none(string))
  of claSyntax:
    if "force" in cmd.flags:
      return CommandLineResult(kind: claUnknown, errorMessage: "E477: No ! allowed")
    if cmd.args.len == 0:
      # Vim lists the syntax items; ours has none, so it shows the state.
      return CommandLineResult(kind: claSet, option: "syntax?", value: none(string))
    # As Vim's ex_syntax, the subcommand ends where a `!` or anything after
    # it begins: `:syntax on! x` is `on`, and extra words are ignored.
    var subcommand = cmd.args[0]
    while subcommand.len > 0 and subcommand[^1] == '!':
      subcommand.setLen(subcommand.len - 1)
    if subcommand notin ["on", "enable", "off"]:
      return CommandLineResult(
        kind: claUnknown,
        errorMessage: "E410: Invalid :syntax subcommand: " & subcommand,
      )
    return CommandLineResult(kind: claSyntax, syntaxOn: subcommand != "off")
  of claDeleteLines:
    return CommandLineResult(kind: claDeleteLines, deleteRange: cmd.range)
  of claSubstitute:
    # A mapping's words come after the line's own, as in `:s` + ` /a/b/`.
    var text = cmd.argText
    let own = text.splitWhitespace.len
    if cmd.args.len > own:
      if text.strip.len > 0:
        text.add ' '
      text.add cmd.args[own ..^ 1].join(" ")
    let parsed = parseSubstituteArgs(text)
    if not parsed.isValid:
      return CommandLineResult(
        kind: claUnknown,
        errorMessage:
          "Invalid substitute command format. Usage: :s/pattern/replacement/flags",
      )
    # Flags that refuse the :s do so before its pattern is looked for.
    let refusal = parsed.flags.parseSubstituteFlags.refusal
    if refusal.len > 0:
      return CommandLineResult(kind: claUnknown, errorMessage: refusal)
    let target = parser.substitutePattern(parsed.pattern)
    if target.pattern.len == 0:
      return CommandLineResult(
        kind: claUnknown, errorMessage: "E35: No previous regular expression"
      )
    let flags = parser.substituteFlags(target.pattern, parsed.flags, target.noSmartcase)
    return CommandLineResult(
      kind: claSubstitute,
      pattern: target.pattern,
      noSmartcase: target.noSmartcase,
      reusedPattern: target.reused,
      replacement: parsed.replacement,
      substituteFlags: flags,
      substituteFlagsText: parsed.flags,
      substituteRange: cmd.range,
    )
  of claHelp:
    return CommandLineResult(
      kind: claHelp,
      topic:
        if cmd.args.len > 0:
          some(cmd.args[0])
        else:
          none(string),
    )
  of claVSplit:
    return CommandLineResult(
      kind: claVSplit,
      vsplitFilename:
        if cmd.args.len > 0:
          some(cmd.args[0])
        else:
          none(string),
    )
  of claHSplit:
    return CommandLineResult(
      kind: claHSplit,
      hsplitFilename:
        if cmd.args.len > 0:
          some(cmd.args[0])
        else:
          none(string),
    )
  of claNew:
    return CommandLineResult(kind: claNew)
  of claVnew:
    return CommandLineResult(kind: claVnew)
  of claTabNew:
    return CommandLineResult(
      kind: claTabNew,
      tabNewFilename:
        if cmd.args.len > 0:
          some(cmd.args[0])
        else:
          none(string),
    )
  of claTabNext, claTabPrevious, claTabClose, claTabOnly, claTabMove:
    return CommandLineResult(kind: action, tabPageArg: cmd.args.join(" "))
  of claTabFirst, claTabLast, claTabs, claTerminalToggle, claTerminals, claTerminalNext,
      claTerminalPrev:
    return CommandLineResult(kind: action)
  of claBufferNext:
    return CommandLineResult(kind: claBufferNext)
  of claBufferPrev:
    return CommandLineResult(kind: claBufferPrev)
  of claBufferFirst:
    return CommandLineResult(kind: claBufferFirst)
  of claBufferLast:
    return CommandLineResult(kind: claBufferLast)
  of claBufferDelete:
    return CommandLineResult(
      kind: claBufferDelete,
      forceBufferDelete: "force" in cmd.flags,
      deleteBufferArg: cmd.args.join(" "),
    )
  of claBuffer:
    if cmd.args.len > 0:
      return CommandLineResult(kind: claBuffer, bufferArg: cmd.args.join(" "))
    else:
      return
        CommandLineResult(kind: claUnknown, errorMessage: "E86: Buffer name required")
  of claStripWhitespace:
    return CommandLineResult(kind: claStripWhitespace)
  of claFiler:
    return CommandLineResult(
      kind: claFiler,
      filerPath:
        if cmd.args.len > 0:
          some(cmd.args[0])
        else:
          none(string),
    )
  of claChangeDir:
    return CommandLineResult(
      kind: claChangeDir,
      changeDirPath:
        if cmd.args.len > 0:
          some(cmd.args[0])
        else:
          none(string),
    )
  of claLogViewer:
    return CommandLineResult(kind: claLogViewer)
  of claJobs:
    return CommandLineResult(kind: claJobs, stopJobs: "force" in cmd.flags)
  of claQuickRun:
    return CommandLineResult(kind: claQuickRun)
  of claBufferManager:
    return CommandLineResult(kind: claBufferManager)
  of claBackupManager:
    return CommandLineResult(kind: claBackupManager)
  of claRecoveryManager:
    return
      CommandLineResult(kind: claRecoveryManager, allRecovery: "force" in cmd.flags)
  of claRecentFile:
    return CommandLineResult(kind: claRecentFile)
  of claClearSearchHighlight:
    return CommandLineResult(kind: claClearSearchHighlight)
  of claShellCommand:
    if cmd.args.len == 0 or cmd.args[0].len == 0:
      return
        CommandLineResult(kind: claUnknown, errorMessage: "No shell command specified")
    let command = cmd.args[0].expandBang
    if command.isNone:
      return NoPreviousCommand
    return CommandLineResult(kind: claShellCommand, shellCommand: command.get)
  of claFilter:
    if cmd.args.len == 0 or cmd.args[0].len == 0:
      return CommandLineResult(kind: claUnknown, errorMessage: "No filter command")
    let command = cmd.args[0].expandBang
    if command.isNone:
      return NoPreviousCommand
    return CommandLineResult(
      kind: claFilter, filterCommand: command.get, filterRange: cmd.range
    )
  of claBackground:
    return CommandLineResult(kind: claBackground)
  of claJumpList:
    return CommandLineResult(kind: claJumpList)
  of claChanges:
    return CommandLineResult(kind: claChanges)
  of claRegisters:
    return CommandLineResult(kind: claRegisters, registerNames: cmd.args.join(""))
  of claBookmarks:
    return CommandLineResult(kind: claBookmarks)
  of claVersion:
    return CommandLineResult(kind: claVersion)
  of claPrintWorkingDir:
    return CommandLineResult(kind: claPrintWorkingDir)
  of claConflictNext:
    return CommandLineResult(kind: claConflictNext)
  of claConflictPrev:
    return CommandLineResult(kind: claConflictPrev)
  of claBuild:
    return CommandLineResult(kind: claBuild)
  of claDebug:
    return CommandLineResult(kind: claDebug)
  of claConfig:
    return CommandLineResult(kind: claConfig)
  of claPutConfigFile:
    return
      CommandLineResult(kind: claPutConfigFile, forcePutConfig: "force" in cmd.flags)
  of claMan:
    if cmd.args.len > 0:
      return CommandLineResult(kind: claMan, manPage: cmd.args[0])
    else:
      return
        CommandLineResult(kind: claUnknown, errorMessage: "Manual page name required")
  of claTheme:
    let name =
      if cmd.args.len > 0:
        cmd.args[0]
      else:
        ""
    return CommandLineResult(kind: claTheme, themeName: name)
  of claLspLog:
    return CommandLineResult(kind: claLspLog)
  of claLspFormat:
    return CommandLineResult(kind: claLspFormat)
  of claLspRestart:
    return CommandLineResult(kind: claLspRestart)
  of claLspFold:
    return CommandLineResult(kind: claLspFold)
  of claLspExecuteCommand:
    if cmd.args.len > 0:
      let args =
        if cmd.args.len > 1:
          cmd.args[1 ..^ 1]
        else:
          @[]
      return CommandLineResult(
        kind: claLspExecuteCommand, lspCommand: cmd.args[0], lspCommandArgs: args
      )
    else:
      return CommandLineResult(kind: claUnknown, errorMessage: "LSP command required")
  of claLspCallHierarchyIncoming:
    return CommandLineResult(kind: claLspCallHierarchyIncoming)
  of claLspCallHierarchyOutgoing:
    return CommandLineResult(kind: claLspCallHierarchyOutgoing)
  of claTerminal:
    let termCmd =
      if cmd.args.len > 0:
        cmd.args.join(" ")
      else:
        ""
    return CommandLineResult(kind: claTerminal, terminalCommand: termCmd)
  of claMap, claNmap, claImap, claVmap, claRmap, claCmap, claNoremap, claNnoremap,
      claInoremap, claVnoremap, claCnoremap:
    # Fold the :noremap family onto its base map kind, carrying noremap=true so
    # the downstream handler shape stays unchanged. (Nim forbids constructing a
    # variant with a runtime discriminant, hence the explicit literal cases.)
    let noremap =
      cmd.action in {claNoremap, claNnoremap, claInoremap, claVnoremap, claCnoremap}
    if cmd.args.len == 0:
      # No arguments: list mappings
      case cmd.action
      of claMap, claNoremap:
        return CommandLineResult(kind: claMap, mapLhs: "", mapRhs: "", noremap: noremap)
      of claNmap, claNnoremap:
        return
          CommandLineResult(kind: claNmap, mapLhs: "", mapRhs: "", noremap: noremap)
      of claImap, claInoremap:
        return
          CommandLineResult(kind: claImap, mapLhs: "", mapRhs: "", noremap: noremap)
      of claVmap, claVnoremap:
        return
          CommandLineResult(kind: claVmap, mapLhs: "", mapRhs: "", noremap: noremap)
      of claRmap:
        return
          CommandLineResult(kind: claRmap, mapLhs: "", mapRhs: "", noremap: noremap)
      of claCmap, claCnoremap:
        return
          CommandLineResult(kind: claCmap, mapLhs: "", mapRhs: "", noremap: noremap)
      else:
        discard
    # Only a space or a tab ends the keys, as in Vim: a raw CR or FF is a key of
    # the right-hand side, kept as typed.
    let
      text =
        if cmd.argText.startsWith(cmd.args[0]):
          cmd.argText
        else:
          cmd.args.join(" ")
      lhs = text.split({' ', '\t'}, maxsplit = 1)[0]
      rhs = text[lhs.len .. ^1].strip(trailing = false, chars = {' ', '\t'})
    if rhs.len == 0:
      # Vim-compat: `:nmap <prefix>` lists mappings whose lhs starts with
      # <prefix>. Signal that by leaving mapRhs empty; the handler routes an
      # empty rhs to hrMapList with the prefix.
      let prefix = lhs
      case cmd.action
      of claMap, claNoremap:
        return
          CommandLineResult(kind: claMap, mapLhs: prefix, mapRhs: "", noremap: noremap)
      of claNmap, claNnoremap:
        return
          CommandLineResult(kind: claNmap, mapLhs: prefix, mapRhs: "", noremap: noremap)
      of claImap, claInoremap:
        return
          CommandLineResult(kind: claImap, mapLhs: prefix, mapRhs: "", noremap: noremap)
      of claVmap, claVnoremap:
        return
          CommandLineResult(kind: claVmap, mapLhs: prefix, mapRhs: "", noremap: noremap)
      of claRmap:
        return
          CommandLineResult(kind: claRmap, mapLhs: prefix, mapRhs: "", noremap: noremap)
      of claCmap, claCnoremap:
        return
          CommandLineResult(kind: claCmap, mapLhs: prefix, mapRhs: "", noremap: noremap)
      else:
        discard
    case cmd.action
    of claMap, claNoremap:
      return CommandLineResult(kind: claMap, mapLhs: lhs, mapRhs: rhs, noremap: noremap)
    of claNmap, claNnoremap:
      return
        CommandLineResult(kind: claNmap, mapLhs: lhs, mapRhs: rhs, noremap: noremap)
    of claImap, claInoremap:
      return
        CommandLineResult(kind: claImap, mapLhs: lhs, mapRhs: rhs, noremap: noremap)
    of claVmap, claVnoremap:
      return
        CommandLineResult(kind: claVmap, mapLhs: lhs, mapRhs: rhs, noremap: noremap)
    of claRmap:
      return
        CommandLineResult(kind: claRmap, mapLhs: lhs, mapRhs: rhs, noremap: noremap)
    of claCmap, claCnoremap:
      return
        CommandLineResult(kind: claCmap, mapLhs: lhs, mapRhs: rhs, noremap: noremap)
    else:
      discard
  of claUnmap, claNunmap, claIunmap, claVunmap, claRunmap, claCunmap:
    if cmd.args.len < 1:
      let cmdName =
        case cmd.action
        of claNunmap: "nunmap"
        of claIunmap: "iunmap"
        of claVunmap: "vunmap"
        of claRunmap: "runmap"
        of claCunmap: "cunmap"
        else: "unmap"
      return CommandLineResult(
        kind: claUnknown, errorMessage: "Usage: :" & cmdName & " {lhs}"
      )
    # Nothing follows the keys, so spaces only separate them.
    let lhs = cmd.argText.strip
    case cmd.action
    of claUnmap:
      return CommandLineResult(kind: claUnmap, unmapLhs: lhs)
    of claNunmap:
      return CommandLineResult(kind: claNunmap, unmapLhs: lhs)
    of claIunmap:
      return CommandLineResult(kind: claIunmap, unmapLhs: lhs)
    of claVunmap:
      return CommandLineResult(kind: claVunmap, unmapLhs: lhs)
    of claRunmap:
      return CommandLineResult(kind: claRunmap, unmapLhs: lhs)
    of claCunmap:
      return CommandLineResult(kind: claCunmap, unmapLhs: lhs)
    else:
      discard
  of claMapclear:
    return CommandLineResult(kind: claMapclear)
  of claNmapclear:
    return CommandLineResult(kind: claNmapclear)
  of claImapclear:
    return CommandLineResult(kind: claImapclear)
  of claVmapclear:
    return CommandLineResult(kind: claVmapclear)
  of claRmapclear:
    return CommandLineResult(kind: claRmapclear)
  of claCmapclear:
    return CommandLineResult(kind: claCmapclear)
  of claOnlyWindow:
    return CommandLineResult(kind: claOnlyWindow)
  of claEditConfigFile:
    return CommandLineResult(kind: claEditConfigFile)
  of claFileTree:
    return CommandLineResult(
      kind: claFileTree,
      fileTreePath:
        if cmd.args.len > 0:
          some(cmd.args[0])
        else:
          none(string),
    )
  of claCquit:
    return CommandLineResult(kind: claCquit)
  of claRestart:
    return CommandLineResult(kind: claRestart, forceRestart: "force" in cmd.flags)
  of claPicker:
    return CommandLineResult(
      kind: claPicker, pickerSpec: parsePickerCommand(cmd.argText, cmd.args).get
    )
  of claUnknown:
    return CommandLineResult(
      kind: claUnknown,
      errorMessage:
        if cmd.refusal.len > 0:
          cmd.refusal
        else:
          "Not an editor command: " & cmd.rawText,
    )
