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
## `jsLikeNextToken` selected with a `tsMode` flag, and JSX with a `jsx`
## flag. `syntax_javascript` and `syntax_typescript` are thin wrappers over
## this module.

import std/[algorithm, sequtils]

import tokenizer, syntax_css, syntax_html

const
  jsBooleans* = ["Infinity", "NaN", "false", "null", "true", "undefined"]

  # ECMAScript global functions, plus CommonJS `require`.
  jsBuiltins* = [
    "decodeURI", "decodeURIComponent", "encodeURI", "encodeURIComponent", "eval",
    "isFinite", "isNaN", "parseFloat", "parseInt", "require",
  ]

  # ECMAScript constructors and Node.js `Buffer`, most of which are also
  # TypeScript type names (`Proxy` is not, and `Buffer` only with
  # @types/node). `Symbol` and `BigInt` are called rather than constructed,
  # but are types too.
  jsBuiltinTypes* = [
    "AggregateError", "Array", "ArrayBuffer", "BigInt", "BigInt64Array",
    "BigUint64Array", "Boolean", "Buffer", "DataView", "Date", "Error", "EvalError",
    "FinalizationRegistry", "Float16Array", "Float32Array", "Float64Array", "Function",
    "Int16Array", "Int32Array", "Int8Array", "Iterator", "Map", "Number", "Object",
    "Promise", "Proxy", "RangeError", "ReferenceError", "RegExp", "Set",
    "SharedArrayBuffer", "String", "Symbol", "SyntaxError", "TypeError", "URIError",
    "Uint16Array", "Uint32Array", "Uint8Array", "Uint8ClampedArray", "WeakMap",
    "WeakRef", "WeakSet",
  ]

  # Implicit bindings, host (browser and Node.js) and module-scope globals,
  # and the namespace objects, which are never constructed. TypeScript's
  # `module` and `global` are keywords here; only the tokenizer tells their
  # value uses from declarations.
  jsSpecialVars* = [
    "Atomics", "Intl", "JSON", "Math", "Reflect", "arguments", "console", "document",
    "exports", "global", "globalThis", "module", "process", "super", "this", "window",
  ]

  # ECMAScript reserved words, strict-mode reserved words and
  # `as`/`async`/`from`, which are still matched without context.
  jsKeywords* = [
    "as", "async", "await", "break", "case", "catch", "class", "const", "continue",
    "debugger", "default", "delete", "do", "else", "enum", "export", "extends",
    "finally", "for", "from", "function", "if", "implements", "import", "in",
    "instanceof", "interface", "let", "new", "package", "private", "protected",
    "public", "return", "static", "switch", "throw", "try", "typeof", "var", "void",
    "while", "with", "yield",
  ]

  # JavaScript keywords plus TypeScript-only keywords.
  tsKeywords* = [
    "abstract", "accessor", "any", "as", "asserts", "async", "await", "bigint",
    "boolean", "break", "case", "catch", "class", "const", "continue", "debugger",
    "declare", "default", "delete", "do", "else", "enum", "export", "extends",
    "finally", "for", "from", "function", "global", "if", "implements", "import", "in",
    "infer", "instanceof", "interface", "is", "keyof", "let", "module", "namespace",
    "never", "new", "number", "object", "out", "override", "package", "private",
    "protected", "public", "readonly", "return", "satisfies", "static", "string",
    "switch", "symbol", "throw", "try", "type", "typeof", "unique", "unknown", "using",
    "var", "void", "while", "with", "yield",
  ]

type JsHolds* = enum ## What a `{` is around, for who asks more than colors.
  jhNone ## The token is no `{`.
  jhUnsure ## Nothing shows it, or it is an expression's.
  jhStatements
  jhItems
  jhMembers

proc jsLikeGetKeyword*(id: string, tsMode: bool): TokenClass =
  if binarySearch(jsBooleans, id) > -1:
    return gtBoolean
  if binarySearch(jsBuiltins, id) > -1:
    return gtBuiltin
  if binarySearch(jsBuiltinTypes, id) > -1:
    return gtBuiltinType
  let isKeyword =
    if tsMode:
      binarySearch(tsKeywords, id) > -1
    else:
      binarySearch(jsKeywords, id) > -1
  if isKeyword:
    return gtKeyword
  # After keywords so that TypeScript's `module` and `global` stay keywords.
  if binarySearch(jsSpecialVars, id) > -1:
    return gtSpecialVar
  return gtIdentifier

const
  # Tags whose template is CSS by themselves, as nvim-treesitter's and
  # Helix's injections take them (styled-components, Emotion, Lit).
  cssTagNames = ["createGlobalStyle", "css", "injectGlobal", "keyframes"]
  # Keywords that start a statement, which type arguments never hold. Not
  # `import`, as in `<import('./t').P>`. Type parameters do hold a `const`.
  typeArgsEndWords = [
    "break", "case", "class", "const", "continue", "debugger", "default", "do", "else",
    "enum", "export", "for", "function", "if", "interface", "let", "return", "switch",
    "throw", "try", "var", "while", "with",
  ]

const
  # Keywords after which `{` opens an object rather than statements.
  jsExpressionKeywords = [
    "as", "await", "case", "const", "default", "delete", "export", "extends", "import",
    "in", "instanceof", "let", "new", "of", "return", "satisfies", "throw", "typeof",
    "var", "with", "yield",
  ]
  # Words that can come before a member name in a class or a type literal.
  jsModifiers = [
    "abstract", "accessor", "async", "declare", "get", "override", "private",
    "protected", "public", "readonly", "set", "static",
  ]
  jsBraceKinds = {'b', 'o', 'y', 'c', 'u', 's', 'e', 'i'}
  # Braces holding statements: a block, the body of a `switch` and what
  # nothing shows.
  statementKinds = {'b', 's', 'i'}
  # Words that TypeScript's parser never takes as a name, so not as that of
  # a type alias. Names such as `number`, `async` and `type` are no reserved
  # words there.
  reservedWords = [
    "break", "case", "catch", "class", "const", "continue", "debugger", "default",
    "delete", "do", "else", "enum", "export", "extends", "false", "finally", "for",
    "function", "if", "import", "in", "instanceof", "new", "null", "return", "super",
    "switch", "this", "throw", "true", "try", "typeof", "var", "void", "while", "with",
  ]
  # Operators of more than one character, besides those that start with a `/`
  # or a `.`. A longer one comes before one that it starts with.
  jsOperators = [
    ">>>=", "===", "!==", "**=", "<<=", ">>=", ">>>", "&&=", "||=", "??=", "=>", "==",
    "!=", "<=", ">=", "<<", ">>", "**", "++", "--", "&&", "||", "??", "?.", "+=", "-=",
    "*=", "%=", "&=", "|=", "^=", "|>",
  ]
  # Keywords after which `/` starts a regular expression.
  jsRegExpKeywords = [
    "await", "case", "debugger", "default", "delete", "do", "else", "in", "instanceof",
    "new", "of", "return", "throw", "typeof", "void", "yield",
  ]
  # Keywords that start a statement, so end a `class` or `switch` head that
  # never got its `{`.
  jsStatementKeywords = [
    "break", "const", "continue", "debugger", "do", "else", "export", "for", "function",
    "if", "import", "let", "return", "throw", "try", "var", "while", "with",
  ]
  # All words that start a statement, also those with a head of their own.
  jsStatementStarts =
    @jsStatementKeywords & @["class", "enum", "interface", "switch", "type"]
  # What `braces` holds inside a type, also Flow's in JavaScript, where a `<`
  # never opens a JSX element.
  typeKinds = {'T', 'H', 'X', 'Q', 'A', 'a', 'P', 'G', 'K', 'y'}
  # Heads of declarations and statements waiting for their `{`.
  headKinds = {'C', 'E', 'S', 'F', 'R'}
  # What a parameter of a function type can start with, as TypeScript's
  # isUnambiguouslyStartOfFunctionType sees it, besides a name.
  paramStartChars = {'.', ')', '{', '['}
  # What can follow a parameter's name or pattern in a function type.
  paramGoesOnChars = {',', '?', ':', '=', ')'}
  # Types with no bracket around them, which end where nothing can go on them.
  typeMarkers = {'T', 'H', 'X', 'Q'}
  # Keywords after which a type still has to come.
  typeOperatorWords = [
    "abstract", "as", "asserts", "extends", "import", "infer", "is", "keyof", "new",
    "readonly", "satisfies", "typeof", "unique",
  ]
  # Keyword types, which take no type arguments: a `<` after one compares.
  keywordTypes = [
    "any", "bigint", "boolean", "never", "null", "number", "object", "string", "symbol",
    "this", "undefined", "unknown", "void",
  ]
  # Parentheses in an expression or around parameters.
  parenKinds = {'(', 'p', 'v'}
  # Square brackets outside of a type.
  squareKinds = {'[', 'N'}
  # Ternaries, and one whose `:` may have been that of a return type.
  ternaryKinds = {'?', 'q'}
  # Braces holding members.
  memberKinds = {'o', 'y', 'c', 'u'}
  # Words that go on a value from the line before.
  valueGoesOnWords = ["as", "in", "instanceof", "satisfies"]
  # A `<` of types, also Flow's in JavaScript.
  angleKinds = {'A', 'a'}

