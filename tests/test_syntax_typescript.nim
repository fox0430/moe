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

import ../src/moepkg/syntax/[tokenizer, syntax_typescript]
from ../src/moepkg/syntax/syntax_jslike import jsHolds, JsHolds
import syntax_tokenizer_test_helper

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
  test "PascalCase identifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("MyClassName")
    g.typescriptNextToken()
    check g.kind == gtIdentifier
    check g.length == 11

let typescriptMode = SyntaxMode(name: "typescript", nextToken: typescriptNextToken)

suite "syntax_typescript - method names":
  test "no keyword is in a word table matched before keywords":
    # `module` and `global` are both keywords and special variables on purpose.
    for table in [
      typescriptBooleans.toSeq, typescriptBuiltins.toSeq, typescriptBuiltinTypes.toSeq
    ]:
      for word in table:
        check word notin typescriptKeywords

suite "syntax_typescript - typescriptNextToken object keys":
  test "identifier followed by optional property marker is key":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("name?:")
    g.typescriptNextToken()
    check g.kind == gtKey
    check g.length == 4

suite "syntax_typescript - typescriptNextToken BigInt numbers":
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

suite "syntax_typescript - typescriptNextToken operators":
  test "division-assignment is a single operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/= 2")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "non-null assertion operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("!")
    g.typescriptNextToken()
    check g.kind == gtOperator
    check g.length == 1

suite "syntax_typescript - typescriptNextToken template literal interpolation":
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

suite "syntax_typescript - typescriptNextToken builtin tokens":
  test "Object is a builtin type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("Object")
    g.typescriptNextToken()
    check g.kind == gtBuiltinType
    check g.length == 6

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

suite "syntax_typescript - context":
  test "members of a type literal after a semicolon are keys":
    check typescriptMode.kindOf("let o: { a: string; type: string }", "type") == gtKey

  test "members after a modifier are keys":
    check typescriptMode.kindOf("class A {\n  private type: string\n}", "type") == gtKey
    check typescriptMode.kindOf("let o: { readonly type: string }", "type") == gtKey
    check typescriptMode.kindOf("interface I {\n  type: string\n}", "type") == gtKey

  test "parameter names are keys":
    check typescriptMode.kindOf("function f(a, type: P) {}", "type") == gtKey
    check typescriptMode.kindOf("function f(x: P) {}", "x") == gtKey

  test "a name in a ternary is not a key":
    check typescriptMode.kindOf("const y = ok ? foo : c", "foo") == gtIdentifier

  test "type is a keyword in statements":
    check typescriptMode.kindOf("type A = { a: 1 }", "type") == gtKeyword
    check typescriptMode.kindOf("function f(): { a: 1 } {\n  type B = 1\n}", "type") ==
      gtKeyword

  test "members without separators are keys":
    check typescriptMode.kindOf("interface I {\n  a: string\n  b: number\n}", "b") ==
      gtKey
    check typescriptMode.kindOf("class A {\n  a = 1\n  b: number\n}", "b") == gtKey
    check typescriptMode.kindOf("class A {\n  @Input() name: string\n}", "name") == gtKey

  test "declared variables with a type are keys":
    check typescriptMode.kindOf("let x: number = 1", "x") == gtKey
    check typescriptMode.kindOf("let a: A, b: B", "b") == gtKey

  test "a body after a keyword return type holds statements":
    check typescriptMode.kindOf("function f(): void {\n  if(a) {}\n}", "if") == gtKeyword
    check typescriptMode.kindOf(
      "class A {\n  m(): boolean {\n    for(;;) {}\n  }\n}", "for"
    ) == gtKeyword

  test "a body after generics holds what its head says":
    check typescriptMode.kindOf("class A<T> {\n  m() {\n    catch(e)\n  }\n}", "catch") ==
      gtKeyword
    check typescriptMode.kindOf("class A<T> {\n  delete(k) {}\n}", "delete") ==
      gtFunctionName
    check typescriptMode.kindOf("function f(): Promise<T> {\n  if(a) {}\n}", "if") ==
      gtKeyword
    check typescriptMode.kindOf(
      "interface I<T> {\n  a: T\n}\nfunction f() {\n  if(x) {}\n}", "if"
    ) == gtKeyword

  test "optional members and parameters":
    check typescriptMode.kindOf("let o: { a?: string; type?: string }", "type") == gtKey
    check typescriptMode.kindOf("function f(a?, type?: P) {}", "type") == gtKey

  test "parameter names after modifiers, spreads and decorators are keys":
    check typescriptMode.kindOf(
      "constructor(private readonly http: HttpClient) {}", "http"
    ) == gtKey
    check typescriptMode.kindOf("function f(...rest: string[]) {}", "rest") == gtKey
    check typescriptMode.kindOf("constructor(@Inject(T) foo: Foo) {}", "foo") == gtKey
    check typescriptMode.kindOf("constructor(private type: T) {}", "type") == gtKey

  test "index signatures and tuple labels are keys":
    check typescriptMode.kindOf("interface I {\n  [key: string]: T\n}", "key") == gtKey
    check typescriptMode.kindOf("type T = [a: string, b: number]", "a") == gtKey
    check typescriptMode.kindOf("let t: [type: string]", "type") == gtKey

  test "a brace in the type parameters keeps the class body":
    check typescriptMode.kindOf("class A<T extends {}> {\n  delete(k) {}\n}", "delete") ==
      gtFunctionName

  test "a regular expression does not open brackets":
    check typescriptMode.kindOf("x = /a?/\nlet y: number = 1", "y") == gtKey

  test "members after an optional method are keys":
    check typescriptMode.kindOf("interface I {\n  foo?()\n  bar: number\n}", "bar") ==
      gtKey
    check typescriptMode.kindOf("class A {\n  foo?() {}\n  bar: number\n}", "bar") ==
      gtKey
    check typescriptMode.kindOf("function f(a?, b?) {}\nconst o = { c: 1 }", "c") ==
      gtKey

  test "division after a non-null assertion is division":
    check typescriptMode.kindOf("const w = this.width! / 2 + h / 2", "/") == gtOperator
    check typescriptMode.kindOf("x = y as number / 2 / 3", "/") == gtOperator

  test "a regular expression after a prefix not":
    check typescriptMode.kindOf("if (!/a/.test(s)) {}", "/a/") == gtRegularExpression

