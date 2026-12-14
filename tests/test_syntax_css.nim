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

import std/[unittest, strutils, monotimes, times]

import ../src/moepkg/syntax/[tokenizer, syntax_css]

proc tokens(src: string, scss = false): seq[(string, TokenClass)] =
  ## Text and class of each token of `src`, blanks left out.
  var g: GeneralTokenizer
  g.initGeneralTokenizer(src)
  for _ in 0 .. src.len * 2 + 8:
    g.cssLikeNextToken(scss)
    if g.kind == gtEof:
      return
    if g.kind != gtWhitespace:
      result.add (src[g.start ..< g.start + g.length], g.kind)
  raiseAssert "no EOF for " & src.escape

proc kindOf(src, word: string, scss = false): TokenClass =
  ## Class of the first token of `src` whose text is `word`; `gtEof` if none.
  for (text, kind) in tokens(src, scss):
    if text == word:
      return kind
  gtEof

proc stateAfter(src: string, scss = false): CssState =
  var g: GeneralTokenizer
  g.initGeneralTokenizer(src)
  while true:
    g.cssLikeNextToken(scss)
    if g.kind == gtEof:
      return g.lang.css

suite "syntax_css - selectors":
  test "Tags, classes, IDs and pseudo-classes":
    check tokens("h1 > a.btn#main:hover::before {}") ==
      @[
        ("h1", gtKeyword),
        (">", gtOperator),
        ("a", gtKeyword),
        (".btn", gtTypeName),
        ("#main", gtSpecialVar),
        (":hover", gtBuiltin),
        ("::before", gtBuiltin),
        ("{", gtPunctuation),
        ("}", gtPunctuation),
      ]

  test "Any name is a tag, custom elements too":
    check kindOf("my-comp {}", "my-comp") == gtKeyword

  test "Combinators and the universal selector":
    check kindOf("a + b {}", "+") == gtOperator
    check kindOf("a ~ b {}", "~") == gtOperator
    check kindOf("* {}", "*") == gtOperator

  test "Attribute selectors":
    check tokens("a[href^=\"http\"], input[type=text i] {}") ==
      @[
        ("a", gtKeyword),
        ("[", gtPunctuation),
        ("href", gtKey),
        ("^=", gtOperator),
        ("\"http\"", gtStringLit),
        ("]", gtPunctuation),
        (",", gtPunctuation),
        ("input", gtKeyword),
        ("[", gtPunctuation),
        ("type", gtKey),
        ("=", gtOperator),
        ("text", gtStringLit),
        ("i", gtIdentifier),
        ("]", gtPunctuation),
        ("{", gtPunctuation),
        ("}", gtPunctuation),
      ]

  test "A tag after an attribute selector is a tag again":
    check kindOf("[x] a {}", "a") == gtKeyword

  test "Pseudo-class arguments":
    check tokens("li:nth-child(2n+1):not(.a, #b) {}")[0 .. 9] ==
      @[
        ("li", gtKeyword),
        (":nth-child", gtBuiltin),
        ("(", gtPunctuation),
        ("2n", gtDecNumber),
        ("+", gtOperator),
        ("1", gtDecNumber),
        (")", gtPunctuation),
        (":not", gtBuiltin),
        ("(", gtPunctuation),
        (".a", gtTypeName),
      ]

  test "The n of An+B is a number":
    check kindOf("li:nth-child(-n+3) {}", "-n") == gtDecNumber
    check kindOf("li:nth-last-of-type(n) {}", "n") == gtDecNumber
    check kindOf(":is(n) {}", "n") == gtKeyword
    check kindOf("li:nth-child(odd) {}", "odd") == gtBuiltin

  test "The '-' of An+B is an operator":
    check tokens("li:nth-child(2n-1) {}")[3 .. 5] ==
      @[("2n", gtDecNumber), ("-", gtOperator), ("1", gtDecNumber)]
    check kindOf("li:nth-child(-2n+3) {}", "-") == gtOperator
    check kindOf("li:nth-child(2n - 1) {}", "-") == gtOperator

  test "Keyword arguments of pseudo-classes are no tags":
    check kindOf("p:lang(en) {}", "en") == gtIdentifier
    check kindOf("a:dir(rtl) {}", "rtl") == gtIdentifier
    check kindOf("x::part(label) {}", "label") == gtIdentifier
    check kindOf("li:nth-child(even of li) {}", "even") == gtBuiltin
    check kindOf(":is(a, b) {}", "b") == gtKeyword

  test "Keyframe selectors":
    check kindOf("@keyframes f { 50% { opacity: 1 } }", "50%") == gtDecNumber
    check kindOf("@keyframes f { from { opacity: 1 } }", "from") == gtKeyword

  test "Escaped characters stay in the name":
    check kindOf(".md\\:flex {}", ".md\\:flex") == gtTypeName

  test "A hex escape takes the blank ending it":
    check tokens(".\\32 xl\\:flex {}")[0] == (".\\32 xl\\:flex", gtTypeName)
    check tokens(".\\31 0 {}")[0] == (".\\31 0", gtTypeName)
    check tokens(".\\31  a {}")[0 .. 1] == @[(".\\31 ", gtTypeName), ("a", gtKeyword)]

  test "The nesting selector":
    check kindOf(".a { &:hover { } }", "&") == gtSpecialVar

