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

## Shared shell/fish/zsh tokenizer tests. The three modes wrap the same
## `shellLikeNextToken` engine, so behavior common to them is asserted here
## once per public wrapper. The per-language files keep only mode-specific
## cases.

import std/[sequtils, strutils, unittest]

import
  ../src/moepkg/syntax/
    [tokenizer, syntax_shell, syntax_fish, syntax_zsh, syntax_shelllike]
import shell_reserved_forms, syntax_tokenizer_test_helper

let
  shellMode =
    SyntaxMode(name: "shell", nextToken: shellNextToken, keywords: @shellKeywords)
  fishMode = SyntaxMode(name: "fish", nextToken: fishNextToken, keywords: @fishKeywords)
  zshMode = SyntaxMode(name: "zsh", nextToken: zshNextToken, keywords: @zshKeywords)

const
  shellKeywordCases = [
    token("if", gtKeyword, 2),
    token("then", gtKeyword, 4, modes = @["shell", "zsh"]),
    token("else", gtKeyword, 4, modes = @["shell", "fish"]),
    token("fi", gtKeyword, 2, modes = @["shell", "zsh"]),
    token("case", gtKeyword, 4),
    token("esac", gtKeyword, 4, modes = @["shell", "zsh"]),
    token("for", gtKeyword, 3),
    token("while", gtKeyword, 5),
    token("do", gtKeyword, 2, modes = @["shell", "zsh"]),
    token("done", gtKeyword, 4, modes = @["shell", "zsh"]),
    token("function", gtKeyword, 8),
    token("echo", gtKeyword, 4, modes = @["fish"]),
    token("return", gtKeyword, 6, modes = @["fish"]),
    token("exit", gtKeyword, 4, modes = @["fish"]),
    token("source", gtKeyword, 6, modes = @["fish"]),
    token("cd", gtKeyword, 2, modes = @["fish"]),
    token("[", gtKeyword, 1, modes = @["shell", "zsh"]),
    token("{", gtKeyword, 1, modes = @["shell", "zsh"]),
    token("}", gtKeyword, 1, modes = @["shell", "zsh"]),
    token("set", gtKeyword, 3, modes = @["fish"]),
    token("true", gtKeyword, 4, modes = @["fish"]),
    token("false", gtKeyword, 5, modes = @["fish"]),
  ]

  shellBuiltinCases = [
    token("echo", gtBuiltin, 4),
    token("return", gtBuiltin, 6),
    token("exit", gtBuiltin, 4),
    token("source", gtBuiltin, 6),
    token("cd", gtBuiltin, 2),
    token("set", gtBuiltin, 3),
    token("true", gtBuiltin, 4),
    token("false", gtBuiltin, 5),
  ] ## Where a command starts.

  shellIdentifierCases = [
    token("myVar", gtIdentifier, 5, modes = @["fish"]),
    token("my_var", gtIdentifier, 6, modes = @["fish"]),
    token("var123", gtIdentifier, 6, modes = @["fish"]),
    token("_private", gtIdentifier, 8, modes = @["fish"]),
    token("MY_VAR", gtIdentifier, 6, modes = @["fish"]),
    token("変数", gtIdentifier, modes = @["fish"]),
    # Where a command starts, a word names one.
    token("myVar", gtFunctionName, 5, modes = @["shell"]),
    token("my_var", gtFunctionName, 6, modes = @["shell", "zsh"]),
    token("var123", gtFunctionName, 6, modes = @["shell", "zsh"]),
    token("_private", gtFunctionName, 8, modes = @["shell", "zsh"]),
    token("MY_VAR", gtFunctionName, 6, modes = @["shell"]),
    token("変数", gtFunctionName, modes = @["shell"]),
  ]

  shellNumberCases = [
    token("0xFF", gtHexNumber, 4),
    token("0b1010", gtBinNumber, 6),
    token("0755", gtOctNumber, 4),
    token("3.14", gtFloatNumber, 4),
  ]

  shellStringCases = [
    token("\"hello\"", gtStringLit, 7),
    token("'hello'", gtStringLit, 7),
    token("\"\"", gtStringLit, 2),
    token("''", gtStringLit, 2),
    token("\"hello world\"", gtStringLit, 13),
  ]

  shellCommentCases =
    [token("# this is a comment", gtComment, 19), token("#", gtComment, 1)]

  shellOperatorCases = [
    token("+", gtOperator, 1, modes = @["fish"]),
    token("*", gtOperator, 1, modes = @["fish"]),
    # Bash and Zsh read them as part of a word outside arithmetic.
    # A word naming a command.
    token("+", gtFunctionName, 1, modes = @["shell", "zsh"]),
    token("*", gtFunctionName, 1, modes = @["shell", "zsh"]),
    token("=", gtOperator, 1),
    token("<", gtOperator, 1),
    token(">", gtOperator, 1),
    token("&", gtOperator, 1),
    token("|", gtOperator, 1),
    token("!", gtOperator, 1, modes = @["shell", "fish"]),
    token("$", gtOperator, 1),
    token("\\", gtOperator, 1, modes = @["fish"]),
    # An escape naming a command, and one in an argument.
    token("\\", gtFunctionName, 1, modes = @["shell"]),
    token("x \\", gtOperator, 1, skip = 2, modes = @["shell"]),
  ]

  shellPunctuationCases = [
    token("(", gtPunctuation, 1),
    token(")", gtPunctuation, 1),
    token(",", gtPunctuation, 1, modes = @["fish"]),
    token(",", gtFunctionName, 1, modes = @["shell"]),
    token(";", gtPunctuation, 1),
  ]

  shellWhitespaceCases = [
    token("a b", gtWhitespace, 1, skip = 1),
    token("a    b", gtWhitespace, 4, skip = 1),
    token("a\tb", gtWhitespace, 1, skip = 1),
    token("a\nb", gtWhitespace, 1, skip = 1),
    token("a \t\n b", gtWhitespace, 4, skip = 1),
    token("", gtEof),
    token("x", gtEof, skip = 1),
  ]

  shellEdgeCases = [
    token("\"unterminated", gtStringLit),
    token("'unterminated", gtStringLit),
    token("\"test\nnext", gtStringLit),
    token("\"test\rnext", gtStringLit),
    token(">>", gtOperator, 2),
  ]

