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

## Lexer for CSS and SCSS. A name means different things in a selector, in a
## declaration's property and value, and in an at-rule's prelude, so the state
## keeps which of them the lexer is in (`CssPart`). Lookahead and lookbehind
## stay on the current line: a parse resumed at a line start must color the
## line as a full parse does.

import std/strutils
import tokenizer

const
  NameStartChars = {'A' .. 'Z', 'a' .. 'z', '_', '\x80' .. '\xFF'}
  NameChars = NameStartChars + {'0' .. '9', '-'}
  DecChars = {'0' .. '9'}
  Letters = {'A' .. 'Z', 'a' .. 'z'}
  BlankChars = {' ', '\t', '\v', '\f'} ## What the lexer skips as blank within a line.
  SelectorOperators = {'*', '>', '+', '~', '|', '=', '^', '$'}
  ValueOperators = {'+', '-', '*', '/', '=', '<', '>', '~', '^', '|', '?'}
  SignBlockers = NameChars + {')'}
    ## What makes a following `+` or `-` an operator, not a number's sign.

  ValueKeywords =
    ["auto", "inherit", "initial", "none", "revert", "revert-layer", "unset"]
    ## The CSS-wide keywords (CSS Cascade 5 §7.3) and the two commonest values.
  CssPreludeKeywords = ["and", "not", "only", "or", "to"]
    ## Media and supports query operators, and `@scope (...) to (...)`.
  ScssPreludeKeywords =
    ["as", "from", "hide", "if", "in", "show", "through", "using", "with"]
    ## `@use ... as/with`, `@forward ... show/hide`, `@each ... in`,
    ## `@for ... from/through`, `@else if` and `@include ... using`.
  ScssLiterals = ["false", "null", "true"]
  ScssFunctionAtKeywords = ["function", "include", "mixin"]
    ## At-rules whose first name is a function or a mixin.
  ScssSelectorAtKeywords = ["at-root", "extend"] ## At-rules whose prelude is a selector.
  PseudoNames = [
    "active", "active-view-transition", "active-view-transition-type", "after",
    "any-link", "autofill", "backdrop", "before", "blank", "buffering", "checked",
    "closed", "cue", "current", "deep", "defined", "dir", "disabled", "empty",
    "enabled", "file-selector-button", "first-child", "first-letter", "first-line",
    "first-of-type", "focus", "focus-visible", "focus-within", "fullscreen", "future",
    "global", "has", "has-slotted", "heading", "highlight", "host", "host-context",
    "hover", "in-range", "indeterminate", "interest-source", "interest-target",
    "invalid", "is", "lang", "last-child", "last-of-type", "link", "local-link",
    "marker", "matches", "modal", "muted", "not", "nth-child", "nth-col",
    "nth-last-child", "nth-last-col", "nth-last-of-type", "nth-of-type", "only-child",
    "only-of-type", "open", "optional", "out-of-range", "part", "past",
    "picture-in-picture", "placeholder", "placeholder-shown", "playing", "popover-open",
    "read-only", "read-write", "required", "root", "scope", "seeking", "selection",
    "slotted", "stalled", "state", "target", "target-after", "target-before",
    "target-current", "target-within", "user-invalid", "user-valid", "valid", "visited",
    "volume-locked", "where", "xr-overlay",
  ]
    ## Pseudo-classes and -elements that `name:pseudo` takes for a selector.
    ## Those that are also values (`left`, `default`, `paused`) are left out,
    ## so `float:left` stays a declaration. CSS Modules' `:local` is left out
    ## for `background-attachment:local`.
  ValuePseudoNames = ["default", "local", "paused"]
    ## Pseudo-classes left out of `PseudoNames` that a selector list in a block
    ## uses: `input:default,` is a selector, `cursor:default` a declaration.
  PseudoKeywordArgs = ["dir", "highlight", "lang", "part", "state"]
    ## Pseudo-classes and -elements whose argument is a name, not a selector.
  VendorPrefixes = ["-moz-", "-ms-", "-o-", "-webkit-"]
  VendorPseudoNames = [
    "any", "focusring", "full-screen", "input-placeholder", "only-whitespace",
    "ui-invalid",
  ] ## Prefixed pseudo-classes besides the prefixed `PseudoNames`.

func isEscapeAt(buf: cstring, pos: int): bool =
  buf[pos] == '\\' and buf[pos + 1] notin eolChars

func skipEscape(buf: cstring, pos: int): int =
  ## Past the escape at `pos`: up to 6 hex digits and the one blank ending
  ## them, or a single char.
  result = pos + 1
  if buf[result] notin HexDigits:
    return result + 1
  while result - pos <= 6 and buf[result] in HexDigits:
    inc result
  if buf[result] in BlankChars:
    inc result

