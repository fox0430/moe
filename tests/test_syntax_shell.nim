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

import ../src/moepkg/syntax/[tokenizer, syntax_shell]

suite "syntax_shell - shellKeywords constant":
  test "shellKeywords contains control flow keywords":
    check "if" in shellKeywords
    check "then" in shellKeywords
    check "else" in shellKeywords
    check "elif" in shellKeywords
    check "fi" in shellKeywords
    check "case" in shellKeywords
    check "esac" in shellKeywords
    check "for" in shellKeywords
    check "while" in shellKeywords
    check "until" in shellKeywords
    check "do" in shellKeywords
    check "done" in shellKeywords
    check "in" in shellKeywords
    check "select" in shellKeywords

  test "shellKeywords contains definition keywords":
    check "function" in shellKeywords
    check "alias" in shellKeywords
    check "unalias" in shellKeywords

  test "shellKeywords contains variable keywords":
    check "local" in shellKeywords
    check "declare" in shellKeywords
    check "typeset" in shellKeywords
    check "export" in shellKeywords
    check "readonly" in shellKeywords
    check "unset" in shellKeywords

  test "shellKeywords contains builtin commands":
    check "echo" in shellKeywords
    check "printf" in shellKeywords
    check "print" in shellKeywords
    check "read" in shellKeywords
    check "cd" in shellKeywords
    check "chdir" in shellKeywords
    check "pwd" in shellKeywords
    check "exit" in shellKeywords
    check "return" in shellKeywords
    check "break" in shellKeywords
    check "continue" in shellKeywords
    check "shift" in shellKeywords
    check "test" in shellKeywords
    check "eval" in shellKeywords
    check "exec" in shellKeywords
    check "source" in shellKeywords

  test "shellKeywords contains job control keywords":
    check "bg" in shellKeywords
    check "fg" in shellKeywords
    check "jobs" in shellKeywords
    check "kill" in shellKeywords
    check "wait" in shellKeywords
    check "disown" in shellKeywords
    check "suspend" in shellKeywords
    check "stop" in shellKeywords

  test "shellKeywords contains directory stack commands":
    check "pushd" in shellKeywords
    check "popd" in shellKeywords
    check "dirs" in shellKeywords

  test "shellKeywords contains shell options and history":
    check "set" in shellKeywords
    check "shopt" in shellKeywords
    check "history" in shellKeywords
    check "fc" in shellKeywords

  test "shellKeywords contains completion keywords":
    check "compgen" in shellKeywords
    check "complete" in shellKeywords

  test "shellKeywords contains other builtins":
    check "builtin" in shellKeywords
    check "command" in shellKeywords
    check "enable" in shellKeywords
    check "hash" in shellKeywords
    check "help" in shellKeywords
    check "let" in shellKeywords
    check "time" in shellKeywords
    check "times" in shellKeywords
    check "trap" in shellKeywords
    check "type" in shellKeywords
    check "ulimit" in shellKeywords
    check "umask" in shellKeywords
    check "whence" in shellKeywords
    check "getopts" in shellKeywords
    check "bind" in shellKeywords

  test "shellKeywords contains login keywords":
    check "login" in shellKeywords
    check "logout" in shellKeywords
    check "newgrp" in shellKeywords

suite "syntax_shell - shellNextToken keywords":
  test "elif keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("elif")
    g.shellNextToken()
    check g.kind == gtKeyword
    check g.length == 4

  test "export keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("export")
    g.shellNextToken()
    check g.kind == gtKeyword
    check g.length == 6

  test "local keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("local")
    g.shellNextToken()
    check g.kind == gtKeyword
    check g.length == 5

proc initAsArgument(g: var GeneralTokenizer, text: string) =
  ## Lex `text` as an argument, after a command's name: where a command starts,
  ## digits and a letter start its name.
  g.initGeneralTokenizer("x " & text)
  g.shellNextToken()
  g.shellNextToken()

suite "syntax_shell - shellNextToken decimal numbers":
  test "simple decimal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("123")
    g.shellNextToken()
    check g.kind == gtDecNumber
    check g.length == 3

  test "single digit zero":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0")
    g.shellNextToken()
    check g.kind == gtDecNumber
    check g.length == 1

  test "large number":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1234567890")
    g.shellNextToken()
    check g.kind == gtDecNumber
    check g.length == 10

suite "syntax_shell - shellNextToken hex numbers":
  test "hex number lowercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0xff")
    g.shellNextToken()
    check g.kind == gtHexNumber
    check g.length == 4

  test "hex number capital X":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0XAB")
    g.shellNextToken()
    check g.kind == gtHexNumber
    check g.length == 4

  test "hex number with suffix":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0xFFa")
    g.shellNextToken()
    check g.kind == gtHexNumber
    check g.length == 5

suite "syntax_shell - shellNextToken binary numbers":
  test "binary number uppercase":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0B1111")
    g.shellNextToken()
    check g.kind == gtBinNumber
    check g.length == 6

  test "binary number with suffix":
    var g: GeneralTokenizer
    g.initAsArgument("0b1010a")
    g.shellNextToken()
    check g.kind == gtBinNumber
    check g.length == 7

suite "syntax_shell - shellNextToken octal numbers":
  test "octal with suffix":
    var g: GeneralTokenizer
    g.initAsArgument("0755a")
    g.shellNextToken()
    check g.kind == gtOctNumber
    check g.length == 5

suite "syntax_shell - shellNextToken float numbers":
  test "float with exponent":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1e10")
    g.shellNextToken()
    check g.kind == gtFloatNumber
    check g.length == 4

  test "float with negative exponent":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1e-5")
    g.shellNextToken()
    check g.kind == gtFloatNumber
    check g.length == 4

  test "float with positive exponent":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1e+5")
    g.shellNextToken()
    check g.kind == gtFloatNumber
    check g.length == 4

  test "full float":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("3.14159e+2")
    g.shellNextToken()
    check g.kind == gtFloatNumber
    check g.length == 10

suite "syntax_shell - shellNextToken string literals":
  test "double quoted string with escape":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello\\$world\"")
    g.shellNextToken()
    check g.kind == gtStringLit
    check g.state == gtStringLit

  test "a backslash before other characters in a double quoted string is literal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"a\\nb\\x41\\1\"")
    g.shellNextToken()
    check g.kind == gtStringLit
    check g.length == 12
    check g.state == gtNone

  test "a backslash in a single quoted string is literal":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("'hello\\nworld'")
    g.shellNextToken()
    check g.kind == gtStringLit
    check g.length == 14
    check g.state == gtNone

suite "syntax_shell - shellNextToken escape sequences":
  test "escape in double quoted string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello\\\"world\"")
    g.shellNextToken()
    check g.kind == gtStringLit
    check g.state == gtStringLit

    g.shellNextToken()
    check g.kind == gtEscapeSequence

  test "hex escape in string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$'\\xFF'")
    g.shellNextToken() # $
    g.shellNextToken()
    check g.kind == gtStringLit
    check g.state == gtStringLit

    g.shellNextToken()
    check g.kind == gtEscapeSequence

  test "numeric escape in string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$'\\123'")
    g.shellNextToken() # $
    g.shellNextToken()
    check g.kind == gtStringLit
    check g.state == gtStringLit

    g.shellNextToken()
    check g.kind == gtEscapeSequence

  test "single hex digit escape":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$'\\xA'")
    g.shellNextToken() # $
    g.shellNextToken()
    check g.state == gtStringLit

    g.shellNextToken()
    check g.kind == gtEscapeSequence