suite "syntax_typescript - keyword and builtin tables":
  test "module stays a keyword in TypeScript":
    check typescriptMode.kindOf("declare module 'x' {}", "module") == gtKeyword

  test "global stays a keyword in TypeScript":
    check typescriptMode.kindOf("declare global { }", "global") == gtKeyword
    check typescriptMode.kindOf("declare global\n{ }", "global") == gtKeyword

  test "module in older declarations stays a keyword":
    check typescriptMode.kindOf("declare module Foo.Bar {}", "module") == gtKeyword
    check typescriptMode.kindOf("module Foo {}", "module") == gtKeyword

  test "module and global as values are special variables":
    check typescriptMode.kindOf("module.exports = foo", "module") == gtSpecialVar
    check typescriptMode.kindOf("global.fetch = mock", "global") == gtSpecialVar
    check typescriptMode.kindOf("global?.fetch(x)", "global") == gtSpecialVar

  test "parameter names that are globals are keys":
    check typescriptMode.kindOf("function f(process: P) {}", "process") == gtKey
    check typescriptMode.kindOf("function f(a, process: P) {}", "process") == gtKey

  test "type as an object key is a key":
    check typescriptMode.kindOf("const a = { type: 'x' }", "type") == gtKey

  test "module as an object key is a key":
    check typescriptMode.kindOf("const c = { module: 1 }", "module") == gtKey

  test "global functions are builtins":
    check typescriptMode.kindOf("parseInt(s)", "parseInt") == gtBuiltin

  test "host globals are special variables":
    check typescriptMode.kindOf("console.log(x)", "console") == gtSpecialVar

  test "words that are not TypeScript keywords are plain identifiers":
    for word in ["byte", "int", "goto", "pass", "constructor"]:
      check typescriptMode.kindOf("let " & word & " = 1", word) == gtIdentifier

  test "module and global without a dot after them stay keywords":
    # Telling other values from declarations needs a syntax tree.
    check typescriptMode.kindOf("(global as any).x = 1", "global") == gtKeyword
    check typescriptMode.kindOf("import module from 'node:module'", "module") ==
      gtKeyword
    check typescriptMode.kindOf("class A {\n  module = 1\n}", "module") == gtKeyword

  test "declarations after a line without a semicolon stay keywords":
    check typescriptMode.kindOf(
      "declare module 'x' {\n  export function f(): void\n  global {\n  }\n}", "global"
    ) == gtKeyword
    check typescriptMode.kindOf("import x from 'y'\nmodule Foo {}", "module") ==
      gtKeyword
    check typescriptMode.kindOf("export const x = 1\nmodule Foo {}", "module") ==
      gtKeyword

  test "a builtin after a line-end question mark is not a key":
    check typescriptMode.kindOf("const C = isMap?\n  Map : Set", "Map") == gtBuiltinType

  test "globals in generic arguments keep their class":
    check typescriptMode.kindOf(
      "interface I { m: Record<string, Promise<void>> }", "Promise"
    ) == gtBuiltinType
    check typescriptMode.kindOf(
      "class A { cache = new Map<string, Array<number>>() }", "Array"
    ) == gtBuiltinType
    check typescriptMode.kindOf("type T = { a: Map<string, undefined> }", "undefined") ==
      gtBoolean

  test "module in a dotted declaration stays a keyword":
    check typescriptMode.kindOf("module Foo.Bar {}", "module") == gtKeyword

  test "object is a type keyword":
    check typescriptMode.kindOf("let o: object = {}", "object") == gtKeyword

