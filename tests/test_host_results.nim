import std/[options, os, strutils, tempfiles, unittest]

import pkg/results

import ../src/moepkg/frontend
import
  ../src/moepkg/[buffer, config_sources, editor, key_bindings, keybind_config, types]
import ../src/moepkg/command_handlers/result_processor
from vim_like_test_helper import keysOf
import config_test_helper
import isolation_test_helper

isolateUserDirs()

proc testEditor(): Editor =
  newEditor(newEditorConfig())

proc key(e: Editor, notation: string): bool =
  e.handleKeyCombo(parseKeyCombo(notation).get)

proc typeKeys(e: Editor, spec: string): bool =
  ## Type `spec` as the user would, `<Name>` as one key. False on quit.
  result = true
  for k in keysOf(spec):
    if not e.handleKeyCombo(k):
      return false

suite "Host result interception":
  test "an unset hook preserves native splits":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    check e.executeCommandOverlay(":split") != roQuit
    check e.windowManager.windows.len == 2
    check e.takeHostResultRequest().isNone

  test "accepted results skip effects and retain their payload in order":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    let original = e.activeBuffer()
    var calls = 0
    check e.hostResultRequestCount == 0
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      check host == e
      inc calls
      r.kind in {hrHSplit, hrVSplit, hrConfig}
    check e.executeCommandOverlay(":split first.txt") != roQuit
    check e.executeCommandOverlay(":vsplit second.txt") != roQuit
    check e.executeCommandOverlay(":config") != roQuit
    check calls == 3
    check e.hostResultRequestCount == 3
    check e.windowManager.windows.len == 1
    check e.activeBuffer() == original
    check e.activeWindow.mode == EditorMode.Normal
    check not e.state.isCommandOverlay
    let first = e.takeHostResultRequest()
    let second = e.takeHostResultRequest()
    let third = e.takeHostResultRequest()
    require first.isSome and second.isSome and third.isSome
    check first.get.kind == hrHSplit
    check first.get.hsplitFilename == some("first.txt")
    check second.get.kind == hrVSplit
    check second.get.vsplitFilename == some("second.txt")
    check third.get.kind == hrConfig
    check e.takeHostResultRequest().isNone
    check e.hostResultRequestCount == 3
    e.hostResultFilter = nil

  test "a declining hook runs once and allows the native result":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    var calls = 0
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      inc calls
    check e.executeCommandOverlay(":split") != roQuit
    check calls == 1
    check e.hostResultRequestCount == 0
    check e.windowManager.windows.len == 2
    check e.takeHostResultRequest().isNone

  test ":tgterm without a terminal asks the host to open one":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrEnterTerminal
    check e.executeCommandOverlay(":tgterm") != roQuit
    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrEnterTerminal
    check request.get.enterTerminalCommand == ""
    check not e.hasTerminal
    check e.activeWindow.mode == EditorMode.Normal

  test "window keys and new-buffer keys reach the result hook":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    let original = e.activeBuffer()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind in {hrNextWindow, hrNew}
    for (notation, expected) in [("w", hrNextWindow), ("n", hrNew)]:
      require e.key("C-w")
      require e.key(notation)
      let request = e.takeHostResultRequest()
      require request.isSome
      check request.get.kind == expected
      check e.windowManager.windows.len == 1
      check e.activeBuffer() == original
      check e.buffers.len == 1

  test ":close! reaches the hook as :close, not as a forced close":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrCloseWindow
    for (command, force) in [(":close", false), (":close!", false), (":q!", true)]:
      check e.executeCommandOverlay(command) != roQuit
      let request = e.takeHostResultRequest()
      require request.isSome
      check request.get.kind == hrCloseWindow
      check request.get.forceClose == force
      check request.get.asQuit == force

  test "runtime key remaps reach the same result hook":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrNew
    check e.keyBindingRegistry.addRuntimeMappingExpanded(Normal, "C-y", "C-w n").len == 0
    require e.key("C-y")
    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrNew
    check e.windowManager.windows.len == 1

  test "mode_switch synthesizes a viewer result without entering its native mode":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrConfig
    check e.keyBindingRegistry.addRuntimeMappingExpanded(
      Normal, "C-y", "mode_switch config"
    ).len == 0
    require e.key("C-y")
    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrConfig
    check e.activeWindow.mode == EditorMode.Normal
    check e.activeWindow.modeState.kind == mskNone
    check e.windowManager.windows.len == 1

  test "Filer split-open retains the filename without creating a native window":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrFilerOpenFileVSplit
    check e.processResult(
      HandlerResult(kind: hrFilerOpenFileVSplit, filerFilePath: "chosen.txt"),
      e.activeBuffer(),
    )
    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrFilerOpenFileVSplit
    check request.get.filerFilePath == "chosen.txt"
    check e.windowManager.windows.len == 1

  test "Filer keys dispatch split-open requests before native side effects":
    let root = createTempDir("moe-host-filer-", "")
    let path = root / "chosen.txt"
    writeFile(path, "chosen text")
    defer:
      removeFile(path)
      removeDir(root)
    for (notation, expected) in [
      ("h", hrFilerOpenFileHSplit), ("v", hrFilerOpenFileVSplit)
    ]:
      let e = testEditor()
      defer:
        e.releaseExternalResources()
      e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
        r.kind in {hrFilerOpenFileHSplit, hrFilerOpenFileVSplit}
      require e.processResult(
        HandlerResult(kind: hrEnterFiler, enterFilerPath: some(root)), e.activeBuffer()
      )
      let listing = e.activeBuffer()
      let state = e.activeWindow.modeState.filer
      for index, entry in state.entries:
        if entry.name == "chosen.txt":
          state.selectedIndex = index
      require e.key(notation)
      let request = e.takeHostResultRequest()
      require request.isSome
      check request.get.kind == expected
      check request.get.filerFilePath == path
      check e.activeWindow.mode == EditorMode.Filer
      check e.activeBuffer() == listing
      check e.windowManager.windows.len == 1

  test "host-owned quit results leave the command overlay without quitting":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind in {hrCloseWindow, hrQuit, hrSaveAndQuit}
    # `:x` is the write and quit, even with nothing to write.
    for (command, kind) in [
      (":q", hrCloseWindow), (":qa", hrQuit), (":x", hrSaveAndQuit)
    ]:
      check e.executeCommandOverlay(command) != roQuit
      check not e.state.isCommandOverlay
      check e.activeWindow.mode == EditorMode.Normal
      check e.windowManager.windows.len == 1
      let request = e.takeHostResultRequest()
      require request.isSome
      check request.get.kind == kind

  test "a :q that ends the session beside split Help is the quit a host owns":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    check e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    require e.windowManager.windows.len == 2
    check e.processResult(HandlerResult(kind: hrNextWindow), e.activeBuffer())
    require e.activeWindow.modeState.kind != mskHelp
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrQuit

    check e.executeCommandOverlay(":q") != roQuit

    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrQuit
    check e.windowManager.windows.len == 2

  test ":wq and :x write, then hand the host the close as :q's":
    let dir = createTempDir("moe_host_wq", "")
    defer:
      removeDir(dir)
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    let path = dir / "a.txt"
    writeFile(path, "orig\n")
    check e.executeCommandOverlay(":e " & path) != roQuit
    check e.executeCommandOverlay(":split") != roQuit
    require e.windowManager.windows.len == 2
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind in {hrCloseWindow, hrQuit}
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk

    for command in [":wq", ":x"]:
      check e.executeCommandOverlay(command) != roQuit
      let request = e.takeHostResultRequest()
      require request.isSome
      check request.get.kind == hrCloseWindow
      check request.get.asQuit
      check e.windowManager.windows.len == 2
    check readFile(path) == "A:orig\n"

  test ":wq on the last window reports the write when the host keeps the editor":
    let dir = createTempDir("moe_host_wq", "")
    defer:
      removeDir(dir)
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    let path = dir / "a.txt"
    writeFile(path, "orig\n")
    check e.executeCommandOverlay(":e " & path) != roQuit
    var closeAsks = 0
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      if r.kind == hrCloseWindow:
        inc closeAsks
      r.kind == hrCloseWindow
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk

    check e.executeCommandOverlay(":wq") != roQuit

    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrCloseWindow
    check closeAsks == 1
    check readFile(path) == "A:orig\n"
    check e.state.statusMessage.startsWith("Saved: ")

  test ":x in Config writes, then hands the host the viewer's quit as :q's":
    withTempHome(tmpDir):
      let e = testEditor()
      defer:
        e.releaseExternalResources()
      discard e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
      require e.state.mode == EditorMode.Config
      e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
        r.kind == hrConfigQuit

      check e.executeCommandOverlay(":x") != roQuit

      check fileExists(e.state.timing.configSources.configFilePath)
      let request = e.takeHostResultRequest()
      require request.isSome
      check request.get.kind == hrConfigQuit
      check e.state.mode == EditorMode.Config

  test ":moerc hands the host the moerc.toml in use to open":
    withTempHome(tmpDir):
      let e = testEditor()
      defer:
        e.releaseExternalResources()
      e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
        r.kind == hrEdit

      check e.executeCommandOverlay(":moerc") != roQuit

      let request = e.takeHostResultRequest()
      require request.isSome
      check request.get.kind == hrEdit
      check request.get.editFilename == some(
        e.state.timing.configSources.configFilePath
      )

  test "a host-owned quit of :bd is host-owned for the command line too":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    let win = e.activeWindow
    require win.modeState.kind == mskHelp
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrHelpViewerQuit

    check e.executeCommandOverlay(":bd") != roQuit

    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrHelpViewerQuit
    check not e.state.isCommandOverlay
    check win.modeState.kind == mskHelp
    check win.modeState.kind == mskHelp

  test "command hooks can still handle custom commands before the result hook":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.hostCommandFilter = proc(host: Editor, command: ParsedCommand): bool =
      command.action == claUnknown
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrHSplit
    check e.executeCommandOverlay(":host-action arg") != roQuit
    let command = e.takeHostCommandRequest()
    require command.isSome
    check command.get.rawText == ":host-action arg"
    check e.takeHostResultRequest().isNone
    check e.executeCommandOverlay(":split") != roQuit
    check e.takeHostResultRequest().isSome

  test "a command hook sees an abbreviation before it runs":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.hostCommandFilter = proc(host: Editor, command: ParsedCommand): bool =
      command.action == claUnknown and command.rawText == ":ver"
    check e.executeCommandOverlay(":ver") != roQuit
    check e.takeHostCommandRequest().isSome
    check e.state.ui.tempMessages.len == 0

    check e.executeCommandOverlay(":ve") != roQuit
    check e.takeHostCommandRequest().isNone
    check e.state.ui.tempMessages.len > 0

  test "a host-owned replay error still aborts the replay":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrError
    check e.processReplayedResult(
      HandlerResult(kind: hrError, errorMessage: "handled by host"), e.activeBuffer()
    ) == roAbort
    check e.state.statusMessage != "handled by host"
    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.errorMessage == "handled by host"

  test "a mapping stops after a host-owned error before deleting text":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    require e.key("i")
    require e.handleTextInput("original")
    require e.key("Esc")
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrError
    require e.keyBindingRegistry.addRuntimeMappingExpanded(Normal, "C-y", "n x").len == 0
    require e.key("C-y")
    check e.activeBuffer().getLine(0) == "original"
    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrError

  test "window keys, repeated Ex commands, and typed Ex commands stop mapping replay":
    for rhs in ["C-w n i X Esc", "@ : i X Esc", ": s p l i t Space x Enter i X Esc"]:
      let e = testEditor()
      defer:
        e.releaseExternalResources()
      let original = e.activeBuffer()
      e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
        r.kind in {hrNew, hrHSplit}
      if rhs == "@ : i X Esc":
        # Typed, as only a typed line is the one `@:` runs.
        require e.typeKeys(":split x<Enter>")
        require e.takeHostResultRequest().isSome
      require e.keyBindingRegistry.addRuntimeMappingExpanded(Normal, "C-y", rhs).len == 0
      require e.key("C-y")
      check original.getLine(0) == ""
      check e.activeBuffer() == original
      check e.activeWindow.mode == EditorMode.Normal
      check not e.state.isCommandOverlay
      check e.windowManager.windows.len == 1
      let request = e.takeHostResultRequest()
      require request.isSome
      if rhs == "C-w n i X Esc":
        check request.get.kind == hrNew
      else:
        check request.get.kind == hrHSplit
        check request.get.hsplitFilename == some("x")
      check e.takeHostResultRequest().isNone

  test "a macro stops before editing after a host-owned window command":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    let original = e.activeBuffer()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrNew
    let outcome = e.playbackMacro(@["<C-w>", "n", "i", "X", "<Esc>"])
    check outcome.kind == hrError
    check original.getLine(0) == ""
    check e.activeBuffer() == original
    check e.activeWindow.mode == EditorMode.Normal
    check e.windowManager.windows.len == 1
    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrNew
    check e.takeHostResultRequest().isNone

  test "taking an earlier request in the filter still stops mapping replay":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    let original = e.activeBuffer()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      if r.kind == hrNew:
        let previous = host.takeHostResultRequest()
        require previous.isSome
        check previous.get.kind == hrNextWindow
      r.kind in {hrNextWindow, hrNew}
    require e.processResult(HandlerResult(kind: hrNextWindow), original)
    check e.hostResultRequestCount == 1
    require e.keyBindingRegistry.addRuntimeMappingExpanded(
      Normal, "C-y", "C-w n i X Esc"
    ).len == 0
    require e.key("C-y")
    check e.hostResultRequestCount == 2
    check original.getLine(0) == ""
    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrNew
    check e.takeHostResultRequest().isNone

  test "a host-owned command line stops the rest of a counted @:":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrHSplit
    # Typed, as only a typed line is the one `@:` runs.
    require e.typeKeys(":split x<Enter>")
    require e.takeHostResultRequest().isSome
    for k in ["3", "@", ":"]:
      require e.key(k)
    let request = e.takeHostResultRequest()
    require request.isSome
    check request.get.kind == hrHSplit
    check e.takeHostResultRequest().isNone

  test "an Insert mapping's command line reaches the hook after the count too":
    proc requestAfter(keys: openArray[string]): Option[HandlerResult] =
      let e = testEditor()
      defer:
        e.releaseExternalResources()
      e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
        r.kind == hrExecCommand
      require e.keyBindingRegistry.addRuntimeMapping(EditorMode.Insert, "K", "bnext") ==
        ""
      for k in keys:
        require e.key(k)
      check e.activeBuffer().getLine(0) == "x".repeat(if keys[0] == "3": 3 else: 1)
      e.takeHostResultRequest()

    for keys in [@["i", "x", "K"], @["3", "i", "x", "K"]]:
      let request = requestAfter(keys)
      require request.isSome
      check request.get.kind == hrExecCommand
      check request.get.execLine.text == "bnext"

  test "the host takes an Insert mapping's command line once the count is typed":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    var seen: seq[string]
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      if r.kind == hrExecCommand:
        seen.add host.activeBuffer().getLine(0)
      r.kind == hrExecCommand
    require e.keyBindingRegistry.addRuntimeMapping(EditorMode.Insert, "K", "bnext") == ""
    require e.typeKeys("3ixK")
    check seen == @["xxx"]