suite "syntax_shelllike - shared tokenizer":
  for mode in [shellMode, fishMode, zshMode]:
    test "keywords [" & mode.name & "]":
      mode.checkCases(shellKeywordCases, [shellMode, fishMode, zshMode])

    test "identifiers [" & mode.name & "]":
      mode.checkCases(shellIdentifierCases, [shellMode, fishMode, zshMode])

    test "operators [" & mode.name & "]":
      mode.checkCases(shellOperatorCases, [shellMode, fishMode, zshMode])

    test "punctuation [" & mode.name & "]":
      mode.checkCases(shellPunctuationCases, [shellMode, fishMode, zshMode])

    test "strings [" & mode.name & "]":
      mode.checkCases(shellStringCases, [shellMode, fishMode, zshMode])

  for mode in [shellMode, zshMode]:
    test "builtins [" & mode.name & "]":
      mode.checkCases(shellBuiltinCases, [shellMode, zshMode])

    test "numbers [" & mode.name & "]":
      mode.checkCases(shellNumberCases, [shellMode, zshMode])

  for mode in [shellMode, fishMode]:
    test "comments [" & mode.name & "]":
      mode.checkCases(shellCommentCases, [shellMode, fishMode])

    test "whitespace and EOF [" & mode.name & "]":
      mode.checkCases(shellWhitespaceCases, [shellMode, fishMode])

    test "edge cases [" & mode.name & "]":
      mode.checkCases(shellEdgeCases, [shellMode, fishMode])