suite "syntax_typescript - CSS in tagged templates":
  test "Type arguments after the tag":
    for src in [
      "styled.div<Props>`color: red`",
      "styled(Button)<Props>`color: red`",
      "styled.div<{ a: string; b: Array<number> }>`color: red`",
      "styled.div.attrs({})<Props>`color: red`",
      "css<Props>`color: red`",
      "styled.input.attrs<{ $size?: string }>((p) => ({ type: 'text' }))`color: red`",
      # The lexer joins a bracket with the operator after it.
      "styled.div<Foo<A>|B>`color: red`",
      "styled.div<$P>`color: red`",
      "styled.div<Fn<() => void>>`color: red`",
      "styled.div<import('./t').P>`color: red`",
    ]:
      checkpoint src
      check typescriptMode.kindOf(src, "color") == gtKey

  test "styled(Button)<Props> is not JSX":
    let toks = typescriptMode.tokens("styled(Button)<Props>`a: b`")
    check ("<", gtOperator) in toks
    check ("Props", gtIdentifier) in toks

  test "A tag with a blank before the < takes no type arguments":
    check typescriptMode.kindOf("x = flag && css <P>`color: red`", "color") == gtEof

  test "A comparison is not type arguments":
    check typescriptMode.kindOf("css < 3;\n`color: red`", "color") == gtEof
    check typescriptMode.kindOf("css<T>;\n`color: red`", "color") == gtEof

  test "A comparison without a semicolon ends at the next statement":
    let src = "const big = keyframes<limit\nconst Title = styled.h1`\n  color: red;\n`"
    check typescriptMode.kindOf(src, "color") == gtKey
    let assigned = "a = css<limit\nb = styled.h1`color: red`"
    check typescriptMode.kindOf(assigned, "color") == gtKey

  test "Type arguments at the start of a line":
    check typescriptMode.kindOf("styled.div\n<Props>`color: red`", "color") == gtKey

  test "The line state forgets type arguments once they end":
    proc stateAfter(src: string): JsLikeState =
      var g: GeneralTokenizer
      g.initGeneralTokenizer(src)
      while true:
        g.typescriptNextToken
        if g.kind == gtEof:
          return g.lang.jslike

    let plain = stateAfter("x;\n")
    check stateAfter("styled.div<{ a: Array<number> }>`color: red`;\n") == plain
    check stateAfter("css<limit;\n") == plain

