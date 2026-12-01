#=====================================================
#Nim -- a Compiler for Nim. https://nim-lang.org/
#
#Copyright (C) 2006-2020 Andreas Rumpf. All rights reserved.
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

## Shared tokenizer for JavaScript and TypeScript. The two languages differ only
## in a handful of lexing rules, so they are tokenized by a single
## `jsLikeNextToken` selected with a `tsMode` flag. `syntax_javascript` and
## `syntax_typescript` are thin wrappers over this module.

import std/algorithm

import tokenizer, syntax_html

const
  jsBooleans* = ["false", "null", "true", "undefined"]

  jsBuiltins* = [
    "Array", "ArrayBuffer", "Attr", "BigInt64Array", "BigUint64Array", "Boolean",
    "Buffer", "CDATASection", "CharacterData", "Collator", "Comment", "DOMException",
    "DOMImplementation", "DOMSTRING_SIZE_ERR", "DataView", "Date", "DateTimeFormat",
    "Document", "DocumentFragment", "DocumentType", "Element", "Entity",
    "EntityReference", "Error", "Float32Array", "Float64Array", "Function",
    "HIERARCHY_REQUEST_ERR", "INDEX_SIZE_ERR", "INUSE_ATTRIBUTE_ERR",
    "INVALID_ACCESS_ERR", "INVALID_CHARACTER_ERR", "INVALID_MODIFICATION_ERR",
    "INVALID_STATE_ERR", "Int16Array", "Int32Array", "Int8Array", "Intl", "Iterator",
    "JSON", "Map", "Math", "NAMESPACE_ERR", "NOT_FOUND_ERR", "NOT_SUPPORTED_ERR",
    "NO_DATA_ALLOWED_ERR", "NO_MODIFICATION_ALLOWED_ERR", "NamedNodeMap", "Node",
    "NodeList", "Notation", "Number", "NumberFormat", "Object", "ParallelArray",
    "ProcessingInstruction", "Promise", "PromiseProxy", "Reflect", "RegExp",
    "SYNTAX_ERR", "Set", "String", "Symbol", "Text", "Uint16Array", "Uint32Array",
    "Uint8Array", "Uint8ClampedArray", "WRONG_DOCUMENT_ERR", "WeakMap", "WeakSet",
    "WebAssembly",
  ]

  jsKeywords* = [
    "abstract", "arguments", "as", "assert", "async", "await", "boolean", "break",
    "byte", "case", "catch", "char", "class", "console", "const", "constructor",
    "continue", "decodeURI", "decodeURIComponent", "default", "delete", "do",
    "document", "double", "else", "encodeURI", "encodeURIComponent", "enum", "eval",
    "except", "export", "fetch", "final", "finally", "float", "for", "from", "function",
    "global", "globalThis", "goto", "if", "implements", "import", "in", "instanceof",
    "int", "interface", "is", "isFinite", "isNaN", "let", "long", "native", "new",
    "onblur", "onclick", "oncontextmenu", "ondblclick", "onfocus", "onkeydown",
    "onkeypress", "onkeyup", "onmousedown", "onmousemove", "onmouseout", "onmouseover",
    "onmouseup", "onresize", "or", "package", "parseFloat", "parseInt", "pass",
    "private", "protected", "public", "require", "return", "short", "static", "switch",
    "synchronized", "throw", "throws", "transient", "try", "typeof", "uneval", "var",
    "void", "volatile", "while", "window", "yield",
  ]

  tsKeywords* = [
    "abstract", "accessor", "any", "arguments", "as", "assert", "asserts", "async",
    "await", "bigint", "boolean", "break", "byte", "case", "catch", "char", "class",
    "console", "const", "constructor", "continue", "declare", "decodeURI",
    "decodeURIComponent", "default", "delete", "do", "document", "double", "else",
    "encodeURI", "encodeURIComponent", "enum", "eval", "except", "export", "extends",
    "fetch", "final", "finally", "float", "for", "from", "function", "global",
    "globalThis", "goto", "if", "implements", "import", "in", "infer", "instanceof",
    "int", "interface", "is", "isFinite", "isNaN", "keyof", "let", "long", "module",
    "namespace", "native", "never", "new", "number", "onblur", "onclick",
    "oncontextmenu", "ondblclick", "onfocus", "onkeydown", "onkeypress", "onkeyup",
    "onmousedown", "onmousemove", "onmouseout", "onmouseover", "onmouseup", "onresize",
    "or", "out", "override", "package", "parseFloat", "parseInt", "pass", "private",
    "protected", "public", "readonly", "require", "return", "satisfies", "short",
    "static", "string", "switch", "symbol", "synchronized", "throw", "throws",
    "transient", "try", "type", "typeof", "uneval", "unique", "unknown", "using", "var",
    "void", "volatile", "while", "window", "yield",
  ]

