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

import std/[unittest, algorithm, sequtils]

import ../src/moepkg/syntax/[tokenizer, syntax_typescript]
import ../src/moepkg/highlight

suite "syntax_typescript - typescriptKeywords constant":
  test "typescriptKeywords contains TypeScript type keywords":
    check "any" in typescriptKeywords
    check "boolean" in typescriptKeywords
    check "number" in typescriptKeywords
    check "string" in typescriptKeywords
    check "void" in typescriptKeywords
    check "never" in typescriptKeywords
    check "unknown" in typescriptKeywords
    check "symbol" in typescriptKeywords
    check "bigint" in typescriptKeywords

  test "typescriptKeywords contains declaration keywords":
    check "var" in typescriptKeywords
    check "let" in typescriptKeywords
    check "const" in typescriptKeywords
    check "function" in typescriptKeywords
    check "class" in typescriptKeywords
    check "interface" in typescriptKeywords
    check "type" in typescriptKeywords
    check "enum" in typescriptKeywords
    check "namespace" in typescriptKeywords
    check "module" in typescriptKeywords

  test "typescriptKeywords contains access modifiers":
    check "public" in typescriptKeywords
    check "private" in typescriptKeywords
    check "readonly" in typescriptKeywords

  test "typescriptKeywords contains control flow keywords":
    check "if" in typescriptKeywords
    check "else" in typescriptKeywords
    check "switch" in typescriptKeywords
    check "for" in typescriptKeywords
    check "while" in typescriptKeywords
    check "do" in typescriptKeywords
    check "break" in typescriptKeywords
    check "continue" in typescriptKeywords
    check "return" in typescriptKeywords

  test "typescriptKeywords contains exception handling keywords":
    check "try" in typescriptKeywords
    check "catch" in typescriptKeywords
    check "finally" in typescriptKeywords
    check "throw" in typescriptKeywords

  test "typescriptKeywords contains async keywords":
    check "async" in typescriptKeywords
    check "await" in typescriptKeywords

  test "typescriptBooleans contains boolean and null values":
    check "true" in typescriptBooleans
    check "false" in typescriptBooleans
    check "null" in typescriptBooleans
    check "undefined" in typescriptBooleans

  test "typescriptKeywords contains TypeScript-specific keywords":
    check "abstract" in typescriptKeywords
    check "declare" in typescriptKeywords
    check "implements" in typescriptKeywords
    check "extends" in typescriptKeywords
    check "infer" in typescriptKeywords
    check "keyof" in typescriptKeywords
    check "is" in typescriptKeywords
    check "as" in typescriptKeywords
    check "asserts" in typescriptKeywords
    check "satisfies" in typescriptKeywords
    check "override" in typescriptKeywords
    check "accessor" in typescriptKeywords
    check "unique" in typescriptKeywords
    check "using" in typescriptKeywords

  test "typescriptBuiltinTypes contains built-in objects":
    check "Object" in typescriptBuiltinTypes
    check "String" in typescriptBuiltinTypes
    check "Promise" in typescriptBuiltinTypes
    check "Map" in typescriptBuiltinTypes
    check "Set" in typescriptBuiltinTypes
    check "JSON" notin typescriptBuiltinTypes
    check "RegExp" in typescriptBuiltinTypes

  test "host globals are special variables, not keywords":
    for word in ["console", "document", "window", "globalThis"]:
      check word in typescriptSpecialVars
      check word notin typescriptKeywords

  test "typescriptBuiltinTypes contains typed arrays":
    check "Int8Array" in typescriptBuiltinTypes
    check "Int16Array" in typescriptBuiltinTypes
    check "Int32Array" in typescriptBuiltinTypes
    check "Uint8Array" in typescriptBuiltinTypes
    check "Uint16Array" in typescriptBuiltinTypes
    check "Uint32Array" in typescriptBuiltinTypes
    check "Uint8ClampedArray" in typescriptBuiltinTypes

suite "syntax_typescript - typescriptNextToken keywords":
  test "var keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("var")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 3

  test "let keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("let")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 3

  test "const keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("const")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "function keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("function")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 8

  test "class keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("class")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "interface keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("interface")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 9

  test "type keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("type")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 4

  test "enum keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("enum")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 4

  test "namespace keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("namespace")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 9

  test "abstract keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("abstract")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 8

  test "public keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("public")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 6

  test "private keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("private")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 7

  test "readonly keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("readonly")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 8

  test "declare keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("declare")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 7

  test "keyof keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("keyof")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "typeof keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("typeof")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 6

  test "infer keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("infer")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "is keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("is")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 2

  test "as keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("as")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 2

  test "satisfies keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("satisfies")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 9

  test "async keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("async")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "await keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("await")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "return keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("return")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 6

  test "true keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("true")
    g.typescriptNextToken()
    check g.kind == gtBoolean
    check g.length == 4

  test "false keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("false")
    g.typescriptNextToken()
    check g.kind == gtBoolean
    check g.length == 5

  test "null keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("null")
    g.typescriptNextToken()
    check g.kind == gtBoolean
    check g.length == 4

  test "undefined keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("undefined")
    g.typescriptNextToken()
    check g.kind == gtBoolean
    check g.length == 9

  test "never keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("never")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "unknown keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("unknown")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 7

  test "any keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("any")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 3