suite "syntax_typescript - JSX":
  let tsxMode = SyntaxMode(name: "tsx", nextToken: tsxNextToken)

  test "TypeScript has no JSX":
    check ("<", gtOperator) in typescriptMode.tokens("const b = <string>v;")
    check ("v", gtIdentifier) in typescriptMode.tokens("const b = <string>v;")

  test "Type parameters of an arrow function are no element":
    for src in [
      "const f = <T,>(x: T) => x;\nconst n = 1",
      "const f = <T extends U>(x: T) => x;\nconst n = 1",
    ]:
      checkpoint src
      let toks = tsxMode.tokens(src)
      check ("<", gtOperator) in toks
      check toks[^3 .. ^1] ==
        @[("n", gtIdentifier), ("=", gtOperator), ("1", gtDecNumber)]

  test "Type parameters of an async arrow function are a type":
    for mode in [typescriptMode, tsxMode]:
      # A `<` in an object literal would open an element in TSX.
      for typeParams in [
        "<T extends { f: <U>(u: U) => void }>", "<T, U extends { a?: number }>"
      ]:
        let
          src = "const g = async " & typeParams & "(x: T) => x;\nconst n = 1"
          plain = "const g = " & typeParams & "(x: T) => x;\nconst n = 1"
        checkpoint mode.name & ": " & src
        check mode.tokens(src).filterIt(it[0] notin ["async", " "]) ==
          mode.tokens(plain).filterIt(it[0] != " ")

  test "A generic in a function is no element":
    let toks =
      tsxMode.tokens("function f<T>(a: Array<T>) { return <div/>; }\nconst n = 1")
    check ("div", gtKeyword) in toks
    check toks[^3 .. ^1] == @[
      ("n", gtIdentifier), ("=", gtOperator), ("1", gtDecNumber)
    ]

  test "Type arguments of a tag":
    let toks = tsxMode.tokens(
      "x = <Select<{ id: number }, (a: string) => void> value=\"v\">{y}</Select>;\nn = 1"
    )
    check ("number", gtKeyword) in toks
    check ("value", gtKey) in toks
    check ("\"v\"", gtStringLit) in toks
    check toks[^3 .. ^1] == @[
      ("n", gtIdentifier), ("=", gtOperator), ("1", gtDecNumber)
    ]

  test "More type parameters of an arrow function are no element":
    for src in [
      "const f = <const T,>(x: T) => x;\nconst n = 1",
      "const f = <T = unknown>(x: T) => x;\nconst n = 1",
      "const f = <T extends\n  U>(x: T) => x;\nconst n = 1",
    ]:
      checkpoint src
      let toks = tsxMode.tokens(src)
      check ("<", gtOperator) in toks
      check toks[^3 .. ^1] ==
        @[("n", gtIdentifier), ("=", gtOperator), ("1", gtDecNumber)]

  test "extends as an attribute":
    for src in ["x = <T extends />;", "x = <T extends>a</T>;", "x = <T extends={1} />;"]:
      checkpoint src
      check ("T", gtTypeName) in tsxMode.tokens(src)

  test "A generic function type is no element":
    for src in [
      "interface Api {\n  get: <T>(url: string) => Promise<T>;\n}\nconst n = 1",
      "type Api = {\n  get: <T>(url: string) => Promise<T>;\n};\nconst n = 1",
      "type Fn = <T>(x: T) => T;\nconst n = 1",
      "export type Fn<U> = <T>(x: T) => U;\nconst n = 1",
      "interface Call {\n  <T>(x: T): T;\n}\nconst n = 1",
      "type Ctor = new <T>(x: T) => C<T>;\nconst n = 1",
      "const f: <T>(x: T) => T = id;\nconst n = 1",
      "function g(cb: <T>(x: T) => T): <U>() => U { return h; }\nconst n = 1",
      "class A {\n  f: <T>(x: T) => T;\n}\nconst n = 1",
      "let a: { b: { c: <T>() => T } };\nconst n = 1",
      "type P<T = string> = { cb: <U>(u: U) => void };\nconst n = 1",
      "type P = Base & { render: <T>(x: T) => T };\nconst n = 1",
      "type P = Partial<{ render: <T>(x: T) => T }>;\nconst n = 1",
      "const p = q as { m: <T>() => T };\nconst n = 1",
      "const p = q satisfies Base & { m: <T>() => T };\nconst n = 1",
      "interface I extends J<{ m: <T>() => T }> {}\nconst n = 1",
      "function f<T extends { m: <U>() => U }>() {}\nconst n = 1",
      "let f: (<T>(v: T) => void) | null;\nconst n = 1",
      "type F = A | <T>() => T;\nconst n = 1",
      "type M = Map<K, <T>() => T>;\nconst n = 1",
      "type A = Array<<T>() => T>;\nconst n = 1",
      "type C<T> = T extends string ? <U>() => U : never;\nconst n = 1",
      "type F = () => <T>() => T;\nconst n = 1",
      "type P = {\n  a: number\n  m: <T>() => T\n}\nconst n = 1",
      "const a = 1\ntype F = <T>(x: T) => T\nconst n = 1",
      "type S = { a: number }\ntype F = <T>(x: T) => T\nconst n = 1",
      "let a = f()\ntype O = { a?: string; m: <T>() => T }\nconst n = 1",
      "switch (k) {\n  case 1:\n    type F = <T>() => T\n}\nconst n = 1",
      "switch (k) {\n  case 1:\n    const f: <T>(x: T) => T = id;\n}\nconst n = 1",
      "switch (k) {\n  default:\n    let o: { a?: number; m: <T>() => T } = {};\n}\nconst n = 1",
      "type Error = { at: <T>(x: T) => T }\nconst n = 1",
      "type Map<K> = { m: <T>() => T }\nconst n = 1",
    ]:
      checkpoint src
      let toks = tsxMode.tokens(src)
      check ("<", gtOperator) in toks
      check toks[^3 .. ^1] ==
        @[("n", gtIdentifier), ("=", gtOperator), ("1", gtDecNumber)]

  test "An element where a value starts beside types":
    for src in [
      "const o = { a: <div/> };", "x = c ? <div/> : <span/>;", "type = <div/>;",
      "type A = B;\nconst x = <div/>;", "class A {\n  f = <div/>;\n}",
      "export default <div/>;", "f({ a: <div/> }, (x: T) => <div/>);",
      "x = ok?<span/>:<div/>;", "export type { A } from './a'\nx = { icon: <div/> }",
      "type A = { a: number }\nx = <div/>", "const a: number = <div/>;",
      "f((e: Event): void => <div/>);", "x = { m(): number { return <div/>; } };",
      "x = <a onClick={(e): void => f(<div/>)}/>;", "x = c ? (a) : <div/>;",
      "x = (v as T) ? <span/> : <div/>;", "x = v as boolean ? <span/> : <div/>;",
      "type C<T> = T extends A ? B : C\nx = <div/>", "type\nx = <div/>",
      "x = c ? type : <div/>;", "type in o ? <div/> : 0;",
    ]:
      checkpoint src
      check ("div", gtKeyword) in tsxMode.tokens(src)

  test "The rest of a type after its end":
    let toks = tsxMode.tokens("type C<T> = T extends A ? B : C;")
    check toks[^4 .. ^1] ==
      @[
        ("B", gtIdentifier),
        (":", gtPunctuation),
        ("C", gtIdentifier),
        (";", gtPunctuation),
      ]
    check tsxMode.kindOf("const f = (a: number = 1) => a;", "1") == gtDecNumber
    check tsxMode.kindOf("function f(): void {\n  x = <div/>;\n}", "div") == gtKeyword
    check tsxMode.kindOf("type A = B\ntype C = <T>() => T;\nn = 1", "n") == gtIdentifier

  test "A line that starts with [ or < after a type starts a statement":
    for src in [
      "let x: Node\n[<div/>, <span/>].forEach(f)",
      "let f: F\n<T,>(x: T) => { return <div/>; }",
    ]:
      checkpoint src
      check ("div", gtKeyword) in tsxMode.tokens(src)

  test "A type goes on to the next line with | and the ? of a condition":
    for src in [
      "type F = A\n  | (<T>() => T)\nconst n = 1",
      "type C<T> = T extends string\n  ? <U>() => U\n  : never\nconst n = 1",
    ]:
      checkpoint src
      let toks = tsxMode.tokens(src)
      check ("<", gtOperator) in toks
      check toks[^3 .. ^1] ==
        @[("n", gtIdentifier), ("=", gtOperator), ("1", gtDecNumber)]

  test "Comments in type arguments of a tag":
    let toks =
      tsxMode.tokens("x = <Select<\n  A, // a > b\n  B\n> value={1} />;\nn = 1")
    check ("// a > b", gtComment) in toks
    check ("value", gtKey) in toks
    check toks[^3 .. ^1] == @[
      ("n", gtIdentifier), ("=", gtOperator), ("1", gtDecNumber)
    ]

  test "A grouped return type of an arrow function ends at its arrow":
    for src in [
      "const f = (x: number): (string | null) => { return <div>Don't</div>; };",
      "const f = (): (() => void) => () => { return <div/>; };",
      "arr.map((x): (A | B) => <div/>);", "const f = (): (keyof T)[] => <div/>;",
    ]:
      checkpoint src
      let toks = tsxMode.tokens(src)
      check ("div", gtKeyword) in toks
    check ("Don't", gtNone) in
      tsxMode.tokens("const f = (): (A | B) => { return <div>Don't</div>; };")

  test "A head with no body ends before the next statement":
    let toks = tsxMode.tokens(
      "declare function f(): void\nx = a < b\nfunction h() { return <div/>; }"
    )
    check ("<", gtOperator) in toks
    check ("div", gtKeyword) in toks

