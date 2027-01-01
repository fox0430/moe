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

## Command-line types, action enum, result variant, and the
## argument-arity sets (plus isNoArgumentAction).

import std/[tables, options]

import pkg/results

import range_parser, substitute_parser
import ../buffer/search
import ../picker/catalog

export SearchMatch
export range_parser

const WindowNumberUnsupported* = "A window number is not supported"
  ## For `:close N` and the `C-w` keys that take a window number as a count.

type
  CommandLineAction* = enum
    claQuit # :q
    claClose # :close (close the window, never the last one)
    claQuitAll # :qa (quit all)
    claSave # :w
    claSaveAs # :saveas
    claSaveAll # :wa (write all)
    claSaveAndQuit # :wq
    claSaveIfModifiedAndQuit # :x, :xit
    claSaveAllAndQuit # :wqa, :xa (save all and quit)
    claEdit # :e
    claEnew # :ene, :enew (new empty buffer)
    claSet # :set
    claSyntax # :syntax on/off
    claHelp # :help, :h
    claUndo # :undo, :u
    claRedo # :redo
    claSubstitute # :s
    claDeleteLines # :d, :%d (delete lines)
    claGoto # :123 (go to line 123)
    claVSplit # :vs (vertical split)
    claHSplit # :sp (horizontal split)
    claNew # :new (new empty buffer in horizontal split)
    claVnew # :vnew (new empty buffer in vertical split)
    claTabNew # :tabnew, :tabedit (new tab page)
    claTabNext # :tabnext (next tab page, or one by number)
    claTabPrevious # :tabprevious (previous tab page)
    claTabFirst # :tabfirst (first tab page)
    claTabLast # :tablast (last tab page)
    claTabClose # :tabclose (close a tab page)
    claTabOnly # :tabonly (close all other tab pages)
    claTabMove # :tabmove (move the tab page)
    claTabs # :tabs (list the tab pages)
    claBufferNext # :bnext, :bn (next buffer)
    claBufferPrev # :bprev, :bp (previous buffer)
    claBufferFirst # :bfirst, :bf (first buffer)
    claBufferLast # :blast, :bl (last buffer)
    claBufferDelete # :bd, :bdelete (delete buffer)
    claBuffer # :b (switch to buffer by number or name)
    claStripWhitespace # :stripwhitespace, :stripws (remove trailing whitespace)
    claFiler # :filer (open file explorer)
    claChangeDir # :cd (change the current directory)
    claPrintWorkingDir # :pwd (show the current directory)
    claLogViewer # :log (open log viewer)
    claJobs # :jobs (list running external commands), :jobs! (stop them)
    claQuickRun # :run (quick run)
    claBufferManager # :buffers, :ls (open buffer manager)
    claBackupManager # :backup (open backup manager)
    claRecoveryManager # :recover (open crash recovery manager)
    claRecentFile # :recent (open recent file selection mode)
    claClearSearchHighlight # :nohlsearch (clear search highlighting)
    claShellCommand # :! (execute shell command)
    claFilter # :{range}! (filter lines through a command)
    claBackground # :bg (pause editor and show terminal)
    claJumpList # :jump (show jump list)
    claChanges # :changes (show change list)
    claRegisters # :registers, :display (show registers)
    claBookmarks # :bookmarks (show bookmark list)
    claVersion # :version (show version information)
    claConflictNext # :conflictnext (jump to next git conflict block)
    claConflictPrev # :conflictprev (jump to previous git conflict block)
    claBuild # :build (build current buffer)
    claDebug # :debug (open debug mode)
    claConfig # :config (open configuration mode)
    claPutConfigFile # :putconfigfile (write the settings to the config file)
    claMan # :man (show manual page)
    claTheme # :theme (show or change color theme)
    claLspLog # :lsplog (open LSP log viewer)
    claLspFormat # :lspformat (LSP document formatting)
    claLspRestart # :lsprestart (restart LSP server)
    claLspFold # :lspfold (LSP folding range)
    claLspExecuteCommand # :lspexecommand (LSP execute command)
    claLspCallHierarchyIncoming # :lspcallhierarchyincoming (LSP incoming calls)
    claLspCallHierarchyOutgoing # :lspcallhierarchyoutgoing (LSP outgoing calls)
    claTerminal # :terminal (open terminal emulator)
    claTerminalToggle # :tgterm (go to the last shown terminal, or back from one)
    claTerminals # :terms (pick a terminal)
    claTerminalNext # :termnext (next terminal)
    claTerminalPrev # :termprevious (previous terminal)
    claMap # :map {lhs} {rhs} (all modes)
    claNmap # :nmap {lhs} {rhs} (normal mode)
    claImap # :imap {lhs} {rhs} (insert mode)
    claVmap # :vmap {lhs} {rhs} (visual modes)
    claRmap # :rmap {lhs} {rhs} (replace mode)
    claCmap # :cmap {lhs} {rhs} (command-line mode)
    claNoremap # :noremap {lhs} {rhs} (all modes, non-recursive)
    claNnoremap # :nnoremap {lhs} {rhs} (normal mode, non-recursive)
    claInoremap # :inoremap {lhs} {rhs} (insert mode, non-recursive)
    claVnoremap # :vnoremap {lhs} {rhs} (visual modes, non-recursive)
    claCnoremap # :cnoremap {lhs} {rhs} (command-line mode, non-recursive)
    claUnmap # :unmap {lhs} (all modes)
    claNunmap # :nunmap {lhs} (normal mode)
    claIunmap # :iunmap {lhs} (insert mode)
    claVunmap # :vunmap {lhs} (visual modes)
    claRunmap # :runmap {lhs} (replace mode)
    claCunmap # :cunmap {lhs} (command-line mode)
    claMapclear # :mapclear (all modes)
    claNmapclear # :nmapclear (normal mode)
    claImapclear # :imapclear (insert mode)
    claVmapclear # :vmapclear (visual modes)
    claRmapclear # :rmapclear (replace mode)
    claCmapclear # :cmapclear (command-line mode)
    claOnlyWindow # :only (close all other windows)
    claEditConfigFile # :moerc (open config file for editing)
    claFileTree # :filetree (toggle file tree sidebar)
    claCquit # :cq, :cquit (quit with non-zero exit code)
    claRestart
      # :restart (quit all, then start moe again as it was started, `+` commands aside)
    claPicker # :picker (a list to filter by typing and open an item from)
    claUnknown # Unknown command

  ExecLine* = object
    ## A `:` line run without being typed: `@:`'s, or the `:` command a mapping
    ## names, with the arguments the mapping gives passed whole after the
    ## line's own.
    text*: string ## Without the leading `:`
    args*: seq[string]

  ParsedCommand* = object
    action*: CommandLineAction
    abbreviatedAction*: Option[CommandLineAction]
      ## What an abbreviated name runs. `action` stays `claUnknown` so that a
      ## host's command filter can claim the name first; `execute` applies it.
    range*: ExLineRange
      ## The range in front of the name, stripped by `parseCommandLine`.
    refusal*: string
      ## Why a line whose `action` is `claUnknown` does not run, empty when it
      ## is no command at all.
    args*: seq[string]
    flags*: seq[string]
    rawText*: string
    argText*: string
      ## The line's arguments as typed, blanks and all: what `args` splits up
      ## before a mapping's words join them.

  ShellCommandEntry* = object
    command*: string ## The shell command to execute
    description*: string ## Optional description for completion

  SubstitutePattern* = object
    ## What a :s looks for: the pattern it was given, or the last search's.
    pattern*: string
    noSmartcase*: bool # The last search's, as Vim's no_scs
    reused*: bool # The last search's, which the history already has

  CommandLineParser* = ref object
    aliases*: Table[string, CommandLineAction]
    aliasDescriptions*: Table[string, string] ## Custom descriptions for aliases
    shellCommands*: Table[string, ShellCommandEntry] ## Shell command definitions
    validators*: Table[CommandLineAction, proc(args: seq[string]): Result[void, string]]
    optionsIgnoreCase*: proc(pattern: string, noSmartcase: bool): bool
      ## What 'ignorecase' and 'smartcase' make of a pattern, nil without them
    lastSearch*: proc(): SubstitutePattern
      ## The last search, which a :s with an empty pattern reuses as Vim's
      ## do_sub does, nil without one

  CommandLineResult* = object
    case kind*: CommandLineAction
    of claQuit:
      forceQuit*: bool # true for :q!
    of claClose:
      discard # `!` changes nothing: a changed buffer stays, hidden, without it
    of claQuitAll:
      forceQuitAll*: bool # true for :qa!
    of claSave, claSaveAs:
      filename*: Option[string]
      forceSave*: bool # true for :w!
    of claSaveAll:
      forceSaveAll*: bool # true for :wa!
    of claSaveAndQuit, claSaveIfModifiedAndQuit:
      saveFilename*: Option[string]
      forceSaveAndQuit*: bool # true for :wq! or :x!
    of claSaveAllAndQuit:
      forceSaveAllAndQuit*: bool # true for :wqa!
    of claEdit:
      editFilename*: Option[string]
      forceEdit*: bool # true for :e!
    of claEnew, claUndo, claRedo:
      discard
    of claGoto:
      gotoAddress*: ExAddress
      gotoFirst*: ExAddress ## Moved past, but still must name a line: `:'c,5`.
    of claSet:
      option*: string
      value*: Option[string]
      valueAfterSpace*: bool # `:set syntax off` rather than `:set syntax=off`
    of claSubstitute:
      pattern*: string
      noSmartcase*: bool # False for a typed pattern, the last search's for none
      reusedPattern*: bool # No pattern was typed, so the last search's runs
      replacement*: string
      substituteFlags*: SubstituteFlags
      substituteFlagsText*: string # The flags as typed, case aside
      substituteRange*: ExLineRange
    of claDeleteLines:
      deleteRange*: ExLineRange
    of claHelp:
      topic*: Option[string]
    of claVSplit:
      vsplitFilename*: Option[string]
    of claHSplit:
      hsplitFilename*: Option[string]
    of claNew:
      discard
    of claVnew:
      discard
    of claTabNew:
      tabNewFilename*: Option[string]
    of claTabNext, claTabPrevious, claTabClose, claTabOnly, claTabMove:
      tabPageArg*: string # Which tab page, as typed: `2`, `+1`, `$`, `#` or none
    of claTabFirst, claTabLast, claTabs:
      discard
    of claBufferNext, claBufferPrev, claBufferFirst, claBufferLast:
      discard
    of claTerminalToggle, claTerminals, claTerminalNext, claTerminalPrev:
      discard
    of claBufferDelete:
      forceBufferDelete*: bool # true for :bd!
      deleteBufferArg*: string # Buffer number or name (empty = current buffer)
    of claBuffer:
      bufferArg*: string # Buffer number or name
    of claStripWhitespace:
      discard
    of claFiler:
      filerPath*: Option[string] # Optional path to open in filer
    of claChangeDir:
      changeDirPath*: Option[string] # None for the home directory
    of claPrintWorkingDir:
      discard
    of claLogViewer:
      discard
    of claJobs:
      stopJobs*: bool # true for :jobs!
    of claQuickRun:
      discard
    of claBufferManager:
      discard
    of claBackupManager:
      discard
    of claRecoveryManager:
      allRecovery*: bool # true for :recover!
    of claRecentFile:
      discard
    of claSyntax:
      syntaxOn*: bool
    of claClearSearchHighlight:
      discard
    of claShellCommand:
      shellCommand*: string
    of claFilter:
      filterCommand*: string
      filterRange*: ExLineRange
    of claBackground:
      discard
    of claJumpList:
      discard
    of claChanges:
      discard
    of claRegisters:
      registerNames*: string # The registers to show, all when empty
    of claBookmarks:
      discard
    of claVersion:
      discard
    of claConflictNext:
      discard
    of claConflictPrev:
      discard
    of claBuild:
      discard
    of claDebug:
      discard
    of claConfig:
      discard
    of claPutConfigFile:
      forcePutConfig*: bool # true for :putconfigfile!
    of claMan:
      manPage*: string # Manual page name
    of claTheme:
      themeName*: string # Theme name (empty = show the current one)
    of claLspLog:
      discard
    of claLspFormat:
      discard
    of claLspRestart:
      discard
    of claLspFold:
      discard
    of claLspExecuteCommand:
      lspCommand*: string # LSP command to execute
      lspCommandArgs*: seq[string] # LSP command arguments
    of claLspCallHierarchyIncoming:
      discard
    of claLspCallHierarchyOutgoing:
      discard
    of claTerminal:
      terminalCommand*: string # Optional command (empty = default shell)
    of claMap, claNmap, claImap, claVmap, claRmap, claCmap:
      mapLhs*: string
      mapRhs*: string
      noremap*: bool ## True when the source was a :noremap-family command
    of claNoremap, claNnoremap, claInoremap, claVnoremap, claCnoremap:
      # The executor folds these into the base map kind above (carrying
      # noremap=true); a result never actually holds these kinds. Present only
      # so the variant stays exhaustive over CommandLineAction.
      discard
    of claUnmap, claNunmap, claIunmap, claVunmap, claRunmap, claCunmap:
      unmapLhs*: string
    of claMapclear, claNmapclear, claImapclear, claVmapclear, claRmapclear, claCmapclear:
      discard
    of claOnlyWindow:
      discard
    of claEditConfigFile:
      discard
    of claFileTree:
      fileTreePath*: Option[string] # Optional root path for file tree
    of claCquit:
      discard
    of claRestart:
      forceRestart*: bool # true for :restart!
    of claPicker:
      pickerSpec*: PickerSpec
    of claUnknown:
      errorMessage*: string

