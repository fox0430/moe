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

import std/[unittest, options, strutils, sets, os]
import pkg/results
import ../src/moepkg/[buffer, command_line, command_config, command_registry, modes]
import ../src/moepkg/command_handlers/[command_handler, handler_result, ex_range]
import ../src/moepkg/syntax/tokenizer

proc setupHandler(): CommandModeHandler =
  ## Create a handler with default configuration
  let parser = newCommandLineParser()
  let config = newCommandConfig()
  config.loadDefaultConfig()
  config.applyToParser(parser)
  let registry = newCommandRegistry()
  return newCommandModeHandler(parser, config, registry)

proc setupBuffer(lines: seq[string] = @[""]): TextBuffer =
  ## Create a buffer with optional initial content
  let buf = newTextBuffer()
  for i, line in lines:
    if i == 0:
      if line.len > 0:
        discard buf.insertText(BufferPosition(line: 0, column: 0), line)
    else:
      discard buf.insert(i, line)
  buf.markSaved()
  return buf

suite "CommandModeHandler - newCommandModeHandler":
  test "Create handler with default configuration":
    let handler = setupHandler()
    check handler != nil
    check handler.parser != nil
    check handler.config != nil
    check handler.commandRegistry != nil

suite "CommandModeHandler - executeQuit":
  test "Quit unmodified buffer":
    let handler = setupHandler()
    let buffer = setupBuffer()
    buffer.markSaved()

    let result = handler.executeQuit(buffer, force = false)
    check result.kind == hrCloseWindow
    check result.forceClose == false

  test "Quit modified buffer without force returns error":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    # Modify buffer to set isModified flag
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.executeQuit(buffer, force = false)
    check result.kind == hrError
    check result.errorMessage == "No write since last change (add ! to override)"

  test "Quit modified buffer with force":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    # Modify buffer to set isModified flag
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.executeQuit(buffer, force = true)
    check result.kind == hrCloseWindow
    check result.forceClose == true

  test "Quit shared buffer skips modification check":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    # Modify buffer to set isModified flag
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.executeQuit(buffer, force = false, isSharedBuffer = true)
    check result.kind == hrCloseWindow
    check result.forceClose == false

suite "CommandModeHandler - executeSave":
  test "Save without filename":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.executeSave(buffer, none(string), force = false)
    check result.kind == hrSave
    check result.saveFilename.isNone
    check result.forceSave == false

  test "Save with filename":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.executeSave(buffer, some("test.txt"), force = false)
    check result.kind == hrSave
    check result.saveFilename.isSome
    check result.saveFilename.get == "test.txt"

  test "Force save":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.executeSave(buffer, none(string), force = true)
    check result.kind == hrSave
    check result.forceSave == true

suite "CommandModeHandler - executeSaveAll":
  test "Save all without force":
    let handler = setupHandler()

    let result = handler.executeSaveAll(force = false)
    check result.kind == hrSaveAll
    check result.forceSaveAll == false

  test "Save all with force":
    let handler = setupHandler()

    let result = handler.executeSaveAll(force = true)
    check result.kind == hrSaveAll
    check result.forceSaveAll == true

suite "CommandModeHandler - executeSaveAllAndQuit":
  test "Save all and quit without force":
    let handler = setupHandler()

    let result = handler.executeSaveAllAndQuit(force = false)
    check result.kind == hrSaveAllAndQuit
    check result.forceSaveAllAndQuitAfter == false

  test "Save all and quit with force":
    let handler = setupHandler()

    let result = handler.executeSaveAllAndQuit(force = true)
    check result.kind == hrSaveAllAndQuit
    check result.forceSaveAllAndQuitAfter == true

suite "CommandModeHandler - executeSaveAndQuit":
  test "Save and quit without filename":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.executeSaveAndQuit(buffer, none(string), force = false)
    check result.kind == hrSaveAndQuit
    check result.saveAndQuitFilename.isNone
    check result.forceQuitAfterSave == false

  test "Save and quit with filename":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.executeSaveAndQuit(buffer, some("test.txt"), force = true)
    check result.kind == hrSaveAndQuit
    check result.saveAndQuitFilename.get == "test.txt"
    check result.forceQuitAfterSave == true

suite "CommandModeHandler - executeSaveIfModifiedAndQuit":
  test "Asks for a write only if the buffer is modified":
    let handler = setupHandler()

    let result = handler.executeSaveIfModifiedAndQuit(none(string), force = false)

    check result.kind == hrSaveAndQuit
    check result.writeOnlyIfModified

  test "Passes the file name and the !":
    let handler = setupHandler()

    let result = handler.executeSaveIfModifiedAndQuit(some("test.txt"), force = true)

    check result.kind == hrSaveAndQuit
    check result.saveAndQuitFilename == some("test.txt")
    check result.forceQuitAfterSave == true

  test "Clean :wq still enters the save path":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])

    let result = handler.executeSaveAndQuit(buffer, none(string), force = false)

    check result.kind == hrSaveAndQuit
    check not result.writeOnlyIfModified

suite "CommandModeHandler - executeQuitAll":
  test "Quit all with unmodified buffer":
    let handler = setupHandler()
    let buffer = setupBuffer()
    buffer.markSaved()

    let result = handler.executeQuitAll(buffer, force = false)
    check result.kind == hrQuit

  test "Quit all with modified buffer without force":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    # Modify buffer to set isModified flag
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.executeQuitAll(buffer, force = false)
    check result.kind == hrError
    check result.errorMessage == "No write since last change (add ! to override)"

  test "Quit all with modified buffer with force":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    # Modify buffer to set isModified flag
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.executeQuitAll(buffer, force = true)
    check result.kind == hrQuit

  test "Quit all refuses when another buffer is modified":
    let handler = setupHandler()
    let buffer = setupBuffer()
    buffer.markSaved()

    let result = handler.executeQuitAll(buffer, force = false, otherModifiedCount = 1)
    check result.kind == hrError
    check result.errorMessage == "No write since last change (add ! to override)"

  test "Quit all reports total count when several buffers are modified":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.executeQuitAll(buffer, force = false, otherModifiedCount = 2)
    check result.kind == hrError
    check result.errorMessage ==
      "No write since last change: 3 buffers modified (add ! to override)"

  test "Quit all force overrides other modified buffers":
    let handler = setupHandler()
    let buffer = setupBuffer()
    buffer.markSaved()

    let result = handler.executeQuitAll(buffer, force = true, otherModifiedCount = 3)
    check result.kind == hrQuit

suite "CommandModeHandler - executeEdit":
  test "Edit existing file":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.executeEdit(buffer, some("test.nim"), false)
    check result.kind == hrEdit
    check result.editFilename.get.endsWith("test.nim")

  test "Edit directory opens filer":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.executeEdit(buffer, some("/tmp"), false)
    check result.kind == hrEnterFiler
    check result.enterFilerPath.isSome
    check result.enterFilerPath.get == "/tmp"

  test "Edit with tilde expands to home directory":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.executeEdit(buffer, some("~/test.nim"), false)
    check result.kind == hrEdit
    check result.editFilename.get == getHomeDir() / "test.nim"
    check not result.editFilename.get.contains("~")

  test "Edit directory with tilde opens filer":
    let handler = setupHandler()
    let buffer = setupBuffer()

    # Home directory always exists
    let result = handler.executeEdit(buffer, some("~"), false)
    check result.kind == hrEnterFiler
    check result.enterFilerPath.isSome
    check result.enterFilerPath.get == getHomeDir().absolutePath

  test "Edit without filename and no unsaved changes reloads":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.executeEdit(buffer, none(string), false)
    check result.kind == hrEdit
    check result.editFilename.isNone

  test "Edit without filename and unsaved changes returns error":
    let handler = setupHandler()
    let buffer = setupBuffer()
    discard buffer.insert(0, "change")

    let result = handler.executeEdit(buffer, none(string), false)
    check result.kind == hrError
    check "No write since last change" in result.errorMessage

  test "Force edit without filename ignores unsaved changes":
    let handler = setupHandler()
    let buffer = setupBuffer()
    discard buffer.insert(0, "change")

    let result = handler.executeEdit(buffer, none(string), true)
    check result.kind == hrEdit
    check result.editFilename.isNone
    check result.forceEdit == true

suite "CommandModeHandler - executeGotoLine":
  test "Goto valid line number":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Line 1", "Line 2", "Line 3"])

    let result = handler.executeGotoLine(buffer, exLine(2))
    check result.kind == hrGotoLine
    check result.lineNumber == 2

  test "Goto the last line with $":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Line 1", "Line 2", "Line 3"])

    check handler.executeGotoLine(buffer, exLast()).lineNumber == 3
    check handler.executeGotoLine(buffer, exLast(-1)).lineNumber == 2

  test "Goto an offset from the cursor":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Line 1", "Line 2", "Line 3", "Line 4"])

    check handler.executeGotoLine(buffer, exCurrent(2), currentLine = 1).lineNumber == 4

  test "Goto past the end lands on the last line rather than failing":
    # Unlike a range: `:999` is how vim users ask for the end of the file.
    let handler = setupHandler()
    let buffer = setupBuffer(@["Line 1", "Line 2"])

    check handler.executeGotoLine(buffer, exLine(999)).lineNumber == 2
    check handler.executeGotoLine(buffer, exCurrent(high(int))).lineNumber == 2

  test "Goto line 0 lands on the first line":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Line 1", "Line 2"])

    let result = handler.executeGotoLine(buffer, exLine(0))
    check result.kind == hrGotoLine
    check result.lineNumber == 1

  test "Goto above the first line is E16":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Line 1", "Line 2"])

    let result = handler.executeGotoLine(buffer, exCurrent(-2), currentLine = 0)
    check result.kind == hrError
    check result.errorMessage == "E16: Invalid range"

  test "Goto line beyond buffer length clamps to last line":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Line 1", "Line 2"])

    let result = handler.executeGotoLine(buffer, exLine(100))
    check result.kind == hrGotoLine
    check result.lineNumber == 2

