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

## Shared JavaScript/TypeScript tokenizer tests. Both modes wrap the same
## `jsLikeNextToken` engine, so behavior common to them is asserted here once
## per public wrapper. The per-language files keep only mode-specific cases.

import std/[sequtils, unittest]

import ../src/moepkg/syntax/[tokenizer, syntax_javascript, syntax_typescript]
from ../src/moepkg/syntax/syntax_jslike {.all.} import keywordTypes
import ../src/moepkg/highlight
import syntax_tokenizer_test_helper

let
  javascriptMode = SyntaxMode(
    name: "javascript",
    nextToken: javaScriptNextToken,
    keywords: @javaScriptkeywords,
    booleans: @javaScriptBooleans,
    builtins: @javaScriptBuiltins,
    builtinTypes: @javaScriptBuiltinTypes,
    specialVars: @javaScriptSpecialVars,
  )
  typescriptMode = SyntaxMode(
    name: "typescript",
    nextToken: typescriptNextToken,
    keywords: @typescriptKeywords,
    booleans: @typescriptBooleans,
    builtins: @typescriptBuiltins,
    builtinTypes: @typescriptBuiltinTypes,
    specialVars: @typescriptSpecialVars,
  )
  tsxMode = SyntaxMode(
    name: "tsx",
    nextToken: tsxNextToken,
    keywords: @typescriptKeywords,
    booleans: @typescriptBooleans,
    builtins: @typescriptBuiltins,
    builtinTypes: @typescriptBuiltinTypes,
    specialVars: @typescriptSpecialVars,
  )
  jsLikeModes = [javascriptMode, typescriptMode, tsxMode]

