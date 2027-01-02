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

## The mappings of one listing shown in Normal mode, ahead of Normal's, as Vim's
## `<buffer>` ones.

import
  std/[
    algorithm, unittest, json, monotimes, options, os, sequtils, strutils, tables,
    tempfiles,
  ]

when defined(posix):
  from std/posix import getuid

import pkg/[parsetoml, results]
from pkg/celina import rect

import
  ../src/moepkg/[
    buffer, buffer_listings, callhierarchy_viewer, config, config_loader, debug_viewer,
    diff_viewer, documentsymbol_viewer, editor, editor_buffers, editor_display,
    editor_frame, editor_navigation, editor_init, editor_redraw, handler, help_viewer,
    key_bindings, key_router, keybind_config, registers, status_line, macro_recording,
    message_log, modes, page_scroll, pending_input, types, viewer_mode, yank_highlight,
  ]
import ../src/moepkg/command_handlers/[handler_result, result_processor]
import ../src/moepkg/config_loader/keymapping
import ../src/moepkg/editor_callhierarchy {.all.}
import ../src/moepkg/lsp/protocol/types as lspTypes
from ../src/moepkg/command_handlers/editor_ops import
  toggleFileTree, focusFileTreeWindow
from ../src/moepkg/editor_window_layout import gutterWidth

proc press(e: Editor, keys: string) =
  for key in parseKeyString(keys):
    discard e.handleKeyCombo(key)

proc editorOnText(): Editor =
  let config = newEditorConfig()
  config.clipboard.enable = false
  result = newEditor(config, newValidationResult())
  discard result.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "one two")
  result.cursor = BufferPosition(line: 0, column: 0)

proc openHelp(e: Editor) =
  discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
  require e.activeWindow.showsListing
  require e.state.mode == EditorMode.Normal

proc showsHelp(e: Editor): bool =
  e.activeWindow.modeState.kind == mskHelp

proc showsBuffers(e: Editor): bool =
  e.activeWindow.modeState.kind == mskBufferManager

proc text(b: TextBuffer): seq[string] =
  for line in b.lines:
    result.add line

proc showsBookmarks(e: Editor): bool =
  e.activeWindow.modeState.kind == mskBookmarkManager

proc showsLog(e: Editor): bool =
  e.activeWindow.modeState.kind == mskLogViewer

template map(e: Editor, lhs, command: string, listing = mskNone) =
  ## A template, as a failed `check` in a proc does not fail the test.
  check e.keyRouter.registry.addRuntimeMapping(
    EditorMode.Normal, lhs, command, view = listing
  ) == ""

template mapKeys(e: Editor, lhs, keys: string, noremap: bool, listing = mskNone) =
  ## `q` alone would name the `:` command.
  check e.keyRouter.registry.addRuntimeMapping(
    EditorMode.Normal, lhs, keys, noremap, asKeys = true, view = listing
  ) == ""

suite "Keys of a listing in Normal mode":
  setup:
    let e = editorOnText()
    e.openHelp()

  test "a built-in key hides the Normal mode one, and the others are Normal's":
    e.press("j j")
    check e.cursor.line == 2
    e.press("q")
    check not e.showsHelp
    check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "a count before it does not reach Normal's key":
    e.press("3 q")
    check not e.showsHelp
    check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "a 0 in a count is not mapped":
    e.map("0", "viewer-quit", mskHelp)
    e.press("1 0 j")
    check e.showsHelp
    check e.cursor.line == 10
    e.press("0")
    check not e.showsHelp

  test "a 0 in a count is not mapped by Normal mode either":
    e.mapKeys("0", "j", noremap = true)
    e.press("1 0 j")
    check e.cursor.line == 10
    e.press("0")
    check e.cursor.line == 11

  test "it wins over a mapping of Normal mode":
    e.mapKeys("q", "j", noremap = true)
    e.press("q")
    check not e.showsHelp

  test "the user's mapping wins over it, until cleared":
    e.map("q", "move-down", mskHelp)
    e.press("3 q")
    check e.showsHelp
    check e.cursor.line == 3
    e.keyRouter.registry.clearViewMappings()
    e.press("q")
    check not e.showsHelp

  test "a listing's own noremap mapping reaches it":
    e.mapKeys("x", "q", noremap = true, listing = mskHelp)
    e.press("x")
    check not e.showsHelp

  test "a listing's own mapping to itself does not recur":
    e.mapKeys("q", "q j", noremap = false, listing = mskHelp)
    e.press("q")
    check not e.showsHelp

  test "a noremap mapping of Normal mode does not reach it":
    e.mapKeys("x", "q", noremap = true)
    e.press("x")
    check e.showsHelp
    # Normal's `q` waits for its register.
    e.press("Escape")

  test "a remap mapping of Normal mode reaches it":
    e.mapKeys("x", "q", noremap = false)
    e.press("x")
    check not e.showsHelp

  test "an operator takes Normal's motion":
    e.map("l", "viewer-quit", mskHelp)
    e.press("y l")
    check e.showsHelp
    check e.state.pendingInput.pendingOperator.isNone
    e.press("l")
    check not e.showsHelp

  test "the key after f is not mapped":
    e.press("f q")
    check e.showsHelp

  test "a command that takes a key waits for it":
    e.map("x", "mark-set", mskHelp)
    e.press("j x a g g")
    check e.cursor.line == 0
    e.press("' a")
    check e.cursor.line == 1

  test "a longer mapping holds the built-in key until the timeout":
    e.map("q j", "move-down", mskHelp)
    e.press("q")
    check e.showsHelp
    check e.keyMappingTimeoutMs > 0
    check e.handleKeyMappingTimeout()
    check not e.showsHelp

  test "a longer command mapping of Normal mode holds the built-in key":
    e.map("q q", "move-down")
    e.press("q")
    check e.showsHelp
    e.press("q")
    check e.showsHelp
    check e.cursor.line == 1
    e.press("2 q q")
    check e.cursor.line == 3
    e.press("q")
    check e.handleKeyMappingTimeout()
    check not e.showsHelp

  test "a mapping for a listing in another mode is an error":
    let registry = e.keyRouter.registry
    check registry.addRuntimeMapping(
      EditorMode.Visual, "x", "viewer-quit", view = mskHelp
    ) != ""
    check registry.addRuntimeMapping(
      EditorMode.Visual, "x", "j", asKeys = true, view = mskHelp
    ) != ""
    check registry.viewMappings[mskHelp].len == 0

  test "a config reload clears the listings' mappings":
    e.map("q", "move-down", mskHelp)
    var vr = newValidationResult()
    e.keyRouter.registry.reapplyKeyMappings(KeyMappingConfig(), vr)
    e.press("q")
    check not e.showsHelp

  test "Visual mode has Normal's keys only":
    e.map("l", "viewer-quit", mskHelp)
    e.press("v l")
    check e.showsHelp
    check e.state.mode == EditorMode.Visual

  test "a mapping of Ctrl-C is a key, not an interrupt":
    e.map("C-c", "viewer-quit", mskHelp)
    check e.keyRouter.startsMapping(EditorMode.Normal, CtrlC, mskHelp)
    check not e.keyRouter.startsMapping(EditorMode.Normal, CtrlC)
    e.press("C-c")
    check not e.showsHelp

suite "Keys of a listing while recording":
  setup:
    let e = editorOnText()
    e.press("q a")
    e.openHelp()

  test "q ends the recording, and closes the listing once it has":
    e.press("q")
    check e.showsHelp
    check not e.state.pendingInput.macroState.isRecording
    e.press("q")
    check not e.showsHelp

  test "another key that closes it leaves the recording on":
    e.map("x", "viewer-quit", mskHelp)
    e.press("x")
    check not e.showsHelp
    check e.state.pendingInput.macroState.isRecording

  test "q mapped to other keys closes the listing, as it cannot end the recording":
    e.mapKeys("q", "j", noremap = true)
    e.press("q")
    check not e.showsHelp
    check e.state.pendingInput.macroState.isRecording

  test "a listing's own noremap mapping reaches its q and leaves the recording on":
    e.mapKeys("x", "q", noremap = true, listing = mskHelp)
    e.press("x")
    check not e.showsHelp
    check e.state.pendingInput.macroState.isRecording

  test "q that starts a longer command mapping closes it at the timeout":
    e.map("q q", "move-down")
    e.press("q")
    check e.handleKeyMappingTimeout()
    check not e.showsHelp
    check e.state.pendingInput.macroState.isRecording

  test "a register's q closes the listing and leaves the recording on":
    e.state.pendingInput.macroState.registers['b'] = @["j", "q"]
    e.press("@ b")
    check not e.showsHelp
    check e.state.pendingInput.macroState.isRecording

  test "the LSP goto keys say a listing has none, not that the server lacks it":
    e.lsp.enabled = true
    for keys in ["g d", "g r", "g y", "g i"]:
      e.state.statusMessage = ""
      e.press(keys)
      checkpoint keys
      check e.state.statusMessage == "Not available in a listing"
      check e.showsHelp

suite "viewer-quit":
  test "it fails in a window with no viewer":
    let e = editorOnText()
    e.map("x", "viewer-quit")
    e.press("x")
    check e.state.statusMessage == "Not in a viewer"
    check e.windowManager.windows.len == 1

  test "it closes a viewer that is a mode of its own":
    let e = editorOnText()
    check e.keyRouter.registry.addRuntimeMapping(EditorMode.Config, "x", "viewer-quit") ==
      ""
    discard e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer)
    require e.state.mode == EditorMode.Config
    e.press("x")
    check e.state.mode == EditorMode.Normal
    check not e.activeWindow.showsListing

  test "a listing's keys do nothing in a file's window":
    let e = editorOnText()
    e.map("l", "viewer-quit", mskHelp)
    e.press("l")
    check e.cursor.column == 1

