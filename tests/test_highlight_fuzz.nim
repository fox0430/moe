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

## Fuzz test for incremental highlighting.
##
## Verifies the invariant that
##   `advanceParse` after a sequence of random edits
##     produces the SAME color at every (row, col) as
##   `initHighlight` (full reparse) on the resulting buffer.
##
## The convergence detection at highlight.nim:1063 assumes every
## `TokenizerState` field that affects future tokens is captured. If a future
## tokenizer adds a state field that escapes capture, the equality check at
## that line passes spuriously and incremental output silently diverges from
## the truth. This test catches that class of regression.
##
## Tuning via env vars:
##   MOE_FUZZ_HIGHLIGHT_ITERS   default 100 (per language)
##   MOE_FUZZ_HIGHLIGHT_SEED    default 0   (base seed; iteration N uses seed+N)

import std/[unittest, unicode, os, random, strformat, strutils]

import pkg/results

import ../src/moepkg/[buffer, highlight]
import ../src/moepkg/syntax/[tokenizer, dispatch]
import highlight_test_helper

type
  EditKind = enum
    ekInsertChar
    ekDeleteChar
    ekReplaceLine
    ekInsertLine
    ekDeleteLine

  Edit = object
    kind: EditKind
    row, col: int
    text: string

# Seed corpus

proc rustCorpus(): seq[seq[string]] =
  ## Hand-picked Rust snippets that exercise state-heavy tokenizer paths:
  ## nested block comments, raw strings with various hash depths, byte
  ## strings, attributes, and the lifetime/char-literal disambiguation.
  result = @[
    @[
      "fn main() {", "    let x: i32 = 42;", "    let s = \"hello\";",
      "    let r = r#\"raw with \"quotes\"\"#;", "    let b = b\"bytes\";",
      "    let c: char = 'x';", "    println!(\"{}\", x);", "}",
    ],
    @[
      "/* outer comment", "   /* nested", "      still inside */",
      "   back to outer */", "fn after() -> u32 { 0 }", "// trailing line comment",
    ],
    @[
      "#[derive(Debug, Clone)]", "struct Point<'a> {", "    name: &'a str,",
      "    x: f64,", "    y: f64,", "}", "", "impl<'a> Point<'a> {",
      "    fn new(name: &'a str) -> Self {", "        Self { name, x: 0.0, y: 0.0 }",
      "    }", "}",
    ],
    @[
      "fn raws() {", "    let a = r\"plain raw\";", "    let b = r#\"one hash\"#;",
      "    let c = r##\"two hash with #\"# inside\"##;", "    let d = b'\\n';",
      "    let e = 0x_FF_u32;", "    let f = 3.14f64;", "}",
    ],
    @[
      "#![allow(dead_code)]", "use std::collections::HashMap;", "",
      "fn parse(input: &str) -> Result<i32, String> {",
      "    input.trim().parse::<i32>().map_err(|e| e.to_string())", "}", "", "#[test]",
      "fn it_works() {", "    assert_eq!(parse(\"42\"), Ok(42));", "}",
    ],
  ]

proc nimCorpus(): seq[seq[string]] =
  ## Nim snippets covering nested block comments, triple-quoted strings,
  ## pragma blocks, and backtick identifiers.
  result = @[
    @[
      "proc add(a, b: int): int =", "  ## Add two integers.", "  result = a + b", "",
      "echo add(1, 2)",
    ],
    @[
      "#[ outer block", "   #[ nested block", "      still inside ]#",
      "   back to outer ]#", "proc after(): int = 0", "# trailing single-line comment",
    ],
    @["const greeting = \"\"\"", "Hello,", "world.", "\"\"\"", "", "echo greeting"],
    @[
      "{.push warning[Deprecated]: off.}", "proc legacy() {.deprecated.} =",
      "  discard", "{.pop.}", "", "type", "  Foo = object", "    `field-with-dash`: int",
    ],
    @[
      "import std/strutils", "", "proc main() =", "  let s = \"value=\" & $42",
      "  if s.startsWith(\"value\"):", "    echo s", "  else:", "    discard", "",
      "when isMainModule:", "  main()",
    ],
  ]

proc javascriptCorpus(): seq[seq[string]] =
  ## JavaScript snippets covering template literals (single and multi-line,
  ## with `${...}` interpolation that pushes onto `templateKinds`), block
  ## and doc comments, and arrow functions.
  result = @[
    @[
      "function greet(name) {", "  console.log(`Hello, ${name}!`);",
      "  return name.length;", "}", "", "greet('world');",
    ],
    @[
      "const sql = `", "  SELECT *", "  FROM users", "  WHERE id = ${userId}",
      "    AND status = 'active'", "`;", "console.log(sql);",
    ],
    @[
      "/* outer block", "   /* nested-looking but JS does not nest */",
      "   back to outer */", "function after() { return 0; }",
      "// trailing line comment",
    ],
    @[
      "/**", " * Doc comment for compute.", " * @param {number} x",
      " * @returns {Promise<number>}", " */", "async function compute(x) {",
      "  return await Promise.resolve(x * 2);", "}",
    ],
    @[
      "const xs = [1, 2, 3]", "  .map(n => `n=${n}`)",
      "  .filter(s => s.includes('2'))", "  .join(', ');",
    ],
  ]

proc typescriptCorpus(): seq[seq[string]] =
  ## TypeScript snippets covering generics, type annotations, template
  ## literals with interpolation, doc comments, and decorators.
  result = @[
    @[
      "interface User {", "  name: string;", "  age: number;", "}", "",
      "function greet(u: User): string {",
      "  return `Hello, ${u.name} (age ${u.age})`;", "}",
    ],
    @[
      "class Stack<T> {", "  private items: T[] = [];",
      "  push(item: T): void { this.items.push(item); }",
      "  pop(): T | undefined { return this.items.pop(); }", "}",
    ],
    @[
      "/* outer block", "   /* nested-looking but TS does not nest */",
      "   back to outer */", "type Id = number | string;", "// trailing line comment",
    ],
    @[
      "/**", " * Doc comment for fetch.", " * @template T", " */",
      "async function fetch<T>(url: string): Promise<T> {",
      "  const res = await window.fetch(url);", "  return res.json() as T;", "}",
    ],
    @[
      "const tag = (strings: TemplateStringsArray, ...values: unknown[]) => {",
      "  return strings.reduce((acc, s, i) => `${acc}${s}${values[i] ?? ''}`, '');",
      "};", "const result = tag`x=${1} y=${2}`;",
    ],
  ]

proc jsxCorpus(): seq[seq[string]] =
  ## JSX snippets exercising the JSX brackets of `jslike.braces`, which plain
  ## JS never opens. Covers tag open/close across lines, nested tags,
  ## expression containers `{...}` (JS inside, JSX again past their `}`),
  ## `${...}` template literals nested inside JSX expressions, and fragments.
  result = @[
    @[
      "function App() {", "  return (", "    <div className=\"root\">",
      "      <h1>Hello</h1>", "      <p>world</p>", "    </div>", "  );", "}",
    ],
    # Self-closing tags leave no bracket open.
    @[
      "const view = (", "  <section>", "    <header>", "      <Title />",
      "    </header>", "    <main>", "      <Item />", "      <Item />", "    </main>",
      "  </section>", ");",
    ],
    @[
      "const greet = (name) => (", "  <div>", "    <span>Hello, {name}!</span>",
      "    <span>Count: {items.length}</span>", "  </div>", ");",
    ],
    # Nesting: JSX -> `{` expr -> `${...}` template. braceDepthStack must
    # return the closing `}` to the template, not to JSX.
    @[
      "const badge = (n) => (", "  <span title={`count=${n}`}>", "    {`items: ${n}`}",
      "  </span>", ");",
    ],
    # Fragment `<>...</>` + JSX comment + `<` as a less-than operator inside
    # an expression container (must not mistrigger JSX).
    @[
      "const list = (xs) => (", "  <>", "    {/* render items */}",
      "    {xs.filter((x) => x < 10).map((x) => (", "      <li key={x}>{x}</li>",
      "    ))}", "  </>", ");",
    ],
  ]

proc jsxElementCorpus(): seq[seq[string]] =
  ## JSX past what `jsxCorpus` covers, apart so the random edits of the
  ## corpora before it stay as they were.
  result = @[
    # JS after an element, a comparison, text with quotes, and an attribute
    # value and a comment over lines in a tag.
    @[
      "class A extends React.Component {", "  render() {",
      "    return <div><b onClick={this.go}>Don't!</b></div>;", "  }", "}",
      "for (let i = 0; i<n; i++) {}", "const el = (", "  <a title=\"one",
      "     two\" // note", "     /* more */ href={u}>", "    it's &amp; more",
      "  </a>", ");",
    ]
  ]

proc tsxElementCorpus(): seq[seq[string]] =
  ## TSX past what `tsxCorpus` covers, apart as `jsxElementCorpus` is.
  result = @[
    # Type parameters of an arrow function and type arguments of a tag.
    @[
      "const pick = <T extends object>(x: T) => x;",
      "const el = <Select<{ id: number }, (a: string) => void>",
      "  value=\"v\">{pick(v)}</Select>;", "const n = 1;",
    ],
    # Types over lines, which end without a `;`, and an element not closed.
    @[
      "type P<T = string> = {", "  cb: <U>(u: U) => void", "  m: T extends A ? B : C",
      "}", "const el = v as boolean ? <A/> : <B/>", "function f(): void {",
      "  return <div>", "}", "const n = 1;",
    ],
    # An element right after an operator, names and casts spelled `as`, and a
    # ternary and an optional field in a class.
    @[
      "const a = xs.map(x=><li>it's</li>)", "let t: Foo<Bar>", "(c ? b as B : <i/>)",
      "class A {", "  icon = big?", "    <B/> : <C>it's</C>", "  opt?",
      "  f = <T,>(x: T)=>x as T", "}", "const el = as ? <a/> : as", "n = 1",
    ],
    # Optional members, the return type of an untyped arrow function in a
    # ternary, and a tag name over lines.
    @[
      "interface A {", "  a(): void", "  [Symbol.iterator]?(): void",
      "  'x-y'?(): void", "  new(x: string): A", "}", "const f = c", "  ? (a): A => {",
      "    return a", "  }", "  : <B/>", "const g = c ? (a) : b => b",
      "let z: <T>() => T", "const el = < Menu",
      "  .Item title=\"x\">it's</Menu . Item>", "n = 1",
    ],
  ]

proc tsxCorpus(): seq[seq[string]] =
  ## TSX layers TypeScript's generic `<T>` disambiguation on top of JSX: a `<`
  ## opens a tag only where a value starts, and a generic in a type. Mixes
  ## `Array<T>`, `useState<number>()`, and `<Component>` so an edit that
  ## shifts the preceding token must re-classify every downstream `<`.
  result = @[
    @[
      "interface Props { name: string; count: number; }",
      "const Card: React.FC<Props> = ({ name, count }) => (", "  <div>",
      "    <span>{name}</span>", "    <b>{count}</b>", "  </div>", ");",
    ],
    @[
      "import { useState } from \"react\";", "export function Counter() {",
      "  const [n, setN] = useState<number>(0);", "  return (",
      "    <div onClick={() => setN(n + 1)}>", "      <span>count: {n}</span>",
      "    </div>", "  );", "}",
    ],
    # `<T,>` trailing comma disambiguates a generic arrow from JSX.
    @[
      "const first = <T,>(xs: T[]): T | undefined => xs[0];",
      "const view = (items: number[]) => (", "  <>", "    {items.map((x: number) => (",
      "      <li key={x}>{first<number>([x])}</li>", "    ))}", "  </>", ");",
    ],
    @[
      "const rows: Array<string> = [\"a\", \"b\"];", "const table = (", "  <table>",
      "    {rows.map((r) => (", "      <tr title={`row=${r}`}><td>{r}</td></tr>",
      "    ))}", "  </table>", ");",
    ],
    # `@decorator` is TS-only and must not perturb the following JSX.
    @[
      "@Component({ selector: \"app-root\" })", "class Root {", "  render() {",
      "    return (", "      <section>", "        <h2>title</h2>", "      </section>",
      "    );", "  }", "}",
    ],
  ]

