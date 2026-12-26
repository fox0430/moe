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

## Tests for smart_indent.nim and its integration into insert_commands.

import std/[unittest, options, strutils, tables]

import pkg/results

import ../src/moepkg/[buffer, types, config, modes, registers]
import ../src/moepkg/buffer/highlight
import ../src/moepkg/highlight as syntaxHighlight
import ../src/moepkg/syntax/tokenizer
import ../src/moepkg/command_handlers/insert_commands
import ../src/moepkg/command_handlers/smart_indent {.all.}

proc createSmartIndentState(): EditorState =
  ## Minimal EditorState with autoIndent + smartIndent + 2-space expandTab.
  let window = EditorWindow(
    cursor: BufferPosition(line: 0, column: 0),
    mode: EditorMode.Insert,
    previousMode: EditorMode.Normal,
    screenCursor: CursorPosition(x: 0, y: 0),
  )
  let cfg = newEditorConfig()
  cfg.standard.autoIndent = true
  cfg.standard.smartIndent = true
  cfg.standard.tabStop = 2
  cfg.standard.expandTab = true
  EditorState(
    activeWindow: window,
    config: cfg,
    windowDisplay: WindowDisplayState(viewportReservedLines: 2),
    pendingInput: PendingInputState(
      macroState: MacroState(
        registers: initTable[char, seq[string]](),
        lastRegister: none(char),
        playbackDepth: 0,
      )
    ),
    registers: initRegisters(),
  )

proc newNimBuffer(text: string): TextBuffer =
  result = newTextBuffer()
  result.language = SourceLanguage.langNim
  discard result.insertText(BufferPosition(line: 0, column: 0), text)

proc newBufferIn(language: SourceLanguage, text: string): TextBuffer =
  result = newTextBuffer()
  result.language = language
  discard result.insertText(BufferPosition(line: 0, column: 0), text)

const Cursor = "‸"

proc highlighted(language: SourceLanguage, text: string): TextBuffer =
  result = newBufferIn(language, text)
  result.updateHighlight()

proc enterAt(language: SourceLanguage, text: string): tuple[steps, alignTo: int] =
  ## `enterIndent` for Enter at `Cursor` in `text`, with the highlight built.
  let
    at = text.find(Cursor)
    line = text[0 ..< at].count('\n')
    split = at - (text.rfind('\n', last = at - 1) + 1)
  let indent = highlighted(language, text.replace(Cursor, "")).enterIndent(line, split)
  (indent.steps, indent.alignTo)

proc entered(language: SourceLanguage, text: string): string =
  ## The line Enter opens at the end of `text`, with a 2-column 'shiftwidth'.
  let
    buf = highlighted(language, text)
    state = createSmartIndentState()
    line = text.count('\n')
  state.cursor = BufferPosition(line: line, column: buf.getLine(line).len)
  buf.insertNewline(state)
  buf.getLine(line + 1)

proc indentStep(line: string, language: SourceLanguage, carried = ""): int =
  enterAt(language, line & Cursor & carried).steps

proc wordLine(language: SourceLanguage, text: string): int =
  ## `leadingWordAlignLine` of the last line of `text`.
  highlighted(language, text).leadingWordAlignLine(text.count('\n'))

proc aboveDeeper(language: SourceLanguage, text: string, line: int): bool =
  ## Whether `O` above `line` opens a line deeper than it, with a 2-column
  ## 'shiftwidth'.
  let
    buf = highlighted(language, text)
    (steps, alignTo, _) = buf.aboveIndent(line)
    base = buf.getLine(if alignTo >= 0: alignTo else: line)
  getLineIndent(base).len + 2 * steps > getLineIndent(buf.getLine(line)).len

suite "smart_indent - stripNimCodeOnly":
  test "Plain code is unchanged":
    check stripNimCodeOnly("var") == "var"

  test "Trailing comment is removed":
    check stripNimCodeOnly("var # group") == "var "

  test "String literal content is replaced with 'x' (quotes become spaces)":
    check stripNimCodeOnly("echo \"or\"") == "echo  xx "

  test "Escaped quote inside string becomes 'xx'":
    check stripNimCodeOnly("echo \"a\\\"or\"") == "echo  xxxxx "

  test "Char literal content is replaced with 'x'":
    check stripNimCodeOnly("let c = 'or'") == "let c =  xx "

  test "Triple-quote disables stripping (returns empty)":
    check stripNimCodeOnly("let s = \"\"\" foo") == ""

  test "a number's suffix opens no char literal":
    check stripNimCodeOnly("if a < 0x80'u8:") == "if a < 0x80'u8:"
    check stripNimCodeOnly("f(1'i32, ':')") == "f(1'i32,  x )"

  test "Hash inside string is not treated as comment":
    check stripNimCodeOnly("echo \"a#b\" + 1") == "echo  xxx  + 1"

  test "Backtick identifier content is replaced with 'x'":
    check stripNimCodeOnly("let `or` = 1") == "let  xx  = 1"

  test "Hash inside backtick is not treated as comment":
    check stripNimCodeOnly("let `a#b` = 1") == "let  xxx  = 1"

suite "smart_indent - indentStep (Nim, positive)":
  test "Standalone 'var' triggers extra indent":
    check indentStep("var", SourceLanguage.langNim) == 1

  test "Standalone 'let' triggers":
    check indentStep("let", SourceLanguage.langNim) == 1

  test "Standalone 'const' triggers":
    check indentStep("const", SourceLanguage.langNim) == 1

  test "Standalone 'type' triggers":
    check indentStep("type", SourceLanguage.langNim) == 1

  test "Indented standalone 'var' still triggers":
    check indentStep("    var", SourceLanguage.langNim) == 1

  test "'var' with trailing comment still triggers":
    check indentStep("var # group", SourceLanguage.langNim) == 1

  test "Trailing 'or' triggers":
    check indentStep("if a or", SourceLanguage.langNim) == 1

  test "Trailing 'and' triggers":
    check indentStep("if a and", SourceLanguage.langNim) == 1

  test "Trailing 'object' triggers":
    check indentStep("type Foo = object", SourceLanguage.langNim) == 1

  test "Trailing 'ref object' triggers (object at end)":
    check indentStep("type Foo = ref object", SourceLanguage.langNim) == 1

  test "Trailing 'tuple' triggers":
    check indentStep("type T = tuple", SourceLanguage.langNim) == 1

  test "Trailing 'enum' triggers":
    check indentStep("type E = enum", SourceLanguage.langNim) == 1

  test "Trailing '=' (proc definition) triggers":
    check indentStep("proc foo() =", SourceLanguage.langNim) == 1

  test "Trailing '=' with whitespace triggers":
    check indentStep("proc foo() =   ", SourceLanguage.langNim) == 1

  test "Trailing ':' on 'if' triggers":
    check indentStep("if x:", SourceLanguage.langNim) == 1

  test "Trailing ':' on 'while' triggers":
    check indentStep("while cond:", SourceLanguage.langNim) == 1

  test "Trailing ':' on 'for' triggers":
    check indentStep("for i in 0 ..< 10:", SourceLanguage.langNim) == 1

  test "Trailing ':' on 'else' triggers":
    check indentStep("else:", SourceLanguage.langNim) == 1

  test "Trailing ':' on 'of' clause triggers":
    check indentStep("of Foo:", SourceLanguage.langNim) == 1

  test "Trailing ':' on 'try' triggers":
    check indentStep("try:", SourceLanguage.langNim) == 1

  test "Trailing ':' on 'block' triggers":
    check indentStep("block named:", SourceLanguage.langNim) == 1

  test "Trailing ':' with whitespace triggers":
    check indentStep("if x:  ", SourceLanguage.langNim) == 1

  test "Unclosed '(' triggers":
    check indentStep("echo foo(", SourceLanguage.langNim) == 1

  test "Unclosed '[' triggers":
    check indentStep("let a = [", SourceLanguage.langNim) == 1

  test "Unclosed '{' triggers":
    check indentStep("let t = {", SourceLanguage.langNim) == 1

  test "Nested unclosed brackets trigger":
    check indentStep("foo(bar([", SourceLanguage.langNim) == 1

  test "A carried closer right after an opener still triggers":
    check indentStep("foo(", SourceLanguage.langNim, ")") == 1

suite "smart_indent - indentStep (negative)":
  test "Plain identifier ending in 'or' (coordinator) does not trigger":
    check indentStep("let coordinator", SourceLanguage.langNim) == 0

  test "Plain identifier ending in 'and' does not trigger":
    check indentStep("let brand", SourceLanguage.langNim) == 0

  test "'==' at end does not trigger":
    check indentStep("if a ==", SourceLanguage.langNim) == 0

  test "'!=' at end does not trigger":
    check indentStep("if a !=", SourceLanguage.langNim) == 0

  test "'<=' at end does not trigger":
    check indentStep("if a <=", SourceLanguage.langNim) == 0

  test "'>=' at end does not trigger":
    check indentStep("if a >=", SourceLanguage.langNim) == 0

  test "'+=' at end does not trigger":
    check indentStep("x +=", SourceLanguage.langNim) == 0

  test "'-=' at end does not trigger":
    check indentStep("x -=", SourceLanguage.langNim) == 0

  test "'*=' at end does not trigger":
    check indentStep("x *=", SourceLanguage.langNim) == 0

  test "'/=' at end does not trigger":
    check indentStep("x /=", SourceLanguage.langNim) == 0

  test "'%=' at end does not trigger":
    check indentStep("x %=", SourceLanguage.langNim) == 0

  test "'&=' at end does not trigger":
    check indentStep("x &=", SourceLanguage.langNim) == 0

  test "Backtick identifier 'or' does not trigger":
    check indentStep("let `or` = 1", SourceLanguage.langNim) == 0

  test "Backtick identifier as last token does not trigger":
    check indentStep("let x = `or`", SourceLanguage.langNim) == 0

  test "'::' at end does not trigger":
    check indentStep("foo::", SourceLanguage.langNim) == 0

  test "Comment ':' does not trigger":
    check indentStep("x = 1  # if x:", SourceLanguage.langNim) == 0

  test "String ':' does not trigger":
    check indentStep("echo \"if x:\"", SourceLanguage.langNim) == 0

  test "'var' followed by name does not trigger":
    check indentStep("var x: int", SourceLanguage.langNim) == 0

  test "String containing 'or' does not trigger":
    check indentStep("echo \"or\"", SourceLanguage.langNim) == 0

  test "String 'object' does not trigger":
    check indentStep("let s = \"object\"", SourceLanguage.langNim) == 0

  test "Comment 'var' does not trigger":
    check indentStep("# var", SourceLanguage.langNim) == 0

  test "Trailing comment 'let' does not trigger":
    check indentStep("x = 1  # let", SourceLanguage.langNim) == 0

  test "Triple-quoted line does not trigger":
    check indentStep("let s = \"\"\" foo", SourceLanguage.langNim) == 0

  test "Balanced brackets do not trigger":
    check indentStep("foo()", SourceLanguage.langNim) == 0

  test "A carried closer after other text does not trigger":
    check indentStep("foo(a", SourceLanguage.langNim, "  )") == 0

  test "Empty line does not trigger":
    check indentStep("", SourceLanguage.langNim) == 0

  test "Non-Nim language never triggers (langNone)":
    check indentStep("var", SourceLanguage.langNone) == 0

  test "Nim keywords do not trigger in another language (langC)":
    check indentStep("var", SourceLanguage.langC) == 0

