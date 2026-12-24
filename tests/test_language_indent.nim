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

## Tests for the indent settings a language brings: language_indent.nim and the
## getters that layer them.

import std/[unittest, options, os]

import pkg/results

import
  ../src/moepkg/
    [buffer, config, config_loader, editor, editor_file, handler, key_bindings, types]
import ../src/moepkg/types/editor_types
import ../src/moepkg/command_handlers/[insert_commands, insert_handler]
import ../src/moepkg/syntax/tokenizer

proc createTestEditor(): Editor =
  newEditor(newEditorConfig(), newValidationResult())

proc editorOn(language: SourceLanguage, text = "foo\n"): Editor =
  result = createTestEditor()
  result.config.standard.tabStop = 2
  result.config.standard.shiftWidth = 0
  result.config.standard.softTabStop = 0
  result.config.standard.expandTab = false
  let buf = newTextBuffer(text)
  buf.language = language
  result.activeWindow.setTab(buf)

proc shifted(e: Editor, buf: TextBuffer): string =
  check buf.shiftLines(e.state, 0, 0, left = false).isOk
  buf.getLine(0)

suite "Language indent - each language":
  test ">> and Tab follow the language":
    for (language, shift, tab) in [
      (langNim, "  foo", "  "),
      (langPython, "    foo", "    "),
      (langRust, "    foo", "    "),
      (langYaml, "  foo", "  "),
      (langGo, "\tfoo", "\t"),
      (langNone, "\tfoo", "\t"),
      (langC, "\tfoo", "\t"),
    ]:
      checkpoint $language
      let e = editorOn(language)
      check e.shifted(e.activeBuffer) == shift

      let typing = editorOn(language, "")
      discard InsertModeHandler().handleTab(typing.activeBuffer, typing.state)
      check typing.activeBuffer.getLine(0) == tab

  test "Backspace takes what Tab put in":
    let e = editorOn(langPython, "        x\n")
    e.state.cursor = BufferPosition(line: 0, column: 8)
    check e.activeBuffer.deleteBeforeCursor(e.state).isOk
    check e.activeBuffer.getLine(0) == "    x"

  test "Backspace and Tab count the columns of a tab, as Vim":
    # Each checked against Vim with 'softtabstop' 4 and 'expandtab'.
    for (tabStop, text, column, back, tab) in [
      (2, "\t\t\t\tfoo", 4, "\t\tfoo", "\t\t\t\t    foo"),
      (2, "\tfoo", 1, "foo", "\t  foo"),
      (2, "\t \tfoo", 3, "foo", "\t \t    foo"),
      (4, "\t  foo", 3, "\tfoo", "\t    foo"),
      (8, "\tfoo", 1, "    foo", "\t    foo"),
      (8, "\t\tfoo", 2, "\t    foo", "\t\t    foo"),
      (8, "  \tfoo", 3, "    foo", "  \t    foo"),
      (2, "     foo", 5, "    foo", "        foo"),
    ]:
      checkpoint $(tabStop, text)
      let deleting = editorOn(langPython, text)
      deleting.config.standard.tabStop = tabStop
      deleting.state.cursor = BufferPosition(line: 0, column: column)
      check deleting.activeBuffer.deleteBeforeCursor(deleting.state).isOk
      check deleting.activeBuffer.getLine(0) == back
      check deleting.state.cursor.column == back.len - "foo".len

      let typing = editorOn(langPython, text)
      typing.config.standard.tabStop = tabStop
      typing.state.cursor = BufferPosition(line: 0, column: column)
      discard InsertModeHandler().handleTab(typing.activeBuffer, typing.state)
      check typing.activeBuffer.getLine(0) == tab
      check typing.state.cursor.column == tab.len - "foo".len

  test "Ctrl-U after a Backspace that cut a tab short stops where typing started":
    # As Vim with 'softtabstop' 4, 'tabstop' 8 and 'expandtab'.
    let e = editorOn(langPython, "\tfoo")
    e.config.standard.tabStop = 8
    for key in ["I", "Backspace", "C-u"]:
      check e.handleKeyCombo(parseKeyCombo(key).get)
    check e.activeBuffer.getLine(0) == " foo"

  test "a Backspace that cut a tab short takes a kept stop along":
    # As Vim with 'softtabstop' 4, 'tabstop' 8 and 'expandtab'.
    for back in ["C-u", "C-w"]:
      checkpoint back
      let e = editorOn(langPython, "\tfoo")
      e.config.standard.tabStop = 8
      e.motionController.bindToWindow(e.activeWindow)
      for key in ["I", "Space", "Left", "Right", "Backspace", "Backspace"]:
        check e.handleKeyCombo(parseKeyCombo(key).get)
      check e.activeBuffer.getLine(0) == "    foo"
      check e.handleKeyCombo(parseKeyCombo(back).get)
      check e.activeBuffer.getLine(0) == "foo"

  test "Backspace that cuts a tab short keeps the snippet stops on their text":
    let e = editorOn(langPython, "\t, b")
    e.config.standard.tabStop = 8
    check e.handleKeyCombo(parseKeyCombo("I").get)
    check e.state.cursor == BufferPosition(line: 0, column: 1)
    e.state.snippetSession = SnippetSession(
      active: true,
      stops: @[
        SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 1)),
        SnippetStop(num: 2, pos: BufferPosition(line: 0, column: 3), len: 1),
      ],
    )
    check e.handleKeyCombo(parseKeyCombo("Backspace").get)
    check e.activeBuffer.getLine(0) == "    , b"
    check e.state.snippetSession.stops ==
      @[
        SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 4)),
        SnippetStop(num: 2, pos: BufferPosition(line: 0, column: 6), len: 1),
      ]

  test "Backspace that cuts a tab short keeps the stop typed into at the cursor":
    # The stop after the tab, then one that holds the tab.
    for (column, back) in [
      (1, SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 6))),
      (0, SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 0), len: 6)),
    ]:
      let e = editorOn(langNim, "\t")
      e.config.standard.tabStop = 8
      e.config.standard.softTabStop = 3
      check e.handleKeyCombo(parseKeyCombo("A").get)
      check e.state.cursor == BufferPosition(line: 0, column: 1)
      e.state.snippetSession = SnippetSession(
        active: true,
        stops: @[
          SnippetStop(
            num: 1, pos: BufferPosition(line: 0, column: column), len: 1 - column
          )
        ],
      )
      check e.handleKeyCombo(parseKeyCombo("Space").get)
      check e.activeBuffer.getLine(0) == "\t "
      check e.handleKeyCombo(parseKeyCombo("Backspace").get)
      check e.activeBuffer.getLine(0) == "      "
      check e.state.cursor == BufferPosition(line: 0, column: 6)
      check e.state.snippetSession.stops == @[back]

  test "Backspace that cuts a tab short moves every stop in what it took":
    let e = editorOn(langNim, "\t x")
    e.config.standard.tabStop = 8
    e.config.standard.softTabStop = 3
    check e.handleKeyCombo(parseKeyCombo("I").get)
    check e.state.cursor == BufferPosition(line: 0, column: 2)
    e.state.snippetSession = SnippetSession(
      active: true,
      stops: @[
        SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 1)),
        SnippetStop(num: 2, pos: BufferPosition(line: 0, column: 2)),
        SnippetStop(num: 3, pos: BufferPosition(line: 0, column: 0)),
        SnippetStop(num: 4, pos: BufferPosition(line: 0, column: 0), len: 3),
      ],
      index: 1,
    )
    check e.handleKeyCombo(parseKeyCombo("Backspace").get)
    check e.activeBuffer.getLine(0) == "      x"
    check e.state.snippetSession.stops ==
      @[
        SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 6)),
        SnippetStop(num: 2, pos: BufferPosition(line: 0, column: 6)),
        SnippetStop(num: 3, pos: BufferPosition(line: 0, column: 0)),
        SnippetStop(num: 4, pos: BufferPosition(line: 0, column: 0), len: 7),
      ]

  test "Go and Nim take the width from 'tabstop' and the global config":
    let go = editorOn(langGo)
    go.config.standard.shiftWidth = 3
    go.config.standard.expandTab = true
    check go.state.effectiveShiftWidth(go.activeBuffer) == 2
    check not go.expandTab

    let nim = editorOn(langNim)
    nim.config.standard.shiftWidth = 3
    nim.config.standard.softTabStop = 5
    check nim.shiftWidth == 3
    check nim.softTabStop == 5

  test "'tabstop' is the global one":
    for language in SourceLanguage:
      check editorOn(language).tabStop == 2

