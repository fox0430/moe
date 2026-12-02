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

import std/[unittest, sequtils]

import ../src/moepkg/syntax/[tokenizer, syntax_javascript]
import syntax_tokenizer_test_helper

suite "syntaxjavascript - javaScriptkeywords constant":
  test "javaScriptkeywords contains declaration keywords":
    check "var" in javaScriptkeywords
    check "let" in javaScriptkeywords
    check "const" in javaScriptkeywords
    check "function" in javaScriptkeywords
    check "class" in javaScriptkeywords

  test "javaScriptkeywords contains control flow keywords":
    check "if" in javaScriptkeywords
    check "else" in javaScriptkeywords
    check "switch" in javaScriptkeywords
    check "case" in javaScriptkeywords
    check "for" in javaScriptkeywords
    check "while" in javaScriptkeywords
    check "do" in javaScriptkeywords
    check "break" in javaScriptkeywords
    check "continue" in javaScriptkeywords
    check "return" in javaScriptkeywords

  test "javaScriptkeywords contains type keywords":
    check "typeof" in javaScriptkeywords
    check "instanceof" in javaScriptkeywords
    check "new" in javaScriptkeywords
    check "delete" in javaScriptkeywords
    check "void" in javaScriptkeywords

  test "javaScriptkeywords contains module keywords":
    check "import" in javaScriptkeywords
    check "from" in javaScriptkeywords

  test "javaScriptBuiltinTypes contains built-in objects":
    check "Array" in javaScriptBuiltinTypes
    check "Object" in javaScriptBuiltinTypes
    check "String" in javaScriptBuiltinTypes
    check "Number" in javaScriptBuiltinTypes
    check "Boolean" in javaScriptBuiltinTypes
    check "Function" in javaScriptBuiltinTypes
    check "Promise" in javaScriptBuiltinTypes
    check "Map" in javaScriptBuiltinTypes
    check "Set" in javaScriptBuiltinTypes
    check "JSON" notin javaScriptBuiltinTypes
    check "RegExp" in javaScriptBuiltinTypes
    check "Error" in javaScriptBuiltinTypes
    check "Date" in javaScriptBuiltinTypes

  test "namespace objects are special variables, not builtin types":
    for word in ["Atomics", "Intl", "JSON", "Math", "Reflect"]:
      check word in javaScriptSpecialVars
      check word notin javaScriptBuiltinTypes

  test "host globals are special variables, not keywords":
    for word in ["console", "document", "window", "globalThis", "arguments"]:
      check word in javaScriptSpecialVars
      check word notin javaScriptkeywords

  test "javaScriptBuiltinTypes contains typed arrays":
    check "Int8Array" in javaScriptBuiltinTypes
    check "Int16Array" in javaScriptBuiltinTypes
    check "Int32Array" in javaScriptBuiltinTypes
    check "Uint8Array" in javaScriptBuiltinTypes
    check "Uint16Array" in javaScriptBuiltinTypes
    check "Uint32Array" in javaScriptBuiltinTypes
    check "Float32Array" in javaScriptBuiltinTypes
    check "Float64Array" in javaScriptBuiltinTypes

suite "syntaxjavascript - javaScriptNextToken keywords":
  test "if keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("if")
    g.javaScriptNextToken()
    check g.kind == gtKeyword
    check g.length == 2

  test "for keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("for")
    g.javaScriptNextToken()
    check g.kind == gtKeyword
    check g.length == 3

suite "syntaxjavascript - javaScriptNextToken identifiers":
  test "dollar prefix identifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$element")
    g.javaScriptNextToken()
    check g.kind == gtIdentifier
    check g.length == 8

let javascriptMode = SyntaxMode(name: "javascript", nextToken: javaScriptNextToken)

suite "syntaxjavascript - method names":
  test "no word is in two word tables":
    # `jsLikeGetKeyword` returns the first table that matches.
    let tables = [
      javaScriptBooleans.toSeq, javaScriptBuiltins.toSeq, javaScriptBuiltinTypes.toSeq,
      javaScriptSpecialVars.toSeq,
    ]
    for i in 0 ..< tables.len:
      for j in i + 1 ..< tables.len:
        for word in tables[i]:
          check word notin tables[j]
      for word in tables[i]:
        check word notin javaScriptkeywords

