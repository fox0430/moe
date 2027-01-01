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

## Language-aware smart indentation helpers.
##
## No buffer/state mutation. Used by Insert mode newline handlers when
## `smartIndent` is enabled. Every code language shares the bracket rules,
## read through the tokenizer from the highlighter's state; Nim adds its own,
## Python and YAML a trailing `:`, Bash and Zsh a table of block words, Lua
## its block words (`if`/`then`/`end`, `do`/`end`, `function`/`end`,
## `repeat`/`until`), and the C and JS families the one statement a control
## statement takes for its body without braces (`if (x)⏎foo();`).

import std/[options, strutils]
import ../syntax/[tokenizer, dispatch, syntax_jslike, syntax_shelllike]
import ../highlight
import ../buffer/[core, highlight]
import ../unicode_utils

const
  NoIndentLanguages* = {
    langNone, langCommitEditMsg, langDiff, langGitRebaseTodo, langGitignore, langHtml,
    langLatex, langLog, langMarkdown, langXml,
  } ## Prose, markup and line lists: brackets there are text, not structure.
  BracketTokens* = {gtPunctuation, gtOperator, gtKeyword}
    ## What code brackets come out as; text, keys, strings and comments do not.
  CommentTokens* = {gtComment, gtLongComment, gtDocComment, gtDocLongComment}
  LongTokens* = {gtLongComment, gtDocLongComment, gtLongStringLit}
    ## Comments and strings that run over lines.
  StringTokens* = {gtStringLit, gtEscapeSequence, gtCharLit}
  MaxOpenerSearchLines = 1000 ## How far above a line is read for what is open at it.
  MaxResumeLines = MaxOpenerSearchLines + 1000
    ## How far above the last line read a known tokenizer state is looked for;
    ## past it, that line is read on its own.
  Openers* = {'(', '[', '{'}
  Closers* = {')', ']', '}'}
  NimContinuationKeywords = ["or", "and", "object", "tuple", "enum"]
  NimBlockDeclKeywords = ["var", "let", "const", "type"]
  PythonBlockKeywords = [
    "async", "class", "def", "elif", "else", "except", "finally", "for", "if", "try",
    "while", "with",
  ] ## What a block's header starts with.
  PythonSoftKeywords = ["match", "case"] ## Headers too, unless they name something.
  PythonStatementKeywords = [
    "assert", "break", "class", "continue", "def", "del", "elif", "except", "finally",
    "global", "import", "nonlocal", "pass", "raise", "return", "try", "while", "with",
  ] ## What starts no line inside brackets: one open above was left unclosed.

type
  MiddleWord = tuple[word: string, targets, stops: seq[string]]
    ## A word going on with a block: it lines up with the nearest of `targets`
    ## above, unless one of `stops` comes first.

  BlockWords = object ## The words of one kind of block.
    openers, closers: seq[string]
    middles: seq[MiddleWord]

const
  ShellIf = BlockWords(
    openers: @["if"],
    closers: @["fi"],
    middles: @[
      (word: "then", targets: @["if", "elif"], stops: @["then", "else"]),
      (word: "elif", targets: @["if"], stops: @["else"]),
      (word: "else", targets: @["if"], stops: @["else"]),
    ],
  )
  ShellLoopMiddles = @[(word: "do", targets: newSeq[string](), stops: @["do"])]
  ShellCase = BlockWords(openers: @["case"], closers: @["esac"])
  ShellBlocks = [
    ShellIf,
    BlockWords(
      openers: @["for", "while", "until", "select"],
      closers: @["done"],
      middles: ShellLoopMiddles,
    ),
    ShellCase,
  ]
  ZshBlocks = [
    ShellIf,
    BlockWords(
      openers: @["for", "while", "until", "select", "repeat", "foreach"],
      closers: @["done", "end"],
      middles: ShellLoopMiddles,
    ),
    ShellCase,
  ]
  ShellLanguages* = {langBash, langZsh}
  BracelessLanguages* = {
    langC, langCpp, langCsharp, langJava, langJavaScript, langJsx, langTypeScript,
    langTsx,
  } ## Where a control statement may take one statement for its body, no braces.
  AsiLanguages* = {langJavaScript, langJsx, langTypeScript, langTsx}
    ## Where a line break may end a statement.
  JsUnfinishedKinds =
    {'<', '>', '/', '"', '\'', 'A', 'a', 'C', 'E', 'S', 'F', 'R', '?', 'Q'}
    ## What `JsLikeState.braces` holds where more has to come: a JSX tag or
    ## element, a type's `< >`, a head waiting for its `{`, or a ternary or
    ## conditional type waiting for its `:`.
  JsTypeMarkers = {'T', 'H', 'X'} ## Types with no bracket around, which may be whole.
  DirectiveLanguages* = {langC, langCpp, langCsharp} ## With `#` directives.
  ReaderLanguages = BracelessLanguages + {langLua}
    ## Read from the top down into frames, for the indent of a line.
  BlockWordLanguages* = ShellLanguages + ReaderLanguages
    ## Where words close blocks, so typing one may change the indent.
  Blanks = {' ', '\t'}
  WordAfter = Blanks + {';', '&', '|', '<', '>', '(', ')', '`'}
    ## What may follow a block word.
  WordTokens = {gtKeyword, gtIdentifier}
  CommandLeads = [
    shellLeads(sdShell, {wrCommand, wrTime, wrCoproc}),
    shellLeads(sdZsh, {wrCommand, wrTime, wrCoproc}),
  ]
    ## Words another command, so another block word, may follow; for Bash and
    ## for Zsh.
  NameLeads = [
    shellLeads(sdShell, {wrFunctionName, wrCoproc}),
    shellLeads(sdZsh, {wrFunctionName, wrCoproc}),
  ] ## Words a name, then a `{`, may follow.
  BraceLoops = ["for", "select", "repeat", "foreach"]
    ## Loops whose body may be in braces, with no `do` and `done`.
  ZshTests = ["if", "elif", "while", "until"]
    ## Whose body may, in Zsh, be in braces or one command, right after a test
    ## that ends itself: `[[ ]]`, `(( ))` or `( )`.

proc stripNimCodeOnly*(line: string): string =
  ## Return `line` with string literals (`"..."` / `'...'`) and backtick-
  ## quoted identifiers (`` `...` ``) replaced by spaces+`x`s, and any
  ## trailing `# ...` comment removed, so callers can do simple
  ## trailing-token checks without worrying about literals/comments.
  ##
  ## If the line contains a triple-quoted token (`"""`) we cannot determine
  ## from a single line whether we are inside or outside a long string, so
  ## we conservatively return an empty string (which disables all triggers
  ## for that line).
  if line.contains("\"\"\""):
    return ""

  result = newStringOfCap(line.len)
  var i = 0
  while i < line.len:
    let c = line[i]
    case c
    of '"':
      result.add(' ')
      inc i
      while i < line.len:
        let cc = line[i]
        if cc == '\\' and i + 1 < line.len:
          result.add('x')
          result.add('x')
          i += 2
          continue
        if cc == '"':
          result.add(' ')
          inc i
          break
        if cc == '\n':
          break
        result.add('x')
        inc i
    of '\'':
      if i > 0 and line[i - 1] in IdentChars:
        # The suffix of a number (`0x80'u8`).
        result.add(c)
        inc i
        continue
      result.add(' ')
      inc i
      while i < line.len:
        let cc = line[i]
        if cc == '\\' and i + 1 < line.len:
          result.add('x')
          result.add('x')
          i += 2
          continue
        if cc == '\'':
          result.add(' ')
          inc i
          break
        if cc == '\n':
          break
        result.add('x')
        inc i
    of '`':
      # Backtick-quoted identifier (e.g. `` `or` ``). No escape sequences
      # inside, so just consume until the next backtick or newline.
      result.add(' ')
      inc i
      while i < line.len:
        let cc = line[i]
        if cc == '`':
          result.add(' ')
          inc i
          break
        if cc == '\n':
          break
        result.add('x')
        inc i
    of '#':
      break
    else:
      result.add(c)
      inc i

proc isWordChar(c: char): bool {.inline.} =
  c.isAlphaNumeric or c == '_'

proc endsWithKeyword(stripped: string, kw: string): bool =
  ## Whole-word match: `stripped` ends with `kw` and the char before `kw`
  ## (if any) is a non-word character.
  if stripped.len < kw.len:
    return false
  if not stripped.endsWith(kw):
    return false
  let before = stripped.len - kw.len - 1
  if before < 0:
    return true
  return not isWordChar(stripped[before])

proc endsWithSingleEquals(stripped: string): bool =
  ## True when the line ends with a `=` that is not part of a comparison
  ## (`==`, `!=`, `<=`, `>=`) or compound assignment (`+=`, `-=`, `*=`,
  ## `/=`, `%=`, `&=`, `|=`, `^=`, etc). The stripped line is already
  ## free of trailing whitespace by the caller.
  if stripped.len == 0 or stripped[^1] != '=':
    return false
  if stripped.len == 1:
    return true
  # Operator characters per the Nim manual that can combine with `=`.
  const OperatorChars = {
    '=', '+', '-', '*', '/', '<', '>', '@', '$', '~', '&', '%', '|', '!', '?', '^', '.',
    ':', '\\',
  }
  return stripped[^2] notin OperatorChars

proc endsWithBlockColon(stripped: string): bool =
  ## True when the line ends with a single `:` (block opener: if/while/
  ## for/elif/else/of/try/except/finally/block/defer/proc-body, etc.).
  ## Excludes `::` defensively even though it is not Nim syntax.
  if stripped.len == 0 or stripped[^1] != ':':
    return false
  if stripped.len >= 2 and stripped[^2] == ':':
    return false
  return true

proc unclosedBracketDepth(stripped: string): int =
  ## Count `(` + `[` + `{` minus their matching closers across `stripped`.
  ## Negative results are clamped to 0 (defensive — should not normally
  ## happen on a single syntactically-balanced-so-far line).
  var depth = 0
  for c in stripped:
    case c
    of '(', '[', '{':
      inc depth
    of ')', ']', '}':
      if depth > 0:
        dec depth
    else:
      discard
  result = depth

proc nimNeedsExtraIndent(line: string): bool =
  let code = stripNimCodeOnly(line)
  if code.len == 0:
    return false
  let stripped = code.strip(leading = false, trailing = true)
  if stripped.len == 0:
    return false

  let trimmed = stripped.strip()
  for kw in NimBlockDeclKeywords:
    if trimmed == kw:
      return true

  for kw in NimContinuationKeywords:
    if endsWithKeyword(stripped, kw):
      return true

  if endsWithBlockColon(stripped):
    return true

  if endsWithSingleEquals(stripped):
    return true

  if unclosedBracketDepth(stripped) > 0:
    return true

  return false

type
  LineToken* =
    tuple[
      first, last: int,
      kind: TokenClass,
      continues, inside, endsType: bool,
      holds: JsHolds,
    ]
    ## A token's bytes on one line; `continues` when it runs past the line. For
    ## `inside`, `endsType` and `holds` see `LexedToken`.

  TokenLine* = tuple[text: string, tokens: seq[LineToken], inString, inLong: bool]
    ## `inString` when it starts inside a string, `inLong` inside a long
    ## comment or string, a heredoc's body among them.

  Alignment* = tuple[steps, line: int]
    ## `steps` 'shiftwidth's past the indent of line `line`; -1 for none.

  NewLineIndent* = tuple[steps, alignTo, column: int]
    ## The new line takes the indent of line `alignTo` (-1: of the text before
    ## the cursor), `steps` 'shiftwidth's deeper; past 0, `column` is the byte
    ## of line `alignTo` it counts from in place of the first non-blank.

  Lexed = object ## Lines as the tokenizer reads them, in one text.
    first: int ## The line `text` starts with.
    start: int ## The first line read for itself; those above lead up to it.
    text: string
    starts: seq[int] ## Where each line starts in `text`.
    cuts: seq[int] ## The lines of `text`, from 0, that 'synmaxcol' cut.
    tail: seq[string] ## The last lines of `text` when they are not the buffer's.
    state: Option[TokenizerState] ## What the tokenizer starts from, past line 0.

  LexedToken =
    tuple[
      first, last: int, kind, after: TokenClass, inside, endsType: bool, holds: JsHolds
    ]
    ## A token's bytes in `Lexed.text`, and the tokenizer's state past it. In
    ## the JS family, `inside` when what is open there is a template or one of
    ## `JsUnfinishedKinds`, `endsType` for the `>` closing type arguments, and
    ## `holds` what a `{` is around.