func operatorLen(buf: cstring, pos: int): int =
  ## The length of the operator at `pos`; 1 for a character that starts none.
  result = 1
  for op in jsOperators:
    var i = 0
    while i < op.len and buf[pos + i] == op[i]:
      inc i
    if i == op.len:
      result = i
      break
  if result > 1:
    if buf[pos] == '?' and buf[pos + 1] == '.' and buf[pos + 2] in {'0' .. '9'}:
      # A ternary before a number, as in `a?.5:b`.
      result = 1
    elif buf[pos] == '>' and buf[pos + result - 1] == '=' and buf[pos + result] == '>':
      # The end of a type before an arrow, as in Flow's `(a): B<C>=> d`.
      dec result

func canBeName(id: string): bool =
  ## Whether `id`, also a keyword or a word with a color of its own, may name
  ## something.
  id.len > 0 and id[0] notin {'0' .. '9'} and binarySearch(reservedWords, id) < 0

func jsHolds*(s: JsLikeState): JsHolds =
  ## What the `{` that left `s` is around.
  if s.prev != jpOpenBrace or s.braces.len == 0:
    return jhNone
  case s.braces[^1]
  of 'b', 's': jhStatements
  of 'o', 'y', 'u': jhItems
  of 'c': jhMembers
  else: jhUnsure

proc top(s: JsLikeState): char =
  ## The innermost open bracket; statements at the top level.
  if s.braces.len > 0:
    s.braces[^1]
  else:
    'b'

proc setPrev(
    s: var JsLikeState, prev: JsPrev, word = "", closed = '\0', role = nrOther
) =
  ## Record the token just lexed. Every field is set, so that a line's state
  ## holds nothing of a token before.
  s.prev = prev
  s.prevWord = word
  s.prevClosed = closed
  s.prevRole = role

proc popWhile(s: var JsLikeState, kinds: set[char]) =
  while s.braces.len > 0 and s.braces[^1] in kinds:
    s.braces.setLen(s.braces.len - 1)

proc closeBracket(s: var JsLikeState, kinds: set[char]): char {.discardable.} =
  ## Close the innermost bracket of `kinds`, with any ternary and (for a
  ## brace) any bracket left open inside it. Returns the bracket closed, or
  ## '\0'. A type or a `<` of one left open inside it ends too, and so do a
  ## head and a `case` that never got their `{` or `:`.
  if kinds * jsBraceKinds == {}:
    s.popWhile({'L'} + ternaryKinds + angleKinds + typeMarkers + headKinds - kinds)
  else:
    s.popWhile(
      {'P', 'G', 'K', 'L'} + ternaryKinds + squareKinds + angleKinds + parenKinds +
        typeMarkers + headKinds
    )
  if s.braces.len > 0 and s.braces[^1] in kinds:
    result = s.braces[^1]
    s.braces.setLen(s.braces.len - 1)

proc inLabelHead(s: JsLikeState): bool =
  ## Between `case` or `default` and its `:`.
  s.top == 'L'

proc awaitsColon(s: JsLikeState): bool =
  ## Whether a `:` here is that of a ternary, a conditional type or a label,
  ## also after a type in it, as in `c ? a as B : d`.
  for i in countdown(s.braces.high, 0):
    if s.braces[i] in ternaryKinds + {'Q', 'L'}:
      return true
    if s.braces[i] notin typeMarkers:
      return false

proc atStatementStart(s: JsLikeState): bool =
  s.prev in {jpStart, jpSemicolon, jpCloseBrace, jpLabelColon} or
    (s.prev == jpOpenBrace and s.top in statementKinds)

proc atLabel(s: JsLikeState, anew: bool): bool =
  ## Whether a name before a `:` here is a label, also that of the statement
  ## of an `if (a)` or an `else`. `anew`: a line with no `;` before it starts a
  ## statement here.
  s.top in statementKinds and (
    anew or s.atStatementStart or s.prev == jpCloseParen or
    (s.prev == jpKeyword and s.prevWord in ["do", "else"])
  )

proc declaresName(s: JsLikeState): bool =
  ## Whether a name before a `:` here is a declared variable with a type.
  s.prev == jpComma or
    (s.prev == jpKeyword and s.prevWord in ["const", "let", "using", "var"])

proc nameRole(s: JsLikeState, anew: bool): JsNameRole =
  ## What a `:` after a name here would make of it. `anew` as for `atLabel`.
  if s.top notin statementKinds or s.prev == jpDot or s.declaresName:
    nrOther
  elif s.atLabel(anew):
    nrLabel
  else:
    nrUnsure

proc atMemberStart(s: JsLikeState): bool =
  ## Whether a name here starts a member of an object, a class or a type
  ## literal, so is a key or a method name rather than a keyword.
  s.top in memberKinds and (
    s.prev in {jpOpenBrace, jpComma, jpSemicolon, jpCloseBrace} or
    (s.prev == jpMember and s.prevWord.len > 0)
  )

proc atKey(s: JsLikeState): bool =
  ## Whether a keyword followed by `:` here is a key: a member, a parameter,
  ## an index signature or tuple label, or a declared variable with a type.
  s.top in memberKinds or s.prev in {jpOpenParen, jpComma, jpOpenBracket} or
    (s.prev == jpKeyword and s.prevWord in ["const", "let", "var"]) or (
    s.top in parenKinds + {'P', 'K'} and (
      # After `...`, a decorator or a modifier such as `private`.
      s.prev in {jpOperator, jpCloseParen} or binarySearch(jsModifiers, s.prevWord) > -1
    )
  )

proc completesType(s: JsLikeState): bool =
  ## Whether the tokens so far make a whole type, which a name or a `{`
  ## would end rather than go on.
  case s.prev
  of jpValue, jpMember, jpCloseParen, jpCloseBracket, jpCloseAngle:
    true
  of jpKeyword:
    binarySearch(typeOperatorWords, s.prevWord) < 0
  else:
    false

proc endsValue(s: JsLikeState): bool =
  ## Whether the token before can end a value, which `as` would cast.
  case s.prev
  of jpValue, jpMember, jpCloseParen, jpCloseBracket, jpCloseBrace, jpCloseAngle:
    true
  of jpKeyword:
    # A keyword that can be a name, as `type` in `type as T`.
    s.prevWord.canBeName and
      s.prevWord notin ["await", "let", "module", "namespace", "yield"]
  else:
    false

proc inDeclarationHead(s: JsLikeState): bool =
  ## After the name in the head of a class, an interface or a function, or
  ## after a `function` or `class` with no name, where a `<` opens type
  ## parameters or arguments. A class may extend a call or an index.
  s.top in {'C', 'F'} and (
    s.prev == jpValue or (s.prev == jpKeyword and s.prevWord in ["function", "class"]) or
    (s.top == 'C' and s.prev in {jpCloseParen, jpCloseBracket})
  )

proc atDeclaredName(s: JsLikeState, id: string): bool =
  ## Whether the word `id` stands where the head of a declaration has its name
  ## or that of a type it is based on.
  let afterWord = if s.prev == jpKeyword: s.prevWord else: ""
  case s.top
  of 'F':
    afterWord == "function"
  of 'E':
    afterWord == "enum"
  of 'C':
    # An `implements` starts its clause, as in `class implements B {`.
    id != "implements" and (
      s.prev == jpComma or afterWord in ["class", "interface", "extends", "implements"]
    )
  else:
    false

proc isName(s: JsLikeState, id, next: string, tsMode, isKey, casts, anew: bool): bool =
  ## Whether the word `id`, which may be a keyword, names something here.
  ## `next`: the word after it on the same line. `isKey`: a `:` that nothing
  ## before it waits for comes next. `casts`: a value that an `as` or a
  ## `satisfies` casts is before it. `anew`: a line with no `;` before it
  ## starts a statement here.
  if not id.canBeName:
    return false
  if isKey and s.top in statementKinds:
    # A label or a variable with a type.
    return true
  if s.atDeclaredName(id):
    return true
  let startsType = s.top in typeKinds and not s.completesType
  case id
  of "is":
    startsType
  of "asserts":
    startsType and next != "this" and not next.canBeName
  of "abstract":
    startsType and next != "new"
  of "interface":
    # TypeScript's parser takes a declaration's name only on the same line.
    not next.canBeName
  of "module", "namespace":
    # A variable, as in `namespace as T`, or before a string, as in
    # `declare module "a" {`.
    not (
      next.canBeName and (
        s.atStatementStart or (anew and s.top in statementKinds) or
        (s.prev == jpKeyword and s.prevWord in ["declare", "export"])
      )
    )
  of "as", "satisfies":
    # As in `as ? a : b`.
    tsMode and s.top notin typeKinds and not casts
  else:
    false

