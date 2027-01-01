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

import std/[json, options, os, posix, sequtils, strutils, tables, unittest]

import pkg/results

import ../src/moepkg/celina_backend
import
  ../src/moepkg/[
    editor, types, config, keybind_config, registers, editor_frame, color, handler,
    frontend_input, key_bindings, theme, editor_display,
  ]
import ../src/moepkg/command_handlers/[result_processor, handler_result]
import ../src/moepkg/[persist, path_key]
import ../src/moepkg/picker/[render, session]
from vim_like_test_helper import keysOf

let dir = getTempDir() / "moe_test_picker_handler"
let files = [dir / "alpha.txt", dir / "beta.txt", dir / "gamma_alpha.txt"]

proc newPickerEditor(): Editor =
  ## An editor with the files open, the first one shown.
  createDir(dir)
  for f in files:
    writeFile(f, f.extractFilename & "\n")
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  result = newEditor(config)
  for i in countdown(files.high, 0):
    check result.executeCommandOverlay(":e " & files[i]) == roContinue
  check result.activeBuffer.fullPathString == files[0]

proc typeKeys(e: Editor, spec: string) =
  ## Type `spec` with no frame between the keys, `<Name>` as one key.
  for k in keysOf(spec):
    check e.handleKeyCombo(k)

proc replay(e: Editor, spec: string): HandlerResult =
  ## Run `spec` as a register would.
  e.playbackKeyCombos(keysOf(spec))

proc resumeNow(e: Editor): bool =
  ## Run `:picker resume`'s result whatever is open.
  e.processResult(
    HandlerResult(kind: hrPickerEnter, pickerSpec: PickerSpec(resume: true)),
    e.activeBuffer,
  )

proc shownFile(e: Editor): string =
  e.activeBuffer.fullPathString.extractFilename

proc bufferIdOf(e: Editor, path: string): BufferId =
  for b in e.buffers:
    if b.fullPathString == path:
      return b.id

proc keys(s: PickerSession): seq[string] =
  for i in 0 ..< s.items.len:
    result.add s.items.key(i)

suite "picker: opening and closing":
  teardown:
    removeDir(dir)

  test ":picker buffers lists the buffers":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>")
    check e.state.isPickerOverlay
    check e.state.picker.title == "Buffers"
    for f in files:
      check f in e.state.picker.keys
    check e.state.input.line.text == ""

  test "A typed Esc twice closes it and leaves the window as it was":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>bet<Esc><Esc>")
    check not e.state.isPickerOverlay
    check e.state.picker.isNil
    check e.shownFile == "alpha.txt"
    check e.state.lastPicker.query == "bet"
    check e.activeWindow.mode == EditorMode.Normal

  test "Ctrl-C closes it":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter><C-c>")
    check not e.state.isPickerOverlay
    check e.shownFile == "alpha.txt"

  test "Erasing on an empty query leaves it open":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter><Backspace>")
    check e.state.isPickerOverlay

  test "An unknown source is an error, with no picker":
    let e = newPickerEditor()
    e.typeKeys(":picker filez<Enter>")
    check not e.state.isPickerOverlay
    check e.state.statusMessage == "Unknown picker source: filez"

  test "The query after `--` is the one it starts with":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers -- beta<Enter>")
    check e.state.input.line.text == "beta"
    e.typeKeys("<Enter>")
    check e.shownFile == "beta.txt"

  test "A bang run into the source still opens it with its query":
    let e = newPickerEditor()
    e.typeKeys(":picker!buffers -- beta<Enter>")
    check e.state.picker.title == "Buffers"
    check e.state.input.line.text == "beta"

  test "Closed, it lets the window go":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter><Esc><Esc>")
    check e.state.lastPicker.origin.isNil

  test "A mapping opens it with its arguments, out of the : history":
    let e = newPickerEditor()
    check e.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Normal, "Space f", "picker", args = @["buffers", "--", "gamma"]
    ).len == 0
    # The history the editor loaded may hold `picker` lines already.
    let history = e.state.input.commandState.history
    e.typeKeys("<Space>f")
    check e.state.isPickerOverlay
    check e.state.input.line.text == "gamma"
    check e.state.input.commandState.history == history
    e.typeKeys("<Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "A mapping to an unknown source is refused when it is read":
    let e = newPickerEditor()
    check e.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Normal, "Space f", "picker filez"
    ).len > 0

  test ":picker with no source lists the sources, which open their picker":
    let e = newPickerEditor()
    e.typeKeys(":picker<Enter>")
    check e.state.picker.title == "Pickers"
    check e.state.picker.keys ==
      @["files", "buffers", "terms", "oldfiles", "grep_string", "live_grep"]
    e.typeKeys("buf<Enter>")
    check e.state.isPickerOverlay
    check e.state.picker.title == "Buffers"

  test "A split of a source beeps and stays open":
    let e = newPickerEditor()
    e.typeKeys(":picker<Enter>buf")
    let beeps = e.state.beepCount
    e.typeKeys("<C-v>")
    check e.state.isPickerOverlay
    check e.state.picker.title == "Pickers"
    check e.state.beepCount > beeps
    check e.windowManager.windows.len == 1

  test "A source a host takes the picker of does not beep":
    let e = newPickerEditor()
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrPickerEnter and r.pickerSpec.source == some(psBuffers)
    e.typeKeys(":picker<Enter>buf")
    require e.state.picker.title == "Pickers"
    let beeps = e.state.beepCount
    e.typeKeys("<Enter>")
    check e.state.beepCount == beeps
    let taken = e.takeHostResultRequest()
    require taken.isSome
    check taken.get.kind == hrPickerEnter
    check taken.get.pickerSpec.source == some(psBuffers)
    e.hostResultFilter = nil