suite "syntax_typescript - heads and function types":
  test "A function in a class head leaves the class body":
    check typescriptMode.kindOf(
      "class A extends mixin(function () {}) {\n  delete: number = 1\n}", "delete"
    ) == gtKey

  test "A function in a switch head leaves the switch body":
    check typescriptMode.kindOf(
      "switch (xs.find(function (x) { return x })) {\n  default: break\n}", "break"
    ) == gtKeyword

  test "Parentheses holding parameters make a function type":
    for src in [
      "type F = (A) => B\nconst n = 1", "type F = (\n  a: A,\n) => void\nconst n = 1",
      "type F = (...args: A[]) => void\nconst n = 1",
      "type F = (a?: A) => void\nconst n = 1",
      "type F = ({ a }: A) => void\nconst n = 1",
    ]:
      checkpoint src
      let toks = typescriptMode.tokens(src)
      check toks[^3 .. ^1] ==
        @[("n", gtIdentifier), ("=", gtOperator), ("1", gtDecNumber)]

  test "No context is left after a head with no body":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(
      "declare function f(): void\nexport function g(): void;\nfunction h()\n{\n}\nx = 1"
    )
    while true:
      g.typescriptNextToken()
      if g.kind == gtEof:
        break
    check g.lang.jslike.braces == ""