proc openBraceKind(s: var JsLikeState, startsLine: bool): char =
  ## What a `{` opens, from the token before it.
  if s.prev == jpUnsureColon:
    # A block has no type before it.
    s.popWhile({'T'})
    return 'i'
  if s.top in typeKinds:
    return 'y'
  if s.top in headKinds:
    # The body of `class A<T> extends B {`, `switch (x) {` or `f(): T {`.
    result =
      case s.top
      of 'C': 'c'
      of 'E': 'u'
      of 'S': 's'
      else: 'b'
    s.braces.setLen(s.braces.len - 1)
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
    if startsLine and s.prevWord in ["return", "yield"]:
      'b' # A line break ends these.
    elif binarySearch(jsExpressionKeywords, s.prevWord) > -1:
      'o'
    else:
      'b'
  of jpCloseAngle:
    # `<T>{` asserts the type of an object; `m(): A<T> {` is a body.
    if s.prevClosed == 'a': 'o' else: 'b'
  else:
    'b'

proc noteMember(s: var JsLikeState, id: string) =
  ## Record the word `id` that starts a member, or a name that is no word
  ## with an empty `id`.
  s.setPrev(jpMember, if binarySearch(jsModifiers, id) > -1: id else: "")

proc noteKeyword(s: var JsLikeState, id: string, tsMode, nameFollows: bool) =
  ## Record the keyword `id`, which names nothing here. `nameFollows`: a name
  ## comes next on the same line, as one does after the `type` of an alias.
  if binarySearch(jsStatementKeywords, id) > -1:
    # A statement right in a head: the head never got its `{`.
    s.popWhile(headKinds)
  if s.top in angleKinds and id != "const" and binarySearch(typeArgsEndWords, id) > -1:
    # The `<` was none of a type, which would hold no statement.
    s.popWhile(angleKinds + typeMarkers + headKinds)
  if id == "type" and nameFollows and s.top in statementKinds:
    # An alias, as TypeScript's parser takes `type` with a name after it on
    # the same line. No `;` has to come before it: a name can't go on an
    # expression, so the line before has ended.
    s.braces.add 'H'
  elif id == "extends" and s.top in typeKinds:
    s.braces.add 'X'
  elif tsMode and id in ["as", "satisfies"] and s.top notin typeKinds:
    s.braces.add 'T'
  elif id in ["class", "interface"]:
    s.braces.add 'C'
  elif id == "enum":
    s.braces.add 'E'
  elif id == "function":
    s.braces.add 'F'
  elif id == "switch":
    s.braces.add 'S'
  elif id in ["case", "default"] and s.top == 's':
    s.braces.add 'L'
  s.setPrev(jpKeyword, id)

proc notePunctuation(
    s: var JsLikeState, c: char, tsMode, startsMember: bool, parenKind: char
) =
  ## `startsMember`: `c` starts a member, as a `[` around its name does.
  ## `parenKind`: what a `(` outside of a type opens.
  var
    next: JsPrev # What `prev` becomes
    closed = '\0'
  case c
  of '(':
    next = jpOpenParen
    s.braces.add(if s.top in typeKinds: 'P' else: parenKind)
  of ')':
    next = jpCloseParen
    closed = s.closeBracket(parenKinds + {'P', 'G'})
    if closed in parenKinds and s.top == 'F':
      # The parameters of a function: a return type or the body comes.
      s.braces[^1] = 'R'
  of '[':
    next = jpOpenBracket
    s.braces.add(
      if s.top in typeKinds:
        'K'
      elif startsMember:
        'N'
      else:
        '['
    )
  of ']':
    next = if s.closeBracket(squareKinds + {'K'}) == 'N': jpMember else: jpCloseBracket
  of ',':
    next = jpComma
    s.popWhile(ternaryKinds)
  of ';':
    next = jpSemicolon
    # A `<` still open was none of a type, whose members a `;` ends in a `{`.
    s.popWhile(ternaryKinds + angleKinds + typeMarkers + headKinds)
  of ':':
    next =
      case s.prevRole
      of nrLabel: jpLabelColon
      of nrUnsure: jpUnsureColon
      of nrOther: jpColon
    var ends = false # The `:` is that of a ternary ended already
    if s.top == 'q':
      # As TypeScript takes it: a second `:` makes the one before that of a
      # return type, unless something around waits for a `:`.
      s.braces.setLen(s.braces.len - 1)
      ends = s.top notin {'?', 'L'}
    let closedParams = if s.prev == jpCloseParen: s.prevClosed else: '\0'
    let returns = s.top == '?' and closedParams == 'p'
    if ends or next == jpLabelColon:
      discard
    elif s.top == '?' and closedParams == 'v':
      # Of the ternary, or of the return type of an arrow function.
      s.braces[^1] = 'q'
    elif s.top in {'?', 'Q'} and not returns:
      # The `:` of a ternary or of a conditional type.
      s.braces.setLen(s.braces.len - 1)
    elif s.inLabelHead:
      s.braces.setLen(s.braces.len - 1)
      next = jpLabelColon
    elif (
      tsMode and (
        returns or
        s.top in statementKinds + parenKinds + squareKinds + {'y', 'c', 'P', 'K', 'R'} or
        (s.top in {'o', 'e'} and s.prev == jpCloseParen)
      )
    ) or (
      # In JavaScript, only where nothing but Flow has a `:`.
      not tsMode and
      (s.top in {'y', 'c', 'P', 'K', 'R'} or (s.top == 'o' and s.prev == jpCloseParen))
    ):
      # A type annotation: of a variable, a member, a parameter, a return
      # value or a tuple label.
      if s.top in parenKinds:
        # Only parameters have one.
        s.braces[^1] = 'p'
      s.braces.add 'T'
  of '.':
    next = jpDot
  else:
    next = jpOperator
  s.setPrev(next, closed = closed)

proc noteOperator(s: var JsLikeState, buf: cstring, start, len: int, tsMode: bool) =
  ## Record the operator `buf[start ..< start + len]`.
  if len == 1 and buf[start] == '*' and (
    s.atMemberStart or
    (s.top == 'F' and s.prev == jpKeyword and s.prevWord == "function")
  ):
    # Of a generator: its name or parameters still come.
    return
  if not tsMode and len == 1 and buf[start] == '*' and s.top in typeKinds and
      not s.completesType:
    # Flow's type that stands for any.
    s.setPrev(jpValue)
    return
  var closesAngle = true
  for i in start ..< start + len:
    if buf[i] != '>':
      closesAngle = false
  # TypeScript's optional marker, as in `foo?()`, `a?: T` and `(a?, b)`. In a
  # type, any `?` but that of a conditional type is one, and so is any after
  # the name of a member, which is no value. Elsewhere one is right after a
  # name and before what ends a parameter or a member.
  let follows =
    case s.top
    of 'c':
      {':', ',', ')', ';'}
    of '(', 'p', 'v':
      {':', ',', ')'}
    else:
      {}
  # Flow's `?C`, unless it is the `?` of a conditional type.
  let isMaybe = not tsMode and s.top in typeKinds
  let isOptional =
    tsMode and len == 1 and buf[start] == '?' and (
      (s.top in typeKinds and s.top != 'X') or
      (s.top in memberKinds and s.prev == jpMember) or (
        start > 0 and buf[start - 1] in {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '$'} and
        buf[start + 1] in follows
      )
    )
  let afterValue = s.prev in {jpValue, jpMember, jpCloseParen, jpCloseBracket}
  let isPostfix =
    afterValue and (
      (len == 1 and buf[start] == '!' and tsMode) or
      (len == 2 and buf[start] in {'+', '-'} and buf[start + 1] == buf[start])
    )
  let next =
    if isPostfix:
      # `i++` and TypeScript's non-null `x!` end a value.
      jpValue
    elif len == 2 and buf[start] == '=' and buf[start + 1] == '>':
      if s.top == 'q' and s.prev != jpCloseParen:
        # The `:` before was that of a return type. After a `)`, it may also
        # have been that of the ternary, as in `c ? (a) : (b) => d`.
        s.braces[^1] = '?'
      jpArrow
    elif len == 2 and buf[start] == '?' and buf[start + 1] == '.':
      jpDot
    elif len == 1 and buf[start] == '?' and s.top == 'X' and (tsMode or s.completesType):
      # A conditional type, not Flow's `extends ?B`.
      s.braces[^1] = 'Q'
      jpOperator
    elif buf[start] == '?' and (len == 1 or buf[start + 1] != '?') and not isOptional and
      not isMaybe:
      # A ternary.
      s.braces.add '?'
      jpQuestion
    elif isOptional and s.prev == jpMember:
      # The name goes on: `<` or `(` may come, as in `foo?<T>()`.
      jpMember
    elif closesAngle:
      jpCloseAngle
    elif len == 1 and buf[start] == '=' and s.top == 'H':
      # The `=` of a type alias.
      s.braces[^1] = 'T'
      jpOperator
    else:
      jpOperator
  s.setPrev(next, closed = if next == jpCloseAngle: s.prevClosed else: '\0')

