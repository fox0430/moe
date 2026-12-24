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

import std/[options, strutils]
import ../syntax/tokenizer
import ../buffer/core
import smart_indent

type
  IndentLeeway* = enum ## An indent the line may keep, other than the one it is given.
    ilDeeper ## Any deeper: it goes on with the statement above.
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

  OpenBracket = object
    ch: char
    line: int
    hung: bool ## Code follows it on its line, which lines below may line up with.
    list: bool ## A `{` around items, not statements.

  LineStart = object ## What a line begins in.
    depth: int ## The brackets open.
    parent: int ## The line of the innermost one; -1 for none.
    brace: bool ## The innermost is a `{`, or there is none.
    list: bool ## The innermost is a `{` around items.
    code: bool ## Its indent is code's: others may line up with it.
    inElement: bool ## It begins inside a JSX tag or element.
    solid: bool ## It has code, more than the end of a string.

  Outline = object ## The lines above one, and that one last, by line from `first`.
    language: SourceLanguage
    first, last: int
    lines: seq[TokenLine]
    starts: seq[LineStart]
    open: seq[OpenBracket] ## Those open where the last line begins.
    lost: bool ## A line above opens a bracket past 'synmaxcol'.

  Continuing = enum
    coNo
    coMaybe ## The statement above has no end, which may be how it is written.
    coYes

const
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
  DeclarationWords = ["let", "const", "var", "local"]
  LabelLanguages = BracelessLanguages + {langGo}
  GotoLanguages = {langC, langCpp, langGo}
  SplicedCommentLanguages = {langC, langCpp, langTcl}
    ## Where a `\` at the end of a comment goes on with it below.
  AccessWords = ["public", "private", "protected"]
  HeaderWords = [
    "if", "for", "while", "else", "do", "switch", "foreach", "using", "lock", "fixed",
    "try", "catch", "finally",
  ] ## What starts a statement whose head a line break may follow.
  TrailingOperators = ["+", "-", "||", "&&", "|", "<<", "^", "%", ".", "=>", ".."]
    ## No `*`, `&` or `>`: those also end a type.
  LeadingOperators =
    ["&&", "||", "?", ":", "|", "+", "=", "<<", "->", "?.", "==", "??", "%"]
    ## No `*`, `&` or `-`: those also start a statement.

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
    if text.len == 0 or text[0] in Openers + Closers + {';', ',', ' '}:
      break
    if step < 0:
      result = text & result
    else:
      result.add text
    i += step

proc leadingWord(at: TokenLine): string =
  ## The word the line starts with, past a `}`.
  let text = at.text.strip(trailing = false, chars = {' ', '\t', '}'})
  for c in text:
    if c notin IdentChars:
      break
    result.add c

proc isGotoLabel(at: TokenLine): bool =
  ## Whether a label for `goto` is all the code on the line.
  let last = at.lastCode
  if last < 0:
    return false
  let label = at.text[0 .. at.tokens[last].last].strip
  label.len > 1 and label[^1] == ':' and label[0] in IdentStartChars and
    label[0 .. ^2].allCharsInSet(IdentChars) and label[0 .. ^2] notin AccessWords and
    label != "default:"

proc isDirective(outline: Outline, at: TokenLine): bool =
  let head = at.codeHead
  outline.language in DirectiveLanguages and head >= 0 and
    at.tokens[head].kind == gtPreprocessor

proc isHeredocText(outline: Outline, at: TokenLine): bool =
  ## The first line of a here-document's body starts in code, but is text.
  let head = at.codeHead
  outline.language in ShellLanguages and head >= 0 and
    at.tokens[head].kind == gtLongStringLit

proc opensList(outline: Outline, i, column: int): bool =
  ## Whether the `{` at `column` of the `i`th line read holds items, by what
  ## is before it.
  if outline.language == langRust:
    return true
  var before = outline.lines[i].text[0 ..< column].strip
  if before.len == 0:
    for l in countdown(i - 1, 0):
      if outline.starts[l].solid:
        let at = outline.lines[l]
        before = at.text[0 .. at.tokens[at.lastCode].last].strip
        break
  if before.len == 0:
    return false
  if before[^1] in Openers + {'=', ',', ']'}:
    return true
  for word in before.split(AllChars - IdentChars):
    if word in ["enum", "new", "return"]:
      return before[^1] != ')'

