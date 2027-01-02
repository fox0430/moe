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

## Unified handler result type
##
## Pure data layer. Defines the HandlerResultKind enum and HandlerResult
## variant object returned by every mode dispatcher in handler_manager and
## mode_dispatchers, plus a few small accessor helpers. Has no dependency
## on dispatch logic so both the orchestrator and the per-mode dispatcher
## modules can import it freely.

import std/options

import ../[modes, setting_options]
import ../buffer/core
from ../syntax/tokenizer import SourceLanguage
import ../types/key_combo_types
from ../command_line/types import ExecLine
import ../lsp/protocol/types as lspTypes
import ../types/picker_types
from ../types import EditorWindow, ViewerPlacement

type
  HandlerResultGroup* = enum
    ## Post-dispatch classification of a HandlerResult. The overlay wrapper
    ## and any other consumer that needs to route by category should read this
    ## instead of inspecting individual kinds.
    hrgAppExit ## App is quitting; skip further teardown.
    hrgHandledGeneric ## Generic Handled/Unhandled/Error; consult modeTransition.
    hrgExitToNormal
      ## Text-buffer commands (edit, cursor jump, LSP edit/window); exits to
      ## Normal, or stays in the viewer they were typed from.
    hrgExitToNewMode ## Kind proc already set the target mode; overlay just exits.
    hrgExitAndResync ## Overlay exits and the wrapper resyncs to the current mode.

  HandlerResultKind* = enum
    hrHandled # Command was handled successfully
    hrQuit # Application should quit
    hrCquit # Application should quit with non-zero exit code
    hrCloseWindow # Close current window
    hrGotoLine # Jump to specific line
    hrVSplit # Vertical split window
    hrHSplit # Horizontal split window
    hrNew # Create new empty buffer in horizontal split
    hrVnew # Create new empty buffer in vertical split
    hrEnew # Create new empty buffer
    hrEdit # Edit/open file in current window
    hrSetBoolOption # Set boolean option
    hrSetIntOption # Set integer option
    hrSetFloatOption # Set float option
    hrSetChoiceOption # Set an option that takes one of a few names
    hrToggleBoolOption # Invert a boolean option (:set X!, :set invX)
    hrShowOption # Show an option's value (:set X?)
    hrSetSyntaxLanguage # Highlight the current buffer as a language (:set syntax=java)
    hrClearSearchHighlight # Clear search highlighting
    hrSave # Save file
    hrSaveAll # Save all modified buffers (:wa)
    hrSaveAndQuit # Save file and quit
    hrSaveAllAndQuit # Save all modified buffers and quit (:wqa, :xa)
    hrBufferNext # Show next buffer in this window
    hrBufferPrev # Show previous buffer in this window
    hrBufferFirst # Show first buffer in this window
    hrBufferLast # Show last buffer in this window
    hrBuffer # Switch to buffer by number or name
    hrJumpToBuffer # Jump to specific buffer and position (Ctrl-o/Ctrl-i)
    hrBufferDelete # Delete current buffer
    hrStripWhitespace # Remove trailing whitespace
    hrFilerOpenFile # Open file from filer
    hrFilerOpenFileVSplit # Open file from filer in vertical split
    hrFilerOpenFileHSplit # Open file from filer in horizontal split
    hrFilerOpenDirectory # List another directory in the filer
    hrFilerToggleHidden # Show or hide the hidden files in the filer
    hrFilerDeleteFile # Delete file/directory from filer
    hrFilerShowInfo # Show file information
    hrFilerQuit # Close filer and return to previous mode
    hrEnterFiler # Open the filer with optional path
    hrShowFiler # Open the filer unless the window shows it already
    hrLogViewerQuit # Close log viewer window
    hrLogViewerRefresh # Refresh log viewer content
    hrEnterLogViewer # Open the log viewer
    hrJobs # :jobs (list running external commands), :jobs! (stop them)
    hrViewerQuit # Close whichever viewer the window shows
    hrHelpViewerQuit # Close help viewer and return to previous mode
    hrEnterHelpViewer # Enter help viewer mode
    hrQuickRun # Run the current buffer
    hrBufferManagerSelectBuffer # Select and switch to a buffer
    hrBufferManagerDeleteBuffer # Delete a buffer
    hrBufferManagerQuit # Close buffer manager and return to previous mode
    hrEnterBufferManager # Open the buffer manager
    hrBookmarkManagerJump # Jump to a bookmark
    hrBookmarkManagerDelete # Delete a bookmark
    hrBookmarkManagerQuit # Close bookmark manager and return to previous mode
    hrEnterBookmarkManager # Open the bookmark manager
    hrBackupManagerRestore # Restore a backup file
    hrBackupManagerDelete # Delete a backup file
    hrBackupManagerOpenDiff # Open diff viewer for a backup
    hrBackupManagerRefresh # Refresh backup list
    hrBackupManagerQuit # Close backup manager and return to previous mode
    hrEnterBackupManager # Open the backup manager
    hrRecoveryManagerRestore # Restore preserved work into the buffer
    hrRecoveryManagerToggleReviewed # Mark a preserved copy dealt with, or not
    hrRecoveryManagerDiscard # Discard a preserved copy
    hrRecoveryManagerRefresh # Refresh the preserved-work list
    hrRecoveryManagerQuit # Close the recovery manager
    hrEnterRecoveryManager # Open the recovery manager
    hrDiffViewerQuit # Go back from the diff viewer to the backup manager
    hrDiffViewerToggleView # Toggle unified/side-by-side in diff viewer
    hrDiffViewerToggleWord # Toggle word highlight in diff viewer
    hrRecentFile # Open the recent files
    hrRecentFileOpenFile # Open a file from the recent files
    hrRecentFileQuit # Close the recent files
    hrNextWindow # Move to next window
    hrPrevWindow # Move to previous window
    hrMoveWindowLeft # Move to the window on the left
    hrMoveWindowDown # Move to the window below
    hrMoveWindowUp # Move to the window above
    hrMoveWindowRight # Move to the window on the right
    hrMaximizeWindowHeight # Maximize active window height
    hrIncreaseWindowHeight # Increase active window height
    hrDecreaseWindowHeight # Decrease active window height
    hrIncreaseWindowWidth # Increase active window width
    hrDecreaseWindowWidth # Decrease active window width
    hrEqualizeWindows # Equalize all window sizes
    hrSwapWindow # Swap active window with next
    hrLspGotoDefinition # Execute LSP goto definition
    hrLspGotoDeclaration # Execute LSP goto declaration
    hrLspFindReferences # Execute LSP find references
    hrLspDocumentSymbol # Execute LSP document symbol request
    hrLspCodeLensExecute # Execute CodeLens on current line
    hrLspCallHierarchyIncoming # Execute LSP incoming calls
    hrLspCallHierarchyOutgoing # Execute LSP outgoing calls
    hrLspTypeDefinition # Execute LSP goto type definition
    hrLspImplementation # Execute LSP goto implementation
    hrLspHover # Execute LSP hover
    hrLspRename # Execute LSP rename
    hrLspSelectionRange # Execute LSP selection range
    hrLspDocumentLink # Execute LSP document link
    hrShellCommand # Execute shell command
    hrFilter # Filter lines through a command (:{range}!cmd)
    hrBackground # Pause editor and show terminal (:bg)
    hrJumpList # Show jump list (:ju, :jump)
    hrChanges # Show change list (:changes)
    hrRegisters # Show the registers (:registers)
    hrVersion # Show version information (:version)
    hrChangeDir # Change the current directory (:cd)
    hrPrintWorkingDir # Show the current directory (:pwd)
    hrConflictNext # Jump to next git conflict block (:conflictnext)
    hrConflictPrev # Jump to previous git conflict block (:conflictprev)
    hrBuild # Build current buffer (:build)
    hrDebug # Open the debug viewer (:debug)
    hrDebugViewerQuit # Close debug viewer
    hrConfig # Open configuration mode (:conf)
    hrConfigQuit # Close config mode and return to previous mode
    hrConfigSaveConfig # Save configuration to file
    hrPutConfigFile # Write the settings to the config file (:putConfigFile)
    hrMan # Show manual page (:man)
    hrTheme # Show or change color theme (:theme)
    hrLspLog # Open LSP log viewer (:lspLog)
    hrLspFormat # LSP document formatting (:lspFormat)
    hrLspRestart # Restart LSP server (:lspRestart)
    hrLspFold # LSP folding range (:lspFold)
    hrLspExecuteCommand # LSP execute command (:lspExeCommand)
    hrUndo # Undo the last change (:undo, :u)
    hrRedo # Redo the last undone change (:redo)
    hrSubstitute # Search and replace (:s)
    hrSubstituteNoMatch # A :s whose `e` flag lets it find nothing, silently
    hrDeleteLines # Delete lines (:d, :%d)
    hrReferencesQuit # Close the references
    hrReferencesJumpTo # Jump to a location listed in the references
    hrDocumentSymbolQuit # Close the document symbols
    hrDocumentSymbolJumpTo # Jump to a symbol listed in the document symbols
    hrCallHierarchyQuit # Close the call hierarchy
    hrCallHierarchyJumpTo # Jump to a function listed in the call hierarchy
    hrCallHierarchyRequestIncoming # Request incoming calls for selected item
    hrCallHierarchyRequestOutgoing # Request outgoing calls for selected item
    hrEnterTerminal # Enter terminal mode
    hrSwitchTerminal # Go to another terminal, or back from one
    hrTerminalQuit # Close terminal and return to previous mode
    hrExecCommand # Execute a Command mode command directly (@:)
    hrOnlyWindow # Close all other windows (:only)
    hrTabNew # Open a new tab page (:tabnew)
    hrTabPage # Go to, close, move or list tab pages (`TabPageOp`)
    hrEnterFileTree # Enter/toggle fileTree sidebar
    hrFileTreeOpenFile # Open file from fileTree
    hrFileTreeQuit # Close fileTree sidebar
    hrOpenUri # Open URI/file under cursor
    hrPlaybackMacro # Playback a recorded macro (@a, N@a) from the typeahead
    hrRepeatInsert # Type an Insert record again (`.`, [count]i, Ctrl-A)
    hrUnhandled # Command was not handled
    hrError # Error occurred
    hrMapAdd # Add runtime key mapping (:map, :nmap, etc.)
    hrMapRemove # Remove runtime key mapping (:unmap, :nunmap, etc.)
    hrMapClear # Clear runtime key mappings (:mapclear, :nmapclear, etc.)
    hrMapList # List runtime key mappings
    hrPickerEnter # Open a picker (:picker)
    hrPickerOpen # Open what a picker's item names, the picker closed

  TerminalSwitch* = enum ## What `hrSwitchTerminal` does.
    tsToggle ## `:tgterm`
    tsNext ## `:termnext`
    tsPrev ## `:termprevious`

  TabPageOp* = enum ## What `hrTabPage` does.
    tpGo ## `gt`: the next, or the one the count numbers
    tpBack ## `gT`: a count to the left
    tpLastUsed ## `g<Tab>`: the one last gone from
    tpMoveWindow ## CTRL-W T: the window to a tab page of its own
    tpNext ## `:tabnext`
    tpPrevious ## `:tabprevious`
    tpFirst ## `:tabfirst`
    tpLast ## `:tablast`
    tpClose ## `:tabclose`
    tpOnly ## `:tabonly`
    tpMove ## `:tabmove`
    tpList ## `:tabs`

  HandlerResult* = object ## Unified result type for all handlers
    case kind*: HandlerResultKind
    of hrHandled:
      modeTransition*: Option[EditorMode]
      overlayTransition*: Option[OverlayKind]
      statusMessage*: string
    of hrQuit:
      endJobs*: bool ## `:qa!`: end running Terminal jobs instead of refusing.
      restart*: bool ## `:restart`: start moe again once the session has ended.
    of hrCquit:
      discard
    of hrCloseWindow:
      forceClose*: bool
        ## The `!` of `:q!`, set only with `asQuit`: `:close!` is `:close`.
      asQuit*: bool
        ## Vim's `:quit`, not `:close`: the session ends when only the FileTree
        ## sidebar and Help windows would remain in the tab page and no other
        ## tab page stands, as one of Help alone does (see
        ## `isLastSessionWindow`).
    of hrGotoLine:
      lineNumber*: int
    of hrVSplit:
      vsplitFilename*: Option[string]
    of hrHSplit:
      hsplitFilename*: Option[string]
    of hrNew:
      discard
    of hrVnew:
      discard
    of hrEnew:
      discard
    of hrEdit:
      editFilename*: Option[string]
      forceEdit*: bool
      editConfigFile*: bool
        ## `:moerc`: `editFilename` is the moerc.toml in use, filled in before
        ## the host sees it.
    of hrSetBoolOption:
      boolOption*: BoolSettingOption
      boolValue*: bool
    of hrSetIntOption:
      intOption*: IntSettingOption
      intValue*: int
    of hrSetFloatOption:
      floatOption*: FloatSettingOption
      floatValue*: float
    of hrSetChoiceOption:
      choiceOption*: ChoiceSettingOption
      choiceValue*: string
    of hrToggleBoolOption:
      toggledOption*: BoolSettingOption
    of hrShowOption:
      shownOption*: SetOptionSpec
    of hrSetSyntaxLanguage:
      highlightLanguage*: SourceLanguage
      followFiletype*: bool
        ## `:set syntax=on`: turn highlighting on and go back to the file's
        ## language, ignoring `highlightLanguage`.
      allBuffers*: bool ## `:syntax on`: every buffer goes back to its file's language.
    of hrClearSearchHighlight:
      discard
    of hrSave:
      saveFilename*: Option[string]
      forceSave*: bool
      saveAs*: bool ## `:saveas`: the buffer takes the name of the file written.
    of hrSaveAll:
      forceSaveAll*: bool
    of hrSaveAndQuit:
      saveAndQuitFilename*: Option[string]
      forceQuitAfterSave*: bool
      writeOnlyIfModified*: bool ## `:x` and `ZZ`: an unmodified buffer is not written.
    of hrSaveAllAndQuit:
      forceSaveAllAndQuitAfter*: bool
    of hrBufferNext, hrBufferPrev, hrBufferFirst, hrBufferLast:
      discard
    of hrSwitchTerminal:
      terminalSwitch*: TerminalSwitch
    of hrBuffer:
      bufferArg*: string # Buffer number or name
    of hrJumpToBuffer:
      jumpBufferId*: BufferId # Target BufferId
      jumpLine*: int # Target line number
      jumpColumn*: int # Target column number
    of hrBufferDelete:
      forceBufferDelete*: bool
      deleteBufferArg*: string # Buffer number or name (empty = current buffer)
    of hrStripWhitespace:
      strippedLineCount*: int
    of hrFilerOpenFile, hrFilerOpenFileVSplit, hrFilerOpenFileHSplit:
      filerFilePath*: string
    of hrFilerOpenDirectory:
      filerDirPath*: string
    of hrFilerToggleHidden:
      discard
    of hrFilerDeleteFile:
      filerDeletePath*: string
    of hrFilerShowInfo:
      filerFileInfo*: string
    of hrFilerQuit:
      discard
    of hrEnterFiler, hrShowFiler:
      enterFilerPath*: Option[string]
    of hrLogViewerQuit:
      discard
    of hrLogViewerRefresh:
      discard
    of hrEnterLogViewer:
      discard
    of hrJobs:
      hrStopJobs*: bool
    of hrViewerQuit:
      discard
    of hrHelpViewerQuit:
      discard
    of hrEnterHelpViewer:
      discard
    of hrQuickRun:
      discard
    of hrBufferManagerSelectBuffer:
      selectBufferId*: BufferId
    of hrBufferManagerDeleteBuffer:
      deleteBufferId*: BufferId
    of hrBufferManagerQuit:
      discard
    of hrEnterBufferManager:
      discard
    of hrBookmarkManagerJump:
      bookmarkJumpBufferId*: BufferId
      bookmarkJumpLine*: int
    of hrBookmarkManagerDelete:
      bookmarkDeleteBufferId*: BufferId
      bookmarkDeleteLine*: int
    of hrBookmarkManagerQuit:
      discard
    of hrEnterBookmarkManager:
      discard
    of hrBackupManagerRestore:
      restoreBackupPath*: string
    of hrBackupManagerDelete:
      deleteBackupPath*: string
    of hrBackupManagerOpenDiff:
      diffBackupPath*: string
    of hrBackupManagerRefresh:
      discard
    of hrBackupManagerQuit:
      discard
    of hrEnterBackupManager:
      discard
    of hrRecoveryManagerRestore:
      restoreRecoveryPath*: string
    of hrRecoveryManagerToggleReviewed:
      reviewRecoveryPath*: string
    of hrRecoveryManagerDiscard:
      discardRecoveryPath*: string
    of hrRecoveryManagerRefresh:
      discard
    of hrRecoveryManagerQuit:
      discard
    of hrEnterRecoveryManager:
      allRecovery*: bool ## List every preserved copy rather than only the active file's.
    of hrDiffViewerQuit:
      discard
    of hrDiffViewerToggleView, hrDiffViewerToggleWord:
      discard
    of hrRecentFile:
      discard
    of hrRecentFileOpenFile:
      recentFilePath*: string
    of hrRecentFileQuit:
      discard
    of hrNextWindow, hrPrevWindow, hrMoveWindowLeft, hrMoveWindowDown, hrMoveWindowUp,
        hrMoveWindowRight:
      discard
    of hrIncreaseWindowHeight, hrDecreaseWindowHeight, hrIncreaseWindowWidth,
        hrDecreaseWindowWidth, hrEqualizeWindows, hrSwapWindow, hrMaximizeWindowHeight:
      discard
    of hrLspGotoDefinition:
      discard
    of hrLspGotoDeclaration:
      discard
    of hrLspFindReferences:
      discard
    of hrLspDocumentSymbol:
      discard
    of hrLspCodeLensExecute:
      discard
    of hrLspCallHierarchyIncoming:
      discard
    of hrLspCallHierarchyOutgoing:
      discard
    of hrLspTypeDefinition:
      discard
    of hrLspImplementation:
      discard
    of hrLspHover:
      discard
    of hrLspRename:
      hrLspNewName*: string
    of hrLspSelectionRange:
      discard
    of hrLspDocumentLink:
      discard
    of hrShellCommand:
      shellCommand*: string
    of hrFilter:
      hrFilterBufferId*: BufferId
      hrFilterCommand*: string
      hrFilterFirst*: int
      hrFilterLast*: int
      hrFilterVersion*: int
        ## The buffer version the range was resolved against. The output is
        ## applied only if the buffer is still at it.
    of hrBackground:
      discard
    of hrJumpList:
      discard
    of hrChanges:
      discard
    of hrRegisters:
      hrRegisterNames*: string
    of hrVersion:
      discard
    of hrChangeDir:
      changeDirPath*: Option[string]
    of hrPrintWorkingDir:
      discard
    of hrConflictNext:
      discard
    of hrConflictPrev:
      discard
    of hrBuild:
      discard
    of hrDebug:
      discard
    of hrDebugViewerQuit:
      discard
    of hrConfig:
      discard
    of hrConfigQuit:
      discard
    of hrConfigSaveConfig:
      discard
    of hrPutConfigFile:
      forcePutConfig*: bool
    of hrMan:
      hrManPage*: string
    of hrTheme:
      hrThemeName*: string ## Empty shows the current one
    of hrLspLog:
      discard
    of hrLspFormat:
      discard
    of hrLspRestart:
      discard
    of hrLspFold:
      discard
    of hrLspExecuteCommand:
      hrLspCommand*: string
      hrLspCommandArgs*: seq[string]
    of hrUndo, hrRedo, hrSubstituteNoMatch:
      discard
    of hrSubstitute:
      hrSubstituteCount*: int
      hrSubstituteLastLine*: int ## The last line it changed; where the cursor lands
    of hrDeleteLines:
      hrDeletedLines*: seq[string] ## The deleted lines, for the registers
      hrDeletedLineCount*: int
      hrDeleteStartLine*: int ## First deleted line; where the cursor lands after
    of hrReferencesQuit:
      discard
    of hrReferencesJumpTo:
      jumpToPath*: string
      jumpToLine*: int
      jumpToColumn*: int
    of hrDocumentSymbolQuit:
      discard
    of hrDocumentSymbolJumpTo:
      symbolLine*: int
      symbolColumn*: int
    of hrCallHierarchyQuit:
      discard
    of hrCallHierarchyJumpTo:
      callHierarchyJumpUri*: string
      callHierarchyJumpLine*: int
      callHierarchyJumpColumn*: int
    of hrCallHierarchyRequestIncoming:
      callHierarchyIncomingItem*: lspTypes.CallHierarchyItem
    of hrCallHierarchyRequestOutgoing:
      callHierarchyOutgoingItem*: lspTypes.CallHierarchyItem
    of hrEnterTerminal:
      enterTerminalCommand*: string # Optional command; empty means the shell
    of hrTerminalQuit:
      discard
    of hrExecCommand:
      execLine*: ExecLine
      execCommandCount*: int # Number of times to execute
      execAsRegister*: bool
        # `@:`'s, which runs from the typeahead as register `:`; else the line
        # a key names, which runs at once
    of hrOnlyWindow:
      discard
    of hrTabNew:
      tabNewFilename*: Option[string]
    of hrTabPage:
      tabPageOp*: TabPageOp
      tabPageArg*: string ## Which tab page, as typed after the `:` command
      tabPageCount*: int ## The count of a key, 0 for none
    of hrEnterFileTree:
      enterFileTreePath*: Option[string]
    of hrFileTreeOpenFile:
      fileTreeFilePath*: string
    of hrFileTreeQuit:
      discard
    of hrOpenUri:
      openUri*: string
    of hrPlaybackMacro:
      playbackMacroKeys*: seq[string]
      playbackMacroCount*: int
    of hrRepeatInsert:
      repeatTyped*: seq[TypedInput]
      repeatTimes*: int
      repeatAsTyping*: bool
        # What is typed goes on the record (`.`, Ctrl-A); the count's repeats
        # type what is recorded instead
      repeatNewLine*: Option[int]
        # The count of o and O: Enter at the end of what was typed, on the
        # line above the last this many lines
      repeatLeave*: bool # Leave Insert after, as Escape does
    of hrMapAdd:
      mapAddLhs*: string
      mapAddRhs*: string
      mapAddModes*: seq[EditorMode]
      mapAddNoremap*: bool
    of hrMapRemove:
      mapRemoveLhs*: string
      mapRemoveModes*: seq[EditorMode]
    of hrMapClear:
      mapClearModes*: seq[EditorMode]
    of hrMapList:
      mapListModes*: seq[EditorMode]
      mapListPrefix*: string
    of hrPickerEnter:
      pickerSpec*: PickerSpec
    of hrPickerOpen:
      pickerTarget*: PickerTarget
      pickerPlacement*: ViewerPlacement
      pickerOrigin*: EditorWindow
        ## The window the picker was over; the active one if it went
    of hrUnhandled:
      discard
    of hrError:
      errorMessage*: string