func nameStartsAt(buf: cstring, pos: int): bool =
  ## A name starts at `pos`: a letter, `_`, a non-ASCII byte or an escape,
  ## after at most one `-`; or `--`, as a custom property does.
  var p = pos
  if buf[p] == '-':
    inc p
    if buf[p] == '-':
      return true
  buf[p] in NameStartChars or buf.isEscapeAt(p)

func scanName(buf: cstring, pos: int): int =
  result = pos
  while true:
    if buf[result] in NameChars:
      inc result
    elif buf.isEscapeAt(result):
      result = buf.skipEscape(result)
    else:
      break

func opensInterpolation(buf: cstring, pos: int, scss: bool): bool =
  scss and buf[pos] == '#' and buf[pos + 1] == '{'

func continuesName(buf: cstring, pos: int, scss: bool): bool =
  ## What is at `pos` is still part of the name before it.
  buf[pos] in NameChars or buf.isEscapeAt(pos) or buf.opensInterpolation(pos, scss)

func lowerSlice(buf: cstring, first, last: int): string =
  ## `buf[first ..< last]`, lowercased.
  result = newString(last - first)
  for i in 0 ..< result.len:
    result[i] = buf[first + i].toLowerAscii

func prevNonBlank(buf: cstring, pos: int): int =
  ## Index of the last non-blank char before `pos` on its line, or -1.
  result = pos - 1
  while result >= 0 and buf[result] in BlankChars:
    dec result
  if result >= 0 and buf[result] in {'\n', '\r'}:
    result = -1

func restOfLineBlank(buf: cstring, pos: int): bool =
  ## Nothing but blanks from `pos` to the end of its line.
  var p = pos
  while buf[p] in BlankChars:
    inc p
  buf[p] in eolChars

func inLayerNames(buf: cstring, pos: int): bool =
  ## `pos` is in the name list of `@layer` (`@layer reset, framework.base`).
  var p = pos - 1
  while p >= 0 and buf[p] in NameChars + BlankChars + {'.', ','}:
    dec p
  p >= 0 and buf[p] == '@' and buf.lowerSlice(p + 1, buf.scanName(p + 1)) == "layer"

func atKeywordBefore(buf: cstring, first: int): string =
  ## The at-keyword, lowercased, right before the name at `first` on its line
  ## and past a `module.` prefix (`@include m.name`); empty when none.
  var p = first - 1
  if p >= 0 and buf[p] == '.':
    dec p
    while p >= 0 and buf[p] in NameChars:
      dec p
  while p >= 0 and buf[p] in BlankChars:
    dec p
  let last = p
  while p >= 0 and buf[p] in NameChars:
    dec p
  if p >= 0 and buf[p] == '@' and last > p:
    result = buf.lowerSlice(p + 1, last + 1)

func followsUrlParen(buf: cstring, pos: int): bool =
  ## `pos` is the first non-blank after `url(`.
  let paren = buf.prevNonBlank(pos)
  paren >= 3 and buf[paren] == '(' and buf.lowerSlice(paren - 3, paren) == "url" and
    (paren == 3 or buf[paren - 4] notin NameChars)

func startsUrlBody(buf: cstring, pos: int, scss: bool): bool =
  ## `pos` starts the unquoted argument of `url(`, which is a string up to `)`.
  ## SCSS evaluates a call there, as `url(map-get($m, a))`.
  if buf[pos] in {'"', '\'', ')'} + eolChars or (scss and buf[pos] == '$') or
      buf.opensInterpolation(pos, scss):
    return false
  if scss and buf.nameStartsAt(pos) and buf[buf.scanName(pos)] == '(':
    return false
  buf.followsUrlParen(pos)

func scanUrlBody(buf: cstring, pos: int, scss: bool): int =
  ## Up to the `)` closing the argument, or an SCSS `#{` in it.
  result = pos
  while buf[result] notin {')'} + eolChars and not buf.opensInterpolation(result, scss):
    inc result, (if buf.isEscapeAt(result): 2 else: 1)

func scanNested(
    buf: cstring, pos: int, outer: char, scss: bool, continued: var bool
): int =
  ## Past the end of the string (`outer` its quote) or the SCSS `#{...}`
  ## (`outer` is `{`) whose body starts at `pos`, past the strings and
  ## interpolations nested in it; at the line end when it does not close
  ## there. `continued` when a `\` there carries the outer string over. A loop
  ## with its own stack, so deep nesting cannot overflow the call stack.
  continued = false
  var inner: seq[char] # Quotes and `{` opened inside, innermost last
  result = pos
  while buf[result] notin eolChars:
    let top =
      if inner.len > 0:
        inner[^1]
      else:
        outer
    if top == '{':
      case buf[result]
      of '}':
        if inner.len == 0:
          return result + 1
        inner.setLen(inner.len - 1)
      of '"', '\'':
        inner.add buf[result]
      else:
        discard
      inc result
    elif buf[result] == top:
      if inner.len == 0:
        return result + 1
      inner.setLen(inner.len - 1)
      inc result
    elif buf[result] == '\\' and buf[result + 1] in {'\n', '\r'}:
      continued = inner.len == 0
      return result + 1
    elif buf.opensInterpolation(result, scss):
      inner.add '{'
      inc result, 2
    else:
      inc result, (if buf.isEscapeAt(result): 2 else: 1)

