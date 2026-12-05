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

## Tests for dispatchSubStateMode in mode_dispatchers.nim.
##
## Covers:
##   * isNone × 10 template-driven modes (template expansion symmetry)
##   * isNone × Terminal (explicit branch, distinct handler signature)
##   * isSome smoke for Filer (explicit branch, takes the buffer)
##   * Early-return branches (migrated modes + Command/RecentFile/Debug)

import std/[unittest, os, options, strutils]

import
  ../src/moepkg/[
    buffer, types, config, config_mode, key_bindings, command_registry, registers,
    command_line, command_config, filer, filetree, help_viewer, motion, buffer_manager,
  ]
import
  ../src/moepkg/command_handlers/[
    handler_manager, mode_dispatchers, command_handler, visual_handler, insert_handler,
    filetree_handler, file_ops,
  ]
import ../src/moepkg/types/editor_types except Command
import editor_test_helper

proc createTestState(): EditorState =
  let window = EditorWindow(
    cursor: BufferPosition(line: 0, column: 0),
    mode: EditorMode.Normal,
    previousMode: EditorMode.Normal,
  )
  result = EditorState(activeWindow: window)
  result.registers = initRegisters()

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

  let commandLineParser = newCommandLineParser()
  let commandConfig = newCommandConfig()
  commandConfig.loadDefaultConfig()
  commandConfig.applyToParser(commandLineParser)
  let commandHandler =
    newCommandModeHandler(commandLineParser, commandConfig, commandRegistry)

  HandlerManager(
    keyBindingRegistry: keyBindingRegistry,
    commandRegistry: commandRegistry,
    motionController: motionController,
    normalHandler: normalHandler,
    insertHandler: insertHandler,
    commandHandler: commandHandler,
    visualHandler: visualHandler,
    replaceHandler: replaceHandler,
  )

proc setupDispatchTest(mode: EditorMode): (HandlerManager, Editor, KeyCombo) =
  let manager = createTestManager()
  let buffer = newTextBuffer()
  let state = createTestState()
  state.activeWindow.mode = mode
  let viewport = createTestViewport()
  let editor = createTestEditor(buffer, state, viewport, manager.keyBindingRegistry)
  let keyCombo = KeyCombo(isSpecial: false, char: "a", modifiers: {})
  (manager, editor, keyCombo)

suite "dispatchSubStateMode - missing sub-state returns hrError":
  test "Filer: filerState=none yields 'Filer state not initialized'":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.Filer)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Filer state not initialized"

  test "FileTree: fileTreeState=none yields 'FileTree state not initialized'":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.FileTree)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "FileTree state not initialized"

  test "Help: helpViewerState=none yields 'Help viewer state not initialized'":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.Help)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Help viewer state not initialized"

  test "BufferManager: bufferManagerState=none yields proper message":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.BufferManager)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Buffer manager state not initialized"

  test "BookmarkManager: bookmarkManagerState=none yields proper message":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.BookmarkManager)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Bookmark manager state not initialized"

  test "BackupManager: backupManagerState=none yields proper message":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.BackupManager)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Backup manager state not initialized"

  test "DiffViewer: diffViewerState=none yields proper message":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.DiffViewer)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Diff viewer state not initialized"

  test "Config: configModeState=none yields proper message":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.Config)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Config mode state not initialized"

  test "References: referencesViewerState=none yields proper message":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.References)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "References viewer state not initialized"

  test "DocumentSymbol: documentSymbolViewerState=none yields proper message":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.DocumentSymbol)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Document symbol viewer state not initialized"

  test "CallHierarchy: callHierarchyViewerState=none yields proper message":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.CallHierarchy)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Call hierarchy viewer state not initialized"

  test "Terminal (explicit branch): terminalState=none yields proper message":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.Terminal)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Terminal state not initialized"

