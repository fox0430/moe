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

## Shared C/C++/C# tokenizer tests. The three modes wrap the same
## `clikeNextToken` engine, so behavior common to them is asserted here once
## per public wrapper. The per-language files keep only mode-specific cases.

import std/unittest

import ../src/moepkg/syntax/[tokenizer, syntax_c, syntax_cpp, syntax_csharp]
import syntax_tokenizer_test_helper

let
  cMode = SyntaxMode(name: "c", nextToken: cNextToken, keywords: @cKeywords)
  cppMode = SyntaxMode(name: "cpp", nextToken: cppNextToken, keywords: @cppKeywords)
  csharpMode =
    SyntaxMode(name: "csharp", nextToken: csharpNextToken, keywords: @csharpKeywords)

const
  clikeKeywordCases = [
    token("class", gtKeyword, 5),
    token("public", gtKeyword, 6),
    token("private", gtKeyword, 7),
    token("protected", gtKeyword, 9),
    token("virtual", gtKeyword, 7),
  ]

  clikeIdentifierCases = [
    token("myVar", gtIdentifier, 5),
    token("my_var", gtIdentifier, 6),
    token("var123", gtIdentifier, 6),
    token("_private", gtIdentifier, 8),
  ]

  clikeNumberCases = [
    token("123", gtDecNumber, 3),
    token("0", gtDecNumber, 1),
    token("0xff", gtHexNumber, 4),
    token("0xFF", gtHexNumber, 4),
    token("3.14", gtFloatNumber, 4),
    token("1e10", gtFloatNumber, 4),
    token("123L", gtDecNumber, 4),
    token("123LL", gtDecNumber, 5, modes = @["c", "cpp"]),
    token("123UL", gtDecNumber, 5, modes = @["c", "csharp"]),
    token("0xFFu", gtHexNumber, 5),
    token("3.14f", gtFloatNumber, 5),
    token("5.", gtFloatNumber, 2),
    token("5e3", gtFloatNumber, 3),
  ]

  clikeStringCases = [token("\"hello\"", gtStringLit, 7), token("\"\"", gtStringLit, 2)]

  clikeCharacterCases = [token("'a'", gtCharLit, 3), token("'\\n'", gtCharLit, 4)]

  clikeCommentCases = [
    token("// this is a comment", gtComment, 20),
    token("/* comment */", gtLongComment, 13),
  ]

  clikeDocCommentCases = [
    token("/** doc */", gtDocLongComment),
    token("/* regular */", gtLongComment, modes = @["c", "cpp"]),
  ]

  clikePreprocessorCases = [
    token("#include", gtPreprocessor, 8, modes = @["c", "cpp"]),
    token("#define", gtPreprocessor, 7),
  ]

  clikeOperatorPunctuationCases = [
    token("+", gtOperator, 1),
    token("->", gtOperator, 2, modes = @["c", "cpp"]),
    token("++", gtOperator, 2),
    token("--", gtOperator, 2),
    token("+=", gtOperator, 2),
    token("<<", gtOperator, 2),
    token(">>", gtOperator, 2),
    token("&&", gtOperator, 2),
    token("||", gtOperator, 2),
    token("::", gtOperator, 2),
    token("(", gtPunctuation, 1),
    token(")", gtPunctuation, 1),
    token("{", gtPunctuation, 1),
    token("}", gtPunctuation, 1),
    token(";", gtPunctuation, 1),
    token(":", gtPunctuation, 1, modes = @["c", "csharp"]),
  ]

  clikeBooleanCases = [token("true", gtBoolean, 4), token("false", gtBoolean, 5)]

  clikeWhitespaceCases = [
    token("a b", gtWhitespace, 1, skip = 1),
    token("a\tb", gtWhitespace, 1, skip = 1),
    token("", gtEof),
    token("x", gtEof, skip = 1),
  ]

  clikeEdgeCases = [
    token("/* unterminated", gtLongComment, 15),
    token("\"unterminated", gtStringLit),
    token("'x", gtCharLit),
    token("\"hello\nworld\"", gtStringLit, 6),
    token("変数", gtIdentifier),
  ]

  clikeAdditionalEdgeCases = [
    token("/**/", gtLongComment, 4),
    token("/****/", gtDocLongComment, 6),
    token("#  include", gtPreprocessor, 10, modes = @["c", "cpp"]),
  ]

