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

## Shared tokenizer for the POSIX-shell family. Bash/sh, Zsh and Fish differ only
## in a handful of lexing rules, so they are tokenized by a single
## `shellLikeNextToken` selected with a `ShellDialect`. `syntax_shell`,
## `syntax_zsh` and `syntax_fish` are thin wrappers over this module.

import flags, tokenizer, lexer

type ShellDialect* = enum
  sdShell ## Bash / POSIX sh
  sdZsh
  sdFish

const shellKeywords* = [
  "[", "]", "alias", "bg", "bind", "break", "builtin", "case", "cd", "chdir", "command",
  "compgen", "complete", "continue", "declare", "dirs", "disown", "do", "done", "echo",
  "elif", "else", "enable", "esac", "eval", "exec", "exit", "export", "fc", "fg", "fi",
  "for", "function", "getopts", "hash", "help", "history", "if", "in", "jobs", "kill",
  "let", "local", "login", "logout", "newgrp", "popd", "print", "printf", "pushd",
  "pwd", "read", "readonly", "return", "select", "set", "shift", "shopt", "source",
  "stop", "suspend", "test", "then", "time", "times", "trap", "type", "typeset",
  "ulimit", "umask", "unalias", "unset", "until", "wait", "whence", "while", "{", "}",
]

const zshKeywords* = [
  "[", "]", "alias", "autoload", "bg", "bind", "bindkey", "break", "builtin", "case",
  "cd", "chdir", "command", "compdef", "compgen", "compinit", "complete", "continue",
  "declare", "dirs", "disown", "do", "done", "echo", "elif", "else", "emulate",
  "enable", "esac", "eval", "exec", "exit", "export", "false", "fc", "fg", "fi",
  "float", "for", "fpath", "function", "getopts", "hash", "help", "history", "if", "in",
  "integer", "jobs", "kill", "let", "local", "login", "logout", "newgrp", "nocorrect",
  "noglob", "popd", "print", "printf", "pushd", "pushln", "pwd", "r", "read",
  "readonly", "return", "select", "set", "setopt", "shift", "shopt", "source", "stop",
  "suspend", "test", "then", "time", "times", "trap", "true", "type", "typeset",
  "ulimit", "umask", "unalias", "unset", "unsetopt", "until", "vared", "wait", "whence",
  "which", "while", "zcompile", "zle", "zmodload", "zparseopts", "zsh", "zstyle", "{",
  "}",
]

const fishKeywords* = [
  "abbr", "alias", "and", "argparse", "begin", "bind", "break", "builtin", "case", "cd",
  "command", "complete", "contains", "continue", "count", "echo", "else", "emit", "end",
  "eval", "exec", "exit", "false", "for", "function", "functions", "history", "if",
  "in", "math", "not", "or", "printf", "read", "return", "set", "set_color", "source",
  "status", "string", "switch", "test", "time", "true", "type", "while",
]

proc isShellLikeKeyword(dialect: ShellDialect, id: string): bool =
  case dialect
  of sdShell:
    isKeyword(shellKeywords, id) >= 0
  of sdZsh:
    isKeyword(zshKeywords, id) >= 0
  of sdFish:
    isKeyword(fishKeywords, id) >= 0

proc inArithmetic(g: GeneralTokenizer): bool =
  ## Inside arithmetic, and not in a command substitution or a `${ }`
  ## expansion within it.
  for i in countdown(g.lang.shell.contexts.high, 0):
    case g.lang.shell.contexts[i]
    of 'a', '[':
      return true
    of '(', '`', 'e':
      return false
    else:
      discard
  false

proc markerStops(g: GeneralTokenizer): set[char] =
  ## What ends a heredoc's end marker. In a backquoted substitution, a
  ## backquote ends it and the marker.
  wsChars + {'\0', ';', '|', '&', '<', '>', '(', ')'} +
    (if '`' in g.lang.shell.contexts: {'`'} else: {})

proc charAt(text: string, i: int): char =
  if i < text.len:
    text[i]
  else:
    '\0'

proc charAt(text: cstring, i: int): char =
  text[i]