proc startsValue(s: JsLikeState): bool =
  ## Whether a value can start here, so that `/` starts a regular expression
  ## rather than dividing.
  case s.prev
  of jpValue, jpMember, jpCloseParen, jpCloseBracket, jpDot:
    false
  of jpCloseAngle:
    # After a type assertion.
    s.prevClosed == 'a'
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
  defer:
    noteLookahead(g.buf, pos, p)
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

proc noteToken(g: var GeneralTokenizer, pos: int, tsMode, startsMember: bool) =
  ## Record the token just lexed in `prev`. Names and braces record
  ## themselves; blanks and comments are not recorded.
  template s(): untyped =
    g.lang.jslike

  if g.kind in {gtWhitespace, gtComment, gtLongComment, gtDocLongComment, gtEof} or
      g.state in {gtLongComment, gtDocLongComment}:
    return
  let c = g.buf[g.start]
  if c in {'{', '}', 'a' .. 'z', 'A' .. 'Z', '_', '$', '\x80' .. '\xFF'}:
    discard
  elif g.kind == gtPunctuation:
    var parenKind = '('
    let afterAsync = s.prev == jpKeyword and s.prevWord == "async"
    if tsMode and c == '(' and (s.startsValue or afterAsync):
      var p = pos
      while g.buf[p] in {' ', '\t'}:
        inc p
      if afterAsync and s.top in ternaryKinds:
        # A call of a function named `async` too, also with no arguments.
        parenKind = 'v'
      elif g.buf[p] == ')':
        # An arrow function with no parameters.
        parenKind = 'p'
      elif s.prev == jpQuestion:
        parenKind = 'v'
    s.notePunctuation(c, tsMode, startsMember, parenKind)
  elif g.kind == gtOperator:
    s.noteOperator(g.buf, g.start, pos - g.start, tsMode)
  elif startsMember and c in {'"', '\'', '0' .. '9'}:
    s.noteMember("")
  else:
    s.setPrev(jpValue)

proc tokenIs(g: GeneralTokenizer, word: string): bool =
  ## The token just lexed is `word`.
  g.length == word.len and equalMem(addr g.buf[g.start], addr word[0], word.len)

proc setCssTag(s: var JsLikeState, step: CssTagStep) =
  ## Move to `step`, forgetting the type arguments once out of them, so that
  ## the line state matches a fresh parse.
  s.cssTag = step
  if step != ctTypeArgs:
    s.cssTagAt = 0
    s.cssTagAngles = 0

proc countCssTagAngles(g: var GeneralTokenizer) =
  ## Follow the type arguments of a tag over the operator just lexed, which
  ## may hold more than one angle bracket, as the `>>` of `<A<B>>`. The `>`
  ## of `=>` is none.
  let s = addr g.lang.jslike
  for i in g.start ..< g.start + g.length:
    if g.buf[i] == '<':
      inc s.cssTagAngles
    elif g.buf[i] == '>' and not (i > g.start and g.buf[i - 1] == '='):
      dec s.cssTagAngles
      if s.cssTagAngles <= 0:
        s[].setCssTag(ctTag)
        return

func opensCssTagTypeArgs(g: GeneralTokenizer, pos: int): bool =
  ## The `<` at `pos` opens the type arguments of a tag whose template is
  ## CSS, as `styled(Button)<Props>`: right after the tag or at the start of
  ## a line, with no blank before it.
  g.lang.jslike.cssTag == ctTag and (pos == 0 or g.buf[pos - 1] notin {' ', '\t'})

proc noteCssTag(g: var GeneralTokenizer, prev: JsPrev, tsMode: bool) =
  ## Follow a tag whose template is CSS over the token just lexed. `prev` is
  ## what came before that token.
  if g.kind in {gtWhitespace, gtComment, gtLongComment, gtDocLongComment, gtEof} or
      g.state in {gtLongComment, gtDocLongComment}:
    return
  let
    s = addr g.lang.jslike
    c = g.buf[g.start]
    oneChar = g.length == 1
  if s.cssTagParens.len > 0 and s.braces.len <= s.cssTagParens[^1]:
    # The `(` of a chain has closed: by its `)`, the chain goes on.
    let resumes = oneChar and c == ')' and s.braces.len == s.cssTagParens[^1]
    while s.cssTagParens.len > 0 and s.braces.len <= s.cssTagParens[^1]:
      s.cssTagParens.setLen(s.cssTagParens.len - 1)
    s[].setCssTag(if resumes: ctTag else: ctNone)
    return
  case s.cssTag
  of ctTypeArgs:
    if s.braces.len < s.cssTagAt:
      s[].setCssTag(ctNone)
    elif s.braces.len > s.cssTagAt:
      discard
    elif (oneChar and c in {';', '='}) or
        (g.kind == gtKeyword and typeArgsEndWords.anyIt(g.tokenIs(it))):
      # A statement goes on: `css<limit` was a comparison.
      s[].setCssTag(ctNone)
    elif g.kind == gtOperator:
      g.countCssTagAngles
    return
  else:
    discard
  var next = ctNone
  if c in {'a' .. 'z', 'A' .. 'Z', '_', '$', '\x80' .. '\xFF'}:
    if s.cssTag == ctDot:
      next = ctTag
    elif prev != jpDot:
      if g.tokenIs("styled"):
        next = ctStyled
      else:
        for name in cssTagNames:
          if g.tokenIs(name):
            next = ctTag
  elif oneChar and c == '.' and s.cssTag in {ctStyled, ctTag}:
    next = ctDot
  elif oneChar and c == '(' and s.cssTag in {ctStyled, ctTag}:
    # Its arguments are followed afresh, for a tag of their own.
    s.cssTagParens.add s.braces.len - 1
  elif tsMode and g.kind == gtOperator and c == '<' and g.opensCssTagTypeArgs(g.start):
    s.cssTag = ctTypeArgs
    # Outside of the `<` itself, when `braces` holds it.
    s.cssTagAt = s.braces.len - ord(s[].top in angleKinds)
    s.cssTagAngles = 0
    g.countCssTagAngles
    return
  s[].setCssTag(next)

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

const
  jsxKinds = {'<', '>', '/', '"', '\''}
    ## What `braces` holds for JSX: an opening tag, the children of an
    ## element, a closing tag, and an attribute value going on to the next
    ## line.
  jsxNameStart = {'A' .. 'Z', 'a' .. 'z', '_', '$', '\x80' .. '\xFF'}
  jsxNameChars = jsxNameStart + {'0' .. '9', '-'}
  jsxBlanks = {' ', '\t', '\v', '\f', '\r'}

func skipBlanks(g: GeneralTokenizer, p: var int) =
  while g.buf[p] in {' ', '\t'}:
    inc p

func skipTrivia(g: GeneralTokenizer, p: var int) =
  ## Skip blanks and comments, up to the end of the line.
  while true:
    g.skipBlanks(p)
    if g.buf[p] != '/' or g.buf[p + 1] notin {'/', '*'}:
      return
    let closes = g.buf[p + 1] == '*'
    inc p, 2
    while g.buf[p] notin {'\r', '\n', '\0'} and
        not (closes and g.buf[p] == '*' and g.buf[p + 1] == '/'):
      inc p
    if g.buf[p] != '*':
      return
    inc p, 2

func prevNonBlank(g: GeneralTokenizer, pos: int): int =
  ## The last position before `pos` on its line that is not a blank, or -1.
  result = pos - 1
  while result >= 0 and g.buf[result] in {' ', '\t'}:
    dec result

func startsLine(g: GeneralTokenizer, pos: int): bool =
  ## Only blanks are between the start of its line and `pos`.
  let p = g.prevNonBlank(pos)
  p < 0 or g.buf[p] == '\n'

func skipWord(g: GeneralTokenizer, p: var int, word: string): bool =
  ## Skip `word` at `p` when it is a whole word there.
  for i, c in word:
    if g.buf[p + i] != c:
      return false
  if g.buf[p + word.len] in jsxNameChars:
    return false
  p += word.len
  true

func goesOnValue(g: GeneralTokenizer, pos: int): bool =
  ## Whether the word at `pos` is an operator that goes on the value before.
  for word in valueGoesOnWords:
    var p = pos
    if g.skipWord(p, word):
      return true