proc readStart(
    buffer: TextBuffer, first, last: int
): tuple[line: int, resume: Option[tuple[line: int, state: TokenizerState]]] =
  ## Where all reading here starts, to read lines `first` to `last`: `first`,
  ## from a known tokenizer state at most `MaxResumeLines` above `last` (see
  ## `resumePoint`); else the first line below with one; else `last` on its
  ## own, as code, the one line read without knowing what it starts in. Read
  ## as code from inside a long comment or string, every line below would come
  ## out wrong; read from a known state, a line reads the same from any.
  let resume = buffer.resumePoint(first, max(0, MaxResumeLines - (last - first)))
  if resume.isSome:
    return (first, resume)
  for l in first + 1 .. last:
    let resume = buffer.resumePoint(l, 0)
    if resume.isSome:
      return (l, resume)
  (last, none(tuple[line: int, state: TokenizerState]))

proc lexed(buffer: TextBuffer, first, last: int, tail: seq[string] = @[]): Lexed =
  ## Lines from `readStart` to `last`, with the lines of `tail` in place of
  ## line `last` when given, read from the state it gives, so a line inside a
  ## long comment or string reads as one: each line only up to 'synmaxcol',
  ## past which nothing is code.
  let (start, resume) = buffer.readStart(first, last)
  result.start = start
  result.first = if resume.isSome: resume.get.line else: start
  if resume.isSome and result.first > 0:
    result.state = some(resume.get.state)
  result.tail = tail
  let cap = buffer.maxHighlightLineLength
  template add(line: string) =
    let lineText = line
    result.starts.add result.text.len
    if cap > 0 and lineText.len > cap:
      let head = lineText.charSubStr(0, cap)
      if head.len < lineText.len:
        result.cuts.add result.starts.high
      result.text.add head
    else:
      result.text.add lineText
    result.text.add '\n'

  for l in result.first ..< last:
    add buffer.getLine(l)
  if tail.len == 0:
    add buffer.getLine(last)
  for lineText in tail:
    add lineText
  result.text.spaceNuls()

proc isUnfinished(js: JsLikeState): bool =
  ## Whether the innermost thing open, past types with no bracket around, is
  ## one of `JsUnfinishedKinds`.
  for i in countdown(js.braces.high, 0):
    if js.braces[i] notin JsTypeMarkers:
      return js.braces[i] in JsUnfinishedKinds
  false

proc isInside(state: TokenClass, js: JsLikeState): bool =
  ## `LexedToken.inside` where the tokenizer is in `state` and `js`.
  state == gtLongStringLit or js.isUnfinished

proc endsType(js: JsLikeState): bool =
  ## `LexedToken.endsType` of the token that left `js`.
  js.prev == jpCloseAngle and js.prevClosed != '\0'

proc shellCodeKind(kind: TokenClass, first: char): TokenClass =
  ## A shell token's class as read for its structure: the lexer colors words
  ## by their role in a command, which says nothing of their syntax here.
  ## Brackets and words read as they would with no roles.
  if kind notin {gtNone, gtIdentifier, gtFunctionName, gtBuiltin}:
    kind
  elif first in Openers + Closers:
    gtKeyword
  elif kind == gtNone:
    kind
  else:
    gtIdentifier

proc stateAfterCut(
    buffer: TextBuffer,
    lexed: Lexed,
    line: int,
    head: string,
    entering: TokenizerState,
    readable: var int,
): TokenizerState =
  ## The state entering the line after line `line` of `lexed`, which 'synmaxcol'
  ## cut to `head`: the highlight's, or else as it makes it, reading at most
  ## about `readable` bytes, which what it read is taken from.
  let
    row = lexed.first + line
    tailLine = line - (lexed.starts.len - lexed.tail.len)
  if tailLine < 0:
    let known = buffer.stateAfterLine(row)
    if known.isSome:
      return known.get
  let
    whole =
      if tailLine >= 0:
        lexed.tail[tailLine]
      else:
        buffer.getLine(row)
    (ended, read) =
      stateAfterCutLine(whole, head, row, entering, buffer.syntaxLanguage, readable)
  readable = max(0, readable - read)
  ended

iterator tokens(buffer: TextBuffer, lexed: Lexed): LexedToken =
  ## The tokens of `lexed`. As in the highlight, the line after one 'synmaxcol'
  ## cut starts from what all of that line leaves open. The `\n` of a cut line
  ## is in a string or comment when that is what goes on below.
  let shell = buffer.language in ShellLanguages
  var
    readable = MaxStateLineLen
    entering = lexed.state.get(TokenizerState())
    line = 0 # The first line of those lexed together.
    cut = 0
  while line < lexed.starts.len:
    let
      isCut = cut < lexed.cuts.len and lexed.cuts[cut] == line
      next =
        if isCut:
          line + 1
        elif cut < lexed.cuts.len:
          lexed.cuts[cut]
        else:
          lexed.starts.len
      base = lexed.starts[line]
      stop =
        if next < lexed.starts.len:
          lexed.starts[next]
        else:
          lexed.text.len
      text =
        if lexed.cuts.len == 0:
          lexed.text
        else:
          lexed.text[base ..< stop]
    var
      g = GeneralTokenizer()
      ended: Option[TokenizerState] # For the cut line below those lexed.
      held: Option[LexedToken] # The last token so far of a cut line.
    g.initGeneralTokenizer(text)
    if line > 0 or lexed.state.isSome:
      g.restoreTokenizerState(entering)
    while true:
      let
        before = g.state
        inHeredoc = before == gtLongStringLit and g.lang.shell.heredocMarker.len > 0
        inCssTemplate =
          before == gtLongStringLit and g.lang.jslike.templateKinds.len > 0 and
          g.lang.jslike.templateKinds[^1] == 'c'
      g.getNextToken(buffer.syntaxLanguage)
      if g.kind == gtEof or g.start > text.high:
        break
      # Kinds are for colors: a heredoc's end marker, highlighted as a keyword,
      # is text, and a tag in a long comment (JSDoc's `@param {T}`), highlighted
      # as a directive, is the comment. The CSS of a JS template is text too, as
      # its brackets pair with none of the code's; its `${` leaves the template.
      let
        kind =
          if inHeredoc or (inCssTemplate and g.state == gtLongStringLit):
            gtLongStringLit
          elif before in {gtLongComment, gtDocLongComment}:
            before
          elif shell:
            shellCodeKind(g.kind, text[max(0, g.start)])
          else:
            g.kind
        token: LexedToken = (
          base + max(0, g.start),
          base + min(g.start + g.length - 1, text.high),
          kind,
          g.state,
          isInside(g.state, g.lang.jslike),
          g.lang.jslike.endsType,
          (if text[max(0, g.start)] == '{': g.lang.jslike.jsHolds else: jhNone),
        )
      if not isCut and cut < lexed.cuts.len and token.last == stop - 1:
        # Not at the end of input, where a lexer may drop what is open.
        ended = some(stateAfterLines(g, text, buffer.syntaxLanguage))
      if isCut:
        if held.isSome:
          yield held.get
        held = some(token)
      else:
        yield token
    if isCut:
      entering = buffer.stateAfterCut(lexed, line, text, entering, readable)
      let
        braces = entering.lang.jslike.braces
        goesOn =
          if entering.state in StringTokens + LongTokens:
            entering.state
          elif braces.len > 0 and braces[^1] in {'"', '\''}:
            gtStringLit # A JSX attribute value, which only `braces` tells.
          else:
            gtWhitespace
      var newline: LexedToken = (
        stop - 1,
        stop - 1,
        goesOn,
        entering.state,
        isInside(entering.state, entering.lang.jslike),
        entering.lang.jslike.endsType,
        jhNone,
      )
      if held.isSome:
        var token = held.get
        if token.kind == goesOn:
          newline.first = token.first
        else:
          token.last = min(token.last, stop - 2)
          if token.first <= token.last:
            yield token
      yield newline
      inc cut
    else:
      entering = ended.get(captureTokenizerState(g))
    line = next

proc readFirst(buffer: TextBuffer, line: int): int =
  ## The first line read for what is open at `line`: `MaxOpenerSearchLines`
  ## above it, or below, as `readStart` says.
  buffer.readStart(max(0, line - MaxOpenerSearchLines), line).line

proc tokenLines(
    buffer: TextBuffer, first, last: int, tail: seq[string] = @[]
): tuple[first: int, lines: seq[TokenLine]] =
  ## Lines `first` to `last` and their tokens, read as `lexed` reads them, from
  ## the first it reads; with `tail`, its lines in place of line `last`.
  let
    read = buffer.lexed(first, last, tail)
    first = read.start
  result.first = first
  var lines = newSeq[TokenLine](last - first + max(1, tail.len))
  for l in first ..< last:
    lines[l - first].text = buffer.getLine(l)
  if tail.len == 0:
    lines[^1].text = buffer.getLine(last)
  for i, lineText in tail:
    lines[last - first + i].text = lineText
  template enter(line: int, kind: TokenClass) =
    ## `line` starts inside a token of `kind`.
    if line >= first:
      if kind in StringTokens:
        lines[line - first].inString = true
      elif kind in LongTokens:
        lines[line - first].inLong = true

  if read.state.isSome:
    enter(read.first, read.state.get.state)
  let starts = read.starts
  var row = 0
  for (a, b, kind, _, inside, endsType, holds) in buffer.tokens(read):
    while row + 1 < starts.len and starts[row + 1] <= a:
      inc row
    var r = row
    while r < starts.len and starts[r] <= b:
      let newline =
        if r + 1 < starts.len:
          starts[r + 1] - 1
        else:
          read.text.high
      let l = read.first + r
      if l >= first and min(b, newline - 1) >= max(a, starts[r]):
        lines[l - first].tokens.add (
          max(a, starts[r]) - starts[r],
          min(b, newline - 1) - starts[r],
          kind,
          b >= newline,
          inside,
          endsType,
          holds,
        )
      if b >= newline and r + 1 < starts.len:
        enter(l + 1, kind)
      inc r
  result.lines = lines

proc tokenLine(buffer: TextBuffer, line: int): TokenLine =
  buffer.tokenLines(line, line).lines[0]

proc linesAbove*(
    buffer: TextBuffer, line: int, tail: seq[string] = @[]
): tuple[first: int, lines: seq[TokenLine]] =
  ## `line` and the lines read above it for what is open at it, from
  ## `readFirst`; with `tail`, its lines in place of `line`.
  buffer.tokenLines(max(0, line - MaxOpenerSearchLines), line, tail)

proc nextCodeLine*(buffer: TextBuffer, line: int): int =
  ## The first line under `line` with code; -1 for none near.
  const Step = 32
  var first = line + 1
  while first < min(buffer.len, line + MaxOpenerSearchLines):
    let read = buffer.tokenLines(first, min(buffer.len - 1, first + Step - 1))
    for i, at in read.lines:
      for t in at.tokens:
        if t.kind notin {gtWhitespace} + CommentTokens:
          return read.first + i
    first += Step
  -1

proc isCodeBracket*(tokens: seq[LineToken], text: string, i: int): bool =
  ## Whether byte `i` of `text` is a bracket in code.
  if text[i] notin Openers + Closers:
    return false
  for t in tokens:
    if i in t.first .. t.last:
      return t.kind in BracketTokens
  false

iterator codeBrackets(
    tokens: seq[LineToken], text: string, before = int.high
): tuple[column: int, ch: char] =
  ## The code brackets of `text` before byte `before`.
  for t in tokens:
    if t.kind in BracketTokens:
      for i in t.first .. min(t.last, before - 1):
        if text[i] in Openers + Closers:
          yield (i, text[i])

proc firstNonBlankAt*(text: string, start: int): int =
  ## Byte of the first non-blank at or after `start`; -1 for none.
  for i in start ..< text.len:
    if text[i] notin {' ', '\t'}:
      return i
  -1

proc lastNonBlankBefore*(text: string, stop: int): int =
  ## Byte of the last non-blank before `stop`; -1 for none.
  for i in countdown(min(stop, text.len) - 1, 0):
    if text[i] notin Whitespace:
      return i
  -1

proc endsAt(text, suffix: string, stop: int): bool =
  ## Whether `text` up to byte `stop` ends with `suffix`.
  stop >= suffix.len and text.continuesWith(suffix, stop - suffix.len)

proc opensLast(tokens: seq[LineToken], text: string, before: int): bool =
  ## Whether the last code before byte `before` is an opener.
  for j in countdown(tokens.high, 0):
    let t = tokens[j]
    if t.first >= before or t.kind == gtWhitespace or t.kind in CommentTokens:
      continue
    var last = min(t.last, before - 1)
    while last >= t.first and text[last] in {' ', '\t'}:
      dec last
    if last < t.first:
      continue
    return t.kind in BracketTokens and text[last] in Openers
  false