suite "Language indent - what wins":
  test "global, language, .editorconfig, :set, each option on its own":
    let e = editorOn(langPython)
    let buf = e.activeBuffer
    e.config.standard.shiftWidth = 8
    check (e.shiftWidth, e.softTabStop, e.expandTab) == (4, 4, true)

    buf.editorConfig = some(BufferEditorConfig(shiftWidth: some(2)))
    check (e.shiftWidth, e.softTabStop, e.expandTab) == (2, 2, true)

    e.shiftWidth = 3
    check (e.shiftWidth, e.softTabStop, e.expandTab) == (3, 3, true)

    e.softTabStop = 6
    e.expandTab = false
    check (e.shiftWidth, e.softTabStop, e.expandTab) == (3, 6, false)

  test "tabs from .editorconfig are one a step in Python":
    let dir = getTempDir() / "moe_test_language_indent_tabs"
    createDir(dir)
    defer:
      removeDir(dir)
    writeFile(dir / ".editorconfig", "root = true\n\n[*]\nindent_style = tab\n")
    writeFile(dir / "a.py", "foo\n")
    let e = createTestEditor()
    check e.loadFile(dir / "a.py").isOk
    check e.shifted(e.activeBuffer) == "\tfoo"

  test "smartIndent puts no tab in YAML whatever .editorconfig says":
    let e = editorOn(langYaml, "a:")
    e.config.standard.smartIndent = true
    e.activeBuffer.editorConfig = some(BufferEditorConfig(expandTab: some(false)))
    e.state.cursor = BufferPosition(line: 0, column: 2)
    e.activeBuffer.insertNewline(e.state)
    check e.activeBuffer.getLine(1) == "  "

  test "bracketSplit keeps the tabs of a Python block":
    let e = editorOn(langPython, "\tx = {}")
    e.config.standard.bracketSplit = bsmIndent
    e.state.cursor = BufferPosition(line: 0, column: 6)
    e.activeBuffer.insertNewline(e.state)
    check e.activeBuffer.getLine(1) == "\t    "
    check e.activeBuffer.getLine(2) == "\t}"

  test "shifting turns the tabs of a Python line into spaces":
    let e = editorOn(langPython, "\tfoo\n\t\t\tfoo\n")
    check e.shifted(e.activeBuffer) == "      foo"
    check e.activeBuffer.shiftLines(e.state, 1, 1, left = true).isOk
    check e.activeBuffer.getLine(1) == "  foo"

  test ":set noexpandtab takes :set shiftwidth=0 for one tab a step":
    let e = editorOn(langPython)
    e.expandTab = false
    check e.shifted(e.activeBuffer) == "\t\tfoo"
    e.shiftWidth = 0
    check e.shifted(e.activeBuffer) == "\t\t\tfoo"

  test ":set stays in its buffer":
    let e = editorOn(langNim)
    let other = newTextBuffer()
    other.language = langNim
    e.expandTab = false
    check e.shifted(e.activeBuffer) == "\tfoo"
    check e.state.expandTab(other)

  test "an edit follows its buffer, not the active window's":
    let e = editorOn(langGo)
    let other = newTextBuffer("foo\n")
    other.language = langPython
    check e.shifted(other) == "    foo"

  test ":set syntax= changes no indent":
    let e = editorOn(langNone)
    e.activeBuffer.setSyntaxLanguage(langPython)
    check e.shifted(e.activeBuffer) == "\tfoo"

  test "reading the file again drops what :set gave":
    let path = getTempDir() / "moe_test_language_indent.nim"
    writeFile(path, "foo\n")
    defer:
      removeFile(path)
    let e = createTestEditor()
    check e.loadFile(path).isOk
    check e.expandTab
    e.expandTab = false
    e.softTabStop = 7
    check (e.expandTab, e.softTabStop) == (false, 7)
    check e.loadFile(path).isOk
    check e.expandTab
    check e.activeBuffer.localIndent == LocalIndent()

suite "Language indent - recommendedIndent":
  test "off leaves the global config, but YAML its spaces":
    for language in [langNim, langPython, langRust, langGo, langYaml]:
      checkpoint $language
      let e = editorOn(language)
      e.config.standard.shiftWidth = 3
      e.config.standard.softTabStop = 5
      e.config.filetype.recommendedIndent = false
      check (e.shiftWidth, e.softTabStop) == (3, 5)
      check e.expandTab == (language == langYaml)