proc scanMarker[T: string | cstring](
    text: T, start: int, stops: set[char]
): tuple[marker: string, quoted, goesOn: bool, len: int] =
  ## Read a heredoc's end marker from `text[start]` on as the shell does:
  ## quotes and backslashes removed, `quoted` set by a quote. `goesOn` when a
  ## `\` line continuation cuts it, `len` being where that `\` is from
  ## `start`. Reads no further than the marker's line.
  template at(i: int): char =
    text.charAt(start + i)

  template continues(i: int): bool =
    at(i) == '\\' and (at(i + 1) == '\n' or (at(i + 1) == '\r' and at(i + 2) == '\n'))

  var p = 0
  while at(p) notin stops:
    case at(p)
    of '\'':
      result.quoted = true
      inc(p)
      while at(p) notin {'\'', '\0', '\n', '\r'}:
        result.marker.add at(p)
        inc(p)
      if at(p) == '\'':
        inc(p)
    of '"':
      result.quoted = true
      inc(p)
      while at(p) notin {'"', '\0', '\n', '\r'}:
        if continues(p):
          result.goesOn = true
          result.len = p
          return
        if at(p) == '\\' and at(p + 1) in {'$', '`', '"', '\\'}:
          inc(p)
        result.marker.add at(p)
        inc(p)
      if at(p) == '"':
        inc(p)
    of '\\':
      if continues(p):
        result.goesOn = true
        result.len = p
        return
      inc(p)
      if at(p) != '\0':
        # An escaped character quotes the marker as quotes do: `<<\EOF`.
        result.quoted = true
        result.marker.add at(p)
        inc(p)
    else:
      result.marker.add at(p)
      inc(p)
  result.len = p

proc lineText(g: GeneralTokenizer, position: int): string =
  ## The line from `position` on, with its line break.
  var p = position
  while g.buf[p] notin {'\0', '\n'}:
    inc(p)
  if g.buf[p] == '\n':
    inc(p)
  result = newString(p - position)
  for i in position ..< p:
    result[i - position] = g.buf[i]

const
  QuotedPrefixes = {'\'', '_'}
    ## Heredoc marker prefixes for quoted bodies, which do not expand.
  TabsPrefixes = {'-', '_'} ## `<<-` marker prefixes, where leading tabs are allowed.

proc takeMarker[T: string | cstring](
    g: var GeneralTokenizer, prefix: char, text: T, start: int
) =
  ## Settle the heredoc whose marker's text, joined over `\` line
  ## continuations so far, starts at `text[start]`.
  let m = scanMarker(text, start, g.markerStops)
  if m.goesOn:
    var cut = newString(m.len + 1)
    cut[0] = prefix
    for i in 0 ..< m.len:
      cut[i + 1] = text.charAt(start + i)
    g.lang.shell.markerText = cut
    g.lang.shell.heredocMarker = prefix & m.marker
  else:
    g.lang.shell.markerText = ""
    # An empty quoted marker ends the body at its first empty line; nothing
    # after `<<` opens no heredoc.
    let settled =
      if not m.quoted:
        prefix
      elif prefix == '-':
        '_'
      else:
        '\''
    g.lang.shell.heredocMarker =
      if m.marker.len > 0 or m.quoted:
        settled & m.marker
      else:
        ""

proc markerStart(g: GeneralTokenizer, position: int): int =
  ## Start of the heredoc end marker opened by `<<` at `position`, or -1.
  ## A `<<<` here-string and arithmetic `<<` open none.
  if g.inArithmetic or g.buf[position] != '<' or g.buf[position + 1] != '<' or
      g.buf[position + 2] == '<':
    return -1
  result = position + 2
  if g.buf[result] == '-':
    inc(result)
  while g.buf[result] in {' ', '\t'}:
    inc(result)

proc noteHeredoc(g: var GeneralTokenizer, position: int) =
  ## Take the end marker of the heredoc a `<<` at `position` opens.
  let p = g.markerStart(position)
  if p >= 0:
    g.takeMarker((if g.buf[position + 2] == '-': '-' else: '='), g.buf, p)

proc lineContentStart(g: GeneralTokenizer, position: int): int =
  ## Past a Markdown code block's indent to its fence from a line's start.
  result = position
  if g.lang.markdown.inCodeBlock:
    var col = 0
    while col < g.lang.markdown.fenceBaseCol and g.buf[result] in {' ', '\t'}:
      col =
        if g.buf[result] == '\t':
          (col div 4 + 1) * 4
        else:
          col + 1
      inc(result)

