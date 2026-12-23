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

import ../src/moepkg/syntax/[tokenizer, syntax_zsh]

suite "syntax_zsh - zshKeywords constant":
  test "zshKeywords contains control flow keywords":
    check "if" in zshKeywords
    check "then" in zshKeywords
    check "elif" in zshKeywords
    check "else" in zshKeywords
    check "fi" in zshKeywords
    check "case" in zshKeywords
    check "esac" in zshKeywords
    check "for" in zshKeywords
    check "while" in zshKeywords
    check "until" in zshKeywords
    check "do" in zshKeywords
    check "done" in zshKeywords
    check "in" in zshKeywords
    check "select" in zshKeywords

  test "zshKeywords contains definition keywords":
    check "function" in zshKeywords
    check "local" in zshKeywords
    check "declare" in zshKeywords
    check "typeset" in zshKeywords
    check "readonly" in zshKeywords
    check "export" in zshKeywords
    check "integer" in zshKeywords
    check "float" in zshKeywords

  test "zshKeywords contains builtin commands":
    check "echo" in zshKeywords
    check "print" in zshKeywords
    check "printf" in zshKeywords
    check "read" in zshKeywords
    check "cd" in zshKeywords
    check "exit" in zshKeywords
    check "return" in zshKeywords
    check "break" in zshKeywords
    check "continue" in zshKeywords
    check "test" in zshKeywords
    check "eval" in zshKeywords
    check "exec" in zshKeywords
    check "source" in zshKeywords
    check "alias" in zshKeywords
    check "unalias" in zshKeywords
    check "set" in zshKeywords
    check "unset" in zshKeywords
    check "shift" in zshKeywords
    check "history" in zshKeywords
    check "type" in zshKeywords
    check "time" in zshKeywords
    check "trap" in zshKeywords

  test "zshKeywords contains zsh-specific keywords":
    check "autoload" in zshKeywords
    check "bindkey" in zshKeywords
    check "compdef" in zshKeywords
    check "compinit" in zshKeywords
    check "emulate" in zshKeywords
    check "fpath" in zshKeywords
    check "nocorrect" in zshKeywords
    check "noglob" in zshKeywords
    check "setopt" in zshKeywords
    check "unsetopt" in zshKeywords
    check "vared" in zshKeywords
    check "whence" in zshKeywords
    check "which" in zshKeywords
    check "zcompile" in zshKeywords
    check "zle" in zshKeywords
    check "zmodload" in zshKeywords
    check "zparseopts" in zshKeywords
    check "zstyle" in zshKeywords

suite "syntax_zsh - zshNextToken zsh-specific keywords":
  test "autoload keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("autoload")
    g.zshNextToken()
    check g.kind == gtBuiltin
    check g.length == 8

  test "setopt keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("setopt")
    g.zshNextToken()
    check g.kind == gtBuiltin
    check g.length == 6

  test "unsetopt keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("unsetopt")
    g.zshNextToken()
    check g.kind == gtBuiltin
    check g.length == 8

  test "bindkey keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("bindkey")
    g.zshNextToken()
    check g.kind == gtBuiltin
    check g.length == 7

  test "zstyle keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("zstyle")
    g.zshNextToken()
    check g.kind == gtBuiltin
    check g.length == 6

  test "compdef keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("compdef")
    g.zshNextToken()
    check g.kind == gtBuiltin
    check g.length == 7

  test "compinit keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("compinit")
    g.zshNextToken()
    check g.kind == gtBuiltin
    check g.length == 8

  test "emulate keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("emulate")
    g.zshNextToken()
    check g.kind == gtBuiltin
    check g.length == 7

  test "zmodload keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("zmodload")
    g.zshNextToken()
    check g.kind == gtBuiltin
    check g.length == 8

  test "zle keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("zle")
    g.zshNextToken()
    check g.kind == gtBuiltin
    check g.length == 3

  test "typeset keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("typeset")
    g.zshNextToken()
    check g.kind == gtKeyword
    check g.length == 7

  test "integer keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("integer")
    g.zshNextToken()
    check g.kind == gtKeyword
    check g.length == 7

  test "float keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("float")
    g.zshNextToken()
    check g.kind == gtKeyword
    check g.length == 5

