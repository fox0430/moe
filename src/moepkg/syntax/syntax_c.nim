#=====================================================
#Nim -- a Compiler for Nim. https://nim-lang.org/
#
#Copyright (C) 2006-2022 Andreas Rumpf. All rights reserved.
#
#Permission is hereby granted, free of charge, to any person obtaining a copy
#of this software and associated documentation files (the "Software"), to deal
#in the Software without restriction, including without limitation the rights
#to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
#copies of the Software, and to permit persons to whom the Software is
#furnished to do so, subject to the following conditions:
#
#The above copyright notice and this permission notice shall be included in
#all copies or substantial portions of the Software.
#
#THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
#IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
#FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
#AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
#LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
#OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
#THE SOFTWARE.
#
#[ MIT license: http://www.opensource.org/licenses/mit-license.php ]#
#
#
#            Nim's Runtime Library
#        (c) Copyright 2012 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

import flags, tokenizer

const cKeywords* = [
  "_Bool", "_Complex", "_Imaginary", "auto", "break", "case", "char", "const",
  "continue", "default", "do", "double", "else", "enum", "extern", "float", "for",
  "goto", "if", "inline", "int", "long", "register", "restrict", "return", "short",
  "signed", "sizeof", "static", "struct", "switch", "typedef", "union", "unsigned",
  "void", "volatile", "while",
]

const
  RawStringPrefixes = ["R", "LR", "uR", "UR", "u8R"]
  MaxRawDelimiterLen = 16

proc rawStringBody(g: var GeneralTokenizer, position: int): int =
  ## Scan a C++ raw string's text from `position` to past its `)delim"`, or
  ## past the end of the line, where it goes on.
  result = position
  let delimiter = g.lang.clike.rawDelimiter
  while g.buf[result] != '\0':
    if g.buf[result] == '\n':
      inc(result)
      g.state = gtLongStringLit
      return
    if g.buf[result] == ')':
      var matched = 0
      while matched < delimiter.len and g.buf[result + 1 + matched] == delimiter[
          matched
      ]
      :
        inc(matched)
      if matched == delimiter.len and g.buf[result + 1 + matched] == '"':
        result += matched + 2
        g.state = gtNone
        g.lang.clike.rawDelimiter = ""
        return
    inc(result)
  g.state = gtLongStringLit

proc rawStringOpen(g: GeneralTokenizer, position: int): int =
  ## Where the text of a C++ raw string whose `"` is at `position` starts, past
  ## its `(`; -1 when no valid delimiter follows.
  var d = position + 1
  while d - position - 1 <= MaxRawDelimiterLen:
    case g.buf[d]
    of '(':
      return d + 1
    of ')', '\\', ' ', '\t' .. '\r', '\0':
      return -1
    else:
      inc(d)
  -1

proc quotesAt(g: GeneralTokenizer, position: int): int =
  while g.buf[position + result] == '"':
    inc(result)

proc quotedOpen(g: GeneralTokenizer, position: int, flags: TokenizerFlags): int =
  ## How many `"` close the string over lines whose first `"` is at `position`:
  ## a Java text block, or a C# verbatim or raw string. 0 for any other.
  let quotes = g.quotesAt(position)
  if hasTextBlocks in flags and quotes == 3:
    # Only blanks may follow on its line.
    var p = position + quotes
    while g.buf[p] in {' ', '\t', '\r'}:
      inc(p)
    if g.buf[p] in {'\n', '\0'}:
      return quotes
  elif hasVerbatimStrings in flags:
    var p = position - 1
    while p >= 0 and g.buf[p] == '$':
      dec(p)
    if p >= 0 and g.buf[p] == '@':
      return 1
    if quotes >= 3:
      return quotes

proc dollarsBefore(g: GeneralTokenizer, position: int): int =
  ## How many `$` the prefix of the string whose first `"` is at `position` has.
  var p = position - 1
  while p >= 0 and g.buf[p] in {'$', '@'}:
    if g.buf[p] == '$':
      inc(result)
    dec(p)

proc holeEnd(
  g: GeneralTokenizer, position, closing: int, flags: TokenizerFlags, nesting: int
): int