proc markdownCorpus(): seq[seq[string]] =
  ## Markdown snippets covering the state-heavy multi-line constructs:
  ## frontmatter (---...---), fenced and indented code blocks, and math
  ## ($...$, $$...$$). These all carry state across line boundaries, so an
  ## edit inside or after one must restore that state on incremental reparse.
  result = @[
    @[
      "---", "title: Hello World", "author: Me", "date: 2024-01-01", "tags:", "  - nim",
      "  - editor", "---", "", "# Heading", "", "Some body text here.",
    ],
    @[
      "---", "draft: true", "---", "## Section", "", "para one", "", "para two", "",
      "more text after frontmatter",
    ],
    @[
      "# Title", "", "Intro paragraph.", "", "---", "", "After a thematic break.",
      "Another line.", "Yet another.",
    ],
    @[
      "# Code", "", "```nim", "proc add(a, b: int): int =", "  result = a + b", "```",
      "", "And `inline code` too.",
    ],
    @[
      "Indented code follows:", "", "    let x = 1", "    let y = 2", "",
      "Back to normal text.",
    ],
    @[
      "Math: $a + b = c$ inline.", "", "$$", "\\sum_{i=0}^n i", "$$", "",
      "Done with math.",
    ],
    @[
      "---", "key: value", "---", "", "- item one", "- item two", "", "> a blockquote",
      "", "**bold** and *italic*",
    ],
    @[
      # Closing fences that end a construct the body left open, and fences
      # that must not close or open a block.
      "```python", "\"\"\"doc", "```", "# after", "```go", "x := `raw", "  ```",
      "text ```foo", "````", "```", "````", "~~~", "    ```", "~~~", "- ```jsx",
      "  <div>", "  ```", "```sh", "echo ```hi```", "```",
    ],
    @[
      # Fences in list items: the closing fence's indent counts from the
      # item's content.
      "10. ```sh", "    make", "    ```", "  - ```python", "\t\"\"\"doc", "\t```",
      "-   ```", "        ```", "    ```", "# after",
    ],
    @[
      # Nested lists and indented code: whether a paragraph is open decides it.
      "- a", "  - b", "    continuation", "", "      code in b", "", "Text", "",
      "    - code", "    + code", "1) c", "    1.\td", "  * * *", "-     code",
    ],
    @[
      "- a", "  - b", "", "    ```sh", "    make", "    ```", "", "  text in a", "",
      "      code in a", " Text", "", "    code", "- - c", "-", "  foo", ">q",
      "        - lazy",
    ],
  ]

proc pythonCorpus(): seq[seq[string]] =
  ## Python snippets covering the cross-line state carried in `commentDepth`:
  ## triple-quoted strings with both `"""` and `'''` delimiters (docstrings),
  ## plus line comments and f-strings.
  result = @[
    @[
      "def add(a, b):", "    \"\"\"Add two integers.\"\"\"", "    return a + b", "",
      "print(add(1, 2))",
    ],
    @[
      "x = \"\"\"", "multi-line", "string spanning", "several lines", "\"\"\"",
      "print(x)",
    ],
    @[
      "y = '''", "another multi-line", "with 'single' quotes inside", "'''",
      "# trailing line comment", "z = 42",
    ],
    @[
      "class Point:", "    '''A point in 2D space.'''", "    def __init__(self, x, y):",
      "        self.x = x", "        self.y = y", "", "    def __repr__(self):",
      "        return f\"Point({self.x}, {self.y})\"",
    ],
    @[
      "import os", "", "def parse(s):", "    # parse the value",
      "    n = int(s.strip())", "    return n * 2", "", "if __name__ == '__main__':",
      "    print(parse(\"21\"))",
    ],
  ]

proc latexCorpus(): seq[seq[string]] =
  ## LaTeX snippets covering math-mode state across lines (`latexInMathMode`,
  ## `latexInDisplayMath`): inline math ($...$), display math ($$...$$),
  ## environments, and line comments (%).
  result = @[
    @[
      "\\documentclass{article}", "\\begin{document}", "Hello, \\LaTeX{}.",
      "Inline math $a + b = c$ here.", "\\end{document}",
    ],
    @[
      "$$", "\\sum_{i=0}^{n} i = \\frac{n(n+1)}{2}", "$$", "",
      "% trailing comment line", "Some text after display math.",
    ],
    @[
      "\\begin{equation}", "  E = mc^2", "\\end{equation}", "",
      "The famous equation above.",
    ],
    @[
      "\\section{Intro}", "% a comment", "Text with $x^2 + y^2 = r^2$ inline.", "",
      "\\begin{itemize}", "  \\item first", "  \\item second", "\\end{itemize}",
    ],
    @[
      "Mixed: $\\alpha$ then", "$$", "\\int_0^1 f(x)\\,dx", "$$",
      "and back to $\\beta$ inline.",
    ],
  ]

proc lispCorpus(): seq[seq[string]] =
  ## Lisp snippets covering nested block comments (#| |#, which nest via
  ## `commentDepth`), line comments (;), and string literals.
  result = @[
    @[
      "(defun add (a b)", "  \"Add two numbers.\"", "  (+ a b))", "",
      "(princ (add 1 2))",
    ],
    @[
      "#| outer comment", "   #| nested", "      still inside |#",
      "   back to outer |#", "(defun after () 0)", "; trailing line comment",
    ],
    @[
      "(defstruct point", "  (x 0.0)", "  (y 0.0))", "",
      "(defparameter *origin* (make-point))",
    ],
    @[
      "(let ((xs '(1 2 3)))", "  (mapcar (lambda (n) (* n 2)) xs))", "",
      "; double each element", "(defvar *count* 0)",
    ],
    @[
      "(defun factorial (n)", "  (if (<= n 1)", "      1",
      "      (* n (factorial (- n 1)))))", "", "(format t \"~a~%\" (factorial 5))",
    ],
  ]

proc haskellCorpus(): seq[seq[string]] =
  ## Haskell snippets stressing the line-bounded string/char literals and the
  ## `\` escape split carried in `commentDepth` (1 = ", 2 = '): strings with
  ## apostrophes, char literals next to identifiers, escaped quotes, plus
  ## nested {- -} block comments and -- line comments.
  result = @[
    @["module Main where", "", "main :: IO ()", "main = putStrLn \"it's a test\""],
    @[
      "greet :: String -> String", "greet name = \"Hello, \" ++ name ++ \"!\"",
      "-- a line comment", "sep = '\\n'",
    ],
    @[
      "{- outer comment", "   {- nested -}", "   still inside -}", "quote = '\\''",
      "esc = \"a\\\"b\"",
    ],
    @[
      "chars :: [Char]", "chars = ['a', 'b', '\\t', '\\'']", "", "tab = '\\t'",
      "x = 1 -- trailing",
    ],
    @[
      "data Color = Red | Green | Blue", "", "describe :: Color -> String",
      "describe Red = \"can't be redder\"", "describe _ = \"some color\"",
    ],
  ]

proc cCorpus(): seq[seq[string]] =
  ## C snippets covering the cross-line state carried in `gtLongComment` /
  ## `gtDocLongComment`: multi-line block comments and doc comments (C block
  ## comments do NOT nest), plus line comments, preprocessor directives with
  ## line continuation, and string/char literals.
  result = @[
    @[
      "#include <stdio.h>", "", "int main(void) {", "    int x = 42;",
      "    char c = 'x';", "    printf(\"value = %d\\n\", x);", "    return 0;", "}",
    ],
    @[
      "/* outer block comment", "   /* C does not nest these */",
      "   still inside the first */", "int after(void) { return 0; }",
      "// trailing line comment",
    ],
    @[
      "/**", " * Doc comment for add.", " * @param a first operand",
      " * @param b second operand", " */", "int add(int a, int b) {",
      "    return a + b;", "}",
    ],
    @[
      "#define SQUARE(x) ((x) * (x))", "#define LONG_MACRO(a, b) \\",
      "    do {              \\", "        (a) += (b);   \\", "    } while (0)", "",
      "static const char *msg = \"hello\";",
    ],
    @[
      "#include <string.h>", "", "struct Point {", "    double x;", "    double y;",
      "};", "", "enum Color { RED, GREEN, BLUE };", "typedef unsigned long size_type;",
    ],
  ]

proc cppCorpus(): seq[seq[string]] =
  ## C++ snippets covering multi-line block/doc comments (no nesting), line
  ## comments, preprocessor directives, templates, namespaces, and string/char
  ## literals. C++ shares the C tokenizer path, so the same cross-line block
  ## comment state is the primary target.
  result = @[
    @[
      "#include <iostream>", "", "int main() {", "    int x = 42;",
      "    std::cout << \"value = \" << x << std::endl;", "    return 0;", "}",
    ],
    @[
      "/* outer block comment", "   /* C++ does not nest these */",
      "   still inside the first */", "int after() { return 0; }",
      "// trailing line comment",
    ],
    @[
      "/**", " * Doc comment for a templated max.", " * @tparam T element type", " */",
      "template <typename T>", "T maxValue(T a, T b) {", "    return a > b ? a : b;",
      "}",
    ],
    @[
      "#pragma once", "namespace geom {", "", "class Point {", "public:",
      "    Point(double x, double y) : x_(x), y_(y) {}", "private:",
      "    double x_, y_;", "};", "", "}  // namespace geom",
    ],
    @[
      "#include <vector>", "#include <string>", "",
      "auto greet(const std::string &name) -> std::string {",
      "    return \"Hello, \" + name + '!';", "}", "",
      "std::vector<int> xs = {1, 2, 3};",
    ],
    @[
      "auto s = R\"x(", "  { )\" still in", ")x\";", "auto t = u8R\"(one)\";",
      "int R = 1; auto q = R\"bad delim\";", "}",
    ],
  ]

proc htmlCorpus(): seq[seq[string]] =
  ## HTML snippets covering the cross-line state carried in `inComment` /
  ## `gtLongComment`: multi-line `<!-- ... -->` comments, plus tags,
  ## attributes with quoted values, DOCTYPE, and entities.
  result = @[
    @[
      "<!DOCTYPE html>", "<html lang=\"en\">", "  <head>", "    <title>Hello</title>",
      "  </head>", "  <body>", "    <h1>Hi</h1>", "  </body>", "</html>",
    ],
    @[
      "<!-- outer comment", "   still inside the comment", "   third line -->",
      "<p>back to markup</p>", "<!-- single line comment -->",
    ],
    @[
      "<div class=\"box\" id='main'>", "  <a href=\"https://example.com\">link</a>",
      "  <img src=\"pic.png\" alt=\"a picture\" />", "</div>",
    ],
    @[
      "<ul>", "  <li>first &amp; foremost</li>", "  <li>second &lt; third</li>",
      "  <li>&#169; 2024</li>", "</ul>",
    ],
    @[
      "<form action=\"/submit\" method=\"post\">", "  <!-- TODO: validate",
      "       these inputs", "       before submit -->",
      "  <input type=\"text\" name=\"q\" />", "  <button>Go</button>", "</form>",
    ],
  ]

proc xmlCorpus(): seq[seq[string]] =
  ## XML snippets covering the cross-line state carried in `g.state`:
  ## `gtLongComment` (multi-line `<!-- ... -->` comments) and `gtCData`
  ## (multi-line `<![CDATA[ ... ]]>` sections), plus the XML declaration,
  ## DOCTYPE, namespaced tags, attributes with quoted values, and entities.
  result = @[
    @[
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<note priority=\"high\">",
      "  <to>Alice</to>", "  <from>Bob</from>",
      "  <body>Don't forget &amp; remember!</body>", "</note>",
    ],
    @[
      "<!-- outer comment", "   still inside the comment", "   third line -->",
      "<config enabled=\"true\" />", "<!-- single line comment -->",
    ],
    @[
      "<script>", "  <![CDATA[", "    if (a < b && b > c) {", "      print(\"raw\");",
      "    }", "  ]]>", "</script>",
    ],
    @[
      "<!DOCTYPE note SYSTEM \"note.dtd\">", "<items xmlns:x=\"http://example.com\">",
      "  <x:item id='1'>first &lt; second</x:item>",
      "  <x:item id='2'>&#169; 2024</x:item>", "</items>",
    ],
    @[
      "<data><![CDATA[inline cdata]]></data>", "<mixed>text <b>bold</b> tail</mixed>",
      "<empty/>", "<?target instruction?>",
    ],
    @[
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<蔵書 管理者=\"司書\">",
      "  <書名 ふりがな=\"にほんご\">日本語のテキスト &amp; 実体</書名>",
      "  <!-- 複数行コメント", "       まだコメントの中 -->",
      "  <データ><![CDATA[生データ < & >]]></データ>", "</蔵書>",
    ],
  ]

proc astroCorpus(): seq[seq[string]] =
  ## Astro snippets covering the cross-line state carried in
  ## `astroInFrontmatter` / `astroFirstLine`, plus the state delegated to the
  ## JavaScript tokenizer inside frontmatter (`templateKinds`,
  ## `commentDepth`) and to the HTML tokenizer in the template (`inComment`,
  ## `inScript`, `inStyle`). The `---...---` frontmatter fence and the
  ## frontmatter/template boundary are the primary targets.
  result = @[
    @[
      "---", "const name = \"world\";", "const items = [1, 2, 3];", "---", "<html>",
      "  <body>", "    <h1>Hello, {name}!</h1>", "  </body>", "</html>",
    ],
    @[
      "---", "import Layout from \"../layouts/Layout.astro\";", "/* outer block",
      "   still inside */", "const sql = `", "  SELECT * FROM users",
      "  WHERE id = ${id}", "`;", "---", "<p set:html={sql}></p>",
    ],
    @[
      "---", "const title = \"Page\";", "---", "<!-- outer comment",
      "     still inside", "     third line -->", "<main>", "  <h1>{title}</h1>",
      "</main>",
    ],
    @[
      "---", "const color = \"red\";", "---", "<style>", "  body { color: var(--c); }",
      "</style>", "<script>", "  console.log(`loaded`);", "</script>",
    ],
    @[
      "---", "const xs = [1, 2, 3];", "---", "<ul>", "  {xs.map((n) => (",
      "    <li>item {n}</li>", "  ))}", "</ul>",
    ],
    @["<p>a</p>", "<!-- outer", "{old}", "---", "-->", "<b class=\"x\">{t}</b>", "{y}"],
    @[
      "---", "/* a", "---", "*/", "const s = `", "---", "${s}", "---", "`;", "---",
      "{s}",
    ],
  ]