func skipInterpolation(buf: cstring, pos: int, scss: bool): int =
  ## Past the `}` closing the `#{` at `pos`, past strings in it; at the line
  ## end when it does not close there.
  var continued: bool
  buf.scanNested(pos + 2, '{', scss, continued)

func skipUrlBody(buf: cstring, pos: int, scss: bool): int =
  ## Up to the `)` closing an unquoted `url(` argument, past SCSS `#{...}`.
  result = buf.scanUrlBody(pos, scss)
  while buf.opensInterpolation(result, scss):
    result = buf.scanUrlBody(buf.skipInterpolation(result, scss), scss)

func scanStringBody(
    buf: cstring, pos: int, quote: char, scss: bool, continued: var bool
): int =
  ## Past the closing `quote` from `pos`, or at the line end when the string
  ## does not close there; `continued` when a `\` there carries it over. An
  ## SCSS `#{...}` inside may hold the quote.
  buf.scanNested(pos, quote, scss, continued)

func scanString(buf: cstring, pos: int, scss: bool): int =
  ## Past the string opening at `pos`, or at its line end when it does not
  ## close there.
  var continued: bool
  buf.scanStringBody(pos + 1, buf[pos], scss, continued)

func closedCommentEnd(buf: cstring, pos: int): int =
  ## Past the comment opening at `pos` when its line closes it, or -1.
  var p = pos + 2
  while not (buf[p] == '*' and buf[p + 1] == '/'):
    if buf[p] in eolChars:
      return -1
    inc p
  p + 2

func skipTrivia(buf: cstring, pos: int, scss: bool): tuple[pos: int, blank: bool] =
  ## Past the blanks and the comments the line closes from `pos`: the first
  ## code on the line, or -1 at its end, an SCSS `//` or a comment left open;
  ## `blank` when a blank was crossed. A comment alone is no blank.
  var p = pos
  while true:
    if buf[p] in BlankChars:
      result.blank = true
      inc p
    elif buf[p] == '/' and buf[p + 1] == '*':
      p = buf.closedCommentEnd(p)
      if p < 0:
        return (-1, result.blank)
    elif buf[p] in eolChars or (scss and buf[p] == '/' and buf[p + 1] == '/'):
      return (-1, result.blank)
    else:
      return (p, result.blank)

func lastCodeChar(buf: cstring, pos: int, scss: bool): int =
  ## Index of the last non-blank char on the line of `pos`, from `pos`, outside
  ## comments; `pos` when none.
  result = pos
  var p = pos
  while buf[p] notin eolChars:
    if buf[p] == '/' and buf[p + 1] == '*':
      p = buf.closedCommentEnd(p)
      if p < 0:
        return
    elif scss and buf[p] == '/' and buf[p + 1] == '/':
      return
    elif buf[p] in {'"', '\''}:
      p = buf.scanString(p, scss)
      result = p - 1
    else:
      if buf[p] notin BlankChars:
        result = p
      inc p

proc lexString(g: var GeneralTokenizer, pos: int, quote: char, scss: bool): int =
  ## A string's text from `pos`, left open in `gtStringLit` when a `\` at the
  ## line end continues it.
  g.kind = gtStringLit
  var continued: bool
  result = g.buf.scanStringBody(pos, quote, scss, continued)
  if continued:
    g.state = gtStringLit
    g.lang.css.stringQuote = quote
  else:
    g.state = gtNone
    g.lang.css.stringQuote = '\0'

proc scanBlockComment(g: var GeneralTokenizer, pos: int): int =
  ## Past the `*/` closing the comment, or at the end of input with the
  ## comment left open.
  result = pos
  while true:
    case g.buf[result]
    of '\0':
      g.state = gtLongComment
      return
    of '*':
      if g.buf[result + 1] == '/':
        g.state = gtNone
        return result + 2
    else:
      discard
    inc result

func numberStartsAt(buf: cstring, pos: int, signed: bool): bool =
  ## A number starts at `pos`. A sign right after a name or `)` is an
  ## operator instead.
  var p = pos
  if signed and buf[p] in {'+', '-'}:
    if pos > 0 and buf[pos - 1] in SignBlockers:
      return false
    inc p
  buf[p] in DecChars or (buf[p] == '.' and buf[p + 1] in DecChars)

