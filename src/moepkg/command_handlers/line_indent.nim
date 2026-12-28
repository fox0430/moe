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

## Where a line already written goes, for `==`.
##
## No buffer/state mutation. smart_indent.nim answers for the line Enter opens,
## counting from the line above it. A written line counts from the start of the
## statement above it instead, which may be further up, and may be one that
## goes on with that statement, whose depth is a matter of style.

import std/[algorithm, options, strutils]
import ../syntax/tokenizer
import ../buffer/core
import smart_indent

type
  IndentLeeway* = enum ## An indent the line may keep, other than the one it is given.
    ilDeeper ## Any deeper: it goes on with the statement above.
    ilTwoDeeper ## Up to two steps deeper: it may go on, but nothing shows that.
    ilShallower ## Any shallower: only its indent says which block it is in.
    ilStepBack ## Up to one step shallower: styles differ.

  LineIndentKind* = enum
    likKeep ## The line stays: its indent is text, or nothing says where it goes.
    likNoRules ## The language has no rules.
    likAt

  LineIndent* = object
    case kind*: LineIndentKind
    of likKeep, likNoRules:
      discard
    of likAt:
      at*: NewLineIndent ## `alignTo` -1 is the left edge.
      leeway*: set[IndentLeeway]
      others*: seq[NewLineIndent] ## The line stays when it is already at one.
      below*: int
        ## A comment stays when it is level with this line of code under it, if
        ## that one stays too; -1 for none.

  BraceKind = enum ## What a `{` is around.
    bkStatements
    bkItems ## Only where that is sure: a line after a `,` starts anew in it.
    bkMembers ## Of a class or interface in the JS family.
    bkUnknown ## The code before it does not say.

  OpenBracket = object
    ch: char
    line: int
    hung: bool ## Code follows it on its line, which lines below may line up with.
    holds: BraceKind ## For a `{`.
    inner: int ## The byte of the code after it on its line.

  LineStart = object ## What a line begins in.
    depth: int ## The brackets open.
    parent: int ## The line of the innermost one; -1 for none.
    inner: int ## The byte of the code after that one on its line; -1 for none.
    brace: bool ## The innermost is a `{`, or there is none.
    list: bool ## The innermost is a `{` around items.
    members: bool ## The innermost is a `{` around members.
    code: bool ## Its indent is code's: others may line up with it.
    inElement: bool ## It begins inside a JSX tag or element.
    solid: bool ## It has code, more than the end of a string.
    label: bool ## A label for `goto` is all its code.
    ended: int ## The brackets closed above it that open too far above to be read.

  Outline = object ## The lines above one, and that one last, by line from `first`.
    language: SourceLanguage
    first, last: int
    lines: seq[TokenLine]
    starts: seq[LineStart]
    open: seq[OpenBracket] ## Those open where the last line begins.
    lost: bool ## A line above opens a bracket past 'synmaxcol'.
    ended: int ## As in `LineStart`, so far.
    known: ref seq[Option[Continuing]] ## What `continuing` has said of each line.
    heads: ref seq[Option[ListHead]] ## What `listHead` has said of each line.

  Continuing = enum
    coNo ## Something shows that a statement or item starts.
    coUnsure ## Nothing shows either way: it goes as with `coNo`, or stays.
    coMaybe ## The statement above has no end, which may be how it is written.
    coYes

  ListHead = enum ## What the items with a `,` above a line go back to.
    lhOther
    lhDeclaration
    lhUnread ## It is too far above to be read.

  CodeToken = object ## A word, a literal, or one character of a mark.
    text: string
    spaced: bool ## A blank is before it.
    endsBody: bool ## The `}` of a body, which what it belongs to ends with.
    hasFunc, hasBlockWord: bool
      ## Whether it or a token before it is Go's `func`, or one of `GoBlockWords`.

  LineCode = object ## The code of a line, as far as it is read.
    open: seq[seq[CodeToken]]
      ## By the brackets the line is in, from the one it starts in: each from
      ## that bracket or the last `;` on, without what brackets closed since hold.
    spaced, started: bool
    above: seq[seq[CodeToken]] ## All that of the line of code above.

const
  WordStartChars = IdentStartChars + {'$', '\x80' .. '\xFF'}
    ## With the bytes of `é` or `猫`.
  WordChars = WordStartChars + Digits
  OffsideLanguages = {langNim, langPython, langYaml} ## Where the indent ends blocks.
  SemicolonLanguages =
    {langC, langCpp, langCsharp, langCss, langJava, langRust, langScss}
  OperatorLanguages = BracelessLanguages + {langGo, langLua, langNim, langRust}
  RuledLanguages =
    OffsideLanguages + ShellLanguages + SemicolonLanguages + OperatorLanguages +
    {langHyprland, langJson, langJsonc, langTcl, langToml}
    ## The rest have blocks no rule here reads, which brackets alone would
    ## flatten.
  WordOperatorLanguages = {langLua, langNim}
  OperatorWords = ["and", "or"]
  NimOperatorWords =
    ["and", "or", "xor", "div", "mod", "shl", "shr", "in", "notin", "is", "isnot"]
  NimPrefixWords = ["not", "as", "of"] ## Go on below, but may start a line.
  NimBranchWords = ["elif", "else", "of", "except", "finally"]
  HighlightFamilies = [
    {langC, langCpp},
    AsiLanguages,
    {langJson, langJsonc},
    {langCss, langScss},
    ShellLanguages,
  ] ## Whose highlighting reads each other's structure.
  DeclarationWords = ["let", "const", "var"]
  UnfinishedWords = [
    "if", "elseif", "while", "until", "not", "in", "instanceof", "as", "extends",
    "implements", "satisfies", "new", "await", "typeof",
  ] ## More has to come after one, in the JS family.
  LuaUnfinishedWords = ["if", "elseif", "while", "until", "not", "in"]
  GoingOnWords = ["in", "instanceof", "as", "extends", "implements", "satisfies"]
    ## What no statement of the JS family starts with.
  NimValueWords = ["return", "discard", "raise", "yield"] ## With a value or not.
  NimDeclarationWords = [
    "proc", "func", "method", "iterator", "template", "macro", "converter", "type",
    "let", "var", "const", "import", "from", "export", "include", "when", "if", "for",
    "while", "case", "try", "block", "return", "discard",
  ] ## What starts a statement after the `,` of an enum's last value.
  NimRoutineWords =
    ["proc", "func", "method", "iterator", "template", "macro", "converter"]
  NimStatementWords = [
    "type", "let", "var", "const", "import", "from", "export", "include", "for",
    "while", "break", "continue", "defer", "return", "discard", "raise", "yield",
  ] ## What starts no value.
  GoBlockWords =
    ["func", "if", "else", "for", "switch", "select", "struct", "interface", "case"]
  LabelLanguages = BracelessLanguages + {langGo}
  GotoLanguages = {langC, langCpp, langGo}
  SplicedCommentLanguages = {langC, langCpp, langTcl}
    ## Where a `\` at the end of a comment goes on with it below.
  AccessWords = ["public", "private", "protected"]
  HeaderWords =
    ["if", "for", "while", "else", "do", "switch", "foreach", "try", "catch", "finally"]
    ## What starts a statement whose head a line break may follow.
  CsharpHeaderWords = ["using", "lock", "fixed"] ## Which stack at one depth.
  TrailingOperators = ["+", "-", "||", "&&", "|", "<<", "^", "%", ".", "=>", "..", "??"]
    ## No `*`, `&` or `>`: those also end a type.
  LeadingOperators = [
    "&&", "||", "?", ":", "|", "+", "=", "<<", "->", "?.", "==", "??", "%", "===", "!=="
  ] ## No `*`, `&` or `-`: those also start a statement.
  PrefixOperators = ["!", "~", "++", "--", "...", "@", "#"] ## Never between operands.
  PostfixOperators = ["!", "++", "--", "..."] ## The last for varargs and packs.
  JsValueWords = [
    "return", "default", "import", "export", "type", "const", "let", "var", "in", "of",
    "typeof", "await", "yield", "throw", "as", "satisfies", "extends",
  ] ## What a `{` right after is an object, a pattern or a type.
  TsPrefixOperators = ["readonly", "keyof", "unique"]
    ## Before a type. These and `is` may also name one.
  TsNameWords =
    ["class", "interface", "enum", "namespace", "module", "extends", "implements"]
    ## What a name comes after.
  TsNames =
    @TsPrefixOperators &
    @["is", "namespace", "module", "type", "of", "as", "satisfies"]
      ## Keywords that may be a name too.
  JsReservedWords = [
    "let", "var", "const", "new", "typeof", "await", "yield", "return", "throw", "case",
    "in", "instanceof", "void", "delete", "default", "else", "do",
  ] ## What a name for a parameter is not, but one may come after.
  LambdaWords = ["return", "co_return", "co_yield", "co_await", "throw", "case"]
    ## What a `[` right after starts a C++ lambda.
  AttributeWords = ["__attribute__", "__attribute", "__declspec", "alignas"]
    ## Before a `(...)`.
  JsBlockWords = ["else", "try", "catch", "finally", "do", "static"]
  JsModifiers = [
    "readonly", "static", "private", "public", "protected", "abstract", "async", "get",
    "set", "declare", "override", "accessor",
  ]