suite "syntax_shelllike - shared keyword tables":
  test "the reserved words smartIndent reads commands or a name after":
    check shellLeads(sdShell, {wrCommand, wrTime, wrCoproc}) ==
      @["if", "then", "else", "elif", "while", "until", "do", "time", "coproc"]
    check shellLeads(sdZsh, {wrCommand, wrTime, wrCoproc}) ==
      @[
        "if", "then", "else", "elif", "while", "until", "do", "time", "coproc", "always"
      ]
    check shellLeads(sdShell, {wrFunctionName, wrCoproc}) == @["coproc", "function"]
    check shellLeads(sdZsh, {wrFunctionName, wrCoproc}) == @["function"]

  for mode in [shellMode, zshMode]:
    test "keyword table contains bracket keywords [" & mode.name & "]":
      for word in ["[", "]", "{", "}"]:
        check word in mode.keywords

  for mode in [fishMode, zshMode]:
    test "keyword table contains boolean values [" & mode.name & "]":
      for word in ["true", "false"]:
        check word in mode.keywords

suite "syntax_shelllike - shared complete code":
  for mode in [shellMode, fishMode]:
    test "command with comment [" & mode.name & "]":
      let kinds = mode.tokenKinds("echo hello # this is a comment")
      check (if mode.name == "fish": gtKeyword else: gtBuiltin) in kinds
      check gtIdentifier in kinds
      check gtComment in kinds

    test "pipeline [" & mode.name & "]":
      let kinds = mode.tokenKinds("ls | grep foo")
      check gtIdentifier in kinds
      check gtOperator in kinds

    test "redirection [" & mode.name & "]":
      let kinds = mode.tokenKinds("echo hello > file.txt")
      check (if mode.name == "fish": gtKeyword else: gtBuiltin) in kinds
      check gtIdentifier in kinds
      check gtOperator in kinds

    test "comment after code [" & mode.name & "]":
      var g: GeneralTokenizer
      g.initGeneralTokenizer("x # comment")
      mode.nextToken(g)
      check g.kind == (if mode.name == "fish": gtIdentifier else: gtFunctionName)
      mode.nextToken(g)
      check g.kind == gtWhitespace
      mode.nextToken(g)
      check g.kind == gtComment