suite "syntax_clike - shared tokenizer":
  for mode in [cMode, cppMode, csharpMode]:
    test "identifiers [" & mode.name & "]":
      mode.checkCases(clikeIdentifierCases, [cMode, cppMode, csharpMode])

    test "numbers [" & mode.name & "]":
      mode.checkCases(clikeNumberCases, [cMode, cppMode, csharpMode])

    test "strings [" & mode.name & "]":
      mode.checkCases(clikeStringCases, [cMode, cppMode, csharpMode])

    test "character literals [" & mode.name & "]":
      mode.checkCases(clikeCharacterCases, [cMode, cppMode, csharpMode])

    test "comments [" & mode.name & "]":
      mode.checkCases(clikeCommentCases, [cMode, cppMode, csharpMode])

    test "doc comments [" & mode.name & "]":
      mode.checkCases(clikeDocCommentCases, [cMode, cppMode, csharpMode])

    test "preprocessor [" & mode.name & "]":
      mode.checkCases(clikePreprocessorCases, [cMode, cppMode, csharpMode])

    test "operators and punctuation [" & mode.name & "]":
      mode.checkCases(clikeOperatorPunctuationCases, [cMode, cppMode, csharpMode])

    test "whitespace and EOF [" & mode.name & "]":
      mode.checkCases(clikeWhitespaceCases, [cMode, cppMode, csharpMode])

    test "edge cases [" & mode.name & "]":
      mode.checkCases(clikeEdgeCases, [cMode, cppMode, csharpMode])

    test "additional edge cases [" & mode.name & "]":
      mode.checkCases(clikeAdditionalEdgeCases, [cMode, cppMode, csharpMode])

  for mode in [cppMode, csharpMode]:
    test "keywords [" & mode.name & "]":
      mode.checkCases(clikeKeywordCases, [cppMode, csharpMode])

  for mode in [cMode, cppMode]:
    test "boolean literals [" & mode.name & "]":
      mode.checkCases(clikeBooleanCases, [cMode, cppMode])

suite "syntax_clike - shared keyword tables":
  for mode in [cMode, cppMode]:
    test "keyword table contains shared C keywords [" & mode.name & "]":
      for word in [
        "char", "int", "short", "long", "float", "double", "void", "signed", "unsigned",
        "auto", "static", "extern", "register", "typedef", "if", "else", "switch",
        "case", "default", "for", "while", "do", "break", "continue", "return", "goto",
        "struct", "union", "enum", "sizeof",
      ]:
        check word in mode.keywords

  for mode in [cMode, cppMode, csharpMode]:
    test "keyword table is sorted for binary search [" & mode.name & "]":
      checkStrictlySorted(mode.keywords)

suite "syntax_clike - shared string continuation":
  for mode in [cMode, cppMode, csharpMode]:
    test "string with escape triggers state change [" & mode.name & "]":
      var g: GeneralTokenizer
      g.initGeneralTokenizer("\"hello\\nworld\"")
      mode.nextToken(g)
      check g.kind == gtStringLit
      check g.state == gtStringLit

    test "multiple escapes in string [" & mode.name & "]":
      let kinds = mode.tokenKinds("\"a\\nb\\tc\"")
      check gtStringLit in kinds
      check gtEscapeSequence in kinds

    test "escape sequence continuation [" & mode.name & "]":
      var g: GeneralTokenizer
      g.initGeneralTokenizer("\"hello\\nworld\"")
      mode.nextToken(g)
      check g.kind == gtStringLit
      check g.state == gtStringLit
      mode.nextToken(g)
      check g.kind == gtEscapeSequence
      mode.nextToken(g)
      check g.kind == gtStringLit
      check g.state == gtNone