suite "The Filer in Normal mode":
  setup:
    let
      dir = createTempDir("moe_view_keys_filer", "")
      e = editorOnText()
      file {.used.} = e.activeBuffer
    createDir(dir / "sub")
    writeFile(dir / "sub" / "inner.txt", "inner")
    for name in [".hidden", "alpha.txt", "beta.nim", "gamma.txt"]:
      writeFile(dir / name, name)
    discard e.processResult(
      HandlerResult(kind: hrEnterFiler, enterFilerPath: some(dir)), e.activeBuffer
    )
    let
      win = e.activeWindow
      listing {.used.} = e.activeBuffer
    require win.modeState.kind == mskFiler
    require e.state.mode == EditorMode.Normal
    require listing.text ==
      @["../", "sub/", ".hidden", "alpha.txt", "beta.nim", "gamma.txt"]

  teardown:
    removeDir(dir)

  test "Normal's keys move with a count, search, select and yank":
    e.press("3 j $")
    check e.cursor == BufferPosition(line: 3, column: 8)
    e.press("0 V j y")
    check e.state.registers.getNoNamedRegister().getLines == @["alpha.txt", "beta.nim"]
    e.press("g g / t x t Enter")
    check e.cursor == BufferPosition(line: 3, column: 6)
    e.press("n")
    check e.cursor.line == 5
    e.press("N")
    check e.cursor.line == 3
    e.press("C-o")
    check e.cursor.line == 5
    for keys in ["d d", "x", "p", "a"]:
      e.press(keys)
      check e.state.mode == EditorMode.Normal
    check listing.len == 6

  test "the status line names it FILER and the directory":
    check e.statusModeLabel == "FILER"
    check win.windowName.endsWith(dir.extractFilename & "/")
    e.press("V")
    check e.statusModeLabel == "VISUAL LINE"
    check win.windowName.endsWith(dir.extractFilename & "/")

  test "Enter, l and g f open the file under the cursor":
    for keys in ["Enter", "l", "g f"]:
      checkpoint keys
      discard e.processResult(
        HandlerResult(kind: hrEnterFiler, enterFilerPath: some(dir)), e.activeBuffer
      )
      e.press("g g 4 j " & keys)
      check e.activeWindow.modeState.kind == mskNone
      check e.activeBuffer.fullPathString == dir / "beta.nim"
      check e.state.mode == EditorMode.Normal

  test "Enter, l and g f list the directory under the cursor, and go back up to it":
    for keys in ["Enter", "l", "g f"]:
      checkpoint keys
      e.press("g g j " & keys)
      check e.activeBuffer.text == @["../", "inner.txt"]
      check e.cursor == BufferPosition(line: 0, column: 0)
      e.press(keys)
      check e.activeBuffer.text[3] == "alpha.txt"
      check e.cursor == BufferPosition(line: 1, column: 0)

  test "going up scrolls to the directory left":
    for i in 10 .. 99:
      createDir(dir / "d" & $i)
    e.press(". . / d 9 0 Enter Enter")
    check e.activeBuffer.text == @["../"]
    e.press("Enter")
    check e.activeBuffer.getLine(e.cursor.line) == "d90/"
    check e.cursor.line in
      win.viewport.topLine ..< win.viewport.topLine + win.viewport.height

  test "going up from a hidden directory not listed starts at the top":
    createDir(dir / ".git")
    e.press(". . / g i t Enter Enter")
    check win.modeState.filer.currentPath == dir / ".git"
    e.press(". Enter")
    check win.modeState.filer.currentPath == dir
    check e.cursor == BufferPosition(line: 0, column: 0)

  test "a directory gone since fails and keeps the listing":
    removeDir(dir / "sub")
    e.press("j Enter")
    check e.state.statusMessage == "Not a directory: " & dir / "sub"
    check e.activeBuffer == listing

  test "v and h open the file in a split, and refuse a directory":
    for keys in ["v", "h"]:
      checkpoint keys
      e.press("g g j " & keys)
      check e.state.statusMessage == "Only a file opens in a split"
      check e.activeBuffer == listing
    e.press("2 j v")
    check e.windowManager.windows.len == 2
    check e.activeBuffer.fullPathString == dir / "alpha.txt"

  test ". hides the hidden files, the cursor staying on its entry":
    e.press("4 j $ .")
    check listing.text == @["../", "sub/", "alpha.txt", "beta.nim", "gamma.txt"]
    check e.cursor == BufferPosition(line: 3, column: 7)
    e.press(".")
    check listing.len == 6
    check e.cursor.line == 4
    e.press("g g 2 j .")
    # The entry after the one hidden.
    check listing.getLine(e.cursor.line) == "alpha.txt"

  test "D deletes the entry under the cursor, and never the parent":
    e.press("D")
    check e.state.statusMessage == "Cannot delete the parent directory"
    check dirExists(dir)
    e.press("3 j D")
    check not fileExists(dir / "alpha.txt")
    check listing.text == @["../", "sub/", ".hidden", "beta.nim", "gamma.txt"]
    check listing.getLine(e.cursor.line) == "beta.nim"
    # The rows still stand for their own files.
    e.press("j Enter")
    check e.activeBuffer.fullPathString == dir / "gamma.txt"

  test "D on a file gone since fails":
    removeFile(dir / "alpha.txt")
    e.press("3 j")
    createDir(dir / "alpha.txt")
    e.press("D")
    check e.state.statusMessage.startsWith("Delete failed: ")
    check dirExists(dir / "alpha.txt")

  test "messages show a name with a line break on one line":
    e.config.notification.popupNotifications = false
    writeFile(dir / "a\nb", "")
    e.press(". .")
    let row = listing.text.find("a b")
    check row > 0
    e.press("g g " & $row & " j D")
    check not fileExists(dir / "a\nb")
    check e.state.statusMessage == "Deleted: " & dir / "a b"

  test "D on a selection deletes nothing":
    e.press("3 j V j D")
    check fileExists(dir / "alpha.txt")
    check fileExists(dir / "beta.nim")

  test "an operator takes its own motion, not the listing's key":
    e.press("3 j y l")
    check e.state.registers.getNoNamedRegister().getLines == @["a"]
    check e.activeBuffer == listing

  test "i shows the details of the entry":
    e.press("3 j i")
    check e.state.statusMessage.startsWith("alpha.txt [File] 9 B")
    check e.state.mode == EditorMode.Normal

  test "its keys take no count":
    for (keys, message) in {
      "2 Enter": "A select count is not supported",
      "2 v": "A split count is not supported",
      "2 h": "A split count is not supported",
      "2 i": "An information count is not supported",
      "2 .": "A toggle count is not supported",
      "2 D": "A delete count is not supported",
      "2 g f": "A select count is not supported",
    }:
      checkpoint keys
      e.press("g g 3 j " & keys)
      check e.state.statusMessage == message
      check e.activeBuffer == listing
      check listing.len == 6

  test "on a closed fold its keys act on the row shown for it":
    e.press("3 j V j z f j k Enter")
    check e.activeBuffer.fullPathString == dir / "alpha.txt"

  test "with the cursor scrolled out of view its keys only go back to it":
    for i in 0 ..< 60:
      writeFile(dir / "many" & align($i, 2, '0'), "")
    discard e.processResult(
      HandlerResult(kind: hrEnterFiler, enterFilerPath: some(dir)), e.activeBuffer
    )
    e.config.standard.mouse = true
    e.config.standard.mouseScrollMovesCursor = false
    let many = e.activeBuffer
    win.viewport.width = 80
    win.viewport.height = 10
    e.press("g g j")
    for keys in ["D", "Enter", "l", "v", "h", "i", "g f"]:
      checkpoint keys
      e.state.statusMessage = ""
      discard e.handleScrollInput(initScrollInput(1, 10, 20))
      require win.viewport.topLine == 20
      require e.cursor.line == 1
      e.press(keys)
      check e.state.statusMessage == "The cursor was out of view"
      check e.activeBuffer == many
      check dirExists(dir / "sub")
      check e.cursor.line == 1
      check win.viewport.topLine <= 1
    # In view again, and after a move that brings it there.
    e.press("D")
    check not dirExists(dir / "sub")
    discard e.handleScrollInput(initScrollInput(1, 10, 20))
    e.press("j D")
    check not fileExists(dir / "alpha.txt")
    # The keys of no row run from anywhere.
    discard e.handleScrollInput(initScrollInput(1, 10, 20))
    e.press(".")
    check not many.text.contains(".hidden")

  test "its keys run on a name the wheel left only partly in view":
    for i in 0 ..< 60:
      writeFile(dir / "many" & align($i, 2, '0'), "")
    let name = "many30" & repeat('x', 60)
    writeFile(dir / name, "")
    discard e.processResult(
      HandlerResult(kind: hrEnterFiler, enterFilerPath: some(dir)), e.activeBuffer
    )
    e.config.standard.mouse = true
    e.config.standard.mouseScrollMovesCursor = false
    e.state.lineWrap = true
    win.viewport.width = 50
    win.viewport.height = 10
    let line =
      toSeq(0 ..< e.activeBuffer.len).filterIt(name in e.activeBuffer.getLine(it))[0]
    # Line by line, so that the name ends up at the bottom.
    e.press("g g" & " j".repeat(line))
    require e.cursor == BufferPosition(line: line, column: 0)
    let top = win.viewport.topLine
    require top > 0
    discard e.handleScrollInput(initScrollInput(1, 10, -1))
    require win.viewport.topLine == top - 1
    e.press("Enter")
    check e.state.statusMessage != "The cursor was out of view"
    check e.activeBuffer.fullPathString == dir / name

  test "a split after the wheel left the cursor out of view keeps its keys from acting":
    for i in 0 ..< 60:
      writeFile(dir / "many" & align($i, 2, '0'), "")
    discard e.processResult(
      HandlerResult(kind: hrEnterFiler, enterFilerPath: some(dir)), e.activeBuffer
    )
    e.config.standard.mouse = true
    e.config.standard.mouseScrollMovesCursor = false
    win.viewport.width = 80
    win.viewport.height = 20
    e.press("g g j")
    discard e.handleScrollInput(initScrollInput(1, 10, 30))
    require win.viewport.topLine == 30
    e.press("C-w s D")
    require e.windowManager.windows.len == 2
    check e.state.statusMessage == "The cursor was out of view"
    check dirExists(dir / "sub")

  test "its keys run in a window a split just made smaller":
    for i in 0 ..< 60:
      writeFile(dir / "many" & align($i, 2, '0'), "")
    discard e.processResult(
      HandlerResult(kind: hrEnterFiler, enterFilerPath: some(dir)), e.activeBuffer
    )
    win.viewport.width = 80
    win.viewport.height = 20
    e.press("g g 1 6 j")
    require win.viewport.topLine == 0
    let name = e.activeBuffer.getLine(16)
    e.press("C-w s")
    require e.windowManager.windows.len == 2
    e.press("Enter")
    check e.state.statusMessage != "The cursor was out of view"
    check e.activeBuffer.fullPathString == dir / name

  test ":bd closes it and goes back to the file":
    e.press(": b d Enter")
    check e.activeWindow.modeState.kind == mskNone
    check e.activeBuffer != listing
    check e.windowManager.windows.len == 1

  test "q and Escape do not close it, and viewer-quit does":
    e.press("Escape")
    check e.activeBuffer == listing
    e.press("q a q")
    check e.activeBuffer == listing
    e.map("x", "viewer-quit", mskFiler)
    e.press("x")
    check e.activeBuffer == file

  test "its commands fail elsewhere":
    e.map("x", "viewer-quit", mskFiler)
    e.press("x")
    for command in [
      "filer-select", "filer-vsplit", "filer-hsplit", "filer-info",
      "filer-toggle-hidden", "filer-delete",
    ]:
      checkpoint command
      e.state.statusMessage = ""
      e.map("K", command)
      e.press("K")
      check e.state.statusMessage == "Not in the filer"

  test "a split copy lists and deletes on its own":
    check e.splitViewer(vpVSplit).isOk
    let copy = e.activeWindow
    e.press("j Enter")
    check copy.buffer.text == @["../", "inner.txt"]
    check win.buffer == listing
    check listing.len == 6

  test "mode_switch filer opens it from Normal and from Insert":
    e.map("x", "viewer-quit", mskFiler)
    e.press("x")
    check e.keyRouter.registry.addRuntimeMappingExpanded(
      EditorMode.Normal, "K", "mode_switch filer"
    ) == ""
    e.press("K")
    check e.activeWindow.modeState.kind == mskFiler
    e.press("x")
    check e.keyRouter.registry.addRuntimeMappingExpanded(
      EditorMode.Insert, "K", "mode_switch filer"
    ) == ""
    e.press("i K")
    check e.activeWindow.modeState.kind == mskFiler
    check e.state.mode == EditorMode.Normal

  test "mode_switch filer leaves the filer already shown as it is":
    for mode in [EditorMode.Normal, EditorMode.VisualLine]:
      check e.keyRouter.registry.addRuntimeMappingExpanded(
        mode, "K", "mode_switch filer"
      ) == ""
    e.press("j Enter")
    let inner = e.activeBuffer
    require inner.text == @["../", "inner.txt"]
    for keys in ["K", "V K"]:
      checkpoint keys
      e.press("g g j " & keys)
      check e.activeBuffer == inner
      check e.cursor.line == 1
      check e.state.mode == EditorMode.Normal
    # The command opens it anew.
    e.map("K", "filer-open")
    e.press("K")
    check e.activeWindow.modeState.kind == mskFiler
    check e.activeBuffer != inner