const
  jsLikeKeywordCases = [
    token("var", gtKeyword, 3),
    token("let", gtKeyword, 3),
    token("const", gtKeyword, 5),
    token("function", gtKeyword, 8),
    token("class", gtKeyword, 5),
    token("return", gtKeyword, 6),
    token("async", gtKeyword, 5),
    token("await", gtKeyword, 5),
    token("true", gtBoolean, 4),
    token("false", gtBoolean, 5),
    token("null", gtBoolean, 4),
  ]

  jsLikeIdentifierCases = [
    token("myVar", gtIdentifier, 5),
    token("my_var", gtIdentifier, 6),
    token("var123", gtIdentifier, 6),
    token("_private", gtIdentifier, 8),
    token("myVariableName", gtIdentifier, 14),
  ]

  jsLikeNumberCases = [
    token("123", gtDecNumber, 3),
    token("0", gtDecNumber, 1),
    token("1234567890", gtDecNumber, 10),
    token("123n", gtDecNumber, 4),
    token("0xff", gtHexNumber, 4),
    token("0xFF", gtHexNumber, 4),
    token("0XAB", gtHexNumber, 4),
    token("0xFFn", gtHexNumber, 5),
    token("0b1010", gtBinNumber, 6),
    token("0B1111", gtBinNumber, 6),
    token("0o755", gtOctNumber, 5),
    token("0O777", gtOctNumber, 5),
    token("0755", gtOctNumber, 4),
    token("3.14", gtFloatNumber, 4),
    token("1e10", gtFloatNumber, 4),
    token("1e-5", gtFloatNumber, 4),
    token("1e+5", gtFloatNumber, 4),
    token("3.14159e+2", gtFloatNumber, 10),
  ]

  jsLikeStringCases = [
    token("\"hello\"", gtStringLit, 7),
    token("'hello'", gtStringLit, 7),
    token("\"\"", gtStringLit, 2),
    token("''", gtStringLit, 2),
    token("\"hello world\"", gtStringLit, 13),
    token("\"hello\\nworld\"", gtStringLit),
    token("'hello\\nworld'", gtStringLit),
    token("\"test\\\"more\"", gtStringLit),
  ]

  jsLikeTemplateLiteralCases = [
    token("`hello`", gtLongStringLit, 7),
    token("``", gtLongStringLit, 2),
    token("`hello world`", gtLongStringLit, 13),
    token("`line1\nline2`", gtLongStringLit),
    token("`hello\\`world`", gtLongStringLit),
    token("`test\\`more`", gtLongStringLit),
    token("`hello ${", gtLongStringLit),
    token("`Hello ${name}`", gtLongStringLit),
  ]

  jsLikeInterpolationCases = [token("`Hello ${name}`", gtOperator, 2, skip = 1)]

  jsLikeCommentCases = [
    token("// this is a comment", gtComment, 20),
    token("//", gtComment, 2),
    token("/* comment */", gtLongComment, 13),
    token("/* line1\nline2 */", gtLongComment),
    token("/** @param x */", gtDocLongComment),
  ]

  jsLikeOperatorCases = [
    token("+", gtOperator, 1),
    token("-", gtOperator, 1),
    token("*", gtOperator, 1),
    token("/ x", gtOperator),
    token("=", gtOperator, 1),
    token("==", gtOperator, 2),
    token("===", gtOperator, 3),
    token("=>", gtOperator, 2),
    token("...", gtOperator, 3),
    token("?.", gtOperator, 2),
    token("??", gtOperator, 2),
    token("!=", gtOperator, 2),
    token("!==", gtOperator, 3),
  ]

  jsLikePunctuationCases = [
    token("(", gtPunctuation, 1),
    token(")", gtPunctuation, 1),
    token("[", gtPunctuation, 1),
    token("]", gtPunctuation, 1),
    token("{", gtPunctuation, 1),
    token("}", gtPunctuation, 1),
    token(",", gtPunctuation, 1),
    token(";", gtPunctuation, 1),
    token(":", gtPunctuation, 1),
    token(".", gtPunctuation, 1),
  ]

  jsLikeFunctionNameCases = [
    token("foo(", gtFunctionName, 3),
    token("foo ", gtIdentifier, 3),
    token("if(", gtKeyword, 2),
    token("Array(", gtBuiltinType, 5),
    token("myFunc(x)", gtFunctionName, 6),
  ]

  jsLikeObjectKeyCases = [
    token("name:", gtKey, 4),
    token("name :", gtKey, 4),
    token("\"name\":", gtKey, 6),
    token("'name':", gtKey, 6),
  ]

  jsLikeBuiltinTokenCases = [
    token("Map", gtBuiltinType, 3),
    token("Promise", gtBuiltinType, 7),
    token("JSON", gtSpecialVar, 4),
    token("Math", gtSpecialVar, 4),
  ]

  jsLikeBooleanTokenCases = [token("undefined", gtBoolean, 9)]

  jsLikeJsxCases = [
    token("<div>", gtTagStart, 1, modes = @["javascript", "tsx"]),
    token("<br/>", gtTagStart, 1, modes = @["javascript", "tsx"]),
    token("<MyComponent>", gtTagStart, 1, modes = @["javascript", "tsx"]),
    token("<>", gtTagStart, 1, modes = @["javascript", "tsx"]),
    token("<a></a>", gtTagStart, 2, skip = 3, modes = @["javascript", "tsx"]),
    # TypeScript has no JSX: a type assertion or type parameters.
    token("<div>", gtOperator, modes = @["typescript"]),
    # A stray closing tag, a comparison and type parameters are not JSX.
    token("</div>", gtOperator),
    token("< 5", gtOperator),
    token("<5", gtOperator),
    token("<T,>(x: T) => x", gtOperator, modes = @["tsx"]),
  ]

  jsLikeWhitespaceCases = [
    token("a b", gtWhitespace, 1, skip = 1),
    token("a    b", gtWhitespace, 4, skip = 1),
    token("a\tb", gtWhitespace, 1, skip = 1),
    token("a\nb", gtWhitespace, 1, skip = 1),
    token("", gtEof),
    token("x", gtEof, skip = 1),
  ]

  jsLikeEdgeCases = [
    token("\"unterminated", gtStringLit),
    token("`unterminated", gtLongStringLit),
    token("/* unterminated", gtLongComment),
    token("変数", gtIdentifier),
  ]

suite "syntax_jslike - shared tokenizer":
  for mode in jsLikeModes:
    test "keywords [" & mode.name & "]":
      mode.checkCases(jsLikeKeywordCases, jsLikeModes)

    test "identifiers [" & mode.name & "]":
      mode.checkCases(jsLikeIdentifierCases, jsLikeModes)

    test "numbers [" & mode.name & "]":
      mode.checkCases(jsLikeNumberCases, jsLikeModes)

    test "strings [" & mode.name & "]":
      mode.checkCases(jsLikeStringCases, jsLikeModes)

    test "template literals [" & mode.name & "]":
      mode.checkCases(jsLikeTemplateLiteralCases, jsLikeModes)

    test "template literal interpolation [" & mode.name & "]":
      mode.checkCases(jsLikeInterpolationCases, jsLikeModes)

    test "comments [" & mode.name & "]":
      mode.checkCases(jsLikeCommentCases, jsLikeModes)

    test "operators [" & mode.name & "]":
      mode.checkCases(jsLikeOperatorCases, jsLikeModes)

    test "punctuation [" & mode.name & "]":
      mode.checkCases(jsLikePunctuationCases, jsLikeModes)

    test "function names [" & mode.name & "]":
      mode.checkCases(jsLikeFunctionNameCases, jsLikeModes)

    test "object keys [" & mode.name & "]":
      mode.checkCases(jsLikeObjectKeyCases, jsLikeModes)

    test "builtin tokens [" & mode.name & "]":
      mode.checkCases(jsLikeBuiltinTokenCases, jsLikeModes)

    test "boolean tokens [" & mode.name & "]":
      mode.checkCases(jsLikeBooleanTokenCases, jsLikeModes)

    test "JSX [" & mode.name & "]":
      mode.checkCases(jsLikeJsxCases, jsLikeModes)

    test "whitespace and EOF [" & mode.name & "]":
      mode.checkCases(jsLikeWhitespaceCases, jsLikeModes)

    test "edge cases [" & mode.name & "]":
      mode.checkCases(jsLikeEdgeCases, jsLikeModes)