proc jsLikeGetKeyword*(id: string, tsMode: bool): TokenClass =
  if binarySearch(jsBooleans, id) > -1:
    return gtBoolean
  if binarySearch(jsBuiltins, id) > -1:
    return gtBuiltin
  let isKeyword =
    if tsMode:
      binarySearch(tsKeywords, id) > -1
    else:
      binarySearch(jsKeywords, id) > -1
  if isKeyword:
    return gtKeyword
  return gtIdentifier

# Template literal depth and brace depth are tracked in GeneralTokenizer.

const
  # Keywords after which `{` opens an object rather than statements.
  jsExpressionKeywords = [
    "as", "await", "case", "const", "default", "delete", "export", "extends", "import",
    "in", "instanceof", "let", "new", "of", "return", "satisfies", "throw", "typeof",
    "var", "yield",
  ]
  # Words that can come before a member name in a class or a type literal.
  jsModifiers = [
    "abstract", "accessor", "async", "declare", "get", "override", "private",
    "protected", "public", "readonly", "set", "static",
  ]
  jsBraceKinds = {'b', 'o', 'c', 's', 'e'}
  # What an operator run goes on with: not `/`, which starts a regular
  # expression in `!/a/` and `=/a/`, nor `:`, which ends a ternary in `i++: j`.
  jsRunChars = opChars - {'/', ':'}
  # Keywords after which `/` starts a regular expression.
  jsRegExpKeywords = [
    "await", "case", "delete", "do", "else", "in", "instanceof", "new", "of", "return",
    "throw", "typeof", "void", "yield",
  ]
  # Keywords that start a statement, so end a `class` or `switch` head that
  # never got its `{`.
  jsStatementKeywords = [
    "break", "const", "continue", "do", "else", "export", "for", "function", "if",
    "import", "let", "return", "throw", "try", "var", "while",
  ]

proc top(s: JsLikeState): char =
  ## The innermost open bracket; statements at the top level.
  if s.braces.len > 0:
    s.braces[^1]
  else:
    'b'

proc popWhile(s: var JsLikeState, kinds: set[char]) =
  while s.braces.len > 0 and s.braces[^1] in kinds:
    s.braces.setLen(s.braces.len - 1)

proc clearNextBrace(s: var JsLikeState) =
  s.nextBrace = '\0'
  s.nextBraceAt = 0

proc clearCaseLabel(s: var JsLikeState) =
  s.inCaseLabel = false
  s.caseLabelAt = 0

proc closeBracket(s: var JsLikeState, kinds: set[char]): char {.discardable.} =
  ## Close the innermost bracket of `kinds`, with any ternary and (for a
  ## brace) any bracket left open inside it. Returns the bracket closed, or
  ## '\0'.
  if kinds * jsBraceKinds == {}:
    s.popWhile({'?'})
  else:
    s.popWhile({'?', '(', '['})
  if s.braces.len > 0 and s.braces[^1] in kinds:
    result = s.braces[^1]
    s.braces.setLen(s.braces.len - 1)
  if s.inCaseLabel and s.braces.len < s.caseLabelAt:
    # The label never got its `:`.
    s.clearCaseLabel

proc inLabelHead(s: JsLikeState): bool =
  ## Between `case` or `default` and its `:`, at the label's own depth.
  s.inCaseLabel and s.braces.len == s.caseLabelAt

proc atStatementStart(s: JsLikeState): bool =
  s.prev in {jpStart, jpSemicolon, jpCloseBrace, jpLabelColon} or
    (s.prev == jpOpenBrace and s.top in {'b', 's'})

proc atMemberStart(s: JsLikeState): bool =
  ## Whether a name here starts a member of an object, a class or a type
  ## literal, so is a key or a method name rather than a keyword.
  s.top in {'o', 'c'} and (
    s.prev in {jpOpenBrace, jpComma, jpSemicolon, jpCloseBrace} or
    (s.prev in {jpKeyword, jpValue} and binarySearch(jsModifiers, s.prevWord) > -1)
  )

proc atKey(s: JsLikeState): bool =
  ## Whether a keyword followed by `:` here is a key: a member, a parameter,
  ## an index signature or tuple label, or a declared variable with a type.
  s.top in {'o', 'c'} or s.prev in {jpOpenParen, jpComma, jpOpenBracket} or
    (s.prev == jpKeyword and s.prevWord in ["const", "let", "var"]) or (
    s.top == '(' and (
      # After `...`, a decorator or a modifier such as `private`.
      s.prev in {jpOperator, jpCloseParen} or binarySearch(jsModifiers, s.prevWord) > -1
    )
  )