suite "picker: opening an item":
  teardown:
    removeDir(dir)

  test "Keys typed ahead of the frame open the best match of what was typed":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<Enter>")
    check not e.state.isPickerOverlay
    check e.shownFile == "beta.txt"

  test "A move typed ahead of the frame moves on the list of what was typed":
    let e = newPickerEditor()
    # alpha.txt ranks first for `alpha`, gamma_alpha.txt second.
    e.typeKeys(":picker buffers<Enter>alpha<C-n><Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "Up and Down move through the list":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>alpha<Down><Up><Down><Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "Up on the first item goes to the last, Down on the last to the first":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>alpha<Up><Enter>")
    check e.shownFile == "gamma_alpha.txt"
    e.typeKeys(":picker buffers<Enter>alpha<C-n><C-n><Enter>")
    check e.shownFile == "alpha.txt"

  test "Page Down and Page Up stop at the ends":
    let e = newPickerEditor()
    # From both rows, so a wrap shows whatever the list's height.
    for start in ["", "<Down>"]:
      e.typeKeys(":picker buffers<Enter>alpha" & start & "<PageDown><Enter>")
      check e.shownFile == "gamma_alpha.txt"
      e.typeKeys(":picker buffers<Enter>alpha" & start & "<PageUp><Enter>")
      check e.shownFile == "alpha.txt"

  test "Enter with nothing matched beeps and stays open":
    let e = newPickerEditor()
    let beeps = e.state.beepCount
    e.typeKeys(":picker buffers<Enter>zzzz<Enter>")
    check e.state.isPickerOverlay
    check e.state.beepCount > beeps

  test "A register stops where nothing matched":
    let e = newPickerEditor()
    check e.replay(":picker buffers<Enter>zzzz<Enter>").kind == hrError
    check e.state.isPickerOverlay

  test "A register opens the best match, as typed keys do":
    let e = newPickerEditor()
    check e.replay(":picker buffers<Enter>beta<Enter>").kind == hrHandled
    check e.shownFile == "beta.txt"

  test "An Esc a register puts in goes to Normal mode, as a typed one":
    let e = newPickerEditor()
    discard e.replay(":picker buffers<Enter>alpha<Esc>j<Enter>")
    check not e.state.isPickerOverlay
    check e.shownFile == "gamma_alpha.txt"

  test "Ctrl-V opens it in a vertical split, Ctrl-X in a split":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<C-v>")
    check e.windowManager.windows.len == 2
    check e.shownFile == "beta.txt"
    e.typeKeys(":picker buffers<Enter>gamma<C-x>")
    check e.windowManager.windows.len == 3
    check e.shownFile == "gamma_alpha.txt"

  test "Another buffer is a jump, the one shown is not":
    let e = newPickerEditor()
    let jumps = e.state.jumpList.list.len
    e.typeKeys(":picker buffers<Enter>alpha.txt<Enter>")
    check e.shownFile == "alpha.txt"
    check e.state.jumpList.list.len == jumps
    e.typeKeys(":picker buffers<Enter>beta<Enter>")
    check e.state.jumpList.list.len == jumps + 1

  test "Opened from Insert's Ctrl-O, it goes back to Insert in what it opened":
    let e = newPickerEditor()
    e.typeKeys("i<C-o>:picker buffers<Enter>beta<Enter>")
    check not e.state.isPickerOverlay
    check e.shownFile == "beta.txt"
    check e.activeWindow.mode == EditorMode.Insert

  test "Closed from Insert's Ctrl-O, it goes back to Insert":
    let e = newPickerEditor()
    e.typeKeys("i<C-o>:picker buffers<Enter><Esc><Esc>")
    check not e.state.isPickerOverlay
    check e.shownFile == "alpha.txt"
    check e.activeWindow.mode == EditorMode.Insert

  test "The buffer opened shows in the window the picker was opened from":
    let e = newPickerEditor()
    e.typeKeys(":vnew<Enter>")
    let fresh = e.activeWindow
    e.typeKeys(":picker buffers<Enter>beta<Enter>")
    check e.activeWindow == fresh
    check fresh.tabBufferId == e.activeBuffer.id