suite "Insert Commands - insertNewline smart indent (Nim)":
  test "Standalone 'var' Enter inserts indented next line":
    let buf = newNimBuffer("var")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 3)

    insertNewline(buf, state)

    check buf.getLine(0) == "var"
    check buf.getLine(1) == "  "
    check state.cursor.line == 1
    check state.cursor.column == 2

  test "Standalone 'let' Enter inserts indented next line":
    let buf = newNimBuffer("let")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 3)

    insertNewline(buf, state)

    check buf.getLine(1) == "  "
    check state.cursor.column == 2

  test "'proc foo() =' Enter inserts indented next line":
    let buf = newNimBuffer("proc foo() =")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 12)

    insertNewline(buf, state)

    check buf.getLine(0) == "proc foo() ="
    check buf.getLine(1) == "  "
    check state.cursor.column == 2

  test "'type Foo = object' Enter inserts indented next line":
    let buf = newNimBuffer("type Foo = object")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 17)

    insertNewline(buf, state)

    check buf.getLine(1) == "  "
    check state.cursor.column == 2

  test "Unclosed '(' Enter inserts indented next line":
    let buf = newNimBuffer("echo foo(")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 9)

    insertNewline(buf, state)

    check buf.getLine(1) == "  "
    check state.cursor.column == 2

  test "Trailing 'or' Enter inserts indented next line":
    let buf = newNimBuffer("if a or")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 7)

    insertNewline(buf, state)

    check buf.getLine(1) == "  "
    check state.cursor.column == 2

  test "'if x:' Enter inserts indented next line":
    let buf = newNimBuffer("if x:")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 5)

    insertNewline(buf, state)

    check buf.getLine(0) == "if x:"
    check buf.getLine(1) == "  "
    check state.cursor.column == 2

  test "'x +=' Enter does NOT add extra indent":
    let buf = newNimBuffer("x +=")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 4)

    insertNewline(buf, state)

    check buf.getLine(1) == ""
    check state.cursor.column == 0

  test "Backtick identifier ending in 'or' does NOT trigger":
    let buf = newNimBuffer("let `or` = 1")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 12)

    insertNewline(buf, state)

    check buf.getLine(1) == ""
    check state.cursor.column == 0

  test "Indented 'var' preserves base + extra indent":
    let buf = newNimBuffer("    var")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 7)

    insertNewline(buf, state)

    check buf.getLine(0) == "    var"
    check buf.getLine(1) == "      "
    check state.cursor.column == 6

  test "String literal does not trigger extra indent":
    let buf = newNimBuffer("echo \"or\"")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 9)

    insertNewline(buf, state)

    check buf.getLine(1) == ""
    check state.cursor.column == 0

  test "'==' does not trigger extra indent":
    let buf = newNimBuffer("if a ==")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 7)

    insertNewline(buf, state)

    check buf.getLine(1) == ""
    check state.cursor.column == 0

  test "smartIndent=false leaves plain autoIndent behavior":
    let buf = newNimBuffer("    var")
    let state = createSmartIndentState()
    state.smartIndent = false
    state.cursor = BufferPosition(line: 0, column: 7)

    insertNewline(buf, state)

    check buf.getLine(1) == "    "
    check state.cursor.column == 4

  test "Non-Nim buffer with smartIndent=true does not trigger":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "var")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 3)

    insertNewline(buf, state)

    check buf.getLine(1) == ""
    check state.cursor.column == 0

  test "autoIndent=false skips extra indent even when smartIndent=true":
    let buf = newNimBuffer("var")
    let state = createSmartIndentState()
    state.autoIndent = false
    state.cursor = BufferPosition(line: 0, column: 3)

    insertNewline(buf, state)

    check buf.getLine(1) == ""
    check state.cursor.column == 0

  test "Tab indent unit honored when expandTab=false":
    let buf = newNimBuffer("var")
    let state = createSmartIndentState()
    state.config.filetype.recommendedIndent = false
    state.expandTab = false
    state.cursor = BufferPosition(line: 0, column: 3)

    insertNewline(buf, state)

    check buf.getLine(1) == "\t"
    check state.cursor.column == 1

  test "Nested unclosed brackets only add one extra step":
    let buf = newNimBuffer("foo(bar([")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 9)

    insertNewline(buf, state)

    check buf.getLine(1) == "  "
    check state.cursor.column == 2

  test "A split line is indented by the text before the cursor":
    let buf = newNimBuffer("foo(a, b)")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 7)

    insertNewline(buf, state)

    check buf.getLine(0) == "foo(a, "
    check buf.getLine(1) == "  b)"
    check state.cursor.column == 2

  test "A closer carried down right after its opener takes the step":
    let buf = newNimBuffer("foo()")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 4)

    insertNewline(buf, state)

    check buf.getLine(0) == "foo("
    check buf.getLine(1) == "  )"
    check state.cursor.column == 2

  test "A closer carried down after other text stays at the base indent":
    let buf = newNimBuffer("  foo(a  )")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 7)

    insertNewline(buf, state)

    check buf.getLine(0) == "  foo(a"
    check buf.getLine(1) == "  )"
    check state.cursor.column == 2

  test "Inside an outer bracket, a carried closer steps only after its opener":
    let afterOpener = newNimBuffer("foo(bar(), baz")
    let s1 = createSmartIndentState()
    s1.cursor = BufferPosition(line: 0, column: 8)
    insertNewline(afterOpener, s1)
    check afterOpener.getLine(1) == "  ), baz"

    let afterText = newNimBuffer("foo(bar(a), baz")
    let s2 = createSmartIndentState()
    s2.cursor = BufferPosition(line: 0, column: 9)
    insertNewline(afterText, s2)
    check afterText.getLine(0) == "foo(bar(a"
    check afterText.getLine(1) == "), baz"
    check s2.cursor.column == 0

  test "Enter rebuilds the indent 'shiftwidth' columns deeper, as Vim's smartindent":
    let buf = newNimBuffer("    var")
    let state = createSmartIndentState()
    state.config.filetype.recommendedIndent = false
    state.expandTab = false
    state.tabStop = 8
    state.shiftWidth = 4
    state.cursor = BufferPosition(line: 0, column: 7)

    insertNewline(buf, state)

    check buf.getLine(1) == "\t"
    check state.cursor == BufferPosition(line: 1, column: 1)

suite "Insert Commands - insertLineBelow smart indent (Nim)":
  test "'o' after 'var' line inserts indented line below":
    let buf = newNimBuffer("var")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 0)

    check insertLineBelow(buf, state).isOk

    check buf.getLine(0) == "var"
    check buf.getLine(1) == "  "
    check state.cursor.line == 1
    check state.cursor.column == 2

  test "'o' after 'proc foo() =' inserts indented line below":
    let buf = newNimBuffer("proc foo() =")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 0)

    check insertLineBelow(buf, state).isOk

    check buf.getLine(1) == "  "
    check state.cursor.column == 2

  test "'o' inside string-only context does not trigger":
    let buf = newNimBuffer("echo \"or\"")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 0)

    check insertLineBelow(buf, state).isOk

    check buf.getLine(1) == ""
    check state.cursor.column == 0

  test "o adds 'shiftwidth' columns, not a tab, as Vim's smartindent":
    let buf = newNimBuffer("var")
    let state = createSmartIndentState()
    state.expandTab = false
    state.tabStop = 8
    state.shiftWidth = 4

    check insertLineBelow(buf, state).isOk

    check buf.getLine(1) == "    "
    check state.cursor == BufferPosition(line: 1, column: 4)

suite "Insert Commands - smart indent ESC cleanup":
  test "Enter then immediate ESC clears extra indent line":
    let buf = newNimBuffer("var")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 3)

    insertNewline(buf, state)
    # New line is "  ", all of it auto-indent.
    check state.editState.autoIndentedLine.isSome
    check buf.getLine(1) == "  "

    clearAutoIndentIfUnedited(buf, state)

    check buf.getLine(1) == ""
    check state.cursor.column == 0
    check state.editState.autoIndentedLine.isNone

  test "Indented 'var' Enter then ESC clears the whole extra indent":
    let buf = newNimBuffer("    var")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 7)

    insertNewline(buf, state)
    check state.editState.autoIndentedLine.isSome
    check buf.getLine(1) == "      "

    clearAutoIndentIfUnedited(buf, state)

    check buf.getLine(1) == ""

suite "smart_indent - enterIndent (brackets)":
  test "An opener left unclosed indents the next line":
    check indentStep("int f() {", langC) == 1
    check indentStep("foo(a,", langJavaScript) == 1
    check indentStep("let a = [", langRust) == 1
    check indentStep("f() {", langBash) == 1
    check indentStep("g(a,", langPython) == 1

  test "CSS and SCSS blocks and maps indent":
    check indentStep(".a {", langCss) == 1
    check indentStep("@media (min-width: 1px) {", langCss) == 1
    check indentStep(".a { content: \"{\"; }", langCss) == 0
    check enterAt(langCss, ".a {‸}") == (1, -1)
    check indentStep("$m: (", langScss) == 1
    check indentStep("a { b: c; } // {", langScss) == 0

  test "Nested openers still step once":
    check indentStep("foo([", langJavaScript) == 1

  test "Balanced brackets do not indent":
    check indentStep("foo(a, b);", langC) == 0
    check indentStep("}", langC) == 0

  test "A closer carried right after an opener steps in, as Vim's smartindent":
    check enterAt(langC, "int f() {‸}") == (1, -1)
    check enterAt(langJavaScript, "  g(‸)") == (1, -1)
    check enterAt(langJavaScript, "g( ‸ )") == (1, -1)
    check enterAt(langC, "f( /* a */ ‸)") == (1, -1)

  test "A carried closer goes to the line of its opener, as Neovim":
    check enterAt(langJavaScript, "  foo(a, b‸)") == (0, 0)
    check enterAt(langC, "int f() {\n    bar();‸}") == (0, 0)
    check enterAt(langC, "void f() {\n  if (x) {\n    ‸}") == (0, 1)
    check enterAt(langPython, "x = foo(a,\n        b‸)") == (0, 0)
    check enterAt(langJavaScript, "  foo(function () {\n    bar();\n  }‸)") == (0, 0)
    check enterAt(langNim, "proc f() =\n  g(\n    a, b‸)") == (0, 1)

  test "A carried closer matches its own kind of opener":
    check enterAt(langJavaScript, "x = [\n  f(a),\n  b‸]") == (0, 0)

  test "A carried closer with no opener keeps the indent":
    check enterAt(langC, "    bar();‸}") == (0, -1)
    check enterAt(langNim, "let x = ‸)") == (0, -1)

  test "A closer in a string or comment is not carried":
    check enterAt(langNim, "  echo \"(a‸)\"") == (0, -1)
    check enterAt(langNim, "  # call foo(‸)") == (0, -1)
    check enterAt(langC, "    s = \"‸)\";") == (0, -1)

  test "Brackets in strings and comments are not counted":
    check indentStep("puts(\"(\");", langC) == 0
    check indentStep("x = 1; // {", langC) == 0
    check indentStep("echo \"{\"", langBash) == 0
    check indentStep("x = 1  # (", langPython) == 0
    check indentStep("  x = 1  # (", langNim) == 0

  test "Brackets in a regular expression are not counted":
    check indentStep("const re = /[(]/;", langJavaScript) == 0
    check indentStep("if (/\\{/.test(s)) {", langJavaScript) == 1
    check indentStep("const re = /[{]/", langTypeScript) == 0
    check enterAt(langJavaScript, "const re = /[{]/\nfunction f() {\n  g(‸)") ==
      (1, -1)

  test "Brackets in the CSS of a tagged template are not counted":
    check enterAt(langJavaScript, "const B = styled.div`\n  &:hover {‸") == (0, -1)
    check indentStep("const B = styled.div`a: ${f(", langTypeScript) == 1

  test "Brackets in keys, doc tags and text are not counted":
    check indentStep("  \"key[\": 1,", langJson) == 0
    check indentStep("  /** @param {Object", langJavaScript) == 0
    check indentStep("name: Build (linux", langYaml) == 0
    check indentStep("  <p>See (", langJsx) == 0
    check indentStep("RUN foo (", langDockerfile) == 0

  test "A line inside a long comment or string reads as one":
    check enterAt(langC, "/*\n * Returns (or‸") == (0, -1)
    check enterAt(langPython, "def f():\n    \"\"\"\n    Example: foo(1,‸") == (0, -1)
    check enterAt(langNim, "#[\n  see (‸\n]#") == (0, -1)

  test "Prose and line lists have no rules":
    check indentStep("see (", langNone) == 0
    check indentStep("see (", langMarkdown) == 0
    check indentStep("fix (", langCommitEditMsg) == 0

  test "Markup has no rules":
    check indentStep("This sentence (see", langLatex) == 0
    check indentStep("<p>See (", langHtml) == 0
    check indentStep("<a>See (", langXml) == 0

  test "The file's language decides, not the highlighting":
    let nim = highlighted(langNim, "type")
    nim.syntaxOverride = some(langNone)
    check nim.enterIndent(0, 4).steps == 1
    let tex = highlighted(langLatex, "\\item{")
    tex.syntaxOverride = some(langC)
    check tex.enterIndent(0, 6).steps == 0