suite "syntaxjavascript - javaScriptNextToken complete code":
  test "simple function":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("function add(a, b) { return a + b; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # function, return
    check gtFunctionName in tokens # add
    check gtIdentifier in tokens # a, b
    check gtPunctuation in tokens # (, ), {, }, ,, ;
    check gtOperator in tokens # +

  test "arrow function":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("const add = (a, b) => a + b")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # const
    check gtIdentifier in tokens # add, a, b
    check gtOperator in tokens # =, =>, +

  test "variable declarations":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("let x = 10;\nconst y = \"hello\";")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # let, const
    check gtDecNumber in tokens # 10
    check gtStringLit in tokens # "hello"
    check gtIdentifier in tokens # x, y

  test "async function":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("async function fetchData() { await fetch(url); }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # async, function, await
    check gtFunctionName in tokens # fetchData

  test "class definition":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("class MyClass { constructor() {} }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # class
    check gtIdentifier in tokens # MyClass

  test "object literal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("const obj = { name: \"test\", value: 42 };")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # const
    check gtKey in tokens # name, value
    check gtStringLit in tokens # "test"
    check gtDecNumber in tokens # 42

  test "comment preservation":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x // comment\ny")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtComment in tokens
    check tokens.len >= 3 # at least x, comment, y

suite "syntaxjavascript - javaScriptNextToken edge cases":
  test "string terminated by newline for double quotes":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello\nworld\"")
    g.javaScriptNextToken()
    check g.kind == gtStringLit
    # String is terminated at newline
    check g.length == 6

  test "single quoted string allows newline":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("'hello\nworld'")
    g.javaScriptNextToken()
    check g.kind == gtStringLit
    # Single quoted string allows newline continuation

suite "syntaxjavascript - javaScriptNextToken template literal interpolation":
  test "template literal with multiple interpolations":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`${a} and ${b}`")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtLongStringLit in tokens
    check gtOperator in tokens # ${ and }
    check gtIdentifier in tokens # a, b

suite "syntaxjavascript - javaScriptNextToken brace tracking":
  test "nested braces in template interpolation":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`${obj.name}`")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtLongStringLit in tokens
    check gtIdentifier in tokens # obj, name

suite "syntaxjavascript - javaScriptNextToken compound operators":
  test "increment operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("++")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "decrement operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("--")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "plus equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("+=")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "minus equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("-=")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "multiply equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("*=")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "divide equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/=")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "logical and operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("&&")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "logical or operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("||")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "less than or equal operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<=")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "greater than or equal operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(">=")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

suite "syntaxjavascript - javaScriptNextToken special cases":
  test "division vs comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a / b")

    g.javaScriptNextToken() # a
    check g.kind == gtIdentifier

    g.javaScriptNextToken() # space
    check g.kind == gtWhitespace

    g.javaScriptNextToken() # /
    check g.kind == gtOperator
    check g.length == 1

  test "regex-like division":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x/y/z")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # x, y, z
    check gtOperator in tokens # /

  test "comment after code":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x = 1; // comment")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # x
    check gtOperator in tokens # =
    check gtDecNumber in tokens # 1
    check gtPunctuation in tokens # ;
    check gtComment in tokens # // comment

suite "syntaxjavascript - javaScriptNextToken modern JavaScript":
  test "destructuring assignment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("const { a, b } = obj")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # const
    check gtPunctuation in tokens # {, ,, }
    check gtIdentifier in tokens # a, b, obj

  test "array destructuring":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("const [x, y] = arr")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # const
    check gtPunctuation in tokens # [, ,, ]
    check gtIdentifier in tokens # x, y, arr

  test "optional chaining":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("obj?.prop?.method?.()")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # obj, prop, method
    check gtOperator in tokens # ?.

  test "nullish coalescing":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x ?? defaultValue")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # x, defaultValue
    check gtOperator in tokens # ??

suite "syntaxjavascript - javaScriptNextToken number edge cases":
  test "float starting with zero":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0.5")
    g.javaScriptNextToken()
    check g.kind == gtFloatNumber
    check g.length == 3

  test "float ending with dot":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("5.")
    g.javaScriptNextToken()
    check g.kind == gtFloatNumber
    check g.length == 2

suite "syntaxjavascript - javaScriptNextToken strings in JSX mode":
  proc lastString(src: string): string =
    var buf = src
    var g: GeneralTokenizer
    g.initGeneralTokenizer(buf)
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      if g.kind == gtStringLit:
        result = buf[g.start ..< g.start + g.length]

  test "an escaped quote stays in the string":
    check lastString("for (i=0;i<n;i++) s = \"\\\"\"; foo(i);") == "\"\\\"\""

  test "a string after a JSX element keeps its escape":
    check lastString("const x = <div/>;\nconst s = \"a\\\"b\"; foo();") == "\"a\\\"b\""

  test "a backslash does not carry a string past the end of the line":
    check lastString("const x = <a y=\"b\\\nc") == "\"b\\"

suite "syntaxjavascript - javaScriptNextToken template literal advanced":
  test "template literal with dollar sign not interpolation":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`$100`")
    g.javaScriptNextToken()
    check g.kind == gtLongStringLit
    check g.length == 6

  test "template literal continuation state":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`hello ${")

    g.javaScriptNextToken() # `hello
    check g.kind == gtLongStringLit

    g.javaScriptNextToken() # ${
    check g.kind == gtOperator
    check g.length == 2

  test "template literal nested object in interpolation":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`${({a: 1})}`")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtLongStringLit in tokens
    check gtPunctuation in tokens # {, }
    check gtKey in tokens # a
    check gtDecNumber in tokens # 1

  test "template literal with escaped dollar":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`\\${notInterpolation}`")
    g.javaScriptNextToken()
    check g.kind == gtLongStringLit

  test "nested template literals":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`outer ${`inner`} outer`")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    # Should have multiple gtLongStringLit tokens
    var stringLitCount = 0
    for t in tokens:
      if t == gtLongStringLit:
        inc stringLitCount
    check stringLitCount >= 3

  test "template literal interpolation with function call":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`${fn()}`")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtLongStringLit in tokens
    check gtFunctionName in tokens # fn
    check gtPunctuation in tokens # (, )

suite "syntaxjavascript - javaScriptNextToken string edge cases":
  test "single quoted string with escaped quote":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("'test\\'more'")
    g.javaScriptNextToken()
    check g.kind == gtStringLit

  test "string with unicode escape":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"\\u0041\"")
    g.javaScriptNextToken()
    check g.kind == gtStringLit

  test "string with hex escape":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"\\x41\"")
    g.javaScriptNextToken()
    check g.kind == gtStringLit

  test "string with backslash at end":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"test\\")
    g.javaScriptNextToken()
    check g.kind == gtStringLit