suite "dispatchSubStateMode - wrong-kind variant returns hrError":
  # If `mode` and `modeState.kind` disagree (a transient inconsistency we
  # never expect in production, but worth pinning), the dispatcher must
  # treat it as "state not initialized" rather than dereferencing the
  # wrong variant payload.
  test "Filer mode with Help variant payload yields Filer hrError":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.Filer)
    editor.activeWindow.modeState = ModeState(kind: mskHelp, help: newHelpViewerState())
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Filer state not initialized"

  test "Terminal mode with Filer variant payload yields Terminal hrError":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.Terminal)
    editor.activeWindow.modeState =
      ModeState(kind: mskFiler, filer: newFilerState(getTempDir()))
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    check r.kind == hrError
    check r.errorMessage == "Terminal state not initialized"

suite "dispatchSubStateMode - happy path smoke (Filer)":
  test "Filer: filerState=some forwards to handleFilerMode":
    let (manager, editor, keyCombo) = setupDispatchTest(EditorMode.Filer)
    # newFilerState requires an existing directory; use the OS temp dir.
    let fs = newFilerState(getTempDir())
    editor.activeWindow.modeState = ModeState(kind: mskFiler, filer: fs)
    let r = manager.dispatchSubStateMode(editor, keyCombo)
    # 'a' is not a registered filer key — handler returns hrUnhandled, but
    # importantly we did NOT hit the hrError branch.
    check r.kind != hrError

proc setupFilerSearchTest(dir: string): (HandlerManager, Editor, FilerState) =
  ## An editor showing a filer on `dir`: "../" then a.nim, b.txt, c.nim.
  createDir(dir)
  for name in ["a.nim", "b.txt", "c.nim"]:
    writeFile(dir / name, "")
  let manager = createTestManager()
  let fs = newFilerState(dir)
  let state = createTestState()
  state.activeWindow.mode = EditorMode.Filer
  let editor = createTestEditor(
    fs.createFilerTextBuffer(false),
    state,
    createTestViewport(),
    manager.keyBindingRegistry,
  )
  editor.activeWindow.modeState = ModeState(kind: mskFiler, filer: fs)
  (manager, editor, fs)

