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

import std/[options, strutils, times, unittest]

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

template checkKept(language: SourceLanguage, text: string, expandTab = true) =
  let want = text
  check reindentAll(language, want, expandTab) == want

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
    check reindentAll(langJavaScript, "switch (a) {\n  case b:\n        c();\n}") ==
      "switch (a) {\n  case b:\n    c();\n}"
    for (language, text) in {
      langJavaScript: "import {\n  a,\n  b,\n} from 'c';",
      langJavaScript: "const {\n  a,\n  b,\n} = c;",
      langGo: "func f() {\n  a := T{\n    b: 1,\n    c: 2,\n  }\n}",
      langLua: "f(function()\n  a()\n  b()\nend)",
    }:
      var lines = text.splitLines
      lines[2] = "    " & lines[2]
      check reindentAll(language, lines.join("\n")) == text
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

suite "line indent: lines that may go on with the one above":
  ## Nothing shows whether they do: they stay where either reading puts them,
  ## and so does the statement after them.
  test "a value or an operand broken after a comma or an operator":
    checkKept langGo, "func f() {\n  return a,\n    b\n}"
    checkKept langGo, "func f() {\n  a, b := c(),\n    d()\n  e()\n}"
    checkKept langGo, "func f() {\n  return a *\n    b\n}"
    checkKept langJavaScript, "function f() {\n  return a,\n    b;\n}"
    checkKept langJavaScript, "function f() {\n  const x =\n    a ??\n    b;\n  c();\n}"
    checkKept langJavaScript, "function f() {\n  x = a *\n    b;\n  c();\n}"
    checkKept langJavaScript, "x = a\n  === b;\nc();"
    checkKept langJavaScript, "a = {\n  foo:\n    bar,\n  b: c,\n};"
    checkKept langLua, "x = a <\n  c\nd()"
    checkKept langLua, "f(function()\n  local b, c = d,\n    e\n  g()\nend)"
    checkKept langTypeScript, "type A = B &\n  C;\nd();"
    checkKept langNim, "for a in 0 ..<\n    b:\n  c()"
    checkKept langPython, "a = {\n  b:\n    c,\n  d: e,\n}"
    checkKept langPython, "a(\n  \"b\"\n    \"c\",\n  d,\n)"

  test "a { that starts a value":
    checkKept langLua, "local a =\n  { b = 1 }\nc()"
    checkKept langJavaScript, "const a =\n  { b: 1 };\nc();"
    checkKept langC, "static const int a[] =\n  { 1, 2 };\nint b;"
    checkKept langNim, "if a in\n    {1, 2}:\n  b()"

  test "the item after one that goes on":
    checkKept langRust,
      "fn f() {\n  let a = A {\n    b: c\n      .d(),\n    e: f,\n  };\n}"
    checkKept langRust,
      "fn f() {\n  match a {\n    B => c\n      .d(),\n    E => f,\n  }\n}"
    checkKept langC, "enum a {\n  B = 1 |\n    2,\n  C,\n};"

  test "an argument after one that starts beside the bracket and goes on":
    checkKept langC, "void f() {\n  foo(a, b +\n         c,\n      d);\n}"
    checkKept langPython, "f(a, b +\n     c,\n  d)"

  test "what a list of type parameters is followed by":
    checkKept langCpp, "template <typename A,\n          typename B>\nclass C {\n};"
    checkKept langRust, "fn f() -> Result<\n  A,\n  B,\n> {\n  c();\n}"
    checkKept langCpp, "std::map<\n  A,\n  B\n> c;"
    checkKept langTypeScript, "a().b<\n  C\n>();\nd();"

  test "the block of a brace in the middle of a statement":
    checkKept langTypeScript, "a = b\n  ? {\n      c: 1,\n    }\n  : d;\ne();"
    checkKept langTypeScript, "type A =\n  | {\n    b: C\n  }\n  | D\ne();"
    checkKept langRust,
      "fn f() {\n  if a\n    || {\n      b()\n    }\n  {\n    c();\n  }\n}"

suite "line indent: what words and marks mean in one language":
  test "a call on the line after a closer":
    checkKept langRust, "fn f() {\n  a(\n    b,\n  )\n  .unwrap();\n}"
    checkKept langRust,
      "fn f() {\n  match a {\n    A | B\n    | C => 1,\n    D => 2,\n  }\n}"

  test "Lua operands under an if alone":
    checkKept langLua, "if\n  a ~= b\n  or not c\nthen\n  d()\nend"

  test "braces after a ]":
    checkKept langCss, "a[href] {\n  transition: a 1s,\n    b 2s;\n  c: d;\n}"
    checkKept langCpp,
      "void f() {\n  g([&] {\n    int a = 1,\n        b = 2;\n    c();\n  });\n}"

  test "using, lock and fixed":
    checkKept langCpp, "using A = B<\n  C>;\nint d;"
    checkKept langCsharp,
      "class A {\n  void F() {\n    using (a)\n    using (b)\n    {\n      c();\n    }\n    d();\n  }\n}"

  test "a key called local":
    checkRebuilt langJavaScript, "a = {\n  local: 1,\n  b: 2,\n  c: 3,\n};"

  test "an operator that starts a line without going on":
    checkRebuilt langGo, "import (\n  \"a\"\n  . \"io\"\n)"
    checkRebuilt langRust, "fn f() {\n  let a = 1;\n  |x| x + a\n}"

  test "the body of a for over two closers":
    checkRebuilt langGo,
      "func f() {\n  for _, a := range []struct{ b int }{{\n    b: 1,\n  }, {\n    b: 2,\n  }} {\n    c(a)\n  }\n}"

  test "a namespace with its brace on a line of its own":
    checkKept langCpp, "namespace a\n{\nint b;\nint c;\n}"
    checkKept langCpp, "namespace a\n{\n  int b;\n  int c;\n}"

  test "labels":
    checkKept langC, "void f() {\n  if (a)\n    b();\nout:\n  c();\n  d();\n}"

  test "a switch that starts too far above to be read":
    var text = "void f() {\n  switch (a) {"
    for i in 0 ..< 500:
      text.add "\n  case " & $i & ":\n    b();\n    break;"
    checkKept langC, text & "\n  }\n}"

  test "both branches of an #if with an if":
    checkKept langC,
      "void f() {\n#ifdef A\n  if (a)\n#else\n  if (b)\n#endif\n    c();\n  d();\n}"

  test "GNU braces":
    checkKept langC, "void\nf()\n{\n  if (a)\n    {\n      b();\n    }\n  c();\n}"

  test "TOML keys under their table":
    checkKept langToml, "[a]\n  b = 1\n  c = 2\n\n[d]\ne = 1"
    checkRebuilt langToml, "a = [\n  1,\n  2,\n]"

  test "a Python closer level with the items":
    checkKept langPython, "a = [\n  1,\n  2,\n  ]\nb()"

  test "code lined up less than a step past the bracket":
    checkKept langC, "int a[] = {{ 1,\n           2 }};\nint b;"
    checkKept langBash, "a=(b\n   c\n   d)\ne"

  test "shell patterns level with the case":
    checkKept langBash, "case $a in\nb)\n  c\n  ;;\nd)\n  e\n  ;;\nesac"

suite "line indent: Nim statements":
  test "a value on the line below":
    for word in ["return", "discard", "raise", "yield"]:
      checkKept langNim, "proc f() =\n  " & word & "\n    a(b)\n  c()"
    checkKept langNim,
      "proc f(): int =\n  return\n    if a:\n      1\n    else:\n      2\n\ng()"

  test "after an enum that ends with a comma":
    checkKept langNim, "type A = enum\n  b,\n  c,\n\nproc d() =\n  e()"

  test "lists under a word":
    checkRebuilt langNim, "import a except\n  b"
    checkRebuilt langNim, "using\n  a: int"
    checkRebuilt langNim, "type A = concept\n  a is b"

  test "a routine as an argument":
    checkKept langNim, "f(\n  proc(\n      a: int,\n      b: int,\n  ) =\n    c()\n)"

  test "a header with a long string on its line":
    checkRebuilt langNim, "if a == \"\"\"b\"\"\":\n  c()"

  test "a quoted name ends no operator":
    checkRebuilt langNim, "let a = `b`\nlet c = d"

