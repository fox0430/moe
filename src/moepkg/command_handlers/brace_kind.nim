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

## What a `{` is around, by the code before it, for line_indent.nim.

import std/strutils
import ../syntax/[tokenizer, syntax_jslike]
import smart_indent

type
  BraceKind* = enum ## What a `{` is around.
    bkStatements
    bkItems ## Only where that is sure: a line after a `,` starts anew in it.
    bkMembers ## Of a class or interface in the JS family.
    bkUnknown ## The code before it does not say.

  CodeToken = object ## A word, a literal, or one character of a mark.
    text: string
    spaced: bool ## A blank is before it.
    hasFunc, hasBlockWord: bool
      ## Whether it or a token before it is Go's `func`, or one of `GoBlockWords`.

  CodeHead = object ## How far the code of a bracket has been read, in Go.
    read: int ## The tokens read so far.
    hasValue: bool ## An operand is complete.

  LineCode* = object ## The code of a line, as far as it is read.
    open: seq[seq[CodeToken]]
      ## By the brackets the line is in, from the one it starts in: each from
      ## that bracket or the last `;` on, without what brackets closed since hold.
    heads: seq[CodeHead] ## For each of `open`, in Go.
    spaced, started: bool
    above: seq[seq[CodeToken]] ## All that of the line of code above.
    aboveHeads: seq[CodeHead]

const
  WordStartChars = IdentStartChars + {'$', '\x80' .. '\xFF'}
    ## With the bytes of `é` or `猫`.
  WordChars = WordStartChars + Digits
  GoBlockWords =
    ["func", "if", "else", "for", "switch", "select", "struct", "interface", "case"]
  GoValueWords = ["return", "range", "go", "defer", "var"]
    ## What a value or type comes after, besides `GoBlockWords`.
  LambdaWords = ["return", "co_return", "co_yield", "co_await", "throw", "case"]
    ## What a `[` right after starts a C++ lambda.
  AttributeWords = ["__attribute__", "__attribute", "__declspec", "alignas"]
    ## Before a `(...)`.

proc endsArrayType(code: openArray[CodeToken], last: int): bool =
  ## Whether the `]` at `last` is that of `int a[]` or an index, not of a C++
  ## lambda's captures.
  var i = last
  while i >= 0 and code[i].text == "]":
    dec i
  i >= 0 and code[i].text[0] in WordChars + {'>', '"'} and code[i].text notin LambdaWords

proc startLine*(code: var LineCode) =
  code.open = @[newSeq[CodeToken]()]
  code.heads = @[CodeHead()]
  code.spaced = false
  code.started = false

proc add(code: var LineCode, text: string) =
  var token = CodeToken(text: text, spaced: code.spaced)
  let last = code.open[^1].high
  if last >= 0:
    token.hasFunc = code.open[^1][last].hasFunc
    token.hasBlockWord = code.open[^1][last].hasBlockWord
  code.open[^1].add token
  code.spaced = false
  code.started = true

proc addWord*(code: var LineCode, text: string) =
  ## A word, or the rest of one: the lexer cuts it at a `$` or a letter
  ## outside ASCII.
  if not code.spaced and code.open[^1].len > 0 and
      code.open[^1][^1].text[^1] in WordChars:
    code.open[^1][^1].text.add text
  else:
    code.add text
  # Again for a longer word: `func` may go on as `func猫`.
  let
    last = code.open[^1].high
    word = code.open[^1][last].text
  code.open[^1][last].hasFunc =
    word == "func" or (last > 0 and code.open[^1][last - 1].hasFunc)
  code.open[^1][last].hasBlockWord =
    word in GoBlockWords or (last > 0 and code.open[^1][last - 1].hasBlockWord)

proc addString*(code: var LineCode) =
  ## What a string or a regular expression says is no word of the code.
  code.add "\""

proc addOpener*(code: var LineCode, c: char) =
  code.open.add newSeq[CodeToken]()
  code.heads.add CodeHead()
  code.add $c

proc addCloser*(code: var LineCode, c: char) =
  if code.open.len > 1:
    code.open.setLen(code.open.high)
    code.heads.setLen(code.open.len)
  else:
    # Opened on a line above.
    code.open[0].setLen(0)
    code.heads[0] = CodeHead()
  code.add $c

proc addMark*(code: var LineCode, c: char) =
  ## One character of a mark, or a blank.
  case c
  of ' ', '\t':
    code.spaced = true
  of ';':
    code.open[^1].setLen(0)
    code.heads[^1] = CodeHead()
    code.spaced = false
    code.started = true
  of WordChars:
    code.addWord $c
  else:
    code.add $c

proc opensList(
    language: SourceLanguage, code: seq[seq[CodeToken]], outer: BraceKind
): bool =
  ## Whether a `{` after `code`, in a bracket around `outer`, holds items.
  if language in {langLua, langRust}:
    return true
  # By index: `[^1]` would copy the whole list.
  let
    inner = code.high
    last = code[inner].high
  if last < 0:
    return false
  case code[inner][last].text[0]
  of '{':
    # A list in a list, or a block in a block.
    return outer == bkItems
  of '(':
    return language != langC # GNU's `({ ... })`.
  of '[', '=', ',':
    return true
  of ']':
    return language notin {langCss, langScss} and code[inner].endsArrayType(last)
  of '>':
    if last > 0 and code[inner][last - 1].text in ["=", "-"]:
      return false # The body of a lambda.
  else:
    discard
  # Past the last of these words, a `)`, a `}`, `delegate` or a lambda's
  # captures make it the body of a function or lambda.
  var inBrace = false
  for i in countdown(code.high, 0):
    for k in countdown(code[i].high, 0):
      case code[i][k].text
      of ")", "}":
        if k == 0 or code[i][k - 1].text notin AttributeWords:
          return false
      of "]":
        if language == langCpp and not code[i].endsArrayType(k):
          return false
      of "delegate":
        if language == langCsharp:
          return false
      of "new", "return":
        return true
      of "enum":
        return not inBrace # Else the body of a Java value.
      else:
        discard
    if i > 0 and (code[i].len == 0 or code[i][0].text[0] notin Openers):
      return false # After a `;`.
    if code[i].len > 0 and code[i][0].text == "{":
      if i == inner and outer != bkItems:
        return false # In a block, which what is around it says nothing of.
      inBrace = true