proc scanNumber(g: var GeneralTokenizer, pos: int): int =
  ## A number with its sign, fraction, exponent and unit (`1.5em`, `50%`).
  ## `e` is an exponent only before a digit, so `1em` keeps its unit.
  result = pos
  g.kind = gtDecNumber
  if g.buf[result] in {'+', '-'}:
    inc result
  while g.buf[result] in DecChars:
    inc result
  if g.buf[result] == '.' and g.buf[result + 1] in DecChars:
    g.kind = gtFloatNumber
    inc result
    while g.buf[result] in DecChars:
      inc result
  if g.buf[result] in {'e', 'E'}:
    let sign = ord(g.buf[result + 1] in {'+', '-'})
    if g.buf[result + 1 + sign] in DecChars:
      g.kind = gtFloatNumber
      inc result, 1 + sign
      while g.buf[result] in DecChars:
        inc result
  if g.buf[result] == '%':
    inc result
  else:
    while g.buf[result] in Letters:
      inc result

proc endStatement(g: var GeneralTokenizer) =
  ## Back to the start of a statement, dropping what an unclosed bracket or
  ## interpolation left.
  g.lang.css.part = cpStatement
  g.lang.css.head = chNone
  g.lang.css.parenDepth = 0
  g.lang.css.nameKind = gtEof
  g.lang.css.inAttribute = false
  g.lang.css.inInterpolation = false
  g.lang.css.inUrl = false

func skipToTerminator(buf: cstring, pos: int, scss: bool): int =
  ## The first `{`, `;` or `}` from `pos` on its line, past strings, comments
  ## and interpolations; -1 when the line has none.
  var p = pos
  while true:
    case buf[p]
    of '\0', '\n', '\r':
      return -1
    of '{', ';', '}':
      return p
    of '"', '\'':
      p = buf.scanString(p, scss)
    of '/':
      if buf[p + 1] == '*':
        p = buf.closedCommentEnd(p)
        if p < 0:
          return -1
      elif scss and buf[p + 1] == '/':
        return -1
      else:
        inc p
    of '#':
      if buf.opensInterpolation(p, scss):
        p = buf.skipInterpolation(p, scss)
      else:
        inc p
    of '(':
      # The bare argument of `url(` holds no comment or terminator.
      inc p
      var arg = p
      while buf[arg] in BlankChars:
        inc arg
      if buf.startsUrlBody(arg, scss) or
          (buf.opensInterpolation(arg, scss) and buf.followsUrlParen(arg)):
        p = buf.skipUrlBody(arg, scss)
    else:
      inc p, (if buf.isEscapeAt(p): 2 else: 1)

func nextCode(buf: cstring, pos: int, scss: bool): int =
  ## The first code from `pos` on its line, past blanks and the comments the
  ## line closes; -1 when the line has none left.
  buf.skipTrivia(pos, scss).pos

func codeAfterColon(buf: cstring, colon: int, dash, scss: bool): int =
  ## The code after the `:` at `colon` after a name of a statement in a
  ## block, read as a selector's pseudo-class; -1 when the `:` begins a
  ## declaration only: a blank or the line end after it, or a name starting
  ## with `-`. A comment is no blank (`a:/**/hover` is `a:hover`).
  # No tag starts with `-`: a prefixed or custom property.
  if dash:
    return -1
  let after = buf.skipTrivia(colon + 1, scss)
  if after.blank: -1 else: after.pos

func shapeAfterName(buf: cstring, pos: int, dash, scss: bool): CssHead =
  ## How a statement in a block begins, given its name up to `pos`; `dash`
  ## when the name starts with `-`. `name:` and a value other than a known
  ## pseudo-class reads as a declaration (`color:red`, not `a:hover`).
  var p = buf.nextCode(pos, scss)
  if p < 0:
    return if dash: chDashName else: chName
  if buf[p] != ':':
    return chRule
  p = buf.codeAfterColon(p, dash, scss)
  if p < 0:
    return chSpacedDeclaration
  if buf[p] == ':' or not buf.nameStartsAt(p):
    return if buf[p] == ':': chRuleWithColon else: chDeclaration
  let name = buf.lowerSlice(p, buf.scanName(p))
  for prefix in VendorPrefixes:
    if name.startsWith(prefix):
      # `:-moz-focusring` is a selector, `transition:-webkit-transform` not.
      let rest = name[prefix.len .. ^1]
      return
        if rest in PseudoNames or rest in VendorPseudoNames:
          chRuleWithColon
        else:
          chDeclaration
  if name in PseudoNames:
    return chRuleWithColon
  # `input:default,` goes on with a selector list, `font-family:Arial,` with a
  # value.
  if name in ValuePseudoNames and buf[buf.lastCodeChar(p, scss)] == ',':
    chRuleWithColon
  else:
    chDeclaration

func headStart(buf: cstring, pos: int): int =
  ## Where the name of the statement starting at `pos` starts.
  # The IE `*property` hack.
  if buf[pos] == '*' and buf.nameStartsAt(pos + 1):
    pos + 1
  else:
    pos

func headNameEnd(buf: cstring, start: int, scss: bool): int =
  ## The end of the name a statement in a block begins with at `start`; -1
  ## when it begins with no name.
  if not (buf.nameStartsAt(start) or buf.opensInterpolation(start, scss)):
    return -1
  result = start
  while true:
    if buf.opensInterpolation(result, scss):
      result = buf.skipInterpolation(result, scss)
    elif buf.continuesName(result, scss):
      result = buf.scanName(result)
    else:
      break