proc splitsLiteral(
    buffer: TextBuffer, line, split: int, kinds = LongTokens + StringTokens
): bool =
  ## Whether byte `split` of `line` is inside a token of `kinds`, one begun on
  ## a line above too, read in the text the tokenizer reads; or right past one
  ## the tokenizer is still inside of, as a string the lexer cut at an escape
  ## or at a Luau `{ }`. With strings among `kinds`, a split next to an escape
  ## is inside too, for lexers that keep no state there; the shells' also cut
  ## a string at its expansions (`"${x}|"`), which this does not see.
  let
    read = buffer.lexed(line, line)
    start = read.starts[^1]
    # Past 'synmaxcol', where the line's text ends.
    at = start + min(split, read.text.high - start)
  var before, next: Option[LexedToken]
  for t in buffer.tokens(read):
    if t.first >= at:
      next = some(t)
      break
    if t.kind in kinds and t.last >= at:
      return true
    before = some(t)
  if before.isNone:
    # The text read starts here, maybe inside a token begun further up.
    return at == 0 and read.state.isSome and read.state.get.state in kinds
  if before.get.last != at - 1:
    return false
  let
    b = before.get
    nextEscape =
      next.isSome and next.get.first == at and next.get.kind == gtEscapeSequence
  b.after in kinds or (
    gtStringLit in kinds and
    (b.kind == gtEscapeSequence or (b.kind in StringTokens and nextEscape))
  )

proc leavesOpen(tokens: seq[LineToken], text: string, before: int): bool =
  ## Whether an opener before byte `before` is left unclosed.
  var depth = 0
  for b in codeBrackets(tokens, text, before):
    if b.ch in Openers:
      inc depth
    elif depth > 0:
      dec depth
  depth > 0

type
  MarkKind = enum
    mkWord ## A block word.
    mkImplied ## The end of a block that no word closes, as the word that would.
    mkOpen
    mkClose
    mkBreak ## `;;`, `;&` or `;;&`.
    mkLabel ## The `)` of a `case` pattern.

  Mark = tuple[column: int, kind: MarkKind, text: string]
    ## Something on a shell line that opens or closes a block.

  ShellLine = tuple[at: TokenLine, marks: seq[Mark]]

  ShellLines = object ## The lines from `first` on, the last the one asked for.
    first: int
    lines: seq[ShellLine]
    carried: seq[Mark] ## Of the text Enter carries down, when asked for.

  FrameKind = enum
    fkCommands ## `( )`, `$( )` or backquotes.
    fkData ## An array, a pattern's group: words and no commands, over lines.
    fkLineData ## `${ }`, a pattern's group: taken to end with the line.
    fkTest ## `(( ))`, `[[ ]]` and what nests in them: over lines.
    fkCaseWord ## `case` up to its `in`.
    fkPattern ## Where a `case` pattern may come.
    fkCaseBody

  Frame = tuple[kind: FrameKind, closer: char, commandAfter: bool]

  BraceKind = enum
    bkPlain
    bkIfBody ## A Zsh `if`'s body.
    bkCase ## The arms of a Zsh `case`.

  LoopHeader = object ## One of `BraceLoops` or `ZshTests` whose body has not begun.
    word: string # Empty for none
    depth: int # Frames around it
    args: int # Words after it, up to its `in` or separator
    listed: bool # The last code read was the `)` of its list
    separated: bool # After the `;` or line end that ends its words
    inTest: bool # The last code read at its depth begins a test
    tested: bool # The last code read was the end of a test

  ShellReader = object ## Reads a shell's lines from the top down.
    stack: seq[Frame]
    command: bool ## A command may start here.
    patternBegun: bool
    continued: bool ## The line above ended in a `\` continuation.
    naming: bool ## After one of `NameLeads`.
    loop: LoopHeader
    joined: bool ## The code so far ends where a `[[ ]]` goes on.
    lastCode: char ## The last character of the code above the line.
    braces: seq[BraceKind] ## The `{` open, but for `${`.
    braceOfIf: bool ## The `{` at hand begins a Zsh `if`'s body.
    ifBodyEnded: bool ## The last code read was the `}` of a Zsh `if`'s body.

proc blockOf(
    blocks: openArray[BlockWords], word: string
): tuple[index: int, opens, closes: bool] =
  ## The block `word` belongs to; neither opening nor closing it when a middle
  ## word, and -1 for no block word.
  for i, b in blocks:
    if word in b.openers:
      return (i, true, false)
    if word in b.closers:
      return (i, false, true)
    for m in b.middles:
      if m.word == word:
        return (i, false, false)
  (-1, false, false)

template withBlocks(buffer: TextBuffer, blocks, body: untyped) =
  if buffer.language == langZsh:
    const blocks {.inject.} = ZshBlocks
    body
  else:
    const blocks {.inject.} = ShellBlocks
    body

proc top(reader: ShellReader): FrameKind =
  if reader.stack.len > 0:
    reader.stack[^1].kind
  else:
    fkCommands

proc closeFrame(reader: var ShellReader, closer: char): bool =
  ## End the innermost frame `closer` ends, with the frames left open in it.
  for i in countdown(reader.stack.high, 0):
    if reader.stack[i].closer == closer:
      reader.command = reader.stack[i].commandAfter
      reader.stack.setLen(i)
      return true
  false

proc endCase(reader: var ShellReader) =
  for i in countdown(reader.stack.high, 0):
    if reader.stack[i].kind in {fkCaseWord, fkPattern, fkCaseBody}:
      reader.stack.setLen(i)
      return
    if reader.stack[i].kind == fkCommands:
      return

proc dropTests(reader: var ShellReader) =
  ## End the tests and arithmetic at hand, unfinished.
  while reader.top in {fkLineData, fkTest}:
    reader.stack.setLen(reader.stack.len - 1)

proc inBracketTest(reader: ShellReader): bool =
  ## Whether the test at hand is a `[[ ]]`.
  for i in countdown(reader.stack.high, 0):
    if reader.stack[i].kind != fkTest:
      return false
    if reader.stack[i].closer == ']':
      return true

proc startLine(reader: var ShellReader, text: string) =
  while reader.top == fkLineData:
    reader.stack.setLen(reader.stack.len - 1)
  let first = firstNonBlankAt(text, 0)
  if first >= 0 and text[first] != '#':
    # A `[[` with nothing to go on with is taken as unfinished.
    if not (reader.continued or reader.joined) and reader.inBracketTest and
        not (
          text[first] == ')' or text.continuesWith("]]", first) or
          text.continuesWith("&&", first) or text.continuesWith("||", first)
        ):
      reader.dropTests()
  if not reader.continued:
    reader.naming = false
    reader.loop.tested = false
    reader.ifBodyEnded = false
    reader.command = reader.top in {fkCommands, fkCaseBody}
  reader.continued = false

proc endsPattern(text: string, first: int): bool =
  ## Whether a `case` pattern ends at or after byte `first`, at its `)` or
  ## through more patterns after a `|`.
  var i = first
  while true:
    while i < text.len and text[i] in Blanks:
      inc i
    if i >= text.len or text[i] notin {')', '|'}:
      return false
    if text[i] == ')':
      return true
    inc i
    while i < text.len and text[i] in Blanks:
      inc i
    let word = i
    while i < text.len and text[i] notin Blanks + {';', '&', '|', '(', ')', '<', '>'}:
      inc i
    if i == word:
      return false

proc isOperand(reader: ShellReader, text: string, last: int): bool =
  ## Whether the word first on its line, up to byte `last`, is a variable of the
  ## arithmetic at hand: after an operator, or before one no command begins with.
  if reader.inBracketTest:
    return false
  if reader.lastCode in {',', '=', '+', '-', '*', '/', '%', '<', '>', '?', ':', '^'}:
    return true
  let i = firstNonBlankAt(text, last + 1)
  if i < 0:
    return false
  let next =
    if i < text.high:
      text[i + 1]
    else:
      ' '
  case text[i]
  of '=', ',', '^':
    true
  of '+', '-', '*', '/', '%', '?':
    next in Blanks + {'='}
  of '!', '<', '>', '|', '&':
    next == '='
  else:
    false

proc readWord(
    reader: var ShellReader,
    blocks: openArray[BlockWords],
    zsh: bool,
    text: string,
    first, last: int,
    marks: var seq[Mark],
) =
  const WordBefore = Blanks + {';', '&', '|', '(', ')', '{', '`', '!'}
  let
    word = text[first .. last]
    after =
      if last < text.high:
        text[last + 1]
      else:
        ' '
    alone =
      (first == 0 or text[first - 1] in WordBefore) and
      (after in WordAfter or (zsh and after == '}'))
    found = blocks.blockOf(word)
    lineStart = firstNonBlankAt(text, 0) == first
  case reader.top
  of fkCaseWord:
    reader.command = false
    if alone and word == "in":
      reader.stack[^1].kind = fkPattern
      reader.patternBegun = false
      return
    if not (lineStart and found.index >= 0):
      return
    # The `case` is not finished: go on as if it were not there.
    reader.stack.setLen(reader.stack.len - 1)
    reader.command = true
  of fkPattern:
    let ends =
      alone and not reader.patternBegun and after notin {')', '|'} and
      not text.endsPattern(last + 1)
    if alone and word == "esac" and not reader.patternBegun:
      reader.endCase()
      marks.add (first, mkWord, word)
      reader.command = true
      return
    if not (ends and lineStart and found.closes):
      reader.patternBegun = true
      return
    # An `esac` is missing: the block around the `case` ends.
    reader.endCase()
    reader.command = true
  of fkTest:
    reader.command = false
    if not (alone and lineStart and found.index >= 0) or reader.isOperand(text, last):
      return
    # The test is not finished.
    reader.dropTests()
    if reader.top notin {fkCommands, fkCaseBody}:
      return
    reader.command = true
  of fkData, fkLineData:
    reader.command = false
    return
  of fkCommands, fkCaseBody:
    discard
  if alone and word == "do" and reader.loop.word in ["for", "select", "repeat"] and
      reader.loop.args >= 2 and reader.stack.len == reader.loop.depth:
    # Right after the loop's name or count.
    reader.command = true
  let goesOnAfterBody = reader.ifBodyEnded
  reader.ifBodyEnded = false
  if alone and reader.command and word in NameLeads[ord(zsh)]:
    reader.naming = true
  if alone and reader.command and reader.stack.len <= reader.loop.depth and
      (reader.loop.word notin ZshTests or found.index >= 0):
    # A command, or a block word: the body of a loop has begun. A test is
    # commands too.
    reader.loop.word = ""
  if not (alone and reader.command) or found.index < 0 or
  # A pattern whose `case` is out of sight.
  (found.opens and after == ')'):
    reader.command = alone and reader.command and word in CommandLeads[ord(zsh)]
    return
  reader.command = found.closes or word in CommandLeads[ord(zsh)]
  if goesOnAfterBody and word in ["elif", "else"]:
    # Of an `if` whose braces close it.
    if word == "elif":
      reader.loop = LoopHeader(word: word, depth: reader.stack.len)
    return
  marks.add (first, mkWord, word)
  if word in BraceLoops or (zsh and found.opens and word in ZshTests):
    reader.loop = LoopHeader(word: word, depth: reader.stack.len)
  if word == "case":
    reader.stack.add (fkCaseWord, '\0', false)
  elif word == "esac":
    reader.endCase()
    reader.command = true

proc endLoopAt(
    reader: var ShellReader, zsh: bool, text: string, first: int, marks: var seq[Mark]
) =
  ## When the code at byte `first` is the body of a loop with no `do`, or of a
  ## Zsh `if` with no `then`, mark the block as closed: nothing else will.
  if reader.loop.word.len == 0 or reader.stack.len > reader.loop.depth:
    return
  if reader.stack.len < reader.loop.depth:
    reader.loop.word = ""
    return
  let
    c = text[first]
    blankBefore = first == 0 or text[first - 1] in Blanks
    braced =
      c == '{' and reader.command and
      (zsh or first == text.high or text[first + 1] in Blanks)
  if reader.loop.word in ZshTests:
    let tested = reader.loop.tested
    reader.loop.tested = false
    reader.loop.inTest =
      reader.command and (c == '(' or text.continuesWith("[[", first))
    if not tested:
      return
    var last = first
    while last < text.high and text[last + 1] notin WordAfter:
      inc last
    let short =
      c notin Digits + {';', '&', '|', '<', '>', '(', ')', '{', '}', '`', '\\', '!'} and
      text[first .. last] notin ["then", "do"]
    if braced or short:
      case reader.loop.word
      of "if":
        marks.add (first, mkImplied, "fi")
      of "elif":
        # The `if` is marked as closed already.
        discard
      else:
        marks.add (first, mkImplied, "done")
      reader.braceOfIf = braced and reader.loop.word in ["if", "elif"]
      reader.loop.word = ""
      reader.command = true
    return
  let body = reader.loop.separated and reader.command and reader.loop.word != "foreach"
    ## A command here, past the separator, is the body.
  if c == ';':
    reader.loop.separated = true
  if c in {';', '&', '|'}:
    # Only a `do` or a `{` is the body from here on.
    reader.loop.args = low(int)
  var short = false
  if zsh and body and c == '(':
    short = true
  elif not braced and c notin {';', '&', '|', '<', '>', '(', ')', '\\'}:
    var last = first
    while last < text.high and text[last + 1] notin WordAfter:
      inc last
    let isDo = text[first .. last] == "do"
    if text[first .. last] == "in":
      # A `)` in the words after it ends no list, and a `do` is one of them.
      reader.loop.args = low(int)
    elif blankBefore:
      inc reader.loop.args
    if not zsh:
      reader.loop.listed = false
      return
    if reader.loop.word == "repeat" and blankBefore:
      short = reader.loop.args == 2 and not isDo
    elif reader.loop.word in ["for", "select"]:
      short = reader.loop.listed and not isDo
    if body and c != '}' and text[first .. last] notin ["do", "done", "in"]:
      short = true
  reader.loop.listed = false
  if braced or short:
    marks.add (first, mkImplied, "done")
    reader.loop.word = ""
    reader.command = true