suite "syntax_css - declarations":
  test "Property, value and punctuation":
    check tokens("a { margin: 0 auto; }") ==
      @[
        ("a", gtKeyword),
        ("{", gtPunctuation),
        ("margin", gtKey),
        (":", gtPunctuation),
        ("0", gtDecNumber),
        ("auto", gtBuiltin),
        (";", gtPunctuation),
        ("}", gtPunctuation),
      ]

  test "CSS-wide keywords are builtins, other words are not":
    for word in ["inherit", "initial", "unset", "revert", "revert-layer", "none"]:
      check kindOf("a { color: " & word & " }", word) == gtBuiltin
    check kindOf("a { color: red }", "red") == gtIdentifier
    check kindOf("a { display: NONE }", "NONE") == gtBuiltin

  test "Numbers keep their units":
    check kindOf("a { width: 10px }", "10px") == gtDecNumber
    check kindOf("a { width: 1.5em }", "1.5em") == gtFloatNumber
    check kindOf("a { width: 1em }", "1em") == gtDecNumber
    check kindOf("a { width: 1e3px }", "1e3px") == gtFloatNumber
    check kindOf("a { width: 50% }", "50%") == gtDecNumber
    check kindOf("a { transition: .3s }", ".3s") == gtFloatNumber

  test "A sign before a number is part of it, after a value an operator":
    check kindOf("a { margin: -1px }", "-1px") == gtDecNumber
    check kindOf("a { margin: -.5em }", "-.5em") == gtFloatNumber
    check tokens("a { width: calc(100% - 2px) }")[5 .. 8] ==
      @[
        ("(", gtPunctuation),
        ("100%", gtDecNumber),
        ("-", gtOperator),
        ("2px", gtDecNumber),
      ]

  test "Vendor-prefixed names":
    check kindOf("a { -webkit-box-flex: 1 }", "-webkit-box-flex") == gtKey
    check kindOf("a { display: -webkit-box }", "-webkit-box") == gtIdentifier

  test "Hex colors":
    check kindOf("a { color: #fff }", "#fff") == gtHexNumber
    check kindOf("a { color: #a0b1c2ff }", "#a0b1c2ff") == gtHexNumber

  test "Functions":
    check kindOf("a { color: rgb(0 0 0 / 50%) }", "rgb") == gtFunctionName
    check kindOf("a { width: calc(1px) }", "calc") == gtFunctionName
    check kindOf("a { color: RGB(0, 0, 0) }", "RGB") == gtFunctionName

  test "A name before a spaced parenthesis is no call":
    check kindOf("a { grid-area: span (2) }", "span") == gtIdentifier

  test "Custom properties":
    check kindOf(":root { --main-color: #06c }", "--main-color") == gtKey
    check kindOf("a { color: var(--main-color, red) }", "--main-color") == gtSpecialVar

  test "!important":
    check kindOf("a { color: red !important }", "!important") == gtKeyword
    check kindOf("a { color: red ! important }", "! important") == gtKeyword

  test "Strings":
    check kindOf("a { content: \"a;b}\" }", "\"a;b}\"") == gtStringLit
    check kindOf("a { content: 'it\\'s' }", "'it\\'s'") == gtStringLit

  test "A string ends with its line":
    check tokens("a { content: \"open\nb: c; }")[4 .. 7] ==
      @[
        ("\"open", gtStringLit),
        ("b", gtIdentifier),
        (":", gtPunctuation),
        ("c", gtIdentifier),
      ]

  test "The argument of url() is a string, quoted or not":
    check tokens("a { background: url(img/a.png) }")[4 .. 7] ==
      @[
        ("url", gtFunctionName),
        ("(", gtPunctuation),
        ("img/a.png", gtStringLit),
        (")", gtPunctuation),
      ]
    check kindOf("a { b: url( \"x.png\" ) }", "\"x.png\"") == gtStringLit
    check kindOf("a { b: URL(x.png) }", "x.png") == gtStringLit
    check kindOf("a { b: url() }", ")") == gtPunctuation

  test "Only url() takes a bare argument":
    check kindOf("a { b: myurl(x) }", "x") == gtIdentifier

  test "A shorthand with a slash":
    check tokens("a { font: 12px/1.5 sans-serif }")[4 .. 7] ==
      @[
        ("12px", gtDecNumber),
        ("/", gtOperator),
        ("1.5", gtFloatNumber),
        ("sans-serif", gtIdentifier),
      ]

  test "The IE star hack":
    check tokens("a { *zoom: 1 }")[2 .. 3] == @[("*", gtOperator), ("zoom", gtKey)]
    check kindOf(".a {\n  *zoom: 1\n}", "zoom") == gtKey