suite "syntax_jslike - shared word tables":
  for mode in jsLikeModes:
    test "keyword table contains shared keywords [" & mode.name & "]":
      for word in ["try", "catch", "finally", "throw", "async", "await"]:
        check word in mode.keywords

    test "boolean table contains boolean values [" & mode.name & "]":
      for word in ["true", "false", "null", "undefined"]:
        check word in mode.booleans

    test "keyword table is sorted for binary search [" & mode.name & "]":
      checkStrictlySorted(mode.keywords)

    test "word tables are sorted for binary search [" & mode.name & "]":
      for table in [mode.booleans, mode.builtins, mode.builtinTypes, mode.specialVars]:
        checkStrictlySorted(table)

  test "keyword types are sorted for binary search":
    checkStrictlySorted(keywordTypes)

suite "syntax_jslike - shared method names":
  for mode in jsLikeModes:
    test "console.log and console.error get the same class [" & mode.name & "]":
      check mode.kindOf("console.log(x)", "log") == gtFunctionName
      check mode.kindOf("console.error(x)", "error") == gtFunctionName

    test "method and property names are identifiers [" & mode.name & "]":
      for word in ["map", "filter", "push", "join", "then", "value"]:
        check mode.kindOf("a." & word, word) == gtIdentifier

    test "default is a keyword [" & mode.name & "]":
      check mode.kindOf("export default x", "default") == gtKeyword

    test "import attributes are an object [" & mode.name & "]":
      check mode.kindOf("import j from './a.json' with { type: 'json' }", "type") ==
        gtKey

suite "syntax_jslike - shared JSDoc":
  for mode in jsLikeModes:
    test "regular block comment has no JSDoc tokens [" & mode.name & "]":
      check gtPreprocessor notin mode.tokenKinds("/* @param x */")

    test "JSDoc tag is preprocessor [" & mode.name & "]":
      let kinds = mode.tokenKinds("/** @param x */")
      check gtPreprocessor in kinds
      check gtDocLongComment in kinds

    test "JSDoc type annotation is preprocessor [" & mode.name & "]":
      check mode.tokenKinds("/** @param {string} name */").count(gtPreprocessor) >= 2

    test "JSDoc multiple tags [" & mode.name & "]":
      check mode.tokenKinds("/** @param x @returns y */").count(gtPreprocessor) >= 2

    test "JSDoc common tags [" & mode.name & "]":
      for tag in [
        "@param", "@returns", "@type", "@typedef", "@callback", "@deprecated",
        "@example",
      ]:
        check gtPreprocessor in mode.tokenKinds("/** " & tag & " */")

    test "empty JSDoc has no preprocessor tokens [" & mode.name & "]":
      check gtPreprocessor notin mode.tokenKinds("/**/")

    test "triple star JSDoc has no preprocessor tokens [" & mode.name & "]":
      check gtPreprocessor notin mode.tokenKinds("/***/")

    test "regular block comment with braces has no preprocessor tokens [" & mode.name &
      "]":
      check gtPreprocessor notin mode.tokenKinds("/* {string} @param */")

    test "multi-line JSDoc via single buffer [" & mode.name & "]":
      let kinds = mode.tokenKinds("/**\n * @param {string} name\n */")
      check gtPreprocessor in kinds
      check gtDocLongComment in kinds

    test "JSDoc nested braces in type annotation [" & mode.name & "]":
      const src = "/** @param {{key: string}} opts */"
      check mode.tokenKinds(src).count(gtPreprocessor) >= 2

      var foundType = false
      var g: GeneralTokenizer
      g.initGeneralTokenizer(src)
      while true:
        mode.nextToken(g)
        if g.kind == gtEof:
          break
        if g.kind == gtPreprocessor and g.length > 1:
          let startIdx = g.pos - g.length
          if g.buf[startIdx] == '{' and g.buf[g.pos - 1] == '}':
            foundType = true
      check foundType

    test "multi-line JSDoc continuation (line-by-line) [" & mode.name & "]":
      var g: GeneralTokenizer
      g.initGeneralTokenizer("/**")
      while true:
        mode.nextToken(g)
        if g.kind == gtEof:
          break
      check g.state == gtDocLongComment
      check g.lang.jslike.commentDepth == 1

      let snap1 = captureTokenizerState(g)
      g.initGeneralTokenizer(" * @param x")
      g.restoreTokenizerState(snap1)
      var hasPreprocessor = false
      while true:
        mode.nextToken(g)
        if g.kind == gtEof:
          break
        if g.kind == gtPreprocessor:
          hasPreprocessor = true
      check hasPreprocessor
      check g.state == gtDocLongComment

      let snap2 = captureTokenizerState(g)
      g.initGeneralTokenizer(" */")
      g.restoreTokenizerState(snap2)
      while true:
        mode.nextToken(g)
        if g.kind == gtEof:
          break
      check g.state == gtNone
      check g.lang.jslike.commentDepth == 0

    test "JSDoc unclosed type before comment end [" & mode.name & "]":
      check gtPreprocessor in mode.tokenKinds("/** {unclosed */")

    test "email address in JSDoc is not a tag [" & mode.name & "]":
      check gtPreprocessor notin
        mode.tokenKinds("/** Contact user@example.com for help */")

    test "at sign followed by number is not a tag [" & mode.name & "]":
      check gtPreprocessor notin mode.tokenKinds("/** @123 */")