proc readLine(
    reader: var ShellReader, blocks: openArray[BlockWords], zsh: bool, at: TokenLine
): seq[Mark] =
  ## The marks of the next line: block words where a command starts, brackets,
  ## and what separates the arms of a `case`.
  let text = at.text
  if at.inString:
    reader.continued = true
  if not reader.continued:
    reader.loop.listed = false
    reader.loop.separated =
      reader.loop.separated or reader.stack.len == reader.loop.depth
    if reader.loop.word == "repeat" and reader.loop.args > 0:
      reader.loop.args = low(int)
  reader.startLine(text)
  var
    done = 0 # Bytes before it are dealt with
    lastCode = reader.lastCode
  defer:
    reader.lastCode = lastCode

  template charAt(i: int): char =
    if i >= 0 and i < text.len:
      text[i]
    else:
      ' '

  template push(frame: FrameKind, ends: char, after: bool) =
    reader.stack.add (frame, ends, after)

  for t in at.tokens:
    if t.kind == gtWhitespace or t.kind in CommentTokens:
      continue
    let code = text.lastNonBlankBefore(t.last + 1)
    lastCode = charAt(code)
    reader.joined =
      t.continues or lastCode == '(' or
      (lastCode in {'&', '|'} and charAt(code - 1) == lastCode)
    if t.last < done:
      continue
    if text[t.first] == '\\' and t.first == text.high:
      reader.continued = true
      continue
    if t.kind in StringTokens + {gtLongStringLit} or text[t.first] == '\\':
      reader.endLoopAt(zsh, text, t.first, result)
      reader.command = false
      reader.patternBegun = true
      reader.ifBodyEnded = false
      continue
    if t.kind in WordTokens and text[t.first].isAlphaAscii:
      reader.endLoopAt(zsh, text, t.first, result)
      reader.readWord(blocks, zsh, text, t.first, t.last, result)
      continue
    for i in max(t.first, done) .. t.last:
      if i < done or text[i] in Blanks:
        continue
      reader.endLoopAt(zsh, text, i, result)
      let
        c = text[i]
        before = charAt(i - 1)
        next = charAt(i + 1)
        # Not a command's place, so nothing in here separates commands.
        data = reader.top in {fkData, fkLineData, fkTest, fkCaseWord, fkPattern}
        inExpansion = reader.stack.len > 0 and reader.stack[^1].closer == '}'
      reader.ifBodyEnded = false
      if c in {';', '|', '&'}:
        reader.naming = false
      case c
      of '(':
        if reader.top == fkPattern and not reader.patternBegun:
          # The optional `(` before a pattern.
          reader.patternBegun = true
          continue
        if inExpansion and before notin {'$', '<', '>'}:
          # Text, as in `${x%(}`.
          continue
        if t.kind in BracketTokens:
          result.add (i, mkOpen, "(")
        let
          nextCode = firstNonBlankAt(text, i + 1)
          empty = nextCode >= 0 and text[nextCode] == ')'
        if before == '$' or
            (before in {'<', '>'} and reader.top notin {fkLineData, fkTest}):
          push((if next == '(': fkTest else: fkCommands), ')', false)
        elif reader.top == fkTest or (next == '(' and not data):
          # A reserved word may follow `(( ))`, as a command's or a `for`'s.
          push(fkTest, ')', not data and before notin {'$', '='})
        elif reader.top == fkLineData:
          push(fkLineData, ')', false)
        elif reader.top in {fkData, fkPattern} or empty or before == '=':
          push(fkData, ')', empty and before != '=')
        elif reader.command:
          push(fkCommands, ')', true)
        elif reader.loop.word.len > 0:
          # The list of a Zsh loop.
          push(fkData, ')', before in Blanks)
        else:
          push(fkLineData, ')', before in Blanks)
        reader.command = reader.top == fkCommands
        reader.patternBegun = true
      of ')':
        if reader.top == fkPattern:
          result.add (i, mkLabel, ")")
          reader.stack[^1].kind = fkCaseBody
          reader.command = true
        elif inExpansion:
          discard
        else:
          result.add (i, mkClose, ")")
          if not reader.closeFrame(')'):
            reader.command = false
          let atLoop = reader.stack.len == reader.loop.depth
          reader.loop.listed = reader.loop.args >= 0 and atLoop
          reader.loop.tested = reader.loop.inTest and atLoop
      of ';':
        if reader.top in {fkCommands, fkCaseBody} and
            (next in {';', '&'} or (zsh and next == '|')):
          result.add (i, mkBreak, ";;")
          done = i + 2
          if charAt(done) == '&':
            inc done
          if reader.top == fkCaseBody:
            reader.stack[^1].kind = fkPattern
          else:
            # The `case` is out of sight.
            push(fkPattern, '\0', false)
          reader.patternBegun = false
          reader.command = false
        else:
          reader.command = not data
      of '|', '&':
        reader.command = not data and before notin {'<', '>'}
      of '{':
        if t.kind in BracketTokens:
          result.add (i, mkOpen, "{")
        if before == '$':
          push(fkLineData, '}', false)
        elif not data:
          reader.braces.add (if reader.braceOfIf: bkIfBody else: bkPlain)
        elif zsh and reader.top == fkCaseWord and before in Blanks:
          # As `in`.
          reader.stack[^1].kind = fkPattern
          reader.patternBegun = false
          reader.braces.add bkCase
        reader.braceOfIf = false
        reader.command =
          not data and (reader.command or reader.naming) and
          before in Blanks + {')', ';'} and (zsh or next in Blanks)
        reader.naming = false
      of '}':
        if t.kind in BracketTokens:
          result.add (i, mkClose, "}")
        let command = reader.command
        if not data and reader.braces.len > 0 or
            reader.top == fkPattern and not reader.patternBegun and reader.braces.len > 0 and
            reader.braces[^1] == bkCase:
          reader.command = command and before in Blanks + {';'}
          case reader.braces.pop
          of bkPlain:
            discard
          of bkIfBody:
            reader.ifBodyEnded = true
            reader.command = true
          of bkCase:
            reader.endCase()
            # No `esac` will close it.
            result.add (i, mkImplied, "esac")
            reader.command = true
        elif not reader.closeFrame('}'):
          reader.command = command and before in Blanks + {';'}
      of '[':
        if t.kind in BracketTokens:
          result.add (i, mkOpen, "[")
        if next == '[' and charAt(i + 2) in Blanks and reader.command and
            reader.top in {fkCommands, fkCaseBody}:
          push(fkTest, ']', true)
        reader.command = false
        reader.patternBegun = true
      of ']':
        if t.kind in BracketTokens:
          result.add (i, mkClose, "]")
        reader.command = false
        if before == ']' and charAt(i - 2) in Blanks + {')'} and
            next in WordAfter + {'}'} and reader.inBracketTest:
          # A `]]` in a pattern or a subscript is no word of its own.
          discard reader.closeFrame(']')
          reader.loop.tested =
            reader.loop.inTest and reader.stack.len == reader.loop.depth
      of '-':
        # `time -p` and `time --` are still before a command.
        let lead = text.lastNonBlankBefore(i) + 1
        if reader.command and next in {'p', '-'} and charAt(i + 2) in Blanks and
            (text.endsAt("time", lead) or text.endsAt("time -p", lead)):
          done = i + 2
        else:
          reader.command = false
          reader.patternBegun = true
      of '!':
        reader.command = reader.command and next in Blanks
        reader.patternBegun = true
      of '`':
        if not reader.closeFrame('`'):
          push(fkCommands, '`', false)
          reader.command = true
      else:
        reader.command = false
        reader.patternBegun = true

proc splitAt(at: TokenLine, split: int): tuple[head, tail: TokenLine] =
  ## `at` as two lines; the tail keeps its columns.
  result.head.inString = at.inString
  result.head.inLong = at.inLong
  result.head.text = at.text[0 ..< split]
  result.tail.text = " ".repeat(split) & at.text[split ..^ 1]
  for t in at.tokens:
    if t.first < split:
      result.head.tokens.add t
      result.head.tokens[^1].last = min(t.last, split - 1)
    if t.last >= split:
      result.tail.tokens.add t
      result.tail.tokens[^1].first = max(t.first, split)

proc shellLines(buffer: TextBuffer, line: int, split = -1): ShellLines =
  ## `line` and the lines above it from `readFirst`, read in one pass; `line`
  ## only up to byte `split` when given, as Enter there leaves it.
  var reader: ShellReader
  withBlocks(buffer, blocks):
    let zsh = buffer.language == langZsh
    var (first, tokens) = buffer.linesAbove(line)
    result.first = first
    var tail: TokenLine
    if split >= 0:
      (tokens[^1], tail) = tokens[^1].splitAt(split)
    for at in tokens:
      let marks = reader.readLine(blocks, zsh, at)
      result.lines.add (at, marks)
    if split >= 0:
      result.carried = reader.readLine(blocks, zsh, tail)

iterator marksBefore(read: ShellLines, column: int): tuple[line: int, mark: Mark] =
  ## The marks before byte `column` of the last line, upward.
  for i in countdown(read.lines.high, 0):
    let marks = read.lines[i].marks
    for j in countdown(marks.high, 0):
      if i < read.lines.high or marks[j].column < column:
        yield (read.first + i, marks[j])

proc openerLine(read: ShellLines, column: int, closer: char): int =
  ## The line of the opener that `closer`, at byte `column` of the last line
  ## read, closes; else -1.
  let opener =
    case closer
    of ')': '('
    of ']': '['
    else: '{'
  var depth = 0
  for (l, m) in read.marksBefore(column):
    if m.kind == mkClose and m.text[0] == closer:
      inc depth
    elif m.kind == mkOpen and m.text[0] == opener:
      if depth == 0:
        return l
      dec depth
  -1

proc leavesBlockOpen(
    read: ShellLines, blocks: openArray[BlockWords], column: int, closer: char
): bool =
  ## Whether a block, or an arm of a `case`, is open at byte `column` of the last
  ## line read, inside the bracket that `closer` closes there.
  let opener =
    case closer
    of ')': '('
    of ']': '['
    else: '{'
  var
    depth = 0
    closed = newSeq[int](blocks.len)
  for (l, m) in read.marksBefore(column):
    if m.kind == mkClose and m.text[0] == closer:
      inc depth
    elif m.kind == mkOpen and m.text[0] == opener:
      if depth == 0:
        return false
      dec depth
    elif depth == 0 and m.kind in {mkWord, mkImplied}:
      let found = blocks.blockOf(m.text)
      if found.closes:
        inc closed[found.index]
      elif found.opens:
        if closed[found.index] == 0:
          return true
        dec closed[found.index]
    elif depth == 0 and m.kind in {mkLabel, mkBreak} and
        closed[blocks.blockOf("case").index] == 0:
      return true
  false

proc matchingOpenerLine(buffer: TextBuffer, line, column: int, at: TokenLine): int =
  ## The line of the opener the closer at byte `column` of `line` closes, as
  ## Vim's searchpair(); -1 when there is none from `readFirst` down.
  ## Lines above are read in growing windows, so a near opener reads few; a
  ## shell's are read in one pass, from the top down.
  let
    closer = at.text[column]
    opener =
      case closer
      of ')': '('
      of ']': '['
      else: '{'
  var depth = 0
  if buffer.language in ShellLanguages:
    let read = buffer.shellLines(line)
    for m in read.lines[^1].marks:
      if m.column == column and m.kind == mkLabel:
        return -1
    return read.openerLine(column, closer)

  template scan(l: int, lineAt: TokenLine, before: int) =
    var brackets: seq[char]
    for b in codeBrackets(lineAt.tokens, lineAt.text, before):
      brackets.add b.ch
    for j in countdown(brackets.high, 0):
      if brackets[j] == closer:
        inc depth
      elif brackets[j] == opener:
        if depth == 0:
          return l
        dec depth

  scan(line, at, column)
  let lowest = buffer.readFirst(line)
  var
    top = line
    window = 16
  while top > lowest:
    var first = max(lowest, top - window)
    let resume = buffer.readStart(first, top - 1).resume
    # Reading from far above costs more than the window: read the rest at once.
    if resume.isSome and resume.get.line < first - window:
      first = lowest
    let (read, lines) = buffer.tokenLines(first, top - 1)
    for l in countdown(top - 1, read):
      scan(l, lines[l - read], int.high)
    top = read
    window *= 2
  -1