suite "syntax_zsh - zshNextToken identifiers":
  test "simple identifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("myvar")
    g.zshNextToken()
    check g.kind == gtFunctionName
    check g.length == 5

  test "uppercase identifier":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("MYCONST")
    g.zshNextToken()
    check g.kind == gtFunctionName
    check g.length == 7

suite "syntax_zsh - zshNextToken numbers":
  test "simple decimal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("42")
    g.zshNextToken()
    check g.kind == gtDecNumber
    check g.length == 2

  test "single digit zero":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0")
    g.zshNextToken()
    check g.length == 1

  test "large number":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("123456789")
    g.zshNextToken()
    check g.kind == gtDecNumber
    check g.length == 9

suite "syntax_zsh - zshNextToken escape sequences":
  test "escape in double quoted string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"a\\$b\"")
    g.zshNextToken()
    check g.kind == gtStringLit
    g.zshNextToken()
    check g.kind == gtEscapeSequence

  test "hex escape in string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$'\\xFF'")
    g.zshNextToken() # $
    g.zshNextToken()
    check g.kind == gtStringLit
    g.zshNextToken()
    check g.kind == gtEscapeSequence

  test "numeric escape in string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$'\\123'")
    g.zshNextToken() # $
    g.zshNextToken()
    check g.kind == gtStringLit
    g.zshNextToken()
    check g.kind == gtEscapeSequence

suite "syntax_zsh - zshNextToken comments":
  test "line comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("# this is a comment")
    g.zshNextToken()
    check g.kind == gtComment

  test "empty comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#")
    g.zshNextToken()
    check g.kind == gtComment

  test "comment after code":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("set # set var")
    g.zshNextToken()
    check g.kind == gtBuiltin
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtComment

suite "syntax_zsh - zshNextToken whitespace":
  test "single space":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(" ")
    g.zshNextToken()
    check g.kind == gtWhitespace
    check g.length == 1

  test "multiple spaces":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("   ")
    g.zshNextToken()
    check g.kind == gtWhitespace
    check g.length == 3

  test "tab whitespace":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\t")
    g.zshNextToken()
    check g.kind == gtWhitespace
    check g.length == 1

suite "syntax_zsh - complex code":
  test "if then fi block":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("if [ -f /etc/zshrc ]; then source /etc/zshrc; fi")
    g.zshNextToken()
    check g.kind == gtKeyword # if
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtKeyword # [

  test "for loop":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("for f in *.zsh; do source $f; done")
    g.zshNextToken()
    check g.kind == gtKeyword # for
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtIdentifier # f
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtKeyword # in

  test "function definition":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("function greet { echo hello }")
    g.zshNextToken()
    check g.kind == gtKeyword # function
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtFunctionName # greet
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtKeyword # {

  test "autoload statement":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("autoload -Uz compinit")
    g.zshNextToken()
    check g.kind == gtBuiltin # autoload
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtNone # -
    g.zshNextToken()
    check g.kind == gtIdentifier # Uz
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtIdentifier # compinit

  test "setopt statement":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("setopt AUTO_CD")
    g.zshNextToken()
    check g.kind == gtBuiltin # setopt
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtIdentifier # AUTO_CD

  test "zstyle statement":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("zstyle ':completion:*' menu select")
    g.zshNextToken()
    check g.kind == gtBuiltin # zstyle
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtStringLit # ':completion:*'

  test "case esac block":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("case $1 in start) echo go;; esac")
    g.zshNextToken()
    check g.kind == gtKeyword # case
    g.zshNextToken()
    check g.kind == gtWhitespace
    g.zshNextToken()
    check g.kind == gtOperator # $
    g.zshNextToken()
    check g.kind == gtDecNumber # 1