func headShape(buf: cstring, pos: int, scss: bool): CssHead =
  ## How the statement starting at `pos` in a block begins.
  let
    start = buf.headStart(pos)
    nameEnd = buf.headNameEnd(start, scss)
  if nameEnd < 0:
    chRule
  else:
    buf.shapeAfterName(nameEnd, buf[start] == '-', scss)

func startsSpacedDeclaration(buf: cstring, pos: int, scss: bool): bool =
  ## Whether the statement starting at `pos` in a block begins as
  ## `chSpacedDeclaration`, without reading its value.
  let
    start = buf.headStart(pos)
    nameEnd = buf.headNameEnd(start, scss)
  if nameEnd < 0:
    return false
  let colon = buf.nextCode(nameEnd, scss)
  colon >= 0 and buf[colon] == ':' and
    buf.codeAfterColon(colon, buf[start] == '-', scss) < 0

func isRule(head: CssHead, terminator: char, scss: bool): bool =
  ## Whether a statement in a block that began as `head` is a rule on a line
  ## whose first `{`, `;` or `}` is `terminator` (`'\0'` for none): one of
  ## them tells, and without one the start is a guess.
  case terminator
  of '{':
    # An SCSS nested property, as `font: {` or `margin: auto {`.
    not (scss and head == chSpacedDeclaration)
  of ';', '}':
    false
  else:
    head in {chRuleWithColon, chRule, chName}

proc startStatement(g: var GeneralTokenizer, pos: int, scss: bool) =
  ## Decides what the statement starting at `pos` is. At the top level it is
  ## a rule; in a block, nested rules and declarations mix.
  if scss and g.buf[pos] == '$':
    g.lang.css.part = cpProperty
  elif g.lang.css.blockDepth == 0:
    g.lang.css.part = cpSelector
  else:
    # The head is kept for the statement's later lines, so a line with a
    # terminator, which ends the statement, skips reading it: on a minified
    # line that would cost a scan per rule.
    let terminator = g.buf.skipToTerminator(pos, scss)
    let isRule =
      if terminator >= 0:
        g.lang.css.head = chNone
        g.buf[terminator] == '{' and
          not (scss and g.buf.startsSpacedDeclaration(pos, scss))
      else:
        g.lang.css.head = g.buf.headShape(pos, scss)
        g.lang.css.head.isRule('\0', scss)
    g.lang.css.part = if isRule: cpSelector else: cpProperty

proc redecideLine(g: var GeneralTokenizer, pos: int, scss: bool) =
  ## At the first code of a line going on with a statement in a block: the
  ## line reads by how the statement began and the line's own first `{`,
  ## `;` or `}`, so a guess on a line without one colors only such lines.
  let before = g.lang.css.head
  if before in {chName, chDashName}:
    # The head cut after its name goes on here, as if on one line.
    g.lang.css.head = g.buf.shapeAfterName(pos, before == chDashName, scss)
  let
    head = g.lang.css.head
    terminator = g.buf.skipToTerminator(pos, scss)
  if head.isRule((if terminator < 0: '\0' else: g.buf[terminator]), scss):
    g.lang.css.part = cpSelector
  else:
    # The `:` of `name:` is behind when a line before ended past it.
    g.lang.css.part =
      if before in {chSpacedDeclaration, chDeclaration, chRuleWithColon}:
        cpValue
      else:
        cpProperty
    g.lang.css.inAttribute = false

func enclosingPseudo(buf: cstring, pos: int): string =
  ## The name, lowercased, of the pseudo-class whose parentheses hold `pos`
  ## on its line; empty when none.
  var
    p = pos - 1
    depth = 0
  while p >= 0 and buf[p] notin {'\n', '\r'}:
    case buf[p]
    of ')':
      inc depth
    of '(':
      if depth == 0:
        var first = p - 1
        while first >= 0 and buf[first] in NameChars:
          dec first
        if first >= 0 and buf[first] == ':':
          return buf.lowerSlice(first + 1, p)
        return
      dec depth
    else:
      discard
    dec p

func inNthArgument(buf: cstring, pos: int): bool =
  ## `pos` is inside the parentheses of an `:nth-*` pseudo-class on its line.
  buf.enclosingPseudo(pos).startsWith("nth-")

func scanAnPlusBN(buf: cstring, pos: int): int =
  ## Past the `n` or `-n` of an An+B formula at `pos`, or `pos` when none.
  var p = pos
  if buf[p] == '-':
    inc p
  if buf[p] notin {'n', 'N'}:
    return pos
  inc p
  if buf[p] in NameChars - {'-'} or buf.isEscapeAt(p) or
      (buf[p] == '-' and buf[p + 1] notin DecChars):
    return pos
  p