proc openBraceKind(s: var JsLikeState): char =
  ## What a `{` opens, from the token before it.
  if s.nextBrace != '\0' and s.braces.len == s.nextBraceAt and (
    s.prev in {jpValue, jpCloseParen, jpCloseBracket, jpCloseAngle} or
    (s.prev == jpKeyword and s.prevWord == "class")
  ):
    # The body of `class A<T> extends B {` or `switch (x) {`.
    result = s.nextBrace
    s.clearNextBrace
    return
  case s.prev
  of jpJsxBrace:
    'e'
  of jpOpenParen, jpOpenBracket, jpComma, jpColon, jpQuestion, jpOperator:
    'o'
  of jpOpenBrace:
    # `{{` is a block in a block, but an object in an expression.
    if s.top == 'e': 'o' else: 'b'
  of jpKeyword:
    # `return {` and `const {` open objects; `else {`, `static {` and a
    # TypeScript `): void {` open statements.
    if binarySearch(jsExpressionKeywords, s.prevWord) > -1: 'o' else: 'b'
  else:
    'b'

proc noteKeyword(s: var JsLikeState, id: string) =
  if binarySearch(jsStatementKeywords, id) > -1 and s.braces.len <= s.nextBraceAt:
    # A statement at the head's depth: the head never got its `{`.
    s.clearNextBrace
  if s.atMemberStart:
    # A member named `class` or `switch`, not a head.
    discard
  elif id in ["class", "enum", "interface"]:
    s.nextBrace = 'c'
    s.nextBraceAt = s.braces.len
  elif id == "switch":
    s.nextBrace = 's'
    s.nextBraceAt = s.braces.len
  elif id in ["case", "default"] and s.top == 's':
    s.inCaseLabel = true
    s.caseLabelAt = s.braces.len
  s.prev = jpKeyword
  s.prevWord = id

proc notePunctuation(s: var JsLikeState, c: char) =
  case c
  of '(':
    s.prev = jpOpenParen
    s.braces.add '('
  of ')':
    s.prev = jpCloseParen
    s.closeBracket({'('})
  of '[':
    s.prev = jpOpenBracket
    s.braces.add '['
  of ']':
    s.prev = jpCloseBracket
    s.closeBracket({'['})
  of ',':
    s.prev = jpComma
    s.popWhile({'?'})
  of ';':
    s.prev = jpSemicolon
    s.popWhile({'?'})
    if s.braces.len <= s.nextBraceAt:
      s.clearNextBrace
  of ':':
    if s.top == '?':
      # The `:` of a ternary.
      s.braces.setLen(s.braces.len - 1)
      s.prev = jpColon
    elif s.inLabelHead:
      s.clearCaseLabel
      s.prev = jpLabelColon
    else:
      s.prev = jpColon
  of '.':
    s.prev = jpDot
  else:
    s.prev = jpOperator
  s.prevWord = ""

proc noteOperator(s: var JsLikeState, buf: cstring, start, len: int, tsMode: bool) =
  ## Record the operator `buf[start ..< start + len]`.
  var closesAngle = true
  for i in start ..< start + len:
    if buf[i] != '>':
      closesAngle = false
  # TypeScript's optional marker, as in `foo?()`, `a?: T` and `(a?, b)`:
  # right after a name and before the rest of the member or parameter.
  let isOptional =
    tsMode and len == 1 and start > 0 and
    buf[start - 1] in {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '$'} and
    buf[start + 1] in {'(', '<', ':', ',', ')', ';', '\n', '\r', '\0'}
  let afterValue = s.prev in {jpValue, jpCloseParen, jpCloseBracket}
  let isPostfix =
    afterValue and (
      (len == 1 and buf[start] == '!' and tsMode) or
      (len == 2 and buf[start] in {'+', '-'} and buf[start + 1] == buf[start])
    )
  s.prev =
    if isPostfix:
      # `i++` and TypeScript's non-null `x!` end a value.
      jpValue
    elif len == 2 and buf[start] == '=' and buf[start + 1] == '>':
      jpArrow
    elif len == 2 and buf[start] == '?' and buf[start + 1] == '.':
      jpDot
    elif buf[start] == '?' and (len == 1 or buf[start + 1] != '?') and not isOptional:
      # A ternary, also in a JavaScript run such as `?-`.
      s.braces.add '?'
      jpQuestion
    elif closesAngle:
      jpCloseAngle
    else:
      jpOperator
  s.prevWord = ""

proc startsValue(s: JsLikeState): bool =
  ## Whether a value can start here, so that `/` starts a regular expression
  ## rather than dividing.
  case s.prev
  of jpValue, jpCloseParen, jpCloseBracket, jpCloseAngle, jpDot:
    false
  of jpKeyword:
    binarySearch(jsRegExpKeywords, s.prevWord) > -1
  else:
    true