proc textOf(at: TokenLine, i: int): string =
  at.text[at.tokens[i].first .. at.tokens[i].last]

proc lastCode(at: TokenLine): int =
  ## Index of the last token of code; -1 for none.
  for i in countdown(at.tokens.high, 0):
    if at.tokens[i].kind notin {gtWhitespace} + CommentTokens:
      return i
  -1

proc cutAt(at: TokenLine): char =
  ## The last character of a line whose code goes past 'synmaxcol', where the
  ## tokens stop; else NUL.
  let stop = at.text.lastNonBlankBefore(at.text.len)
  if at.tokens.len > 0 and at.tokens[^1].kind notin CommentTokens and
      stop > at.tokens[^1].last:
    at.text[stop]
  else:
    '\0'

proc operatorAt(at: TokenLine, i, step: int): string =
  ## The operator that ends (`step` -1) or starts (1) with token `i`, which
  ## the lexer may have cut into characters.
  var i = i
  while i in 0 .. at.tokens.high and at.tokens[i].kind in {gtOperator, gtPunctuation}:
    let text = at.textOf(i)
    if text.len == 0 or text[0] in Openers + Closers + {';', ',', ' ', '`'}:
      break
    if step < 0:
      result = text & result
    else:
      result.add text
    i += step

proc isProperty(at: TokenLine, i: int): bool =
  ## Whether token `i` is the name after a `.`, not one after a `...`.
  let first = at.tokens[i].first
  first > 0 and at.text[first - 1] == '.' and not at.text[0 ..< first].endsWith("...")

proc leadingWord(at: TokenLine): string =
  ## The word the line starts with, past a `}`.
  let text = at.text.strip(trailing = false, chars = {' ', '\t', '}'})
  for c in text:
    if c notin IdentChars:
      break
    result.add c

proc readsAsLabel(at: TokenLine): bool =
  ## Whether a name and a `:` are all the code on the line.
  let last = at.lastCode
  if last < 0:
    return false
  let label = at.text[0 .. at.tokens[last].last].strip
  label.len > 1 and label[^1] == ':' and label[0] in IdentStartChars and
    label[0 .. ^2].allCharsInSet(IdentChars) and label[0 .. ^2] notin AccessWords and
    label != "default:"

proc needsOperand(at: TokenLine): bool =
  ## Whether the line ends with an operator that takes one more operand.
  let
    last = at.lastCode
    operator = at.operatorAt(last, -1)
  operator notin ["", ":"] and operator notin PostfixOperators and
    not at.tokens[last].endsType

proc startsNoNimValue(at: TokenLine): bool =
  ## Whether the Nim line starts with a branch, a statement or a named routine,
  ## which cannot be the value of a `return` above.
  let word = at.leadingWord
  if word in NimRoutineWords:
    let name = at.text.strip[word.len .. ^1].strip
    return name.len > 0 and name[0] in IdentStartChars + {'`'}
  word in NimBranchWords or word in NimStatementWords

proc isGotoLabel(outline: Outline, at: TokenLine): bool =
  ## Whether a label for `goto` is all the code on the line `at`, under those
  ## in `outline.starts`: an operand of a `? :` over lines reads the same.
  if outline.language notin GotoLanguages or not at.readsAsLabel:
    return false
  for l in countdown(outline.starts.high, 0):
    if outline.starts[l].solid:
      let above = outline.lines[l]
      return
        not above.needsOperand and (outline.starts[l].label or not above.readsAsLabel)
  true

proc isDirective(outline: Outline, at: TokenLine): bool =
  let head = at.codeHead
  outline.language in DirectiveLanguages and head >= 0 and
    at.tokens[head].kind == gtPreprocessor

proc isHeredocText(outline: Outline, at: TokenLine): bool =
  ## The first line of a here-document's body starts in code, but is text.
  let head = at.codeHead
  outline.language in ShellLanguages and head >= 0 and
    at.tokens[head].kind == gtLongStringLit

proc isDeclaration(outline: Outline, at: TokenLine): bool =
  ## Whether the line starts a declaration or `return`, whose names or values
  ## go on after a `,`.
  let word = at.leadingWord
  if word == "return" or word in DeclarationWords and outline.language in AsiLanguages or
      word == "local" and outline.language == langLua:
    let text = at.text.strip(trailing = false, chars = {' ', '\t', '}'})
    return not text[word.len .. ^1].strip.startsWith(':') # A key.

proc startsHeader(outline: Outline, at: TokenLine): bool =
  let word = at.leadingWord
  word in HeaderWords or (
    outline.language == langCsharp and word in CsharpHeaderWords and
    at.text.strip[word.len .. ^1].strip.startsWith('(')
  )

proc endsArrayType(code: openArray[CodeToken], last: int): bool =
  ## Whether the `]` at `last` is that of `int a[]` or an index, not of a C++
  ## lambda's captures.
  var i = last
  while i >= 0 and code[i].text == "]":
    dec i
  i >= 0 and code[i].text[0] in WordChars + {'>', '"'} and code[i].text notin LambdaWords

proc isKey(at: TokenLine): bool =
  ## Whether the line starts with what names a property or method.
  var i = at.codeHead
  proc next(i: int): int =
    result = i + 1
    while result <= at.tokens.high and at.tokens[result].kind == gtWhitespace:
      inc result

  while at.textOf(i) in JsModifiers and i.next <= at.tokens.high and
      at.text[at.tokens[i.next].first] in IdentStartChars + {'$', '[', '#', '"', '\''}:
    i = i.next
  if at.text[at.tokens[i].first] in {'[', '"', '\''}:
    return true
  # The lexer may cut a name at a `$`.
  let first = at.tokens[i].first
  var last = first
  while last < at.text.len and at.text[last] in IdentChars + {'$'}:
    inc last
  let after = firstNonBlankAt(at.text, last)
  last > first and after >= 0 and at.text[after] in {':', '(', '?', '='}

proc startLine(code: var LineCode) =
  code.open = @[newSeq[CodeToken]()]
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

proc addWord(code: var LineCode, text: string) =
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

proc addOpener(code: var LineCode, c: char) =
  code.open.add newSeq[CodeToken]()
  code.add $c

proc addCloser(code: var LineCode, c: char, endsBody: bool) =
  if code.open.len > 1:
    code.open.setLen(code.open.high)
  else:
    # Opened on a line above.
    code.open[0].setLen(0)
  code.add $c
  code.open[^1][^1].endsBody = endsBody

proc addMark(code: var LineCode, c: char) =
  ## One character of a mark, or a blank.
  case c
  of ' ', '\t':
    code.spaced = true
  of ';':
    code.open[^1].setLen(0)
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

proc closesAngle(code: openArray[CodeToken], i: int): bool =
  ## Whether a `>` is at `i`, but not that of a `=>`.
  code[i].text == ">" and (i == 0 or code[i - 1].text != "=")

proc angleEnd(code: openArray[CodeToken], first: int): int =
  ## The `>` of the `<` at `first`; -1 for none.
  var depth = 0
  for i in first .. code.high:
    if code[i].text == "<":
      inc depth
    elif code.closesAngle(i):
      dec depth
      if depth == 0:
        return i
  -1

proc isMethodName(code: openArray[CodeToken], i: int): bool =
  ## Whether the parameters of a method follow the word at `i`, as in
  ## `class<T>(a: T) {`.
  if i < code.high and code[i + 1].text == "<":
    let last = code.angleEnd(i + 1)
    last >= 0 and last < code.high and code[last + 1].text == ")"
  else:
    i < code.high and code[i + 1].text == ")"

proc headStart(code: openArray[CodeToken]): int =
  ## Where what a brace after `code` belongs to starts at the earliest: at the
  ## `}` of the last body, but not that of a `=> {}` in a `<...>`, as in
  ## `B<() => {}>`. A type has no other body in it: `a < 1 ? class {} : b > 2`
  ## compares.
  var
    depth = 0 # Of the `>` without their `<` so far.
    unsure = -1 # The last body in those, if they turn out to have none.
  for i in countdown(code.high, 0):
    if code[i].endsBody:
      let isLambda = i > 1 and code[i - 1].text == ">" and code[i - 2].text == "="
      if depth == 0 or not isLambda:
        return max(i, unsure)
      unsure = max(i, unsure)
    elif code.closesAngle(i):
      inc depth
    elif code[i].text == "<" and depth > 0:
      dec depth
      if depth == 0:
        unsure = -1
  max(unsure, 0)