proc tomlCorpus(): seq[seq[string]] =
  ## TOML snippets exercising the multi-line strings, each kind holding the
  ## quotes of the other, and the array depth carried across lines.
  result = @[
    @[
      "k = 1", "s = \"\"\"", "foo", "it '''quoted'''", "esc \\\"\"\" 12", "\"\"\"",
      "z = 12", "[t]", "y = true",
    ],
    @["s = '''", "a \"\"\" b \\", "c 12", "\\'''", "n = 3", "# comment"],
    @["a = [", "  1, \"x\", # c", "  [2, 3],", "]", "d = 1979-05-27", "[[t]]"],
  ]

proc jsonCorpus(): seq[seq[string]] =
  ## JSON snippets covering key detection, escape sequences, nested
  ## containers, and lines ending in a backslash.
  result = @[
    @[
      "{", "  \"name\": \"moe\",", "  \"tags\": [\"editor\", \"nim\"],",
      "  \"meta\": { \"version\": 1, \"ok\": true, \"none\": null }", "}",
    ],
    @["[\"a\\\\b\", \"c\\\"d\", \"e\\nf\", \"tab\\there\"]"],
    @["{", "  \"multi\": \"line\\nvalue\",", "  \"path\": \"C:\\\\dir\\\\file\"", "}"],
    @["{", "  \"ok\": 1,", "  \"broken\\", "  \"next\": 2", "}"],
    @["{\"a\":", "1}"],
    @[
      "{", "  \"a\"", "  : 1,", "  \"b\" /* c */ : 2, // d", "  \"e\" /* f", "  */ : 3",
      "}",
    ],
  ]

proc yamlCorpus(): seq[seq[string]] =
  ## YAML snippets covering the state-heavy multi-line constructs: block
  ## scalars (`|`, `>` with chomping/indent indicators, which carry `gtCommand`
  ## then `gtLongStringLit` across lines), multi-line double-quoted (`gtStringLit`)
  ## and single-quoted (`gtCharLit`) strings, the document-marker state toggle
  ## (`---`/`...` flipping between the in-document `gtOther` and out-of-document
  ## states), directives, and the `yamlIsKey` flag set on quoted keys.
  result = @[
    @[
      "key: value", "name: example", "description: |",
      "  This is a literal block scalar.", "  It spans multiple lines.",
      "  Indentation determines the end.", "trailing: done",
    ],
    @[
      "---", "config: >-", "  folded scalar text", "  that wraps across lines", "list:",
      "  - one", "  - two", "...",
    ],
    @[
      "multi: \"this string", "  continues on the next line\"",
      "single: 'it''s got an escaped quote", "  and wraps too'",
      "plain: just a plain scalar",
    ],
    @[
      "%YAML 1.2", "---", "anchored: &id value", "ref: *id", "tagged: !!str 123",
      "nested:", "  inner: !<tag:example.com,2002:foo> bar",
    ],
    @[
      "steps:", "  - name: build", "    run: |", "      echo \"building\"",
      "      make all", "  # comment after the block scalar", "  - name: test",
      "    run: |", "      make test",
    ],
    @[
      "flags: [true, false, null]", "matrix: {x: 1, y: 2.5, z: 0xFF}",
      "when: 2024-01-01", "ratio: .inf", "empty: ~",
    ],
    @[
      "data: |2", "    indented content", "    more content", "after: value",
      "literal: |+", "  keep trailing", "", "", "next: done",
    ],
  ]

proc shellCorpus(): seq[seq[string]] =
  ## Shell snippets exercising the string state machine: multi-line and
  ## single-line double/single-quoted strings (`gtStringLit`), in-string
  ## escapes (`gtEscapeSequence`, which parks `gtStringLit` across the
  ## backslash), backslash line continuation, comments, keywords and the
  ## numeric bases. The multi-line strings pin the line-bounded string fix:
  ## a `"`/`'` opened on one line must not become one token spanning the
  ## newline (its interior boundary state would be `gtNone`, breaking resume).
  result = @[
    @[
      "#!/bin/bash", "echo \"hello world\"", "name='single quoted'",
      "if [ -f file ]; then", "  echo \"found\"", "fi",
    ],
    @["msg=\"this string", "continues on the next line\"", "echo \"$msg\"", "ls -la"],
    @[
      "path=\"/usr/local/bin\"", "echo \"tab\\there\"", "printf '%s\\n' \"$path\"",
      "x=0xFF", "y=017", "z=0b1010",
    ],
    @["long=\"part one \\", "part two\"", "for i in 1 2 3; do", "  echo $i", "done"],
    @["# a comment line", "export VAR='value'", "unset OTHER", "func() { return 0; }"],
    @[
      "cat <<EOF > out", "  { \"not code\"", "EOF not yet", "}", "EOF", "echo done",
      "x=$((1 << 2))",
    ],
    @["cat <<-'END' # comment", "\t{ $x", "", "\tEND", "tr a b <<< \"{\"", "if x; then"],
    @[
      "python3 -c '", "x = 1 << n", "'", "n=$(( ${#a[@]} - 1 ))", "y=$[a<<n]",
      "cat <<EOF \\", "| sort", "{", "EOF", "z=$'a\\'b' # c",
    ],
    @[
      "msg=\"$(gettext \"Don't\")\"", "x=\"$(cat <<EOF", "it's {", "EOF", ")\"",
      "echo It\\'s", "y=\"`echo \"a'b\"`\"", "python3 -<<EOF", "it's", "EOF",
    ],
    @[
      "ftp <<!", "it's", "!", "x=\"${y:-\"don't\"}\"", "z=$(cat <<EOF", "it's", "EOF)",
      "w=\"$(echo {)\" 'b'", "echo foo\\ #bar",
    ],
    @[
      "echo foo \\", "#bar", "echo \\\xC3\xA9 ok", "x=\"`echo {`\" 'b'",
      "y=\"${z%%(*}\" 'c'", "echo $$'a\\' b",
    ],
    @["x=\"$(case $y in", "  a) echo \"it's\";;", "  (b) :;;", "esac)\"", "ls 'q'"],
    @[
      "echo \"${case}\" 'x'", "x=\"${line%% #*}\"", "v=\"$(echo ${x%)})\"; echo 'a'",
      "cat <<EOF\\", "X", "it's", "EOFX", "ls 'q'",
    ],
    @[
      "x=\"$(case $y in a) echo esac;; b) :;; esac)\" 'ok'", "cat <<''", "it's", "",
      "y=`#note it's` 'a'", "cat <<-\"\"", "\t", "ls 'q'",
    ],
    @[
      "if [[ $x =~ ^(a|b)$ ]]; then", "  ls !(*.txt|*.md) x", "fi", "local -a arr=(a",
      "  b) other", "case $x", "echo a", "time -p ls",
    ],
    @[
      "coproc foo { ls; }", "a=( $( [[ x ]] && echo ) ) b", "[[ ( $x == a ) &&",
      "  -n y ]] && ls", "arr=(", "  a", ")", "x=$(case a in (b) c;; esac) d",
    ],
    @[
      "for x in a; do if y; then z; fi done", "coproc while [[ -f l ]]; do",
      "  find . -exec grep y {} \\;; then", "  echo found", "foo \\", "", "bar",
      "case x in a) b;;& c) d;& e) f;; esac", "7z x a.7z",
    ],
    @[
      "gcc-12 main.c", "printf '%s' \"${f%%+([0-9])}\" done",
      "echo ${x//@(a|b)/y} rest", "\\rm -rf build", "time ! grep -q x f",
      "x=`[[ -f a` ; ls", "echo `a=(b c` d", "echo ${x/{a,b}/y} rest",
    ],
    @[
      "if [[ -f x", "then", "  echo a", "fi", "[[ -f x]] && ls", "ls", "[[ ! ",
      "  -z x ]] && ls", "arr=( a b", "make && ls", "a=(x > y) ls",
    ],
  ]

proc shellParenthesisCorpus(): seq[seq[string]] =
  @[
    @[
      "for((i=1;i<100;i<<=1)); do", "  ls", "done", "[[ $l =~ ^([^;]+) ]] && ls",
      "x=\"$([[ ( -f a &&", "  -f b ) ]] && echo \"it's\")\"", "x=\\", "(a b) ls",
      "if (( x > 1", "then", "  ls", "fi", "case $a in a) x=(b ;;", "esac",
      "[[ a == @(kvm|", "  b) ]]",
    ],
    @["x=\"$(ls !(a|", "  b) $(( n -", "  done )) \"it's\")\"", "ls"],
  ]

proc zshParenthesisCorpus(): seq[seq[string]] =
  @[
    @[
      "files=( (#i)foo* bar", "  (a|b)*.c )", "case $x in", "  (free|net)bsd*) ls;;",
      "  (a|b) |c) ls;;", "esac", "[[ $v = <-># ]] && ls", "(( h += ##$c ))",
      "x=${y//(#b)((a)#)/z}", "ls *(a", "b)",
    ],
    @["x=\"$(ls *(.", "  N) \"it's\")\"", "$~cmd a", "$=words[1] b"],
  ]

proc zshCorpus(): seq[seq[string]] =
  ## Zsh shares the shell string machine; same multi-line string coverage
  ## plus zsh-only keywords.
  result = @[
    @[
      "autoload -U compinit", "echo \"hello $USER\"", "setopt no_beep",
      "alias ll='ls -la'",
    ],
    @[
      "greeting=\"line one", "line two\"", "print -r -- \"$greeting\"", "typeset -i n=5"
    ],
    @[
      "local str='single", "spanning'", "zstyle ':completion:*' menu select",
      "integer x=0xAB",
    ],
    @["cont=\"a \\", "b\"", "for f in *.txt; do", "  echo $f", "done"],
    @["cat <<\"EOF\"", "  }", "EOF", "print ok"],
    @[
      "case $x {", "  a) ls ;;", "}", "{ ls } always { echo }", "for x (a b) ls",
      "if [[ a ]] {", "  ls (#i)*.txt y", "}",
    ],
    @[
      "if [[ -f x ]] { echo a } else { echo b }", "repeat 3 do echo hi; done",
      "echo { foo", "() { echo $1 } a b", "ls *((#i)a) b | wc",
      "case x in a) b;| c) d;; esac",
    ],
    @["echo ${x/(#b)(a)/y} rest", "if [[ -f x", "then", "  ls", "fi"],
    @[
      "for a b (x y) echo $a", "function foo bar { ls }", "function -T f {", "}",
      "a=(x ; y) ls", "for x", "in a b", "do ls; done",
    ],
  ]

proc fishCorpus(): seq[seq[string]] =
  ## Fish strings: double-quoted carry escapes; single-quoted are literal
  ## (no escape handling). Both must stay line-bounded.
  result = @[
    @["function greet", "    echo \"hello $argv\"", "end", "set name 'fish shell'"],
    @["set msg \"line one", "line two\"", "echo $msg", "set -l n 42"],
    @["set lit 'raw", "text'", "for i in (seq 1 3)", "    echo $i", "end"],
    @["# comment", "set x 0xFF", "string join \\n a b c", "test -f file.txt"],
  ]

proc tclCorpus(): seq[seq[string]] =
  ## Tcl double-quoted strings (the only quote form here) with escapes and
  ## multi-line continuation, plus `$var`/`${var}` references and braces.
  result = @[
    @["proc greet {name} {", "    puts \"Hello, $name\"", "}", "set x 0xFF"],
    @["set msg \"line one", "line two\"", "puts $msg", "incr count"],
    @["set s \"tab\\there\"", "set v ${some_var}", "if {$x > 0} {", "  puts yes", "}"],
    @["# a comment", "set cont \"a \\", "b\"", "foreach i {1 2 3} {puts $i}"],
  ]

