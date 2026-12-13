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

## Shared shell/fish/zsh tokenizer tests. The three modes wrap the same
## `shellLikeNextToken` engine, so behavior common to them is asserted here
## once per public wrapper. The per-language files keep only mode-specific
## cases.

import std/unittest

import ../src/moepkg/syntax/[tokenizer, syntax_shell, syntax_fish, syntax_zsh]
import syntax_tokenizer_test_helper

let
  shellMode =
    SyntaxMode(name: "shell", nextToken: shellNextToken, keywords: @shellKeywords)
  fishMode = SyntaxMode(name: "fish", nextToken: fishNextToken, keywords: @fishKeywords)
  zshMode = SyntaxMode(name: "zsh", nextToken: zshNextToken, keywords: @zshKeywords)

const
  shellKeywordCases = [
    token("if", gtKeyword, 2),
    token("then", gtKeyword, 4, modes = @["shell", "zsh"]),
    token("else", gtKeyword, 4, modes = @["shell", "fish"]),
    token("fi", gtKeyword, 2, modes = @["shell", "zsh"]),
    token("case", gtKeyword, 4),
    token("esac", gtKeyword, 4, modes = @["shell", "zsh"]),
    token("for", gtKeyword, 3),
    token("while", gtKeyword, 5),
    token("do", gtKeyword, 2, modes = @["shell", "zsh"]),
    token("done", gtKeyword, 4, modes = @["shell", "zsh"]),
    token("function", gtKeyword, 8),
    token("echo", gtKeyword, 4),
    token("return", gtKeyword, 6),
    token("exit", gtKeyword, 4),
    token("source", gtKeyword, 6),
    token("cd", gtKeyword, 2, modes = @["shell", "fish"]),
    token("[", gtKeyword, 1, modes = @["shell", "zsh"]),
    token("]", gtKeyword, 1, modes = @["shell", "zsh"]),
    token("{", gtKeyword, 1, modes = @["shell", "zsh"]),
    token("}", gtKeyword, 1, modes = @["shell", "zsh"]),
    token("set", gtKeyword, 3, modes = @["fish", "zsh"]),
    token("true", gtKeyword, 4, modes = @["fish", "zsh"]),
    token("false", gtKeyword, 5, modes = @["fish", "zsh"]),
  ]

  shellIdentifierCases = [
    token("myVar", gtIdentifier, 5, modes = @["shell", "fish"]),
    token("my_var", gtIdentifier, 6),
    token("var123", gtIdentifier, 6),
    token("_private", gtIdentifier, 8),
    token("MY_VAR", gtIdentifier, 6, modes = @["shell", "fish"]),
    token("変数", gtIdentifier, modes = @["shell", "fish"]),
  ]

  shellNumberCases = [
    token("0xFF", gtHexNumber, 4),
    token("0b1010", gtBinNumber, 6),
    token("0755", gtOctNumber, 4),
    token("3.14", gtFloatNumber, 4),
  ]

  shellStringCases = [
    token("\"hello\"", gtStringLit, 7),
    token("'hello'", gtStringLit, 7),
    token("\"\"", gtStringLit, 2),
    token("''", gtStringLit, 2),
    token("\"hello world\"", gtStringLit, 13),
  ]

  shellCommentCases =
    [token("# this is a comment", gtComment, 19), token("#", gtComment, 1)]

  shellOperatorCases = [
    token("+", gtOperator, 1, modes = @["fish"]),
    token("*", gtOperator, 1, modes = @["fish"]),
    # Bash and Zsh read them as part of a word outside arithmetic.
    token("+", gtNone, 1, modes = @["shell", "zsh"]),
    token("*", gtNone, 1, modes = @["shell", "zsh"]),
    token("=", gtOperator, 1),
    token("<", gtOperator, 1),
    token(">", gtOperator, 1),
    token("&", gtOperator, 1),
    token("|", gtOperator, 1),
    token("!", gtOperator, 1, modes = @["shell", "fish"]),
    token("$", gtOperator, 1),
    token("\\", gtOperator, 1, modes = @["shell", "fish"]),
  ]

  shellPunctuationCases = [
    token("(", gtPunctuation, 1),
    token(")", gtPunctuation, 1),
    token(",", gtPunctuation, 1, modes = @["shell", "fish"]),
    token(";", gtPunctuation, 1),
  ]

  shellWhitespaceCases = [
    token("a b", gtWhitespace, 1, skip = 1),
    token("a    b", gtWhitespace, 4, skip = 1),
    token("a\tb", gtWhitespace, 1, skip = 1),
    token("a\nb", gtWhitespace, 1, skip = 1),
    token("a \t\n b", gtWhitespace, 4, skip = 1),
    token("", gtEof),
    token("x", gtEof, skip = 1),
  ]

  shellEdgeCases = [
    token("\"unterminated", gtStringLit),
    token("'unterminated", gtStringLit),
    token("\"test\nnext", gtStringLit),
    token("\"test\rnext", gtStringLit),
    token(">>", gtOperator, 2),
  ]

