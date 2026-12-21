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

import std/[unittest, options, os, strutils]

import ../src/moepkg/shell_completion
import ../src/moepkg/highlight
import ../src/moepkg/syntax/[tokenizer, dispatch]

proc expands(text: string, language = langBash): bool =
  expandsVariable(text, text.len, none(TokenizerState), language)

suite "Shell completion - variables":
  setup:
    putEnv("MOE_TEST_SHELL_COMPLETION", "1")
  teardown:
    delEnv("MOE_TEST_SHELL_COMPLETION")

  test "Environment variables":
    check "MOE_TEST_SHELL_COMPLETION" in environmentVariables()

  test "Variable names":
    check "HOME".isVariableName
    check "_x1".isVariableName
    check not "1x".isVariableName
    check not "a-b".isVariableName
    check not "".isVariableName

suite "Shell completion - a variable being expanded":
  test "After $ and ${":
    check expands("echo $")
    check expands("$")
    check expands("echo ${")
    check expands("echo ${#")
    check expands("echo ${!")
    check expands("x=$(echo $")
    check expands("echo `$")

  test "In double quotes":
    check expands("echo \"$")
    check expands("echo \"a\\\\$")
    check expands("echo \"${")

  test "In a parameter expansion and arithmetic":
    check expands("echo ${x:-$")
    check expands("echo ${x:-\"$")
    check expands("echo $((a+$")

  test "Past Zsh's flags":
    check expands("echo ${+", langZsh)
    check expands("echo ${=", langZsh)
    check expands("echo ${(k)", langZsh)
    for flags in ["(U)#", "^=~", "^#", "~+", "(j:x:)", "(j:, :)", "(s.).)", "(P)${"]:
      check expands("echo ${" & flags, langZsh)
      check expands("echo \"${" & flags, langZsh)
    for flags in [
      "(s.(.)", "(j.(.)", "(s[(])", "(s<)>)", "(s())", "(j:':)", "(j:\":)",
      "(l:5::(::):)", "(l(5)(-)(+))", "(j:${(:)",
    ]:
      check expands("echo ${" & flags, langZsh)
    # A `)` closing something other than the flags.
    for text in [
      "(M)path:#(a|b)", "(U)x:-$(cmd)", "(U)x:-$(cmd)^", "(U)path:#${(M)y}(a)", "(j:)"
    ]:
      check not expands("echo ${" & text, langZsh)
    check expands("echo ${(j:':)x} $", langZsh)
    for text in ["(k", "#=", "+#", "x:-(a)", "x:-$(a)"]:
      check not expands("echo ${" & text, langZsh)

  test "Not past the name or a word of the expansion":
    check not expands("echo ${x:-")
    check not expands("echo ${x}")
    check not expands("echo ${ ")
    # Not for special parameters or missing names.
    for text in ["@:-", "@/", "*%", "?:-", "-:-", "1:-", "#:-", "##", "#!", "+", "x#"]:
      check not expands("echo ${" & text)
      check not expands("echo \"${" & text)
    for text in ["@:-", ":-", "(%):-"]:
      check not expands("echo ${" & text, langZsh)

  test "Past Zsh's flags with no braces":
    for flags in ["+", "#", "=", "~", "^", "^=~", "^#", "~+"]:
      check expands("echo $" & flags, langZsh)
    check expands("echo \"$+", langZsh)
    check expands("cat <<EOF\n$+", langZsh)
    check not expands("echo \\$+", langZsh)
    check not expands("echo $$+", langZsh)
    check not expands("echo $#+", langZsh)
    check not expands("echo a=~", langZsh)
    # In Bash `$#` is the count of arguments, and `$+` no expansion.
    check not expands("echo $#")
    check not expands("echo $+")

  test "Not on a heredoc's end marker":
    check not expands("cat <<$")
    check not expands("cat <<-$")
    check not expands("cat << $")
    check not expands("cat <<\"$")
    check not expands("cat <<E$")
    check expands("cat <<EOF $")
    check expands("cat <<EOF; echo $")
    check expands("echo $((1<<$")

  test "Not on a heredoc's end marker a `\\` continuation carries on":
    proc expandsOnNext(first, second: string): bool =
      var g = GeneralTokenizer()
      g.initGeneralTokenizer(first & "\n")
      while g.pos <= first.len:
        g.getNextToken(langBash)
      expandsVariable(second, second.len, some(captureTokenizerState(g)), langBash)

    check not expandsOnNext("cat <<EO\\", "F$")
    check not expandsOnNext("cat <<\"EO\\", "F $")
    check expandsOnNext("cat <<EO\\", "F $")
    check expandsOnNext("cat <<EO\\", "F\n$")

  test "Not after anything else":
    check not expands("echo ")
    check not expands("echo {")
    check not expands("")

  test "Not after the $$ parameter":
    check not expands("echo $$")
    check not expands("echo \"$$")
    check not expands("echo ${x:-$$")
    check not expands("echo $${")
    check not expands("echo \"$${")
    check expands("echo $$${")
    check expands("echo $$$")

  test "Not after an escaped $":
    check not expands("echo \\$")
    check not expands("echo \"\\$")

  test "Not where nothing expands":
    check not expands("echo '$")
    check not expands("echo $'$")
    check not expands("# $")
    check not expands("echo a # $")
    check not expands("#! $")
    check not expands("#!/bin/sh $")

  test "In a heredoc's body when its marker is not quoted":
    check expands("cat <<EOF\n$")
    check expands("cat <<EOF\nUser: $")
    check expands("cat <<-EOF\n\t$")
    # Its body opens no `${ }`, so only a `$` is seen.
    check not expands("cat <<EOF\n${")
    check not expands("cat <<EOF\n\\$")
    check not expands("cat <<EOF\n$$")
    check not expands("cat <<EOF\n\\${")
    for marker in ["'EOF'", "\"EOF\"", "\\EOF", "E\"O\"F"]:
      check not expands("cat <<" & marker & "\n$")
      check not expands("cat <<-" & marker & "\n\t$")
    check not expands("cat <<EOF\nx\nEOF\n'$")

  test "From the state a line starts in":
    var g = GeneralTokenizer()
    g.initGeneralTokenizer("echo 'a\n")
    while g.pos < 8:
      g.getNextToken(langBash)
    check not expandsVariable("$", 1, some(captureTokenizerState(g)), langBash)

  test "Reads the rest of the line as the highlight does":
    proc expandsAt(line: string, stop: int): bool =
      expandsVariable(line & "\n", stop, none(TokenizerState), langBash)

    # The `]` past the word makes `[` a subscript, so `<<` shifts.
    check expandsAt("arr[1<<$HOME]=1", 8)
    # A token reaching past the word is read with the line cut there.
    check expandsAt("echo $HOME", 6)
    check expandsAt("echo \"${HOME}\"", 8)
    check not expandsAt("echo '$HOME'", 7)
    check not expandsAt("cat <<EOF", 6)

  test "Not Fish, whose lexer keeps no quoting context":
    check langFish notin CompletionShellLanguages