proc isTsName(code: openArray[CodeToken], i: int): bool =
  ## Whether the word at `i` is a name, as in `class type {`, not a keyword.
  if i == 0 or code[i].text notin TsNames or code[i - 1].text notin TsNameWords:
    return false
  if code[i - 1].text == "extends":
    # In a `<...>` a type comes after it: `A<T extends keyof B>`.
    var depth = 0
    for k in countdown(i - 2, 0):
      if code.closesAngle(k):
        inc depth
      elif code[k].text == "<":
        if depth == 0:
          return false
        dec depth
  true

proc jsWord(code: openArray[CodeToken], i: int): string =
  ## The word at `i`, but not that of a property (`a.class`), a key, a method
  ## named `class` or another name.
  if (code[i].text == "class" and code.isMethodName(i)) or code.isTsName(i) or
      (i > 0 and code[i - 1].text == ".") or
      (i < code.high and code[i + 1].text == ":" and code[i].text[0] in WordStartChars):
    ""
  else:
    code[i].text

proc endsTypePredicate(code: openArray[CodeToken]): bool =
  ## Whether the last word is the `is` of `a is {b: c}`, not a name.
  let last = code.high
  if last < 1 or code[last].text != "is":
    return false
  let before = code[last - 1].text
  if before[0] notin WordStartChars or before == "is" or before in TsNameWords or
      before in TsPrefixOperators or before in JsReservedWords:
    return false
  # A type starts there: not that of `a as is`.
  last == 1 or code[last - 2].text in [":", "asserts"] or
    (last > 2 and code[last - 2].text == ">" and code[last - 3].text == "=")

proc jsBrace(code: openArray[CodeToken], outer: BraceKind, adjacent: bool): BraceKind =
  ## What a `{` after `code` in a bracket around `outer` is around, `adjacent`
  ## to that code or not.
  if code.len == 0:
    return bkStatements
  let last = code[^1].text
  case last[0]
  of '(', '[', ',':
    return bkItems
  of '{':
    # `a={{` in JSX, else a block in a block.
    return if adjacent: bkItems else: bkStatements
  of ')', '}':
    # `class A extends b(C) {`, else a block, as in `extends function() {`.
    var
      inClass = false
      isExtended = false
    for i in code.headStart .. code.high:
      case code.jsWord(i)
      of "class":
        inClass = true
      of "extends":
        isExtended = inClass
      of "function":
        inClass = false
        isExtended = false
      else:
        discard
    return if isExtended: bkMembers else: bkStatements
  of ':':
    if outer in {bkItems, bkMembers}:
      return bkItems
    if code.len == 2 and code[0].text[0] in WordChars + {'"'}:
      # A key, or a label as `default:` is.
      return outer
    for i in 0 .. code.high:
      case code.jsWord(i)
      of "case":
        return bkStatements
      of "?", "const", "let", "var":
        # A ternary, or the type of a name.
        return bkItems
      else:
        discard
    # The `} : {` or `: {` of a ternary over lines, or the type a function
    # returns.
    return if code.len == 1 or code[^2].text[0] in Closers: bkItems else: bkUnknown
  of '>':
    if code.len > 1 and code[^2].text == "=":
      return bkStatements
  of ']', '"':
    discard
  else:
    if last[0] notin WordChars:
      return bkItems
    let word = code.jsWord(code.high)
    if word in JsValueWords or (word.len > 0 and code.endsTypePredicate):
      return bkItems
    if word in JsBlockWords:
      return bkStatements
    if word in TsPrefixOperators:
      return bkUnknown # An object type, or the body of what has that name.
  # What a body before it belongs to has ended, but not a declaration or `? :`
  # around that.
  let head = code.headStart
  # From the end: the nearest is the one the brace belongs to.
  for i in countdown(code.high, head):
    let word = code.jsWord(i)
    if i == code.high or code[i + 1].text[0] in WordStartChars or
        (word == "class" and code[i + 1].text == "<"):
      case word
      of "enum":
        return bkItems
      of "class", "interface":
        return bkMembers
      of "namespace", "function":
        return bkStatements
      else:
        discard
  for i in head .. code.high:
    if code[i].text == ")":
      # A function with the type it returns.
      return bkStatements
  bkUnknown

proc endsFuncLiteral(code: openArray[CodeToken]): bool =
  ## Whether a Go `{` right after `code` is that of a literal of functions, as
  ## `[]func(){` is, not of a block after one.
  var i = code.high
  while i >= 0:
    if code[i].text in [",", ":", "="] or (
      code[i].text == "}" and (i == 0 or code[i - 1].text notin ["struct", "interface"])
    ):
      return false
    if code[i].text == "func" and (i == 0 or code[i - 1].text != ")"):
      # Not what another `func` returns.
      break
    dec i
  dec i
  var isList = false
  while i >= 0:
    if code[i].text in ["*", "chan", "map", "]"]:
      isList = isList or code[i].text == "]"
      dec i
    elif i > 1 and code[i].text == "-" and code[i - 1].text == "<" and
        "chan" in [code[i + 1].text, code[i - 2].text]:
      # Not that of `a[b] <- func(){`.
      i -= 2
    else:
      break
  # After a `)` it is what an outer `func` returns, and the `{` that one's body.
  # After another operand the `]` is that of an index, and a `*` multiplies.
  isList and (
    i < 0 or code[i].text in GoBlockWords or code[i].text in ["range", "return"] or
    code[i].text[0] notin WordChars + {')', '}', '"'}
  )

proc goBrace(code: openArray[CodeToken], outer: BraceKind, adjacent: bool): BraceKind =
  ## As `jsBrace`. gofmt puts a blank before the `{` of a block, and none before
  ## that of a literal.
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
    if adjacent and code.endsFuncLiteral:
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

proc braceKind(outline: Outline, line: LineCode, i, column: int): BraceKind =
  ## What the `{` at `column` of the `i`th line read is around, by the code
  ## before it: for one that starts its line, that of the line above.
  let
    before =
      if column > 0:
        outline.lines[i].text[column - 1]
      else:
        ' '
    outer =
      if outline.open.len == 0:
        bkStatements
      elif outline.open[^1].ch == '{':
        outline.open[^1].holds
      else:
        bkItems
  template read(code: seq[seq[CodeToken]]): BraceKind =
    if outline.language == langGo:
      code[code.high].goBrace(outer, before notin {' ', '\t'})
    elif outline.language in AsiLanguages:
      code[code.high].jsBrace(outer, before == '{')
    elif outline.language.opensList(code, outer):
      bkItems
    else:
      bkStatements

  if line.started:
    line.open.read
  elif line.above.len > 0:
    line.above.read
  elif outline.language in {langLua, langRust}:
    bkItems
  else:
    bkStatements

proc directiveWord(at: TokenLine): string =
  at.text.strip(chars = Whitespace + {'#'}).split(AllChars - IdentChars)[0]

proc readBranch(
    outline: var Outline, at: TokenLine, branches: var seq[seq[OpenBracket]]
) =
  ## Each branch of an `#if` starts from the brackets open before it.
  case at.directiveWord
  of "if", "ifdef", "ifndef":
    branches.add outline.open
  of "else", "elif", "elifdef", "elifndef":
    if branches.len > 0:
      outline.open = branches[^1]
  of "endif":
    if branches.len > 0:
      branches.setLen(branches.high)
  else:
    discard