proc tokenKinds(text: string): seq[(TokenClass, string)] =
  var g: GeneralTokenizer
  g.initGeneralTokenizer(text)
  while true:
    g.shellNextToken()
    if g.kind == gtEof:
      break
    if g.kind != gtWhitespace:
      result.add (g.kind, text[g.start ..< g.start + g.length])

suite "syntax_shell - shellNextToken operators":
  test "arithmetic operators":
    for op in ["-", "/", "%", "^", "~", "?", "*", "+"]:
      check (gtOperator, op) in tokenKinds("((a " & op & " b))")
    check (gtOperator, "/") in tokenKinds("echo $((a / b))")
    check (gtOperator, "-") in tokenKinds("echo ${x[i - 1]}")

  test "comparison operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("==")
    g.shellNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "not equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("!=")
    g.shellNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "expansion operators":
    check tokenKinds("${x/a/b}") ==
      @[
        (gtOperator, "$"),
        (gtKeyword, "{"),
        (gtIdentifier, "x"),
        (gtOperator, "/"),
        (gtIdentifier, "a"),
        (gtOperator, "/"),
        (gtIdentifier, "b"),
        (gtKeyword, "}"),
      ]
    check (gtOperator, "%/*") in tokenKinds("${x%/*}")
    check (gtOperator, "-") in tokenKinds("${x:-y}")

  test "words are not operators":
    for word in ["-", "/", "%", "^", "~", "?", "@", "*", "+"]:
      check tokenKinds("x " & word) == @[(gtFunctionName, "x"), (gtNone, word)]
    check tokenKinds("source ~/.bashrc") ==
      @[
        (gtBuiltin, "source"),
        (gtNone, "~/"),
        (gtPunctuation, "."),
        (gtIdentifier, "bashrc"),
      ]
    check tokenKinds("/usr/bin/env") ==
      @[
        (gtFunctionName, "/"),
        (gtFunctionName, "usr"),
        (gtFunctionName, "/"),
        (gtFunctionName, "bin"),
        (gtFunctionName, "/"),
        (gtFunctionName, "env"),
      ]
    check tokenKinds("ls -la") ==
      @[(gtFunctionName, "ls"), (gtNone, "-"), (gtIdentifier, "la")]
    check tokenKinds("foo-bar") ==
      @[(gtFunctionName, "foo"), (gtFunctionName, "-"), (gtFunctionName, "bar")]
    check tokenKinds("*.txt") ==
      @[(gtFunctionName, "*"), (gtFunctionName, "."), (gtFunctionName, "txt")]
    check tokenKinds("$HOME/.config") ==
      @[
        (gtOperator, "$"),
        (gtIdentifier, "HOME"),
        (gtFunctionName, "/"),
        (gtFunctionName, "."),
        (gtFunctionName, "config"),
      ]

  test "redirections stop at the word":
    check tokenKinds("cmd >/dev/null") ==
      @[
        (gtFunctionName, "cmd"),
        (gtOperator, ">"),
        (gtNone, "/"),
        (gtIdentifier, "dev"),
        (gtNone, "/"),
        (gtIdentifier, "null"),
      ]
    check tokenKinds("cmd 2>&1") ==
      @[
        (gtFunctionName, "cmd"),
        (gtDecNumber, "2"),
        (gtOperator, ">&"),
        (gtDecNumber, "1"),
      ]
    check (gtOperator, "&>") in tokenKinds("cmd &>/dev/null")
    check (gtOperator, "||") in tokenKinds("a || b")

  test "`=~`, `<<-` and special parameters stay whole":
    check (gtOperator, "=~") in tokenKinds("[[ $x =~ re ]]")
    check tokenKinds("a=~/x") ==
      @[(gtIdentifier, "a"), (gtOperator, "="), (gtNone, "~/"), (gtIdentifier, "x")]
    check (gtOperator, "<<-") in tokenKinds("cat <<-EOF\nx\nEOF")
    for param in ["$?", "$@", "$*", "$-", "$$", "$!", "$#"]:
      check tokenKinds("echo " & param) == @[(gtBuiltin, "echo"), (gtOperator, param)]

  test "operators are read whole from their table":
    for op in ["<<<", "<>", "<&-", ">&-", ">>", ">|", "&>>", "&&", "|&"]:
      check (gtOperator, op) in tokenKinds("cmd " & op & " f")
    check tokenKinds("arr+=(x)")[0 .. 1] == @[(gtIdentifier, "arr"), (gtOperator, "+=")]
    check tokenKinds("exec 3>&-") ==
      @[(gtBuiltin, "exec"), (gtDecNumber, "3"), (gtOperator, ">&-")]
    # Bash has no `>!`: `!` is a word there.
    check tokenKinds("cmd >!f") ==
      @[(gtFunctionName, "cmd"), (gtOperator, ">"), (gtNone, "!"), (gtIdentifier, "f")]

  test "unrelated operators are not run together":
    check tokenKinds("x=$y") ==
      @[(gtIdentifier, "x"), (gtOperator, "="), (gtOperator, "$"), (gtIdentifier, "y")]
    check tokenKinds("cmd >$f")[1 .. 2] == @[(gtOperator, ">"), (gtOperator, "$")]

  test "a special parameter ends the `$`":
    check tokenKinds("echo $$-bar") ==
      @[(gtBuiltin, "echo"), (gtOperator, "$$"), (gtNone, "-"), (gtIdentifier, "bar")]

  test "`=~`, `!=` and `!` are operators only as a word of their own":
    check tokenKinds("x=~ cmd") ==
      @[(gtIdentifier, "x"), (gtOperator, "="), (gtNone, "~"), (gtFunctionName, "cmd")]
    check (gtOperator, "!=") in tokenKinds("[[ a != b ]]")
    check (gtOperator, "!") in tokenKinds("if ! true; then :; fi")
    check tokenKinds("echo hi!") ==
      @[(gtBuiltin, "echo"), (gtIdentifier, "hi"), (gtNone, "!")]
    check (gtOperator, "==") in tokenKinds("[[ a == b ]]")
    check tokenKinds("[[ a==b ]]")[2 .. 4] ==
      @[(gtIdentifier, "a"), (gtOperator, "="), (gtOperator, "=")]

  test "a test operator does not follow an escape or a closing backquote":
    check tokenKinds("echo a\\ ! b")[3] == (gtNone, "!")
    check tokenKinds("x=`cmd`!")[^1] == (gtNone, "!")
    check (gtOperator, "!") in tokenKinds("x=`! cmd`")

  test "a word's `.` is punctuation wherever it is":
    check tokenKinds("~/.bashrc")[0 .. 1] ==
      @[(gtFunctionName, "~/"), (gtFunctionName, ".")]
    check tokenKinds("./run.sh")[0 .. 1] ==
      @[(gtFunctionName, "."), (gtFunctionName, "/")]

suite "syntax_shell - shellNextToken punctuation":
  test "colon":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(":")
    g.shellNextToken()
    check g.kind == gtBuiltin
    check g.length == 1

  test "dot":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(".")
    g.shellNextToken()
    check g.kind == gtBuiltin
    check g.length == 1

