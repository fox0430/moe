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

## Tests for line_indent.nim: where `==` puts a line.

import std/[options, strutils, unittest]

import pkg/results

import ../src/moepkg/[buffer, types, config]
import ../src/moepkg/buffer/highlight
import ../src/moepkg/syntax/tokenizer
import ../src/moepkg/command_handlers/insert_commands

proc newState(): EditorState =
  let cfg = newEditorConfig()
  cfg.standard.smartIndent = false
  EditorState(activeWindow: EditorWindow(), config: cfg)

proc reindentAll(
    language: SourceLanguage,
    text: string,
    expandTab = true,
    syntax = none(SourceLanguage),
): string =
  ## `==` on each line of `text`, from the top.
  let
    buffer = newTextBuffer(text)
    state = newState()
  buffer.language = language
  if syntax.isSome:
    buffer.setSyntaxLanguage(syntax.get)
  # The buffer's own, which no default for the language can win over.
  buffer.localIndent =
    LocalIndent(tabStop: some(2), shiftWidth: some(0), expandTab: some(expandTab))
  for line in 0 ..< buffer.len:
    buffer.updateHighlight()
    check buffer.reindentLine(state, line).isOk
  var lines: seq[string]
  for line in 0 ..< buffer.len:
    lines.add buffer.getLine(line)
  lines.join("\n")

proc flattened(text: string): string =
  var lines: seq[string]
  for line in text.splitLines:
    lines.add line.strip(trailing = false)
  lines.join("\n")

template checkRebuilt(language: SourceLanguage, text: string) =
  ## `text` comes back from its lines with no indent, and stays as it is.
  let want = text
  check reindentAll(language, want.flattened) == want
  check reindentAll(language, want) == want

template checkKept(language: SourceLanguage, text: string) =
  let want = text
  check reindentAll(language, want) == want

suite "line indent: brackets":
  test "blocks, closers and what follows them":
    checkRebuilt langRust,
      "fn f() {\n  if a {\n    b();\n  } else {\n    c();\n  }\n  d();\n}"

  test "a line after a call over lines goes back to the statement":
    checkRebuilt langC, "int f() {\n  foo(\n    a,\n    b);\n  bar();\n}"

  test "arguments lined up with the first stay":
    checkKept langC, "int f() {\n  foo(a,\n      b);\n  bar();\n}"

  test "a statement going on is a step in, and keeps a deeper indent":
    checkRebuilt langC, "int f() {\n  x = a +\n    b;\n  bar();\n}"
    checkKept langC, "int f() {\n  x = a +\n      b;\n  bar();\n}"

  test "a chain of calls":
    checkRebuilt langRust,
      "fn f() {\n  let x = a\n    .b()\n    .c(|d| {\n      e\n    });\n  g();\n}"

  test "what an = gives counts from its own line":
    checkKept langRust,
      "fn f() {\n  let x =\n    match y {\n      _ => 1,\n    };\n  z();\n}"

  test "a where clause and an initializer list stay a step in":
    checkKept langRust, "fn f<T>()\nwhere\n  T: A,\n  U: B,\n{\n  a();\n}"
    checkKept langCpp, "A::A() :\n  b(1),\n  c(2)\n{\n  d();\n}"

  test "with tabs":
    check reindentAll(langGo, "func f() {\nfoo()\n  }", expandTab = false) ==
      "func f() {\n\tfoo()\n}"

suite "line indent: C and JS families":
  test "a control statement without braces":
    checkRebuilt langC, "int f() {\n  if (a)\n    b();\n  else\n    c();\n  d();\n}"

  test "case labels":
    checkRebuilt langC,
      "int f() {\n  switch (a) {\n    case 1:\n      b();\n      break;\n    default:\n      c();\n  }\n}"

  test "case labels at the depth of the switch stay":
    checkKept langC,
      "int f() {\n  switch (a) {\n  case 1:\n    b();\n  default:\n    c();\n  }\n}"
    checkRebuilt langGo,
      "func f() {\n\tswitch a {\n\tcase 1:\n\t\tb()\n\tdefault:\n\t\tc()\n\t}\n}".replace(
        "\t", "  "
      )

  test "directives and goto labels stay and move nothing":
    checkKept langC, "int f() {\n#ifdef A\n  b();\n#endif\nout:\n  c();\n}"

  test "the contents of a namespace":
    checkKept langCpp, "namespace a {\nint b;\nint c;\n}"

  test "JSX elements stay":
    checkKept langJsx, "const a = (\n  <b>\n    <c/>\n  </b>\n);\nd();"