suite "syntax_typescript - what a < or a : means":
  let tsxMode = SyntaxMode(name: "tsx", nextToken: tsxNextToken)

  template checkNextElement(code: string) =
    ## An element after `code` is read as one.
    let src = code
    checkpoint src
    let toks = tsxMode.tokens(src & " <p>it's</p>;")
    check toks[^8 .. ^1] ==
      @[
        ("<", gtTagStart),
        ("p", gtKeyword),
        (">", gtTagEnd),
        ("it's", gtNone),
        ("</", gtTagStart),
        ("p", gtKeyword),
        (">", gtTagEnd),
        (";", gtPunctuation),
      ]

  test "A < after a keyword type compares":
    for src in [
      "n = v as number < 5;\nx =", "n = v satisfies any < 5, x =",
      "n = v as number <= 5;\nx =", "n = v as A <= 5;\nx =", "n = v as A[] < 5;\nx =",
      "n = v as A<B>;\nx =", "n = v as typeof a<B>;\nx =",
      "n = v as import('a').A<B>;\nx =",
    ]:
      checkNextElement src

  test "A < left open ends with its statement":
    for src in [
      "n = v as A < 5;\nx =", "n = v as A < 5\nreturn", "n = new A < 5;\nx =",
      "let a: B<C<D;\nx =",
    ]:
      checkNextElement src

  test "A member named like a keyword takes type parameters":
    template checkMember(code: string) =
      checkNextElement code
      check tsxMode.tokens(code).allIt(it[1] != gtTagStart)

    for name in ["delete", "throw", "return", "new", "get", "static", "post", "*delete"]:
      for (head, next) in [
        ("class A { ", " x ="),
        ("class A { static ", " x ="),
        ("class A {\n  a = 1\n  ", "\n  x ="),
        ("class A {\n  a: string\n  ", "\n  x ="),
        ("o = { ", ", x:"),
        ("o = { a, async ", ", x:"),
      ]:
        checkMember head & name &
          "<T extends { m: <U>() => U }>(a: T): B<T> { return f(a) }" & next
    for name in ["delete", "new", "get", "post"]:
      checkMember "interface A {\n  a: string\n  " & name &
        "<T>(a: T): B<T>\n  b: number\n}\nx ="

  test "A value named like a modifier compares":
    for src in [
      "class A { ok = set < 3; x =", "class A { ok = a + get < 3; x =",
      "o = { open: get < 3, x:", "o = { open: async < 3, x:",
    ]:
      checkNextElement src

  test "Type parameters of a generator function":
    for src in [
      "g = async function* <T>(a: T): B<T> { yield a };\nx =",
      "g = function*<T>(a: T) { yield a };\nx =",
      "function* g<T>(a: T): B<T> { yield a }\nx =",
    ]:
      checkNextElement src

  test "The return type of an arrow function in a ternary":
    for src in [
      "x = c ? (a: A): B => <a/> :", "x = c ? (a?: A, b = 1): void => f(a) :",
      "x = c ? ({ a }: A): B => { return a } :", "x = c ? (): B => a :",
      "x = c ? async (): P<B> => a :", "x = c ? d ? (a: A): B => a : b :",
      "x = { m: c ? (a: A): void => f(a) :",
    ]:
      checkNextElement src
    # No parameters: the `:` is the ternary's.
    for src in [
      "x = c ? (a) :", "x = c ? f() :", "x = c ? f(a as B) :", "x = c ? (a as B) :",
      "x = c ? new A() :", "x = c ? a.b() :", "x = c ? f<A>() :",
    ]:
      checkNextElement src

  test "A rest parameter named like a keyword in a type is a key":
    check typescriptMode.kindOf("type F = (...object: A[]) => void;", "object") == gtKey
    check typescriptMode.kindOf("type G = { push(...from: A[]): void };", "from") ==
      gtKey
    check typescriptMode.kindOf("type T = [...object: A[]];", "object") == gtKey

  test "An element right after an operator":
    for src in [
      "x = xs.map(x=>", "x = ok&&", "x = a||", "x = a??", "x = c?", "x=", "x+=",
      "f=<T,>(x: T)=>",
    ]:
      let toks = tsxMode.tokens(src & "<p>it's</p>;")
      checkpoint src
      check ("it's", gtNone) in toks
      check toks[^1] == (";", gtPunctuation)
    check typescriptMode.kindOf("n = a<<b;", "<<") == gtOperator

  test "An object after a type assertion":
    for head in ["a = <Foo>", "a=<Foo>", "a = <any><Foo>", "a = <Foo<B>>"]:
      let src = head & "{ a: 1, run: () => { if(x) { delete(y) } }, b: q };"
      checkpoint src
      check typescriptMode.kindOf(src, "if") == gtKeyword
      check typescriptMode.kindOf(src, "delete") == gtKeyword
      check typescriptMode.langStateAfter(src).jslike.braces == ""
    # The body of a method with a generic return type is none.
    check typescriptMode.kindOf("o = { m(): A<B> { if(x) {} } };", "if") == gtKeyword

  test "A type before the : of a ternary or a label is no key":
    for mode in [typescriptMode, tsxMode]:
      check mode.kindOf("x = c ? a as B : d;", "B") == gtIdentifier
      check mode.kindOf("x = c ? (a) as B : d;", "B") == gtIdentifier
      check mode.kindOf("x = c ? a as 'k' : d;", "'k'") == gtStringLit
      check mode.kindOf("switch (x) { case y as B: f() }", "B") == gtIdentifier
      check mode.kindOf("x = c ? { B: 1 } : d;", "B") == gtKey

  test "A ( on the line after type arguments starts a statement":
    check typescriptMode.kindOf("type A = B<C>\n(x ? y : z)", "y") == gtIdentifier
    checkNextElement "let x: Foo<Bar>\n(c ?"
    checkNextElement "type F = A | <T>\n(a: T) => T;\nx ="

  test "A ternary in a class field":
    for src in [
      "class A { icon = big?\n <B/> :", "class A { icon = big?(a) :",
      "class A { a?: B; b?(): C; private c?\n d =", "class A { @Input() a?: B; b =",
    ]:
      checkNextElement src

  test "A value named as is no cast":
    for src in [
      "const el = as ?", "x = c ? as :", "const as =", "let as =", "x = as(c ? a :",
      "x = a\nas ?",
    ]:
      checkNextElement src
    check tsxMode.kindOf("x = as(g(f) ? f : h);", "f") == gtIdentifier
    let called = tsxMode.tokens("x = as(c ? y : h);")
    check ("y", gtIdentifier) in called

  test "A cast after any value or type":
    for src in [
      "x = a as const as { m: <T>() => T };\nx =",
      "x = a as void as { m: <T>() => T };\nx =",
      "x = a as A<B> as { m: <T>() => T };\nx =",
      "x = function () {} as { m: <T>() => T };\nx =",
      "x = type as { m: <T>() => T };\nx =", "x = a! as { m: <T>() => T };\nx =",
    ]:
      checkNextElement src