suite "syntax_shell - shellNextToken complete code":
  test "simple if statement":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("if [ -f file ]; then echo ok; fi")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # if, then, echo, fi
    check gtIdentifier in tokens # file, ok
    check gtPunctuation in tokens # ;

  test "for loop":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("for i in 1 2 3; do echo $i; done")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # for, in, do, echo, done
    check gtIdentifier in tokens # i
    check gtDecNumber in tokens # 1, 2, 3
    check gtOperator in tokens # $

  test "while loop":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("while true; do echo loop; done")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # while, do, echo, done
    check gtIdentifier in tokens # true, loop

  test "function definition":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("function hello() { echo world; }")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # function, echo
    check gtIdentifier in tokens # hello, world
    check gtPunctuation in tokens # (, ), ;

  test "case statement":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("case $x in a) echo a;; esac")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # case, in, echo, esac
    check gtOperator in tokens # $
    check gtIdentifier in tokens # x, a

  test "variable assignment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("MY_VAR=\"hello world\"")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtIdentifier in tokens # MY_VAR
    check gtOperator in tokens # =
    check gtStringLit in tokens # "hello world"

  test "export statement":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("export PATH=/usr/bin:$PATH")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtKeyword in tokens # export
    check gtIdentifier in tokens # PATH
    check gtOperator in tokens # =, $

suite "syntax_shell - shellNextToken edge cases":
  test "a backslash right before the end of the text stays in the string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"test\\")
    g.shellNextToken()
    check g.kind == gtStringLit
    check g.length == 6
    check g.state == gtStringLit

    g.shellNextToken()
    check g.kind == gtEof

  test "number with suffix":
    var g: GeneralTokenizer
    g.initAsArgument("123abc")
    g.shellNextToken()
    check g.kind == gtDecNumber
    check g.length == 4 # "123a"

    g.shellNextToken()
    check g.kind == gtIdentifier
    check g.length == 2 # "bc"

  test "a command's name may start with digits":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("123abc")
    g.shellNextToken()
    check g.kind == gtFunctionName
    check g.length == 4 # "123a"

    g.shellNextToken()
    check g.kind == gtFunctionName
    check g.length == 2 # "bc"

  test "operator sequence":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("&&")
    g.shellNextToken()
    check g.kind == gtOperator
    check g.length == 2

  test "or operator sequence":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("||")
    g.shellNextToken()
    check g.kind == gtOperator
    check g.length == 2

suite "syntax_shell - shellNextToken string continuation":
  test "string continuation after escape":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello\\\"world\"")
    g.shellNextToken() # "hello
    check g.kind == gtStringLit
    check g.state == gtStringLit

    g.shellNextToken() # \"
    check g.kind == gtEscapeSequence

    g.shellNextToken() # world"
    check g.kind == gtStringLit
    check g.state == gtNone

  test "multiple escapes in string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"a\\$b\\`c\"")

    var tokens: seq[TokenClass] = @[]
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
      tokens.add(g.kind)

    check gtStringLit in tokens
    check gtEscapeSequence in tokens

suite "syntax_shell - shellNextToken shebang":
  test "shebang line":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#!/bin/bash")
    g.shellNextToken()
    check g.kind == gtPreprocessor
    check g.length == 11

  test "shebang with env":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("#!/usr/bin/env bash")
    g.shellNextToken()
    check g.kind == gtPreprocessor
    check g.length == 19

suite "syntax_shell - shellNextToken special shell constructs":
  test "subshell":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$(ls)")

    g.shellNextToken() # $
    check g.kind == gtOperator

    g.shellNextToken() # (
    check g.kind == gtPunctuation

  test "brace expansion start":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("${VAR}")

    g.shellNextToken() # $
    check g.kind == gtOperator

  test "arithmetic expansion":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$((1+2))")

    g.shellNextToken() # $
    check g.kind == gtOperator

    g.shellNextToken() # (
    check g.kind == gtPunctuation

suite "syntax_shell - heredocs":
  proc kinds(text: string): seq[(TokenClass, string)] =
    var g: GeneralTokenizer
    g.initGeneralTokenizer(text)
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
      if g.kind != gtWhitespace:
        result.add (g.kind, text[g.start ..< g.start + g.length])

  test "the body is a string up to the end marker":
    check kinds("cat <<EOF\n  {\n}\nEOF\necho }") ==
      @[
        (gtFunctionName, "cat"),
        (gtOperator, "<<"),
        (gtIdentifier, "EOF"),
        (gtLongStringLit, "  {\n"),
        (gtLongStringLit, "}\n"),
        (gtKeyword, "EOF"),
        (gtBuiltin, "echo"),
        (gtNone, "}"),
      ]

  test "the rest of the opening line is code":
    check kinds("cat <<EOF | sort # c\nx\nEOF")[3 .. ^1] ==
      @[
        (gtOperator, "|"),
        (gtFunctionName, "sort"),
        (gtComment, "# c"),
        (gtLongStringLit, "x\n"),
        (gtKeyword, "EOF"),
      ]

  test "a quoted or escaped marker ends at its text":
    check kinds("cat <<'E F'\nx\nE F")[^1] == (gtKeyword, "E F")
    check kinds("cat <<\"EOF\"\nx\nEOF")[^1] == (gtKeyword, "EOF")
    check kinds("cat <<\\EOF\nx\nEOF")[^1] == (gtKeyword, "EOF")

  test "with `<<-`, tabs may come before the end marker":
    check kinds("cat <<-EOF\n\tx\n\tEOF\ny")[^2] == (gtKeyword, "\tEOF")
    check kinds("cat <<EOF\n\tEOF\nEOF")[^2] == (gtLongStringLit, "\tEOF\n")

  test "a marker with more on its line does not end the body":
    check kinds("cat <<EOF\nEOF x\n EOF\nEOF")[3 .. ^1] ==
      @[(gtLongStringLit, "EOF x\n"), (gtLongStringLit, " EOF\n"), (gtKeyword, "EOF")]

  test "a here-string and an arithmetic shift open no body":
    check kinds("tr a b <<< x\n{")[^1] == (gtKeyword, "{")
    check kinds("x=$((1<<2))\n{")[^1] == (gtKeyword, "{")
    check kinds("((x <<= 2))\n{")[^1] == (gtKeyword, "{")

  test "a shift by a variable in arithmetic opens no body":
    check kinds("mask=$(( (1 << width) - 1 ))\necho }")[^1] == (gtNone, "}")
    check kinds("(( x = y << n ))\n{")[^1] == (gtKeyword, "{")
    check kinds("x=$((\n  1 << n\n))\n{")[^1] == (gtKeyword, "{")
    check kinds("(( x << 1 )); cat <<EOF\n{\nEOF")[^2] == (gtLongStringLit, "{\n")

  test "a `#` inside a word in arithmetic does not hide its closing parentheses":
    check kinds("n=$(( ${#arr[@]} - 1 ))\ncat <<EOF\n{\nEOF")[^2] ==
      (gtLongStringLit, "{\n")
    check kinds("n=$(( $# - 1 ))\ncat <<EOF\n{\nEOF")[^2] == (gtLongStringLit, "{\n")
    check kinds("n=$((10#$x))\ncat <<EOF\n{\nEOF")[^2] == (gtLongStringLit, "{\n")

  test "a shift in `$[ ]` arithmetic opens no body":
    check kinds("x=$[a<<n]\n{")[^1] == (gtKeyword, "{")
    check kinds("x=$[a[1]<<n]; cat <<EOF\n{\nEOF")[^2] == (gtLongStringLit, "{\n")

  test "the body starts after a `\\` continuation":
    check kinds("cat <<EOF \\\n| sort\nbody\nEOF")[3 .. ^1] ==
      @[
        (gtOperator, "\\\n"),
        (gtOperator, "|"),
        (gtFunctionName, "sort"),
        (gtLongStringLit, "body\n"),
        (gtKeyword, "EOF"),
      ]
    check kinds("cat <<EOF x\\\\\n{\nEOF")[^2] == (gtLongStringLit, "{\n")

  test "a marker cut by a `\\` continuation is read with the next line":
    check kinds("cat <<E\\\nOF\nbody\nEOF\necho }")[^4 .. ^1] ==
      @[
        (gtLongStringLit, "body\n"),
        (gtKeyword, "EOF"),
        (gtBuiltin, "echo"),
        (gtNone, "}"),
      ]
    check kinds("cat <<\"EO\\\nF\"\nbody\nEOF\necho }")[^4 .. ^1] ==
      @[
        (gtLongStringLit, "body\n"),
        (gtKeyword, "EOF"),
        (gtBuiltin, "echo"),
        (gtNone, "}"),
      ]
    # An empty quoted marker ends the body at its first empty line.
    check kinds("cat <<''\\\n\nbody\n\necho }")[^4 .. ^1] ==
      @[
        (gtLongStringLit, "body\n"),
        (gtKeyword, "\n"),
        (gtBuiltin, "echo"),
        (gtNone, "}"),
      ]

  test "a `#` right after a redirection starts a comment":
    check kinds("echo a >#b")[^1] == (gtComment, "#b")

  test "a heredoc after a string that spans lines opens after it closes":
    check kinds("cat <<EOF \"a\nb\"\n{\nEOF")[3 .. ^1] ==
      @[
        (gtStringLit, "\"a\n"),
        (gtStringLit, "b\""),
        (gtLongStringLit, "{\n"),
        (gtKeyword, "EOF"),
      ]

  test "a line resumes inside the body from the state at its start":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("cat <<EOF\n")
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
    check g.state == gtLongStringLit
    var resumed: GeneralTokenizer
    resumed.initGeneralTokenizer("}\nEOF")
    resumed.state = g.state
    resumed.lang = g.lang
    resumed.shellNextToken()
    check resumed.kind == gtLongStringLit
    resumed.shellNextToken()
    check resumed.kind == gtKeyword
    check resumed.state == gtNone