proc wordAlignLine(
    buffer: TextBuffer, read: ShellLines, column: int, word: string
): int =
  ## The line the block word `word`, at byte `column` of the last line read,
  ## lines up with; -1 when it continues or closes no block above.
  withBlocks(buffer, blocks):
    let found = blocks.blockOf(word)
    if found.index < 0 or found.opens:
      return -1
    let words = blocks[found.index]
    var
      targets = words.openers
      stops: seq[string]
    for m in words.middles:
      if m.word == word:
        if m.targets.len > 0:
          targets = m.targets
        stops = m.stops
    var depth = 0
    for (l, m) in read.marksBefore(column):
      if m.kind notin {mkWord, mkImplied}:
        continue
      if m.text in words.closers:
        inc depth
      elif depth == 0 and m.text in targets:
        return l
      elif depth == 0 and m.text in stops:
        return -1
      elif m.text in words.openers:
        if depth == 0:
          return -1
        dec depth
  -1

proc wordAt(marks: seq[Mark], column: int): string =
  ## The block word at byte `column`; empty for none.
  for m in marks:
    if m.kind == mkWord and m.column == column:
      return m.text

proc leadingWord(read: ShellLines): string =
  let (at, marks) = read.lines[^1]
  marks.wordAt(firstNonBlankAt(at.text, 0))

proc leadingWordAlignLine(buffer: TextBuffer, read: ShellLines): int =
  let first = firstNonBlankAt(read.lines[^1].at.text, 0)
  buffer.wordAlignLine(read, first, read.leadingWord)

proc patternAlignment(read: ShellLines, column: int): NewLineIndent =
  ## The indent of the pattern after the `;;` at byte `column`: of the line the
  ## nearest pattern above starts, or a step in from a `case` with none.
  result = (0, -1, 0)
  var
    depth = 0
    label = -1
  for (l, m) in read.marksBefore(column):
    if label >= 0 and l != label:
      return (0, label, 0)
    if m.kind in {mkWord, mkImplied} and m.text == "esac":
      inc depth
    elif m.kind == mkWord and m.text == "case":
      if depth == 0:
        return (1, l, 0)
      dec depth
    elif depth == 0 and m.kind == mkLabel:
      label = l
    elif depth == 0 and m.kind == mkBreak:
      # A pattern after it on its line is not at the line's start.
      label = -1
  if label >= 0:
    result.alignTo = label

proc shellEnterIndent(
    buffer: TextBuffer, line, split, carried: int, at: TokenLine, closing: bool
): NewLineIndent =
  ## `enterIndent` for the shells: a block left open indents, a word closing
  ## one lines up with its opener, as Neovim's indent/sh.vim. After a `;;` the
  ## line goes to the patterns' depth at once, where sh.vim waits for the `)`.
  ## A block or bracket begun on a line above counts from there, wherever on the
  ## line its `then`, `fi` or closer is. A code closer carried down, at byte
  ## `carried` when `closing`, goes to its opener's line unless a block is open
  ## inside it: the line is then as without the closer.
  result = (0, -1, 0)
  if buffer.splitsLiteral(line, split):
    return
  let read = buffer.shellLines(line, split)
  withBlocks(buffer, blocks):
    var word = read.carried.wordAt(carried)
    if carried >= 0 and at.text[carried] == '{':
      # A body in braces lines up, as what closes the block would.
      for m in read.carried:
        if m.kind == mkImplied and m.column == carried:
          word = m.text
    if word.len > 0:
      let alignTo = buffer.wordAlignLine(read, split, word)
      if alignTo >= 0:
        return (0, alignTo, 0)
    let head = firstNonBlankAt(at.text, 0)
    var
      open: seq[string] # What closes each block left open
      lastBreak = -1
    for m in read.lines[^1].marks:
      template close(closer: string): bool =
        var closed = false
        for i in countdown(open.high, 0):
          if open[i] == closer:
            open.setLen(i)
            closed = true
            break
        closed

      case m.kind
      of mkOpen:
        open.add(
          if m.text == "(":
            ")"
          elif m.text == "[":
            "]"
          else:
            "}"
        )
      of mkClose:
        if not close(m.text) and m.column != head:
          let alignTo = read.openerLine(m.column, m.text[0])
          if alignTo >= 0:
            result.alignTo = alignTo
      of mkLabel:
        open.add ";;"
      of mkBreak:
        discard close(";;")
        lastBreak = m.column
      of mkWord, mkImplied:
        let
          found = blocks.blockOf(m.text)
          closer = blocks[found.index].closers[0]
        if found.opens:
          open.add closer
          continue
        let known =
          if found.closes:
            close(closer)
          else:
            closer in open
        if not known:
          if m.column != head:
            let alignTo = buffer.wordAlignLine(read, m.column, m.text)
            # A word that follows its block's opener on this line is at home.
            if alignTo >= 0 and alignTo != line:
              result.alignTo = alignTo
          if not found.closes:
            open.add closer
    if closing:
      if read.carried.len > 0 and read.carried[0].kind == mkLabel and
          not at.text[0 ..< split].strip(leading = false).endsWith(" in"):
        return (0, -1, 0)
      if open.len > 0 and open[^1] notin [")", "]", "}"]:
        return (1, -1, 0)
      let closer = at.text[carried]
      if open.len > 0 or not read.leavesBlockOpen(blocks, split, closer):
        return (0, read.openerLine(split, closer), 0)
    if lastBreak >= 0:
      var last = -1
      for t in at.tokens:
        if t.first < split and t.kind != gtWhitespace and t.kind notin CommentTokens:
          last = min(t.last, split - 1)
      if at.text[lastBreak .. last].allCharsInSet({';', '&', '|'}):
        let pattern = read.patternAlignment(lastBreak)
        if pattern.alignTo >= 0:
          return pattern
    result.steps = ord(open.len > 0)

proc blockAlignment(buffer: TextBuffer, line: int, words = false): Alignment
proc bodyCloserAlignment(buffer: TextBuffer, line, column: int): Option[Alignment]

proc closerAlignment*(buffer: TextBuffer, line, column: int): Alignment =
  ## When the code bracket at byte `column` of `line` is a closer starting the
  ## line, where it goes: to the line of the opener it closes, or in Lua and
  ## for the body of a control statement, the opener's anchor. Else none.
  result = (0, -1)
  if buffer.language in NoIndentLanguages:
    return
  let text = buffer.getLine(line)
  if column >= text.len or firstNonBlankAt(text, 0) != column or
      text[column] notin Closers:
    return
  let at = buffer.tokenLine(line)
  if not at.tokens.isCodeBracket(text, column):
    return
  if buffer.language == langLua:
    return buffer.blockAlignment(line)
  if buffer.language in BracelessLanguages:
    let anchor = buffer.bodyCloserAlignment(line, column)
    if anchor.isSome:
      return anchor.get
  result.line = buffer.matchingOpenerLine(line, column, at)

proc isHashComment(at: TokenLine, t: LineToken): bool =
  ## Whether `t` is a `#` comment; one starting with `#!` is a gtPreprocessor.
  ## A triple-quoted string, gtDocLongComment in Python, is none.
  t.kind in {gtComment, gtDocComment} or
    (t.kind == gtPreprocessor and at.text[t.first] == '#')

proc trailingColon(at: TokenLine, split: int): int =
  ## Byte of the `:` that is the last code before byte `split`; -1 for none.
  for j in countdown(at.tokens.high, 0):
    let t = at.tokens[j]
    if j == at.tokens.high and not at.isHashComment(t) and
        at.text.lastNonBlankBefore(split) > t.last:
      return -1 # Past 'synmaxcol'.
    if t.first >= split or t.kind == gtWhitespace or at.isHashComment(t):
      continue
    if t.kind == gtPunctuation and t.first == t.last and at.text[t.first] == ':':
      return t.first
    return -1
  -1

type PythonReader = object
  ## Reads Python statements from the top down, so that what a line's end means
  ## is known from the statement it is part of.
  brackets: string ## The openers left open.
  joined: bool ## The last line ended with a backslash.
  tokens: int ## Code tokens of the statement so far.
  start: int ## The line it starts on.
  indent: int ## That line's.
  header: bool ## It is a block's header, not ended yet.
  soft: bool ## Its first word is `match` or `case`.
  lambdas: int ## `lambda`s outside brackets still without their `:`.
  colon: tuple[line, column: int] ## The `:` that ended the last header.

proc namesSubject(text: string, kind: TokenClass): bool =
  ## Whether `text`, right after `match` or `case`, may start what it matches.
  case kind
  of gtPunctuation:
    text[0] in Openers
  of gtOperator:
    text[0] in {'+', '-', '*', '~'} and text[^1] != '='
  else:
    true

proc readCode(
    reader: var PythonReader,
    line, indent: int,
    text: string,
    kind: TokenClass,
    column: int,
) =
  ## Read one token of code.
  if reader.tokens == 0:
    reader.start = line
    reader.indent = indent
    reader.soft = kind == gtIdentifier and text in PythonSoftKeywords
    reader.header = reader.soft or (kind == gtKeyword and text in PythonBlockKeywords)
  elif reader.tokens == 1 and reader.soft and not text.namesSubject(kind):
    reader.header = false
  inc reader.tokens
  if kind in BracketTokens and text.len == 1 and text[0] in Openers:
    reader.brackets.add text[0]
  elif kind in BracketTokens and text.len == 1 and text[0] in Closers:
    let opener =
      case text[0]
      of ')': '('
      of ']': '['
      else: '{'
    let at = reader.brackets.rfind(opener)
    if at >= 0:
      reader.brackets.setLen(at)
  elif reader.brackets.len > 0:
    discard
  elif kind == gtKeyword and text == "lambda":
    inc reader.lambdas
  elif kind == gtPunctuation and text == ":":
    if reader.lambdas > 0:
      dec reader.lambdas
    elif reader.header:
      reader.header = false
      reader.colon = (line, column)

proc readLine(reader: var PythonReader, line: int, at: TokenLine, split = int.high) =
  ## Read `line` up to byte `split`.
  if not (at.inString or at.inLong):
    let first = firstNonBlankAt(at.text, 0)
    var recovers = false
    for j, t in at.tokens:
      if t.first == first:
        # Inside brackets a line goes deeper than the statement it is part of.
        let
          word = at.text[t.first .. t.last]
          shallow = reader.brackets.len > 0 and first <= reader.indent
        if t.kind == gtKeyword:
          recovers =
            word in PythonStatementKeywords or (shallow and word in PythonBlockKeywords)
        elif shallow and t.kind == gtIdentifier and word in PythonSoftKeywords:
          for next in at.tokens[j + 1 .. ^1]:
            if next.kind != gtWhitespace and not at.isHashComment(next):
              recovers = at.text[next.first .. next.last].namesSubject(next.kind)
              break
        break
    if recovers:
      reader.brackets.setLen(0)
    if recovers or (reader.brackets.len == 0 and not reader.joined):
      reader.tokens = 0
      reader.lambdas = 0
      reader.header = false
  let
    brackets = reader.brackets
    indent = max(0, firstNonBlankAt(at.text, 0))
  for t in at.tokens:
    if t.first >= split:
      break
    if t.kind == gtWhitespace or at.isHashComment(t):
      continue
    let word = at.text[t.first .. t.last]
    # A lone backslash only joins the next line.
    if word != "\\" or t.kind in StringTokens + LongTokens:
      reader.readCode(line, indent, word, t.kind, t.first)
  reader.joined = false
  if at.tokens.len > 0:
    let last = at.tokens[^1]
    if not at.isHashComment(last) and at.text.lastNonBlankBefore(at.text.len) > last.last:
      # Past 'synmaxcol' what closes the line's brackets is not read.
      reader.brackets = brackets
    reader.joined =
      at.text[^1] == '\\' and last.last == at.text.high and
      last.kind notin StringTokens + LongTokens and not at.isHashComment(last)