suite "syntax_shelllike - what a parenthesis opens":
  type Form = tuple[modes: seq[SyntaxMode], text: string]

  proc roles(
      mode: SyntaxMode, text: string
  ): tuple[commands: seq[string], contexts: string] =
    ## The words colored as commands, and the contexts left open.
    var g: GeneralTokenizer
    g.initGeneralTokenizer(text)
    while true:
      mode.nextToken(g)
      if g.kind == gtEof:
        break
      if g.kind == gtFunctionName:
        result.commands.add text[g.start ..< g.start + g.length]
    result.contexts = g.lang.shell.contexts

  let
    both = @[shellMode, zshMode]
    bash = @[shellMode]
    zsh = @[zshMode]
    # Each is valid in its shells, and names no command but `ls`.
    forms: seq[Form] = @[
      # A parenthesis within a word, which takes what Bash does as text.
      (bash, "[[ $l =~ ^([^;]+) ]] && ls"),
      (bash, "[[ $l =~ ^([^&]*)&&x ]]; ls"),
      (bash, "[[ a =~ (a<<b) ]]; ls"),
      (bash, "[[ a == @(;|&) ]]; ls"),
      (bash, "x=\"$([[ $l =~ ^([^;]+) ]] && echo \"it's\")\"; ls"),
      (both, "[[ a =~ ^(a b)$ ]]; ls"),
      # Parentheses around terms.
      (both, "[[ ( -f a && -f b ) || -f c ]]; ls"),
      (both, "[[ ((-f a) && -f b) ]]; ls"),
      (both, "x=\"$([[ ( -f a &&\n  -f b ) ]] && echo \"it's\")\"; ls"),
      (both, "x=$(if [[ ( a == b ||\nc == d ) ]]; then ls; fi)"),
      # `((` in a test is no arithmetic.
      (both, "[[ $x =~ (([0-9]+)\\.){3} ]] && ls"),
      (both, "[[ $x =~ ((a)|b)c ]]; ls"),
      (zsh, "[[ $x = ((a|b)c|d)e ]]; ls"),
      # It is one right after a reserved word.
      (bash, "for((i=1;i<100;i<<=1)); do echo $i; done; ls"),
      (bash, "if((x<<1)); then ls; fi"),
      (bash, "while((i<10)); do ls; done"),
      (both, "for ((i=0;i<3;i++)); do ls; done"),
      (both, "time((1)); ls"),
      # An array's and a loop's words.
      (both, "x=\\\n(a b) ls"),
      (both, "local -a x=(a b) y=(c d); ls"),
      (both, "x[1]=(a b); ls"),
      (zsh, "files=( (#i)foo* bar\nbaz\n)\nls"),
      (zsh, "files=( (foo|bar)*.txt x ) ls"),
      (zsh, "files=((foo|bar)*.txt x) ls"),
      (zsh, "for f ( (a|b)*.c d ) ls"),
      (zsh, "print -l foo=(a|b)* x; ls"),
      # A `case` pattern that starts with a group.
      (zsh, "case $x in (linux|darwin)*) ls;; (#i)foo) ls;; esac"),
      (zsh, "case $x in (a|b)(c|d)) ls;; (a|b) |c) ls;; esac"),
      (zsh, "x=$(case $x in (a|b)*) ls;; (c) ls;; esac)"),
      (both, "case $x in (a|b) ls;; (c) ls;; esac"),
      # A brace in a test or an array.
      (both, "x=$([[ $x == {* ]] && ls)"),
      (both, "x=$(x=( {/usr,}/bin ) ls)"),
      (both, "x=${y:-$( { ls; } )}; ls"),
      # A `${ }` has no arithmetic of its own.
      (zsh, "x=${y//(#b)((a)#)/z}; ls"),
    ]

  for mode in both:
    test "valid forms color no word as a command and close [" & mode.name & "]":
      for form in forms:
        if mode.name notin form.modes.mapIt(it.name):
          continue
        checkpoint form.text
        let (commands, contexts) = mode.roles(form.text)
        check commands.len > 0
        check commands.allIt(it == "ls")
        check contexts == ""

    test "a `#` starts a comment only where a word starts [" & mode.name & "]":
      check gtComment notin mode.tokenKinds("echo $(ls)#b")
      check gtComment notin mode.tokenKinds("ls a\\\n#b")
      check gtComment in mode.tokenKinds("(ls)#b")
      check gtComment in mode.tokenKinds("ls;#b")
      check gtComment in mode.tokenKinds("ls \\\n#b")

    test "what is left unfinished ends at the next command [" & mode.name & "]":
      for text in [
        "case $a in\na) x=(b ;;\nesac\nls", "if (( x > 1\nthen\n  ls\nfi\nls",
        "x=$(( 1 + \ndone\nls",
      ]:
        checkpoint text
        check mode.roles(text).commands[^1] == "ls"

    test "digits of a word, a parameter and a descriptor [" & mode.name & "]":
      check mode.roles("gcc-12>log").commands == @["gcc", "-", "12"]
      check mode.roles("7z>x a").commands == @["7z"]
      check mode.roles("2>x a").commands == @["a"]
      check mode.roles("$1 foo").commands.len == 0

  test "Bash drops a test its regex leaves open":
    let kinds = shellMode.tokenKinds("if [[ $x =~ ^(a|b)$\nthen")
    check kinds[^1] == gtKeyword

  test "Zsh's `#` and `<->` globs":
    # The code of a character, where Bash takes no `#`.
    check gtComment notin zshMode.tokenKinds("(( x + #y ))")
    for text in [
      "[[ $v = <-># ]] && ls", "[[ $l = (|*[^x])('y')#'z' ]]; ls",
      "[[ $l != top(:[a-z]#func|)# ]]; ls", "cat <1-9>(.); ls",
    ]:
      checkpoint text
      let (commands, contexts) = zshMode.roles(text)
      check commands[^1] == "ls"
      check contexts == ""
      check gtComment notin zshMode.tokenKinds(text)
    check zshMode.roles("cat >(ls)").commands == @["cat", "ls"]

  test "a substitution ends where its parentheses balance":
    # Whatever is left unfinished in it, as that is a guess.
    const Pieces = [
      "!(a|\nb)", "*(.\nN)", "[[ $x == @(a|\n b) ]]", "a=(b\nc)", "a=(b | c)",
      "builtin local -a y=(a\nb)", "$(( total -\n done ))", "(( x[1\nfi ))",
      "[[ ( -f a ;\n b ) ]]", "(a; b)", "f() { c; }", "[[ -f a\nthen", "^(a;b)",
    ]
    for mode in [shellMode, zshMode]:
      for first in Pieces:
        for second in Pieces:
          for separator in [" ", "; ", "\n"]:
            let text =
              "x=\"$(" & first & separator & second & " \"it's\")\"; y=`" & first &
              "`; ls"
            checkpoint mode.name & ": " & text
            let (commands, contexts) = mode.roles(text)
            check commands[^1] == "ls"
            check contexts == ""