suite "smart_indent - a trailing colon (Python)":
  test "A block's header indents the next line":
    check enterAt(langPython, "if x:‸") == (1, -1)
    check enterAt(langPython, "  async def f(a: int) -> str:‸") == (1, -1)
    check enterAt(langPython, "else:‸") == (1, -1)
    check enterAt(langPython, "match x:‸") == (1, -1)
    check enterAt(langPython, "  case [a, *_]:‸") == (1, -1)
    check enterAt(langPython, "if x == 1:‸") == (1, -1)
    check enterAt(langPython, "if x:‸ pass") == (1, -1)

  test "Blanks and a comment may follow the colon":
    check enterAt(langPython, "if x:  ‸") == (1, -1)
    check enterAt(langPython, "if x:  # why‸") == (1, -1)

  test "A header over lines indents from its first":
    check enterAt(langPython, "def f(\n        a,\n        b):‸") == (1, 0)
    check enterAt(langPython, "  with (\n    a as b,\n  ) as c:‸") == (1, 0)
    check enterAt(langPython, "x = 1\nif a and \\\n        b:‸") == (1, 1)
    check enterAt(langPython, "# a \\\nif b:‸") == (1, -1)
    check enterAt(langPython, "if f(\n  a) and \\\n    b:‸") == (1, 0)

  test "A colon that ends no header does not indent":
    check enterAt(langPython, "d = {\n    \"a\":‸") == (0, -1)
    check enterAt(langPython, "f(\n    lambda x:‸") == (0, -1)
    check enterAt(langPython, "x:‸ int") == (0, -1)
    check enterAt(langPython, "if x: pass‸") == (0, -1)
    check enterAt(langPython, "x = 1 # if a:‸") == (0, -1)
    check enterAt(langPython, "if x: \"\"\"doc\"\"\"‸") == (0, -1)
    check enterAt(langPython, "\"\"\"\nif x:‸") == (0, -1)
    check enterAt(langPython, "print(\"a:\")‸") == (0, -1)

  test "A line inside brackets is no header":
    check enterAt(langPython, "d = {\n  \"x\"\n  if a\n  else \"y\":‸") == (0, -1)
    check enterAt(langPython, "f(\n  a if b\n  else lambda x:‸") == (0, -1)
    check enterAt(langPython, "d = {\n  match:‸") == (0, -1)

  test "A colon after the header's own does not indent":
    check enterAt(langPython, "if x: y = lambda:‸") == (0, -1)
    check enterAt(langPython, "if a: b; c:‸") == (0, -1)
    check enterAt(langPython, "if lambda: 1:‸") == (1, -1)
    check enterAt(langPython, "if (lambda: 1)():‸") == (1, -1)
    check enterAt(langPython, "while lambda:‸") == (0, -1)

  test "match and case as names are no headers":
    check enterAt(langPython, "class A:\n  match:‸") == (0, -1)
    check enterAt(langPython, "match = lambda:‸") == (0, -1)
    check enterAt(langPython, "case.x:‸") == (0, -1)
    check enterAt(langPython, "match -x:‸") == (1, -1)
    check enterAt(langPython, "match \\\n  x:‸") == (1, 0)
    check enterAt(langPython, "match \\\n  = lambda:‸") == (0, -1)
    check enterAt(langPython, "match (a, b):‸") == (1, -1)
    check enterAt(langPython, "case \"a\":‸") == (1, -1)

  test "A shebang-like comment may follow the colon":
    check enterAt(langPython, "x = 1\nif x:  #!why‸") == (1, -1)

  test "A header with a string over lines indents from its first":
    check enterAt(langPython, "if x == \"\"\"a\n\nb\"\"\":‸") == (1, 0)
    check enterAt(langPython, "if x == \"a\\\nb\":‸") == (1, 0)
    check enterAt(langPython, "\"\"\"doc\n(\n\"\"\"\nif x:‸") == (1, -1)

  test "A bracket left unclosed ends at a statement":
    check enterAt(langPython, "x = f(\n\ndef g():\n  if x:‸") == (1, -1)
    check enterAt(langPython, "x = f(a,\nwhile b:‸") == (1, -1)

  test "A header no deeper than the statement with the bracket ends it":
    check enterAt(langPython, "x = f(\n\nasync def g():‸") == (1, -1)
    check enterAt(langPython, "x = {\n  'a': 1\n\nfor b in c:‸") == (1, -1)
    check enterAt(langPython, "  x = f(a,\n  if b:‸") == (1, -1)
    check enterAt(langPython, "x = foo(\n  a\nmatch b:‸") == (1, -1)
    check enterAt(langPython, "x = foo(\n  a\ncase (b, c):‸") == (1, -1)
    check enterAt(langPython, "d = {\nmatch:‸") == (0, -1)
    check enterAt(langPython, "x = [\n  a\n  for b in lambda:‸") == (0, -1)

  test "A string ended by a blank line is over":
    check enterAt(langPython, "s = \"abc\\\n\nif x:‸") == (1, -1)
    check enterAt(langPython, "s = \"\"\"abc\n\nif x:‸") == (0, -1)

  test "A bracket on a line cut at synmaxcol is not left open":
    let buf = newBufferIn(langPython, "X = [" & "1, ".repeat(20) & "]\n  if a:")
    buf.maxHighlightLineLength = 20
    buf.updateHighlight()
    check buf.enterIndent(1, buf.getLine(1).len) == (1, -1, 0)

  test "A NUL in a line does not end the read":
    let buf = newBufferIn(langPython, "x = 1\0 # c\nif x:")
    buf.updateHighlight()
    check buf.enterIndent(1, buf.getLine(1).len).steps == 1

  test "A comment cut at synmaxcol may follow the colon":
    for language in [langPython, langYaml]:
      let
        text = if language == langPython: "if x:  # " else: "x:  # "
        buf = newBufferIn(language, text & "c".repeat(30))
      buf.maxHighlightLineLength = 20
      buf.updateHighlight()
      check buf.enterIndent(0, buf.getLine(0).len).steps == 1

  test "With no known state above, only the line is read":
    var text = "x = 1\n".repeat(1400) & "\"\"\"\n" & "doc\n".repeat(300) & "\"\"\"\n"
    text.add "x = 1\n".repeat(800) & "if x:"
    let
      buf = newBufferIn(langPython, text)
      last = buf.len - 1
    check buf.resumePoint(last, 1000).isNone
    check buf.enterIndent(last, 5) == (1, -1, 0)

  test "With no known state above, the lines of a header above are not read":
    proc enterFarDown(text: string): NewLineIndent =
      let buf = newBufferIn(langPython, "x = 1\n".repeat(3000) & text)
      check buf.resumePoint(buf.len - 1, 1000).isNone
      result = buf.enterIndent(buf.len - 1, buf.getLine(buf.len - 1).len)

    check enterFarDown("def f(\n    a):") == (0, -1, 0)
    check enterFarDown("if a and \\\n    f(b,\n  c):") == (0, -1, 0)
    # Read on its own, the line's `if` starts a header.
    check enterFarDown("f(a\n  if b):") == (1, -1, 0)

  test "A colon past synmaxcol is not read":
    let buf = newBufferIn(langPython, "if a:" & " ".repeat(20) & "b = 1")
    buf.maxHighlightLineLength = 10
    buf.updateHighlight()
    check buf.enterIndent(0, buf.getLine(0).len).steps == 0

  test "Enter indents from the header":
    check entered(langPython, "  if x:") == "      "
    check entered(langPython, "  def f(\n      a):") == "      "

  test "Enter goes on from the header's own tabs or spaces":
    proc opened(text: string, expandTab: bool): string =
      let
        buf = highlighted(langPython, text)
        state = createSmartIndentState()
      state.config.filetype.recommendedIndent = false
      state.config.standard.expandTab = expandTab
      state.cursor = BufferPosition(line: 0, column: text.len)
      buf.insertNewline(state)
      buf.getLine(1)

    check opened("    if x:", false) == "      "
    check opened("    f(", false) == "      "
    check opened("\tif x:", true) == "\t  "
    check opened("\tif x:", false) == "\t\t"
    check opened("\t if x:", false) == "\t   "
    check opened("\t f(", false) == "\t   "
    check opened("if x:", false) == "\t"
    check opened("if x:", true) == "  "

  test "Below a header with a body, the line takes the body's indent":
    proc opened(text: string, line: int, expandTab: bool): string =
      let
        buf = highlighted(langPython, text)
        state = createSmartIndentState()
      state.config.standard.expandTab = expandTab
      state.config.standard.tabStop = 8
      state.config.standard.shiftWidth = 4
      state.cursor = BufferPosition(line: line, column: 0)
      check buf.insertLineBelow(state).isOk
      buf.getLine(line + 1)

    check opened("def f():\n\n  z = 1", 0, false) == "  "
    check opened("def f():\n# c\n\tz = 1", 0, true) == "\t"
    check opened("def f():\n\tif x:\n\t\ty", 1, true) == "\t\t"
    check opened("def f(\n\t\ta):\n  z = 1", 1, false) == "  "
    # With none, as set.
    check opened("if x:\n   \ny = 1", 0, true) == "    "
    check opened("  if x:\n  y\n   z", 0, true) == "      "
    check opened("  if x:\n\ty", 0, true) == "      "
    check opened("def f():\n\nS = [\n\t1]", 0, true) == "    "
    # Brackets and text are not headers.
    check opened("x = f(a,\n        b)", 0, true) == "    "

suite "smart_indent - a trailing colon (YAML)":
  test "A key indents the next line":
    check entered(langYaml, "a:") == "  "
    check entered(langYaml, "x: 1\n  a b:") == "    "
    check entered(langYaml, "\"a\":") == "  "
    check entered(langYaml, "'a':") == "  "
    check entered(langYaml, "a:  ") == "  "
    check entered(langYaml, "a: # c") == "  "

  test "Under a list item it goes past the key":
    check entered(langYaml, "- a:") == "    "
    check entered(langYaml, "  - a:") == "      "
    check entered(langYaml, "- - a:") == "      "
    check entered(langYaml, "-   a:") == "      "
    check entered(langYaml, "- \"a b\":") == "    "

  test "A tab after the dash counts at its width":
    # 'tabstop' is 2.
    check entered(langYaml, "-\ta:") == "    "
    check entered(langYaml, "--- 1\n-\t\ta:") == "      "

  test "bracketSplit puts in no tab":
    let
      buf = highlighted(langYaml, "a: []")
      state = createSmartIndentState()
    state.config.standard.smartIndent = false
    buf.localIndent.expandTab = some(false)
    state.config.standard.bracketSplit = bsmIndent
    state.cursor = BufferPosition(line: 0, column: 4)
    buf.insertNewline(state)
    check buf.getLine(1) == "  "

  test "The indent has no tabs":
    for (text, indent) in [("a:", "  "), ("- a:", "    "), ("a: [", "  ")]:
      let
        buf = highlighted(langYaml, text)
        state = createSmartIndentState()
      state.config.standard.expandTab = false
      state.cursor = BufferPosition(line: 0, column: text.len)
      buf.insertNewline(state)
      check buf.getLine(1) == indent

  test "A typed closer and O above one have no tabs":
    let
      buf = highlighted(langYaml, "a:\n  b: [\n    1\n")
      state = createSmartIndentState()
    state.config.standard.expandTab = false
    state.cursor = BufferPosition(line: 3, column: 0)
    buf.insertChar(state, ']')
    check buf.reindentTyped(state).isOk
    check buf.getLine(3) == "  ]"
    check buf.insertLineAbove(state).isOk
    check buf.getLine(3) == "    "

  test "What is carried down does not count as the key":
    proc carried(text: string, split: int): string =
      let
        buf = highlighted(langYaml, text)
        state = createSmartIndentState()
      state.cursor = BufferPosition(line: 0, column: split)
      buf.insertNewline(state)
      getLineIndent(buf.getLine(1))

    check carried("- : foo", 3) == "    "
    check carried(": foo", 1) == "  "

  test "A value, a string and a comment do not indent":
    check entered(langYaml, "a: b") == ""
    check entered(langYaml, "- a: b") == ""
    check entered(langYaml, "# a:") == ""
    check entered(langYaml, "a: \"b:") == ""
    check entered(langYaml, "a: |\n  foo:") == "  "
    check enterAt(langYaml, "a: http:‸//x") == (0, -1)

  test "Other languages have no such rule":
    check entered(langC, "label:") == ""
    check entered(langToml, "a:") == ""