proc goCorpus(): seq[seq[string]] =
  ## Go raw strings (backtick-delimited) span lines and resume through
  ## `g.state == gtLongStringLit`, so an edit to the opening backtick has to
  ## re-colour every line to the matching terminator. Also covers block
  ## comments across lines, interpreted strings with escapes (line-bounded),
  ## rune literals, and prefixed / hex-exponent numbers with `_` separators.
  result = @[
    @[
      "package main", "", "import \"fmt\"", "",
      "func main() { fmt.Println(\"hello\", 0xFF, 1_000) }",
    ],
    @[
      "package p", "var doc = `raw", "multi line", "value` + \"end\"",
      "const c = 0b1010",
    ],
    @[
      "/* block", " * comment body */", "func f() int { return 0o755 }", "",
      "// line comment",
    ],
    @[
      "package p", "var s = \"tab\\there\\x41\"", "var r = '\\u0041'",
      "for i := 0; i < 3; i++ { _ = i }", "var h = 0x1p-4",
    ],
    # Adversarial raw-string shapes: nested-looking backticks (Go does not
    # nest — the first ` closes), an empty raw string, and an opening
    # delimiter with nothing after it on its line.
    @["var a = `outer ` + \"middle\" + `still`", "var b = ``", "var c = `", "", "`"],
    # Interpreted strings are line-bounded, so a trailing backslash ends the
    # string and the next line resumes as code.
    @[
      "package p", "var s = \"trailing \\", "still code here", "var n = len(s)",
      "func g() {}",
    ],
  ]

proc vimCorpus(): seq[seq[string]] =
  ## Vim script carries heredoc bodies (`state == gtLongStringLit` plus the
  ## marker), `vim9script` and `:def` depth across lines. A `\` continuation, and
  ## in Vim9 an open bracket or an operator, keeps the line flags; otherwise they
  ## reset at each line's first token.
  result = @[
    @[
      "\" comment", "set number \" trailing", "let g:x = \"a\\tb\" . 'c''d'",
      "if exists('g:y') | finish | endif", "nnoremap <silent> <leader>w :w<CR>\"_x",
    ],
    @[
      "if 1", "  let s:t =<< trim END", "    body \"quoted\"", "    \" not a comment",
      "      END", "  END", "endif",
    ],
    @["lua << EOF", "print('x') -- c", "EOF", "let y = 1 \" c", "lua <<", "."],
    @[
      "vim9script", "# comment", "var x: list<string> = [\"a\"]  # t",
      "def F(n: number): string", "  return $\"{n}\\t{n ?? \"x\"}\\", "  ..\"b\"",
      "enddef",
    ],
    @[
      "def G()", "  # vim9 in legacy", "  echo \"s\"", "enddef", "\" legacy again",
      "let l = [", "      \\ \"a\",", "      \\ ]",
    ],
    # A trailing backslash ends the string; a heredoc whose header is broken
    # by a later word never opens.
    @[
      "echo \"trailing \\", "let x = 1", "let y =<< END junk", "\" still code",
      "%s/\"a\"/b/g", "'<,'>sort",
    ],
    @[
      "nnoremap <silent> x", "      \\ :<C-u>call F(\"a\")<CR>\"_x",
      "inoremap <expr> <C-j> \"\\<C-n>\"", "echo \"a\"", "      \\ \"b\" \" c",
      "function! F()", "      \\ abort",
    ],
    @[
      "augroup mine | au! | augroup END", "autocmd mine BufRead,BufNewFile *.vim",
      "      \\ ++once echo \"x\" \"y\"", "command! -nargs=1 Hi echo \"hi\"",
      "windo set nowrap \" c",
    ],
    @[
      "vim9script", "var l: list<dict<string>> = [", "  # c", "  {a: 'x'},", "]",
      "timer_start(10, (_) => {", "  echo 1", "})", "var t = a +", "  n", "  ->F()",
      "set cinoptions=(0", "def G<T>(x: T): T", "  return F(", "enddef", "echo 1",
    ],
    # A comment line between continued lines keeps their flags.
    @[
      "nnoremap x", "      \"\\ c", "      \\ \"ayy", "syn region S start=+\"+",
      "      \\ end=+\"+ \" c", "syn match Foo \"pat\" contained \" c", "s#a#b#g",
      "def F", "\" still legacy",
    ],
    @[
      "vim9script", "Rg foo(", "echo 1", "Tabularize /=", "e =<< END", "a", "END",
      "nnoremap y", "  # c", "  \\ \"ayy", "g:x = 1",
    ],
    # A map's command line is legacy in Vim9 and splits at `\|`; `++n` starts a
    # statement; a heredoc header may end in a comment.
    @[
      "vim9script", "nnoremap x :call F() \" c<CR>", "++n", "'b'", "  ->F()",
      "var h =<< END # c", "a", "END", "nnoremap y :w \\| echo \"x\"<CR>",
      "nnoremap s <ScriptCmd>g:r = \"a\"<CR>",
    ],
    @["set path+=** \" c", "let x =<< end", "# n", "lua << EOF \" c", "x", "EOF"],
    # A trim heredoc's marker takes the indent of the line its `\` header
    # continues.
    @[
      "  let x", "  \"\\ c", "        \\ =<< trim END", "    a", "        END", "  END",
      "echo 1",
    ],
    # A continued line where a command is expected starts one.
    @[
      "command! Foo", "      \\ if 1 |", "      \\   echo \"x\" |", "      \\ endif",
      "silent!", "      \\ call F() \" c",
    ],
  ]

proc cssCorpus(): seq[seq[string]] =
  ## CSS carries `lang.css` over lines: the block depth, the part of the
  ## statement (a selector or value going on over lines) and the open
  ## parentheses, so an edit to a `{`, `;` or `:` has to re-color the lines
  ## below. Also covers block comments over lines, `url()`, lines with no
  ## `{`, `;` or `}` that decide on `name:` alone, the later lines whose own
  ## `{`, `;` or `}` overrides that guess, and a name and its `:` apart over
  ## lines and comments.
  result = @[
    @[
      "@media screen and (min-width: 768px) {", "  .a > b:hover,", "  .c::before {",
      "    color: var(--x, #fff) !important;", "  }", "}",
    ],
    @[
      ".grid {", "  grid-template-areas:", "    \"a b\"", "    \"c d\";",
      "  transition: opacity .3s,", "    transform 1e3ms;", "}",
    ],
    @["/* open", " * { still comment; }", " */", "a[href^=\"x\"] { b: url(a.png) }"],
    @[
      ".a {", "  margin: 0", "  a:hover", "  {", "    width: calc(100% - 2px)", "  }",
      "}",
    ],
    @["@font-face {", "  src: url(//cdn/x.woff2) format(\"woff2\");", "}", "}", "x {"],
    @["@import url(", "  foo.css);", ":root { --gap: -1.5rem; }", "h1, h2 {}"],
    @["a { content: \"a\\", "b; }\\", "c\"; color: red }", ".d {}"],
    @["a { b: 'x\\", "", "}", "c { d: 'e\\", "  f' }"],
    @[
      ".a {", "  font-family:Arial,", "    sans-serif;", "  x-el:custom-state",
      "  , b {}", "  c", "  : d;", "  -webkit-user-modify", "  :read-only;", "  e /* x",
      "  */ : f;", "}",
    ],
  ]

proc scssCorpus(): seq[seq[string]] =
  ## SCSS adds `//` comments, maps over lines (the open parentheses of a
  ## value), interpolations whose cut names carry `lang.css.nameKind`, and
  ## at-rules with blocks.
  result = @[
    @[
      "$m: (", "  small: 576px, // c", "  'medium': 768px,", ");",
      "@include respond(md) { width: 1px; }",
    ],
    @[
      ".btn {", "  &-#{$size}-lg:hover { margin-#{$side}: 0; }", "  .col-#{$i}",
      "  { a: b }", "}",
    ],
    @[
      "@mixin m($a, $b: 10px) {", "  @if $a == up and $b != null {", "    @content;",
      "  } @else if not $a {", "  }", "}",
    ],
    @["// { open", "%base { b: url(//x/a.png); }", ".a { @extend %base; }", "#{"],
    @["@each $n in $list {", "  .i-#{$n} { c: \"#{$n}\"; }", "}", "/* a", "b */"],
    @[".a {", "  b: 'x\\", "  #{$y}'; c: #{", "}", ".c:hover { d: e }"],
  ]

proc cssInJsCorpus(): seq[seq[string]] =
  ## Templates read as CSS carry `lang.css` and `cssOuter` over lines, also
  ## into interpolations and nested `css` templates. Its own corpus, so the
  ## random edits of the corpora before it stay as they were.
  result = @[
    @[
      "const B = styled.button.attrs((p) => ({", "  type: 'x',", "}))`",
      "  color: ${(p) => p.c};", "  &:hover, ${Icon} {", "    margin: 0 /* a",
      "    b */ 2px;", "  }", "  ${(p) => p.on && css`", "    content: \"\\`\";",
      "    // c", "  `}", "`;",
    ],
    @[
      "const k = keyframes`", "  from { opacity: 0 }", "  to {", "`;",
      "const s = `a ${css`b: c`} d`;", "css`a: url(${base}/x.png);`",
    ],
    @[
      "const C = styled.div`", "  font-family: '${f}', sans-serif;",
      "  margin-${side}: 0; --${n}: 1px;", "  ${prefix}-icon, .a-${b}:hover {",
      "    /* ${x} */ // ${y} z", "    content: \"${(p) => p.on ? '}' : `${q}`}\";",
      "  }", "  ${media.tablet}", "  width: ${w}px;", "`;",
    ],
    @[
      "const D = styled.div.attrs(() => ({ s: css`a: b` }))`", "  color /* x",
      "  q ${y} z */ : red;", "  /* a", "  ${f(", "  )} */ ${p}-icon { a: b; }", "  a",
      "  ${b}: c;", "`;",
    ],
  ]

proc cssInTsCorpus(): seq[seq[string]] =
  ## The tag's type arguments may span lines before its CSS template.
  result = @[
    @[
      "const A = styled(Button)<{", "  on: boolean;", "  n: Array<number>;", "}>`",
      "  padding: ${(p) => p.n}px;", "  a:hover { b: c }", "`;", "const n = css < 3;",
    ]
  ]

proc luaCorpus(): seq[seq[string]] =
  ## Lua long brackets are the interesting part: `[[ ]]` strings and
  ## `--[==[ ]==]` comments span lines and resume through
  ## `lang.lua.longBracketLevel`, so an edit to the opening delimiter has to
  ## re-colour every line to the matching terminator. Also covers quoted
  ## strings with escapes, `::labels::`, hex/exponent numbers
  ## and the `#` length operator. A quoted string goes on to the next line
  ## after a trailing `\` or `\z` (`lang.lua.stringQuote`, `carry`), and
  ## a Luau interpolated string nests code in `{ }` (`lang.lua.interpolation`)
  ## that may span lines.
  result = @[
    @[
      "local s = \"one \\", "end two\"", "local z = 'a\\z", "   end b'",
      "local w = 'a\\z", "", "  end b'", "if s then print(s) end",
    ],
    @[
      "local m = `for {x} and {t[{1}]} do`", "local n = `a {f(\"}\")} b`",
      "local u = `open {y", "end", "} z`", "local v = `a {", "  f(x)", "} b`",
      "local e = `a\\`b {c}`",
    ],
    @[
      "local function greet(name)", "  print(\"Hello, \" .. name)", "end",
      "greet('world')",
    ],
    @[
      "local doc = [[", "multi line", "long string]]", "local n = #doc",
      "print(n, 0xFF, 1e-3)",
    ],
    @[
      "--[==[ a long", "comment body ]] not the end", "]==]", "local t = {1, 2, 3}",
      "for i, v in ipairs(t) do print(i, v) end",
    ],
    @[
      "-- a line comment", "local s = \"tab\\there\\65\"", "::top::",
      "if x ~= nil then goto top end", "local h = 0x1p-4",
    ],
    # Adversarial long-bracket shapes: a `]]` that does not terminate a
    # levelled bracket, an empty long comment, an opening delimiter with
    # nothing after it on its line, and a nested-looking `[[` (Lua does not
    # nest — the first matching close wins).
    @[
      "local a = [=[ ]] still inside", "]] and still", "]=]", "local b = --[[]] 1",
      "local c = [[", "", "]]",
    ],
    # Quoted strings are line-bounded, so a trailing backslash ends the string
    # and the next line resumes as code. The `#!` shebang and a bare `#`
    # length operator share a first byte and must not be confused by an edit.
    @[
      "#!/usr/bin/lua", "local s = \"trailing \\", "still code here", "local n = #s",
      "return n",
    ],
  ]

proc commitEditMsgCorpus(): seq[seq[string]] =
  ## COMMIT_EDITMSG snippets exercising the per-file `commit.subjectSeen`
  ## flag and the mid-line Conventional Commits / trailer sub-token machines.
  ## `subjectSeen` only flips on the first non-comment, non-empty line, so
  ## edits that swap a subject line for a comment (or vice versa) must
  ## reparse the whole rest of the message — the class of divergence this
  ## fuzz targets. Snippets cover: full conventional (scope + bang), body +
  ## trailers, comment/status-marker prelude before the subject, comments and
  ## empty lines only (subject never appears), non-conventional plain
  ## subject, and subject immediately followed by a trailer.
  result = @[
    @[
      "feat(auth)!: rework login flow", "",
      "BREAKING CHANGE: sessions are now stateless.",
      "Signed-off-by: Dev <dev@example.com>",
    ],
    @[
      "fix(parser): handle empty input", "",
      "Previously crashed on an empty file; now returns Ok(None).", "Refs: #123",
      "Reviewed-by: Alice <alice@example.com>",
    ],
    @[
      "# Please enter the commit message for your changes.", "#", "# On branch develop",
      "# Changes to be committed:", "#\tmodified:   src/main.nim", "#",
      "docs: update readme",
    ],
    @[
      "#",
      "# Please enter the commit message. Lines starting with '#' will be ignored.",
      "#", "# On branch main", "# Untracked files:", "#\tnotes.txt",
    ],
    @[
      "Fix the offset regression", "",
      "The previous version dropped chars past the newline.",
      "Signed-off-by: Bob <bob@example.com>",
    ],
    @["chore: bump version", "Signed-off-by: Bot <bot@example.com>"],
  ]