func pseudoArgumentKind(buf: cstring, first, last: int): TokenClass =
  ## The class of the name `buf[first ..< last]` in a selector's parentheses:
  ## a tag unless a pseudo-class takes a keyword there, as `:lang(en)` does.
  let pseudo = buf.enclosingPseudo(first)
  if pseudo in PseudoKeywordArgs:
    gtIdentifier
  elif pseudo.startsWith("nth-") and buf.lowerSlice(first, last) in ["even", "odd"]:
    gtBuiltin
  else:
    gtKeyword

proc lexSelector(g: var GeneralTokenizer, pos: int, scss: bool): int =
  let buf = g.buf
  var isName = true
  result = pos
  case buf[pos]
  of '.', '%', ':':
    # A class, an SCSS placeholder, or a pseudo-class or -element.
    let prefix = buf[pos]
    inc result
    if prefix == ':' and buf[result] == ':':
      inc result
    if prefix == '%' and not scss:
      g.kind = gtOperator
      isName = false
    elif buf.nameStartsAt(result) or buf.opensInterpolation(result, scss):
      g.kind =
        case prefix
        of '.': gtTypeName
        of '%': gtTypeName
        else: gtBuiltin
      result = buf.scanName(result)
    elif prefix == '.' and buf[result] in DecChars:
      result = g.scanNumber(pos)
      isName = false
    else:
      g.kind = if prefix == '%': gtOperator else: gtPunctuation
      isName = false
  of '#':
    inc result
    if buf[result] in NameChars or buf.isEscapeAt(result):
      g.kind = gtSpecialVar
      result = buf.scanName(result)
    else:
      g.kind = gtNone
      isName = false
  of '&':
    g.kind = gtSpecialVar
    result = buf.scanName(pos + 1)
  of '!':
    # `@extend .a !optional`.
    inc result
    while buf[result] in BlankChars:
      inc result
    if buf.nameStartsAt(result):
      g.kind = gtKeyword
      result = buf.scanName(result)
    else:
      g.kind = gtNone
      result = pos + 1
    isName = false
  of '[':
    g.kind = gtPunctuation
    g.lang.css.inAttribute = true
    inc result
    isName = false
  of ']':
    g.kind = gtPunctuation
    g.lang.css.inAttribute = false
    inc result
    isName = false
  of SelectorOperators:
    g.kind = gtOperator
    inc result
    if buf[result] == '=':
      inc result
    isName = false
  else:
    if g.lang.css.nameKind != gtEof and buf.continuesName(pos, scss):
      # The rest of a name an interpolation cut.
      g.kind = g.lang.css.nameKind
      result = buf.scanName(pos)
    elif g.lang.css.parenDepth > 0 and buf.scanAnPlusBN(pos) > pos and
        buf.inNthArgument(pos):
      # `-n` in `:nth-child(-n+3)`, as `2n` is.
      g.kind = gtDecNumber
      result = buf.scanAnPlusBN(pos)
      isName = false
    elif buf.nameStartsAt(pos):
      result = buf.scanName(pos)
      g.kind =
        if not g.lang.css.inAttribute:
          if g.lang.css.parenDepth > 0:
            buf.pseudoArgumentKind(pos, result)
          else:
            gtKeyword
        else:
          let before = buf.prevNonBlank(pos)
          if before < 0:
            gtIdentifier
          elif buf[before] in {'[', '|'}:
            gtKey
          elif buf[before] == '=':
            gtStringLit
          else:
            gtIdentifier
    elif buf.numberStartsAt(pos, signed = false):
      result = g.scanNumber(pos)
      isName = false
    elif buf[pos] == '-' and g.lang.css.parenDepth > 0 and buf.inNthArgument(pos):
      # The `-` of `2n-1`, as `+` is.
      g.kind = gtOperator
      inc result
      isName = false
    else:
      g.kind = gtNone
      inc result
      isName = false
  g.lang.css.nameKind =
    if isName and buf.opensInterpolation(result, scss): g.kind else: gtEof

proc lexProperty(g: var GeneralTokenizer, pos: int, scss: bool): int =
  let buf = g.buf
  result = pos + 1
  if scss and buf[pos] == '$' and buf.nameStartsAt(pos + 1):
    g.kind = gtSpecialVar
    result = buf.scanName(pos + 1)
  elif buf[pos] in NameChars or buf.isEscapeAt(pos):
    g.kind = gtKey
    result = buf.scanName(pos)
  elif buf[pos] == ':':
    g.kind = gtPunctuation
    g.lang.css.part = cpValue
  elif buf[pos] == '*':
    # The IE `*property` hack.
    g.kind = gtOperator
  else:
    g.kind = gtNone