proc pastBraces(
    g: GeneralTokenizer,
    position, quotes, dollars: int,
    flags: TokenizerFlags,
    nesting = 0,
): int =
  ## Past the `{`s at `position` in the text of a string, and past the hole
  ## they open. One that does not close on the line is read as text, or in a
  ## string inside a hole gives -1: reading it again at each level would take
  ## too long.
  result = position
  while g.buf[result] == '{':
    inc(result)
  let
    run = result - position
    isRaw = quotes >= 3
    # In any but a raw string, each pair is one `{` of the text.
    opens = dollars > 0 and (if isRaw: run >= dollars else: run mod 2 == 1)
  if opens:
    let past = g.holeEnd(result, if isRaw: dollars else: 1, flags, nesting)
    if past >= 0 or nesting > 0:
      result = past

proc nestedStringEnd(
    g: GeneralTokenizer, position: int, flags: TokenizerFlags, nesting: int
): int =
  ## Past the string in a hole whose first `"` is at `position`; -1 when it does
  ## not end on the line.
  let
    closing = g.quotedOpen(position, flags)
    dollars = g.dollarsBefore(position)
  result = position + max(1, closing)
  while true:
    case g.buf[result]
    of '\0', '\n':
      return -1
    of '\\':
      inc(result)
      if closing == 0 and g.buf[result] notin {'\0', '\n'}:
        inc(result)
    of '"':
      let quotes = g.quotesAt(result)
      if closing == 0:
        return result + 1
      result += quotes
      if quotes >= closing and (closing > 1 or quotes mod 2 == 1):
        return
    of '{':
      result = g.pastBraces(result, closing, dollars, flags, nesting)
      if result < 0:
        return
    else:
      inc(result)

proc holeEnd(
    g: GeneralTokenizer, position, closing: int, flags: TokenizerFlags, nesting: int
): int =
  ## Past the `closing` `}`s that end the hole whose code starts at `position`;
  ## -1 when they are not on the line.
  const MaxNesting = 32
  if nesting >= MaxNesting:
    return -1
  var depth = 0
  result = position
  while true:
    case g.buf[result]
    of '\0', '\n':
      return -1
    of '{':
      inc(depth)
      inc(result)
    of '}':
      if depth == 0:
        for i in 1 ..< closing:
          if g.buf[result + i] != '}':
            return -1
        return result + closing
      dec(depth)
      inc(result)
    of '"':
      result = g.nestedStringEnd(result, flags, nesting + 1)
      if result < 0:
        return
    of '\'':
      # A character, which may be a quote or a brace.
      if g.buf[result + 1] == '\\' and g.buf[result + 2] notin {'\0', '\n'}:
        result += 3
        if g.buf[result] == '\'':
          inc(result)
      elif g.buf[result + 1] notin {'\0', '\n'} and g.buf[result + 2] == '\'':
        result += 3
      else:
        inc(result)
    else:
      inc(result)

proc interpolatedBody(
    g: var GeneralTokenizer, position: int, flags: TokenizerFlags
): int =
  ## `scanStringBody` for a C# `$"` string.
  result = position
  while true:
    case g.buf[result]
    of '\0', '\r', '\n':
      break
    of '\\':
      g.state = g.kind
      break
    of '"':
      inc(result)
      break
    of '{':
      result = g.pastBraces(result, 0, g.lang.clike.dollars, flags)
    else:
      inc(result)

proc quotedBody(g: var GeneralTokenizer, position: int, flags: TokenizerFlags): int =
  ## Scan the text of a string `quotedOpen` found from `position` to past the
  ## `"`s that close it, or past the end of the line, where it goes on.
  result = position
  let closing = g.lang.clike.quotes
  while true:
    case g.buf[result]
    of '\0':
      break
    of '\n':
      inc(result)
      break
    of '\\':
      inc(result)
      if hasTextBlocks in flags and g.buf[result] notin {'\0', '\n'}:
        inc(result)
    of '"':
      let quotes = g.quotesAt(result)
      if closing == 1 and quotes mod 2 == 0:
        # Each pair is one `"` of the text.
        result += quotes
      elif quotes < closing:
        result += quotes
      else:
        result += (if hasTextBlocks in flags: closing else: quotes)
        g.state = gtNone
        g.lang.clike.quotes = 0
        return
    of '{':
      result = g.pastBraces(result, closing, g.lang.clike.dollars, flags)
    else:
      inc(result)
  g.state = gtLongStringLit

