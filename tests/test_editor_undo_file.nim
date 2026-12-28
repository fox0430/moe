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

## The undofile kept for a file buffer: written on save, read on open.

import std/[unittest, options, os, deques, sequtils, strutils, monotimes, times]

import pkg/results

import ../src/moepkg/[editor, buffer, config, config_loader, logger, message_log]
import
  ../src/moepkg/
    [undo_file_store, undo_file_format, editor_file, editor_reload, editor_undo_file]
import
  ../src/moepkg/
    [config_mode, editor_buffers, editor_frame, editor_substitute, piped_stdin]
import ../src/moepkg/command_line/substitute_parser
import ../src/moepkg/[editor_config_reload, setting_options]
import ../src/moepkg/command_handlers/[editor_ops, handler_result]
import ../src/moepkg/command_handlers/option_ops {.all.}

proc scratch(name: string): string =
  result = getTempDir() / "moe_editor_undo_file_test" / name
  removeDir(result)
  createDir(result)

proc undoEditor(undoDir: string, on = true, backend = bbcAuto): Editor =
  var config = newEditorConfig()
  config.standard.undoFile = on
  config.standard.undoDir = undoDir
  config.bufferBackend = BufferBackendConfig(kind: backend)
  newEditor(config, newValidationResult())

proc text(b: TextBuffer): string =
  for i in 0 ..< b.len:
    if i > 0:
      result.add '\n'
    result.add b.getLine(i)

proc warnings(msg: string): int =
  getMessageLog().countIt(msg in it)

proc saveWarnings(e: Editor, b: TextBuffer): seq[string] =
  let saved = e.saveFile(b)
  check saved.isOk
  saved.get.warnings

proc writeWithHistory(undoDir, file: string) =
  ## `file` of "one\nx" with an undofile that takes "x" back.
  writeFile(file, "one\n")
  let e = undoEditor(undoDir)
  check e.loadFile(file).isOk
  check e.activeBuffer.insert(1, "x").isOk
  check e.saveFile(e.activeBuffer).isOk
  check fileExists(undoFilePath(undoDir, file))

proc takeInFromDisk(e: Editor) =
  ## Look at the open files now rather than at the next poll.
  e.state.timing.lastFileModCheck = getMonoTime() - initDuration(hours = 1)
  e.maybeReloadExternallyModifiedFile()