suite "syntax_css - a rule or a declaration":
  test "At the top level a statement is a rule":
    check kindOf("a:hover {}", "a") == gtKeyword
    check kindOf("color: red", "color") == gtKeyword

  test "In a block the first '{', ';' or '}' of the line tells":
    check kindOf(".a { a:hover { } }", ":hover") == gtBuiltin
    check kindOf(".a { color: red; }", "color") == gtKey
    check kindOf(".a { color: red }", "color") == gtKey
    check kindOf(".a {\n  > .c {\n  }\n}", ".c") == gtTypeName

  test "Pseudo-classes newer than the first list":
    check kindOf(".a {\n  a:scope,\n  b {}\n}", ":scope") == gtBuiltin
    check kindOf(".a {\n  dialog:open,\n  b {}\n}", ":open") == gtBuiltin
    check kindOf(".a {\n  float:left\n}", "float") == gtKey
    check kindOf(".a {\n  background-attachment:local\n}", "background-attachment") ==
      gtKey

  test "A vendor prefix is a pseudo-class only before a known name":
    check kindOf(".a {\n  a:-moz-focusring,\n  b {}\n}", ":-moz-focusring") == gtBuiltin
    check kindOf(".a {\n  a:-webkit-autofill,\n  b {}\n}", ":-webkit-autofill") ==
      gtBuiltin
    check kindOf(".a {\n  transition:-webkit-transform\n}", "transition") == gtKey
    check kindOf(".a {\n  display:-webkit-box\n}", "display") == gtKey

  test "Declarations and rules mix on one line":
    let toks = tokens(".a { color: red; .b { margin: 0 } padding: 1px }")
    check ("color", gtKey) in toks
    check (".b", gtTypeName) in toks
    check ("margin", gtKey) in toks
    check ("padding", gtKey) in toks

  test "Braces and semicolons in strings and comments are skipped":
    check kindOf(".a { content: \"{\"; }", "content") == gtKey
    check kindOf(".a { /* ; */ a:hover { } }", ":hover") == gtBuiltin
    check kindOf(".a { a[title=\";\"] { } }", "title") == gtKey

  test "Without '{', ';' or '}', 'name:' and a blank is a declaration":
    check kindOf(".a {\n  margin: 0\n}", "margin") == gtKey
    check kindOf(".a {\n  transition:\n    opacity 1s;\n}", "opacity") == gtIdentifier
    check kindOf(".a {\n  box-shadow: 0 0 1px red,\n    0 0 2px blue;\n}", "blue") ==
      gtIdentifier

  test "Without '{', ';' or '}', other lines are selectors":
    check kindOf(".a {\n  a:hover\n  {}\n}", ":hover") == gtBuiltin
    check kindOf(".a {\n  .b,\n  a:hover {}\n}", ":hover") == gtBuiltin
    check kindOf(".a {\n  input:-moz-focusring\n  {}\n}", "input") == gtKeyword
    check kindOf(".a {\n  a::before\n  {}\n}", "::before") == gtBuiltin
    check kindOf(".a {\n  input:default,\n  b { c: d }\n}", "input") == gtKeyword
    check kindOf(".a {\n  input:default,\n  b { c: d }\n}", "b") == gtKeyword
    check kindOf(".a {\n  li:default, /* c */\n  b { c: d }\n}", "li") == gtKeyword
    check kindOf(".a {\n  li:default, /* c */\n  b { c: d }\n}", "b") == gtKeyword
    check kindOf(".a {\n  slot:has-slotted, /* c */\n  b { c: d }\n}", "b") == gtKeyword
    check kindOf(".a {\n  input:default, // c\n  b { c: d }\n}", "input", scss = true) ==
      gtKeyword
    check kindOf(".a {\n  my-select:default,\n  b { c: d }\n}", "my-select") == gtKeyword
    check kindOf(".a {\n  video:paused,\n  b { c: d }\n}", "video") == gtKeyword
    check kindOf("@media print {\n  my-el:local(.x),\n  b {}\n}", "my-el") == gtKeyword
    check kindOf(".a {\n  div:-moz-only-whitespace,\n  b {}\n}", "div") == gtKeyword
    check kindOf(".a {\n  #{$p}:default,\n  b { c: d }\n}", ":default", scss = true) ==
      gtBuiltin

  test "Without '{', ';' or '}', 'name:value,' is a declaration for other values":
    check kindOf(".a {\n  font-family:Arial,\n    sans-serif;\n}", "font-family") ==
      gtKey
    check kindOf(".a {\n  transition:opacity .3s,\n    transform .3s;\n}", "transition") ==
      gtKey
    check kindOf(".a {\n  background-position:left,\n    right;\n}", "left") ==
      gtIdentifier

  test "An unknown pseudo-class in a selector list over lines reads as a value up to its '{'":
    # The first line guesses a value for `name:word,`; the lines without
    # '{', ';' or '}' go on with the guess.
    let list =
      tokens(".a {\n  x-el:custom-state,\n  y-el:custom-state,\n  b { c: d }\n}")
    check ("y-el", gtIdentifier) in list
    check ("b", gtKeyword) in list

  test "A line's own '{', ';' or '}' overrides the guess of the lines before":
    check kindOf(".a {\n  animation-play-state:paused,\n    running;\n}", "running") ==
      gtIdentifier
    check kindOf(".a {\n  x-el:custom-state\n  , b { c: d }\n}", "b") == gtKeyword
    check kindOf(".a {\n  x-el:custom-state,\n  b { c: d }\n}", "b") == gtKeyword
    check kindOf(".a {\n  b\n  : c;\n}", "c") == gtIdentifier

  test "A head cut after its name goes on on the next line":
    let lines = tokens(".a {\n  b\n  : c\n  d;\n}")
    check ("c", gtIdentifier) in lines
    check ("d", gtIdentifier) in lines
    check kindOf(".a {\n  b\n  :\n  c;\n}", "c") == gtIdentifier
    let open = tokens(".a {\n  b\n  : c\n  d\n  ;\n}")
    check ("c", gtIdentifier) in open
    check ("d", gtIdentifier) in open
    check kindOf(".a {\n  a\n  :hover,\n  b {}\n}", ":hover") == gtBuiltin
    check kindOf(".a {\n  div\n  {\n    color: red;\n  }\n}", "div") == gtKeyword
    let dashed = tokens(".a {\n  -webkit-user-modify\n  :read-only\n}")
    check ("-webkit-user-modify", gtKey) in dashed
    check ("read-only", gtIdentifier) in dashed
    check kindOf(".a {\n  b\n  , c {}\n}", "c") == gtKeyword
    let fonts = ".a {\n  font-family:Arial,\n    Helvetica,\n    sans-serif;\n}"
    check kindOf(fonts, "Helvetica") == gtIdentifier
    check kindOf(fonts, "sans-serif") == gtIdentifier
    check kindOf(".a {\n  :is(\n    a,\n    b\n  ) { c: d }\n}", "b") == gtKeyword

  test "Comments between a name and its ':' read as blanks":
    let note = tokens(".a {\n  b\n  // note\n  : c\n  d;\n}", scss = true)
    check ("c", gtIdentifier) in note
    check ("d", gtIdentifier) in note
    let inline = tokens(".a {\n  b /* x */ : c\n}")
    check ("b", gtKey) in inline
    check ("c", gtIdentifier) in inline
    check kindOf(".a {\n  b /* x */\n  : c\n}", "c") == gtIdentifier
    check kindOf(".a {\n  b /* x\n  */ : c\n}", "c") == gtIdentifier
    check kindOf(".a {\n  b\n  /* x\n  */\n  : c\n}", "c") == gtIdentifier
    check kindOf(".a {\n  -x /* y */\n  : z\n}", "z") == gtIdentifier
    check kindOf(".a {\n  a /* x */ :hover,\n  b {}\n}", ":hover") == gtBuiltin

  test "A comment after ':' is no blank":
    check kindOf(".a {\n  a:/* c */hover {\n  }\n}", "a", scss = true) == gtKeyword
    check kindOf(".a {\n  margin:/* c */auto {\n  }\n}", "margin", scss = true) ==
      gtKeyword
    check kindOf(".a {\n  margin:/* c */ auto {\n  }\n}", "margin", scss = true) == gtKey
    # Without '{', ';' or '}' the head is read after the comment too, and the
    # line reads as a selector as with '{'.
    let pseudo = ".a {\n  a:/* c */hover,\n  b {}\n}"
    for scss in [false, true]:
      check kindOf(pseudo, "a", scss) == gtKeyword
      check kindOf(pseudo, "hover", scss) ==
        kindOf(".a {\n  a:/* c */hover {}\n}", "hover", scss)

  test "A line rereads by how its statement began":
    check kindOf(".x {\n  @extend .a,\n    .b;\n}", ".b", scss = true) == gtTypeName
    check kindOf(".x {\n  @extend .a,\n    %b;\n}", "%b", scss = true) == gtTypeName
    let nested = ".a {\n  font:\n    bold {\n      family: x;\n    }\n}"
    check kindOf(nested, "bold", scss = true) == gtIdentifier
    check kindOf(nested, "bold") == gtKeyword
    check kindOf(".a {\n  $list:\n    a,\n    b;\n}", "b", scss = true) == gtIdentifier

  test "The first code after a comment or string from a line before rereads its line":
    check kindOf(".a {\n  x-el:custom-state /* c\n  */ , b { c: d }\n}", "b") ==
      gtKeyword
    check kindOf(".a {\n  x-el:custom-state /* c\n  */ /* d */ , b { c: d }\n}", "b") ==
      gtKeyword

  test "A comment or string closing at its line end keeps no mark over the line":
    check not stateAfter(".a {\n  b: c /* x\n  */\n\n").codeOnLine
    check not stateAfter(".a {\n  b: c /* x\n  */  \n").codeOnLine
    check not stateAfter(".a {\n  b: \"x\\\n  y\"\n").codeOnLine
    check not stateAfter(".a {\n  b: c /* x\n  */\f\n").codeOnLine
    check not stateAfter(".a {\n  b: c /* x\n  */\v\n").codeOnLine

  test "Newer pseudo-classes in a selector list":
    check kindOf(".a {\n  li:target-current,\n  b { c: d }\n}", "li") == gtKeyword
    check kindOf(".a {\n  li:target-before,\n  b { c: d }\n}", "li") == gtKeyword
    check kindOf(".a {\n  li:target-after,\n  b { c: d }\n}", "li") == gtKeyword
    check kindOf(".a {\n  h1:heading,\n  b { c: d }\n}", "h1") == gtKeyword
    check kindOf(".a {\n  button:interest-source,\n  b { c: d }\n}", "button") ==
      gtKeyword
    check kindOf(".a {\n  div:interest-target,\n  b { c: d }\n}", "div") == gtKeyword
    check kindOf(".a {\n  div :deep(.x),\n  b { c: d }\n}", "div") == gtKeyword

  test "Without '{', ';' or '}', a name with a leading '-' is a property":
    check kindOf(".a {\n  -webkit-user-modify:read-only\n}", "-webkit-user-modify") ==
      gtKey
    check kindOf(".a {\n  --x:hover\n}", "--x") == gtKey

  test "SCSS: a nested selector starting with an interpolation":
    let src = ".btn {\n  #{&}--primary:hover { color: red; }\n}"
    check kindOf(src, ":hover", scss = true) == gtBuiltin
    check kindOf(src, "color", scss = true) == gtKey
    check kindOf(".a {\n  #{$p}-top: 1px;\n}", "-top", scss = true) == gtKey

  test "SCSS: a name going on after an interpolation that opens a selector":
    check kindOf(".a {\n  #{&}--primary { c: d }\n}", "--primary", scss = true) ==
      gtSpecialVar
    check kindOf(".a { @at-root #{&}__b { c: d } }", "__b", scss = true) == gtSpecialVar
    check kindOf(".a { #{$x} b { c: d } }", "b", scss = true) == gtKeyword

  test "Without '{', ';' or '}', 'name:' and a value other than a pseudo-class is a declaration":
    check tokens(".a {\n  color:red\n}") ==
      @[
        (".a", gtTypeName),
        ("{", gtPunctuation),
        ("color", gtKey),
        (":", gtPunctuation),
        ("red", gtIdentifier),
        ("}", gtPunctuation),
      ]
    check kindOf(".a {\n  float:left\n}", "float") == gtKey
    check kindOf(".a {\n  margin:-1px\n}", "margin") == gtKey
    check kindOf(".a {\n  color:#fff\n}", "#fff") == gtHexNumber

  test "A value goes on over lines up to its ';'":
    let toks =
      tokens(".a {\n  grid-template-areas:\n    \"a b\"\n    \"c d\";\n  b: c;\n}")
    check ("\"c d\"", gtStringLit) in toks
    check ("b", gtKey) in toks

  test "A selector goes on over lines up to its '{'":
    check kindOf("h1,\nh2:hover\n{}", ":hover") == gtBuiltin
    check kindOf(".a {\n  .b,\n  .c\n  { color: red }\n}", "color") == gtKey

