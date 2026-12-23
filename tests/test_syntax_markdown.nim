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

import std/[sequtils, strutils, unittest]

import ../src/moepkg/syntax/[tokenizer, dispatch, syntax_markdown]

proc collectTokens(input: string): seq[(TokenClass, string)] =
  ## Through the dispatcher, so fenced code blocks reach their own lexer.
  var g: GeneralTokenizer
  g.initGeneralTokenizer(input)
  while true:
    g.getNextToken(langMarkdown)
    if g.kind == gtEof:
      break
    result.add((g.kind, input[g.start ..< g.start + g.length]))

proc collectKinds(input: string): seq[TokenClass] =
  for (kind, _) in collectTokens(input):
    result.add(kind)

suite "syntax_markdown - EOF":
  test "empty string returns EOF":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("")
    g.markdownNextToken()
    check g.kind == gtEof

  test "EOF after token":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a")
    g.markdownNextToken()
    g.markdownNextToken()
    check g.kind == gtEof

suite "syntax_markdown - backtick (inline code)":
  test "single backtick inline code":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`code`")
    g.markdownNextToken()
    check g.kind == gtInlineCode
    check g.length == 6

  test "inline code with spaces":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`hello world`")
    g.markdownNextToken()
    check g.kind == gtInlineCode
    check g.length == 13

  test "unclosed inline code":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("`unclosed")
    g.markdownNextToken()
    check g.kind == gtInlineCode

  test "unclosed inline code does not span newline":
    # An unclosed backtick must stop at the end of the line rather than
    # bleeding into the next line; otherwise incremental re-parsing from a
    # later line cannot know it is inside a code span.
    let tokens = collectTokens("a `code\nnext line")
    check tokens[2] == (gtInlineCode, "`code")
    check tokens[3][0] == gtWhitespace # newline, not part of the code span

suite "syntax_markdown - triple backtick (code block)":
  test "opening ``` emits gtCodeFence":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("```\ncode\n```")
    g.markdownNextToken()
    check g.kind == gtCodeFence
    check g.length == 3 # just the ```

  test "code block with language name":
    let tokens = collectTokens("```nim\necho 1\n```")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[1] == (gtKeyword, "nim")
    check tokens[2][0] == gtWhitespace # newline
    check tokens[3] == (gtBuiltin, "echo")
    check tokens[4][0] == gtWhitespace
    check tokens[5] == (gtDecNumber, "1")
    check tokens[6][0] == gtWhitespace # newline
    check tokens[7] == (gtCodeFence, "```")

  test "code block without language name":
    let tokens = collectTokens("```\nsome code\n```")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[1][0] == gtWhitespace # newline
    check tokens[2] == (gtLongStringLit, "some code")
    check tokens[3][0] == gtWhitespace # newline
    check tokens[4] == (gtCodeFence, "```")

  test "unclosed code block":
    let tokens = collectTokens("```\ncode")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[1][0] == gtWhitespace
    check tokens[2] == (gtLongStringLit, "code")

suite "syntax_markdown - nested code block highlighting":
  test "nim code block is tokenized":
    let tokens = collectTokens("```nim\necho 1\n```")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[1] == (gtKeyword, "nim")
    check (gtBuiltin, "echo") in tokens
    check (gtDecNumber, "1") in tokens
    check tokens[^1] == (gtCodeFence, "```")

  test "python code block is tokenized":
    let tokens = collectTokens("```python\ndef foo():\n    pass\n```")
    check (gtKeyword, "def") in tokens
    check (gtIdentifier, "foo") in tokens
    check (gtKeyword, "pass") in tokens
    check tokens[^1] == (gtCodeFence, "```")

  test "css and scss code blocks are tokenized":
    let css = collectTokens("```css\na { color: red }\n```")
    check (gtKeyword, "a") in css
    check (gtKey, "color") in css
    check css[^1] == (gtCodeFence, "```")
    let scss = collectTokens("```scss\n$x: 1; // c\n```")
    check (gtSpecialVar, "$x") in scss
    check (gtComment, "// c") in scss

  test "An interpolation in a scss block goes on over lines":
    let scss =
      collectTokens("```scss\n.a {\n  b: #{\n    $x\n  };\n  c: d;\n}\n```\n# h")
    check (gtSpecialVar, "$x") in scss
    check (gtOperator, "}") in scss
    check (gtKey, "c") in scss
    check (gtHeading, "#") in scss

  test "Indented css and scss lines read as in their own files":
    # Markdown takes the line break and the indent before each line.
    proc code(input: string, lang: SourceLanguage): seq[(TokenClass, string)] =
      var g: GeneralTokenizer
      g.initGeneralTokenizer(input)
      while true:
        g.getNextToken(lang)
        if g.kind == gtEof:
          break
        if g.kind != gtWhitespace:
          result.add((g.kind, input[g.start ..< g.start + g.length]))

    for (lang, name, body) in [
      (langCss, "css", ".a {\n  x-el:custom-state,\n  b { c: d }\n}\n"),
      (langScss, "scss", ".a {\n  b: url(#{$x}\n  c: d;\n}\n"),
    ]:
      let inBlock = code("```" & name & "\n" & body & "```", langMarkdown)
      check inBlock[2 .. ^2] == code(body, lang)

  test "A css string continued over lines ends in the block":
    let css = collectTokens("```css\na { b: 'x\\\ny' }\n```\n# h")
    check (gtStringLit, "y'") in css
    check (gtPunctuation, "}") in css
    check (gtHeading, "#") in css
    # Left open, the string still ends at the closing fence.
    let open = collectTokens("```css\na { b: 'x\\\n```\n# h")
    check (gtCodeFence, "```") == open[^5]
    check (gtHeading, "#") in open

  test "rust code block is tokenized":
    let tokens = collectTokens("```rust\nfn main() {}\n```")
    check (gtKeyword, "fn") in tokens
    check (gtIdentifier, "main") in tokens
    check tokens[^1] == (gtCodeFence, "```")

  test "unknown language falls back to gtLongStringLit":
    let tokens = collectTokens("```foo\nbar baz\n```")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[1] == (gtKeyword, "foo")
    check tokens[2][0] == gtWhitespace
    check tokens[3] == (gtLongStringLit, "bar baz")
    check tokens[4][0] == gtWhitespace
    check tokens[5] == (gtCodeFence, "```")

  test "consecutive code blocks reset language state":
    let tokens = collectTokens("```nim\nlet x = 1\n```\n```python\ny = 2\n```")
    check (gtKeyword, "let") in tokens
    check (gtKeyword, "nim") in tokens
    check (gtKeyword, "python") in tokens
    var kinds: set[TokenClass]
    for (kind, _) in tokens:
      kinds.incl(kind)
    check gtDecNumber in kinds

  test "closing fence resets to plain markdown":
    let tokens = collectTokens("```nim\necho 1\n```\nhello")
    check tokens[^1] == (gtIdentifier, "hello")

suite "syntax_markdown - hash (headings)":
  test "hash at line start is heading":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("# Heading")
    g.markdownNextToken()
    check g.kind == gtHeading

  test "hash after newline is heading":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("text\n# Heading")
    g.markdownNextToken() # 'text'
    g.markdownNextToken() # newline
    g.markdownNextToken() # heading
    check g.kind == gtHeading

  test "hash in middle of line is punctuation":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a#b")
    g.markdownNextToken() # 'a'
    g.markdownNextToken() # '#'
    check g.kind == gtPunctuation

  test "heading marker consumes only the leading `#` run":
    let tokens = collectTokens("## abc")
    check tokens[0] == (gtHeading, "##")
    check tokens[1][0] == gtWhitespace
    check tokens[2] == (gtIdentifier, "abc")

  test "strikethrough on heading line is tokenized":
    let tokens = collectTokens("## ~~abc~~")
    check tokens[0] == (gtHeading, "##")
    check tokens[1][0] == gtWhitespace
    check tokens[2] == (gtComment, "~~abc~~")

  test "bold on heading line is tokenized":
    let tokens = collectTokens("# **abc**")
    check tokens[0] == (gtHeading, "#")
    check tokens[1][0] == gtWhitespace
    check tokens[2] == (gtKeyword, "**abc**")

  test "inline code on heading line is tokenized":
    let tokens = collectTokens("### `abc`")
    check tokens[0] == (gtHeading, "###")
    check tokens[1][0] == gtWhitespace
    check tokens[2] == (gtInlineCode, "`abc`")