proc outlineTo(buffer: TextBuffer, line: int): Outline =
  let (first, lines) = buffer.linesAbove(line)
  result = Outline(language: buffer.language, first: first, last: line, lines: lines)
  new result.known
  result.known[].setLen(lines.len)
  new result.heads
  result.heads[].setLen(lines.len)
  var
    directive = false
    inside = false
    branches: seq[seq[OpenBracket]]
    code: LineCode
  for i, at in lines:
    let head = at.codeHead
    let isCode = head >= 0 and at.ownsIndent and not result.isHeredocText(at)
    let
      skipped = directive or result.isDirective(at)
      label = isCode and not skipped and result.isGotoLabel(at)
    result.starts.add LineStart(
      depth: result.open.len,
      parent:
        if result.open.len > 0:
          result.open[^1].line
        else:
          -1,
      inner:
        if result.open.len > 0:
          result.open[^1].inner
        else:
          -1,
      brace: result.open.len == 0 or result.open[^1].ch == '{',
      list: result.open.len > 0 and result.open[^1].holds == bkItems,
      members: result.open.len > 0 and result.open[^1].holds == bkMembers,
      code: isCode and not skipped and not inside and not label,
      inElement: head >= 0 and at.ownsIndent and inside,
      solid: isCode and not skipped,
      label: label,
      ended: result.ended,
    )
    if skipped:
      if not directive:
        result.readBranch(at, branches)
      directive = at.text.strip(leading = false).endsWith('\\')
      continue
    let last = at.lastCode
    if last >= 0:
      inside = at.tokens[last].inside
    if i == lines.high:
      break
    let
      before = result.open
      ended = result.ended
      cut = at.cutAt
    code.startLine
    for j, t in at.tokens:
      if t.kind notin {gtWhitespace} + CommentTokens + StringTokens + LongTokens:
        result.starts[^1].solid = true
      if t.kind in CommentTokens:
        code.spaced = true # It parts words as a blank does.
        continue
      if t.kind in StringTokens + LongTokens + {gtRegularExpression}:
        # What a string or a regular expression says is no word of the code.
        code.add "\""
        continue
      if at.text[t.first] in IdentChars:
        code.addWord at.textOf(j)
        continue
      for c in t.first .. t.last:
        let ch = at.text[c]
        if ch notin Openers + Closers:
          code.addMark ch
        elif t.kind notin BracketTokens:
          code.add "\""
        elif ch in Openers:
          result.open.add OpenBracket(
            ch: ch,
            line: first + i,
            hung: j < last or c < t.last,
            holds:
              if ch == '{' and c > t.first and at.text[c - 1] == '$':
                bkUnknown # The `${` of a template.
              elif ch == '{':
                result.braceKind(code, i, c)
              else:
                bkStatements,
            inner: firstNonBlankAt(at.text, c + 1),
          )
          code.addOpener ch
        else:
          var
            isOpen = false
            endsBody = false
          for k in countdown(result.open.high, 0):
            if result.open[k].ch == (
              case ch
              of ')': '('
              of ']': '['
              else: '{'
            ):
              endsBody =
                ch == '}' and result.language in AsiLanguages and
                result.open[k].holds in {bkStatements, bkMembers}
              result.open.setLen(k)
              isOpen = true
              break
          if not isOpen and first > 0:
            inc result.ended
          code.addCloser(ch, endsBody)
    if result.starts[^1].solid:
      swap(code.above, code.open)
    if cut != '\0':
      # It most likely closes what it opens.
      result.open = before
      result.ended = ended
      result.lost = result.lost or cut in Openers

proc start(outline: Outline, line: int): LineStart =
  outline.starts[line - outline.first]

proc line(outline: Outline, line: int): lent TokenLine =
  outline.lines[line - outline.first]

proc codeAbove(outline: Outline, line: int): int =
  ## The nearest line above that others may line up with; -1 for none.
  for l in countdown(line - 1, outline.first):
    if outline.start(l).code:
      return l
  -1

proc solidAbove(outline: Outline, line: int): int =
  for l in countdown(line - 1, outline.first):
    if outline.start(l).solid:
      return l
  -1

proc climb(outline: Outline, line, depth: int, elements = false): int =
  ## The line that `line` is part of at `depth` brackets: out of those opened
  ## since. With `elements`, one inside a JSX element too.
  result = line
  while result >= 0:
    let start = outline.start(result)
    if start.depth > depth:
      result = start.parent
    elif not start.code and not (elements and start.inElement):
      result = outline.codeAbove(result)
    else:
      return

proc isAnnotation(outline: Outline, first, last: int): bool =
  ## Whether an annotation or attribute is all the code from line `first`,
  ## where it starts, to `last`.
  let
    at = outline.line(first)
    lastAt = outline.line(last)
    text = at.text.strip
    ending = lastAt.text[0 .. lastAt.tokens[lastAt.lastCode].last].strip
  if outline.language == langRust:
    return (text.startsWith("#[") or text.startsWith("#![")) and ending.endsWith(']')
  if outline.language != langJava or not text.startsWith('@'):
    return false
  var name = 1
  while name < text.len and text[name] in IdentChars + {'.'}:
    inc name
  if first != last:
    return name < text.len and text[name] == '(' and ending in [")", "})"]
  if name >= ending.len:
    return true
  if ending[name] != '(':
    return false
  # The `(` after the name has to be closed by the last character.
  var depth = 0
  for t in at.tokens:
    if t.kind notin BracketTokens:
      continue
    for c in t.first .. t.last:
      if at.text[c] == '(':
        inc depth
      elif at.text[c] == ')':
        dec depth
        if depth == 0:
          return c == at.tokens[at.lastCode].last

proc isLabel(outline: Outline, line: int): bool

proc isEnumValue(outline: Outline, line: int): bool =
  ## Whether the Nim line stands right under an `enum`, by its indent.
  let value = outline.climb(line, 0)
  if value < 0:
    return false
  let column = firstNonBlankAt(outline.line(value).text, 0)
  for l in countdown(value - 1, outline.first):
    let at = outline.line(l)
    if outline.start(l).code and firstNonBlankAt(at.text, 0) < column:
      return at.textOf(at.lastCode) == "enum"

proc inLuaBlock(outline: Outline, line: int): bool =
  ## Whether a function's block is open between the bracket around `line` and
  ## the line.
  let start = outline.start(line)
  var blocks = 0
  for l in max(start.parent, outline.first) ..< line:
    let at = outline.line(l)
    if l == start.parent and start.inner < 0:
      continue
    for i, t in at.tokens:
      if t.kind == gtKeyword and (l != start.parent or t.first >= start.inner):
        case at.textOf(i)
        of "function", "if", "do", "repeat":
          inc blocks
        of "end", "until":
          dec blocks
        else:
          discard
  blocks > 0

proc hasEndedAbove(outline: Outline, line, above: int): bool =
  ## Whether the item above `line` in the JS family has surely ended, so that
  ## no word or mark the line starts with is an operator.
  let start = outline.start(line)
  if outline.language notin AsiLanguages or start.depth == 0:
    return false
  let
    aboveAt = outline.line(above)
    last = aboveAt.lastCode
  if aboveAt.tokens[last].kind notin BracketTokens:
    return false
  case aboveAt.text[aboveAt.tokens[last].last]
  of ',':
    let at = outline.line(line)
    start.list or not start.brace or (start.members and at.isKey)
  of '}':
    let at = outline.line(line)
    start.members and (at.operatorAt(at.codeHead, 1) == "*" or at.isKey)
  else:
    false

proc continuing(outline: Outline, line: int): Continuing

proc listHead(outline: Outline, item: int): ListHead =
  ## What the list with `item` goes back to in the same bracket. Kept for each
  ## item passed, or every line of a long list would go through it again.
  let (depth, parent) = (outline.start(item).depth, outline.start(item).parent)
  var
    owner = item
    passed: seq[int]
  while owner >= 0 and owner != parent and outline.start(owner).depth == depth:
    let known = outline.heads[owner - outline.first]
    if known.isSome:
      result = known.get
      break
    passed.add owner
    if outline.isDeclaration(outline.line(owner)):
      result = lhDeclaration
      break
    let before = outline.solidAbove(owner)
    if depth == 0 and before < 0:
      result = lhUnread
      break
    let isListed =
      before >= 0 and
      outline.line(before).textOf(outline.line(before).lastCode).endsWith(',')
    if not isListed and outline.continuing(owner) == coNo:
      break
    owner = outline.climb(outline.codeAbove(owner), depth)
  for l in passed:
    outline.heads[l - outline.first] = some(result)