suite "line indent: words and indent as blocks":
  test "shell":
    checkRebuilt langBash,
      "if a; then\n  b\nelse\n  c\nfi\nfor i in a; do\n  b\ndone\ncase $x in\n  a)\n    b\n    ;;\nesac"

  test "a list in a shell array":
    checkRebuilt langBash, "a=(\n  'b'\n  # c\n  'd'\n)"

  test "Lua":
    checkRebuilt langLua,
      "local function f(a)\n  if a then\n    b()\n  else\n    c()\n  end\n  return d\nend"

  test "Python: a header's body steps in, and a shallower line stays":
    check reindentAll(langPython, "if a:\nb()") == "if a:\n  b()"
    checkKept langPython, "def f():\n  if a:\n    b()\n  c()\nd()"
    check reindentAll(langPython, "a()\n    b()") == "a()\nb()"

  test "Nim: a body steps in, and a shallower line stays":
    checkKept langNim,
      "proc f(a: int) =\n  ## Doc.\n  let b =\n    if a > 0:\n      1\n    else:\n      2\n  if b == 1:\n    echo b\n  echo \"\"\n  c()\n\nd()"
    check reindentAll(langNim, "if a:\nb()") == "if a:\n  b()"

  test "YAML stays":
    checkKept langYaml, "on:\n  push:\n  pull:\n    - a\n  b:\n  - c"

suite "line indent: text":
  test "a string or comment over lines stays":
    checkKept langC, "/*\n   a\n b\n*/\nint c;"
    checkKept langPython, "a = \"\"\"\n     b\n  c\n\"\"\""

  test "a line of blanks loses them":
    check reindentAll(langC, "int f() {\n   \n}") == "int f() {\n\n}"

  test "a language with no rules takes the indent of the line above":
    check reindentAll(langMarkdown, "  a\n\nb") == "  a\n\n  b"