proc pythonHeaderLine(buffer: TextBuffer, line, split, colon: int): int =
  ## The line the block's header that the `:` at byte `colon` of `line` ends
  ## starts on; -1 when it ends none, as in a dict, a slice or a `lambda`.
  var reader = PythonReader(colon: (-1, -1))
  let (first, lines) = buffer.linesAbove(line)
  for l in first .. line:
    reader.readLine(l, lines[l - first], if l == line: split else: int.high)
  if reader.colon == (line, colon): reader.start else: -1

proc pythonBodyLine(buffer: TextBuffer, header, last: int): int =
  ## The first line of the body that the header on lines `header` to `last`
  ## already has below; -1 for none. All of a body takes one indent.
  let
    text = buffer.getLine(header)
    indent = text[0 ..< max(0, firstNonBlankAt(text, 0))]
  for l in last + 1 .. min(buffer.len - 1, last + MaxOpenerSearchLines):
    let
      below = buffer.getLine(l)
      first = firstNonBlankAt(below, 0)
    # A comment's indent means nothing.
    if first >= 0 and below[first] != '#':
      return if first > indent.len and below.startsWith(indent): l else: -1
  -1

const
  LuaGoingOnWords = ["end", "until", "else", "elseif", "then", "do"]
    ## Words that may close a block, or go on with one, at the start of a line.
  LuaBlockWords = [
    "if", "for", "while", "function", "repeat", "end", "until", "else", "elseif",
    "then", "do",
  ]
  ControlWords = ["if", "for", "while"]
    ## What starts a control statement, its condition in the `( )` after it.
  CsharpControlWords = ["foreach", "using", "lock", "fixed"]
  HeaderSkips = ["await", "constexpr"]
    ## Words between a control word and its `(`: `for await`, `if constexpr`.
  TryGoingOnWords = ["catch", "finally"] ## Words that go on with a `try` past its `}`.
  BracedWords =
    ["switch", "function", "class", "synchronized", "checked", "unchecked", "unsafe"]
    ## Keywords starting a statement its own block ends, besides `try`.
  JsBinaryWords = ["instanceof", "in", "as", "satisfies", "extends"]
    ## Operators spelt as words, between two operands; `extends` in a TS type.
  CppBinaryWords =
    ["and", "or", "xor", "bitand", "bitor", "not_eq", "and_eq", "or_eq", "xor_eq"]
  CsharpBinaryWords = ["as", "is", "and", "or", "with"]
  PrefixWords = ["typeof", "delete", "new", "await", "keyof"]
    ## JS and TS operators spelt as words, before an operand. No `void`: at
    ## the end of a line it is the type.
  RestrictedWords = ["return", "break", "continue", "throw", "yield"]
    ## JS words a line break after always ends the statement of.

type
  StatementKind = enum ## The one statement a control statement holds.
    skNone ## Not begun.
    skBraced ## A block, or one its own block ends, as a `switch`.
    skTry
    skOther

  BlockFrame = object ## A block or bracket left open.
    word: string
      ## The block's first word, or the bracket; in Lua `else` once an `if`
      ## reached its `else`, after which only `end` goes on with it.
    anchor: Alignment
      ## Where its closer and the words going on with it go: where the reading
      ## was when it was opened, or where the line a word or bracket first on
      ## it went on with it goes.
    line: int ## The line it was opened on, or gone on with first on.
    body: int
      ## The last line begun right inside it, which the next one lines up
      ## with; -1 for none since it was opened or gone on with.
    header: bool
      ## Before what starts its body: in Lua an `if`, `for` or `while` before
      ## its `then` or `do`, a `function` before the `)` of its parameters.
    expression: bool
      ## A Luau if-expression (`x = if a then 1 else 2`): no `end` closes it,
      ## its `else` ends it, and its words go on with the statement.
    statement: StatementKind
      ## What a control statement holds; for a `do` that waits, its `while`.
    waits: bool ## A `do` whose body has ended: its `while`, condition and `;` are left.

  StatementEnd = enum ## What may still take back the end of a statement.
    seFirm ## Nothing: a `;`, its own block's `}`, or a line break after `return`.
    seTry ## The `}` of a `try` or `catch`: another `catch` or `finally`.
    seOpen ## Any other `}` or line break: code an expression goes on with.

  BlockReader = object ## Reads blocks and brackets from the top down.
    language: SourceLanguage
    stack: seq[BlockFrame]
    outside: int ## The last line begun outside every frame; -1 for none.
    line: int ## The line being read.
    here: Alignment
      ## Where the line being read goes: its own indent when it owns it, else
      ## where its first code goes.
    opened: bool ## The code read on the line so far ends with an opener.
    valueNext: bool
      ## Lua: the next token is where a value goes (after `=`, `(`, `return`...),
      ## where an `if` is an expression; no statement can start there.
    ended: seq[BlockFrame]
      ## Control statements the last `;`, `}` or line break ended, innermost
      ## first, until the next code: an `if` there may still take an `else`,
      ## and code going on with the statement takes them back, as `ending` says.
    waited: StatementKind
      ## The `statement` of the `do` that end left on top, waiting for its
      ## `while`; `skNone` for none.
    ending: StatementEnd
    endedOn: int ## The line of that end.
    directive: bool ## The line before is a `#` directive going on with `\`.

proc openerOf(closer: char): char =
  case closer
  of ')': '('
  of ']': '['
  else: '{'

proc isBracket(frame: BlockFrame): bool =
  frame.word[0] in Openers

proc ownsIndent*(at: TokenLine): bool =
  ## Whether the line's indent is code's: it begins outside any string or long
  ## comment. Only such a line is lined up with or lined up.
  not (at.inString or at.inLong)

proc reference(reader: BlockReader): Alignment =
  ## Where a line begun inside the innermost frame goes: under the last line
  ## begun right inside it, or a step past its anchor before any. Outside
  ## every frame, under the last line begun there (-1: none).
  if reader.stack.len == 0:
    return (0, reader.outside)
  let frame = reader.stack[^1]
  if frame.waits:
    # What comes next is its `while`.
    frame.anchor
  elif frame.body >= 0:
    (0, frame.body)
  else:
    (frame.anchor.steps + 1, frame.anchor.line)

proc place(reader: var BlockReader, line: int) =
  ## `line` begins inside the innermost frame, or outside every frame.
  if reader.stack.len == 0:
    reader.outside = line
  else:
    reader.stack[^1].body = line

proc goOn(reader: var BlockReader, i: int, lead: bool) =
  ## Frame `i` goes on with a word or bracket of the line: its body starts
  ## anew. `lead` when the word starts the line, which then lines up with the
  ## frame, so the frame counts from there on.
  if lead and not reader.stack[i].expression:
    reader.stack[i].anchor = reader.here
    reader.stack[i].line = reader.line
  reader.stack[i].body = -1

proc open(reader: var BlockReader, word: string, header = false, expression = false) =
  ## Open a frame where the reading is. Blocks and brackets opened on one line
  ## count once: past one opened or gone on with first on it, a frame counts
  ## from where that one does.
  let anchor =
    if reader.stack.len > 0 and reader.stack[^1].line == reader.line:
      reader.stack[^1].anchor
    else:
      reader.reference
  reader.stack.add BlockFrame(
    word: word,
    anchor: anchor,
    line: reader.line,
    body: -1,
    header: header,
    expression: expression,
  )

proc closeBracket(reader: var BlockReader, closer: char): int =
  ## Close the innermost frame of the opener of `closer`, with the blocks left
  ## open in it. The index it had; -1 for none, which closes nothing.
  let opener = closer.openerOf
  for i in countdown(reader.stack.high, 0):
    if reader.stack[i].word[0] == opener:
      reader.stack.setLen(i)
      return i
  -1

proc luaTarget(reader: BlockReader, word: string): int =
  ## Index of the block `word` closes or goes on with; -1 for none. Reserved
  ## words name nothing in Lua, so each one in code is the word.
  var i = reader.stack.high
  # An if-expression takes no `end`: one left open is passed by as a bracket.
  while i >= 0 and (
    reader.stack[i].isBracket or
    (word in ["end", "until"] and reader.stack[i].expression)
  )
  :
    dec i
  if i < 0:
    return -1
  let frame = reader.stack[i]
  let fits =
    case word
    of "end":
      frame.word != "repeat"
    of "until":
      frame.word == "repeat"
    of "else", "elseif":
      frame.word == "if" and not frame.header
    of "then":
      frame.word == "if" and frame.header
    of "do":
      frame.word in ["for", "while"] and frame.header
    else:
      false
  if fits: i else: -1

proc readLuaWord(reader: var BlockReader, word: string, lead: bool): bool =
  ## Read the reserved word `word`; `lead` when it starts the line. Whether it
  ## went on with a frame left open.
  let valueHere = reader.valueNext
  reader.valueNext = word in ["if", "elseif", "while", "until"]
  case word
  of "if", "for", "while", "function", "repeat":
    reader.open(
      word,
      header = word in ["if", "for", "while", "function"],
      expression = word == "if" and valueHere,
    )
  of "end", "until":
    let i = reader.luaTarget(word)
    if i >= 0:
      reader.stack.setLen(i)
  of "do", "then", "else", "elseif":
    let i = reader.luaTarget(word)
    if i >= 0:
      reader.stack.setLen(i + 1)
      reader.goOn(i, lead)
      reader.stack[i].header = word == "elseif"
      if reader.stack[i].expression:
        # A value follows; after the `else` the expression has no more words.
        reader.valueNext = true
        if word == "else":
          reader.stack.setLen(i)
          return false
      elif word == "else":
        reader.stack[i].word = "else"
      return true
    if word == "do":
      reader.open(word)
  else:
    discard
  false

proc readLuaBracket(reader: var BlockReader, bracket: char, lead: bool): bool =
  ## Read `bracket`; `lead` when it starts the line. Whether it went on with a
  ## frame left open: the `)` of a function's parameters does.
  if bracket in Openers:
    reader.open($bracket)
    return false
  let i = reader.closeBracket(bracket)
  # The `)` of a function's parameters ends its header, as `then` does.
  if i > 0 and reader.stack[i - 1].word == "function" and reader.stack[i - 1].header:
    reader.stack[i - 1].header = false
    reader.goOn(i - 1, lead)
    return true
  false

proc readLuaToken(reader: var BlockReader, text: string, kind: TokenClass) =
  ## Note where a value goes next, past a token of code not a block word.
  reader.valueNext =
    case kind
    of gtOperator:
      # A type's `string?` or `Map<K, V>`, or a Lua 5.4 `<const>`, may end
      # a statement.
      text != "..." and not text.allCharsInSet({'?', '>'})
    of gtKeyword:
      text in ["return", "and", "or", "not", "in"]
    of gtPunctuation:
      text[^1] in Openers + {','}
    else:
      false

proc atStatement(reader: BlockReader): bool =
  ## Whether the innermost frame is a control statement past its condition.
  reader.stack.len > 0 and not reader.stack[^1].isBracket and not reader.stack[^1].header

proc hasEnded(reader: BlockReader): bool =
  ## Whether the last code ended a control statement.
  reader.ended.len > 0 or reader.waited != skNone

proc endStatement(reader: var BlockReader, ending: StatementEnd) =
  ## The statement the innermost control statement holds has ended, so it
  ## ends too, and with it each one whose body it was. A `do` whose body
  ## ended stays, to wait for its `while`; once that has begun, it ends.
  reader.ended.setLen(0)
  reader.waited = skNone
  reader.ending = ending
  reader.endedOn = reader.line
  while reader.atStatement:
    if reader.stack[^1].word == "do" and not reader.stack[^1].waits:
      reader.stack[^1].waits = true
      reader.waited = reader.stack[^1].statement
      reader.stack[^1].statement = skNone
      return
    reader.ended.add reader.stack.pop()

proc forget(reader: var BlockReader) =
  ## The statements just ended take no more.
  reader.ended.setLen(0)
  reader.waited = skNone

proc resumeDo(reader: var BlockReader) =
  ## The body of the `do` the end left waiting goes on.
  if reader.waited != skNone:
    reader.stack[^1].waits = false
    reader.stack[^1].statement = reader.waited

proc withdraw(reader: var BlockReader) =
  ## The statements just ended go on: the code that came is theirs.
  reader.resumeDo()
  for i in countdown(reader.ended.high, 0):
    reader.stack.add reader.ended[i]
  reader.forget()

proc isBinaryWord(language: SourceLanguage, text: string): bool =
  ## Whether `text` is an operator between two operands, spelt as a word.
  case language
  of AsiLanguages:
    text in JsBinaryWords
  of langCpp:
    text in CppBinaryWords
  of langCsharp:
    text in CsharpBinaryWords
  of langJava:
    text == "instanceof"
  else:
    false