suite "The help in Normal mode":
  setup:
    let e = editorOnText()
    e.openHelp()

  test "} and { go by section, with a count, to the first column":
    let
      help = e.activeWindow.modeState.help
      second = help.nextSection(0, 1)
      third = help.nextSection(0, 2)
    e.press("l l }")
    check e.cursor == BufferPosition(line: second, column: 0)
    e.press("}")
    check e.cursor.line == third
    e.press("2 {")
    check e.cursor.line == 0
    e.press("{")
    check e.cursor.line == 0
    e.press("G }")
    check e.cursor.line == e.activeBuffer.len - 1

  test "} and { with no section left fail and stop a register":
    let last = e.activeWindow.modeState.help.nextSection(0, int.high)
    e.state.pendingInput.macroState.registers['a'] = @["}", "j"]
    e.state.pendingInput.macroState.registers['b'] = @["{", "j"]
    e.press("{")
    check e.state.statusMessage == "No previous section"
    e.press("@ b")
    check e.cursor.line == 0
    e.cursor = BufferPosition(line: last, column: 0)
    e.press("}")
    check e.state.statusMessage == "No next section"
    e.press("@ a")
    check e.cursor.line == last

  test "a section move is a jump":
    e.press("j } C-o")
    check e.cursor.line == 1
    check e.showsHelp

  test "in Visual mode and after an operator } is the paragraph's":
    e.press("v }")
    check e.state.mode == EditorMode.Visual
    check e.cursor.line == 1
    e.press("Escape g g y }")
    check e.showsHelp
    check e.cursor.line == 0

  test "Normal's keys move, select and yank":
    e.press("w")
    check e.cursor.column > 0
    e.press("G")
    check e.cursor.line == e.activeBuffer.len - 1
    e.press("g g V j y")
    check e.showsHelp
    check e.state.mode == EditorMode.Normal
    check e.state.registers.getNoNamedRegister().getLines.len == 2

  test "nothing changes the text":
    let before = e.activeBuffer.contentVersion
    for keys in ["d d", "x", "i", "R", "p", "u", "o", "J", "> >", "r x", "~", "."]:
      checkpoint keys
      e.press(keys)
      check e.state.mode == EditorMode.Normal
      check e.activeBuffer.contentVersion == before
    check e.showsHelp

  test "a search moves the cursor, and n goes on":
    e.press("/")
    for c in "mode":
      discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: $c))
    e.press("Enter")
    let first = e.cursor
    check first.line > 0
    e.press("n")
    check e.cursor != first
    check e.showsHelp
    e.press("Escape")
    check not e.state.input.search.hlsearchTempDisabled
    e.press("Escape")
    check e.state.input.search.hlsearchTempDisabled
    check e.showsHelp

  test "the status line names it HELP, and Visual mode in it VISUAL":
    check e.statusModeLabel == "HELP"
    e.press("v")
    check e.statusModeLabel == "VISUAL"
    e.press("Escape")
    check e.statusModeLabel == "HELP"
    check e.activeWindow.windowName == "[HELP]"

  test "a frame of it is not that of a file in Normal mode":
    let key = e.frameKey
    e.press("q")
    check e.frameKey.windows.len < key.windows.len
    check key.windows.anyIt(it.view == mskHelp.ord)

  test "the section commands fail outside it":
    e.press("q")
    e.map("x", "help-section-next")
    e.press("x")
    check e.state.statusMessage == "Not in the help"

suite "The log viewer in Normal mode":
  setup:
    clearMessageLog()
    for i in 0 .. 3:
      addMessageLog("entry " & $i & " of the log")
    let e = editorOnText()
    let first = e.activeBuffer
    discard e.processResult(HandlerResult(kind: hrEnterLogViewer), first)
    require e.showsLog
    require e.state.mode == EditorMode.Normal

  test "Normal's keys move with a count, select and yank":
    e.press("2 j w")
    check e.cursor.line == 2
    check e.cursor.column > 0
    e.press("0 V k y")
    check e.showsLog
    check e.state.mode == EditorMode.Normal
    check e.state.registers.getNoNamedRegister().getLines.len == 2

  test "nothing changes the text":
    let before = e.activeBuffer.contentVersion
    for keys in ["d d", "x", "i", "R", "p", "u", "o", "J"]:
      checkpoint keys
      e.press(keys)
      check e.state.mode == EditorMode.Normal
      check e.activeBuffer.contentVersion == before
    check e.showsLog

  test "Ctrl-n, Ctrl-p and Ctrl-h move as j, k and Backspace":
    e.press("C-n C-n")
    check e.cursor.line == 2
    e.press("C-p")
    check e.cursor == BufferPosition(line: 1, column: 0)
    e.press("C-h")
    check e.cursor == BufferPosition(line: 0, column: e.activeBuffer.getLineLen(0) - 1)

  test "r reads the log again in the same buffer, the cursor kept":
    let
      listing = e.activeBuffer
      lines = listing.len
    e.press("2 j")
    addMessageLog("one more")
    e.press("r")
    check e.state.statusMessage == "Log refreshed"
    check e.activeBuffer == listing
    check listing.len == lines + 1
    check e.cursor.line == 2

  test "r on a log grown shorter leaves the cursor on a character of it":
    e.press("G $")
    clearMessageLog()
    addMessageLog("x")
    e.press("r")
    check e.cursor.line == e.activeBuffer.len - 1
    check e.cursor.column < e.activeBuffer.getLineLen(e.cursor.line)

  test "r is Visual mode's and an operator's own":
    let shown = e.activeBuffer.len
    addMessageLog("one more")
    e.press("v r x")
    check e.activeBuffer.len == shown
    check e.showsLog

  test "q closes it, to the file":
    e.press("q")
    check not e.showsLog
    check e.activeBuffer == first

  test "the status line names it LOG, and Visual mode in it VISUAL":
    check e.statusModeLabel == "LOG"
    e.press("v")
    check e.statusModeLabel == "VISUAL"
    e.press("Escape")
    check e.statusModeLabel == "LOG"

  test "log-refresh fails outside it":
    e.press("q")
    e.map("x", "log-refresh")
    let beeps = e.state.beepCount
    e.press("x")
    check e.state.statusMessage == "Not in the log viewer"
    check e.state.beepCount > beeps
    check first.getLine(0) == "one two"