# Random edits

const PrintableAscii =
  " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`" &
  "abcdefghijklmnopqrstuvwxyz{|}~"

proc randomChar(rng: var Rand): string =
  $PrintableAscii[rng.rand(PrintableAscii.high)]

proc randomLineFromCorpus(corpus: seq[seq[string]], rng: var Rand): string =
  let snippet = corpus[rng.rand(corpus.high)]
  snippet[rng.rand(snippet.high)]

proc pickEdit(buf: seq[string], corpus: seq[seq[string]], rng: var Rand): Edit =
  ## Pick an edit applicable to the current buffer. Retries up to a bounded
  ## number of times if the dice roll lands on a noop combination (e.g.
  ## DeleteChar on an empty line); falls back to InsertChar as a guaranteed
  ## productive edit.
  ##
  ## Char edit columns are RUNE positions, not byte positions: byte-positioned
  ## edits could split a multibyte sequence, and the fuzz compares the
  ## incremental and full parses of well-formed text only.
  ## For pure-ASCII lines `runeLen == len`, so existing seeds reproduce
  ## identically.
  for _ in 0 .. 9:
    let kind = EditKind(rng.rand(int(EditKind.high)))
    case kind
    of ekInsertChar:
      if buf.len == 0:
        continue
      let row = rng.rand(buf.high)
      let col = rng.rand(buf[row].runeLen + 1) # inclusive end (append allowed)
      return Edit(kind: ekInsertChar, row: row, col: col, text: randomChar(rng))
    of ekDeleteChar:
      if buf.len == 0:
        continue
      let row = rng.rand(buf.high)
      if buf[row].len == 0:
        continue
      let col = rng.rand(buf[row].runeLen - 1)
      return Edit(kind: ekDeleteChar, row: row, col: col)
    of ekReplaceLine:
      if buf.len == 0:
        continue
      let row = rng.rand(buf.high)
      return Edit(
        kind: ekReplaceLine, row: row, col: 0, text: randomLineFromCorpus(corpus, rng)
      )
    of ekInsertLine:
      let row =
        if buf.len == 0:
          0
        else:
          rng.rand(buf.len) # inclusive end (append allowed)
      return Edit(
        kind: ekInsertLine, row: row, col: 0, text: randomLineFromCorpus(corpus, rng)
      )
    of ekDeleteLine:
      if buf.len <= 1:
        # Never empty the buffer entirely; the highlighter contract on a
        # zero-line buffer is not what this test targets.
        continue
      let row = rng.rand(buf.high)
      return Edit(kind: ekDeleteLine, row: row, col: 0)

  # Fallback: a guaranteed productive insert at (0, 0).
  if buf.len == 0:
    return Edit(kind: ekInsertLine, row: 0, col: 0, text: randomChar(rng))
  Edit(kind: ekInsertChar, row: 0, col: 0, text: randomChar(rng))

proc applyEdit(buf: var seq[string], e: Edit): int =
  ## Apply the edit in place. Returns the row edited, for `reparseAndDraw`.
  ## Char edit columns are rune positions (see `pickEdit`); they are converted
  ## to byte offsets here so multibyte sequences are never split.
  case e.kind
  of ekInsertChar:
    let line = buf[e.row]
    let byteCol =
      if e.col >= line.runeLen:
        line.len # append
      else:
        line.runeOffset(e.col)
    # substr is bounds-safe for the suffix (byteCol may equal line.len for append).
    buf[e.row] = line.substr(0, byteCol - 1) & e.text & line.substr(byteCol)
    e.row
  of ekDeleteChar:
    let line = buf[e.row]
    let byteCol = line.runeOffset(e.col)
    let runeSize = line.runeLenAt(byteCol)
    buf[e.row] = line.substr(0, byteCol - 1) & line.substr(byteCol + runeSize)
    e.row
  of ekReplaceLine:
    buf[e.row] = e.text
    e.row
  of ekInsertLine:
    buf.insert(e.text, e.row)
    e.row
  of ekDeleteLine:
    buf.delete(e.row)
    # The deletion is observed at the same row index in the now-shorter
    # buffer; clamp to a valid index for downstream consumers.
    min(e.row, max(0, buf.len - 1))

# Comparison

proc fullHighlight(buf: seq[string], lang: SourceLanguage): Highlight =
  initHighlight(buf, @[], lang)

proc rowDivergence(a, b: Highlight, row: int, line: string, blanks = false): int =
  ## The first column of `row` where `a` and `b` color `line` differently, or
  ## -1. Whitespace counts only with `blanks`. Looks the row up once, not once
  ## per character.
  let
    aColors = a.rowColors(row)
    bColors = b.rowColors(row)
  var
    aWalk, bWalk = SegmentWalk()
    col = 0
  for rune in line.runes:
    if blanks or rune notin [Rune(' '), Rune('\t')]:
      if a.getColorPair(aColors, col, aColors.segmentIndex(aWalk, col)) !=
          b.getColorPair(bColors, col, bColors.segmentIndex(bWalk, col)):
        return col
    inc col
  -1

proc firstDivergence(
    buf: seq[string], incr, full: Highlight
): tuple[ok: bool, row, col: int] =
  ## Compare colors at every non-whitespace position. Whitespace positions
  ## are skipped because tokenizers legitimately differ on which adjacent
  ## token absorbs surrounding spaces (e.g. whether `  await` carries the
  ## leading two spaces in the whitespace segment or the keyword segment);
  ## those boundary choices have no visible effect to the user.
  ##
  ## Columns are RUNE positions: ColorSegment columns count one per rune, so
  ## iterating bytes would misalign on multibyte lines (a divergence at a
  ## multibyte column could be masked by a space at the same BYTE index, and
  ## the whitespace exemption would miss spaces whose byte index holds a
  ## UTF-8 continuation byte).
  for row in 0 ..< buf.len:
    let col = rowDivergence(incr, full, row, buf[row])
    if col >= 0:
      return (false, row, col)
  (true, -1, -1)

# Diagnostics

proc editToString(e: Edit): string =
  case e.kind
  of ekInsertChar:
    &"InsertChar  row={e.row} col={e.col} text={e.text.escape}"
  of ekDeleteChar:
    &"DeleteChar  row={e.row} col={e.col}"
  of ekReplaceLine:
    &"ReplaceLine row={e.row} text={e.text.escape}"
  of ekInsertLine:
    &"InsertLine  row={e.row} text={e.text.escape}"
  of ekDeleteLine:
    &"DeleteLine  row={e.row}"

proc dumpFailure(
    lang: SourceLanguage,
    seed, iter: int,
    history: seq[Edit],
    buf: seq[string],
    divRow, divCol: int,
    incr, full: Highlight,
) =
  let header = "=== INCREMENTAL HIGHLIGHT MISMATCH ==="
  echo header
  echo &"Language:    {lang}"
  echo &"Seed:        {seed}"
  echo &"Iteration:   {iter}"
  echo &"Reproduce:   MOE_FUZZ_HIGHLIGHT_SEED={seed} MOE_FUZZ_HIGHLIGHT_ITERS=1"
  echo &"Edits ({history.len}):"
  for i, e in history:
    echo &"  [{i}] {editToString(e)}"
  echo &"First divergence: row={divRow} col={divCol}"
  echo &"  Incremental color: {incr.getColorPair(divRow, divCol)}"
  echo &"  Full reparse:      {full.getColorPair(divRow, divCol)}"
  echo &"Buffer ({buf.len} lines):"
  for i, line in buf:
    echo &"  {i:>3}: {line}"
  echo '='.repeat(header.len)

  # Best-effort artifact dump for post-mortem inspection.
  try:
    let path = getTempDir() / &"moe_highlight_fuzz_{lang}_seed{seed}.txt"
    var f = open(path, fmWrite)
    defer:
      f.close()
    f.writeLine(&"# Language: {lang}")
    f.writeLine(&"# Seed: {seed}  Iteration: {iter}")
    f.writeLine(&"# Edits:")
    for i, e in history:
      f.writeLine(&"#   [{i}] {editToString(e)}")
    f.writeLine(&"# Divergence at row={divRow} col={divCol}")
    f.writeLine(&"# Incremental: {incr.getColorPair(divRow, divCol)}")
    f.writeLine(&"# Full:        {full.getColorPair(divRow, divCol)}")
    f.writeLine("")
    for line in buf:
      f.writeLine(line)
    echo &"Artifact:    {path}"
  except IOError, OSError:
    discard # diagnostic dump is best-effort; failure here must not mask the test failure

# Test driver

proc runFuzz(
    lang: SourceLanguage, corpus: seq[seq[string]], iters, baseSeed: int
): bool =
  ## Returns true on success, false on first detected divergence (after dumping
  ## diagnostics). The caller asserts on the boolean so the unittest harness
  ## reports a single failure with a useful trailing log.
  for it in 0 ..< iters:
    let seed = baseSeed + it
    var rng = initRand(seed.int64 + 1) # +1 because initRand(0) is invalid
    var buf = corpus[rng.rand(corpus.high)]

    # Build initial incremental cache from a clean slate.
    let (segs0, states0) =
      initHighlightIncremental(buf, 0, buf.high, TokenizerState(), @[], lang)
    var segs = segs0
    var ih = parsedCache(states0)

    var history: seq[Edit]
    let nEdits = 5 + rng.rand(8) # 5..12 inclusive

    try:
      for _ in 0 ..< nEdits:
        let e = pickEdit(buf, corpus, rng)
        history.add e
        let changedLine = applyEdit(buf, e)

        let getLine = proc(i: int): string =
          buf[i]
        reparseAndDraw(buf.len, getLine, ih, segs, changedLine, @[], lang)

        let incr = Highlight(colorSegments: segs)
        let full = fullHighlight(buf, lang)
        let (ok, r, c) = firstDivergence(buf, incr, full)
        if not ok:
          dumpFailure(lang, seed, it, history, buf, r, c, incr, full)
          return false
    except Exception as exc:
      # Tokenizer-level crash (e.g. `doAssert false` for empty-token) or any
      # other runtime defect. Log enough context for repro and re-raise so
      # the unittest harness shows the original stack.
      echo "=== TOKENIZER CRASH ==="
      echo &"Language:  {lang}"
      echo &"Seed:      {seed}"
      echo &"Iteration: {it}"
      echo &"Reproduce: MOE_FUZZ_HIGHLIGHT_SEED={seed} MOE_FUZZ_HIGHLIGHT_ITERS=1"
      echo &"Edits ({history.len}):"
      for i, e in history:
        echo &"  [{i}] {editToString(e)}"
      echo &"Buffer ({buf.len} lines):"
      for i, line in buf:
        echo &"  {i:>3}: {line}"
      echo &"Exception: {exc.name}: {exc.msg}"
      echo "======================"
      raise
  true

# Test suite

proc largeBudgetedBuffer(lang: SourceLanguage): seq[string] =
  ## A straight-line buffer over `advanceParse`'s ChunkSize
  ## (100 lines); the fuzz corpora stay under 100 lines, so their walks
  ## never exercise the budgeted machinery (a parse over many calls, edits
  ## meanwhile). Plain lines keep the state neutral between rows.
  const Lines = 250
  result = newSeq[string](Lines)
  for i in 0 ..< Lines:
    case lang
    of SourceLanguage.langRust:
      result[i] = "let value" & $i & " = " & $i & "; // note " & $i
    of SourceLanguage.langNim:
      result[i] = "let value" & $i & " = " & $i & " # note " & $i
    of SourceLanguage.langJavaScript:
      result[i] = "let value" & $i & " = " & $i & "; // note " & $i
    of SourceLanguage.langMarkdown:
      result[i] = "paragraph " & $i & " lorem ipsum"
    of SourceLanguage.langPython:
      result[i] = "value" & $i & " = " & $i & " # note " & $i
    of SourceLanguage.langC:
      result[i] = "int value" & $i & " = " & $i & "; /* note */"
    of SourceLanguage.langYaml:
      result[i] = "key" & $i & ": value " & $i
    else:
      result[i] = "text " & $i