suite "Shell completion - lines read from the state they start in":
  # Lines are read from the entering state the highlight uses, assuming every
  # token ends at a line break. Helpers do not assert on failure.
  type Tokens = seq[(int, int, TokenClass)]

  proc tokens(
      text: string, state: Option[TokenizerState], language: SourceLanguage
  ): tuple[list: Tokens, states: seq[TokenizerState]] =
    ## With the state after each line break.
    var g = GeneralTokenizer()
    g.initGeneralTokenizer(text)
    if state.isSome:
      g.restoreTokenizerState(state.get)
    while true:
      g.getNextToken(language)
      if g.kind == gtEof or g.start > text.high:
        break
      result.list.add (g.start, g.length, g.kind)
      let last = g.start + g.length - 1
      if last <= text.high and text[last] == '\n':
        result.states.add captureTokenizerState(g)

  proc tokensByLine(
      lines: seq[string], states: seq[TokenizerState], language: SourceLanguage
  ): Tokens =
    var offset = 0
    for i, line in lines:
      let entering =
        if i > 0:
          some(states[i - 1])
        else:
          none(TokenizerState)
      for t in tokens(line, entering, language).list:
        result.add (t[0] + offset, t[1], t[2])
      offset += line.len

  test "Strings and heredocs over lines":
    const text =
      "echo 'a\nb $x\nc'\n" & "echo \"a\n$b ${c:-d\ne}\"\n" & "echo $'a\\n\nb'\n" &
      "cat <<EOF\n$x\n  EOF\nEOF\n" & "cat <<-'E'\n\t$y\n\tE\n" & "x=$(echo 'a\nb')\n" &
      "echo done\n"
    for language in CompletionShellLanguages:
      let whole = tokens(text, none(TokenizerState), language)
      # A token running over a line break would leave its line without a state.
      require whole.states.len == text.count('\n')
      let read = tokensByLine(text.splitLines(keepEol = true), whole.states, language)
      check read == whole.list