suite "syntax_typescript - typescriptNextToken identifiers":
  test "simple identifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("myVar")
    g.typescriptNextToken()
    check g.kind == gtIdentifier
    check g.length == 5

  test "identifier with underscore":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("my_var")
    g.typescriptNextToken()
    check g.kind == gtIdentifier
    check g.length == 6

  test "identifier with numbers":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("var123")
    g.typescriptNextToken()
    check g.kind == gtIdentifier
    check g.length == 6

  test "underscore prefix identifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("_private")
    g.typescriptNextToken()
    check g.kind == gtIdentifier
    check g.length == 8

  test "camelCase identifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("myVariableName")
    g.typescriptNextToken()
    check g.kind == gtIdentifier
    check g.length == 14

  test "PascalCase identifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("MyClassName")
    g.typescriptNextToken()
    check g.kind == gtIdentifier
    check g.length == 11

proc kindOf(src, word: string): TokenClass =
  ## Token class of the first token in `src` whose text is `word`.
  var g: GeneralTokenizer
  g.initGeneralTokenizer(src)
  while true:
    g.typescriptNextToken()
    if g.kind == gtEof:
      return gtEof
    if src[g.start ..< g.start + g.length] == word:
      return g.kind

suite "syntax_typescript - method names":
  test "keyword table is sorted for binarySearch":
    check typescriptKeywords.toSeq.isSorted

  test "word tables are sorted for binarySearch":
    check typescriptBooleans.toSeq.isSorted
    check typescriptBuiltins.toSeq.isSorted
    check typescriptBuiltinTypes.toSeq.isSorted
    check typescriptSpecialVars.toSeq.isSorted

  test "no keyword is in a word table matched before keywords":
    # `module` and `global` are both keywords and special variables on purpose.
    for table in [
      typescriptBooleans.toSeq, typescriptBuiltins.toSeq,
      typescriptBuiltinTypes.toSeq,
    ]:
      for word in table:
        check word notin typescriptKeywords

  test "console.log and console.error get the same class":
    check kindOf("console.log(x)", "log") == gtFunctionName
    check kindOf("console.error(x)", "error") == gtFunctionName

  test "method and property names are identifiers":
    for word in ["map", "filter", "push", "join", "then", "value"]:
      check kindOf("a." & word, word) == gtIdentifier

  test "default is a keyword":
    check kindOf("export default x", "default") == gtKeyword

suite "syntax_typescript - typescriptNextToken object keys":
  test "identifier followed by colon is key":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("name:")
    g.typescriptNextToken()
    check g.kind == gtKey
    check g.length == 4

  test "identifier followed by colon with space is key":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("name :")
    g.typescriptNextToken()
    check g.kind == gtKey
    check g.length == 4

  test "identifier followed by optional property marker is key":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("name?:")
    g.typescriptNextToken()
    check g.kind == gtKey
    check g.length == 4

  test "quoted string followed by colon is key":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"name\":")
    g.typescriptNextToken()
    check g.kind == gtKey
    check g.length == 6

  test "single quoted string followed by colon is key":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("'name':")
    g.typescriptNextToken()
    check g.kind == gtKey
    check g.length == 6

suite "syntax_typescript - typescriptNextToken decimal numbers":
  test "simple decimal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("123")
    g.typescriptNextToken()
    check g.kind == gtDecNumber
    check g.length == 3

  test "single digit":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0")
    g.typescriptNextToken()
    check g.kind == gtDecNumber
    check g.length == 1

  test "large number":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1234567890")
    g.typescriptNextToken()
    check g.kind == gtDecNumber
    check g.length == 10

suite "syntax_typescript - typescriptNextToken hex numbers":
  test "hex number lowercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0xff")
    g.typescriptNextToken()
    check g.kind == gtHexNumber
    check g.length == 4

  test "hex number uppercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0xFF")
    g.typescriptNextToken()
    check g.kind == gtHexNumber
    check g.length == 4

  test "hex number capital X":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0XAB")
    g.typescriptNextToken()
    check g.kind == gtHexNumber
    check g.length == 4

suite "syntax_typescript - typescriptNextToken binary numbers":
  test "binary number lowercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0b1010")
    g.typescriptNextToken()
    check g.kind == gtBinNumber
    check g.length == 6

  test "binary number uppercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0B1111")
    g.typescriptNextToken()
    check g.kind == gtBinNumber
    check g.length == 6

suite "syntax_typescript - typescriptNextToken octal numbers":
  test "octal number lowercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0o755")
    g.typescriptNextToken()
    check g.kind == gtOctNumber
    check g.length == 5

  test "octal number uppercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0O777")
    g.typescriptNextToken()
    check g.kind == gtOctNumber
    check g.length == 5

  test "legacy octal number":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0755")
    g.typescriptNextToken()
    check g.kind == gtOctNumber
    check g.length == 4