suite "picker: the query":
  teardown:
    removeDir(dir)

  test "Ctrl-Q puts the next key in, even one the picker takes":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>a<C-q><C-v>")
    check e.state.isPickerOverlay
    check e.state.input.line.text == "a\x16"
    check e.windowManager.windows.len == 1

  test "Ctrl-R puts a register in":
    let e = newPickerEditor()
    check e.state.registers.setRegister('a', "beta", isLine = false).isOk
    e.typeKeys(":picker buffers<Enter><C-r>a<Enter>")
    check e.shownFile == "beta.txt"

  test "What a register puts in after a key that runs is not a split":
    # The keys after the Ctrl-N go on as keys, a line's end and a Ctrl-X
    # covered by the picker's Ctrl-Q, as a Ctrl-V covers them at the `:` line.
    let e = newPickerEditor()
    check e.state.registers.setRegister('a', "\x0e\x18b\nc", isLine = false).isOk
    e.typeKeys(":picker buffers<Enter><C-r>a")
    check e.state.isPickerOverlay
    check e.state.input.line.text == "\x18b\rc"
    check e.windowManager.windows.len == 1

  test "A paste goes into the query":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>")
    check e.handlePaste("gamma")
    check e.state.input.line.text == "gamma"
    e.typeKeys("<Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "A typed query goes into the history, opened or not":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<Enter>")
    e.typeKeys(":picker buffers<Enter>gam<Esc><Esc>")
    e.typeKeys(":picker buffers<Enter>alp<C-c>")
    check e.state.input.pickerHistory == @["alp", "gam", "beta"]

  test "An empty query does not go into the history":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter><Esc><Esc>")
    e.typeKeys(":picker buffers<Enter>x<Backspace><Enter>")
    check e.state.input.pickerHistory.len == 0

  test "A query only a register typed does not go into the history":
    let e = newPickerEditor()
    discard e.replay(":picker buffers<Enter>beta<Enter>")
    check e.state.input.pickerHistory.len == 0

  test "Enter typed after a mapping's query puts it in the history":
    let e = newPickerEditor()
    check e.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Normal, "Space f", "picker buffers -- beta"
    ).len == 0
    e.typeKeys("<Space>f<Enter>")
    check e.state.input.pickerHistory == @["beta"]

  test "A mapping's query goes in even if a mapped key opens it":
    # `cnoremap <C-x> <CR>`, then a typed Ctrl-x: the picker waited for a
    # key, as the `:` line does, for input() reads it as getcmdline does.
    let e = newPickerEditor()
    check e.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Normal, "Space f", "picker buffers -- beta"
    ).len == 0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Command, "C-x", "Enter", true
    ).len == 0
    e.typeKeys("<Space>f<C-x>")
    check e.shownFile == "beta.txt"
    check e.state.input.pickerHistory == @["beta"]

  test "A query opened while a mapping holds keys does not go in":
    # `nmap V :picker buffers -- beta<CR>s` and `cnoremap sx <CR>`, then a
    # typed `x`: the picker never waited, as `s` was still to be read.
    let e = newPickerEditor()
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "V", ":picker Space buffers Space - - Space beta Enter s",
      false,
    ).len == 0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Command, "s x", "Enter", true
    ).len == 0
    e.typeKeys("Vx")
    check e.shownFile == "beta.txt"
    check e.state.input.pickerHistory.len == 0

  test "Ctrl-Up recalls a query from the history":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<Esc><Esc>")
    e.typeKeys(":picker buffers<Enter><C-Up>")
    check e.state.input.line.text == "beta"

suite "picker: resume":
  teardown:
    removeDir(dir)

  test "It goes back to the query and the selection as they were left":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>alpha<C-n><Esc><Esc>")
    e.typeKeys(":picker resume<Enter>")
    check e.state.isPickerOverlay
    check e.state.input.line.text == "alpha"
    e.typeKeys("<Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "It opens in the window it was resumed in":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<Esc><Esc>")
    e.typeKeys(":vnew<Enter>")
    let fresh = e.activeWindow
    e.typeKeys(":picker resume<Enter><Enter>")
    check e.activeWindow == fresh
    check e.shownFile == "beta.txt"

  test "The buffers closed since it was left are gone from it":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<Esc><Esc>")
    check e.closeBuffer(e.bufferIdOf(files[1])).isOk
    e.typeKeys(":picker resume<Enter>")
    check e.state.picker.keys == @[files[2], files[0]]
    let beeps = e.state.beepCount
    e.typeKeys("<Enter>")
    check e.state.isPickerOverlay
    check e.state.beepCount > beeps

  test "The selection stays on its item when another goes":
    let e = newPickerEditor()
    # alpha is listed after beta, so its place in the list changes; moved
    # off it and back, the selection stays on it rather than the best.
    e.typeKeys(":picker buffers<Enter>a<C-n><C-p><Esc><Esc>")
    check e.state.lastPicker.selected.isSome
    check e.closeBuffer(e.bufferIdOf(files[1])).isOk
    e.typeKeys(":picker resume<Enter>")
    check e.state.picker.items.key(e.state.picker.rowItem(e.state.picker.selectedRow)) ==
      files[0]
    e.typeKeys("<C-n><Enter>")
    check e.shownFile == "gamma_alpha.txt"

  # No key reaches `:picker resume` with a picker open (the picker's mappings
  # run only keys, which must close it before a `:`), so these run it as a
  # command line would.
  test "Run on the one open, it keeps what was typed and its window":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>alp<Esc><Esc>")
    e.typeKeys(":picker resume<Enter>ha")
    check e.resumeNow()
    check e.state.isPickerOverlay
    check e.state.input.line.text == "alpha"
    check e.state.picker.origin == e.activeWindow
    e.typeKeys("<Enter>")
    check e.shownFile == "alpha.txt"

  test "Run on another, it takes that one back, closed first":
    let e = newPickerEditor()
    e.typeKeys(":picker<Enter><Esc><Esc>")
    e.typeKeys(":picker buffers<Enter>beta")
    let open = e.state.picker
    check e.resumeNow()
    check e.state.picker == open
    check e.state.input.line.text == "beta"

  test "Another one opened lets the last one go, and takes its place":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>bet<Esc><Esc>")
    check not e.state.lastPicker.isNil
    e.typeKeys(":picker buffers<Enter>")
    check e.state.lastPicker.isNil
    e.typeKeys("alp<Esc><Esc>")
    e.typeKeys(":picker resume<Enter>")
    check e.state.input.line.text == "alp"

  test "With no picker to go back to, it beeps":
    let e = newPickerEditor()
    let beeps = e.state.beepCount
    e.typeKeys(":picker resume<Enter>")
    check not e.state.isPickerOverlay
    check e.state.statusMessage == "No picker to resume"
    check e.state.beepCount > beeps