suite "syntax_shell - strings across lines":
  proc kinds(text: string): seq[(TokenClass, string)] =
    var g: GeneralTokenizer
    g.initGeneralTokenizer(text)
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
      if g.kind != gtWhitespace:
        result.add (g.kind, text[g.start ..< g.start + g.length])

  test "a quoted string goes on to its closing quote, one token per line":
    check kinds("x='a\n# b\n' {") ==
      @[
        (gtIdentifier, "x"),
        (gtOperator, "="),
        (gtStringLit, "'a\n"),
        (gtStringLit, "# b\n"),
        (gtStringLit, "'"),
        (gtFunctionName, "{"),
      ]
    check kinds("x=\"a\r\nb\"")[2 .. ^1] ==
      @[(gtStringLit, "\"a\r\n"), (gtStringLit, "b\"")]

  test "a `<<` inside a string opens no heredoc":
    check kinds("python3 -c '\nx = 1 << n\n'\n{")[^1] == (gtKeyword, "{")
    check kinds("x=\"a\nb << EOF c\"\n{")[^1] == (gtKeyword, "{")

  test "escapes work in double quoted and `$'` strings, not single quoted ones":
    check kinds("\"a\\\"b\" {")[^1] == (gtNone, "{")
    check kinds("$'a\\'b' {")[^1] == (gtNone, "{")
    check kinds("'a\\' {")[^1] == (gtNone, "{")

  test "an escaped line break goes on with the string":
    check kinds("\"a\\\nb\" {") ==
      @[
        (gtStringLit, "\"a"),
        (gtEscapeSequence, "\\\n"),
        (gtStringLit, "b\""),
        (gtNone, "{"),
      ]

  test "a line resumes inside the string from the state at its start":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("echo 'a\n")
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
    check g.state == gtStringLit
    var resumed: GeneralTokenizer
    resumed.initGeneralTokenizer("\"b' {")
    resumed.state = g.state
    resumed.lang = g.lang
    resumed.shellNextToken()
    check resumed.kind == gtStringLit
    check resumed.length == 3
    check resumed.state == gtNone

  test "a backslash quotes the next character outside a string":
    check kinds("echo It\\'s ok\nls")[^1] == (gtFunctionName, "ls")
    check kinds("grep \\\"x\\\" f\n{")[^1] == (gtKeyword, "{")
    check kinds("echo \\$'a\\'b c")[^1] == (gtIdentifier, "c")

  test "a command substitution in a double quoted string holds its own strings":
    check kinds("msg=\"$(gettext \"Don't\")\"\nls")[^1] == (gtFunctionName, "ls")
    check kinds("x=\"`echo \"a'b\"`\"\n{")[^1] == (gtKeyword, "{")
    check kinds("x=\"$(echo $(date) \"(\")\" '\n{")[^1] == (gtStringLit, "{")

  test "a heredoc opened in a command substitution in a string":
    check kinds("x=\"$(cat <<EOF\nit's {\nEOF\n)\"\necho }")[^6 .. ^1] ==
      @[
        (gtLongStringLit, "it\'s {\n"),
        (gtKeyword, "EOF"),
        (gtPunctuation, ")"),
        (gtStringLit, "\""),
        (gtBuiltin, "echo"),
        (gtNone, "}"),
      ]

  test "arithmetic in a string is not a heredoc":
    check kinds("x=\"$((1 << n))\"\n{")[^1] == (gtKeyword, "{")

  test "a `<<` later in an operator run opens a heredoc":
    check kinds("python3 -<<EOF\nit's\nEOF\nls")[^3 .. ^1] ==
      @[(gtLongStringLit, "it\'s\n"), (gtKeyword, "EOF"), (gtFunctionName, "ls")]
    check kinds("tr a b <<<x\n{")[^1] == (gtKeyword, "{")

  test "a marker may start with any character but a metacharacter":
    check kinds("ftp -n <<!\nit's\n!\nls")[^3 .. ^1] ==
      @[(gtLongStringLit, "it\'s\n"), (gtKeyword, "!"), (gtFunctionName, "ls")]
    check kinds("cat <<1\nx\n1")[^1] == (gtKeyword, "1")

  test "quotes nest inside `${ }`":
    check kinds("x=\"${y:-\"don't\"}\"\nls")[^1] == (gtFunctionName, "ls")
    check kinds("x=${y:-\"a\"} 'b'\nls")[^1] == (gtFunctionName, "ls")
    check kinds("x=\"$(echo {)\" 'b'\nls")[^1] == (gtFunctionName, "ls")

  test "in a command substitution, the marker may end with the substitution":
    check kinds("x=$(cat <<EOF\nbody\nEOF)\necho 'a'")[^4 .. ^1] ==
      @[
        (gtKeyword, "EOF"),
        (gtPunctuation, ")"),
        (gtBuiltin, "echo"),
        (gtStringLit, "\'a\'"),
      ]
    check kinds("echo `cat <<EOF\nit's\nEOF`\nls")[^1] == (gtFunctionName, "ls")
    check kinds("cat <<EOF\nEOF)\nEOF")[^2 .. ^1] ==
      @[(gtLongStringLit, "EOF)\n"), (gtKeyword, "EOF")]

  test "a `#` after an escaped space is part of the word":
    check kinds("echo foo\\ #bar")[^2 .. ^1] ==
      @[(gtPunctuation, "#"), (gtIdentifier, "bar")]

  test "a `#` at the start of a line after a `\\` continuation is a comment":
    check kinds("echo foo \\\n#bar")[^1] == (gtComment, "#bar")

  test "an escaped multibyte character is one token":
    check kinds("echo \\\xC3\xA9 ok")[1 .. ^1] ==
      @[(gtOperator, "\\\xC3\xA9"), (gtIdentifier, "ok")]
    check (gtEscapeSequence, "\\\xC3\xA9") in kinds("echo $'\\\xC3\xA9' x")

  test "an unbalanced brace or parenthesis ends with its substitution":
    check kinds("x=\"`echo {`\" 'b'\nls")[^1] == (gtFunctionName, "ls")
    check kinds("x=\"${y%%(*}\" 'b'\nls")[^1] == (gtFunctionName, "ls")

  test "`$$'` and `\\$[` are not ANSI-C strings or arithmetic":
    check kinds("echo $$'a\\' b")[^1] == (gtIdentifier, "b")
    check kinds("echo \\$[a<<n]\nx\nn]")[^1] == (gtKeyword, "n]")

  test "in a backquoted substitution, a backquote ends the marker":
    check kinds("x=`cat <<EOF`\necho a\nEOF\nls")[^2 .. ^1] ==
      @[(gtKeyword, "EOF"), (gtFunctionName, "ls")]

  test "a `<<` in a `${ }` expansion opens no heredoc":
    check kinds("x=\"${s//<</LT}\"\necho }")[^1] == (gtNone, "}")
    check kinds("x=${y//<<}\n{")[^1] == (gtKeyword, "{")
    check kinds("x=$(echo ${a:-<<})\n{")[^1] == (gtKeyword, "{")

  test "a heredoc in a command substitution inside arithmetic":
    check kinds("echo $(( $(cat <<EOF\nit's\nEOF\n) << 1 ))\nls")[^1] ==
      (gtFunctionName, "ls")
    check (gtLongStringLit, "it's\n") in kinds("x=$[ $(cat <<EOF\nit's\nEOF\n) ]\nls")
    check kinds("x=\"$(( $(cat <<EOF\nit's\nEOF\n) ))\"\nls")[^1] ==
      (gtFunctionName, "ls")
    check kinds("echo $(( `cat <<EOF\nit's\nEOF\n` << 1 ))\n{")[^1] == (gtKeyword, "{")

  test "arithmetic goes on after a command substitution in it closes":
    check kinds("echo $(( $(echo 1) << n ))\n{")[^1] == (gtKeyword, "{")
    check kinds("echo $(( ($(echo 1)) << n ))\n{")[^1] == (gtKeyword, "{")

  test "a shift in a `name[` subscript opens no heredoc":
    check kinds("a[i<<1]=x\necho }")[^1] == (gtNone, "}")
    check kinds("echo ${a[i<<1]}\necho }")[^1] == (gtNone, "}")
    check kinds("echo a[ cat <<EOF\n{\nEOF")[^2] == (gtLongStringLit, "{\n")

  test "an unbalanced parenthesis in a `${ }` in arithmetic ends with it":
    check kinds("(( n = ${x%(*} ))\ncat <<EOF\nit's\nEOF\necho }")[^1] == (gtNone, "}")
    check kinds("x=$[ ${x%[*} ]\ncat <<EOF\nit's\nEOF\necho }")[^1] == (gtNone, "}")

  test "a heredoc state without a marker resumes as code":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x")
    g.state = gtLongStringLit
    g.shellNextToken()
    check g.kind == gtFunctionName
    check g.length == 1

  test "a `case` pattern's `)` in a substitution does not close it":
    check kinds("x=\"$(case $y in a) echo \"it's\";; esac)\"\nls")[^1] ==
      (gtFunctionName, "ls")
    check kinds("x=\"$(case $y in (a|b) echo 'c';; esac)\" 'd'\nls")[^1] ==
      (gtFunctionName, "ls")

  test "`case=` is an assignment, which opens no `case`":
    check kinds("x=$(case=1; echo)\ncat <<EOF\nEOF)\nEOF")[^2 .. ^1] ==
      @[(gtLongStringLit, "EOF)\n"), (gtKeyword, "EOF")]

  test "in a process substitution, the marker may end with the substitution":
    check kinds("cat <(cat <<EOF\nhello\nEOF)\necho after")[^4 .. ^1] ==
      @[
        (gtKeyword, "EOF"),
        (gtPunctuation, ")"),
        (gtBuiltin, "echo"),
        (gtIdentifier, "after"),
      ]
    check kinds("diff >(cat <<EOF\nx\nEOF) y\nls")[^1] == (gtFunctionName, "ls")

  test "a quoted command substitution in arithmetic keeps its depth":
    check kinds("echo $[ \"$(cmd)\" << 2 ]\n{")[^1] == (gtKeyword, "{")
    check kinds("(( \"$(a)\" + \"$(b)\" << 1 ))\n{")[^1] == (gtKeyword, "{")

  test "ANSI-C `\\u`, `\\U` and `\\c` escapes take their characters":
    let tokens = kinds("echo $'\\u00e9\\U0001F600\\cAz'")
    check (gtEscapeSequence, "\\u00e9") in tokens
    check (gtEscapeSequence, "\\U0001F600") in tokens
    check (gtEscapeSequence, "\\cA") in tokens
    check (gtStringLit, "z'") in tokens
    check kinds("x=\"$(if t; then case $y in\n  a) :;;\nesac; fi)\" 'd'\nls")[^1] ==
      (gtFunctionName, "ls")
    check kinds("x=\"$(echo case a)\" 'b'\nls")[^1] == (gtFunctionName, "ls")
    check kinds("x=$(case $y in a) cat <<EOF;; esac\nit's\nEOF\n)\nls")[^1] ==
      (gtFunctionName, "ls")

  test "inside `${ }`, no command starts":
    check kinds("echo \"${case}\" 'x'\nls")[^1] == (gtFunctionName, "ls")
    check kinds("echo ${!case} 'x'\nls")[^1] == (gtFunctionName, "ls")
    check kinds("x=\"${line%% #*}\"\necho 'a' ls")[^1] == (gtIdentifier, "ls")
    check kinds("v=\"$(echo ${x%)})\"; echo 'a'\nls")[^1] == (gtFunctionName, "ls")
    check kinds("v=\"${x:-{}\" 'a'\nls")[^1] == (gtFunctionName, "ls")

  test "a `case` nested after a pattern in a substitution":
    check kinds(
      "x=\"$(case $a in\n a) case $b in\n b) :;;\n esac;;\n c) :;;\nesac)\" 'd'\nls"
    )[^1] == (gtFunctionName, "ls")

  test "a `\\` line continuation joins the marker with the next line":
    check kinds("cat <<EOF\\\nX\nbody\nEOFX\necho after")[^3 .. ^1] ==
      @[(gtKeyword, "EOFX"), (gtBuiltin, "echo"), (gtIdentifier, "after")]

  test "an `esac` that is an argument does not end the `case`":
    check kinds("x=\"$(case $y in a) echo esac;; b) :;; esac)\" 'ok'\nls")[^1] ==
      (gtFunctionName, "ls")

  test "an empty quoted marker ends the body at its first empty line":
    check kinds("cat <<''\nit's\n\necho x")[^4 .. ^1] ==
      @[
        (gtLongStringLit, "it\'s\n"),
        (gtKeyword, "\n"),
        (gtBuiltin, "echo"),
        (gtIdentifier, "x"),
      ]
    check kinds("cat <<-\"\"\nit's\n\t\necho x")[^1] == (gtIdentifier, "x")

  test "a `#` right after an opening backquote is a comment":
    check kinds("x=`#note it's` 'a'\nls")[^4 .. ^1] ==
      @[
        (gtComment, "#note it\'s"),
        (gtNone, "`"),
        (gtStringLit, "\'a\'"),
        (gtFunctionName, "ls"),
      ]
    check kinds("echo `date`#x")[^1] == (gtIdentifier, "x")