func startsAnew(g: GeneralTokenizer, pos: int, typeEnded: bool): bool =
  ## Whether the token at `pos` starts its line and can't go on the value,
  ## the member name or the type before it, so starts a statement or a member
  ## after one with no `;`. `typeEnded`: a type has ended right before it.
  template s(): untyped =
    g.lang.jslike

  case g.buf[pos]
  of '[', '<':
    (typeEnded or s.prev == jpMember) and g.startsLine(pos)
  of jsxNameStart, '0' .. '9', '"', '\'', '#', '@':
    if not g.startsLine(pos):
      return false
    if not typeEnded and (
      not s.endsValue or (s.startsValue and s.prev != jpCloseBrace) or
      # A `>` that compares.
      (s.prev == jpCloseAngle and s.prevClosed != 'A')
    ):
      return false
    not g.goesOnValue(pos)
  else:
    false

func startsMemberAt(g: GeneralTokenizer, pos: int, anew, typeEnded: bool): bool =
  ## Whether the token at `pos` starts a member. `anew` is `startsAnew` there.
  template s(): untyped =
    g.lang.jslike

  if s.atMemberStart:
    return true
  if s.top == 'c' and s.prev in {jpValue, jpCloseParen} and g.buf[pos] in jsxNameStart and
      pos > 0 and g.buf[pos - 1] in {' ', '\t'} and not g.startsLine(pos) and
      not g.goesOnValue(pos):
    # No name goes on a value on its line: a decorator is before it.
    return true
  if not anew or s.top notin memberKinds:
    return false
  if s.top == 'o' and not typeEnded:
    # The members of a type argument read as an object, as in `f<{ ... }>()`,
    # rather than a statement after an object with no `}` yet.
    for word in jsStatementStarts:
      var p = pos
      if g.skipWord(p, word):
        return false
  true

func wordAfter(g: GeneralTokenizer, pos: int): string =
  ## The word after `pos` on the same line, past blanks and comments; empty for
  ## none.
  var p = pos
  g.skipTrivia(p)
  while g.buf[p] in jsxNameStart + {'0' .. '9'}:
    result.add g.buf[p]
    inc p
  noteLookahead(g.buf, pos, p)

func opensTypeArgs(g: GeneralTokenizer, pos: int): bool =
  ## Whether the `<` at `pos`, after a value, opens type arguments: as in
  ## TypeScript's parser, by what is in them and after their `>`. When they go
  ## on to the next line, by how this one ends.
  var
    open = "" # Brackets, innermost last
    last = '\0' # The last character that is not a blank
    p = pos
  defer:
    noteLookahead(g.buf, pos, p)
  while true:
    g.skipTrivia(p)
    let c = g.buf[p]
    case c
    of '\r', '\n', '\0':
      # A line that ends with a comparison has a blank before its `<`.
      return
        pos > 0 and g.buf[pos - 1] notin {' ', '\t', '\n'} and (
          (last in {'<', ','} and open[^1] == '<') or
          # That of a type literal, not in a call of the value compared with.
          (last == '{' and open.allIt(it in {'<', '{'}))
        )
    of '<', '(', '[', '{':
      open.add c
    of ')', ']', '}':
      if open[^1] != (if c == ')': '(' elif c == ']': '[' else: '{'):
        return false
      open.setLen(open.len - 1)
    of '>':
      if g.buf[p - 1] != '=':
        if open[^1] != '<':
          return false
        open.setLen(open.len - 1)
        if open.len == 0:
          break
    of '"', '\'':
      inc p
      while g.buf[p] != c:
        if g.buf[p] == '\\':
          inc p
        if g.buf[p] in {'\r', '\n', '\0'}:
          return false
        inc p
    of '|', '&':
      if g.buf[p + 1] == c:
        return false
    of '=':
      if g.buf[p + 1] != '>':
        return false
    of '?', ':', ';':
      if open == "<":
        return false
    of '/', '+', '*', '%', '^', '!', '~', '`', '@':
      return false
    else:
      discard
    last = c
    inc p
  inc p
  g.skipTrivia(p)
  case g.buf[p]
  of '(', '`', ':', ')', ',', ']', ';', '}', '|', '&', '\r', '\n', '\0':
    true
  of '=':
    g.buf[p + 1] == '>'
  of '?':
    g.buf[p + 1] == '.'
  of '[':
    g.buf[p + 1] == ']'
  else:
    false

proc angleOpens(g: GeneralTokenizer, pos: int, tsMode, jsx, startsMember: bool): char =
  ## What the `<` at `pos` opens: `A` or `a` TypeScript type parameters or
  ## arguments, also Flow's in JavaScript, `<` a JSX element, or '\0' for neither. A `<` after a value in
  ## an expression is the last, except right in a ternary, which a `,` in type
  ## arguments read as a comparison would end.
  template s(): untyped =
    g.lang.jslike

  if s.top in typeKinds and not s.completesType:
    # The type parameters that start a function type.
    return 'a'
  if s.top in typeKinds or s.inDeclarationHead or s.prev == jpMember or
      (tsMode and (startsMember or (s.prev == jpKeyword and s.prevWord == "new"))):
    # In a type, after the name of a class, an interface, a function or a
    # method, a call signature, or a constructor type. In JavaScript they are
    # Flow's: nothing is compared there.
    return 'A'
  # After `async`, the type parameters of an async arrow function.
  let afterAsync = tsMode and s.prev == jpKeyword and s.prevWord == "async"
  if not (s.startsValue or afterAsync):
    return if s.top in ternaryKinds and g.opensTypeArgs(pos): 'A' else: '\0'
  if not jsx:
    # A type assertion or the type parameters of an arrow function.
    return if tsMode: 'a' else: '\0'
  var p = pos + 1
  g.skipTrivia(p)
  if g.buf[p] in {'\r', '\n', '\0'}:
    # In TypeScript, type parameters over lines rather than a tag.
    return if tsMode: 'a' else: '<'
  if g.buf[p] == '>':
    return '<'
  if g.buf[p] notin jsxNameStart:
    return '\0'
  if not tsMode:
    return '<'
  # TypeScript's rule: type parameters when an optional `const` and a name
  # are followed by `,` or `=`, or by `extends` and then anything but `=`,
  # `>` and `/`, which make `extends` an attribute.
  if g.skipWord(p, "const"):
    g.skipTrivia(p)
    if g.buf[p] notin jsxNameStart:
      return '<'
  while g.buf[p] in jsxNameChars:
    inc p
  g.skipTrivia(p)
  if g.buf[p] in {',', '='}:
    return 'a'
  if not g.skipWord(p, "extends"):
    return '<'
  g.skipTrivia(p)
  if g.buf[p] in {'=', '>', '/'}: '<' else: 'a'

proc typeGoesOn(g: GeneralTokenizer, pos: int): bool =
  ## Whether the type of the innermost of `typeMarkers` goes on with the
  ## token at `pos`. As in TypeScript's parser, an indexed access, type
  ## arguments, a conditional type and a type predicate go on a type only on
  ## its line: a line that starts with `[` after `let x: T` is a statement.
  template s(): untyped =
    g.lang.jslike

  let
    c = g.buf[pos]
    next = g.buf[pos + 1]
    assigns = c == '=' and next notin {'=', '>'}
  if s.top == 'H':
    # `type`, a name, its type parameters, then `=`.
    return
      if s.prev == jpKeyword and s.prevWord == "type":
        c in jsxNameStart
      else:
        c == '<' or assigns
  if not s.completesType:
    # A type is still to come.
    return c notin {';', ',', ')', ']', '}', '>'} and not assigns
  case c
  of '|', '&':
    next notin {c, '='}
  of '.':
    next != '.'
  of '[':
    not g.startsLine(pos)
  of '<':
    # Only a named or an imported type has type arguments.
    next != '=' and not g.startsLine(pos) and (
      s.prev in {jpValue, jpCloseParen} or
      (s.prev == jpKeyword and binarySearch(keywordTypes, s.prevWord) < 0)
    )
  of '?':
    s.top == 'X' and next notin {'.', '?'}
  of ':':
    s.top == 'Q'
  of '=':
    # A function type, as `(a: A) => B`, not `(A | B) =>` ending the return
    # type of an arrow function.
    next == '>' and s.prev == jpCloseParen and s.prevClosed == 'P'
  of '(':
    # The parameters of a generic function type, as `<T>(a: T) => T`.
    s.prev == jpCloseAngle and s.prevClosed == 'a'
  else:
    var p = pos
    not g.startsLine(pos) and (g.skipWord(p, "extends") or g.skipWord(p, "is"))

proc groupsType(g: GeneralTokenizer, pos: int): bool =
  ## Whether the token at `pos`, right in a `P`, shows that the `(` only
  ## groups a type rather than starts the parameters of a function type.
  template s(): untyped =
    g.lang.jslike

  let c = g.buf[pos]
  case s.prev
  of jpOpenParen, jpComma:
    c notin jsxNameStart + paramStartChars or (c == '.' and g.buf[pos + 1] != '.')
  of jpOperator:
    # After `...` or an optional marker.
    c notin jsxNameStart + {'{', '['} + paramGoesOnChars
  else:
    c notin paramGoesOnChars