suite "syntax_markdown - dash (frontmatter)":
  test "triple dash frontmatter":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("---\ntitle: test\n---")
    g.markdownNextToken()
    check g.kind == gtFrontmatter

  test "single dash is builtin":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("-")
    g.markdownNextToken()
    check g.kind == gtBuiltin

  test "double dash is builtin":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("--")
    g.markdownNextToken()
    check g.kind == gtBuiltin

suite "syntax_markdown - dash list marker":
  test "`- ` at line start is list marker":
    let tokens = collectTokens("- item")
    check tokens[0] == (gtListMarker, "- ")
    check tokens[1] == (gtIdentifier, "item")

  test "`- ` after newline is list marker":
    let tokens = collectTokens("text\n- item")
    check tokens[0] == (gtIdentifier, "text")
    check tokens[1][0] == gtWhitespace
    check tokens[2] == (gtListMarker, "- ")

suite "syntax_markdown - HTML comment":
  test "HTML comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<!-- comment -->")
    g.markdownNextToken()
    check g.kind == gtLongComment

  test "multiline HTML comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<!-- line1\nline2 -->")
    g.markdownNextToken()
    check g.kind == gtLongComment

  test "unclosed HTML comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<!-- unclosed")
    g.markdownNextToken()
    check g.kind == gtLongComment

  test "less than not followed by comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<div>")
    g.markdownNextToken()
    check g.kind == gtBuiltin

  test "closing tag </div> is highlighted":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("</div>")
    g.markdownNextToken()
    check g.kind == gtBuiltin

  test "bare `<` in prose is not highlighted":
    # A `<` used as a comparison (e.g. `a < b`) must not be highlighted;
    # otherwise every less-than in prose would render as a tag.
    let tokens = collectTokens("a < b")
    for t in tokens:
      check t[0] != gtBuiltin

  test "`<` followed by letters but no closing `>` is not highlighted":
    # `<div` with no matching `>` on the same line is not an HTML tag.
    let tokens = collectTokens("<div")
    for t in tokens:
      check t[0] != gtBuiltin

  test "autolink `<http://example.com>` is highlighted":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<http://example.com>")
    g.markdownNextToken()
    check g.kind == gtBuiltin

suite "syntax_markdown - bold":
  test "**bold** with asterisks":
    let tokens = collectTokens("**bold**")
    check tokens[0] == (gtKeyword, "**bold**")

  test "__bold__ with underscores":
    let tokens = collectTokens("__bold__")
    check tokens[0] == (gtKeyword, "__bold__")

  test "unclosed **bold":
    let tokens = collectTokens("**unclosed")
    check tokens[0][0] == gtKeyword

  test "bold in sentence":
    let tokens = collectTokens("a **bold** b")
    check tokens[0] == (gtIdentifier, "a")
    check tokens[2] == (gtKeyword, "**bold**")
    check tokens[4] == (gtIdentifier, "b")

suite "syntax_markdown - italic":
  test "*italic* with asterisk":
    let tokens = collectTokens("*italic*")
    check tokens[0] == (gtStringLit, "*italic*")

  test "_italic_ with underscore":
    let tokens = collectTokens("_italic_")
    check tokens[0] == (gtStringLit, "_italic_")

  test "unclosed *italic":
    let tokens = collectTokens("*unclosed")
    check tokens[0][0] == gtStringLit

  test "italic in sentence":
    let tokens = collectTokens("a *italic* b")
    check tokens[0] == (gtIdentifier, "a")
    check tokens[2] == (gtStringLit, "*italic*")
    check tokens[4] == (gtIdentifier, "b")

suite "syntax_markdown - strikethrough":
  test "~~strikethrough~~":
    let tokens = collectTokens("~~struck~~")
    check tokens[0] == (gtComment, "~~struck~~")

  test "unclosed ~~strikethrough":
    let tokens = collectTokens("~~unclosed")
    check tokens[0][0] == gtComment

  test "single tilde is gtNone":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("~")
    g.markdownNextToken()
    check g.kind == gtNone

suite "syntax_markdown - block quote":
  test "> at line start is block quote":
    let tokens = collectTokens("> quoted text")
    check tokens[0][0] == gtComment
    check tokens[0][1] == "> quoted text"

  test "> after newline is block quote":
    let tokens = collectTokens("text\n> quote")
    check tokens[0] == (gtIdentifier, "text")
    check tokens[1][0] == gtWhitespace
    check tokens[2] == (gtComment, "> quote")

  test "> in middle of line is gtNone":
    let tokens = collectTokens("a > b")
    check tokens[0] == (gtIdentifier, "a")
    # > should not be a block quote in middle of line

suite "syntax_markdown - links":
  test "[text](url) link":
    let tokens = collectTokens("[link](url)")
    check tokens[0] == (gtKeyword, "[link]")
    check tokens[1] == (gtHyperlink, "(url)")

  test "link in sentence":
    let tokens = collectTokens("see [here](http://example.com) for info")
    var hasKeyword = false
    var hasLinkUrl = false
    for (kind, _) in tokens:
      if kind == gtKeyword:
        hasKeyword = true
      if kind == gtHyperlink:
        hasLinkUrl = true
    check hasKeyword
    check hasLinkUrl

  test "[ without matching ](url) is punctuation":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("[text]")
    g.markdownNextToken()
    check g.kind == gtPunctuation

suite "syntax_markdown - images":
  test "![alt](url) image":
    let tokens = collectTokens("![alt](url)")
    check tokens[0] == (gtKeyword, "![alt]")
    check tokens[1] == (gtHyperlink, "(url)")

  test "! alone is gtNone":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("!")
    g.markdownNextToken()
    check g.kind == gtNone

