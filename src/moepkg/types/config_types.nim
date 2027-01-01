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

## Lightweight configuration type definitions.
##
## Split out from `config` so modules that only need the config types
## (notably `types/editor_types` for the `Editor.config` field) do not
## transitively pull in `std/os` / `std/osproc` and the `newEditorConfig`
## defaults builder. The tool-detection and defaults procs stay in `config`.

import std/[options, tables]
from std/strutils import strip

import pkg/regex

import ../modes
import highlight_types, fold_method, popup_size
export fold_method, popup_size
when defined(moe.matter) or defined(features.moe.matter):
  import ../syntax/matter_backend

import ../config_macros
export config_macros

const DefaultHookTimeout* = 60
  ## Default wait for a hook command; `timeout = 0` opts out.
  ## Lives here so `cfgDocDefault` can name it.

const DefaultHookExitWaitTimeout* = 10
  ## Default cap on the whole wait a quit does for the hooks it owes;
  ## `exitWaitTimeout = 0` opts out.
  ## Lives here so `cfgDocDefault` can name it.

const LspLanguageFeatureKey* = "enable"
  ## The only key a `[Lsp.<languageId>.<Feature>]` table takes. Lives here so
  ## the loader and the completion schema share it.

const DefaultBackupDir* = "~/.cache/moe/backups"
  ## Effective default for `AutoBackupConfig.backupDir` when the field is
  ## `none`. Lives here (not in `backup.nim`) so it can be referenced by
  ## `cfgDocDefault` on the field without introducing a config → backup
  ## cycle.