proc takeMarkerRest(g: var GeneralTokenizer, position: int) =
  ## At the start of a line a `\` continuation carried a heredoc's end marker
  ## on to: read it again with this line joined.
  let carried = g.lang.shell.markerText
  if carried.len > 0 and (position == 0 or g.buf[position - 1] == '\n'):
    g.takeMarker(
      carried[0], carried[1 ..^ 1] & g.lineText(g.lineContentStart(position)), 0
    )

proc carriedMarkerEnd*(g: GeneralTokenizer, position: int): int =
  ## End of a heredoc marker carried onto the line at `position` by a `\`
  ## continuation, or -1. Call before reading the line.
  let carried = g.lang.shell.markerText
  if carried.len == 0 or (position > 0 and g.buf[position - 1] != '\n'):
    return -1
  let first = g.lineContentStart(position)
  let m = scanMarker(carried[1 ..^ 1] & g.lineText(first), 0, g.markerStops)
  first + m.len - (carried.len - 1)

proc heredocLine(g: var GeneralTokenizer, position: int): int =
  ## A line of a heredoc's body from its start at `position`, with its line
  ## break; or its end marker, which closes the heredoc.
  result = position
  if g.buf[result] == '\0':
    g.kind = gtEof
    return
  var lineEnd = result
  while g.buf[lineEnd] notin {'\0', '\n'}:
    inc(lineEnd)
  var
    first = g.lineContentStart(result)
    last = lineEnd
  if g.lang.shell.heredocMarker[0] in TabsPrefixes:
    while g.buf[first] == '\t':
      inc(first)
  if last > first and g.buf[last - 1] == '\r':
    dec(last)
  let marker = g.lang.shell.heredocMarker[1 ..^ 1]
  var ends = last - first >= marker.len
  for i in 0 ..< marker.len:
    if not ends:
      break
    ends = g.buf[first + i] == marker[i]
  let markerEnd = first + marker.len
  if ends and markerEnd < last and marker.len == 0:
    ends = false
  elif ends and markerEnd < last:
    # In a command substitution, the substitution's end may follow the marker.
    let contexts = g.lang.shell.contexts
    ends =
      (g.buf[markerEnd] == ')' and '(' in contexts) or
      (g.buf[markerEnd] == '`' and '`' in contexts)
  if ends:
    g.kind = gtKeyword
    g.state = gtNone
    g.lang.shell.heredocMarker = ""
    result = markerEnd
    if result == position:
      # The empty line that ends an empty marker's body.
      result =
        if g.buf[lineEnd] == '\n':
          lineEnd + 1
        else:
          lineEnd
  else:
    g.kind = gtLongStringLit
    result =
      if g.buf[lineEnd] == '\n':
        lineEnd + 1
      else:
        lineEnd

const StringContexts = {'"', '\'', '$'}

proc inString(g: GeneralTokenizer): bool =
  let contexts = g.lang.shell.contexts
  contexts.len > 0 and contexts[^1] in StringContexts

proc inSubstitution(g: GeneralTokenizer): bool =
  ## Inside a command or parameter substitution, where parentheses, braces and
  ## backquotes are tracked.
  let contexts = g.lang.shell.contexts
  contexts.len > 0 and contexts[^1] notin StringContexts

proc inExpansion(g: GeneralTokenizer): bool =
  ## Directly inside a `${ }` parameter expansion, where no command starts.
  let contexts = g.lang.shell.contexts
  contexts.len > 0 and contexts[^1] == 'e'

proc popContext(g: var GeneralTokenizer) =
  g.lang.shell.contexts.setLen(g.lang.shell.contexts.len - 1)
  g.state = if g.inString: gtStringLit else: gtNone

proc closeContext(g: var GeneralTokenizer, openers, leftOpen: set[char]): bool =
  ## Close the innermost context in `openers`, with any `leftOpen` ones above
  ## it, which end with it.
  let contexts = g.lang.shell.contexts
  var i = contexts.high
  while i >= 0 and contexts[i] in leftOpen:
    dec(i)
  if i < 0 or contexts[i] notin openers:
    return false
  g.lang.shell.contexts.setLen(i + 1)
  g.popContext()
  true

