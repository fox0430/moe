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

import std/unittest

import ../src/moepkg/syntax/[tokenizer, syntax_c]

suite "syntax_c - cKeywords constant":
  test "cKeywords contains type modifier keywords":
    check "const" in cKeywords
    check "volatile" in cKeywords
    check "restrict" in cKeywords
    check "inline" in cKeywords

  test "cKeywords contains C99 keywords":
    check "_Bool" in cKeywords
    check "_Complex" in cKeywords
    check "_Imaginary" in cKeywords

suite "syntax_c - cNextToken keywords":
  test "int keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("int")
    g.cNextToken()
    check g.kind == gtKeyword
    check g.length == 3

  test "void keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("void")
    g.cNextToken()
    check g.kind == gtKeyword
    check g.length == 4

  test "struct keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("struct")
    g.cNextToken()
    check g.kind == gtKeyword
    check g.length == 6

  test "if keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("if")
    g.cNextToken()
    check g.kind == gtKeyword
    check g.length == 2

  test "for keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("for")
    g.cNextToken()
    check g.kind == gtKeyword
    check g.length == 3

  test "while keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("while")
    g.cNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "return keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("return")
    g.cNextToken()
    check g.kind == gtKeyword
    check g.length == 6

  test "sizeof keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("sizeof")
    g.cNextToken()
    check g.kind == gtKeyword
    check g.length == 6

suite "syntax_c - cNextToken decimal numbers":
  test "large number":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1234567890")
    g.cNextToken()
    check g.kind == gtDecNumber
    check g.length == 10

suite "syntax_c - cNextToken hex numbers":
  test "hex number capital X":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0XAB")
    g.cNextToken()
    check g.kind == gtHexNumber
    check g.length == 4

suite "syntax_c - cNextToken binary numbers":
  test "binary number lowercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0b1010")
    g.cNextToken()
    check g.kind == gtBinNumber
    check g.length == 6

  test "binary number uppercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0B1111")
    g.cNextToken()
    check g.kind == gtBinNumber
    check g.length == 6

suite "syntax_c - cNextToken octal numbers":
  test "octal number":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0755")
    g.cNextToken()
    check g.kind == gtOctNumber
    check g.length == 4

suite "syntax_c - cNextToken float numbers":
  test "float with negative exponent":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1e-5")
    g.cNextToken()
    check g.kind == gtFloatNumber
    check g.length == 4

  test "full float":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("3.14159e+2")
    g.cNextToken()
    check g.kind == gtFloatNumber
    check g.length == 10

suite "syntax_c - cNextToken string literals":
  test "string with spaces":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello world\"")
    g.cNextToken()
    check g.kind == gtStringLit
    check g.length == 13

suite "syntax_c - cNextToken character literals":
  test "hex escaped char":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("'\\x41'")
    g.cNextToken()
    check g.kind == gtCharLit
    check g.length == 6

suite "syntax_c - cNextToken comments":
  test "empty line comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("//")
    g.cNextToken()
    check g.kind == gtComment
    check g.length == 2

  test "multiline block comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* line1\nline2 */")
    g.cNextToken()
    check g.kind == gtLongComment

suite "syntax_c - cNextToken preprocessor":
  test "ifdef directive":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#ifdef")
    g.cNextToken()
    check g.kind == gtPreprocessor
    check g.length == 6

  test "endif directive":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#endif")
    g.cNextToken()
    check g.kind == gtPreprocessor
    check g.length == 6

  test "pragma directive":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#pragma")
    g.cNextToken()
    check g.kind == gtPreprocessor
    check g.length == 7

suite "syntax_c - cNextToken operators":
  test "minus operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("-")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "multiply operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("*")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "division alone is operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/ x")
    g.cNextToken()
    check g.kind == gtOperator

  test "equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "comparison operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("==")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "ampersand operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("&")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "pipe operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("|")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 1

suite "syntax_c - cNextToken punctuation":
  test "open bracket":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("[")
    g.cNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "close bracket":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("]")
    g.cNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "comma":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(",")
    g.cNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

suite "syntax_c - cNextToken whitespace":
  test "multiple spaces":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a    b")
    g.cNextToken() # 'a'
    g.cNextToken() # '    '
    check g.kind == gtWhitespace
    check g.length == 4

  test "newline":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a\nb")
    g.cNextToken() # 'a'
    g.cNextToken() # '\n'
    check g.kind == gtWhitespace
    check g.length == 1

suite "syntax_c - cNextToken escape sequences":
  test "escape in string literal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello\\nworld\"")
    g.cNextToken()
    check g.kind == gtStringLit
    check g.state == gtStringLit

    g.cNextToken()
    check g.kind == gtEscapeSequence

  test "hex escape in string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"\\xFF\"")
    g.cNextToken()
    check g.state == gtStringLit

    g.cNextToken()
    check g.kind == gtEscapeSequence