suite "syntax_css - at-rules":
  test "Media queries":
    check tokens("@media screen and (min-width: 768px) {}") ==
      @[
        ("@media", gtKeyword),
        ("screen", gtIdentifier),
        ("and", gtKeyword),
        ("(", gtPunctuation),
        ("min-width", gtKey),
        (":", gtPunctuation),
        ("768px", gtDecNumber),
        (")", gtPunctuation),
        ("{", gtPunctuation),
        ("}", gtPunctuation),
      ]

  test "Range media features":
    check kindOf("@media (400px <= width <= 700px) {}", "width") == gtKey

  test "Rules and declarations inside at-rule blocks":
    check kindOf("@media print { .a { color: red } }", ".a") == gtTypeName
    check kindOf("@media print { .a { color: red } }", "color") == gtKey
    check kindOf("@font-face { font-family: \"X\"; }", "font-family") == gtKey
    check kindOf("@page { margin: 1in }", "margin") == gtKey

  test "Any at-keyword is a keyword":
    check kindOf("@charset \"UTF-8\";", "@charset") == gtKeyword
    check kindOf("@-webkit-keyframes f {}", "@-webkit-keyframes") == gtKeyword
    check kindOf("@tailwind base;", "@tailwind") == gtKeyword

  test "Imports":
    check tokens("@import url(foo.css) screen;") ==
      @[
        ("@import", gtKeyword),
        ("url", gtFunctionName),
        ("(", gtPunctuation),
        ("foo.css", gtStringLit),
        (")", gtPunctuation),
        ("screen", gtIdentifier),
        (";", gtPunctuation),
      ]

  test "A dotted name in a prelude is no class":
    check kindOf("@layer framework.base;", "base") == gtIdentifier
    check kindOf("@layer framework.base;", ".base") == gtEof
    check kindOf("@layer reset, a.b.c;", "c") == gtIdentifier
    check kindOf("@layer a.b { .c {} }", ".c") == gtTypeName

  test "Supports and page":
    check kindOf("@supports not (display: grid) {}", "not") == gtKeyword
    check kindOf("@supports not (display: grid) {}", "display") == gtKey
    check kindOf("@page :first {}", ":first") == gtBuiltin

  test "A prelude goes on over lines":
    check kindOf("@media screen,\n  (min-width: 1px) {}", "min-width") == gtKey

  test "An at-rule after a declaration missing its ';' starts anew":
    check kindOf(".a {\n  color: red\n  @media print {}\n}", "print") == gtIdentifier
    check stateAfter(".a {\n  color: red\n  @media print {") ==
      CssState(blockDepth: 2, part: cpStatement)