proc readContinuing(outline: Outline, line: int): Continuing =
  let
    at = outline.line(line)
    head = at.codeHead
    above = outline.solidAbove(line)
  if head < 0 or above < 0:
    return coNo
  if outline.language == langNim and at.text.continuesWith("{.", at.tokens[head].first):
    # Not one with a block of its own (`{.cast(gcsafe).}:`), in a new body, or
    # after another.
    let
      aboveAt = outline.line(above)
      code = aboveAt.text[0 .. aboveAt.tokens[aboveAt.lastCode].last]
      isOwn =
        at.textOf(at.lastCode).endsWith(':') or code[^1] in {'=', ':'} or
        code.endsWith(".}")
    return if isOwn: coNo else: coMaybe
  let first = at.text[at.tokens[head].first]
  if first in Closers:
    return coNo
  if first == '{' and outline.language notin ShellLanguages:
    # A block, unless what is above needs a value.
    let
      aboveAt = outline.line(above)
      last = aboveAt.lastCode
      operator = aboveAt.operatorAt(last, -1)
      needsValue =
        if aboveAt.tokens[last].kind in BracketTokens and operator.len > 0:
          not aboveAt.tokens[last].endsType and operator notin PostfixOperators and (
            operator != ":" or
            (outline.language in AsiLanguages and not outline.isLabel(above))
          ) and (operator != ">" or outline.language == langNim)
        else:
          outline.language == langNim and aboveAt.textOf(last) in NimOperatorWords
    return if needsValue: coUnsure else: coNo
  if outline.language notin {langNim, langYaml}:
    let before = outline.line(line - 1)
    if before.text.endsWith('\\') and (
      outline.language in SplicedCommentLanguages or before.tokens.len == 0 or
      before.tokens[^1].kind notin CommentTokens
    ):
      return coYes
  let
    aboveAt = outline.line(above)
    cut = aboveAt.cutAt
  if cut != '\0':
    let isEnd = cut in {';'} + Closers or (cut == ',' and outline.start(line).depth > 0)
    return if isEnd: coNo else: coMaybe
  let
    last = aboveAt.lastCode
    text = aboveAt.textOf(last)
    ends = text[^1]
    isMark = aboveAt.tokens[last].kind in BracketTokens
    isItem = isMark and ends in Openers + {','}
  if outline.language in ShellLanguages:
    let code = aboveAt.text[0 .. aboveAt.tokens[last].last]
    return if code.endsWith('|') or code.endsWith("&&"): coYes else: coNo
  if isMark and ends in Openers + {';'} or outline.start(above).label or
      outline.hasEndedAbove(line, above):
    return coNo
  if outline.language in OperatorLanguages:
    if outline.language in WordOperatorLanguages and
        (text in OperatorWords or at.textOf(head) in OperatorWords):
      return coYes
    if outline.language == langNim:
      if text in NimOperatorWords or text in NimPrefixWords or
          at.textOf(head) in NimOperatorWords or
          isMark and aboveAt.operatorAt(last, -1) notin ["", "=", ":"] or
          at.tokens[head].kind in BracketTokens and
          at.operatorAt(head, 1) in ["!=", "<=", ">=", "<", ">"]:
        return coYes
      if text in NimValueWords and aboveAt.codeHead == last and
          at.tokens[head].first > aboveAt.tokens[last].first and not at.startsNoNimValue:
        # Only a deeper line is its value.
        return coMaybe
    if isMark and not aboveAt.tokens[last].endsType:
      let operator = aboveAt.operatorAt(last, -1)
      if operator in TrailingOperators or
          (operator in ["*", "/"] and outline.language in WordOperatorLanguages) or
          (operator == "&" and outline.language in AsiLanguages) or
          (operator.endsWith('=') and (outline.language != langNim or operator != "=")):
        return coYes
    if outline.language != langGo and not isItem and
        at.tokens[head].kind in {gtOperator, gtPunctuation}:
      # A line break ends a statement of Go before any operator.
      let
        operator = at.operatorAt(head, 1)
        next = at.tokens[head].first + operator.len
      if outline.language == langNim and (
        operator == "?" or
        operator notin [".", ".."] and next < at.text.len and
        at.text[next] notin {' ', '\t'}
      ):
        # A prefix, as in `-a`; `?` is one even in `? a()`.
        return coNo
      if operator in LeadingOperators or
          (operator in ["*", "/"] and outline.language == langLua) or
          (operator == "&" and outline.language in {langTypeScript, langTsx}) or
          operator in [".", ".."]:
        return coYes
      if outline.language in AsiLanguages + {langLua} and operator.len > 0 and
          operator notin PrefixOperators:
        return coUnsure
    if outline.language in AsiLanguages + {langGo, langLua}:
      if isMark and not aboveAt.tokens[last].endsType:
        let operator = aboveAt.operatorAt(last, -1)
        if operator.len > 0 and operator notin PostfixOperators and (
          operator != ":" or
          (outline.language in AsiLanguages and not outline.isLabel(above))
        ):
          return coUnsure
      if outline.language == langLua and
          (text in LuaUnfinishedWords or at.textOf(head) == "in"):
        return coUnsure
      if outline.language in AsiLanguages and (
        text in UnfinishedWords and not aboveAt.isProperty(last) or
        at.textOf(head) in GoingOnWords
      ):
        return coUnsure
  let start = outline.start(line)
  if start.depth > 0 and (not start.brace or outline.language == langPython) and
      not isItem and outline.language notin {langGo, langLua, langNim, langTcl}:
    # Nothing ended the item above.
    return coUnsure
  if outline.language == langNim and start.depth == 0 and isMark and ends == ',':
    # An argument may start with such a word too.
    return
      if at.leadingWord in NimDeclarationWords and outline.isEnumValue(above):
        coNo
      else:
        coMaybe
  if outline.language in AsiLanguages + {langGo, langLua} and isMark and ends == ',' and
      (start.brace or outline.language == langLua):
    # Past any bracket it is no item; in a block, a declaration's names go on.
    if start.depth == 0 and outline.first == 0:
      return coYes
    let isBlock =
      start.brace and not start.list or
      outline.language == langLua and outline.inLuaBlock(line)
    let owner = outline.climb(above, start.depth)
    if owner >= 0 and owner != start.parent and outline.start(owner).depth == start.depth:
      case outline.listHead(owner)
      of lhDeclaration:
        return coYes
      of lhUnread:
        return coNo
      of lhOther:
        discard
    if start.depth == 0:
      return coYes
    return if isBlock: coUnsure else: coNo
  if outline.language in SemicolonLanguages and start.brace:
    if isMark and ends in {';', '{', '}', ']'}:
      return coNo
    let owner = outline.climb(above, start.depth)
    if isMark and ends == ',':
      if not start.list:
        return coMaybe
      # The next of a list, which may itself go on with a statement.
      let isListed =
        owner >= 0 and outline.start(owner).depth == start.depth and
        owner != start.parent and outline.continuing(owner) != coNo
      return if isListed: coMaybe else: coNo
    if owner >= 0 and outline.isAnnotation(owner, above):
      return coNo
    if owner >= 0:
      let word = outline.line(owner).leadingWord
      if outline.startsHeader(outline.line(owner)) or word in AccessWords and ends == ':' or
          word in ["case", "default"]:
        return coNo
    return coMaybe
  coNo

proc itemAbove(outline: Outline, line: int): int =
  ## The item above `line` in a list, which `readContinuing` asks about; -1 for
  ## none.
  let
    start = outline.start(line)
    above = outline.solidAbove(line)
  if outline.language notin SemicolonLanguages or not start.list or above < 0:
    return -1
  let at = outline.line(above)
  if at.textOf(at.lastCode).endsWith(','):
    outline.climb(above, start.depth)
  else:
    -1

proc continuing(outline: Outline, line: int): Continuing =
  ## Whether `line` goes on with the statement above it.
  proc isKnown(line: int): bool =
    outline.known[line - outline.first].isSome

  if not line.isKnown:
    # From the top: a long list would nest a call for each item.
    var unknown = @[line]
    while true:
      let item = outline.itemAbove(unknown[^1])
      if item < 0 or item.isKnown:
        break
      unknown.add item
    for l in unknown.reversed:
      if not l.isKnown:
        outline.known[l - outline.first] = some(outline.readContinuing(l))
  outline.known[line - outline.first].get

proc partAbove(outline: Outline, line: int): int =
  ## The line above inside the same bracket that `line` may go on with; -1 for
  ## none.
  let start = outline.start(line)
  result = outline.climb(outline.codeAbove(line), start.depth)
  if result >= 0 and
      (outline.start(result).depth < start.depth or result <= start.parent):
    result = -1

proc statementStart(outline: Outline, line: int): int =
  ## The line the statement that `line` is part of starts on, inside the same
  ## bracket.
  result = line
  while outline.continuing(result) >= coMaybe:
    let above = outline.partAbove(result)
    if above < 0:
      return
    result = above

proc possibleStarts(outline: Outline, line: int, closes = false): seq[int] =
  ## The lines the statement that `line` is part of may start on: more than one
  ## where nothing sure is known. What `closes` a bracket opened on `line` goes
  ## no further up than a line that surely goes on.
  var line = line
  while true:
    let
      how = outline.continuing(line)
      above =
        if how == coNo:
          -1
        else:
          outline.partAbove(line)
    if how != coYes or above < 0:
      result.add line
    if above < 0 or (how == coYes and closes):
      return
    line = above

proc startsAtOpener(outline: Outline, line: int): bool =
  ## Whether the item that `line` goes on with starts on the line of the
  ## bracket around it.
  let start = outline.statementStart(line)
  outline.start(start).depth > 0 and outline.continuing(start) >= coMaybe and
    outline.partAbove(start) < 0

proc isLabel(outline: Outline, line: int): bool =
  ## Whether `line` starts with a `case`, `default` or access label, which
  ## what follows is a step past.
  if outline.language notin LabelLanguages or not outline.start(line).brace or
      (outline.start(line).depth == 0 and outline.first == 0):
    return false
  let
    at = outline.line(line)
    head = at.codeHead
  if head < 0 or at.tokens[head].kind != gtKeyword:
    return false
  let after = at.text[at.tokens[head].last + 1 .. ^1].strip
  case at.textOf(head)
  of "case":
    true
  of "default":
    after.startsWith(':') or after.startsWith("->")
  of "public", "private", "protected":
    outline.language == langCpp and after.startsWith(':')
  else:
    false