suite "syntax_markdown - list markers":
  test "`* ` at line start":
    let tokens = collectTokens("* item")
    check tokens[0] == (gtListMarker, "* ")
    check tokens[1] == (gtIdentifier, "item")

  test "`+ ` at line start":
    let tokens = collectTokens("+ item")
    check tokens[0] == (gtListMarker, "+ ")
    check tokens[1] == (gtIdentifier, "item")

  test "ordered list `1. `":
    let tokens = collectTokens("1. item")
    check tokens[0] == (gtListMarker, "1. ")
    check tokens[1] == (gtIdentifier, "item")

  test "ordered list `42. `":
    let tokens = collectTokens("42. item")
    check tokens[0] == (gtListMarker, "42. ")
    check tokens[1] == (gtIdentifier, "item")

  test "number not followed by `. ` is gtNone":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("42")
    g.markdownNextToken()
    check g.kind == gtNone

  test "+ in middle of line is gtNone":
    let tokens = collectTokens("a+b")
    check tokens[0] == (gtIdentifier, "a")
    check tokens[1] == (gtNone, "+")

  test "nested list markers":
    for marker in ["- ", "* ", "+ ", "1. ", "1) "]:
      let tokens = collectTokens("- a\n  " & marker & "b\n    " & marker & "c").filterIt(
          it[0] != gtWhitespace
        )
      check tokens[2] == (gtListMarker, marker)
      check tokens[3] == (gtIdentifier, "b")
      check tokens[4] == (gtListMarker, marker)
      check tokens[5] == (gtIdentifier, "c")

  test "a marker after text is not a list marker":
    let tokens = collectTokens("a - b")
    check tokens[2] == (gtNone, "-")

  test "a tab after the marker":
    check collectTokens("-\tb")[0] == (gtListMarker, "-\t")
    check collectTokens("- a\n    1.\tb")[4] == (gtListMarker, "1.\t")

  test "ordered markers have at most 9 digits":
    check collectTokens("123456789. b")[0] == (gtListMarker, "123456789. ")
    check gtListMarker notin collectKinds("1234567890. b")

  test "a thematic break of spaced markers is not a list marker":
    for line in ["* * *", "  * * *", "- - -", "  - - -", "***"]:
      check collectTokens(line)[^1] == (gtBuiltin, line.strip)

  test "a list's continuation lines are not indented code":
    check gtLongStringLit notin collectKinds("- a\n    b")
    check gtLongStringLit notin collectKinds("- a\n  - b\n    continuation of b")

  test "a fence on a list's continuation line opens a block":
    for input in [
      "- a\n    ```sh\n    make\n    ```", "- a\n  - b\n    ```sh\n    make\n    ```"
    ]:
      let kinds = collectKinds(input)
      check gtInlineCode notin kinds
      check kinds.filterIt(it == gtCodeFence).len == 2

  test "markers in indented code outside a list stay code":
    check collectKinds("Text\n\n    - removed\n    + added\n     context")
      .filterIt(it == gtLongStringLit).len == 3
    check gtListMarker notin collectKinds("    /*\n     * note\n     */")

  test "indented code after a line that is not paragraph text":
    check collectTokens("- a\n\nText\n\n    - x")[^1] == (gtLongStringLit, "- x")
    check collectTokens("- a\n# h\n    - x")[^1] == (gtLongStringLit, "- x")
    check collectTokens("```\nx\n```\n    y")[^1] == (gtLongStringLit, "y")
    check gtLongStringLit notin collectKinds("> q\n    - x")

  test "indented code after an HTML comment, a setext underline or display math":
    for input in [
      "<!-- note -->\n    code", "Title\n===\n    code", "$$\nx\n$$\n    code",
      "Title\n--\n    code", "Title\n-\n    code", "Text\n___\n    code",
      "Text\n_ _ _\n    code",
    ]:
      check collectTokens(input)[^1] == (gtLongStringLit, "code")

  test "a block too deep under paragraph text is text":
    for input in [
      "Text\n    ```sh\nmore\n# H", "- a\n          ```\nb\n\n# H",
      "> q\n    ```\nb\n\n# H", "Text\n    - ```\nfoo\n# H",
      "- a\n        - ```\nfoo\n# H", " Text\n    ```\nfoo\n# H",
      "- a\n  - b\n> quote\n    ```\nfoo\n# H", "Foo\n1986. year\n    ```\nx\n# H",
    ]:
      let kinds = collectKinds(input)
      check gtCodeFence notin kinds
      check gtHeading in kinds
    for input in [
      "See this:\n     * note\n     */", "Total:\n        42. done",
      "Text\n      - - -", "   Text\n      * * *", "Foo\n1986. year",
    ]:
      let kinds = collectKinds(input)
      check gtListMarker notin kinds
      check gtBuiltin notin kinds

  test "an ordered list starting at 1 interrupts a paragraph":
    check collectTokens("Foo\n1. a")[1 .. ^1].filterIt(it[0] != gtWhitespace)[0] ==
      (gtListMarker, "1. ")
    check collectTokens("1. a\n2. b").filterIt(it[0] == gtListMarker).len == 2

  test "a thematic break of underscores":
    check collectTokens("_ _ _")[0] == (gtBuiltin, "_ _ _")

  test "deeper nesting under list items":
    check collectKinds("- a\n  - b\n    - c\n      - d")
      .filterIt(it == gtListMarker).len == 4
    check collectKinds("1.  a\n    - b\n      ```\n      x\n      ```")
      .filterIt(it == gtCodeFence).len == 2

  test "every line of indented code after a list item is code":
    check collectKinds("1. a\n\n       c1\n       c2")
      .filterIt(it == gtLongStringLit).len == 2

  test "a deep fence after a blank line does not run to the end":
    check gtHeading in collectKinds("- a\n\n    ```\n    foo\n\n# H")

  test "wide spaces mid-line are not indented code":
    check gtLongStringLit notin collectKinds("a     b")
    check gtLongStringLit notin collectKinds("- a     b")

  test "the state at a line break does not depend on the next line":
    for lines in [
      @["- a", "  - b", "", "x"], @["- a", "", "    more"], @["- a", "    b", "Text"]
    ]:
      for n in 0 ..< lines.high:
        var whole, head: GeneralTokenizer
        let text = lines.join("\n")
        whole.initGeneralTokenizer(text)
        head.initGeneralTokenizer(lines[0 .. n].join("\n") & "\n")
        let lineEnd = lines[0 .. n].join("\n").len + 1
        while whole.pos < lineEnd:
          whole.getNextToken(langMarkdown)
        while true:
          head.getNextToken(langMarkdown)
          if head.kind == gtEof:
            break
        check whole.pos == lineEnd
        check whole.lang.markdown == head.lang.markdown

suite "syntax_markdown - symbols":
  test "lowercase symbol":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("hello")
    g.markdownNextToken()
    check g.kind == gtIdentifier
    check g.length == 5

  test "symbol with underscore":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("hello_world")
    g.markdownNextToken()
    check g.kind == gtIdentifier
    check g.length == 11

suite "syntax_markdown - punctuation":
  test "parentheses":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("(")
    g.markdownNextToken()
    check g.kind == gtPunctuation

  test "curly braces":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("{")
    g.markdownNextToken()
    check g.kind == gtPunctuation

  test "colon":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(":")
    g.markdownNextToken()
    check g.kind == gtPunctuation

suite "syntax_markdown - whitespace":
  test "single space":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a b")
    g.markdownNextToken() # 'a'
    g.markdownNextToken() # space
    check g.kind == gtWhitespace
    check g.length == 1

  test "newline":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("a\nb")
    g.markdownNextToken() # 'a'
    g.markdownNextToken() # newline
    check g.kind == gtWhitespace

suite "syntax_markdown - other characters":
  test "number alone is gtNone":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1")
    g.markdownNextToken()
    check g.kind == gtNone

  test "special character":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("@")
    g.markdownNextToken()
    check g.kind == gtNone

  test "asterisk alone is gtNone":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("*")
    g.markdownNextToken()
    check g.kind == gtNone

  test "asterisk followed by space is gtNone":
    let tokens = collectTokens("2 * 3")
    # * surrounded by spaces should NOT be italic
    check tokens[0] == (gtNone, "2")
    check tokens[2] == (gtNone, "*")

  test "equals sign":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("=")
    g.markdownNextToken()
    check g.kind == gtNone

suite "syntax_markdown - code block edge cases":
  test "code block with multiple content lines":
    let tokens = collectTokens("```\nline1\nline2\nline3\n```")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[2] == (gtLongStringLit, "line1")
    check tokens[4] == (gtLongStringLit, "line2")
    check tokens[6] == (gtLongStringLit, "line3")
    check tokens[8] == (gtCodeFence, "```")

  test "code block content containing backticks (not closing)":
    let tokens = collectTokens("```\n`inline`\n``two``\n```")
    check tokens[0] == (gtCodeFence, "```")
    # ` inside code block is content, not inline code
    check tokens[2] == (gtLongStringLit, "`inline`")
    check tokens[4] == (gtLongStringLit, "``two``")
    check tokens[6] == (gtCodeFence, "```")

  test "code block followed by normal text":
    let tokens = collectTokens("```\ncode\n```\nnormal")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[2] == (gtLongStringLit, "code")
    check tokens[4] == (gtCodeFence, "```")
    check tokens[6] == (gtIdentifier, "normal")

  test "empty code block":
    let tokens = collectTokens("```\n```")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[1][0] == gtWhitespace
    check tokens[2] == (gtCodeFence, "```")

  test "code block with language name immediately followed by EOF":
    let tokens = collectTokens("```python")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[1] == (gtKeyword, "python")

  test "code block language name detected after leading whitespace":
    let tokens = collectTokens("```  nim\ncode\n```")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[1][0] == gtWhitespace
    check tokens[2] == (gtKeyword, "nim")

  test "code block mdInCodeBlock flag cleared after closing":
    let tokens = collectTokens("```\nA\n```\n**bold**")
    var hasLongString = false
    var hasKeyword = false
    for (kind, _) in tokens:
      if kind == gtLongStringLit:
        hasLongString = true
      if kind == gtKeyword:
        hasKeyword = true
    check hasLongString # inside code block
    check hasKeyword # **bold** after code block

  test "single backtick inside code block line starting with backtick":
    let tokens = collectTokens("```\n`x\n```")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[2] == (gtLongStringLit, "`x")
    check tokens[4] == (gtCodeFence, "```")

  test "double backtick inside code block is content":
    let tokens = collectTokens("```\n``not closing\n```")
    check tokens[2] == (gtLongStringLit, "``not closing")

  test "triple backticks with closing on same line is not code block":
    # ```abc``` is not a valid code fence (info string contains backticks)
    # Text after it should be highlighted normally
    let tokens = collectTokens("```abc```\ndef")
    check tokens[0] == (gtInlineCode, "```abc```")
    check tokens[2] == (gtIdentifier, "def")

  test "triple backticks inline does not break subsequent highlighting":
    let tokens = collectTokens("# Title\n\n```abc```\n\n**bold**")
    # Find the bold token after the inline triple backticks
    var foundBold = false
    for (kind, text) in tokens:
      if kind == gtKeyword and text == "**bold**":
        foundBold = true
    check foundBold

  test "unclosed Go raw string does not swallow the closing ``` fence":
    # Go's raw string shares its delimiter with the markdown fence. Without
    # the fence taking precedence, `unclosed` would consume the fence's first
    # backtick and the rest of the document would render as Go code.
    let tokens = collectTokens("```go\n`unclosed\n```\n# heading")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[1] == (gtKeyword, "go")
    var sawClosingFence = false
    var sawHeadingMarker = false
    for (kind, text) in tokens:
      if kind == gtCodeFence and text == "```":
        sawClosingFence = true
      if kind == gtHeading and text == "#" and sawClosingFence:
        sawHeadingMarker = true
    check sawClosingFence
    check sawHeadingMarker

  test "well-formed multi-line Go raw string in ```go block":
    # Regression guard for the fix: closing ` on a subsequent line must still
    # end the raw string normally when no fence intervenes.
    let tokens = collectTokens("```go\n`line1\nline2`\n```")
    var sawRawString = false
    for (kind, _) in tokens:
      if kind == gtLongStringLit:
        sawRawString = true
    check sawRawString
    check tokens[^1] == (gtCodeFence, "```")