suite "syntax_shell - words by where they stand":
  proc kindOf(text, word: string, nth = 1): TokenClass =
    ## The class of the `nth` token that is `word`.
    var seen = 0
    for (kind, s) in tokenKinds(text):
      if s == word:
        inc seen
        if seen == nth:
          return kind
    raise newException(KeyError, word & " not in " & text)

  test "a command's name, a builtin and a reserved word where a command starts":
    check tokenKinds("git commit") ==
      @[(gtFunctionName, "git"), (gtIdentifier, "commit")]
    check kindOf("./configure --prefix", "configure") == gtFunctionName
    check kindOf("./configure --prefix", "prefix") == gtIdentifier
    check kindOf("cd /tmp", "cd") == gtBuiltin
    check kindOf(": noop", ":") == gtBuiltin
    check kindOf(". ./env", ".") == gtBuiltin
    check kindOf("true && false", "false") == gtBuiltin
    check kindOf("local x=1", "local") == gtKeyword

  test "reserved words and builtins in an argument are words":
    check tokenKinds("echo in test done") ==
      @[
        (gtBuiltin, "echo"),
        (gtIdentifier, "in"),
        (gtIdentifier, "test"),
        (gtIdentifier, "done"),
      ]
    check kindOf("find . -exec rm {} \\;", "exec") == gtIdentifier
    check kindOf("find . -exec rm {} \\;", "{") == gtNone
    check kindOf("echo {a,b}.txt", "}") == gtNone
    check kindOf("sudo apt-get install", "apt") == gtIdentifier

  test "separators, line breaks and reserved words start a command":
    for text in [
      "a; ls", "a && ls", "a || ls", "a | ls", "a & ls", "a\nls", "(ls)", "if ls",
      "then ls", "while ls", "! ls", "time ls", "{ ls; }",
    ]:
      check kindOf(text, "ls") == gtFunctionName
    check kindOf("a \\\nls", "ls") == gtIdentifier

  test "an assignment leaves the command to come":
    check tokenKinds("FOO=1 make") ==
      @[
        (gtIdentifier, "FOO"),
        (gtOperator, "="),
        (gtDecNumber, "1"),
        (gtFunctionName, "make"),
      ]
    check kindOf("a[1]+=x ls", "ls") == gtFunctionName
    check kindOf("a[1 ls", "a") == gtFunctionName

  test "an array's words over lines are no commands":
    check kindOf("arr=(\n  foo\n  bar\n)\nls", "foo") == gtIdentifier
    check kindOf("arr=(\n  foo\n  bar\n)\nls", "ls") == gtFunctionName
    check kindOf("declare -a x=(\nfoo)", "foo") == gtIdentifier

  test "an array goes on with what would follow its assignment":
    check kindOf("local -a arr=(a b) other", "other") == gtIdentifier
    check kindOf("arr=(a b) ls", "ls") == gtFunctionName
    check kindOf("a=( $( [[ x ]] && echo ) ) b", "b") == gtFunctionName
    check kindOf("a=( $( [[ x ]] && echo ) ) b", "echo") == gtBuiltin

  test "loops and `case` take their words in turn":
    let loop = "for f in a do; do cat; done"
    check kindOf(loop, "f") == gtIdentifier
    check kindOf(loop, "in") == gtKeyword
    check kindOf(loop, "do") == gtIdentifier
    check kindOf(loop, "do", 2) == gtKeyword
    check kindOf(loop, "cat") == gtFunctionName
    check kindOf("for x do ls; done", "do") == gtKeyword
    check kindOf("for x\ndo ls; done", "do") == gtKeyword
    check kindOf("for ((i=0; i<3; i++)) do ls; done", "do") == gtKeyword
    let cases = "case in in\n  in|esac) echo esac ;;\n  (esac) ls ;;\nesac"
    check kindOf(cases, "in") == gtIdentifier
    check kindOf(cases, "in", 2) == gtKeyword
    check kindOf(cases, "in", 3) == gtIdentifier
    check kindOf(cases, "esac") == gtIdentifier
    check kindOf(cases, "esac", 2) == gtIdentifier
    check kindOf(cases, "esac", 3) == gtIdentifier
    check kindOf(cases, "ls") == gtFunctionName
    check kindOf(cases, "esac", 4) == gtKeyword
    check kindOf("case x in a) esac", "esac") == gtKeyword
    check kindOf("case x\nin\n(a) ls;; esac", "in") == gtKeyword

  test "a `case` with no `in` yet leaves the lines after it commands":
    check kindOf("case $x\necho a\nls", "echo") == gtBuiltin
    check kindOf("case $x\necho a\nls", "ls") == gtFunctionName

  test "`coproc` takes a name before a compound command":
    check tokenKinds("coproc foo { ls; }")[0 .. 3] ==
      @[
        (gtKeyword, "coproc"),
        (gtIdentifier, "foo"),
        (gtKeyword, "{"),
        (gtFunctionName, "ls"),
      ]
    check kindOf("coproc foo ( ls )", "foo") == gtIdentifier
    check kindOf("coproc foo while true; do :; done", "while") == gtKeyword
    check kindOf("coproc ls -l", "ls") == gtFunctionName
    check kindOf("coproc { ls; }", "{") == gtKeyword

  test "`time` takes its options before the command":
    check tokenKinds("time -p ls") ==
      @[(gtKeyword, "time"), (gtKeyword, "-"), (gtKeyword, "p"), (gtFunctionName, "ls")]
    check kindOf("time -p -- ls", "ls") == gtFunctionName
    check kindOf("time\nls", "ls") == gtFunctionName

  test "a function's name":
    check kindOf("function f { :; }", "f") == gtFunctionName
    check kindOf("f() { ls; }", "{") == gtKeyword
    check kindOf("f () { ls; }", "}") == gtKeyword

  test "the `[` command and `[[ ]]` end at their own brackets":
    check tokenKinds("[ -f x ]") ==
      @[
        (gtKeyword, "["),
        (gtNone, "-"),
        (gtIdentifier, "f"),
        (gtIdentifier, "x"),
        (gtKeyword, "]"),
      ]
    check kindOf("[[ a && b ]] && ls", "ls") == gtFunctionName
    check kindOf("[[ a &&\n  b ]]", "b") == gtIdentifier
    check kindOf("[[ a < b ]]", "b") == gtIdentifier
    check kindOf("echo ]", "]") == gtNone

  test "a `[[ ]]`'s parentheses and `|` leave the test open":
    let regex = "if [[ $x =~ ^(a|b)$ ]]; then ls; fi"
    check kindOf(regex, "b") == gtIdentifier
    check kindOf(regex, "]") == gtKeyword
    check kindOf(regex, "]", 2) == gtKeyword
    check kindOf(regex, "ls") == gtFunctionName
    let extglob = "[[ $x == @(a|b) ]] && ls"
    check kindOf(extglob, "b") == gtIdentifier
    check kindOf(extglob, "]") == gtKeyword
    check kindOf(extglob, "ls") == gtFunctionName
    let grouped = "[[ ( $x == a ) && -n y ]] && ls"
    check kindOf(grouped, "y") == gtIdentifier
    check kindOf(grouped, "]") == gtKeyword
    check kindOf(grouped, "ls") == gtFunctionName

  test "a redirection's target leaves the command as it was":
    check kindOf("> out ls", "ls") == gtFunctionName
    check kindOf("ls 2>&1 | wc", "wc") == gtFunctionName
    check kindOf("exec 3>&- ls", "ls") == gtIdentifier

  test "a substitution starts commands and gives the word back":
    check kindOf("echo $(date) date", "date") == gtFunctionName
    check kindOf("echo $(date) date", "date", 2) == gtIdentifier
    check kindOf("x=`ls` pwd", "pwd") == gtBuiltin
    check kindOf("case \"$(uname)\" in", "in") == gtKeyword
    check kindOf("diff <(sort a) b", "b") == gtIdentifier
    check kindOf("$cmd arg", "cmd") == gtIdentifier

  test "a glob's group goes on with its word":
    check kindOf("ls !(*.txt|*.md) x", "md") == gtIdentifier
    check kindOf("ls !(a|b) | wc", "wc") == gtFunctionName

  test "reserved words follow a compound command's end":
    check kindOf("for x in a; do if y; then z; fi done", "done") == gtKeyword
    check kindOf("{ { a; } }", "}", 2) == gtKeyword
    check kindOf("if x; then { a; } else b; fi", "else") == gtKeyword
    check kindOf("if [[ -n x ]] then echo; fi", "then") == gtKeyword
    check kindOf("if (true) then :; fi", "then") == gtKeyword
    # Else only a redirection, which leaves the command as it was.
    check kindOf("done < file", "file") == gtIdentifier
    check kindOf("fi foo", "foo") == gtIdentifier
    check kindOf("echo fi done", "done") == gtIdentifier

  test "a reserved word after `coproc` is no name":
    check kindOf("coproc while [[ -f lock ]]; do sleep 1; done", "while") == gtKeyword
    check kindOf("coproc if (true) then :; fi", "if") == gtKeyword

  test "a case arm's end is one token, and not after an escaped `;`":
    check tokenKinds("case x in a) b;;& c) d;& e) f;; esac") ==
      @[
        (gtKeyword, "case"),
        (gtIdentifier, "x"),
        (gtKeyword, "in"),
        (gtIdentifier, "a"),
        (gtPunctuation, ")"),
        (gtFunctionName, "b"),
        (gtPunctuation, ";;&"),
        (gtIdentifier, "c"),
        (gtPunctuation, ")"),
        (gtFunctionName, "d"),
        (gtPunctuation, ";&"),
        (gtIdentifier, "e"),
        (gtPunctuation, ")"),
        (gtFunctionName, "f"),
        (gtPunctuation, ";;"),
        (gtKeyword, "esac"),
      ]
    let text = "if find . -exec grep -q y {} \\;; then\n  echo found\nfi"
    check kindOf(text, "then") == gtKeyword
    check kindOf(text, "echo") == gtBuiltin

  test "a line continuation ends at an empty line":
    check kindOf("foo \\\n\nbar", "bar") == gtFunctionName
    check kindOf("foo \\\n  \nbar", "bar") == gtFunctionName
    check kindOf("foo \\\n  --opt \\\n  bar", "bar") == gtIdentifier

  test "a command's name may start with digits, a number alone stays one":
    check tokenKinds("7z x") == @[(gtFunctionName, "7z"), (gtIdentifier, "x")]
    check kindOf("2to3 file", "o3") == gtFunctionName
    check kindOf("head -n 5", "5") == gtDecNumber
    check kindOf("42", "42") == gtDecNumber

  test "a command's name ending in digits is one color":
    check kindOf("gcc-12 main.c", "12") == gtFunctionName
    check kindOf("python3.11 x.py", "11") == gtFunctionName
    check kindOf("x86_64-linux-gnu-gcc-12 a", "12") == gtFunctionName

  test "an escape takes the word's role":
    check tokenKinds("\\rm -rf x")[0 .. 1] ==
      @[(gtFunctionName, "\\r"), (gtFunctionName, "m")]
    check kindOf("l\\s -l", "\\s") == gtFunctionName
    check kindOf("echo a\\ b", "\\ ") == gtOperator

  test "words in a `${ }` take no roles, around a parenthesis too":
    check kindOf("printf '%s' \"${f%%+([0-9])}\" done", "done") == gtIdentifier
    check kindOf("echo ${x//@(a|b)/y} rest", "b") == gtIdentifier
    check kindOf("echo ${x//@(a|b)/y} rest", "rest") == gtIdentifier
    check kindOf("echo $(echo ${x/@(a|b)/} | wc) rest", "wc") == gtFunctionName

  test "a `${ }` ends at its first `}`, as Bash reads it":
    check kindOf("echo ${x/{a,b}/y} rest", "rest") == gtIdentifier
    check kindOf("echo ${x/{a,b}/y} rest", "}", 2) == gtNone

  test "`!` negates a pipeline after `time`":
    check kindOf("time ! grep -q x f", "grep") == gtFunctionName
    check kindOf("time -p ! grep x", "grep") == gtFunctionName
    check kindOf("! time grep x", "time") == gtKeyword
    check kindOf("! ! grep x", "grep") == gtFunctionName
    check kindOf("[[ ! -f x ]] && ls", "ls") == gtFunctionName

  test "a backquote closes what was left open in it":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("x=`[[ -f a` ; ls")
    while true:
      g.shellNextToken()
      if g.kind == gtEof:
        break
    check g.lang.shell.contexts == ""
    check kindOf("echo `a=(b c` d", "d") == gtIdentifier

  test "a `[[ ]]` goes on over a line break only where Bash reads one":
    # Bash goes on after `[[`, `&&`, `||`, `!` or `(`, or before `]]`, `&&`,
    # `||` or `)`.
    check kindOf("[[\n-n x ]] && ls", "ls") == gtFunctionName
    check kindOf("[[ -n x &&\n-n y ]] && ls", "ls") == gtFunctionName
    check kindOf("[[ !\n-z x ]] && ls", "ls") == gtFunctionName
    check kindOf("[[ ( -n x\n) ]] && ls", "ls") == gtFunctionName
    check kindOf("[[ -n x\n]] && ls", "ls") == gtFunctionName
    check kindOf("[[ -n x\n&& -n y ]] && ls", "ls") == gtFunctionName
    check kindOf("[[ -n x\n# c\n|| -n y ]] && ls", "ls") == gtFunctionName
    check kindOf("[[ -n x \\\ny ]] && ls", "ls") == gtFunctionName
    # Elsewhere Bash rejects the line, which then starts a command.
    check tokenKinds("if [[ -f x\nthen\n  echo a\nfi\nls")[^5 .. ^1] ==
      @[
        (gtKeyword, "then"),
        (gtBuiltin, "echo"),
        (gtIdentifier, "a"),
        (gtKeyword, "fi"),
        (gtFunctionName, "ls"),
      ]
    check kindOf("[[ -f x]] && ls\nls", "ls", 2) == gtFunctionName

  test "an array ends where the shell rejects what comes":
    check kindOf("arr=( a b\nmake && ls\nls", "ls") == gtFunctionName
    check kindOf("arr=( a b\nmake && ls\nls", "ls", 2) == gtFunctionName
    check kindOf("a=(x | ls", "ls") == gtFunctionName
    check kindOf("a=(x ; ls", "ls") == gtFunctionName
    check kindOf("a=(x > y) ls", "ls") == gtFunctionName
    check kindOf("a=(\nthen\nfi\n) ls", "then") == gtIdentifier

  test "a loop's body may start on the line after its name":
    check tokenKinds("for i\n{ ls; }")[2 .. 3] ==
      @[(gtKeyword, "{"), (gtFunctionName, "ls")]
    check kindOf("for i\nin a b; do ls; done", "in") == gtKeyword

  test "a brace with a word next to it is part of it":
    check kindOf("ls; {echo a}", "{") == gtFunctionName

  test "a line continuation right after a word ends it":
    for lineBreak in ["\n", "\r\n"]:
      let cut = "\\" & lineBreak
      check kindOf("if a; then" & cut & " ls; fi", "then") == gtKeyword
      check kindOf("if a; then" & cut & " ls; fi", "ls") == gtFunctionName
      check kindOf("for i in a; do" & cut & " ls; done", "ls") == gtFunctionName
      check kindOf("[[ -f x ]]" & cut & "  && ls", "ls") == gtFunctionName
      check kindOf("!" & cut & " ls", "ls") == gtFunctionName
      check kindOf("echo" & cut & " a", "echo") == gtBuiltin

  test "an assignment before a command is one where Bash reads it so":
    # What `LEFT=1 echo` does in Bash 5.3.
    for left in [
      "a", "_a", "a1", "a[1]", "a['[']", "a['\\[']", "a[\"]\"]", "a[\\[]", "a[$b]",
      "a[${b}]", "a[$((1+1))]", "a[b[1]]", "a[1,2]",
    ]:
      for op in ["=", "+="]:
        checkpoint left & op
        check kindOf(left & op & "1 echo", "echo") == gtBuiltin
    for left in ["1", "12", "1[1]", "a-b", "a.b", "a[1]b"]:
      for op in ["=", "+="]:
        checkpoint left & op
        check kindOf(left & op & "1 echo", "echo") == gtIdentifier

  test "a comment line below an unfinished `((` is one":
    for open in ["(( i += 1 )", "x=$(( 1 +", "$(( a[1"]:
      checkpoint open
      check kindOf(open & "\n  # it's\nls", "# it's") == gtComment
      check kindOf(open & "\n#it's\nls", "#it's") == gtComment
    # Not elsewhere in it.
    check kindOf("(( 10#7 ))", "#") == gtPunctuation

  test "a comment in subshells that start with `((` is one":
    for open in ["((echo a) ", "x=$((echo a) ", "((echo a; echo b)\t"]:
      checkpoint open
      check kindOf(open & "# it's\n)\nls", "# it's") == gtComment
      check kindOf(open & "#it's\n)\nls", "#it's") == gtComment
    # A subscript's own.
    check kindOf("x=$(( a[b #c] ))", "#") == gtPunctuation

  test "a `\\` continues a line of arithmetic onto an indented one":
    for indent in ["", "  ", "\t"]:
      checkpoint indent
      let code = "(( a && \\\n" & indent & "done << 2 ))\nls"
      check kindOf(code, "done") == gtIdentifier
      check kindOf(code, "ls") == gtFunctionName
    # Only the line right after it.
    check kindOf("(( a && \\\n  b\n  done", "done") == gtKeyword

  test "only Bash's own builtins are colored as one":
    for word in ["mapfile", "readarray", "caller", "compopt", "read"]:
      check kindOf(word & " x", word) == gtBuiltin
    for word in ["print", "whence", "login"]:
      check kindOf(word & " x", word) == gtFunctionName

  test "an operand first on a line of arithmetic does not drop it":
    for rest in [
      " << 1", " >> 2", " <<= 1", " < 5", " + b", " - b", " * b", " == b", " != b",
      " <= b", " , b", " ? b : c", " |= b", " )",
    ]:
      checkpoint rest
      let code = "x=$(( (\n  done" & rest & "\n)); echo \"a\"\nls"
      check kindOf(code, "done") == gtIdentifier
    let code = "x=$((\n  done << 1\n)); echo \"a\"\nls"
    check kindOf(code, "echo") == gtBuiltin
    check kindOf(code, "ls") == gtFunctionName
    # What follows a command.
    for rest in ["", " < file", " > file", " << EOF", " | sort", " && ls", " &", ";"]:
      checkpoint rest
      check kindOf("if (( x\n  done" & rest, "done") == gtKeyword

  test "few words are reserved after an assignment or a redirection":
    for prefix in ["a=1 ", "a=(1) ", "a=$(b) ", ">x ", "2>&- ", "a=1 >x ", ">x a=1 "]:
      checkpoint prefix
      for word in ["time", "if", "case", "{", "!", "coproc"]:
        checkpoint word
        check kindOf(prefix & word & " y", word) != gtKeyword
      check kindOf(prefix & "declare y", "declare") == gtKeyword
      check kindOf(prefix & "echo y", "echo") == gtBuiltin
      check kindOf(prefix & "y z", "y") == gtFunctionName
      # Until the command ends.
      for separator in ["\n", "; ", " && "]:
        check kindOf(prefix & separator & "if y", "if") == gtKeyword
    check kindOf("x=\"$(a=1 case y)\" b\nls", "ls") == gtFunctionName

  test "the builtins that take an array over lines do":
    for word in ["alias", "eval", "let"]:
      checkpoint word
      let code = word & " x=(\n  y\n)\nls"
      check kindOf(code, word) == gtBuiltin
      check kindOf(code, "y") == gtIdentifier
      check kindOf(code, "ls") == gtFunctionName
