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

## Shared JSON/JSONC tokenizer tests. JSONC is JSON plus comments and both
## modes wrap `jsonLikeNextToken`, so behavior common to them is asserted here
## once per public wrapper. The per-language files keep only mode-specific
## cases.

import std/unittest

import ../src/moepkg/syntax/[tokenizer, syntax_json, syntax_jsonc]
import syntax_tokenizer_test_helper

let
  jsonMode = SyntaxMode(name: "json", nextToken: jsonNextToken)
  jsoncMode = SyntaxMode(name: "jsonc", nextToken: jsoncNextToken)
  jsonModes = [jsonMode, jsoncMode]

const
  jsonKeywordCases = [
    token("true", gtKeyword, 4),
    token("false", gtKeyword, 5),
    token("null", gtKeyword, 4),
  ]

  jsonStringCases = [token("\"hello\"", gtStringLit, 7)]

  jsonNumberCases = [token("123", gtDecNumber, 3), token("3.14", gtFloatNumber, 4)]

  jsonOperatorCases = [token(":", gtOperator, 1)]

  jsonPunctuationCases = [token("{", gtPunctuation, 1), token(",", gtPunctuation, 1)]

suite "syntax_json - shared tokenizer":
  for mode in jsonModes:
    test "keywords [" & mode.name & "]":
      mode.checkCases(jsonKeywordCases, jsonModes)

    test "strings [" & mode.name & "]":
      mode.checkCases(jsonStringCases, jsonModes)

    test "numbers [" & mode.name & "]":
      mode.checkCases(jsonNumberCases, jsonModes)

    test "operators [" & mode.name & "]":
      mode.checkCases(jsonOperatorCases, jsonModes)

    test "punctuation [" & mode.name & "]":
      mode.checkCases(jsonPunctuationCases, jsonModes)