suite "syntax_css - comments":
  test "A block comment over lines is one token":
    check tokens("/* a\n   b */ a {}") ==
      @[
        ("/* a\n   b */", gtLongComment),
        ("a", gtKeyword),
        ("{", gtPunctuation),
        ("}", gtPunctuation),
      ]

  test "An open block comment is carried in the state":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("/* open")
    g.cssNextToken()
    check g.kind == gtLongComment
    check g.state == gtLongComment

  test "Comments keep the place in a statement":
    check kindOf(".a { color: /* c */ red; b: c }", "b") == gtKey

  test "'//' is no comment in CSS":
    check kindOf("a { b: 1 // 2 }", "/") == gtOperator

suite "syntax_css - strings":
  test "A '\\' at the line end continues a string":
    let src = "a { content: \"a\\\nb\"; color: red }\n.b {}"
    check tokens(src) ==
      @[
        ("a", gtKeyword),
        ("{", gtPunctuation),
        ("content", gtKey),
        (":", gtPunctuation),
        ("\"a\\", gtStringLit),
        ("\n", gtStringLit),
        ("b\"", gtStringLit),
        (";", gtPunctuation),
        ("color", gtKey),
        (":", gtPunctuation),
        ("red", gtIdentifier),
        ("}", gtPunctuation),
        (".b", gtTypeName),
        ("{", gtPunctuation),
        ("}", gtPunctuation),
      ]
    check stateAfter(src) == CssState()

  test "A CRLF after the '\\' is one break":
    check kindOf("a { b: 'x\\\r\ny'; c: d }", "c") == gtKey

  test "An escaped '\\' at the line end ends the string there":
    check kindOf("a { b: 'x\\\\\n}\n.c {}", ".c") == gtTypeName

  test "An empty line after the '\\' ends the string":
    let src = "a { b: 'x\\\n\n}\n.c {}"
    check kindOf(src, ".c") == gtTypeName
    check stateAfter(src) == CssState()

  test "A string without '\\' ends at its line end":
    check kindOf("a { b: 'x\n}\n.c {}", ".c") == gtTypeName

  test "The continued string is carried":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a { b: 'x\\\ny' }")
    while g.buf[g.pos] != '\n':
      g.cssLikeNextToken(scss = false)
    check g.state == gtStringLit
    check g.lang.css.stringQuote == '\''