suite "syntax_zsh - glob flags":
  test "`(#i)` is a glob flag, not a comment":
    var g: GeneralTokenizer
    let text = "x=\"$(ls (#i)*.txt)\"\nls"
    g.initGeneralTokenizer(text)
    var comments = 0
    while true:
      g.zshNextToken()
      if g.kind == gtEof:
        break
      if g.kind == gtComment:
        inc comments
    check comments == 0
    check g.lang.shell.contexts == ""

suite "syntax_zsh - process substitution":
  proc kinds(text: string): seq[(TokenClass, string)] =
    var g: GeneralTokenizer
    g.initGeneralTokenizer(text)
    while true:
      g.zshNextToken()
      if g.kind == gtEof:
        break
      if g.kind != gtWhitespace:
        result.add (g.kind, text[g.start ..< g.start + g.length])

  test "a heredoc in `=( )` ends with the substitution":
    check kinds("diff =(cat <<EOF\nx\nEOF) y\nls")[^4 .. ^1] ==
      @[
        (gtKeyword, "EOF"),
        (gtPunctuation, ")"),
        (gtIdentifier, "y"),
        (gtFunctionName, "ls"),
      ]

  test "an `=(` inside a word is not a process substitution":
    # Zsh rejects the redirection in the array, which drops it there.
    check kinds("arr=(cat <<EOF\nx\nEOF)\nEOF\nls")[^2 .. ^1] ==
      @[(gtKeyword, "EOF"), (gtFunctionName, "ls")]

  test "paths, options and globs are words, not operators":
    check kinds("source ~/.zshrc") ==
      @[
        (gtBuiltin, "source"),
        (gtNone, "~/"),
        (gtPunctuation, "."),
        (gtIdentifier, "zshrc"),
      ]
    check kinds("print -l **/*.nim") ==
      @[
        (gtBuiltin, "print"),
        (gtNone, "-"),
        (gtIdentifier, "l"),
        (gtNone, "**/*"),
        (gtPunctuation, "."),
        (gtIdentifier, "nim"),
      ]
    check kinds("ls (#i)*.TXT >/dev/null")[0 .. 8] ==
      @[
        (gtFunctionName, "ls"),
        (gtPunctuation, "("),
        (gtPunctuation, "#"),
        (gtIdentifier, "i"),
        (gtPunctuation, ")"),
        (gtNone, "*"),
        (gtPunctuation, "."),
        (gtIdentifier, "TXT"),
        (gtOperator, ">"),
      ]
    check (gtOperator, "/") in kinds("echo $((a / b))")

  test "Zsh's own redirections are whole operators":
    for op in [">!", ">>!", ">>|", "&>|", "&>!", ">&|", ">>&", ">>&!", "&>>|"]:
      check kinds("cmd " & op & " f") ==
        @[(gtFunctionName, "cmd"), (gtOperator, op), (gtIdentifier, "f")]
    check kinds("cmd &!") == @[(gtFunctionName, "cmd"), (gtOperator, "&!")]

