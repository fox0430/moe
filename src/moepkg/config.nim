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

## Configuration system for moe editor
##
## Runtime helpers over the config types defined in `types/config_types.nim`
## (tool detection + `newEditorConfig` factory). Type definitions and the
## `config_macros` re-export live in `types/config_types.nim`.

import std/[options, tables, os]

import types/config_types
import types/highlight_types
export config_types, highlight_types

when defined(moe.matter) or defined(features.moe.matter):
  import syntax/matter_backend

const
  DefaultThemeFileName* = "one_dark.toml"
    ## What the default theme is saved as, in the themes directory beside
    ## moerc.toml, once its colors are edited.
  PreviousThemePath* = "~/.config/moe/themes/dark.toml"
    ## The default before One Dark. See `defaultTheme`.

proc isToolAvailable(toolCommand: string): bool =
  ## Check if a command-line tool is available in PATH
  when defined(moe.embedded):
    discard toolCommand
  else:
    findExe(toolCommand, followSymlinks = false).len > 0

proc isWaylandSession(): bool =
  ## Check if running in a Wayland session
  getEnv("WAYLAND_DISPLAY").len > 0 or getEnv("XDG_SESSION_TYPE") == "wayland"

proc findClipboardTool(): Option[ClipboardTool] =
  ## Detect the best available clipboard tool for the current environment
  ## Prioritizes Wayland tools on Wayland, then X11 tools, then platform-specific
  if isWaylandSession():
    # Wayland: prefer wl-clipboard
    if isToolAvailable("wl-copy"):
      return some(cbtWlClipboard)
  # X11 or Wayland fallback: try xsel, then xclip
  if isToolAvailable("xsel"):
    return some(cbtXsel)
  if isToolAvailable("xclip"):
    return some(cbtXclip)
  # macOS
  if isToolAvailable("pbcopy"):
    return some(cbtPbcopy)
  # WSL/Windows
  if isToolAvailable("win32yank.exe"):
    return some(cbtWin32yank)

var detectedClipboardTool: Option[ClipboardTool]

proc detectClipboardTool*(): ClipboardTool =
  if detectedClipboardTool.isNone:
    detectedClipboardTool = findClipboardTool()
  detectedClipboardTool.get(cbtXsel)

const
  DefaultStatusLineSetupText* =
    "{lineNumber}/{totalLines} {columnNumber}/{totalColumns} {<}{encoding} {lineEnding} {fileType}"

  FormerStatusLineSetupText =
    "{lineNumber}/{totalLines} {columnNumber}/{totalColumns} {encoding} {lineEnding} {fileType}"
    ## The default before `{<}`, which example/moerc.toml set explicitly

proc effectiveSetupText*(config: StatusLineConfig): string =
  ## The format the status line's ruler draws: an empty setupText, or the
  ## former default, takes the default.
  if config.setupText.len == 0 or config.setupText == FormerStatusLineSetupText:
    DefaultStatusLineSetupText
  else:
    config.setupText