suite "syntax_typescript - optional members and ternaries":
  let tsxMode = SyntaxMode(name: "tsx", nextToken: tsxNextToken)

  template checkKeyAfter(code: string) =
    ## The member `last: string` after `code` is a key.
    for mode in [typescriptMode, tsxMode]:
      let src = code & "\n  last: string\n}"
      checkpoint mode.name & ": " & src
      check mode.kindOf(src, "last") == gtKey

  test "An optional method leaves no ternary open":
    for head in ["interface A {", "class A {", "type A = {", "x = f<{"]:
      for name in ["b", "'x-y'", "\"x-y\"", "1", "[Symbol.iterator]", "delete"]:
        for before in ["", "\n  a(): void", "\n  a: string", "\n  a(): void;"]:
          if head == "x = f<{" and name[0] == '[' and before == "\n  a: string":
            # Read as an object, where the `[` goes on the value before.
            continue
          checkKeyAfter head & before & "\n  " & name & "?(): void"
          checkKeyAfter head & before & "\n  " & name & "?<T>(a: T): void"

  test "A member after one typed void starts a member":
    checkKeyAfter "interface A {\n  a(): void\n  b?(): void\n  c?(): void"
    check tsxMode
      .tokens(
        "interface A {\n  a(): void\n  get<T extends { m: <U>(u: U) => U }>(x: T): void\n}"
      )
      .allIt(it[1] != gtTagStart)

  test "A value named by a string or in brackets is no member name":
    for src in [
      "class A { a = 'x'?(b) : <p/>; }", "class A { a = [b]?(c) : <p/>; }",
      "class A { a = b\n  [c]?(d) : <p/>; }",
    ]:
      checkpoint src
      check tsxMode.kindOf(src, "p") == gtKeyword

  test "An untyped arrow function with a return type in a ternary":
    for src in [
      "x = c ? (a): A => { return a } : <p>it's</p>;",
      "x = c ? (a): A => a : <p>it's</p>;", "x = c\n  ? (a): A => a\n  : <p>it's</p>;",
      "x = c ? async (a): P<A> => a : <p>it's</p>;",
      "x = c ? (a): (A | B) => a : <p>it's</p>;",
      "x = c ? d ? (a): A => a : b : <p>it's</p>;",
      "x = c ? d ? (a) : b : <p>it's</p>;", "x = c ? d ? f(a) : b => b : <p>it's</p>;",
      "x = c ? d ? (a) : (b) => b : <p>it's</p>;",
    ]:
      checkpoint src
      let toks = tsxMode.tokens(src)
      check ("it's", gtNone) in toks
      check toks[^1] == (";", gtPunctuation)
      check tsxMode.langStateAfter(src).jslike.braces == ""

  test "A value before the : of a ternary after such an arrow function is no key":
    check typescriptMode.kindOf("x = c ? (a): A => b : d;", "b") == gtIdentifier

  test "A ternary ends where the next line starts a statement or a member":
    for src in [
      "f = c ? (a) : b => b\nlet z: <T>() => T",
      "f = c ? (a) : b => { }\nlet z: <T>() => T",
      "class A {\n  f = c ? (a) : b => b\n  z: <T>() => T\n}",
      "class A {\n  f = c ? (a) : b\n  z: <T>() => T\n}",
    ]:
      checkpoint src
      check tsxMode.tokens(src).allIt(it[1] != gtTagStart)
      check tsxMode.kindOf(src, "z") == gtKey
    # One going on to the next lines does not.
    for src in [
      "x = c ?\n  a\n  : <p/>;", "x = c ? a\n  instanceof B : <p/>;",
      "x = c ? a\n  as B : <p/>;", "x = c ? a >\n  b : <p/>;",
    ]:
      checkpoint src
      check tsxMode.kindOf(src, "p") == gtKeyword

  test "A construct signature is a keyword after any member":
    for head in ["interface A {", "type A = {"]:
      for before in ["", "\n  a: string", "\n  a: string;", "\n  a(): void"]:
        let src = head & before & "\n  new(x: string): A\n}"
        checkpoint src
        check typescriptMode.kindOf(src, "new") == gtKeyword
    check typescriptMode.kindOf("x = { new(a) {} };", "new") == gtFunctionName

  test "What a closed bracket held is not kept past it":
    for src in ["n = f(1);\n", "n = a > 1;\n", "n = v as A<B>;\n", "n = (1 + 2) * 3;\n"]:
      checkpoint src
      check typescriptMode.langStateAfter(src) ==
        typescriptMode.langStateAfter("n = 1;\n")

  test "Type parameters after a < that ends its line":
    let src = "const f = <\n  T extends { m: <U>(u: U) => U },\n>(x: T) => x;\nn = 1"
    check tsxMode.tokens(src).allIt(it[1] != gtTagStart)
    check tsxMode.tokens("f = < T, >(x: T) => x;").allIt(it[1] != gtTagStart)