suite "syntax_zsh - words by where they stand":
  proc kinds(text: string): seq[(TokenClass, string)] =
    var g: GeneralTokenizer
    g.initGeneralTokenizer(text)
    while true:
      g.zshNextToken()
      if g.kind == gtEof:
        break
      if g.kind != gtWhitespace:
        result.add (g.kind, text[g.start ..< g.start + g.length])

  test "a lone `}` is one anywhere, a `{` where a command may start":
    check kinds("f() { echo hi }")[^1] == (gtKeyword, "}")
    check kinds("if [[ x ]] { a }")[^3 .. ^1] ==
      @[(gtKeyword, "{"), (gtFunctionName, "a"), (gtKeyword, "}")]
    check kinds("echo { foo")[^2 .. ^1] == @[(gtNone, "{"), (gtIdentifier, "foo")]
    check kinds("for x in a b { echo }")[^3 .. ^2] ==
      @[(gtNone, "{"), (gtIdentifier, "echo")]
    check kinds("while (( x )) { a }")[^3] == (gtKeyword, "{")
    check kinds("repeat 3 { a }")[^3] == (gtKeyword, "{")

  test "reserved words follow a `}`, an anonymous function takes arguments":
    check kinds("if [[ -f x ]] { echo a } else { echo b }")[12] == (gtKeyword, "else")
    check kinds("() { echo $1 } a b")[^2 .. ^1] ==
      @[(gtIdentifier, "a"), (gtIdentifier, "b")]
    check kinds("if [[ x ]] echo hi")[^2] == (gtBuiltin, "echo")

  test "`repeat` takes a count, then a command":
    check kinds("repeat 3 do echo hi; done")[2 .. 4] ==
      @[(gtKeyword, "do"), (gtBuiltin, "echo"), (gtIdentifier, "hi")]
    check kinds("repeat 3 echo hi")[2] == (gtBuiltin, "echo")

  test "a glob's `((` is no arithmetic":
    check kinds("ls *((#i)a) b | wc")[^3 .. ^1] ==
      @[(gtIdentifier, "b"), (gtOperator, "|"), (gtFunctionName, "wc")]
    check kinds("case x in a) b;| c) d;; esac")[6] == (gtPunctuation, ";|")

  test "a loop's list and a glob starting a word":
    check kinds("for x (a b) echo $x")[3 .. 6] ==
      @[
        (gtIdentifier, "a"),
        (gtIdentifier, "b"),
        (gtPunctuation, ")"),
        (gtBuiltin, "echo"),
      ]
    check kinds("ls (a|b) | wc")[^1] == (gtFunctionName, "wc")
    check kinds("f () { ls }")[^2] == (gtFunctionName, "ls")

  test "reserved words of Zsh's own":
    check kinds("noglob ls")[1] == (gtFunctionName, "ls")
    check kinds("foreach x (a) ls; end")[^1] == (gtKeyword, "end")
    check kinds("zstyle :x menu select")[^1] == (gtIdentifier, "select")

  test "`case x {` takes patterns, and `always` follows a `}`":
    check kinds("case $x {\n  a) ls ;;\n}")[3 .. 5] ==
      @[(gtKeyword, "{"), (gtIdentifier, "a"), (gtPunctuation, ")")]
    check kinds("case $x {\n  a) ls ;;\n}")[^1] == (gtKeyword, "}")
    check kinds("{ ls } always { echo }")[3 .. 4] ==
      @[(gtKeyword, "always"), (gtKeyword, "{")]
    check kinds("echo always")[^1] == (gtIdentifier, "always")
    check kinds("coproc foo")[^1] == (gtFunctionName, "foo")
    check kinds("time -p")[^1] == (gtFunctionName, "p")

  test "words in a `${ }` take no roles, around a glob flag too":
    check kinds("echo ${x/(#b)(a)/y} rest")[^1] == (gtIdentifier, "rest")
    check (gtIdentifier, "a") in kinds("echo ${x/(#b)(a)/y} rest")

  test "`for` and `function` take more names":
    check kinds("for a b (x y) echo $a")[^3] == (gtBuiltin, "echo")
    check kinds("for a b in 1 2; do ls; done")[3] == (gtKeyword, "in")
    check kinds("foreach a b (x y)\n  ls\nend")[^2] == (gtFunctionName, "ls")
    check kinds("function foo bar { ls }")[1 .. 4] ==
      @[
        (gtFunctionName, "foo"),
        (gtFunctionName, "bar"),
        (gtKeyword, "{"),
        (gtFunctionName, "ls"),
      ]
    check kinds("function foo bar () { ls }")[^2] == (gtFunctionName, "ls")
    check kinds("function -T foo { ls }")[^2] == (gtFunctionName, "ls")
    check kinds("function foo\n{ ls }")[^2] == (gtFunctionName, "ls")
    check kinds("for x\nin a b\ndo ls; done")[2] == (gtKeyword, "in")

  test "a `[[ ]]` goes on over any line break, an array over a `;`":
    check kinds("[[ $a\n== 1 ]] && ls")[^1] == (gtFunctionName, "ls")
    check kinds("if [[ -f x\nthen")[^1] == (gtIdentifier, "then")
    check kinds("a=(x ; y) ls")[^4 .. ^1] ==
      @[
        (gtPunctuation, ";"),
        (gtIdentifier, "y"),
        (gtPunctuation, ")"),
        (gtFunctionName, "ls"),
      ]
    check kinds("for a (x ; y) ls")[^1] == (gtFunctionName, "ls")

  test "a loop's body and a function's may start on the next line":
    for text in [
      "for i\nls", "for i j\nls", "select i\nls", "for i\n(ls)", "function f\nls",
      "function f g\nls", "function\nls",
    ]:
      checkpoint text
      check (gtFunctionName, "ls") in kinds(text)
    check kinds("for i\nin a b; do ls; done")[2] == (gtKeyword, "in")
    check kinds("for i echo\nls")[2] == (gtIdentifier, "echo")

  test "several functions defined at once":
    check kinds("a b() { ls }")[4 .. 6] ==
      @[(gtKeyword, "{"), (gtFunctionName, "ls"), (gtKeyword, "}")]

  test "a `case`'s word in parentheses, and a `;` before its `in`":
    for text in ["case ($x) in\n(a) ls;; esac", "case $x; in\n a) ls;; esac"]:
      checkpoint text
      check (gtKeyword, "in") in kinds(text)
      check (gtIdentifier, "a") in kinds(text)
      check (gtFunctionName, "ls") in kinds(text)

  test "a `}` nothing in its word opened ends the word":
    check kinds("f() {echo foo}")[3 .. 6] ==
      @[(gtKeyword, "{"), (gtBuiltin, "echo"), (gtIdentifier, "foo"), (gtKeyword, "}")]
    check kinds("{ ls \"$@\"}; ls")[^3] == (gtKeyword, "}")
    check kinds("{ if a; then b; fi}")[^2 .. ^1] ==
      @[(gtKeyword, "fi"), (gtKeyword, "}")]
    for text in [
      "ls {a,b} c", "ls {} c", "ls a{b,c}d c", "ls {1..$(a {b})} c", "ls \\} c",
      "ls a(b}) c",
    ]:
      checkpoint text
      check (gtKeyword, "}") notin kinds(text)
    # A value keeps its `}`, and a function's name its braces.
    check (gtKeyword, "}") notin kinds("x=1} ls")
    check (gtKeyword, "{") notin kinds("function {a}")

  test "a `}` is a word of its own only where it ends one":
    check kinds("{ ls }b }")[^2 .. ^1] == @[(gtIdentifier, "b"), (gtKeyword, "}")]
    check (gtFunctionName, "ls") in kinds("2>a}b ls")
    check kinds("{ { ls }}")[^2 .. ^1] == @[(gtKeyword, "}"), (gtKeyword, "}")]
    check kinds("{ { ls {a}} }")[^2 .. ^1] == @[(gtKeyword, "}"), (gtKeyword, "}")]
    check (gtFunctionName, "foo") in kinds("echo a}[[ ls\nfoo")
    check (gtKeyword, "}") notin kinds("case x in a}b) ls;; esac")

  test "a `]]` ends its test before a `}`":
    let found = kinds("f() { [[ -n $x ]]}\ng() {\n  ls foo\n  if a\n  then b\n  fi\n}")
    for token in [
      (gtFunctionName, "g"),
      (gtFunctionName, "ls"),
      (gtKeyword, "if"),
      (gtKeyword, "then"),
      (gtKeyword, "fi"),
    ]:
      checkpoint $token
      check token in found

  test "a line continuation ends a `case` pattern's parenthesis":
    for lineBreak in ["\n", "\r\n"]:
      check (gtFunctionName, "ls") in
        kinds("case $x in (a)\\" & lineBreak & " ls;; esac")

  test "an assignment before a command is one where Zsh reads it so":
    # What `LEFT=1 echo` does in Zsh 5.9.
    for left in [
      "a", "_a", "a1", "1", "12", "a[1]", "a['\\[']", "a[\\[]", "a[$b]", "a[${b}]",
      "a[$((1+1))]", "a[b[1]]", "a[(i)x]", "a[1,2]",
    ]:
      for op in ["=", "+="]:
        checkpoint left & op
        check (gtBuiltin, "echo") in kinds(left & op & "1 echo")
    for left in ["1[1]", "a-b", "a.b", "a[1]b", "a[\"]\"]"]:
      for op in ["=", "+="]:
        checkpoint left & op
        check (gtIdentifier, "echo") in kinds(left & op & "1 echo")
    check kinds("3=foo print hi") ==
      @[
        (gtDecNumber, "3"),
        (gtOperator, "="),
        (gtIdentifier, "foo"),
        (gtBuiltin, "print"),
        (gtIdentifier, "hi"),
      ]

  test "a comment line below an unfinished `((` is one":
    let found = kinds("(( i += 1 )\n# it's\nls")
    check (gtComment, "# it's") in found
    # The code of a character.
    check (gtPunctuation, "#") in kinds("(( x =\n#y ))")

  test "a comment in subshells that start with `((` is one":
    check (gtComment, "# it's") in kinds("((echo a) # it's\n)\nls")
    for open in ["((echo a) ", "x=$((echo a) ", "((echo a; echo b\t", "((echo a; "]:
      checkpoint open
      check (gtComment, "#it's") in kinds(open & "#it's\n)\nls")
    # The code of a character, where a value may stand.
    for open in ["(( ", "(( x = ", "(( x, ", "(( x ? ", "(( ( ", "(( ! ", "(( [#16] "]:
      checkpoint open
      check (gtPunctuation, "#") in kinds(open & "#y ))")

  test "Zsh's own builtins are colored as one":
    for word in ["unfunction", "rehash", "where", "compadd", "print"]:
      check kinds(word)[0] == (gtBuiltin, word)
    for word in ["mapfile", "shopt"]:
      check kinds(word)[0] == (gtFunctionName, word)

  test "a variable's name after expansion flags is no command":
    for flags in ["=", "~", "^", "+", "#", "==", "~~", "=~", "=+", "=#"]:
      for name in ["cmd", "1"]:
        checkpoint flags & name
        let found = kinds("$" & flags & name & " a; ls")
        check found[0] == (gtOperator, "$" & flags)
        check found[1][0] == (if name == "1": gtDecNumber else: gtIdentifier)
        check found[2] == (gtIdentifier, "a")
        check found[^1] == (gtFunctionName, "ls")
    check kinds("$(($~x + 1)); ls")[^1] == (gtFunctionName, "ls")

  proc kindOf(text, word: string): TokenClass =
    ## The class of the first token that is `word`.
    for (kind, s) in kinds(text):
      if s == word:
        return kind
    raise newException(KeyError, word & " not in " & text)

  test "no compound command follows `noglob` or `nocorrect`":
    for word in ["noglob", "nocorrect"]:
      checkpoint word
      check kindOf(word & " if", "if") == gtFunctionName
      check kindOf(word & " end", "end") == gtFunctionName
      check kindOf(word & " echo x", "echo") == gtBuiltin
      check kindOf(word & " export A=1", "export") == gtKeyword
      check kindOf(word & " A=1 ls", "ls") == gtFunctionName

  test "few words are reserved after an assignment, unlike a redirection":
    check kindOf("a=1 time y", "time") == gtFunctionName
    check kindOf(">x time y", "time") == gtKeyword
    for word in ["private", "integer", "noglob", "nocorrect"]:
      checkpoint word
      check kindOf("a=1 " & word & " y", word) == gtKeyword
    check kindOf("{ a=1 }", "}") == gtKeyword

  test "`private` declares arrays over lines":
    let code = "private -a x=(\n  y\n)\nls"
    check kindOf(code, "private") == gtKeyword
    check kindOf(code, "y") == gtIdentifier
    check kindOf(code, "ls") == gtFunctionName