proc anchor(outline: Outline, i: int): int =
  ## The line that the closer of the `i`th open bracket goes to; -1 for none.
  let bracket = outline.open[i]
  result = outline.climb(bracket.line, i, elements = true)
  if result < 0 or bracket.ch != '{' or outline.start(result).depth != i or
      outline.line(result).text.strip.startsWith('.'):
    return
  # A head may run over lines, but what an `=` gives starts on its own.
  let above = outline.solidAbove(result)
  if above >= 0:
    let
      at = outline.line(above)
      last = at.tokens[at.lastCode]
    if at.text[0 .. last.last].endsWith('=') or at.text[0 .. last.last].endsWith("=>"):
      return
  result = outline.statementStart(result)

proc place(steps, line: int, leeway: set[IndentLeeway] = {}): LineIndent =
  LineIndent(kind: likAt, at: (steps, line, 0), leeway: leeway, below: -1)

proc under(outline: Outline, line: int, leeway: set[IndentLeeway] = {}): LineIndent =
  ## Where a statement after the one with `line` goes.
  let start = outline.statementStart(line)
  if not outline.isLabel(start):
    return place(0, start, leeway)
  # Some styles put an access label half a step in and what follows a whole, or
  # a block right under its `case`.
  let
    here = outline.lines[^1]
    isBlock = here.codeHead >= 0 and here.text.strip.startsWith('{')
  if isBlock or outline.line(start).leadingWord in AccessWords:
    place(1, start, {ilStepBack})
  else:
    place(1, start)

proc labelAbove(outline: Outline): int =
  ## The label before the last line in the same block; -1 for none.
  let
    depth = outline.open.len
    here = outline.starts[^1]
    parent = here.parent
  for l in countdown(outline.last - 1, max(parent + 1, outline.first)):
    let start = outline.start(l)
    if start.ended != here.ended:
      # In a block that ends before the last line.
      return -1
    if start.code and start.depth == depth and start.parent == parent and
        outline.isLabel(l):
      return l
  -1

proc labelIndent(outline: Outline): LineIndent =
  ## A label goes to the one before it in the block, or a step into it; Go
  ## puts it at the block's own depth.
  let
    depth = outline.open.len
    label = outline.labelAbove
  if label >= 0:
    return place(0, label)
  if depth == 0:
    # What it is in opens too far above to be read.
    return LineIndent(kind: likKeep)
  let anchor = outline.anchor(depth - 1)
  if outline.language == langGo:
    place(0, anchor)
  else:
    place(1, anchor, {ilStepBack})

proc isBareExpression(outline: Outline, line: int): bool =
  ## Whether the Nim statement starting on `line` is an expression alone, whose
  ## lines may all be level.
  if outline.language != langNim:
    return false
  let
    at = outline.line(line)
    head = at.codeHead
  if head < 0 or
      at.tokens[head].kind == gtKeyword and
      at.textOf(head) notin ["not", "nil", "cast", "addr"]:
    return false
  for i, t in at.tokens:
    if t.kind == gtOperator and at.textOf(i) in ["=", "&="]:
      return false
  true

proc goingOn(outline: Outline, sibling: int, how: Continuing): LineIndent =
  ## Where a line going on with the statement of `sibling` goes: under the
  ## last line that does, or a step past the statement.
  let start = outline.statementStart(sibling)
  if start != sibling or outline.continuing(sibling) != coNo:
    return place(0, sibling, {ilDeeper})
  let here = outline.starts[^1]
  if how == coYes and not here.brace and outline.codeAbove(sibling) == here.parent:
    # The first line in a `(`: styles put the rest level with it or a step in,
    # the first mostly in the head of a control statement.
    if outline.startsHeader(outline.line(here.parent)):
      place(0, sibling, {ilDeeper})
    else:
      place(1, sibling, {ilDeeper, ilStepBack})
  elif how == coYes and outline.isBareExpression(start):
    place(1, start, {ilDeeper, ilStepBack})
  else:
    place(ord(how == coYes), start, {ilDeeper})

proc nextIsDeeper(buffer: TextBuffer, line: int): bool =
  ## Whether the next line with text is deeper than `line`.
  for l in line + 1 ..< buffer.len:
    let first = firstNonBlankAt(buffer.getLine(l), 0)
    if first >= 0:
      return first > firstNonBlankAt(buffer.getLine(line), 0)

proc isPatternAlone(at: TokenLine): bool =
  ## Whether the shell line is a pattern of a `case` with no command after it.
  let last = at.lastCode
  if last < 0:
    return false
  let code = at.text[0 .. at.tokens[last].last].strip
  code.find(')') == code.high

proc shellIndent(buffer: TextBuffer, outline: Outline): LineIndent =
  let
    line = outline.last
    text = buffer.getLine(line)
    closer = buffer.closerAlignment(line, firstNonBlankAt(text, 0))
  if closer.line >= 0:
    return place(closer.steps, closer.line)
  let word = buffer.leadingWordAlignLine(line)
  if word >= 0:
    return place(0, word)
  let
    above = outline.solidAbove(line)
    sibling = outline.codeAbove(line)
  if above < 0 or sibling < 0:
    return LineIndent(kind: likKeep)
  var start = sibling
  while outline.continuing(start) != coNo:
    let next = outline.codeAbove(start)
    if next < 0:
      break
    start = next
  let next = buffer.enterIndent(above, buffer.getLine(above).len)
  if next.alignTo >= 0:
    return LineIndent(kind: likAt, at: next, below: -1)
  if outline.continuing(line) == coNo:
    place(
      next.steps,
      start,
      if outline.line(above).leadingWord == "case" and outline.line(line).isPatternAlone and
          buffer.nextIsDeeper(line):
        # Patterns level with the `case`, their commands a step in.
        {ilStepBack}
      else:
        {},
    )
  elif next.steps > 0:
    place(next.steps, start, {ilDeeper})
  elif start != sibling:
    place(0, sibling, {ilDeeper})
  else:
    # A command after a `|` or `&&` may line up with the first.
    place(1, start, {ilDeeper, ilStepBack})

proc holdsBranches(outline: Outline, first, last: int): bool =
  ## Whether an `if`, `case`, `when` or `try` stands inside the Nim statement
  ## on lines `first` to `last`, whose branches may line up with it.
  for l in first .. last:
    let
      at = outline.line(l)
      head = at.codeHead
    for i, t in at.tokens:
      if i > head and t.kind == gtKeyword and
          at.textOf(i) in ["if", "case", "when", "try"]:
        return true

proc hasDocBody(outline: Outline, header, above: int): bool =
  ## Whether a doc comment, which may be a whole Nim body, stands under the
  ## header that starts on line `header` and ends on `above`.
  let column = firstNonBlankAt(outline.line(header).text, 0)
  for l in above + 1 ..< outline.last:
    let
      text = outline.line(l).text
      first = firstNonBlankAt(text, 0)
    if first > column and text.continuesWith("##", first):
      return true

proc isNimField(at: TokenLine): bool =
  ## Whether the line reads as `name: type`, which no statement after a type
  ## does.
  let
    head = at.codeHead
    colon = at.text.find(':')
  if head < 0 or at.tokens[head].kind == gtKeyword or colon < 0 or
      at.text[colon + 1 .. ^1].strip.len == 0:
    return false
  for name in at.text[0 ..< colon].split(','):
    let bare = name.strip.strip(leading = false, chars = {'*'})
    if bare.len == 0 or not bare.allCharsInSet(IdentChars):
      return false
  true

proc offsideIndent(buffer: TextBuffer, outline: Outline, sibling: int): LineIndent =
  ## Outside brackets where the indent ends blocks: a line no deeper than the
  ## statement above may be in any block around it.
  let
    line = outline.last
    above = outline.solidAbove(line)
  if above < 0 or outline.language == langYaml:
    # In YAML the key above may have no value, and a deeper line may go on with
    # one: any indent may be meant.
    return LineIndent(kind: likKeep)
  let cut = outline.line(above).cutAt
  if cut != '\0':
    # Anything but the end of a value may be a header or go on.
    return
      if cut in Closers + {';'}:
        place(0, outline.statementStart(sibling), {ilShallower})
      else:
        LineIndent(kind: likKeep)
  var
    next = buffer.enterIndent(above, buffer.getLine(above).len)
    leeway: set[IndentLeeway]
  if outline.language == langNim:
    let
      at = outline.line(above)
      last = at.lastCode
    if at.tokens[last].kind in StringTokens:
      # `s = ""` ends with no `=`.
      next = (0, -1, 0)
    elif at.textOf(last) in ["import", "export", "include", "concept"] or
        (at.textOf(last) == "using" and at.codeHead == last) or
        (at.textOf(last) == "except" and at.leadingWord in ["import", "export"]):
      next = (1, -1, 0)
    elif "\"\"\"" in at.text and at.textOf(last) in ["=", ":"]:
      # `enterIndent` reads no line with one.
      next = (1, -1, 0)
    elif at.textOf(last) in ["object", "tuple"] or
        next.steps == 0 and " object of " in at.text and '=' in at.text:
      next = (1, -1, 0)
      if not outline.lines[^1].isNimField:
        # The type may have no fields.
        leeway = {ilShallower}
    if outline.lines[^1].codeHead < 0 and next.steps == 0:
      # A comment on a field or constant goes under it, a step in.
      return place(0, outline.statementStart(sibling), {ilDeeper, ilShallower})
  if next.alignTo == line:
    # The first line of a body says how deep it is.
    return LineIndent(kind: likKeep)
  if next.alignTo >= 0:
    return place(
      next.steps,
      next.alignTo,
      if next.steps == 0:
        {ilShallower}
      else:
        {},
    )
  let
    how = outline.continuing(line)
    start = outline.statementStart(sibling)
    branches = outline.language == langNim and outline.holdsBranches(start, above)
  if next.steps > 0:
    if branches or how >= coMaybe:
      # A body under its `if`, or a condition set apart from the body.
      leeway.incl ilDeeper
    if how == coYes and outline.isBareExpression(start):
      leeway.incl ilStepBack
    if outline.language == langNim and outline.hasDocBody(start, above):
      leeway.incl ilShallower
    return place(next.steps, start, leeway)
  if how >= coMaybe:
    result = outline.goingOn(sibling, how)
    if how == coMaybe:
      result.leeway.incl ilShallower
    return
  leeway = {ilShallower}
  let at = outline.lines[^1]
  if branches and at.codeHead >= 0 and at.textOf(at.codeHead) in NimBranchWords:
    leeway.incl ilDeeper
  place(0, start, leeway)