suite "CommandModeHandler - executeSet Boolean Options":
  test "Set number on":
    let handler = setupHandler()
    let result = handler.executeSet("number", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoNumber
    check result.boolValue == true

  test "Set number off (nonumber)":
    let handler = setupHandler()
    let result = handler.executeSet("nonumber", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoNumber
    check result.boolValue == false

  test "Set number with abbreviation (nu)":
    let handler = setupHandler()
    let result = handler.executeSet("nu", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoNumber
    check result.boolValue == true

  test "Set relativenumber on":
    let handler = setupHandler()
    let result = handler.executeSet("relativenumber", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoRelativeNumber
    check result.boolValue == true

  test "Set relativenumber off (norelativenumber)":
    let handler = setupHandler()
    let result = handler.executeSet("norelativenumber", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoRelativeNumber
    check result.boolValue == false

  test "Set relativenumber with abbreviation (rnu)":
    let handler = setupHandler()
    let result = handler.executeSet("rnu", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoRelativeNumber
    check result.boolValue == true

  test "Set relativenumber off with abbreviation (nornu)":
    let handler = setupHandler()
    let result = handler.executeSet("nornu", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoRelativeNumber
    check result.boolValue == false

  test "Set cursorline on":
    let handler = setupHandler()
    let result = handler.executeSet("cursorline", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoCursorLine
    check result.boolValue == true

  test "Set cursorcolumn on":
    let handler = setupHandler()
    let result = handler.executeSet("cursorcolumn", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoCursorColumn
    check result.boolValue == true

  test "Set syntax on":
    let handler = setupHandler()
    let result = handler.executeSet("syntax", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoSyntax
    check result.boolValue == true

  test "Set autoindent on":
    let handler = setupHandler()
    let result = handler.executeSet("autoindent", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoAutoIndent
    check result.boolValue == true

  test "Set hlsearch on":
    let handler = setupHandler()
    let result = handler.executeSet("hlsearch", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHlSearch
    check result.boolValue == true

  test "Set ignorecase on":
    let handler = setupHandler()
    let result = handler.executeSet("ignorecase", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoIgnoreCase
    check result.boolValue == true

  test "Set statusline on":
    let handler = setupHandler()
    let result = handler.executeSet("statusline", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoStatusLine
    check result.boolValue == true

  test "Set indentationlines on":
    let handler = setupHandler()
    let result = handler.executeSet("indentationlines", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoIndentationLines
    check result.boolValue == true

  test "Set autocloseparen on":
    let handler = setupHandler()
    let result = handler.executeSet("autocloseparen", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoAutoCloseParen
    check result.boolValue == true

  test "Set autodeleteparen on":
    let handler = setupHandler()
    let result = handler.executeSet("autodeleteparen", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoAutoDeleteParen
    check result.boolValue == true

  test "Set clipboard on":
    let handler = setupHandler()
    let result = handler.executeSet("clipboard", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoClipboard
    check result.boolValue == true

  test "Set smoothscroll on":
    let handler = setupHandler()
    let result = handler.executeSet("smoothscroll", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoSmoothScroll
    check result.boolValue == true

  test "Set livereload on":
    let handler = setupHandler()
    let result = handler.executeSet("livereload", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoLiveReloadOfConf
    check result.boolValue == true

  test "Set icon on":
    let handler = setupHandler()
    let result = handler.executeSet("icon", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoShowIcons
    check result.boolValue == true

  test "Set highlightcurrentline on":
    let handler = setupHandler()
    let result = handler.executeSet("highlightcurrentline", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightCurrentLine
    check result.boolValue == true

  test "Set highlightcurrentword on":
    let handler = setupHandler()
    let result = handler.executeSet("highlightcurrentword", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightCurrentWord
    check result.boolValue == true

  test "Set highlightfullspace on":
    let handler = setupHandler()
    let result = handler.executeSet("highlightfullspace", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightFullWidthSpace
    check result.boolValue == true

  test "Set highlightparen on":
    let handler = setupHandler()
    let result = handler.executeSet("highlightparen", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightPairOfParen
    check result.boolValue == true

  test "Set highlightfindchar on":
    let handler = setupHandler()
    let result = handler.executeSet("highlightfindchar", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightFindChar
    check result.boolValue == true

  test "Set hfc on (abbreviation)":
    let handler = setupHandler()
    let result = handler.executeSet("hfc", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightFindChar
    check result.boolValue == true

  test "Set nohighlightfindchar off":
    let handler = setupHandler()
    let result = handler.executeSet("nohighlightfindchar", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightFindChar
    check result.boolValue == false

  test "Set nohfc off (abbreviation)":
    let handler = setupHandler()
    let result = handler.executeSet("nohfc", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightFindChar
    check result.boolValue == false

  test "Set highlightcolorcode on":
    let handler = setupHandler()
    let result = handler.executeSet("highlightcolorcode", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightColorCode
    check result.boolValue == true

  test "Set hcc on (abbreviation)":
    let handler = setupHandler()
    let result = handler.executeSet("hcc", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightColorCode
    check result.boolValue == true

  test "Set nohighlightcolorcode off":
    let handler = setupHandler()
    let result = handler.executeSet("nohighlightcolorcode", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightColorCode
    check result.boolValue == false

  test "Set nohcc off (abbreviation)":
    let handler = setupHandler()
    let result = handler.executeSet("nohcc", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHighlightColorCode
    check result.boolValue == false

  test "Set multistatusline on":
    let handler = setupHandler()
    let result = handler.executeSet("multistatusline", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoMultipleStatusLine
    check result.boolValue == true

  test "Set smartcase on":
    let handler = setupHandler()
    let result = handler.executeSet("smartcase", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoSmartCase
    check result.boolValue == true

  test "Set incsearch on":
    let handler = setupHandler()
    let result = handler.executeSet("incsearch", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoIncSearch
    check result.boolValue == true

  test "Set buildonsave on":
    let handler = setupHandler()
    let result = handler.executeSet("buildonsave", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoBuildOnSave
    check result.boolValue == true

  test "Set showgitinactive on":
    let handler = setupHandler()
    let result = handler.executeSet("showgitinactive", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoShowGitInactive
    check result.boolValue == true

  test "Set wrap on":
    let handler = setupHandler()
    let result = handler.executeSet("wrap", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoLineWrap
    check result.boolValue == true

  test "Set nowrap off":
    let handler = setupHandler()
    let result = handler.executeSet("nowrap", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoLineWrap
    check result.boolValue == false

  # Test 'no' prefix versions (disable options)
  test "Set nostatusline off":
    let handler = setupHandler()
    let result = handler.executeSet("nostatusline", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoStatusLine
    check result.boolValue == false

  test "Set nocursorline off":
    let handler = setupHandler()
    let result = handler.executeSet("nocursorline", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoCursorLine
    check result.boolValue == false

  test "Set nocursorcolumn off":
    let handler = setupHandler()
    let result = handler.executeSet("nocursorcolumn", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoCursorColumn
    check result.boolValue == false

  test "Set nosyntax off":
    let handler = setupHandler()
    let result = handler.executeSet("nosyntax", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoSyntax
    check result.boolValue == false

  test "Set noautoindent off":
    let handler = setupHandler()
    let result = handler.executeSet("noautoindent", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoAutoIndent
    check result.boolValue == false

  test "Set nohlsearch off":
    let handler = setupHandler()
    let result = handler.executeSet("nohlsearch", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHlSearch
    check result.boolValue == false

  test "Set noignorecase off":
    let handler = setupHandler()
    let result = handler.executeSet("noignorecase", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoIgnoreCase
    check result.boolValue == false

  test "Set nosmartcase off":
    let handler = setupHandler()
    let result = handler.executeSet("nosmartcase", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoSmartCase
    check result.boolValue == false

  test "Set noincsearch off":
    let handler = setupHandler()
    let result = handler.executeSet("noincsearch", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoIncSearch
    check result.boolValue == false

  # Test abbreviations
  test "Set cursorline with abbreviation (cul)":
    let handler = setupHandler()
    let result = handler.executeSet("cul", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoCursorLine
    check result.boolValue == true

  test "Set cursorcolumn with abbreviation (cuc)":
    let handler = setupHandler()
    let result = handler.executeSet("cuc", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoCursorColumn
    check result.boolValue == true

  test "Set statusline with abbreviation (stl)":
    let handler = setupHandler()
    let result = handler.executeSet("stl", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoStatusLine
    check result.boolValue == true

  test "Set syntax with abbreviation (syn)":
    let handler = setupHandler()
    let result = handler.executeSet("syn", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoSyntax
    check result.boolValue == true

  test "Set autoindent with abbreviation (ai)":
    let handler = setupHandler()
    let result = handler.executeSet("ai", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoAutoIndent
    check result.boolValue == true

  test "Set hlsearch with abbreviation (hls)":
    let handler = setupHandler()
    let result = handler.executeSet("hls", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoHlSearch
    check result.boolValue == true

  test "Set ignorecase with abbreviation (ic)":
    let handler = setupHandler()
    let result = handler.executeSet("ic", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoIgnoreCase
    check result.boolValue == true

  test "Set smartcase with abbreviation (scs)":
    let handler = setupHandler()
    let result = handler.executeSet("scs", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoSmartCase
    check result.boolValue == true

  test "Set incsearch with abbreviation (is)":
    let handler = setupHandler()
    let result = handler.executeSet("is", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoIncSearch
    check result.boolValue == true

  test "Set smoothscroll with abbreviation (sms)":
    let handler = setupHandler()
    let result = handler.executeSet("sms", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoSmoothScroll
    check result.boolValue == true

  test "Set clipboard with abbreviation (cb)":
    let handler = setupHandler()
    let result = handler.executeSet("cb", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoClipboard
    check result.boolValue == true

  # Test 'no' prefix with abbreviations
  test "Set nocursorline with abbreviation (nocul)":
    let handler = setupHandler()
    let result = handler.executeSet("nocul", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoCursorLine
    check result.boolValue == false

  test "Set nocursorcolumn with abbreviation (nocuc)":
    let handler = setupHandler()
    let result = handler.executeSet("nocuc", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoCursorColumn
    check result.boolValue == false

  test "Set nostatusline with abbreviation (nostl)":
    let handler = setupHandler()
    let result = handler.executeSet("nostl", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoStatusLine
    check result.boolValue == false

  test "Set noautoindent with abbreviation (noai)":
    let handler = setupHandler()
    let result = handler.executeSet("noai", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoAutoIndent
    check result.boolValue == false

  test "Set unknown option returns error":
    let handler = setupHandler()
    let result = handler.executeSet("unknownoption", none(string))
    check result.kind == hrError
    check result.errorMessage == "Unknown option: unknownoption"

  test "Set boolean option with a value returns error":
    let handler = setupHandler()
    for (option, value) in [
      ("syntax", "1"),
      ("syntax", "yes"),
      ("syn", "1"),
      ("nosyntax", "true"),
      ("nosyntax", "off"),
      ("nu", "0"),
      ("nu", "off"),
      ("nonu", "1"),
    ]:
      let result = handler.executeSet(option, some(value))
      check result.kind == hrError
      check result.errorMessage == "E474: Invalid argument: " & option & "=" & value

  test "Set syntax to on/off or true/false, after = or a space":
    let handler = setupHandler()
    for valueAfterSpace in [false, true]:
      for (option, value) in [
        ("syntax", "on"), ("syntax", "ON"), ("syntax", "true"), ("syn", "on")
      ]:
        let result = handler.executeSet(option, some(value), valueAfterSpace)
        check result.kind == hrSetSyntaxLanguage
        check result.followFiletype
      for (option, value) in [
        ("syntax", "off"), ("syntax", "OFF"), ("syntax", "false"), ("syn", "off")
      ]:
        let result = handler.executeSet(option, some(value), valueAfterSpace)
        check result.kind == hrSetSyntaxLanguage
        check not result.followFiletype
        check result.highlightLanguage == langNone

  test "Set syntax to a language, after = or a space":
    let handler = setupHandler()
    for valueAfterSpace in [false, true]:
      for (option, value, expected) in [
        ("syntax", "java", langJava),
        ("syntax", "Java", langJava),
        ("syntax", "JAVA", langJava),
        ("syn", "java", langJava),
        ("syntax", "c++", langCpp),
        ("syntax", "cpp", langCpp),
        ("syntax", "js", langJavaScript),
        ("syntax", "typescriptreact", langTsx),
      ]:
        let result = handler.executeSet(option, some(value), valueAfterSpace)
        check result.kind == hrSetSyntaxLanguage
        check result.highlightLanguage == expected

  test "Set syntax to none or nothing, as Vim's syntax=":
    let handler = setupHandler()
    for value in ["none", "NONE", ""]:
      let result = handler.executeSet("syntax", some(value))
      check result.kind == hrSetSyntaxLanguage
      check result.highlightLanguage == langNone

  test "Set syntax to an unknown language returns error":
    let handler = setupHandler()
    for value in ["nosuchlang", "javaa"]:
      let result = handler.executeSet("syntax", some(value))
      check result.kind == hrError
      check result.errorMessage == "E474: Invalid argument: syntax=" & value
    for (option, value) in [("nosyntax", "java"), ("invsyntax", "java")]:
      let result = handler.executeSet(option, some(value))
      check result.kind == hrError
      check result.errorMessage == "E474: Invalid argument: " & option & "=" & value
    let result = handler.executeSet("syntax!", some("java"))
    check result.kind == hrError
    check result.errorMessage == "E488: Trailing characters: syntax!=java"

  test "Set any other option with a value after a space returns error":
    let handler = setupHandler()
    for (option, value) in [
      ("syntax", "1"),
      ("nosyntax", "off"),
      ("nu", "rnu"),
      ("nu", "off"),
      ("tabstop", "4"),
      ("ts", "4"),
    ]:
      let result = handler.executeSet(option, some(value), valueAfterSpace = true)
      check result.kind == hrError
      check result.errorMessage == "E474: Invalid argument: " & option & " " & value

suite "CommandModeHandler - executeSet toggle and show forms":
  test "X!, invX and noX! toggle a boolean option":
    let handler = setupHandler()
    for (option, expected) in [
      ("nu!", bsoNumber),
      ("number!", bsoNumber),
      ("invnu", bsoNumber),
      ("invnumber", bsoNumber),
      ("nonu!", bsoNumber),
      ("NU!", bsoNumber),
      ("invwrap", bsoLineWrap),
      ("rnu!", bsoRelativeNumber),
    ]:
      let result = handler.executeSet(option, none(string))
      check result.kind == hrToggleBoolOption
      check result.toggledOption == expected

  test "X? shows an option, whatever its prefix":
    let handler = setupHandler()
    for (option, expected) in [
      ("nu?", "number"),
      ("nonu?", "number"),
      ("invnu?", "number"),
      ("ts?", "tabstop"),
      ("nots?", "tabstop"),
      ("invts?", "tabstop"),
      ("sfr?", "scrollfriction"),
    ]:
      let result = handler.executeSet(option, none(string))
      check result.kind == hrShowOption
      check result.shownOption.longName == expected

  test "A name followed by anything else is trailing characters":
    let handler = setupHandler()
    for (option, value, typed) in [
      ("nu#", none(string), "nu#"),
      ("nu!!", none(string), "nu!!"),
      ("nu&", none(string), "nu&"),
      ("nu?x", none(string), "nu?x"),
      ("ts!", none(string), "ts!"),
      ("nu?", some("1"), "nu?=1"),
      ("nu!", some("1"), "nu!=1"),
      ("ts?", some("4"), "ts?=4"),
    ]:
      let result = handler.executeSet(option, value)
      check result.kind == hrError
      check result.errorMessage == "E488: Trailing characters: " & typed

  test "no or inv before a value option is an invalid argument":
    let handler = setupHandler()
    for option in ["invts", "nots", "notabstop", "nosfr", "invts!", "nots!"]:
      let result = handler.executeSet(option, none(string))
      check result.kind == hrError
      check result.errorMessage == "E474: Invalid argument: " & option

  test "A word that names no option is unknown, with what follows it":
    let handler = setupHandler()
    for option in ["x?", "foo!", "inv", "no", "invfoo"]:
      let result = handler.executeSet(option, none(string))
      check result.kind == hrError
      check result.errorMessage == "Unknown option: " & option

suite "CommandModeHandler - executeSet Integer Options":
  test "Set tabstop":
    let handler = setupHandler()
    let result = handler.executeSet("tabstop", some("4"))
    check result.kind == hrSetIntOption
    check result.intOption == isoTabStop
    check result.intValue == 4

  test "Set tabstop with abbreviation (ts)":
    let handler = setupHandler()
    let result = handler.executeSet("ts", some("8"))
    check result.kind == hrSetIntOption
    check result.intOption == isoTabStop
    check result.intValue == 8

  test "Set tabstop without value shows it":
    let handler = setupHandler()
    let result = handler.executeSet("tabstop", none(string))
    check result.kind == hrShowOption
    check result.shownOption.intOption == isoTabStop

  test "Set tabstop with invalid value returns error":
    let handler = setupHandler()
    let result = handler.executeSet("tabstop", some("abc"))
    check result.kind == hrError
    check result.errorMessage == "Invalid value for tabstop"

  test "Set tabstop with zero returns error":
    let handler = setupHandler()
    let result = handler.executeSet("tabstop", some("0"))
    check result.kind == hrError
    check result.errorMessage == "tabstop must be positive"

suite "CommandModeHandler - executeSet shiftWidth":
  test "Set shiftwidth":
    let handler = setupHandler()
    let result = handler.executeSet("shiftwidth", some("4"))
    check result.kind == hrSetIntOption
    check result.intOption == isoShiftWidth
    check result.intValue == 4

  test "Set shiftwidth with abbreviation (sw)":
    let handler = setupHandler()
    let result = handler.executeSet("sw", some("8"))
    check result.kind == hrSetIntOption
    check result.intOption == isoShiftWidth
    check result.intValue == 8

  test "Set shiftwidth to zero (use tabStop)":
    let handler = setupHandler()
    let result = handler.executeSet("sw", some("0"))
    check result.kind == hrSetIntOption
    check result.intOption == isoShiftWidth
    check result.intValue == 0

  test "Set shiftwidth without value shows it":
    let handler = setupHandler()
    let result = handler.executeSet("shiftwidth", none(string))
    check result.kind == hrShowOption
    check result.shownOption.intOption == isoShiftWidth

  test "Set shiftwidth with invalid value returns error":
    let handler = setupHandler()
    let result = handler.executeSet("shiftwidth", some("abc"))
    check result.kind == hrError

  test "Set shiftwidth with negative returns error":
    let handler = setupHandler()
    let result = handler.executeSet("sw", some("-1"))
    check result.kind == hrError

suite "CommandModeHandler - executeSet softTabStop":
  test "Set softtabstop":
    let handler = setupHandler()
    let result = handler.executeSet("softtabstop", some("4"))
    check result.kind == hrSetIntOption
    check result.intOption == isoSoftTabStop
    check result.intValue == 4

  test "Set softtabstop with abbreviation (sts)":
    let handler = setupHandler()
    let result = handler.executeSet("sts", some("8"))
    check result.kind == hrSetIntOption
    check result.intOption == isoSoftTabStop
    check result.intValue == 8

  test "Set softtabstop to zero (use tabStop)":
    let handler = setupHandler()
    let result = handler.executeSet("sts", some("0"))
    check result.kind == hrSetIntOption
    check result.intOption == isoSoftTabStop
    check result.intValue == 0

  test "Set softtabstop without value shows it":
    let handler = setupHandler()
    let result = handler.executeSet("softtabstop", none(string))
    check result.kind == hrShowOption
    check result.shownOption.intOption == isoSoftTabStop

  test "Set softtabstop with invalid value returns error":
    let handler = setupHandler()
    let result = handler.executeSet("softtabstop", some("abc"))
    check result.kind == hrError

  test "Set softtabstop with negative returns error":
    let handler = setupHandler()
    let result = handler.executeSet("sts", some("-1"))
    check result.kind == hrError

suite "CommandModeHandler - executeSet Scrollbar":
  test "Set scrollbar on":
    let handler = setupHandler()
    let result = handler.executeSet("scrollbar", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoScrollbar
    check result.boolValue == true

  test "Set noscrollbar off":
    let handler = setupHandler()
    let result = handler.executeSet("noscrollbar", none(string))
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoScrollbar
    check result.boolValue == false

  test "Set scrollbarwidth":
    let handler = setupHandler()
    let result = handler.executeSet("scrollbarwidth", some("2"))
    check result.kind == hrSetIntOption
    check result.intOption == isoScrollbarWidth
    check result.intValue == 2

  test "Set scrollbarwidth to 0":
    let handler = setupHandler()
    let result = handler.executeSet("scrollbarwidth", some("0"))
    check result.kind == hrSetIntOption
    check result.intOption == isoScrollbarWidth
    check result.intValue == 0

  test "Set scrollbarwidth without value shows it":
    let handler = setupHandler()
    let result = handler.executeSet("scrollbarwidth", none(string))
    check result.kind == hrShowOption
    check result.shownOption.intOption == isoScrollbarWidth

  test "Set scrollbarwidth with invalid value returns error":
    let handler = setupHandler()
    let result = handler.executeSet("scrollbarwidth", some("abc"))
    check result.kind == hrError
    check "Invalid value" in result.errorMessage

  test "Set scrollbarwidth with negative value returns error":
    let handler = setupHandler()
    let result = handler.executeSet("scrollbarwidth", some("-1"))
    check result.kind == hrError
    check "must be non-negative" in result.errorMessage

suite "CommandModeHandler - executeSet Float Options":
  test "Set scrollfriction":
    let handler = setupHandler()
    let result = handler.executeSet("scrollfriction", some("80.0"))
    check result.kind == hrSetFloatOption
    check result.floatOption == fsoScrollFriction
    check result.floatValue == 80.0

  test "Set scrollairdrag":
    let handler = setupHandler()
    let result = handler.executeSet("scrollairdrag", some("2.5"))
    check result.kind == hrSetFloatOption
    check result.floatOption == fsoScrollAirDrag
    check result.floatValue == 2.5

  test "Set scrollfriction without value shows it":
    let handler = setupHandler()
    let result = handler.executeSet("scrollfriction", none(string))
    check result.kind == hrShowOption
    check result.shownOption.floatOption == fsoScrollFriction

  test "Set scrollairdrag with negative value returns error":
    let handler = setupHandler()
    let result = handler.executeSet("scrollairdrag", some("-1.0"))
    check result.kind == hrError
    check "non-negative" in result.errorMessage

suite "CommandModeHandler - executeHelp":
  test "Execute help command":
    let handler = setupHandler()
    let result = handler.executeHelp(none(string))
    check result.kind == hrEnterHelpViewer

  test "Execute help with topic":
    let handler = setupHandler()
    let result = handler.executeHelp(some("commands"))
    check result.kind == hrEnterHelpViewer

suite "CommandModeHandler - executeVSplit and executeHSplit":
  test "Vertical split without filename":
    let handler = setupHandler()
    let result = handler.executeVSplit(none(string))
    check result.kind == hrVSplit
    check result.vsplitFilename.isNone

  test "Vertical split with filename":
    let handler = setupHandler()
    let result = handler.executeVSplit(some("test.nim"))
    check result.kind == hrVSplit
    check result.vsplitFilename.isSome
    check result.vsplitFilename.get == "test.nim"

  test "Vertical split with directory":
    let handler = setupHandler()
    let result = handler.executeVSplit(some("/tmp"))
    check result.kind == hrVSplit
    check result.vsplitFilename == some("/tmp")

  test "Horizontal split without filename":
    let handler = setupHandler()
    let result = handler.executeHSplit(none(string))
    check result.kind == hrHSplit
    check result.hsplitFilename.isNone

  test "Horizontal split with filename":
    let handler = setupHandler()
    let result = handler.executeHSplit(some("test.nim"))
    check result.kind == hrHSplit
    check result.hsplitFilename.isSome

  test "Horizontal split with directory":
    let handler = setupHandler()
    let result = handler.executeHSplit(some("/tmp"))
    check result.kind == hrHSplit
    check result.hsplitFilename == some("/tmp")

suite "CommandModeHandler - executeNew/executeVnew/executeEnew":
  test "Execute new":
    let handler = setupHandler()
    let result = handler.executeNew()
    check result.kind == hrNew

  test "Execute vnew":
    let handler = setupHandler()
    let result = handler.executeVnew()
    check result.kind == hrVnew

  test "Execute enew":
    let handler = setupHandler()
    let result = handler.executeEnew()
    check result.kind == hrEnew

suite "CommandModeHandler - Buffer Navigation":
  test "Execute buffer next":
    let handler = setupHandler()
    let result = handler.executeBufferNext()
    check result.kind == hrBufferNext

  test "Execute buffer prev":
    let handler = setupHandler()
    let result = handler.executeBufferPrev()
    check result.kind == hrBufferPrev

  test "Execute buffer first":
    let handler = setupHandler()
    let result = handler.executeBufferFirst()
    check result.kind == hrBufferFirst

  test "Execute buffer last":
    let handler = setupHandler()
    let result = handler.executeBufferLast()
    check result.kind == hrBufferLast

  test "Execute buffer by number":
    let handler = setupHandler()
    let result = handler.executeBuffer("3")
    check result.kind == hrBuffer
    check result.bufferArg == "3"

  test "Execute buffer by name":
    let handler = setupHandler()
    let result = handler.executeBuffer("test.nim")
    check result.kind == hrBuffer
    check result.bufferArg == "test.nim"

suite "CommandModeHandler - executeBufferDelete":
  # The modified-buffer check lives in `deleteCurrentBuffer`/`deleteBufferByArg`,
  # which resolve the real target; the handler only carries `force` and the
  # target argument through.
  test "Defers the deletion target to deleteCurrentBuffer":
    let handler = setupHandler()

    let result = handler.executeBufferDelete(force = false)
    check result.kind == hrBufferDelete
    check result.forceBufferDelete == false
    check result.deleteBufferArg == ""

  test "Passes force through":
    let handler = setupHandler()

    let result = handler.executeBufferDelete(force = true)
    check result.kind == hrBufferDelete
    check result.forceBufferDelete == true

  test "Passes the buffer argument through":
    let handler = setupHandler()

    let result = handler.executeBufferDelete(force = false, bufferArg = "3")
    check result.kind == hrBufferDelete
    check result.deleteBufferArg == "3"

suite "CommandModeHandler - raw buffer gates":
  test "stripwhitespace refuses a raw buffer":
    # strip removes any trailing 0x09/0x20, which in UTF-16 can be half of a
    # code unit; the rest of the line then shifts by an odd number of bytes.
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "Hello   ")
    buffer.keepRaw = true

    let result = buffer.executeStripWhitespace()

    check result.kind == hrError
    check "raw undecodable bytes" in result.errorMessage
    check buffer.getLine(0) == "Hello   "

  test "substitute refuses a raw buffer":
    # The pattern is matched byte-wise, so it can land inside a code unit.
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "Hello")
    buffer.keepRaw = true

    let result = executeSubstitute(buffer, "l", "L", "g".parseSubstituteFlags)

    check result.kind == hrError
    check "raw undecodable bytes" in result.errorMessage
    check buffer.getLine(0) == "Hello"

suite "CommandModeHandler - executeStripWhitespace":
  test "Strip whitespace from lines":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "Hello   ")
    discard buffer.insert(1, "World  ")
    discard buffer.insert(2, "NoTrailing")

    let result = buffer.executeStripWhitespace()
    check result.kind == hrStripWhitespace
    check result.strippedLineCount == 2
    check buffer.getLine(0) == "Hello"
    check buffer.getLine(1) == "World"
    check buffer.getLine(2) == "NoTrailing"

  test "Strip whitespace with no trailing spaces":
    let buffer = setupBuffer(@["Line1", "Line2"])

    let result = buffer.executeStripWhitespace()
    check result.kind == hrStripWhitespace
    check result.strippedLineCount == 0

  test "Strip whitespace on read-only buffer reports error and leaves buffer intact":
    let buffer = setupBuffer(@["Hello   ", "World  "])
    buffer.readOnly = true

    let result = buffer.executeStripWhitespace()
    check result.kind == hrError
    check result.errorMessage == "Buffer is read-only"
    check buffer.getLine(0) == "Hello   "
    check buffer.getLine(1) == "World  "

suite "CommandModeHandler - executeQuickRun":
  test "Execute quickrun":
    let handler = setupHandler()
    let result = handler.executeQuickRun()
    check result.kind == hrQuickRun

suite "CommandModeHandler - executeSubstitute":
  test "A match that leaves the line as it was still changes it, as in Vim":
    for pattern in ["a", "x*"]:
      checkpoint "pattern: " & pattern
      let buffer = newTextBuffer("a")
      let version = buffer.contentVersion
      let result = executeSubstitute(
        buffer, pattern, if pattern == "a": "a" else: "", "".parseSubstituteFlags
      )
      check result.kind == hrSubstitute
      check buffer.contentVersion != version
      check buffer.undo().isOk

  test "Substitute on current line":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    let result =
      executeSubstitute(buffer, "hello", "hi", "".parseSubstituteFlags, currentLine = 0)
    check result.kind == hrSubstitute
    check result.hrSubstituteCount == 1
    check buffer.getLine(0) == "hi world"

  test "Substitute all occurrences with g flag":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello hello hello")

    let result = executeSubstitute(
      buffer, "hello", "hi", "g".parseSubstituteFlags, currentLine = 0
    )
    check result.kind == hrSubstitute
    check result.hrSubstituteCount == 3
    check buffer.getLine(0) == "hi hi hi"

  test "Substitute first occurrence without g flag":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello hello hello")

    let result =
      executeSubstitute(buffer, "hello", "hi", "".parseSubstituteFlags, currentLine = 0)
    check result.kind == hrSubstitute
    check result.hrSubstituteCount == 1
    check buffer.getLine(0) == "hi hello hello"

  test "Substitute on all lines with global range":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo")
    discard buffer.insert(1, "foo")
    discard buffer.insert(2, "foo")

    let result = executeSubstitute(
      buffer,
      "foo",
      "bar",
      "".parseSubstituteFlags,
      range = ExLineRange(kind: erkAll),
      currentLine = 0,
    )
    check result.kind == hrSubstitute
    check result.hrSubstituteCount == 3
    check buffer.getLine(0) == "bar"
    check buffer.getLine(1) == "bar"
    check buffer.getLine(2) == "bar"

  test "Substitute on line range":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo")
    discard buffer.insert(1, "foo")
    discard buffer.insert(2, "foo")
    discard buffer.insert(3, "foo")

    let result = executeSubstitute(
      buffer,
      "foo",
      "bar",
      "".parseSubstituteFlags,
      range = exAddresses(exLine(2), exLine(3)),
      currentLine = 0,
    )
    check result.kind == hrSubstitute
    check result.hrSubstituteCount == 2
    check buffer.getLine(0) == "foo"
    check buffer.getLine(1) == "bar"
    check buffer.getLine(2) == "bar"
    check buffer.getLine(3) == "foo"
    check result.hrSubstituteLastLine == 2

  test "A line break pushes the rest of the range down":
    let buffer = newTextBuffer("a,b\nc,d\ne,f")

    let result = executeSubstitute(
      buffer,
      ",",
      "\\r",
      "".parseSubstituteFlags,
      range = exAddresses(exLine(1), exLine(2)),
    )
    check result.kind == hrSubstitute
    check result.hrSubstituteCount == 2
    check result.hrSubstituteLastLine == 3
    check buffer.len == 5
    for i, line in ["a", "b", "c", "d", "e,f"]:
      check buffer.getLine(i) == line

    check buffer.undo().isOk
    check buffer.len == 3
    check buffer.getLine(0) == "a,b"
    check buffer.getLine(1) == "c,d"

  test "`n` counts and changes nothing, even in a read-only buffer":
    let buffer = newTextBuffer("a a\nb\na")
    buffer.readOnly = true
    let result = executeSubstitute(
      buffer, "a", "x", "gn".parseSubstituteFlags, ExLineRange(kind: erkAll)
    )
    check result.kind == hrHandled
    check result.statusMessage == "3 matches on 2 lines"
    check buffer.getLine(0) == "a a"

  test "`n` without `g` counts one match a line":
    let buffer = newTextBuffer("a a")
    let result = executeSubstitute(buffer, "a", "x", "n".parseSubstituteFlags)
    check result.statusMessage == "1 match on 1 line"

  test "`n` reports a pattern it does not find":
    let buffer = newTextBuffer("a")
    let result = executeSubstitute(buffer, "z", "x", "n".parseSubstituteFlags)
    check result.kind == hrError

  test "`e` lets a pattern it does not find pass, changing nothing":
    let buffer = newTextBuffer("a")
    for flags in ["e", "ne"]:
      let result = executeSubstitute(buffer, "z", "x", flags.parseSubstituteFlags)
      check result.kind == hrSubstituteNoMatch
      check buffer.getLine(0) == "a"

  test "A :s that finds nothing makes no undo step and keeps the content version":
    for flags in ["", "e"]:
      checkpoint "flags: " & flags
      let buffer = newTextBuffer("a")
      let version = buffer.contentVersion
      discard executeSubstitute(buffer, "z", "x", flags.parseSubstituteFlags)
      check buffer.contentVersion == version
      check buffer.undo().isErr

  test "`e` still refuses a range past the end":
    let buffer = newTextBuffer("a")
    let result = executeSubstitute(
      buffer,
      "a",
      "x",
      "e".parseSubstituteFlags,
      range = exAddresses(exLine(1), exLine(5)),
    )
    check result.kind == hrError

  test "Substitute ignores case when told to":
    let buffer = newTextBuffer("Foo foo FOO")
    let result = executeSubstitute(buffer, "foo", "x", "gi".parseSubstituteFlags)
    check result.kind == hrSubstitute
    check result.hrSubstituteCount == 3
    check buffer.getLine(0) == "x x x"

  test "Substitute keeps multi-byte text around a case-folded match":
    let buffer = newTextBuffer("あÉaい éa")
    let result = executeSubstitute(buffer, "éa", "x", "i".parseSubstituteFlags)
    check result.kind == hrSubstitute
    check buffer.getLine(0) == "あxい éa"

  test "Substitute with empty pattern returns error":
    let buffer = setupBuffer(@["hello"])

    let result = executeSubstitute(
      buffer, "", "replacement", "".parseSubstituteFlags, currentLine = 0
    )
    check result.kind == hrError
    check result.errorMessage == "Pattern required"

  test "Substitute with no matches returns error":
    let buffer = setupBuffer(@["hello world"])

    let result = executeSubstitute(
      buffer, "xyz", "replacement", "".parseSubstituteFlags, currentLine = 0
    )
    check result.kind == hrError
    check "Pattern not found" in result.errorMessage

  test "\\n puts a NUL, as Vim keeps one in a line":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello")

    let result = executeSubstitute(
      buffer, "hello", "hi\\nworld", "".parseSubstituteFlags, currentLine = 0
    )
    check result.kind == hrSubstitute
    check buffer.len == 1
    check buffer.getLine(0) == "hi\0world"

  test "Substitute with invalid range (start > end) returns error":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo")
    discard buffer.insert(1, "bar")
    discard buffer.insert(2, "baz")

    let result = executeSubstitute(
      buffer,
      "foo",
      "replaced",
      "".parseSubstituteFlags,
      range = exAddresses(exLine(3), exLine(1)),
      currentLine = 0,
    )
    check result.kind == hrError
    check "Invalid range" in result.errorMessage

  test "A range that ends on line 0 is backwards, before line 0 becomes line 1":
    # `1,$-1` in a one-line buffer, as Vim's E493.
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo,")
    let result = executeSubstitute(
      buffer,
      ",$",
      "",
      "".parseSubstituteFlags,
      range = exAddresses(exLine(1), exLast(-1)),
      currentLine = 0,
    )
    check result.kind == hrError
    check "Invalid range" in result.errorMessage
    check buffer.getLine(0) == "foo,"

  test "Line 0 at the start is line 1":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo")
    let result = executeSubstitute(
      buffer,
      "foo",
      "bar",
      "".parseSubstituteFlags,
      range = exAddresses(exLine(0), exLast()),
      currentLine = 0,
    )
    check result.kind == hrSubstitute
    check buffer.getLine(0) == "bar"

  test "Substitute with empty replacement (delete pattern)":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    let result =
      executeSubstitute(buffer, "hello ", "", "".parseSubstituteFlags, currentLine = 0)
    check result.kind == hrSubstitute
    check result.hrSubstituteCount == 1
    check buffer.getLine(0) == "world"

  test "Substitute on read-only buffer reports error and leaves buffer intact":
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello world")
    buffer.readOnly = true

    let result =
      executeSubstitute(buffer, "hello", "hi", "".parseSubstituteFlags, currentLine = 0)
    check result.kind == hrError
    check result.errorMessage == "Buffer is read-only"
    check buffer.getLine(0) == "hello world"

suite "CommandModeHandler - handleCommandModeInput":
  test "Empty command returns to normal mode":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":")
    check result.kind == hrHandled
    check result.modeTransition == some(EditorMode.Normal)

  test "Handle :q command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":q")
    check result.kind == hrCloseWindow

  test "Handle :q! command":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    # Modify buffer to set isModified flag
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.handleCommandModeInput(buffer, ":q!")
    check result.kind == hrCloseWindow
    check result.forceClose == true

  test "Handle :w command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":w")
    check result.kind == hrSave

  test "Handle :w filename command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":w test.txt")
    check result.kind == hrSave
    check result.saveFilename.isSome
    check result.saveFilename.get == "test.txt"

  test "Handle :wq command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":wq")
    check result.kind == hrSaveAndQuit

  test "Handle :x and :xit on a clean buffer":
    let handler = setupHandler()
    let buffer = setupBuffer()

    check handler.handleCommandModeInput(buffer, ":x").writeOnlyIfModified
    check handler.handleCommandModeInput(buffer, ":xit").writeOnlyIfModified

  test "Handle :x on a modified buffer":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.handleCommandModeInput(buffer, ":x")

    check result.kind == hrSaveAndQuit

  test "Handle :wa command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":wa")
    check result.kind == hrSaveAll
    check result.forceSaveAll == false

  test "Handle :wa! command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":wa!")
    check result.kind == hrSaveAll
    check result.forceSaveAll == true

  test "Handle :wqa command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":wqa")
    check result.kind == hrSaveAllAndQuit
    check result.forceSaveAllAndQuitAfter == false

  test "Handle :wqa! command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":wqa!")
    check result.kind == hrSaveAllAndQuit
    check result.forceSaveAllAndQuitAfter == true

  test "Handle :qa command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":qa")
    check result.kind == hrQuit

  test "Handle :cq command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":cq")
    check result.kind == hrCquit

  test "Handle :restart":
    let handler = setupHandler()
    let buffer = setupBuffer()
    buffer.markSaved()

    let result = handler.handleCommandModeInput(buffer, ":restart")
    check result.kind == hrQuit
    check result.restart
    check not result.endJobs

  test "Handle :restart with a modified buffer, as :qa":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.handleCommandModeInput(buffer, ":restart")
    check result.kind == hrError
    check result.errorMessage == "No write since last change (add ! to override)"

  test "Handle :restart with another modified buffer, as :qa":
    let handler = setupHandler()
    let buffer = setupBuffer()
    buffer.markSaved()

    let result =
      handler.handleCommandModeInput(buffer, ":restart", otherModifiedCount = 2)
    check result.kind == hrError

  test "Handle :restart! with a modified buffer":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.handleCommandModeInput(buffer, ":restart!")
    check result.kind == hrQuit
    check result.restart
    check result.endJobs

  test ":qa does not restart":
    let handler = setupHandler()
    let buffer = setupBuffer()
    buffer.markSaved()

    let result = handler.handleCommandModeInput(buffer, ":qa")
    check result.kind == hrQuit
    check not result.restart

  test "Handle :cq with modified buffer":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Hello"])
    discard buffer.insertText(BufferPosition(line: 0, column: 5), "!")

    let result = handler.handleCommandModeInput(buffer, ":cq")
    check result.kind == hrCquit

  test "Handle :123 (goto line)":
    let handler = setupHandler()
    let buffer = setupBuffer(@["Line 1", "Line 2", "Line 3"])

    let result = handler.handleCommandModeInput(buffer, ":2")
    check result.kind == hrGotoLine
    check result.lineNumber == 2

  test "Handle :set number":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":set number")
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoNumber
    check result.boolValue == true

  test "Handle :set relativenumber":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":set relativenumber")
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoRelativeNumber
    check result.boolValue == true

  test "Handle :set nornu":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":set nornu")
    check result.kind == hrSetBoolOption
    check result.boolOption == bsoRelativeNumber
    check result.boolValue == false

  test "Handle :syntax on and off":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let on = handler.handleCommandModeInput(buffer, ":syntax on")
    check on.kind == hrSetSyntaxLanguage
    check on.followFiletype
    check on.allBuffers
    let off = handler.handleCommandModeInput(buffer, ":syntax off")
    check off.kind == hrSetBoolOption
    check off.boolOption == bsoSyntax
    check not off.boolValue
    check handler.handleCommandModeInput(buffer, ":syntax").kind == hrShowOption

  test "Handle :set syntax off, false and on":
    let handler = setupHandler()
    let buffer = setupBuffer()

    for input in [
      ":set syntax=off", ":set syntax off", ":set syntax false", ":set syntax=false"
    ]:
      let result = handler.handleCommandModeInput(buffer, input)
      check result.kind == hrSetSyntaxLanguage
      check result.highlightLanguage == langNone
    for input in [":set syntax=on", ":set syntax on"]:
      let result = handler.handleCommandModeInput(buffer, input)
      check result.kind == hrSetSyntaxLanguage
      check result.followFiletype

  test "Handle :set mouse with Vim's flags":
    let handler = setupHandler()
    let buffer = setupBuffer()

    for (input, value) in [
      (":set mouse=a", true), (":set mouse=nvi", true), (":set mouse=", false)
    ]:
      let result = handler.handleCommandModeInput(buffer, input)
      check result.kind == hrSetBoolOption
      check result.boolOption == bsoMouse
      check result.boolValue == value
    for args in ["mouse=0", "mouse=off", "mouse a", "nomouse=a"]:
      let result = handler.handleCommandModeInput(buffer, ":set " & args)
      check result.kind == hrError
      check result.errorMessage == "E474: Invalid argument: " & args

  test "Handle :set syntax=java and :set syn java":
    let handler = setupHandler()
    let buffer = setupBuffer()

    for input in [":set syntax=java", ":set syntax java", ":set syn=java"]:
      let result = handler.handleCommandModeInput(buffer, input)
      check result.kind == hrSetSyntaxLanguage
      check result.highlightLanguage == langJava

  test "Handle :set with a second word on another option":
    let handler = setupHandler()
    let buffer = setupBuffer()

    for (input, args) in [(":set nu rnu", "nu rnu"), (":set tabstop 4", "tabstop 4")]:
      let result = handler.handleCommandModeInput(buffer, input)
      check result.kind == hrError
      check result.errorMessage == "E474: Invalid argument: " & args

  test "Handle :set nu!, :set invnu, :set nu? and :set ts":
    let handler = setupHandler()
    let buffer = setupBuffer()

    for input in [":set nu!", ":set invnu"]:
      let result = handler.handleCommandModeInput(buffer, input)
      check result.kind == hrToggleBoolOption
      check result.toggledOption == bsoNumber
    for (input, expected) in [(":set nu?", "number"), (":set ts", "tabstop")]:
      let result = handler.handleCommandModeInput(buffer, input)
      check result.kind == hrShowOption
      check result.shownOption.longName == expected

  test "Handle :help command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":help")
    check result.kind == hrEnterHelpViewer

  test "Handle :undo and :redo commands":
    let handler = setupHandler()
    let buffer = setupBuffer()

    check handler.handleCommandModeInput(buffer, ":u").kind == hrUndo
    check handler.handleCommandModeInput(buffer, ":undo").kind == hrUndo
    check handler.handleCommandModeInput(buffer, ":redo").kind == hrRedo

  test "Handle :vs command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":vs")
    check result.kind == hrVSplit

  test "Handle :sp command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":sp")
    check result.kind == hrHSplit

  test "Handle :new command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":new")
    check result.kind == hrNew

  test "Handle :vnew command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":vnew")
    check result.kind == hrVnew

  test "Handle :only command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":only")
    check result.kind == hrOnlyWindow

  test "Handle :bn command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":bn")
    check result.kind == hrBufferNext

  test "Handle :bp command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":bp")
    check result.kind == hrBufferPrev

  test "Handle :bd command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":bd")
    check result.kind == hrBufferDelete

  test "Handle :log command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":log")
    check result.kind == hrEnterLogViewer

  test "Handle :! shell command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":!ls -la")
    check result.kind == hrShellCommand
    check result.shellCommand == "ls -la"

  test "Handle :bg command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":bg")
    check result.kind == hrBackground

  test "Handle :build command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":build")
    check result.kind == hrBuild

  test "Handle :debug command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":debug")
    check result.kind == hrDebug

  test "Handle :config command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":config")
    check result.kind == hrConfig

  test "Handle :lsplog command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":lsplog")
    check result.kind == hrLspLog

  test "Handle :lspformat command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":lspformat")
    check result.kind == hrLspFormat

  test "Handle :lsprestart command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":lsprestart")
    check result.kind == hrLspRestart

  test "Handle :jump command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":jump")
    check result.kind == hrJumpList

  test "Handle :changes command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":changes")
    check result.kind == hrChanges

  test "Handle :registers command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":registers a-")
    check result.kind == hrRegisters
    check result.hrRegisterNames == "a-"

  test "Handle :display command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":display")
    check result.kind == hrRegisters
    check result.hrRegisterNames == ""

  test ":registers takes no range":
    let handler = setupHandler()
    let buffer = setupBuffer()

    check handler.handleCommandModeInput(buffer, ":1registers").kind != hrRegisters

  test "Handle :cd command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":cd /tmp")
    check result.kind == hrChangeDir
    check result.changeDirPath == some("/tmp")

  test "Handle :pwd command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":pwd")
    check result.kind == hrPrintWorkingDir

  test "Handle :version command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":version")
    check result.kind == hrVersion

  test "Handle :man command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":man test")
    check result.kind == hrMan
    check result.hrManPage == "test"

  test "Handle :recent command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":recent")
    when defined(macosx):
      check result.kind == hrError
      check result.errorMessage == ":recent is not supported on macOS"
    else:
      check result.kind == hrRecentFile

  test "Handle :backup command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":backup")
    check result.kind == hrEnterBackupManager

  test "Handle :theme command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":theme dark")
    check result.kind == hrTheme
    check result.hrThemeName == "dark"

  test "Handle :lspfold command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":lspfold")
    check result.kind == hrLspFold

  test "Handle :lspexecommand command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":lspexecommand mycommand arg1")
    check result.kind == hrLspExecuteCommand
    check result.hrLspCommand == "mycommand"

  test "Handle :lspcallhierarchyincoming command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":lspcallhierarchyincoming")
    check result.kind == hrLspCallHierarchyIncoming

  test "Handle :lspcallhierarchyoutgoing command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":lspcallhierarchyoutgoing")
    check result.kind == hrLspCallHierarchyOutgoing

  test "Handle :e filename command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":e test.nim")
    check result.kind == hrEdit
    check result.editFilename.get.endsWith("test.nim")

  test "Handle :b buffer number command":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":b 2")
    check result.kind == hrBuffer
    check result.bufferArg == "2"

  test "Handle :%s substitute command":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo")
    discard buffer.insert(1, "foo")

    let result = handler.handleCommandModeInput(buffer, ":%s/foo/bar/")
    check result.kind == hrSubstitute

  test "Handle :s substitute command on current line":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "hello world")

    let result = handler.handleCommandModeInput(buffer, ":s/hello/hi/", currentLine = 0)
    check result.kind == hrSubstitute
    check result.hrSubstituteCount == 1

  test "Handle :bnext command (alias for :bn)":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":bnext")
    check result.kind == hrBufferNext

  test "Handle :bprev command (alias for :bp)":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":bprev")
    check result.kind == hrBufferPrev

  test "Handle :bfirst command (alias for :bf)":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":bfirst")
    check result.kind == hrBufferFirst

  test "Handle :blast command (alias for :bl)":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":blast")
    check result.kind == hrBufferLast

  test "Handle :bdelete command (alias for :bd)":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":bdelete")
    check result.kind == hrBufferDelete

  test "Handle :ls command (alias for :buffers)":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":ls")
    check result.kind == hrEnterBufferManager

  test "Handle :messages command (alias for :log)":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":messages")
    check result.kind == hrEnterLogViewer

  test "Handle :quickrun command (alias for :run)":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":quickrun")
    check result.kind == hrQuickRun

  # Range substitute commands
  test "Handle :1,10s/foo/bar/ range substitute command":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo")
    discard buffer.insert(1, "foo")
    discard buffer.insert(2, "foo")

    let result = handler.handleCommandModeInput(buffer, ":1,2s/foo/bar/")
    check result.kind == hrSubstitute

  test "Handle :5s/foo/bar/ single line substitute command":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    for i in 0 .. 5:
      if i == 0:
        discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo")
      else:
        discard buffer.insert(i, "foo")

    let result = handler.handleCommandModeInput(buffer, ":3s/foo/bar/")
    check result.kind == hrSubstitute

  test "Handle :%s/foo/bar/g global substitute with g flag":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "foo foo")
    discard buffer.insert(1, "foo foo")

    let result = handler.handleCommandModeInput(buffer, ":%s/foo/bar/g")
    check result.kind == hrSubstitute
    check result.hrSubstituteCount == 4

  test "Handle unknown command returns error":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":unknowncommand")
    check result.kind == hrError

suite "CommandModeHandler - handleCommandModeInput map commands":
  test "Handle :nmap returns hrMapAdd":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":nmap C-s Escape")
    check result.kind == hrMapAdd
    check result.mapAddLhs == "C-s"
    check result.mapAddRhs == "Escape"
    check EditorMode.Normal in result.mapAddModes
    check result.mapAddModes.len == 1

  test "Handle :imap returns hrMapAdd for Insert":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":imap jj Escape")
    check result.kind == hrMapAdd
    check result.mapAddLhs == "jj"
    check result.mapAddRhs == "Escape"
    check EditorMode.Insert in result.mapAddModes

  test "Handle :vmap returns hrMapAdd for Visual modes":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":vmap C-c Escape")
    check result.kind == hrMapAdd
    check EditorMode.Visual in result.mapAddModes
    check EditorMode.VisualBlock in result.mapAddModes
    check EditorMode.VisualLine in result.mapAddModes

  test "Handle :rmap returns hrMapAdd for Replace":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":rmap C-a Escape")
    check result.kind == hrMapAdd
    check EditorMode.Replace in result.mapAddModes

  test "Handle :map returns hrMapAdd for all modes":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":map C-a Escape")
    check result.kind == hrMapAdd
    check result.mapAddModes.len == 6

  test "Handle :nunmap returns hrMapRemove":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":nunmap C-s")
    check result.kind == hrMapRemove
    check result.mapRemoveLhs == "C-s"
    check EditorMode.Normal in result.mapRemoveModes

  test "Handle :unmap returns hrMapRemove for all modes":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":unmap C-s")
    check result.kind == hrMapRemove
    check result.mapRemoveModes.len == 6

  test "Handle :nmapclear returns hrMapClear":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":nmapclear")
    check result.kind == hrMapClear
    check EditorMode.Normal in result.mapClearModes

  test "Handle :mapclear returns hrMapClear for all modes":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":mapclear")
    check result.kind == hrMapClear
    check result.mapClearModes.len == 6

  test "Handle :nnoremap alias":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":nnoremap C-a g g")
    check result.kind == hrMapAdd
    check result.mapAddLhs == "C-a"
    check result.mapAddRhs == "g g"
    check EditorMode.Normal in result.mapAddModes

  test "Handle :nmap without args returns hrMapList":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":nmap")
    check result.kind == hrMapList
    check result.mapListModes == @[EditorMode.Normal]

  test "Handle :map without args returns hrMapList for all modes":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":map")
    check result.kind == hrMapList
    check result.mapListModes.len == 6

  test "Handle :nmap with only LHS returns hrMapList with prefix":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":nmap C-s")
    check result.kind == hrMapList
    check result.mapListModes == @[EditorMode.Normal]
    check result.mapListPrefix == "C-s"

  test "Handle :map with only LHS returns hrMapList with prefix for all modes":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":map C-s")
    check result.kind == hrMapList
    check result.mapListModes.len == 6
    check result.mapListPrefix == "C-s"

suite "CommandModeHandler - executeSet enum coverage":
  ## Verify that every setting enum value is reachable from executeSet.
  ## If a new enum value is added but no :set option string maps to it,
  ## these tests will fail.

  test "Every BoolSettingOption is reachable via executeSet":
    let handler = setupHandler()

    # Map from primary option name to the enum value it produces.
    const boolOptions: seq[(string, BoolSettingOption)] = @[
      ("number", bsoNumber),
      ("relativenumber", bsoRelativeNumber),
      ("cursorline", bsoCursorLine),
      ("cursorcolumn", bsoCursorColumn),
      ("statusline", bsoStatusLine),
      ("syntax", bsoSyntax),
      ("indentationlines", bsoIndentationLines),
      ("autoindent", bsoAutoIndent),
      ("autocloseparen", bsoAutoCloseParen),
      ("autodeleteparen", bsoAutoDeleteParen),
      ("clipboard", bsoClipboard),
      ("smoothscroll", bsoSmoothScroll),
      ("livereload", bsoLiveReloadOfConf),
      ("icon", bsoShowIcons),
      ("highlightcurrentline", bsoHighlightCurrentLine),
      ("highlightcurrentword", bsoHighlightCurrentWord),
      ("highlightfullspace", bsoHighlightFullWidthSpace),
      ("highlightparen", bsoHighlightPairOfParen),
      ("highlightfindchar", bsoHighlightFindChar),
      ("highlightcolorcode", bsoHighlightColorCode),
      ("highlightgitconflict", bsoHighlightGitConflict),
      ("highlightgitconflicttwocolor", bsoHighlightGitConflictTwoColor),
      ("highlighturi", bsoHighlightUri),
      ("highlightyank", bsoHighlightYank),
      ("multistatusline", bsoMultipleStatusLine),
      ("ignorecase", bsoIgnoreCase),
      ("smartcase", bsoSmartCase),
      ("incsearch", bsoIncSearch),
      ("hlsearch", bsoHlSearch),
      ("buildonsave", bsoBuildOnSave),
      ("showgitinactive", bsoShowGitInactive),
      ("wrap", bsoLineWrap),
      ("expandtab", bsoExpandTab),
      ("scrollbar", bsoScrollbar),
      ("foldenable", bsoFoldEnable),
      ("splitright", bsoSplitRight),
      ("splitbelow", bsoSplitBelow),
      ("mouse", bsoMouse),
      ("undofile", bsoUndoFile),
    ]

    # Verify each option returns the expected enum value
    var coveredValues: HashSet[BoolSettingOption]
    for (name, expected) in boolOptions:
      let r = handler.executeSet(name, none(string))
      check r.kind == hrSetBoolOption
      check r.boolOption == expected
      coveredValues.incl(r.boolOption)

    # Verify all enum values are covered
    for v in BoolSettingOption:
      check v in coveredValues

  test "Every IntSettingOption is reachable via executeSet":
    let handler = setupHandler()

    const intOptions: seq[(string, IntSettingOption)] = @[
      ("tabstop", isoTabStop),
      ("shiftwidth", isoShiftWidth),
      ("softtabstop", isoSoftTabStop),
      ("scrollbarwidth", isoScrollbarWidth),
    ]

    var coveredValues: HashSet[IntSettingOption]
    for (name, expected) in intOptions:
      let r = handler.executeSet(name, some("1"))
      check r.kind == hrSetIntOption
      check r.intOption == expected
      coveredValues.incl(r.intOption)

    for v in IntSettingOption:
      check v in coveredValues

  test "Every FloatSettingOption is reachable via executeSet":
    let handler = setupHandler()

    const floatOptions: seq[(string, FloatSettingOption)] =
      @[("scrollfriction", fsoScrollFriction), ("scrollairdrag", fsoScrollAirDrag)]

    var coveredValues: HashSet[FloatSettingOption]
    for (name, expected) in floatOptions:
      let r = handler.executeSet(name, some("1.0"))
      check r.kind == hrSetFloatOption
      check r.floatOption == expected
      coveredValues.incl(r.floatOption)

    for v in FloatSettingOption:
      check v in coveredValues

suite "CommandModeHandler - address resolution":
  test "$ is the last line of the buffer":
    let handler = setupHandler()
    let buffer = setupBuffer(@["one", "two", "three", "four"])

    let r = handler.executeDelete(
      buffer, range = exAddresses(exLine(3), exLast()), currentLine = 0
    )
    check r.kind == hrDeleteLines
    check buffer.len == 2
    check buffer.getLine(0) == "one"
    check buffer.getLine(1) == "two"

  test "An offset counts from the address it follows":
    let handler = setupHandler()
    let buffer = setupBuffer(@["one", "two", "three", "four", "five"])

    let r = handler.executeDelete(
      buffer, range = exAddresses(exCurrent(1), exCurrent(2)), currentLine = 1
    )
    check r.kind == hrDeleteLines
    check buffer.len == 3
    check buffer.getLine(1) == "two"
    check buffer.getLine(2) == "five"

  test "An address outside the buffer is refused, not moved onto the edge":
    # Clamping it would delete lines the user did not name.
    let handler = setupHandler()
    let buffer = setupBuffer(@["one", "two"])

    for range in [
      exAddresses(exLine(1), exLast(99)),
      exAddresses(exLine(1), exLine(100)),
      exAddresses(exCurrent(-5), exLine(1)),
      exAddresses(exLine(1, -2), exLine(1)),
    ]:
      let r = handler.executeDelete(buffer, range = range, currentLine = 0)
      check r.kind == hrError
      check buffer.len == 2

  test "Line 0 beside a comma addresses the first line":
    # The gap above the first line is not a line, but it starts a range at one:
    # `:0,1d` deletes the first line rather than being refused.
    let handler = setupHandler()
    let buffer = setupBuffer(@["one", "two"])

    let r = handler.executeDelete(
      buffer, range = exAddresses(exLine(0), exLine(1)), currentLine = 0
    )
    check r.kind == hrDeleteLines
    check buffer.len == 1
    check buffer.getLine(0) == "two"

  test "The same line by two spellings gets the same answer":
    # `:0` and `:1-1` both name the line above the first one.
    let handler = setupHandler()

    for range in [
      exAddresses(exLine(0), exLine(1)), exAddresses(exLine(1, -1), exLine(1))
    ]:
      let buffer = setupBuffer(@["one", "two"])
      let r = handler.executeDelete(buffer, range = range, currentLine = 0)
      check r.kind == hrDeleteLines
      check buffer.len == 1
      check buffer.getLine(0) == "two"

  test "An offset large enough to overflow saturates instead of trapping":
    let handler = setupHandler()
    let buffer = setupBuffer(@["one", "two"])

    let r = handler.executeDelete(
      buffer, range = exAddresses(exLine(1), exLast(high(int))), currentLine = 0
    )
    check r.kind == hrError
    check buffer.len == 2

suite "CommandModeHandler - marks in a range":
  proc marked(): TextBuffer =
    result = setupBuffer(@["1", "2", "3", "4", "5", "6"])
    result.namedMarks['a'] = some(BufferPosition(line: 1, column: 0))
    result.namedMarks['b'] = some(BufferPosition(line: 3, column: 0))

  const Area = exAddresses(exMark("<"), exMark(">"))

  proc visual(start, cursor: int): Option[VisualArea] =
    some(
      VisualArea(
        start: BufferPosition(line: start),
        cursor: BufferPosition(line: cursor),
        kind: vskLine,
      )
    )

  test "The Visual area, whichever way it was selected":
    let buffer = marked()
    for area in [visual(1, 4), visual(4, 1)]:
      buffer.lastVisual = area
      check buffer.resolveExRange(Area, 0).get == (first: 1, last: 4)
      check buffer.resolveExRange(exAddresses(exMark("<", 1), exMark(">", -1)), 0).get ==
        (first: 2, last: 3)

  test "Named marks":
    check marked().resolveExRange(exAddresses(exMark("a"), exMark("b")), 0).get ==
      (first: 1, last: 3)

  test "A backwards range is refused":
    let r = marked().resolveExRange(exAddresses(exMark("b"), exMark("a")), 0)
    check r.error == "Invalid range: start line > end line"

  test "An unset mark, one whose line is gone and an unknown one are refused":
    let buffer = marked()
    check buffer.resolveExRange(Area, 0).error == "Mark not set: <"
    check buffer.resolveExRange(exAddresses(exMark("c"), exLast()), 0).error ==
      "Mark not set: c"
    buffer.namedMarks['c'] = some(BufferPosition(line: 6, column: 0))
    check buffer.resolveExRange(exAddresses(exMark("c"), exLast()), 0).error ==
      "Mark not set: c"
    check buffer.resolveExRange(exAddresses(exMark("A"), exLast()), 0).error ==
      "E78: Unknown mark: A"

  test "An offset past the end is refused":
    check marked().resolveExRange(exAddresses(exMark("a"), exMark("b", 3)), 0).error ==
      "Line out of range"

  test "A closed fold is covered whole":
    let buffer = marked()
    check buffer.foldState.addFold(3, 4, collapsed = true)
    check buffer.resolveExRange(exAddresses(exMark("a"), exMark("b")), 0).get ==
      (first: 1, last: 4)

  test "A mark alone moves to its line, and is not moved to the last line when unset":
    let
      handler = setupHandler()
      buffer = marked()
    check handler.executeGotoLine(buffer, exMark("a")).lineNumber == 2
    check handler.executeGotoLine(buffer, exMark("a", 99)).lineNumber == 6
    let unset = handler.executeGotoLine(buffer, exMark("c"))
    check unset.kind == hrError
    check unset.errorMessage == "Mark not set: c"

  test "A range alone refuses an unset first mark, though it moves to the last":
    let
      handler = setupHandler()
      buffer = marked()
    let unset = handler.executeGotoLine(buffer, exLine(5), first = some(exMark("c")))
    check unset.kind == hrError
    check unset.errorMessage == "Mark not set: c"
    check handler.executeGotoLine(buffer, exLine(5), first = some(exMark("a"))).lineNumber ==
      5

suite "CommandModeHandler - executeFilter":
  test "The whole buffer is handed over with every line newline-terminated":
    let handler = setupHandler()
    let buffer = setupBuffer(@["b", "a", "c"])

    let r = handler.executeFilter(
      buffer, "sort", range = ExLineRange(kind: erkAll), currentLine = 0
    )
    check r.kind == hrFilter
    check r.hrFilterFirst == 0
    check r.hrFilterLast == 2
    check r.hrFilterCommand == "sort"

  test "A range takes only its lines":
    let handler = setupHandler()
    let buffer = setupBuffer(@["one", "two", "three", "four"])

    let r = handler.executeFilter(
      buffer, "cat", range = exAddresses(exLine(2), exLine(3)), currentLine = 0
    )
    check r.kind == hrFilter
    check r.hrFilterFirst == 1
    check r.hrFilterLast == 2

  test "Without a range it is the current line alone":
    let handler = setupHandler()
    let buffer = setupBuffer(@["one", "two", "three"])

    let r = handler.executeFilter(
      buffer, "cat", range = ExLineRange(kind: erkCurrent), currentLine = 1
    )
    check r.hrFilterFirst == 1
    check r.hrFilterLast == 1

  test "Nothing is changed here, so the version is the one that was read":
    # The command runs asynchronously; this only describes the run.
    let handler = setupHandler()
    let buffer = setupBuffer(@["a"])

    let r = handler.executeFilter(
      buffer, "cat", range = ExLineRange(kind: erkAll), currentLine = 0
    )
    check r.hrFilterVersion == buffer.contentVersion
    check r.hrFilterBufferId == buffer.id
    check buffer.getLine(0) == "a"

  test "A read-only buffer is refused before the command is started":
    let handler = setupHandler()
    let buffer = setupBuffer(@["a"])
    buffer.readOnly = true

    let r = handler.executeFilter(
      buffer, "cat", range = ExLineRange(kind: erkAll), currentLine = 0
    )
    check r.kind == hrError

  test "An empty command is refused":
    let handler = setupHandler()
    let buffer = setupBuffer(@["a"])

    let r = handler.executeFilter(
      buffer, "", range = ExLineRange(kind: erkAll), currentLine = 0
    )
    check r.kind == hrError

  test "A range that ends before it starts is refused":
    let handler = setupHandler()
    let buffer = setupBuffer(@["one", "two", "three"])

    let r = handler.executeFilter(
      buffer, "cat", range = exAddresses(exLine(3), exLine(1)), currentLine = 0
    )
    check r.kind == hrError

suite "CommandModeHandler - executeDelete":
  test "Delete current line":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")
    discard buffer.insert(2, "line3")

    let result = handler.executeDelete(buffer, currentLine = 1)
    check result.kind == hrDeleteLines
    check result.hrDeletedLineCount == 1
    check result.hrDeletedLines == @["line2"]
    check buffer.len == 2
    check buffer.getLine(0) == "line1"
    check buffer.getLine(1) == "line3"

  test "Delete all lines with :%d":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")
    discard buffer.insert(2, "line3")

    let result = handler.executeDelete(buffer, range = ExLineRange(kind: erkAll))
    check result.kind == hrDeleteLines
    check result.hrDeletedLineCount == 3
    check result.hrDeletedLines == @["line1", "line2", "line3"]
    check buffer.len == 1
    check buffer.getLine(0) == ""

  test "Delete all lines drops the folds it emptied":
    # The last line is cleared rather than deleted, so the fold shift never sees
    # it go: without an explicit drop the empty buffer keeps a fold marker.
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")
    discard buffer.insert(2, "line3")
    check buffer.foldState.addFold(0, 2, collapsed = true)

    let result = handler.executeDelete(buffer, range = ExLineRange(kind: erkAll))
    check result.kind == hrDeleteLines
    check buffer.len == 1
    check buffer.getLine(0) == ""
    check buffer.foldState.folds.len == 0

  test "A range widened over the whole buffer drops the folds too":
    # `:1d` on a fold covering everything snaps to the whole buffer, so it takes
    # the same clear-the-last-line path as `:%d`.
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")
    discard buffer.insert(2, "line3")
    check buffer.foldState.addFold(0, 2, collapsed = true)

    let result = handler.executeDelete(
      buffer, range = exAddresses(exLine(1), exLine(1)), currentLine = 0
    )
    check result.kind == hrDeleteLines
    check result.hrDeletedLineCount == 3
    check buffer.len == 1
    check buffer.getLine(0) == ""
    check buffer.foldState.folds.len == 0

  test "Delete line range":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")
    discard buffer.insert(2, "line3")
    discard buffer.insert(3, "line4")

    let result =
      handler.executeDelete(buffer, range = exAddresses(exLine(2), exLine(3)))
    check result.kind == hrDeleteLines
    check result.hrDeletedLineCount == 2
    check result.hrDeletedLines == @["line2", "line3"]
    check buffer.len == 2
    check buffer.getLine(0) == "line1"
    check buffer.getLine(1) == "line4"

  test "Delete with invalid range returns error":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")

    let result =
      handler.executeDelete(buffer, range = exAddresses(exLine(3), exLine(1)))
    check result.kind == hrError

  test "Delete single line by range":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")
    discard buffer.insert(2, "line3")

    let result =
      handler.executeDelete(buffer, range = exAddresses(exLine(2), exLine(2)))
    check result.kind == hrDeleteLines
    check result.hrDeletedLineCount == 1
    check buffer.len == 2
    check buffer.getLine(0) == "line1"
    check buffer.getLine(1) == "line3"

  test "Delete on single-line buffer leaves one empty line":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "only line")

    let result = handler.executeDelete(buffer, currentLine = 0)
    check result.kind == hrDeleteLines
    check result.hrDeletedLineCount == 1
    check result.hrDeletedLines == @["only line"]
    check buffer.len == 1
    check buffer.getLine(0) == ""

  test "Delete first line":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")
    discard buffer.insert(2, "line3")

    let result = handler.executeDelete(buffer, currentLine = 0)
    check result.kind == hrDeleteLines
    check result.hrDeletedLineCount == 1
    check result.hrDeletedLines == @["line1"]
    check buffer.len == 2
    check buffer.getLine(0) == "line2"
    check buffer.getLine(1) == "line3"

  test "Delete last line":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")
    discard buffer.insert(2, "line3")

    let result = handler.executeDelete(buffer, currentLine = 2)
    check result.kind == hrDeleteLines
    check result.hrDeletedLineCount == 1
    check result.hrDeletedLines == @["line3"]
    check buffer.len == 2
    check buffer.getLine(0) == "line1"
    check buffer.getLine(1) == "line2"

  test "Delete with dot range (currentLine resolution)":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")
    discard buffer.insert(2, "line3")
    discard buffer.insert(3, "line4")

    # startLine=0 means current line, endLine=3 means line 3 (1-based)
    let result = handler.executeDelete(
      buffer, range = exAddresses(exCurrent(), exLine(3)), currentLine = 1
    )
    check result.kind == hrDeleteLines
    check result.hrDeletedLineCount == 2
    check result.hrDeletedLines == @["line2", "line3"]
    check buffer.len == 2
    check buffer.getLine(0) == "line1"
    check buffer.getLine(1) == "line4"

  test "Delete with endLine beyond buffer is refused":
    # `$` is how the end of the buffer is named; a number past it is a typo,
    # and clamping it would delete whatever happened to be in the way.
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")

    let result =
      handler.executeDelete(buffer, range = exAddresses(exLine(1), exLine(100)))
    check result.kind == hrError
    check buffer.len == 2

    let toLast = handler.executeDelete(buffer, range = exAddresses(exLine(1), exLast()))
    check toLast.kind == hrDeleteLines
    check toLast.hrDeletedLineCount == 2

  test "Delete with startLine beyond buffer returns error":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")

    let result =
      handler.executeDelete(buffer, range = exAddresses(exLine(10), exLine(20)))
    check result.kind == hrError

  test "Delete on read-only buffer reports error and does not populate deleted text":
    let handler = setupHandler()
    let buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "line1")
    discard buffer.insert(1, "line2")
    buffer.readOnly = true

    let result = handler.executeDelete(buffer, currentLine = 0)
    # hrError instead of hrDeleteLines guarantees result_processor's
    # storeDeleted branch never fires -- the register cannot be polluted.
    check result.kind == hrError
    check result.errorMessage == "Buffer is read-only"
    check buffer.len == 2
    check buffer.getLine(0) == "line1"
    check buffer.getLine(1) == "line2"

suite "CommandModeHandler - Ex ranges cover closed folds whole":
  # An Ex range that reaches into a closed fold is adjusted to the fold's first
  # and last line, so the command acts on all of it. The fold itself stays as
  # the user left it.
  test "substitute widens its range to the whole fold":
    let buffer = setupBuffer(@["aaa", "foo", "foo", "ccc"])
    check buffer.foldState.addFold(1, 3, collapsed = true)
    # :2s/foo/bar/ -> 1-based line 2 == index 1, the fold start. The range widens
    # to 1..3, so the match on the hidden line 2 is replaced as well.
    let result = executeSubstitute(
      buffer,
      "foo",
      "bar",
      "".parseSubstituteFlags,
      range = exAddresses(exLine(2), exLine(2)),
      currentLine = 0,
    )
    check result.kind == hrSubstitute
    check buffer.getLine(1) == "bar"
    check buffer.getLine(2) == "bar"
    check buffer.foldState.isClosed(buffer.foldState.foldIndexAt(1).get) == true

  test "substitute leaves a fold without a match closed":
    let buffer = setupBuffer(@["foo", "bbb", "ccc", "ddd"])
    check buffer.foldState.addFold(1, 3, collapsed = true) # no 'foo' inside
    # :%s/foo/bar/ matches only line 0
    let result = executeSubstitute(
      buffer,
      "foo",
      "bar",
      "".parseSubstituteFlags,
      range = ExLineRange(kind: erkAll),
      currentLine = 0,
    )
    check result.kind == hrSubstitute
    check buffer.getLine(0) == "bar"
    check buffer.foldState.isClosed(buffer.foldState.foldIndexAt(1).get) == true

  test "delete widens its range to the whole fold":
    let handler = setupHandler()
    let buffer = setupBuffer(@["a", "b", "c", "d", "e", "f"])
    check buffer.foldState.addFold(2, 4, collapsed = true)
    # :3d -> 1-based line 3 == index 2, the fold start. The range widens to 2..4,
    # so the whole fold is deleted rather than one line out of the middle of it.
    let result = handler.executeDelete(
      buffer, range = exAddresses(exLine(3), exLine(3)), currentLine = 0
    )
    check result.kind == hrDeleteLines
    check buffer.len == 3
    check buffer.getLine(0) == "a"
    check buffer.getLine(1) == "b"
    check buffer.getLine(2) == "f"
    check result.hrDeleteStartLine == 2

  test "a fold reaching past the end of the buffer does not read out of range":
    # Fold state can name lines the buffer no longer has (a reload that shrank
    # it, before the folds are clamped). Widening must not carry the range past
    # the end.
    let handler = setupHandler()
    let buffer = setupBuffer(@["a", "b", "c"])
    check buffer.foldState.addFold(1, 9, collapsed = true)
    let result = handler.executeDelete(
      buffer, range = exAddresses(exLine(2), exLine(2)), currentLine = 0
    )
    check result.kind == hrDeleteLines
    check buffer.len == 1
    check buffer.getLine(0) == "a"

  test "substitute over a fold reaching past the end stays in range":
    let buffer = setupBuffer(@["foo", "foo", "foo"])
    check buffer.foldState.addFold(1, 9, collapsed = true)
    let result = executeSubstitute(
      buffer,
      "foo",
      "bar",
      "".parseSubstituteFlags,
      range = exAddresses(exLine(2), exLine(2)),
      currentLine = 0,
    )
    check result.kind == hrSubstitute
    check buffer.getLine(1) == "bar"
    check buffer.getLine(2) == "bar"

  test "delete reports the widened start line so the cursor can follow":
    # The cursor sits on a line the fold marker hides; widening the range moves
    # the deletion above it, so clamping the old cursor line would leave it on an
    # unrelated line. The result carries the line the cursor belongs on.
    let handler = setupHandler()
    let buffer = setupBuffer(@["a", "b", "c", "d", "e", "f"])
    check buffer.foldState.addFold(2, 4, collapsed = true)
    # :4d -> 1-based line 4 == index 3, in the middle of the fold.
    let result = handler.executeDelete(
      buffer, range = exAddresses(exLine(4), exLine(4)), currentLine = 3
    )
    check result.kind == hrDeleteLines
    check result.hrDeleteStartLine == 2
    check result.hrDeletedLineCount == 3

  test "stripwhitespace covers the whole buffer and opens no fold":
    let buffer = setupBuffer(@["aaa", "bbb   ", "ccc", "ddd"])
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let result = buffer.executeStripWhitespace()
    check result.kind == hrStripWhitespace
    check buffer.getLine(1) == "bbb"
    check buffer.foldState.isClosed(buffer.foldState.foldIndexAt(1).get) == true

suite "CommandModeHandler - runnable long command forms":
  test "Vim long forms reach their action":
    let handler = setupHandler()
    let buffer = setupBuffer()

    check handler.handleCommandModeInput(buffer, ":quit").kind ==
      handler.handleCommandModeInput(buffer, ":q").kind
    check handler.handleCommandModeInput(buffer, ":quitall").kind ==
      handler.handleCommandModeInput(buffer, ":qa").kind
    check handler.handleCommandModeInput(buffer, ":enew").kind == hrEnew
    check handler.handleCommandModeInput(buffer, ":vsplit").kind == hrVSplit
    check handler.handleCommandModeInput(buffer, ":hsplit").kind == hrHSplit

  test "edit takes a file path":
    let handler = setupHandler()
    let buffer = setupBuffer()

    let result = handler.handleCommandModeInput(buffer, ":edit test.nim")
    check result.kind == hrEdit
    check result.editFilename.get.endsWith("test.nim")

  test "substitute long form is rewritten to :s":
    let handler = setupHandler()
    let buffer = setupBuffer(@["foo"])

    let result = handler.handleCommandModeInput(buffer, ":substitute/foo/bar/")
    check result.kind == hrSubstitute