suite "line indent: comments":
  test "level with the line below, or with the comment above":
    checkKept langJavaScript, "a\n  .b()\n  // why\n  .c();\nd();"
    checkKept langC, "int f() {\n  a(); // one\n       // two\n  b();\n}"
    checkKept langGo, "func f() {\n  switch {\n  // one\n  case a:\n    b()\n  }\n}"

  test "in place of any other":
    checkRebuilt langPython, "def f():\n  # a\n  b()"
    check reindentAll(langNim, "proc f() =\n## A.\n  b()") ==
      "proc f() =\n  ## A.\n  b()"
    checkRebuilt langGo, "func f() {\n  // a\n  b()\n  // c\n}"
    check reindentAll(langC, "int f() {\n  a();\n      // b\n  c();\n}") ==
      "int f() {\n  a();\n  // b\n  c();\n}"

suite "line indent: words that mean more than one thing":
  test "a Nim word after a comma":
    checkKept langNim, "runTest \"a\",\n  proc() =\n    b()\nc()"
    checkKept langNim, "foo a,\n  block:\n    b\nc()"
    checkKept langNim, "echo a,\n  if b: c else: d\ne()"
    checkKept langNim,
      "proc f() =\n  check a,\n    case b\n    of c: d\n    else: e\n  g()"
    # After an enum it is a statement.
    checkKept langNim,
      "type\n  A = enum\n    b = (1, \"c\"),\n    d,\n\nproc e() =\n  g()"

  test "a label for goto in a switch":
    checkKept langC,
      "void f() {\n  switch (a) {\n    case 1:\n      b();\n    retry:\n      c();\n      d();\n  }\n}"
    checkKept langC,
      "void f() {\n  switch (a) {\n    case 1:\n    retry:\n      c();\n      d();\n  }\n}"
    checkKept langC,
      "void f() {\n  switch (a) {\n  case 1:\n    b();\nretry:\n    c();\n    d();\n  }\n}"
    # That of a switch around the block is not its own.
    checkKept langC,
      "void f() {\n  switch (a) {\n  case 1: {\n    b();\nretry:\n    c();\n  }\n  }\n}"

  test "a key called return":
    checkRebuilt langJavaScript, "a = {\n  next: b,\n  return: c,\n  throw: d,\n};"
    checkKept langJavaScript, "function f() {\n  return a,\n    b;\n}"

  test "inline and extern functions are no namespaces":
    checkRebuilt langCpp, "inline int f()\n{\n  return 1;\n}"
    checkRebuilt langCpp, "inline int f() {\n  return 1;\n}"
    checkRebuilt langC, "extern int f(int a)\n{\n  return 1;\n}"
    checkRebuilt langCpp, "extern \"C\" int f() {\n  return 1;\n}"
    checkKept langCpp, "inline namespace a {\nint b;\n}"
    checkKept langCpp, "extern \"C\" {\nint b;\n}"
    checkKept langCpp, "extern \"C\"\n{\nint b;\n}"
    checkKept langCpp, "extern \"C\" { // c\nint b;\n}"
    checkKept langCpp, "extern \"C\" /* a b */ {\nint b;\n}"
    checkKept langCpp, "extern\"C\" {\nint b;\n}"
    checkKept langCpp, "extern \"C\" // a b\n{\nint b;\n}"

  test "items too deep in a list":
    check reindentAll(langJavaScript, "export default {\n  a: b,\n      c: d,\n};") ==
      "export default {\n  a: b,\n  c: d,\n};"
    check reindentAll(langTypeScript, "export enum A {\n  B,\n      C,\n}") ==
      "export enum A {\n  B,\n  C,\n}"
    check reindentAll(langLua, "a.setup {\n  b = 1,\n      c = 2,\n}") ==
      "a.setup {\n  b = 1,\n  c = 2,\n}"
    checkKept langJavaScript, "export function f() {\n  a = b,\n    c = d;\n}"

  test "statements of a function in a Lua table":
    checkKept langLua,
      "a.setup {\n  b = function()\n    c, d = e,\n      g\n    h()\n  end,\n  i = 1,\n}"

  test "a condition over lines in the head of a C# using":
    for word in ["if", "using", "lock", "fixed"]:
      check reindentAll(langCsharp, word & " (\n      a ||\nb)") ==
        word & " (\n      a ||\n      b)"

suite "line indent: whether the line above has ended":
  test "a method called return in an object":
    checkRebuilt langJavaScript,
      "const it = {\n  next: a,\n  return(v) { return b; },\n  throw(e) { throw e; },\n  c: d,\n};"
    checkRebuilt langJavaScript,
      "const it = {\n  return() {\n    a();\n  },\n  throw(e) {\n    b();\n  },\n};"
    checkKept langJavaScript, "function f() {\n  return a,\n    b;\n}"

  test "keys spelt as operators":
    check reindentAll(langJavaScript, "a = {\n  b: 1,\n      in: 2,\n      as: 3,\n}") ==
      "a = {\n  b: 1,\n  in: 2,\n  as: 3,\n}"
    checkKept langTypeScript, "function f() {\n  const a = b\n    as C;\n}"

  test "a generator method":
    check reindentAll(langJavaScript, "class A {\n  a() {}\n      *b() {}\n}") ==
      "class A {\n  a() {}\n  *b() {}\n}"
    checkKept langJavaScript, "function f() {\n  const a = b\n    * c;\n}"

  test "an operand that reads as a label":
    checkKept langC, "int f() {\n  x = a ?\n    b:\n    c;\n  d();\n}"
    checkKept langC, "int f() {\n  x = a ?\n    b ?\n    c:\n    d:\n    e;\n  g();\n}"
    checkKept langC, "int f() {\n  a();\nout:\nerr:\n  b();\n}"

  test "a shell group after a command in the background":
    checkRebuilt langBash, "f() {\n  a &\n  { c; }\n  d\n}"
    checkKept langBash, "f() {\n  a &&\n    { c; }\n  d\n}"

suite "line indent: other places only for a reason":
  test "a closer in a chain":
    checkRebuilt langJavaScript,
      "fetch(a)\n  .then((b) => {\n    c(b)\n  })\n  .catch((d) => {\n    e(d)\n  })"
    checkRebuilt langRust,
      "fn f() {\n  a\n    .map(|b| {\n      c(b)\n    })\n    .d();\n}"
    checkKept langRust, "fn f() {\n  a(\n    b,\n  )\n  .unwrap();\n}"
    # tsc counts the body from the statement.
    checkKept langJavaScript, "a\n  .b((c) => {\n  d(c);\n})\n  .e();"
    checkKept langNim,
      "proc f() =\n  while a and\n      b(\n        c\n      )\n  :\n    d()"

  test "a comment alone in a block":
    checkRebuilt langScss, "a {\n  /* b */\n}"
    checkKept langC, "class A {\nb:\n  // c\n\n  // d\n};"

  test "a body after a directive":
    checkRebuilt langC, "int f() {\n  if (a)\n#ifdef B\n    c();\n#endif\n  d();\n}"
    checkRebuilt langC,
      "int f() {\n  switch (a) {\n    case 1:\n#ifdef B\n      c();\n#endif\n  }\n}"

  test "a body after a branch that ends in its header":
    checkKept langC,
      "int f() {\n#ifdef A\n  if (a)\n    b();\n  else\n#endif\n  c();\n}"
    checkKept langC,
      "int f() {\n#ifdef A\n  if (a)\n#else\n  if (b)\n#endif\n    c();\n}"

  test "a comment as deep as a line that is too deep":
    check reindentAll(langC, "int f() {\n  a();\n      // b\n      c();\n}") ==
      "int f() {\n  a();\n  // b\n  c();\n}"
    check reindentAll(
      langC, "int f() {\n  a();\n      // b\n\n      // c\n      d();\n}"
    ) == "int f() {\n  a();\n  // b\n\n  // c\n  d();\n}"
    checkKept langJavaScript, "a\n    // b\n    // c\n    .d();"