proc endsOperand(g: GeneralTokenizer, position: int): bool =
  ## Whether the text before `position` on its line ends in an operand that no
  ## type arguments follow: a call, an index or a literal.
  const wordChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '$', '\x80' .. '\xFF'}
  var p = position - 1
  while p >= 0 and g.buf[p] in {' ', '\t'}:
    dec(p)
  if p < 0:
    return false
  if g.buf[p] in {')', ']', '"', '\''}:
    return true
  if g.buf[p] notin wordChars:
    return false
  while p > 0 and g.buf[p - 1] in wordChars:
    dec(p)
  g.buf[p] in {'0' .. '9'}

proc startsOperand(g: GeneralTokenizer, position: int): bool =
  ## Whether the text from `position` on its line starts an operand that does not
  ## follow type arguments: a literal or a prefix operator.
  var p = position
  while g.buf[p] in {' ', '\t'}:
    inc(p)
  g.buf[p] in {'0' .. '9', '"', '\'', '-', '+', '!', '~'} or
    (g.buf[p] == '.' and g.buf[p + 1] in {'0' .. '9'})

proc opensGenerics(g: GeneralTokenizer, position: int): bool =
  ## Whether the `<` at `position` opens type arguments or parameters that close
  ## on the same line. A blank after the `<` makes it a comparison.
  const
    MaxLen = 1000
    MaxDepth = 63
    identStart = {'A' .. 'Z', 'a' .. 'z', '_', '$', '\x80' .. '\xFF'}
    identChars = identStart + {'0' .. '9'}
    expressionWords = ["false", "instanceof", "new", "null", "switch", "this", "true"]
  if g.buf[position + 1] notin identStart + {'?', '@', '>'} or g.endsOperand(position):
    return false
  var
    depth = 1
    p = position + 1
    bounded: set[0 .. MaxDepth] # Depths whose current argument has a bound.
    argumentStart = true # Only annotations since the last `<` or `,`.
    afterWildcard = false
    inAnnotation = false # Past an `@`, or a `.` of the annotation's name.
    annotationName = false # Past a part of the annotation's name.
  while p - position <= MaxLen:
    let c = g.buf[p]
    if c in {' ', '\t'}:
      inc(p)
      continue
    if c in identStart:
      var word = ""
      while g.buf[p] in identChars:
        word.add g.buf[p]
        inc(p)
      if word in expressionWords or (word == "super" and not afterWildcard):
        return false
      annotationName = inAnnotation
      if not inAnnotation:
        argumentStart = false
      if word == "extends":
        bounded.incl depth
      inAnnotation = false
      afterWildcard = false
      continue
    case c
    of '<':
      # `<<` is a shift.
      if depth == MaxDepth or g.buf[p + 1] == '<':
        return false
      inc(depth)
      bounded.excl depth
      argumentStart = true
    of '>':
      dec(depth)
      if depth == 0:
        # An operator: `a<b>>1`, `a<b, c>=d`
        return g.buf[p + 1] notin {'>', '='} and not g.startsOperand(p + 1)
      argumentStart = false
    of ',':
      bounded.excl depth
      argumentStart = true
    of '&':
      # One joins bounds, two are the logical operator.
      if depth notin bounded or g.buf[p + 1] == '&':
        return false
    of '?':
      if not argumentStart:
        return false
    of '[':
      inc(p)
      while g.buf[p] in {' ', '\t'}:
        inc(p)
      if g.buf[p] != ']':
        return false
    of '.', '@':
      discard
    else:
      return false
    if c == '?':
      argumentStart = false
    afterWildcard = c == '?'
    inAnnotation = c == '@' or (c == '.' and annotationName)
    annotationName = false
    inc(p)