suite "syntax_typescript - typescriptNextToken BigInt numbers":
  test "decimal BigInt":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("123n")
    g.typescriptNextToken()
    check g.kind == gtDecNumber
    check g.length == 4

  test "hex BigInt":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0xFFn")
    g.typescriptNextToken()
    check g.kind == gtHexNumber
    check g.length == 5

  test "binary BigInt":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0b1010n")
    g.typescriptNextToken()
    check g.kind == gtBinNumber
    check g.length == 7

  test "octal BigInt":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0o755n")
    g.typescriptNextToken()
    check g.kind == gtOctNumber
    check g.length == 6

suite "syntax_typescript - typescriptNextToken float numbers":
  test "float with decimal point":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("3.14")
    g.typescriptNextToken()
    check g.kind == gtFloatNumber
    check g.length == 4

  test "float with exponent":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1e10")
    g.typescriptNextToken()
    check g.kind == gtFloatNumber
    check g.length == 4

  test "float with negative exponent":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1e-5")
    g.typescriptNextToken()
    check g.kind == gtFloatNumber
    check g.length == 4

  test "float with positive exponent":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1e+5")
    g.typescriptNextToken()
    check g.kind == gtFloatNumber
    check g.length == 4

  test "full float":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("3.14159e+2")
    g.typescriptNextToken()
    check g.kind == gtFloatNumber
    check g.length == 10

suite "syntax_typescript - typescriptNextToken string literals":
  test "double quoted string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello\"")
    g.typescriptNextToken()
    check g.kind == gtStringLit
    check g.length == 7

  test "single quoted string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("'hello'")
    g.typescriptNextToken()
    check g.kind == gtStringLit
    check g.length == 7

  test "empty double quoted string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"\"")
    g.typescriptNextToken()
    check g.kind == gtStringLit
    check g.length == 2

  test "empty single quoted string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("''")
    g.typescriptNextToken()
    check g.kind == gtStringLit
    check g.length == 2

  test "string with spaces":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello world\"")
    g.typescriptNextToken()
    check g.kind == gtStringLit
    check g.length == 13

  test "string with escape":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello\\nworld\"")
    g.typescriptNextToken()
    check g.kind == gtStringLit

  test "single quoted string with escape":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("'hello\\nworld'")
    g.typescriptNextToken()
    check g.kind == gtStringLit

suite "syntax_typescript - typescriptNextToken template literals":
  test "simple template literal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`hello`")
    g.typescriptNextToken()
    check g.kind == gtLongStringLit
    check g.length == 7

  test "empty template literal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("``")
    g.typescriptNextToken()
    check g.kind == gtLongStringLit
    check g.length == 2

  test "template literal with text":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`hello world`")
    g.typescriptNextToken()
    check g.kind == gtLongStringLit
    check g.length == 13

  test "template literal with newline":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`line1\nline2`")
    g.typescriptNextToken()
    check g.kind == gtLongStringLit

  test "template literal with interpolation start":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`hello ${")
    g.typescriptNextToken()
    check g.kind == gtLongStringLit

  test "template literal with escape":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`hello\\`world`")
    g.typescriptNextToken()
    check g.kind == gtLongStringLit

suite "syntax_typescript - typescriptNextToken comments":
  test "line comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("// this is a comment")
    g.typescriptNextToken()
    check g.kind == gtComment
    check g.length == 20

  test "empty line comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("//")
    g.typescriptNextToken()
    check g.kind == gtComment
    check g.length == 2

  test "block comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* comment */")
    g.typescriptNextToken()
    check g.kind == gtLongComment
    check g.length == 13

  test "multiline block comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* line1\nline2 */")
    g.typescriptNextToken()
    check g.kind == gtLongComment

  test "TSDoc comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/** @param x */")
    g.typescriptNextToken()
    check g.kind == gtDocLongComment

suite "syntax_typescript - typescriptNextToken operators":
  test "plus operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("+")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "minus operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("-")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "multiply operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("*")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "division alone is operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/ x")
    g.typescriptNextToken()
    check g.kind == gtOperator

  test "division-assignment is a single operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/= 2")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("=")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "comparison operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("==")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "strict equality operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("===")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 3

  test "arrow function operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("=>")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "spread operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("...")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 3

  test "optional chaining operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("?.")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "nullish coalescing operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("??")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "non-null assertion operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("!")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "not equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("!=")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "strict not equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("!==")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 3

suite "syntax_typescript - typescriptNextToken punctuation":
  test "open paren":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("(")
    g.typescriptNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "close paren":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(")")
    g.typescriptNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "open bracket":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("[")
    g.typescriptNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "close bracket":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("]")
    g.typescriptNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "open brace":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("{")
    g.typescriptNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "close brace":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("}")
    g.typescriptNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "comma":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(",")
    g.typescriptNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "semicolon":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(";")
    g.typescriptNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "colon":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(":")
    g.typescriptNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "dot":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(".")
    g.typescriptNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