template withOldfiles(paths: openArray[string], body: untyped) =
  ## Run `body` with the cursor positions saved for `paths`, in that order.
  let stateDir = dir / "state"
  let hadStateHome = existsEnv("XDG_STATE_HOME")
  let stateHome = getEnv("XDG_STATE_HOME")
  putEnv("XDG_STATE_HOME", stateDir)
  try:
    createDir(stateDir / "moe")
    var records = newJObject()
    for path in paths:
      records[path] = %*{"line": 0, "column": 0}
    writeFile(stateDir / "moe" / "cursor_positions.json", $records)
    body
  finally:
    if hadStateHome:
      putEnv("XDG_STATE_HOME", stateHome)
    else:
      delEnv("XDG_STATE_HOME")

proc newOldfilesEditor(): Editor =
  ## An editor with the files written but none of them opened, so the list
  ## holds only what a test opens and what the record file has.
  createDir(dir)
  for f in files:
    writeFile(f, f.extractFilename & "\n")
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  newEditor(config)

suite "picker: oldfiles":
  teardown:
    removeDir(dir)

  test "The files the cursor positions were saved for, in the file's order":
    withOldfiles([files[2], files[1]]):
      let e = newOldfilesEditor()
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.items.len == 2
      check e.state.picker.targetOf(0).path == files[2]
      check e.state.picker.targetOf(1).path == files[1]
      e.typeKeys("<C-n><Enter>")
      check e.shownFile == "beta.txt"

  test "[Picker] ignore does not leave old files out":
    withOldfiles([files[0]]):
      let e = newOldfilesEditor()
      e.config.picker.ignore = @["*.txt"]
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.keys == @[files[0]]

  test "The files gone or no longer files are not listed, and stay saved":
    let gone = dir / "gone.txt"
    let sub = dir / "sub"
    withOldfiles([gone, files[1], sub, dir / "fifo"]):
      let e = newOldfilesEditor()
      createDir(sub)
      let fifo = dir / "fifo"
      check mkfifo(fifo.cstring, 0o600) == 0
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.keys == @[files[1]]
      # A save merges the session into the record and keeps the hidden ones.
      check updateCursorPositions(
        {storedFullName(files[1]): CursorPositionEntry(line: 1, column: 0)}.toTable
      ).isOk
      let saved = loadCursorPositions().get
      check storedFullName(gone) in saved
      check storedFullName(sub) in saved

  test "When none of them are there, it says so":
    withOldfiles([dir / "gone.txt"]):
      let e = newOldfilesEditor()
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.items.len == 0
      check e.state.picker.message == "None of the files edited before are there"

  test "The files removed since are gone from a resumed one":
    withOldfiles([files[2], files[1]]):
      let e = newOldfilesEditor()
      e.typeKeys(":picker oldfiles<Enter><Esc><Esc>")
      removeFile(files[2])
      e.typeKeys(":picker resume<Enter>")
      check e.state.picker.keys == @[files[1]]
      e.typeKeys("<Enter>")
      check e.shownFile == "beta.txt"

  test "A file opened and deleted comes first":
    withOldfiles([files[2]]):
      let e = newOldfilesEditor()
      e.typeKeys(":e " & files[0] & "<Enter>:bd<Enter>")
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.keys == @[files[0], files[2]]

  test "A file whose window was closed comes first":
    withOldfiles([files[2]]):
      let e = newOldfilesEditor()
      e.typeKeys(":sp " & files[0] & "<Enter>:q<Enter>")
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.keys == @[files[0], files[2]]

  test "This session's files come the last used first, ahead of the record's":
    withOldfiles([files[2]]):
      let e = newOldfilesEditor()
      e.typeKeys(":sp " & files[1] & "<Enter>:q<Enter>")
      e.typeKeys(":sp " & files[0] & "<Enter>:q<Enter>")
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.keys == @[files[0], files[1], files[2]]

  test "A file in the record and this session comes once, where this session puts it":
    withOldfiles([files[2], files[0]]):
      let e = newOldfilesEditor()
      e.typeKeys(":sp " & files[0] & "<Enter>:q<Enter>")
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.keys == @[files[0], files[2]]

  test "The window's own file is not listed, nor a message when that empties it":
    withOldfiles([files[1]]):
      let e = newOldfilesEditor()
      e.typeKeys(":e " & files[1] & "<Enter>")
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.items.len == 0
      check e.state.picker.message.len == 0

  test "A file of this session removed since is not listed":
    withOldfiles([files[2]]):
      let e = newOldfilesEditor()
      e.typeKeys(":sp " & files[0] & "<Enter>:q<Enter>")
      removeFile(files[0])
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.keys == @[files[2]]

  test "A temporary git file opened this session is not listed":
    withOldfiles([files[2]]):
      let e = newOldfilesEditor()
      let message = dir / "COMMIT_EDITMSG"
      writeFile(message, "subject\n")
      e.typeKeys(":sp " & message & "<Enter>:q<Enter>")
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.keys == @[files[2]]

  test "A file opened and deleted opens again where it was left":
    withOldfiles(newSeq[string]()):
      let e = newOldfilesEditor()
      writeFile(files[2], "one\ntwo\nthree\n")
      e.typeKeys(":e " & files[2] & "<Enter>jj:bd<Enter>")
      e.typeKeys(":picker oldfiles<Enter>")
      check e.state.picker.keys == @[files[2]]
      e.typeKeys("<Enter>")
      check e.shownFile == "gamma_alpha.txt"
      check e.state.cursor.line == 2

  test "None when the positions are not saved":
    let e = newPickerEditor()
    e.config.persist.cursorPosition = false
    e.typeKeys(":picker oldfiles<Enter>")
    check e.state.picker.items.len == 0
    check e.state.picker.message.len > 0