proc endType(g: var GeneralTokenizer, pos: int) =
  ## Before the token at `pos`: end the type with no bracket around it, with
  ## those it is part of, when the token cannot go on it (an `=` or a `,`
  ## after a type annotation, the `{` of a function body or a statement
  ## after a type alias with no `;`), then a function head after its return
  ## type, when the token is not its body, and tell a `(` grouping a type.
  template s(): untyped =
    g.lang.jslike

  if g.buf[pos] in {' ', '\t' .. '\r', '\0'} or
      (g.buf[pos] == '/' and g.buf[pos + 1] in {'/', '*'}):
    return
  if s.top in typeMarkers and not g.typeGoesOn(pos):
    s.popWhile(typeMarkers)
  if s.top == 'R' and g.buf[pos] notin {':', '{'}:
    # `declare function f(): void` with no `;`.
    s.braces.setLen(s.braces.len - 1)
  if s.top == 'P' and g.groupsType(pos):
    s.braces[^1] = 'G'

proc lexJsxName(g: GeneralTokenizer, pos: var int) =
  ## A tag or attribute name: it may hold `-`, and `.` and `:` join its
  ## parts, as in `Foo.Bar` and `svg:rect`.
  while true:
    while g.buf[pos] in jsxNameChars:
      inc pos
    if g.buf[pos] in {'.', ':'} and g.buf[pos + 1] in jsxNameStart:
      inc pos
    else:
      break

func closesAhead(g: GeneralTokenizer, pos: int): bool =
  ## Whether the closing tag of the element whose children are at `pos` is on
  ## the rest of the line, in the same expression container.
  var
    depth = 0 # Elements opened since
    braces = 0 # Containers opened since
    p = pos
  defer:
    noteLookahead(g.buf, pos, p)
  while g.buf[p] notin {'\r', '\n', '\0'}:
    if g.buf[p] == '{':
      inc braces
    elif g.buf[p] == '}':
      if braces == 0:
        return false
      dec braces
    elif g.buf[p] == '<' and g.buf[p + 1] == '/':
      if depth == 0:
        return true
      dec depth
    elif g.buf[p] == '<' and g.buf[p + 1] in jsxNameStart + {'>'}:
      inc depth
    elif g.buf[p] == '/' and g.buf[p + 1] == '>' and depth > 0:
      dec depth
    inc p

proc jsxNextToken(g: var GeneralTokenizer): bool =
  ## A token where the innermost open bracket is JSX's. False, lexing
  ## nothing, at a `{` or a comment, which the JS lexer lexes.
  let s = addr g.lang.jslike
  let at = s.braces[^1]
  var next = jpValue # What `prev` becomes
  var pos = g.pos
  g.start = pos
  if g.buf[pos] == '\0':
    g.kind = gtEof
    g.length = 0
    return true
  if g.buf[pos] == '{' and at in {'<', '>'}:
    # An expression container, or a spread of attributes.
    s[].setPrev(jpJsxBrace)
    return false
  if g.buf[pos] in jsxBlanks + {'\n'} and at notin {'"', '\''}:
    # Up to the end of the line, so a line's state holds no blank of the next.
    g.kind = gtWhitespace
    while g.buf[pos] in jsxBlanks:
      inc pos
    if g.buf[pos] == '\n':
      inc pos
  else:
    case at
    of '"', '\'':
      # An attribute value from a line before; it has no escapes.
      g.kind = gtStringLit
      while g.buf[pos] notin {at, '\n', '\0'}:
        inc pos
      if g.buf[pos] == at:
        inc pos
        s.braces.setLen(s.braces.len - 1)
      elif g.buf[pos] == '\n':
        inc pos
    of '>':
      # The children of an element.
      case g.buf[pos]
      of '<':
        inc pos
        g.kind = gtTagStart
        if g.buf[pos] == '/':
          inc pos
          s.braces[^1] = '/'
        else:
          s.braces.add '<'
          next = jpTagStart
      elif g.buf[pos] == '}' or (g.buf[pos] == '>' and not g.closesAhead(pos)):
        # Never in JSX text: the element was none, or is not closed yet. Babel
        # takes a `>` though, so one is text when the element is closed after it.
        s[].popWhile(jsxKinds)
        return false
      else:
        g.kind = gtNone
        if g.buf[pos] == '&':
          var p = pos + 1
          while g.buf[p] in {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '#'}:
            inc p
          if p > pos + 1 and g.buf[p] == ';':
            # A character reference, as in HTML.
            g.kind = gtOperator
            pos = p + 1
        if g.kind == gtNone:
          inc pos
          while g.buf[pos] notin {'<', '{', '}', '>', '&', '\r', '\n', '\0'}:
            inc pos
    else:
      # In an opening tag (`<`) or a closing tag (`/`).
      case g.buf[pos]
      of '/':
        if g.buf[pos + 1] in {'/', '*'}:
          return false
        inc pos
        if at == '<' and g.buf[pos] == '>':
          inc pos
          g.kind = gtTagEnd
          s.braces.setLen(s.braces.len - 1)
        elif at == '<':
          # A self-closing tag with blanks or a line break before its `>`,
          # which then closes it as a closing tag's does.
          g.kind = gtTagEnd
          s.braces[^1] = '/'
        else:
          g.kind = gtNone
      of '>':
        inc pos
        g.kind = gtTagEnd
        if at == '<':
          s.braces[^1] = '>'
        else:
          s.braces.setLen(s.braces.len - 1)
      of '=':
        inc pos
        g.kind = gtOperator
        next = jpOperator
      of '"', '\'':
        # An attribute value. It may go on to the next lines.
        let quote = g.buf[pos]
        inc pos
        g.kind = gtStringLit
        while g.buf[pos] notin {quote, '\n', '\0'}:
          inc pos
        if g.buf[pos] == quote:
          inc pos
        else:
          if g.buf[pos] == '\n':
            inc pos
          s.braces.add quote
      of '<':
        let p = g.prevNonBlank(pos)
        inc pos
        var name = pos
        g.skipTrivia(name)
        if at == '<' and s.prev == jpOperator and
            g.buf[name] in jsxNameStart + {'>', '\r', '\n', '\0'}:
          # An element as an attribute value.
          g.kind = gtTagStart
          s.braces.add '<'
          next = jpTagStart
        elif at == '<' and p >= 0 and g.buf[p] in jsxNameChars:
          # Type arguments after the tag name, which the JS lexer lexes.
          g.kind = gtOperator
          s.braces.add 'A'
        else:
          s[].popWhile(jsxKinds)
          return false
      of '.':
        if s.prev != jpValue:
          s[].popWhile(jsxKinds)
          return false
        # Of a tag name, with a blank, a line break or a comment around it.
        inc pos
        g.kind = gtPunctuation
        next = jpDot
      of jsxNameStart:
        let first = pos
        g.lexJsxName(pos)
        if at == '/' or s.prev in {jpTagStart, jpDot}:
          # A lowercase name is an intrinsic element; any other, or one with
          # a `.`, a component.
          var p = pos
          g.skipTrivia(p)
          var intrinsic =
            g.buf[first] in {'a' .. 'z'} and s.prev != jpDot and g.buf[p] != '.'
          for i in first ..< pos:
            if g.buf[i] == '.':
              intrinsic = false
          g.kind = if intrinsic: gtKeyword else: gtTypeName
        else:
          g.kind = gtKey
      else:
        # Never in a tag: the element was none, or is not closed yet.
        s[].popWhile(jsxKinds)
        return false
  if g.kind != gtWhitespace:
    s[].setPrev(next)
  s[].setCssTag(ctNone)
  g.length = pos - g.pos
  g.pos = pos
  true

proc jsLikeNextToken*(g: var GeneralTokenizer, tsMode, jsx: bool)

proc openCssTemplate(g: var GeneralTokenizer, textStart: int) =
  ## `textStart` is past the backquote.
  let s = addr g.lang.jslike
  s.templateKinds.add 'c'
  s.cssOuter.add g.lang.css
  g.lang.css = CssState(carried: gtNone, bodyOnly: true, jsTemplate: true)
  g.cssTexts.setLen s.cssOuter.len
  g.cssTexts[^1] = CssTemplateText(textStart: textStart)

proc closeTemplate(g: var GeneralTokenizer) =
  ## Also drops what the CSS of a template read as CSS left open, so an
  ## unclosed `{` or `/*` cannot reach past it.
  let s = addr g.lang.jslike
  if s.templateKinds.len > 0:
    if s.templateKinds[^1] == 'c' and s.cssOuter.len > 0:
      g.lang.css = s.cssOuter.pop
      g.cssTexts.setLen min(g.cssTexts.len, s.cssOuter.len)
    s.templateKinds.setLen(s.templateKinds.len - 1)