suite "syntax_css - state":
  test "Block depth":
    check stateAfter("a { b { c: d;").blockDepth == 2
    check stateAfter("a { b { } }").blockDepth == 0

  test "A stray '}' leaves the depth at 0":
    check stateAfter("}").blockDepth == 0

  test "An open value is carried":
    check stateAfter(".a {\n  transition:").part == cpValue

  test "A ';' or brace drops unclosed brackets":
    check stateAfter(".a { color: rgb(1, 2;") == CssState(blockDepth: 1)
    check stateAfter(".a { b[x {") == CssState(blockDepth: 2)

suite "syntax_scss - SCSS":
  test "Line comments":
    check tokens("// a { b }\na {}", scss = true)[0] == ("// a { b }", gtComment)

  test "Variables":
    check tokens("$primary: #333 !default;", scss = true) ==
      @[
        ("$primary", gtSpecialVar),
        (":", gtPunctuation),
        ("#333", gtHexNumber),
        ("!default", gtKeyword),
        (";", gtPunctuation),
      ]
    check kindOf(".a { $local: 1px; width: $local }", "$local", scss = true) ==
      gtSpecialVar

  test "Maps over lines":
    let toks =
      tokens("$m: (\n  small: 576px, // c\n  'medium': 768px,\n);", scss = true)
    check ("small", gtKey) in toks
    check ("'medium'", gtStringLit) in toks
    check ("// c", gtComment) in toks

  test "Mixins and functions":
    check kindOf("@mixin respond($bp) {}", "respond", scss = true) == gtFunctionName
    check kindOf("@mixin clearfix {}", "clearfix", scss = true) == gtFunctionName
    check kindOf("@function double($n) {}", "double", scss = true) == gtFunctionName
    check kindOf("a { @include respond(md); }", "respond", scss = true) == gtFunctionName
    check kindOf("a { @include respond(md); }", "md", scss = true) == gtIdentifier
    check kindOf("a { @include clearfix; }", "clearfix", scss = true) == gtFunctionName

  test "A module's member":
    let toks = tokens("a { @include m.foo; width: math.div(10px, 2); }", scss = true)
    check ("m", gtIdentifier) in toks
    check ("foo", gtFunctionName) in toks
    check ("math", gtIdentifier) in toks
    check ("div", gtFunctionName) in toks

  test "Placeholders and @extend":
    check kindOf("%btn {}", "%btn", scss = true) == gtTypeName
    check kindOf("a { @extend %btn; }", "%btn", scss = true) == gtTypeName
    check kindOf("a { @extend .btn; }", ".btn", scss = true) == gtTypeName
    check kindOf("a { @extend #main; }", "#main", scss = true) == gtSpecialVar
    check kindOf("a { @extend .a !optional; }", "!optional", scss = true) == gtKeyword
    check kindOf("a { @extend a:hover; }", ":hover", scss = true) == gtBuiltin

  test "The prelude of @at-root is a selector, unless a query":
    let toks = tokens("@at-root .a.b {}", scss = true)
    check (".a", gtTypeName) in toks
    check (".b", gtTypeName) in toks
    check kindOf("@at-root (without: media) {}", "without", scss = true) == gtKey

  test "Nested properties":
    let toks = tokens(".a {\n  font: {\n    family: x;\n  }\n}", scss = true)
    check ("font", gtKey) in toks
    check ("family", gtKey) in toks
    check kindOf(
      ".a {\n  margin: auto {\n    bottom: 1px;\n  }\n}", "margin", scss = true
    ) == gtKey
    check kindOf(".a { a:hover { } }", ":hover", scss = true) == gtBuiltin
    check kindOf("a { width: 10 % 3 }", "%", scss = true) == gtOperator

  test "The parent selector with a suffix":
    check kindOf(".a { &__icon {} }", "&__icon", scss = true) == gtSpecialVar

  test "Interpolation in a selector":
    check tokens(".col-#{$i} {}", scss = true) ==
      @[
        (".col-", gtTypeName),
        ("#{", gtOperator),
        ("$i", gtSpecialVar),
        ("}", gtOperator),
        ("{", gtPunctuation),
        ("}", gtPunctuation),
      ]

  test "The rest of a name an interpolation cuts keeps its class":
    let toks = tokens("a { &-#{$s}-lg .b-#{$x}#{$y}c, .#{$z}d {} }", scss = true)
    check ("&-", gtSpecialVar) in toks
    check ("-lg", gtSpecialVar) in toks
    check ("c", gtTypeName) in toks
    check (".", gtTypeName) in toks
    check ("d", gtTypeName) in toks

  test "A name after a blank does not continue the name":
    check kindOf(".a-#{$x} b {}", "b", scss = true) == gtKeyword

  test "Interpolation in a property and a value":
    let toks = tokens("a { margin-#{$side}: 0; b: #{$c}px; }", scss = true)
    check ("margin-", gtKey) in toks
    check ("$side", gtSpecialVar) in toks
    check ("$c", gtSpecialVar) in toks

  test "A statement starting with an interpolation":
    check kindOf(".a { #{$sel} .b { } }", ".b", scss = true) == gtTypeName
    check kindOf(".a { #{$p}-top: 1px; }", "-top", scss = true) == gtKey

  test "Interpolation in a string stays in the string":
    check kindOf("a { b: \"#{$a \"q\"} x\" }", "\"#{$a \"q\"} x\"", scss = true) ==
      gtStringLit

  test "url() with a variable is an expression":
    check kindOf("a { b: url($base + \"/a.png\") }", "$base", scss = true) ==
      gtSpecialVar

  test "url() with '//' is a string, not a comment":
    check kindOf("a { b: url(//cdn/a.png) }", "//cdn/a.png", scss = true) == gtStringLit

  test "'//' or braces in url() do not decide a statement":
    let src = ".a {\n  background:url(//cdn/x.png);\n  color: red;\n}"
    let toks = tokens(src, scss = true)
    check ("background", gtKey) in toks
    check ("//cdn/x.png", gtStringLit) in toks
    check ("color", gtKey) in toks
    check kindOf(".a {\n  b:url(data:x{y)\n}", "b") == gtKey

  test "Interpolation in url()":
    let toks = tokens("a { b: url(#{$base}/x.png); }", scss = true)
    check ("#{", gtOperator) in toks
    check ("$base", gtSpecialVar) in toks
    check kindOf("a { b: url(x/#{$c}) }", "$c", scss = true) == gtSpecialVar

  test "The argument of url() goes on after an interpolation":
    let src = ".a { b: url(#{$cdn}//x/a.png); c: d }\n.e { f: g }"
    let toks = tokens(src, scss = true)
    check ("//x/a.png", gtStringLit) in toks
    check ("c", gtKey) in toks
    check (".e", gtTypeName) in toks
    check stateAfter(src, scss = true) == CssState()
    check kindOf("a { b: url(x#{$c}/a.png) }", "/a.png", scss = true) == gtStringLit
    check kindOf("a { b: url(#{$c}) d }", "d", scss = true) == gtIdentifier
    check stateAfter("a { b: url(#{$c}/x\n", scss = true) ==
      CssState(blockDepth: 1, part: cpValue, head: chSpacedDeclaration, parenDepth: 1)

  test "'//' in url() after an interpolation does not decide a statement":
    let src = ".a {\n  b:url(#{$c}//x{y);\n  color: red;\n}"
    check kindOf(src, "b", scss = true) == gtKey
    check kindOf(src, "color", scss = true) == gtKey

  test "A string in an interpolation in a string may hold a brace":
    let src = ".a { b: \"#{\"}\"}\"; }"
    check tokens(src, scss = true)[4 .. 6] ==
      @[("\"#{\"}\"}\"", gtStringLit), (";", gtPunctuation), ("}", gtPunctuation)]
    check stateAfter(src, scss = true) == CssState()
    check kindOf(".a {\n  b:\"#{\"}\"}\";\n}", "b", scss = true) == gtKey

  test "Control directives":
    let toks = tokens("@if $a == up and $b != null {} @else if not $c {}", scss = true)
    check ("@if", gtKeyword) in toks
    check ("==", gtOperator) in toks
    check ("and", gtKeyword) in toks
    check ("!=", gtOperator) in toks
    check ("null", gtBoolean) in toks
    check ("if", gtKeyword) in toks
    check ("not", gtKeyword) in toks
    check kindOf("@each $n in $list {}", "in", scss = true) == gtKeyword
    check kindOf("@for $i from 1 through 3 {}", "through", scss = true) == gtKeyword
    check kindOf("@use \"sass:math\" as m;", "as", scss = true) == gtKeyword

  test "SCSS words in CSS":
    check kindOf("a { b: true }", "true") == gtIdentifier
    check kindOf("@media a as b {}", "as") == gtIdentifier

  test "An unclosed interpolation ends with the statement":
    check stateAfter("a { b: #{$c;", scss = true) == CssState(blockDepth: 1)

  test "An interpolation goes on over lines up to its '}'":
    let src = ".a {\n  .b {\n    width: #{\n      $x\n    };\n  }\n  color: red;\n}"
    let toks = tokens(src, scss = true)
    check ("$x", gtSpecialVar) in toks
    check toks[8 .. 9] == @[("}", gtOperator), (";", gtPunctuation)]
    check kindOf(src, "color", scss = true) == gtKey
    check kindOf(src, "red", scss = true) == gtIdentifier
    check stateAfter(src, scss = true) == CssState()

  test "Deeply nested strings and interpolations do not overflow":
    let src = ".a { b: " & "\"#{".repeat(200_000) & " }"
    discard tokens(src, scss = true)
    check stateAfter(src, scss = true).blockDepth == 1

  test "A minified line reads no head for a statement its line ends":
    # `cursor:default` asks whether a selector list follows by the line's
    # last code: read per rule, that is quadratic on one line. Only a line
    # without a terminator keeps the head for the next line.
    for scss in [false, true]:
      check stateAfter(".x{cursor:default;", scss).head == chNone
      check stateAfter(".x{cursor:default}.y{cursor:default", scss).head == chDeclaration
    # A loose guard against a hang; the linear read takes milliseconds.
    let src = ".x{cursor:default;b:c}".repeat(40_000)
    for scss in [false, true]:
      var g: GeneralTokenizer
      g.initGeneralTokenizer(src)
      let start = getMonoTime()
      while true:
        g.cssLikeNextToken(scss)
        if g.kind == gtEof:
          break
      check getMonoTime() - start < initDuration(seconds = 60)
    check kindOf(".x{cursor:default}", "cursor") == gtKey

  test "A call in url() is an expression in SCSS":
    let toks = tokens("a { b: url(map-get($m, a)); }", scss = true)
    check ("map-get", gtFunctionName) in toks
    check ("$m", gtSpecialVar) in toks
    check kindOf("a { b: url(x(y)) }", "x(y") == gtStringLit

  test "A class after a tag in a prelude":
    check kindOf("@scope (div.card) {}", ".card") == gtTypeName
    check kindOf("@include m.mixin;", "m", scss = true) == gtIdentifier

