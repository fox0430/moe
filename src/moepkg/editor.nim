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

import std/[strformat, sequtils, options, monotimes, tables]

import pkg/[results, chronos]

import
  types/editor_types,
  search_ops,
  editor_window,
  editor_window_layout,
  editor_file,
  editor_lsp,
  editor_codelens,
  editor_selection,
  editor_selectionrange,
  editor_documentsymbol,
  editor_documentlink,
  editor_signaturehelp,
  editor_hover,
  editor_callhierarchy,
  editor_navigation,
  editor_open,
  editor_render,
  editor_display,
  editor_substitute,
  editor_buffers,
  editor_window_tab,
  editor_mode,
  viewer_mode,
  editor_reload,
  editor_hooks,
  editor_command_output,
  editor_config_reload,
  editor_notify,
  editor_frame,
  editor_init

import
  render_utils, git_conflict, logger, config_loader, search_utils, hover_popup,
  notification_popup, command_completion, color, recent_file_mode, registers, persist,
  command_line, command_config, key_router, config, window_manager, lsp_integration,
  recovery_notice, config_sources, path_key

import command_line_commands
import command_handlers/handler_manager

export
  editor_types, editor_window, editor_file, editor_lsp, editor_codelens,
  editor_selection, editor_selectionrange, editor_documentsymbol, editor_documentlink,
  editor_signaturehelp, editor_hover, editor_callhierarchy, editor_navigation,
  editor_open, editor_render, editor_display, editor_substitute, editor_buffers,
  editor_reload, editor_config_reload, editor_frame, editor_mode, editor_window_tab,
  editor_hooks, editor_command_output

proc addCommandAlias*(
    e: Editor, alias: string, action: CommandLineAction
): Result[(), string] =
  ## Add a new command alias.
  ## Updates the runtime command config, the parser, and the persisted
  ## config ([CommandAliases]) so the alias survives save/reload.
  let commandName = canonicalCommandName(action)
  if commandName.isNone:
    return err fmt"Unknown command action: {action}"
  var key = alias.commandLookupName
  # An abbreviation of a disabled default it stands for restores that default,
  # as removeCommandAlias disabled it under the full name.
  if key notin e.commandLineParser.aliases and key in CommandAbbreviations:
    let target = CommandAbbreviations[key]
    if target.action == action and target.name in e.config.disabledCommandAliases:
      key = target.name
  e.commandConfig.addAlias(key, action)
  e.commandConfig.applyToParser(e.commandLineParser)
  e.config.commandAliases[key] = UserCommandEntry(command: commandName.get)
  # Re-adding an alias lifts any persisted disable of the same name.
  e.config.disabledCommandAliases.keepItIf(it != key)
  ok(())

proc removeCommandAlias*(e: Editor, alias: string): Result[(), string] =
  ## Remove a command alias.
  ## Updates the runtime command config, the parser, and the persisted
  ## config ([CommandAliases] / [DisabledCommandAliases]) so the removal
  ## survives save/reload. Removing a built-in default alias is persisted
  ## as a [DisabledCommandAliases] entry. An abbreviation (`noh`) that is no
  ## alias itself removes the alias it abbreviates (`nohlsearch`), as
  ## [DisabledCommandAliases] reads it, when `:noh` runs that alias.
  var key = alias.commandLookupName
  if not e.commandLineParser.aliases.hasKey(key):
    let full = e.commandLineParser.abbreviatedName(key)
    if full.isNone:
      return err fmt"Alias not found: {alias}"
    key = full.get
  e.commandConfig.removeAlias(key)
  e.commandConfig.applyToParser(e.commandLineParser)
  e.config.commandAliases.del(key)
  if isDefaultCommandAlias(key) and key notin e.config.disabledCommandAliases:
    e.config.disabledCommandAliases.add(key)
  ok(())