suite "The buffer manager in Normal mode":
  setup:
    let e = editorOnText()
    let first = e.activeBuffer
    for name in ["/dir/alpha.nim", "/dir/beta.nim", "/dir/gamma.nim"]:
      let buffer = newTextBuffer("text of " & name)
      buffer.takeName(name)
      e.addBuffer(buffer)
    let buffers {.used.} = e.buffers
    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), first)
    require e.showsBuffers
    require e.state.mode == EditorMode.Normal
    require e.activeBuffer.len == 4

  proc search(e: Editor, prompt, pattern: string) =
    e.press(prompt)
    for c in pattern:
      discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: $c))
    e.press("Enter")

  test "it starts on the current buffer":
    e.press("j Enter")
    require e.activeBuffer == buffers[1]
    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer)
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "Normal's keys move with a count, select and yank":
    e.press("2 j w")
    check e.cursor.line == 2
    check e.cursor.column > 0
    e.press("$ y b")
    check e.showsBuffers
    e.press("0 V k y")
    check e.state.mode == EditorMode.Normal
    check e.state.registers.getNoNamedRegister().getLines.len == 2
    check e.showsBuffers

  test "nothing changes the text":
    let before = e.activeBuffer.contentVersion
    for keys in ["d d", "x", "i", "R", "p", "u", "J", "> >", "d D"]:
      checkpoint keys
      e.press(keys)
      check e.state.mode == EditorMode.Normal
      check e.activeBuffer.contentVersion == before
    check e.showsBuffers
    check e.buffers.len == 4

  test "Enter and o show the buffer under the cursor":
    for key in ["Enter", "o"]:
      checkpoint key
      e.press("g g 2 j w " & key)
      check not e.showsBuffers
      check e.activeBuffer == buffers[2]
      discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer)

  test "Enter ends the f and t highlight":
    for find in ["f", "t"]:
      checkpoint find
      e.press("g g j 0 " & find & " a")
      require e.showsBuffers
      require e.state.ui.findCharMatches.len > 0
      e.press("Enter")
      check e.activeBuffer == buffers[1]
      check e.state.ui.findCharMatches.len == 0
      discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer)

  test "D deletes the buffer under the cursor, which stays on the row":
    let listing = e.activeBuffer
    e.press("j D")
    check buffers[1] notin e.buffers
    check e.activeBuffer == listing
    check listing.len == 3
    check e.cursor.line == 1
    e.press("G D")
    check buffers[3] notin e.buffers
    check e.cursor.line == listing.len - 1
    check e.cursor.column <= max(0, listing.getLineLen(e.cursor.line) - 1)

  test "on a closed fold the keys take the row shown for it":
    for key in ["o", "D"]:
      checkpoint key
      e.press("g g j V j z f z o g g 2 j z c")
      require e.activeBuffer.foldState.getCollapsedFoldAt(2).isSome
      require e.cursor.line == 2
      e.press(key)
      if key == "o":
        check e.activeBuffer == buffers[1]
        discard e.processResult(HandlerResult(kind: hrEnterBufferManager), first)
      else:
        check buffers[1] notin e.buffers
        check buffers[2] in e.buffers

  test "in Visual mode the keys are Visual's own":
    e.press("j v o Enter")
    check e.showsBuffers
    check e.state.mode == EditorMode.Visual
    e.press("Escape")
    check e.showsBuffers
    check e.state.mode == EditorMode.Normal

  test "rows that go end Visual mode, and a new mark does not":
    e.press("j v")
    check buffers[3].insertText(BufferPosition(line: 0, column: 0), "x").isOk
    e.syncBufferListings()
    check e.state.mode == EditorMode.Visual
    check e.closeBuffer(buffers[1].id).isOk
    e.syncBufferListings()
    check e.showsBuffers
    check e.state.mode == EditorMode.Normal

  test "a selection follows its rows when others go":
    e.press("g g 2 j V j")
    check e.closeBuffer(buffers[1].id).isOk
    e.syncBufferListings()
    check e.state.mode == EditorMode.VisualLine
    check e.activeWindow.visualAnchor.line == 1
    check e.cursor.line == 2
    e.press("y")
    check e.state.registers.getNoNamedRegister().getLines ==
      @[e.activeBuffer[1], e.activeBuffer[2]]

  test "a selection that loses a row between its ends ends":
    e.press("g g j V 2 j")
    check e.closeBuffer(buffers[2].id).isOk
    e.syncBufferListings()
    check e.state.mode == EditorMode.Normal
    check e.cursor.line == 2

  test "a search being typed goes back to the row it began on":
    for gone in [1, 3]:
      checkpoint $gone
      e.press("G /")
      check e.closeBuffer(buffers[gone].id).isOk
      e.syncBufferListings()
      e.press("Escape")
      check e.cursor.line == e.activeBuffer.len - 1

  test "a search typed from Visual ends the selection only for its own rows":
    proc typeSearch(e: Editor, pattern: string) =
      e.press("/")
      for c in pattern:
        discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: $c))

    # The row that goes is between the selection and the match shown.
    e.press("g g V j")
    e.typeSearch("gamma")
    require e.cursor.line == 3
    check e.closeBuffer(buffers[2].id).isOk
    e.syncBufferListings()
    check e.state.mode == EditorMode.VisualLine
    e.press("Escape")
    check e.state.mode == EditorMode.VisualLine
    check e.activeWindow.visualAnchor.line == 0
    check e.cursor.line == 1
    e.press("Escape")

    # The row that goes is in the selection, but not up to the match shown.
    e.addBuffer(newTextBuffer("last"))
    e.syncBufferListings()
    e.press("G V g g")
    e.typeSearch("gamma")
    require e.cursor.line == 2
    check e.closeBuffer(buffers[1].id).isOk
    e.syncBufferListings()
    check e.state.mode == EditorMode.Normal
    check e.cursor.line == 1
    check e.activeBuffer.lastVisual.get.start.line == 2
    check e.activeBuffer.lastVisual.get.cursor.line == 0
    e.press("Escape")
    check e.cursor.line == 0

  test "a search typed from Visual goes back past the end of its row":
    e.press("G v $")
    let column = e.cursor.column
    check column == e.activeBuffer.getLineLen(e.cursor.line)
    e.press("/")
    check e.closeBuffer(buffers[1].id).isOk
    e.syncBufferListings()
    e.press("Escape")
    check e.state.mode == EditorMode.Visual
    check e.cursor == BufferPosition(line: e.activeBuffer.len - 1, column: column)

  test "rows that go end a smooth scroll where it was going":
    for i in 0 ..< 60:
      e.addBuffer(newTextBuffer("more" & $i))
    e.syncBufferListings()
    let viewport = e.activeWindow.viewport
    e.press("g g C-d")
    e.state.windowDisplay.scrollAnimation.finishPageScroll()
    e.press("C-d")
    require e.state.windowDisplay.scrollAnimation.active
    let
      top = e.state.windowDisplay.scrollAnimation.target.line
      line = e.state.windowDisplay.scrollAnimation.cursor.line
    require viewport.topLine > 0 and viewport.topLine < top
    check e.closeBuffer(buffers[1].id).isOk
    e.syncBufferListings()
    check not e.state.windowDisplay.scrollAnimation.active
    check not viewport.detachedFromCursor
    check viewport.topLine == top - 1
    check e.cursor.line == line - 1

  test "a new mark lets a smooth scroll go on":
    for i in 0 ..< 60:
      e.addBuffer(newTextBuffer("more" & $i))
    e.syncBufferListings()
    let viewport = e.activeWindow.viewport
    e.press("g g C-d")
    require e.state.windowDisplay.scrollAnimation.active
    let top = viewport.topLine
    check buffers[1].insertText(BufferPosition(line: 0, column: 0), "x").isOk
    e.syncBufferListings()
    check e.state.windowDisplay.scrollAnimation.active
    check viewport.topLine == top
    check viewport.detachedFromCursor
    e.state.windowDisplay.scrollAnimation.finishPageScroll()
    check viewport.topLine > top

  test "rows that go end a command waiting for keys, and a new mark does not":
    for keys in ["y", "v i", "5"]:
      checkpoint keys
      let gone = newTextBuffer("gone")
      e.addBuffer(gone)
      let last = newTextBuffer("last")
      e.addBuffer(last)
      e.syncBufferListings()
      e.press("G " & keys)
      let mode = e.state.mode
      require e.state.pendingInput.isActive(e.keyRouter.registry)
      check last.insertText(BufferPosition(line: 0, column: 0), "x").isOk
      e.syncBufferListings()
      check e.state.pendingInput.isActive(e.keyRouter.registry)
      check e.closeBuffer(gone.id).isOk
      e.syncBufferListings()
      check not e.state.pendingInput.isActive(e.keyRouter.registry)
      # The row selected is still there.
      check e.state.mode == mode
      check e.cursor.line == e.activeBuffer.len - 1
      if mode == EditorMode.Visual:
        e.press("Escape")
      e.press("k")
      check e.cursor.line == e.activeBuffer.len - 2

  test "rows that go end a drag, begun or only pressed":
    e.config.standard.mouse = true
    e.state.showTabLine = false
    e.activeWindow.viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    for dragged in [false, true]:
      checkpoint $dragged
      let gone = newTextBuffer("gone")
      e.addBuffer(gone)
      e.addBuffer(newTextBuffer("last"))
      e.syncBufferListings()
      let
        x = e.activeWindow.viewport.x + e.gutterWidth(e.activeWindow)
        y = e.activeWindow.viewport.y
        row = e.activeBuffer.len - 1
      check e.handlePointerInput(initPointerInput(y + row, x))
      require e.cursor.line == row
      if dragged:
        check e.handlePointerInput(initPointerInput(y + row, x + 2, action = paDrag))
        require e.state.mode == EditorMode.Visual
      check e.closeBuffer(gone.id).isOk
      e.syncBufferListings()
      check not e.handlePointerInput(initPointerInput(y, x, action = paDrag))
      check e.cursor.line == row - 1
      if dragged:
        # What it selected stays, on its row.
        check e.state.mode == EditorMode.Visual
        check e.activeWindow.visualAnchor.line == row - 1
        e.press("Escape")
      check e.state.mode == EditorMode.Normal

  test "a row added at the end leaves Visual mode and a command waiting for keys":
    e.press("j V j")
    e.addBuffer(newTextBuffer("added"))
    e.syncBufferListings()
    check e.activeBuffer.len == 5
    check e.state.mode == EditorMode.VisualLine
    check e.cursor.line == 2
    e.press("Escape")
    for keys in ["y", "v i", "5"]:
      checkpoint keys
      e.press("g g " & keys)
      let mode = e.state.mode
      e.addBuffer(newTextBuffer("added"))
      e.syncBufferListings()
      check e.state.pendingInput.isActive(e.keyRouter.registry)
      check e.state.mode == mode
      e.press("Escape")
      if e.state.mode != EditorMode.Normal:
        e.press("Escape")
      require e.showsBuffers

  test "a row added at the end leaves a drag":
    e.config.standard.mouse = true
    e.state.showTabLine = false
    e.activeWindow.viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    let
      x = e.activeWindow.viewport.x + e.gutterWidth(e.activeWindow)
      y = e.activeWindow.viewport.y
    check e.handlePointerInput(initPointerInput(y + 1, x))
    e.addBuffer(newTextBuffer("added"))
    e.syncBufferListings()
    check e.handlePointerInput(initPointerInput(y + 2, x, action = paDrag))
    check e.state.mode == EditorMode.Visual
    check e.cursor.line == 2

  test "a click on the marks is on the row's name":
    e.config.standard.mouse = true
    e.state.showTabLine = false
    require e.gutterWidth(e.activeWindow) > 0
    let vp = e.activeWindow.viewport
    check e.handlePointerInput(initPointerInput(vp.y + 2, vp.x))
    check e.cursor == BufferPosition(line: 2, column: 0)

  test "a search finds the names, not the numbers, and is a jump":
    let jumps = e.state.jumpList.list.len
    e.search("/", "gamma")
    check e.cursor == BufferPosition(line: 3, column: "/dir/".len)
    check e.state.jumpList.list.len == jumps + 1
    e.search("?", "^/dir/b")
    check e.cursor == BufferPosition(line: 2, column: 0)
    e.press("g g")
    e.search("/", $buffers[3].id.int & ":")
    check e.cursor.line == 0
    check e.showsBuffers

  test "q and Escape close it, to the file":
    for key in ["q", "Escape"]:
      checkpoint key
      e.press("j " & key)
      check not e.showsBuffers
      check e.activeBuffer == first
      check e.state.mode == EditorMode.Normal
      discard e.processResult(HandlerResult(kind: hrEnterBufferManager), first)

  test "Escape after an operator only cancels it":
    e.press("d Escape")
    check e.showsBuffers

  test "Escape after a count or a register only cancels it":
    for keys in ["5", "\" a", "\" a 5"]:
      checkpoint keys
      e.press("g g " & keys & " Escape")
      check e.showsBuffers
      check not e.state.pendingInput.isActive(e.keyRouter.registry)
      e.press("j")
      check e.cursor.line == 1
    e.press("Escape")
    check not e.showsBuffers

  test "the user's mapping of Escape runs after a count":
    e.map("Escape", "viewer-quit", mskBufferManager)
    e.press("5 Escape")
    check not e.showsBuffers

  test "Enter and o refuse a count":
    for key in ["Enter", "o"]:
      e.state.statusMessage = ""
      e.press("3 " & key)
      check e.state.statusMessage == "A select count is not supported"
      check e.showsBuffers

  test "opened again from the FileTree sidebar, it stays as it is":
    let
      win = e.activeWindow
      listing = e.activeBuffer
    e.press("2 j")
    e.toggleFileTree(none(string), e.activeBuffer)
    require e.focusFileTreeWindow()
    require e.activeWindow != win
    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer)
    check e.activeWindow == win
    check e.activeBuffer == listing
    check e.cursor.line == 2

  test "D refuses a count":
    e.press("j 3 D")
    check e.state.statusMessage == "A delete count is not supported"
    check e.buffers.len == 4
    e.press("D")
    check e.buffers.len == 3

  test "the status line names it BUFFERS, and Visual mode in it VISUAL":
    check e.statusModeLabel == "BUFFERS"
    e.press("v")
    check e.statusModeLabel == "VISUAL"

  test "its commands fail outside it":
    e.press("q")
    e.map("x", "buffer-manager-delete")
    e.map("X", "buffer-manager-select")
    for key in ["x", "X"]:
      e.state.statusMessage = ""
      e.press(key)
      check e.state.statusMessage == "Not in the buffer manager"
    check e.buffers.len == 4
    check first.getLine(0) == "one two"

