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

## The current directory can be removed under a running editor. `getCurrentDir`
## raises from then on, and `absolutePath` with it, even for an absolute path.

import std/[unittest, options, os, tempfiles]

import pkg/results

import ../src/moepkg/[editor, types, buffer, config, config_loader, modes, path_key]
import ../src/moepkg/[git_cache, handler, keybind_config, logger, lsp_service]
import ../src/moepkg/command_handlers/[editor_ops]
import vim_like_test_helper

template inRemovedDir(body: untyped) =
  let previous = getCurrentDir()
  let dir = createTempDir("moe-removed-", "")
  setCurrentDir(dir)
  try:
    removeDir(dir)
    body
  finally:
    setCurrentDir(previous)

proc newTestEditor(): Editor =
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  newEditor(config, newValidationResult())

proc typeKeys(e: Editor, spec: string) =
  for key in keysOf(spec):
    check e.handleKeyCombo(key)

suite "Current directory removed":
  setup:
    let
      # The editor follows symlinks in a directory, as macOS has in its own.
      root = expandFilename(createTempDir("moe-kept-", ""))
      file = root / "a.txt"
    writeFile(file, "one\ntwo\n")

  teardown:
    removeDir(root)

  test "the current directory is none, and an absolute name stays itself":
    inRemovedDir:
      check currentDir() == ""
      check absoluteName(file) == file
      check absoluteName("a.txt") == "a.txt"
      check pathKey(root / "x" / ".." / "a.txt") == file
    check absoluteName("a.txt") == getCurrentDir() / "a.txt"

  test "an editor, its logger and its config still start":
    inRemovedDir:
      check newTestEditor().loadFile(file).isOk
      discard initLogger(enabled = false)
      writeFile(root / "moerc.toml", "[Highlight]\nmatterGrammarFiles = []\n")
      check loadConfigFromToml(root / "moerc.toml").isOk
      check saveConfigToToml(newTestEditor().config, root / "saved.toml").isOk
      check pathToUri(file) == "file://" & file

  test "git is asked about an open file":
    let e = newTestEditor()
    require e.loadFile(file).isOk
    inRemovedDir:
      e.state.git.scheduleGitRefresh(e.activeBuffer)
      e.state.git.refreshGitBranch(e.activeBuffer)
      e.state.git.notifyGitRepositoryChanged(root)
      e.state.git.clearGitCache()

  test "an absolute directory opens in the filer":
    for command in ["e", "vs", "sp", "tabnew", "filer"]:
      checkpoint command
      let e = newTestEditor()
      require e.loadFile(file).isOk
      inRemovedDir:
        e.typeKeys(":" & command & " " & root & "<Enter>")
        check e.activeWindow.modeState.kind == mskFiler
        check e.activeWindow.modeState.filer.currentPath == root

  test "mode_switch filer leaves the filer already shown as it is":
    let e = newTestEditor()
    e.typeKeys(":filer " & root & "<Enter>")
    require e.activeWindow.modeState.kind == mskFiler
    let listing = e.activeBuffer
    check e.keyRouter.registry.addRuntimeMappingExpanded(
      EditorMode.Normal, "K", "mode_switch filer"
    ) == ""
    e.state.statusMessage = ""
    inRemovedDir:
      e.typeKeys("K")
      check e.state.statusMessage == ""
      check e.activeBuffer == listing

  test "a file tree opens on the directory of the file":
    let e = newTestEditor()
    require e.loadFile(file).isOk
    inRemovedDir:
      e.typeKeys(":filetree<Enter>")
      check e.activeWindow.modeState.fileTree.rootPath == root

  test "what needs the current directory says it is unknown":
    for command in [
      "filer", "filetree", "filetree .", "e .", "vs .", "sp .", "tabnew .", "pwd"
    ]:
      checkpoint command
      let e = newTestEditor()
      inRemovedDir:
        e.typeKeys(":" & command & "<Enter>")
        check e.windowManager.windows.len == 1
        check e.tabPages.len == 1
        check e.state.statusMessage == NoCurrentDir
        check e.state.mode == EditorMode.Normal

  test "a refused split leaves the focus on the file tree":
    for command in ["vs .", "sp .", "tabnew .", "filer ."]:
      checkpoint command
      let e = newTestEditor()
      require e.loadFile(file).isOk
      e.typeKeys(":filetree<Enter>")
      require e.state.mode == EditorMode.FileTree
      let windows = e.windowManager.windows.len
      inRemovedDir:
        e.typeKeys(":" & command & "<Enter>")
        check e.state.statusMessage == NoCurrentDir
        check e.state.mode == EditorMode.FileTree
        check e.windowManager.windows.len == windows
        check e.tabPages.len == 1

  test "a refused filer leaves the viewer open":
    for command in ["filer", "filer .", "e ."]:
      checkpoint command
      let e = newTestEditor()
      e.typeKeys(":log<Enter>")
      require e.activeWindow.modeState.kind == mskLogViewer
      inRemovedDir:
        e.typeKeys(":" & command & "<Enter>")
        check e.state.statusMessage == NoCurrentDir
        check e.activeWindow.modeState.kind == mskLogViewer

  test "a log is not saved without a directory to save it in":
    let e = newTestEditor()
    e.typeKeys(":log<Enter>")
    require e.activeWindow.modeState.kind == mskLogViewer
    inRemovedDir:
      check e.trySaveLogViewerBuffer().get.error == NoCurrentDir

  test "a relative path in a buffer without a name is completed and followed":
    let e = newTestEditor()
    inRemovedDir:
      e.typeKeys("i./x<C-n><Escape>gf")
      check e.state.statusMessage == NoCurrentDir
    check e.state.mode == EditorMode.Normal
    check e.activeBuffer.getLine(0) == "./x"