proc mayBeginStatement(language: SourceLanguage, text: string): bool =
  ## Whether the operator or punctuation `text`, first on a line, may begin a
  ## statement: in JS, only where ASI puts a `;` before it. The lexers join
  ## operators (`&&!`, `**`), so one is binary by how it starts or by a `=`.
  if text.startsWith("++") or text.startsWith("--"):
    return true
  if text.startsWith("&&") or '=' in text:
    return false
  if language in AsiLanguages:
    text[0] in {'!', '~'}
  else:
    text[0] in {'(', '[', '*', '&', '!', '~'} or text == "::"

proc goesOn(reader: BlockReader, text: string, kind: TokenClass, word: string): bool =
  ## Whether a token, first past a `}` or line break that ended a statement,
  ## goes on with it: a `catch` or `finally` with a `try`; with others a `;`,
  ## and what goes on with an expression. `word` is the block word it is.
  case reader.ending
  of seFirm:
    return false
  of seTry:
    return kind == gtKeyword and text in TryGoingOnWords
  of seOpen:
    discard
  if text == ";":
    return true
  if word.len > 0 or text[0] in Closers + {'{'}:
    return false
  let asi = reader.language in AsiLanguages
  if not asi and reader.line == reader.endedOn:
    # Right past a `}`, all else is of its expression (C#'s `is { } name`).
    return true
  case kind
  of gtOperator, gtPunctuation:
    not reader.language.mayBeginStatement(text)
  of gtKeyword, gtIdentifier:
    (kind == gtKeyword or not asi) and reader.language.isBinaryWord(text)
  of gtLongStringLit:
    # A tagged template.
    asi and text[0] == '`'
  else:
    false

proc settle(reader: var BlockReader, text: string, kind: TokenClass, word: string) =
  ## At a token of code, whether the statements just ended did: the token
  ## takes them back when it goes on with them. Past any but an `else`, which
  ## may still go on with an `if`, they take no more.
  if not reader.hasEnded or word == "else":
    return
  if reader.goesOn(text, kind, word):
    reader.withdraw()
  else:
    reader.forget()

proc endedIf(reader: BlockReader): int =
  ## Index in `ended` of the innermost `if`, which an `else` goes on with;
  ## -1 for none.
  for i, frame in reader.ended:
    if frame.word == "if":
      return i
  -1

proc meet(reader: var BlockReader, text: string, kind: TokenClass, word: string) =
  ## Before a token of code: the statements it ends, begins or goes on with.
  reader.settle(text, kind, word)
  if reader.stack.len > 0 and not reader.stack[^1].isBracket and reader.stack[^1].header and
      text[0] != '(' and text notin HeaderSkips:
    if reader.language == langCpp and reader.stack[^1].word == "if":
      # `if consteval` and `if !consteval` are whole headers.
      if text == "consteval":
        reader.stack[^1].header = false
        return
      if text in ["!", "not"]:
        return
    # No condition: no control statement (C#'s `using System;`).
    reader.stack.setLen(reader.stack.high)
  if reader.atStatement and reader.stack[^1].statement == skNone and text != ";" and
      not (kind in BracketTokens and text[0] in Openers + Closers):
    reader.stack[^1].statement =
      if kind == gtKeyword and text == "try":
        skTry
      elif kind == gtKeyword and text in BracedWords:
        skBraced
      else:
        skOther

proc readCWord(reader: var BlockReader, word: string, lead: bool): bool =
  ## Read the control word `word`; `lead` when it starts the line. Whether it
  ## went on with a statement: an `else` with the `if` it follows, a `while`
  ## with the `do` that waits for it.
  case word
  of "else":
    let i = reader.endedIf
    if i >= 0:
      # Those that ended around it held it as their body, which goes on: a
      # `do` it stopped at too.
      reader.resumeDo()
      for j in countdown(reader.ended.high, i + 1):
        reader.stack.add reader.ended[j]
      var frame = reader.ended[i]
      reader.forget()
      frame.word = "else"
      frame.statement = skNone
      # What opens after it on the line counts from it.
      frame.line = reader.line
      reader.stack.add frame
      reader.goOn(reader.stack.high, lead)
      return true
    reader.forget()
    reader.open(word)
  of "while":
    if reader.stack.len > 0 and reader.stack[^1].waits:
      # A `do`'s `while`: what opens after it on the line counts from it.
      reader.stack[^1].line = reader.line
      reader.goOn(reader.stack.high, lead)
      return true
    reader.open(word, header = true)
  of "do":
    reader.open(word)
  else:
    reader.open(word, header = true)
  false

proc readCBracket(reader: var BlockReader, at: TokenLine, c: int, lead: bool): bool =
  ## Read the bracket at byte `c` of `at`; `lead` when it starts the line.
  ## Whether it went on with a control statement: the `)` of its condition
  ## does, and a `{` starting its body on a line of its own.
  let bracket = at.text[c]
  if bracket in Openers:
    # A C++ attribute (`[[likely]]`) comes before the statement it is of.
    let attribute =
      reader.language == langCpp and bracket == '[' and c < at.text.high and
      at.text[c + 1] == '['
    if reader.atStatement and reader.stack[^1].statement == skNone and not attribute:
      reader.stack[^1].statement = if bracket == '{': skBraced else: skOther
      if bracket == '{':
        # The block is the statement's body: it goes where the statement
        # goes, or where its own line is when it starts one (GNU's style).
        let anchor =
          if lead:
            reader.here
          else:
            reader.stack[^1].anchor
        reader.open($bracket)
        reader.stack[^1].anchor = anchor
        return lead
    reader.open($bracket)
    return false
  let i = reader.closeBracket(bracket)
  if i > 0 and not reader.stack[i - 1].isBracket and bracket == ')' and
      reader.stack[i - 1].header:
    reader.stack[i - 1].header = false
    # Its `else` goes to the statement, not to a `)` first on a line.
    reader.goOn(i - 1, lead = false)
    return true
  false

proc endsBody(reader: BlockReader, bracket: char, t: LineToken): bool =
  ## Whether `bracket`, just read, may end the statement a control statement
  ## holds. Every statement ends with a `;` or `}` back at the depth it began
  ## at; a `}` back at a control statement is one, but where more has to come,
  ## as in a JSX element. A template's `${ }`, an operator, is in a string.
  bracket == '}' and t.kind == gtPunctuation and not t.inside and reader.atStatement and
    reader.stack[^1].statement != skNone

proc bodyEnd(reader: BlockReader): StatementEnd =
  ## How firmly a `}` ends the statement the innermost control statement holds.
  case reader.stack[^1].statement
  of skBraced: seFirm
  of skTry: seTry
  else: seOpen

proc endsLine(reader: BlockReader, at: TokenLine, t: LineToken): bool =
  ## Whether a line break after `t`, the last code of `at`, may end the
  ## statement the innermost control statement holds: not where more has to
  ## come (see `JsUnfinishedKinds`) or in a template, nor after an operator, `,`, `.`, `:` or word
  ## operator, nor before the block of a statement that needs one.
  let text = at.text[t.first .. t.last]
  if t.continues or t.inside or reader.stack[^1].statement in {skBraced, skTry}:
    return false
  case t.kind
  of gtOperator:
    t.endsType or text in ["++", "--", "!"]
  of gtPunctuation:
    t.endsType or text notin [",", ".", ":"]
  of gtKeyword:
    text notin JsBinaryWords and text notin PrefixWords
  else:
    true

proc wordOf(reader: BlockReader, at: TokenLine, i: int): string =
  ## The block word token `i` of `at` is; empty for none. Reserved words name
  ## nothing in these languages, so a code token spelt as one is it; a key or
  ## member named so (`{ if: 1 }`, `a.if`) is no keyword.
  let t = at.tokens[i]
  let text = at.text[t.first .. t.last]
  if reader.language == langLua:
    if t.kind notin CommentTokens + LongTokens + StringTokens and text in LuaBlockWords:
      return text
  elif t.kind == gtKeyword:
    if text in ControlWords or text in ["else", "do"] or
        (reader.language == langCsharp and text in CsharpControlWords) or
        (reader.language in AsiLanguages and text == "with"):
      return text

proc codeHead*(at: TokenLine): int =
  ## Index of the first token of code on the line, past comments
  ## (`--[[c]] end`); -1 for none.
  for i, t in at.tokens:
    if t.kind notin {gtWhitespace} + CommentTokens:
      return i
  -1

proc leadWord(reader: BlockReader, word: string): Option[Alignment] =
  ## Where a line starting with the block word `word` goes: to the anchor of
  ## the frame it closes or goes on with, or of the statement an `else` or
  ## `while` goes on with. None for no frame, or for an if-expression, whose
  ## words go on with the statement.
  if reader.language != langLua:
    if word == "else":
      let i = reader.endedIf
      if i >= 0:
        return some(reader.ended[i].anchor)
    elif word == "while" and reader.stack.len > 0 and reader.stack[^1].waits:
      return some(reader.stack[^1].anchor)
    return
  let i = reader.luaTarget(word)
  if i >= 0 and not reader.stack[i].expression:
    return some(reader.stack[i].anchor)

proc lead(
    reader: BlockReader, at: TokenLine, carried = false, words = false
): Option[Alignment] =
  ## Where the line `at` goes when its first code closes or goes on with a
  ## frame: to that frame's anchor. Only a word when `words`. A `{` starting
  ## the body of a control statement goes to the statement's. A closer Enter
  ## carries down closes nothing right after an opener, where Vim's
  ## 'smartindent' steps in, or with a block open in its bracket: the line is
  ## then as without it. Typed, it closes there. One going on with a `#`
  ## directive goes nowhere.
  let head = at.codeHead
  if head < 0 or reader.directive:
    return
  let word = reader.wordOf(at, head)
  if word.len > 0:
    return reader.leadWord(word)
  if words and reader.hasEnded and reader.ending == seTry and
      reader.goesOn(
        at.text[at.tokens[head].first .. at.tokens[head].last],
        at.tokens[head].kind,
        word,
      ):
    # A `catch` or `finally` goes where the line of the `}` before it does.
    var reader = reader
    reader.withdraw()
    return some(reader.reference)
  let column = at.tokens[head].first
  if words or not at.tokens.isCodeBracket(at.text, column):
    return
  if at.text[column] == '{' and reader.language in BracelessLanguages:
    if reader.atStatement and reader.stack[^1].statement == skNone:
      return some(reader.stack[^1].anchor)
    return
  if at.text[column] notin Closers:
    return
  if carried and reader.opened:
    return
  let opener = at.text[column].openerOf
  for i in countdown(reader.stack.high, 0):
    if carried and not reader.stack[i].isBracket:
      return
    if reader.stack[i].word[0] == opener:
      return some(reader.stack[i].anchor)

proc indentOf(reader: BlockReader, at: TokenLine, carried = false): Alignment =
  ## Where the line `at`, begun where `reader` stopped, goes: to the anchor of
  ## the frame its first code closes or goes on with, else where a line begun
  ## inside the innermost frame goes, in the statements just ended when its
  ## first code goes on with them. One going on with a `#` directive keeps
  ## the indent of the line before.
  if reader.directive:
    return (0, reader.line)
  var reader = reader
  inc reader.line
  let head = at.codeHead
  if head >= 0:
    let t = at.tokens[head]
    reader.settle(at.text[t.first .. t.last], t.kind, reader.wordOf(at, head))
  reader.lead(at, carried).get(reader.reference)