suite "dispatchSubStateMode - Filer search":
  setup:
    let dir = getTempDir() / "moe_filer_dispatch_search_test"
    let (manager, editor, fs) = setupFilerSearchTest(dir)

  teardown:
    removeDir(dir)

  test "/ and ? open the search prompt the way they go":
    let r = manager.dispatchSubStateMode(editor, toKeyCombo('/'))
    check r.overlayTransition == some(okSearch)
    check editor.state.input.search.direction == Forward
    let back = manager.dispatchSubStateMode(editor, toKeyCombo('?'))
    check back.overlayTransition == some(okSearch)
    check editor.state.input.search.direction == Backward
    check fs.selectedIndex == 0

  test "n selects the next entry that matches, past the selected one":
    editor.state.input.search.last = SearchSpec(pattern: "nim", direction: Forward)
    fs.selectedIndex = 1
    check manager.dispatchSubStateMode(editor, toKeyCombo('n')).kind == hrHandled
    check fs.selectedIndex == 3
    discard manager.dispatchSubStateMode(editor, toKeyCombo('n'))
    check fs.selectedIndex == 1

  test "N goes the other way":
    editor.state.input.search.last = SearchSpec(pattern: "nim", direction: Forward)
    fs.selectedIndex = 3
    discard manager.dispatchSubStateMode(editor, toKeyCombo('N'))
    check fs.selectedIndex == 1

  test "n after ? goes backward":
    editor.state.input.search.last = SearchSpec(pattern: "nim", direction: Backward)
    fs.selectedIndex = 3
    discard manager.dispatchSubStateMode(editor, toKeyCombo('n'))
    check fs.selectedIndex == 1

  test "Escape twice hides the search highlight":
    editor.state.input.search.last = SearchSpec(pattern: "nim", direction: Forward)
    discard manager.dispatchSubStateMode(editor, toKeyCombo('n'))
    check not editor.state.input.search.hlsearchTempDisabled
    let esc = toSpecialKeyCombo(skEscape)
    discard manager.dispatchSubStateMode(editor, esc)
    check not editor.state.input.search.hlsearchTempDisabled
    discard manager.dispatchSubStateMode(editor, esc)
    check editor.state.input.search.hlsearchTempDisabled
    check fs.selectedIndex == 1

  test "/ searches from the selected row's end, the cursor staying at its start":
    fs.selectedIndex = 2
    editor.state.cursor = BufferPosition(line: 0, column: 3)
    discard manager.dispatchSubStateMode(editor, toKeyCombo('/'))
    check editor.state.input.search.startPos ==
      BufferPosition(line: 2, column: editor.activeBuffer.getLine(2).charLen - 1)
    check editor.state.cursor == BufferPosition(line: 2, column: 0)

  test "? searches from the selected row's start":
    fs.selectedIndex = 2
    editor.state.cursor = BufferPosition(line: 0, column: 3)
    discard manager.dispatchSubStateMode(editor, toKeyCombo('?'))
    check editor.state.input.search.startPos == BufferPosition(line: 2, column: 0)
    check editor.state.cursor == BufferPosition(line: 2, column: 0)

  test "n records no jump":
    editor.state.input.search.last = SearchSpec(pattern: "nim", direction: Forward)
    let before = editor.state.jumpList.list.len
    discard manager.dispatchSubStateMode(editor, toKeyCombo('n'))
    check fs.selectedIndex == 1
    check editor.state.jumpList.list.len == before

  test "n after D searches the entries left, not the deleted one's row":
    editor.config = newEditorConfig()
    editor.state.config = editor.config
    editor.state.input.search.last = SearchSpec(pattern: "nim", direction: Forward)
    fs.selectedIndex = 2
    let r = manager.dispatchSubStateMode(editor, toKeyCombo('D'))
    check r.kind == hrFilerDeleteFile
    check editor.processFileResult(r, editor.activeBuffer)
    check fs.entries.len == 3
    check editor.activeBuffer.len == 3
    discard manager.dispatchSubStateMode(editor, toKeyCombo('n'))
    check fs.selectedIndex == 1

  test "n without a previous search is an error":
    fs.selectedIndex = 2
    let r = manager.dispatchSubStateMode(editor, toKeyCombo('n'))
    check r.kind == hrError
    check fs.selectedIndex == 2

proc setupBufferManagerSearchTest(): (HandlerManager, Editor, BufferManagerState) =
  ## An editor showing a buffer manager on /a.nim, /b.txt and /c.nim,
  ## numbered 1 to 3.
  let manager = createTestManager()
  let bm = newBufferManagerState()
  bm.updateEntries(
    @[
      BufferInfo(number: 1, filePath: some("/a.nim"), isActive: true),
      BufferInfo(number: 2, filePath: some("/b.txt"), isModified: true),
      BufferInfo(number: 3, filePath: some("/c.nim")),
    ]
  )
  let state = createTestState()
  state.activeWindow.mode = EditorMode.BufferManager
  let editor = createTestEditor(
    bm.createBufferManagerTextBuffer(),
    state,
    createTestViewport(),
    manager.keyBindingRegistry,
  )
  editor.activeWindow.modeState = ModeState(kind: mskBufferManager, bufferManager: bm)
  (manager, editor, bm)