proc isHighlighted(buffer: TextBuffer): bool =
  ## Whether the highlighting, which `:set syntax=` may pick another for, reads
  ## the structure of the buffer's language.
  if buffer.syntaxLanguage == buffer.language:
    return true
  for family in HighlightFamilies:
    if {buffer.syntaxLanguage, buffer.language} <= family:
      return true

proc namespaceWord(outline: Outline, anchor: int): bool =
  ## Whether the `{` on line `anchor`, or under it, is a namespace's.
  var head = anchor
  if outline.line(anchor).text.strip.startsWith('{'):
    let above = outline.codeAbove(anchor)
    if above >= 0:
      head = outline.statementStart(above)
  var words: seq[string]
  let headAt = outline.line(head)
  for i, t in headAt.tokens:
    if t.kind in {gtWhitespace} + CommentTokens:
      continue
    let word =
      if t.kind in StringTokens + LongTokens:
        "\""
      else:
        headAt.textOf(i)
    if word.startsWith('{'):
      break
    if word != "}" and (word != "\"" or words.len == 0 or words[^1] != "\""):
      # The lexer may cut a string into more than one.
      words.add word
  if words.len == 0:
    return false
  case words[0]
  of "namespace":
    true
  of "inline":
    words.len > 1 and words[1] == "namespace"
  of "extern":
    # `extern "C"` alone, not one function of it.
    words == @["extern", "\""]
  else:
    false

proc ruledIndent(buffer: TextBuffer, outline: Outline): LineIndent =
  ## Where the last line read goes by those above it.
  let
    line = outline.last
    at = outline.lines[^1]
    head = at.codeHead
    first = firstNonBlankAt(at.text, 0)
  if not at.ownsIndent:
    return LineIndent(kind: likKeep)
  if head >= 0 and not outline.starts[^1].code:
    # A directive, a label for `goto`, or in a JSX element.
    return LineIndent(kind: likKeep)
  if line > 0 and outline.first == line:
    # What is above could not be read.
    return LineIndent(kind: likKeep)
  if first < 0:
    return place(0, -1)
  if outline.lost:
    return LineIndent(kind: likKeep)
  if outline.language == langToml and outline.open.len == 0:
    # Keys may be a step past their table's header or not.
    return LineIndent(kind: likKeep)
  if outline.language in ShellLanguages and outline.codeAbove(line) >= 0:
    return buffer.shellIndent(outline)

  let depth = outline.open.len
  if head >= 0 and at.tokens[head].first == first and at.text[first] in Closers and
      at.tokens.isCodeBracket(at.text, first) and outline.language != langLua:
    let opener =
      case at.text[first]
      of ')': '('
      of ']': '['
      else: '{'
    for i in countdown(outline.open.high, 0):
      if outline.open[i].ch == opener:
        let anchor = outline.anchor(i)
        return
          if anchor < 0:
            LineIndent(kind: likKeep)
          elif outline.open[i].hung and opener != '{':
            place(0, anchor, {ilDeeper})
          else:
            place(0, anchor)
    return LineIndent(kind: likKeep)
  if outline.language == langNim and depth > 0 and at.text.continuesWith(".}", first):
    let anchor = outline.anchor(depth - 1)
    return
      if anchor < 0:
        LineIndent(kind: likKeep)
      elif outline.open[^1].hung:
        place(0, anchor, {ilDeeper})
      else:
        place(0, anchor)
  if outline.isLabel(line):
    return outline.labelIndent

  let sibling = outline.climb(outline.codeAbove(line), depth)
  if sibling < 0:
    return
      if outline.first == 0 and depth == 0 and outline.language != langYaml:
        place(0, -1)
      else:
        LineIndent(kind: likKeep)
  if outline.language == langNim and head >= 0 and at.textOf(head) == "of" and
      outline.start(sibling).depth == depth:
    let start = outline.statementStart(sibling)
    if outline.line(start).leadingWord == "case":
      # The first branch: level with the `case` or deeper, with a `:` or not.
      return place(0, start, {ilDeeper})
  if depth == 0 and outline.language in OffsideLanguages:
    return buffer.offsideIndent(outline, sibling)

  let
    parent =
      if depth > 0:
        outline.open[^1].line
      else:
        -1
    how = outline.continuing(line)
    above = outline.solidAbove(line)
    isLabelled = above > parent and outline.start(above).label
    begins =
      depth > 0 and (
        sibling <= parent or outline.start(sibling).depth < depth or
        (how < coMaybe and outline.startsAtOpener(sibling))
      )
  if not begins and how == coYes:
    return outline.goingOn(sibling, how)
  if not begins and outline.language == langNim:
    # An `if` or `case` expression may stand there.
    let owner = outline.climb(above, depth)
    if owner > parent and outline.start(owner).depth == depth and
        buffer.enterIndent(above, buffer.getLine(above).len).steps > 0:
      return place(1, owner)
    return outline.under(sibling, {ilShallower})
  if outline.language == langLua:
    let (steps, alignTo, _) = buffer.blockIndent(line, 0, @[at.text])
    if alignTo < 0:
      return LineIndent(kind: likKeep)
    if steps > 0 or buffer.leadingWordAlignLine(line) >= 0 or at.text[first] in Closers:
      return place(
        steps,
        alignTo,
        if depth > 0 and outline.open[^1].hung:
          {ilDeeper}
        else:
          {},
      )
    return outline.under(alignTo)
  if outline.language in BracelessLanguages and outline.starts[^1].brace and
      not isLabelled:
    let control = buffer.controlIndent(line, 0, @[at.text])
    if control.isSome and control.get.alignTo >= 0:
      let (steps, alignTo, _) = control.get
      # It may name the last line of a head that runs over lines.
      let
        named = outline.start(alignTo)
        isInside = named.depth == depth and named.parent != outline.starts[^1].parent
        owner = outline.climb(
          alignTo,
          if isInside:
            depth - 1
          else:
            depth,
        )
      if owner < 0:
        return LineIndent(kind: likKeep)
      return
        if steps > 0:
          place(steps, owner)
        else:
          outline.under(owner)
  if isLabelled:
    let label = outline.labelAbove
    if label >= 0 and outline.line(label).leadingWord in ["case", "default"]:
      return outline.under(label)
    if not begins and depth > 0:
      # Level with the first of the block: the one above the label may be the
      # body of an `if`.
      for l in parent + 1 ..< line:
        if outline.start(l).code and outline.start(l).depth == depth:
          return outline.under(l)
  if begins:
    let anchor = outline.anchor(depth - 1)
    if anchor < 0:
      return LineIndent(kind: likKeep)
    # Some styles go two steps into a `(`.
    let bracket = outline.open[^1]
    return
      if bracket.hung or bracket.ch == '(':
        place(1, anchor, {ilDeeper})
      elif outline.language in {langC, langCpp} and outline.namespaceWord(anchor):
        # What a namespace holds is seldom indented.
        place(1, anchor, {ilStepBack})
      else:
        place(1, anchor)
  if how == coMaybe:
    return outline.goingOn(sibling, how)
  outline.under(sibling)

proc commentPlaces(outline: Outline, sibling: int): seq[NewLineIndent] =
  ## Where a line with only a comment may be besides the place of code: level
  ## with the comment above, or with the code it goes on in the middle of.
  let line = outline.last
  if line > outline.first:
    let above = outline.line(line - 1)
    for t in above.tokens:
      if t.kind in CommentTokens and firstNonBlankAt(above.text, 0) >= 0:
        result.add (0, line - 1, t.first)
        break
  if sibling >= 0:
    result.add (0, sibling, 0)