proc newEditorConfig*(): EditorConfig =
  ## Create a new configuration with default values
  result = EditorConfig(
    standard: StandardConfig(
      number: true,
      relativeNumber: false,
      statusLine: true,
      syntax: true,
      indentationLines: true,
      tabStop: 2,
      shiftWidth: 0, # 0 = use tabStop (Vim compatible)
      softTabStop: 0, # 0 = use tabStop (Vim compatible)
      expandTab: false, # Match example/moerc.toml default
      foldMethod: fmManual,
      foldEnable: true,
      splitRight: false,
      splitBelow: false,
      sidebar: true,
      scrollbar: false,
      scrollbarWidth: 1,
      bookmarkMarker: "♥ ",
      showModifiedLines: true,
      autoCloseParen: true,
      autoIndent: true,
      smartIndent: false,
      ignorecase: true,
      smartcase: true,
      forceInsertMode: false,
      disableChangeCursor: false,
      defaultCursor: ctTerminalDefault,
      normalModeCursor: ctBlinkBlock,
      insertModeCursor: ctBlinkIbeam,
      liveReloadOfConf: false,
      incrementalSearch: true,
      popupWindowInExmode: true,
      autoDeleteParen: true,
      liveReloadOfFile: true,
      colorMode: cm24bit,
      mouse: false,
      mouseScrollMovesCursor: true,
      lineWrap: true,
      timeoutlen: 1000,
      leader: "\\",
      bracketSplit: bsmDisable,
    ),
    bufferBackend: BufferBackendConfig(kind: bbcAuto),
    clipboard:
      when defined(moe.embedded):
        ClipboardConfig(enable: false)
      else:
        ClipboardConfig(enable: true, tool: detectClipboardTool()),
    buildOnSave: BuildOnSaveConfig(
      enable: false, workspaceRoot: none(string), command: none(string), timeout: 300
    ),
    tabLine: TabLineConfig(enable: true),
    statusLine: StatusLineConfig(
      multipleStatusLine: true,
      mode: true,
      filename: true,
      changedMark: true,
      directory: true,
      fullPath: false,
      gitChangedLines: true,
      gitBranchName: true,
      showGitInactive: false,
      showModeInactive: false,
      searchCount: true,
      setupText: DefaultStatusLineSetupText,
    ),
    highlight: HighlightConfig(
      backend: hbBuiltin,
      matterGrammarFiles: @[],
      currentLine: true,
      reservedWord: @["TODO", "WIP", "NOTE"],
      replaceText: true,
      pairOfParen: true,
      fullWidthSpace: true,
      trailingSpaces: true,
      currentWord: true,
      findCharHighlight: true,
      colorCodeHighlight: true,
      gitConflict: true,
      gitConflictTwoColor: true,
      uri: true,
      yank: false,
      yankTimeout: 150,
      # Keep in sync with highlight.DefaultMaxHighlightLineLength. Not referenced
      # directly: config.nim must not import the highlight engine (keeps its
      # dependency closure small).
      maxHighlightLineLength: 3000,
    ),
    autoBackup: AutoBackupConfig(
      enable: false,
      backupDir: none(string),
      idleTime: 10,
      interval: 5,
      dirToExclude: @["/etc"],
    ),
    quickRun: QuickRunConfig(
      saveBufferWhenQuickRun: true,
      timeout: 30,
      nimAdvancedCommand: none(string),
      clangOptions: none(string),
      cppOptions: none(string),
      nimOptions: none(string),
      shOptions: none(string),
      bashOptions: none(string),
    ),
    notification: NotificationConfig(
      screenNotifications: true,
      logNotifications: true,
      autoBackupScreenNotify: true,
      autoBackupLogNotify: true,
      autoSaveScreenNotify: true,
      autoSaveLogNotify: true,
      yankScreenNotify: true,
      yankLogNotify: true,
      deleteScreenNotify: true,
      deleteLogNotify: true,
      saveScreenNotify: true,
      saveLogNotify: true,
      quickRunScreenNotify: true,
      quickRunLogNotify: true,
      buildOnSaveScreenNotify: true,
      buildOnSaveLogNotify: true,
      filerScreenNotify: true,
      filerLogNotify: true,
      restoreScreenNotify: true,
      restoreLogNotify: true,
      lspScreenNotify: true,
      lspLogNotify: true,
      lspForcePopup: true,
      popupNotifications: false,
      popupPosition: "bottomRight",
      popupTimeoutMs: 3000,
      popupMaxVisible: 3,
      popupMaxWidth: 60,
      popupBorder: false,
    ),
    filer: FilerConfig(showIcons: true),
    fileTree: FileTreeConfig(width: 30),
    diffViewer: DiffViewerConfig(sideBySide: false, wordHighlight: true),
    picker: PickerConfig(
      fuzzy: true,
      preview: true,
      sortOrder: psoAscending,
      showHiddenFiles: false,
      showIgnoredFiles: false,
      followSymlinks: false,
      ignore: @[],
    ),
    autocomplete: AutocompleteConfig(
      enable: true,
      windowBorder: true,
      lspOnlyAfterDot: false,
      windowMaxHeight: cellSize(10),
      windowMinWidth: cellSize(0),
      windowMaxWidth: cellSize(0),
    ),
    autoSave: AutoSaveConfig(enable: true, interval: 5),
    persist: PersistConfig(
      commandHistory: true,
      commandHistoryLimit: 1000,
      search: true,
      searchHistoryLimit: 1000,
      cursorPosition: true,
      bookmarks: true,
      undoFile: false,
      undoDir: "",
      undoFileMaxEntries: 1000,
      undoFileMaxBytes: 32 * 1024 * 1024,
    ),
    git: GitConfig(showChangedLine: true, updateInterval: 1000),
    filter: FilterConfig(timeout: 30, maxOutputSize: 64 * 1024 * 1024),
    syntaxChecker: SyntaxCheckerConfig(enable: false, timeout: 60),
    smoothScroll: SmoothScrollConfig(enable: true, friction: 80.0, airDrag: 2.0),
    startUpFileOpen: StartUpFileOpenConfig(autoSplit: true, splitType: stVertical),
    startUpFileTree: StartUpFileTreeConfig(enable: false),
    editorConfig: EditorConfigSettings(enable: true),
    log: LogConfig(clearOnStart: false),
    debug: DebugConfig(
      windowNode: DebugWindowNodeConfig(
        enable: true,
        currentWindow: true,
        index: true,
        windowIndex: true,
        bufferIndex: true,
        parentIndex: true,
        childLen: true,
        splitType: true,
        haveCursesWin: true,
        y: true,
        x: true,
        h: true,
        w: true,
        currentLine: true,
        currentColumn: true,
        expandedColumn: true,
        cursor: true,
      ),
      editorView: DebugEditorViewConfig(
        enable: true,
        widthOfLineNum: true,
        height: true,
        width: true,
        originalLine: false,
        start: false,
        length: false,
      ),
      bufferStatus: DebugBufferStatusConfig(
        enable: true,
        bufferIndex: true,
        path: true,
        openDir: true,
        currentMode: true,
        prevMode: true,
        language: true,
        encoding: true,
        countChange: true,
        cmdLoop: true,
        lastSaveTime: true,
        bufferLen: true,
      ),
      search: DebugSearchConfig(enable: true),
      macroState: DebugMacroConfig(enable: true),
      visual: DebugVisualConfig(enable: true),
      jumpList: DebugJumpListConfig(enable: true),
      lsp: DebugLspConfig(enable: true),
    ),
    theme: ThemeConfig(kind: tkConfig, path: ""),
    lsp: LspConfig(
      enable: false,
      timeout: 30000,
      completion: LspFeatureConfig(enable: true),
      declaration: LspOpenWindowConfig(enable: true, openWindow: false),
      definition: LspOpenWindowConfig(enable: true, openWindow: false),
      typeDefinition: LspOpenWindowConfig(enable: true, openWindow: false),
      implementation: LspOpenWindowConfig(enable: true, openWindow: false),
      diagnostics:
        LspDiagnosticsConfig(enable: true, autoHover: true, autoHoverDelay: 300),
      signatureHelp: LspFeatureConfig(enable: true),
      documentFormatting: LspFeatureConfig(enable: true),
      foldingRange: LspFeatureConfig(enable: true),
      selectionRange: LspFeatureConfig(enable: true),
      documentSymbol: LspFeatureConfig(enable: true),
      hover: LspFeatureConfig(enable: true),
      inlayHint: LspFeatureConfig(enable: true),
      references: LspFeatureConfig(enable: true),
      callHierarchy: LspFeatureConfig(enable: true),
      documentHighlight: LspFeatureConfig(enable: true),
      documentLink: LspFeatureConfig(enable: true),
      codeLens: LspFeatureConfig(enable: false),
      rename: LspFeatureConfig(enable: true),
      semanticTokens: LspFeatureConfig(enable: true),
      executeCommand: LspFeatureConfig(enable: true),
      servers: initTable[string, LspServerConfig](),
      languageFeatures: initTable[string, Table[string, bool]](),
    ),
    keyMapping: KeyMappingConfig(),
    keyFileMapping: KeyMappingConfig(),
    shellCommands: initTable[string, UserCommandEntry](),
    commandAliases: initTable[string, UserCommandEntry](),
    disabledCommandAliases: @[],
    hooks: HookConfig(),
    filetype: FiletypeConfig(),
    filetypeExtensions: initTable[string, string](),
  )
  when defined(moe.matter) or defined(features.moe.matter):
    result.highlight.matterGrammarSet = newMatterGrammarSet()