const TabPageArgActions* =
  {claTabNext, claTabPrevious, claTabClose, claTabOnly, claTabMove}
  ## Actions that take which tab page (`TabPageOp`).

const JumpActions* = {claDeleteLines, claSubstitute}
  ## Actions that mark where they start as a jump, as Vim's setpcmark. :s
  ## marks it once it finds a match, with `n` too.

# Every action is in exactly one of the two sets below (asserted at compile
# time), because accepting a no-argument command in the completion popup runs it.
const ArgumentRequiredActions* = {
  claEdit, # requires filename
  claSaveAs, # requires filename
  claGoto, # requires line number
  claSet, # requires option name
  claSyntax, # optional on, enable or off
  claSubstitute, # requires pattern
  claBuffer, # requires buffer number/name
  claBufferDelete, # optional buffer number/name
  claShellCommand, # requires command
  claFilter, # requires command
  claMan, # requires page name
  claTheme, # optional theme name
  claLspExecuteCommand, # requires command
  claVSplit, # optional but user may want to specify file
  claHSplit, # optional but user may want to specify file
  claTabNew, # optional but user may want to specify file
  claFiler, # optional but user may want to specify path
  claChangeDir, # optional but user may want to specify path
  claTerminal, # optional but user may want to specify command
  claFileTree, # optional but user may want to specify path
  claPicker, # optional but user may want to specify the source
  claMap, # requires lhs and rhs
  claNmap, # requires lhs and rhs
  claImap, # requires lhs and rhs
  claVmap, # requires lhs and rhs
  claRmap, # requires lhs and rhs
  claCmap, # requires lhs and rhs
  claNoremap, # requires lhs and rhs
  claNnoremap, # requires lhs and rhs
  claInoremap, # requires lhs and rhs
  claVnoremap, # requires lhs and rhs
  claCnoremap, # requires lhs and rhs
  claUnmap, # requires lhs
  claNunmap, # requires lhs
  claIunmap, # requires lhs
  claVunmap, # requires lhs
  claRunmap, # requires lhs
  claCunmap, # requires lhs
  claUnknown, # invalid command
}