type
  UserCommandEntry* = object
    command*: string ## The command to execute (command name or shell command)
    description*: string ## Optional user-provided description

  ColorMode* = enum
    cm8color = "8" ## 8 basic ANSI colors (0-7)
    cm16color = "16" ## 16 ANSI colors (0-15, includes bright)
    cm256color = "256" ## 256-color palette
    cm24bit = "24bit" ## True color (24-bit RGB)
    cmNone = "none" ## No colors (terminal defaults only)

  CursorType* = enum
    ctTerminalDefault = "terminalDefault"
    ctBlinkBlock = "blinkBlock"
    ctBlinkIbeam = "blinkIbeam"
    ctNonBlinkBlock = "nonBlinkBlock"
    ctNonBlinkIbeam = "nonBlinkIbeam"

  ThemeKind* = enum
    tkDefault = "default"
    tkConfig = "config"
    tkVscode = "vscode"

  ClipboardTool* = enum
    cbtXsel = "xsel"
    cbtXclip = "xclip"
    cbtWlClipboard = "wl-clipboard"
    cbtWin32yank = "win32yank"
    cbtPbcopy = "pbcopy"

  SplitType* = enum
    stHorizontal = "horizontal"
    stVertical = "vertical"

  BufferBackendKind* = enum
    bbcAuto = "auto"
    bbcGapBuffer = "gapBuffer"
    bbcSqrtDecomp = "sqrtDecomp"
    bbcRope = "rope"
    bbcPieceTable = "pieceTable"

  BracketSplitMode* = enum
    bsmDisable = "disable" ## Existing behavior: no special handling on Enter
    bsmNoIndent = "noIndent" ## Split pair onto 3 lines without indenting
    bsmIndent = "indent" ## Split pair and indent the middle line one step deeper

  PickerSortOrder* = enum
    psoAscending = "ascending" ## The best match on the list's top row
    psoDescending = "descending" ## The best match on the list's bottom row

  # Standard settings
  StandardConfig* {.cfgSection: "Standard".} = object
    number* {.cfg, cfgDocDescription: "Display line numbers".}: bool
    relativeNumber* {.cfg, cfgDocDescription: "Display relative line numbers".}: bool
    statusLine* {.cfg, cfgDocDescription: "Display status lines".}: bool
    syntax* {.cfg, cfgDocDescription: "Enable syntax highlighting".}: bool
    indentationLines* {.
      cfg,
      cfgDocDescription:
        "Enable indentation lines, one at the start of each full indent width from the first column (none in listings, command output or when the width is 1)"
    .}: bool
    tabStop* {.cfg, cfgMin: 1, cfgMax: 16, cfgDocDescription: "Tab width".}: int
    shiftWidth* {.
      cfg,
      cfgMin: 0,
      cfgMax: 16,
      cfgDocDescription:
        "Indent width (0 = use tabStop). `recommendedIndent` in `[Filetype]` wins over it"
    .}: int ## Indent width, 0 = use tabStop (Vim compatible)
    softTabStop* {.
      cfg,
      cfgMin: 0,
      cfgMax: 16,
      cfgDocDescription:
        "Tab/Backspace width in insert mode (0 = use tabStop). " &
        "`recommendedIndent` in `[Filetype]` wins over it"
    .}: int ## Tab/Backspace width in insert mode, 0 = use tabStop (Vim compatible)
    expandTab* {.
      cfg,
      cfgDocDescription:
        "Expand tabs to spaces. `recommendedIndent` in `[Filetype]` wins over it"
    .}: bool
    foldMethod* {.
      cfg,
      cfgDocDescription:
        "How folds are made in a new buffer: \"manual\" (zf) or \"indent\" (from the indent of the lines)"
    .}: FoldMethod
    foldEnable* {.
      cfg,
      cfgDocDescription:
        "Show folds closed in a new buffer; false opens every fold " &
        "(Vim's 'nofoldenable')"
    .}: bool
    splitRight* {.
      cfg,
      cfgDocDescription:
        "Open a vertical split right of the current window (Vim's 'splitright')"
    .}: bool
    splitBelow* {.
      cfg,
      cfgDocDescription:
        "Open a horizontal split below the current window (Vim's 'splitbelow')"
    .}: bool
    sidebar* {.cfg, cfgDocDescription: "Enable Sidebars for editor views".}: bool
    scrollbar* {.
      cfg, cfgDocDescription: "Enable scrollbar on the right edge of windows"
    .}: bool
    scrollbarWidth* {.
      cfg,
      cfgMin: 0,
      cfgMax: 5,
      cfgDocDescription: "Scrollbar width in characters (0 = hidden)"
    .}: int
    bookmarkMarker* {.cfg, cfgDocDescription: "Bookmark indicator symbol in sidebars".}:
      string
    showModifiedLines* {.
      cfg, cfgDocDescription: "Show modified/inserted line indicators in sidebars"
    .}: bool
    autoCloseParen* {.
      cfg,
      cfgDocDescription:
        "Automatic closing brackets and quotes. Typing a closing character " &
        "before the same one steps over it. After a backslash that is not " &
        "itself escaped a bracket or quote goes in as typed, as does a single " &
        "quote after a word character, except in Python after a whole " &
        "string prefix such as f or rb"
    .}: bool
    autoIndent* {.cfg, cfgDocDescription: "Automatic indentation".}: bool
    smartIndent* {.
      cfg,
      cfgDocDescription:
        "Language-aware indent on Enter, o, O and a typed closer: by brackets in " &
        "code languages, plus the one statement a control statement takes " &
        "without braces (`if (x)`, then `foo();`) in C, C++, C#, Java, " &
        "JavaScript and TypeScript, where a typed `else` goes to its `if`, a " &
        "typed `catch` or `finally` to its `try` and a typed `{` to its control " &
        "statement, block words (if/then/fi, do/done, case/esac) in " &
        "Bash and Zsh and (if/then/end, do/end, function/end, repeat/until) in " &
        "Lua, a trailing `:` in Python and YAML, and " &
        "var/let/const/type, trailing or/and/object/" &
        "tuple/enum and trailing `:` or `=` in Nim"
    .}: bool
    ignorecase* {.cfg, cfgDocDescription: "Enable ignorecase when searching".}: bool
    smartcase* {.cfg, cfgDocDescription: "Enable smartcase when searching".}: bool
    forceInsertMode* {.
      cfg,
      cfgDocDescription:
        "Keep editable buffers in Insert mode; Ctrl-O opens the command line"
    .}: bool
    disableChangeCursor* {.
      cfg, cfgDocDescription: "Disable change of the cursor shape"
    .}: bool
    defaultCursor* {.
      cfg, cfgDocDescription: "The cursor shape of the terminal emulator you are using"
    .}: CursorType
    normalModeCursor* {.cfg, cfgDocDescription: "The cursor shape in Normal mode".}:
      CursorType
    insertModeCursor* {.cfg, cfgDocDescription: "The cursor shape in insert mode".}:
      CursorType
    liveReloadOfConf* {.
      cfg,
      cfgDocDescription:
        "Enable live reload of the configuration: moerc.toml, keybindings.toml, the theme file in use (kind = config) and the Matter grammars are watched. A file saved or touched without changing its content is not reloaded. A file that fails to load is reported and its last loaded content stays in use, as it does while a file is missing or empty for a moment. While moerc.toml or the theme file in use is missing or empty, the last one loaded stays in use; a missing keybindings.toml or Matter grammar is dropped. Relative paths in moerc.toml settings kept this way (the theme file, Matter grammars) are taken from the directory of the moerc.toml found now, such as a new one earlier in the search order, as the next start does"
    .}: bool
    incrementalSearch* {.cfg, cfgDocDescription: "Enable incremental search".}: bool
    popupWindowInExmode* {.
      cfg, cfgDocDescription: "Show Pop-up window in Command mode"
    .}: bool
    autoDeleteParen* {.
      cfg,
      cfgDocDescription:
        "Delete adjacent matching brackets or quotes together: Backspace in " &
        "Insert mode or X between them, or x on the first one (x and X " &
        "only with a count of 1)"
    .}: bool
    liveReloadOfFile* {.
      cfg,
      cfgDocDescription:
        "Enable live reload of opening files. A reload is one undoable edit " &
        "while it fits the reload limits; past them the buffer is replaced " &
        "and the undo history is cleared"
    .}: bool
    colorMode* {.
      cfg,
      cfgDocDescription:
        "Maximum number of colors to use. Lowered to what the terminal " &
        "supports, as detected from `TERM`, `COLORTERM` and terminfo, but " &
        "never below 8 unless set to `none`. A `TERM` without colors wins " &
        "over `COLORTERM`, giving 8. `NO_COLOR` is ignored. " &
        "The default theme is then drawn in colors made for that many"
    .}: ColorMode
    mouse* {.
      cfg,
      cfgDocDescription:
        "Enable the mouse: click to move the cursor, drag or double-click to select"
    .}: bool
    mouseScrollMovesCursor* {.
      cfg,
      cfgDocDescription:
        "Take the cursor along when the mouse wheel scrolls a window, so it " &
        "stays in view. When false, the cursor stays where it was"
    .}: bool
    lineWrap* {.cfg, cfgDocDescription: "Enable line wrapping".}: bool
    timeoutlen* {.
      cfg,
      cfgMin: 0,
      cfgMax: 10000,
      cfgDocDescription: "Key mapping timeout in milliseconds (0 = no timeout)"
    .}: int ## Key mapping timeout in ms (0 = no timeout)
    leader* {.
      cfg,
      cfgNoUi,
      cfgDocDescription:
        "Keys `<leader>` stands for in a key mapping " &
        "(`\"Space\"`, `\",\"`); empty is the default, as in Vim"
    .}: string
    bracketSplit* {.
      cfg,
      cfgDocDescription:
        "Behavior when pressing Enter between matching bracket pairs " &
        "(disable/noIndent/indent)"
    .}: BracketSplitMode

  # Buffer backend settings
  BufferBackendConfig* {.cfgSection: "BufferBackend".} = object
    kind* {.
      cfg,
      cfgDocDescription:
        "Buffer data structure. \"auto\" selects backend based on file size"
    .}: BufferBackendKind

  # Clipboard settings
  ClipboardConfig* {.cfgSection: "Clipboard".} = object
    enable* {.cfg, cfgDocDescription: "Enable system clipboard".}: bool
    tool* {.
      cfg, cfgDocDefault: cbtXsel, cfgDocDescription: "The clipboard tool for Linux"
    .}: ClipboardTool
      ## Runtime default is system-dependent (detectClipboardTool()); the doc
      ## fixes it to "xsel" via cfgDocDefault for stability across environments.

  # Build on save settings
  BuildOnSaveConfig* {.cfgSection: "BuildOnSave".} = object
    enable* {.cfg, cfgDocDescription: "Enable build on save".}: bool
    workspaceRoot* {.
      cfg, cfgDirPath, cfgNoUi, cfgDocDescription: "Project root directory"
    .}: Option[string]
    command* {.cfg, cfgNoUi, cfgDocDescription: "Override commands executed at build".}:
      Option[string]
    timeout* {.
      cfg, cfgMin: 0, cfgDocDescription: "Build timeout (seconds, 0 = no timeout)"
    .}: int

  # Tab line settings
  TabLineConfig* {.cfgSection: "TabLine".} = object
    enable* {.cfg, cfgDocDescription: "Enable tab line".}: bool

  # Status line settings
  StatusLineConfig* {.cfgSection: "StatusLine".} = object
    multipleStatusLine* {.cfg, cfgDocDescription: "Show multiple status lines".}: bool
    mode* {.cfg, cfgDocDescription: "Display the current mode".}: bool
    filename* {.cfg, cfgDocDescription: "Display the filename".}: bool
    changedMark* {.cfg, cfgDocDescription: "Display the buffer changed mark".}: bool
    directory* {.
      cfg,
      cfgDocDescription:
        "Display the file path as Vim's %f: as opened, but relative to the current directory when the file is under it for a full path given at startup and for every name after a `:cd`; false shows the filename only (unless fullPath is set)"
    .}: bool
    fullPath* {.
      cfg,
      cfgDocDescription:
        "Display the file path in full as Vim's %F, with the home shown as `~`; takes precedence over directory and filename"
    .}: bool
    gitChangedLines* {.cfg, cfgDocDescription: "Display number of changed lines".}: bool
    gitBranchName* {.cfg, cfgDocDescription: "Display the current git branch name".}:
      bool
    showGitInactive* {.
      cfg,
      cfgDocDescription:
        "Display the git branch name on the status line in inactive windows"
    .}: bool
    showModeInactive* {.
      cfg, cfgDocDescription: "Display the mode on the status line in inactive windows"
    .}: bool
    searchCount* {.
      cfg, cfgDocDescription: "Display the cursor's place among the search matches"
    .}: bool
    setupText* {.
      cfg,
      cfgNoUi,
      cfgDocDescription:
        "Text to customize the items displayed in the status line. Please check " &
        "StatusLineItem. When too wide, it loses its start, or with `{<}`, what " &
        "follows it, with `<` marking the cut, as Vim's %<. When what precedes " &
        "`{<}` does not fit, it loses its end, with `>`. The former default, " &
        "without `{<}`, is read as the current one"
    .}: string

  # Highlight settings
  HighlightConfig* {.cfgSection: "Highlight".} = object
    backend* {.
      cfg, cfgDocDescription: "Syntax highlighting backend (builtin or matter)"
    .}: HighlightBackend
    matterGrammarFiles* {.
      cfg,
      cfgNoUi,
      cfgDocDescription:
        "TextMate grammar files, resolved inside Moe's configuration directory"
    .}: seq[string]
    when defined(moe.matter) or defined(features.moe.matter):
      matterGrammarSet* {.cfgSkip.}: MatterGrammarSet
        ## Parsed runtime grammar collection; never serialized into TOML.
    currentLine* {.
      cfg,
      cfgDocDescription: "Highlight the current line background, except in Visual mode"
    .}: bool
    currentColumn* {.cfg, cfgDocDescription: "Highlight the current column background".}:
      bool
    reservedWord* {.cfg, cfgNoUi, cfgDocDescription: "Highlight any words".}:
      seq[string]
    replaceText* {.cfg, cfgDocDescription: "Highlight replacement text".}: bool
    pairOfParen* {.cfg, cfgDocDescription: "Highlight a pair of brackets".}: bool
    fullWidthSpace* {.cfg, cfgDocDescription: "Highlight full-width spaces".}: bool
    trailingSpaces* {.cfg, cfgDocDescription: "Highlight trailing spaces".}: bool
    currentWord* {.
      cfg,
      cfgDocDescription: "Highlight other uses of the current word under the cursor"
    .}: bool
    findCharHighlight* {.cfg, cfgDocDescription: "Highlight f/F/t/T matches".}: bool
    colorCodeHighlight* {.
      cfg,
      cfgDocDescription:
        "Highlight inline color codes (#RRGGBB, #RGB) with their actual color"
    .}: bool
    gitConflict* {.
      cfg,
      cfgDocDescription:
        "Highlight git merge conflict blocks (`<<<<<<<` / `=======` / `>>>>>>>`)"
    .}: bool
    gitConflictTwoColor* {.
      cfg,
      cfgDocDescription:
        "Use GitHub-style two-color scheme (ours / theirs distinct); false for single red background"
    .}: bool
    uri* {.cfg, cfgDocDescription: "Underline URIs".}: bool
    yank* {.cfg, cfgDocDescription: "Highlight yanked text for a moment".}: bool
    yankTimeout* {.
      cfg,
      cfgMin: 1,
      cfgMax: 10000,
      cfgDocDescription: "How long yanked text stays highlighted (milliseconds)"
    .}: int
    maxHighlightLineLength* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Stop syntax highlighting a line past this many characters (0 = unlimited). A line of up to 256 KiB is still read to its end, without coloring the rest, so that the lines below it get the right colors"
    .}: int

  # Auto backup settings
  AutoBackupConfig* {.cfgSection: "AutoBackup".} = object
    enable* {.cfg, cfgDocDescription: "Enable automatic backups".}: bool
    backupDir* {.
      cfg,
      cfgDirPath,
      cfgNoUi,
      cfgDocDescription: "Directory to save backup files",
      cfgDocDefault: some(DefaultBackupDir)
    .}: Option[string]
    idleTime* {.
      cfg,
      cfgMin: 1,
      cfgMax: 3600,
      cfgDocDescription: "Start backup when there is no operation times (seconds)"
    .}: int
    interval* {.
      cfg, cfgMin: 1, cfgMax: 3600, cfgDocDescription: "Backup interval (minutes)"
    .}: int
    dirToExclude* {.
      cfg,
      cfgNoUi,
      cfgDocDescription:
        "Exclude dirs for where you don't want to produce automatic backups. " &
        "A file is excluded when its path with directory symlinks followed " &
        "lies under one. " &
        "An entry through a symlinked directory also excludes where it leads. " &
        "A leading ~ is the home directory; a relative entry excludes nothing"
    .}: seq[string]

  # Quick run settings
  CompiledFilter* = object
    ## An entry's `filter` compiled at load. Derived from `filter`, so it never
    ## makes two entries differ.
    regex*: Option[Regex2]

  QuickRunEntry* {.
    cfgSkip,
    cfgDocDescription:
      "A command QuickRun runs in place of the built-in one, and the files it is for"
  .} = object ## One `[[QuickRun.entries]]` table.
    command* {.cfg, cfgDocDescription: "Command line to run".}: string
      ## Placeholders are expanded before exec.
    filetype* {.
      cfg,
      cfgSuggest: filetypeNames,
      cfgDocDescription:
        "File types this applies to, named as in Filetype (default: every type)"
    .}: seq[string]
    filter* {.
      cfg, cfgDocDescription: "Regex the file path must match (default: every path)"
    .}: string
    filterRegex* {.cfgSkip.}: CompiledFilter
    workingDir* {.
      cfg, cfgDocDescription: "Directory to run the command in (default: the file's)"
    .}: string

  QuickRunConfig* {.cfgGroup: "QuickRun", cfgDocDescription: "Run the current buffer".} = object
    ## `[QuickRun]`. `entries` is filled from the `[[QuickRun.entries]]` array
    ## of tables; a file no entry matches runs the built-in command.
    saveBufferWhenQuickRun* {.cfg, cfgDocDescription: "Save buffer when run QuickRun".}:
      bool
    timeout* {.
      cfg, cfgMin: 0, cfgDocDescription: "Command timeout (seconds, 0 = no timeout)"
    .}: int
    nimAdvancedCommand* {.
      cfg, cfgNoUi, cfgDocDescription: "Nim compiler advanced args"
    .}: Option[string]
    clangOptions* {.
      cfg,
      cfgKey: "ClangOptions",
      cfgNoUi,
      cfgDocDescription: "C lang compiler options. The default compiler is gcc"
    .}: Option[string]
    cppOptions* {.
      cfg,
      cfgKey: "CppOptions",
      cfgNoUi,
      cfgDocDescription: "C++ compiler options. The default compiler is gcc"
    .}: Option[string]
    nimOptions* {.
      cfg, cfgKey: "NimOptions", cfgNoUi, cfgDocDescription: "Nim compiler options"
    .}: Option[string]
    shOptions* {.cfg, cfgNoUi, cfgDocDescription: "sh options".}: Option[string]
    bashOptions* {.cfg, cfgNoUi, cfgDocDescription: "bash options".}: Option[string]
    entries* {.cfgArrayOfTables: "entries", cfgEntryRules: checkQuickRunEntry.}:
      seq[QuickRunEntry]

  # Notification settings
  NotificationConfig* {.cfgSection: "Notification".} = object
    screenNotifications* {.
      cfg, cfgDocDescription: "Show all messages/notifications in the command line"
    .}: bool
    logNotifications* {.
      cfg, cfgDocDescription: "Record all messages/notifications to the log"
    .}: bool
    autoBackupScreenNotify* {.
      cfg, cfgDocDescription: "Auto backups messages/notifications in the command line"
    .}: bool
    autoBackupLogNotify* {.
      cfg, cfgDocDescription: "Auto backups messages/notifications to the log"
    .}: bool
    autoSaveScreenNotify* {.
      cfg, cfgDocDescription: "Auto save messages/notifications in the command line"
    .}: bool
    autoSaveLogNotify* {.
      cfg, cfgDocDescription: "Auto save messages/notifications to the log"
    .}: bool
    yankScreenNotify* {.
      cfg, cfgDocDescription: "Yank messages/notifications in the command line"
    .}: bool
    yankLogNotify* {.cfg, cfgDocDescription: "Yank messages/notifications to the log".}:
      bool
    deleteScreenNotify* {.
      cfg, cfgDocDescription: "Delete buffer messages/notifications in the command line"
    .}: bool
    deleteLogNotify* {.
      cfg, cfgDocDescription: "Delete buffer messages/notifications to the log"
    .}: bool
    saveScreenNotify* {.
      cfg, cfgDocDescription: "Save messages/notifications in the command line"
    .}: bool
    saveLogNotify* {.cfg, cfgDocDescription: "Save messages/notifications to the log".}:
      bool
    quickRunScreenNotify* {.
      cfg, cfgDocDescription: "QuickRun messages/notifications in the command line"
    .}: bool
    quickRunLogNotify* {.
      cfg, cfgDocDescription: "QuickRun messages/notifications to the log"
    .}: bool
    buildOnSaveScreenNotify* {.
      cfg, cfgDocDescription: "Build on save messages/notifications in the command line"
    .}: bool
    buildOnSaveLogNotify* {.
      cfg, cfgDocDescription: "Build on save messages/notifications to the log"
    .}: bool
    filerScreenNotify* {.
      cfg, cfgDocDescription: "Filer messages/notifications in the command line"
    .}: bool
    filerLogNotify* {.
      cfg, cfgDocDescription: "Filer messages/notifications to the log"
    .}: bool
    restoreScreenNotify* {.
      cfg, cfgDocDescription: "Restore messages/notifications in the command line"
    .}: bool
    restoreLogNotify* {.
      cfg, cfgDocDescription: "Restore messages/notifications to the log"
    .}: bool
    lspScreenNotify* {.
      cfg, cfgDocDescription: "Lsp messages/notifications in the command line"
    .}: bool
    lspLogNotify* {.cfg, cfgDocDescription: "Lsp messages/notifications to the log".}:
      bool
    lspForcePopup* {.
      cfg,
      cfgDocDescription:
        "Force all LSP messages (including logs) to popup notifications"
    .}: bool
    popupNotifications* {.
      cfg,
      cfgDocDescription:
        "Show notifications as floating popups instead of the command line"
    .}: bool
    popupPosition* {.
      cfg,
      cfgEnumStrings: ["bottomRight", "topRight", "topLeft", "bottomLeft"],
      cfgDocDescription:
        "Popup position: \"topRight\", \"topLeft\", \"bottomRight\", \"bottomLeft\""
    .}: string
    popupTimeoutMs* {.
      cfg,
      cfgMin: 100,
      cfgDocDescription: "Auto-dismiss timeout in milliseconds (minimum: 100)"
    .}: int
    popupMaxVisible* {.
      cfg,
      cfgMin: 1,
      cfgDocDescription:
        "Maximum number of simultaneous popup notifications (minimum: 1)"
    .}: int
    popupMaxHeight* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Maximum height of a popup: a number of rows, or a share of the height of moe such as \"50%\" (0 = what the screen has room for, a report of several messages getting 8 rows at most). The border is not counted"
    .}: PopupSize
    popupMinWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Minimum width of a popup: a number of columns, or a share of the width of moe such as \"50%\" (0 = as wide as the message). The border or margin is counted, as in `popupMaxWidth`, which takes precedence"
    .}: PopupSize
    popupMaxWidth* {.
      cfg,
      cfgMin: 10,
      cfgDocDescription:
        "Maximum width of a popup: a number of columns (minimum: 10), or a share of the width of moe such as \"50%\". The border or margin is counted. A share of less than 10 columns counts as 10"
    .}: PopupSize
    popupBorder* {.cfg, cfgDocDescription: "Show border around popup notifications".}:
      bool

  # Filer settings
  FilerConfig* {.cfgSection: "Filer".} = object
    showIcons* {.cfg, cfgDocDescription: "Show/Hidden file type icons".}: bool

  # FileTree settings
  FileTreeConfig* {.cfgSection: "FileTree".} = object
    width* {.
      cfg, cfgMin: 1, cfgDocDescription: "Width of the FileTree sidebar in columns"
    .}: int

  # Diff viewer settings
  DiffViewerConfig* {.cfgSection: "DiffViewer".} = object
    sideBySide* {.
      cfg, cfgDocDescription: "Show diffs side-by-side by default in the diff viewer"
    .}: bool
    wordHighlight* {.
      cfg,
      cfgDocDescription:
        "Highlight changed words inside changed lines in the diff viewer"
    .}: bool

  # Picker settings
  PickerConfig* {.cfgSection: "Picker".} = object
    fuzzy* {.
      cfg,
      cfgDocDescription:
        "Match the picker's query fuzzily; false matches each word only unbroken"
    .}: bool
    preview* {.cfg, cfgDocDescription: "Preview the selected item's file".}: bool
    sortOrder* {.
      cfg,
      cfgDocDescription:
        "Sort the picker's list in ascending (best on top) or descending (best at the bottom) order"
    .}: PickerSortOrder
    showHiddenFiles* {.
      cfg,
      cfgDocDescription:
        "Also list hidden files, and the files under hidden directories, .git included, in the files picker, and search them with grep_string and live_grep. Big hidden trees such as .git and .cache add many more files, and memory for each"
    .}: bool
    showIgnoredFiles* {.
      cfg,
      cfgDocDescription:
        "Also list the files that .gitignore, .ignore and the like leave out in the files picker, and search them with grep_string and live_grep. With no ignore file read, a hidden file that a `!` rule brought back goes unless showHiddenFiles is on too. Ignored trees such as node_modules add many more files, and memory for each"
    .}: bool
    followSymlinks* {.
      cfg,
      cfgDocDescription:
        "Follow symbolic links in the files picker: list a link to a file, and the files under a link to a directory, and search them with grep_string and live_grep"
    .}: bool
    ignore* {.
      cfg,
      cfgNoUi,
      cfgDocDescription:
        "Globs of files and directories to leave out of the files picker, and out of grep_string and live_grep, in the format of rg's --glob (gitignore globs, with {a,b} alternatives). Those files stay out even with showHiddenFiles or showIgnoredFiles; a glob starting with ! is refused (write \\! for a name starting with !; in TOML, write \"\\\\!name\" in a basic string or '\\!name' in a literal string)"
    .}: seq[string]
    windowHeight* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Height of the picker: a number of rows, or a share of the height of moe such as \"50%\" (0 = 80% of the room above the status line). The border is not counted. Less than 4 rows counts as 4. The preview shows under the list only with 12 rows or more"
    .}: PopupSize
    windowWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Width of the picker: a number of columns, or a share of the width of moe such as \"50%\" (0 = 80%). The border is not counted. Less than 22 columns counts as 22. The preview shows beside the list with 94 columns or more, else under it"
    .}: PopupSize

  # Autocomplete settings
  AutocompleteConfig* {.cfgSection: "Autocomplete".} = object
    enable* {.cfg, cfgDocDescription: "Enable/Disable General-purpose autocompletion".}:
      bool
    windowBorder* {.cfg, cfgDocDescription: "Show borderline on completion window".}:
      bool
    lspOnlyAfterDot* {.
      cfg, cfgDocDescription: "Use LSP results instead of buffer words after a dot"
    .}: bool
    windowMaxHeight* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Maximum height of the completion windows, in Insert and Command mode: a number of rows, or a share of the height of moe such as \"50%\" (0 = `maxHeight` of `[PopupWindow]`, or 10 rows when that is 0 too). The border is not counted, and the window never grows past the room on the screen"
    .}: PopupSize
    windowMinWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Minimum width of the completion windows, in Insert and Command mode: a number of columns, or a share of the width of moe such as \"50%\" (0 = `minWidth` of `[PopupWindow]`, or 15 columns, 20 in Command mode, when that is 0 too). The border is not counted. Set it to the same value as `windowMaxWidth` for a fixed width"
    .}: PopupSize
    windowMaxWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Maximum width of the completion windows, in Insert and Command mode: a number of columns, or a share of the width of moe such as \"50%\" (0 = `maxWidth` of `[PopupWindow]`; when that is 0 too, 80 columns, or 60 in Command mode, or the minimum width when that is wider, and the details in Insert mode get 30 columns at most when the window is sized). It takes precedence over the minimum width. The border is not counted, and the window never grows past the screen"
    .}: PopupSize
    docWindowMaxHeight* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Maximum height of the documentation window next to the completion window: a number of rows, or a share of the height of moe such as \"50%\" (0 = `maxHeight` of `[PopupWindow]`, or 10 rows). The border is not counted"
    .}: PopupSize
    docWindowMinWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Minimum width of the documentation window: a number of columns, or a share of the width of moe such as \"50%\" (0 = `minWidth` of `[PopupWindow]`, or 20 columns). The border is not counted. The window gets narrower where the screen has no room for it"
    .}: PopupSize
    docWindowMaxWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Maximum width of the documentation window: a number of columns, or a share of the width of moe such as \"50%\" (0 = `maxWidth` of `[PopupWindow]`, or 60 columns). The border is not counted"
    .}: PopupSize

  # Sizes shared by the popup windows
  PopupWindowConfig* {.cfgSection: "PopupWindow".} = object
    maxHeight* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Maximum height of the popup windows: a number of rows, or a share of the height of moe such as \"50%\" (0 = the default of each window). The border is not counted. It applies to the completion, documentation, hover and Code Lens windows and the list of values in Config mode, each unless its own setting is given. The picker and the notifications have only their own settings"
    .}: PopupSize
    minWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Minimum width of the popup windows, signature help included: a number of columns, or a share of the width of moe such as \"50%\" (0 = the default of each window). The border is not counted"
    .}: PopupSize
    maxWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Maximum width of the popup windows, signature help included: a number of columns, or a share of the width of moe such as \"50%\" (0 = the default of each window). It takes precedence over `minWidth`, but a window's own minimum width raises it for that window. The border is not counted"
    .}: PopupSize

  # Auto save settings
  AutoSaveConfig* {.cfgSection: "AutoSave".} = object
    enable* {.cfg, cfgDocDescription: "Auto save".}: bool
    interval* {.
      cfg, cfgMin: 1, cfgMax: 3600, cfgDocDescription: "Auto save interval (minutes)"
    .}: int

  # Persist settings
  PersistConfig* {.cfgSection: "Persist".} = object
    commandHistory* {.cfg, cfgDocDescription: "Saving Command mode command history".}:
      bool
    commandHistoryLimit* {.
      cfg,
      cfgMin: 1,
      cfgDocDescription: "The maximum entries of Command mode command history to save"
    .}: int
    search* {.
      cfg, cfgDocDescription: "Saving search history and the last search pattern"
    .}: bool
    searchHistoryLimit* {.
      cfg, cfgMin: 1, cfgDocDescription: "The maximum entries of search history to save"
    .}: int
    cursorPosition* {.cfg, cfgDocDescription: "Saving last cursor position".}: bool
    bookmarks* {.cfg, cfgDocDescription: "Saving bookmarks".}: bool
    undoFile* {.
      cfg,
      cfgDocDescription:
        "Keep the undo history of a file for the next session, in an undo " &
        "file written when the file is saved and read when it is opened " &
        "(Vim's 'undofile'). It is not used once the file was changed " &
        "elsewhere, unless moe had the file open and took the change in as " &
        "one that can be undone, which it does not for a large file or with " &
        "`liveReloadOfFile` of `[Standard]` off. Format on save with a " &
        "BufWritePre hook: what a BufWritePost one changes after `:wq`, or " &
        "after `:w` with `:q` right behind it, counts as changed elsewhere. " &
        "The undo file holds deleted text too, and moe never removes it: with " &
        "the option off or the file deleted, it stays in `undoDir`"
    .}: bool
    undoDir* {.
      cfg,
      cfgDocDescription:
        "Directory undo files go in, made if missing; a relative one is taken " &
        "from the directory of moerc.toml, empty for " &
        "$XDG_STATE_HOME/moe/undo (~/.local/state/moe/undo)"
    .}: string
    undoFileMaxEntries* {.
      cfg,
      cfgMin: 0,
      cfgMax: 1_000_000,
      cfgDocDescription:
        "Most undo entries an undo file keeps, those nearest the text first " &
        "(0 = no limit)"
    .}: int
    undoFileMaxBytes* {.
      cfg,
      cfgMin: 0,
      cfgMax: 1_073_741_824,
      cfgDocDescription:
        "Most bytes the entries of an undo file take, those nearest the text " &
        "first (0 = 1 GiB, the highest limit)"
    .}: int

  # Git settings
  GitConfig* {.cfgSection: "Git".} = object
    showChangedLine* {.cfg, cfgDocDescription: "Line changes on sidebars".}: bool
    updateInterval* {.
      cfg,
      cfgMin: 100,
      cfgMax: 60000,
      cfgDocDescription: "Interval for updating Git information. (Milli seconds)"
    .}: int

  # Text filter settings (:{range}!cmd)
  FilterConfig* {.cfgSection: "Filter".} = object
    timeout* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription: "Filter command timeout (seconds, 0 = no timeout)"
    .}: int
    maxOutputSize* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription: "Largest output a filter may produce (bytes, 0 = no limit)"
    .}: int

  # Syntax checker settings
  SyntaxCheckerConfig* {.cfgSection: "SyntaxChecker".} = object
    enable* {.cfg, cfgDocDescription: "Syntax checker".}: bool
    timeout* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription: "Syntax check timeout (seconds, 0 = no timeout)"
    .}: int

  # Smooth scroll settings (physics-based, compatible with vim comfortable-motion)
  SmoothScrollConfig* {.cfgSection: "SmoothScroll".} = object
    enable* {.cfg, cfgDocDescription: "Enable smooth scrolling".}: bool
    friction* {.
      cfg,
      cfgMin: 0.0,
      cfgMax: 500.0,
      cfgStep: 10.0,
      cfgDocDescription: "Friction coefficient (velocity decay rate)"
    .}: float
    airDrag* {.
      cfg,
      cfgMin: 0.0,
      cfgMax: 20.0,
      cfgStep: 0.5,
      cfgDocDescription: "Air drag coefficient (velocity resistance)"
    .}: float

  # EditorConfig settings
  EditorConfigSettings* {.cfgSection: "EditorConfig".} = object
    enable* {.
      cfg, cfgDocDescription: "[EditorConfig](https://editorconfig.org) support"
    .}: bool

  # Startup file open settings
  StartUpFileOpenConfig* {.cfgSection: "StartUp.FileOpen".} = object
    autoSplit* {.
      cfg,
      cfgDocDescription:
        "Display all buffers in multiple views if multiple paths are received when starting the editor"
    .}: bool
    splitType* {.
      cfg, cfgDocDescription: "The split type for `StartUp.FileOpen.autoSplit`"
    .}: SplitType

  # Startup file tree settings
  StartUpFileTreeConfig* {.cfgSection: "StartUp.FileTree".} = object
    enable* {.
      cfg, cfgDocDescription: "Open the fileTree sidebar automatically on startup"
    .}: bool

  # Debug window node settings
  DebugWindowNodeConfig* {.cfgSection: "Debug.WindowNode".} = object
    enable* {.cfg, cfgDocDescription: "All WindowNode info".}: bool
    currentWindow* {.cfg, cfgDocDescription: "Whether the current window or not".}: bool
    index* {.cfg, cfgDocDescription: "WindowNode.index".}: bool
    windowIndex* {.cfg, cfgDocDescription: "WindowNode.windowIndex".}: bool
    bufferIndex* {.cfg, cfgDocDescription: "WindowNode.bufferIndex".}: bool
    parentIndex* {.cfg, cfgDocDescription: "Parent node's WindowNode.index".}: bool
    childLen* {.cfg, cfgDocDescription: "WindowNode.child.len".}: bool
    splitType* {.cfg, cfgDocDescription: "WindowNode.splitType".}: bool
    haveCursesWin* {.
      cfg, cfgDocDescription: "Whether windowNode have cursesWindow or not"
    .}: bool
    y* {.cfg, cfgDocDescription: "WindowNode.y".}: bool
    x* {.cfg, cfgDocDescription: "WindowNode.x".}: bool
    h* {.cfg, cfgDocDescription: "WindowNode.h".}: bool
    w* {.cfg, cfgDocDescription: "WindowNode.w".}: bool
    currentLine* {.cfg, cfgDocDescription: "WindowNode.currentLine".}: bool
    currentColumn* {.cfg, cfgDocDescription: "WindowNode.currentColumn".}: bool
    expandedColumn* {.cfg, cfgDocDescription: "WindowNode.expandedColumn".}: bool
    cursor* {.cfg, cfgDocDescription: "WindowNode.cursor".}: bool

  # Debug editor view settings
  DebugEditorViewConfig* {.cfgSection: "Debug.EditorView".} = object
    enable* {.cfg, cfgDocDescription: "All Editorview info".}: bool
    widthOfLineNum* {.cfg, cfgDocDescription: "Editorview.widthOfLineNum".}: bool
    height* {.cfg, cfgDocDescription: "Editorview.height".}: bool
    width* {.cfg, cfgDocDescription: "Editorview.width".}: bool
    originalLine* {.cfg, cfgDocDescription: "Editorview.originalLine".}: bool
    start* {.cfg, cfgDocDescription: "Editorview.start".}: bool
    length* {.cfg, cfgDocDescription: "Editorview.length".}: bool

  # Debug buffer status settings
  DebugBufferStatusConfig* {.cfgSection: "Debug.BufferStatus".} = object
    enable* {.cfg, cfgDocDescription: "All BufStatus info".}: bool
    bufferIndex* {.cfg, cfgDocDescription: "The index of BufStatus".}: bool
    path* {.cfg, cfgDocDescription: "BufStatus.path".}: bool
    openDir* {.cfg, cfgDocDescription: "BufStatus.openDir".}: bool
    currentMode* {.cfg, cfgDocDescription: "BufStatus.mode".}: bool
    prevMode* {.cfg, cfgDocDescription: "BufStatus.prevMode".}: bool
    language* {.cfg, cfgDocDescription: "BufStatus.language".}: bool
    encoding* {.cfg, cfgDocDescription: "BufStatus.characterEncoding".}: bool
    countChange* {.cfg, cfgDocDescription: "BufStatus.countChange".}: bool
    cmdLoop* {.cfg, cfgDocDescription: "BufStatus.cmdLoop".}: bool
    lastSaveTime* {.cfg, cfgDocDescription: "BufStatus.lastSaveTime".}: bool
    bufferLen* {.cfg, cfgDocDescription: "BufStatus.buffer.len".}: bool

  # Debug search settings
  DebugSearchConfig* {.cfgSection: "Debug.Search".} = object
    enable* {.cfg, cfgDocDescription: "Search debug info".}: bool

  # Debug macro settings
  DebugMacroConfig* {.cfgSection: "Debug.MacroState".} = object
    enable* {.cfg, cfgDocDescription: "Macro state debug info".}: bool

  # Debug visual selection settings
  DebugVisualConfig* {.cfgSection: "Debug.Visual".} = object
    enable* {.cfg, cfgDocDescription: "Visual selection debug info".}: bool

  # Debug jump list settings
  DebugJumpListConfig* {.cfgSection: "Debug.JumpList".} = object
    enable* {.cfg, cfgDocDescription: "Jump list debug info".}: bool

  # Debug LSP settings
  DebugLspConfig* {.cfgSection: "Debug.Lsp".} = object
    enable* {.cfg, cfgDocDescription: "LSP debug info".}: bool

  # Log settings
  LogConfig* {.cfgSection: "Log".} = object
    clearOnStart* {.
      cfg, cfgDocDescription: "Clear existing log file when starting with debug mode"
    .}: bool

  # Debug settings
  DebugConfig* = object
    windowNode*: DebugWindowNodeConfig
    editorView*: DebugEditorViewConfig
    bufferStatus*: DebugBufferStatusConfig
    search*: DebugSearchConfig
    macroState*: DebugMacroConfig
    visual*: DebugVisualConfig
    jumpList*: DebugJumpListConfig
    lsp*: DebugLspConfig

  # Theme settings
  ThemeConfig* = object
    kind*: ThemeKind
    path*: string ## "" for one not named: the default theme.

  # LSP trace level
  LspTraceLevel* = enum
    ltOff = "off"
    ltMessages = "messages"
    ltVerbose = "verbose"

  # LSP feature config (enable only)
  LspFeatureConfig* = object
    enable* {.cfg, cfgDocDescription: "Enable {}".}: bool

  # LSP diagnostics config
  LspDiagnosticsConfig* = object
    enable* {.cfg, cfgDocDescription: "Enable {}".}: bool
    autoHover* {.
      cfg,
      cfgDocDescription:
        "Automatically show diagnostic messages in hover popup when cursor is on a diagnostic"
    .}: bool
    autoHoverDelay* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription: "Delay in milliseconds before auto hover shows (0 = no delay)"
    .}: int

  # LSP feature with a popup window
  LspPopupConfig* = object
    enable* {.cfg, cfgDocDescription: "Enable {}".}: bool
    windowMaxHeight* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Maximum height of the window: a number of rows, or a share of the height of moe such as \"50%\" (0 = `maxHeight` of `[PopupWindow]`, or the default of the window). The border is not counted"
    .}: PopupSize
    windowMinWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Minimum width of the window: a number of columns, or a share of the width of moe such as \"50%\" (0 = `minWidth` of `[PopupWindow]`, or the default of the window). The border is not counted"
    .}: PopupSize
    windowMaxWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Maximum width of the window: a number of columns, or a share of the width of moe such as \"50%\" (0 = `maxWidth` of `[PopupWindow]`, or the default of the window). It takes precedence over the minimum width. The border is not counted"
    .}: PopupSize

  # LSP signature help, whose window is one row high
  LspSignatureHelpConfig* = object
    enable* {.cfg, cfgDocDescription: "Enable {}".}: bool
    windowMinWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Minimum width of the window: a number of columns, or a share of the width of moe such as \"50%\" (0 = `minWidth` of `[PopupWindow]`, or the default of the window). The border is not counted"
    .}: PopupSize
    windowMaxWidth* {.
      cfg,
      cfgMin: 0,
      cfgDocDescription:
        "Maximum width of the window: a number of columns, or a share of the width of moe such as \"50%\" (0 = `maxWidth` of `[PopupWindow]`, or the default of the window). It takes precedence over the minimum width. The border is not counted"
    .}: PopupSize

  # LSP feature with openWindow option
  LspOpenWindowConfig* = object
    enable* {.cfg, cfgDocDescription: "Enable {}".}: bool
    openWindow* {.cfg, cfgDocDescription: "Open a new window and jump".}: bool

  # LSP language server config
  LspServerConfig* = object
    extensions*: seq[string]
    command*: string
    trace*: LspTraceLevel
    settings*: string
      ## Serialized JSON for workspace/didChangeConfiguration and
      ## workspace/configuration responses ("" = none).
    clientCommands*: seq[string]
      ## Client-side commands advertised in `experimental.commands`.

  # LSP settings. A section group: loader, known-key list, serializer, UI and
  # docs are all derived from this declaration; `servers` and
  # `languageFeatures` absorb the dynamic [Lsp.<languageId>] space and are the
  # only hand-written part.
  LspConfig* {.cfgGroup: "Lsp".} = object
    enable* {.cfg, cfgDocDescription: "LSP (Language Server Protocol) Client".}: bool
    timeout* {.
      cfg, cfgMin: 1, cfgDocDescription: "Timeout in milliseconds for LSP requests"
    .}: int
      ## Deliberately unbounded above: only correctness matters, so a
      ## non-positive value is rejected and a long wait is the user's call.
    # Feature configs
    completion* {.cfgSubSection: "Completion", cfgDocDescription: "LSP Completion".}:
      LspFeatureConfig
    declaration* {.
      cfgSubSection: "Declaration", cfgDocDescription: "LSP Goto Declaration"
    .}: LspOpenWindowConfig
    definition* {.
      cfgSubSection: "Definition", cfgDocDescription: "LSP Goto Definition"
    .}: LspOpenWindowConfig
    typeDefinition* {.
      cfgSubSection: "TypeDefinition", cfgDocDescription: "LSP Type Definition"
    .}: LspOpenWindowConfig
    implementation* {.
      cfgSubSection: "Implementation", cfgDocDescription: "LSP Implementation"
    .}: LspOpenWindowConfig
    diagnostics* {.cfgSubSection: "Diagnostics", cfgDocDescription: "LSP Diagnostics".}:
      LspDiagnosticsConfig
    signatureHelp* {.
      cfgSubSection: "SignatureHelp", cfgDocDescription: "LSP Signature Help"
    .}: LspSignatureHelpConfig
    documentFormatting* {.
      cfgSubSection: "DocumentFormatting", cfgDocDescription: "LSP Document Formatting"
    .}: LspFeatureConfig
    foldingRange* {.
      cfgSubSection: "FoldingRange", cfgDocDescription: "LSP Folding Range"
    .}: LspFeatureConfig
    selectionRange* {.
      cfgSubSection: "SelectionRange", cfgDocDescription: "LSP Selection Range"
    .}: LspFeatureConfig
    documentSymbol* {.
      cfgSubSection: "DocumentSymbol", cfgDocDescription: "LSP Document Symbol"
    .}: LspFeatureConfig
    hover* {.cfgSubSection: "Hover", cfgDocDescription: "LSP Hover".}: LspPopupConfig
    inlayHint* {.cfgSubSection: "InlayHint", cfgDocDescription: "LSP Inlay Hint".}:
      LspFeatureConfig
    references* {.
      cfgSubSection: "References", cfgDocDescription: "LSP Find References"
    .}: LspFeatureConfig
    callHierarchy* {.
      cfgSubSection: "CallHierarchy", cfgDocDescription: "LSP Call Hierarchy"
    .}: LspFeatureConfig
    documentHighlight* {.
      cfgSubSection: "DocumentHighlight", cfgDocDescription: "LSP Document Highlight"
    .}: LspFeatureConfig
    documentLink* {.
      cfgSubSection: "DocumentLink", cfgDocDescription: "LSP Document Link"
    .}: LspFeatureConfig
    codeLens* {.cfgSubSection: "CodeLens", cfgDocDescription: "LSP Code Lens".}:
      LspPopupConfig
    rename* {.cfgSubSection: "Rename", cfgDocDescription: "LSP Rename".}:
      LspFeatureConfig
    semanticTokens* {.
      cfgSubSection: "SemanticTokens", cfgDocDescription: "LSP Semantic Tokens"
    .}: LspFeatureConfig
    executeCommand* {.
      cfgSubSection: "ExecuteCommand", cfgDocDescription: "LSP Execute Command"
    .}: LspFeatureConfig
    # Language server configs (language name -> config)
    servers*: Table[string, LspServerConfig]
    languageFeatures*: Table[string, Table[string, bool]]
      ## `[Lsp.<languageId>.<Feature>] enable`: language ID -> sub-table name
      ## (e.g. "Completion") -> enable. Overrides `[Lsp.<Feature>]` for that
      ## language. Kept apart from `servers` so it never touches server launch.

  # Key mapping settings
  RhsForm* = enum ## How a mapping's right-hand side was written.
    rfAuto ## Bare: a command if it names one, else keys.
    rfKeys ## `keys =`: always keys.
    rfCommand ## `command =`: always a command.

  KeyMappingEntry* = object
    ## A single [KeyMapping] right-hand side. A bare TOML string maps to
    ## `KeyMappingEntry(rhs: s, noremap: true)`; an inline table can additionally
    ## carry args, force a key sequence, and toggle noremap.
    rhs*: string ## Command name, key sequence, or "mode_switch <mode>" etc.
    args*: seq[string] ## Explicit args (may contain spaces); empty resolves rhs as-is.
    rhsForm*: RhsForm
    noremap*: bool ## true replays verbatim (Vim :noremap); false expands recursively.

  KeyMappingConfig* = object
    ## `perMode` is indexed by EditorMode; `all`/`visualAll` are meta sections
    ## expanded at apply time (all modes but Command / the three visual modes).
    perMode*: array[EditorMode, OrderedTable[string, KeyMappingEntry]]
    perView*: array[ModeStateKind, OrderedTable[string, KeyMappingEntry]]
      ## Of the listings shown in Normal mode (`NormalModeViews`).
    all*: OrderedTable[string, KeyMappingEntry]
    visualAll*: OrderedTable[string, KeyMappingEntry]

  HookEvent* = enum
    ## Editor events a hook can attach to. `BufWritePre` rewrites the buffer
    ## and the write waits for it; the rest observe without blocking.
    ## Members carry their TOML spelling; only fired events belong here.
    heBufWritePre = "BufWritePre"
      ## A buffer is about to be written; the command's output replaces it
    heBufWritePost = "BufWritePost" ## A buffer was written to disk
    heBufReadPost = "BufReadPost" ## A file was read into a buffer

  HookFailAction* = enum
    ## What a write does when its `BufWritePre` command failed: it exited
    ## non-zero, timed out, or answered with nothing usable.
    hfaWrite = "write"
      ## Write the buffer as the user left it: a formatter that chokes on a
      ## syntax error must not take the save with it.
    hfaAbort = "abort"
      ## Do not write, for a command whose output is the point of the write.

  HookEntry* {.
    cfgSkip,
    cfgDocDescription: "One hook: an event, the files it applies to, and a command"
  .} = object
    ## One `[[Hook.entries]]` table.
    # Required keys come first (also the written/completed/documented order).
    event* {.cfg, cfgDocDescription: "Event to attach to".}: HookEvent = heBufWritePost
    command* {.
      cfg,
      cfgOnlyWhen(isProgramHook, "exCommand is not set"),
      cfgDocDescription: "Command line to run"
    .}: string ## Placeholders are expanded before exec.
    exCommand* {.
      cfg,
      cfgOnlyWhen(isWritePreHook, "the event is BufWritePre"),
      cfgDocDescription:
        "moe Ex command to run instead of a program: :s or :stripwhitespace"
    .}: string
    filetype* {.
      cfg,
      cfgSuggest: filetypeNames,
      cfgDocDescription:
        "File types this applies to, named as in Filetype (default: every type)"
    .}: seq[string]
    filter* {.
      cfg, cfgDocDescription: "Regex the file path must match (default: every path)"
    .}: string
    filterRegex* {.cfgSkip.}: CompiledFilter ## `matches` runs per event.
    workingDir* {.
      cfg,
      cfgOnlyWhen(isProgramHook, "exCommand is not set"),
      cfgDocDescription: "Directory to run the command in (default: the file's)"
    .}: string
    timeout* {.
      cfg,
      cfgOnlyWhen(isProgramHook, "exCommand is not set"),
      cfgMin: 0,
      cfgDocDefault: DefaultHookTimeout,
      cfgDocDescription: "Seconds before the command is killed. 0 waits without a bound"
    .}: int = DefaultHookTimeout
    onFail* {.
      cfg,
      cfgOnlyWhen(
        isProgramWritePreHook, "the event is BufWritePre and exCommand is not set"
      ),
      cfgDocDescription:
        "What a failed command does to the write: write (as the buffer is) or abort"
    .}: HookFailAction
    showOutput* {.
      cfg,
      cfgOnlyWhen(isObserveHook, "the event is not BufWritePre"),
      cfgDocDescription: "Show the command output in a horizontal split"
    .}: bool ## A `BufWritePre` command's output is the new text.

  HookConfig* {.
    cfgGroup: "Hook", cfgDocDescription: "Commands attached to editor events"
  .} = object
    ## `[Hook]`. `entries` is filled from the `[[Hook.entries]]` array of tables.
    enable* {.cfg, cfgDocDescription: "Run hooks at all".}: bool = true
    onAutoSave* {.
      cfg,
      cfgDocDescription:
        "Run BufWritePost for auto saves too (BufWritePre never runs for one)"
    .}: bool
      ## Off: timer-driven auto save would run them mid-typing. `BufWritePre`
      ## would rewrite the buffer under the user's typing, so it never runs.
    exitWaitTimeout* {.
      cfg,
      cfgMin: 0,
      cfgDocDefault: DefaultHookExitWaitTimeout,
      cfgDocDescription:
        "Seconds a quit waits for the BufWritePost hooks in total. 0 waits without a bound"
    .}: int = DefaultHookExitWaitTimeout
      ## A cap on the wait as a whole, not on one command: `timeout` bounds
      ## each hook, and this bounds how long the session stays open for them.
    entries* {.cfgArrayOfTables: "entries", cfgEntryRules: checkHookEntry.}:
      seq[HookEntry]

  FiletypeConfig* {.cfgGroup: "Filetype", cfgDocDescription: "Settings per file type".} = object
    ## `[Filetype]`'s own keys. `[Filetype.Extension]` is `filetypeExtensions`.
    recommendedIndent* {.
      cfg,
      cfgDocDescription:
        "Indent by the settings recommended for the file type, which win over " &
        "`[Standard]`: Python and Rust by 4 spaces, YAML by 2, Nim with spaces, " &
        "Go with tabs. When off, YAML still uses spaces"
    .}: bool = true

  # Main configuration
  EditorConfig* = ref object
    standard*: StandardConfig
    bufferBackend*: BufferBackendConfig
    clipboard*: ClipboardConfig
    buildOnSave*: BuildOnSaveConfig
    tabLine*: TabLineConfig
    statusLine*: StatusLineConfig
    highlight*: HighlightConfig
    autoBackup*: AutoBackupConfig
    quickRun*: QuickRunConfig
    notification*: NotificationConfig
    filer*: FilerConfig
    fileTree*: FileTreeConfig
    diffViewer*: DiffViewerConfig
    picker*: PickerConfig
    autocomplete*: AutocompleteConfig
    popupWindow*: PopupWindowConfig
    autoSave*: AutoSaveConfig
    persist*: PersistConfig
    git*: GitConfig
    filter*: FilterConfig
    syntaxChecker*: SyntaxCheckerConfig
    smoothScroll*: SmoothScrollConfig
    startUpFileOpen*: StartUpFileOpenConfig
    startUpFileTree*: StartUpFileTreeConfig
    editorConfig*: EditorConfigSettings
    log*: LogConfig
    debug*: DebugConfig
    theme*: ThemeConfig
    lsp*: LspConfig
    keyMapping*: KeyMappingConfig ## moerc.toml's [KeyMapping]
    keyFileMapping*: KeyMappingConfig
      ## keybindings.toml's, which win over `keyMapping`. Not saved to moerc.toml.
    shellCommands*: Table[string, UserCommandEntry] ## Shell command definitions
    commandAliases*: Table[string, UserCommandEntry] ## User-defined command aliases
    disabledCommandAliases*: seq[string] ## Built-in command aliases disabled by the user
    hooks*: HookConfig ## User commands attached to editor events
    filetype*: FiletypeConfig
    filetypeExtensions*: Table[string, string]
      ## `[Filetype.Extension]`: extension without the dot -> filetype name