proc valueNameKind(
    g: GeneralTokenizer, first, last: int, scss, prelude: bool
): TokenClass =
  ## The class of the name `buf[first ..< last]` in a value or a prelude.
  let buf = g.buf
  if buf[last] == '(':
    return gtFunctionName
  if scss and buf[last] == '.' and buf.nameStartsAt(last + 1):
    # A module, as `math` in `math.div(...)`.
    return gtIdentifier
  if prelude and scss and buf.atKeywordBefore(first) in ScssFunctionAtKeywords:
    return gtFunctionName
  if g.lang.css.parenDepth > 0:
    # A media feature, or a key of an SCSS map or keyword argument.
    var after = last
    while buf[after] in BlankChars:
      inc after
    if buf[after] == ':' or (prelude and buf[after] in {'<', '>', '='}):
      return gtKey
  if buf[first] == '-' and buf[first + 1] == '-':
    return gtSpecialVar
  let name = buf.lowerSlice(first, last)
  if prelude and (name in CssPreludeKeywords or (scss and name in ScssPreludeKeywords)):
    gtKeyword
  elif name in ValueKeywords:
    gtBuiltin
  elif scss and name in ScssLiterals:
    gtBoolean
  else:
    gtIdentifier

proc lexValue(g: var GeneralTokenizer, pos: int, scss, prelude: bool): int =
  ## A declaration's value, an at-rule's prelude (`prelude`) or the inside of
  ## an SCSS interpolation.
  let buf = g.buf
  result = pos + 1
  if buf.numberStartsAt(pos, signed = true):
    return g.scanNumber(pos)
  if buf.nameStartsAt(pos):
    result = buf.scanName(pos)
    g.kind = g.valueNameKind(pos, result, scss, prelude)
    return
  case buf[pos]
  of '$':
    if scss and buf.nameStartsAt(pos + 1):
      g.kind = gtSpecialVar
      result = buf.scanName(pos + 1)
    else:
      g.kind = gtOperator
  of '#':
    if buf[result] in NameChars:
      g.kind = gtHexNumber
      result = buf.scanName(result)
    else:
      g.kind = gtNone
  of '.':
    # `@extend .name`, but not the `.` of `@include module.name`.
    if prelude and buf.nameStartsAt(result) and
        not (pos > 0 and buf[pos - 1] in NameChars and (scss or buf.inLayerNames(pos))):
      g.kind = gtTypeName
      result = buf.scanName(result)
    else:
      g.kind = gtPunctuation
  of '%':
    if prelude and scss and buf.nameStartsAt(result):
      g.kind = gtTypeName
      result = buf.scanName(result)
    else:
      g.kind = gtOperator
  of '&':
    g.kind = gtSpecialVar
    result = buf.scanName(result)
  of ':':
    # `@page :first`, `@extend a:hover`.
    if buf[result] == ':':
      inc result
    if prelude and g.lang.css.parenDepth == 0 and buf.nameStartsAt(result):
      g.kind = gtBuiltin
      result = buf.scanName(result)
    else:
      g.kind = gtPunctuation
  of '!':
    if buf[result] == '=':
      g.kind = gtOperator
      inc result
    else:
      var name = result
      while buf[name] in BlankChars:
        inc name
      if buf.nameStartsAt(name):
        # `!important`, `!default`, `!global`, `!optional`.
        g.kind = gtKeyword
        result = buf.scanName(name)
      else:
        g.kind = gtOperator
  of ValueOperators:
    g.kind = gtOperator
    if buf[result] == '=':
      inc result
  of '[', ']':
    g.kind = gtPunctuation
  else:
    g.kind = gtNone

