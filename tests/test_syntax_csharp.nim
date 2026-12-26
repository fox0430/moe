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

import std/[strutils, unittest]

import ../src/moepkg/syntax/[tokenizer, syntax_csharp]

suite "syntax_csharp - csharpKeywords constant":
  test "csharpKeywords contains class keywords":
    check "class" in csharpKeywords
    check "interface" in csharpKeywords
    check "struct" in csharpKeywords
    check "enum" in csharpKeywords
    check "delegate" in csharpKeywords
    check "namespace" in csharpKeywords

  test "csharpKeywords contains access modifiers":
    check "public" in csharpKeywords
    check "private" in csharpKeywords
    check "protected" in csharpKeywords
    check "internal" in csharpKeywords

  test "csharpKeywords contains type modifiers":
    check "abstract" in csharpKeywords
    check "sealed" in csharpKeywords
    check "static" in csharpKeywords
    check "virtual" in csharpKeywords
    check "override" in csharpKeywords
    check "readonly" in csharpKeywords
    check "const" in csharpKeywords
    check "volatile" in csharpKeywords
    check "extern" in csharpKeywords

  test "csharpKeywords contains primitive types":
    check "bool" in csharpKeywords
    check "byte" in csharpKeywords
    check "sbyte" in csharpKeywords
    check "char" in csharpKeywords
    check "decimal" in csharpKeywords
    check "double" in csharpKeywords
    check "float" in csharpKeywords
    check "int" in csharpKeywords
    check "uint" in csharpKeywords
    check "long" in csharpKeywords
    check "ulong" in csharpKeywords
    check "short" in csharpKeywords
    check "ushort" in csharpKeywords
    check "string" in csharpKeywords
    check "object" in csharpKeywords
    check "void" in csharpKeywords

  test "csharpKeywords contains control flow keywords":
    check "if" in csharpKeywords
    check "else" in csharpKeywords
    check "switch" in csharpKeywords
    check "case" in csharpKeywords
    check "default" in csharpKeywords
    check "for" in csharpKeywords
    check "foreach" in csharpKeywords
    check "while" in csharpKeywords
    check "do" in csharpKeywords
    check "break" in csharpKeywords
    check "continue" in csharpKeywords
    check "return" in csharpKeywords
    check "goto" in csharpKeywords

  test "csharpKeywords contains exception handling keywords":
    check "try" in csharpKeywords
    check "catch" in csharpKeywords
    check "finally" in csharpKeywords
    check "throw" in csharpKeywords

  test "csharpKeywords contains boolean literals":
    check "true" in csharpKeywords
    check "false" in csharpKeywords
    check "null" in csharpKeywords

  test "csharpKeywords contains operator keywords":
    check "as" in csharpKeywords
    check "is" in csharpKeywords
    check "new" in csharpKeywords
    check "sizeof" in csharpKeywords
    check "typeof" in csharpKeywords

  test "csharpKeywords contains reference keywords":
    check "ref" in csharpKeywords
    check "out" in csharpKeywords
    check "in" in csharpKeywords
    check "params" in csharpKeywords

  test "csharpKeywords contains special keywords":
    check "this" in csharpKeywords
    check "base" in csharpKeywords
    check "using" in csharpKeywords
    check "event" in csharpKeywords
    check "operator" in csharpKeywords
    check "explicit" in csharpKeywords
    check "implicit" in csharpKeywords
    check "checked" in csharpKeywords
    check "unchecked" in csharpKeywords
    check "unsafe" in csharpKeywords
    check "fixed" in csharpKeywords
    check "stackalloc" in csharpKeywords
    check "lock" in csharpKeywords

suite "syntax_csharp - csharpNextToken keywords":
  test "interface keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("interface")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 9

  test "namespace keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("namespace")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 9

  test "internal keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("internal")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 8

  test "static keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("static")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 6

  test "override keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("override")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 8

  test "abstract keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("abstract")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 8

  test "sealed keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("sealed")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 6

  test "foreach keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("foreach")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 7

  test "using keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("using")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "true keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("true")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 4

  test "false keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("false")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "null keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("null")
    g.csharpNextToken()
    check g.kind == gtKeyword
    check g.length == 4