suite "syntax_typescript - type arguments in a ternary and decorated members":
  let tsxMode = SyntaxMode(name: "tsx", nextToken: tsxNextToken)

  template checkElse(src: string) =
    ## The element after the `:` of the ternary is one, and nothing stays open.
    checkpoint src
    let toks = tsxMode.tokens(src)
    check ("it's", gtNone) in toks
    check toks[^1] == (";", gtPunctuation)
    check tsxMode.langStateAfter(src).jslike.braces == ""

  test "Type arguments in a ternary keep it open":
    for branch in [
      "render<A, B>(x)", "new Map<K, V>()", "a.b<A, B>(x)", "useX<A, B>",
      "f<A, B>?.(x)", "f<Map<K, V>, { a: B; c: D }>(x)", "f<(a: A, b: B) => C, D>(x)",
      "f<'a', 'b>'>(x)", "f<\n  A,\n  B\n>(x)", "f<A,\n  B>(x)",
      "f<{\n  a: B\n}, C>(x)", "f<A<{\n  a: B\n}>>(x)", "f<{ a: {\n  b: B } }>(x)",
      "(a): Map<K, V> => a", "(a): Map<K, V>[] => a", "d ? f<A, B>(x) : g<A, B>(y)",
    ]:
      checkElse "x = c ? " & branch & " : <p>it's</p>;"
      checkElse "x = <div>{c ? " & branch & " : <p>it's</p>}</div>;"
    let src = "x = c ? f<A, B>(x) : { run: () => { if(x) { delete(y) } } };"
    for mode in [typescriptMode, tsxMode]:
      check mode.kindOf(src, "if") == gtKeyword
      check mode.kindOf(src, "delete") == gtKeyword

  test "A comparison in a ternary is no type arguments":
    for branch in [
      "a < b", "a<b", "a <\n  b", "a < b && d > e", "a<b||d>e", "a < b ? d : e > f",
      "f(a < b, d > e)", "a<b>>d", "n<max({\n  a: 1,\n})", "n<max(a,\n  b)",
      "n<xs.filter((x) => {\n  return x;\n}).length", "n<xs[f({\n  a: 1 })]",
      "a < f(b, d)",
    ]:
      checkElse "x = c ? " & branch & " : <p>it's</p>;"
    # A `,` ends a ternary with no `:` yet.
    check typescriptMode.kindOf("x = { a: c ? d < e, b: 1 };", "b") == gtKey

  test "The template of a tag with type arguments in a ternary is CSS":
    let src = "x = c ? css<A, B>`color: red;` : d;"
    check typescriptMode.kindOf(src, "color") == gtKey
    check typescriptMode.langStateAfter(src) == typescriptMode.langStateAfter("d;")

  test "A call of a function named async in a ternary":
    for src in [
      "x = c ? async() : <p>it's</p>;", "x = c ? d && async() : <p>it's</p>;",
      "x = c ? d ? (a) : async() : <p>it's</p>;",
      "x = c ? async () => a : <p>it's</p>;",
      "x = c ? async (): P<A, B> => a : <p>it's</p>;",
    ]:
      checkElse src

  test "A member after a decorator on its line":
    for decorator in ["@Dec() ", "@Dec ", "@a.b ", "@a.b({ c: 1 }) ", "@Dec() @Dec "]:
      for modifier in ["", "private ", "async ", "static async ", "set "]:
        for name in ["delete", "class", "switch"]:
          let src =
            "class A {\n  " & decorator & modifier & name &
            "(v: B) { if(v) { x() } return <p>it's</p>; }\n}\nn = 1;"
          checkpoint src
          let toks = tsxMode.tokens(src)
          check (name, gtFunctionName) in toks
          check ("if", gtKeyword) in toks
          check ("it's", gtNone) in toks
          check tsxMode.langStateAfter(src).jslike.braces == ""

  test "A value in a class field starts no member":
    for value in ["this.#x < 3", "a instanceof B", "(a) in b", "a as B", "async a => a"]:
      checkElse "class A { f = " & value & " ? b : <p>it's</p>; };"

  test "A namespace is a keyword also where it is a value":
    for src in ["namespace A { }", "declare namespace A { }", "x = namespace as T;"]:
      check typescriptMode.kindOf(src, "namespace") == gtKeyword
    check typescriptMode.langStateAfter("x = namespace as T;").jslike.braces == ""

  test "A comment before the name of an interface leaves its members keys":
    for comment in ["", "/* c */ "]:
      let src = "interface " & comment & "A { default: B; delete(a: T): U }"
      checkpoint src
      check typescriptMode.kindOf(src, "default") == gtKey
      check typescriptMode.kindOf(src, "delete") == gtFunctionName

  test "asserts and abstract go on a type only before a name or a new":
    for (src, holds) in [
      ("function f(): asserts {", jhStatements),
      ("function f(): abstract {", jhStatements),
      ("function f(a): asserts a is {", jhItems),
      ("function f(a): asserts this is {", jhItems),
      ("let a: abstract new () => {", jhItems),
      ("function f(): keyof {", jhItems),
      ("function f(): unique {", jhItems),
    ]:
      checkpoint src
      check typescriptMode.langStateAfter(src).jslike.jsHolds == holds