# Utility functions for HandlerResult
proc hasError*(hrResult: HandlerResult): bool =
  ## Check if there was an error
  hrResult.kind == hrError

proc getModeTransition*(hrResult: HandlerResult): Option[EditorMode] =
  ## Get mode transition if any
  if hrResult.kind == hrHandled:
    hrResult.modeTransition
  else:
    none(EditorMode)

proc getOverlayTransition*(hrResult: HandlerResult): Option[OverlayKind] =
  ## Get overlay transition if any
  if hrResult.kind == hrHandled:
    hrResult.overlayTransition
  else:
    none(OverlayKind)

proc getStatusMessage*(hrResult: HandlerResult): string =
  ## Get status message if any
  case hrResult.kind
  of hrHandled: hrResult.statusMessage
  of hrError: hrResult.errorMessage
  else: ""

proc group*(k: HandlerResultKind): HandlerResultGroup =
  ## Category of `k` for post-dispatch routing. Exhaustive over
  ## `HandlerResultKind`, so a newly added kind fails to compile here until it
  ## is classified.
  case k
  of hrQuit, hrCquit:
    hrgAppExit
  of hrHandled, hrUnhandled, hrError, hrSubstituteNoMatch:
    hrgHandledGeneric
  of hrQuickRun, hrSubstitute, hrDeleteLines, hrFilter, hrConflictNext, hrConflictPrev,
      hrLspFormat, hrLspExecuteCommand, hrLspCallHierarchyIncoming,
      hrLspCallHierarchyOutgoing:
    hrgExitToNormal
  of hrEnterFiler, hrShowFiler, hrEnterTerminal, hrEnterLogViewer, hrLspLog,
      hrEnterHelpViewer, hrEnterBufferManager, hrEnterBackupManager,
      hrEnterRecoveryManager, hrRecentFile, hrDebug, hrEnterBookmarkManager, hrConfig:
    hrgExitToNewMode
  of hrCloseWindow, hrGotoLine, hrVSplit, hrHSplit, hrEnew, hrNew, hrVnew, hrEdit,
      hrSetBoolOption, hrSetIntOption, hrSetFloatOption, hrSetChoiceOption,
      hrToggleBoolOption, hrShowOption, hrClearSearchHighlight, hrVersion, hrChangeDir,
      hrPrintWorkingDir, hrShellCommand, hrMan, hrBackground, hrSave, hrSaveAll,
      hrSaveAndQuit, hrSaveAllAndQuit, hrBufferNext, hrBufferPrev, hrBufferFirst,
      hrBufferLast, hrBuffer, hrBufferDelete, hrStripWhitespace, hrOnlyWindow, hrTabNew,
      hrTabPage, hrEnterFileTree, hrJumpToBuffer, hrFilerOpenFile,
      hrFilerOpenFileVSplit, hrFilerOpenFileHSplit, hrFilerOpenDirectory,
      hrFilerToggleHidden, hrFilerDeleteFile, hrFilerShowInfo, hrFilerQuit,
      hrLogViewerRefresh, hrHelpViewerQuit, hrReferencesQuit, hrReferencesJumpTo,
      hrDocumentSymbolQuit, hrDocumentSymbolJumpTo, hrCallHierarchyQuit,
      hrCallHierarchyJumpTo, hrCallHierarchyRequestIncoming,
      hrCallHierarchyRequestOutgoing, hrBufferManagerSelectBuffer,
      hrBufferManagerDeleteBuffer, hrBufferManagerQuit, hrBookmarkManagerJump,
      hrBookmarkManagerDelete, hrBookmarkManagerQuit, hrBackupManagerRestore,
      hrBackupManagerDelete, hrBackupManagerOpenDiff, hrBackupManagerRefresh,
      hrBackupManagerQuit, hrRecoveryManagerRestore, hrRecoveryManagerToggleReviewed,
      hrRecoveryManagerDiscard, hrRecoveryManagerRefresh, hrRecoveryManagerQuit,
      hrDiffViewerQuit, hrDiffViewerToggleView, hrDiffViewerToggleWord,
      hrRecentFileOpenFile, hrRecentFileQuit, hrNextWindow, hrPrevWindow,
      hrMoveWindowLeft, hrMoveWindowDown, hrMoveWindowUp, hrMoveWindowRight,
      hrMaximizeWindowHeight, hrIncreaseWindowHeight, hrDecreaseWindowHeight,
      hrIncreaseWindowWidth, hrDecreaseWindowWidth, hrEqualizeWindows, hrSwapWindow,
      hrLspGotoDefinition, hrLspGotoDeclaration, hrLspFindReferences,
      hrLspDocumentSymbol, hrLspCodeLensExecute, hrLspTypeDefinition,
      hrLspImplementation, hrLspHover, hrLspRename, hrLspSelectionRange,
      hrLspDocumentLink, hrConfigQuit, hrConfigSaveConfig, hrDebugViewerQuit,
      hrLogViewerQuit, hrViewerQuit, hrTerminalQuit, hrExecCommand, hrFileTreeOpenFile,
      hrFileTreeQuit, hrOpenUri, hrPlaybackMacro, hrRepeatInsert, hrMapAdd, hrMapRemove,
      hrMapClear, hrMapList, hrUndo, hrRedo, hrJumpList, hrChanges, hrRegisters, hrJobs,
      hrPickerEnter, hrPickerOpen, hrSetSyntaxLanguage, hrTheme, hrPutConfigFile,
      hrLspRestart, hrBuild, hrLspFold, hrSwitchTerminal:
    hrgExitAndResync

proc group*(r: HandlerResult): HandlerResultGroup =
  ## `r`'s category. Same values as `group(kind)`; supplied so consumers
  ## already holding a HandlerResult don't need to reach into `.kind`.
  r.kind.group