proc atCommandStart(g: GeneralTokenizer, position: int): bool =
  ## Whether a word at `position` is where a command starts.
  var p = position
  while p > 0 and g.buf[p - 1] in {' ', '\t'}:
    dec(p)
  if p == 0 or g.buf[p - 1] in {'\n', '\r', ';', '&', '|', '(', ')', '{', '`', '!'}:
    return true
  var word = ""
  while p > 0 and g.buf[p - 1] in {'a' .. 'z'}:
    dec(p)
    word.insert($g.buf[p])
  (p == 0 or g.buf[p - 1] in wsChars + {';', '&', '|', '(', '{', '`'}) and
    word in ["then", "do", "else", "elif", "if", "while", "until"]

proc skipRune(g: GeneralTokenizer, position: int): int =
  ## Past the character at `position`, a whole UTF-8 sequence.
  result = position + 1
  while g.buf[result] in {'\x80' .. '\xBF'}:
    inc(result)

proc isEscaped(g: GeneralTokenizer, position: int): bool =
  ## Whether an odd run of backslashes comes right before `position`.
  var p = position
  while p > 0 and g.buf[p - 1] == '\\':
    dec(p)
  (position - p) mod 2 == 1

proc startsExpansion*(g: GeneralTokenizer, position: int): bool =
  ## Whether the `$` at `position` starts an expansion: not escaped and not
  ## the second `$` of the process-ID parameter `$$`. Bash and Zsh.
  if position < 0 or g.buf[position] != '$':
    return false
  var first = position
  while first > 0 and g.buf[first - 1] == '$':
    dec(first)
  var count = position - first + 1
  if g.isEscaped(first):
    dec(count)
  count mod 2 == 1

proc flagsEnd(g: GeneralTokenizer, position: int): int =
  ## Position past the `)` of Zsh `${(...)name}` flags whose `(` is at
  ## `position`, or -1 if they do not close on this line. Flag arguments may
  ## be bracketed and may contain `)`, e.g. `(s.).)`.
  if position < 2 or g.buf[position] != '(' or g.buf[position - 1] != '{' or
      not g.startsExpansion(position - 2):
    return -1
  const lineEnds = {'\0', '\n', '\r'}
  var p = position + 1
  defer:
    noteLookahead(g.buf, position, p)
  while g.buf[p] notin lineEnds:
    let flag = g.buf[p]
    inc(p)
    if flag == ')':
      return p
    let arguments =
      case flag
      of 'g', 'j', 's', 'Z', '_', 'I': 1
      of 'l', 'r': 3
      else: 0
    let opening = g.buf[p]
    let closing =
      case opening
      of '(': ')'
      of '[': ']'
      of '{': '}'
      of '<': '>'
      else: opening
    for i in 1 .. arguments:
      # Only the first is required, and `)` closes the flags without it.
      if g.buf[p] in lineEnds or g.buf[p] != opening or opening == ')':
        break
      inc(p)
      while g.buf[p] != closing:
        if g.buf[p] in lineEnds:
          return -1
        inc(p)
      inc(p)
  -1

proc expandsNameAt*(g: GeneralTokenizer, position: int, dialect: ShellDialect): bool =
  ## Whether the name at `position` follows an expanding `$`, including Bash
  ## `${#`/`${!` and Zsh flags (`${(...)}`, `$+`, `^`, `=`, `~`).
  let braced = g.inExpansion
  var p = position - 1
  case dialect
  of sdZsh:
    if p >= 0 and g.buf[p] in {'#', '+'}:
      dec(p)
    while p >= 0 and g.buf[p] in {'^', '=', '~'}:
      dec(p)
    if braced and p >= 0 and g.buf[p] == ')':
      let past = p + 1
      while p >= 0 and g.flagsEnd(p) != past:
        dec(p)
      dec(p)
  of sdShell:
    if braced and p > 0 and g.buf[p] in {'#', '!'} and g.buf[p - 1] == '{':
      dec(p)
  of sdFish:
    discard
  if braced and p >= 0 and g.buf[p] == '{':
    dec(p)
  g.startsExpansion(p)