suite "syntax_jslike - shared state":
  for mode in jsLikeModes:
    test "closing brace returns to template literal [" & mode.name & "]":
      var g: GeneralTokenizer
      g.initGeneralTokenizer("`Hello ${name}!`")
      var tokens: seq[TokenClass] = @[]
      while true:
        mode.nextToken(g)
        if g.kind == gtEof:
          break
        tokens.add g.kind
      check tokens.count(gtLongStringLit) >= 2

    test "restored state survives resumed tokenization at position 0 [" & mode.name & "]":
      var g: GeneralTokenizer
      g.initGeneralTokenizer("test")
      g.lang.jslike =
        JsLikeState(templateKinds: "sssss", braceDepthStack: @[1, 2, 3], braces: "e>")

      mode.nextToken(g)

      check g.lang.jslike.templateKinds == "sssss"
      check g.lang.jslike.braceDepthStack == @[1, 2, 3]
      check g.lang.jslike.braces == "e>"

suite "syntax_jslike - tag names":
  test "Blanks and comments around the parts of a tag name":
    for (mode, src) in [
      (javascriptMode, "x = < Card title=\"it's\"><p>don't</p></Card>;\nn = 1"),
      (tsxMode, "x = (\n  < Card title=\"it's\"><p>don't</p></Card>);\nn = 1"),
      (tsxMode, "x = < /* a */ Card title=\"it's\"><p>don't</p></Card>;\nn = 1"),
      (javascriptMode, "return <\n  Card title=\"it's\"><p>don't</p></Card>;\nn = 1"),
      (javascriptMode, "x = < // a\n  Card title=\"it's\"><p>don't</p></Card>;\nn = 1"),
      (javascriptMode, "x = <a . Card title=\"it's\"><p>don't</p></a . Card>;\nn = 1"),
      (tsxMode, "x = <a\n  .Card title=\"it's\"><p>don't</p></a\n.Card>;\nn = 1"),
      (tsxMode, "x = <a./* b */Card title=\"it's\"><p>don't</p></a.Card>;\nn = 1"),
    ]:
      checkpoint src
      let toks = mode.tokens(src)
      check toks.anyIt(it[0] in ["Card", "a.Card"] and it[1] == gtTypeName)
      check ("title", gtKey) in toks
      check ("don't", gtNone) in toks
      check toks[^3 .. ^1] ==
        @[("n", gtIdentifier), ("=", gtOperator), ("1", gtDecNumber)]

  test "A lowercase name before or after a . is no intrinsic element":
    let toks = javascriptMode.tokens("x = <motion . div a={1} />;")
    check ("motion", gtTypeName) in toks
    check ("div", gtTypeName) in toks