proc clikeNextToken*(
    g: var GeneralTokenizer,
    keywords: openArray[string],
    flags: TokenizerFlags,
    booleans: openArray[string] = [],
    builtinTypes: openArray[string] = [],
) =
  ## The word lists must be sorted: they are searched with `isKeyword`.
  const
    hexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
    symChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '\x80' .. '\xFF'}
  var pos = g.pos
  g.start = g.pos
  if g.state == gtLongStringLit and hasRawStrings notin flags and
      (g.lang.clike.quotes == 0 or flags * {hasTextBlocks, hasVerbatimStrings} == {}):
    # Not a state this lexer leaves, as one carried over from another language.
    g.state = gtNone
  if g.state == gtStringLit and g.buf[pos] notin {'\0', '\r', '\n'}:
    # A backslash at the end of the previous line continued the string here.
    g.kind = gtStringLit
    while true:
      case g.buf[pos]
      of '\\':
        g.kind = gtEscapeSequence
        inc(pos)
        case g.buf[pos]
        of 'x', 'X':
          inc(pos)
          if g.buf[pos] in hexChars:
            inc(pos)
          if g.buf[pos] in hexChars:
            inc(pos)
        of '0' .. '9':
          while g.buf[pos] in {'0' .. '9'}:
            inc(pos)
        of '\0':
          g.state = gtNone
        else:
          inc(pos)
        break
      of '\0', '\r', '\n':
        g.state = gtNone
        break
      of '\"':
        inc(pos)
        g.state = gtNone
        break
      of '{':
        pos = g.pastBraces(pos, 0, g.lang.clike.dollars, flags)
      else:
        inc(pos)
  elif g.state == gtLongStringLit:
    # Inside a C++ raw string, a Java text block, or a C# verbatim or raw one.
    if g.buf[pos] == '\0':
      g.kind = gtEof
    else:
      g.kind = gtLongStringLit
      pos =
        if hasRawStrings in flags:
          g.rawStringBody(pos)
        else:
          g.quotedBody(pos, flags)
  elif g.state in {gtLongComment, gtDocLongComment}:
    if g.buf[pos] == '\0':
      g.kind = gtEof
    else:
      g.kind = g.state
    var nested = 0
    while g.kind != gtEof:
      case g.buf[pos]
      of '*':
        inc(pos)
        if g.buf[pos] == '/':
          inc(pos)
          if nested == 0:
            g.state = gtNone
            break
      of '/':
        inc(pos)
        if g.buf[pos] == '*':
          inc(pos)
          if hasNestedComments in flags:
            inc(nested)
      of '\0':
        break
      else:
        inc(pos)
  else:
    # A `gtStringLit` resume state that reached here means the string's
    # line-continuation was broken by an (empty) line with no preceding
    # backslash. Drop the stale state so it does not leak into the next line,
    # then tokenize the terminator normally (EOF / whitespace) — this also
    # avoids emitting a zero-length string token that would trip the
    # empty-token assertion below.
    if g.state == gtStringLit:
      g.state = gtNone
    case g.buf[pos]
    of ' ', '\t' .. '\r':
      g.kind = gtWhitespace
      while g.buf[pos] in {' ', '\t' .. '\r'}:
        inc(pos)
    of '/':
      inc(pos)
      if g.buf[pos] == '/':
        if g.buf[pos + 1] == '/' and hasTripleSlashDocComments in flags:
          g.kind = gtDocComment
        else:
          g.kind = gtComment
        while not (g.buf[pos] in {'\0', '\n', '\r'}):
          inc(pos)
      elif g.buf[pos] == '*':
        g.kind = gtLongComment
        var nested = 0
        inc(pos)
        # Detect doc comment: /** but not /**/
        if g.buf[pos] == '*' and g.buf[pos + 1] != '/':
          g.kind = gtDocLongComment
        while true:
          case g.buf[pos]
          of '*':
            inc(pos)
            if g.buf[pos] == '/':
              inc(pos)
              if nested == 0:
                break
          of '/':
            inc(pos)
            if g.buf[pos] == '*':
              inc(pos)
              if hasNestedComments in flags:
                inc(nested)
          of '\0':
            g.state = g.kind
            break
          else:
            inc(pos)
      else:
        g.kind = gtOperator
        while g.buf[pos] in opChars:
          inc(pos)
    of '#':
      inc(pos)
      if hasPreprocessor in flags:
        g.kind = gtPreprocessor
        while g.buf[pos] in {' ', '\t'}:
          inc(pos)
        while g.buf[pos] in symChars:
          inc(pos)
      else:
        g.kind = gtOperator
    of 'a' .. 'z', 'A' .. 'Z', '_', '\x80' .. '\xFF':
      var id = ""
      while g.buf[pos] in symChars:
        add(id, g.buf[pos])
        inc(pos)
      let rawText =
        if hasRawStrings in flags and g.buf[pos] == '"' and id in RawStringPrefixes:
          g.rawStringOpen(pos)
        else:
          -1
      if rawText >= 0:
        g.kind = gtStringLit
        g.lang.clike.rawDelimiter = ""
        for i in pos + 1 ..< rawText - 1:
          g.lang.clike.rawDelimiter.add g.buf[i]
        pos = g.rawStringBody(rawText)
      elif isKeyword(keywords, id) >= 0:
        g.kind = gtKeyword
      elif isKeyword(booleans, id) >= 0:
        g.kind = gtBoolean
      elif isKeyword(builtinTypes, id) >= 0:
        g.kind = gtBuiltinType
      else:
        g.kind = gtIdentifier
    of '0' .. '9':
      pos = g.scanRadixNumber(pos)
      while g.buf[pos] in {'A' .. 'Z', 'a' .. 'z'}:
        inc(pos)
    of '\'':
      # A char literal never spans lines. Stop at the line boundary so the
      # line-by-line incremental tokenizer and the full reparse (which sees the
      # buffer as one '\n'-joined string) agree on where the token ends.
      inc(pos)
      g.kind = gtCharLit
      while true:
        case g.buf[pos]
        of '\0', '\r', '\n':
          break
        of '\'':
          inc(pos)
          break
        of '\\':
          inc(pos)
          g.skipEscapedChar(pos)
        else:
          inc(pos)
    of '\"':
      g.kind = gtStringLit
      let quotes = g.quotedOpen(pos, flags)
      if hasVerbatimStrings in flags:
        g.lang.clike.dollars = g.dollarsBefore(pos)
      if quotes > 0:
        g.lang.clike.quotes = quotes
        pos = g.quotedBody(pos + quotes, flags)
      elif g.lang.clike.dollars > 0:
        pos = g.interpolatedBody(pos + 1, flags)
      else:
        pos = g.scanStringBody(pos + 1, '\"')
    of '(', ')', '[', ']', '{', '}', ',', ';', '.':
      inc(pos)
      g.kind = gtPunctuation
    of ':':
      inc(pos)
      if g.buf[pos] == ':':
        inc(pos)
        g.kind = gtOperator
      else:
        g.kind = gtPunctuation
    of '\0':
      g.kind = gtEof
    else:
      if g.genericDepth > 0 and g.buf[pos] in {'<', '>'}:
        inc(g.genericDepth, if g.buf[pos] == '<': 1 else: -1)
        g.kind = gtPunctuation
        inc(pos)
      elif g.buf[pos] == '<' and hasGenerics in flags and g.opensGenerics(pos):
        g.genericDepth = 1
        g.kind = gtPunctuation
        inc(pos)
      elif g.genericDepth > 0 and g.buf[pos] in opChars:
        # One at a time, so that `?>` does not take the `>`.
        g.kind = gtOperator
        inc(pos)
      elif g.buf[pos] in opChars:
        g.kind = gtOperator
        while g.buf[pos] in opChars:
          inc(pos)
      else:
        inc(pos)
        g.kind = gtNone
  if g.state notin {gtStringLit, gtLongStringLit}:
    g.lang.clike.dollars = 0
  g.length = pos - g.pos
  if g.kind != gtEof and g.length <= 0:
    assert false, "clikeNextToken: produced an empty token"
  g.pos = pos

proc cNextToken*(g: var GeneralTokenizer) =
  clikeNextToken(g, cKeywords, {hasPreprocessor}, ["false", "true"])