suite "dispatchSubStateMode - Buffer manager search":
  setup:
    let (manager, editor, bm) = setupBufferManagerSearchTest()

  test "/ and ? open the search prompt the way they go":
    let r = manager.dispatchSubStateMode(editor, toKeyCombo('/'))
    check r.overlayTransition == some(okSearch)
    check editor.state.input.search.direction == Forward
    let back = manager.dispatchSubStateMode(editor, toKeyCombo('?'))
    check back.overlayTransition == some(okSearch)
    check editor.state.input.search.direction == Backward
    check bm.selectedIndex == 0

  test "/ searches from the selected row's end, the cursor staying at its start":
    bm.selectedIndex = 1
    discard manager.dispatchSubStateMode(editor, toKeyCombo('/'))
    check editor.state.input.search.startPos ==
      BufferPosition(line: 1, column: editor.activeBuffer.getLine(1).charLen - 1)
    check editor.state.cursor == BufferPosition(line: 1, column: 0)

  test "n selects the next buffer whose name matches, past the selected one":
    editor.state.input.search.last = SearchSpec(pattern: "nim", direction: Forward)
    check manager.dispatchSubStateMode(editor, toKeyCombo('n')).kind == hrHandled
    check bm.selectedIndex == 2
    discard manager.dispatchSubStateMode(editor, toKeyCombo('n'))
    check bm.selectedIndex == 0

  test "N goes the other way":
    editor.state.input.search.last = SearchSpec(pattern: "nim", direction: Forward)
    bm.selectedIndex = 2
    discard manager.dispatchSubStateMode(editor, toKeyCombo('N'))
    check bm.selectedIndex == 0

  test "the numbers and marks are not searched":
    bm.selectedIndex = 0
    for pattern in ["2", "+", "\\*", "Buffer"]:
      editor.state.input.search.last = SearchSpec(pattern: pattern, direction: Forward)
      check manager.dispatchSubStateMode(editor, toKeyCombo('n')).kind == hrError
      check bm.selectedIndex == 0

  test "n records no jump":
    editor.state.input.search.last = SearchSpec(pattern: "txt", direction: Forward)
    let before = editor.state.jumpList.list.len
    discard manager.dispatchSubStateMode(editor, toKeyCombo('n'))
    check bm.selectedIndex == 1
    check editor.state.jumpList.list.len == before

  test "Escape still closes the buffer manager":
    let r = manager.dispatchSubStateMode(editor, toSpecialKeyCombo(skEscape))
    check r.kind == hrBufferManagerQuit
    check bm.selectedIndex == 0

suite "dispatchSubStateMode - early-return branches":
  test "Migrated modes return hrUnhandled (Normal/Insert/Visual/Replace)":
    for m in [
      EditorMode.Normal, EditorMode.Insert, EditorMode.Visual, EditorMode.VisualBlock,
      EditorMode.VisualLine, EditorMode.Replace,
    ]:
      let (manager, editor, keyCombo) = setupDispatchTest(m)
      let r = manager.dispatchSubStateMode(editor, keyCombo)
      check r.kind == hrUnhandled

  test "Command/RecentFile/Debug return hrUnhandled":
    for m in [EditorMode.Command, EditorMode.RecentFile, EditorMode.Debug]:
      let (manager, editor, keyCombo) = setupDispatchTest(m)
      let r = manager.dispatchSubStateMode(editor, keyCombo)
      check r.kind == hrUnhandled

# LogViewer is intentionally not covered here: it uses buffer-based dispatch
# instead of logViewerState (see TODO in mode_dispatchers.nim), and the
# underlying handler dereferences fields that are nil in a minimal test
# harness. LogViewer behavior is owned by log_viewer_handler tests.