proc inExpandingHeredoc*(g: GeneralTokenizer): bool =
  ## Whether the lexer is in an unquoted heredoc body, where `$` expands.
  g.state == gtLongStringLit and g.lang.shell.heredocMarker.len > 0 and
    g.lang.shell.markerText.len == 0 and
    g.lang.shell.heredocMarker[0] notin QuotedPrefixes

proc heredocMarkerEnd*(g: GeneralTokenizer, position: int): int =
  ## End of the heredoc end marker opened by `<<` at `position`, or -1 if none
  ## (including inside a `${ }`).
  let p =
    if g.inExpansion:
      -1
    else:
      g.markerStart(position)
  if p < 0:
    return -1
  let m = scanMarker(g.buf, p, g.markerStops)
  p + m.len

proc startsWord(g: GeneralTokenizer, position: int, boundary: set[char]): bool =
  ## Whether a word starts at `position`: after a line break, an unescaped
  ## `boundary` character, or the backquote that opens a substitution. A line
  ## break is one even after a `\` continuation, as the line's own state cannot
  ## tell.
  let contexts = g.lang.shell.contexts
  position == 0 or g.buf[position - 1] in {'\n', '\r'} or
    (g.buf[position - 1] in boundary and not g.isEscaped(position - 1)) or
    (g.buf[position - 1] == '`' and contexts.len > 0 and contexts[^1] == '`')

proc quotedPart(g: var GeneralTokenizer, position: int): int =
  ## A piece of the Bash/Zsh string the innermost context opened, from
  ## `position`: up to its closing quote, an escape, the start of a command
  ## substitution, or a line break, after which the string goes on.
  const hexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
  result = position
  g.kind = gtStringLit
  g.state = gtStringLit
  let
    quote = g.lang.shell.contexts[^1]
    closing = if quote == '"': '"' else: '\''
  while true:
    let c = g.buf[result]
    if c == '\0':
      if result == g.start:
        g.kind = gtEof
      return
    elif c == '\n':
      return result + 1
    elif c == closing:
      g.popContext()
      return result + 1
    elif quote == '"' and (
      c == '`' or
      (c == '$' and g.buf[result + 1] in {'(', '{'} and g.startsExpansion(result))
    ):
      if result > g.start:
        return
      g.kind = gtOperator
      g.state = gtNone
      if c == '`':
        g.lang.shell.contexts.add '`'
        return result + 1
      if g.buf[result + 1] == '{':
        g.lang.shell.contexts.add 'e'
        return result + 2
      g.lang.shell.contexts.add '('
      if g.buf[result + 2] == '(':
        # `$((`: arithmetic inside the substitution.
        g.lang.shell.contexts.add 'a'
        return result + 3
      return result + 2
    elif c == '\\' and quote == '$':
      if result > g.start:
        return
      g.kind = gtEscapeSequence
      inc(result)
      case g.buf[result]
      of 'x', 'X':
        inc(result)
        if g.buf[result] in hexChars:
          inc(result)
        if g.buf[result] in hexChars:
          inc(result)
      of '0' .. '7':
        while g.buf[result] in {'0' .. '7'}:
          inc(result)
      of 'u', 'U':
        let digits = if g.buf[result] == 'u': 4 else: 8
        inc(result)
        for _ in 1 .. digits:
          if g.buf[result] notin hexChars:
            break
          inc(result)
      of 'c':
        # `\cX`: a control character, named by the character after it.
        inc(result)
        if g.buf[result] notin {'\0', '\n', '\r', '\''}:
          result = g.skipRune(result)
      of '\0':
        discard
      else:
        result = g.skipRune(result)
      return
    elif c == '\\' and quote == '"' and
        g.buf[result + 1] in {'$', '`', '"', '\\', '\r', '\n'}:
      # Only these are escapes in a double quoted string.
      if result > g.start:
        return
      g.kind = gtEscapeSequence
      inc(result, 2)
      if g.buf[result - 1] == '\r' and g.buf[result] == '\n':
        inc(result)
      return
    elif c == '\\' and quote == '"' and g.buf[result + 1] != '\0':
      inc(result, 2)
    else:
      inc(result)

