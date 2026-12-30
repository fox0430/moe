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

import std/options

import primitives

type
  OverlayKind* {.pure.} = enum
    ## Overlay types for transient modes that sit on top of base modes
    ## These modes don't change the underlying mode - they just add an input overlay
    okCommand ## Command mode overlay (ex-mode, :)
    okSearch ## Search mode overlay (/, ?)
    okRename ## LSP rename mode overlay
    okPicker ## A picker: a query over a list to open one from

  EditorMode* {.pure.} = enum
    Normal
    Insert
    Visual
    VisualBlock
    VisualLine
    Replace
    Command
    Filer
    LogViewer
    Help
    BufferManager
    BookmarkManager
    BackupManager
    RecoveryManager
    DiffViewer
    RecentFile
    Debug
    Config
    References
    DocumentSymbol
    CallHierarchy
    Terminal
    FileTree

  ModeStateKind* {.pure.} = enum
    ## What a window shows besides its mode, the discriminator for `ModeState`.
    ## `mskNone` covers all modes that do not carry per-window state
    ## (Normal/Insert/Visual/... and overlays).
    mskNone
    mskFiler
    mskFileTree
    mskLogViewer
    mskHelp
    mskBufferManager
    mskBookmarkManager
    mskBackupManager
    mskRecoveryManager
    mskDiffViewer
    mskDebug
    mskConfig
    mskReferences
    mskDocumentSymbol
    mskCallHierarchy
    mskRecentFile
    mskTerminal

  ModeTransition* = object
    newMode*: Option[EditorMode]
    handled*: bool

  InsertResume* = enum
    ## Insert to resume after the Normal command Ctrl-o runs (Vim's restart_edit).
    irNone # Nothing to resume
    irWaiting # Set by Ctrl-o; the command it waits for has not started
    irArmed # That command has started; Insert resumes once it is done

proc restsPastLineEnd*(mode: EditorMode): bool =
  ## Whether the cursor may rest one past the last character (on the line
  ## break): Insert, Replace and Visual, as Vim's check_cursor_col and
  ## adjust_cursor allow with the default 'selection'.
  mode in {
    EditorMode.Insert, EditorMode.Replace, EditorMode.Visual, EditorMode.VisualBlock,
    EditorMode.VisualLine,
  }

proc maxCursorColumn*(lineCharLen: int, mode: EditorMode): int =
  ## Rightmost column the cursor may occupy on a line of `lineCharLen`
  ## characters.
  if mode.restsPastLineEnd:
    lineCharLen
  else:
    max(0, lineCharLen - 1)

proc isFileEditMode*(m: EditorMode): bool =
  ## Returns true if the mode is a file editing mode where syntax highlighting applies
  ## Special modes (Filer, Help, Config, etc.) return false
  m in {
    EditorMode.Normal, EditorMode.Insert, EditorMode.Visual, EditorMode.VisualBlock,
    EditorMode.VisualLine, EditorMode.Replace,
  }

proc modeLabel*(m: EditorMode, resumesInsert: bool = false): string =
  ## `resumesInsert` marks the modes that return to Insert after Ctrl-o, as Vim
  ## shows them.
  let prefix = if resumesInsert: "(insert) " else: ""
  case m
  of EditorMode.Normal:
    prefix & "NORMAL"
  of EditorMode.Insert:
    "INSERT"
  of EditorMode.Visual:
    prefix & "VISUAL"
  of EditorMode.VisualBlock:
    prefix & "VISUAL BLOCK"
  of EditorMode.VisualLine:
    prefix & "VISUAL LINE"
  of EditorMode.Replace:
    "REPLACE"
  of EditorMode.Command:
    "COMMAND"
  of EditorMode.Filer:
    "FILER"
  of EditorMode.LogViewer:
    "LOG"
  of EditorMode.Help:
    "HELP"
  of EditorMode.BufferManager:
    "BUFFERS"
  of EditorMode.BookmarkManager:
    "BOOKMARKS"
  of EditorMode.BackupManager:
    "BACKUPS"
  of EditorMode.RecoveryManager:
    "RECOVERY"
  of EditorMode.DiffViewer:
    "DIFF"
  of EditorMode.RecentFile:
    "RECENT"
  of EditorMode.Debug:
    "DEBUG"
  of EditorMode.Config:
    "CONFIG"
  of EditorMode.References:
    "REFERENCES"
  of EditorMode.DocumentSymbol:
    "SYMBOLS"
  of EditorMode.CallHierarchy:
    "CALL HIERARCHY"
  of EditorMode.Terminal:
    "TERMINAL"
  of EditorMode.FileTree:
    "FILETREE"

proc isVisualAllMode*(mode: EditorMode): bool =
  ## Check if the mode is any visual mode variant
  mode in {EditorMode.Visual, EditorMode.VisualBlock, EditorMode.VisualLine}

func visualKind*(mode: EditorMode): VisualSelectionKind =
  ## The kind of selection a Visual mode makes.
  case mode
  of EditorMode.VisualLine: vskLine
  of EditorMode.VisualBlock: vskBlock
  else: vskChar

func visualMode*(kind: VisualSelectionKind): EditorMode =
  ## The Visual mode that makes a selection of `kind`.
  case kind
  of vskChar: EditorMode.Visual
  of vskLine: EditorMode.VisualLine
  of vskBlock: EditorMode.VisualBlock

proc isNormalOrVisualMode*(mode: EditorMode): bool =
  ## Normal or any Visual variant. Excludes Insert / Replace / viewers.
  mode == EditorMode.Normal or mode.isVisualAllMode

const PickerNormalLabel* = "PICKER NORMAL" ## A picker whose query is in Normal mode

proc overlayLabel*(o: OverlayKind): string =
  case o
  of okCommand: "COMMAND"
  of okSearch: "SEARCH"
  of okRename: "RENAME"
  of okPicker: "PICKER"