proc settledDivergence(
    ih: IncrementalHighlight,
    buf: seq[string],
    lang: SourceLanguage,
    segs: seq[ColorSegment],
    full: Highlight,
    rng: var Rand,
): tuple[ok: bool, row, col: int] =
  ## The first cell of the settled rows that draws wrong, also for a draw that
  ## starts at any one of them, as a window does.
  let
    drawn = Highlight(colorSegments: segs)
    settled = min(ih.settled, buf.len)
  template compare(shown: Highlight, first, last: int) =
    for row in first .. last:
      let col = rowDivergence(shown, full, row, buf[row], blanks = true)
      if col >= 0:
        return (false, row, col)

  compare(drawn, 0, settled - 1)
  if settled > 0:
    let run = ih.colorRun(
      rng.rand(settled - 1),
      buf.len,
      settled,
      proc(text: var CappedText, row: int) =
        text.addLine(buf[row], 0),
      @[],
      lang,
    )
    # Past the settled rows too.
    compare(run.colors, run.firstRow, run.lastRow)
  (true, 0, 0)

proc runFuzzBudgeted(
    lang: SourceLanguage, corpus: seq[seq[string]], iters, baseSeed: int
): bool =
  ## Like `runFuzz`, but drives the budgeted path: a random per-call budget
  ## and one to three edits between the parses, which may start from a load
  ## not done yet. A third of the iterations use a buffer larger than one
  ## chunk, so the parse spans multiple calls. After each round it is either
  ## left there (the next edits come meanwhile) or drained; what a draw shows
  ## must match a full reparse, of the settled rows while lines are left and of
  ## every row once there are none.
  const Budgets = [1, 2, 7, 37, 0]
  for it in 0 ..< iters:
    let seed = baseSeed + it
    var rng = initRand(seed.int64 + 1) # +1 because initRand(0) is invalid
    var buf =
      if rng.rand(2) == 0:
        largeBudgetedBuffer(lang)
      else:
        corpus[rng.rand(corpus.high)]

    let (segs0, states0) =
      initHighlightIncremental(buf, 0, buf.high, TokenizerState(), @[], lang)
    var segs = segs0
    let loaded =
      if rng.rand(2) == 0:
        rng.rand(buf.len)
      else:
        buf.len
    var ih = initIncrementalHighlight(
      hbBuiltin, TokenizerState(), states0.toOpenArray(0, loaded - 1), buf.len
    )
    # A load stops only where a parse does, at an exact state.
    while ih.settled > 0 and ih.settled < buf.len and
        ih.lineStates[ih.settled - 1].inexact:
      dec ih.settled

    var history: seq[Edit]
    var callLog: seq[string]
    let nEdits = 5 + rng.rand(8) # 5..12 inclusive

    try:
      for ei in 0 ..< nEdits:
        for _ in 0 .. rng.rand(2):
          let e = pickEdit(buf, corpus, rng)
          history.add e
          ih.noteWrite(e.row .. e.row, buf.len)
          discard applyEdit(buf, e)
          callLog.add &"[{ei}] {editToString(e)} settled={ih.settled} reuse={ih.reuse}"

        let getLine = proc(i: int): string =
          buf[i]
        let budget = Budgets[rng.rand(Budgets.high)]
        proc parseAndDraw(): bool =
          result = ih.parseOn(buf.len, getLine, lang, budgetLines = budget)
          segs = ih.drawnSegments(buf.len, getLine, @[], lang)

        var ongoing = parseAndDraw()
        callLog.add &"[{ei}] budget={budget} settled={ih.settled} reuse={ih.reuse}"
        block:
          let full = fullHighlight(buf, lang)
          let (ok, r, c) = ih.settledDivergence(buf, lang, segs, full, rng)
          if not ok:
            for l in callLog:
              echo "  ", l
            echo &"settled={ih.settled} in flight={ongoing}"
            dumpFailure(
              lang, seed, it, history, buf, r, c, Highlight(colorSegments: segs), full
            )
            return false
        # Sometimes leave the rest for after the next edits.
        if ongoing and ei + 1 < nEdits and rng.rand(1) == 0:
          continue

        var guardCalls = 0
        while ongoing:
          inc guardCalls
          if guardCalls > 10000:
            echo "=== BUDGETED FUZZ NON-TERMINATION ==="
            echo &"Language: {lang}"
            echo &"Seed:     {seed}"
            echo &"Iteration: {it}"
            echo &"Budget:   {budget}"
            echo &"Buffer ({buf.len} lines):"
            for i, line in buf:
              echo &"  {i:>3}: {line}"
            return false
          ongoing = parseAndDraw()

        let incr = Highlight(colorSegments: segs)
        let full = fullHighlight(buf, lang)
        let (ok, r, c) = firstDivergence(buf, incr, full)
        if not ok:
          echo "=== CALL LOG ==="
          for l in callLog:
            echo "  ", l
          echo "settled=", ih.settled, " reuse=", ih.reuse
          echo "segments=", segs.len, " states=", ih.lineStates.len, " buf=", buf.len
          dumpFailure(lang, seed, it, history, buf, r, c, incr, full)
          return false
    except Exception as exc:
      # Mirror runFuzz's crash diagnostics for the budgeted path.
      echo "=== TOKENIZER CRASH (budgeted) ==="
      echo &"Language:  {lang}"
      echo &"Seed:      {seed}"
      echo &"Iteration: {it}"
      echo &"Reproduce: MOE_FUZZ_HIGHLIGHT_BUDGET_ITERS=1 MOE_FUZZ_HIGHLIGHT_SEED={seed}"
      echo &"Edits ({history.len}):"
      for i, e in history:
        echo &"  [{i}] {editToString(e)}"
      echo &"Buffer ({buf.len} lines):"
      for i, line in buf:
        echo &"  {i:>3}: {line}"
      echo &"Exception: {exc.name}: {exc.msg}"
      echo "======================"
      raise
  true

suite "Incremental Highlight Fuzz":
  const DefaultIters = 100
  let iters = parseInt(getEnv("MOE_FUZZ_HIGHLIGHT_ITERS", $DefaultIters))
  let baseSeed = parseInt(getEnv("MOE_FUZZ_HIGHLIGHT_SEED", "0"))

  test "Rust: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langRust, rustCorpus(), iters, baseSeed)

  test "Nim: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langNim, nimCorpus(), iters, baseSeed)

  test "JavaScript: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langJavaScript, javascriptCorpus(), iters, baseSeed)

  test "TypeScript: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langTypeScript, typescriptCorpus(), iters, baseSeed)

  test "JSX: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langJsx, jsxCorpus(), iters, baseSeed)

  test "TSX: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langTsx, tsxCorpus(), iters, baseSeed)

  test "JSX and TSX elements: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langJsx, jsxElementCorpus(), iters, baseSeed)
    check runFuzz(SourceLanguage.langTsx, tsxElementCorpus(), iters, baseSeed)

  test "Markdown: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langMarkdown, markdownCorpus(), iters, baseSeed)

  test "Python: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langPython, pythonCorpus(), iters, baseSeed)

  test "LaTeX: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langLatex, latexCorpus(), iters, baseSeed)

  test "Lisp: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langLisp, lispCorpus(), iters, baseSeed)

  test "Haskell: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langHaskell, haskellCorpus(), iters, baseSeed)

  test "C: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langC, cCorpus(), iters, baseSeed)

  test "C++: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langCpp, cppCorpus(), iters, baseSeed)

  test "HTML: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langHtml, htmlCorpus(), iters, baseSeed)

  test "XML: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langXml, xmlCorpus(), iters, baseSeed)

  test "Astro: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langAstro, astroCorpus(), iters, baseSeed)

  test "TOML: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langToml, tomlCorpus(), iters, baseSeed)

  test "JSON: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langJson, jsonCorpus(), iters, baseSeed)

  test "YAML: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langYaml, yamlCorpus(), iters, baseSeed)

  test "Bash: incremental output matches full reparse under random edits":
    check runFuzz(
      SourceLanguage.langBash, shellCorpus() & shellParenthesisCorpus(), iters, baseSeed
    )

  test "Zsh: incremental output matches full reparse under random edits":
    check runFuzz(
      SourceLanguage.langZsh, zshCorpus() & zshParenthesisCorpus(), iters, baseSeed
    )

  test "Fish: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langFish, fishCorpus(), iters, baseSeed)

  test "Tcl: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langTcl, tclCorpus(), iters, baseSeed)

  test "Go: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langGo, goCorpus(), iters, baseSeed)

  test "Lua: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langLua, luaCorpus(), iters, baseSeed)

  test "CSS: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langCss, cssCorpus(), iters, baseSeed)

  test "SCSS: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langScss, scssCorpus(), iters, baseSeed)

  test "JavaScript with CSS templates: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langJavaScript, cssInJsCorpus(), iters, baseSeed)

  test "TypeScript with CSS templates: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langTypeScript, cssInTsCorpus(), iters, baseSeed)

  test "Vim: incremental output matches full reparse under random edits":
    check runFuzz(SourceLanguage.langVim, vimCorpus(), iters, baseSeed)

  test "CommitEditMsg: incremental output matches full reparse under random edits":
    check runFuzz(
      SourceLanguage.langCommitEditMsg, commitEditMsgCorpus(), iters, baseSeed
    )

suite "Incremental Highlight Fuzz (budgeted)":
  # The budgeted path is language-independent machinery, so a representative
  # subset of languages suffices; per-language state-capture is already
  # pinned by the unlimited suite above.
  const DefaultBudgetedIters = 25
  let budgetedIters =
    parseInt(getEnv("MOE_FUZZ_HIGHLIGHT_BUDGET_ITERS", $DefaultBudgetedIters))
  let baseSeed = parseInt(getEnv("MOE_FUZZ_HIGHLIGHT_SEED", "0"))

  test "Rust: budgeted re-parses match full reparse under random edits":
    check runFuzzBudgeted(
      SourceLanguage.langRust, rustCorpus(), budgetedIters, baseSeed
    )

  test "Nim: budgeted re-parses match full reparse under random edits":
    check runFuzzBudgeted(SourceLanguage.langNim, nimCorpus(), budgetedIters, baseSeed)

  test "JavaScript: budgeted re-parses match full reparse under random edits":
    check runFuzzBudgeted(
      SourceLanguage.langJavaScript, javascriptCorpus(), budgetedIters, baseSeed
    )

  test "Markdown: budgeted re-parses match full reparse under random edits":
    check runFuzzBudgeted(
      SourceLanguage.langMarkdown, markdownCorpus(), budgetedIters, baseSeed
    )

  test "Python: budgeted re-parses match full reparse under random edits":
    check runFuzzBudgeted(
      SourceLanguage.langPython, pythonCorpus(), budgetedIters, baseSeed
    )

  test "C: budgeted re-parses match full reparse under random edits":
    check runFuzzBudgeted(SourceLanguage.langC, cCorpus(), budgetedIters, baseSeed)

  test "YAML: budgeted re-parses match full reparse under random edits":
    check runFuzzBudgeted(
      SourceLanguage.langYaml, yamlCorpus(), budgetedIters, baseSeed
    )

  test "Vim: budgeted re-parses match full reparse under random edits":
    check runFuzzBudgeted(SourceLanguage.langVim, vimCorpus(), budgetedIters, baseSeed)

# Deterministic chunk-boundary tests
#
# The fuzz corpus buffers all stay well under 100 lines, so the random walk
# is structurally unable to reach the chunk boundaries of the incremental
# machinery: `advanceParse` re-parses in 100-line chunks with a
# tokenizer-state handoff in between, plus an early convergence check.
# Multi-line constructs spanning those boundaries are pinned here instead,
# using XML, whose CDATA sections and comments carry plain `g.state` across
# lines.

proc checkChunkEquivalence(
    buf: seq[string], incr, full: Highlight, what: string
): bool =
  let (ok, r, c) = firstDivergence(buf, incr, full)
  if not ok:
    echo &"{what}: divergence at row={r} col={c}: " &
      &"incr={incr.getColorPair(r, c)} full={full.getColorPair(r, c)}"
  ok