proc goTypeEnd(code: openArray[CodeToken], first: int): int =
  ## The token after the Go type that starts at `first`; -1 when none does.
  result = first
  while result < code.len:
    let text = code[result].text
    case text
    of "]", "*", "chan":
      inc result
    of "map":
      result += 2 # With the `]` of its key.
    of "<":
      # `<-chan`, or the `<-` of `chan<-`.
      if result + 1 > code.high or code[result + 1].text != "-":
        return -1
      result += 2
    of "struct", "interface":
      if result < code.high and code[result + 1].text != "}":
        return -1
      return result + 2 # Past the end when its `{` is still to come.
    of "func":
      if result == code.high or code[result + 1].text != ")":
        return -1
      result += 2
      let returned = code.goTypeEnd(result)
      return if returned < 0: result else: returned
    of ")":
      return result + 1
    else:
      if text[0] notin WordStartChars or text in GoBlockWords:
        return -1
      inc result
      while result < code.high and code[result].text == ".":
        result += 2
      if result < code.len and code[result].text == "]" and not code[result].spaced:
        inc result # Of its type arguments.
      return
  result = -1

proc goFuncEnd(code: openArray[CodeToken], first: int): int =
  ## The token after the head of the function whose `func` is at `first`.
  result = first + 1
  if result < code.high and code[result].text == ")" and
      code[result + 1].text[0] in WordStartChars and result + 2 < code.len and
      code[result + 2].text == ")":
    inc result # A receiver.
  if result < code.len and code[result].text[0] in WordStartChars:
    inc result
    if result < code.len and code[result].text == "]":
      inc result # Its type parameters.
  if result < code.len and code[result].text == ")":
    inc result
  let returned = code.goTypeEnd(result)
  if returned > 0:
    result = returned

proc endsGoLiteral(head: var CodeHead, code: openArray[CodeToken]): bool =
  ## Whether the type of a list or map literal ends `code`, as `[]func()` does
  ## where a value goes, but not in `func f() []func()`.
  while head.read < code.len:
    let
      i = head.read
      text = code[i].text
      isFunc = text == "func"
      last =
        if isFunc:
          code.goFuncEnd(i)
        elif not head.hasValue and text in ["]", "map"]:
          code.goTypeEnd(i)
        else:
          -1
    if last >= code.len:
      return last == code.len and not isFunc # Read again if more follows.
    head.read = max(last, i + 1)
    head.hasValue =
      last > 0 or text[0] in Closers + {'"'} or
      (text[0] in WordChars and text notin GoBlockWords and text notin GoValueWords)

proc goBrace(
    head: var CodeHead, code: openArray[CodeToken], outer: BraceKind, adjacent: bool
): BraceKind =
  ## What a `{` after `code` in a bracket around `outer` is around, `adjacent`
  ## to that code or not. gofmt puts a blank before the `{` of a block, and none
  ## before that of a literal.
  if code.len == 0:
    return bkStatements
  let last = code[^1].text
  case last[0]
  of '(', '[', ',', '=':
    return bkItems
  of '{', ':':
    # In a literal, or a block in a block or under a `case`.
    return if outer == bkItems: bkItems else: bkUnknown
  else:
    if adjacent and code[^1].hasFunc and head.endsGoLiteral(code):
      return bkItems
    if last == ")":
      return bkStatements
  if code[^1].hasFunc:
    return bkStatements
  let inHead = code[^1].hasBlockWord
  if not adjacent:
    return if inHead: bkStatements else: bkUnknown
  if not inHead or last == "}":
    return bkItems
  # In the head of a block `T{` needs brackets around it, but `[]T{` does not.
  var i = code.high
  while i > 0 and not code[i].spaced and
      (code[i].text[0] in WordChars or code[i].text in [".", "*"]):
    dec i
  if i < code.high and code[i].text == "]": bkItems else: bkStatements

proc jsBraceKind*(holds: JsHolds): BraceKind =
  ## What a `{` of the JS family is around, as its lexer has it.
  case holds
  of jhStatements: bkStatements
  of jhItems: bkItems
  of jhMembers: bkMembers
  of jhNone, jhUnsure: bkUnknown

proc braceKind*(
    code: var LineCode, language: SourceLanguage, outer: BraceKind, before: char
): BraceKind =
  ## What a `{` after `code`, in a bracket around `outer`, is around. `before` is
  ## the character right before it. For one that starts its line, the line above
  ## says it.
  template read(open: seq[seq[CodeToken]], heads: var seq[CodeHead]): BraceKind =
    if language == langGo:
      heads[heads.high].goBrace(open[open.high], outer, before notin {' ', '\t'})
    elif language.opensList(open, outer):
      bkItems
    else:
      bkStatements

  if code.started:
    code.open.read(code.heads)
  elif code.above.len > 0:
    code.above.read(code.aboveHeads)
  elif language in {langLua, langRust}:
    bkItems
  else:
    bkStatements

proc endLine*(code: var LineCode) =
  ## Keeps the line for a `{` that starts the next one.
  swap(code.above, code.open)
  swap(code.aboveHeads, code.heads)