suite "The bookmark manager in Normal mode":
  setup:
    let e = editorOnText()
    let first = e.activeBuffer
    first.takeName("/dir/first.nim")
    let second = newTextBuffer("alpha\nbeta\ngamma\ndelta")
    second.takeName("/dir/second.nim")
    e.addBuffer(second)
    first.toggleBookmark(0)
    for line in 1 .. 3:
      second.toggleBookmark(line)
    discard e.processResult(HandlerResult(kind: hrEnterBookmarkManager), first)
    require e.showsBookmarks
    require e.state.mode == EditorMode.Normal
    require e.activeBuffer.text ==
      @[
        "/dir/first.nim:1  one two", "/dir/second.nim:2  beta",
        "/dir/second.nim:3  gamma", "/dir/second.nim:4  delta",
      ]

  proc open(e: Editor) =
    discard e.processResult(HandlerResult(kind: hrEnterBookmarkManager), e.activeBuffer)

  test "Normal's keys move with a count, search, select and yank":
    e.press("2 j $")
    check e.cursor.line == 2
    check e.cursor.column > 0
    e.press("0 V k y")
    check e.state.registers.getNoNamedRegister().getLines ==
      @[e.activeBuffer[1], e.activeBuffer[2]]
    e.press("g g / d e l t a Enter")
    check e.cursor == BufferPosition(line: 3, column: e.activeBuffer[3].find("delta"))
    check e.showsBookmarks

  test "nothing changes the text":
    let before = e.activeBuffer.contentVersion
    for keys in ["d d", "x", "i", "R", "p", "u", "d D"]:
      checkpoint keys
      e.press(keys)
      check e.state.mode == EditorMode.Normal
      check e.activeBuffer.contentVersion == before
    check second.bookmarks == @[1, 2, 3]

  test "Enter jumps to the bookmark under the cursor, and Ctrl-o comes back":
    e.press("2 j w Enter")
    check not e.showsBookmarks
    check e.activeBuffer == second
    check e.cursor == BufferPosition(line: 2, column: 0)
    e.press("C-o")
    check e.activeBuffer == first

  test "D deletes the bookmark under the cursor, which stays on the row":
    let listing = e.activeBuffer
    e.press("j D")
    check second.bookmarks == @[2, 3]
    check e.activeBuffer == listing
    check e.cursor.line == 1
    e.press("G D")
    check second.bookmarks == @[2]
    check e.cursor.line == 1
    check first.bookmarks == @[0]

  test "g m m deletes the bookmark under the cursor, and the other bookmark keys fail":
    let listing = e.activeBuffer
    e.press("j g m m")
    check second.bookmarks == @[2, 3]
    for keys in ["g m n", "g m p", "g m c"]:
      checkpoint keys
      e.state.statusMessage = ""
      e.press(keys)
      check e.state.statusMessage == "Not available in the bookmark manager"
      check e.cursor.line == 1
    check first.bookmarks == @[0]
    check second.bookmarks == @[2, 3]
    check listing.bookmarks.len == 0

  test "with the last one deleted, its keys fail and q closes it":
    e.press("D D D D")
    e.open()
    check first.bookmarks.len == 0
    check second.bookmarks.len == 0
    check e.activeBuffer.text == @["No bookmarks"]
    for key in ["D", "Enter"]:
      e.state.statusMessage = ""
      e.press(key)
      check e.state.statusMessage == "No bookmark under the cursor"
    check e.showsBookmarks
    e.press("q")
    check e.activeBuffer == first
    e.open()
    check e.showsBookmarks
    check e.activeBuffer.text == @["No bookmarks"]
    # A new one takes that row.
    first.toggleBookmark(0)
    e.syncBufferListings()
    check e.activeBuffer.text == @["/dir/first.nim:1  one two"]

  test "emptied from elsewhere, it says there are no bookmarks":
    for buf in [first, second]:
      let lines = buf.bookmarks
      for line in lines:
        buf.toggleBookmark(line)
    e.syncBufferListings()
    check e.activeBuffer.text == @["No bookmarks"]
    check e.cursor == BufferPosition(line: 0, column: 0)

  test "on a closed fold the keys take the row shown for it":
    e.press("g g j V j z f")
    require e.activeBuffer.foldState.getCollapsedFoldAt(2).isSome
    e.cursor = BufferPosition(line: 2, column: 0)
    e.press("D")
    check second.bookmarks == @[2, 3]

  test "in Visual mode the keys are Visual's own":
    e.press("v Enter D")
    check e.showsBookmarks
    check second.bookmarks.len == 3
    check first.bookmarks.len == 1

  test "a selection follows its bookmarks as edits move their lines":
    e.press("j V j")
    check second.insertText(BufferPosition(line: 0, column: 0), "\n").isOk
    e.syncBufferListings()
    check e.state.mode == EditorMode.VisualLine
    first.toggleBookmark(0)
    e.syncBufferListings()
    check e.state.mode == EditorMode.VisualLine
    check e.activeWindow.visualAnchor.line == 0
    check e.cursor.line == 1

  test "Enter, D and g m m refuse a count":
    for (key, message) in {
      "Enter": "A select count is not supported",
      "D": "A delete count is not supported",
      "g m m": "A delete count is not supported",
    }:
      e.state.statusMessage = ""
      e.press("2 " & key)
      check e.state.statusMessage == message
      check e.showsBookmarks
    check first.bookmarks.len == 1
    check second.bookmarks.len == 3

  test "q and Escape close it, to the file":
    for key in ["q", "Escape"]:
      checkpoint key
      e.press("j " & key)
      check not e.showsBookmarks
      check e.activeBuffer == first
      check e.state.mode == EditorMode.Normal
      e.open()

  test "opened again, from the FileTree sidebar too, it stays as it is":
    let
      win = e.activeWindow
      listing = e.activeBuffer
    e.press("2 j")
    e.open()
    check e.activeBuffer == listing
    check e.cursor.line == 2
    e.toggleFileTree(none(string), e.activeBuffer)
    require e.focusFileTreeWindow()
    require e.activeWindow != win
    e.open()
    check e.activeWindow == win
    check e.activeBuffer == listing
    check e.cursor.line == 2

  test "the status line names it BOOKMARKS, and Visual mode in it VISUAL":
    check e.statusModeLabel == "BOOKMARKS"
    e.press("v")
    check e.statusModeLabel == "VISUAL"

  test "its commands fail outside it":
    e.press("q")
    e.map("x", "bookmark-manager-delete")
    e.map("X", "bookmark-manager-select")
    for key in ["x", "X"]:
      e.state.statusMessage = ""
      e.press(key)
      check e.state.statusMessage == "Not in the bookmark manager"
    check first.bookmarks.len == 1

suite "The recent files in Normal mode":
  setup:
    let
      home = createTempDir("moe_view_keys_recent", "")
      origHome = getEnv("HOME")
    var paths: seq[string]
    for name in ["alpha", "beta", "gone", "gamma"]:
      paths.add home / name & ".txt"
      if name != "gone":
        writeFile(paths[^1], name & "\n")
    createDir(home / ".local" / "share")
    writeFile(
      home / ".local" / "share" / "recently-used.xbel",
      paths.mapIt("<bookmark href=\"file://" & it & "\">").join("\n"),
    )
    let
      e = editorOnText()
      file {.used.} = e.activeBuffer
      windows {.used.} = e.windowManager.windows.len
    putEnv("HOME", home)
    discard e.processResult(HandlerResult(kind: hrRecentFile), e.activeBuffer)
    let
      win = e.activeWindow
      listing {.used.} = e.activeBuffer
    require win.modeState.kind == mskRecentFile
    require e.state.mode == EditorMode.Normal
    require listing.text == paths

  teardown:
    putEnv("HOME", origHome)
    removeDir(home)

  test "Normal's keys move with a count, search, select and yank":
    e.press("2 j $")
    check e.cursor.line == 2
    check e.cursor.column > 0
    e.press("0 V k y")
    check e.state.registers.getNoNamedRegister().getLines == paths[1 .. 2]
    e.press("g g / g a m m a Enter")
    check e.cursor.line == 3
    for keys in ["d d", "x", "i", "p"]:
      e.press(keys)
      check e.state.mode == EditorMode.Normal
    check listing.text == paths

  test "the status line names it RECENT":
    check e.statusModeLabel == "RECENT"
    check win.windowName == "[RECENT]"

  test "Enter opens the file under the cursor in place of the list":
    e.press("j $ Enter")
    check e.windowManager.windows.len == windows
    check e.activeWindow.modeState.kind == mskNone
    check e.activeBuffer.fullPathString == paths[1]
    check e.state.mode == EditorMode.Normal
    check e.state.statusMessage == "Opened: " & paths[1]
    e.press("C-o")
    check e.activeBuffer == file

  test "Enter on a missing file fails and keeps the list":
    e.press("2 j Enter")
    check e.state.statusMessage == "File not found: " & paths[2]
    check e.windowManager.windows.len == windows + 1
    check e.activeBuffer == listing

  test "Enter takes no count":
    e.press("2 Enter")
    check e.state.statusMessage == "A select count is not supported"
    check e.activeBuffer == listing

  test "on a closed fold Enter opens the row shown for it":
    e.press("g g V j z f j k Enter")
    check e.activeBuffer.fullPathString == paths[0]

  test "q closes it, and Escape does not":
    e.press("Escape")
    check e.activeBuffer == listing
    e.press("q")
    check e.activeBuffer == file
    check e.windowManager.windows.len == windows

  test "its command fails elsewhere":
    e.press("q")
    check e.keyRouter.registry.addRuntimeMapping(
      EditorMode.Normal, "K", "recent-file-select"
    ).len == 0
    e.press("K")
    check e.state.statusMessage == "Not in the recent files"

  test "with no files it says so, and Enter fails":
    e.press("q")
    removeFile(home / ".local" / "share" / "recently-used.xbel")
    discard e.processResult(HandlerResult(kind: hrRecentFile), e.activeBuffer)
    check e.state.statusMessage == "No recent files"
    e.press("Enter")
    check e.state.statusMessage == "No file under the cursor"
    check e.activeWindow.modeState.kind == mskRecentFile

  test "with files that cannot be read it fails, and opens no list":
    when defined(posix):
      if getuid() != 0: # Root reads it anyway.
        e.press("q")
        let recorded = home / ".local" / "share" / "recently-used.xbel"
        setFilePermissions(recorded, {})
        discard e.processResult(HandlerResult(kind: hrRecentFile), e.activeBuffer)
        check e.state.statusMessage.startsWith("Error: ")
        check recorded in e.state.statusMessage
        check e.activeBuffer == file