proc subscriptAt(g: GeneralTokenizer, position: int): bool =
  ## Whether the `[` at `position` opens a `name[` subscript, whose index is
  ## arithmetic: right after a name, and closed on its line.
  if position == 0 or g.buf[position - 1] notin {
    'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_'
  }:
    return false
  var
    p = position + 1
    depth = 1
  defer:
    noteLookahead(g.buf, position, p)
  while g.buf[p] notin {'\0', '\n', '\r'}:
    case g.buf[p]
    of '[':
      inc(depth)
    of ']':
      dec(depth)
      if depth == 0:
        return true
    else:
      discard
    inc(p)
  false

const
  ShellOperators = [
    "<<<", "<<-", "&>>", "<&-", ">&-", "<<", "<>", "<&", ">>", ">|", ">&", "&>", "&&",
    "||", "|&", "+=", "<", ">", "&", "|", "=",
  ] ## The operators among a command's words, longest first.
  ZshOperators = [
    ">>&|", ">>&!", "&>>|", "&>>!", ">>|", ">>!", ">&|", ">&!", "&>|", "&>!", ">>&",
    ">!", "&|", "&!",
  ] ## Zsh's operators on top of `ShellOperators`, longest first.
  TestOperators = ["=~", "!=", "==", "!"]
    ## Operators only as a word of their own: `[[ $a=~b ]]` tests one word.
  SpecialParameters = {'?', '#', '$', '!', '@', '*', '-'}
  WordChars = opChars - {'\\', '.', ':'}
    ## What goes on a word's plain run; `.` and `:` stay punctuation.

proc startsAt(g: GeneralTokenizer, position: int, text: string): bool =
  for i, c in text:
    if g.buf[position + i] != c:
      return false
  true

proc operatorAt(g: GeneralTokenizer, position: int, dialect: ShellDialect): int =
  ## The length of the operator at `position` among a command's words, or 0.
  ## `$` takes a special parameter's character with it.
  if g.buf[position] == '$':
    return if g.buf[position + 1] in SpecialParameters: 2 else: 1
  if g.buf[position] notin {'<', '>', '&', '|', '=', '+', '!'}:
    return 0
  if g.startsWord(position, wsChars + {';', '|', '&', '('}):
    for op in TestOperators:
      if g.startsAt(position, op) and
          g.buf[position + op.len] in wsChars + {'\0', ';', '|', '&', ')', '`'}:
        return op.len
  if dialect == sdZsh:
    for op in ZshOperators:
      if g.startsAt(position, op):
        return op.len
  for op in ShellOperators:
    if g.startsAt(position, op):
      return op.len
  0