suite "picker: the screen":
  teardown:
    removeDir(dir)

  test "A box with the title, the query, the count and the matches marked":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta")
    var frame = newBuffer(80, 24)
    e.render(frame)
    var rows: seq[string]
    for y in 0 ..< 24:
      var row = ""
      for x in 0 ..< 80:
        row.add frame[x, y].symbol
      rows.add row
    let top = rows.find(rows.filterIt(" Buffers " in it)[0])
    check "> beta" in rows[top + 1]
    check "1/3" in rows[top + 1]
    check "├" in rows[top + 2]
    check "beta.txt" in rows[top + 3]
    check ".txt" notin rows[top + 4]
    # The cursor is at the end of the query.
    let row = e.state.screenCursor.y
    var line = ""
    for x in 0 ..< e.state.screenCursor.x:
      line.add frame[x, row].symbol
    check line.endsWith("> beta")
    # The `b` of the selected row is marked as a match.
    var marked = false
    for y in 0 ..< 24:
      for x in 0 ..< 80:
        if frame[x, y].style == getThemeStyle(EditorColorPairIndex.pickerMatchSel):
          marked = true
    check marked

  test "A match takes only the foreground, on the row's background":
    # After the editor, which sets the theme up.
    let e = newPickerEditor()
    let saved = themeColors
    var colors = saved
    colors[EditorColorPairIndex.pickerMatch].background =
      ThemeColor(rgb: Rgb(red: 255, green: 0, blue: 255))
    colors[EditorColorPairIndex.pickerMatchSel].background =
      ThemeColor(rgb: Rgb(red: 0, green: 255, blue: 255))
    setThemeColors(colors)
    defer:
      setThemeColors(saved)
    # `a` matches every buffer, the selected one too.
    e.typeKeys(":picker buffers<Enter>a")
    var frame = newBuffer(80, 24)
    e.render(frame)
    let
      match = getThemeStyle(EditorColorPairIndex.pickerMatch)
      matchSel = getThemeStyle(EditorColorPairIndex.pickerMatchSel)
      normal = getThemeStyle(EditorColorPairIndex.picker)
      current = getThemeStyle(EditorColorPairIndex.pickerSelection)
    var onRow, onSelected, matchBg = false
    for y in 0 ..< 24:
      for x in 0 ..< 80:
        let style = frame[x, y].style
        if style.bg == match.bg or style.bg == matchSel.bg:
          matchBg = true
        if style.fg == match.fg and style.bg == normal.bg:
          onRow = true
        if style.fg == matchSel.fg and style.bg == current.bg:
          onSelected = true
    check onRow
    check onSelected
    check not matchBg

  test "A match keeps a mark where its color is unreadable on the selected row":
    # After the editor, which sets the theme up.
    let
      e = newPickerEditor()
      (savedMode, saved) = (globalColorMode, themeColors)
    var colors = saved
    colors[EditorColorPairIndex.pickerSelection].foreground.rgb =
      Rgb(red: 255, green: 255, blue: 255)
    colors[EditorColorPairIndex.pickerSelection].background.rgb =
      Rgb(red: 96, green: 96, blue: 96)
    colors[EditorColorPairIndex.pickerMatchSel].foreground.rgb =
      Rgb(red: 255, green: 0, blue: 0)
    colors[EditorColorPairIndex.pickerMatchSel].background.rgb =
      Rgb(red: 0, green: 0, blue: 0)
    # Bold may not show, so it is not mark enough.
    colors[EditorColorPairIndex.pickerMatchSel].bold = true
    setColorMode(cmk16color)
    setThemeColors(colors)
    defer:
      setColorMode(savedMode)
      setThemeColors(saved)
    e.typeKeys(":picker buffers<Enter>a")
    var frame = newBuffer(80, 24)
    e.render(frame)
    let current = getThemeStyle(EditorColorPairIndex.pickerSelection)
    var plain, marked = false
    for y in 0 ..< 24:
      for x in 0 ..< 80:
        let cell = frame[x, y]
        if cell.style.bg == current.bg and cell.symbol != " ":
          if cell.style == current:
            plain = true
          elif cell.symbol == "a":
            marked = StyleModifier.Underline in cell.style.modifiers
    check plain
    check marked

  test "The box is drawn in the picker's own entries, not the popup's":
    # After the editor, which sets the theme up.
    let e = newPickerEditor()
    let saved = themeColors
    var colors = saved
    # Apart even in 256 colors, which the test terminal uses.
    const
      Fgs = [
        "#ff0000", "#00ff00", "#0000ff", "#ffff00", "#ff00ff", "#00ffff", "#ff8700",
        "#87ff00", "#ffafd7", "#d7af00",
      ]
      Bgs = [
        "#5f0000", "#005f00", "#00005f", "#5f5f00", "#5f005f", "#005f5f", "#875f00",
        "#5f8700", "#00875f", "#5f5f87",
      ]
    # The popup's apart from the editor's too, which the default theme has alike.
    for (_, popup) in PickerColorFallbacks:
      colors[popup] = ColorPair(
        foreground: ThemeColor(rgb: color.rgb("#ffffff")),
        background: ThemeColor(rgb: color.rgb("#870000")),
      )
    for i, (picker, _) in PickerColorFallbacks:
      colors[picker] = ColorPair(
        foreground: ThemeColor(rgb: color.rgb(Fgs[i])),
        background: ThemeColor(rgb: color.rgb(Bgs[i])),
      )
    setThemeColors(colors)
    defer:
      setThemeColors(saved)
    e.typeKeys(":picker buffers<Enter>a")
    var frame = newBuffer(80, 24)
    e.render(frame)
    const OnSurface = {
      EditorColorPairIndex.pickerBorder, EditorColorPairIndex.pickerTitle,
      EditorColorPairIndex.pickerDetail,
    }
    let surface = getThemeStyle(EditorColorPairIndex.picker).bg
    var
      seen: set[EditorColorPairIndex]
      corner = (x: -1, y: -1)
    for y in 0 ..< 24:
      for x in 0 ..< 80:
        let cell = frame[x, y]
        for (picker, popup) in PickerColorFallbacks:
          # The preview's entry falls back to the picker's own.
          if picker != EditorColorPairIndex.pickerPreview:
            check cell.style != getThemeStyle(popup)
          if cell.style.fg == getThemeStyle(picker).fg:
            seen.incl picker
            # Drawn on the picker's background, not the entry's own.
            if picker in OnSurface:
              check cell.style.bg == surface
        if cell.symbol == "┌" and corner.x < 0:
          corner = (x: x, y: y)
    check corner.x >= 0
    check frame[corner.x, corner.y].style.fg ==
      getThemeStyle(EditorColorPairIndex.pickerBorder).fg
    # The prompt mark, inside the box on its first row.
    let mark = frame[corner.x + 1, corner.y + 1]
    check mark.symbol == ">"
    check mark.style.fg == getThemeStyle(EditorColorPairIndex.pickerDetail).fg
    check seen >= {
      EditorColorPairIndex.picker, EditorColorPairIndex.pickerBorder,
      EditorColorPairIndex.pickerTitle, EditorColorPairIndex.pickerSelection,
      EditorColorPairIndex.pickerDetail,
    }

  test "A match takes the match entry's modifiers on the row's background":
    # After the editor, which sets the theme up.
    let e = newPickerEditor()
    let saved = themeColors
    var colors = saved
    colors[EditorColorPairIndex.pickerMatch].italic = true
    colors[EditorColorPairIndex.pickerMatchSel].italic = true
    setThemeColors(colors)
    defer:
      setThemeColors(saved)
    # `a` matches every buffer, the selected one too.
    e.typeKeys(":picker buffers<Enter>a")
    var frame = newBuffer(80, 24)
    e.render(frame)
    let
      match = getThemeStyle(EditorColorPairIndex.pickerMatch)
      matchSel = getThemeStyle(EditorColorPairIndex.pickerMatchSel)
      normal = getThemeStyle(EditorColorPairIndex.picker)
      current = getThemeStyle(EditorColorPairIndex.pickerSelection)
    var onRow, onSelected = false
    for y in 0 ..< 24:
      for x in 0 ..< 80:
        let style = frame[x, y].style
        if StyleModifier.Italic in style.modifiers:
          if style.fg == match.fg and style.bg == normal.bg:
            onRow = true
          if style.fg == matchSel.fg and style.bg == current.bg:
            onSelected = true
    check onRow
    check onSelected

  test "With no room for the box, none of it shows, nor the cursor":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta")
    var frame = newBuffer(80, 4)
    e.render(frame)
    for y in 0 ..< 4:
      var row = ""
      for x in 0 ..< 80:
        row.add frame[x, y].symbol
      check "Buffers" notin row
      check "> beta" notin row
    check not e.state.cursorVisible
    check e.state.isPickerOverlay

  test "The status line says PICKER":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>")
    var frame = newBuffer(80, 24)
    e.render(frame)
    var screen = ""
    for y in 0 ..< 24:
      for x in 0 ..< 80:
        screen.add frame[x, y].symbol
    check "PICKER" in screen

  test "A click under the picker moves nothing":
    let e = newPickerEditor()
    e.typeKeys("<C-w>v")
    let before = e.activeWindow
    e.typeKeys(":picker buffers<Enter>")
    var frame = newBuffer(80, 24)
    e.render(frame)
    check not e.handlePointerInput(initPointerInput(5, 70))
    check e.activeWindow == before
    check e.state.isPickerOverlay

  test "A viewer it opened over stays when it closes":
    let e = newPickerEditor()
    check e.executeCommandOverlay(":log") == roContinue
    require e.activeWindow.modeState.kind == mskLogViewer
    e.typeKeys(":picker buffers<Enter><Esc><Esc>")
    check e.activeWindow.modeState.kind == mskLogViewer

  test "A buffer gone since the list was made leaves the viewer as it was":
    let e = newPickerEditor()
    check e.executeCommandOverlay(":log") == roContinue
    require e.activeWindow.modeState.kind == mskLogViewer
    e.typeKeys(":picker buffers<Enter>beta")
    check e.closeBuffer(e.bufferIdOf(files[1])).isOk
    let beeps = e.state.beepCount
    e.typeKeys("<Enter>")
    check not e.state.isPickerOverlay
    check e.activeWindow.modeState.kind == mskLogViewer
    check e.state.statusMessage == "Buffer no longer available"
    check e.state.beepCount > beeps

  test "Opening an item from over a viewer leaves the viewer":
    let e = newPickerEditor()
    check e.executeCommandOverlay(":log") == roContinue
    e.typeKeys(":picker buffers<Enter>beta<Enter>")
    check e.activeWindow.mode == EditorMode.Normal
    check e.shownFile == "beta.txt"