suite "dispatchSubStateMode - Config search highlight clear":
  test "Config double-Escape disables the global hlsearch gate":
    # Regression: a highlight clear in Config mode must propagate to every
    # window/mode via the shared EditorState.search gate, not just the active
    # Config window. Previously the dispatcher only forced a redraw, so
    # buffer/Help windows kept their highlight.
    let (manager, editor, _) = setupDispatchTest(EditorMode.Config)
    editor.activeWindow.modeState =
      ModeState(kind: mskConfig, config: newConfigModeState(newEditorConfig()))
    editor.state.input.search.hlsearchTempDisabled = false

    let esc = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    # First Escape is only recorded; the gate must stay enabled.
    let r1 = manager.dispatchSubStateMode(editor, esc)
    check r1.kind == hrHandled
    check not editor.state.input.search.hlsearchTempDisabled
    # Second Escape clears: the global gate is disabled for all windows.
    let r2 = manager.dispatchSubStateMode(editor, esc)
    check r2.kind == hrHandled
    check editor.state.input.search.hlsearchTempDisabled

  test "Config 'n' re-enables the global hlsearch gate after a clear":
    # After a highlight clear, jumping to a match with n must bring the
    # highlight back across all windows (like Vim's n after :noh).
    let (manager, editor, _) = setupDispatchTest(EditorMode.Config)
    let configState = newConfigModeState(newEditorConfig())
    var idx = -1
    for i, item in configState.items:
      if item.kind != cvkSection:
        idx = i
        break
    check idx >= 0
    configState.setSearchQuery(configState.items[idx].displayName, Forward)
    editor.activeWindow.modeState = ModeState(kind: mskConfig, config: configState)
    # Highlight was previously cleared.
    editor.state.input.search.hlsearchTempDisabled = true

    let n = KeyCombo(isSpecial: false, char: "n", modifiers: {})
    let r = manager.dispatchSubStateMode(editor, n)
    check r.kind == hrHandled
    check not editor.state.input.search.hlsearchTempDisabled
    check r.statusMessage == "Found: " & configState.items[idx].displayName

  test "Config 'n' that finds nothing still ends the clear":
    let (manager, editor, _) = setupDispatchTest(EditorMode.Config)
    let configState = newConfigModeState(newEditorConfig())
    configState.setSearchQuery("zzzzNoSuchItem", Forward)
    editor.activeWindow.modeState = ModeState(kind: mskConfig, config: configState)
    editor.state.input.search.hlsearchTempDisabled = true

    let n = KeyCombo(isSpecial: false, char: "n", modifiers: {})
    let r = manager.dispatchSubStateMode(editor, n)
    check r.kind == hrError
    check r.errorMessage == "Pattern not found: zzzzNoSuchItem"
    check not editor.state.input.search.hlsearchTempDisabled

proc setupHelpDispatch(): (HandlerManager, Editor, HelpViewerState) =
  ## An editor in Help mode, the help text its buffer, as :help opens it.
  let manager = createTestManager()
  let helpState = newHelpViewerState()
  let state = createTestState()
  state.activeWindow.mode = EditorMode.Help
  let editor = createTestEditor(
    helpState.createHelpTextBuffer(),
    state,
    createTestViewport(),
    manager.keyBindingRegistry,
  )
  editor.activeWindow.modeState = ModeState(kind: mskHelp, help: helpState)
  (manager, editor, helpState)

proc press(manager: HandlerManager, editor: Editor, c: string): HandlerResult =
  manager.dispatchSubStateMode(editor, KeyCombo(isSpecial: false, char: c))