proc templateComment(g: var GeneralTokenizer): bool =
  ## The text of an HTML comment in a template literal at `g.pos`, up to its
  ## `-->` or the end of the line. The closing backquote and a `${...}` end it
  ## too, as they are JS before they are HTML: false when one is next. The
  ## kind of the template says the comment is open, so that it goes on past a
  ## line or a `${...}`.
  var pos = g.pos
  while true:
    case g.buf[pos]
    of '\0', '`':
      break
    of '\n':
      inc pos
      break
    of '$':
      if g.buf[pos + 1] == '{':
        break
      inc pos
    of '\\':
      inc pos
      if g.buf[pos] == '\0':
        break
      inc pos
      if g.buf[pos - 1] == '\n':
        break
    of '-':
      if g.buf[pos + 1] == '-' and g.buf[pos + 2] == '>':
        inc pos, 3
        g.lang.jslike.templateKinds[^1] = 's'
        break
      inc pos
    else:
      inc pos
  if pos == g.pos:
    return false
  g.kind = gtLongComment
  g.length = pos - g.pos
  g.pos = pos
  true

proc openInterpolation(g: var GeneralTokenizer) =
  g.kind = gtOperator
  g.state = gtNone
  # Track the brace depth of this interpolation.
  g.lang.jslike.braceDepthStack.add(0)
  g.lang.jslike.braces.add 'e'
  g.lang.jslike.setPrev(jpOperator)

const PrescanCost = 8 ## Bytes looked ahead that one lexed ahead counts as.

proc copyCssText(g: var GeneralTokenizer, tsMode, jsx: bool): CssTemplateText =
  ## The text of the innermost template read as CSS on the line of `g.pos`.
  ## Where it and its `${...}` end, the JS lexer finds by lexing on from
  ## `g.pos` with the template as plain text: reading it as CSS changes
  ## nothing of that.
  result.textStart = g.cssTexts[^1].textStart
  result.base = g.pos
  while result.base > result.textStart and g.buf[result.base - 1] != '\n':
    dec result.base
  var
    lineEnd = -1 # The `\n` or `\0` ending the line, once a token reaches it
    blanks: seq[(int, int)]
  var f = g
  if g.lang.css.inInterpolation:
    # At the `}` of a `${...}` that started on a line before, which the JS
    # lexer has closed: its body is blanked, and the lexing goes on past it.
    blanks.add (result.base, g.pos)
    inc f.pos
  f.cssPrescan = true
  f.lang.jslike.templateKinds[^1] = 'p'
  let
    depth = f.lang.jslike.templateKinds.len
    textBraces = f.lang.jslike.braceDepthStack.len
  var holeAt = -1
  while true:
    let before = f.pos
    f.jsLikeNextToken(tsMode, jsx)
    if f.kind == gtEof or f.pos <= before:
      lineEnd = before
      while g.buf[lineEnd] notin {'\n', '\0'}:
        inc lineEnd
      break
    for i in before ..< f.pos:
      if g.buf[i] == '\n':
        lineEnd = i
        break
    if lineEnd >= 0:
      # What the token reached past the line end is the next line's.
      break
    if f.lang.jslike.templateKinds.len < depth:
      result.stop = f.pos - 1
      break
    if holeAt < 0:
      if f.lang.jslike.braceDepthStack.len > textBraces:
        holeAt = f.start + 2
    elif f.lang.jslike.braceDepthStack.len == textBraces:
      blanks.add (holeAt, f.pos - 1)
      holeAt = -1
  # Lexed, which costs more than a look. Whether the end of the text cut it
  # short is up to the CSS lexer.
  {.cast(gcsafe).}:
    lookahead.scanned += PrescanCost * (f.pos - g.pos)
  if lineEnd >= 0:
    result.stop = lineEnd
    if g.buf[lineEnd] == '\n':
      inc result.stop
    if holeAt >= 0:
      blanks.add (holeAt, lineEnd)
  result.text = new string
  result.text[] = newString(result.stop - result.base)
  if result.stop > result.base:
    copyMem(addr result.text[][0], addr g.buf[result.base], result.stop - result.base)
  for (first, last) in blanks:
    for i in max(first, result.base) ..< min(last, result.stop):
      if result.text[][i - result.base] notin {'\n', '\r'}:
        result.text[][i - result.base] = ' '

proc cssTemplateNextToken(g: var GeneralTokenizer, tsMode, jsx: bool) =
  ## A token of a template read as CSS. The CSS lexer runs on a copy of the
  ## template's text on the line, so it can read neither the JS past the
  ## closing backquote nor that before the template or in a `${...}`. The
  ## CSS lexer lexes each `${` and its `}` too, as an SCSS `#{...}`'s; the
  ## body between them the JS lexer lexes.
  let pos = g.pos
  g.start = pos
  if g.buf[pos] == '`':
    g.kind = gtLongStringLit
    g.state = gtNone
    g.closeTemplate
    g.lang.jslike.setPrev(jpValue)
    g.length = 1
    g.pos = pos + 1
    return
  if g.cssTexts.len != g.lang.jslike.cssOuter.len:
    g.cssTexts.setLen g.lang.jslike.cssOuter.len
  let
    held = g.cssTexts[^1]
    cutShort = lookahead.cutShort
  if held.text.isNil or pos < held.base or pos >= held.stop:
    g.cssTexts[^1] = g.copyCssText(tsMode, jsx)
  let
    wholeBuf = g.buf
    base = g.cssTexts[^1].base
  g.buf = g.cssTexts[^1].text[].cstring
  g.pos -= base
  g.start -= base
  g.state = g.lang.css.carried
  cssNextToken(g)
  g.lang.css.carried = g.state
  if wholeBuf[g.cssTexts[^1].stop] != '\0':
    # The end of the copy is that of the template or the line, not of the text.
    lookahead.cutShort = cutShort
  let hole = g.length == 2 and g.buf.opensJsHole(g.start)
  when not defined(release):
    if not hole:
      for i in g.start ..< g.start + g.length:
        assert not g.buf.opensJsHole(i), "a CSS token ran into a `${`"
  g.buf = wholeBuf
  g.pos += base
  g.start += base
  if hole:
    g.openInterpolation
  else:
    g.state = gtLongStringLit