suite "smart_indent - shell block words":
  test "Enter carrying a word that closes a block lines it up":
    check enterAt(langBash, "  if a; then b;‸ fi") == (0, 0)
    check enterAt(langBash, "if a\n  then b;‸ else c; fi") == (0, 0)
    check enterAt(langBash, "if a; then‸ b; fi") == (1, -1)
    check enterAt(langBash, "echo a‸ fi") == (0, -1)

  test "Enter carrying a word that is no command there leaves it":
    check enterAt(langBash, "for a in b; do\n  case x in‸ done) y;; esac") == (1, -1)
    check enterAt(langBash, "if a; then\n  x=(a‸ fi)") == (1, -1)
    check enterAt(langBash, "if a; then\n  echo \\‸ fi") == (0, -1)

  test "a reserved word right after `))`, `]]` and a subshell":
    check enterAt(langBash, "while a &&\n    ((b)) do‸") == (1, 0)
    check enterAt(langBash, "while a &&\n    [[ b ]] do‸") == (1, 0)
    check enterAt(langBash, "if a &&\n    (b) then‸") == (1, 0)

  test "loops with no `do`":
    check enterAt(langZsh, "for x (a b) echo $x‸") == (0, -1)
    check enterAt(langZsh, "for x (a b) $x‸") == (0, -1)
    check enterAt(langZsh, "for ((;;)) echo‸") == (0, -1)
    check enterAt(langZsh, "for x (a) for y (b) echo‸") == (0, -1)
    check enterAt(langZsh, "repeat 3 echo‸") == (0, -1)
    check enterAt(langZsh, "repeat $((1 + 2)) echo a‸") == (0, -1)
    check enterAt(langZsh, "for x (a b) do‸") == (1, -1)
    check enterAt(langZsh, "for x (a b) {‸") == (1, -1)
    check enterAt(langZsh, "repeat 3 do‸") == (1, -1)
    check enterAt(langZsh, "repeat 3‸") == (1, -1)
    check enterAt(langZsh, "for x in a b; do‸") == (1, -1)
    check enterAt(langZsh, "for x in $(a) b; do‸") == (1, -1)
    check enterAt(langZsh, "for x in (a|b)* c‸") == (1, -1)
    check enterAt(langBash, "for ((;;)); {‸") == (1, -1)
    check enterAt(langBash, "for x in $(b); {‸") == (1, -1)

  test "after a `;;` the line goes to the patterns' depth":
    check enterAt(langBash, "case x in\n  a)\n    b\n    ;; # c‸") == (0, 1)
    check enterAt(langBash, "case x in\na) b ;;‸") == (0, 1)
    check enterAt(langBash, "case x in\n    a) case y in\n  b) ;; esac\n  ;;‸") ==
      (0, 1)
    check enterAt(langBash, "case x in a) b;; c) d ;;‸") == (1, 0)
    check enterAt(langBash, "case x in\n  a) b;; c) d ;;‸") == (0, 1)
    check enterAt(langBash, "    ;;‸") == (0, -1)

  test "a test ends at a `]]` of its own":
    for test in [
      "$x == [[:space:]]*", "$a[$b[1]] == c", "$x == *[[]*", "$x =~ ^[[:alpha:]]|if"
    ]:
      for language in [langBash, langZsh]:
        check wordLine(
          language, "if a; then\n  if [[ " & test & " ]]; then\n    b\n  fi"
        ) == 1
    check wordLine(langZsh, "if a; then\n  if [[ (b) ]] {\n    c\n  }\nfi") == 0

  test "a parenthesis in `${ }` is text":
    check enterAt(langBash, "x=$(\n  y=${z%%)*}‸") == (0, -1)
    check enterAt(langBash, "x=$(\n  y=${z#(}‸") == (0, -1)
    check enterAt(langZsh, "x=$(\n  y=${(f)z}‸") == (0, -1)
    check enterAt(langBash, "x=(a\n  ${z:-$(b)})‸") == (0, 0)
    check wordLine(langBash, "if a; then\n  b=(\n    ${c%)}\n    if\n  )\nfi") == 0

  test "a test or arithmetic over lines":
    check wordLine(langZsh, "if a; then\n  if [[ b &&\n    c ]] {\n    d\n  }\nfi") == 0
    check wordLine(langZsh, "if a; then\n  if [[ b\n    || c ]] {\n    d\n  }\nfi") == 0
    check wordLine(langZsh, "if a; then\n  if (( a ||\n    b )) {\n    d\n  }\nfi") == 0
    check wordLine(langBash, "if [[ a ||\n    b == if ]]; then\n  c\nfi") == 0
    check wordLine(langBash, "for ((\n  i = 0;;\n)); do\n  if a; then\n    b\n  fi") == 3
    check wordLine(langBash, "for ((\n  i = 0;;\n)); do\n  b\ndone") == 0
    check enterAt(langBash, "for ((\n  i = 0;;\n)); do‸").steps == 1
    check wordLine(langBash, "for ((\n  i = 0;;\n)); do\n  b; if c; then\n    d\n  fi") ==
      3
    check wordLine(langBash, "x=$((\n  (1 +\n  2)\n))\nif a; then\n  b\nfi") == 4

  test "a test or arithmetic left unfinished ends at a block word":
    check wordLine(langBash, "if [[ a\nthen\n  b\nfi") == 0
    check wordLine(langBash, "if [[ a &&\nthen\n  b\nfi") == 0
    check wordLine(langBash, "x=$((a\nif b; then\n  c\nfi") == 1
    check wordLine(langBash, "for ((i\ndo\n  if a; then\n    b\n  fi\ndone") == 0

  test "a `do` right after a loop's words":
    for language in [langBash, langZsh]:
      check wordLine(language, "while z; do\n  for x do\n    {\n      b\n    }\n  done") ==
        1
      check wordLine(language, "for x do if a; then\n  c\nfi") == 0
      check wordLine(language, "for x in a do if; do\n  c\nfi") == -1
      check enterAt(language, "for x do‸") == (1, -1)
    check wordLine(langBash, "for x in a do\n  b\ndone") == 0
    check wordLine(langZsh, "repeat 3 do\n  c\ndone") == 0
    check wordLine(langZsh, "while z; do\n  repeat $((1 + 2)) do\n    c\n  done") == 1

  test "a string over lines in a loop's words":
    for words in [
      "\"a\nb\"", "'a\nb'", "\"a $x\n\nb\"", "\"a\n$x b\"", "c \\\n\"a\nb\"", "$'a\nb'"
    ]:
      for language in [langBash, langZsh]:
        check wordLine(language, "for x in " & words & "; do\n  c\ndone") == 0
        check wordLine(language, "for x in " & words & "\ndo\n  c\ndone") == 0

  test "a heredoc's end marker is no block word":
    for body in ["x\n", ""]:
      check wordLine(langZsh, "while a; do\n  cat <<end\n" & body & "end\n  b\ndone") ==
        0
      check wordLine(langBash, "while a; do\n  cat <<done\n" & body & "done\n  b\ndone") ==
        0
      check wordLine(
        langBash, "while a; do\n  cat <<-'done'\n" & body & "\tdone\n  b\ndone"
      ) == 0
      check wordLine(langBash, "x=$(cat <<if\n" & body & "if\n)\nif a; then\n  b\nfi") >
        0

  test "a variable named as a block word, in arithmetic over lines":
    check wordLine(langBash, "while z; do\n  (( done = 1,\n  done == 2 ))\n  c\ndone") ==
      0
    check wordLine(langBash, "while z; do\n  (( a\n  + 1 +\n  done ))\n  c\ndone") == 0
    check wordLine(langBash, "while z; do\n  (( a ||\n  done == 2 ))\n  c\ndone") == 0
    check wordLine(langBash, "while z; do\n  (( a\ndone < f") == 0
    check wordLine(langBash, "while z; do\n  (( a\ndone | f") == 0

  test "Zsh's loops of one command after a separator":
    check wordLine(langZsh, "for x in a; do\n  for y in c d; echo $y\ndone") == 0
    check wordLine(langZsh, "for x in a; do\n  for y (c d); echo $y\ndone") == 0
    check wordLine(langZsh, "for x in a; do\n  for y in c\n    echo $y\ndone") == 0
    check wordLine(
      langZsh, "for x in a; do\n  for y in c; if a; then\n    b\n  fi\ndone"
    ) == 0
    check wordLine(langZsh, "for x in a; do\n  for y in c\n  do\n    d\n  done") == 1
    check wordLine(langZsh, "for x in a; do\n  for y in c; {\n    d\n  }\ndone") == 0
    check enterAt(langZsh, "for y in c d; echo $y‸") == (0, -1)
    check enterAt(langZsh, "for y in c d;‸") == (1, -1)

  test "the body of a Zsh loop or test of one command is no block word":
    for body in ["docker run", "done_it", "echo $x"]:
      for header in ["for x in a b", "for x (a b)", "repeat 3"]:
        check wordLine(langZsh, header & "\n  " & body) == -1
        check not aboveDeeper(langZsh, header & "\n  " & body, 1)
    check wordLine(langZsh, "if y; then\n  for x in a\n    find .") == -1
    check not aboveDeeper(langZsh, "if [[ a ]] \\\n  echo", 1)
    check wordLine(langZsh, "if a; then\n  for x in b\nfi") == 0
    check wordLine(langZsh, "if a; then\n  for x in b\nelse") == 0
    check wordLine(langZsh, "case a in\n  a)\n    for x in b\nesac") == 0
    check highlighted(langZsh, "case a in\n  a)\n    for x in b\nesac").aboveIndent(3) ==
      (0, 1, 0)

  test "Enter before the body of a Zsh loop or test":
    for body in ["echo $x", "done_it", "if c; then"]:
      check enterAt(langZsh, "for x in a b;‸ " & body) == (1, -1)
      check enterAt(langZsh, "for x (a b)‸ " & body) == (1, -1)
      check enterAt(langZsh, "repeat 3;‸ " & body) == (1, -1)
    check enterAt(langZsh, "if [[ a ]]‸ echo") == (1, -1)
    check enterAt(langZsh, "for x (a b)‸ {") == (0, 0)
    check enterAt(langZsh, "for x in a b;‸ {") == (0, 0)
    check enterAt(langZsh, "if a; then\n  for x in b;‸ fi") == (0, 0)

  test "a pattern that begins with a group":
    for language in [langBash, langZsh]:
      for lead in ["!", "@", "?", "+", "*"]:
        check wordLine(
          language, "x=$(\n  case $1 in\n    " & lead & "(a|b))\n      foo\n  esac"
        ) == 1
        check highlighted(
          language,
          "x=$(\n  case $1 in\n    " & lead & "(a|b))\n      foo\n      ;;\n  esac\n)",
        )
          .closerAlignment(6, 0) == (0, 0)
        check enterAt(language, "x=$(\n  case $1 in\n    " & lead & "(a|b))‸") ==
          (1, -1)

  test "Zsh's `case` in braces":
    const arms = "case $x {\n  a) if b; then\n    c\n  fi ;;\n  d) { e; } ;;\n"
    check wordLine(langZsh, arms & "}\nif f; then\n  g\nfi") == 6
    check wordLine(langZsh, "if z; then\n" & arms & "}\nfi") == 0
    check wordLine(langZsh, "if z; then\n  case ${x} { a) b ;; }\nfi") == 0
    check enterAt(langZsh, "case $x {‸") == (1, -1)
    check enterAt(langZsh, "case $x {\n  a) b ;;\n}‸") == (0, -1)
    check enterAt(langZsh, "case $x {\n  a) b ;; }‸") == (0, 0)
    check wordLine(langZsh, "x=$(case $x {\n  a) b ;;\n})\nif a; then\n  b\nfi") == 3

  test "a block word right after a Zsh `{`":
    check wordLine(langZsh, "a | {while read b; do\n  c\ndone") == 0

  test "a function header with a blank between its parentheses":
    check wordLine(langBash, "f( ) { if a; then\n  b\nfi") == 0

  test "Enter before a carried closer, in a block left open":
    check enterAt(langBash, "x=$(if a; then‸)") == (1, -1)
    check enterAt(langBash, "a | (while b; do‸)") == (1, -1)
    check enterAt(langBash, "x=$(case a in‸)") == (1, -1)
    check enterAt(langBash, "x=$(if a; then b; fi‸)") == (0, 0)
    check enterAt(langBash, "if a; then b $(c d‸)") == (0, 0)
    check enterAt(langBash, "case x in\n  a‸)") == (0, -1)
    check enterAt(langBash, "x=$(\n  if a; then\n    b\n  fi‸)") == (0, 0)

  test "Enter inside a string over lines stays":
    check enterAt(langBash, "if a \"b‸\nc\"; then") == (0, -1)
    check enterAt(langBash, "if a; then echo \"x\\t‸y\"") == (0, -1)
    check enterAt(langBash, "if a; then echo \"a\"‸'b'") == (1, -1)
    # At the start of a line, the string goes on from the line above.
    check enterAt(langBash, "if a; then\n  x=\"a\n‸b\"") == (0, -1)
    check enterAt(langBash, "if a; then\n  x=\"a\n‸fi\"") == (0, -1)

  test "Enter carrying a closer past a block":
    check enterAt(langBash, "f() {\n  if a; then\n    b\n  fi\n  c‸}") == (0, 0)
    check enterAt(langBash, "f() {\n  if a; then\n    b‸}") == (0, -1)
    check enterAt(langBash, "f() {\n  g() { b; }\n  if a; then\n    b‸}") == (0, -1)
    check enterAt(langBash, "if a; then\n  f() {\n    b‸}") == (0, 1)
    check enterAt(langBash, "f() {\n  case x in\n    a)\n      b;;‸}") == (0, 2)
    check enterAt(langBash, "f() {\n  case x in\n    a) b;;\n  esac\n  c‸}") == (0, 0)
    check enterAt(langZsh, "case x {\n  a)\n    b‸}") == (0, -1)
    check enterAt(langZsh, "f() {\n  if [[ a ]] {\n    b\n  }\n  c‸}") == (0, 0)
    check enterAt(langZsh, "f() {\n  case x {\n    a) b;;\n  }\n  c‸}") == (0, 0)

  test "a block word right before a `}`":
    for language in [langBash, langZsh]:
      let ends = language == langZsh
      check (wordLine(language, "if a; then\n  { if b; then c; fi}\nfi") == 0) == ends
      check (wordLine(language, "f() { if a; then\n  b\n  fi}") == 0) == ends

  test "`O` above a word that closes a block":
    check aboveDeeper(langBash, "if a; then\n  b\nfi", 2)
    check highlighted(langBash, "case a in\nesac").aboveIndent(1) == (1, 0, 0)
    check highlighted(langBash, "case a in\na)\n  b\n  ;;\nesac").aboveIndent(4) ==
      (0, 1, 0)
    check not aboveDeeper(langBash, "if a; then\n  b\nfi", 1)
    check not aboveDeeper(langBash, "fi", 0)
    check not aboveDeeper(langC, "if\nfi", 1)