suite "syntax_css - names":
  test "Language names":
    check getSourceLanguage("css") == langCss
    check getSourceLanguage("CSS") == langCss
    check getSourceLanguage("scss") == langScss
    check sourceLanguageToFiletype[langCss] == "css"
    check sourceLanguageToFiletype[langScss] == "scss"

suite "syntax_css - block body":
  proc bodyTokens(src: string): seq[(string, TokenClass)] =
    var g: GeneralTokenizer
    g.initGeneralTokenizer(src)
    g.lang.css.bodyOnly = true
    for _ in 0 .. src.len * 2 + 8:
      g.cssNextToken
      if g.kind == gtEof:
        return
      if g.kind != gtWhitespace:
        result.add (src[g.start ..< g.start + g.length], g.kind)
    raiseAssert "no EOF for " & src.escape

  test "Declarations and rules at the top level":
    let toks = bodyTokens("color: red;\na:hover { b: c; }\nmargin: 0")
    check toks[0 .. 1] == @[("color", gtKey), (":", gtPunctuation)]
    check ("red", gtIdentifier) in toks
    check ("a", gtKeyword) in toks
    check (":hover", gtBuiltin) in toks
    check ("margin", gtKey) in toks

  test "A stray } stays at the top level":
    check ("color", gtKey) in bodyTokens("}\ncolor: red;")