proc jsLikeNextToken*(g: var GeneralTokenizer, tsMode, jsx: bool) =
  ## Shared JavaScript/TypeScript tokenizer. `tsMode` enables the
  ## TypeScript-only lexing rules: the TypeScript keyword set, generic `<T>`
  ## where a value or a member starts, optional-property `?:` keys, and the
  ## `?`, `!` and `@` (decorator) operators. Types are tracked in JavaScript
  ## too, as Flow has them, but only where nothing else has a `<` or a `:`: see
  ## `angleOpens` and `notePunctuation`. `jsx` lexes JSX elements where a value
  ## starts.

  const
    hexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
    octChars = {'0' .. '7'}
    binChars = {'0' .. '1'}
    symChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '$', '\x80' .. '\xFF'}
  var pos = g.pos
  g.start = g.pos
  let prevBefore = g.lang.jslike.prev

  # On a truly fresh tokenization (pos == 0 with no carried context) all
  # state fields are already at their zero defaults via GeneralTokenizer's
  # default object initialization. On a resumed tokenization (incremental
  # re-highlight) the caller has restored these fields via
  # `restoreTokenizerState`; resetting them here would silently lose the
  # JSX / template-literal / brace-depth context and cause downstream
  # tokens to diverge from a fresh full reparse.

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
    if g.lang.jslike.templateKinds.len > 0 and g.lang.jslike.templateKinds[^1] == 'c':
      g.cssTemplateNextToken(tsMode, jsx)
      return
    if g.lang.jslike.templateKinds.len > 0 and g.lang.jslike.templateKinds[^1] == 'm' and
        g.templateComment:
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
        g.closeTemplate
        break
      of '\\':
        inc(pos)
        if g.buf[pos] == '\0':
          g.kind = gtLongStringLit
          # Keep state as gtLongStringLit for continuation
          break
        inc(pos)
        if g.buf[pos - 1] == '\n':
          # A line continuation ends the token with its line, as `\n` does.
          g.kind = gtLongStringLit
          break
      of '$':
        if g.buf[pos + 1] == '{':
          # Found interpolation start
          if pos > g.start:
            # Return the string part before interpolation
            g.kind = gtLongStringLit
          else:
            # Return the ${ as operator
            inc(pos, 2)
            g.openInterpolation
          break
        else:
          inc(pos)
      of '<':
        # Check if this looks like HTML in template literal
        if g.lang.jslike.templateKinds.len > 0 and g.lang.jslike.templateKinds[^1] == 'p':
          # CSS, as a lookahead of a template read as CSS sees it.
          inc(pos)
        elif pos > startPos:
          # Return the string part before HTML
          g.kind = gtLongStringLit
          break
        else:
          if g.lang.jslike.templateKinds.len > 0 and g.buf[pos + 1] == '!' and
              g.buf[pos + 2] == '-' and g.buf[pos + 3] == '-':
            g.lang.jslike.templateKinds[^1] = 'm'
            discard g.templateComment
            return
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

  if g.lang.jslike.braces.len > 0 and g.lang.jslike.braces[^1] in jsxKinds and
      g.jsxNextToken:
    return
  let inType = g.lang.jslike.top in typeMarkers
  g.endType(pos)
  let
    typeEnded = inType and g.lang.jslike.top notin typeMarkers
    anew = g.startsAnew(pos, typeEnded)
  if anew:
    # No ternary goes on there.
    g.lang.jslike.popWhile(ternaryKinds)
  let startsMember = g.startsMemberAt(pos, anew, typeEnded)

  case g.buf[pos]
  of ' ', '\t' .. '\r':
    g.kind = gtWhitespace
    while g.buf[pos] in {' ', '\t' .. '\r'}:
      inc(pos)
  of '<':
    let opens = g.angleOpens(pos, tsMode, jsx, startsMember)
    if opens in angleKinds:
      inc(pos)
      g.kind = gtOperator
      g.lang.jslike.braces.add opens
    elif opens == '<':
      inc(pos)
      g.kind = gtTagStart
      g.lang.jslike.braces.add '<'
      g.lang.jslike.setPrev(jpTagStart)
      g.lang.jslike.setCssTag(ctNone)
      g.length = pos - g.pos
      g.pos = pos
      return
    else:
      # Less-than, or type arguments after a value in an expression
      g.kind = gtOperator
      inc(pos, operatorLen(g.buf, pos))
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
    if g.start > 0 and g.buf[g.start - 1] == '#':
      # A private name, as `#class`: none of the words looked for below.
      id = ""

    # Check if this identifier is a key (followed by `:`, or in TS `?:`). The
    # lookahead must stay on the current line: scanning past `\n` would make
    # this line's color depend on later lines, which an incremental
    # re-highlight (resuming from per-line states) can never observe.
    var isKey = false
    var tempPos = pos
    # Skip blanks and comments after the identifier (same line only)
    g.skipTrivia(tempPos)
    noteLookahead(g.buf, pos, tempPos)
    # Check if next non-whitespace character is colon (or, in TS, `?:`)
    if g.buf[tempPos] == ':':
      isKey = true
    elif tsMode and g.buf[tempPos] == '?' and g.buf[tempPos + 1] == ':':
      isKey = true

    let s = addr g.lang.jslike
    let isCall = g.buf[pos] == '('
    let kwKind =
      if tsMode and id in ["global", "module"] and
          (g.buf[pos] == '.' or (g.buf[pos] == '?' and g.buf[pos + 1] == '.')):
        # TypeScript keywords, but values before a dot, as in
        # `module.exports`; a declaration never has one there.
        gtSpecialVar
      else:
        jsLikeGetKeyword(id, tsMode)
    if s.prev == jpDot:
      # A property, never a keyword or a global.
      g.kind = if isCall: gtFunctionName else: gtIdentifier
    elif isKey and not s[].awaitsColon and (kwKind == gtIdentifier or s[].atKey):
      # A key, a label or a parameter name; a keyword only where a key is
      # expected, as in `{ default: x }`.
      g.kind = gtKey
    elif isCall and startsMember and
        not (tsMode and id == "new" and s[].top in {'y', 'c'}):
      # A method name, even when it is a keyword: `{ delete(k) {} }`. A `new`
      # is that of a construct signature.
      g.kind = gtFunctionName
    elif kwKind != gtIdentifier:
      g.kind = kwKind
    elif isCall:
      g.kind = gtFunctionName
    else:
      g.kind = gtIdentifier
    let
      next =
        if g.kind == gtKeyword or id == "type":
          g.wordAfter(pos)
        else:
          ""
      # An `as` that starts a line casts nothing, as in TypeScript's parser.
      casts = (typeEnded or s[].endsValue) and not g.startsLine(g.start)
      isFreeKey = isKey and s.prev != jpDot and not s[].awaitsColon
      isName = s[].isName(id, next, tsMode, isFreeKey, casts, anew)
      role = s[].nameRole(anew)
    if startsMember:
      # Not a keyword, as in `{ delete<T>() {} }`.
      s[].noteMember(id)
    elif id == "type" and s.prev == jpKeyword and s.prevWord in ["export", "import"] and
        not next.canBeName:
      # `import type {`, also Flow's in JavaScript, where `type` is no keyword:
      # what comes next is as after the `import`.
      discard
    elif g.kind == gtKeyword and not isName:
      s[].noteKeyword(id, tsMode, next.canBeName)
    elif id == "of" and s[].top in parenKinds and s[].endsValue and
        not (s.prev == jpCloseAngle and s.prevClosed == '\0'):
      # That of a `for`: no name comes right after a value, but one does after a
      # `>` that compares.
      s[].setPrev(jpKeyword, id)
    elif id == "is" and s[].top in typeKinds and s[].completesType:
      # That of Flow's type guard in JavaScript, where `is` is no keyword.
      s[].setPrev(jpKeyword, id)
    else:
      s[].setPrev(
        jpValue, if binarySearch(jsModifiers, id) > -1: id else: "", role = role
      )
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
    if isKey and not g.lang.jslike.awaitsColon:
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
    if g.lang.jslike.cssTag == ctTag and not g.cssPrescan:
      # The backquote alone: the text is lexed as CSS from the next token on.
      g.openCssTemplate(pos)
    else:
      g.lang.jslike.templateKinds.add(if g.lang.jslike.cssTag == ctTag: 'p' else: 's')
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
          g.closeTemplate
          break
        of '\\':
          inc(pos)
          if g.buf[pos] == '\0':
            # Keep state for continuation
            break
          inc(pos)
          if g.buf[pos - 1] == '\n':
            # A line continuation ends the token with its line, as `\n` does.
            break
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
    g.kind = gtOperator
    # What comes after the `?` of a Flow type is a token of its own.
    inc(
      pos,
      if not tsMode and g.lang.jslike.top in typeKinds:
        1
      else:
        operatorLen(g.buf, pos),
    )
  of '!':
    g.kind = gtOperator
    inc(pos, operatorLen(g.buf, pos))
  of '{':
    inc(pos)
    if g.lang.jslike.braceDepthStack.len > 0:
      inc(g.lang.jslike.braceDepthStack[^1])
    g.kind = gtPunctuation
    g.lang.jslike.braces.add g.lang.jslike.openBraceKind(g.startsLine(g.start))
    g.lang.jslike.setPrev(jpOpenBrace)
  of '}':
    inc(pos)
    g.lang.jslike.setPrev(jpCloseBrace)
    if g.lang.jslike.braceDepthStack.len > 0 and g.lang.jslike.braceDepthStack[^1] == 0:
      # This closes a template interpolation
      discard g.lang.jslike.braceDepthStack.pop()
      g.lang.jslike.closeBracket({'e'})
      g.kind = gtOperator
      g.state = gtLongStringLit # Go back to template literal
      # The template literal as a whole is a value.
      g.lang.jslike.prev = jpValue
      if g.lang.jslike.templateKinds.len > 0 and g.lang.jslike.templateKinds[^1] == 'c':
        # The `}` is the CSS's, as an SCSS `#{...}`'s: it may go on a name
        # or a `url(` argument, or be the first code on its line.
        g.lang.jslike.setCssTag(ctNone)
        g.cssTemplateNextToken(tsMode, jsx)
        return
    else:
      if g.lang.jslike.braceDepthStack.len > 0:
        # This is a regular brace inside interpolation
        dec(g.lang.jslike.braceDepthStack[^1])
      if g.lang.jslike.closeBracket(jsBraceKinds) in {'o', 'y', 'e'}:
        # An object or type literal or a JSX expression container is a value.
        g.lang.jslike.prev = jpValue
      g.kind = gtPunctuation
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
      inc(pos)
  of '\0':
    g.kind = gtEof
  of '>':
    g.kind = gtOperator
    if g.lang.jslike.top in angleKinds:
      # Alone, as a type's `>>` closes two.
      inc(pos)
      # `noteOperator` keeps it.
      g.lang.jslike.prevClosed = g.lang.jslike.closeBracket(angleKinds)
    else:
      g.lang.jslike.prevClosed = '\0'
      inc(pos, operatorLen(g.buf, pos))
  else:
    if g.buf[pos] in opChars:
      g.kind = gtOperator
      if g.lang.jslike.top in typeKinds:
        # Each mark of a type is a token of its own, as in Flow's `A<B|*>`, but
        # that of a function type.
        inc(pos, if g.buf[pos] == '=' and g.buf[pos + 1] == '>': 2 else: 1)
      else:
        inc(pos, operatorLen(g.buf, pos))
    else:
      inc(pos)
      g.kind = gtNone
  g.noteToken(pos, tsMode, startsMember)
  g.length = pos - g.pos
  g.noteCssTag(prevBefore, tsMode)
  if g.kind != gtEof and g.length <= 0:
    assert false, "jsLikeNextToken: produced an empty token"
  g.pos = pos