suite "syntax_csharp - csharpNextToken comments":
  test "xml doc comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/// <summary>")
    g.csharpNextToken()
    check g.kind == gtDocComment

suite "syntax_csharp - csharpNextToken preprocessor":
  test "region directive":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#region")
    g.csharpNextToken()
    check g.kind == gtPreprocessor
    check g.length == 7

  test "endregion directive":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#endregion")
    g.csharpNextToken()
    check g.kind == gtPreprocessor
    check g.length == 10

  test "if directive":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#if")
    g.csharpNextToken()
    check g.kind == gtPreprocessor
    check g.length == 3

suite "syntax_csharp - csharpNextToken operators":
  test "lambda operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("=>")
    g.csharpNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "null conditional operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("?.")
    g.csharpNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "null coalescing operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("??")
    g.csharpNextToken()
    check g.kind == gtOperator
    check g.length == 2

suite "syntax_csharp - csharpNextToken complete code":
  test "class definition":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("public class MyClass { private int x; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # public, class, private, int
    check gtIdentifier in tokens # MyClass, x
    check gtPunctuation in tokens # {, ;, }

  test "interface definition":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("public interface IMyInterface { void Method(); }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # public, interface, void
    check gtIdentifier in tokens # IMyInterface, Method

  test "namespace and using":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("using System; namespace MyApp { }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # using, namespace
    check gtIdentifier in tokens # System, MyApp

  test "foreach loop":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("foreach (var item in items) { }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # foreach, in

  test "try catch finally":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("try { } catch (Exception e) { } finally { }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # try, catch, finally
    check gtIdentifier in tokens # Exception, e

  test "property with getter and setter":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("public int Value { get; set; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # public, int
    check gtIdentifier in tokens # Value, get, set

  test "lambda expression":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x => x * 2")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # x
    check gtOperator in tokens # =>, *
    check gtDecNumber in tokens # 2

  test "null conditional":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("obj?.Method() ?? default")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # obj, Method
    check gtOperator in tokens # ?., ??
    check gtKeyword in tokens # default

  test "async await":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("async Task Method() { await Task.Delay(1); }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # async, Task, Method, await, Delay
    check gtDecNumber in tokens # 1

  test "generic class":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("class List<T> where T : class { }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # class
    check gtIdentifier in tokens # List, T, where

suite "syntax_csharp - csharpNextToken number suffixes":
  test "float with m suffix (decimal)":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("3.14m")
    g.csharpNextToken()
    check g.kind == gtFloatNumber
    check g.length == 5

  test "float with d suffix":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("3.14d")
    g.csharpNextToken()
    check g.kind == gtFloatNumber
    check g.length == 5

suite "syntax_csharp - csharpNextToken colon handling":
  test "colon in generic constraint":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("where T : class")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtPunctuation in tokens # :
    check gtKeyword in tokens # class
    check gtIdentifier in tokens # where, T

suite "syntax_csharp - csharpNextToken additional edge cases":
  test "preprocessor with extra spaces":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#  region")
    g.csharpNextToken()
    check g.kind == gtPreprocessor
    check g.length == 9

suite "syntax_csharp - csharpNextToken C# specific":
  test "verbatim string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("@\"path\\to\\file\"")
    g.csharpNextToken()
    # @ is treated as operator
    check g.kind == gtOperator

  test "string interpolation start":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$\"Hello {name}\"")
    g.csharpNextToken()
    # $ is treated as operator
    check g.kind == gtOperator

  test "LINQ query":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("from x in list where x > 0 select x")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # from, x, list, where, select
    check gtKeyword in tokens # in
    check gtOperator in tokens # >
    check gtDecNumber in tokens # 0

  test "nullable type":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("int? value")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # int
    check gtOperator in tokens # ?
    check gtIdentifier in tokens # value

  test "pattern matching":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x is int i")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # x, i
    check gtKeyword in tokens # is, int

suite "syntax_csharp - csharpNextToken doc comments":
  test "triple slash doc comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/// <summary>")
    g.csharpNextToken()
    check g.kind == gtDocComment

  test "regular line comment is not doc":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("// regular")
    g.csharpNextToken()
    check g.kind == gtComment

suite "syntax_csharp - strings over lines":
  proc kinds(text: string): seq[(TokenClass, string)] =
    var g: GeneralTokenizer
    g.initGeneralTokenizer(text)
    while true:
      g.csharpNextToken()
      if g.kind == gtEof:
        break
      if g.kind != gtWhitespace:
        result.add (g.kind, text[g.start ..< g.start + g.length])

  test "a verbatim string runs over lines, and a pair of quotes is text":
    check kinds("s = @\"a\\\n{ \"\"b\n\";}") ==
      @[
        (gtIdentifier, "s"),
        (gtOperator, "="),
        (gtOperator, "@"),
        (gtStringLit, "\"a\\\n"),
        (gtLongStringLit, "{ \"\"b\n"),
        (gtLongStringLit, "\""),
        (gtPunctuation, ";"),
        (gtPunctuation, "}"),
      ]
    check kinds("@\"\";")[1 ..^ 1] == @[(gtStringLit, "\"\""), (gtPunctuation, ";")]
    check kinds("$@\"a\\\";")[^1] == (gtPunctuation, ";")

  test "a raw string runs to as many quotes as open it":
    check kinds("\"\"\"\"\n{ \"\"\"\n\"\"\"\";") ==
      @[
        (gtStringLit, "\"\"\"\"\n"),
        (gtLongStringLit, "{ \"\"\"\n"),
        (gtLongStringLit, "\"\"\"\""),
        (gtPunctuation, ";"),
      ]

  test "a string in a hole does not end the one around it":
    for text in [
      "$@\"a {G(\"x\")} b\"", "@$\"{G(\"x\")}\"", "$\"{F(\"\"\"x\"\"\")}\"",
      "$\"{G($\"{H(\"x\")}\")}\"", "$\"{G('\"', '}', '\\'')}\"", "$\"{G('\\'','}')}\"",
      "$\"{new A { b = \"}\" }}\"", "$$\"\"\"{ {{G(\"\"\"x\"\"\")}} \"\"\"",
      "$@\"{G(@\"a\"\"b\")} \"\"c\"\"\"",
    ]:
      checkpoint text
      let tokens = kinds(text & ";d")
      check tokens.len == 4
      check tokens[^3 .. ^1] ==
        @[
          (gtStringLit, text[text.find('"') .. ^1]),
          (gtPunctuation, ";"),
          (gtIdentifier, "d"),
        ]

  test "a hole on a later line, and one after an escape":
    check kinds("$@\"a\n {G(\"x\")}\n b\";")[^3 .. ^1] ==
      @[
        (gtLongStringLit, " {G(\"x\")}\n"),
        (gtLongStringLit, " b\""),
        (gtPunctuation, ";"),
      ]
    check kinds("$\"\\n{G(\"x\")}\";")[^2 .. ^1] ==
      @[(gtStringLit, "{G(\"x\")}\""), (gtPunctuation, ";")]

  test "a brace that opens no hole is text":
    for text in ["$\"{{\"", "$@\"{{\"", "$\"{a\"", "$@\"{a\"", "@\"{\"", "\"{\""]:
      checkpoint text
      check kinds(text & ";\"b\"")[^2 .. ^1] ==
        @[(gtPunctuation, ";"), (gtStringLit, "\"b\"")]

  test "what a string starts with is not kept past it":
    for text in ["$\"a\"", "$@\"a\nb\"", "$\"\\n\"", "$\"a\\\n\n"]:
      checkpoint text
      var g: GeneralTokenizer
      g.initGeneralTokenizer(text)
      while true:
        g.csharpNextToken()
        if g.kind == gtEof:
          break
      check g.lang == defaultLangState()

  test "a hole with too few braces to close it stays on its line":
    check kinds("$$\"\"\"{{x}\n}\"\"\";")[^3 .. ^1] ==
      @[
        (gtStringLit, "\"\"\"{{x}\n"),
        (gtLongStringLit, "}\"\"\""),
        (gtPunctuation, ";"),
      ]
    check kinds("$$\"\"\"{{x}")[^1] == (gtStringLit, "\"\"\"{{x}")

  test "many holes left open do not hang":
    for part in ["{$\"", "{$\"{a", "{a"]:
      checkpoint part
      let text = "$\"" & part.repeat(900)
      var length = 0
      for (_, token) in kinds(text):
        length += token.len
      check length == text.len