suite "syntax_shelllike - where a word is reserved":
  proc keywordsAt(mode: SyntaxMode, text: string): seq[int] =
    ## Where the keywords of `text` start.
    var g: GeneralTokenizer
    g.initGeneralTokenizer(text)
    while true:
      mode.nextToken(g)
      if g.kind == gtEof:
        break
      if g.kind == gtKeyword:
        result.add g.start

  test "Bash's reserved words in every slot":
    for form in BashReservedForms:
      checkpoint form.text
      check form.position in shellMode.keywordsAt(form.text)

  test "Zsh's reserved words in every slot":
    for form in ZshReservedForms:
      checkpoint form.text
      check form.position in zshMode.keywordsAt(form.text)

  test "Zsh's braces need no blank next to them":
    for form in ZshReservedForms:
      let
        # Only the last `}` of a word is one of its own: not `{{ x a}}`.
        blank = if form.text.endsWith(")}"): " " else: ""
        text = "{" & form.text & blank & "}"
      checkpoint text
      let keywords = zshMode.keywordsAt(text)
      check 0 in keywords
      check form.position + 1 in keywords
      check text.high in keywords

  for mode in [shellMode, zshMode]:
    test "a `!` before a subshell is an operator [" & mode.name & "]":
      for code in ["!(ls)", "! (ls)", "if !(ls); then"]:
        checkpoint code
        check mode.kindOf(code, "!") == gtOperator
        check mode.kindOf(code, "ls") == gtFunctionName

    test "a glob's brackets are not a subscript's [" & mode.name & "]":
      for code in ["ls x2[a-c]", "case x in 1[a-c]) ;; esac", "[[ $x =~ y[a-c] ]]"]:
        checkpoint code
        check ("[", gtNone) in mode.tokens(code)
        check mode.kindOf(code, "-") == gtNone
      for code in [
        "x[a-c]=1", "x[a-c]+=1", "local x[a-c]=1", "echo ${x[a-c]}", "(( x[a-c] ))",
        "echo $x[a-c]",
      ]:
        checkpoint code
        check mode.kindOf(code, "[") == gtKeyword
        check mode.kindOf(code, "-") == gtOperator

    test "parentheses left open stop nesting at a depth [" & mode.name & "]":
      proc depthAfter(code: string): int =
        var g: GeneralTokenizer
        g.initGeneralTokenizer(code)
        while true:
          mode.nextToken(g)
          if g.kind == gtEof:
            return g.lang.shell.contexts.len

      let many = "(".repeat(4 * MaxFrameDepth)
      for head in ["[[ $x =~ ", "x=$( ", "((", "ls a*", "case x in ("]:
        checkpoint head
        check depthAfter(head & many) <= MaxFrameDepth
        # Strings and substitutions still open there.
        let inner = mode.tokens(head & many & " \"a b\" $(ls)")
        check inner[^1] == (")", gtPunctuation)
        check ("\"a b\"", gtStringLit) in inner

    test "parentheses nested deep close again [" & mode.name & "]":
      let
        opened = "(".repeat(200)
        closed = ")".repeat(200)
      check mode.kindOf("[[ $x =~ " & opened & "a" & closed & " ]]; ls", "ls") ==
        gtFunctionName
      check mode.kindOf("((" & opened & "1" & closed & ")); ls", "ls") == gtFunctionName