suite "dispatchSubStateMode - Help n and N":
  test "n that finds nothing still ends the clear":
    let (manager, editor, _) = setupHelpDispatch()
    editor.state.input.search.last = SearchSpec(pattern: "zzzzNoSuchHelpText")
    editor.state.input.search.hlsearchTempDisabled = true

    let r = manager.press(editor, "n")
    check r.kind == hrError
    check r.errorMessage == "Pattern not found: zzzzNoSuchHelpText"
    check not editor.state.input.search.hlsearchTempDisabled

  test "n reads the pattern as a regex, as Enter does":
    let (manager, editor, helpState) = setupHelpDispatch()
    editor.state.input.search.last = SearchSpec(pattern: "Vis.al mode")

    check manager.press(editor, "n").kind == hrHandled
    check helpState.selectedIndex > 0
    check editor.activeBuffer.getLine(helpState.selectedIndex).contains("Visual mode")
    check editor.state.statusMessage == "Found: Vis.al mode"

    editor.state.input.search.last = SearchSpec(pattern: "ab(")
    let r = manager.press(editor, "n")
    check r.kind == hrError
    check r.errorMessage == "Invalid regex: ab("

  test "n finds the only match again from the line it is on":
    let (manager, editor, helpState) = setupHelpDispatch()
    editor.state.input.search.last = SearchSpec(pattern: "# Exiting$")

    check manager.press(editor, "n").kind == hrHandled
    let line = helpState.selectedIndex
    check manager.press(editor, "n").kind == hrHandled
    check helpState.selectedIndex == line
    check editor.state.statusMessage == "Found: # Exiting$"

  test "n goes the way the search went, N the other way":
    let (manager, editor, helpState) = setupHelpDispatch()
    editor.state.input.search.last = SearchSpec(pattern: "Visual", direction: Backward)
    helpState.selectedIndex = editor.activeBuffer.len div 2
    let start = helpState.selectedIndex

    check manager.press(editor, "n").kind == hrHandled
    check helpState.selectedIndex < start
    let back = helpState.selectedIndex
    check manager.press(editor, "N").kind == hrHandled
    check helpState.selectedIndex > back

  test "n with no previous search is E35":
    let (manager, editor, _) = setupHelpDispatch()
    let r = manager.press(editor, "n")
    check r.kind == hrError
    check r.errorMessage == "E35: No previous regular expression"

  test "N from the last line finds a match above":
    let (manager, editor, helpState) = setupHelpDispatch()
    editor.state.input.search.last = SearchSpec(pattern: "Visual")
    helpState.selectedIndex = editor.activeBuffer.len - 1

    check manager.press(editor, "N").kind == hrHandled
    check helpState.selectedIndex < editor.activeBuffer.len - 1

  test "n searches from the start of a line j moved to":
    let (manager, editor, helpState) = setupHelpDispatch()
    var line = 1
    while editor.activeBuffer.getLine(line).find("Insert mode") < 1:
      inc line
    helpState.selectedIndex = line - 1
    editor.state.cursor = BufferPosition(line: line - 1, column: 1000)
    editor.state.input.search.last = SearchSpec(pattern: "Insert mode")

    check manager.press(editor, "j").kind == hrHandled
    check editor.state.cursor.column == 0
    check manager.press(editor, "n").kind == hrHandled
    check helpState.selectedIndex == line

  test "n records a jump from where it started":
    let (manager, editor, helpState) = setupHelpDispatch()
    editor.state.input.search.last = SearchSpec(pattern: "Visual")
    let before = editor.state.jumpList.list.len

    check manager.press(editor, "n").kind == hrHandled
    check editor.state.jumpList.list.len == before + 1
    check editor.state.jumpList.list[^1].line == 0
    check helpState.selectedIndex > 0

suite "dispatchSubStateMode - FileTree search highlight clear":
  test "FileTree double-Escape clears the search via the dispatcher":
    # FileTree search is self-contained (its own match list, not the global
    # hlsearch gate), so the handler only reports the clear intent and the
    # dispatcher performs the actual clearSearch.
    let (manager, editor, _) = setupDispatchTest(EditorMode.FileTree)
    let fileTreeState = newFileTreeState(getTempDir())
    fileTreeState.searchText = "x"
    fileTreeState.searchMatches = @[0]
    fileTreeState.searchMatchIndex = 0
    editor.activeWindow.modeState =
      ModeState(kind: mskFileTree, fileTree: fileTreeState)

    let esc = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    # First Escape only arms; the search state is untouched.
    let r1 = manager.dispatchSubStateMode(editor, esc)
    check r1.kind == hrHandled
    check fileTreeState.searchText == "x"
    # Second Escape clears the search state.
    let r2 = manager.dispatchSubStateMode(editor, esc)
    check r2.kind == hrHandled
    check fileTreeState.searchText == ""
    check fileTreeState.searchMatches.len == 0
    check fileTreeState.searchMatchIndex == -1