proc siblingOf(outline: Outline, found: LineIndent): int =
  ## The line above in the same bracket that the last line, which goes to
  ## `found`, may be level with; -1 for none.
  result = outline.climb(outline.codeAbove(outline.last), outline.open.len)
  if result < 0 or outline.start(result).depth != outline.open.len or
      result <= outline.starts[^1].parent:
    return -1
  if found.at.steps > 0 and outline.lines[^1].codeHead < 0 or found.at.alignTo > result:
    # In a body that the line above starts, or lined up with the rest of it.
    result = -1

proc codeUnder(buffer: TextBuffer, outline: Outline, found: LineIndent): int =
  ## The line of code that the comment on the last line may be level with: the
  ## next one, unless it is out of the block; -1 for none.
  let
    sibling = outline.siblingOf(found)
    next = buffer.nextCodeLine(outline.last)
  if next < 0:
    return -1
  let
    text = buffer.getLine(next)
    first = firstNonBlankAt(text, 0)
    isLabel =
      outline.language in LabelLanguages and
      text[first .. ^1].split(AllChars - IdentChars)[0] in
      ["case", "default", "public", "private", "protected"]
  if isLabel or
      sibling >= 0 and text[first] notin Closers and
      first >= firstNonBlankAt(outline.line(sibling).text, 0): next else: -1

proc commentUnder(
    buffer: TextBuffer, outline: Outline, found: LineIndent
): seq[NewLineIndent] =
  ## Where no code of the block is under a comment: level with the next one.
  let sibling = outline.siblingOf(found)
  if sibling < 0:
    return
  for l in outline.last + 1 ..< buffer.len:
    let first = firstNonBlankAt(buffer.getLine(l), 0)
    if first >= 0:
      if first >= firstNonBlankAt(outline.line(sibling).text, 0):
        result.add (0, l, 0)
      return

proc inOtherBranch(outline: Outline, header, line: int): bool =
  ## Whether `header` stands in a branch of an `#if` that ends before `line`.
  if outline.language notin DirectiveLanguages:
    return false
  var depth = 0
  for l in header + 1 ..< line:
    let at = outline.line(l)
    if not outline.isDirective(at):
      continue
    case at.directiveWord
    of "if", "ifdef", "ifndef":
      inc depth
    of "else", "elif", "elifdef", "elifndef":
      if depth == 0:
        return true
    of "endif":
      if depth == 0:
        return true
      dec depth
    else:
      discard

proc bodyIsUnderStart(outline: Outline, opener: int): bool =
  ## Whether what the innermost bracket, opened on line `opener`, holds counts
  ## from the start of the statement, no deeper than a line going on with it:
  ## tsc puts the closer there too.
  proc column(line: int): int =
    firstNonBlankAt(outline.line(line).text, 0)

  for l in opener + 1 ..< outline.last:
    let start = outline.start(l)
    if start.code and start.depth == outline.open.len:
      return
        column(l) > column(outline.statementStart(opener)) and
        column(l) <= column(opener)

proc isAfterBlock(outline: Outline, sibling: int): bool =
  ## Whether the last line starts anew after the `}` of the statement with
  ## `sibling`. A directive in that one leaves its start in doubt.
  let
    at = outline.lines[^1]
    above = outline.line(outline.solidAbove(outline.last))
    last = above.tokens[above.lastCode]
  if last.kind notin BracketTokens or above.text[last.last] != '}' or
      at.codeHead >= 0 and at.text[at.tokens[at.codeHead].first] == ',':
    return false
  for l in outline.statementStart(sibling) .. sibling:
    if outline.isDirective(outline.line(l)):
      return false
  true

proc isRustPattern(outline: Outline, line: int): bool =
  ## Whether what `line` is part of may be a pattern of a `match`: no statement
  ## that gives a value.
  if outline.language != langRust:
    return false
  let at = outline.line(outline.statementStart(line))
  if at.leadingWord in ["let", "const", "static", "return", "pub"]:
    return false
  for i, t in at.tokens:
    if t.kind in BracketTokens and at.operatorAt(i, 1) == "=":
      return false
  true

proc otherPlaces(outline: Outline, found: LineIndent): seq[NewLineIndent] =
  ## The places besides `found` that the line may be at, where the lines above
  ## may be read in more than one way.
  let
    line = outline.last
    at = outline.lines[^1]
    head = at.codeHead
    depth = outline.open.len
    to = found.at
    closes = head >= 0 and at.text[at.tokens[head].first] in Closers
    how = outline.continuing(line)
    above = outline.solidAbove(line)
    sibling = outline.siblingOf(found)
  if head < 0:
    result = outline.commentPlaces(sibling)
  if to.alignTo notin outline.first ..< line or to.column > 0:
    return
  let goesOn =
    # After a `,` it may be the next item of a list, but no new statement.
    how == coYes or (
      how == coMaybe and
      outline.line(above).textOf(outline.line(above).lastCode).endsWith(',') and
      not at.operatorAt(head, 1).startsWith('>') and not outline.starts[^1].list and
      outline.language notin {langCss, langScss}
    )
  let least =
    if goesOn:
      max(1, to.steps)
    else:
      to.steps
  let closesHere = closes and not (depth > 0 and outline.bodyIsUnderStart(to.alignTo))
  for start in outline.possibleStarts(to.alignTo, closesHere):
    result.add (least, start, 0)
  if depth > 0:
    let bracket = outline.open[^1]
    if bracket.hung and bracket.inner > 0 and not closes:
      result.add (0, bracket.line, bracket.inner)
    if to.alignTo <= bracket.line:
      # A line in the middle of a statement may be what its `{` counts from.
      let opener = outline.climb(bracket.line, depth - 1, elements = true)
      if opener >= 0:
        for start in outline.possibleStarts(opener, closesHere) & opener:
          result.add (to.steps, start, 0)
        # Prettier counts from the `{` of a `? {`.
        let
          text = outline.line(opener).text
          first = firstNonBlankAt(text, 0)
        if first >= 0 and text.continuesWith(" {", first + 1) and
            text[first] in {'?', ':', '|', '&'}:
          result.add (to.steps, opener, first + 2)
    if closes and outline.language == langPython:
      result.add (1, to.alignTo, 0)
  if closes or sibling < 0:
    return
  if outline.language in OffsideLanguages and to.steps > 0:
    for start in outline.possibleStarts(sibling):
      result.add (to.steps, start, 0)
  if not goesOn:
    if (to.steps == 0 and not outline.isLabel(line)) or outline.startsAtOpener(sibling):
      let starts = outline.possibleStarts(
        if how == coNo and outline.isAfterBlock(sibling):
          # None of the lines that the one with the block went on over.
          outline.statementStart(sibling)
        else:
          sibling
      )
      if how != coNo or starts.len > 1:
        for start in starts:
          result.add (0, start, 0)
  elif outline.line(above).text.strip[0] in Closers and
      at.operatorAt(head, 1).startsWith('.'):
    # rustfmt puts `.b()` level with the `)` above.
    result.add (0, above, 0)
  elif outline.line(above).text.strip[0] in Closers or
      (at.operatorAt(head, 1) == "|" and outline.isRustPattern(sibling)):
    # And `| B` with `A`; nph a `:` with its `if`.
    result.add (0, outline.statementStart(sibling), 0)
  if outline.language in {langC, langCpp} and to.steps == 0 and head >= 0 and
      at.text[at.tokens[head].first] == '{' and
      outline.startsHeader(outline.line(to.alignTo)):
    result.add (1, to.alignTo, 0) # GNU's style.
  if to.steps > 0:
    if outline.language == langCsharp and at.leadingWord in CsharpHeaderWords and
        outline.line(to.alignTo).leadingWord in CsharpHeaderWords:
      result.add (0, to.alignTo, 0)
    if outline.inOtherBranch(to.alignTo, line):
      result.add (0, to.alignTo, 0)

proc lineIndent*(buffer: TextBuffer, line: int): LineIndent =
  ## Where `line` goes by the lines above it.
  if buffer.language notin RuledLanguages:
    return LineIndent(kind: likNoRules)
  if not buffer.isHighlighted:
    return LineIndent(kind: likKeep)
  let outline = buffer.outlineTo(line)
  result = buffer.ruledIndent(outline)
  if result.kind == likAt and firstNonBlankAt(outline.lines[^1].text, 0) >= 0:
    result.others = outline.otherPlaces(result)
    if outline.lines[^1].codeHead < 0:
      result.below = buffer.codeUnder(outline, result)
      if result.below < 0:
        result.others.add buffer.commentUnder(outline, result)
    if outline.language notin ShellLanguages and outline.continuing(line) == coUnsure:
      result.leeway.incl ilTwoDeeper