suite "smart_indent - inside a long token":
  test "a line the parse stopped at reads as the others":
    # The parse stops every 100 lines and starts again from there.
    for (language, above, inside, below) in [
      (langLua, "function f()\n  local s = [[", "text", "]]"),
      (langLua, "function f()\n  --[[ note", "text", "]]"),
      (langPython, "def f():\n  s = \"\"\"", "text", "\"\"\""),
      (langC, "void f() {\n  /* note", "text", "*/"),
      (langJavaScript, "function f() {\n  s = `", "text", "`"),
      (langBash, "if a; then\n  cat <<EOF", "text", "EOF"),
      (langBash, "if a; then\n  s='", "text", "'"),
    ]:
      checkpoint $language & " " & above
      let buf =
        highlighted(language, above & "\n" & (inside & "\n").repeat(250) & below & "\n")
      let
        enter = buf.enterIndent(50, 0)
        above = buf.aboveIndent(50)
      for line in [99, 100, 101, 200]:
        check buf.enterIndent(line, 0) == enter
        check buf.aboveIndent(line) == above
        check buf.enterIndent(line, 2) == buf.enterIndent(50, 2)

suite "smart_indent - Lua block words":
  test "a block left open indents the next line":
    for text in [
      "if a then", "for i = 1, 3 do", "for i = 1, 3", "while a do", "repeat", "do",
      "function f(a)", "local f = function()", "f(function()", "if (a and",
    ]:
      check enterAt(langLua, text & Cursor) == (1, -1)

  test "a block closed on its line does not":
    for text in [
      "  if a then b end", "if a then return end", "local done = 1", "s = 'if a then'",
      "-- if a then", "f(function() end)",
    ]:
      check enterAt(langLua, text & Cursor) == (0, -1)

  test "Enter at the start of a line inside a string stays":
    check enterAt(langLua, "  if a then\n    load[[\n" & Cursor & "end\n]]") == (0, -1)
    check enterAt(langLua, "f(load[[\n" & Cursor & ")\n]])") == (0, -1)
    check enterAt(langLua, "if a then\n  s = 'x\\\n" & Cursor & "end'") == (0, -1)

  test "a line begun inside a long string says nothing of the depth":
    check enterAt(langLua, "local s = [[\n  text\n  ]]" & Cursor) == (0, 0)
    check enterAt(langLua, "if a then\n  s = [[\ntext]]" & Cursor) == (0, 1)

  test "an indent made by hand goes on to the next line":
    check enterAt(langLua, "function f()\n   x = 1" & Cursor) == (0, -1)
    check enterAt(langLua, "function f()\n   x = f(a,\n     b)" & Cursor) == (0, 1)

  test "inside a long string nothing is code":
    check enterAt(langLua, "x = [[\nif a then" & Cursor) == (0, -1)
    check enterAt(langLua, "--[[\nif a then" & Cursor) == (0, -1)
    check enterAt(langLua, "if a then s = \"x\\t" & Cursor & "y\" end") == (0, -1)
    check enterAt(langLua, "if a then s = 'x\\" & Cursor) == (0, -1)
    check enterAt(langLua, "if a then s = \"x" & Cursor & "\\ty\" end") == (0, -1)
    check enterAt(langLua, "if a then f(\"a\"" & Cursor & "'b')") == (1, -1)

  test "a block word in a Luau interpolated string is text":
    check enterAt(langLua, "s = `for {x} do`" & Cursor) == (0, -1)
    check enterAt(langLua, "if a then s = `for" & Cursor & " x` end") == (0, -1)
    # The code of a `{ }` spans lines; the text after it is still string.
    check enterAt(langLua, "s = `a {f(\n  x)} for`" & Cursor) == (0, 0)

  test "Enter next to a Luau interpolation's braces stays in the string":
    check enterAt(langLua, "if a then s = `x{y}" & Cursor & "z` end") == (0, -1)
    check enterAt(langLua, "if a then s = `abc" & Cursor & "{x}` end") == (0, -1)
    check enterAt(langLua, "if a then s = `{x}" & Cursor & "{y}` end") == (0, -1)
    check enterAt(langLua, "if a then s = `" & Cursor & "{x}` end") == (0, -1)
    # Inside the braces is code.
    check enterAt(langLua, "if a then s = `{f(" & Cursor & ")}` end") == (1, -1)

  test "a block word in a string gone on by \\ or \\z is text":
    # A line begun inside a string says nothing of the depth: the next one goes
    # under the line above it.
    check enterAt(langLua, "if a then\n  s = 'x\\\nend'" & Cursor) == (0, 1)
    check wordLine(langLua, "if a then\n  s = 'x\\\nend'") == -1
    check wordLine(langLua, "if a then\n  s = 'x\\z\n\nend'") == -1

  test "a word going on with a block indents past it":
    check enterAt(langLua, "if a then\n  b\nelse" & Cursor) == (1, -1)
    check enterAt(langLua, "if a then\n  b\nelseif c then" & Cursor) == (1, -1)
    check enterAt(langLua, "for i = 1, 3\ndo" & Cursor) == (1, -1)
    check enterAt(langLua, "if a then\n  b else" & Cursor) == (1, 0)
    check enterAt(langLua, "if a then\n  b elseif c then" & Cursor) == (1, 0)

  test "a header begun above counts from its first line":
    check enterAt(langLua, "if a and\n    b then" & Cursor) == (1, 0)
    check enterAt(langLua, "  while a and\n      b do" & Cursor) == (1, 0)
    check enterAt(langLua, "if a then\n  x\n    elseif b and\n      c then" & Cursor) ==
      (1, 2)

  test "a function's parameters over lines count from its first line":
    check enterAt(langLua, "function f(a,\n    b)" & Cursor) == (1, 0)
    check enterAt(langLua, "local f = function(a,\n    b)" & Cursor) == (1, 0)
    check enterAt(langLua, "function f(a, g(x,\n    y))" & Cursor) == (1, 0)
    check enterAt(langLua, "local function f(\n  a,\n  b\n)" & Cursor) == (1, -1)
    check enterAt(langLua, "function f(a,\n    b) end" & Cursor) == (0, 0)

  test "a bracket closed past the line's start leaves the blocks still open":
    check enterAt(langLua, "if a then print(x,\n    y)" & Cursor) == (1, 0)
    check enterAt(langLua, "foo(bar(a,\n    b), c," & Cursor) == (1, 0)
    check enterAt(langLua, "vim.schedule(function() f(a,\n  b)" & Cursor) == (1, 0)
    check enterAt(langLua, "if a then\n  x\nelse f(function()\n  y\nend)" & Cursor) ==
      (1, 2)

  test "a block closed past the line's start lines up with its first line":
    check enterAt(langLua, "if a then\n  b end" & Cursor) == (0, 0)
    check enterAt(langLua, "f(function()\n  b\nend)" & Cursor) == (0, 0)
    check enterAt(langLua, "if a then\n  b end if c then" & Cursor) == (1, 0)
    check enterAt(langLua, "t = {\n  a = 1,\n}" & Cursor) == (0, -1)

  test "Enter carrying a word that closes a block lines it up":
    check enterAt(langLua, "if a then b" & Cursor & " end") == (0, -1)
    check enterAt(langLua, "  if a then" & Cursor & " end") == (0, -1)
    check enterAt(langLua, "if a then\n  b" & Cursor & " else c end") == (0, 0)
    check enterAt(langLua, "x" & Cursor & " end") == (0, -1)

  test "Enter carrying a closer with a block open in it":
    check enterAt(langLua, "f(function()" & Cursor & ")") == (1, -1)
    check enterAt(langLua, "  f(a" & Cursor & ")") == (0, -1)

  test "a line starting with a word lines up with its block":
    check wordLine(langLua, "if a then\n  b\n  end") == 0
    check wordLine(langLua, "if a then\n  b\n  else") == 0
    check wordLine(langLua, "if a then\n  b\n  elseif") == 0
    check wordLine(langLua, "if a then\n  b\n    elseif c then\n  d\n  end") == 2
    check wordLine(langLua, "if a then\nelse\n  elseif") == -1
    check wordLine(langLua, "if a then\nelse\n  else") == -1
    check wordLine(langLua, "repeat\n  b\n  until") == 0
    check wordLine(langLua, "for i = 1, 3\n  do") == 0
    check wordLine(langLua, "f(function()\n  b\n  end") == 0
    check wordLine(langLua, "x\nif a then\n  if b then\n  end\n  end") == 1

  test "a closer typed first on a line lines up with its opener's anchor":
    # `h(` is opened in the function's body, a step past its first line.
    let text = "function g(a,\n    b) h(\n    x\n)"
    check highlighted(langLua, text).closerAlignment(3, 0) == (1, 0)
    check enterAt(langLua, "function g(a,\n    b) h(\n    x" & Cursor & ")") == (1, 0)
    # Typed, it closes there even with a block open in it.
    check highlighted(langLua, "f(function()\n  if a then\n    b\n)").closerAlignment(
      3, 0
    ) == (0, 0)

  test "a Luau if-expression takes no end":
    for text in [
      "local x = if a then 1 else 2", "return if a then 1 elseif b then 2 else 3",
      "f(a, if b then 1 else 2)", "x = 1 + if a then 1 else 2",
    ]:
      check enterAt(langLua, text & Cursor) == (0, -1)
    let text = "local function f()\n  local x = if a then 1 else 2\n  return x\nend"
    check wordLine(langLua, text) == 0
    check enterAt(langLua, "if c then\n  x = if a then 1 else 2\nelse" & Cursor) ==
      (1, -1)
    check enterAt(langLua, "local x =\n  if a then 1 else 2" & Cursor) == (0, -1)
    check enterAt(langLua, "local x = if a" & Cursor) == (1, -1)
    # Over lines, its words stay a step in under the statement (StyLua's layout).
    check wordLine(langLua, "local x = if a\n  then 1") == -1
    check wordLine(langLua, "local x = if a\n  then 1\n  else") == -1
    check enterAt(langLua, "local x = if a\n  then 1" & Cursor) == (1, 0)
    check enterAt(langLua, "local x = if a\n  then 1\n  else 2" & Cursor) == (0, 0)
    check enterAt(langLua, "local x = if a" & Cursor & " then 1") == (1, -1)
    check not aboveDeeper(langLua, "local x = if a\n  then 1", 1)
    # A statement may follow a value with no separator.
    check enterAt(langLua, "x = 1 if a then" & Cursor) == (1, -1)

  test "a statement may follow a Luau type or a Lua 5.4 attribute":
    check wordLine(langLua, "function f(): string?\n  if x then\n    y\n  end") == 1
    check wordLine(langLua, "local m: Map<string, number>\nif x then\n  y\nend") == 1
    check wordLine(langLua, "type T = string?\nif x then\n  y\nelse") == 1
    check wordLine(langLua, "local x <close> = f()\nlocal y <const>\nif a then\nend") ==
      2

  test "a name cut by Enter into a block word is the word":
    check enterAt(langLua, "for" & Cursor & "mat()") == (1, -1)
    check enterAt(langLua, "if a then\n  x" & Cursor & "end") == (0, 0)
    check enterAt(langLua, "if a then\n  x" & Cursor & "endé()") == (0, -1)

  test "what Enter carries out of a comment is code":
    check enterAt(langLua, "if a then -- x" & Cursor & " end") == (0, -1)
    check enterAt(langLua, "if a then\n  b -- x" & Cursor & " end") == (0, 0)
    check enterAt(langLua, "f(a, -- x" & Cursor & " )") == (0, -1)

  test "a comment first on a line is passed by":
    check wordLine(langLua, "if a then\n  x\n--[[c]] end") == 0
    check aboveDeeper(langLua, "if a then\n  x\n--[[c]] end", 2)
    check enterAt(langLua, "if a then\n  x\n--[[c]] end" & Cursor) == (0, -1)

  test "a word that closes nothing there stays":
    check wordLine(langLua, "do\n  do") == -1
    check wordLine(langLua, "if a then\n  b\n  ending") == -1
    check wordLine(langLua, "repeat\n  end") == -1
    check wordLine(langLua, "x\n  end") == -1
    check wordLine(langLua, "if a then\n  -- end") == -1

  test "O opens a line where Enter would begin it":
    check highlighted(langLua, "if a then\n\nend").aboveIndent(1) == (1, 0, 0)
    check highlighted(langLua, "if a then\n  x\n  y").aboveIndent(2) == (0, 1, 0)
    check highlighted(langLua, "x").aboveIndent(0) == (0, -1, 0)

  test "O inside a long string or comment stays":
    for open in ["local s = [[", "--[["]:
      let text = "function f()\n  " & open & "\na\nb\n]]\nend"
      check highlighted(langLua, text).aboveIndent(3) == (0, -1, 0)
      check highlighted(langLua, text).aboveIndent(4) == (0, -1, 0)
      # Past where it ends, the line is code.
      check highlighted(langLua, text).aboveIndent(5) == (0, 1, 0)

  test "O above a word closing a block opens a deeper line":
    check aboveDeeper(langLua, "if a then\n  b\nend", 2)
    check not aboveDeeper(langLua, "if a then\n  b\nend", 1)
    check not aboveDeeper(langLua, "end", 0)

  test "a block opened on a line begun inside a string counts from where it goes":
    let text = "if a then s = \"x\\\ny\" for i = 1, 2 do"
    check enterAt(langLua, text & Cursor) == (2, 0)
    # Blocks and brackets opened on one line count once.
    check enterAt(langLua, text & " f(" & Cursor) == (2, 0)
    check enterAt(langLua, text & "\n    b\n" & Cursor & "end") == (1, 0)

  test "a word first past a long comment's end keeps its block's anchor":
    let text = "function f()\n  if a then\n    x = 1 --[[ c\n]] else"
    check enterAt(langLua, text & Cursor) == (1, 1)
    check enterAt(langLua, text & " for i = 1, 2 do" & Cursor) == (1, 1)

  test "a line begun inside a long comment is not lined up":
    check wordLine(langLua, "if a then\n  x --[[ c\n]] end") == -1

  test "a block opened past a closed bracket counts from where the reading is":
    # `g(` is inside `f(`, whose body the line `  x end` began in a block.
    check enterAt(langLua, "f(a, function()\n  x end, g(" & Cursor) == (2, 0)

  test "Enter between brackets steps in":
    check enterAt(langLua, "t = {" & Cursor & "}") == (1, -1)
    check enterAt(langLua, "f(a, {" & Cursor & ")") == (1, -1)
    check enterAt(langLua, "f(a" & Cursor & ")") == (0, -1)

  test "a closer typed a step past its anchor's line goes there":
    let
      buf = highlighted(langLua, "function g(a,\n    b) h(\n    x\n")
      state = createSmartIndentState()
    state.cursor = BufferPosition(line: 3, column: 0)
    buf.insertChar(state, ')')
    check buf.reindentTyped(state).isOk
    check buf.getLine(3) == "  )"