suite "Editor - undofile":
  test "a save keeps the history and the next open takes it up":
    let dir = scratch("roundtrip")
    let file = dir / "a.txt"
    writeFile(file, "one\ntwo\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, "middle").isOk
    check b.replaceLine(0, "ONE").isOk
    check e.saveFile(b).isOk
    check fileExists(undoFilePath(dir / "undo", file))

    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    let r = again.activeBuffer
    check r.text == "ONE\nmiddle\ntwo"
    check not r.isModified
    check r.undo().isOk
    check r.text == "one\nmiddle\ntwo"
    check r.undo().isOk
    check r.text == "one\ntwo"
    check r.isModified
    check r.redo(2).isOk
    check not r.isModified

  test "off, nothing is written":
    let dir = scratch("off")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo", on = false)
    check e.loadFile(file).isOk
    check e.activeBuffer.insert(1, "x").isOk
    check e.saveFile(e.activeBuffer).isOk
    check not dirExists(dir / "undo")

  test "a file changed since has no history, as in Vim":
    let dir = scratch("changed")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let kept = readFile(undoFilePath(dir / "undo", file))
    for now in ["zero\none\n  x\nend\n", "one\n", "nothing\nin\ncommon\n", ""]:
      checkpoint now
      writeFile(file, now)
      let e = undoEditor(dir / "undo")
      clearMessageLog()
      check e.loadFile(file).isOk
      e.tick()
      check not e.activeBuffer.hasUndoHistory
      check warnings("Undo file") == 0
      # A save with nothing done writes nothing.
      check e.saveFile(e.activeBuffer).isOk
      check readFile(undoFilePath(dir / "undo", file)) == kept
    # The text it was written for is back.
    writeFile(file, "one\nx\n")
    let back = undoEditor(dir / "undo")
    check back.loadFile(file).isOk
    check back.activeBuffer.undoStack.len == 1

  test "a file made anew under the same name does not undo to the old one":
    let dir = scratch("made-anew")
    let file = dir / "COMMIT_EDITMSG"
    const Template = "\n# Please enter the commit message.\n"
    writeFile(file, Template)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    check e.activeBuffer.replaceLine(0, "first").isOk
    check e.saveFile(e.activeBuffer).isOk
    writeFile(file, Template)
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check not again.activeBuffer.hasUndoHistory

  test "an unrecorded change is said to keep the history from being saved, once":
    let dir = scratch("drift")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, "x").isOk
    check e.saveFile(b).isOk
    check fileExists(undoFilePath(dir / "undo", file))
    b.markUnrecordedChange()
    check e.saveWarnings(b) ==
      @[b.bufferName.get & ": Undo history not saved: it no longer fits the text"]
    check e.saveWarnings(b).len == 0

  test "a write that cannot go says so once":
    let dir = scratch("unwritable")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    # A file where the directory should be.
    writeFile(dir / "undo", "")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    check e.activeBuffer.insert(1, "x").isOk
    let said = e.saveWarnings(e.activeBuffer)
    check said.len == 1
    check "Undo history not saved" in said[0]
    check e.activeBuffer.insert(1, "y").isOk
    check e.saveWarnings(e.activeBuffer).len == 0

  test "a write that cannot go is shown below the save's own message":
    let dir = scratch("shown")
    writeFile(dir / "undo", "")
    for how in ["w", "wa", "auto"]:
      let file = dir / (how & ".txt")
      writeFile(file, "one\n")
      let e = undoEditor(dir / "undo")
      check e.loadFile(file).isOk
      check e.activeBuffer.insert(1, "x").isOk
      case how
      of "w":
        e.processSaveResult(HandlerResult(kind: hrSave), e.activeBuffer)
      of "wa":
        e.processSaveAllResult(HandlerResult(kind: hrSaveAll))
      else:
        e.config.autoSave.enable = true
        e.config.autoSave.interval = 1
        e.state.timing.lastAutoSave = getMonoTime() - initDuration(hours = 1)
        e.autoSave()
      checkpoint how & ": " & e.state.statusMessage
      let lines = e.state.statusMessage.splitLines
      check "aved: " in lines[0]
      check lines.len == 2
      check "Undo history not saved" in lines[^1]

  test "with popups on, every save shows its warning in one":
    let dir = scratch("popup")
    writeFile(dir / "undo", "")
    for how in ["w", "wa", "wq"]:
      let file = dir / (how & ".txt")
      writeFile(file, "one\n")
      let e = undoEditor(dir / "undo")
      e.config.notification.popupNotifications = true
      check e.loadFile(file).isOk
      check e.activeBuffer.insert(1, "x").isOk
      case how
      of "w":
        e.processSaveResult(HandlerResult(kind: hrSave), e.activeBuffer)
      of "wa":
        e.processSaveAllResult(HandlerResult(kind: hrSaveAll))
      else:
        e.reportQuitWrite(e.writeForQuit(HandlerResult(kind: hrSaveAndQuit)).get)
      checkpoint how & ": " & e.state.statusMessage
      check "Undo history not saved" notin e.state.statusMessage
      check e.state.notificationPopup.queue.len == 1
      check "Undo history not saved" in e.state.notificationPopup.queue[0].message

  test "a warning of the undofile leaves what the status line says":
    let dir = scratch("below")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    createDir(dir / "undo")
    writeFile(undoFilePath(dir / "undo", file), "mine")
    check e.loadFile(file).isOk
    e.state.statusMessage = "Error: something else"
    e.tick()
    let lines = e.state.statusMessage.splitLines
    check lines[0] == "Error: something else"
    check "Undo file is broken" in lines[^1]

  test "a save in Insert keeps what was typed as one entry":
    let dir = scratch("insert")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.beginTransaction("insert").isOk
    check b.insertText(BufferPosition(line: 0, column: 3), "!").isOk
    check b.insertText(BufferPosition(line: 0, column: 4), "?").isOk
    check e.saveFile(b).isOk
    check b.inTransaction

    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    let r = again.activeBuffer
    check r.text == "one!?"
    check r.undo().isOk
    check r.text == "one"
    check r.undoStack.len == 0

  test "a read with the history already there reads nothing":
    let dir = scratch("kept")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    check e.activeBuffer.insert(1, "x").isOk
    check e.saveFile(e.activeBuffer).isOk
    let entries = e.activeBuffer.undoStack.len
    e.readUndoFileFor(e.activeBuffer)
    check e.activeBuffer.undoStack.len == entries

  test "edits after an unrecorded change are kept, and what lies past it is not":
    let dir = scratch("drift-edited")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, "x").isOk
    b.markUnrecordedChange()
    check b.insert(2, "y").isOk
    check e.saveWarnings(b) ==
      @[
        b.bufferName.get &
          ": Undo history saved in part: the rest no longer fits the text"
      ]

    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    let r = again.activeBuffer
    check r.undoStack.len == 1
    check r.undo().isOk
    check r.text == "one\nx"

  test "a file read again takes the history up again":
    let dir = scratch("reread")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, "x").isOk
    check e.saveFile(b).isOk
    check b.insert(2, "not saved").isOk
    check e.reloadCurrentFile().isOk
    check b.text == "one\nx"
    check b.undoStack.len == 1
    check b.undo().isOk
    check b.text == "one"

  test "a copy written elsewhere leaves both undofiles alone":
    let dir = scratch("copy")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    check e.activeBuffer.insert(1, "x").isOk
    check e.saveFile(e.activeBuffer, some(dir / "b.txt")).isOk
    check readFile(dir / "b.txt") == "one\nx\n"
    check not fileExists(undoFilePath(dir / "undo", file))
    check not fileExists(undoFilePath(dir / "undo", dir / "b.txt"))

  test "a limit keeps the entries nearest the text":
    let dir = scratch("limit")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    e.config.standard.undoFileMaxEntries = 2
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    for i in 1 .. 3:
      check b.insert(i, $i).isOk
    check e.saveWarnings(b).len == 0

    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    let r = again.activeBuffer
    check r.undoStack.len == 2
    check r.undo(2).isOk
    check r.text == "one\n1"

  test "a limit keeps the entries nearest the text on both sides":
    let dir = scratch("limit-sides")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    e.config.standard.undoFileMaxEntries = 2
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    for i in 1 .. 5:
      check b.insert(i, $i).isOk
    check b.undo(2).isOk
    check e.saveFile(b).isOk

    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    let r = again.activeBuffer
    check r.undoStack.len == 1
    check r.redoStack.len == 1
    check r.undo().isOk
    check r.text == "one\n1\n2"

  test "a warning is not lost under what the build says":
    let dir = scratch("build")
    let file = dir / "a.nim"
    writeFile(file, "discard\n")
    writeFile(dir / "undo", "")
    let e = undoEditor(dir / "undo")
    e.config.buildOnSave.enable = true
    e.config.buildOnSave.command = some("true")
    check e.loadFile(file).isOk
    check e.activeBuffer.insert(1, "discard").isOk
    e.processSaveResult(HandlerResult(kind: hrSave), e.activeBuffer)
    checkpoint e.state.statusMessage
    check "uild" in e.state.statusMessage.splitLines[0]
    check "Undo history not saved" in e.state.statusMessage

  test "a problem reading the undo file is logged once":
    let dir = scratch("log")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    createDir(dir / "undo")
    writeFile(undoFilePath(dir / "undo", file), "mine")

    let
      oldDir = getCurrentDir()
      oldLogger = getGlobalLogger()
    setCurrentDir(dir)
    let fileLogger = initLogger(enabled = true, clearOnStart = true)
    setCurrentDir(oldDir)
    setGlobalLogger(fileLogger)
    try:
      check e.loadFile(file).isOk
      e.tick()
    finally:
      setGlobalLogger(oldLogger)
      fileLogger.close()
    let log =
      readFile(dir / "moe-debug.log").splitLines.filterIt("Undo file is broken" in it)
    check log.len == 1
    check log[0].count(undoFilePath(dir / "undo", file)) == 1
    check ("(of " & file & ")") in log[0]

  test "a file that is not an undo file is left in place, and said so once":
    let dir = scratch("foreign")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    createDir(dir / "undo")
    writeFile(undoFilePath(dir / "undo", file), "mine")
    clearMessageLog()
    check e.loadFile(file).isOk
    # As the command that opened it does, then the next frame.
    e.state.statusMessage = "Opened: a.txt"
    e.tick()
    check "Undo file is broken" in e.state.statusMessage
    check undoFilePath(dir / "undo", file) in e.state.statusMessage
    check warnings("Undo file is broken") == 1
    check e.activeBuffer.insert(1, "x").isOk
    check e.saveWarnings(e.activeBuffer) ==
      @[
        e.activeBuffer.bufferName.get & ": Undo history not saved: Not an undo file: " &
          undoFilePath(dir / "undo", file)
      ]
    check e.saveWarnings(e.activeBuffer).len == 0
    check readFile(undoFilePath(dir / "undo", file)) == "mine"

  test "turned on with a file open, its undofile is taken up and kept":
    let dir = scratch("turned-on")
    for how in ["set", "config"]:
      let file = dir / (how & ".txt")
      writeWithHistory(dir / "undo", file)
      let e = undoEditor(dir / "undo", on = false)
      check e.loadFile(file).isOk
      let b = e.activeBuffer
      check b.undoStack.len == 0
      if how == "set":
        e.setBoolOption(bsoUndoFile, true, b)
      else:
        var config = newEditorConfig()
        config.standard.undoFile = true
        config.standard.undoDir = dir / "undo"
        e.applyConfigSettings(config)
      checkpoint how
      check b.undoStack.len == 1
      check not b.isModified
      check e.saveFile(b).isOk
      check fileExists(undoFilePath(dir / "undo", file))
      check b.undo().isOk
      check b.text == "one"

  test "turned on over edits, the undofile is not taken up":
    let dir = scratch("turned-on-edited")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo", on = false)
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    # The text of the undofile again, but with no history that leads to it.
    b.markUnrecordedChange()
    e.setBoolOption(bsoUndoFile, true, b)
    check b.undoStack.len == 0
    check b.isModified

  test "taking the history up is no change of the text":
    let dir = scratch("same-version")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo", on = false)
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    let version = b.contentVersion
    e.config.standard.undoFile = true
    e.readUndoFileFor(b)
    check b.undoStack.len == 1
    check b.contentVersion == version
    check b.undo().isOk
    check b.contentVersion > version

  test "turned on while being edited, the undofile is not taken up":
    let dir = scratch("turned-on-editing")
    for how in ["insert", "preview"]:
      checkpoint how
      let file = dir / (how & ".txt")
      writeWithHistory(dir / "undo", file)
      let e = undoEditor(dir / "undo", on = false)
      check e.loadFile(file).isOk
      let b = e.activeBuffer
      if how == "insert":
        # Typed and taken back: the text is as saved, the edit still open.
        check b.beginTransaction("insert").isOk
        check b.insertText(BufferPosition(line: 0, column: 0), "?").isOk
        check b.deleteRange(
          BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 0)
        ).isOk
      else:
        e.startSubstitutePreview()
        e.updateSubstitutePreview("one", "two", SubstituteFlags())
      e.setBoolOption(bsoUndoFile, true, b)
      check b.undoStack.len == 0
      if how == "insert":
        check b.insertText(BufferPosition(line: 0, column: 0), "!").isOk
        check b.commitTransaction().isOk
        check b.undoStack.len == 1
      else:
        e.cancelSubstitutePreview()
        check b.text == "one\nx"

  test "turned on in an Insert with nothing typed, the undofile is taken up":
    let dir = scratch("turned-on-untyped")
    for backend in [bbcGapBuffer, bbcPieceTable]:
      checkpoint $backend
      let file = dir / ($backend & ".txt")
      writeWithHistory(dir / "undo", file)
      let e = undoEditor(dir / "undo", on = false, backend = backend)
      check e.loadFile(file).isOk
      let b = e.activeBuffer
      let at = BufferPosition(line: 1, column: 1)
      check b.beginTransaction("insert", some(at)).isOk
      e.setBoolOption(bsoUndoFile, true, b)
      check b.undoStack.len == 1
      check b.inTransaction
      check not b.isModified
      check b.insertText(at, "!").isOk
      check b.commitTransaction().isOk
      check b.undoStack.len == 2
      check e.saveFile(b).isOk

      let again = undoEditor(dir / "undo")
      check again.loadFile(file).isOk
      let r = again.activeBuffer
      check r.undoStack.len == 2
      check r.undo().isOk
      check r.text == "one\nx"
      check r.undo().isOk
      check r.text == "one"

  test "a file missing when opened takes its history up when it is back":
    let dir = scratch("back")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    for on in [true, false]:
      checkpoint $on
      moveFile(file, dir / "away")
      let e = undoEditor(dir / "undo", on)
      check e.loadFile(file).isOk
      moveFile(dir / "away", file)
      e.state.timing.lastFileModCheck = getMonoTime() - initDuration(hours = 1)
      e.maybeReloadExternallyModifiedFile()
      let b = e.activeBuffer
      check b.text == "one\nx"
      check not b.isModified
      check b.undoStack.len == (if on: 1 else: 0)
      if on:
        check b.undo().isOk
        check b.text == "one"

  test "a file that comes back empty takes what is written then as a change":
    let dir = scratch("back-empty")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    removeFile(file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    # Seen between being made and being written.
    for text in ["", "one\nx\n"]:
      writeFile(file, text)
      e.state.timing.lastFileModCheck = getMonoTime() - initDuration(hours = 1)
      e.maybeReloadExternallyModifiedFile()
    let b = e.activeBuffer
    check b.text == "one\nx"
    # The empty text was the first read, so the rest came as a change to it.
    check b.undoStack.len == 1
    check b.undo().isOk
    check b.text == ""

  test "an empty file made under an empty buffer is no reload":
    let dir = scratch("made-empty")
    let file = dir / "a.txt"
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    e.state.statusMessage = ""
    writeFile(file, "")
    e.takeInFromDisk()
    check e.state.statusMessage == ""
    check not e.activeBuffer.isModified
    # The file was seen: a save is not refused as over an unread one.
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "x").isOk
    check e.saveFile(e.activeBuffer).isOk

  test "a file that comes back leaves edits made and undone their history":
    let dir = scratch("back-edited")
    let file = dir / "a.txt"
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insertText(BufferPosition(line: 0, column: 0), "mine").isOk
    check b.undo().isOk
    writeFile(file, "one\n")
    e.takeInFromDisk()
    check b.text == "one"
    check b.undoStack.len == 1

  test "text whose file was missing is not lost when the file is back":
    let dir = scratch("back-text")
    let file = dir / "a.txt"
    let e = undoEditor(dir / "undo", on = false)
    # Piped text has no history, and is on no disk once its file is gone.
    e.openPipedText(PipedText(text: "mine\n"), show = true, readonly = false)
    let b = e.activeBuffer
    check e.saveFile(b, some(file)).isOk
    check not b.hasUndoHistory
    removeFile(file)
    b.noteFileStamp(file)
    writeFile(file, "other\n")
    e.takeInFromDisk()
    check b.text == "other"
    check b.undo().isOk
    check b.text == "mine"

  test "a broken undofile of the same text is replaced":
    let dir = scratch("broken")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let path = undoFilePath(dir / "undo", file)
    var data = readFile(path)
    data[^1] = char(ord(data[^1]) xor 1)
    writeFile(path, data)
    check decodeHeader(data).isOk
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.undoStack.len == 0
    check b.insert(2, "y").isOk
    check b.undo().isOk
    check e.saveFile(b).isOk
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.redoStack.len == 1

  test "an undofile written under the highest limit can be read":
    var found = false
    for item in newConfigModeState(newEditorConfig()).items:
      if item.kind == cvkInt and item.displayName == "undoFileMaxBytes":
        found = true
        check MaxReadBytes >= item.intMax + 64 * 1024
    check found

  test "the undofile of a directory set later is taken up and kept":
    let dir = scratch("other-dir")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "typo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.undoStack.len == 0
    var config = newEditorConfig()
    config.standard.undoFile = true
    config.standard.undoDir = dir / "undo"
    e.applyConfigSettings(config)
    check b.undoStack.len == 1
    check e.saveFile(b).isOk
    check fileExists(undoFilePath(dir / "undo", file))

  test "a text ending in an empty line takes the history up":
    let dir = scratch("empty-last")
    let file = dir / "a.txt"
    writeFile(file, "foo\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.replaceLine(0, "foo!").isOk
    check b.insert(1, "").isOk
    check e.saveFile(b).isOk
    check readFile(file) == "foo!\n\n"

    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    let r = again.activeBuffer
    check r.text == "foo!\n"
    check r.undoStack.len == 2
    check r.undo(2).isOk
    check r.text == "foo"

  test "undofile does not change how a file without a final newline is written":
    # The next read has a line less, so another text, as with Vim's 'nofixeol'.
    for on in [false, true]:
      let dir = scratch("no-eol")
      let file = dir / "a.txt"
      writeFile(file, "foo")
      let e = undoEditor(dir / "undo", on)
      check e.loadFile(file).isOk
      check e.activeBuffer.insert(1, "").isOk
      check e.saveFile(e.activeBuffer).isOk
      check readFile(file) == "foo\n"
      let again = undoEditor(dir / "undo", on)
      check again.loadFile(file).isOk
      check again.activeBuffer.undoStack.len == 0

  test "a file rewritten after the save keeps its history once reloaded":
    let dir = scratch("formatted")
    for reloads in [true, false]:
      checkpoint $reloads
      let file = dir / ($reloads & ".txt")
      writeWithHistory(dir / "undo", file)
      let e = undoEditor(dir / "undo")
      e.config.standard.liveReloadOfFile = reloads
      check e.loadFile(file).isOk
      check e.activeBuffer.insert(2, "y").isOk
      check e.saveFile(e.activeBuffer).isOk
      writeFile(file, "one\n  x\ny\n")
      e.takeInFromDisk()
      check e.activeBuffer.text == (if reloads: "one\n  x\ny" else: "one\nx\ny")

      let again = undoEditor(dir / "undo")
      check again.loadFile(file).isOk
      let r = again.activeBuffer
      check r.undoStack.len == (if reloads: 3 else: 0)
      if reloads:
        check r.undo().isOk
        check r.text == "one\nx\ny"
        check r.undo(2).isOk
        check r.text == "one"

  test "a reload whose undofile cannot be written says so":
    let dir = scratch("formatted-unwritable")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    removeDir(dir / "undo")
    writeFile(dir / "undo", "")
    writeFile(file, "one\n  x\n")
    e.takeInFromDisk()
    e.tick()
    check "Undo history not saved" in e.state.statusMessage

  test "a reload leaves an undofile of a newer form another moe wrote":
    let dir = scratch("newer-replaced")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let path = undoFilePath(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    var data = readFile(path)
    data[UndoFileMagic.len] = char(UndoFileVersion + 1)
    removeFile(path)
    writeFile(path, data)
    writeFile(file, "one\n  x\n")
    e.takeInFromDisk()
    check e.activeBuffer.text == "one\n  x"
    check readFile(path) == data

  test "a file another moe saved keeps the undofile that one wrote":
    let dir = scratch("other-moe")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let other = undoEditor(dir / "undo")
    check other.loadFile(file).isOk
    for i in 2 .. 3:
      check other.activeBuffer.insert(i, $i).isOk
    check other.saveFile(other.activeBuffer).isOk
    let written = readFile(undoFilePath(dir / "undo", file))
    e.takeInFromDisk()
    check e.activeBuffer.text == "one\nx\n2\n3"
    check readFile(undoFilePath(dir / "undo", file)) == written

  test "a formatter run on another moe's save leaves the undofile that one wrote":
    let dir = scratch("other-moe-formatted")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let other = undoEditor(dir / "undo")
    check other.loadFile(file).isOk
    for i in 2 .. 3:
      check other.activeBuffer.insert(i, $i).isOk
    check other.saveFile(other.activeBuffer).isOk
    writeFile(file, "one\n  x\n2\n3\n")
    # The one that did not save sees it first.
    e.takeInFromDisk()
    check e.activeBuffer.text == "one\n  x\n2\n3"
    other.takeInFromDisk()
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.undoStack.len == 4

  test "a file that keeps changing has its undofile written each time":
    let dir = scratch("keeps-changing")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    for i, text in ["one\nx\n1\n", "one\nx\n1\n2\n", "one\nx\n1\n2\n3\n"]:
      writeFile(file, text)
      e.takeInFromDisk()
      let again = undoEditor(dir / "undo")
      check again.loadFile(file).isOk
      check again.activeBuffer.undoStack.len == i + 2

  test "a rewrite that failed is made up for at the next change":
    let dir = scratch("rewrite-again")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let path = undoFilePath(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    writeFile(path, "mine")
    writeFile(file, "one\nx\n1\n")
    e.takeInFromDisk()
    check readFile(path) == "mine"
    removeFile(path)
    writeFile(file, "one\nx\n1\n2\n")
    e.takeInFromDisk()
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.undoStack.len == 3

  test "a warning of a buffer in no window is given at once":
    let dir = scratch("warned-at-quit")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    writeFile(dir / "b.txt", "b\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    check e.openFileInActiveWindow(dir / "b.txt").isOk
    removeDir(dir / "undo")
    writeFile(dir / "undo", "")
    writeFile(file, "one\n  x\n")
    let hidden = e.buffers.filterIt(it.fullPathString == file)[0]
    hidden.noteReadError("kept until shown")
    clearMessageLog()
    e.takeInFromDisk()
    e.tick()
    check getMessageLog().countIt("a.txt: Undo history not saved" in it) == 1
    check hidden.pendingNotices.mapIt(it.kind) == @[bnReadError]

  test "a formatter run before the write keeps the history":
    let dir = scratch("formatted-before-write")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    e.config.hooks.enable = true
    e.config.hooks.entries =
      @[HookEntry(event: heBufWritePre, command: "sed 's/^x/  x/'", timeout: 10)]
    check e.loadFile(file).isOk
    check e.activeBuffer.insert(2, "y").isOk
    check e.saveWarnings(e.activeBuffer).len == 0
    check readFile(file) == "one\n  x\ny\n"
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.undoStack.len == 3
    check again.activeBuffer.undo().isOk
    check again.activeBuffer.text == "one\nx\ny"

  test "a save after taking in another moe's change writes this history":
    let dir = scratch("other-moe-save")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let other = undoEditor(dir / "undo")
    check other.loadFile(file).isOk
    for i in 2 .. 4:
      check other.activeBuffer.insert(i, $i).isOk
    check other.saveFile(other.activeBuffer).isOk
    let path = undoFilePath(dir / "undo", file)
    let written = readFile(path)
    e.takeInFromDisk()
    check readFile(path) == written
    check e.saveFile(e.activeBuffer).isOk
    # The other's three edits are one change here.
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.undoStack.len == 2
    check again.activeBuffer.undo().isOk
    check again.activeBuffer.text == "one\nx"

  test "a forced save over another moe's change keeps this history":
    let dir = scratch("other-moe-forced")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let other = undoEditor(dir / "undo")
    check other.loadFile(file).isOk
    check other.activeBuffer.insert(2, "y").isOk
    check other.saveFile(other.activeBuffer).isOk
    # Not reloaded yet, and nothing edited.
    check e.saveFile(e.activeBuffer, force = true).isOk
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.text == "one\nx"
    check again.activeBuffer.undoStack.len == 1
    check again.activeBuffer.undo().isOk
    check again.activeBuffer.text == "one"

  test "a save without a history keeps the undofile another moe wrote":
    let dir = scratch("other-moe-same-text")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let other = undoEditor(dir / "undo")
    check other.loadFile(file).isOk
    check other.activeBuffer.insert(1, "x").isOk
    check other.saveFile(other.activeBuffer).isOk
    check other.activeBuffer.undo().isOk
    check other.saveFile(other.activeBuffer).isOk
    let written = readFile(undoFilePath(dir / "undo", file))
    e.takeInFromDisk()
    check e.activeBuffer.undoStack.len == 0
    check e.saveFile(e.activeBuffer).isOk
    check readFile(undoFilePath(dir / "undo", file)) == written

  test "edits made and undone before undofile came on are written":
    let dir = scratch("own-before-on")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo", on = false)
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(2, "y").isOk
    check b.undo().isOk
    e.setBoolOption(bsoUndoFile, true, b)
    check e.saveFile(b).isOk
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.redoStack.len == 1
    check again.activeBuffer.redo().isOk
    check again.activeBuffer.text == "one\nx\ny"

  test "edits made and undone after another moe's save are written":
    let dir = scratch("own-after-other")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let other = undoEditor(dir / "undo")
    check other.loadFile(file).isOk
    check other.activeBuffer.insert(2, "y").isOk
    check other.saveFile(other.activeBuffer).isOk
    e.takeInFromDisk()
    let b = e.activeBuffer
    check b.insert(3, "z").isOk
    check b.undo().isOk
    check e.saveFile(b).isOk
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.undoStack.len == 2
    check again.activeBuffer.redoStack.len == 1

  test "a history dropped by a reload does not take over the undofile":
    let dir = scratch("dropped")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let path = undoFilePath(dir / "undo", file)
    let kept = readFile(path)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    writeFile(file, "two\n")
    check e.reloadCurrentFile().isOk
    check not e.activeBuffer.hasUndoHistory
    writeFile(file, "three!\n")
    e.takeInFromDisk()
    check e.activeBuffer.hasUndoHistory
    check readFile(path) == kept

  test "a history with nothing new is written where no undofile is":
    let dir = scratch("undofile-gone")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let path = undoFilePath(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    removeFile(path)
    check e.saveFile(e.activeBuffer).isOk
    check fileExists(path)

  test "a history does not bring undecodable bytes into decoded text":
    let dir = scratch("raw")
    let file = dir / "a.txt"
    writeFile(file, "alpha\ncaf\xE9\nbeta\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check not b.allowsTextTransforms
    check b.insert(0, "top").isOk
    check b.deleteLine(2).isOk
    check b.insert(2, "new").isOk
    check b.insert(3, "caf\xE8").isOk
    check b.undo().isOk
    check e.saveFile(b).isOk

    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    let r = again.activeBuffer
    check r.allowsTextTransforms
    # What came after the bytes went is kept, on either side.
    check r.undoStack.len == 1
    check r.redoStack.len == 0
    check r.undo().isOk
    check r.text == "top\nalpha\nbeta"
    check r.redo().isOk
    check not r.isModified

  test "a history of undecodable bytes alone leaves decoded text with none":
    let dir = scratch("raw-alone")
    let file = dir / "a.txt"
    writeFile(file, "alpha\ncaf\xE9\nbeta\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    check e.activeBuffer.deleteLine(1).isOk
    check e.saveFile(e.activeBuffer).isOk

    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    let r = again.activeBuffer
    check not r.hasUndoHistory
    check not r.isModified
    check r.insert(2, "x").isOk
    check again.saveFile(r).isOk
    check r.undo().isOk
    check r.text == "alpha\nbeta"

  test "a raw buffer takes its history up whole":
    let dir = scratch("raw-still")
    let file = dir / "a.txt"
    writeFile(file, "alpha\ncaf\xE9\nna\xEF\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    check e.activeBuffer.deleteLine(1).isOk
    check e.saveFile(e.activeBuffer).isOk

    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    let r = again.activeBuffer
    check not r.allowsTextTransforms
    check r.undo().isOk
    check r.text == "alpha\ncaf\xE9\nna\xEF"

  test "a name taken takes the history along":
    let dir = scratch("saveas")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    writeWithHistory(dir / "undo", dir / "b.txt")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(2, "y").isOk
    check e.saveFile(b).isOk
    let path = undoFilePath(dir / "undo", dir / "b.txt")
    let kept = readFile(path)
    check e.saveFile(b, some(dir / "b.txt"), force = true, saveAs = true).isOk
    check readFile(path) != kept

  test "an undofile whose hunks do not fit is replaced":
    let dir = scratch("unfit")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let path = undoFilePath(dir / "undo", file)
    var (header, history) = decodeUndoFile(readFile(path)).get
    history.entries[0].hunks[0].start = 50
    writeFile(path, encodeUndoFile(header, history))
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.undoStack.len == 0
    check b.insert(2, "y").isOk
    check b.undo().isOk
    check e.saveFile(b).isOk
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.redoStack.len == 1

  test "turned on over a buffer behind its file, no change is made up":
    let dir = scratch("behind")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo", on = false)
    check e.loadFile(file).isOk
    writeWithHistory(dir / "undo", file)
    let b = e.activeBuffer
    e.setBoolOption(bsoUndoFile, true, b)
    check b.text == "one"
    check not b.hasUndoHistory

  test "taking the history up asks for no second conflict scan":
    let dir = scratch("conflict-scan")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    check e.activeBuffer.undoStack.len == 1
    let stale = getMonoTime() - initDuration(hours = 1)
    e.state.timing.lastConflictScan = stale
    e.maybeUpdateConflicts()
    check e.state.timing.lastConflictScan == stale

  test "a setting of something else does not look at the undofiles again":
    let dir = scratch("unrelated")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    # An undofile of this very text, from another moe.
    writeWithHistory(dir / "undo", file)
    let other = undoEditor(dir / "undo")
    check other.loadFile(file).isOk
    check other.activeBuffer.undo().isOk
    check other.saveFile(other.activeBuffer).isOk
    check readFile(file) == "one\n"
    e.config.standard.tabStop = 3
    e.applyConfigSettings(e.config)
    check not e.activeBuffer.hasUndoHistory
    e.takeInFromDisk() # The same bytes, only written again.
    # The Config view changes the config in place.
    e.config.standard.undoFile = false
    e.applyConfigSettings(e.config)
    e.config.standard.undoFile = true
    e.applyConfigSettings(e.config)
    check e.activeBuffer.hasUndoHistory

  test "the same text saved again keeps the entries added since":
    let dir = scratch("same-text-again")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    check e.activeBuffer.insert(2, "y").isOk
    check e.activeBuffer.undo().isOk
    check e.saveFile(e.activeBuffer).isOk
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.redoStack.len == 1

  test "an undofile of a newer form stays until there is a history to write":
    let dir = scratch("newer")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let path = undoFilePath(dir / "undo", file)
    var data = readFile(path)
    data[UndoFileMagic.len] = char(UndoFileVersion + 1)
    writeFile(path, data)
    let e = undoEditor(dir / "undo")
    clearMessageLog()
    check e.loadFile(file).isOk
    e.tick()
    # Looked at again, it is not said again.
    e.readUndoFileFor(e.activeBuffer)
    e.tick()
    check warnings("Undo file not read") == 1
    check e.saveWarnings(e.activeBuffer).len == 0
    check readFile(path) == data
    check e.activeBuffer.insert(2, "y").isOk
    check e.saveWarnings(e.activeBuffer).len == 0
    check readFile(path) != data

  test "a file with a % in its name leaves the history of another alone":
    let dir = scratch("percent")
    createDir(dir / "a")
    writeWithHistory(dir / "undo", dir / "a" / "b")
    writeWithHistory(dir / "undo", dir / "a%b")
    for file in [dir / "a" / "b", dir / "a%b"]:
      let e = undoEditor(dir / "undo")
      check e.loadFile(file).isOk
      check e.activeBuffer.undoStack.len == 1

  test "a file changed elsewhere that has no undofile gets none":
    let dir = scratch("changed-none")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    for text in ["two\n", "three!\n"]:
      writeFile(file, text)
      e.state.timing.lastFileModCheck = getMonoTime() - initDuration(hours = 1)
      e.maybeReloadExternallyModifiedFile()
    check e.activeBuffer.text == "three!"
    check not fileExists(undoFilePath(dir / "undo", file))

  test "a file changed elsewhere leaves an undofile of another text":
    let dir = scratch("changed-other")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let kept = readFile(undoFilePath(dir / "undo", file))
    writeFile(file, "two\n")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    writeFile(file, "three!\n")
    e.takeInFromDisk()
    check e.activeBuffer.text == "three!"
    check readFile(undoFilePath(dir / "undo", file)) == kept

    writeFile(file, "one\nx\n")
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.undoStack.len == 1

  test "an undofile that could not be read stays until there is a history to write":
    when defined(posix):
      let dir = scratch("unread")
      let file = dir / "a.txt"
      writeWithHistory(dir / "undo", file)
      let path = undoFilePath(dir / "undo", file)
      let kept = readFile(path)
      setFilePermissions(path, {})
      let e = undoEditor(dir / "undo")
      check e.loadFile(file).isOk
      let b = e.activeBuffer
      if b.undoStack.len > 0:
        skip() # root reads it all the same
      else:
        discard e.saveWarnings(b)
        check fileExists(path)
        setFilePermissions(path, {fpUserRead, fpUserWrite})
        check readFile(path) == kept
        check b.insert(2, "y").isOk
        check e.saveWarnings(b).len == 0
        check readFile(path) != kept

  test "another problem of the same undofile is said too":
    when defined(posix):
      let dir = scratch("second-problem")
      let file = dir / "a.txt"
      writeWithHistory(dir / "undo", file)
      let path = undoFilePath(dir / "undo", file)
      var data = readFile(path)
      data[UndoFileMagic.len] = char(UndoFileVersion + 1)
      writeFile(path, data)
      setFilePermissions(path, {})
      let e = undoEditor(dir / "undo")
      clearMessageLog()
      check e.loadFile(file).isOk
      e.tick()
      if warnings("Undo file version") > 0:
        skip() # root reads it all the same
      else:
        check warnings("Undo file not read") == 1
        setFilePermissions(path, {fpUserRead, fpUserWrite})
        e.readUndoFileFor(e.activeBuffer)
        e.tick()
        check warnings("Undo file version") == 1
        data[0] = 'x'
        writeFile(path, data)
        e.readUndoFileFor(e.activeBuffer)
        e.tick()
        check warnings("Undo file is broken") == 1

  test "an undo directory that cannot be written to is named":
    when defined(posix):
      let dir = scratch("unwritable")
      let file = dir / "a.txt"
      writeFile(file, "one\n")
      createDir(dir / "undo")
      setFilePermissions(dir / "undo", {fpUserRead, fpUserExec})
      let e = undoEditor(dir / "undo")
      check e.loadFile(file).isOk
      check e.activeBuffer.insert(1, "x").isOk
      let said = e.saveWarnings(e.activeBuffer)
      setFilePermissions(dir / "undo", {fpUserRead, fpUserWrite, fpUserExec})
      if said.len == 0:
        skip() # root writes it all the same
      else:
        check said.len == 1
        check said[0].count(undoFilePath(dir / "undo", file)) == 1

  test "turned on, a buffer made read-only during an Insert is left as it is":
    let dir = scratch("read-only-insert")
    let file = dir / "a.txt"
    writeWithHistory(dir / "undo", file)
    let e = undoEditor(dir / "undo", on = false)
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.beginTransaction("insert").isOk
    b.readOnly = true
    e.config.standard.undoFile = true
    e.readUndoFiles()
    check b.inTransaction
    check b.undoStack.len == 0
    check b.commitTransaction().isOk

  test "a name taken is warned of on its own":
    let dir = scratch("save-as")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    writeFile(dir / "undo", "")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, "x").isOk
    check e.saveWarnings(b).len == 1
    check e.saveWarnings(b).len == 0
    let taken = e.saveFile(b, some(dir / "b.txt"), saveAs = true)
    check taken.isOk
    check taken.get.warnings.len == 1

  test "quitting names every file, with nothing the terminal would act on":
    let dir = scratch("quit")
    writeFile(dir / "undo", "")
    let e = undoEditor(dir / "undo")
    for i in 1 .. 5:
      let file = dir / ($i & "\e[2J.txt")
      writeFile(file, "one\n")
      if i == 1:
        check e.loadFile(file).isOk
      else:
        check e.vsplit(some(file)).isOk
      check e.activeBuffer.insert(1, "x").isOk
    check not e.processSaveAllAndQuitResult(HandlerResult(kind: hrSaveAllAndQuit))
    check e.state.exitReports.len == 5
    for report in e.state.exitReports:
      check "Undo history not saved" in report
      check '\e' notin report

  test "a batch names each file, and only the first few":
    let dir = scratch("batch")
    writeFile(dir / "undo", "")
    let e = undoEditor(dir / "undo")
    for i in 1 .. 5:
      let file = dir / ($i & ".txt")
      writeFile(file, "one\n")
      if i == 1:
        check e.loadFile(file).isOk
      else:
        check e.vsplit(some(file)).isOk
      check e.activeBuffer.insert(1, "x").isOk
    let saved = e.saveAllBuffers()
    check saved.undoWarnings.len == 5
    # Logged in full and in order, without the line that points at the log.
    clearMessageLog()
    e.state.statusMessage = ""
    e.showWarnings(saved)
    check getMessageLog() == saved.undoWarnings
    let said = e.state.statusMessage.splitLines
    check said.len == 5
    check "1.txt: Undo history not saved" in said[0]
    # Many of them, on a low terminal too, leave what the save says on screen.
    var many = saved
    for i in 1 .. 6:
      many.warnings.add "hook " & $i
    for height in [0, 5]:
      e.screenSize.height = height
      e.state.statusMessage = "Save failed: a"
      e.showWarnings(many)
      let lines = e.state.statusMessage.splitLines
      check lines[0] == "Save failed: a"
      check lines.len <= (if height == 0: MaxStatusMessageLines
      else: height - 1)
      check "more (:messages)" in lines[^1]

  test "a write that fails again after one that went well says so again":
    let dir = scratch("again")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    writeFile(dir / "undo", "")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, "x").isOk
    check e.saveWarnings(b).len == 1
    removeFile(dir / "undo")
    check e.saveWarnings(b).len == 0
    removeDir(dir / "undo")
    writeFile(dir / "undo", "")
    check e.saveWarnings(b).len == 1

  test "a last change over the limit is said to be":
    let dir = scratch("over")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    e.config.standard.undoFileMaxBytes = 1000
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, 'x'.repeat(2000)).isOk
    let said = e.saveWarnings(b)
    check said.len == 1
    check "over undoFileMaxBytes" in said[0]
    check e.saveWarnings(b).len == 0

  test "a last change over the limit is said to be, with a redo entry kept":
    let dir = scratch("over-redo")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    e.config.standard.undoFileMaxBytes = 1000
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, 'x'.repeat(2000)).isOk
    check b.insert(2, "y").isOk
    check b.undo().isOk
    let said = e.saveWarnings(b)
    check said.len == 1
    check "over undoFileMaxBytes" in said[0]
    check fileExists(undoFilePath(dir / "undo", file))
    check e.saveWarnings(b).len == 0

  test "an undone change over the limit is not said to be the last":
    let dir = scratch("over-undone")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    e.config.standard.undoFileMaxBytes = 1000
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, 'x'.repeat(2000)).isOk
    check b.undo().isOk
    let said = e.saveWarnings(b)
    check said.len == 1
    check "undone change is over undoFileMaxBytes" in said[0]

  test "a limit of 0 is no limit":
    let dir = scratch("no-limit")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    e.config.standard.undoFileMaxEntries = 0
    e.config.standard.undoFileMaxBytes = 0
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    for i in 1 .. 3:
      check b.insert(i, "x").isOk
    check e.saveWarnings(b).len == 0
    let again = undoEditor(dir / "undo")
    check again.loadFile(file).isOk
    check again.activeBuffer.undoStack.len == 3

  test "an Insert with nothing typed is no change over the limit":
    let dir = scratch("over-redo-insert")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    let e = undoEditor(dir / "undo")
    e.config.standard.undoFileMaxBytes = 1000
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, "y").isOk
    check b.insert(2, 'x'.repeat(2000)).isOk
    check b.undo(2).isOk
    check b.beginTransaction().isOk
    check e.saveWarnings(b).len == 0
    check fileExists(undoFilePath(dir / "undo", file))

  test "a history cut short that cannot be written is only said to be unwritten":
    let dir = scratch("short-unwritable")
    let file = dir / "a.txt"
    writeFile(file, "one\n")
    writeFile(dir / "undo", "")
    let e = undoEditor(dir / "undo")
    check e.loadFile(file).isOk
    let b = e.activeBuffer
    check b.insert(1, "x").isOk
    b.markUnrecordedChange()
    check b.insert(2, "y").isOk
    let said = e.saveWarnings(b)
    check said.len == 1
    check "not saved" in said[0]

  test "a raised limit saves what the lower one left out":
    let dir = scratch("raised")
    for how in ["bytes", "entries"]:
      checkpoint how
      let file = dir / (how & ".txt")
      writeFile(file, "one\n")
      let e = undoEditor(dir / "undo")
      check e.loadFile(file).isOk
      let b = e.activeBuffer
      check b.insert(1, 'x'.repeat(2000)).isOk
      check b.insert(2, "y").isOk
      if how == "bytes":
        e.config.standard.undoFileMaxBytes = 1000
      else:
        e.config.standard.undoFileMaxEntries = 1
      check e.saveFile(b).isOk
      let path = undoFilePath(dir / "undo", file)
      let cut = readFile(path)
      if how == "bytes":
        e.config.standard.undoFileMaxBytes = 10_000
      else:
        e.config.standard.undoFileMaxEntries = 10
      check e.saveFile(b).isOk
      check readFile(path) != cut
      let again = undoEditor(dir / "undo")
      check again.loadFile(file).isOk
      check again.activeBuffer.undoStack.len == 2

  test "an auto save's warning goes under its own message alone":
    let dir = scratch("auto-old")
    writeFile(dir / "undo", "")
    for popup in [false, true]:
      checkpoint $popup
      let file = dir / ($popup & ".txt")
      writeFile(file, "one\n")
      let e = undoEditor(dir / "undo")
      check e.loadFile(file).isOk
      check e.activeBuffer.insert(1, "x").isOk
      e.config.notification.autoSaveScreenNotify = false
      e.config.notification.popupNotifications = popup
      e.config.autoSave.enable = true
      e.config.autoSave.interval = 1
      e.state.timing.lastAutoSave = getMonoTime() - initDuration(hours = 1)
      e.state.statusMessage = "Error: old"
      e.autoSave()
      check readFile(file) == "one\nx\n"
      if popup:
        check e.state.statusMessage == "Error: old"
      else:
        check "Undo history not saved" in e.state.statusMessage
        check "Error: old" notin e.state.statusMessage