suite "Highlight Fuzz across undo":
  proc drawsAsWhole(buf: TextBuffer): bool =
    ## Whether the colors are those of a parse of the text from the top.
    discard buf.updateHighlight()
    var lines: seq[string]
    for i in 0 ..< buf.len:
      lines.add buf.getLine(i)
    not buf.highlightLeft and
      firstDivergence(
        lines,
        Highlight(colorSegments: buf.drawnSegments),
        fullHighlight(lines, SourceLanguage.langC),
      ).ok

  test "writes undo did not record do not leave states behind":
    const Texts = ["int a;", "/* open", "close */", "x = \"s\";", ""]
    for backend in [PieceTable, GapBuffer]:
      var failed: seq[int]
      for seed in 1 .. 150:
        var rng = initRand(seed)
        let buf = newTextBuffer("int a;\n".repeat(220), backend = backend)
        buf.language = SourceLanguage.langC
        buf.highlightNeedsUpdate = true
        discard buf.updateHighlight()
        for step in 0 ..< 25:
          let
            row = rng.rand(buf.len - 1)
            text = Texts[rng.rand(Texts.high)]
          case rng.rand(7)
          of 0, 1:
            discard buf.replaceLine(row, text)
          of 2:
            discard buf.insert(row, text)
          of 3:
            if buf.len > 2:
              discard buf.deleteLine(row)
          of 4:
            if backend == PieceTable:
              discard buf.replaceLinesNoUndo(row, 1, [text])
          of 5, 6:
            discard buf.undo()
          else:
            discard buf.redo()
          if rng.rand(2) > 0 and not buf.drawsAsWhole:
            failed.add seed
            break
        if not buf.drawsAsWhole:
          failed.add seed
      check failed.len == 0

  test "undo and redo over a write undo did not record":
    let buf = newTextBuffer("int a;\n".repeat(400), backend = PieceTable)
    buf.language = SourceLanguage.langC
    buf.highlightNeedsUpdate = true
    check buf.drawsAsWhole
    check buf.replaceLine(5, "int b;").isOk
    # Further down than one step of the parse reads from the edit.
    discard buf.replaceLinesNoUndo(250, 1, ["/* open"])
    check buf.drawsAsWhole
    check buf.undo().isOk
    check buf.getLine(250) == "int a;"
    check buf.drawsAsWhole
    check buf.redo().isOk
    check buf.getLine(250) == "/* open"
    check buf.drawsAsWhole

  test "undo of entries joined over a write undo did not record":
    let buf = newTextBuffer("int a;\n".repeat(400), backend = PieceTable)
    buf.language = SourceLanguage.langC
    buf.highlightNeedsUpdate = true
    check buf.drawsAsWhole
    let point = buf.undoJoinPoint
    check buf.replaceLine(5, "int b;").isOk
    discard buf.replaceLinesNoUndo(250, 1, ["/* open"])
    check buf.replaceLine(20, "int c;").isOk
    buf.joinUndoSince(point)
    check buf.drawsAsWhole
    check buf.undo().isOk
    check buf.getLine(250) == "int a;"
    check buf.drawsAsWhole

suite "Incremental Highlight Chunk Boundary":
  proc chunkedMatchesFull(
      buf: var seq[string], lang: SourceLanguage, editRow: int, edit, what: string
  ): bool =
    ## Re-parse after replacing `editRow` with `edit`, chunk by chunk, and
    ## compare with one full parse.
    let (segs0, states0) =
      initHighlightIncremental(buf, 0, buf.high, TokenizerState(), @[], lang)
    var segs = segs0
    var ih = parsedCache(states0)
    buf[editRow] = edit
    let lines = buf
    let getLine = proc(i: int): string =
      lines[i]
    reparseAndDraw(buf.len, getLine, ih, segs, editRow, @[], lang)
    checkChunkEquivalence(
      buf, Highlight(colorSegments: segs), fullHighlight(buf, lang), what
    )

  test "Markdown: a code block's string at a chunk end closes with its line":
    # Line 99 ends chunk 1 without its line break; the block's lexer must
    # still close the string there, as a full parse does at the `\n`.
    for (fence, line99, line100) in [
      ("```c", "s = \"a\\n", "return 1;"), ("```python", "s = 'a\\t", "return 1")
    ]:
      var buf = @["# Title", "", fence]
      while buf.len < 99:
        buf.add("x = 1")
      buf.add(line99)
      buf.add(line100)
      for i in 0 .. 20:
        buf.add("y = 2")
      buf.add("```")
      check chunkedMatchesFull(buf, SourceLanguage.langMarkdown, 1, "text", fence)

  test "Markdown: frontmatter over the chunk boundary stays frontmatter":
    var buf = @["---"]
    for i in 1 .. 120:
      buf.add(&"key{i}: value {i}")
    buf.add("---")
    buf.add("# Title")
    check chunkedMatchesFull(
      buf, SourceLanguage.langMarkdown, 2, "key2: changed", "frontmatter"
    )

  test "XML: opening a >100-line CDATA section hands state across the chunk boundary":
    # Line 2 initially holds plain markup; the edit replaces it with
    # `<![CDATA[`, so the reparse runs from the top, ends chunk 1 (lines
    # 0..99) mid-CDATA and must hand `gtCData` over to chunk 2 for lines
    # 100..150 to come out as raw data instead of markup.
    var buf = @["<?xml version=\"1.0\"?>", "<data>", "<open-me>"]
    for i in 3 .. 149:
      buf.add(&"  <item id=\"{i}\">value &amp; more</item>")
    buf.add("]]>")
    buf.add("</data>")

    let lang = SourceLanguage.langXml
    let (segs0, states0) =
      initHighlightIncremental(buf, 0, buf.high, TokenizerState(), @[], lang)
    var segs = segs0
    var ih = parsedCache(states0)

    buf[2] = "<![CDATA["
    let getLine = proc(i: int): string =
      buf[i]
    reparseAndDraw(buf.len, getLine, ih, segs, 2, @[], lang)

    check checkChunkEquivalence(
      buf, Highlight(colorSegments: segs), fullHighlight(buf, lang), "CDATA open"
    )

  test "Lua: a string carried on by `\\` or `\\z` across the chunk boundary":
    # Line 99 ends chunk 1 without its line break, so the string carried on
    # by the escape must still reach the lines after it.
    for tail in [
      @["s = \"one \\", "end two\""],
      @["s = \"one \\\r", "end two\""],
      @["s = 'a\\z", "end b'"],
      @["s = 'a\\z  ", "", "end b'"],
      @["s = 'a\\z", "", "", "end b'"],
    ]:
      var buf: seq[string]
      for i in 0 ..< 99:
        buf.add(&"local v{i} = {i}")
      buf.add(tail)
      for i in 0 .. 20:
        buf.add(&"if v{i} then print(v{i}) end")

      let lang = SourceLanguage.langLua
      let (segs0, states0) =
        initHighlightIncremental(buf, 0, buf.high, TokenizerState(), @[], lang)
      var segs = segs0
      var ih = parsedCache(states0)

      buf[2] = "local w = 2"
      let getLine = proc(i: int): string =
        buf[i]
      reparseAndDraw(buf.len, getLine, ih, segs, 2, @[], lang)

      check checkChunkEquivalence(
        buf, Highlight(colorSegments: segs), fullHighlight(buf, lang), tail[0]
      )

  test "XML: edit >100 lines below a comment opening is not skipped by convergence":
    # Regression test for the convergence guard: the MultiLineKinds rewind
    # moves the parse back to the comment opening (line 0), more than a chunk
    # above the edit. Chunk 1 (lines 0..99) re-parses identical pre-edit
    # content, so its end state matches the cache; the convergence check
    # must not break before the reparse has passed the changed line 110.
    var buf = @["<!-- comment opens"]
    for i in 1 .. 120:
      buf.add(&"   comment body line {i}")
    buf.add("-->")
    buf.add("<root attr=\"v\"/>")

    let lang = SourceLanguage.langXml
    let (segs0, states0) =
      initHighlightIncremental(buf, 0, buf.high, TokenizerState(), @[], lang)
    var segs = segs0
    var ih = parsedCache(states0)

    # Close the comment early: everything at and below line 110 changes
    # color from comment to markup — but only if the reparse reaches it.
    buf[110] = "--> <root attr=\"v\">"
    let getLine = proc(i: int): string =
      buf[i]
    reparseAndDraw(buf.len, getLine, ih, segs, 110, @[], lang)

    check checkChunkEquivalence(
      buf,
      Highlight(colorSegments: segs),
      fullHighlight(buf, lang),
      "comment early close",
    )

# Deterministic line-bounded string regression
#
# A double-quoted string opened on one line and closed on the next must be
# two line-bounded tokens, not one multi-line `gtStringLit` whose interior
# boundary state (gtNone) is wrong for resume. With the multi-line token,
# editing a line below the continuation reparses it from gtNone as code, so
# the incremental color (identifier) diverges from full reparse (stringLit).
# Reverting the `\n`/`\r` break in syntax_shell/zsh/fish/tcl fails this.

suite "Incremental Highlight Line-Bounded Strings":
  proc checkResumeEquivalence(
      lines: seq[string],
      editRow: int,
      editText: string,
      lang: SourceLanguage,
      what: string,
  ): bool =
    ## Build the incremental cache, edit one line, then assert the incremental
    ## colors match a full reparse. `editRow` is chosen >= 2 below the line
    ## that opens the multi-line construct so the reparse enters the spanned
    ## lines from their cached boundary state.
    var buf = lines
    let (segs0, states0) =
      initHighlightIncremental(buf, 0, buf.high, TokenizerState(), @[], lang)
    var segs = segs0
    var ih = parsedCache(states0)

    buf[editRow] = editText
    let getLine = proc(i: int): string =
      buf[i]
    reparseAndDraw(buf.len, getLine, ih, segs, editRow, @[], lang)

    checkChunkEquivalence(
      buf, Highlight(colorSegments: segs), fullHighlight(buf, lang), what
    )

  const MultiLineString =
    @["echo \"first part", "second part\"", "ls -la", "pwd", "echo done"]

  # A string whose last content is an escape sequence ending exactly at EOL
  # (`"a \6`). The escape parks gtStringLit with pos on the newline; the next
  # resume must not emit an empty token (it used to trip the empty-token
  # assert in full and incremental parse alike). The string is line-bounded,
  # so the lines below resume as code.
  const EscapeBeforeEol = @["x=\"a \\6", "more\"", "ls -la", "pwd", "echo done"]

  test "Bash: editing below a two-line string resumes line-bounded":
    check checkResumeEquivalence(MultiLineString, 3, "cd /tmp", langBash, "bash")

  test "Zsh: editing below a two-line string resumes line-bounded":
    check checkResumeEquivalence(MultiLineString, 3, "cd /tmp", langZsh, "zsh")

  test "Fish: editing below a two-line string resumes line-bounded":
    check checkResumeEquivalence(MultiLineString, 3, "cd /tmp", langFish, "fish")

  test "Tcl: editing below a two-line string resumes line-bounded":
    check checkResumeEquivalence(MultiLineString, 3, "cd /tmp", langTcl, "tcl")

  test "Bash: escape ending at EOL does not emit an empty token":
    check checkResumeEquivalence(EscapeBeforeEol, 3, "cd /tmp", langBash, "bash esc")

  test "Zsh: escape ending at EOL does not emit an empty token":
    check checkResumeEquivalence(EscapeBeforeEol, 3, "cd /tmp", langZsh, "zsh esc")

  test "Fish: escape ending at EOL does not emit an empty token":
    check checkResumeEquivalence(EscapeBeforeEol, 3, "cd /tmp", langFish, "fish esc")

  test "Tcl: escape ending at EOL does not emit an empty token":
    check checkResumeEquivalence(EscapeBeforeEol, 3, "cd /tmp", langTcl, "tcl esc")

  test "Go: editing below a multi-line raw string resumes inside it":
    let buf = @["var doc = `", "line one", "line two", "line three`", "var _ = doc"]
    check checkResumeEquivalence(buf, 2, "edited line", langGo, "go raw string")

  test "Go: editing below a multi-line block comment resumes inside it":
    let buf = @["/* opens", "still body", "more body", "still body */", "var x = 1"]
    check checkResumeEquivalence(buf, 2, "edited line", langGo, "go block comment")

  test "Go: escape ending at EOL does not emit an empty token":
    let buf = @["var s = \"a \\", "more\"", "var n = len(s)", "var _ = n", "var _ = s"]
    check checkResumeEquivalence(buf, 3, "var y = 1", langGo, "go esc")

  test "JavaScript: a template's line continuation ends its token at the line":
    # The line the continuation runs onto must resume inside the inner
    # template, not in the one around it. Lexed from the state cached for
    # each line, the lines must read as in one whole parse.
    let cases = @[
      (
        @["const A = styled.div`", "  content: \"${`a\\", "b`}\";", "`;", "x"],
        "css string",
      ),
      (@["const A = styled.div`", "  color: ${`a\\", "b`};", "`;", "x"], "css code"),
      (@["const s = `p ${`a\\", "b`} q`;", "const t = 1;", "x"], "plain"),
      (@["const s = `a\\", "b`;", "const t = 1;", "x"], "alone"),
      (@["const A = styled.div`", "  color: ${/* a", "b */ c};", "`;", "x"], "comment"),
    ]
    for (buf, what) in cases:
      let
        full = fullHighlight(buf, langJavaScript)
        (_, states) = initHighlightIncremental(
          buf, 0, buf.high, TokenizerState(), @[], langJavaScript
        )
      for row in 1 .. buf.high:
        let (segs, _) = initHighlightIncremental(
          buf, row, buf.high, states[row - 1], @[], langJavaScript
        )
        for r in row .. buf.high:
          for c in 0 ..< buf[r].len:
            check Highlight(colorSegments: segs).getColorPair(r, c) ==
              full.getColorPair(r, c)

  test "Lua: editing inside a levelled long comment keeps the bracket level":
    # The reparse enters line 3 from its cached boundary state, which must
    # still carry `longBracketLevel == 2` — otherwise the `]]` on line 2 is
    # mistaken for the terminator and everything below is re-coloured as code.
    let buf =
      @["--[==[ open", "a ]] not the end", "b ]] still not", "]==]", "local x = 1"]
    check checkResumeEquivalence(buf, 2, "c ]=] nor this", langLua, "lua long comment")

  test "Lua: editing below a multi-line long string resumes inside it":
    let buf = @["local doc = [[", "line one", "line two", "line three]]", "print(doc)"]
    check checkResumeEquivalence(buf, 2, "edited line", langLua, "lua long string")

  test "Lua: escape ending at EOL does not emit an empty token":
    let buf = @["local s = \"a \\", "more\"", "local n = #s", "print(n)", "return s"]
    check checkResumeEquivalence(buf, 3, "print(1)", langLua, "lua esc")

  test "Vim: editing inside a heredoc body keeps the marker":
    let buf = @["let x =<< END", "a", "b", "c", "END", "\" comment"]
    check checkResumeEquivalence(buf, 3, "edited", langVim, "vim heredoc")

  test "Vim: a trim heredoc on a continuation line keeps the :let line's indent":
    let buf = @[
      "    let x", "          \\ =<< trim END", "      a", "      b", "    END",
      "echo \"x\"",
    ]
    check checkResumeEquivalence(buf, 3, "      c", langVim, "vim trim heredoc")

  test "Vim: editing below vim9script keeps Vim9 comments":
    let buf = @["vim9script", "# a", "# b", "\"s\"->len()", "# c"]
    check checkResumeEquivalence(buf, 3, "# edited", langVim, "vim9script")

  test "Vim: escape ending at EOL does not emit an empty token":
    let buf = @["echo \"a \\", "more\"", "let n = 1", "\" c", "echo n"]
    check checkResumeEquivalence(buf, 3, "let y = 1", langVim, "vim esc")

  test "Tcl: an unclosed ${ brace reference is line-bounded":
    # `${some_var` (no closing brace) must not swallow the newline into one
    # gtSpecialVar token; the lines below resume as code, not variable.
    let buf = @["set v ${some_var", "set cont value", "puts hi", "incr n", "exit"]
    check checkResumeEquivalence(buf, 3, "set n 0", langTcl, "tcl brace")