suite "smart_indent - control statements without braces":
  test "a control statement indents its one statement":
    check indentStep("if (x)", langC) == 1
    check indentStep("  while (a && b)", langJava) == 1
    check indentStep("else", langCpp) == 1
    check indentStep("do", langJavaScript) == 1
    check indentStep("} else", langC) == 1
    check enterAt(langC, "if (a &&\n    b)‸") == (1, 0)
    check enterAt(langC, "if (x)‸foo();") == (1, -1)

  test "after the statement the next line goes back":
    check enterAt(langC, "  if (x)\n    foo();‸") == (0, 0)
    check enterAt(langC, "  for (;;)\n    if (a)\n      x();‸") == (0, 0)
    check enterAt(langC, "if (x) foo();‸") == (0, -1)
    check enterAt(langC, "while (c);‸") == (0, -1)
    check enterAt(langC, "  if (x) {\n    a();\n  }‸") == (0, 0)

  test "a statement not ended stays in the body":
    check enterAt(langC, "  if (x)\n    foo()‸") == (0, -1)
    check enterAt(langC, "  if (x)\n    foo(a,‸") == (1, -1)
    check enterAt(langJavaScript, "  if (x)\n    foo()‸") == (0, 0)
    check enterAt(langJavaScript, "  if (x)\n    a = b +‸") == (0, -1)
    check enterAt(langJavaScript, "  if (x)\n    a++‸") == (0, 0)

  test "a `}` back at the statement's depth ends it, as a `;` does":
    check enterAt(
      langC, "void f() {\n  if (x)\n    switch (y) {\n    case 1: break;\n    }‸"
    ) == (0, 1)
    check wordLine(langC, "void f() {\n  if (x)\n    switch (y) {\n    }\n  else") == 1
    check enterAt(
      langJava, "void f() {\n  if (x)\n    try {\n    } catch (E e) {\n    }‸"
    ) == (0, 1)
    check enterAt(langCpp, "  if (x) [[likely]] {\n    a();\n  }‸") == (0, 0)
    check wordLine(langCpp, "  if (x) [[likely]] {\n    a();\n  }\n  else") == 0
    # A `;` after it is of the same statement.
    check enterAt(langC, "  if (x)\n    a = (S){\n      1\n    };‸") == (0, 0)
    check enterAt(langC, "  if (x)\n    do\n      a = (S){1};‸") == (0, 1)
    # A template's `${ }` is in a string.
    check enterAt(langJavaScript, "  if (x)\n    s = `${a}` +‸") == (0, -1)

  test "a `catch` or `finally` goes on with the statement past its `}`":
    check enterAt(langJava, "  if (x)\n    try {\n    }‸catch (E e) {") == (0, -1)
    check enterAt(
      langJavaScript, "  if (x)\n    try {\n    }\n    catch (e) {\n    }‸"
    ) == (0, 0)
    check enterAt(langJavaScript, "  if (x)\n    try {\n    }\n    finally {‸") ==
      (1, -1)

  test "in JS, code going on past a line break holds the statement":
    check enterAt(langJavaScript, "if (x)\n  foo\n    .bar()‸") == (0, 0)
    check enterAt(langJavaScript, "if (x)\n  foo‸.bar()") == (0, -1)
    check enterAt(langJavaScript, "if (x)\n  foo‸?.bar()") == (0, -1)
    check enterAt(langTypeScript, "  if (x)\n    y = z\n      ? 1\n      : 2‸") ==
      (0, 0)
    check enterAt(langJavaScript, "  if (x)\n    a = b instanceof‸") == (0, -1)
    check enterAt(langJavaScript, "  if (x)\n    a = new‸") == (0, -1)
    check enterAt(langTypeScript, "  if (x)\n    a = b as‸") == (0, -1)
    # A new statement may begin with `++`, `!` or a word.
    check enterAt(langJavaScript, "  if (x)\n    a‸++b") == (0, 0)
    check enterAt(langJavaScript, "  if (x)\n    a‸!b") == (0, 0)
    # Past `return` and the like, a line break always ends the statement.
    check enterAt(langJavaScript, "  if (x)\n    return‸(a)") == (0, 0)

  test "a C++ attribute does not begin the body":
    check enterAt(langCpp, "  if (x) [[likely]]‸") == (1, -1)
    check highlighted(langCpp, "  if (x) [[likely]]\n    {").typedAlignment(1, 5) ==
      (0, 0)
    check enterAt(langJavaScript, "  if (x)\n    [[a]] = b‸") == (0, 0)

  test "an `else` or a `do`'s `while` lines up":
    check wordLine(langC, "if (a)\n  if (b)\n    x();\nelse") == 1
    check wordLine(langC, "if (a)\n  if (b)\n    x();\n  else\n    y();\n  else") == 0
    check wordLine(langC, "x();\n  else") == -1
    check enterAt(langC, "  do\n    x();\n  while (c)‸") == (0, -1)
    check enterAt(langC, "do\n  x();\nwhile (c);\n  if (a)‸") == (1, -1)

  test "`O` keeps the line's indent, and on a blank line goes by the statement":
    check highlighted(langC, "if (x)\n  foo();").aboveIndent(1) == (0, -1, 0)
    check highlighted(langC, "if (x)\n").aboveIndent(1) == (1, 0, 0)
    check highlighted(langC, "  if (x)\n    foo();\n").aboveIndent(2) == (0, 0, 0)

  test "a `#` directive is not read":
    check enterAt(langC, "void f() {\n  if (x)\n#ifdef A‸") == (1, 1)
    check enterAt(langC, "void f() {\n  if (x)\n#ifdef A\n    a();\n#endif‸") == (
      0, 1
    )
    check indentStep("#region A", langCsharp) == 0
    check enterAt(langC, "#define F(x) \\\n  if (x)‸") == (0, -1)
    # Nor what is typed on a line going on with it.
    check highlighted(langC, "  if (a) b();\n#define M(x) \\\n  if (x) y(); \\\n  else")
      .typedAlignment(3, 6) == (0, -1)

  test "a control word in a string, comment, key or member is none":
    check indentStep("s = \"if (x)\";", langC) == 0
    check indentStep("// if (x)", langC) == 0
    check indentStep("if (x) // c", langC) == 1
    check indentStep("if (x) /* c */", langC) == 1
    check indentStep("a.if(x)", langJavaScript) == 0
    check enterAt(langJavaScript, "o = {\n  if: 1,‸") == (0, -1)

  test "a doc comment's tags are no code":
    check enterAt(langJavaScript, "  if (x)\n    /** @type {Foo} */‸") == (1, 0)
    check enterAt(langTypeScript, "  if (x)\n    /**\n     * @param {T} a\n     */‸") ==
      (1, 0)

  test "a control word without its condition is none":
    check indentStep("if", langC) == 0
    check indentStep("using System;", langCsharp) == 0
    check indentStep("using (var r = f())", langCsharp) == 1
    check indentStep("using (x)", langJava) == 0
    check indentStep("with (o)", langJavaScript) == 1
    check indentStep("with (o)", langC) == 0

  test "languages that need braces keep the bracket rules":
    check indentStep("if x", langGo) == 0
    check indentStep("if x", langRust) == 0

  test "a `}` in an expression does not end the statement":
    check wordLine(langCpp, "for (;;)\n  if (a)\n    y = S{1}.v;\nelse") == 1
    check enterAt(langCpp, "  if (a)\n    x = Foo{1} +‸") == (0, -1)
    check wordLine(
      langCsharp, "while (c)\n  if (a)\n    y = new Foo { A = 1 }.Build();\nelse"
    ) == 1
    check wordLine(
      langCsharp,
      "while (c)\n  if (a)\n    y = new Foo { A = 1 }\n      .Build();\nelse",
    ) == 1
    # On a line of its own, what may begin a statement does.
    check enterAt(langC, "  if (a)\n    EACH(x) {\n    }\n  *p = 1;‸") == (0, -1)

  test "the `}` of a block ends the statement for good":
    check enterAt(langJavaScript, "if (x) { a() }\n(f)()‸") == (0, -1)
    check enterAt(langJavaScript, "if (a)\n  for (b of c) {\n  }\n[p, q] = r‸") ==
      (0, -1)
    check enterAt(langJavaScript, "if (a)\n  switch (b) {\n  }\n(f)()‸") == (0, -1)

  test "a line is kept where it is by Enter in front of it":
    check enterAt(langC, "switch (x) {\n  case 1:\n    foo();\n  ‸case 2:") == (0, -1)
    check enterAt(langC, "void f() {\n  a();\n‸#ifdef A") == (0, -1)
    check enterAt(langC, "void f() {\n  if (a)\n    b();\n‸out:") == (0, -1)
    check enterAt(langJavaScript, "if (x) { a() }\n‸(function () {") == (0, -1)

  test "the contents of a block not indented stay so":
    check enterAt(langCpp, "#ifdef A\nextern \"C\" {\n#endif‸") == (0, -1)
    check enterAt(langCpp, "namespace foo {\n‸") == (0, -1)
    check highlighted(langCpp, "namespace foo {\nint a;").aboveIndent(1) == (0, -1, 0)
    check highlighted(langC, "int f() {\n    a();").aboveIndent(1) == (0, -1, 0)

  test "a JavaScript line ending with `:` or `.` goes on":
    check enterAt(langJavaScript, "if (x)\n  a = b ? c :‸") == (0, -1)
    check enterAt(langJavaScript, "if (x)\n  foo.‸") == (0, -1)

  test "a JSX element goes on to its closing tag":
    for language in [langJsx, langTsx]:
      check enterAt(language, "if (x)\n  return <div>‸") == (0, -1)
      check enterAt(language, "if (x)\n  return <div>‸</div>") == (0, -1)
      check enterAt(language, "if (x)\n  return <div‸") == (0, -1)
      check enterAt(language, "if (x)\n  return <div>\n    <br/>‸") == (0, -1)
      check enterAt(language, "if (x)\n  return <div>\n    a\n  </div>‸") == (0, 0)
      check enterAt(language, "if (x)\n  return <br/>‸") == (0, 0)

  test "a TypeScript line ending with a type may end the statement":
    check enterAt(langTypeScript, "if (x)\n  a = b as Map<string, number>‸") == (0, 0)
    check enterAt(langTypeScript, "if (x)\n  a = b as Map<A, Map<B, C>>‸") == (0, 0)
    check enterAt(langTypeScript, "if (x)\n  a = b as () => void‸") == (0, 0)
    check enterAt(langTypeScript, "if (x)\n  a = b as Map<\n    A‸") == (0, -1)
    check enterAt(langTypeScript, "if (x)\n  a = b >‸") == (0, -1)

  test "a JavaScript statement waits for its `{` past a line break":
    for head in ["switch (y)", "try", "try {\n  } catch (e)"]:
      check enterAt(langJavaScript, "if (x)\n  " & head & "‸") == (0, -1)
    check enterAt(langJavaScript, "if (x)\n  switch (y)\n  {\n  }‸") == (0, 0)
    # Words of other languages are names.
    check enterAt(langJavaScript, "if (x)\n  checked = true‸") == (0, 0)

  test "a CSS template over lines holds the statement":
    check wordLine(
      langJavaScript,
      "for (const a of b)\n  if (a)\n    s = css`\n      color: red;\n    `\nelse",
    ) == 1

  test "an `else` goes to its `if`, not to a deeper `{` or `)`":
    check wordLine(langC, "  if (x)\n    {\n      a();\n    }\n  else") == 0
    check enterAt(langC, "  if (x)\n    {‸") == (1, -1)
    check highlighted(langC, "  if (x)\n    {\n      a();\n  }").typedAlignment(3, 3) ==
      (0, 1)
    check wordLine(langC, "  if (\n    x\n    )\n    a();\n  else") == 0

  test "brackets in a `#define` over lines keep the bracket rules":
    check enterAt(langC, "#define M(x) do { \\‸") == (1, -1)
    check highlighted(langC, "#define M(x) \\\n  do { \\\n    x; \\\n    }")
      .typedAlignment(3, 5) == (0, 1)

  test "a `}` in a JSX element does not end the statement":
    for language in [langJsx, langTsx]:
      check enterAt(language, "{\n  if (x)\n    return <A\n      b={c}‸") == (0, -1)
      check enterAt(language, "if (x)\n  return <p>{a} text</p>‸") == (0, 0)
      check wordLine(language, "for (;;)\n  if (x)\n    return <p>{a}</p>\nelse") == 1

  test "a word past a `}` goes on with the expression":
    for code in [
      "b = new Foo { A = 1 } as Bar;", "b = c is { A: 1 } d;",
      "b = c is { A: 1 } or { A: 2 };", "b = c is { A: 1 }\n    or { A: 2 };",
    ]:
      check enterAt(langCsharp, "if (x)\n  " & code & "‸") == (0, 0)
    check wordLine(
      langCsharp, "while (c)\n  if (a)\n    b = new Foo { A = 1 } as Bar;\nelse"
    ) == 1
    check enterAt(langCpp, "if (x)\n  b = S{1} and c;‸") == (0, 0)
    check enterAt(langTypeScript, "if (x)\n  a = b as { c: 1 } extends D ? E : F‸") ==
      (0, 0)
    # But a word of a control statement does not.
    check wordLine(langC, "do\n  EACH(x) { } while (c);\nelse") == -1
    check enterAt(langC, "  do\n    EACH(x) { } while (c);‸") == (0, 0)

  test "a binary operator first on a line goes on past a `}`":
    for op in ["&&", "!=", "&& !", "&&!", "=="]:
      check enterAt(langCsharp, "if (x)\n  b = c is { A: 1 }\n    " & op & " d;‸") ==
        (0, 0)
    check wordLine(
      langCsharp, "{\n  if (x)\n    return c is { A: 1 }\n      && d;\nelse"
    ) == 1
    for unary in ["*p = 1;", "**p = 1;", "&p;", "!p;", "++p;"]:
      check enterAt(langC, "  if (a)\n    EACH(x) {\n    }\n  " & unary & "‸") ==
        (0, -1)

  test "a comment's indent sets no other line's":
    check enterAt(langC, "void f() {\n  if (a)\n    b();\n//  c();\n  ‸") == (0, 1)
    check enterAt(langC, "  if (a)\n//  c();‸") == (1, 0)
    check enterAt(langC, "  if (a)\n    b();\n    // c‸") == (0, 0)

  test "a JavaScript function, class, type or ternary not whole goes on":
    for head in ["a = function ()", "a = class", "a = class extends B", "a = b ? c"]:
      check enterAt(langJavaScript, "if (x)\n  " & head & "‸") == (0, -1)
    check enterAt(langTypeScript, "if (x)\n  a = function (): void‸") == (0, -1)
    check enterAt(langTypeScript, "if (x)\n  a = b as Map<\n    A extends B‸") ==
      (0, -1)
    check enterAt(
      langTypeScript, "if (x)\n  a = function (): { b: 1 } {\n    c()\n  }‸"
    ) == (0, 0)
    const body = "{\n  if (x)\n    a = function ()\n    {\n      b()\n    }"
    check enterAt(langJavaScript, body & "‸") == (0, 1)
    check wordLine(langJavaScript, body & "\nelse") == 1
    check enterAt(langJavaScript, "if (x)\n  a = b ? c : d‸") == (0, 0)

  test "C++'s `if consteval` is a whole header":
    for head in ["if consteval", "if !consteval"]:
      check wordLine(langCpp, "if (x)\n  " & head & " {\n    a();\n  }\n  else") == 1
      check enterAt(langCpp, "  " & head & " {\n    a();\n  }‸") == (0, 0)

  test "a typed `catch` or `finally` goes to its `try`":
    for language in [langCsharp, langJava, langJavaScript]:
      for word in ["catch", "finally"]:
        let text = "{\n  if (a)\n    try\n    {\n      b();\n    }\n  "
        check highlighted(language, text & word).typedAlignment(6, 2 + word.len) ==
          (0, 5)
    check highlighted(langJava, "try {\n}\n  catch").typedAlignment(2, 7) == (0, -1)