proc reindentOne(language: SourceLanguage, text: string, line: int): string =
  ## `line` of `text` after `==` on it alone.
  let buffer = newTextBuffer(text)
  buffer.language = language
  buffer.localIndent =
    LocalIndent(tabStop: some(2), shiftWidth: some(2), expandTab: some(true))
  buffer.updateHighlight()
  check buffer.reindentLine(newState(), line).isOk
  buffer.getLine(line)

template checkTooDeep(language: SourceLanguage, text: string, at: int) =
  ## `text` comes back when line `at` of it is two steps too deep.
  let want = text
  var lines = want.splitLines
  lines[at] = "    " & lines[at]
  check reindentAll(language, lines.join("\n")) == want

suite "line indent: what a brace is around":
  test "names going on in a block of the JS family":
    for head in [
      "foo: {", "x = new Promise((r) => {", "s.attr(\"class\", function (d) {",
      "if (el.class) {", "f = (a) => {", "} else {", "{", "f(a.enum, () => {",
    ]:
      checkKept langJavaScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"
    for head in ["case 1: {", "case A.B: {", "case 'a': {", "default: {"]:
      checkKept langJavaScript,
        "switch (x) {\n  " & head & "\n    const a = 1,\n      b = 2;\n    c();\n  }\n}"
    for head in [
      "function f(): A {", "function f(): A[] {", "function f(): Promise<A> {",
      "function f(): { a: b } {", "const f = (): A => {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"
    checkKept langJavaScript,
      "function f() {\n  return (r) => {\n    const a = 1,\n      b = 2;\n  };\n}"
    checkKept langJavaScript,
      "x = {\n  a: () => {\n    const b = 1,\n      c = 2;\n  },\n};"
    checkKept langJavaScript, "f = (a) =>\n{\n  const b = 1,\n    c = 2;\n};"

  test "items of an object, a pattern or a type":
    for head in ["a = b || {", "a = b && {", "a = b ?? {", "a = b ? {", "f(a, {"]:
      checkTooDeep langJavaScript, head & "\n  c: 1,\n  d: 2,\n}", 2
    for head in ["type A = B & {", "export interface A extends B<C> {"]:
      checkTooDeep langTypeScript, head & "\n  c: d,\n  e: f,\n}", 2
    checkTooDeep langTsx, "a = <B c={{\n  d: 1,\n  e: 2,\n}} />;", 2

  test "members by any name":
    for member in ["readonly c: d,", "[c: string]: d,", "'c-d': e,", "get: d,"]:
      checkTooDeep langTypeScript, "interface A {\n  a: b,\n  " & member & "\n}", 2
    checkTooDeep langJavaScript, "class A {\n  a() {}\n  [b]() {}\n}", 2

  test "a Go literal in the head of a block":
    checkTooDeep langGo,
      "func f() {\n  if err := g(&T{\n    A: 1,\n    B: 2,\n  }); err != nil {\n  }\n}",
      3
    for literal in ["[]T{", "[]*a.T{", "map[string]T{", "[]struct{ a int }{"]:
      checkTooDeep langGo,
        "func f() {\n  for _, t := range " & literal & "\n    b,\n    c,\n  } {\n  }\n}",
        3

  test "values going on in a Go function":
    for head in ["func f() T {", "func f() []T {", "x := g(func() T {"]:
      checkKept langGo, head & "\n  a, b := c(),\n    d()\n}"

  test "a Go literal of functions":
    for kind in ["map[string]func()", "[]func() error", "[]func(int) (a, error)"]:
      checkTooDeep langGo, "x := " & kind & "{\n  a,\n  b,\n}", 2
    for head in ["func f() []func() {", "x := g(func() []func() error {"]:
      checkKept langGo, head & "\n  a, b := c(),\n    d()\n}"

  test "enum values under an attribute":
    for head in [
      "enum __attribute__((packed)) {", "enum __attribute__((packed)) A {",
      "enum A __attribute__((packed)) {", "enum __attribute((packed)) {",
    ]:
      checkTooDeep langC, head & "\n  B,\n  C,\n};", 2
    checkTooDeep langCpp, "enum class alignas(4) A {\n  B,\n  C,\n};", 2
    checkKept langC, "enum A f(int b) {\n  int a = 1,\n      b = 2;\n  c();\n}"

  test "an initializer after a call on its line":
    for head in ["return g().h(new E {", "x = g(a()).h(new E {"]:
      checkTooDeep langCsharp,
        "void F() {\n  " & head & "\n    A = 1,\n    B = 2,\n  });\n}", 3
    checkTooDeep langCpp, "auto f() {\n  return g(h, A{\n    1,\n    2,\n  });\n}", 3

  test "a word in a string or in brackets":
    for head in ["g(\"enum A\", [&]() {", "if (a == \"new\") {", "f(new A(), () => {"]:
      let language = if "=>" in head: langCsharp else: langCpp
      checkKept language, head & "\n  int a = 1,\n      b = 2;\n  c();\n}"

  test "a lambda that is returned":
    checkKept langCsharp,
      "A F() {\n  return x => {\n    int a = 1,\n        b = 2;\n    c();\n  };\n}"
    checkKept langJava,
      "A f() {\n  return x -> {\n    int a = 1,\n        b = 2;\n    c();\n  };\n}"

  test "members of a class that extends a call":
    for head in ["class A extends m(B) {", "x = class extends m(B) {"]:
      checkTooDeep langJavaScript, head & "\n  a() {}\n  *b() {}\n}", 2
    checkKept langTypeScript,
      "function f<A extends B>(a: A) {\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a JS body after that of a class":
    for head in [
      "const A = class extends B {}, f = function() {",
      "class A extends B {} function f() {", "x = {A: class extends B {}, f() {",
      "class A {} function f(): T {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"
    for head in [
      "class A {} class B extends m(C) {", "class A extends B<{}, C> {",
      "class A<T extends {}> extends m(B) {",
    ]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "a C# delegate and a C++ lambda without parameters":
    for head in [
      "return f(a).g(new Thread(delegate {", "return new Thread(delegate {",
      "return Task.Run(async delegate {",
    ]:
      checkKept langCsharp,
        "A F() {\n  " & head & "\n    int a = 1,\n        b = 2;\n    c();\n  });\n}"
    for head in [
      "return [&] __attribute__((noinline)) {", "return [&] mutable {",
      "return [] -> int {",
    ]:
      checkKept langCpp,
        "auto f() {\n  " & head & "\n    int a = 1,\n        b = 2;\n    c();\n  };\n}"
    for head in ["return a[0].g(A{", "return g(\"ab\"[0], A{"]:
      checkTooDeep langCpp, "auto f() {\n  " & head & "\n    1,\n    2,\n  });\n}", 3
    checkTooDeep langCsharp, "[Flags] enum A {\n  B,\n  C,\n}", 2

  test "a Go block after a literal of functions":
    for head in ["for _, f := range []func(){a, b}{", "case []func(), func(){"]:
      checkKept langGo, head & "\n  a, b := c(),\n    d()\n}"
    for kind in [
      "[]*func()", "[]chan func()", "[]<-chan func()", "[]chan<- func()",
      "[]func() struct{}",
    ]:
      checkTooDeep langGo, "x := " & kind & "{\n  a,\n  b,\n}", 2

  test "a Go function sent to a channel of a list, and a case of a type":
    for head in ["chs[i] <- func(){", "chs[i] <- func() {", "case []func():{"]:
      checkKept langGo, head & "\n  a, b := c(),\n    d()\n}"

  test "a JS body after keys named as the words of a class":
    checkKept langJavaScript,
      "x = {class: A, extends: B, f() {\n  const a = 1,\n    b = 2;\n  c();\n}}"

  test "a JS body after that of a class and a comparison":
    checkKept langJavaScript,
      "const A = class extends B {}, f = a > b ? function() {\n  const c = 1,\n" &
        "    d = 2;\n  e();\n} : g;"

  test "a JS object after a value in braces":
    for head in ["x = a ? `p${b}` : {", "x = a ? {b} : {", "let a = {}, b: {"]:
      checkTooDeep langJavaScript, head & "\n  c: 1,\n  d: 2,\n}", 2
    checkTooDeep langTypeScript, "x = a ? {b} as T : {\n  c: 1,\n  d: 2,\n}", 2

  test "a JS object after a body on its line":
    for head in [
      "const x = f(a) ? `p${b}` : {", "let f = () => {}, b: {",
      "x = a ? function() {} : {", "x = a ? function() {} as T : {",
    ]:
      checkTooDeep langTypeScript, head & "\n  c: 1,\n  d: 2,\n}", 2
    checkTooDeep langTsx, "const x = f(a) ? <B>{c}</B> : {\n  c: 1,\n  d: 2,\n}", 2

  test "the last of more declarations on a line":
    for head in [
      "enum E {A} class A extends B {} f = function() {", "enum E {A} function f(): T {"
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"
    for head in ["x = class<T extends {}> {", "enum E {A} class A {"]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "the type of an optional property in a brace of unknown kind":
    checkTooDeep langTypeScript,
      "interface A\n  extends B {\n  b?: {\n    c: 1,\n    d: 2,\n  }\n}", 4

  test "a Go function after a type of functions":
    checkKept langGo, "case []func(): f = func(){\n  a, b := c(),\n    d()\n}"
    checkTooDeep langGo, "x := []func() func(){\n  a,\n  b,\n}", 2

  test "a C++ variable named as a word of C#":
    checkTooDeep langCpp,
      "auto f() {\n  return g(delegate, A{\n    1,\n    2,\n  });\n}", 3

  test "a Go function that returns functions, without a blank":
    for head in [
      "func f() []func(){", "func (t *T) f() []func() error{",
      "func f(a int) []func(int) int{", "func f() map[string]func(){",
      "func f() [][]*func(){", "x := g(func() []func(){",
    ]:
      checkKept langGo, head & "\n  a, b := c(),\n    d()\n}"
    for kind in ["[][]func()", "map[string][]func()", "[]map[string]func() error"]:
      checkTooDeep langGo, "x := " & kind & "{\n  a,\n  b,\n}", 2

  test "a Go literal of functions that return functions":
    for kind in [
      "[]func() []func()", "map[string]func() []func() error",
      "[]func() map[string]func()", "[]func() func() []func()",
      "map[string]func() <-chan func()", "[]func(int) a.B[int]",
    ]:
      for head in ["x := ", "return ", "f(func() {}, "]:
        checkTooDeep langGo, head & kind & "{\n  a,\n  b,\n}", 2
    for head in [
      "func f() func() []func(){", "func (t T) f() []func() []func(){",
      "func f[T any](a T) []func(){", "x := []func(){a}, func() []func(){",
      "x := a[i] * func() []func(){", "var x []func() = func() []T{",
      "for _, f := range []func() []func(){a, b}{",
    ]:
      checkKept langGo, head & "\n  a, b := c(),\n    d()\n}"

  test "members under a head with the type of a function":
    for head in [
      "class A extends B<() => {}> {", "class A<T = () => {}> {",
      "class A<T extends () => {}> {", "class A extends B<() => {}> implements C {",
      "class A<T = () => {}> extends m(B) {", "class A extends B<C<() => {}>> {",
    ]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2
    checkTooDeep langTypeScript, "interface A<T = () => {}> {\n  a: b;\n  c: d;\n}", 2

  test "members under a head with a blank before its type parameters":
    for head in [
      "class A <T = () => {}> {", "class A extends B <() => {}> {",
      "interface A <T = () => { a: b }> {", "class A <T = () => {}> extends m(B) {",
    ]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "a class with a name outside ASCII":
    for head in [
      "class 猫 extends B {} function f(a) {",
      "class C extends 猫 {} function f(a) {",
      "class Aé extends éB {} function f(a) {",
      "x = { a: class 猫 extends B { c = 1 }, d(e) {",
      "x = { 猫class: A, extends: B, f(a) {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"
    for head in [
      "class 猫 {", "class 猫<T> {", "class A extends 猫 {",
      "class A extends b.猫 {", "interface é {",
    ]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2
    checkTooDeep langTypeScript, "x = {\n  猫: {\n    c: 1,\n    d: 2,\n  }\n}", 4

  test "a name with a keyword after a `$`":
    for head in [
      "function f(): $type {", "function f(): $enum {", "function f(): $in {",
      "function f(): $class {", "function f(): a$type {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"
    for head in ["class $type {", "class A extends $in {", "class A extends b.$enum {"]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "words with only a comment between them":
    checkTooDeep langC, "enum/*x*/A {\n  B,\n  C,\n};", 2
    checkTooDeep langTypeScript, "class/*x*/A {\n  a() {}\n  *b() {}\n}", 2
    checkTooDeep langCsharp,
      "class A {\n  B f() {\n    return/*x*/new A {\n      b = 1,\n      c = 2,\n    };\n  }\n}",
      4

  test "a generic method named class":
    for head in [
      "class A { class<T>(a: T): T {", "x = { class<T extends B>(a: T) {",
      "class A { static class<T extends B>(a: T) {",
      "class A { #class<T extends B>(a) {", "class A { class<T = () => {}>(a: T) {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a JS function after a class between two comparisons":
    for head in [
      "x = a < 1 ? class extends B {} : b > 2 ? function() {",
      "x = {a: b < 1, c: class extends B {}, d: b > 2, f() {",
      "x=a<1?class extends B{}:b>2?function(){",
      "x={a:b<1,c:class extends B{},d:b>2,f(){",
      "x=a<1?class extends B<()=>{}>{}:b>2?function(){",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a block in the body of a lambda that is returned":
    for head in ["return f(\"a (b)\", x => { try {", "return f(x => { try {"]:
      checkKept langCsharp, head & "\n  int a = 1,\n      b = 2;\n  c();\n}"
    checkKept langJava, "return f(x -> { try {\n  int a = 1,\n      b = 2;\n  c();\n}"
    checkKept langJava, "enum A { B { static {\n  int a = 1,\n      b = 2;\n  c();\n}"
    checkTooDeep langCpp, "return A{1, B{\n  1,\n  2,\n}};", 2

  test "a Go function multiplied with an indexed value":
    for head in [
      "x := a[i] * func() int{", "x := a[i]*func() int{", "x := f(a)[i] * func() int{"
    ]:
      checkKept langGo, head & "\n  a, b := c(),\n    d()\n}"
    for head in ["return []*func(){", "x := [2]*func(){"]:
      checkTooDeep langGo, head & "\n  a,\n  b,\n}", 2

  test "members of a class that extends a template":
    for head in [
      "class A extends m`a ${b}` {", "x = class extends m`${b}` {",
      "class A extends m`${b}` implements C {", "class A extends m`${b} ${c}` {",
    ]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "a JS body after a regular expression with the words of a class":
    for head in [
      "s.replace(/class (\\w+) extends (\\w+)/g, function(m, a) {",
      "x = {a: /interface A/, f(c): T {", "x = /enum A/.test(b) ? 1 : function(): T {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "members under a head with an object type after an operator":
    for head in [
      "class A extends B<readonly {a: b}[]> {", "class A<T extends keyof {a: b}> {",
      "interface A extends B<readonly {a: b}[]> {",
      "class A extends B<unique {a: b}> {",
      "class A extends B<(a: any) => a is {b: c}> {",
      "class A extends B<(a: any) => asserts a is {b: c}> {",
      "interface A extends B<(a: any) => a is {b: c}> {",
    ]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "a type or class named as an operator of types":
    for name in ["is", "unique", "keyof", "readonly"]:
      for head in [
        "namespace " & name & " {",
        "module " & name & " {",
        "declare module " & name & " {",
        "const a = " & name & "\n{",
        "a = b || " & name & "\n{",
      ]:
        checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"
      for head in [
        "class " & name & " {",
        "interface " & name & " {",
        "class A extends " & name & " {",
        "class A<T = B> extends " & name & " {",
        "class A implements B, " & name & " {",
      ]:
        checkKept langTypeScript, head & "\n  a() {}\n  *b() {}\n}"
        checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "the body of a function that returns a type named is":
    # `keyof {` and the like never start one, as TypeScript reads them.
    for head in [
      "function f(a): is {", "function f(a): B | is {", "class A { f(a): is {"
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "the body of a function that returns a type named asserts or abstract":
    for name in ["asserts", "abstract"]:
      for head in [
        "function f(a): " & name & " {",
        "function f(a): B | " & name & " {",
        "class A { f(a): " & name & " {",
      ]:
        checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a class or enum named as a word that declares or takes a value":
    for name in ["namespace", "module", "type", "of", "as", "satisfies"]:
      for head in [
        "class " & name & " {",
        "interface " & name & " {",
        "class " & name & " extends B {",
        "class A extends " & name & " {",
      ]:
        checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2
      checkTooDeep langTypeScript, "enum " & name & " {\n  B,\n  C,\n}", 2
      checkKept langTypeScript,
        "namespace " & name & " {\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a method after a class that extends a name like an operator":
    for name in ["type", "is", "unique", "keyof", "readonly", "namespace"]:
      checkKept langTypeScript,
        "x = {a: class extends " & name &
          " {}, f(a) {\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a block under a variable named is":
    for head in [
      "let is", "var is", "a = await is", "a = typeof is", "a = b ? c : new is",
      "a = b => await is", "a = b as is", "return is",
    ]:
      checkKept langTypeScript, head & "\n{\n  const a = 1,\n    b = 2;\n  c();\n}"
    checkTooDeep langTypeScript, "function f(type): type is {\n  c: 1,\n  d: 2,\n}", 2
    checkTooDeep langTypeScript,
      "function f():\n  this is {\n    c: 1,\n    d: 2,\n  }", 3

  test "an object type after an operator of types":
    for head in [
      "type A = keyof {", "type A = B | readonly {", "let a: readonly {",
      "function f(a): a is {", "function f(a): asserts a is {", "let a: B<keyof {",
    ]:
      checkKept langTypeScript, head & "\n  c: 1,\n  d: 2,\n}"
    for head in ["function f(a): a is {", "function f(a): asserts a is {"]:
      checkTooDeep langTypeScript, head & "\n  c: 1,\n  d: 2,\n}", 2

  test "the body of a function that a class extends":
    for head in [
      "x = class extends function(b) {", "class A extends function() {",
      "class extends async function(b) {", "class A<T extends B> extends function() {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"
    checkTooDeep langTypeScript,
      "class A extends m(function() {}) {\n  a() {}\n  *b() {}\n}", 2

  test "members under a head with an object type in its type parameters":
    for head in [
      "class A extends B<keyof {a: b}> {", "class A extends B<readonly {a: b}[]> {",
      "class A extends B<(a) => a is {b: c}> {", "class A<T extends B<{a: b}>> {",
      "class A<T extends keyof {a: b} = {}> extends B<C<{}>> implements D {",
    ]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "members of a class or interface named as a word that declares":
    for head in [
      "class A implements B, namespace {", "interface A extends B, module {",
      "interface A extends type, of {",
    ]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "a type with no body to follow":
    for head in ["type A = keyof {", "type A<T> = readonly {", "x = a as unique {"]:
      checkTooDeep langTypeScript, head & "\n  c: 1,\n  d: 2,\n}", 2

  test "the body after a type that a function returns":
    for head in [
      "function f(a): B<keyof {a: b}> {", "f = (a): T => {", "f = (a): (b) => c => {",
      "x = {f(a): A extends B ? C : D {", "class A { f(a): (b: C) => D {",
      "function f(a): B | is {", "): A.B[] | \"c\" {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a body in an expression after a type":
    for head in [
      "x = a as B || function() {", "x = a as B < c ? function() {",
      "x = a ? (b) : (c) => {", "x = a?.b ?? function() {", "x = a?.b ? c : (d) => {",
      "f<T extends B>(a) {", "let a: B = function() {", "type.b = function() {",
      "module.exports = function() {", "x = a ? f(b) : c => {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "the body of a method named as what a class extends":
    for head in [
      "class A { implements(b) {", "x = { extends(b) {", "extends(b) {",
      "class A { extends(b): C {", "class A { implements<T>(b: T) {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "the body of a function after a comparison with a cast value":
    for head in [
      "x = a as number < b ? () => {", "x = a as number < b || (c) => {",
      "x = a as number < b && (c) => {", "x = a as number <= b ? () => {",
      "x = a as number < b + c ? d : () => {", "x = d ?\n  f(b) : a < c ? () => {",
    ]:
      checkKept langTypeScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "members under a head with any type between its < and >":
    for head in [
      "class A<const T, in out U = {}> {", "class A<T extends B ? {} : C> {",
      "class A extends B<C extends infer D ? D[] : -1, \"e\"> {",
      "class A extends B<new () => C, typeof d.e> {", "class A<T = <U>(a: U) => {}> {",
      "class A extends B<C | (D & {}), `e`> {",
    ]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "members of a class that extends any member of a value":
    for head in [
      "class A extends this.#b {", "class A extends this.#class {",
      "class A extends B?.c {", "class A extends B?.(c) {", "class A extends B?.[c] {",
      "class A extends B!.c {", "class A extends B! {",
    ]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "a block on the line below a return or a yield":
    for word in ["return", "yield"]:
      checkKept langJavaScript, word & "\n{\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "the body of an arrow function in a ternary over lines in a class field":
    for lines in [
      "? c\n    : () => {", "? c : d\n    ? e\n    : async (f) => {",
      "?\n    c : (d) => {",
    ]:
      checkKept langTypeScript,
        "class A {\n  cb = b\n    " & lines &
          "\n      const e = 1,\n        f = 2;\n      g();\n    };\n}"
    checkKept langTypeScript,
      "class A {\n  cb = b ? [\n    c,\n  ] : (d) => {\n    const e = 1,\n" &
        "      f = 2;\n    g();\n  };\n}"

  test "an object type in the type of a class field":
    for head in ["a: () => {", "[a: b]: () => {", "\"a\": B | {", "a?: () => {"]:
      checkTooDeep langTypeScript,
        "class A {\n  " & head & "\n    c: 1,\n    d: 2,\n  };\n}", 3

  test "a ternary with a comma in type arguments":
    for head in [
      "let a = b ? f<C, D>(e).g : (h) => {", "let a = b ? new Map<C, D>().g : () => {",
      "let a = b ? f<C<D, E>, F>(e).g : () => {",
    ]:
      checkKept langTypeScript, head & "\n  const c = 1,\n    d = 2;\n  i();\n}"
    for head in ["x = b ? f<C, D>(e).g : {", "? A<B, C> : {"]:
      checkTooDeep langTypeScript, head & "\n  c: 1,\n  d: 2,\n}", 2

  test "a ternary after an arrow function with a return type":
    for head in [
      "const a = b ? (c): d => e : (f) => {", "const a = b ? (c): d => (e) : (f) => {",
      "const a = b ? (c): D<E, F> => e : (f) => {",
      "class A { a = b ? (c): d => e : () => {",
    ]:
      checkKept langTypeScript, head & "\n  const e = 1,\n    g = 2;\n  h();\n}"

  test "an object type in the type predicate of a function type":
    for head in ["f: (a: B) => a is {", "f: (a: B) => asserts a is {"]:
      checkTooDeep langTypeScript,
        "type A = {\n  " & head & "\n    c: 1,\n    d: 2,\n  }\n}", 3
    checkKept langTypeScript, "asserts a is B {\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "an object type after a cast value that ends in a mark":
    for head in [
      "x = f<T> as {", "x = f<T> satisfies {", "x = i++ as {", "x = i-- as {"
    ]:
      checkTooDeep langTypeScript, head & "\n  a: 1,\n  b: 2,\n}", 2

  test "an object type a value named as a word of types is cast to":
    for head in ["x = type as {", "return type satisfies {", "x = of as {"]:
      checkTooDeep langTypeScript, head & "\n  a: 1,\n  b: 2,\n}", 2

  test "members of a class whose head has Flow's types":
    for head in [
      "class A extends B<C, ?D> {", "class A<+T> {", "class A<T: B> {",
      "class A extends B<*, *> {",
    ]:
      checkTooDeep langJavaScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "the names of an import or export of Flow's types":
    for head in ["import type {", "export type {", "import typeof {"]:
      checkTooDeep langJavaScript, head & "\n  A,\n  B,\n} from \"c\";", 2

  test "members of a class with an object type of Flow in its head":
    for head in [
      "class A extends B<{a: b}> {", "class A extends B<{a?: ?b}, C<{}>> {",
      "class A<T: {a: b} = {}> {", "class A extends B<{|a: b|}> {",
      "class A extends B<?{a: b}> {", "class A extends B<{a: b}> implements C<*> {",
    ]:
      checkTooDeep langJavaScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "an object type of Flow that a function returns":
    for head in [
      "function f(a): {", "function f<T>(a: T): ?{", "class A { f(a): {",
      "class A { f(a): Promise<{", "x = {f(a): {",
    ]:
      checkTooDeep langJavaScript, head & "\n  b: c,\n  d: e,\n}", 2

  test "the body after a type of Flow that a function returns":
    for head in [
      "class A { async f(): Promise<*> {", "class A { f(): Array<*> {",
      "class A { f(): * {", "class A { f<T>(a: T): ?T {", "class A { f(): {a: b} {",
      "class A { f(): {|a: b|} {", "class A { f(a): boolean %checks {",
      "class A { f(): Map<*, ?B> {", "x = {f(): Promise<*> {",
      "function f(a): {b: c} {", "function f(): Promise<*> {", "function f(): * {",
      "class A { f(): B<C<*>> {", "class A { f(): (a: B) => C {",
      "function f(): (a: {b: c}) => {d: e} {",
      "class A { a: (b: {c: d}) => {e: f} = 1; f() {",
    ]:
      checkKept langJavaScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "the body after a type of Flow whose mark is next to another":
    for head in [
      "class A { f(): Promise<string|*> {", "class A { f(): B<C&*> {",
      "class A { f(): B<?*> {", "class A { f(a): T extends ?B ? C : D {",
    ]:
      checkKept langJavaScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"
    checkTooDeep langJavaScript, "class A<T=*> {\n  a() {}\n  *b() {}\n}", 2

  test "the body of an arrow function next to other marks":
    for language in [langJavaScript, langTypeScript]:
      for head in ["const f=$=>{", "f(\"\"+$class,()=>{"]:
        checkKept language, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"
    for head in ["const f = (a): B<C>=> {", "const f = (a): B<C<D>>=> {"]:
      checkKept langJavaScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a labelled block with a comment or a line break before its :":
    for language in [langJavaScript, langTypeScript]:
      for before in ["", "f()\n", "if (a) ", "break\n"]:
        for name in ["outer /* c */: {", "from /* c */ : {"]:
          checkpoint before & name
          checkKept language, before & name & "\n  const a = 1,\n    b = 2;\n  c();\n}"
        checkKept language,
          before & "outer\n  : {\n    const a = 1,\n      b = 2;\n    c();\n  }"

  test "an object type of Flow in the type guard of a function":
    for head in ["function f(a): a is {", "class A { f(a): a is {"]:
      checkTooDeep langJavaScript, head & "\n  b: c,\n  d: e,\n}", 2
    for head in ["function f(a): a is B {", "class A { f(is): is is B {"]:
      checkKept langJavaScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "the body in a ternary with a comma in type arguments of Flow":
    for head in [
      "class A { f = a ? new Map<B, C>() : () => {",
      "x = { f: a ? g<B, C>(d) : (e) => {",
      "class A { f = a ? g<B<C, D>, E>(d) : () => {",
    ]:
      checkKept langJavaScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "the end of the type parameters of an alias over lines":
    for name in ["A", "$A", "$", "猫"]:
      for before in ["", "export "]:
        checkKept langTypeScript,
          before & "type " & name & "<\n  T,\n> = T;\n\nexport type B = T;"

  test "the body in a ternary with a comparison":
    for head in [
      "class A { f = a ? b < c : () => {",
      "class A { f = a ? g(b < c, d > (e)) : () => {",
      "x = { f: a < b ? c < d : (e) => {",
    ]:
      checkKept langJavaScript, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "an object after a ternary whose ? is next to another mark":
    for language in [langJavaScript, langTypeScript]:
      for head in ["x = i++?b:{", "x = i--?b:{", "x = i++ ?b:{", "x = a ?.5 * b : {"]:
        checkTooDeep language, head & "\n  c: 1,\n  d: 2,\n}", 2

  test "the body in a ternary with a number that starts with a point":
    for language in [langJavaScript, langTypeScript]:
      checkKept language,
        "let x = a ?.5 : () => {\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a labelled block after a line with no semicolon":
    for language in [langJavaScript, langTypeScript]:
      for head in [
        "x = 1\nouter: {", "f()\nouter: {", "x = [1]\nouter: {", "i++\nouter: {",
        "if (a) b()\nelse outer: {", "do outer: {", "x = a ? b : c\nouter: {",
      ]:
        checkKept language, head & "\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a labelled block named as a keyword or a global":
    for language in [langJavaScript, langTypeScript]:
      for name in [
        "from", "async", "window", "Map", "static", "let", "as", "type", "number",
        "interface", "module", "asserts",
      ]:
        for before in ["", "f()\n", "if (a) ", "for (const a of b) ", "break\n"]:
          checkKept language,
            before & name & ": {\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "a brace after a name and a : that nothing shows the role of":
    for language in [langJavaScript, langTypeScript]:
      checkKept language, "break\nouter: {\n  const a = 1,\n    b = 2;\n  c();\n}"
      # Nor does it make a type of what comes after its `}`.
      checkKept language,
        "break\nouter: {\n  a();\n}\n{\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "the body of a namespace named as a cast after a line with no semicolon":
    for word in ["namespace", "module", "declare module", "export module"]:
      for name in ["as", "satisfies"]:
        for before in ["foo()", "x = 1", "x = [1]", "foo();"]:
          checkKept langTypeScript,
            before & "\n" & word & " " & name &
              " {\n  const a = 1,\n    b = 2;\n  c();\n}"
    checkTooDeep langTypeScript, "x = module as {\n  a: 1,\n  b: 2,\n}", 2

  test "an object after the of of a for":
    for language in [langJavaScript, langTypeScript]:
      for head in ["for (const a of {", "for (const [a] of {", "for (const {a} of {"]:
        checkTooDeep language, head & "\n  b: 1,\n  [c.d]: e,\n}) {\n}", 2
    for name in ["type", "module", "from", "number", "async"]:
      checkTooDeep langTypeScript,
        "for (const " & name & " of {\n  b: 1,\n  [c.d]: e,\n}) {\n}", 2

    checkTooDeep langTypeScript, "for (x as A<B> of {\n  a: 1,\n  b: 2,\n}) {\n}", 2

  test "members of a class that extends a call or an index with type arguments":
    for head in ["class A extends b(C)<{d: e}> {", "class A extends b[0]<{d: e}, F> {"]:
      checkTooDeep langTypeScript, head & "\n  a() {}\n  *b() {}\n}", 2

  test "a contextual keyword as a name in the head of a declaration":
    for name in [
      "is", "as", "satisfies", "type", "from", "static", "asserts", "abstract",
      "global", "module", "namespace", "object", "async", "of", "declare",
    ]:
      checkpoint name
      checkTooDeep langTypeScript,
        "function " & name & "<T extends {\n  a: 1,\n  b: 2,\n}>(x: T) {}", 2
      for head in [
        "class A extends " & name,
        "class A implements " & name,
        "class A implements B, " & name,
        "interface A extends " & name,
        "interface A extends B, " & name,
        "class " & name,
        "x = class extends " & name,
      ]:
        for args in ["", "<{ a: b }>"]:
          if args.len > 0 and head.startsWith("class " & name):
            continue # Type parameters, which hold no object type.
          checkpoint head & args
          checkTooDeep langTypeScript, head & args & " {\n  a() {}\n  *b() {}\n}", 2
          checkKept langTypeScript,
            head & args & " {\n  a() {\n    const x = 1,\n      y = 2;\n  }\n}"

  test "a class with no name that implements a type":
    checkTooDeep langTypeScript,
      "x = class implements B<{ a: b }> {\n  a() {}\n  *b() {}\n}", 2

  test "a comment between a word that declares and the name":
    for comment in ["/* c */", "/* c */ /* d */"]:
      checkTooDeep langTypeScript,
        "interface " & comment & " A {\n  a: B,\n  c: D,\n}", 2
      checkTooDeep langTypeScript, "type " & comment & " A = {\n  a: B,\n  c: D,\n}", 2
      for word in ["namespace", "declare module"]:
        checkKept langTypeScript,
          word & " " & comment & " as {\n  const a = 1,\n    b = 2;\n  c();\n}"

  test "the names of an import or export of types":
    for head in ["import type {", "export type {"]:
      checkTooDeep langTypeScript, head & "\n  A,\n  B,\n} from \"c\";", 2

  test "a line of many braces is read once":
    proc cost(language: SourceLanguage, item: string, items, rows: int): float =
      ## The least of some runs: other work on the machine only adds to it.
      let
        row = "  " & item.repeat(items)
        text = "x = {\n" & (row & "\n").repeat(rows) & row
      result = float.high
      for _ in 1 .. 3:
        let started = cpuTime()
        check reindentOne(language, text, rows + 1) == row
        result = min(result, cpuTime() - started)

    for (language, item) in [
      (langC, "{1,2},"),
      (langJava, "{1,2},"),
      (langCpp, "A{1},"),
      (langGo, "T{1},"),
      (langGo, "[]func(){a},"),
      (langJavaScript, "{a:1},"),
      (langJavaScript, "a:{},"),
      (langTypeScript, "a:<T>{},"),
    ]:
      # As many items on long lines, within 'synmaxcol', as on short ones. Over
      # ten times the cost when each brace reads the line again.
      check cost(language, item, 480, 20) < 5 * cost(language, item, 24, 400)

suite "line indent: a brace is around items only where that is sure":
  test "a JS block after a `}` and a label":
    checkKept langJavaScript,
      "switch (x) {\n  case 1: {\n    a();\n  } case 2: {\n    const a = 1,\n      b = 2;\n    c();\n  } default: {\n    const a = 1,\n      b = 2;\n    c();\n  }\n}"
    checkKept langJavaScript,
      "function f() {\n  if (a) foo: {\n    const a = 1,\n      b = 2;\n    c();\n  }\n}"

  test "a Go block whose head has a `;`":
    for head in ["if err := g(); err != nil", "for i := 0; i < n; i++"]:
      checkKept langGo,
        "func f() {\n\t" & head & " {\n\t\ta, b := c(),\n\t\t\td()\n\t\te()\n\t}\n}",
        expandTab = false

  test "a Go function whose result ends with a `}`":
    for kind in ["interface{}", "map[string]interface{}", "chan struct{}"]:
      checkKept langGo,
        "func h() " & kind & " {\n\ta, b := c(),\n\t\td()\n\treturn a\n}",
        expandTab = false

  test "a Go block after a field of an indexed value":
    for head in ["for _, x := range y[k].items", "if a[x].ok"]:
      checkKept langGo,
        "func f() {\n\t" & head & " {\n\t\ta, b = c(),\n\t\t\td()\n\t\te()\n\t}\n}",
        expandTab = false

  test "a Go block in a block or under a case":
    checkKept langGo,
      "func f() {\n\t{\n\t\ta, b := c(),\n\t\t\td()\n\t\te()\n\t}\n}", expandTab = false
    checkKept langGo,
      "func f() {\n\tswitch x {\n\tcase 1: {\n\t\ta, b := c(),\n\t\t\td()\n\t\te()\n\t}\n\t}\n}",
      expandTab = false

  test "a Lua function on the line of the bracket":
    checkKept langLua, "vim.schedule(function()\n  a, b = c(),\n    d()\n  e()\nend)"

  test "a C++ lambda that is returned":
    for head in ["[&]", "[&]() mutable", "[&]() -> int"]:
      checkKept langCpp,
        "auto f() {\n  return " & head &
          " {\n    int a = 1,\n        b = 2;\n    c();\n  };\n}"

  test "a C block in a block or a parenthesis":
    checkKept langC, "int f() {\n  {\n    int a = 1,\n        b = 2;\n    c();\n  }\n}"
    checkKept langC, "int x = ({\n  int a = 1,\n      b = 2;\n  c();\n});"

  test "items too deep still go back":
    check reindentAll(langGo, "var a = []T{\n\t{\n\t\tb,\n\t\t\tc,\n\t},\n}", false) ==
      "var a = []T{\n\t{\n\t\tb,\n\t\tc,\n\t},\n}"
    check reindentAll(langC, "int a[] = {\n  {\n    1,\n      2,\n  },\n};") ==
      "int a[] = {\n  {\n    1,\n    2,\n  },\n};"
    check reindentAll(langJavaScript, "x = a ? {\n  b,\n} : {\n  c,\n    d,\n};") ==
      "x = a ? {\n  b,\n} : {\n  c,\n  d,\n};"

suite "line indent: what starts too far above to be read":
  test "an item of a list":
    let text =
      "var a = map[string]int{\n" & "  \"b\": 1,\n".repeat(1200) & "      \"c\": 2,\n}"
    check reindentOne(langGo, text, 1201) == "  \"c\": 2,"

  test "an item near the end of a long list":
    for (language, head) in {
      langC: "int a[] = {", langJava: "int[] a = {", langRust: "let a = A {"
    }:
      let text = head & "\n" & "  1,\n".repeat(1200) & "}"
      for line in [998, 1200]:
        check reindentOne(language, text, line) == "  1,"

  test "a long list whose items go on over lines is read once":
    for (language, head, item) in [
      (langGo, "x := T {", "  \"a\": b +\n    c,\n"),
      (langLua, "f(function()", "  a or\n    c,\n"),
      (langTypeScript, "x: never & y {", "  a = b ||\n    c,\n"),
    ]:
      proc cpuFor(items: int): float =
        ## The least of three goes, as other processes slow some of them.
        let text = head & "\n" & item.repeat(items) & "  d,"
        result = Inf
        for _ in 0 ..< 3:
          let started = cpuTime()
          check reindentOne(language, text, 2 * items + 1) == "  d,"
          result = min(result, cpuTime() - started)

      # Four times the items take about 13 times as long, and took 50 times
      # when every item read the list again.
      check cpuFor(240) < cpuFor(60) * 26

  test "names going on":
    for (language, head) in {langJavaScript: "const a = 1,", langGo: "a, b := c(),"}:
      let text = "{\n" & "  a()\n".repeat(1200) & "  " & head & "\n    d()\n}"
      check reindentOne(language, text, 1202) == "    d()"

  test "what follows a switch that has ended":
    let cases = "    case 1:\n      b();\n      break;\n".repeat(400)
    for (language, text) in {
      langC: "int f() {\n  switch (a) {\n" & cases & "  }\nout:\n  c();",
      langGo: "func f() {\n  switch a {\n" & cases & "  }\nout:\n  for {",
      langC:
        "int f() {\n  switch (a) {\n    case 0:\n      switch (b) {\n" & cases.indent(4) &
        "      }\n    case 1:",
    }:
      let lines = text.splitLines
      check reindentOne(language, text, lines.high) == lines[^1]

  test "a label and its statement in a switch that has not":
    let
      cases = "    case 1:\n      b();\n      break;\n".repeat(400)
      text = "int f() {\n  switch (a) {\n" & cases & "case 2:\nc();"
      lines = text.splitLines
    check reindentOne(langC, text, lines.high - 1) == "    case 2:"
    check reindentOne(langC, text.replace("\ncase 2", "\n    case 2"), lines.high) ==
      "      c();"

suite "line indent: level with the line above":
  test "a statement after a label for goto, in a file of wider steps":
    for (language, text) in {
      langC: "void f() {\n    a();\nout:\n    b();\n}",
      langGo: "func f() {\n    a()\nout:\n    b()\n}",
      langC: "void f() {\n    if (a)\n        c();\nout:\n    b();\n}",
    }:
      let line = text.splitLines.len - 2
      check reindentOne(language, text, line) == text.splitLines[line]

  test "an argument after strings in a row":
    let text = "void f() {\n  a(\"b\"\n         \"c\",\nd);\n}"
    check reindentOne(langC, text, 3) == "         d);"

suite "line indent: what is no value":
  test "a Nim statement or branch under a word that may stand alone":
    # No deeper than the word, whichever block it closes.
    for word in ["discard", "return", "raise", "yield"]:
      for line in [
        "else:", "elif b:", "except A:", "finally:", "of b:", "let a = b", "break",
        "return a", "proc a() =", "proc a*[T](b: T) =", "iterator `[]`(): int =",
      ]:
        let text = "if a:\n  " & word & "\n      " & line
        checkpoint text
        check reindentOne(langNim, text, 2) == "  " & line

  test "a Nim value under one":
    for value in ["proc(a: int) =\n      b()", "if a: b else: c", "a.b"]:
      checkKept langNim, "proc f() =\n  return\n    " & value

  test "a Lua line under one that ends with varargs":
    checkTooDeep langLua, "function f(...)\n  local a = ...\n  b()\nend", 2
    checkTooDeep langLua, "function f(...)\n  return ...\nend", 2
    checkTooDeep langLua,
      "function f(...)\n  if a then\n    return ...\n  else\n    b()\n  end\nend", 3

suite "line indent: how deep a line that may go on stays":
  test "two steps, not three":
    for language in [langC, langPython, langRust]:
      for steps in 0 .. 3:
        let
          text = "f(\n  a\n  " & "  ".repeat(steps) & "b\n)"
          want = if steps <= 2: steps else: 0
        checkpoint $language & " " & $steps
        check reindentOne(language, text, 2) == "  " & "  ".repeat(want) & "b"

  test "a set under an `=` in Nim":
    checkKept langNim, "const B =\n  {1}"
    check reindentOne(langNim, "const B =\n        {1}", 1) == "  {1}"

  test "a block under a label":
    for label in ["case 1:", "default:"]:
      let head = "switch (a) {\n  " & label & "\n"
      for language in [langJavaScript, langTypeScript]:
        checkKept language, head & "    {\n      b();\n    }\n}"
        checkKept language, head & "  {\n    b();\n  }\n}"
        check reindentOne(language, head & "      {\n", 2) == "    {"
    checkKept langJavaScript, "a = {\n  default:\n    {\n      b: 1,\n    },\n};"

suite "line indent: what is no other place":
  test "a method after one whose head runs over lines":
    let text =
      "class A {\n  void f(\n      int a)\n      throws B {\n    c();\n  }\n\n" &
      "  void g() {\n  }\n}"
    checkKept langJava, text
    checkTooDeep langJava, text, 7

  test "a C++ initializer after one in braces":
    check reindentOne(langCpp, "a(\n    T b)\n    : c(b)\n    , d{b}\n    , e(b)", 4) ==
      "    , e(b)"

  test "a comment after a block":
    checkKept langJava, "class A {\n  void f() {\n  }\n  // why\n  void g() {\n  }\n}"

  test "a property in the second object of a ternary":
    for head in ["const x = a ? {", "return a ? {"]:
      let text =
        "function f() {\n  " & head &
        "\n    a: 1,\n  } : {\n    c: 1,\n    d: 2,\n  }\n}"
      checkKept langJavaScript, text
      checkTooDeep langJavaScript, text, 5
      checkTooDeep langTypeScript, text, 5

  test "a shell pattern with its commands, level with the case":
    check reindentAll(langBash, "case $a in\nb) c;;\n  d) e;;\nesac") ==
      "case $a in\n  b) c;;\n  d) e;;\nesac"
    check reindentAll(langBash, "case $a in\nb) c\n  ;;\nesac").splitLines[1] == "  b) c"
    checkKept langBash, "case $a in\nb)\n  c\n  ;;\nd)\n  e\n  ;;\nesac"
    checkKept langBash, "case $a in\nb) # why\n  c\n  ;;\nesac"

  test "a Rust operand after `|`":
    check reindentAll(langRust, "const A: u32 = B\n| C\n| D;") ==
      "const A: u32 = B\n  | C\n  | D;"
    check reindentAll(langRust, "fn f() {\n  let a = b\n  | c;\n}") ==
      "fn f() {\n  let a = b\n    | c;\n}"
    checkKept langRust, "match a {\n  A | B\n  | C => 1,\n  D => 2,\n}"
    checkKept langRust, "match a {\n  A { b: 1 }\n  | C if d == e => 1,\n  D => 2,\n}"

  test "a property in a ternary whose marks start lines":
    let text =
      "const x = a\n  ? {\n      b: 1,\n    }\n  : {\n      c: 1,\n      d: 2,\n    };"
    for language in [langJavaScript, langTypeScript]:
      checkKept language, text
      checkTooDeep language, text, 6

  test "a line after a property named as an operator":
    checkTooDeep langLua, "local a = B.new\nc()", 1
    checkTooDeep langLua, "local new = as\nc()", 1
    checkTooDeep langLua, "local a = new\nc()", 1
    checkTooDeep langJavaScript, "x = a.as\nc()", 1
    checkTooDeep langJavaScript, "x = a?.in\nc()", 1

  test "a line after an operator that is a word":
    checkKept langLua, "if not\n    a then\n  b()\nend"
    checkKept langLua, "for a, b\n    in c() do\n  d()\nend"
    checkKept langJavaScript, "x = new\n    A()"
    checkKept langJavaScript, "x = [...new\n    A()]"

  test "an interface member with a `$` in its name":
    for name in ["$c", "c$d", "$", "readonly $c"]:
      let text = "interface A {\n  a: b,\n  " & name & ": d,\n}"
      checkKept langTypeScript, text
      checkTooDeep langTypeScript, text, 2