suite "line indent: lines correctly placed stay":
  test "a here-document, and what follows it":
    checkKept langBash, "cat <<EOT\n  x\ny\n  z\nEOT\nb"
    checkKept langBash, "f() {\n  cat <<EOT\nx\n  y\nEOT\n  b\n}"
    checkKept langZsh, "cat <<EOT\n  x\ny\nEOT\nb"

  test "a Nim line after an ending that needs more":
    checkKept langNim, "proc f(): int =\n  if a:\n    return\n      b(c)\n  d()"
    checkKept langNim, "proc f() =\n  if a:\n    return\n  if b:\n    c()\n  d()"
    checkKept langNim, "let a = \"b\" &\n  \"c\"\nd()"
    checkKept langNim, "for a in\n    b:\n  c()"

  test "what follows a Nim object with no fields":
    checkKept langNim, "type\n  A* = object of B\n\nproc d() =\n  e()"
    checkKept langNim, "type A* = object of B\nconst c = 1"
    checkKept langNim,
      "type\n  A* = object of B\n    c: int\n  D = object of B\n  E = int"
    for body in ["object", "ref object", "ptr object", "tuple", "object # c"]:
      checkKept langNim, "type A* = " & body & "\n\nproc b() =\n  c()"
      checkKept langNim, "type\n  A = " & body & "\n  B = " & body & "\n  C = int"
      checkKept langNim, "when a:\n  type B = " & body & "\nelse:\n  c()"
    # A field is in the body all the same.
    checkRebuilt langNim, "type A = object\n  b: int"
    checkRebuilt langNim, "type A = ref object of B\n  c*, d: int"
    checkKept langNim, "type\n  A = object\n    b: int\n    c: int\n  D = int"

  test "designated initializers and a Rust rest":
    checkRebuilt langC, "struct a b = {\n  .c = 1,\n  .d = 2,\n  .e = 3,\n};"
    checkRebuilt langRust,
      "fn f() {\n  let a = A {\n    b,\n    ..Default::default()\n  };\n  c();\n}"

  test "an expression over three lines or more in a bracket":
    checkRebuilt langJavaScript, "if (\n  a &&\n  b &&\n  c &&\n  d\n) {\n  e();\n}"
    checkKept langC,
      "int f() {\n  if (a\n      || b\n      || c\n      || d)\n    e();\n}"
    checkKept langJava, "class A {\n  int b = c(\n      d +\n      e +\n      f);\n}"
    checkKept langRust, "fn f() {\n  if (a\n    && b\n    && c)\n  {\n    d();\n  }\n}"

  test "a list wrapped after a comma, and what follows it":
    checkKept langC, "int f() {\n  int a = 1,\n      b = 2,\n      d = 3;\n  c();\n}"
    checkKept langCss, "a {\n  transition: b 1s,\n    c 2s,\n    e 3s;\n  d: e;\n}"
    checkKept langJavaScript, "function f() {\n  let a = 1,\n      b = 2;\n  c();\n}"
    checkKept langTypeScript,
      "a({\n  b: c\n    ? 'd'\n    : 'e',\n  f: g,\n  h: i,\n});"
    checkKept langLua, "local a = b,\n  c\nd()"

  test "items of a list in a block stay level":
    checkRebuilt langC, "enum a {\n  B,\n  C = 1,\n  D,\n};"
    checkRebuilt langC, "int a[] = {\n  1,\n  2,\n  3,\n};"
    checkRebuilt langRust, "struct A {\n  b: C,\n  d: E,\n  f: G,\n}"
    checkRebuilt langJavaScript, "a = {\n  b: 1,\n  c: 2,\n  d,\n};"
    check reindentAll(langC, "int a[] = {\n  1,\n      2,\n};") ==
      "int a[] = {\n  1,\n  2,\n};"

  test "the branches of an #if count once":
    checkKept langC,
      "int f() {\n#ifdef A\n  if (a) {\n#else\n  if (b) {\n#endif\n    c();\n  }\n  d();\n}\nint e;"
    checkKept langC,
      "int f() {\n#if A\n  if (a) {\n#elif B\n  if (b) {\n#if C\n    g();\n#endif\n#else\n  {\n#endif\n    c();\n  }\n}\nint e;"

suite "line indent: lines too deep come back":
  test "a declaration after an annotation or attribute":
    check reindentAll(
      langJava, "class A {\n  @Override\n        public void f() {\n  }\n}"
    ) == "class A {\n  @Override\n  public void f() {\n  }\n}"
    check reindentAll(langJava, "class A {\n  @B(c = \"d\")\n      void f() {\n  }\n}") ==
      "class A {\n  @B(c = \"d\")\n  void f() {\n  }\n}"
    check reindentAll(langRust, "#[derive(Debug)]\n    struct A {\n  b: C,\n}") ==
      "#[derive(Debug)]\nstruct A {\n  b: C,\n}"