suite "smart_indent - aboveIndent":
  test "A line starting with a closer opens a deeper line above":
    check aboveDeeper(langC, "    }", 0)
    check aboveDeeper(langJavaScript, ")", 0)
    check aboveDeeper(langNim, "]", 0)

  test "Other lines do not":
    check not aboveDeeper(langC, "    bar();", 0)
    check not aboveDeeper(langC, "// }", 0)
    check not aboveDeeper(langMarkdown, "}", 0)

  test "The end of a long comment or string is not a closer":
    check not aboveDeeper(langNim, "#[\n  text\n]#", 2)
    check not aboveDeeper(langLua, "--[[\n  text\n]]", 2)
    check not aboveDeeper(langLua, "s = [[\n  text\n]]", 2)

suite "Insert Commands - bracket smart indent":
  test "Enter after an unclosed '{' indents the new line":
    let buf = newBufferIn(langC, "int f() {")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 9)

    insertNewline(buf, state)

    check buf.getLine(1) == "  "
    check state.cursor == BufferPosition(line: 1, column: 2)

  test "Enter before a closer puts it at the opener's line, as Neovim":
    let buf = highlighted(langC, "int f() {\n  bar();}")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 1, column: 8)

    insertNewline(buf, state)

    check buf.getLine(1) == "  bar();"
    check buf.getLine(2) == "}"
    check state.cursor == BufferPosition(line: 2, column: 0)

  test "Enter between brackets steps in, as Vim's smartindent":
    let buf = newBufferIn(langJavaScript, "  g()")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 4)

    insertNewline(buf, state)

    check buf.getLine(1) == "    )"
    check state.cursor == BufferPosition(line: 1, column: 4)

  test "Enter before a closer after arguments keeps the indent":
    let buf = newBufferIn(langJavaScript, "  g(a, b)")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 0, column: 8)

    insertNewline(buf, state)

    check buf.getLine(1) == "  )"
    check state.cursor == BufferPosition(line: 1, column: 2)

  test "Nim Enter before a closer puts it at the opener's line":
    let buf = highlighted(langNim, "proc f() =\n  g(\n    a, b)")
    let state = createSmartIndentState()
    state.cursor = BufferPosition(line: 2, column: 8)

    insertNewline(buf, state)

    check buf.getLine(2) == "    a, b"
    check buf.getLine(3) == "  )"
    check state.cursor == BufferPosition(line: 3, column: 2)

  test "o after an unclosed '(' indents the new line":
    let buf = newBufferIn(langBash, "f() {")
    let state = createSmartIndentState()

    check insertLineBelow(buf, state).isOk

    check buf.getLine(1) == "  "
    check state.cursor == BufferPosition(line: 1, column: 2)

  test "O on a closer line indents the new line, as Vim's smartindent":
    let buf = newBufferIn(langC, "  }")
    let state = createSmartIndentState()

    check insertLineAbove(buf, state).isOk

    check buf.getLine(0) == "    "
    check buf.getLine(1) == "  }"
    check state.cursor == BufferPosition(line: 0, column: 4)

  test "O on another line keeps its indent":
    let buf = newBufferIn(langC, "  bar();")
    let state = createSmartIndentState()

    check insertLineAbove(buf, state).isOk

    check buf.getLine(0) == "  "

  test "smartIndent=false copies the indent only":
    let buf = newBufferIn(langC, "  }")
    let state = createSmartIndentState()
    state.smartIndent = false

    check insertLineAbove(buf, state).isOk

    check buf.getLine(0) == "  "