suite "The backup manager in Normal mode":
  setup:
    let
      dir = createTempDir("moe_view_keys_backup", "")
      path = dir / "file.txt"
      backups = dir / "backups" / "a"
    writeFile(path, "one\nnow\nthree\n")
    createDir(backups)
    writeFile(backups / "backup.json", $(%*{"path": path}))
    for day in 11 .. 14:
      writeFile(
        backups / ("2025-01-" & $day & "T10:30:45+00:00"),
        "one\nday" & $day & "\nthree\n",
      )
    let e = editorOnText()
    e.config.autoBackup.backupDir = some(dir / "backups")
    require e.editFile(path).isOk
    let file {.used.} = e.activeBuffer

    proc open() {.used.} =
      discard e.processResult(HandlerResult(kind: hrEnterBackupManager), e.activeBuffer)

    proc left(): seq[string] {.used.} =
      ## The days there are backups of, as listed.
      for day in countdown(14, 11):
        if fileExists(backups / ("2025-01-" & $day & "T10:30:45+00:00")):
          result.add $day

    proc dayAt(row: int): string {.used.} =
      e.activeWindow.modeState.backupManager.items[row].filename[8 .. 9]

    open()
    let
      win = e.activeWindow
      listing = e.activeBuffer
    require win.modeState.kind == mskBackupManager
    require e.state.mode == EditorMode.Normal
    require listing.len == 4
    require dayAt(0) == "14"

  teardown:
    removeDir(dir)

  test "Normal's keys move with a count, search, select and yank":
    e.press("2 j $")
    check e.cursor.line == 2
    check e.cursor.column > 0
    e.press("0 V k y")
    check e.state.registers.getNoNamedRegister().getLines == @[listing[1], listing[2]]
    for keys in ["d d", "x", "i", "p", "d D"]:
      e.press(keys)
      check e.state.mode == EditorMode.Normal
    check listing.len == 4
    check left() == @["14", "13", "12", "11"]

  test "the status line names it BACKUPS with the file, and Visual mode in it VISUAL":
    check e.statusModeLabel == "BACKUPS"
    check listing.displayName.get.endsWith("file.txt")
    check win.windowName == "[BACKUPS]"
    e.press("v")
    check e.statusModeLabel == "VISUAL"

  test "Enter shows the diff, and q and Escape go back to the row":
    for key in ["q", "Escape"]:
      checkpoint key
      e.press("g g 2 j l Enter")
      require win.modeState.kind == mskDiffViewer
      check e.state.mode == EditorMode.Normal
      check e.statusModeLabel == "DIFF"
      check e.activeBuffer.text.anyIt(it == "-day12")
      check e.activeBuffer.text.anyIt(it == "+now")
      check e.cursor.line == 0
      e.press("G " & key)
      require win.modeState.kind == mskBackupManager
      check e.cursor == BufferPosition(line: 2, column: 1)

  test "Ctrl-o from the diff goes to where the window left the file":
    e.press("Enter G C-o")
    check win.modeState.kind == mskDiffViewer
    e.press("C-o")
    check e.activeBuffer == file

  test "D deletes the backup under the cursor, which stays on the row":
    e.press("j D")
    check left() == @["14", "12", "11"]
    check e.activeBuffer == listing
    check e.cursor.line == 1
    e.press("G D")
    check left() == @["14", "12"]
    check e.cursor.line == 1
    check e.state.statusMessage == "Backup deleted"
    e.press("D D")
    check left().len == 0
    check e.state.statusMessage == "Backup deleted; no backup files left"
    for key in ["D", "R", "Enter"]:
      e.state.statusMessage = ""
      e.press(key)
      check e.state.statusMessage == "No backup under the cursor"
    e.press("r")
    check e.state.statusMessage.startsWith("No backup files found for ")
    check e.state.statusMessage.endsWith("file.txt")
    e.state.statusMessage = ""
    open()
    check e.activeWindow == win
    check e.state.statusMessage.startsWith("No backup files found for ")
    check e.state.statusMessage.endsWith("file.txt")

  test "opened again, it reads the backups again and stays on its own file":
    e.press("j")
    writeFile(backups / "2025-01-15T10:30:45+00:00", "newer\n")
    open()
    check e.activeWindow == win
    check e.activeBuffer == listing
    check listing.len == 5
    check e.cursor.line == 2
    check dayAt(2) == "13"

  test "a list opened before the first backup shows it when opened again":
    e.press("q")
    let other = dir / "other.txt"
    writeFile(other, "now\n")
    require e.editFile(other).isOk
    open()
    check e.state.statusMessage.endsWith("other.txt")
    let empty = e.activeWindow
    require empty.modeState.backupManager.items.len == 0
    let made = dir / "backups" / "b"
    createDir(made)
    writeFile(made / "backup.json", $(%*{"path": other}))
    writeFile(made / "2025-01-15T10:30:45+00:00", "before\n")
    e.state.statusMessage = ""
    open()
    check e.activeWindow == empty
    check e.state.statusMessage == ""
    check empty.modeState.backupManager.items.len == 1
    check e.activeBuffer.getLine(0).startsWith("2025-01-15")
    # The diff over the list is left as it is.
    e.press("Enter")
    let diff = e.activeBuffer
    open()
    check e.activeBuffer == diff

  test "r reads the backups again, and the cursor stays on its backup":
    e.press("j V j")
    e.press("Escape")
    writeFile(backups / "2025-01-15T10:30:45+00:00", "newer\n")
    e.press("r")
    check listing.len == 5
    check e.cursor.line == 3
    check dayAt(3) == "12"

  test "R restores the backup under the cursor":
    e.press("j R")
    check readFile(path) == "one\nday13\nthree\n"
    check file.getLine(1) == "day13"
    # The content it replaced is a backup of its own, above.
    check listing.len == 5
    check dayAt(e.cursor.line) == "13"

  test "a count is refused where it would be taken for more backups":
    for (key, message) in {
      "Enter": "A select count is not supported",
      "R": "A restore count is not supported",
      "D": "A delete count is not supported",
    }:
      e.state.statusMessage = ""
      e.press("2 " & key)
      check e.state.statusMessage == message
      check win.modeState.kind == mskBackupManager
    check left().len == 4
    check file.getLine(1) == "now"

  test "on a closed fold the keys take the row shown for it":
    e.press("g g j V j z f")
    require listing.foldState.getCollapsedFoldAt(2).isSome
    e.cursor = BufferPosition(line: 2, column: 0)
    e.press("D")
    check left() == @["14", "12", "11"]

  test "in Visual mode the keys are Visual's own":
    e.press("V D")
    check left().len == 4
    check win.modeState.kind == mskBackupManager

  test "q closes it, and Escape does not":
    e.press("Escape")
    check win.modeState.kind == mskBackupManager
    e.press("q")
    check e.activeBuffer == file
    check not e.windowManager.windows.anyIt(it == win)

  test "s and w toggle the diff's view, the cursor on the same diff line":
    win.viewport.width = 160
    e.press("Enter")
    let unified = e.activeBuffer
    let row = unified.text.find("-day14")
    require row > 0
    e.cursor = BufferPosition(line: row, column: 2)
    e.press("w")
    check e.activeBuffer == unified
    check e.cursor == BufferPosition(line: row, column: 2)
    check e.state.statusMessage == "Diff: word highlight off"
    e.press("V j s")
    check e.state.mode == EditorMode.VisualLine
    e.press("Escape k s")
    check e.activeBuffer != unified
    check e.state.statusMessage == "Diff: side-by-side"
    check "day14" in e.activeBuffer.getLine(e.cursor.line)
    check "now" in e.activeBuffer.getLine(e.cursor.line)
    e.press("s")
    check e.activeBuffer.getLine(e.cursor.line) == "-day14"
    for key in ["s", "w"]:
      e.state.statusMessage = ""
      e.press("2 " & key)
      check e.state.statusMessage == "A toggle count is not supported"

  test "a selection in the diff stays at another width, and ends in the other view":
    win.viewport.width = 160
    e.press("Enter s")
    let
      state = win.modeState.diffViewer
      sideBySide = e.activeBuffer
    require state.renderedSideBySide
    e.press("j V j")
    let (anchor, line) = (win.visualAnchor.line, e.cursor.line)
    e.showDiffView(win, state, 100)
    check e.activeBuffer == sideBySide
    check e.state.mode == EditorMode.VisualLine
    check win.visualAnchor.line == anchor
    check e.cursor.line == line
    e.showDiffView(win, state, 20)
    check e.activeBuffer != sideBySide
    check e.state.mode == EditorMode.Normal
    check e.cursor.line == state.itemForSideRow(line)

  test "a search being typed in the diff goes back to its line in the other view":
    win.viewport.width = 160
    e.press("Enter s")
    let state = win.modeState.diffViewer
    e.press("G")
    let start = e.cursor.line
    e.press("/ o n e")
    e.showDiffView(win, state, 20)
    e.press("Escape")
    check e.cursor.line == state.itemForSideRow(start)

  test "their commands fail outside them":
    e.press("q")
    for (command, message) in {
      "backup-manager-select": "Not in the backup manager",
      "backup-manager-restore": "Not in the backup manager",
      "backup-manager-delete": "Not in the backup manager",
      "backup-manager-refresh": "Not in the backup manager",
      "diff-viewer-toggle-view": "Not in the diff viewer",
      "diff-viewer-toggle-word": "Not in the diff viewer",
    }:
      e.map("Q", command)
      e.state.statusMessage = ""
      e.press("Q")
      check e.state.statusMessage == message

suite "The references in Normal mode":
  setup:
    let
      dir = createTempDir("moe_view_keys_refs", "")
      path = dir / "code.txt"
      other = dir / "other.txt"
    writeFile(path, "zero\none\ntwo\nthree\n")
    writeFile(other, "alpha\nbeta\n")
    let e = editorOnText()
    require e.editFile(path).isOk
    e.cursor = BufferPosition(line: 3, column: 2)
    let
      file {.used.} = e.activeBuffer
      windows {.used.} = e.windowManager.windows.len
    var locations: seq[lspTypes.Location]
    for (name, line) in [(path, 0), (path, 2), (other, 1)]:
      let start = lspTypes.Position(line: line, character: 1)
      locations.add lspTypes.Location(
        uri: "file://" & name, range: lspTypes.Range(start: start, `end`: start)
      )
    require e.handleLspLocations(locations, "References", "Reference")
    let
      win = e.activeWindow
      listing {.used.} = e.activeBuffer
      rows {.used.} =
        @[path & " 1 Line 2 Col", path & " 3 Line 2 Col", other & " 2 Line 2 Col"]
    require win.modeState.kind == mskReferences
    require e.state.mode == EditorMode.Normal
    require listing.text == rows

  teardown:
    removeDir(dir)

  test "Normal's keys move with a count, search, select and yank":
    e.press("2 j $")
    check e.cursor.line == 2
    check e.cursor.column > 0
    e.press("0 V k y")
    check e.state.registers.getNoNamedRegister().getLines == rows[1 .. 2]
    e.press("g g / o t h e r Enter")
    check e.cursor.line == 2

  test "nothing changes the text":
    for keys in ["d d", "x", "i", "p"]:
      e.press(keys)
      check e.state.mode == EditorMode.Normal
    check listing.text == rows

  test "the status line names it REFERENCES, with what they are":
    check e.statusModeLabel == "REFERENCES"
    check listing.displayName == some("References")
    e.press("v")
    check e.statusModeLabel == "VISUAL"

  test "Enter jumps to the location under the cursor, and Ctrl-o comes back":
    e.press("2 j $ Enter")
    check win.modeState.kind == mskNone
    check e.activeBuffer.fullPathString == other
    check e.cursor == BufferPosition(line: 1, column: 1)
    e.press("C-o")
    check e.activeBuffer == file
    check e.cursor == BufferPosition(line: 3, column: 2)

  test "Enter jumps into a new window for a list opened so":
    win.modeState.references.openWindowOnJump = true
    e.press("j Enter")
    check e.windowManager.windows.len == windows + 1
    check e.activeBuffer == file
    check e.cursor.line == 2

  test "Enter takes no count":
    e.press("2 Enter")
    check e.state.statusMessage == "A select count is not supported"
    check e.activeBuffer == listing

  test "on a closed fold Enter takes the row shown for it":
    e.press("g g V j z f j k Enter")
    check e.activeBuffer == file
    check e.cursor.line == 0

  test "q and Escape close it, to where the file was":
    e.press("j q")
    check e.activeBuffer == file
    check e.cursor == BufferPosition(line: 3, column: 2)
    require e.handleLspLocations(locations, "References", "Reference")
    e.press("Escape")
    check e.activeBuffer == file

  test "the LSP keys leave it as it is":
    for keys in ["g d", "g r", "K", "Space o"]:
      checkpoint keys
      e.press(keys)
      check e.activeBuffer == listing
      check e.state.lspCache.pending.len == 0

  test "its command fails elsewhere":
    e.press("q")
    e.map("X", "references-select")
    e.press("X")
    check e.state.statusMessage == "Not in the references"