suite "syntax_shelllike - shared tokenizer":
  for mode in [shellMode, fishMode, zshMode]:
    test "keywords [" & mode.name & "]":
      mode.checkCases(shellKeywordCases, [shellMode, fishMode, zshMode])

    test "identifiers [" & mode.name & "]":
      mode.checkCases(shellIdentifierCases, [shellMode, fishMode, zshMode])

    test "operators [" & mode.name & "]":
      mode.checkCases(shellOperatorCases, [shellMode, fishMode, zshMode])

    test "punctuation [" & mode.name & "]":
      mode.checkCases(shellPunctuationCases, [shellMode, fishMode, zshMode])

    test "strings [" & mode.name & "]":
      mode.checkCases(shellStringCases, [shellMode, fishMode, zshMode])

  for mode in [shellMode, zshMode]:
    test "numbers [" & mode.name & "]":
      mode.checkCases(shellNumberCases, [shellMode, zshMode])

  for mode in [shellMode, fishMode]:
    test "comments [" & mode.name & "]":
      mode.checkCases(shellCommentCases, [shellMode, fishMode])

    test "whitespace and EOF [" & mode.name & "]":
      mode.checkCases(shellWhitespaceCases, [shellMode, fishMode])

    test "edge cases [" & mode.name & "]":
      mode.checkCases(shellEdgeCases, [shellMode, fishMode])

suite "syntax_shelllike - shared keyword tables":
  for mode in [shellMode, zshMode]:
    test "keyword table contains bracket keywords [" & mode.name & "]":
      for word in ["[", "]", "{", "}"]:
        check word in mode.keywords

  for mode in [fishMode, zshMode]:
    test "keyword table contains boolean values [" & mode.name & "]":
      for word in ["true", "false"]:
        check word in mode.keywords

suite "syntax_shelllike - shared complete code":
  for mode in [shellMode, fishMode]:
    test "command with comment [" & mode.name & "]":
      let kinds = mode.tokenKinds("echo hello # this is a comment")
      check gtKeyword in kinds
      check gtIdentifier in kinds
      check gtComment in kinds

    test "pipeline [" & mode.name & "]":
      let kinds = mode.tokenKinds("ls | grep foo")
      check gtIdentifier in kinds
      check gtOperator in kinds

    test "redirection [" & mode.name & "]":
      let kinds = mode.tokenKinds("echo hello > file.txt")
      check gtKeyword in kinds
      check gtIdentifier in kinds
      check gtOperator in kinds

    test "comment after code [" & mode.name & "]":
      var g: GeneralTokenizer
      g.initGeneralTokenizer("x # comment")
      mode.nextToken(g)
      check g.kind == gtIdentifier
      mode.nextToken(g)
      check g.kind == gtWhitespace
      mode.nextToken(g)
      check g.kind == gtComment