suite "syntax_typescript - typescriptNextToken whitespace":
  test "single space":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a b")
    g.typescriptNextToken() # 'a'
    g.typescriptNextToken() # ' '
    check g.kind == gtWhitespace
    check g.length == 1

  test "multiple spaces":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a    b")
    g.typescriptNextToken() # 'a'
    g.typescriptNextToken() # '    '
    check g.kind == gtWhitespace
    check g.length == 4

  test "tab":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a\tb")
    g.typescriptNextToken() # 'a'
    g.typescriptNextToken() # '\t'
    check g.kind == gtWhitespace
    check g.length == 1

  test "newline":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a\nb")
    g.typescriptNextToken() # 'a'
    g.typescriptNextToken() # '\n'
    check g.kind == gtWhitespace
    check g.length == 1

suite "syntax_typescript - typescriptNextToken EOF":
  test "empty string returns EOF":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("")
    g.typescriptNextToken()
    check g.kind == gtEof

  test "EOF after tokens":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x")
    g.typescriptNextToken() # 'x'
    g.typescriptNextToken() # EOF
    check g.kind == gtEof

suite "syntax_typescript - typescriptNextToken template literal interpolation":
  test "template literal before interpolation":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`Hello ${name}`")

    g.typescriptNextToken()
    check g.kind == gtLongStringLit

  test "interpolation operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`Hello ${name}`")

    g.typescriptNextToken() # `Hello
    g.typescriptNextToken() # ${
    check g.kind == gtOperator
    check g.length == 2

  test "template literal with multiple interpolations":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`${a} and ${b}`")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtLongStringLit in tokens
    check gtOperator in tokens
    check gtIdentifier in tokens