suite "syntaxjavascript - javaScriptNextToken comment edge cases":
  test "block comment with asterisks":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/****/")
    g.javaScriptNextToken()
    check g.kind == gtDocLongComment
    check g.length == 6

  test "block comment with nested slash":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* a / b */")
    g.javaScriptNextToken()
    check g.kind == gtLongComment

  test "block comment with slash asterisk inside":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* test /* not nested */")
    g.javaScriptNextToken()
    check g.kind == gtLongComment

  test "unterminated block comment at EOF":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* no end")
    g.javaScriptNextToken()
    check g.kind == gtLongComment

suite "syntaxjavascript - javaScriptNextToken operator edge cases":
  test "question mark operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("?")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "bitwise operators":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("&")
    g.javaScriptNextToken()
    check g.kind == gtOperator

  test "bitwise xor":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("^")
    g.javaScriptNextToken()
    check g.kind == gtOperator

  test "bitwise not":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("~")
    g.javaScriptNextToken()
    check g.kind == gtOperator

  test "modulo operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("%")
    g.javaScriptNextToken()
    check g.kind == gtOperator

  test "exponentiation operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("**")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "left shift operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<<")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "right shift operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(">>")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "unsigned right shift operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(">>>")
    g.javaScriptNextToken()
    check g.kind == gtOperator
    check g.length == 3