suite "syntax_markdown - fence lines":
  proc lineTokens(input: string): seq[(TokenClass, string)] =
    ## `collectTokens` without the whitespace between lines.
    var afterBreak = false
    for (kind, text) in collectTokens(input):
      if kind == gtWhitespace and ('\n' in text or afterBreak):
        afterBreak = '\n' in text
      else:
        afterBreak = false
        result.add((kind, text))

  test "an indented closing fence closes an unclosed Go raw string":
    let tokens = lineTokens("```go\nx := `abc\n  ```\n# Heading\n")
    check tokens[^6 .. ^1] ==
      @[
        (gtLongStringLit, "`abc\n"),
        (gtWhitespace, "  "),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "backticks in the middle of a line do not close a labelled block":
    let tokens = lineTokens("```sh\necho ```hi```\n```\n# Heading\n")
    check tokens[^4 .. ^1] ==
      @[
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "backticks in the middle of a line do not open a block":
    check lineTokens("text ```foo\n# Heading\n") ==
      @[
        (gtIdentifier, "text"),
        (gtWhitespace, " "),
        (gtInlineCode, "```foo"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a fence indented by four spaces does not close the block":
    check lineTokens("```\nfoo\n    ```\n# Heading\n```\n") ==
      @[
        (gtCodeFence, "```"),
        (gtLongStringLit, "foo"),
        (gtLongStringLit, "```"),
        (gtLongStringLit, "# Heading"),
        (gtCodeFence, "```"),
      ]

  test "a fence followed by text does not close the block":
    check lineTokens("```\n``` x\n```\n# Heading\n") ==
      @[
        (gtCodeFence, "```"),
        (gtLongStringLit, "``` x"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "an unclosed Python docstring ends at the closing fence":
    check lineTokens("```python\n\"\"\"doc\n```\n# Heading\n") ==
      @[
        (gtCodeFence, "```"),
        (gtKeyword, "python"),
        (gtDocLongComment, "\"\"\"doc\n"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a longer fence holds a shorter run":
    check lineTokens("````\n```\n````\n# Heading\n") ==
      @[
        (gtCodeFence, "````"),
        (gtLongStringLit, "```"),
        (gtCodeFence, "````"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a closing fence may be longer than the opening one":
    check lineTokens("```\nx\n`````\n# Heading") ==
      @[
        (gtCodeFence, "```"),
        (gtLongStringLit, "x"),
        (gtCodeFence, "`````"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a tilde fence":
    check lineTokens("~~~\n```\n~~~\n# Heading\n") ==
      @[
        (gtCodeFence, "~~~"),
        (gtLongStringLit, "```"),
        (gtCodeFence, "~~~"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a tilde line does not close a backtick fence":
    check lineTokens("```\n~~~\n```\n# Heading\n") ==
      @[
        (gtCodeFence, "```"),
        (gtLongStringLit, "~~~"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a fence right after a list marker opens a block":
    check lineTokens("- ```sh\n  make\n  ```\n# Heading\n") ==
      @[
        (gtListMarker, "- "),
        (gtCodeFence, "```"),
        (gtKeyword, "sh"),
        (gtFunctionName, "make"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a closing fence indented to a list item's content closes its block":
    check lineTokens("10. ```sh\n    make\n    ```\n# Heading\n") ==
      @[
        (gtListMarker, "10. "),
        (gtCodeFence, "```"),
        (gtKeyword, "sh"),
        (gtFunctionName, "make"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a closing fence indented by a tab closes a list item's block":
    check lineTokens("- ```sh\n\tmake\n\t```\n# Heading\n") ==
      @[
        (gtListMarker, "- "),
        (gtCodeFence, "```"),
        (gtKeyword, "sh"),
        (gtFunctionName, "make"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a fence indented 4 columns past a list item's content does not close":
    check lineTokens("- ```\n      ```\n  ```\n# Heading\n") ==
      @[
        (gtListMarker, "- "),
        (gtCodeFence, "```"),
        (gtLongStringLit, "```"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a heredoc marker cut by a `\\` continuation in an indented block":
    let tokens =
      collectTokens("  ```bash\n  cat <<EO\\\n  F\n  body\n  EOF\n  echo hi\n  ```")
    check (gtLongStringLit, "  body\n") in tokens
    check (gtBuiltin, "echo") in tokens

  test "a shell line continuation in a block ends at an empty line":
    check (gtFunctionName, "bar") in collectTokens("```sh\nfoo \\\n\nbar\n```")
    check (gtFunctionName, "bar") in collectTokens("- ```sh\n  foo \\\n\n  bar\n  ```")
    check (gtIdentifier, "bar") in collectTokens("```sh\nfoo \\\n  bar\n```")

  test "a closing fence indented past a continuation-line fence closes":
    check lineTokens("1. item\n\n   ```sh\n   make\n      ```\n# Heading\n") ==
      @[
        (gtListMarker, "1. "),
        (gtIdentifier, "item"),
        (gtCodeFence, "```"),
        (gtKeyword, "sh"),
        (gtFunctionName, "make"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a fence indented 4 columns past a continuation-line fence does not close":
    check lineTokens("1. item\n\n   ```\n       ```\n   ```\n# Heading\n") ==
      @[
        (gtListMarker, "1. "),
        (gtIdentifier, "item"),
        (gtCodeFence, "```"),
        (gtLongStringLit, "```"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a fence after an indented list marker opens a block":
    let tokens = lineTokens("  - ```sh\n    make\n    ```\n# Heading\n")
    check tokens[^7 .. ^1] ==
      @[
        (gtCodeFence, "```"),
        (gtKeyword, "sh"),
        (gtFunctionName, "make"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "a fence after a list marker and extra blanks opens a block":
    check lineTokens("-   ```sh\n    make\n    ```\n# Heading\n") ==
      @[
        (gtListMarker, "- "),
        (gtWhitespace, "  "),
        (gtCodeFence, "```"),
        (gtKeyword, "sh"),
        (gtFunctionName, "make"),
        (gtCodeFence, "```"),
        (gtHeading, "#"),
        (gtWhitespace, " "),
        (gtIdentifier, "Heading"),
      ]

  test "five blanks after a list marker make the fence item content":
    # CommonMark: the item's content starts one column after the marker, so
    # the fence is indented code there.
    check lineTokens("-     ```sh\nmake\n") ==
      @[
        (gtListMarker, "- "),
        (gtWhitespace, "    "),
        (gtLongStringLit, "```sh"),
        (gtIdentifier, "make"),
      ]

  test "a construct left open in one block does not leak into the next":
    # The first block leaves a JSX element open; a stale JSX mode would lex
    # the second block as markup.
    let tokens = lineTokens("```jsx\nconst a = <div>\n```\n```jsx\nconst b = 1\n```\n")
    check tokens[^8 .. ^1] ==
      @[
        (gtKeyword, "const"),
        (gtWhitespace, " "),
        (gtIdentifier, "b"),
        (gtWhitespace, " "),
        (gtOperator, "="),
        (gtWhitespace, " "),
        (gtDecNumber, "1"),
        (gtCodeFence, "```"),
      ]

  test "a ```vim block starts each line in command position":
    # Markdown lexes the block's newlines, so the Vim lexer must find each
    # line start itself: the second `"` is a comment, not a string.
    let tokens = collectTokens("```vim\nlet x = 1\n\" note\n```")
    check (gtComment, "\" note") in tokens
    check tokens[^1] == (gtCodeFence, "```")

  test "a heredoc in a ```vim block ends at the closing fence":
    let tokens = collectTokens("```vim\nlet x =<< END\nbody\n```\n# heading")
    check (gtLongStringLit, "body") in tokens
    var fences = 0
    for token in tokens:
      if token == (gtCodeFence, "```"):
        inc fences
    check fences == 2
    check (gtHeading, "#") in tokens

  test "a heredoc in a ```sh block is a string up to its end marker":
    let tokens = collectTokens("```sh\ncat <<EOF\n{ x\nEOF\necho }\n```\n# heading")
    check (gtLongStringLit, "{ x\n") in tokens
    check (gtKeyword, "EOF") in tokens
    check (gtBuiltin, "echo") in tokens
    check tokens.count((gtCodeFence, "```")) == 2
    check (gtHeading, "#") in tokens

  test "a ```shell block is highlighted as ```bash":
    for name in ["shell", "Shell"]:
      let tokens = collectTokens("```" & name & "\nif a; then b; fi\n```")
      check (gtKeyword, "then") in tokens

  test "a heredoc in an indented ```sh block ends at its indented marker":
    let tokens =
      collectTokens("- item\n\n  ```sh\n  cat <<EOF\n  x\n  EOF\n  echo a\n  ```")
    check (gtKeyword, "  EOF") in tokens
    check (gtBuiltin, "echo") in tokens

  test "an unclosed heredoc or string in a ```sh block ends at the closing fence":
    for body in ["cat <<EOF\n{", "echo 'a\nb"]:
      let tokens = collectTokens("```sh\n" & body & "\n```\n# heading")
      check tokens.count((gtCodeFence, "```")) == 2
      check (gtHeading, "#") in tokens

  test "a ```vim9 block is Vim9 script until the closing fence":
    let tokens = collectTokens("```vim9\n# c\nvar x = 1 # t\n```\n```vim\n# n\n```")
    check (gtComment, "# c") in tokens
    check (gtComment, "# t") in tokens
    check (gtComment, "# n") notin tokens

suite "syntax_markdown - bold edge cases":
  test "** followed by space is not bold":
    let tokens = collectTokens("** text**")
    # ** followed by space → first * is gtNone, second * is gtNone
    check tokens[0][0] == gtNone

  test "__ followed by space is not bold":
    let tokens = collectTokens("__ text__")
    # __ followed by space → falls to identifier
    check tokens[0][0] == gtIdentifier

  test "bold with single asterisk inside":
    let tokens = collectTokens("**a*b**")
    check tokens[0] == (gtKeyword, "**a*b**")

  test "bold with single underscore inside":
    let tokens = collectTokens("__a_b__")
    check tokens[0] == (gtKeyword, "__a_b__")

  test "unclosed __bold":
    let tokens = collectTokens("__unclosed")
    check tokens[0][0] == gtKeyword

suite "syntax_markdown - italic edge cases":
  test "_ followed by space is identifier":
    let tokens = collectTokens("_ text")
    check tokens[0][0] == gtIdentifier

  test "__ followed by space is identifier":
    let tokens = collectTokens("__ text")
    check tokens[0][0] == gtIdentifier

  test "unclosed _italic":
    let tokens = collectTokens("_unclosed")
    check tokens[0][0] == gtStringLit

  test "underscore in middle of word is identifier":
    let tokens = collectTokens("hello_world")
    check tokens[0] == (gtIdentifier, "hello_world")

  test "italic does not cross newline":
    let tokens = collectTokens("*open\nnext*")
    # *open stops at newline
    check tokens[0] == (gtStringLit, "*open")
    check tokens[1][0] == gtWhitespace

suite "syntax_markdown - strikethrough edge cases":
  test "strikethrough in sentence":
    let tokens = collectTokens("a ~~old~~ b")
    check tokens[0] == (gtIdentifier, "a")
    check tokens[2] == (gtComment, "~~old~~")
    check tokens[4] == (gtIdentifier, "b")

  test "~~ does not cross newline":
    let tokens = collectTokens("~~open\nnext~~")
    check tokens[0] == (gtComment, "~~open")
    check tokens[1][0] == gtWhitespace

  test "single tilde in middle of text":
    let tokens = collectTokens("a~b")
    check tokens[0] == (gtIdentifier, "a")
    check tokens[1] == (gtNone, "~")
    check tokens[2] == (gtIdentifier, "b")

suite "syntax_markdown - link edge cases":
  test "link with space between ] and ( is not a link URL":
    let tokens = collectTokens("[text] (url)")
    # [text] has ] not immediately followed by (, so [ is punctuation
    check tokens[0] == (gtPunctuation, "[")
    # ( after space should be punctuation, not a link URL
    var hasLinkUrl = false
    for (kind, text) in tokens:
      if kind == gtHyperlink and text == "(url)":
        hasLinkUrl = true
    check not hasLinkUrl

  test "empty link text":
    let tokens = collectTokens("[](url)")
    check tokens[0] == (gtKeyword, "[]")
    check tokens[1] == (gtHyperlink, "(url)")

  test "link with complex URL":
    let tokens = collectTokens("[click](https://example.com/path?q=1&r=2)")
    check tokens[0] == (gtKeyword, "[click]")
    check tokens[1] == (gtHyperlink, "(https://example.com/path?q=1&r=2)")

  test "image with no closing bracket":
    let tokens = collectTokens("![unclosed")
    check tokens[0][0] == gtKeyword
    check tokens[0][1] == "![unclosed"

  test "[text] without (url) is punctuation":
    let tokens = collectTokens("[standalone]")
    check tokens[0] == (gtPunctuation, "[")

  test "( not preceded by ] is punctuation":
    let tokens = collectTokens("(standalone)")
    check tokens[0] == (gtPunctuation, "(")

suite "syntax_markdown - list marker edge cases":
  test "- not at line start is gtNone":
    let tokens = collectTokens("a - b")
    check tokens[0] == (gtIdentifier, "a")
    var hasDashNone = false
    for (kind, text) in tokens:
      if kind == gtNone and text == "-":
        hasDashNone = true
    check hasDashNone

  test "hyphen in quoted string is not a list marker":
    # "utf-8" — the `-` after `"utf` should not be treated as line-start
    let tokens = collectTokens("\"utf-8\"")
    var hasListMarker = false
    for (kind, _) in tokens:
      if kind == gtListMarker:
        hasListMarker = true
    check not hasListMarker

  test "hyphen after quote at line start is not a list marker":
    # "-x" — the `-` immediately after `"` at line start
    let tokens = collectTokens("\"-x\"")
    var hasListMarker = false
    for (kind, _) in tokens:
      if kind == gtListMarker:
        hasListMarker = true
    check not hasListMarker

  test "multiple list items":
    let tokens = collectTokens("- a\n- b\n- c")
    var listMarkerCount = 0
    for (kind, _) in tokens:
      if kind == gtListMarker:
        inc listMarkerCount
    check listMarkerCount == 3

  test "ordered list after newline":
    let tokens = collectTokens("text\n1. first\n2. second")
    var listMarkerCount = 0
    for (kind, _) in tokens:
      if kind == gtListMarker:
        inc listMarkerCount
    check listMarkerCount == 2

  test "* at line start without space is not list":
    let tokens = collectTokens("*word*")
    # Should be italic, not list marker
    check tokens[0][0] == gtStringLit

  test "+ at line start without space is gtNone":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("+x")
    g.markdownNextToken()
    check g.kind == gtNone
    check g.length == 1

  test "number with period but no space is not list":
    let tokens = collectTokens("3.14")
    check tokens[0][0] == gtNone # '3'

suite "syntax_markdown - block quote edge cases":
  test "nested block quotes":
    let tokens = collectTokens(">> nested")
    check tokens[0][0] == gtComment
    check tokens[0][1] == ">> nested"

  test "bare > at line start":
    let tokens = collectTokens(">")
    check tokens[0] == (gtComment, ">")

  test "multiple block quotes":
    let tokens = collectTokens("> a\n> b")
    check tokens[0] == (gtComment, "> a")
    check tokens[2] == (gtComment, "> b")

suite "syntax_markdown - heading edge cases":
  test "## level 2 heading":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("## Level 2")
    g.markdownNextToken()
    check g.kind == gtHeading
    check g.length == 2 # only the `##` markers

  test "### level 3 heading":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("### Level 3")
    g.markdownNextToken()
    check g.kind == gtHeading
    check g.length == 3

  test "# alone":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#")
    g.markdownNextToken()
    check g.kind == gtHeading
    check g.length == 1

  test "multiple headings":
    let tokens = collectTokens("# H1\n## H2")
    check tokens[0] == (gtHeading, "#")
    check tokens[1][0] == gtWhitespace
    check tokens[2] == (gtIdentifier, "H1")
    check tokens[4] == (gtHeading, "##")
    check tokens[5][0] == gtWhitespace
    check tokens[6] == (gtIdentifier, "H2")

suite "syntax_markdown - HTML comment edge cases":
  test "<! not followed by -- is builtin":
    let tokens = collectTokens("<!DOCTYPE>")
    check tokens[0][0] == gtBuiltin

  test "<!- single dash is builtin":
    let tokens = collectTokens("<!-x")
    check tokens[0][0] == gtBuiltin

  test "HTML comment with extra dashes":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("<!--- comment --->")
    g.markdownNextToken()
    check g.kind == gtLongComment

  test "the text after a closed comment is not comment":
    let tokens = collectTokens("<!-- a --> text\n# Head")
    check tokens[0] == (gtLongComment, "<!-- a -->")
    check tokens.filterIt(it[0] == gtLongComment).len == 1
    check (gtHeading, "#") in tokens
    check collectTokens("<!--\nfoo\n-->\n# Head").filterIt(it[0] == gtLongComment).len ==
      1
    check collectKinds("- item <!-- c --> more\n- next")
      .filterIt(it == gtListMarker).len == 2

  test "`<!-->` and `<!--->` are whole comments":
    for text in ["<!-->", "<!--->"]:
      let tokens = collectTokens(text & " note\n# Head")
      check tokens[0] == (gtLongComment, text)
      check (gtHeading, "#") in tokens

suite "syntax_markdown - frontmatter edge cases":
  test "more than 3 dashes is builtin":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("----")
    g.markdownNextToken()
    check g.kind == gtBuiltin

  test "--- after content is a thematic break, not frontmatter":
    let tokens = collectTokens("a\n---\nb")
    # `---` is only frontmatter on the very first line of the document. Here it
    # follows content, so it is a thematic break (gtBuiltin) and must NOT flip
    # the rest of the document into preprocessor styling.
    check tokens[2] == (gtBuiltin, "---")
    check tokens[^1] == (gtIdentifier, "b")

  test "--- on first line is frontmatter":
    let tokens = collectTokens("---\ntitle: t\n---\nbody")
    # Opening fence, the body line, and the closing fence are all frontmatter;
    # content after the closing fence returns to normal markdown.
    check tokens[0] == (gtFrontmatter, "---")
    check tokens[2] == (gtFrontmatter, "title: t")
    check tokens[4] == (gtFrontmatter, "---")
    check tokens[^1] == (gtIdentifier, "body")

  test "blank line before --- is a thematic break, not frontmatter":
    # Frontmatter must be the very first line. A leading blank line demotes the
    # opening `---` to a thematic break and nothing becomes frontmatter.
    let tokens = collectTokens("\n---\ntitle: t\n---\nbody")
    check tokens[1] == (gtBuiltin, "---")
    for (kind, _) in tokens:
      check kind != gtFrontmatter

  test "leading spaces before --- is not frontmatter":
    # Frontmatter starts at column 0 of the first line; an indented `---` is
    # never a frontmatter opener.
    let tokens = collectTokens("   ---\nbody")
    for (kind, _) in tokens:
      check kind != gtFrontmatter

  test "closing fence must be exactly --- (4 dashes stays content)":
    # The closing fence mirrors the opening one: a `----` line is frontmatter
    # content, so the block stays open through the rest of the file.
    let tokens = collectTokens("---\ntitle: t\n----\nstill inside")
    check tokens[4] == (gtFrontmatter, "----")
    check tokens[^1] == (gtFrontmatter, "still inside")
    for (kind, _) in tokens:
      check kind != gtBuiltin

  test "thematic breaks do not leak frontmatter styling":
    # Regression: a document with no frontmatter but several `---` rules used to
    # alternate whole blocks into gtFrontmatter. Every `---` here is a thematic
    # break and the surrounding text stays normal markdown.
    let tokens = collectTokens("# H\n\n---\n\npara\n\n---\n\nmore")
    var dashCount, frontmatterCount = 0
    for (kind, lexeme) in tokens:
      if kind == gtBuiltin and lexeme == "---":
        inc dashCount
      if kind == gtFrontmatter:
        inc frontmatterCount
    check dashCount == 2
    check frontmatterCount == 0

suite "syntax_markdown - left-flanking delimiter guards":
  test "** with space after is not bold":
    let tokens = collectTokens("** ")
    # First * is gtNone, second * is also gtNone (not a list marker)
    check tokens[0] == (gtNone, "*")
    check tokens[1] == (gtNone, "*")

  test "__ with space after is identifier":
    let tokens = collectTokens("__ ")
    check tokens[0][0] == gtIdentifier

  test "* with space after is gtNone":
    let tokens = collectTokens("a * b")
    check tokens[2] == (gtNone, "*")

  test "_ with space after is identifier":
    let tokens = collectTokens("a _ b")
    check tokens[2][0] == gtIdentifier

  test "~~ with space after is still strikethrough":
    # ~~ does not have a left-flanking guard (by design)
    let tokens = collectTokens("~~ text~~")
    check tokens[0][0] == gtComment

suite "syntax_markdown - complete markdown":
  test "heading with text":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("# Hello World")
    var tokens: seq[TokenClass] = @[]
    while true:
      g.markdownNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)
    check gtHeading in tokens

  test "inline code in text":
    let kinds = collectKinds("Use `code` here")
    check gtIdentifier in kinds
    check gtInlineCode in kinds
    check gtWhitespace in kinds

  test "markdown with HTML comment":
    let kinds = collectKinds("text <!-- comment --> more")
    check gtIdentifier in kinds
    check gtLongComment in kinds

  test "frontmatter and content":
    let kinds = collectKinds("---\ntitle: test\n---\n# Content")
    check gtFrontmatter in kinds
    check gtHeading in kinds

  test "code block with content":
    let kinds = collectKinds("```\ncode\n```")
    check gtCodeFence in kinds # ``` markers
    check gtLongStringLit in kinds # code content

  test "full document with mixed features":
    let tokens = collectTokens(
      "# Title\n\nSome **bold** and *italic* text.\n\n" & "- item 1\n- item 2\n\n" &
        "> A quote\n\n" & "[link](url)\n\n" & "```nim\necho 1\n```\n\n" & "~~old~~"
    )
    var kinds: set[TokenClass]
    for (kind, _) in tokens:
      kinds.incl(kind)
    check gtHeading in kinds # heading
    check gtKeyword in kinds # bold / link text / lang name
    check gtStringLit in kinds # italic
    check gtListMarker in kinds # list markers
    check gtComment in kinds # blockquote / strikethrough
    check gtCodeFence in kinds # ```
    check gtHyperlink in kinds # link URL
    check gtDecNumber in kinds # code block content (nim: "1")
    check gtIdentifier in kinds # normal text

  test "code block between paragraphs preserves state":
    let tokens = collectTokens("Hello\n```\ncode\n```\nWorld")
    # Before code block
    check tokens[0] == (gtIdentifier, "Hello")
    # Code block
    var hasLongStr = false
    var hasFence = false
    for (kind, _) in tokens:
      if kind == gtLongStringLit:
        hasLongStr = true
      if kind == gtCodeFence:
        hasFence = true
    check hasLongStr
    check hasFence
    # After code block — "World" should be identifier, not code content
    check tokens[^1] == (gtIdentifier, "World")

suite "Markdown - inline math mode":
  test "inline math $x+y$":
    let tokens = collectTokens("$x+y$")
    # Opening $, content, closing $
    check tokens[0] == (gtStringLit, "$")
    check tokens[^1] == (gtStringLit, "$")

  test "inline math with LaTeX command":
    let tokens = collectTokens("$\\alpha + \\beta$")
    check tokens[0] == (gtStringLit, "$")
    var foundKeyword = false
    for t in tokens:
      if t[0] == gtBuiltin and t[1] == "\\alpha":
        foundKeyword = true
    check foundKeyword
    check tokens[^1] == (gtStringLit, "$")

  test "inline math with keyword command":
    let tokens = collectTokens("$\\frac{a}{b}$")
    check tokens[0] == (gtStringLit, "$")
    var foundFrac = false
    for t in tokens:
      if t[0] == gtKeyword and t[1] == "\\frac":
        foundFrac = true
    check foundFrac

  test "inline math with surrounding text":
    let tokens = collectTokens("the formula $E=mc^2$ is famous")
    var hasMathOpen = false
    var hasMathClose = false
    for i, t in tokens:
      if t == (gtStringLit, "$"):
        if not hasMathOpen:
          hasMathOpen = true
        else:
          hasMathClose = true
    check hasMathOpen
    check hasMathClose

  test "inline math does not span lines":
    # Inline `$...$` must find its closing `$` on the same line. An opening
    # `$` with the closing `$` on a later line would otherwise let an unclosed
    # `$` pollute subsequent lines.
    let tokens = collectTokens("$x+\ny$")
    var hasMathOpen = false
    for t in tokens:
      if t == (gtStringLit, "$"):
        hasMathOpen = true
    check not hasMathOpen

suite "Markdown - display math mode":
  test "display math $$E=mc^2$$":
    let tokens = collectTokens("$$E=mc^2$$")
    check tokens[0] == (gtLongStringLit, "$$")
    check tokens[^1] == (gtLongStringLit, "$$")

  test "display math with LaTeX command":
    let tokens = collectTokens("$$\\int_0^1 f(x) dx$$")
    check tokens[0] == (gtLongStringLit, "$$")
    var foundBuiltin = false
    for t in tokens:
      if t[0] == gtBuiltin and t[1] == "\\int":
        foundBuiltin = true
    check foundBuiltin
    check tokens[^1] == (gtLongStringLit, "$$")

  test "display math across lines":
    let tokens = collectTokens("$$\n\\sum_{i=1}^n\n$$")
    var hasKeyword = false
    for t in tokens:
      if t[0] == gtBuiltin and t[1] == "\\sum":
        hasKeyword = true
    check hasKeyword

  test "display math with surrounding text":
    let tokens = collectTokens("before $$x$$ after")
    var openCount = 0
    for t in tokens:
      if t == (gtLongStringLit, "$$"):
        inc openCount
    check openCount == 2

suite "Markdown - math mode LaTeX tokens":
  test "braces in math":
    let tokens = collectTokens("${a}$")
    var foundPunct = false
    for t in tokens:
      if t == (gtPunctuation, "{"):
        foundPunct = true
    check foundPunct

  test "operators in math":
    let tokens = collectTokens("$x^2_n$")
    var foundCaret = false
    var foundUnderscore = false
    for t in tokens:
      if t == (gtOperator, "^"):
        foundCaret = true
      if t == (gtOperator, "_"):
        foundUnderscore = true
    check foundCaret
    check foundUnderscore

  test "escape sequence in math":
    let tokens = collectTokens("$\\$$")
    # $ opens, \$ is escape, $ closes
    check tokens[0] == (gtStringLit, "$")
    check tokens[1] == (gtEscapeSequence, "\\$")
    check tokens[2] == (gtStringLit, "$")

  test "numbers in math":
    let tokens = collectTokens("$3.14$")
    var foundFloat = false
    for t in tokens:
      if t[0] == gtFloatNumber and t[1] == "3.14":
        foundFloat = true
    check foundFloat

  test "double backslash in math":
    let tokens = collectTokens("$a \\\\ b$")
    var foundLineBreak = false
    for t in tokens:
      if t[0] == gtBuiltin and t[1] == "\\\\":
        foundLineBreak = true
    check foundLineBreak

  test "math delimiters \\[ \\] \\( \\) in math":
    let tokens = collectTokens("$\\[$")
    check tokens[1] == (gtBuiltin, "\\[")

  test "single dollar inside display math is not closing":
    let tokens = collectTokens("$$a$b$$")
    # $ inside $$ should be gtNone, not close display math
    check tokens[0] == (gtLongStringLit, "$$")
    var foundNoneDollar = false
    for t in tokens:
      if t == (gtNone, "$"):
        foundNoneDollar = true
    check foundNoneDollar
    check tokens[^1] == (gtLongStringLit, "$$")

  test "empty display math $$$$":
    let tokens = collectTokens("$$$$")
    check tokens.len == 2
    check tokens[0] == (gtLongStringLit, "$$")
    check tokens[1] == (gtLongStringLit, "$$")

  test "unclosed inline math at EOF":
    # A `$` with no closing `$` on the same line must not enter math mode,
    # otherwise it would flip the rest of the document into math styling.
    let tokens = collectTokens("$x+y")
    check tokens[0] == (gtPunctuation, "$")
    check tokens.len >= 2
    for t in tokens:
      check t[0] != gtEof

  test "unclosed inline math does not swallow following markdown":
    let tokens = collectTokens("**abc** - a$\n\n## Heading\n**bold**")
    # The `$` alone at end of line must not turn `## Heading` and `**bold**`
    # into math-mode gtNone/gtOperator noise.
    var hasHeading = false
    var hasBold = false
    for t in tokens:
      if t == (gtHeading, "##"):
        hasHeading = true
      if t == (gtKeyword, "**bold**"):
        hasBold = true
    check hasHeading
    check hasBold

  test "unclosed display math at EOF":
    let tokens = collectTokens("$$x+y")
    check tokens[0] == (gtLongStringLit, "$$")
    check tokens.len >= 2
    for t in tokens:
      check t[0] != gtEof

suite "Markdown - math mode does not interfere with other elements":
  test "dollar inside code block is not math":
    let tokens = collectTokens("```\n$100\n```")
    var hasMathDelim = false
    for t in tokens:
      if t == (gtStringLit, "$"):
        hasMathDelim = true
    check not hasMathDelim

  test "dollar inside inline code is not math":
    let tokens = collectTokens("`$x$`")
    check tokens.len == 1
    check tokens[0][0] == gtInlineCode

  test "markdown heading after math":
    let tokens = collectTokens("$x$\n# Heading")
    var hasHeadingMarker = false
    for t in tokens:
      if t == (gtHeading, "#"):
        hasHeadingMarker = true
    check hasHeadingMarker

  test "list after display math":
    let tokens = collectTokens("$$x$$\n- item")
    var foundListMarker = false
    for t in tokens:
      if t[0] == gtListMarker and t[1] == "- ":
        foundListMarker = true
    check foundListMarker

  test "bold after inline math":
    let tokens = collectTokens("$x$ **bold**")
    var foundKeyword = false
    for t in tokens:
      if t[0] == gtKeyword and t[1] == "**bold**":
        foundKeyword = true
    check foundKeyword

  test "text right after closing math is not a line start":
    check gtListMarker notin collectKinds("$$\nx\n$$- item")
    check gtHeading notin collectKinds("$$\nx\n$$# not heading")
    check gtHeading notin collectKinds("text $a \\$ b\nc$# x")
    check gtHeading in collectKinds("$$\nx\n$$\n# heading")
    check gtListMarker in collectKinds("a $x\ny$\n- item")

suite "Markdown - indented code blocks":
  test "4-space indented code block":
    let tokens = collectTokens("    code line")
    # Whitespace followed by code content
    var foundCode = false
    for t in tokens:
      if t[0] == gtLongStringLit and t[1] == "code line":
        foundCode = true
    check foundCode

  test "tab indented code block":
    let tokens = collectTokens("\tcode line")
    var foundCode = false
    for t in tokens:
      if t[0] == gtLongStringLit and t[1] == "code line":
        foundCode = true
    check foundCode

  test "less than 4 spaces is not code":
    let tokens = collectTokens("   not code")
    var foundCode = false
    for t in tokens:
      if t[0] == gtLongStringLit:
        foundCode = true
    check not foundCode

  test "an indented line right after text continues the paragraph":
    check gtLongStringLit notin collectKinds("Hello\n    not code")

  test "indented code block after normal text":
    let tokens = collectTokens("Hello\n\n    code here\nWorld")
    var foundCode = false
    for t in tokens:
      if t[0] == gtLongStringLit and t[1] == "code here":
        foundCode = true
    check foundCode
    # "World" should be normal text
    check tokens[^1] == (gtIdentifier, "World")

  test "multiple indented code lines":
    let tokens = collectTokens("    line1\n    line2")
    var codeCount = 0
    for t in tokens:
      if t[0] == gtLongStringLit:
        inc codeCount
    check codeCount == 2

  test "indented code does not trigger inside fenced code block":
    let tokens = collectTokens("```\n    indented\n```")
    # The "    indented" should be gtLongStringLit from the fenced code block handler,
    # not from the indented code detection
    var hasFence = false
    for t in tokens:
      if t[0] == gtCodeFence:
        hasFence = true
    check hasFence

suite "syntax_markdown - code block regression":
  test "a closing fence line closes the block inside a multi-line sub-language token":
    # CommonMark: the body is opaque, so a string left open in it cannot hold
    # the fence. Embedding ``` takes a longer fence.
    var g: GeneralTokenizer
    g.initGeneralTokenizer("```\n\"\"\"")
    g.lang.markdown.inCodeBlock = true
    g.lang.markdown.codeBlockLang = langNim
    g.lang.markdown.fenceChar = '`'
    g.lang.markdown.fenceLen = 3
    g.state = gtLongStringLit
    g.getNextToken(langMarkdown)
    check g.kind == gtCodeFence
    check not g.lang.markdown.inCodeBlock

  test "language name token resets state to gtNone":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("```nim\necho 1\n```")
    g.markdownNextToken()
    check g.kind == gtCodeFence
    g.markdownNextToken()
    check g.kind == gtKeyword
    check g.state == gtNone

  test "language name with trailing whitespace is recognized":
    let tokens = collectTokens("```nim \nlet x = 1\n```")
    check tokens[0] == (gtCodeFence, "```")
    check tokens[1][0] == gtKeyword
    var hasNimKeyword = false
    for (kind, text) in tokens:
      if kind == gtKeyword and text == "let":
        hasNimKeyword = true
    check hasNimKeyword

  test "whitespace-prefixed line inside multi-line sub-language state delegates to sub-language":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("    indented inside docstring\n\"\"\"")
    g.lang.markdown.inCodeBlock = true
    g.lang.markdown.codeBlockLang = langPython
    g.state = gtDocLongComment
    g.getNextToken(langMarkdown)
    check g.kind == gtDocLongComment

  test "whitespace-prefixed line inside rust block comment delegates to sub-language":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("    still commenting\n*/")
    g.lang.markdown.inCodeBlock = true
    g.lang.markdown.codeBlockLang = langRust
    g.state = gtLongComment
    g.getNextToken(langMarkdown)
    check g.kind == gtLongComment

  test "whitespace-prefixed line inside nim long string delegates to sub-language":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("    inside triple quote\n\"\"\"")
    g.lang.markdown.inCodeBlock = true
    g.lang.markdown.codeBlockLang = langNim
    g.state = gtLongStringLit
    g.getNextToken(langMarkdown)
    check g.kind == gtLongStringLit

  test "cpp alias code block is tokenized":
    let tokens = collectTokens("```cpp\nint x = 0;\n```")
    check tokens[0] == (gtCodeFence, "```")
    check (gtKeyword, "int") in tokens
    check tokens[^1] == (gtCodeFence, "```")

  test "cxx alias code block is tokenized":
    let tokens = collectTokens("```cxx\nreturn 0;\n```")
    check (gtKeyword, "return") in tokens

  test "cs alias code block is tokenized":
    let tokens = collectTokens("```cs\nusing System;\n```")
    check tokens[0] == (gtCodeFence, "```")
    check (gtKeyword, "using") in tokens
    check tokens[^1] == (gtCodeFence, "```")

  test "a block labelled as Markdown is lexed by Markdown without recursing":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("echo 1")
    g.lang.markdown.inCodeBlock = true
    g.lang.markdown.codeBlockLang = langMarkdown
    g.getNextToken(langMarkdown)
    check g.kind == gtLongStringLit

suite "syntax_markdown - codeBlockDelegate":
  proc delegateAt(
      input: string,
      state = gtNone,
      lang = langNim,
      inCodeBlock = true,
      pos = 0,
      fenceLen = 3,
      baseCol = 0,
  ): SourceLanguage =
    var g: GeneralTokenizer
    g.initGeneralTokenizer(input)
    g.lang.markdown.inCodeBlock = inCodeBlock
    g.lang.markdown.codeBlockLang = lang
    g.lang.markdown.fenceChar = '`'
    g.lang.markdown.fenceLen = fenceLen
    g.lang.markdown.fenceBaseCol = baseCol
    g.state = state
    g.pos = pos
    g.codeBlockDelegate

  test "outside a code block":
    check delegateAt("echo 1", inCodeBlock = false) == langNone

  test "an unlabelled block":
    check delegateAt("echo 1", lang = langNone) == langNone

  test "end of buffer":
    check delegateAt("") == langNone

  test "body text goes to the block's language":
    check delegateAt("echo 1") == langNim

  test "a lone backtick goes to the block's language":
    check delegateAt("`x`") == langNim

  test "whitespace between tokens":
    check delegateAt("  echo") == langNone

  test "whitespace inside a carried token goes to the block's language":
    check delegateAt("  x", state = gtLongStringLit) == langNim

  test "the closing fence":
    check delegateAt("```") == langNone

  test "the closing fence wins over a carried token":
    check delegateAt("```", state = gtLongStringLit) == langNone

  test "the indent of a closing fence line":
    check delegateAt("   ```", state = gtLongStringLit) == langNone
    check delegateAt("   ```", state = gtLongStringLit, pos = 2) == langNone
    check delegateAt("   ```", pos = 3) == langNone

  test "four spaces of indent is not a fence":
    check delegateAt("    ```", state = gtLongStringLit) == langNim
    check delegateAt("    ```", pos = 4) == langNim

  test "a list item's block measures the fence indent from its content":
    check delegateAt("    ```", pos = 4, baseCol = 4) == langNone
    check delegateAt("\t```", pos = 1, baseCol = 2) == langNone
    check delegateAt("       ```", pos = 7, baseCol = 4) == langNone
    check delegateAt("        ```", pos = 8, baseCol = 4) == langNim

  test "a mid-line fence goes to the block's language":
    check delegateAt("echo ```", pos = 5) == langNim

  test "a fence line with trailing text goes to the block's language":
    check delegateAt("``` x") == langNim

  test "a run shorter than the opening fence goes to the block's language":
    check delegateAt("```", fenceLen = 4) == langNim

  test "markdownNextToken alone lexes a labelled body as plain content":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("```nim\necho 1\n```")
    var tokens: seq[(TokenClass, string)]
    while true:
      g.markdownNextToken()
      if g.kind == gtEof:
        break
      tokens.add((g.kind, "```nim\necho 1\n```"[g.start ..< g.start + g.length]))
    check (gtLongStringLit, "echo 1") in tokens
    check tokens[^1] == (gtCodeFence, "```")

suite "syntax_markdown - shell words in a code block":
  test "the blanks Markdown takes end words and commands":
    let tokens = collectTokens("```sh\necho hi\n  ls -l\n```")
    check (gtIdentifier, "hi") in tokens
    check (gtFunctionName, "ls") in tokens