suite "picker: [Picker] sortOrder":
  teardown:
    removeDir(dir)

  proc listRows(e: Editor): seq[string] =
    ## The rows of the list as drawn, top to bottom.
    var frame = newBuffer(80, 24)
    e.render(frame)
    let layout = e.state.pickerScreenLayout(80, 24)
    for y in layout.list.y ..< layout.list.y + layout.list.height:
      var row = ""
      for x in layout.list.x ..< layout.list.x + layout.list.width:
        row.add frame[x, y].symbol
      result.add row.strip

  test "Descending, the best is on the bottom row and the rest go up from it":
    let e = newPickerEditor()
    e.config.picker.sortOrder = psoDescending
    # alpha.txt ranks first for `alpha`, gamma_alpha.txt second.
    e.typeKeys(":picker buffers<Enter>alpha")
    let rows = e.listRows
    check rows[^1].endsWith("/alpha.txt")
    check rows[^2].endsWith("/gamma_alpha.txt")
    check rows[0 ..^ 3].allIt(it.len == 0)

  test "Descending, a message shows on the bottom row":
    let e = newPickerEditor()
    e.config.picker.sortOrder = psoDescending
    e.config.persist.cursorPosition = false
    e.typeKeys(":picker oldfiles<Enter>")
    let message = e.state.picker.message
    require message.len > 0
    let rows = e.listRows
    check rows[^1] == message
    check rows[0].len == 0

  test "Descending, Up and Down move up and down the screen":
    let e = newPickerEditor()
    e.config.picker.sortOrder = psoDescending
    e.typeKeys(":picker buffers<Enter>alpha<Up><Down><Up><Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "Descending, Down on the bottom row goes round to the top":
    let e = newPickerEditor()
    e.config.picker.sortOrder = psoDescending
    e.typeKeys(":picker buffers<Enter>alpha<Down><Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "Descending, Page Up and Page Down stop at the ends":
    let e = newPickerEditor()
    e.config.picker.sortOrder = psoDescending
    for start in ["", "<Up>"]:
      e.typeKeys(":picker buffers<Enter>alpha" & start & "<PageUp><Enter>")
      check e.shownFile == "gamma_alpha.txt"
      e.typeKeys(":picker buffers<Enter>alpha" & start & "<PageDown><Enter>")
      check e.shownFile == "alpha.txt"

  test "Descending, Ctrl-P goes up to the next best":
    let e = newPickerEditor()
    e.config.picker.sortOrder = psoDescending
    e.typeKeys(":picker buffers<Enter>alpha<C-p><Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "Ascending, the best is on the top row":
    let e = newPickerEditor()
    check e.config.picker.sortOrder == psoAscending
    e.typeKeys(":picker buffers<Enter>alpha")
    let rows = e.listRows
    check rows[0].endsWith("/alpha.txt")
    check rows[1].endsWith("/gamma_alpha.txt")

suite "picker: Normal mode":
  teardown:
    removeDir(dir)

  test "A typed Esc goes to it, the cursor on the last character":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta")
    check e.state.showsInsertCursor
    e.typeKeys("<Esc>")
    check e.state.isPickerOverlay
    check e.state.picker.normal
    check e.state.input.line.cursor == 3
    check not e.state.showsInsertCursor

  test "Esc, q and Ctrl-C close the picker":
    let e = newPickerEditor()
    for key in ["<Esc>", "q", "<C-c>"]:
      e.typeKeys(":picker buffers<Enter>bet<Esc>" & key)
      check not e.state.isPickerOverlay
      check e.state.lastPicker.query == "bet"
      check e.shownFile == "alpha.txt"

  test "Ctrl-C in Insert closes it at once":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>bet<C-c>")
    check not e.state.isPickerOverlay

  test "Enter opens the selected item":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<Esc><Enter>")
    check not e.state.isPickerOverlay
    check e.shownFile == "beta.txt"

  test "j and k move through the list, round from the ends":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>alpha<Esc>j<Enter>")
    check e.shownFile == "gamma_alpha.txt"
    e.typeKeys(":picker buffers<Enter>alpha<Esc>k<Enter>")
    check e.shownFile == "gamma_alpha.txt"
    e.typeKeys(":picker buffers<Enter>alpha<Esc>jk<Enter>")
    check e.shownFile == "alpha.txt"

  test "The picker's own keys still move through the list":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>alpha<Esc><Down><Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "gg and G select the top and the bottom rows":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>alpha<Esc>G<Enter>")
    check e.shownFile == "gamma_alpha.txt"
    e.typeKeys(":picker buffers<Enter>alpha<Esc>Ggg<Enter>")
    check e.shownFile == "alpha.txt"

  test "Descending, gg and G go by the screen":
    let e = newPickerEditor()
    e.config.picker.sortOrder = psoDescending
    e.typeKeys(":picker buffers<Enter>alpha<Esc>gg<Enter>")
    check e.shownFile == "gamma_alpha.txt"
    e.typeKeys(":picker buffers<Enter>alpha<Esc>ggG<Enter>")
    check e.shownFile == "alpha.txt"

  test "Ctrl-D and Ctrl-U move half a page, stopping at the ends":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>alpha<Esc><C-d><C-d><Enter>")
    check e.shownFile == "gamma_alpha.txt"
    e.typeKeys(":picker buffers<Enter>alpha<Esc><C-d><C-u><C-u><Enter>")
    check e.shownFile == "alpha.txt"

  test "An edit to the query changes the list":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>gammx<Esc>xaa<Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "i goes back to Insert, where Esc goes to Normal again":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>bt<Esc>ie")
    check not e.state.picker.normal
    check e.state.showsInsertCursor
    check e.state.input.line.text == "bet"
    e.typeKeys("<Esc>")
    check e.state.picker.normal
    check e.state.isPickerOverlay

  test "dd empties the query and cc types it anew":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>zzz<Esc>dd")
    check e.state.input.line.text == ""
    check e.state.picker.normal
    e.typeKeys("ccbeta<Enter>")
    check e.shownFile == "beta.txt"

  test "Esc ends a pending d, leaving the picker open":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<Esc>d<Esc>")
    check e.state.isPickerOverlay
    check e.state.picker.pendingKeys == ""
    check e.state.input.line.text == "beta"
    e.typeKeys("<Esc>")
    check not e.state.isPickerOverlay

  test "A move through the list ends a pending d":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>alpha<Esc>d<Down>")
    check e.state.picker.pendingKeys == ""
    e.typeKeys("h")
    check e.state.input.line.text == "alpha"

  test "A key it does not know beeps":
    let e = newPickerEditor()
    let beeps = e.state.beepCount
    e.typeKeys(":picker buffers<Enter>beta<Esc>z")
    check e.state.beepCount > beeps
    check e.state.isPickerOverlay

  test "Resumed, it is in Insert":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<Esc>q")
    e.typeKeys(":picker resume<Enter>")
    check e.state.isPickerOverlay
    check not e.state.picker.normal
    check e.state.input.line.text == "beta"

  test "No mappings apply in it":
    let e = newPickerEditor()
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "j", "g j", true).len ==
      0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Esc", ": n o h Enter", true
    ).len == 0
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Command, "j k", "Esc", true).len ==
      0
    e.typeKeys(":picker buffers<Enter>alpha<Esc>jk")
    check e.state.isPickerOverlay
    check e.state.picker.normal
    e.typeKeys("d<Esc>")
    check e.state.input.line.text == "alpha"
    e.typeKeys("j<Esc>")
    check not e.state.isPickerOverlay
    check e.shownFile == "alpha.txt"

  test "Ctrl-J moves down, Enter opens":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>alpha<Esc><C-j>")
    check e.state.isPickerOverlay
    e.typeKeys("<Enter>")
    check e.shownFile == "gamma_alpha.txt"

  test "A list key after a pending d beeps and does not move":
    let e = newPickerEditor()
    let beeps = e.state.beepCount
    e.typeKeys(":picker buffers<Enter>alpha<Esc>d<Down>")
    check e.state.beepCount > beeps
    check e.state.picker.pendingKeys == ""
    e.typeKeys("<Enter>")
    check e.shownFile == "alpha.txt"

  test "Enter after a pending g beeps and does not open":
    let e = newPickerEditor()
    let beeps = e.state.beepCount
    e.typeKeys(":picker buffers<Enter>beta<Esc>g<Enter>")
    check e.state.beepCount > beeps
    check e.state.isPickerOverlay
    check e.state.picker.pendingKeys == ""
    e.typeKeys("<Enter>")
    check e.shownFile == "beta.txt"

  test "Ctrl-Up recalls a query, the cursor on a character":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<Esc><Esc>")
    e.typeKeys(":picker buffers<Enter><Esc><C-Up>")
    check e.state.picker.normal
    check e.state.input.line.text == "beta"
    check e.state.input.line.cursor == 3

  test "Ctrl-Up recalls by the whole query, and Ctrl-Down puts it back":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>abc<Esc><Esc>")
    e.typeKeys(":picker buffers<Enter>alpha<Esc><Esc>")
    e.typeKeys(":picker buffers<Enter>ab<Esc><C-Up>")
    check e.state.input.line.text == "abc"
    check e.state.input.line.cursor == 2
    e.typeKeys("<C-Down>")
    check e.state.input.line.text == "ab"
    check e.state.input.line.cursor == 1

  test "With no preview, Shift-Up recalls a query":
    let e = newPickerEditor()
    e.config.picker.preview = false
    e.typeKeys(":picker buffers<Enter>beta<Esc><Esc>")
    e.typeKeys(":picker buffers<Enter>x<Esc><S-Up>")
    check e.state.input.line.text == "beta"

  test "A history key after a pending d beeps and recalls nothing":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta<Esc><Esc>")
    let beeps = e.state.beepCount
    e.typeKeys(":picker buffers<Enter><Esc>d<C-Up>")
    check e.state.beepCount > beeps
    check e.state.picker.pendingKeys == ""
    check e.state.input.line.text == ""

  test "A paste in Normal mode leaves the cursor on a character":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter><Esc>")
    check e.handlePaste("beta")
    check e.state.input.line.text == "beta"
    check e.state.input.line.cursor == 3

  test "A paste in Normal mode goes after the character under the cursor":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>foo<Esc>")
    check e.handlePaste("bar")
    check e.state.picker.normal
    check e.state.input.line.text == "foobar"
    check e.state.input.line.cursor == 5

  test "A click or a scroll ends a pending d or g":
    let e = newPickerEditor()
    e.config.standard.mouse = true
    e.typeKeys(":picker buffers<Enter>foo<Esc>d")
    var frame = newBuffer(80, 24)
    e.render(frame)
    check not e.handlePointerInput(initPointerInput(5, 10))
    check e.state.picker.pendingKeys == ""
    e.typeKeys("d")
    check e.state.input.line.text == "foo"
    e.typeKeys("<Esc>g")
    discard e.handleScrollInput(initScrollInput(5, 10, 3))
    check e.state.picker.pendingKeys == ""
    check e.state.isPickerOverlay

  test "A paste after a pending d beeps and pastes nothing":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>foo<Esc>d")
    let beeps = e.state.beepCount
    check e.handlePaste("bar")
    check e.state.beepCount > beeps
    check e.state.picker.pendingKeys == ""
    check e.state.input.line.text == "foo"

  test "A recording replays the d a paste ended as ended":
    let e = newPickerEditor()
    e.typeKeys("qa:picker buffers<Enter>foo<Esc>d")
    check e.handlePaste("bar")
    e.typeKeys("d<C-c>q")
    check e.state.lastPicker.query == "foo"
    e.typeKeys("@a")
    check e.state.lastPicker.query == "foo"

  test "The status line and the pending keys show Normal mode":
    let e = newPickerEditor()
    e.typeKeys(":picker buffers<Enter>beta")
    check e.statusModeLabel == "PICKER"
    e.typeKeys("<Esc>d")
    check e.statusModeLabel == "PICKER NORMAL"
    check e.pendingKeys == "d"