proc readBranch(
    outline: var Outline, at: TokenLine, branches: var seq[seq[OpenBracket]]
) =
  ## Each branch of an `#if` starts from the brackets open before it.
  let word = at.text.strip(chars = Whitespace + {'#'}).split(AllChars - IdentChars)[0]
  case word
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
  var
    directive = false
    inside = false
    branches: seq[seq[OpenBracket]]
  for i, at in lines:
    let head = at.codeHead
    let isCode = head >= 0 and at.ownsIndent and not result.isHeredocText(at)
    let skipped = directive or result.isDirective(at)
    result.starts.add LineStart(
      depth: result.open.len,
      parent:
        if result.open.len > 0:
          result.open[^1].line
        else:
          -1,
      brace: result.open.len == 0 or result.open[^1].ch == '{',
      list: result.open.len > 0 and result.open[^1].list,
      code:
        isCode and not skipped and not inside and
        not (result.language in GotoLanguages and at.isGotoLabel),
      inElement: head >= 0 and at.ownsIndent and inside,
      solid: isCode and not skipped,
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
      cut = at.cutAt
    for j, t in at.tokens:
      if t.kind notin {gtWhitespace} + CommentTokens + StringTokens + LongTokens:
        result.starts[^1].solid = true
      if t.kind notin BracketTokens:
        continue
      for c in t.first .. t.last:
        let ch = at.text[c]
        if ch in Openers:
          result.open.add OpenBracket(
            ch: ch,
            line: first + i,
            hung: j < last or c < t.last,
            list: ch == '{' and result.opensList(i, c),
          )
        elif ch in Closers:
          for k in countdown(result.open.high, 0):
            if result.open[k].ch == (
              case ch
              of ')': '('
              of ']': '['
              else: '{'
            ):
              result.open.setLen(k)
              break
    if cut != '\0':
      # It most likely closes what it opens.
      result.open = before
      result.lost = result.lost or cut in Openers

proc start(outline: Outline, line: int): LineStart =
  outline.starts[line - outline.first]

proc line(outline: Outline, line: int): TokenLine =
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

proc continuing(outline: Outline, line: int): Continuing =
  ## Whether `line` goes on with the statement above it.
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
  if at.text[at.tokens[head].first] in {'{'} + Closers:
    return coNo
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
  if outline.language in OperatorLanguages:
    if outline.language in WordOperatorLanguages and
        (text in OperatorWords or at.textOf(head) in OperatorWords):
      return coYes
    if outline.language == langNim:
      if text in NimOperatorWords or text in NimPrefixWords or
          at.textOf(head) in NimOperatorWords or
          isMark and aboveAt.operatorAt(last, -1) in ["&", "<", ">"] or
          at.tokens[head].kind in BracketTokens and
          at.operatorAt(head, 1) in ["!=", "<=", ">=", "<", ">"]:
        return coYes
      if text == "return" and aboveAt.codeHead == last and
          at.tokens[head].first > aboveAt.tokens[last].first:
        # Only a deeper line is its value.
        return coMaybe
    if isMark and not aboveAt.tokens[last].endsType:
      let operator = aboveAt.operatorAt(last, -1)
      if operator in TrailingOperators or
          (operator in ["*", "/"] and outline.language in WordOperatorLanguages) or
          (operator.endsWith('=') and (outline.language != langNim or operator != "=")):
        return coYes
    if not isItem and at.tokens[head].kind in {gtOperator, gtPunctuation}:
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
  let start = outline.start(line)
  if outline.language == langNim and start.depth == 0 and isMark and ends == ',':
    return coMaybe
  if outline.language in AsiLanguages + {langLua} and isMark and ends == ',' and
      start.brace:
    # Past any bracket it is no item; in a block, a declaration's names go on.
    if start.depth == 0:
      return coYes
    var owner = outline.climb(above, start.depth)
    while owner >= 0 and owner != start.parent and
        outline.start(owner).depth == start.depth:
      if outline.line(owner).leadingWord in DeclarationWords:
        return coYes
      let
        before = outline.solidAbove(owner)
        isListed =
          before >= 0 and
          outline.line(before).textOf(outline.line(before).lastCode).endsWith(',')
      if not isListed and outline.continuing(owner) == coNo:
        break
      owner = outline.climb(outline.codeAbove(owner), start.depth)
    return coNo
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
      if word in HeaderWords or word in AccessWords and ends == ':' or
          word in ["case", "default"]:
        return coNo
    return coMaybe
  coNo

proc statementStart(outline: Outline, line: int): int =
  ## The line the statement that `line` is part of starts on, inside the same
  ## bracket.
  result = line
  while outline.continuing(result) != coNo:
    let
      start = outline.start(result)
      above = outline.climb(outline.codeAbove(result), start.depth)
    if above < 0 or outline.start(above).depth < start.depth or above == start.parent:
      return
    result = above

proc isLabel(outline: Outline, line: int): bool =
  ## Whether `line` starts with a `case`, `default` or access label, which
  ## what follows is a step past.
  if outline.language notin LabelLanguages or not outline.start(line).brace or
      outline.start(line).depth == 0:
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
  LineIndent(kind: likAt, at: (steps, line, 0), leeway: leeway)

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

proc labelIndent(outline: Outline): LineIndent =
  ## A label goes to the one before it in the block, or a step into it; Go
  ## puts it at the block's own depth.
  let
    depth = outline.open.len
    parent = outline.open[^1].line
  for l in countdown(outline.last - 1, parent + 1):
    let start = outline.start(l)
    if start.code and start.depth == depth and start.parent == parent and
        outline.isLabel(l):
      return place(0, l)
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
    if outline.line(here.parent).leadingWord in HeaderWords:
      place(0, sibling, {ilDeeper})
    else:
      place(1, sibling, {ilDeeper, ilStepBack})
  elif how == coYes and outline.isBareExpression(start):
    place(1, start, {ilDeeper, ilStepBack})
  else:
    place(ord(how == coYes), start, {ilDeeper})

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
    return LineIndent(kind: likAt, at: next)
  if outline.continuing(line) == coNo:
    place(next.steps, start)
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
    elif at.textOf(last) in ["import", "export", "include"]:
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
    if branches or how != coNo:
      # A body under its `if`, or a condition set apart from the body.
      leeway.incl ilDeeper
    if how == coYes and outline.isBareExpression(start):
      leeway.incl ilStepBack
    if outline.language == langNim and outline.hasDocBody(start, above):
      leeway.incl ilShallower
    return place(next.steps, start, leeway)
  if how != coNo:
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

proc lineIndent*(buffer: TextBuffer, line: int): LineIndent =
  ## Where `line` goes by the lines above it.
  if buffer.language notin RuledLanguages:
    return LineIndent(kind: likNoRules)
  if not buffer.isHighlighted:
    return LineIndent(kind: likKeep)
  let
    outline = buffer.outlineTo(line)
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
    begins = depth > 0 and (sibling == parent or outline.start(sibling).depth < depth)
    how = outline.continuing(line)
  if not begins and how == coYes:
    return outline.goingOn(sibling, how)
  if not begins and outline.language == langNim:
    # An `if` or `case` expression may stand there.
    let above = outline.solidAbove(line)
    if outline.climb(above, depth) == above and
        buffer.enterIndent(above, buffer.getLine(above).len).steps > 0:
      return place(1, above)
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
  if outline.language in BracelessLanguages and outline.starts[^1].brace:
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
  if begins:
    let anchor = outline.anchor(depth - 1)
    if anchor < 0:
      return LineIndent(kind: likKeep)
    # Some styles go two steps into a `(`.
    let bracket = outline.open[^1]
    return
      if bracket.hung or bracket.ch == '(':
        place(1, anchor, {ilDeeper})
      elif outline.language in {langC, langCpp} and
        outline.line(anchor).leadingWord in ["namespace", "extern", "inline"]:
        # What a namespace holds is seldom indented.
        place(1, anchor, {ilStepBack})
      else:
        place(1, anchor)
  if how == coMaybe:
    return outline.goingOn(sibling, how)
  outline.under(sibling)