suite "syntax_c - cNextToken complete code":
  test "simple function":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("int main() { return 0; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # int, return
    check gtIdentifier in tokens # main
    check gtPunctuation in tokens # (, ), {, }, ;
    check gtDecNumber in tokens # 0

  test "variable declaration":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("int x = 10;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # int
    check gtIdentifier in tokens # x
    check gtOperator in tokens # =
    check gtDecNumber in tokens # 10
    check gtPunctuation in tokens # ;

  test "preprocessor with include":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#include <stdio.h>")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtPreprocessor in tokens # #include

  test "for loop":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("for (int i = 0; i < 10; i++)")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # for, int
    check gtIdentifier in tokens # i
    check gtDecNumber in tokens # 0, 10
    check gtOperator in tokens # =, <, ++

suite "syntax_c - cNextToken edge cases":
  test "string terminated by carriage return":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello\rworld\"")
    g.cNextToken()
    check g.kind == gtStringLit
    check g.length == 6

  test "identifier with high bytes":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("café")
    g.cNextToken()
    check g.kind == gtIdentifier

suite "syntax_c - cNextToken number suffixes":
  test "integer with u suffix":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("123u")
    g.cNextToken()
    check g.kind == gtDecNumber
    check g.length == 4

  test "binary with suffix":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0b1010L")
    g.cNextToken()
    check g.kind == gtBinNumber
    check g.length == 7

  test "octal with suffix":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0755u")
    g.cNextToken()
    check g.kind == gtOctNumber
    check g.length == 5

  test "float with L suffix":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("3.14L")
    g.cNextToken()
    check g.kind == gtFloatNumber
    check g.length == 5

suite "syntax_c - cNextToken string continuation":
  test "hex escape sequence":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"\\x41\"")

    g.cNextToken() # empty string before escape
    check g.state == gtStringLit

    g.cNextToken() # \x41
    check g.kind == gtEscapeSequence
    check g.length == 4

  test "numeric escape sequence":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"\\123\"")

    g.cNextToken()
    check g.state == gtStringLit

    g.cNextToken()
    check g.kind == gtEscapeSequence

  test "escape at end of input":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"test\\")

    g.cNextToken()
    check g.state == gtStringLit

    g.cNextToken()
    check g.kind == gtEscapeSequence
    check g.state == gtNone

  test "string continuation resumed on empty line emits EOF":
    # A backslash continued a string onto a line that turns out to be empty.
    # Resuming in `gtStringLit` must not emit a zero-length string token (which
    # used to trip the empty-token assertion); it should just report EOF and
    # drop the stale state. Regression for the C tokenizer crash.
    var g: GeneralTokenizer
    g.initGeneralTokenizer("")
    g.state = gtStringLit

    g.cNextToken()
    check g.kind == gtEof
    check g.state == gtNone

  test "string continuation resumed at newline does not produce empty token":
    # The full-reparse path joins lines with '\n', so a resumed string state
    # can meet a leading newline (an empty continuation line). The newline must
    # tokenize as whitespace, not a zero-length string token.
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\nx")
    g.state = gtStringLit

    g.cNextToken()
    check g.kind == gtWhitespace
    check g.length == 1
    check g.state == gtNone

    g.cNextToken()
    check g.kind == gtIdentifier

suite "syntax_c - cNextToken colon handling":
  test "colon in ternary operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a ? b : c")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtPunctuation in tokens # :
    check gtOperator in tokens # ?

suite "syntax_c - cNextToken additional edge cases":
  test "block comment with nested slash":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* a / b */")
    g.cNextToken()
    check g.kind == gtLongComment
    check g.length == 11

  test "preprocessor with tab":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#\tdefine")
    g.cNextToken()
    check g.kind == gtPreprocessor
    check g.length == 8

suite "syntax_c - cNextToken compound operators":
  test "minus equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("-=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "multiply equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("*=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "divide equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "modulo equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("%=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "left shift equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<<=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 3

  test "right shift equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(">>=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 3

  test "bitwise and equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("&=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "bitwise or equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("|=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "bitwise xor equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("^=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "not equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("!=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "less than or equal operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "greater than or equal operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(">=")
    g.cNextToken()
    check g.kind == gtOperator
    check g.length == 2

suite "syntax_c - cNextToken float edge cases":
  test "float starting with dot":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(".5")
    g.cNextToken()
    # Dot is punctuation, 5 is separate number
    check g.kind == gtPunctuation
    check g.length == 1

  test "float with negative exponent":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("5e-3")
    g.cNextToken()
    check g.kind == gtFloatNumber
    check g.length == 4

  test "float with positive exponent":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("5e+3")
    g.cNextToken()
    check g.kind == gtFloatNumber
    check g.length == 4

  test "full float with suffix":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("3.14159f")
    g.cNextToken()
    check g.kind == gtFloatNumber
    check g.length == 8

  test "float exponent with suffix":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1e10L")
    g.cNextToken()
    check g.kind == gtFloatNumber
    check g.length == 5

suite "syntax_c - cNextToken special cases":
  test "division vs comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a / b")

    g.cNextToken() # a
    check g.kind == gtIdentifier

    g.cNextToken() # space
    check g.kind == gtWhitespace

    g.cNextToken() # /
    check g.kind == gtOperator
    check g.length == 1

  test "star vs pointer vs multiply":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("int *p = a * b")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # int
    check gtOperator in tokens # *, =
    check gtIdentifier in tokens # p, a, b

  test "hash not preprocessor when no flag":
    # This test is not applicable since C always has hasPreprocessor
    # But we test the preprocessor directive parsing
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#pragma once")
    g.cNextToken()
    check g.kind == gtPreprocessor

  test "multiline block comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* line1\nline2\nline3 */")
    g.cNextToken()
    check g.kind == gtLongComment

  test "comment after code":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x = 1; // comment")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # x
    check gtOperator in tokens # =
    check gtDecNumber in tokens # 1
    check gtPunctuation in tokens # ;
    check gtComment in tokens # // comment

suite "syntax_c - cNextToken doc comments":
  test "multiline doc block comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/**\n * @param x\n */")
    g.cNextToken()
    check g.kind == gtDocLongComment

suite "syntax_c - carried over states":
  test "a raw string state resumes as code without raw strings":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x)\"")
    g.state = gtLongStringLit
    g.cNextToken()
    check g.kind == gtIdentifier
    check g.length == 1