suite "syntaxjavascript - javaScriptNextToken gtNone handling":
  test "unknown character":
    var g: GeneralTokenizer
    # Using a character that's not handled
    g.initGeneralTokenizer("#")
    g.javaScriptNextToken()
    check g.kind == gtNone

  test "at sign":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("@")
    g.javaScriptNextToken()
    check g.kind == gtOperator

suite "syntaxjavascript - javaScriptNextToken complete JavaScript code":
  test "ES6 module syntax":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("import { foo } from 'module';")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # import, from
    check gtPunctuation in tokens # {, }, ;
    check gtIdentifier in tokens # foo
    check gtStringLit in tokens # 'module'

  test "export default":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("export default function() {}")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # export, default, function

  test "for...of loop":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("for (const x of items) {}")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # for, const, of
    check gtIdentifier in tokens # x, items

  test "try catch finally":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("try { x } catch (e) { y } finally { z }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # try, catch, finally

  test "switch case default":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("switch (x) { case 1: break; default: return; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # switch, case, default, break, return

suite "syntaxjavascript - javaScriptBuiltinTypes constant":
  test "javaScriptBuiltinTypes contains built-in objects":
    check "Array" in javaScriptBuiltinTypes
    check "Object" in javaScriptBuiltinTypes
    check "String" in javaScriptBuiltinTypes
    check "Number" in javaScriptBuiltinTypes
    check "Boolean" in javaScriptBuiltinTypes
    check "Function" in javaScriptBuiltinTypes
    check "Promise" in javaScriptBuiltinTypes
    check "Map" in javaScriptBuiltinTypes
    check "Set" in javaScriptBuiltinTypes
    check "JSON" notin javaScriptBuiltinTypes
    check "RegExp" in javaScriptBuiltinTypes
    check "Error" in javaScriptBuiltinTypes
    check "Date" in javaScriptBuiltinTypes
    check "Symbol" in javaScriptBuiltinTypes

  test "javaScriptBuiltinTypes contains typed arrays":
    check "Int8Array" in javaScriptBuiltinTypes
    check "Int16Array" in javaScriptBuiltinTypes
    check "Int32Array" in javaScriptBuiltinTypes
    check "Uint8Array" in javaScriptBuiltinTypes
    check "Uint16Array" in javaScriptBuiltinTypes
    check "Uint32Array" in javaScriptBuiltinTypes
    check "Float32Array" in javaScriptBuiltinTypes
    check "Float64Array" in javaScriptBuiltinTypes

suite "syntaxjavascript - javaScriptNextToken builtin tokens":
  test "Array is a builtin type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("Array")
    g.javaScriptNextToken()
    check g.kind == gtBuiltinType
    check g.length == 5

suite "syntaxjavascript - context":
  test "a name after a dot is a property, also across lines":
    check javascriptMode.kindOf("p.catch(f)", "catch") == gtFunctionName
    check javascriptMode.kindOf("p.\n  catch(f)", "catch") == gtFunctionName
    check javascriptMode.kindOf("p\n  .delete(k)", "delete") == gtFunctionName
    check javascriptMode.kindOf("a?.delete(k)", "delete") == gtFunctionName
    check javascriptMode.kindOf("o.static", "static") == gtIdentifier

  test "a name before the colon of a ternary is not a key":
    check javascriptMode.kindOf("y = ok ? foo : c", "foo") == gtIdentifier
    check javascriptMode.kindOf("y = ok ? Array : Map", "Array") == gtBuiltinType
    check javascriptMode.kindOf("y = ok ?\n  true :\n  false", "true") == gtBoolean
    check javascriptMode.kindOf("y = ok ? 'a' : 'b'", "'a'") == gtStringLit

  test "keywords as object keys are keys":
    check javascriptMode.kindOf("x = { static: 1 }", "static") == gtKey
    check javascriptMode.kindOf("x = { a: 1, default: 2 }", "default") == gtKey
    check javascriptMode.kindOf("const { default: Foo } = m", "default") == gtKey
    check javascriptMode.kindOf("f({\n  delete: 1 })", "delete") == gtKey
    check javascriptMode.kindOf("x = {\n  a: 1,\n  window: 2 }", "window") == gtKey

  test "keywords as method names are method names":
    check javascriptMode.kindOf("class A {\n  delete(k) {}\n}", "delete") ==
      gtFunctionName
    check javascriptMode.kindOf("x = { catch(e) {} }", "catch") == gtFunctionName
    check javascriptMode.kindOf("class A {\n  static delete(k) {}\n}", "delete") ==
      gtFunctionName

  test "switch labels stay keywords":
    check javascriptMode.kindOf("switch (x) {\n  default:\n    break\n}", "default") ==
      gtKeyword
    check javascriptMode.kindOf(
      "switch (x) {\n  case 1: f(); break\n  default: g()\n}", "default"
    ) == gtKeyword
    check javascriptMode.kindOf(
      "switch (x) {\n  case 1: {\n  }\n  default: g()\n}", "default"
    ) == gtKeyword

  test "statements in blocks are not members":
    check javascriptMode.kindOf("if (a) {\n  delete o.x\n}", "delete") == gtKeyword
    check javascriptMode.kindOf("const f = () => {\n  return 1\n}", "return") ==
      gtKeyword
    check javascriptMode.kindOf("function f() {\n  if (a) {}\n}", "if") == gtKeyword

  test "objects in template interpolations and JSX expressions":
    check javascriptMode.kindOf("`${ { static: 1 } }`", "static") == gtKey
    check javascriptMode.kindOf("<div style={{ static: 1 }} />", "static") == gtKey

  test "labels stay keys":
    check javascriptMode.kindOf("outer: for (;;) {}", "outer") == gtKey

  test "calls in arguments inside an object are not members":
    check javascriptMode.kindOf("x = { a: f(y, Number(z)) }", "Number") == gtBuiltinType
    check javascriptMode.kindOf("x = { a: f(y, function(z) {}) }", "function") ==
      gtKeyword
    check javascriptMode.kindOf("x = { a: [1, delete(o)] }", "delete") == gtKeyword

  test "an arrow body in a statement head keeps the head's body":
    check javascriptMode.kindOf(
      "switch (f(x => { return 1 })) {\n  default: g()\n}", "default"
    ) == gtKeyword
    check javascriptMode.kindOf(
      "class A extends mixin(() => { return 1 }) {\n  delete(k) {}\n}", "delete"
    ) == gtFunctionName

  test "a ternary with an object in a branch":
    check javascriptMode.kindOf("y = c ? { static: 1 } : d", "static") == gtKey
    check javascriptMode.kindOf("y = c ? a > b : d", "b") == gtIdentifier
    check javascriptMode.kindOf("x = { a: c ? d : e, static: 1 }", "static") == gtKey

  test "a case label with a ternary":
    check javascriptMode.kindOf(
      "switch (x) {\n  case a ? b : c: f()\n  default: g()\n}", "default"
    ) == gtKeyword

  test "labels after a line without a semicolon are keys":
    check javascriptMode.kindOf("f()\nouter: for (;;) {}", "outer") == gtKey

  test "regular expression literals":
    check javascriptMode.kindOf("const re = /[{]/g", "/[{]/g") == gtRegularExpression
    check javascriptMode.kindOf("if (/\\(/.test(s)) {}", "/\\(/") == gtRegularExpression
    check javascriptMode.kindOf(
      "const re = /[{]/\nfunction g() {\n  if(a) {}\n}\nif(b) {}", "if"
    ) == gtKeyword
    check javascriptMode.kindOf("x = a / b / c", "/") == gtOperator
    check javascriptMode.kindOf("x = f(a) / 2", "/") == gtOperator
    check javascriptMode.kindOf("x = a /= 2", "/=") == gtOperator
    check javascriptMode.kindOf("return /x/", "/x/") == gtRegularExpression

  test "an unclosed regular expression is a division":
    check javascriptMode.kindOf("x = (/ 2", "/") == gtOperator

  test "constructor in a class body is a method name":
    check javascriptMode.kindOf("class A {\n  constructor(x) {}\n}", "constructor") ==
      gtFunctionName

  test "a slash after a JSX expression is text, not a regular expression":
    check javascriptMode.kindOf("const x = <p>{a} / {b}</p>", "/ {b}</p") == gtEof

  test "division after postfix operators and values is division":
    check javascriptMode.kindOf("x = i++ / 2 + j / 3", "/") == gtOperator
    check javascriptMode.kindOf("x = total$ / 2", "/") == gtOperator
    check javascriptMode.kindOf("x = window / 2 / b", "/") == gtOperator
    check javascriptMode.kindOf("x = {} / 2", "/") == gtOperator

  test "a regular expression after operators and keywords":
    check javascriptMode.kindOf("x = (/a/).test(s)", "/a/") == gtRegularExpression
    check javascriptMode.kindOf("if (typeof /a/ === 'x') {}", "/a/") ==
      gtRegularExpression
    check javascriptMode.kindOf("f(a, /b/)", "/b/") == gtRegularExpression

  test "a class keyword that gets no body does not take a later one":
    check javascriptMode.kindOf(
      "const el = foo.class\nfunction g() {\n  if(a) {}\n}", "if"
    ) == gtKeyword
    check javascriptMode.kindOf(
      "x = class_ = 1\nclass\nfunction g() {\n  if(a) {}\n}", "if"
    ) == gtKeyword
    check javascriptMode.kindOf(
      "class A {\n  switch = 1\n  m() {\n    if(a) {}\n  }\n}", "if"
    ) == gtKeyword

  test "an unfinished case label does not stop keys":
    check javascriptMode.kindOf("switch (x) {\n  case\n}\nconst o = { a: 1 }", "a") ==
      gtKey
    check javascriptMode.kindOf("switch (x) {\n  case f({a: 1}): {\n  }\n}", "a") ==
      gtKey

  test "a regular expression after a prefix operator":
    check javascriptMode.kindOf("if (!/\\{/.test(s)) {}", "/\\{/") == gtRegularExpression
    check javascriptMode.kindOf("x =/a/", "/a/") == gtRegularExpression
    check javascriptMode.kindOf(
      "function f(s) {\n  if (!/\\{/.test(s)) return\n}\nif(x) {}", "if"
    ) == gtKeyword

  test "a ternary colon right after an operator":
    check javascriptMode.kindOf("x = cond ? i++: j\nouter: for (;;) {}", "outer") ==
      gtKey

  test "a labeled block holds statements":
    check javascriptMode.kindOf("foo: {\n  if(a) break foo\n}", "if") == gtKeyword
    check javascriptMode.kindOf("label: {\n  break label\n}\n/re/.test(x)", "/re/") ==
      gtRegularExpression

  test "no context is left after a switch":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(
      "function f() {\n  switch (x) {\n    case 1: break\n  }\n}\nconst a = 1"
    )
    while true:
      g.javaScriptNextToken()
      if g.kind == gtEof:
        break
    check g.lang.jslike.braces == ""
    check g.lang.jslike.nextBrace == '\0'
    check g.lang.jslike.nextBraceAt == 0
    check not g.lang.jslike.inCaseLabel
    check g.lang.jslike.caseLabelAt == 0

suite "syntaxjavascript - keyword and builtin tables":
  test "constructors are builtin types, namespace objects special variables":
    check javascriptMode.kindOf("new Array(3)", "Array") == gtBuiltinType
    check javascriptMode.kindOf("Symbol('a')", "Symbol") == gtBuiltinType
    check javascriptMode.kindOf("Buffer.from(s)", "Buffer") == gtBuiltinType
    for word in ["Math", "Reflect", "Intl", "Atomics"]:
      check javascriptMode.kindOf(word & ".x", word) == gtSpecialVar

  test "global functions are builtins":
    for word in ["parseInt", "parseFloat", "isNaN", "eval", "encodeURIComponent"]:
      check javascriptMode.kindOf(word & "(x)", word) == gtBuiltin
    check javascriptMode.kindOf("[].map(parseInt)", "parseInt") == gtBuiltin

  test "JSON is a special variable, not a builtin":
    check javascriptMode.kindOf("JSON.parse(s)", "JSON") == gtSpecialVar

  test "host globals are special variables":
    for word in [
      "console", "window", "document", "globalThis", "module", "global", "process"
    ]:
      check javascriptMode.kindOf(word & ".x", word) == gtSpecialVar

  test "this and super are special variables":
    check javascriptMode.kindOf("return this.x", "this") == gtSpecialVar
    check javascriptMode.kindOf("super(a)", "super") == gtSpecialVar

  test "NaN and Infinity are constants":
    check javascriptMode.kindOf("x = NaN", "NaN") == gtBoolean
    check javascriptMode.kindOf("x = Infinity", "Infinity") == gtBoolean

  test "missing reserved words are keywords":
    for word in ["extends", "with", "debugger"]:
      check javascriptMode.kindOf(word & " ", word) == gtKeyword

  test "words that are not JavaScript keywords are plain identifiers":
    for word in ["byte", "int", "char", "goto", "pass", "except", "or", "is", "onclick"]:
      check javascriptMode.kindOf("let " & word & " = 1", word) == gtIdentifier

  test "constructor and fetch are ordinary names":
    check javascriptMode.kindOf("constructor(a) {}", "constructor") == gtFunctionName
    check javascriptMode.kindOf("fetch(url)", "fetch") == gtFunctionName

  test "host DOM names are not builtins":
    for word in ["Node", "Text", "Comment", "Element", "WebAssembly"]:
      check javascriptMode.kindOf("x = " & word, word) == gtIdentifier

  test "names after a dot are properties":
    check javascriptMode.kindOf("arr.with(0, 1)", "with") == gtFunctionName
    check javascriptMode.kindOf("config.module.rules", "module") == gtIdentifier
    check javascriptMode.kindOf("f(...arguments)", "arguments") == gtSpecialVar

  test "special variables and builtins used as object keys are keys":
    check javascriptMode.kindOf("x = { module: { rules: [] } }", "module") == gtKey
    check javascriptMode.kindOf("x = { exports: 1 }", "exports") == gtKey
    check javascriptMode.kindOf("x = { JSON: 1, Array: 2 }", "Array") == gtKey
    check javascriptMode.kindOf("switch (x) { default: break }", "default") == gtKeyword

  test "a name after a dot and blanks is a property":
    check javascriptMode.kindOf("obj. delete(k)", "delete") == gtFunctionName

  test "globals in a ternary keep their class":
    check javascriptMode.kindOf("const r = ok ? Array : Map", "Array") == gtBuiltinType
    check javascriptMode.kindOf("const g = w ? window : global", "window") ==
      gtSpecialVar

  test "a key on its own line is a key":
    check javascriptMode.kindOf("x = {\n  module: {", "module") == gtKey

  test "a global at the start of a ternary line keeps its class":
    check javascriptMode.kindOf("y = cond ?\n  window : global", "window") ==
      gtSpecialVar

  test "keywords and constants used as object keys are keys":
    check javascriptMode.kindOf("x = { extends: ['x'] }", "extends") == gtKey
    check javascriptMode.kindOf("x = { with: 1, debugger: 2 }", "with") == gtKey
    check javascriptMode.kindOf("const o = { NaN: 1 }", "NaN") == gtKey

  test "methods named after new keywords are method names":
    check javascriptMode.kindOf("class Arr {\n  with(i, v) {}\n}", "with") ==
      gtFunctionName

  test "globals followed by a colon keep their class outside keys":
    # Labels named after globals are not told apart.
    check javascriptMode.kindOf("process: for (;;) {}", "process") == gtSpecialVar
    check javascriptMode.kindOf("switch (x) { case process: break }", "process") ==
      gtSpecialVar
    check javascriptMode.kindOf("const r = ok ? process : 0", "process") == gtSpecialVar

  test "globals are colored by name, also as member names":
    # Only after `.` and before `:` does the context decide.
    check javascriptMode.kindOf("class A {\n  process = 1\n}", "process") == gtSpecialVar
    check javascriptMode.kindOf("class A { static Proxy = 1 }", "Proxy") == gtBuiltinType
    check javascriptMode.kindOf("class A { x = process.env }", "process") == gtSpecialVar
    check javascriptMode.kindOf("if (x) { console.log(1) }", "console") == gtSpecialVar

  test "a regular expression after debugger":
    check javascriptMode.kindOf("debugger\n/foo/.test(s)", "/foo/") ==
      gtRegularExpression

  test "constants followed by a colon at a statement start are not labels":
    check javascriptMode.kindOf("x = 1;\ntrue: 1", "true") == gtBoolean