suite "The document symbols in Normal mode":
  setup:
    let
      dir = createTempDir("moe_view_keys_symbols", "")
      path = dir / "code.txt"
    writeFile(path, "zero\none\ntwo\nthree\n")
    let e = editorOnText()
    require e.editFile(path).isOk
    e.cursor = BufferPosition(line: 3, column: 2)
    let
      file {.used.} = e.activeBuffer
      state = DocumentSymbolViewerState(
        items: @[
          SymbolItem(name: "Outer", kind: skClass, line: 0),
          SymbolItem(name: "inner", kind: skMethod, line: 2, column: 1, depth: 1),
        ],
        filePath: path,
      )
    require e.enterViewerMode(
      mskDocumentSymbol,
      ModeState(kind: mskDocumentSymbol, documentSymbol: state),
      state.createDocumentSymbolTextBuffer(),
      vpInPlace,
    ).isOk
    let listing {.used.} = e.activeBuffer
    require e.state.mode == EditorMode.Normal
    require listing.text == @["[c] Outer :1", "  [f] inner :3"]

  teardown:
    removeDir(dir)

  test "Normal's keys move, search and yank":
    e.press("/ i n n e r Enter y w")
    check e.cursor == BufferPosition(line: 1, column: 6)
    check e.state.registers.getNoNamedRegister().getLines == @["inner "]

  test "the status line names it SYMBOLS, with the file":
    check e.statusModeLabel == "SYMBOLS"
    check listing.displayName.get.endsWith("code.txt")

  test "Enter jumps to the symbol under the cursor, and Ctrl-o comes back":
    e.press("j $ Enter")
    check e.activeBuffer == file
    check e.activeWindow.modeState.kind == mskNone
    check e.cursor == BufferPosition(line: 2, column: 1)
    e.press("C-o")
    check e.cursor == BufferPosition(line: 3, column: 2)

  test "Enter takes no count":
    e.press("2 Enter")
    check e.state.statusMessage == "A select count is not supported"
    check e.activeBuffer == listing

  test "q and Escape close it, to where the file was":
    for key in ["q", "Escape"]:
      checkpoint key
      if e.activeBuffer == file:
        require e.enterViewerMode(
          mskDocumentSymbol,
          ModeState(kind: mskDocumentSymbol, documentSymbol: state),
          state.createDocumentSymbolTextBuffer(),
          vpInPlace,
        ).isOk
      e.press("j " & key)
      check e.activeBuffer == file
      check e.cursor == BufferPosition(line: 3, column: 2)

  test "its command fails elsewhere":
    e.press("q")
    e.map("X", "document-symbols-select")
    e.press("X")
    check e.state.statusMessage == "Not in the document symbols"

suite "The call hierarchy in Normal mode":
  setup:
    let
      dir = createTempDir("moe_view_keys_calls", "")
      path = dir / "code.txt"
    writeFile(path, "zero\none\ntwo\nthree\n")
    let e = editorOnText()
    require e.editFile(path).isOk
    e.cursor = BufferPosition(line: 3, column: 2)
    let file {.used.} = e.activeBuffer
    var items: seq[lspTypes.CallHierarchyItem]
    for (name, line) in [("first", 0), ("second", 2)]:
      let start = lspTypes.Position(line: line, character: 1)
      items.add lspTypes.CallHierarchyItem(
        name: name,
        kind: skFunction,
        uri: "file://" & path,
        selectionRange: lspTypes.Range(start: start, `end`: start),
      )
    e.showCallHierarchy(items, chvkIncoming)
    let
      win = e.activeWindow
      listing {.used.} = e.activeBuffer
      rows {.used.} = @["first (" & path & ":1:2)", "second (" & path & ":3:2)"]
    require win.modeState.kind == mskCallHierarchy
    require e.state.mode == EditorMode.Normal
    require listing.text == rows

  teardown:
    removeDir(dir)

  test "Normal's keys move, search, select and yank":
    e.press("/ s e c o n d Enter V k y")
    check e.state.registers.getNoNamedRegister().getLines == rows

  test "nothing changes the text":
    for keys in ["d d", "x", "a", "p"]:
      e.press(keys)
      check e.state.mode == EditorMode.Normal
    check listing.text == rows

  test "the status line names it CALL HIERARCHY, with which calls they are":
    check e.statusModeLabel == "CALL HIERARCHY"
    check listing.displayName == some("Incoming Calls")

  test "Enter jumps to the function under the cursor, and Ctrl-o comes back":
    e.press("j $ Enter")
    check win.modeState.kind == mskNone
    check e.activeBuffer == file
    check e.cursor == BufferPosition(line: 2, column: 1)
    e.press("C-o")
    check e.cursor == BufferPosition(line: 3, column: 2)

  test "i and o ask about the function under the cursor":
    # With no server they say so, and the list stays.
    for key in ["i", "o"]:
      e.state.statusMessage = ""
      e.press("j " & key)
      check e.state.statusMessage.len > 0
      check e.state.statusMessage != "Buffer is read-only"
      check e.activeBuffer == listing
      check e.state.mode == EditorMode.Normal

  test "Enter, i and o take no count":
    for (key, error) in {
      "Enter": "A select count is not supported",
      "i": "An incoming calls count is not supported",
      "o": "An outgoing calls count is not supported",
    }:
      e.press("2 " & key)
      check e.state.statusMessage == error
      check e.activeBuffer == listing

  test "the other calls come from the top, and end what was begun on the rows":
    for keys in ["y", "v", "v i", "5"]:
      checkpoint keys
      e.showCallHierarchy(items, chvkIncoming)
      e.press("j $ " & keys)
      e.showCallHierarchy(items[1 .. 1], chvkOutgoing)
      check not e.state.pendingInput.isActive(e.keyRouter.registry)
      check e.state.mode == EditorMode.Normal
      check e.cursor == BufferPosition()
      check e.activeBuffer.text == rows[1 .. 1]
      check e.activeBuffer.displayName == some("Outgoing Calls")
    e.press("q")
    check e.activeBuffer == file
    check e.cursor == BufferPosition(line: 3, column: 2)

  test "q and Escape close it, to where the file was":
    for key in ["q", "Escape"]:
      checkpoint key
      if e.activeBuffer == file:
        e.showCallHierarchy(items, chvkIncoming)
      e.press("j " & key)
      check e.activeBuffer == file
      check e.cursor == BufferPosition(line: 3, column: 2)

  test "its commands fail elsewhere":
    e.press("q")
    for command in [
      "call-hierarchy-select", "call-hierarchy-incoming", "call-hierarchy-outgoing"
    ]:
      e.map("X", command)
      e.press("X")
      check e.state.statusMessage == "Not in the call hierarchy"