proc shellLikeNextToken*(g: var GeneralTokenizer, dialect: ShellDialect) =
  ## Shared Bash/Zsh/Fish tokenizer. `dialect` selects the rules that differ
  ## between the three: the keyword set, whether numeric literals are highlighted
  ## (Fish does not), the token class of `[` `]` `{` `}` (Fish punctuation vs.
  ## keyword), single-quoted-string escape handling, the `$var` special variable
  ## (Fish only), and what is an operator. Fish excludes `/`, `-` and `$` from
  ## its operator runs; Bash and Zsh read C-like operator runs only in
  ## arithmetic and `${ }`, and elsewhere only the operators `operatorAt` knows.
  const
    hexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
    symChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '\x80' .. '\xFF'}
  var pos = g.pos
  g.start = g.pos
  g.takeMarkerRest(pos)
  if g.state == gtLongStringLit and g.lang.shell.heredocMarker.len == 0:
    # Not a state this lexer leaves, as one carried over from another language.
    g.state = gtNone
  if g.state == gtLongStringLit:
    pos = g.heredocLine(pos)
  elif dialect != sdFish and g.inString:
    pos = g.quotedPart(pos)
  elif g.state == gtStringLit and g.buf[pos] notin {'\0', '\r', '\n'}:
    g.kind = gtStringLit
    while true:
      case g.buf[pos]
      of '\\':
        if dialect == sdFish and pos > g.start:
          # Return accumulated string content first; handle escape next call.
          break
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
      else:
        inc(pos)
  else:
    # A Fish string resume landing directly on EOL/EOF has no content left
    # (an escape consumed up to the newline). Fish strings are line-bounded,
    # so end it: reset to gtNone and tokenize the terminator normally instead
    # of emitting an empty gtStringLit token.
    g.state = gtNone
    case g.buf[pos]
    of ' ', '\t' .. '\r':
      g.kind = gtWhitespace
      if g.lang.shell.heredocMarker.len > 0:
        # A heredoc's body starts on the next line.
        while g.buf[pos] in {' ', '\t' .. '\r'} - {'\n'}:
          inc(pos)
        if g.buf[pos] == '\n':
          inc(pos)
          g.state = gtLongStringLit
      else:
        while g.buf[pos] in {' ', '\t' .. '\r'}:
          inc(pos)
    of '#':
      # Zsh reads `(#i)` as a glob flag.
      let boundary =
        wsChars + {';', '|', '&', ')', '<', '>'} + (if dialect == sdZsh: {}
        else: {'('})
      if not g.inExpansion and g.startsWord(pos, boundary):
        pos = g.lexHash(pos, flagsShell)
        if '`' in g.lang.shell.contexts:
          # A backquoted substitution's text ends at its backquote, and so does
          # a comment in it.
          for i in g.start ..< pos:
            if g.buf[i] == '`':
              pos = i
              break
      else:
        # Only a word's first `#` starts a comment: not `$#`, `${#x}` or `10#7`.
        inc(pos)
        g.kind = gtPunctuation
    of 'a' .. 'z', 'A' .. 'Z', '_', '\x80' .. '\xFF':
      var id = ""
      while g.buf[pos] in symChars:
        add(id, g.buf[pos])
        inc(pos)
      if isShellLikeKeyword(dialect, id):
        g.kind = gtKeyword
      else:
        g.kind = gtIdentifier
      if dialect != sdFish and g.inSubstitution and not g.inExpansion and
          g.buf[pos] in wsChars + {'\0', ';', '&', '|', ')', '`'}:
        # In a substitution, a `case` pattern's `)` must not close it. Not
        # `case=1`, an assignment.
        if id == "case" and g.atCommandStart(g.start):
          g.lang.shell.contexts.add 'c'
        elif id == "esac" and g.atCommandStart(g.start):
          discard g.closeContext({'c'}, {'{', 'p', 'e'})
    of '0' .. '9':
      pos = g.scanRadixNumber(pos)
      if g.buf[pos] in {'A' .. 'Z', 'a' .. 'z'}:
        inc(pos)
      if dialect == sdFish:
        # Fish does not highlight numeric literals; the scan above only advances
        # past the digits.
        g.kind = gtNone
    of '\"', '\'':
      if dialect != sdFish:
        # A string goes on across lines, one token per line, so a line's
        # entering state says it starts inside the string.
        # `$'` opens an ANSI-C string, but not after the `$$` variable.
        g.lang.shell.contexts.add(
          if g.buf[pos] == '\'' and g.startsExpansion(pos - 1):
            '$'
          else:
            g.buf[pos]
        )
        pos = g.quotedPart(pos + 1)
      elif g.buf[pos] == '\"':
        inc(pos)
        g.kind = gtStringLit
        # Line-bounded: the resume path also ends the string at EOL, so a
        # multi-line string never becomes one token whose interior line boundary
        # state (gtNone) breaks incremental resume.
        pos = g.scanStringBody(pos, '\"')
      else:
        inc(pos)
        g.kind = gtStringLit
        # Fish single-quoted strings do not support escape sequences.
        while true:
          case g.buf[pos]
          of '\0', '\r', '\n':
            break
          of '\'':
            inc(pos)
            break
          else:
            inc(pos)
    of '(', ')', ':', ',', ';', '.':
      let flags =
        if dialect == sdZsh and g.inExpansion:
          g.flagsEnd(pos)
        else:
          -1
      if flags >= 0:
        # Read the flags as one token; their delimiters open no contexts.
        pos = flags - 1
      elif dialect != sdFish:
        # Track `((` / `$((` arithmetic by its parentheses, and command
        # substitutions.
        if g.buf[pos] == '(':
          # `$(`, or a `<(` / `>(` (Zsh: `=(` starting a word) process
          # substitution outside arithmetic.
          let substitution =
            g.startsExpansion(pos - 1) or (
              pos > 0 and not g.isEscaped(pos - 1) and (
                not g.inArithmetic and (
                  g.buf[pos - 1] in {'<', '>'} or (
                    dialect == sdZsh and g.buf[pos - 1] == '=' and
                    (pos == 1 or g.buf[pos - 2] in wsChars + {';', '|', '&', '(', '`'})
                  )
                )
              )
            )
          if substitution:
            g.lang.shell.contexts.add '('
            if g.buf[pos - 1] == '$' and g.buf[pos + 1] == '(':
              # `$((`: arithmetic inside the substitution.
              inc(pos)
              g.lang.shell.contexts.add 'a'
          elif g.inArithmetic or g.buf[pos + 1] == '(':
            g.lang.shell.contexts.add 'a'
          elif g.inSubstitution:
            g.lang.shell.contexts.add 'p'
        elif g.buf[pos] == ')':
          discard g.closeContext({'p', '(', 'a'}, {'{', '['})
      inc(pos)
      g.kind = gtPunctuation
    of '[', ']', '{', '}':
      if dialect != sdFish:
        # `$[ ]` is arithmetic too; brackets inside arithmetic nest with it.
        if g.buf[pos] == '[':
          if g.inArithmetic or g.startsExpansion(pos - 1) or g.subscriptAt(pos):
            g.lang.shell.contexts.add '['
        elif g.buf[pos] == ']':
          discard g.closeContext({'['}, {'a'})
        # And `${ }`, whose quotes nest.
        elif g.buf[pos] == '{':
          if g.startsExpansion(pos - 1):
            g.lang.shell.contexts.add 'e'
          elif g.inSubstitution and not g.inExpansion:
            g.lang.shell.contexts.add '{'
        elif g.buf[pos] == '}':
          discard g.closeContext({'{', 'e'}, {'p', 'a', '['})
      inc(pos)
      # Fish treats brackets/braces as punctuation; Bash/Zsh list them as
      # keywords (e.g. the `[` test builtin and `{ }` grouping).
      g.kind = if dialect == sdFish: gtPunctuation else: gtKeyword
    of '\0':
      g.kind = gtEof
    else:
      case dialect
      of sdFish:
        if g.buf[pos] == '$':
          inc(pos)
          if g.buf[pos] in {'A' .. 'Z', 'a' .. 'z', '_', '\x80' .. '\xFF'}:
            g.kind = gtSpecialVar
            while g.buf[pos] in symChars:
              inc(pos)
          else:
            g.kind = gtOperator
        elif g.buf[pos] in opChars - {'/', '-', '$'}:
          g.kind = gtOperator
          while g.buf[pos] in opChars - {'/', '-', '$'}:
            inc(pos)
        else:
          inc(pos)
          g.kind = gtNone
      of sdShell, sdZsh:
        if g.buf[pos] == '\\':
          # A backslash quotes the next character; before a line break it
          # continues the command, so a heredoc's body starts after it.
          g.kind = gtOperator
          inc(pos)
          if g.buf[pos] == '\r' and g.buf[pos + 1] == '\n':
            inc(pos, 2)
          elif g.buf[pos] != '\0':
            pos = g.skipRune(pos)
        elif g.buf[pos] in opChars and (g.inArithmetic or g.inExpansion):
          g.kind = gtOperator
          while g.buf[pos] in opChars - {'\\'}:
            inc(pos)
        elif (let length = g.operatorAt(pos, dialect); length > 0):
          g.kind = gtOperator
          g.noteHeredoc(pos)
          inc(pos, length)
        elif g.buf[pos] in opChars:
          # Part of a word: a path, an option or a glob.
          g.kind = gtNone
          inc(pos)
          while g.buf[pos] in WordChars and g.operatorAt(pos, dialect) == 0:
            inc(pos)
        else:
          if g.buf[pos] == '`' and not g.closeContext({'`'}, {'{', 'p', 'a', '['}):
            g.lang.shell.contexts.add '`'
          inc(pos)
          g.kind = gtNone
  g.length = pos - g.pos
  if g.kind != gtEof and g.length <= 0:
    assert false, "shellLikeNextToken: produced an empty token"
  g.pos = pos