proc newEditor*(
    editorConfig: EditorConfig, vr: ValidationResult, sources = ConfigSources()
): Editor =
  ## Create a new Editor with the given configuration and validation result.
  ## If validation errors exist, they will be displayed in the status message.
  ## `sources`, the files `editorConfig` was loaded from, are what
  ## liveReloadOfConf watches.
  let requestedColorMode =
    case editorConfig.standard.colorMode
    of cm8color: cmk8color
    of cm16color: cmk16color
    of cm256color: cmk256color
    of cm24bit: cmk24bit
    of cmNone: cmkNone
  # Keep the requested mode in config so saving does not pin the fallback.
  globalColorMode = applyColorModeFallback(requestedColorMode)

  # Accumulator for validation errors discovered during initialization.
  var configVr = vr

  # The files the config was read from, stamped as read, so an edit made since
  # the load is still a change. A config not loaded from files watches them as
  # they are now, with its own theme.
  var configSources = sources
  if sources.savedSettings.isSome:
    # A setting given on the command line is not one changed in moe.
    configSources.savedSettings.get.settings = configText(editorConfig)
  if not sources.fromLoad:
    configSources.themeSetting = some(editorConfig.theme)
    if editorConfig.standard.liveReloadOfConf:
      let watched = loadConfigSources(configSources, followConfig = false)
      configSources = watched.sources
      configVr.errors.add watched.issues[cfrTheme].errors
    else:
      configSources.loadThemeInto(editorConfig.theme, configVr)
  # The colors come from the theme file read there; issues in it surface in
  # the startup status message.
  useThemeSource(editorConfig.theme, configSources, configVr)

  # Create the command/keybinding registries and load all config-driven
  # built-in commands, default bindings, [KeyMapping] overrides, command
  # aliases, and shell commands (see editor_init.nim).
  let (cmdRegistry, keyRegistry, cmdConfig, cmdLineParser) =
    newEditorRegistries(editorConfig, configVr)

  # Set buffer backend from configuration
  case editorConfig.bufferBackend.kind
  of bbcAuto:
    setAutoBackendMode(true)
    setConfiguredBackend(GapBuffer)
  of bbcGapBuffer:
    setAutoBackendMode(false)
    setConfiguredBackend(GapBuffer)
  of bbcSqrtDecomp:
    setAutoBackendMode(false)
    setConfiguredBackend(SqrtDecomp)
  of bbcRope:
    setAutoBackendMode(false)
    setConfiguredBackend(Rope)
  of bbcPieceTable:
    setAutoBackendMode(false)
    setConfiguredBackend(PieceTable)
  logDebug("editor", "Buffer backend: " & $editorConfig.bufferBackend.kind)

  # Initialize LSP integration with current working directory as workspace root
  let lspIntegration = newLspIntegration(currentDir())

  # The initial buffer and viewport are owned by the default window created
  # below; the editor has no separate buffer/viewport field, so keep local
  # handles for the setup wiring.
  let initialBuffer = newTextBuffer()
  let
    # The default screen size until the frame or the terminal gives one.
    initialArea = windowArea(80, 20, editorConfig.tabLine.enable)
    initialViewport = ViewPort(
      topLine: 0,
      leftCell: 0,
      width: initialArea.width,
      height: initialArea.height,
      x: 0,
      y: initialArea.top,
    )
    firstTabPage = EditorWindowManager(area: initialArea)

  result = Editor(
    lsp: lspIntegration,
    state: EditorState(
      # activeWindow will be set after window creation below
      cursorVisible: true,
      config: editorConfig,
      # Timing state (grouped in TimingState)
      timing: TimingState(
        gitDiffUpdateInterval: editorConfig.git.updateInterval,
        lastConflictScan: getMonoTime(),
        lastConflictScanSeq: -1,
        conflictScanInterval: DefaultConflictScanIntervalMs,
        lastAutoSave: getMonoTime(),
        lastAutoBackup: getMonoTime(),
        lastInputTime: getMonoTime(),
        lastFileModCheck: getMonoTime(),
        fileModCheckInterval: 1000, # Check file modification every 1 second
        lastConfigCheck: getMonoTime(),
        configCheckInterval: 2000, # Check config modification every 2 seconds
        lastLspCleanup: getMonoTime(),
        lspCleanupInterval: 1000, # Sweep timed-out LSP requests every 1 second
      ),
      # Command-line/search input state (grouped in InputState)
      input: InputState(
        # Search state (grouped in SearchState)
        search: SearchState(
          direction: Forward,
          history:
            if editorConfig.persist.search:
              loadSearchHistory(editorConfig.persist.searchHistoryLimit)
            else:
              @[],
          startPos: BufferPosition(line: 0, column: 0),
          ignorecase: editorConfig.standard.ignorecase,
          smartcase: editorConfig.standard.smartcase,
          incsearch: editorConfig.standard.incrementalSearch,
          hlsearch: true,
          hlsearchTempDisabled: false,
        ),
        # Command state (grouped in CommandState)
        commandState: CommandState(
          history:
            if editorConfig.persist.commandHistory:
              loadCommandHistory(editorConfig.persist.commandHistoryLimit)
            else:
              @[]
        ),
      ),
      pendingInput: PendingInputState(
        macroState: MacroState(
          registers: initTable[char, seq[string]](), lastRegister: none(char)
        ),
        pendingOperator: none(PendingOperator),
        pendingTextObject: none(PendingTextObject),
      ),
      lastKeyWasEscape: false,
      editState: EditState(
        lastEditCommand: none(LastEditCommand),
        replaceHistory: @[],
        visualBlockInsertContext: none(VisualBlockInsertContext),
      ),
      registers: initRegisters(),
      # Command mode completion
      commandCompletionManager: newCommandCompletionManager(),
      # LSP cache state (grouped in LspCacheState)
      lspCache: LspCacheState(
        codeLensCache: CodeLensCache(isValid: false),
        codeLensPicker: CodeLensPicker(isActive: false),
        documentHighlightCache: DocumentHighlightCache(isValid: false),
        semanticTokensCache: SemanticTokensCache(isValid: false),
        hoverPopup: newHoverPopupManager(),
        locations: none(LspLocationsResult),
        codeLensPoll: initDebouncedLspPoll(1000),
        documentHighlightPoll: initDebouncedLspPoll(200),
        semanticTokensPoll: initDebouncedLspPoll(500),
        semanticTokensPendingExtras: PendingSemanticTokensRequest(
          rangeFirst: -1,
          rangeLast: -1,
          legend: SemanticTokensLegend(tokenTypes: @[], tokenModifiers: @[]),
          viewportTopLine: -1,
          viewportBottomLine: -1,
        ),
        inlayHintPoll: initDebouncedLspPoll(500),
        inlayHintCache: InlayHintCache(isValid: false),
        signatureHelpPoll: initDebouncedLspPoll(100),
        # The interval is refreshed from config on every check.
        autoHoverPoll: initDebouncedLspPoll(0),
      ),
      notificationPopup: newNotificationPopupManager(),
    ),
    screenSize: ScreenSize(width: 80, height: 20),
    commandRegistry: cmdRegistry,
    keyBindingRegistry: keyRegistry,
    keyRouter: newKeyRouter(
      keyRegistry,
      TimeoutPolicy(timeoutlen: editorConfig.standard.timeoutlen, enabled: true),
    ),
    commandLineParser: cmdLineParser,
    commandConfig: cmdConfig,
    handlerManager: nil, # Will be set after executer is created
    tabPages: @[firstTabPage],
    currentTabPage: firstTabPage,
    buffers: @[], # Will be initialized below
    config: editorConfig, # Store configuration
  )

  let state = result.state
  result.commandLineParser.optionsIgnoreCase = proc(
      pattern: string, noSmartcase: bool
  ): bool =
    state.input.search.ignoresCase(
      SearchSpec(pattern: pattern, noSmartcase: noSmartcase)
    )
  result.commandLineParser.lastSearch = proc(): SubstitutePattern =
    let last = state.input.search.last
    SubstitutePattern(pattern: last.pattern, noSmartcase: last.noSmartcase)

  # The preview writes into the buffer, so it must not outlive the command
  # line, whichever way that closes (another overlay opening included).
  let editor = result
  result.state.onCommandLineClose = proc() =
    editor.cancelSubstitutePreview()

  # Subscribe before the first buffer is registered; `addBuffer` installs the
  # hook on each buffer as it joins.
  result.onBufferContentReplaced = invalidateForReplacedContent
  result.onBufferFileRead = noteReadForRecovery

  # Add initial buffer to buffer list
  result.addBuffer(initialBuffer)
  logDebug("editor", "Initial buffer added, buffers.len: " & $result.buffers.len)

  # Create default window (always have at least one window)
  result.windowManager.windows.add(
    EditorWindow(
      viewBuffer: initialBuffer,
      tabBufferId: initialBuffer.id,
      viewport: initialViewport,
      cursor: BufferPosition(line: 0, column: 0),
      mode: EditorMode.Normal,
      previousMode: EditorMode.Normal,
      screenCursor: CursorPosition(x: 0, y: 0),
      wrapCountCache: WrapCountCache(),
    )
  )
  result.windowManager.activeWindowIndex = 0
  logDebug(
    "editor",
    "Default window created, windows.len: " & $result.windowManager.windows.len,
  )

  result.motionController =
    newMotionController(initialBuffer, result.state, initialViewport)
  # Enter the first window: motions share its wrap cache from the start.
  result.syncActiveWindow(checkCursor = false)

  result.handlerManager = newHandlerManager(
    result.motionController, keyRegistry, cmdLineParser, cmdConfig, cmdRegistry,
    result.lsp,
  )

  result.state.timing.configSources = configSources

  # Route the initial config push through the reload path so the two lists
  # can't drift.
  result.applyConfigSettings(editorConfig)
  result.updateViewportReservedLines()

  discard result.reportConfigIssues(configVr)

proc newEditor*(editorConfig: EditorConfig): Editor =
  ## Create a new Editor with the given configuration.
  result = newEditor(editorConfig, newValidationResult())

proc newEditor*(): Editor =
  ## Create a new Editor, loading configuration from default path.
  # Load TOML configuration
  let loaded = loadConfigSources()
  result = newEditor(loaded.config, loaded.vr, loaded.sources)

proc enterRecentFileMode*(e: Editor): Result[void, string] =
  ## Enter Recent File mode in a vertical split window
  let state = newRecentFileModeState()
  let loadResult = state.loadRecentFiles()
  if loadResult.isErr:
    return err(loadResult.error)
  e.enterViewerMode(
    EditorMode.RecentFile,
    ModeState(kind: mskRecentFile, recentFile: state),
    state.createRecentFileTextBuffer(),
    vpVSplit,
  )