proc scanRegExp(g: GeneralTokenizer, pos: var int): bool =
  ## Scan the rest of a regular expression literal from `pos` (after the
  ## opening `/`) to after its flags, on this line. False, with `pos`
  ## unchanged, when the line ends first.
  var p = pos
  var inClass = false
  while true:
    case g.buf[p]
    of '\0', '\n', '\r':
      return false
    of '\\':
      if g.buf[p + 1] in {'\0', '\n', '\r'}:
        return false
      inc(p, 2)
    of '[':
      inClass = true
      inc(p)
    of ']':
      inClass = false
      inc(p)
    of '/':
      inc(p)
      if not inClass:
        break
    else:
      inc(p)
  while g.buf[p] in {'a' .. 'z', 'A' .. 'Z'}:
    inc(p)
  pos = p
  true

proc noteToken(g: var GeneralTokenizer, pos: int, tsMode: bool) =
  ## Record the token just lexed in `prev`. Names and braces record
  ## themselves; blanks and comments are not recorded.
  if g.kind in {gtWhitespace, gtComment, gtLongComment, gtDocLongComment, gtEof} or
      g.state in {gtLongComment, gtDocLongComment}:
    return
  let c = g.buf[g.start]
  if c in {'{', '}', 'a' .. 'z', 'A' .. 'Z', '_', '$', '\x80' .. '\xFF'}:
    discard
  elif g.kind == gtPunctuation:
    g.lang.jslike.notePunctuation(c)
  elif g.kind == gtOperator:
    g.lang.jslike.noteOperator(g.buf, g.start, pos - g.start, tsMode)
  else:
    g.lang.jslike.prev = jpValue
    g.lang.jslike.prevWord = ""

proc jsLikeDocBlockScan(g: var GeneralTokenizer, pos: var int) =
  ## Scan a `{...}` preprocessor block inside a doc comment, maintaining the
  ## nesting in `g.lang.jslike.docBlockDepth` (seeded by the caller). Stops
  ## at the matching `}` (consumed), at `*/` (not consumed), or at buffer end.
  while g.buf[pos] != '\0' and not (g.buf[pos] == '*' and g.buf[pos + 1] == '/'):
    if g.buf[pos] == '{':
      inc(g.lang.jslike.docBlockDepth)
    elif g.buf[pos] == '}':
      dec(g.lang.jslike.docBlockDepth)
      if g.lang.jslike.docBlockDepth == 0:
        inc(pos)
        break
    inc(pos)