# Monotonic-advance guard (tokenizer.nim getNextToken)
#
# A non-EOF token must make progress: consume input (`pos` advances) or, for
# YAML's zero-consume document/scalar transitions, change `state`. The guard
# forces gtEof when it does neither, so the consumer loops cannot spin under
# `-d:danger`, where the per-tokenizer empty-token `assert` is compiled out.
# These pin both halves: the guard must NOT fire on legitimate state-only
# progress, and progress must be monotonic so the loop always terminates.

proc tokenizesMonotonically(lang: SourceLanguage, src: string, maxSteps: int): bool =
  ## Drive getNextToken to gtEof, checking forward progress at every step
  ## (`pos` advanced or `state` changed). Returns whether it terminated within
  ## `maxSteps`; a guard regression fails this finite bound instead of hanging.
  var g: GeneralTokenizer
  g.initGeneralTokenizer(src)
  for _ in 0 ..< maxSteps:
    let
      prevPos = g.pos
      prevState = g.state
    g.getNextToken(lang)
    if g.kind == gtEof:
      return true
    check (g.pos > prevPos or g.state != prevState)
  false

suite "Monotonic-advance guard":
  test "YAML zero-consume advances by state change, not pos (guard does not fire)":
    # The document-start arm emits gtNone with length 0 and flips gtEof->gtOther
    # (syntax_yaml.nim). The guard must let it through on the state change; a
    # length-only guard would force gtEof here and drop the rest of the line.
    var g: GeneralTokenizer
    g.initGeneralTokenizer("key: value")
    g.getNextToken(langYaml)
    check g.kind == gtNone # not gtEof: the guard did not fire
    check g.length == 0 # zero-consume
    check g.state == gtOther # progress came from the state flip
    # The next call now advances `pos` and parses the key.
    let before = g.pos
    g.getNextToken(langYaml)
    check g.pos > before

  test "every tokenizer makes monotonic progress over the corpus (terminates)":
    let corpora: seq[(SourceLanguage, seq[seq[string]])] = @[
      (SourceLanguage.langYaml, yamlCorpus()),
      (SourceLanguage.langRust, rustCorpus()),
      (SourceLanguage.langNim, nimCorpus()),
      (SourceLanguage.langJavaScript, javascriptCorpus()),
      (SourceLanguage.langTypeScript, typescriptCorpus()),
      (SourceLanguage.langJsx, jsxCorpus()),
      (SourceLanguage.langTsx, tsxCorpus()),
      (SourceLanguage.langMarkdown, markdownCorpus()),
      (SourceLanguage.langPython, pythonCorpus()),
      (SourceLanguage.langLatex, latexCorpus()),
      (SourceLanguage.langLisp, lispCorpus()),
      (SourceLanguage.langC, cCorpus()),
      (SourceLanguage.langCpp, cppCorpus()),
      (SourceLanguage.langHtml, htmlCorpus()),
      (SourceLanguage.langXml, xmlCorpus()),
      (SourceLanguage.langAstro, astroCorpus()),
      (SourceLanguage.langBash, shellCorpus()),
      (SourceLanguage.langZsh, zshCorpus()),
      (SourceLanguage.langFish, fishCorpus()),
      (SourceLanguage.langTcl, tclCorpus()),
      (SourceLanguage.langLua, luaCorpus()),
      (SourceLanguage.langGo, goCorpus()),
      (SourceLanguage.langVim, vimCorpus()),
      (SourceLanguage.langJsx, jsxElementCorpus()),
      (SourceLanguage.langTsx, tsxElementCorpus()),
    ]
    for (lang, corpus) in corpora:
      for buf in corpus:
        let src = buf.join("\n")
        # `2 * len` headroom for the few zero-consume steps; a true infinite
        # loop blows any finite bound.
        check tokenizesMonotonically(lang, src, 2 * src.len + 64)

# Line locality
#
# The incremental highlighter resumes from the state entering a line and
# re-parses only from an edit on, and a chunk ends after any line, so what a
# line holds must follow from the lines up to it: a lexer must not read past a
# line's break (a lookahead). Checked by cutting each buffer after each line:
# the lines up to the cut color as in one full parse, and resuming from the
# state the cut leaves colors the rest as it too.

const LocalitySnippets = [
  "\\", "\\\n", "\"", "'", "`", "<<EOF", "<<E\\\nOF", "\n", "{", "}", "[[", "]]", "--",
  "#", "/*", "*/", "|", ": ", "  ", "EOF\n", "```\n", "---\n", "<!--", "-->", "\"\"\"",
  "${", "$(", ")",
]

const MarkdownLocalitySnippets =
  @LocalitySnippets &
  @["$$", "$", "\\$", "$$\n", "- "]
    ## Markdown's math tokens return early; text after a closing `$` must not
    ## read as a line start.

proc localityCorpora(): seq[(SourceLanguage, seq[seq[string]])] =
  @[
    (SourceLanguage.langJson, jsonCorpus()),
    (SourceLanguage.langJsonc, jsonCorpus()),
    (SourceLanguage.langHaskell, haskellCorpus()),
    (SourceLanguage.langYaml, yamlCorpus()),
    (SourceLanguage.langRust, rustCorpus()),
    (SourceLanguage.langNim, nimCorpus()),
    (SourceLanguage.langJavaScript, javascriptCorpus()),
    (SourceLanguage.langTypeScript, typescriptCorpus()),
    (SourceLanguage.langJsx, jsxCorpus()),
    (SourceLanguage.langTsx, tsxCorpus()),
    (SourceLanguage.langMarkdown, markdownCorpus()),
    (SourceLanguage.langPython, pythonCorpus()),
    (SourceLanguage.langLatex, latexCorpus()),
    (SourceLanguage.langLisp, lispCorpus()),
    (SourceLanguage.langC, cCorpus()),
    (SourceLanguage.langCpp, cppCorpus()),
    (SourceLanguage.langHtml, htmlCorpus()),
    (SourceLanguage.langXml, xmlCorpus()),
    (SourceLanguage.langBash, shellCorpus()),
    (SourceLanguage.langZsh, zshCorpus()),
    (SourceLanguage.langFish, fishCorpus()),
    (SourceLanguage.langTcl, tclCorpus()),
    (SourceLanguage.langLua, luaCorpus()),
    (SourceLanguage.langGo, goCorpus()),
    (SourceLanguage.langVim, vimCorpus()),
    (SourceLanguage.langCss, cssCorpus()),
    (SourceLanguage.langScss, scssCorpus()),
    (SourceLanguage.langJavaScript, cssInJsCorpus()),
    (SourceLanguage.langTypeScript, cssInTsCorpus()),
    (SourceLanguage.langJsx, jsxElementCorpus()),
    (SourceLanguage.langTsx, tsxElementCorpus()),
    (SourceLanguage.langToml, tomlCorpus()),
    (SourceLanguage.langAstro, astroCorpus()),
    (SourceLanguage.langHaskell, haskellCorpus()),
    (SourceLanguage.langJson, jsonCorpus()),
    (SourceLanguage.langCommitEditMsg, commitEditMsgCorpus()),
    # Last, as a corpus moves the mutants of those after it.
    (SourceLanguage.langBash, shellParenthesisCorpus()),
    (SourceLanguage.langZsh, zshParenthesisCorpus()),
  ]

proc localityMutants(
    rng: var Rand, buf: seq[string], count: int, snippets: openArray[string]
): seq[seq[string]] =
  ## `buf` and `count` copies with a few snippets inserted or bytes deleted.
  result.add buf
  for _ in 0 ..< count:
    var src = buf.join("\n")
    for _ in 0 .. rng.rand(2):
      let at = rng.rand(src.len)
      if rng.rand(3) == 0 and src.len > 0:
        src.delete(min(at, src.high) .. min(at, src.high))
      else:
        src.insert(snippets[rng.rand(snippets.high)], at)
    result.add src.split('\n')

proc localityViolation(lang: SourceLanguage, buf: seq[string]): string =
  ## The first cut that colors differently from one full parse; "" when none.
  let (fullSegs, _) =
    initHighlightIncremental(buf, 0, buf.high, TokenizerState(), @[], lang)
  let full = Highlight(colorSegments: fullSegs)
  for n in 0 ..< buf.high:
    let (headSegs, headStates) =
      initHighlightIncremental(buf[0 .. n], 0, n, TokenizerState(), @[], lang)
    let (restSegs, _) =
      initHighlightIncremental(buf, n + 1, buf.high, headStates[n], @[], lang)
    let (ok, r, c) =
      firstDivergence(buf, Highlight(colorSegments: headSegs & restSegs), full)
    if not ok:
      return &"row {r} col {c} when cut after row {n}"

suite "Line locality":
  test "a buffer cut after any line colors as one full parse":
    var rng = initRand(0x10CA1)
    for (lang, corpus) in localityCorpora():
      for buf in corpus:
        let snippets =
          if lang == SourceLanguage.langMarkdown:
            MarkdownLocalitySnippets
          else:
            @LocalitySnippets
        for mutant in localityMutants(rng, buf, 20, snippets):
          let v = localityViolation(lang, mutant)
          if v.len > 0:
            echo &"{lang}: {v}\n" & mutant.join("\n")
          check v.len == 0

  test "a run from any line to any line colors as one full parse":
    # As a draw makes them: from the states the parse keeps, wherever the
    # window starts and the run ends.
    var rng = initRand(0x10CA1)
    for (lang, corpus) in localityCorpora():
      for _ in 0 ..< 6:
        var buf: seq[string]
        while buf.len < 250:
          let part = corpus[rng.rand(corpus.high)]
          buf.add localityMutants(rng, part, 1, @LocalitySnippets)[1]
        let
          (fullSegs, _) =
            initHighlightIncremental(buf, 0, buf.high, TokenizerState(), @[], lang)
          full = Highlight(colorSegments: fullSegs)
          ih = parsedCache(buf, lang)
        for _ in 0 ..< 60:
          let
            first = rng.rand(buf.high)
            count = min(buf.len, first + 1 + rng.rand(ColorRunRows))
            run = ih.colorRun(
              first,
              count,
              buf.len,
              proc(text: var CappedText, row: int) =
                text.addLine(buf[row], 0),
              @[],
              lang,
            )
          var bad = -1
          for row in run.firstRow .. run.lastRow:
            if rowDivergence(run.colors, full, row, buf[row]) >= 0:
              bad = row
              break
          if bad >= 0:
            echo &"{lang}: row {bad} of a run {run.firstRow} .. {run.lastRow}\n" &
              buf[max(0, bad - 5) .. bad].join("\n")
          check bad < 0

  test "Markdown: text after closing math is not a line start":
    for buf in [
      @["$$", "x", "$$- item", "end"],
      @["$$", "x", "$$# not heading", "end"],
      @["text $a \\$ b", "c$# x", "end"],
    ]:
      check localityViolation(SourceLanguage.langMarkdown, buf) == ""