suite "smart_indent - reading a line where the highlight cannot tell":
  test "rows the highlight has not caught up with are read again":
    # The `(` of `  ( */` is in the comment once a line goes in above, though
    # the stale cache says the line after `/*` is outside it.
    let buf = highlighted(langC, "/*\n  ( */\nint f() {")
    check buf.insertText(BufferPosition(line: 0, column: 0), "\n").isOk
    check buf.getLine(2) == "  ( */"
    check buf.enterIndent(2, buf.getLine(2).len) == (0, -1, 0)
    check buf.enterIndent(3, buf.getLine(3).len) == (1, -1, 0)

  test "a line in a nested comment is read from where the comment opens":
    # Restarting at line 2 would take the depth the comment ended with, and
    # read `]#` as its end.
    check enterAt(langNim, "#[ a\n  #[ b\n  c ]# d (‸\n]#") == (0, -1)
    check enterAt(langRust, "/* a\n  /* b\n  c */ d (‸\n*/") == (0, -1)

  test "a line under another backend's cache is read from the top":
    let buf = highlighted(langPython, "\"\"\"\n  see foo(\n\"\"\"")
    buf.incrementalHighlight.lineStates = initLineStateCache(
      [TokenizerState(backend: hbMatter), TokenizerState(backend: hbMatter)]
    )
    check buf.enterIndent(1, buf.getLine(1).len) == (0, -1, 0)

  test "far down under another backend's cache, a line is read on its own":
    var lines = newSeq[string](2500)
    lines[^1] = "foo("
    let buf = highlighted(langC, lines.join("\n"))
    var states = newSeq[TokenizerState](2500)
    for s in states.mitems:
      s.backend = hbMatter
    buf.incrementalHighlight.lineStates = initLineStateCache(states)
    check buf.enterIndent(2499, 4) == (1, -1, 0)

  test "far from a known state, a line is read on its own":
    var lines = newSeq[string](2500)
    lines[^1] = "foo("
    let buf = newBufferIn(langC, lines.join("\n"))
    check buf.enterIndent(2499, 4) == (1, -1, 0)
    # Not knowing it is in a comment, it reads as code.
    lines[2000] = "/*"
    let commented = newBufferIn(langC, lines.join("\n"))
    check commented.enterIndent(2499, 4) == (1, -1, 0)
    commented.updateHighlight()
    check commented.enterIndent(2499, 4) == (0, -1, 0)

  test "deep in a long comment, a split is in it as far up as lines are read":
    var lines = newSeq[string](1600)
    lines[0] = "#["
    lines[1500] = "  if a:"
    lines[1599] = "]#"
    let buf = highlighted(langNim, lines.join("\n"))
    check buf.resumePoint(1500, 1000).get.line == 1500
    check buf.enterIndent(1500, 7) == (0, -1, 0)

  test "deep in a long comment, Enter between brackets stays":
    # Every check reads the line from the same known state.
    for (language, open) in [(langLua, "--[["), (langNim, "#["), (langC, "/*")]:
      var lines = newSeq[string](1600)
      lines[0] = open
      lines[1500] = "x = {}"
      let buf = highlighted(language, lines.join("\n"))
      check buf.resumePoint(1500, 1000).get.line == 1500
      check buf.enterIndent(1500, 5) == (0, -1, 0)

  test "an edit far above, not caught up with yet, is not read through":
    # As a macro edits and opens a line before the next frame.
    var lines = newSeq[string](2100)
    lines[2090] = "int f() {"
    let buf = highlighted(langC, lines.join("\n"))
    check buf.insertText(BufferPosition(line: 10, column: 0), "/*").isOk
    check buf.enterIndent(2090, 9) == (1, -1, 0)

  test "under a long comment far above, reading starts inside it":
    # Read as code from inside the comment, its `{` would be the opener.
    var lines = newSeq[string](2700)
    lines[0] = "/*"
    lines[1700] = "  {"
    lines[2000] = "*/"
    lines[2500] = "int f() {"
    lines[2550] = "}"
    lines[2600] = "}"
    let buf = highlighted(langC, lines.join("\n"))
    check buf.resumePoint(1600, 1000).get.line == 1600
    check buf.closerAlignment(2550, 0) == (0, 2500)
    check buf.closerAlignment(2600, 0).line == -1

  test "under a long comment far above, Lua's words in it are not read":
    var lines = newSeq[string](2700)
    lines[0] = "--[["
    lines[1700] = "function g()"
    lines[2000] = "]]"
    lines[2500] = "if a then"
    lines[2550] = "end"
    lines[2600] = "end"
    let buf = highlighted(langLua, lines.join("\n"))
    check buf.resumePoint(1600, 1000).get.line == 1600
    check buf.leadingWordAlignLine(2550) == 2500
    check buf.leadingWordAlignLine(2600) == -1
    check buf.enterIndent(2600, 3) == (0, -1, 0)

  test "reading from inside a long Lua comment, its first line is in it too":
    var lines = newSeq[string](1603)
    lines[0] = "x = 1"
    lines[1] = "--[["
    for l in 2 .. 1601:
      lines[l] = "      text"
    lines[1602] = "]]"
    let buf = highlighted(langLua, lines.join("\n"))
    check buf.enterIndent(1602, 2) == (0, -1, 0)

  test "far below the last parsed row, a Lua block's opener is not looked for":
    var lines = newSeq[string](3000)
    lines[2000] = "if a then"
    lines[2999] = "end"
    let buf = newBufferIn(langLua, lines.join("\n"))
    check buf.leadingWordAlignLine(2999) == -1
    buf.updateHighlight()
    check buf.leadingWordAlignLine(2999) == 2000

  test "far below the last parsed row, a closer's opener is not looked for":
    var lines = newSeq[string](3000)
    lines[2000] = "  if (x) {"
    lines[2999] = "    }"
    let buf = newBufferIn(langC, lines.join("\n"))
    check buf.closerAlignment(2999, 4).line == -1
    buf.updateHighlight()
    check buf.closerAlignment(2999, 4) == (0, 2000)

  test "far below the last parsed row, a shell block's opener is not looked for":
    var lines = newSeq[string](3000)
    lines[2000] = "if x; then"
    lines[2999] = "fi"
    let buf = newBufferIn(langBash, lines.join("\n"))
    check buf.leadingWordAlignLine(2999) == -1
    buf.updateHighlight()
    check buf.leadingWordAlignLine(2999) == 2000

  test "rows the initial load has not reached are not known states":
    var lines = newSeq[string](3000)
    let buf = newBufferIn(langC, lines.join("\n"))
    buf.updateHighlight(budgetLines = 1000)
    check buf.incrementalHighlight.settled == 1000
    # As states left from before a write are.
    buf.incrementalHighlight.lineStates.setLen(3000)
    check buf.resumePoint(2500, 1000).isNone
    check buf.resumePoint(1200, 1000).get.line <= 1000

suite "smart_indent - lines past synmaxcol":
  test "nothing past the cap is code, wherever reading starts":
    let buf = newBufferIn(langC, "int f() {\n" & "x".repeat(40) & " g(\n  )")
    check buf.closerAlignment(2, 2) == (0, 1)
    for highlighted in [false, true]:
      checkpoint $highlighted
      buf.setMaxHighlightLineLength(20)
      if highlighted:
        buf.updateHighlight()
      check buf.closerAlignment(2, 2).line == -1

  test "a comment opened past the cap is open below it":
    # The highlight and the search for an opener, which starts above the long
    # line, both read `  g(` as a comment.
    let buf = newBufferIn(langC, "int f() {\n" & "x".repeat(40) & " /*\n  g(\n  )")
    let uncut = buf.closerAlignment(3, 2)
    check uncut.line == -1
    for highlighted in [false, true]:
      checkpoint $highlighted
      buf.setMaxHighlightLineLength(20)
      if highlighted:
        buf.updateHighlight()
      check buf.closerAlignment(3, 2) == uncut

  test "a string or comment the cap leaves open ends with its line":
    let long = "x".repeat(40)
    for line in ["  a = `" & long & "`;", "  /* " & long & " */", "  a(" & long & ");"]:
      for highlighted in [false, true]:
        checkpoint line & " " & $highlighted
        let buf = newBufferIn(langJavaScript, "f(() => {\n" & line & "\n  g(\n  )")
        buf.setMaxHighlightLineLength(10)
        if highlighted:
          buf.updateHighlight()
        check buf.closerAlignment(3, 2) == (0, 2)

  test "one open above a cut line still is below it":
    let buf = newBufferIn(langJavaScript, "a = `\n" & "x".repeat(40) & "\n  g(\n  )")
    let uncut = buf.closerAlignment(3, 2)
    check uncut != (0, 2)
    buf.setMaxHighlightLineLength(10)
    check buf.closerAlignment(3, 2) == uncut

  test "a string continued into a cut line is no code there":
    let text = "f(\nchar *s = \"ab\\\n(" & "a".repeat(40) & "\";\n)"
    for highlighted in [false, true]:
      checkpoint $highlighted
      let buf = newBufferIn(langC, text)
      buf.setMaxHighlightLineLength(20)
      if highlighted:
        buf.updateHighlight()
      check buf.closerAlignment(3, 0) == (0, 0)

  test "below a cut line, a shell string is open as without the cap":
    # The cap falls inside the string, right past an expansion and before the
    # string, which what is open there (`$(`) has the line read for.
    let long = "a".repeat(30)
    for (line, below, cap) in [
      ("P=\"aaa${b}" & long & "\"", "if ls; then\n  x\nfi", 5),
      ("P=\"aaa${b}" & long & "\"", "if ls; then\n  x\nfi", 10),
      ("P=$(" & long & " \"" & long, "if ls; then\")\n  x\nfi", 10),
    ]:
      for highlighted in [false, true]:
        checkpoint line & " " & $cap & " " & $highlighted
        let
          buf = newBufferIn(langBash, line & "\n" & below)
          uncut = buf.leadingWordAlignLine(3)
        check uncut == (if line[2] == '$': -1 else: 1)
        buf.setMaxHighlightLineLength(cap)
        if highlighted:
          buf.updateHighlight()
        check buf.leadingWordAlignLine(3) == uncut

  test "below a line too long to read, its tag is closed as in the highlight":
    let
      data = "a".repeat(300_000)
      buf =
        newBufferIn(langJsx, "if (a)\n  x = <img src=\"" & data & "\" />\n  if (b)\n")
    for highlighted in [false, true]:
      checkpoint $highlighted
      buf.setMaxHighlightLineLength(3000)
      if highlighted:
        buf.updateHighlight()
      let indent = buf.enterIndent(2, 8)
      check (indent.steps, indent.alignTo) == (1, -1)

  test "below a cut line, a JSX attribute value is open as without the cap":
    let buf = newBufferIn(langJsx, "x = <a b=\"" & "c".repeat(30) & "\n(a)\">b</a>")
    for cap in [0, 10, 15]:
      checkpoint $cap
      buf.setMaxHighlightLineLength(cap)
      let read = buf.tokenLines(1, 1)
      check read.lines[1 - read.first].inString

suite "smart_indent - Nim keywords after a comment closed on the line":
  test "a block comment closed on the line does not stop the keyword indent":
    check indentStep("proc foo() = #[ note ]#", langNim) == 1
    check indentStep("var #[ x ]#", langNim) == 1

  test "a long string or comment left open does":
    check indentStep("let s = \"\"\"abc", langNim) == 0
    check indentStep("proc foo() = #[ note", langNim) == 0

suite "smartIndent: cached line states":
  test "a long comment above is known":
    # Read from a state cached above, the line is inside the comment, so its
    # `{` opens nothing; read on its own it would.
    var lines: seq[string]
    for i in 0 .. 1999:
      lines.add "x;"
    lines.add "/*"
    for i in 2001 .. 2499:
      lines.add " * x"
    lines.add " * foo {"
    let buf = newBufferIn(langC, lines.join("\n"))
    buf.updateHighlight()
    check buf.enterIndent(lines.high, lines[^1].len).steps == 0