proc cssLikeNextToken*(g: var GeneralTokenizer, scss: bool) =
  ## Tokenizer for CSS, and for SCSS when `scss` is true.
  var pos = g.pos
  g.start = pos
  let buf = g.buf
  if g.state == gtLongComment:
    if buf[pos] == '\0':
      g.kind = gtEof
    else:
      g.kind = gtLongComment
      pos = g.scanBlockComment(pos)
      if g.state == gtNone:
        g.lang.css.lineRestarted = not buf.restOfLineBlank(pos)
  elif g.state == gtStringLit:
    case buf[pos]
    of '\0':
      g.kind = gtEof
    of '\n', '\r':
      if pos > 0 and buf[pos - 1] == '\\':
        # The line break a `\` escapes, inside the string.
        g.kind = gtStringLit
      else:
        # An empty line: the string ended with the break before it.
        g.kind = gtWhitespace
        g.state = gtNone
        g.lang.css.stringQuote = '\0'
      inc pos, (if buf[pos] == '\r' and buf[pos + 1] == '\n': 2 else: 1)
    else:
      pos = g.lexString(pos, g.lang.css.stringQuote, scss)
      if g.state == gtNone:
        g.lang.css.lineRestarted = not buf.restOfLineBlank(pos)
  else:
    # At the start of a line: nothing but blanks before `pos` on the line, or
    # a comment or string from a line before. Not judged by the line break,
    # which Markdown takes in a code block.
    let lineStart =
      not g.lang.css.inInterpolation and
      (buf.prevNonBlank(pos) < 0 or g.lang.css.lineRestarted)
    if lineStart:
      # A bare `url(` argument and a name end with their line. An
      # interpolation goes on over lines up to its `}`; an unclosed one ends
      # with the statement.
      g.lang.css.inUrl = false
      g.lang.css.nameKind = gtEof
    if buf[pos] notin BlankChars + eolChars:
      if lineStart and g.lang.css.head != chNone and
          g.lang.css.part in {cpSelector, cpProperty, cpValue}:
        g.redecideLine(pos, scss)
      g.lang.css.lineRestarted = false
    let
      c = buf[pos]
      css = g.lang.css
    if c == '\0':
      g.kind = gtEof
    elif c in BlankChars + {'\n', '\r'}:
      g.kind = gtWhitespace
      while buf[pos] in BlankChars + {'\n', '\r'}:
        inc pos
    elif (
      css.inUrl and not css.inInterpolation and buf[pos] notin {')'} + eolChars and
      not buf.opensInterpolation(pos, scss)
    ) or (
      (css.inInterpolation or css.part in {cpValue, cpAtRule}) and
      buf.startsUrlBody(pos, scss)
    ):
      # Before the comments: `url(//host/a.png)` holds no SCSS comment.
      g.kind = gtStringLit
      pos = buf.scanUrlBody(pos, scss)
      if not css.inInterpolation:
        g.lang.css.inUrl = buf.opensInterpolation(pos, scss)
    elif c == '/' and buf[pos + 1] == '*':
      g.kind = gtLongComment
      pos = g.scanBlockComment(pos + 2)
      if g.state == gtNone:
        for i in g.start ..< pos:
          if buf[i] in eolChars:
            g.lang.css.lineRestarted = not buf.restOfLineBlank(pos)
            break
    elif scss and c == '/' and buf[pos + 1] == '/':
      g.kind = gtComment
      while buf[pos] notin eolChars:
        inc pos
    elif buf.opensInterpolation(pos, scss):
      g.kind = gtOperator
      if css.part == cpStatement and not css.inInterpolation:
        # `#{&}--primary:hover {`: decided from the start of the statement.
        g.startStatement(pos, scss)
      if not css.inInterpolation and css.part in {cpValue, cpAtRule} and
          buf.followsUrlParen(pos):
        # `url(#{$cdn}/a.png)`: the rest after it is still the argument.
        g.lang.css.inUrl = true
      g.lang.css.inInterpolation = true
      inc pos, 2
    elif c == '}' and css.inInterpolation:
      g.kind = gtOperator
      g.lang.css.inInterpolation = false
      inc pos
      if not buf.continuesName(pos, scss):
        g.lang.css.nameKind = gtEof
      elif css.nameKind == gtEof and css.part == cpSelector:
        # `#{&}__b`: a suffix, as in `&__b`.
        g.lang.css.nameKind = gtSpecialVar
    elif c in {'{', '}', ';'}:
      g.kind = gtPunctuation
      inc pos
      if c == '{':
        inc g.lang.css.blockDepth
      elif c == '}' and css.blockDepth > 0:
        dec g.lang.css.blockDepth
      g.endStatement
    elif c == '@' and buf.nameStartsAt(pos + 1):
      g.kind = gtKeyword
      pos = buf.scanName(pos + 1)
      g.endStatement
      g.lang.css.part = cpAtRule
      if scss and buf.lowerSlice(g.start + 1, pos) in ScssSelectorAtKeywords:
        var arg = pos
        while buf[arg] in BlankChars:
          inc arg
        if buf[arg] != '(':
          # Not `@at-root (without: media)`.
          g.lang.css.part = cpSelector
    elif c in {'"', '\''}:
      pos = g.lexString(pos + 1, c, scss)
    elif c in {'(', ')', ','}:
      g.kind = gtPunctuation
      inc pos
      if c == '(':
        inc g.lang.css.parenDepth
      elif c == ')' and css.parenDepth > 0:
        dec g.lang.css.parenDepth
      if c == ')' and not css.inInterpolation:
        g.lang.css.inUrl = false
    elif css.inInterpolation:
      pos = g.lexValue(pos, scss, prelude = false)
    else:
      if css.part == cpStatement:
        g.startStatement(pos, scss)
      case g.lang.css.part
      of cpStatement, cpSelector:
        pos = g.lexSelector(pos, scss)
      of cpProperty:
        pos = g.lexProperty(pos, scss)
      of cpValue:
        pos = g.lexValue(pos, scss, prelude = false)
      of cpAtRule:
        pos = g.lexValue(pos, scss, prelude = true)

  g.length = pos - g.pos
  if g.kind != gtEof and g.length <= 0:
    assert false, "cssLikeNextToken: produced an empty token"
  g.pos = pos

proc cssNextToken*(g: var GeneralTokenizer) =
  cssLikeNextToken(g, scss = false)

proc scssNextToken*(g: var GeneralTokenizer) =
  cssLikeNextToken(g, scss = true)
