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

import ../src/moepkg/syntax/[tokenizer, syntax_c, syntax_cpp]

suite "syntax_cpp - cppKeywords constant":
  test "cppKeywords contains C++ specific keywords":
    check "class" in cppKeywords
    check "public" in cppKeywords
    check "private" in cppKeywords
    check "protected" in cppKeywords
    check "virtual" in cppKeywords
    check "template" in cppKeywords
    check "new" in cppKeywords
    check "delete" in cppKeywords
    check "this" in cppKeywords
    check "friend" in cppKeywords
    check "inline" in cppKeywords
    check "operator" in cppKeywords

  test "cppKeywords contains exception handling keywords":
    check "try" in cppKeywords
    check "catch" in cppKeywords
    check "throw" in cppKeywords

  test "cppKeywords contains type modifier keywords":
    check "const" in cppKeywords
    check "volatile" in cppKeywords

suite "syntax_cpp - cppNextToken keywords":
  test "template keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("template")
    g.cppNextToken()
    check g.kind == gtKeyword
    check g.length == 8

  test "new keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("new")
    g.cppNextToken()
    check g.kind == gtKeyword
    check g.length == 3

  test "delete keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("delete")
    g.cppNextToken()
    check g.kind == gtKeyword
    check g.length == 6

  test "this keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("this")
    g.cppNextToken()
    check g.kind == gtKeyword
    check g.length == 4

  test "try keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("try")
    g.cppNextToken()
    check g.kind == gtKeyword
    check g.length == 3

  test "catch keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("catch")
    g.cppNextToken()
    check g.kind == gtKeyword
    check g.length == 5

  test "throw keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("throw")
    g.cppNextToken()
    check g.kind == gtKeyword
    check g.length == 5

suite "syntax_cpp - cppNextToken complete code":
  test "class definition":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("class MyClass { public: int x; };")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # class, public, int
    check gtIdentifier in tokens # MyClass, x
    check gtPunctuation in tokens # {, :, ;, }

  test "template function":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("template<typename T> T add(T a, T b) { return a + b; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # template, return
    check gtIdentifier in tokens # typename, T, add, a, b
    check gtOperator in tokens # +

  test "new and delete":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("int* p = new int(10); delete p;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # int, new, delete
    check gtIdentifier in tokens # p
    check gtDecNumber in tokens # 10
    check gtOperator in tokens # *, =

  test "try catch block":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("try { throw 1; } catch(int e) {}")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # try, throw, catch, int
    check gtDecNumber in tokens # 1

  test "virtual function":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("virtual void foo() = 0;")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # virtual, void
    check gtIdentifier in tokens # foo
    check gtDecNumber in tokens # 0

  test "access specifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("private: protected: public:")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # private, protected, public

  test "this pointer":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("this->value")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # this
    check gtIdentifier in tokens # value
    check gtOperator in tokens # ->

suite "syntax_cpp - cppNextToken scope resolution":
  test "namespace access":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("std::cout")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # std, cout
    check gtOperator in tokens # ::

  test "nested namespace":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a::b::c")

    var kinds: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      kinds.add(g.kind)

    # Should be: identifier, operator, identifier, operator, identifier
    check kinds.len == 5
    check kinds[0] == gtIdentifier
    check kinds[1] == gtOperator
    check kinds[2] == gtIdentifier
    check kinds[3] == gtOperator
    check kinds[4] == gtIdentifier

suite "syntax_cpp - cppNextToken C++ specific":
  test "pointer to member":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("->*")
    g.cppNextToken()
    check g.kind == gtOperator
    check g.length == 3

  test "member pointer":
    # Note: .* is split into . (punctuation) and * (operator)
    var g: GeneralTokenizer
    g.initGeneralTokenizer(".*")
    g.cppNextToken()
    check g.kind == gtPunctuation
    check g.length == 1
    g.cppNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "spaceship operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<=>")
    g.cppNextToken()
    check g.kind == gtOperator
    check g.length == 3

  test "range-based for":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("for (auto x : vec)")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # for, auto
    check gtIdentifier in tokens # x, vec
    check gtPunctuation in tokens # (, ), :

  test "lambda expression":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("[](int x) { return x; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtPunctuation in tokens # [, ], (, ), {, }, ;
    check gtKeyword in tokens # int, return
    check gtIdentifier in tokens # x

suite "syntax_cpp - raw strings":
  proc kinds(text: string): seq[(TokenClass, string)] =
    var g: GeneralTokenizer
    g.initGeneralTokenizer(text)
    while true:
      g.cppNextToken()
      if g.kind == gtEof:
        break
      if g.kind != gtWhitespace:
        result.add (g.kind, text[g.start ..< g.start + g.length])

  test "a raw string runs over lines to its delimiter":
    check kinds("s = R\"x(\n  {\n)\"\n)x\";}") ==
      @[
        (gtIdentifier, "s"),
        (gtOperator, "="),
        (gtStringLit, "R\"x(\n"),
        (gtLongStringLit, "  {\n"),
        (gtLongStringLit, ")\"\n"),
        (gtLongStringLit, ")x\""),
        (gtPunctuation, ";"),
        (gtPunctuation, "}"),
      ]

  test "every prefix opens one, on one line too":
    for prefix in ["R", "LR", "uR", "UR", "u8R"]:
      check kinds(prefix & "\"(a\\b)\";") ==
        @[(gtStringLit, prefix & "\"(a\\b)\""), (gtPunctuation, ";")]

  test "without a valid delimiter, `R` is a name":
    check kinds("R\"a b(x)a b\"")[0] == (gtIdentifier, "R")
    check kinds("R \"(x)\"")[0] == (gtIdentifier, "R")

  test "C has no raw strings":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("R\"(x)\"")
    g.cNextToken()
    check g.kind == gtIdentifier