suite "line indent: lines nothing sure is known of":
  test "a blank line in a shell script or Lua":
    checkRebuilt langBash, "if a; then\n  b\n\n  c\nfi"
    checkRebuilt langZsh, "if a; then\n  b\n\n  c\nfi"
    checkRebuilt langLua, "local a = 1\n\nlocal b = 2"
    check reindentAll(langLua, "if a then\n  b()\n   \nend") == "if a then\n  b()\n\nend"

  test "a line of blanks in YAML loses them":
    check reindentAll(langYaml, "a:\n  b: 1\n  \n  c: 2") == "a:\n  b: 1\n\n  c: 2"
    checkKept langYaml, "a: |\n  b\n   \n  c"

  test "without the language's highlighting, every line stays":
    for (language, text) in {
      langC: "int f() {\n  if (a) {\n    b();\n  }\n}",
      langPython: "def f():\n  if a:\n    b()",
    }:
      check reindentAll(language, text, syntax = some(langNone)) == text
    check reindentAll(langC, "int f() {\nb();\n}", syntax = some(langCpp)) ==
      "int f() {\n  b();\n}"

  test "an indent of the right width keeps its blanks":
    let text = "proc f() =\n  a()\n  if b:\n    c()"
    check reindentAll(langNim, text, expandTab = false) == text

  test "after a line past the highlight's limit":
    let items = "12,".repeat(1100)
    checkRebuilt langJavaScript, "const a = [" & items & "];\nconst b = 1;\nc();"
    checkRebuilt langC, "int a[] = {" & items & "};\nint b;\nint c;"
    checkRebuilt langRust, "fn f() {\n  a([" & items & "]);\n  b();\n}"
    checkRebuilt langJson, "{\n  \"a\": [" & items & "1],\n  \"b\": 1\n}"
    checkRebuilt langPython, "a = [" & items & "]\nb = 1\nc()"
    checkRebuilt langNim, "let a = [" & items & "]\nlet b = 1\nc()"
    checkKept langNim, "f(a, [" & items & "],\n  b)\nc()"
    checkKept langPython, "if a in [" & items & "]:\n  b()\nc()"
    # What it opens past the limit is not known.
    checkKept langC,
      "int f() {\n  x = \"" & items & "\"; if (a) {\n    b();\n  }\n  c();\n}"
    # A comment there hides nothing.
    checkRebuilt langC, "int f() { // " & items & "\n  b();\n}"

suite "line indent: strings over lines":
  test "a Java text block":
    checkKept langJava,
      "class A {\n  String s = \"\"\"\n      a {\n    \\\"\"\" (\n      \"\"\";\n  int b;\n}"

  test "C# verbatim and raw strings":
    checkKept langCsharp,
      "class A {\n  string s = @\"\n a {\n   b \"\"(\n\";\n  int c;\n}"
    checkKept langCsharp, "class A {\n  string s = $@\"\n a {\n\";\n  int c;\n}"
    checkKept langCsharp,
      "class A {\n  string s = $@\"a {G(\"x\")}\n   from {{t}}\n b = 1\";\n  int c;\n}"
    checkKept langCsharp,
      "class A {\n  string s = \"\"\"\"\n   a { \"\"\"\n    \"\"\"\";\n  int c;\n}"