suite "The debug viewer in Normal mode":
  setup:
    let
      e = editorOnText()
      file {.used.} = e.activeBuffer
      fileWin {.used.} = e.activeWindow
    discard e.processResult(HandlerResult(kind: hrDebug), e.activeBuffer)
    let
      win = e.activeWindow
      listing {.used.} = e.activeBuffer
    require win != fileWin
    require win.modeState.kind == mskDebug
    require e.state.mode == EditorMode.Normal

    proc rowOf(name: string): int {.used.} =
      ## The first row that starts with `name`.
      result = -1
      for row in 0 ..< listing.len:
        if listing.getLine(row).strip().startsWith(name):
          return row

    proc refresh() {.used.} =
      e.state.timing.lastDebugUpdate = default(MonoTime)
      e.maybeUpdateDebugBuffer()

    # The tick after it opens.
    e.maybeUpdateDebugBuffer()

  test "the tick after it opens lists its own window":
    let lines = listing.len
    refresh()
    check listing.len == lines

  test "Normal's keys move, search, select and yank":
    e.press("/ J u m p L i s t Enter")
    check e.cursor.line == rowOf("-- JumpList")
    e.press("V j y")
    let yanked = e.state.registers.getNoNamedRegister().getLines
    check yanked.len == 2
    check yanked[0] == "-- JumpList --"
    e.press("g g")
    check e.cursor.line == 0
    e.press("3 j")
    check e.cursor.line == 3

  test "nothing changes the text":
    let before = listing.text
    for keys in ["d d", "x", "i", "R", "p", "u", "o", "J"]:
      checkpoint keys
      e.press(keys)
      check e.state.mode == EditorMode.Normal
      check listing.text == before

  test "the status line names it DEBUG, and Visual mode in it VISUAL":
    check e.statusModeLabel == "DEBUG"
    e.press("v")
    check e.statusModeLabel == "VISUAL"

  test "Ctrl-W goes to another window":
    e.press("C-w w")
    check e.activeWindow == fileWin

  test "a refresh keeps the buffer, and the cursor and a selection on their rows":
    let row = rowOf("-- JumpList")
    e.cursor = BufferPosition(line: row, column: 3)
    e.press("m a V j")
    let top = win.viewport.topLine
    e.state.input.search.ignorecase = not e.state.input.search.ignorecase
    refresh()
    check e.activeBuffer == listing
    check e.state.mode == EditorMode.VisualLine
    check win.visualAnchor.line == row
    check e.cursor.line == row + 1
    check win.viewport.topLine == top
    e.press("Escape g g ` a")
    check e.cursor == BufferPosition(line: row, column: 3)

  test "the cursor follows its row when rows come above it":
    let row = rowOf("-- JumpList")
    e.cursor = BufferPosition(line: row, column: 0)
    let lines = listing.len
    e.buffers.add newTextBuffer("more")
    refresh()
    check listing.len > lines
    check e.cursor.line > row
    check listing.getLine(e.cursor.line) == "-- JumpList --"

  test "a redraw with the same rows leaves a command waiting for its keys":
    e.press("3 j g")
    let row = rowOf("ignorecase")
    let before = listing.getLine(row)
    e.state.input.search.ignorecase = not e.state.input.search.ignorecase
    # A refresh would wait for the command.
    e.redrawListing(win, e.debugInfo().createDebugTextBuffer())
    check listing.getLine(row) != before
    e.press("g")
    check e.cursor.line == 0

  test "a refresh waits for a command to get its keys":
    e.press("g g C-w")
    e.buffers.add newTextBuffer("more")
    let lines = listing.len
    refresh()
    check listing.len == lines
    e.press("w")
    check e.activeWindow == fileWin
    e.maybeUpdateDebugBuffer()
    check listing.len > lines

  test "a command waiting for keys in one copy leaves the other refreshing":
    e.press("C-w v")
    let copy = e.activeWindow
    require copy != win
    require copy.modeState.kind == mskDebug
    refresh()
    e.press("3")
    e.buffers.add newTextBuffer("more")
    let
      lines = copy.buffer.len
      otherLines = win.buffer.len
    refresh()
    check copy.buffer.len == lines
    check win.buffer.len > otherLines
    e.press("j")
    refresh()
    check copy.buffer.len == win.buffer.len

  test "a refresh waits for a mouse drag to end":
    e.config.standard.mouse = true
    discard e.updateForFrame(rect(0, 0, 80, 24))
    let
      row = win.viewport.y + 1
      column = win.viewport.x + e.gutterWidth(win) + 1
    check e.handlePointerInput(initPointerInput(row, column))
    check e.handlePointerInput(initPointerInput(row + 1, column, action = paDrag))
    require e.state.mode == EditorMode.Visual
    e.buffers.add newTextBuffer("more")
    let lines = listing.len
    refresh()
    check listing.len == lines
    let line = e.cursor.line
    check e.handlePointerInput(initPointerInput(row + 3, column, action = paDrag))
    check e.cursor.line == line + 2
    check e.handlePointerInput(initPointerInput(row + 3, column, action = paRelease))
    refresh()
    check listing.len > lines

  test "a refresh waits for a smooth scroll to end":
    win.viewport.height = 10
    e.press("g g C-d")
    require e.state.windowDisplay.scrollAnimation.active
    e.buffers.add newTextBuffer("more")
    let lines = listing.len
    refresh()
    check e.state.windowDisplay.scrollAnimation.active
    check listing.len == lines
    e.state.windowDisplay.scrollAnimation.finishPageScroll()
    e.maybeUpdateDebugBuffer()
    check listing.len > lines

  test "a search does not find its own pattern":
    e.press("g g / J u m p L i s t")
    refresh()
    e.press("Enter")
    check listing.getLine(e.cursor.line) == "-- JumpList --"
    refresh()
    e.press("n")
    check listing.getLine(e.cursor.line) == "-- JumpList --"

  test "a search right after the viewer gets the focus does not find the pattern":
    for keys in ["C-w w n", "C-w w / t w o Enter"]:
      checkpoint keys
      e.press("C-w w / t w o Enter")
      require e.activeWindow == fileWin
      refresh()
      require listing.getLine(rowOf("lastText")).endsWith(": two")
      win.cursor = BufferPosition(line: 0, column: 0)
      # No tick comes between the keys.
      e.press(keys)
      require e.activeWindow == win
      check listing.getLine(rowOf("lastText")).endsWith(": -")
      check e.cursor.line == 0

  test "a search right after the viewer opens again does not find the pattern":
    e.press("q / t w o Enter")
    discard e.processResult(HandlerResult(kind: hrDebug), e.activeBuffer)
    require e.activeWindow.modeState.kind == mskDebug
    e.press("n")
    check e.cursor.line == 0

  test "a refresh waits for a lit yank to go out":
    e.config.highlight.yank = true
    e.press("g g y y")
    require e.state.yankShownIn(win).isSome
    e.buffers.add newTextBuffer("more")
    let lines = listing.len
    refresh()
    check listing.len == lines
    check e.state.yankShownIn(win).isSome
    e.noteDrawn()
    e.state.tickYankHighlight()
    e.state.tickYankHighlight(e.state.yankHighlight.get.until.get)
    refresh()
    check listing.len > lines

  test "the last pattern and the message show while another window is active":
    e.press("C-w w / t w o Enter")
    require e.activeWindow == fileWin
    e.state.statusMessage = "a message"
    refresh()
    let lines = listing.len
    check listing.getLine(rowOf("lastText")).endsWith(": two")
    check listing.getLine(rowOf("statusMessage")).endsWith(": a message")
    e.press("C-w w")
    require e.activeWindow == win
    e.state.statusMessage = "a message"
    refresh()
    check listing.len == lines
    check listing.getLine(rowOf("lastText")).endsWith(": -")
    check listing.getLine(rowOf("statusMessage")).endsWith(": -")

  test "the word under the cursor is marked":
    e.config.highlight.currentWord = true
    e.cursor = BufferPosition(line: rowOf("-- JumpList"), column: 3)
    discard e.updateForFrame(rect(0, 0, 80, 24))
    check e.state.currentWord == "JumpList"

  test "only q closes it, to the file":
    e.press("Escape")
    check e.activeWindow == win
    e.press("q")
    check e.activeWindow == fileWin
    check e.activeBuffer == file
    check win notin e.windowManager.windows

  test "mode_switch debug opens it, from Insert too":
    e.press("q")
    for (mode, keys) in {EditorMode.Normal: "X", EditorMode.Insert: "i X"}:
      checkpoint keys
      check e.keyRouter.registry.addRuntimeMappingExpanded(
        mode, "X", "mode_switch debug"
      ) == ""
      e.press(keys)
      check e.activeWindow.modeState.kind == mskDebug
      check e.state.mode == EditorMode.Normal
      e.press("q")
      check e.activeWindow == fileWin

suite "[KeyMapping.Help]":
  proc editorWith(toml: string): Editor =
    var vr = newValidationResult()
    let config = newEditorConfig()
    config.clipboard.enable = false
    loadKeyMappingConfig(parseString(toml).getTable(), config.keyMapping, vr)
    doAssert not vr.hasErrors
    result = newEditor(config, vr)
    doAssert not vr.hasErrors
    discard
      result.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "one two")
    result.cursor = BufferPosition(line: 0, column: 0)

  test "it maps keys in the help only, to its built-in ones too":
    let e = editorWith(
      "[Help]\n\"C-c\" = \"q\"\nx = \"help-section-next\"\nz = { keys = \"j\" }\n"
    )
    e.press("x")
    check e.activeBuffer.getLine(0) == "ne two"
    e.openHelp()
    e.press("x")
    check e.cursor.line == e.activeWindow.modeState.help.nextSection(0, 1)
    let line = e.cursor.line
    e.press("z")
    check e.cursor.line == line + 1

  test "a mapping of All does not hide a built-in key of it":
    let e = editorWith("[All]\nq = { keys = \"j\" }\nx = { keys = \"j\" }\n")
    e.openHelp()
    e.press("x")
    check e.cursor.line == 1
    e.press("q")
    check not e.showsHelp

  test "a refused one is reported under its section":
    var vr = newValidationResult()
    let
      config = newEditorConfig()
      registry = newKeyBindingRegistry()
    registry.setupDefaultBindings()
    config.keyMapping.perView[mskHelp]["x"] =
      KeyMappingEntry(rhs: "no-such-command", rhsForm: rfCommand, noremap: true)
    registry.applyKeyMappings(config.keyMapping, vr)
    check vr.errors.len == 1
    check vr.errors[0].name == "Help.x"
    check registry.viewMappings[mskHelp].len == 0

  test "that of the log viewer is its own":
    let e = editorWith("[LogViewer]\nx = \"viewer-quit\"\n")
    e.openHelp()
    e.press("x")
    check e.showsHelp
    e.press("q")
    discard e.processResult(HandlerResult(kind: hrEnterLogViewer), e.activeBuffer)
    require e.showsLog
    e.press("x")
    check not e.showsLog

  test "keys mapped in the buffer manager reach its own":
    let e = editorWith(
      "[BufferManager]\n\"C-c\" = \"Escape\"\nx = \"buffer-manager-delete\"\n"
    )
    e.addBuffer(newTextBuffer("more"))
    discard e.processResult(HandlerResult(kind: hrEnterBufferManager), e.activeBuffer)
    require e.showsBuffers
    e.press("j x")
    check e.buffers.len == 1
    e.press("C-c")
    check not e.showsBuffers

  test "keys mapped in the bookmark manager reach its own":
    let e = editorWith(
      "[BookmarkManager]\n\"C-c\" = \"Escape\"\nx = \"bookmark-manager-delete\"\n"
    )
    let file = e.activeBuffer
    file.toggleBookmark(0)
    discard e.processResult(HandlerResult(kind: hrEnterBookmarkManager), file)
    require e.showsBookmarks
    e.press("x")
    check file.bookmarks.len == 0
    e.press("C-c")
    check not e.showsBookmarks

  test "mode_switch logviewer goes to the log already shown":
    let e = editorWith("[Normal]\n\"C-g\" = \"mode_switch logviewer\"\n")
    e.press("C-g")
    require e.showsLog
    let shown = e.windowManager.windows.len
    e.press("C-g")
    check e.showsLog
    check e.windowManager.windows.len == shown

  test "mode_switch buffermanager leaves the list already shown as it is":
    let e = editorWith(
      "[Normal]\n\"C-g\" = \"mode_switch buffermanager\"\n" &
        "[Visual]\n\"C-g\" = \"mode_switch buffermanager\"\n"
    )
    e.addBuffer(newTextBuffer("other"))
    e.press("C-g")
    require e.showsBuffers
    let listing = e.activeBuffer
    for keys in ["C-g", "v C-g"]:
      checkpoint keys
      e.press("g g j " & keys)
      check e.activeBuffer == listing
      check e.cursor.line == 1
      check e.state.mode == EditorMode.Normal
    e.press("q")
    check not e.showsBuffers

  test "mode_switch to a listing opens it, from the other modes too":
    for (mode, view) in product(
      @[
        @["Normal", "Insert", "Replace", "Visual"],
        @[
          "help", "logviewer", "buffermanager", "bookmarkmanager", "backupmanager",
          "recoverymanager", "recentfile",
        ],
      ]
    )
        .mapIt((it[0], it[1])):
      checkpoint mode & " " & view
      let e = editorWith("[" & mode & "]\n\"C-g\" = \"mode_switch " & view & "\"\n")
      # It does not go through the `:help` name, which can be redefined.
      e.commandLineParser.aliases.del "help"
      e.commandLineParser.aliases.del "log"
      e.commandLineParser.aliases.del "buffermanager"
      e.commandLineParser.aliases.del "bookmarks"
      e.commandLineParser.aliases.del "backup"
      e.commandLineParser.aliases.del "recover"
      e.commandLineParser.aliases.del "recent"
      let file = e.activeBuffer
      if mode == "Insert":
        e.press("3 i x")
      elif mode == "Replace":
        e.press("R x")
      elif mode == "Visual":
        e.press("v")
      e.press("C-g")
      check cmpIgnoreCase(e.activeWindow.modeState.kind.viewName, view) == 0
      check e.state.mode == EditorMode.Normal
      check not file.inTransaction
      e.press("q")
      check e.activeBuffer == file
      check e.state.mode == EditorMode.Normal
      check file.getLine(0) == (
        case mode
        of "Insert": "xone two"
        of "Replace": "xne two"
        else: "one two"
      )