proc jsLikeNextToken*(g: var GeneralTokenizer, tsMode: bool) =
  ## Shared JavaScript/TypeScript tokenizer. `tsMode` enables the
  ## TypeScript-only lexing rules: the TypeScript keyword set, generic `<T>`
  ## disambiguation, optional-property `?:` keys, and the `?`, `!` and `@`
  ## (decorator) operators.

  const
    hexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
    octChars = {'0' .. '7'}
    binChars = {'0' .. '1'}
    symChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '$', '\x80' .. '\xFF'}
  var pos = g.pos
  g.start = g.pos

  # On a truly fresh tokenization (pos == 0 with no carried context) all
  # state fields are already at their zero defaults via GeneralTokenizer's
  # default object initialization. On a resumed tokenization (incremental
  # re-highlight) the caller has restored these fields via
  # `restoreTokenizerState`; resetting them here would silently lose the
  # JSX / template-literal / brace-depth context and cause downstream
  # tokens to diverge from a fresh full reparse.

  # If we're in JSX/TSX mode, delegate to HTML tokenizer
  if g.lang.jslike.inJsxMode and g.state != gtLongStringLit:
    htmlNextToken(g)
    g.lang.jslike.prev = jpValue
    g.lang.jslike.prevWord = ""
    # Check if we should exit JSX mode
    if g.buf[g.pos] == '{' and g.buf[g.pos - 1] != '\\':
      # Entering JSX expression
      g.lang.jslike.inJsxMode = false
      g.lang.jslike.prev = jpJsxBrace
      return
    elif g.kind == gtOperator and g.buf[g.pos - 1] == '>':
      # Check if this is the end of a closing tag
      if g.lang.jslike.jsxTagDepth == 0:
        g.lang.jslike.inJsxMode = false
    return

  # Handle block comment continuation
  if g.state in {gtLongComment, gtDocLongComment}:
    if g.buf[pos] == '\0':
      g.kind = gtEof
      g.length = 0
      return
    if g.lang.jslike.commentDepth == 1 and g.lang.jslike.docBlockDepth > 0:
      # Resume a `{...}` preprocessor block opened in a previous chunk.
      g.kind = gtPreprocessor
      jsLikeDocBlockScan(g, pos)
      if g.buf[pos] != '\0' and g.buf[pos] == '*' and g.buf[pos + 1] == '/':
        # Defensive reset: the comment closes while the block is still open;
        # without it the next call would stop at the `*/` with a zero-length
        # token before reaching the comment-body loop.
        g.lang.jslike.docBlockDepth = 0
      g.length = pos - g.pos
      if g.length > 0:
        g.pos = pos
        return
      # The `*/` is at this chunk's start: fall through to the comment-body
      # loop, which closes the comment.
    g.kind = g.state
    while true:
      case g.buf[pos]
      of '*':
        inc(pos)
        if g.buf[pos] == '/':
          inc(pos)
          g.state = gtNone
          g.lang.jslike.commentDepth = 0
          g.lang.jslike.docBlockDepth = 0
          break
      of '@':
        if g.lang.jslike.commentDepth == 1 and g.buf[pos + 1] in {
          'A' .. 'Z', 'a' .. 'z'
        } and (pos == 0 or g.buf[pos - 1] in {' ', '\t', '\n', '\r', '*'}):
          if pos > g.start:
            break # Return text before tag
          else:
            g.kind = gtPreprocessor
            inc(pos)
            while g.buf[pos] in {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_'}:
              inc(pos)
            break
        else:
          inc(pos)
      of '{':
        if g.lang.jslike.commentDepth == 1 and pos > g.start:
          break
        elif g.lang.jslike.commentDepth == 1:
          g.kind = gtPreprocessor
          # Maintain the nesting in the persisted field (not a local) so
          # boundary captures inside the block carry the true depth for the
          # resume branch and the convergence check.
          g.lang.jslike.docBlockDepth = 0
          jsLikeDocBlockScan(g, pos)
          break
        else:
          inc(pos)
      of '\0':
        break
      else:
        inc(pos)
    g.length = pos - g.pos
    g.pos = pos
    return

  # Handle template literal state
  if g.state == gtLongStringLit:
    # We're inside a template literal. Mirror the block-comment EOF guard
    # above: when the buffer ends mid-string the loop below would set
    # `kind = gtLongStringLit` without advancing `pos`, producing a
    # zero-length token and tripping the safety assert. Return `gtEof`
    # directly so `state` stays parked for the next chunk.
    if g.buf[pos] == '\0':
      g.kind = gtEof
      g.length = 0
      return
    let startPos = pos
    while true:
      case g.buf[pos]
      of '\0':
        g.kind = gtLongStringLit
        # Keep state as gtLongStringLit for continuation on next line
        break
      of '\n':
        inc(pos)
        g.kind = gtLongStringLit
        # State stays gtLongStringLit; next line resumes the template literal.
        break
      of '`':
        # End of template literal
        inc(pos)
        g.kind = gtLongStringLit
        g.state = gtNone
        if g.lang.jslike.templateLiteralDepth > 0:
          dec(g.lang.jslike.templateLiteralDepth)
        break
      of '\\':
        inc(pos)
        if g.buf[pos] == '\0':
          g.kind = gtLongStringLit
          # Keep state as gtLongStringLit for continuation
          break
        inc(pos)
      of '$':
        if g.buf[pos + 1] == '{':
          # Found interpolation start
          if pos > g.start:
            # Return the string part before interpolation
            g.kind = gtLongStringLit
          else:
            # Return the ${ as operator
            inc(pos, 2)
            g.kind = gtOperator
            g.state = gtNone # Exit template literal state temporarily
            # Push 0 to track brace depth for this interpolation
            g.lang.jslike.braceDepthStack.add(0)
            g.lang.jslike.braces.add 'e'
            g.lang.jslike.prev = jpOperator
            g.lang.jslike.prevWord = ""
          break
        else:
          inc(pos)
      of '<':
        # Check if this looks like HTML in template literal
        if pos > startPos:
          # Return the string part before HTML
          g.kind = gtLongStringLit
          break
        else:
          # Try to parse as HTML tag
          let htmlStart = pos
          inc(pos)
          if g.buf[pos] in {'A' .. 'Z', 'a' .. 'z', '/', '!'}:
            # This looks like an HTML tag, use HTML tokenizer
            var htmlTokenizer = g
            htmlTokenizer.pos = htmlStart
            htmlTokenizer.start = htmlStart
            htmlNextToken(htmlTokenizer)
            # Copy the result
            g.kind = htmlTokenizer.kind
            g.pos = htmlTokenizer.pos
            g.length = htmlTokenizer.length
            return
          else:
            # Not HTML, treat as regular string content
            discard
      else:
        inc(pos)
    g.length = pos - g.pos
    if g.kind != gtEof and g.length <= 0:
      assert false, "jsLikeNextToken: produced an empty token"
    g.pos = pos
    return

  case g.buf[pos]
  of ' ', '\t' .. '\r':
    g.kind = gtWhitespace
    while g.buf[pos] in {' ', '\t' .. '\r'}:
      inc(pos)
  of '<':
    # JSX/TSX tag, or (TypeScript) a generic type. In TS a `<` preceded by an
    # identifier character starts a generic (e.g. `Array<T>`), not JSX.
    let prevIsIdentChar = pos > 0 and g.buf[pos - 1] in symChars
    if g.buf[pos + 1] in {'A' .. 'Z', 'a' .. 'z', '/', '!'} and
        not (tsMode and prevIsIdentChar):
      # This looks like JSX/TSX, switch to JSX mode
      g.lang.jslike.inJsxMode = true
      htmlNextToken(g)
      g.lang.jslike.prev = jpValue
      g.lang.jslike.prevWord = ""
      return
    else:
      # Generic type <T> (TS) or less-than operator
      g.kind = gtOperator
      if tsMode:
        inc(pos)
        while g.buf[pos] in jsRunChars and g.buf[pos] != '>':
          inc(pos)
      else:
        while g.buf[pos] in jsRunChars:
          inc(pos)
  of '/':
    inc(pos)
    if g.buf[pos] == '/':
      g.kind = gtComment
      while not (g.buf[pos] in {'\0', '\n', '\r'}):
        inc(pos)
    elif g.buf[pos] == '*':
      g.kind = gtLongComment
      inc(pos)
      # Detect a doc comment: /** but not /**/ (empty)
      if g.buf[pos] == '*' and g.buf[pos + 1] != '/':
        g.lang.jslike.commentDepth = 1 # Mark as a doc comment
        g.kind = gtDocLongComment
      else:
        g.lang.jslike.commentDepth = 0
      while true:
        case g.buf[pos]
        of '*':
          inc(pos)
          if g.buf[pos] == '/':
            inc(pos)
            g.lang.jslike.commentDepth = 0
            g.lang.jslike.docBlockDepth = 0
            break
        of '@':
          if g.lang.jslike.commentDepth == 1 and
              g.buf[pos + 1] in {'A' .. 'Z', 'a' .. 'z'}:
            if pos > g.start:
              g.state = gtDocLongComment
              break
            else:
              g.kind = gtPreprocessor
              g.state = gtDocLongComment
              inc(pos)
              while g.buf[pos] in {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_'}:
                inc(pos)
              break
          else:
            inc(pos)
        of '{':
          if g.lang.jslike.commentDepth == 1 and pos > g.start:
            g.state = gtDocLongComment
            break
          elif g.lang.jslike.commentDepth == 1:
            g.kind = gtPreprocessor
            g.state = gtDocLongComment
            # Maintain the nesting in the persisted field (not a local); see
            # the comment at the other `of '{'` branch above.
            g.lang.jslike.docBlockDepth = 0
            jsLikeDocBlockScan(g, pos)
            break
          else:
            inc(pos)
        of '\0':
          g.state =
            if g.lang.jslike.commentDepth == 1: gtDocLongComment else: gtLongComment
          break
        else:
          inc(pos)
    elif g.lang.jslike.startsValue and g.scanRegExp(pos):
      # A regular expression literal: where a value starts, not after one.
      g.kind = gtRegularExpression
    else:
      # Division operator, or the `/=` division-assignment operator.
      g.kind = gtOperator
      if g.buf[pos] == '=':
        inc(pos)
  of 'a' .. 'z', 'A' .. 'Z', '_', '$', '\x80' .. '\xFF':
    var id = ""
    while g.buf[pos] in symChars:
      add(id, g.buf[pos])
      inc(pos)

    # Check if this identifier is a key (followed by `:`, or in TS `?:`). The
    # lookahead must stay on the current line: scanning past `\n` would make
    # this line's color depend on later lines, which an incremental
    # re-highlight (resuming from per-line states) can never observe.
    var isKey = false
    var tempPos = pos
    # Skip spaces/tabs after identifier (same line only)
    while g.buf[tempPos] in {' ', '\t'}:
      inc(tempPos)
    # Check if next non-whitespace character is colon (or, in TS, `?:`)
    if g.buf[tempPos] == ':':
      isKey = true
    elif tsMode and g.buf[tempPos] == '?' and g.buf[tempPos + 1] == ':':
      isKey = true

    let s = addr g.lang.jslike
    let isCall = g.buf[pos] == '('
    let kwKind = jsLikeGetKeyword(id, tsMode)
    if s.prev == jpDot:
      # A property, never a keyword or a global.
      g.kind = if isCall: gtFunctionName else: gtIdentifier
    elif isKey and s[].top != '?' and not s[].inLabelHead and
        (kwKind == gtIdentifier or s[].atKey):
      # A key, a label or a parameter name; a keyword only where a key is
      # expected, as in `{ default: x }`.
      g.kind = gtKey
    elif isCall and s[].atMemberStart:
      # A method name, even when it is a keyword: `{ delete(k) {} }`.
      g.kind = gtFunctionName
    elif kwKind != gtIdentifier:
      g.kind = kwKind
    elif isCall:
      g.kind = gtFunctionName
    else:
      g.kind = gtIdentifier
    if g.kind == gtKey and kwKind == gtIdentifier and s[].atStatementStart and
        s[].top in {'b', 's'}:
      # A label: its `:` is followed by a statement, as a `case` label's is.
      s.inCaseLabel = true
      s.caseLabelAt = s.braces.len
    if g.kind == gtKeyword:
      s[].noteKeyword(id)
    else:
      s.prev = jpValue
      s.prevWord = if binarySearch(jsModifiers, id) > -1: id else: ""
  of '0':
    inc(pos)
    case g.buf[pos]
    of 'b', 'B':
      g.kind = gtBinNumber
      inc(pos)
      while g.buf[pos] in binChars:
        inc(pos)
      # Trailing letter (incl. a BigInt `n` suffix) is part of the number token
      if g.buf[pos] in {'A' .. 'Z', 'a' .. 'z'}:
        inc(pos)
    of 'x', 'X':
      g.kind = gtHexNumber
      inc(pos)
      while g.buf[pos] in hexChars:
        inc(pos)
      if g.buf[pos] in {'A' .. 'Z', 'a' .. 'z'}:
        inc(pos)
    of 'o', 'O':
      g.kind = gtOctNumber
      inc(pos)
      while g.buf[pos] in octChars:
        inc(pos)
      if g.buf[pos] in {'A' .. 'Z', 'a' .. 'z'}:
        inc(pos)
    of '0' .. '7':
      g.kind = gtOctNumber
      inc(pos)
      while g.buf[pos] in octChars:
        inc(pos)
      if g.buf[pos] in {'A' .. 'Z', 'a' .. 'z'}:
        inc(pos)
    else:
      pos = generalNumber(g, pos)
      if g.buf[pos] in {'A' .. 'Z', 'a' .. 'z'}:
        inc(pos)
  of '1' .. '9':
    pos = generalNumber(g, pos)
    if g.buf[pos] in {'A' .. 'Z', 'a' .. 'z'}:
      inc(pos)
  of '\"', '\'':
    let quote = g.buf[pos]
    inc(pos)

    # Check if this string is a key (for object literals with quotes).
    # The string token itself is line-bounded (see the scan loop below), so
    # the lookahead must also stop at the end of the line: scanning past
    # `\n` would make this line's color depend on later lines, which an
    # incremental re-highlight (resuming from per-line states) can never
    # observe.
    var isKey = false
    var tempPos = pos
    # Scan to the closing quote (same line only) to check for a colon
    while g.buf[tempPos] != '\0':
      case g.buf[tempPos]
      of '\r', '\n':
        break
      of '\"', '\'':
        if g.buf[tempPos] == quote:
          inc(tempPos)
          # Skip spaces/tabs after closing quote (same line only)
          while g.buf[tempPos] in {' ', '\t'}:
            inc(tempPos)
          # Check if next non-whitespace character is colon (or, in TS, `?:`)
          if g.buf[tempPos] == ':':
            isKey = true
          elif tsMode and g.buf[tempPos] == '?' and g.buf[tempPos + 1] == ':':
            isKey = true
          break
        else:
          inc(tempPos)
      of '\\':
        # `g.buf[tempPos]` is `\` here, so `tempPos + 1` is at most the NUL
        # terminator; stop at an escaped EOL or the NUL rather than stepping past it.
        if g.buf[tempPos + 1] in {'\r', '\n', '\0'}:
          break
        inc(tempPos, 2) # Skip escape sequence
      else:
        inc(tempPos)

    # Set kind based on whether this is a key or value
    if isKey and g.lang.jslike.top != '?' and not g.lang.jslike.inLabelHead:
      g.kind = gtKey
    else:
      g.kind = gtStringLit

    while true:
      case g.buf[pos]
      of '\0':
        break
      of '\r', '\n':
        # Treat both `"..."` and `'...'` as line-bounded so per-line state
        # captures don't see a multi-line token; an unterminated string just
        # ends at the newline and the next line tokenizes fresh.
        break
      of '\"', '\'':
        if g.buf[pos] == quote:
          inc(pos)
          break
        else:
          inc(pos)
      of '\\':
        if g.buf[pos + 1] in {'\r', '\n'}:
          # An escaped newline would continue the string onto the next line;
          # end the token at EOL instead (consuming the backslash) to keep
          # the line-bounded design above. The isKey lookahead makes the
          # matching choice and stops before an escaped newline.
          inc(pos)
          break
        inc(pos)
        if g.buf[pos] == '\0':
          break
        inc(pos)
      else:
        inc(pos)
  of '`':
    inc(pos)
    g.kind = gtLongStringLit
    g.state = gtLongStringLit
    inc(g.lang.jslike.templateLiteralDepth)
    # Only consume until first ${ or the next newline. Splitting at `\n`
    # keeps per-line state captures accurate so an incremental re-parse
    # from any line in the middle of the template literal sees the same
    # `state=gtLongStringLit` as a fresh full reparse would.
    while true:
      case g.buf[pos]
      of '\0':
        # Keep state for continuation
        break
      of '\n':
        inc(pos)
        # State stays gtLongStringLit; next line resumes the template literal.
        break
      of '`':
        inc(pos)
        g.state = gtNone
        if g.lang.jslike.templateLiteralDepth > 0:
          dec(g.lang.jslike.templateLiteralDepth)
        break
      of '\\':
        inc(pos)
        if g.buf[pos] == '\0':
          # Keep state for continuation
          break
        inc(pos)
      of '$':
        if g.buf[pos + 1] == '{':
          # Stop here, next token will be ${
          break
        else:
          inc(pos)
      else:
        inc(pos)
  of '(', ')', '[', ']', ':', ',', ';':
    inc(pos)
    g.kind = gtPunctuation
  of '.':
    inc(pos)
    if g.buf[pos] == '.' and g.buf[pos + 1] == '.':
      # Spread operator ...
      inc(pos, 2)
      g.kind = gtOperator
    else:
      g.kind = gtPunctuation
  of '?':
    if tsMode:
      inc(pos)
      if g.buf[pos] == '.':
        # Optional chaining
        inc(pos)
        g.kind = gtOperator
      elif g.buf[pos] == '?':
        # Nullish coalescing
        inc(pos)
        g.kind = gtOperator
      else:
        # Ternary or optional property
        g.kind = gtOperator
    else:
      # JavaScript: consume the maximal operator run (as the generic operator
      # branch below would).
      g.kind = gtOperator
      while g.buf[pos] in jsRunChars:
        inc(pos)
  of '!':
    if tsMode:
      inc(pos)
      if g.buf[pos] == '=':
        inc(pos)
        if g.buf[pos] == '=':
          inc(pos)
        g.kind = gtOperator
      else:
        # Non-null assertion or negation
        g.kind = gtOperator
    else:
      g.kind = gtOperator
      while g.buf[pos] in jsRunChars:
        inc(pos)
  of '{':
    inc(pos)
    if g.lang.jslike.braceDepthStack.len > 0:
      inc(g.lang.jslike.braceDepthStack[^1])
    g.kind = gtPunctuation
    g.lang.jslike.braces.add g.lang.jslike.openBraceKind
    g.lang.jslike.prev = jpOpenBrace
    g.lang.jslike.prevWord = ""
  of '}':
    inc(pos)
    g.lang.jslike.prev = jpCloseBrace
    g.lang.jslike.prevWord = ""
    if g.lang.jslike.braceDepthStack.len > 0 and g.lang.jslike.braceDepthStack[^1] == 0:
      # This closes a template interpolation
      discard g.lang.jslike.braceDepthStack.pop()
      g.lang.jslike.closeBracket({'e'})
      g.kind = gtOperator
      g.state = gtLongStringLit # Go back to template literal
      # The template literal as a whole is a value.
      g.lang.jslike.prev = jpValue
    else:
      if g.lang.jslike.braceDepthStack.len > 0:
        # This is a regular brace inside interpolation
        dec(g.lang.jslike.braceDepthStack[^1])
      if g.lang.jslike.closeBracket(jsBraceKinds) in {'o', 'e'}:
        # An object literal or a JSX expression container is a value.
        g.lang.jslike.prev = jpValue
      g.kind = gtPunctuation
      # Check if we should return to JSX mode after closing expression
      if g.lang.jslike.braceDepthStack.len == 0 and g.buf[pos] == '<':
        g.lang.jslike.inJsxMode = true
  of '@':
    if tsMode:
      # Decorator syntax
      inc(pos)
      if g.buf[pos] in {'A' .. 'Z', 'a' .. 'z', '_', '\x80' .. '\xFF'}:
        g.kind = gtPreprocessor
        while g.buf[pos] in symChars:
          inc(pos)
      else:
        g.kind = gtOperator
    else:
      g.kind = gtOperator
      while g.buf[pos] in jsRunChars:
        inc(pos)
  of '\0':
    g.kind = gtEof
  else:
    if g.buf[pos] in opChars:
      g.kind = gtOperator
      while g.buf[pos] in jsRunChars:
        inc(pos)
    elif g.buf[pos] == '>' and g.lang.jslike.inJsxMode:
      # Handle JSX closing tags
      htmlNextToken(g)
      g.lang.jslike.prev = jpValue
      g.lang.jslike.prevWord = ""
      return
    else:
      inc(pos)
      g.kind = gtNone
  g.noteToken(pos, tsMode)
  g.length = pos - g.pos
  if g.kind != gtEof and g.length <= 0:
    assert false, "jsLikeNextToken: produced an empty token"
  g.pos = pos