proc readLine(reader: var BlockReader, line: int, at: TokenLine) =
  ## Read `line` into the frames. Its first code, when it closes or goes on
  ## with a frame, is read first: the line then begins inside the innermost
  ## frame left, or is the anchor of the one it went on with. A blank line,
  ## or one that does not own its indent, begins nowhere: frames lined up on
  ## the latter keep their anchor. Nor does a comment, but in Lua: code
  ## commented out may be at any depth. A `#` directive is skipped, lines it goes
  ## on to too: `#define BEGIN {` opens nothing.
  reader.line = line
  if reader.language in DirectiveLanguages:
    let first = at.codeHead
    if reader.directive or (first >= 0 and at.tokens[first].kind == gtPreprocessor):
      reader.directive = at.text.strip(leading = false).endsWith('\\')
      return
  let own = at.ownsIndent
  reader.here =
    if own:
      (0, line)
    else:
      reader.indentOf(at)
  reader.opened = false
  let lua = reader.language == langLua
  var placed =
    not own or firstNonBlankAt(at.text, 0) < 0 or (not lua and at.codeHead < 0)
  let head = if reader.lead(at).isSome: at.codeHead else: -1
  template place() =
    if not placed:
      reader.place(line)
      placed = true

  var last = -1
  for i, t in at.tokens:
    if t.kind in {gtWhitespace} + CommentTokens:
      continue
    last = i
    let
      word = reader.wordOf(at, i)
      text = at.text[t.first .. t.last]
    if not lua:
      reader.meet(text, t.kind, word)
    if word.len > 0:
      let lead = i == head
      if not lead:
        place()
      let goneOn =
        if lua:
          reader.readLuaWord(word, lead)
        else:
          reader.readCWord(word, lead)
      if goneOn and lead:
        placed = true
      reader.opened = false
      continue
    if i != head:
      place()
    if lua:
      reader.readLuaToken(text, t.kind)
    elif t.kind == gtPunctuation and text == ";" and reader.atStatement:
      # It ends the statement a control statement holds, an empty one too.
      reader.endStatement(seFirm)
    if t.kind in BracketTokens:
      for c in t.first .. t.last:
        if at.text[c] in Openers + Closers:
          let lead = i == head and c == t.first
          if not lead:
            place()
          let goneOn =
            if lua:
              reader.readLuaBracket(at.text[c], lead)
            else:
              reader.readCBracket(at, c, lead)
          if goneOn and lead:
            placed = true
          if not lua and reader.endsBody(at.text[c], t):
            # A line it starts begins inside the statement it ends, as one
            # ending with a `;` does.
            place()
            reader.endStatement(reader.bodyEnd)
    let code = text.strip(leading = false)
    if code.len > 0:
      reader.opened = t.kind in BracketTokens and code[^1] in Openers
  place()
  if lua or reader.stack.len == 0:
    return
  if not reader.stack[^1].isBracket and reader.stack[^1].header:
    # A control word with no `(` after it on its line is taken for none.
    reader.stack.setLen(reader.stack.high)
  elif reader.language in AsiLanguages and last >= 0 and reader.atStatement and
      reader.stack[^1].statement != skNone and reader.endsLine(at, at.tokens[last]):
    let t = at.tokens[last]
    reader.endStatement(
      if t.kind == gtKeyword and at.text[t.first .. t.last] in RestrictedWords:
        seFirm
      else:
        seOpen
    )

proc blockRead(
    buffer: TextBuffer, line: int, tail: seq[string] = @[]
): tuple[reader: BlockReader, at: TokenLine] =
  ## The frames open at the start of the last line, read from `readFirst`,
  ## and that line's tokens. With `tail`, its lines are read in place of
  ## `line`, as the lines Enter or `O` opens.
  let (first, lines) = buffer.linesAbove(line, tail)
  result.reader = BlockReader(language: buffer.language, outside: -1)
  for l in 0 ..< lines.high:
    result.reader.readLine(first + l, lines[l])
  result.at = lines[^1]

proc blockAlignment(buffer: TextBuffer, line: int, words = false): Alignment =
  ## Where `line` goes when its first code closes or goes on with a block, or
  ## a bracket unless `words`: to that one's anchor. None for a line that does
  ## not own its indent, which is a string's or comment's.
  result = (0, -1)
  let (reader, at) = buffer.blockRead(line)
  if not at.ownsIndent:
    return
  let anchor = reader.lead(at, words = words)
  if anchor.isSome and anchor.get.line >= 0:
    result = anchor.get

proc blockIndent*(
    buffer: TextBuffer, line, column: int, tail: seq[string], carried = false
): NewLineIndent =
  ## The indent of a line begun at byte `column` of `line`, read with the lines
  ## of `tail` in place of `line`, as Enter or `O` leaves them; `carried` when
  ## the line holds what Enter carries down. Begun inside a string or long
  ## comment, none: its blanks would be text.
  if buffer.splitsLiteral(line, column):
    return (0, -1, 0)
  let
    (reader, at) = buffer.blockRead(line, tail)
    (steps, alignTo) = reader.indentOf(at, carried)
  (steps, if alignTo == line: -1 else: alignTo, 0)

proc blockEnterIndent(buffer: TextBuffer, line, split: int): NewLineIndent =
  ## `enterIndent` for a language read into frames: read with the text before
  ## the cursor, then what Enter carries down, its blanks gone, which is code
  ## even out of a comment (`-- x| end`).
  let
    text = buffer.getLine(line)
    carried = firstNonBlankAt(text, split)
    below =
      if carried >= 0:
        text[carried ..^ 1]
      else:
        ""
  buffer.blockIndent(line, split, @[text[0 ..< split], below], carried = true)

proc blockAboveIndent(buffer: TextBuffer, line: int): NewLineIndent =
  ## `aboveIndent` for a language read into frames: read with an empty line in
  ## place of `line`.
  buffer.blockIndent(line, 0, @[""])

proc isBodyOf(reader: BlockReader, i: int): bool =
  ## Whether frame `i` is a bracket right inside a control statement.
  i > 0 and reader.stack[i].isBracket and not reader.stack[i - 1].isBracket

proc inControl(reader: BlockReader): bool =
  ## Whether a control statement says where the next line goes: one open or
  ## just ended, or one whose bracket the last line opened.
  if reader.hasEnded:
    return true
  for i in countdown(reader.stack.high, 0):
    if not reader.stack[i].isBracket:
      return true
    if reader.stack[i].line != reader.line:
      return false
  false

proc closedBody(reader: BlockReader, closer: char): Option[Alignment] =
  ## The anchor of the bracket `closer` closes when it is right inside a
  ## control statement.
  for i in countdown(reader.stack.high, 0):
    if reader.stack[i].word[0] == closer.openerOf:
      if reader.isBodyOf(i):
        return some(reader.stack[i].anchor)
      return

proc bodyCloserAlignment(buffer: TextBuffer, line, column: int): Option[Alignment] =
  ## `closerAlignment` for a bracket right inside a control statement; none for
  ## others, which go by the bracket rules.
  let (reader, at) = buffer.blockRead(line)
  if at.ownsIndent and not reader.directive:
    return reader.closedBody(at.text[column])

proc controlIndent*(
    buffer: TextBuffer, line, column: int, tail: seq[string]
): Option[NewLineIndent] =
  ## `blockIndent` where a control statement says where the line goes; none
  ## elsewhere, where the bracket rules do.
  if buffer.splitsLiteral(line, column):
    return
  let (reader, at) = buffer.blockRead(line, tail)
  if reader.directive:
    return
  let head = at.codeHead
  if head >= 0 and not reader.opened:
    let first = at.tokens[head].first
    if at.text[first] in Closers and at.tokens.isCodeBracket(at.text, first):
      let anchor = reader.closedBody(at.text[first])
      if anchor.isSome:
        let (steps, alignTo) = anchor.get
        return some((steps, if alignTo == line: -1 else: alignTo, 0))
      return
  if reader.inControl:
    let (steps, alignTo) = reader.indentOf(at, carried = true)
    return some((steps, if alignTo == line: -1 else: alignTo, 0))

proc controlEnterIndent(
    buffer: TextBuffer, line, split, carried: int, closing: bool
): Option[NewLineIndent] =
  ## `enterIndent` where a control statement says where the line goes. Code
  ## Enter in front of it carries down stays where it is, but a closer.
  let text = buffer.getLine(line)
  if carried < 0:
    return buffer.controlIndent(line, split, @[text[0 ..< split], ""])
  if closing or firstNonBlankAt(text, 0) < split:
    return buffer.controlIndent(line, split, @[text[0 ..< split], text[carried ..^ 1]])

proc leadingWordAlignLine*(buffer: TextBuffer, line: int): int =
  ## The line `line` lines up with, or goes steps past, when it starts with a
  ## word continuing or closing a block; else -1.
  if buffer.language in ReaderLanguages:
    return buffer.blockAlignment(line, words = true).line
  buffer.leadingWordAlignLine(buffer.shellLines(line))

proc yamlKeyColumn(text: string): int =
  ## Byte of the first key of the line, past the `- `, `? ` and `: ` before it.
  result = max(0, firstNonBlankAt(text, 0))
  while result + 1 < text.len and text[result] in {'-', '?', ':'} and
      text[result + 1] in Blanks:
    let next = firstNonBlankAt(text, result + 1)
    if next < 0:
      break
    result = next

proc enterIndent*(buffer: TextBuffer, line, split: int): NewLineIndent =
  ## The indent of the line Enter opens at byte `split` of `line` (its end for
  ## `o`). An opener left unclosed indents it. A carried closer steps in right
  ## after an opener, as Vim's 'smartindent', so typing goes on at the inner
  ## depth; and otherwise goes to the line of the opener it closes, as Neovim's
  ## indent scripts. A trailing `:` indents it in Python and YAML;
  ## in Python as the header's body is, when it has one.
  ##
  ## Which rules apply goes by the file's language, as Vim's indent goes by
  ## 'filetype'; the tokens come from the language highlighting reads, so
  ## `:set syntax=` changes what is code but not the rules.
  result = (0, -1, 0)
  let language = buffer.language
  if language in NoIndentLanguages:
    return
  if language == langLua:
    return buffer.blockEnterIndent(line, split)
  let
    at = buffer.tokenLine(line)
    (text, tokens) = (at.text, at.tokens)
    carried = firstNonBlankAt(text, split)
  let closing =
    carried >= 0 and text[carried] in Closers and tokens.isCodeBracket(text, carried)
  if language in BracelessLanguages:
    let indent = buffer.controlEnterIndent(line, split, carried, closing)
    if indent.isSome:
      return indent.get
  if closing and tokens.opensLast(text, split):
    return (1, -1, 0)
  if language in ShellLanguages:
    return buffer.shellEnterIndent(line, split, carried, at, closing)
  if closing:
    return (0, buffer.matchingOpenerLine(line, carried, at), 0)
  if language == langNim:
    if not buffer.splitsLiteral(line, split, LongTokens):
      result.steps = ord(nimNeedsExtraIndent(text[0 ..< split]))
  elif tokens.leavesOpen(text, split):
    result.steps = 1
  elif language in {langPython, langYaml}:
    let colon = at.trailingColon(split)
    if colon < 0:
      return
    if language == langYaml:
      # What a key holds goes past the key, not past its line's `- `.
      return (1, line, text[0 ..< split].yamlKeyColumn)
    let header = buffer.pythonHeaderLine(line, split, colon)
    if header >= 0:
      let body = buffer.pythonBodyLine(header, line)
      if body >= 0:
        return (0, body, 0)
      result = (1, if header == line: -1 else: header, 0)

proc aboveIndent*(buffer: TextBuffer, line: int): NewLineIndent =
  ## The indent of the line `O` opens above `line`: a step deeper than one that
  ## starts with a closer, as Vim's 'smartindent', or a word that closes a
  ## block; above an `esac`, that of the patterns, as Enter after a `;;`. In
  ## Lua, and above a blank line where a control statement in the C and JS
  ## families says, that of a line begun there, as Enter's.
  result = (0, -1, 0)
  if buffer.language in NoIndentLanguages:
    return
  if buffer.language == langLua:
    return buffer.blockAboveIndent(line)
  let
    text = buffer.getLine(line)
    first = firstNonBlankAt(text, 0)
  if first < 0:
    if buffer.language in BracelessLanguages:
      return buffer.controlIndent(line, 0, @[""]).get(result)
    return
  if buffer.language in ShellLanguages and text[first].isAlphaAscii:
    let read = buffer.shellLines(line)
    if buffer.leadingWordAlignLine(read) < 0:
      return
    if read.leadingWord == "esac":
      return read.patternAlignment(first)
    return (1, -1, 0)
  if text[first] in Closers and buffer.tokenLine(line).tokens.isCodeBracket(text, first):
    return (1, -1, 0)

proc isBlockWord*(buffer: TextBuffer, word: string): bool =
  ## Whether `word` continues or closes a block in `buffer`'s language.
  if buffer.language notin BlockWordLanguages:
    return false
  if buffer.language == langLua:
    return word in LuaGoingOnWords
  if buffer.language in BracelessLanguages:
    return word == "else" or (buffer.language != langC and word in TryGoingOnWords)
  withBlocks(buffer, blocks):
    let found = blocks.blockOf(word)
    return found.index >= 0 and not found.opens

proc typedAlignment*(buffer: TextBuffer, line, column: int): Alignment =
  ## The indent `line` takes once the character before byte `column` is typed,
  ## as Vim's 'indentkeys': a closer or a word that closes a block, first on
  ## the line, lines up with its opener, and a `{` starting the body of a
  ## control statement with the statement. None for no change.
  result = (0, -1)
  let
    text = buffer.getLine(line)
    first = firstNonBlankAt(text, 0)
  if first < 0 or column <= first or column > text.len:
    return
  if column == first + 1 and text[first] in Closers:
    return buffer.closerAlignment(line, first)
  if column == first + 1 and text[first] == '{' and buffer.language in BracelessLanguages:
    return buffer.blockAlignment(line)
  if not buffer.isBlockWord(text[first ..< column]):
    return
  if buffer.language in ReaderLanguages:
    return buffer.blockAlignment(line, words = true)
  # A `}` right after the cursor is of an auto-closed pair: no part of the word.
  let split = if column < text.len and text[column] == '}': column else: -1
  result.line = buffer.leadingWordAlignLine(buffer.shellLines(line, split))