suite "syntax_typescript - typescriptNextToken TypeScript-specific syntax":
  test "interface definition":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("interface User { name: string; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # interface, string
    check gtIdentifier in tokens # User
    check gtKey in tokens # name
    check gtPunctuation in tokens # {, :, ;, }

  test "type alias":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("type ID = string | number;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # type, string, number
    check gtIdentifier in tokens # ID
    check gtOperator in tokens # =, |

  test "generic type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("Array<string>")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtBuiltinType in tokens # Array
    check gtKeyword in tokens # string

  test "keyof operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("type Keys = keyof T;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # type, keyof

  test "typeof operator in type position":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("type T = typeof obj;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # type, typeof

  test "as type assertion":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x as string")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # as, string
    check gtIdentifier in tokens # x

  test "satisfies operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("obj satisfies Type")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # satisfies

  test "class with access modifiers":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("class Foo { private x: number; public y: string; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # class, private, public, number, string

  test "abstract class":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("abstract class Base { abstract method(): void; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # abstract, class, void

  test "readonly property":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("interface Config { readonly host: string; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # interface, readonly, string

  test "enum definition":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("enum Direction { Up, Down, Left, Right }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # enum
    check gtIdentifier in tokens # Direction, Up, Down, Left, Right

  test "namespace declaration":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("namespace MyNamespace { export const x = 1; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # namespace, const

  test "declare keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("declare const VERSION: string;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # declare, const, string

  test "conditional type with infer":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("type Unwrap<T> = T extends Promise<infer U> ? U : T;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # type, extends, infer
    check gtBuiltinType in tokens # Promise

  test "mapped type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("type Readonly<T> = { readonly [K in keyof T]: T[K]; };")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # type, readonly, in, keyof

suite "syntax_typescript - typescriptNextToken complete TypeScript code":
  test "simple function with types":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(
      "function add(a: number, b: number): number { return a + b; }"
    )

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # function, number, return
    check gtIdentifier in tokens # add, a, b
    check gtPunctuation in tokens # (, :, ,, ), {, ;, }
    check gtOperator in tokens # +

  test "arrow function with types":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("const add = (a: number, b: number): number => a + b;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # const, number
    check gtOperator in tokens # =, =>

  test "async function with Promise type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(
      "async function fetchData(): Promise<string> { return await fetch(url); }"
    )

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # async, function, string, return, await
    check gtBuiltinType in tokens # Promise

  test "class with constructor":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("class User { constructor(public name: string) {} }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # class, public

  test "generic class":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("class Container<T> { value: T; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # class
    check gtIdentifier in tokens # Container, T, value

  test "union type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("let x: string | number | null;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # let, string, number
    check gtBoolean in tokens # null
    check gtOperator in tokens # :, |

  test "intersection type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("type Combined = A & B & C;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # type
    check gtOperator in tokens # =, &

  test "ES6 module import":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("import { Component } from 'react';")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # import, from
    check gtStringLit in tokens # 'react'

  test "type import":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("import type { User } from './types';")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # import, type, from

  test "export default":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("export default function main() {}")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # function

suite "syntax_typescript - typescriptNextToken edge cases":
  test "unterminated string literal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"unterminated")
    g.typescriptNextToken()
    check g.kind == gtStringLit

  test "unterminated template literal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`unterminated")
    g.typescriptNextToken()
    check g.kind == gtLongStringLit

  test "unterminated block comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* unterminated")
    g.typescriptNextToken()
    check g.kind == gtLongComment

  test "unicode identifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("変数")
    g.typescriptNextToken()
    check g.kind == gtIdentifier

  test "string with escaped quote":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"test\\\"more\"")
    g.typescriptNextToken()
    check g.kind == gtStringLit

  test "template literal with escaped backtick":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`test\\`more`")
    g.typescriptNextToken()
    check g.kind == gtLongStringLit

suite "syntax_typescript - typescriptNextToken TSX/JSX mode":
  test "TSX opening tag":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<div>")
    g.typescriptNextToken()
    check g.kind == gtTagStart

  test "TSX self-closing tag":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<br/>")
    g.typescriptNextToken()
    check g.kind == gtTagStart

  test "TSX with component name":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<MyComponent>")
    g.typescriptNextToken()
    check g.kind == gtTagStart

  test "TSX closing tag":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("</div>")
    g.typescriptNextToken()
    check g.kind == gtTagStart

  test "less than operator not TSX":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("< 5")
    g.typescriptNextToken()
    check g.kind == gtOperator

  test "less than with number not TSX":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<5")
    g.typescriptNextToken()
    check g.kind == gtOperator

suite "syntax_typescript - typescriptNextToken brace tracking":
  test "nested braces in template interpolation":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`${obj.name}`")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtLongStringLit in tokens
    check gtIdentifier in tokens

  test "closing brace returns to template literal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`Hello ${name}!`")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    var stringLitCount = 0
    for t in tokens:
      if t == gtLongStringLit:
        inc stringLitCount
    check stringLitCount >= 2

suite "syntax_typescript - typescriptNextToken state preservation":
  test "preserves restored state on resumed tokenization at position 0":
    # When `restoreTokenizerState` (used by incremental re-highlight) has
    # pre-loaded JSX / template-literal / brace-depth context for a new
    # chunk, the tokenizer must NOT clear those fields just because
    # `g.pos == 0`. The bug previously silently lost JSX mode across chunk
    # boundaries, making incremental output diverge from a full reparse.
    var g: GeneralTokenizer
    g.initGeneralTokenizer("test")
    g.lang.jslike =
      JsLikeState(templateLiteralDepth: 5, braceDepthStack: @[1, 2, 3], inJsxMode: true)

    g.typescriptNextToken()

    check g.lang.jslike.templateLiteralDepth == 5
    check g.lang.jslike.braceDepthStack == @[1, 2, 3]
    check g.lang.jslike.inJsxMode == true

suite "syntax_typescript - typescriptNextToken advanced TypeScript patterns":
  test "discriminated union":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(
      "type Result = { kind: 'success'; value: string } | { kind: 'error'; error: Error };"
    )

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # type, string
    check gtKey in tokens # kind, value, error
    check gtOperator in tokens # =, |
    check gtStringLit in tokens # 'success', 'error'

  test "type guard function":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(
      "function isString(x: unknown): x is string { return typeof x === 'string'; }"
    )

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # function, unknown, is, string, return, typeof

  test "assertion function":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(
      "function assertDefined<T>(x: T): asserts x is NonNullable<T> {}"
    )

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # function, asserts, is

  test "const assertion":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("const colors = ['red', 'green', 'blue'] as const;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # const, as

  test "template literal type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("type EventName = `on${string}`;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # type, string
    check gtLongStringLit in tokens

  test "override modifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("class Child extends Parent { override method() {} }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # class, extends, override

  test "accessor modifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("class Foo { accessor x: number = 0; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # class, accessor, number

  test "using declaration":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("using resource = getResource();")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # using

suite "syntax_typescript - typescriptBooleans constant":
  test "typescriptBooleans contains boolean and null values":
    check "true" in typescriptBooleans
    check "false" in typescriptBooleans
    check "null" in typescriptBooleans
    check "undefined" in typescriptBooleans

suite "syntax_typescript - typescriptBuiltinTypes constant":
  test "typescriptBuiltinTypes contains built-in objects":
    check "Object" in typescriptBuiltinTypes
    check "String" in typescriptBuiltinTypes
    check "Number" in typescriptBuiltinTypes
    check "Promise" in typescriptBuiltinTypes
    check "Map" in typescriptBuiltinTypes
    check "Set" in typescriptBuiltinTypes
    check "JSON" notin typescriptBuiltinTypes
    check "RegExp" in typescriptBuiltinTypes
    check "Math" in typescriptSpecialVars
    check "Date" in typescriptBuiltinTypes
    check "DataView" in typescriptBuiltinTypes
    check "Symbol" in typescriptBuiltinTypes

  test "typescriptBuiltinTypes contains typed arrays":
    check "Int8Array" in typescriptBuiltinTypes
    check "Int16Array" in typescriptBuiltinTypes
    check "Int32Array" in typescriptBuiltinTypes
    check "Uint8Array" in typescriptBuiltinTypes
    check "Uint16Array" in typescriptBuiltinTypes
    check "Uint32Array" in typescriptBuiltinTypes
    check "Uint8ClampedArray" in typescriptBuiltinTypes

suite "syntax_typescript - typescriptNextToken boolean tokens":
  test "true is boolean":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("true")
    g.typescriptNextToken()
    check g.kind == gtBoolean
    check g.length == 4

  test "false is boolean":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("false")
    g.typescriptNextToken()
    check g.kind == gtBoolean
    check g.length == 5

  test "null is boolean":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("null")
    g.typescriptNextToken()
    check g.kind == gtBoolean
    check g.length == 4

  test "undefined is boolean":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("undefined")
    g.typescriptNextToken()
    check g.kind == gtBoolean
    check g.length == 9

suite "syntax_typescript - typescriptNextToken builtin tokens":
  test "Object is a builtin type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("Object")
    g.typescriptNextToken()
    check g.kind == gtBuiltinType
    check g.length == 6

  test "Promise is a builtin type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("Promise")
    g.typescriptNextToken()
    check g.kind == gtBuiltinType
    check g.length == 7

  test "Map is a builtin type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("Map")
    g.typescriptNextToken()
    check g.kind == gtBuiltinType
    check g.length == 3

  test "JSON is a special variable":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("JSON")
    g.typescriptNextToken()
    check g.kind == gtSpecialVar
    check g.length == 4

  test "Math is a special variable":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("Math")
    g.typescriptNextToken()
    check g.kind == gtSpecialVar
    check g.length == 4

  test "Date is a builtin type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("Date")
    g.typescriptNextToken()
    check g.kind == gtBuiltinType
    check g.length == 4

  test "DataView is a builtin type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("DataView")
    g.typescriptNextToken()
    check g.kind == gtBuiltinType
    check g.length == 8

  test "Number is a builtin type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("Number")
    g.typescriptNextToken()
    check g.kind == gtBuiltinType
    check g.length == 6

suite "syntax_typescript - typescriptNextToken function name tokens":
  test "identifier followed by paren is function name":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("foo(")
    g.typescriptNextToken()
    check g.kind == gtFunctionName
    check g.length == 3

  test "identifier not followed by paren is identifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("foo ")
    g.typescriptNextToken()
    check g.kind == gtIdentifier
    check g.length == 3

  test "keyword followed by paren stays keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("if(")
    g.typescriptNextToken()
    check g.kind == gtKeyword
    check g.length == 2

  test "builtin type followed by paren stays a builtin type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("Array(")
    g.typescriptNextToken()
    check g.kind == gtBuiltinType
    check g.length == 5

  test "function call in expression":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("myFunc(x)")
    g.typescriptNextToken()
    check g.kind == gtFunctionName
    check g.length == 6

suite "syntax_typescript - typescriptNextToken decorator tokens":
  test "decorator is preprocessor":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("@Component")
    g.typescriptNextToken()
    check g.kind == gtPreprocessor
    check g.length == 10

  test "decorator with lowercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("@injectable")
    g.typescriptNextToken()
    check g.kind == gtPreprocessor
    check g.length == 11

  test "at sign alone is operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("@ ")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 1

suite "syntax_typescript - keyword bug fixes":
  test "DataView and Date are separate keywords":
    check "DataView" in typescriptBuiltinTypes
    check "Date" in typescriptBuiltinTypes

  test "Math and Number are separate keywords":
    check "Math" in typescriptSpecialVars
    check "Number" in typescriptBuiltinTypes

  test "catch and export are separate keywords":
    check "catch" in typescriptKeywords
    check "export" in typescriptKeywords

  test "encodeURIComponent and eval are separate builtins":
    check "encodeURIComponent" in typescriptBuiltins
    check "eval" in typescriptBuiltins

  test "implements and protected are separate keywords":
    check "implements" in typescriptKeywords
    check "protected" in typescriptKeywords

  test "parseInt is a builtin and uneval is gone":
    check "parseInt" in typescriptBuiltins
    check "uneval" notin typescriptKeywords

  test "concatenated bugs no longer exist":
    check "DataViewDate" notin typescriptKeywords
    check "DataViewDate" notin typescriptBuiltinTypes
    check "MathNumber" notin typescriptKeywords
    check "MathNumber" notin typescriptBuiltinTypes
    check "MathNumber" notin typescriptSpecialVars
    check "catchexport" notin typescriptKeywords
    check "encodeURIComponenteval" notin typescriptBuiltins
    check "implementsprotected" notin typescriptKeywords
    check "parseIntuneval" notin typescriptBuiltins

suite "syntax_typescript - JSDoc highlighting":
  test "regular block comment has no JSDoc tokens":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* @param x */")
    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)
    check gtPreprocessor notin tokens

  test "JSDoc tag is preprocessor":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/** @param x */")
    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)
    check gtPreprocessor in tokens
    check gtDocLongComment in tokens

  test "JSDoc type annotation is preprocessor":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/** @param {string} name */")
    var kinds: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      kinds.add(g.kind)
    var preprocCount = 0
    for k in kinds:
      if k == gtPreprocessor:
        inc preprocCount
    check preprocCount >= 2 # @param and {string}

  test "JSDoc multiple tags":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/** @param x @returns y */")
    var kinds: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      kinds.add(g.kind)
    var preprocCount = 0
    for k in kinds:
      if k == gtPreprocessor:
        inc preprocCount
    check preprocCount >= 2

  test "JSDoc common tags":
    for tag in [
      "@param", "@returns", "@type", "@typedef", "@callback", "@deprecated", "@example"
    ]:
      var g: GeneralTokenizer
      g.initGeneralTokenizer("/** " & tag & " */")
      var hasPreprocessor = false
      while true:
        g.typescriptNextToken()
        if g.kind == gtEof:
          break
        if g.kind == gtPreprocessor:
          hasPreprocessor = true
      check hasPreprocessor

  test "empty JSDoc /**/ has no preprocessor tokens":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/**/")
    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)
    check gtPreprocessor notin tokens

  test "triple star /***/ has no preprocessor tokens":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/***/")
    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)
    check gtPreprocessor notin tokens

  test "regular block comment with braces has no preprocessor tokens":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* {string} @param */")
    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)
    check gtPreprocessor notin tokens

  test "multi-line JSDoc via single buffer":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/**\n * @param {string} name\n */")
    var hasPreprocessor = false
    var hasDocLongComment = false
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      if g.kind == gtPreprocessor:
        hasPreprocessor = true
      if g.kind == gtDocLongComment:
        hasDocLongComment = true
    check hasPreprocessor
    check hasDocLongComment

  test "multi-line JSDoc continuation (line-by-line)":
    # First line: /**
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/**")
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
    check g.state == gtDocLongComment
    check g.lang.jslike.commentDepth == 1

    # Second line: * @param x
    let snap1 = captureTokenizerState(g)
    g.initGeneralTokenizer(" * @param x")
    g.restoreTokenizerState(snap1)
    var hasPreprocessor = false
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      if g.kind == gtPreprocessor:
        hasPreprocessor = true
    check hasPreprocessor
    check g.state == gtDocLongComment

    # Third line: */
    let snap2 = captureTokenizerState(g)
    g.initGeneralTokenizer(" */")
    g.restoreTokenizerState(snap2)
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
    check g.state == gtNone
    check g.lang.jslike.commentDepth == 0

  test "JSDoc unclosed type before comment end":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/** {unclosed */")
    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)
    check gtPreprocessor in tokens

  test "JSDoc nested braces in type annotation":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/** @param {{key: string}} opts */")
    var kinds: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      kinds.add(g.kind)
    var preprocCount = 0
    for k in kinds:
      if k == gtPreprocessor:
        inc preprocCount
    check preprocCount >= 2 # @param and {{key: string}}
    # Verify the type annotation includes both opening and closing braces
    var foundType = false
    var g2: GeneralTokenizer
    g2.initGeneralTokenizer("/** @param {{key: string}} opts */")
    while true:
      g2.typescriptNextToken()
      if g2.kind == gtEof:
        break
      if g2.kind == gtPreprocessor and g2.length > 1:
        let startIdx = g2.pos - g2.length
        if g2.buf[startIdx] == '{':
          if g2.buf[g2.pos - 1] == '}':
            foundType = true
    check foundType

  test "email address in JSDoc is not a tag":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/** Contact user@example.com for help */")
    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)
    check gtPreprocessor notin tokens

  test "at sign followed by number in JSDoc is not a tag":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/** @123 */")
    var tokens: seq[TokenClass] = @[]
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)
    check gtPreprocessor notin tokens

suite "syntax_typescript - context":
  test "members of a type literal after a semicolon are keys":
    check kindOf("let o: { a: string; type: string }", "type") == gtKey

  test "members after a modifier are keys":
    check kindOf("class A {\n  private type: string\n}", "type") == gtKey
    check kindOf("let o: { readonly type: string }", "type") == gtKey
    check kindOf("interface I {\n  type: string\n}", "type") == gtKey

  test "parameter names are keys":
    check kindOf("function f(a, type: P) {}", "type") == gtKey
    check kindOf("function f(x: P) {}", "x") == gtKey

  test "a name in a ternary is not a key":
    check kindOf("const y = ok ? foo : c", "foo") == gtIdentifier

  test "type is a keyword in statements":
    check kindOf("type A = { a: 1 }", "type") == gtKeyword
    check kindOf("function f(): { a: 1 } {\n  type B = 1\n}", "type") == gtKeyword

  test "members without separators are keys":
    check kindOf("interface I {\n  a: string\n  b: number\n}", "b") == gtKey
    check kindOf("class A {\n  a = 1\n  b: number\n}", "b") == gtKey
    check kindOf("class A {\n  @Input() name: string\n}", "name") == gtKey

  test "declared variables with a type are keys":
    check kindOf("let x: number = 1", "x") == gtKey
    check kindOf("let a: A, b: B", "b") == gtKey

  test "a body after a keyword return type holds statements":
    check kindOf("function f(): void {\n  if(a) {}\n}", "if") == gtKeyword
    check kindOf("class A {\n  m(): boolean {\n    for(;;) {}\n  }\n}", "for") ==
      gtKeyword

  test "a body after generics holds what its head says":
    check kindOf("class A<T> {\n  m() {\n    catch(e)\n  }\n}", "catch") == gtKeyword
    check kindOf("class A<T> {\n  delete(k) {}\n}", "delete") == gtFunctionName
    check kindOf("function f(): Promise<T> {\n  if(a) {}\n}", "if") == gtKeyword
    check kindOf("interface I<T> {\n  a: T\n}\nfunction f() {\n  if(x) {}\n}", "if") ==
      gtKeyword

  test "optional members and parameters":
    check kindOf("let o: { a?: string; type?: string }", "type") == gtKey
    check kindOf("function f(a?, type?: P) {}", "type") == gtKey

  test "parameter names after modifiers, spreads and decorators are keys":
    check kindOf("constructor(private readonly http: HttpClient) {}", "http") == gtKey
    check kindOf("function f(...rest: string[]) {}", "rest") == gtKey
    check kindOf("constructor(@Inject(T) foo: Foo) {}", "foo") == gtKey
    check kindOf("constructor(private type: T) {}", "type") == gtKey

  test "index signatures and tuple labels are keys":
    check kindOf("interface I {\n  [key: string]: T\n}", "key") == gtKey
    check kindOf("type T = [a: string, b: number]", "a") == gtKey
    check kindOf("let t: [type: string]", "type") == gtKey

  test "a brace in the type parameters keeps the class body":
    check kindOf("class A<T extends {}> {\n  delete(k) {}\n}", "delete") ==
      gtFunctionName

  test "a regular expression does not open brackets":
    check kindOf("x = /a?/\nlet y: number = 1", "y") == gtKey

  test "members after an optional method are keys":
    check kindOf("interface I {\n  foo?()\n  bar: number\n}", "bar") == gtKey
    check kindOf("class A {\n  foo?() {}\n  bar: number\n}", "bar") == gtKey
    check kindOf("function f(a?, b?) {}\nconst o = { c: 1 }", "c") == gtKey

  test "division after a non-null assertion is division":
    check kindOf("const w = this.width! / 2 + h / 2", "/") == gtOperator
    check kindOf("x = y as number / 2 / 3", "/") == gtOperator

  test "a regular expression after a prefix not":
    check kindOf("if (!/a/.test(s)) {}", "/a/") == gtRegularExpression

suite "syntax_typescript - keyword and builtin tables":
  test "module stays a keyword in TypeScript":
    check kindOf("declare module 'x' {}", "module") == gtKeyword

  test "global stays a keyword in TypeScript":
    check kindOf("declare global { }", "global") == gtKeyword
    check kindOf("declare global\n{ }", "global") == gtKeyword

  test "module in older declarations stays a keyword":
    check kindOf("declare module Foo.Bar {}", "module") == gtKeyword
    check kindOf("module Foo {}", "module") == gtKeyword

  test "module and global as values are special variables":
    check kindOf("module.exports = foo", "module") == gtSpecialVar
    check kindOf("global.fetch = mock", "global") == gtSpecialVar
    check kindOf("global?.fetch(x)", "global") == gtSpecialVar

  test "parameter names that are globals are keys":
    check kindOf("function f(process: P) {}", "process") == gtKey
    check kindOf("function f(a, process: P) {}", "process") == gtKey

  test "type as an object key is a key":
    check kindOf("const a = { type: 'x' }", "type") == gtKey

  test "module as an object key is a key":
    check kindOf("const c = { module: 1 }", "module") == gtKey

  test "global functions are builtins":
    check kindOf("parseInt(s)", "parseInt") == gtBuiltin

  test "host globals are special variables":
    check kindOf("console.log(x)", "console") == gtSpecialVar

  test "words that are not TypeScript keywords are plain identifiers":
    for word in ["byte", "int", "goto", "pass", "constructor"]:
      check kindOf("let " & word & " = 1", word) == gtIdentifier

  test "module and global without a dot after them stay keywords":
    # Telling other values from declarations needs a syntax tree.
    check kindOf("(global as any).x = 1", "global") == gtKeyword
    check kindOf("import module from 'node:module'", "module") == gtKeyword
    check kindOf("class A {\n  module = 1\n}", "module") == gtKeyword

  test "import attributes are an object":
    check kindOf("import j from './a.json' with { type: 'json' }", "type") == gtKey

  test "declarations after a line without a semicolon stay keywords":
    check kindOf(
      "declare module 'x' {\n  export function f(): void\n  global {\n  }\n}", "global"
    ) == gtKeyword
    check kindOf("import x from 'y'\nmodule Foo {}", "module") == gtKeyword
    check kindOf("export const x = 1\nmodule Foo {}", "module") == gtKeyword

  test "a builtin after a line-end question mark is not a key":
    check kindOf("const C = isMap?\n  Map : Set", "Map") == gtBuiltinType

  test "globals in generic arguments keep their class":
    check kindOf("interface I { m: Record<string, Promise<void>> }", "Promise") ==
      gtBuiltinType
    check kindOf("class A { cache = new Map<string, Array<number>>() }", "Array") ==
      gtBuiltinType
    check kindOf("type T = { a: Map<string, undefined> }", "undefined") == gtBoolean

  test "module in a dotted declaration stays a keyword":
    check kindOf("module Foo.Bar {}", "module") == gtKeyword

  test "object is a type keyword":
    check kindOf("let o: object = {}", "object") == gtKeyword