proc isWritePreHook*(entry: HookEntry): bool =
  ## Whether the write waits for the entry and takes its output.
  entry.event == heBufWritePre

proc isObserveHook*(entry: HookEntry): bool =
  not entry.isWritePreHook

proc isExHook*(entry: HookEntry): bool =
  ## Whether the entry runs a moe Ex command rather than a program: only a
  ## write waits where one can run. Blanks alone are no command.
  entry.isWritePreHook and entry.exCommand.strip.len > 0

proc isProgramHook*(entry: HookEntry): bool =
  not entry.isExHook

proc isProgramWritePreHook*(entry: HookEntry): bool =
  entry.isWritePreHook and entry.isProgramHook

proc `==`*(a, b: CompiledFilter): bool =
  ## Always equal: entries compare by their `filter`, and `Regex2` has no `==`.
  true

const ValidHookFailActions* = block:
  ## TOML spellings of `HookFailAction`; see `ValidHookEvents`.
  var names: seq[string]
  for v in HookFailAction:
    names.add $v
  names

const ValidHookEvents* = block:
  ## TOML spellings of `HookEvent`, read off the enum. Looked up by name by
  ## `config_macros`' enum loader.
  ## Per-enum (not generic) since `$` on a generic yields the Nim ident.
  var names: seq[string]
  for v in HookEvent:
    names.add $v
  names