const NoArgumentActions* = {
  claQuit, claClose, claQuitAll, claSave, claSaveAll, claSaveAndQuit,
  claSaveIfModifiedAndQuit, claSaveAllAndQuit, claEnew, claHelp, claRegisters, claUndo,
  claRedo, claDeleteLines, claNew, claVnew, claTabNext, claTabPrevious, claTabFirst,
  claTabLast, claTabClose, claTabOnly, claTabMove, claTabs, claBufferNext,
  claBufferPrev, claBufferFirst, claBufferLast, claStripWhitespace, claLogViewer,
  claJobs, claQuickRun, claBufferManager, claBackupManager, claRecoveryManager,
  claRecentFile, claClearSearchHighlight, claBackground, claJumpList, claChanges,
  claBookmarks, claVersion, claPrintWorkingDir, claConflictNext, claConflictPrev,
  claBuild, claDebug, claConfig, claPutConfigFile, claLspLog, claLspFormat,
  claLspRestart, claLspFold, claLspCallHierarchyIncoming, claLspCallHierarchyOutgoing,
  claMapclear, claNmapclear, claImapclear, claVmapclear, claRmapclear, claCmapclear,
  claOnlyWindow, claEditConfigFile, claCquit, claRestart, claTerminalToggle,
  claTerminals, claTerminalNext, claTerminalPrev,
}

static:
  const unclassified =
    {low(CommandLineAction) .. high(CommandLineAction)} - NoArgumentActions -
    ArgumentRequiredActions
  doAssert unclassified == {},
    "CommandLineAction values missing from NoArgumentActions/ArgumentRequiredActions: " &
      $unclassified
  doAssert NoArgumentActions * ArgumentRequiredActions == {},
    "CommandLineAction values in both argument sets: " &
      $(NoArgumentActions * ArgumentRequiredActions)

proc isNoArgumentAction*(parser: CommandLineParser, command: string): bool =
  ## Check if a command is complete without an argument.
  ## Returns true only for actions in NoArgumentActions
  if command in parser.aliases:
    return parser.aliases[command] in NoArgumentActions
  if command in parser.shellCommands:
    return false # Custom commands may accept arguments
  return false