suite "line indent: Nim lines going on":
  test "after a comparison or an operator spelt as a word":
    for operator in ["==", "!=", "<=", ">=", "<", ">", "div", "mod", "notin", "is"]:
      checkRebuilt langNim, "let j = a " & operator & "\n  b\nc()"
      checkKept langNim, "if a " & operator & "\n    b:\n  c()"

  test "before one":
    checkKept langNim, "let j = a\n  div b\nc()"
    checkKept langNim, "let j = a\n  != b\nc()"

  test "a line that only starts or ends like one":
    check reindentAll(langNim, "a()\n  not b") == "a()\nnot b"
    checkRebuilt langNim, "let a =\n  b\nc()"

  test "the branches of an expression lined up":
    checkKept langNim, "let a = if b: 1\n        else: 3\nc()"
    checkKept langNim, "let a = if b: 1\n        elif c: 2\n        else: 3\nd()"
    checkKept langNim, "let d = case e\n        of f: 1\n        else: 2\ng()"
    checkKept langNim, "let a = if b:\n          1\n        else:\n          2\nc()"
    # Those of a statement are no deeper than it.
    check reindentAll(langNim, "if a:\n  b()\n    else:\n  c()") ==
      "if a:\n  b()\n  else:\n    c()"

  test "a condition over lines, deeper than the body":
    checkKept langNim, "if a and\n    b:\n  c()\nd()"
    checkKept langNim, "if a and\n    b or\n    c:\n  d()"

  test "the end of a pragma over lines":
    checkRebuilt langNim, "proc f() {.\n  gcsafe\n.} =\n  discard"

  test "a prefix operator starts a statement":
    checkRebuilt langNim, "a()\n?b()\nc()"
    checkKept langNim, "proc f() =\n  a()\n  ?b()\n  ?c.d(e)"
    checkKept langNim, "let a = b\n  % c\nd()"

  test "a header ending with a number's suffix":
    checkKept langNim, "proc f() =\n  if b < 0x80'u8:\n    c()\n  d()"
    checkKept langNim, "const a = [\n  (0x1'i32, 0x2'i32),\n  (0x3'i32, 0x4'i32),\n]"
    checkKept langNim, "if a == '\\'' or a == ':':\n  b()"

  test "the names of an import below it":
    checkRebuilt langNim, "from a import\n  b, c\nimport\n  d"

  test "the block of a pragma":
    checkKept langNim,
      "proc f() =\n  a()\n  {.cast(raises: []).}:\n    try:\n      b()\n  c()"
    checkKept langNim, "proc f() =\n  {.cast(gcsafe).}:\n    a()\n  b()"
    checkKept langNim, "proc f()\n    {.raises: [].} =\n  a()"
    checkKept langNim, "when a:\n  {.b: \"c\".}\n\n{.\n  emit: \"d\"\n.}"

  test "an expression over lines, level or deeper":
    checkKept langNim, "f(\n  a,\n  \"b\" &\n  \"c\" &\n  \"d\",\n)"
    checkKept langNim, "f(\n  a,\n  \"b\" &\n    \"c\",\n)"
    checkKept langNim, "f(\n  a:\n    b and\n    not c and\n    d,\n)"
    checkKept langNim, "proc f(): bool =\n  a and\n  b and\n  not c\n\nd()"
    checkKept langNim, "let x =\n  a &\n  b\nc()"

suite "line indent: lines whose move would change the code":
  test "after a comment that ends with a backslash":
    checkRebuilt langPython, "a = 0\n# C:\\dir\\\nx = 1"
    checkKept langPython, "def f():\n  a = 0  # b\\\n  c()"
    checkKept langBash, "a\n# b\\\nc"
    checkKept langGo, "func f() {\n  a()\n  // b\\\n  c()\n}"
    # One in code still goes on.
    checkRebuilt langPython, "a = b + \\\n  c\nd()"

  test "a Nim prefix operator set apart from its operand":
    checkRebuilt langNim, "let a = b\n? c(a)\nd()"
    checkKept langNim, "proc f() =\n  let a = b\n  ? c(a)"
    checkKept langNim, "proc f() =\n  if a:\n    return b\n  ? c()"

  test "the first branch of a Nim case":
    checkRebuilt langNim, "case a:\nof b:\n  c()\nof d:\n  e()"
    checkRebuilt langNim, "case a\nof b:\n  c()\nelse:\n  e()"
    checkKept langNim, "case a\n  of b:\n    c()\n  else:\n    d()\ne()"
    checkKept langNim, "case a:\n  of b:\n    c()\n  of d:\n    e()"
    checkKept langNim, "proc f() =\n  case a\n    # b\n    of c:\n      d()"
    checkKept langNim, "type A = object\n  case b: C\n    of d:\n      e: int"
    checkKept langNim, "f(proc() =\n  case a:\n  of b:\n    c()\n)"

  test "after a Nim body of only a doc comment":
    checkKept langNim, "proc a() =\n  ## Doc.\n\nproc b() =\n  c()"
    checkKept langNim, "when a:\n  proc b() =\n    ## Doc.\nelse:\n  c()"
    checkKept langNim, "type\n  A = object\n    ## Doc.\n  B = object\n    c: int"
    checkKept langNim, "proc a() =\n  ## Doc.\n  b()\nc()"
    # Any other comment is no body.
    check reindentAll(langNim, "proc a() =\n  # b\nc()") == "proc a() =\n  # b\n  c()"

  test "the first line of an indented YAML file":
    checkKept langYaml, "  a: 1\n  b: 2"
    checkKept langYaml, "# c\n  - a\n  - b"
    checkKept langYaml, "\n  a: 1"
