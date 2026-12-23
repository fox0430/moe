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
  "elif", "else", "enable", "esac", "eval", "exec", "exit", "export", "false", "fc",
  "fg", "fi", "for", "function", "getopts", "hash", "help", "history", "if", "in",
  "jobs", "kill", "let", "local", "login", "logout", "newgrp", "popd", "print",
  "printf", "pushd", "pwd", "read", "readonly", "return", "select", "set", "shift",
  "shopt", "source", "stop", "suspend", "test", "then", "time", "times", "trap", "true",
  "type", "typeset", "ulimit", "umask", "unalias", "unset", "until", "wait", "whence",
  "while", "{", "}",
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

const
  BashBuiltins = [
    ".", ":", "[", "alias", "bg", "bind", "break", "builtin", "caller", "cd", "command",
    "compgen", "complete", "compopt", "continue", "declare", "dirs", "disown", "echo",
    "enable", "eval", "exec", "exit", "export", "false", "fc", "fg", "getopts", "hash",
    "help", "history", "jobs", "kill", "let", "local", "logout", "mapfile", "popd",
    "printf", "pushd", "pwd", "read", "readarray", "readonly", "return", "set", "shift",
    "shopt", "source", "suspend", "test", "times", "trap", "true", "type", "typeset",
    "ulimit", "umask", "unalias", "unset", "wait",
  ] ## What Bash 5.3's `compgen -b` lists.
  ZshBuiltins = [
    "-", ".", ":", "[", "alias", "autoload", "bg", "bindkey", "break", "builtin", "bye",
    "cd", "chdir", "command", "compadd", "comparguments", "compcall", "compctl",
    "compdef", "compdescribe", "compfiles", "compgroups", "compinit", "compquote",
    "compset", "comptags", "comptry", "compvalues", "continue", "declare", "dirs",
    "disable", "disown", "echo", "echotc", "echoti", "emulate", "enable", "eval",
    "exec", "exit", "export", "false", "fc", "fg", "float", "functions", "getln",
    "getopts", "hash", "history", "integer", "jobs", "kill", "let", "limit", "local",
    "log", "logout", "noglob", "popd", "print", "printf", "private", "pushd", "pushln",
    "pwd", "r", "read", "readonly", "rehash", "return", "sched", "set", "setopt",
    "shift", "source", "suspend", "test", "times", "trap", "true", "ttyctl", "type",
    "typeset", "ulimit", "umask", "unalias", "unfunction", "unhash", "unlimit", "unset",
    "unsetopt", "vared", "wait", "whence", "where", "which", "zcompile", "zformat",
    "zle", "zmodload", "zparseopts", "zregexparse", "zstyle",
  ] ## Zsh 5.9's `builtins`, and the functions that set completion up.
  BashArrayBuiltins = ["alias", "eval", "let"]
    ## Builtins that are not reserved, yet take `NAME=(...)` over lines in Bash.

proc isBuiltin(dialect: ShellDialect, word: string): bool =
  case dialect
  of sdShell:
    isKeyword(BashBuiltins, word) >= 0
  of sdZsh:
    isKeyword(ZshBuiltins, word) >= 0
  of sdFish:
    false

type ShellReservedWord* =
  tuple[word: string, slots: set[WordRole], next: SlotRole, dialects: set[ShellDialect]]

const
  CommandSlots = {wrCommand, wrCoproc, wrTime, wrEnded, wrLoopBody}
    ## Where every reserved word is one.
  PrefixedSlots = CommandSlots + {wrPrefixed} ## Where a declaration builtin is one.
  Both = {sdShell, sdZsh}

const ShellReserved*: seq[ShellReservedWord] = @[
  ("if", CommandSlots, wrCommand, Both),
  ("then", CommandSlots, wrCommand, Both),
  ("else", CommandSlots, wrCommand, Both),
  ("elif", CommandSlots, wrCommand, Both),
  ("while", CommandSlots, wrCommand, Both),
  ("until", CommandSlots, wrCommand, Both),
  ("do", CommandSlots + {wrLoopIn}, wrCommand, Both),
  ("!", CommandSlots, wrCommand, Both),
  ("time", CommandSlots, wrTime, Both),
  ("-p", {wrTime}, wrTime, {sdShell}),
  ("--", {wrTime}, wrTime, {sdShell}),
  ("coproc", CommandSlots, wrCoproc, {sdShell}),
  ("coproc", CommandSlots, wrCommand, {sdZsh}),
  ("{", CommandSlots, wrCommand, Both),
  ("{", {wrCaseIn}, wrPattern, {sdZsh}),
  ("in", {wrCaseIn}, wrPattern, Both),
  ("in", {wrLoopIn, wrLoopBody}, wrArgument, Both),
  ("fi", CommandSlots, wrEnded, Both),
  ("done", CommandSlots, wrEnded, Both),
  ("esac", CommandSlots + {wrPattern}, wrEnded, Both),
  ("}", CommandSlots, wrEnded, {sdShell}),
  # Zsh takes a lone `}` as one anywhere (IGNORE_CLOSE_BRACES unset).
  (
    "}",
    PrefixedSlots + {
      wrArgument, wrDeclaration, wrPattern, wrAlternative, wrFunctionName
    },
    wrEnded,
    {sdZsh},
  ),
  ("[[", CommandSlots, wrTestTerm, Both),
  ("for", CommandSlots, wrLoopName, Both),
  ("select", CommandSlots, wrLoopName, Both),
  ("case", CommandSlots, wrCaseWord, Both),
  ("function", CommandSlots, wrFunctionName, Both),
  # Zsh's `function [ -T ] name ... [ () ] { list }`.
  ("-T", {wrFunctionName}, wrFunctionName, {sdZsh}),
  ("{", {wrFunctionName}, wrCommand, {sdZsh}),
  # The declaration builtins count as reserved, as in Helix.
  ("declare", PrefixedSlots, wrDeclaration, Both),
  ("export", PrefixedSlots, wrDeclaration, Both),
  ("local", PrefixedSlots, wrDeclaration, Both),
  ("readonly", PrefixedSlots, wrDeclaration, Both),
  ("typeset", PrefixedSlots, wrDeclaration, Both),
  ("unset", PrefixedSlots, wrArgument, Both),
  ("foreach", CommandSlots, wrLoopName, {sdZsh}),
  ("noglob", PrefixedSlots, wrPrefixed, {sdZsh}),
  ("nocorrect", PrefixedSlots, wrPrefixed, {sdZsh}),
  ("always", {wrEnded}, wrCommand, {sdZsh}),
  ("repeat", CommandSlots, wrRepeatCount, {sdZsh}),
  ("end", CommandSlots, wrArgument, {sdZsh}),
  ("float", PrefixedSlots, wrDeclaration, {sdZsh}),
  ("integer", PrefixedSlots, wrDeclaration, {sdZsh}),
  # Once `zsh/param/private` is loaded.
  ("private", PrefixedSlots, wrDeclaration, {sdZsh}),
]
  ## The reserved words, the slots each is one in, and what the word after
  ## each is.

func shellLeads*(dialect: ShellDialect, nexts: set[WordRole]): seq[string] =
  ## The reserved words of `dialect` a word of `nexts` follows, but `{`, `!`
  ## and the options of `time`.
  for r in ShellReserved:
    if dialect in r.dialects and r.next in nexts and r.word[0] notin {'-', '!'} and
        r.word != "{" and r.word notin result:
      result.add r.word

proc reservedWord(
    dialect: ShellDialect, slot: SlotRole, word: string
): tuple[reserved: bool, next: SlotRole] =
  ## Whether `word` is reserved in `slot`, and what the word after it is.
  let slots =
    if dialect == sdZsh and slot == wrLoopIn:
      # A loop's body may follow its names: `for i if ...`.
      {wrLoopIn, wrLoopBody}
    else:
      {WordRole(slot)}
  for r in ShellReserved:
    if r.word == word and slots * r.slots != {} and dialect in r.dialects:
      return (true, r.next)
  (false, wrArgument)

type
  SlotStep = tuple[word: WordRole, next, lineBreak, semicolon, separator: SlotRole]
    ## In a slot: what a word that is not reserved is, and the slot after it,
    ## after a line break, after a `;` and after another separator.
  SlotSteps = array[sdShell .. sdZsh, array[SlotRole, SlotStep]]

const ShellSlots: SlotSteps = [
  sdShell: [
    wrCommand: (wrCommand, wrArgument, wrCommand, wrCommand, wrCommand),
    wrPrefixed: (wrCommand, wrArgument, wrCommand, wrCommand, wrCommand),
    wrArgument: (wrArgument, wrArgument, wrCommand, wrCommand, wrCommand),
    wrDeclaration: (wrArgument, wrDeclaration, wrCommand, wrCommand, wrCommand),
    wrLoopName: (wrLoopName, wrLoopIn, wrLoopName, wrCommand, wrCommand),
    wrLoopIn: (wrArgument, wrArgument, wrLoopBody, wrCommand, wrCommand),
    wrLoopBody: (wrCommand, wrArgument, wrLoopBody, wrCommand, wrCommand),
    wrCaseWord: (wrCaseWord, wrCaseIn, wrCaseWord, wrCommand, wrCommand),
    # A `case` not finished yet: the word starts a command.
    wrCaseIn: (wrCommand, wrArgument, wrCaseIn, wrCommand, wrCommand),
    wrPattern: (wrPattern, wrPattern, wrPattern, wrCommand, wrCommand),
    wrAlternative: (wrPattern, wrPattern, wrAlternative, wrCommand, wrCommand),
    wrFunctionName: (wrFunctionName, wrCommand, wrFunctionName, wrCommand, wrCommand),
    wrCoproc: (wrCommand, wrArgument, wrCommand, wrCommand, wrCommand),
    wrTime: (wrCommand, wrArgument, wrCommand, wrCommand, wrCommand),
    wrEnded: (wrArgument, wrArgument, wrCommand, wrCommand, wrCommand),
    wrRepeatCount: (wrArgument, wrArgument, wrCommand, wrCommand, wrCommand),
    wrTestTerm: (wrArgument, wrArgument, wrCommand, wrCommand, wrCommand),
  ],
  sdZsh: [
    wrCommand: (wrCommand, wrArgument, wrCommand, wrCommand, wrCommand),
    wrPrefixed: (wrCommand, wrArgument, wrCommand, wrCommand, wrCommand),
    wrArgument: (wrArgument, wrArgument, wrCommand, wrCommand, wrCommand),
    wrDeclaration: (wrArgument, wrDeclaration, wrCommand, wrCommand, wrCommand),
    wrLoopName: (wrLoopName, wrLoopIn, wrLoopName, wrCommand, wrCommand),
    # Zsh takes more names: `for a b (x y)`, `for a b in x y`.
    wrLoopIn: (wrLoopName, wrLoopIn, wrLoopBody, wrCommand, wrCommand),
    wrLoopBody: (wrCommand, wrArgument, wrLoopBody, wrCommand, wrCommand),
    wrCaseWord: (wrCaseWord, wrCaseIn, wrCaseWord, wrCommand, wrCommand),
    # Zsh takes a `;` before the `in`.
    wrCaseIn: (wrCommand, wrArgument, wrCaseIn, wrCaseIn, wrCommand),
    wrPattern: (wrPattern, wrPattern, wrPattern, wrCommand, wrCommand),
    wrAlternative: (wrPattern, wrPattern, wrAlternative, wrCommand, wrCommand),
    # Zsh defines more at once, and a body may start on the next line:
    # `function a b { list }`.
    wrFunctionName: (wrFunctionName, wrFunctionName, wrCommand, wrCommand, wrCommand),
    wrCoproc: (wrCommand, wrArgument, wrCommand, wrCommand, wrCommand),
    wrTime: (wrCommand, wrArgument, wrCommand, wrCommand, wrCommand),
    wrEnded: (wrArgument, wrArgument, wrCommand, wrCommand, wrCommand),
    wrRepeatCount: (wrArgument, wrCommand, wrCommand, wrCommand, wrCommand),
    wrTestTerm: (wrArgument, wrArgument, wrCommand, wrCommand, wrCommand),
  ],
]
  ## Every slot has a row, so a new one is settled here. A frame of words
  ## (`FrameActs`) takes a separator first.

type
  FrameToken = enum
    ## What may go on or end a frame of words.
    ftLineBreak
    ftPipe ## `|`
    ftAnd ## `&&`
    ftOr ## `||`
    ftSemicolon
    ftArmEnd ## `;;`, `;&`, `;;&` and `;|`
    ftAmpersand ## `&`, `|&`, `&|` and `&!`
    ftRedirect

  FrameAct = enum
    faText ## The token is text of the word at hand.
    faGoOn ## The frame goes on: the token ends a word, or is the frame's own.
    faDrop
      ## The shell rejects the token there: the frame is dropped, and the
      ## token read as outside it.
    faTermBreak
      ## A line break goes on only where a term starts, or before a line that
      ## starts with `]]`, `&&`, `||` or `)`.

  FrameActs = array[sdShell .. sdZsh, array[FrameToken, FrameAct]]

const
  ArrayActs: FrameActs = [
    sdShell: [faGoOn, faDrop, faDrop, faDrop, faDrop, faDrop, faDrop, faDrop],
    sdZsh: [faGoOn, faDrop, faDrop, faDrop, faGoOn, faDrop, faDrop, faDrop],
  ] ## An array's or a Zsh loop's `(` list. Zsh reads a `;` in it as a blank.
  TestActs: FrameActs = [
    sdShell: [faTermBreak, faGoOn, faGoOn, faGoOn, faDrop, faDrop, faDrop, faGoOn],
    sdZsh: [faGoOn, faGoOn, faGoOn, faGoOn, faDrop, faDrop, faDrop, faGoOn],
  ]
    ## A `[[ ]]` and the parentheses around its terms. A `|` may be part of a
    ## `=~` regex; `<` and `>` compare.
  GroupActs: FrameActs = [
    sdShell: [faDrop, faText, faText, faText, faText, faText, faText, faText],
    sdZsh: [faDrop, faText, faDrop, faText, faDrop, faDrop, faDrop, faDrop],
  ]
    ## A parenthesis within a word. Both shells take a line break in it, but
    ## one left open would take the lines below.

const
  TestFrames = {'t', 'u'} ## `[[ ]]` and the parentheses around its terms.
  WordFrames = TestFrames + {'r', 'g'}
    ## Contexts of words that take roles: with arrays and lists, and
    ## parentheses within a word.
  Transparent = {'p', 'c'} + WordFrames
    ## Contexts read as the one around them: parentheses and `case`s in a
    ## substitution and the frames of words.
  Passable = {'p', 'a', '['} + WordFrames
    ## Contexts a closer of one around them ends too when they are left open.

  ScopeBytes = 3 ## What `scopes` keeps per context.

  MaxFrameDepth* = 256
    ## Contexts open before no more of the `Transparent` and `Passable` ones are
    ## tracked, as each token may walk back over all of them.

proc scope(g: GeneralTokenizer): char =
  ## The innermost context that is not `Transparent`, or `\0`.
  let contexts = g.lang.shell.contexts
  for i in countdown(contexts.high, 0):
    if contexts[i] notin Transparent:
      return contexts[i]
  '\0'

proc inArithmetic(g: GeneralTokenizer): bool =
  ## Inside arithmetic, and not in a command substitution or a `${ }`
  ## expansion within it.
  g.scope in {'a', '['}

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

static:
  # A scope keeps a role in seven bits.
  doAssert ord(high(WordRole)) < 0x80

proc inSubstitution(g: GeneralTokenizer): bool =
  ## Inside a command or parameter substitution, where parentheses, braces and
  ## backquotes are tracked.
  g.scope notin StringContexts + {'\0'}

proc topFrame(g: GeneralTokenizer): char =
  ## The innermost context when it is one of `WordFrames`, or `\0`.
  let contexts = g.lang.shell.contexts
  if contexts.len > 0 and contexts[^1] in WordFrames:
    contexts[^1]
  else:
    '\0'

proc inExpansion(g: GeneralTokenizer): bool =
  ## Inside a `${ }` parameter expansion, where no command starts.
  g.scope == 'e'

proc takesRoles(g: GeneralTokenizer): bool =
  ## Where words take roles: where commands are, not in arithmetic or `${ }`.
  g.scope in {'\0', '(', '`'}

proc pushContext(g: var GeneralTokenizer, c: char, after: SlotRole) =
  ## Open context `c`, keeping `after`, the role to go on with once it closes,
  ## and the word it opens in. A command substitution starts commands of its
  ## own. Past `MaxFrameDepth`, only strings, substitutions and `${ }` open.
  template s(): untyped =
    g.lang.shell

  if c in Transparent + Passable and s.contexts.len >= MaxFrameDepth:
    return
  s.contexts.add c
  s.scopes.add char(ord(after) or ord(s.inBracket) shl 7)
  s.scopes.add char(ord(s.word))
  s.scopes.add char(min(s.braces + 1, 255))
  if c in {'(', '`'}:
    s.next = wrCommand
    s.inWord = false
    s.redirect = false
    s.inBracket = false

proc pushContext(g: var GeneralTokenizer, c: char) =
  g.pushContext(c, g.lang.shell.next)

proc popContext(g: var GeneralTokenizer) =
  g.lang.shell.contexts.setLen(g.lang.shell.contexts.len - 1)
  g.lang.shell.scopes.setLen(g.lang.shell.contexts.len * ScopeBytes)
  g.state = if g.inString: gtStringLit else: gtNone

proc dropFrames(g: var GeneralTokenizer, frames: set[char]) =
  ## Close the innermost contexts while they are in `frames`, unfinished. That
  ## is a guess, so in a substitution, whose end is found by counting
  ## parentheses, theirs still count.
  template s(): untyped =
    g.lang.shell

  var kept = s.contexts.len
  while kept > 0 and s.contexts[kept - 1] in frames:
    dec(kept)
  if kept == s.contexts.len:
    return
  let
    contexts = s.contexts[kept .. ^1]
    scopes = s.scopes[ScopeBytes * kept .. ^1]
  s.contexts.setLen(kept)
  s.scopes.setLen(ScopeBytes * kept)
  if g.inSubstitution:
    for i, c in contexts:
      if c notin {'t', '['}:
        s.contexts.add 'p'
        s.scopes.add scopes[ScopeBytes * i ..< ScopeBytes * (i + 1)]
  g.state = if g.inString: gtStringLit else: gtNone

proc frameAct(
    g: var GeneralTokenizer, dialect: ShellDialect, token: FrameToken
): FrameAct =
  ## What `token` does to the innermost frame, once the parentheses within a
  ## word that cannot take it are dropped; `faDrop` when there is none, as the
  ## token then acts as outside any.
  if dialect notin {sdShell, sdZsh}:
    return faDrop
  if GroupActs[dialect][token] == faDrop:
    g.dropFrames({'g'})
  case g.topFrame
  of 'g':
    GroupActs[dialect][token]
  of 'r':
    ArrayActs[dialect][token]
  of TestFrames:
    TestActs[dialect][token]
  else:
    faDrop

proc opener(g: GeneralTokenizer, openers: set[char]): int =
  ## The index of the context a closer of `openers` ends, past the `Passable`
  ## ones left open in it, or -1.
  let
    contexts = g.lang.shell.contexts
    leftOpen = Passable - openers
  result = contexts.high
  while result >= 0 and contexts[result] in leftOpen:
    dec(result)
  if result >= 0 and contexts[result] notin openers:
    result = -1

proc closeContext(g: var GeneralTokenizer, openers: set[char]): bool =
  ## Close the innermost context in `openers`, with any `Passable` ones above
  ## it, which end with it, and go on with the role it kept. A substitution
  ## and a parenthesis within a word are part of the word they opened in.
  template s(): untyped =
    g.lang.shell

  let i = g.opener(openers)
  if i < 0:
    return false
  let
    closed = s.contexts[i]
    after = ord(s.scopes[ScopeBytes * i])
    word = WordRole(ord(s.scopes[ScopeBytes * i + 1]))
    braces = ord(s.scopes[ScopeBytes * i + 2]) - 1
  s.contexts.setLen(i + 1)
  s.scopes.setLen(s.contexts.len * ScopeBytes)
  g.popContext()
  case closed
  of '(', '`':
    s.next = SlotRole(after and 0x7F)
    s.inBracket = (after and 0x80) != 0
    s.word = word
    s.braces = braces
    s.inWord = true
    s.redirect = false
  of 'r', 't', 'u':
    s.next = SlotRole(after and 0x7F)
    s.inWord = false
  of 'g':
    s.word = word
    s.inWord = true
  else:
    discard
  true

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

const
  VariableChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '\x80' .. '\xFF'}
  # Zsh's `$=x`, `$~x` and `$^x`, then `$+x` or `$#x`.
  ExpansionFlags = {'=', '~', '^'}
  LastExpansionFlags = {'+', '#'}

proc expansionFlagsAt(g: GeneralTokenizer, position: int): int =
  ## The length of Zsh's expansion flags at `position`, between a `$` and the
  ## variable's name, or 0.
  var p = position
  while g.buf[p] in ExpansionFlags:
    inc(p)
  if g.buf[p] in LastExpansionFlags:
    inc(p)
  if g.buf[p] in VariableChars:
    p - position
  else:
    0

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
        g.pushContext('`')
        return result + 1
      if g.buf[result + 1] == '{':
        g.pushContext('e')
        return result + 2
      g.pushContext('(')
      if g.buf[result + 2] == '(':
        # `$((`: arithmetic inside the substitution.
        g.pushContext('a')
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

proc subscriptEnd(g: GeneralTokenizer, dialect: ShellDialect, position: int): int =
  ## Past the `]` that closes the `[` at `position`, or -1 when its line has
  ## none. An escaped bracket does not count, nor a quoted one in Bash.
  const Seen = {'\0', '\n', '\r', '\\', '"', '\'', '[', ']'}
  var
    p = position
    depth = 0
    quote = '\0'
  defer:
    noteLookahead(g.buf, position, p)
  while true:
    while g.buf[p] notin Seen:
      inc(p)
    let c = g.buf[p]
    if c in {'\0', '\n', '\r'}:
      break
    if c == '\\' and quote != '\'':
      inc(p)
      if g.buf[p] in {'\0', '\n', '\r'}:
        break
    elif quote != '\0':
      if c == quote:
        quote = '\0'
    elif c in {'"', '\''} and dialect == sdShell:
      quote = c
    elif c == '[':
      inc(depth)
    elif c == ']':
      dec(depth)
      if depth == 0:
        return p + 1
    inc(p)
  -1

proc subscriptAt(g: GeneralTokenizer, dialect: ShellDialect, position: int): bool =
  ## Whether the `[` at `position` opens a `name[` subscript, whose index is
  ## arithmetic: right after a name, and closed on its line. Among words, only
  ## an assignment's or a `$name[`; another is a glob's, as in `x2[a-c]`.
  const NameChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_'}
  var first = position
  while first > 0 and g.buf[first - 1] in NameChars:
    dec(first)
  first < position and (
    not g.takesRoles or (g.lang.shell.inWord and g.lang.shell.word == wrAssignment) or
    g.expandsNameAt(first, dialect)
  ) and g.subscriptEnd(dialect, position) >= 0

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

proc rangeAt(g: GeneralTokenizer, position: int): int =
  ## The length of Zsh's `<1-9>` glob at `position`, its bounds optional, or 0.
  if g.buf[position] != '<':
    return 0
  var p = position + 1
  while g.buf[p] in {'0' .. '9'}:
    inc(p)
  if g.buf[p] != '-':
    return 0
  inc(p)
  while g.buf[p] in {'0' .. '9'}:
    inc(p)
  if g.buf[p] == '>':
    p + 1 - position
  else:
    0

proc rangeEndsAt(g: GeneralTokenizer, position: int): bool =
  ## Whether one of Zsh's `<1-9>` globs ends right before `position`.
  var p = position - 1
  if p < 0 or g.buf[p] != '>':
    return false
  while p > 0 and g.buf[p - 1] in {'0' .. '9', '-'}:
    dec(p)
  p > 0 and g.rangeAt(p - 1) == position - (p - 1)

proc continuationAt(g: GeneralTokenizer, position: int): bool =
  ## Whether a `\` line continuation is at `position`.
  g.buf[position] == '\\' and (
    g.buf[position + 1] == '\n' or
    (g.buf[position + 1] == '\r' and g.buf[position + 2] == '\n')
  )

proc operatorAt(g: GeneralTokenizer, position: int, dialect: ShellDialect): int =
  ## The length of the operator at `position` among a command's words, or 0.
  ## `$` takes a special parameter's character with it, or Zsh's flags.
  if g.buf[position] == '$':
    if dialect == sdZsh:
      let flags = g.expansionFlagsAt(position + 1)
      if flags > 0:
        return 1 + flags
    return if g.buf[position + 1] in SpecialParameters: 2 else: 1
  if g.buf[position] notin {'<', '>', '&', '|', '=', '+', '!'}:
    return 0
  if position == g.start and not g.lang.shell.inWord:
    for op in TestOperators:
      let after = position + op.len
      if g.startsAt(position, op) and (
        g.buf[after] in wsChars + {'\0', ';', '|', '&', ')', '`'} or
        g.continuationAt(after)
      ):
        return op.len
    if g.startsAt(position, "!(") and not g.lang.shell.redirect and g.topFrame == '\0' and
        reservedWord(dialect, g.lang.shell.next, "!").reserved:
      # Negates a subshell.
      return 1
  if dialect == sdZsh:
    for op in ZshOperators:
      if g.startsAt(position, op):
        return op.len
  for op in ShellOperators:
    if g.startsAt(position, op):
      return op.len
  0

const
  WordEnds = wsChars + {'\0', ';', '&', '|', '(', ')', '<', '>', '`'}
  MaxPlainWord = 32 ## Longer than any word the roles look for.

proc plainWordAt(g: GeneralTokenizer, position: int): string =
  ## The word from `position` on when it has no quotes, expansions or escapes
  ## and is short, or "". A `\` line continuation ends it: whether the next
  ## line goes on with the word is not looked at, as an edit there would not
  ## color this line again.
  var p = position
  while g.buf[p] notin WordEnds and not g.continuationAt(p):
    if g.buf[p] in {'"', '\'', '$', '\\'} or p - position >= MaxPlainWord:
      return ""
    inc(p)
  result = newString(p - position)
  for i in position ..< p:
    result[i - position] = g.buf[i]

proc upToBrace(word: string): string =
  ## `word` without a last `}` nothing in it opened, which Zsh takes for a word
  ## of its own: `fi` of `fi}`, but all of `a}b`.
  result = word
  if word.len > 1 and word[^1] == '}':
    var depth = 0
    for i in 0 ..< word.high:
      if word[i] == '{':
        inc(depth)
      elif word[i] == '}' and depth > 0:
        dec(depth)
    if depth == 0:
      result.setLen(word.high)

proc assignmentAt(g: GeneralTokenizer, dialect: ShellDialect, position: int): bool =
  ## Whether the word at `position` is `NAME=`, `NAME+=` or `NAME[...]=`, or
  ## sets one of Zsh's positional parameters, as `1=`.
  var p = position
  if dialect == sdZsh and g.buf[p] in {'0' .. '9'}:
    while g.buf[p] in {'0' .. '9'}:
      inc(p)
  elif g.buf[p] in {'A' .. 'Z', 'a' .. 'z', '_'}:
    while g.buf[p] in {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_'}:
      inc(p)
    if g.buf[p] == '[':
      p = g.subscriptEnd(dialect, p)
      if p < 0:
        return false
  else:
    return false
  if g.buf[p] == '+':
    inc(p)
  g.buf[p] == '='

proc coprocNameAt(g: GeneralTokenizer, position: int, text: string): bool =
  ## Whether `text`, the word at `position` after Bash's `coproc`, names the
  ## coprocess: a compound command follows it on its line.
  const Compounds = ["{", "[[", "if", "while", "until", "for", "select", "case"]
  if text.len == 0 or text[0] notin {'A' .. 'Z', 'a' .. 'z', '_'}:
    return false
  for c in text:
    if c notin {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_'}:
      return false
  var p = position + text.len
  while g.buf[p] in {' ', '\t'}:
    inc(p)
  g.buf[p] == '(' or g.plainWordAt(p) in Compounds

proc beginWord(g: var GeneralTokenizer, dialect: ShellDialect, position: int): bool =
  ## Start the word at `position` unless one goes on: settle what it is and
  ## what the word after it is. Whether it started one.
  template s(): untyped =
    g.lang.shell

  if s.inWord:
    if s.word == wrValue:
      s.word = wrArgument
    return false
  result = true
  s.inWord = true
  s.braces = 0
  if s.redirect or g.topFrame == 'r':
    # A redirection's target, which leaves the command as it was, or one of
    # an array's words.
    s.redirect = false
    s.word = wrArgument
    return
  let
    slot = s.next
    plain = g.plainWordAt(position)
    word =
      if dialect == sdZsh and g.topFrame in TestFrames + {'\0'}:
        plain.upToBrace
      else:
        plain
    # In Zsh, a word of its own: a `{` whatever comes next, as in `{ls}`, and a
    # `}` with at most another after it.
    brace =
      dialect == sdZsh and g.topFrame == '\0' and
      (word == "}" or (g.buf[position] == '{' and slot != wrFunctionName)) and
      reservedWord(dialect, slot, $g.buf[position]).reserved
    text =
      if brace:
        $g.buf[position]
      else:
        word
  if text == "]]" and g.topFrame in TestFrames:
    discard g.closeContext({'t'})
    s.word = wrKeyword
    s.inWord = true
    return
  var (reserved, next) = reservedWord(dialect, slot, text)
  if not reserved and slot == wrCaseIn:
    (reserved, next) = reservedWord(dialect, wrCommand, text)
  if reserved:
    s.word = wrKeyword
    s.next = next
    s.inWord = not brace
    if text == "[[":
      # A test ends itself: what may follow is as after `(( ))`.
      g.pushContext('t', wrCommand)
    return
  let step = ShellSlots[dialect][slot]
  s.word = step.word
  if step.word == wrCommand:
    s.next = wrCommand
    if slot == wrCoproc and g.coprocNameAt(position, text):
      s.word = wrArgument
      return
    if g.assignmentAt(dialect, position):
      # A command may still follow.
      s.next = wrPrefixed
      s.word = wrAssignment
      s.braces = -1
      return
    s.next = step.next
    if text == "[":
      s.word = wrKeyword
      s.inBracket = true
    elif text.len > 0 and isBuiltin(dialect, text):
      s.word = wrBuiltin
      if dialect == sdShell and text in BashArrayBuiltins:
        s.next = wrDeclaration
  else:
    s.next = step.next
    if slot == wrDeclaration and g.assignmentAt(dialect, position):
      s.word = wrAssignment
      s.braces = -1
    if slot in {wrArgument, wrEnded} and s.inBracket and text == "]":
      s.word = wrKeyword
      s.inBracket = false

type WordPiece = enum
  ## What a token that joins a word is to it.
  wpOwn ## A quote, an expansion or an operator: keeps its own class.
  wpText ## Plain text, an escape included: takes the class of the word's role.
  wpNumber ## A number: keeps its class when it is the whole word.

proc wordKind(g: GeneralTokenizer, plain: TokenClass): TokenClass =
  ## The class of a plain piece of the word at hand.
  case g.lang.shell.word
  of wrCommand, wrFunctionName: gtFunctionName
  of wrBuiltin: gtBuiltin
  of wrKeyword: gtKeyword
  else: plain

proc separate(g: var GeneralTokenizer, next: SlotRole) =
  ## After a command's separator: `next` is the slot after it, and what was
  ## left open of an array, a test or a glob is dropped.
  template s(): untyped =
    g.lang.shell

  g.dropFrames(WordFrames)
  s.next = next
  s.inWord = false
  s.redirect = false
  s.inBracket = false

type ParenKind = enum
  ## What a `(` opens.
  pkSubstitution ## A command or process substitution.
  pkArithmetic ## `((`, or a parenthesis in arithmetic.
  pkExpansion ## A parenthesis in a `${ }`, only counted.
  pkGroup ## A parenthesis within a word: `^(a|b)$`, `!(a|b)`, `*(.)`.
  pkTerm ## One around terms of a `[[ ]]`.
  pkList ## An array, or a Zsh loop's list.
  pkPattern ## The one a `case` pattern may start with.
  pkCommand ## A subshell, or the `()` of a function.

proc parenAt(g: GeneralTokenizer, dialect: ShellDialect, position: int): ParenKind =
  ## What the `(` at `position` opens, by the context, the word at hand and
  ## what the next word is.
  template s(): untyped =
    g.lang.shell

  proc closesAtOnce(g: GeneralTokenizer): bool =
    var p = position + 1
    while g.buf[p] in {' ', '\t'}:
      inc(p)
    g.buf[p] == ')'

  if g.startsExpansion(position - 1):
    return pkSubstitution
  if g.inArithmetic:
    return pkArithmetic
  if position > 0 and not g.isEscaped(position - 1) and (
    g.buf[position - 1] in {'<', '>'} or (
      # Zsh's `=(`, starting a word.
      dialect == sdZsh and g.buf[position - 1] == '=' and
      (position == 1 or g.buf[position - 2] in wsChars + {';', '|', '&', '(', '`'})
    )
  ) and not (dialect == sdZsh and g.rangeEndsAt(position)):
    return pkSubstitution
  if not g.takesRoles:
    return pkExpansion
  let frame = g.topFrame
  if frame == 'g':
    return pkGroup
  let opensCommand = if g.buf[position + 1] == '(': pkArithmetic else: pkCommand
  if s.inWord and s.word != wrKeyword:
    case s.word
    of wrValue:
      return pkList
    of wrFunctionName:
      return pkCommand
    of wrCommand, wrBuiltin:
      if not g.closesAtOnce and (
        dialect == sdZsh or
        (position > 0 and g.buf[position - 1] in {'?', '*', '+', '@', '!'})
      ):
        return pkGroup
      return pkCommand
    of wrArgument:
      # Zsh defines more functions at once: `a b() { list }`.
      return
        if dialect == sdZsh and frame == '\0' and g.closesAtOnce: pkCommand else: pkGroup
    of wrPrefixed, wrDeclaration, wrLoopName, wrLoopIn, wrLoopBody, wrCaseWord,
        wrCaseIn, wrPattern, wrAlternative, wrCoproc, wrTime, wrEnded, wrRepeatCount,
        wrTestTerm, wrKeyword, wrAssignment:
      return pkGroup
  # Where a word starts; a reserved word ends before it: `if(`, `for((`.
  if frame in TestFrames:
    return if s.next == wrTestTerm: pkTerm else: pkGroup
  if frame == 'r' or s.redirect:
    return pkGroup
  case s.next
  of wrPattern:
    pkPattern
  of wrAlternative:
    pkGroup
  of wrLoopIn:
    pkList
  of wrCaseWord:
    # Zsh's `case (word) in`.
    if dialect == sdZsh: pkGroup else: opensCommand
  of wrArgument, wrDeclaration:
    # A glob starting a word in Zsh: `ls (#i)*.txt`, `ls (a|b)`.
    if dialect == sdZsh and not g.closesAtOnce: pkGroup else: opensCommand
  of wrCommand, wrPrefixed, wrLoopName, wrLoopBody, wrCaseIn, wrFunctionName, wrCoproc,
      wrTime, wrEnded, wrRepeatCount, wrTestTerm:
    opensCommand

proc openParen(g: var GeneralTokenizer, dialect: ShellDialect, position: int): int =
  ## Open what the `(` at `position` does; the length of its token.
  template s(): untyped =
    g.lang.shell

  result = 1
  case g.parenAt(dialect, position)
  of pkSubstitution:
    g.pushContext('(')
    if g.buf[position - 1] == '$' and g.buf[position + 1] == '(':
      # `$((`: arithmetic inside the substitution.
      g.pushContext('a')
      result = 2
  of pkArithmetic:
    g.pushContext('a')
  of pkExpansion:
    g.pushContext('p')
  of pkGroup:
    discard g.beginWord(dialect, position)
    g.pushContext('g')
  of pkTerm:
    g.pushContext('u', wrArgument)
    s.next = wrTestTerm
    s.inWord = false
  of pkList:
    # Its words, over lines; then a loop's body, or what would have followed
    # the assignment.
    g.pushContext('r', if s.inWord: s.next else: wrCommand)
    s.inWord = false
  of pkPattern:
    if dialect == sdZsh:
      # The parenthesis around the pattern, or a group it starts with:
      # `wrAlternative` marks it, for its `)` to tell.
      discard g.beginWord(dialect, position)
      g.pushContext('g', wrAlternative)
    else:
      s.next = wrAlternative
      s.inWord = false
      if g.inSubstitution:
        g.pushContext('p')
  of pkCommand:
    s.next = wrCommand
    s.inWord = false
    s.redirect = false
    if g.inSubstitution:
      g.pushContext('p')

proc patternGoesOn(g: GeneralTokenizer, position: int): bool =
  ## Whether a Zsh `case` pattern goes on at `position`, after the `)` of the
  ## parenthesis it starts with: `(a|b)*)`, `(a|b) |c)`, but not `(a) ls`. Reads
  ## no further than the line, as `plainWordAt`.
  var p = position
  while g.buf[p] in {' ', '\t'}:
    inc(p)
  g.buf[p] in {'|', ')'} or (
    p == position and not g.continuationAt(p) and
    (g.buf[p] notin wsChars + {'\0', ';', '&', '<', '>'} or g.rangeAt(p) > 0)
  )

proc closeParen(g: var GeneralTokenizer, position: int) =
  ## Close what the `)` at `position` does.
  template s(): untyped =
    g.lang.shell

  const Openers = {'p', '(', 'a', 'r', 'g', 'u'}
  let
    i = g.opener(Openers)
    closing =
      if i >= 0:
        s.contexts[i]
      else:
        '\0'
    startsPattern =
      closing == 'g' and
      WordRole(ord(s.scopes[ScopeBytes * i]) and 0x7F) == wrAlternative
  discard g.closeContext(Openers)
  let ends =
    case closing
    of 'a':
      # `(( ))`: a command may follow, as a `for`'s body.
      not g.inArithmetic
    of 'g':
      startsPattern and not g.patternGoesOn(position + 1)
    of '\0', 'p':
      # After a subshell, a function's `()` or a pattern.
      g.takesRoles
    else:
      false
  if ends:
    s.inWord = false
    if g.topFrame != 't':
      s.next = wrCommand

proc closesTest(g: GeneralTokenizer, position: int): bool =
  ## Whether the token at `position` may follow a term of a `[[ ]]` on the
  ## next line: `]]`, `&&`, `||` or `)`. A comment line leaves it undecided.
  g.buf[position] in {')', '#'} or g.startsAt(position, "]]") or
    g.startsAt(position, "&&") or g.startsAt(position, "||")

proc lineStartsBefore(g: GeneralTokenizer, position: int): tuple[blanks, line: bool] =
  ## Whether blanks come right before `position`, and whether its line starts
  ## there or before them.
  var first = position
  while first > 0 and g.buf[first - 1] in wsChars - {'\n'} and not g.isEscaped(
    first - 1
  )
  :
    dec(first)
  (first < position, first == 0 or g.buf[first - 1] == '\n')

proc operandEndsAt(g: GeneralTokenizer, position: int): bool =
  ## Whether what follows the word that ends at `position`, on its line, makes
  ## it a variable in arithmetic: a `)`, or an operator that does not read as a
  ## command's. A `<`, `>` or shift does before a number.
  var p = position
  while g.buf[p] in {' ', '\t'}:
    inc(p)
  case g.buf[p]
  of ')', '=', ',', '^':
    true
  of '+', '-', '*', '/', '%', '?':
    g.buf[p + 1] in wsChars + {'\0', '='}
  of '!', '|', '&':
    g.buf[p + 1] == '='
  of '<', '>':
    let c = g.buf[p]
    inc(p)
    if g.buf[p] == c:
      inc(p)
    if g.buf[p] == '=':
      return true
    while g.buf[p] in {' ', '\t'}:
      inc(p)
    g.buf[p] in {'0' .. '9'}
  else:
    false

proc dropArithmetic(g: var GeneralTokenizer, position: int) =
  ## Drop the arithmetic open at `position`, the first token of a line, when a
  ## reserved word that goes on with a command is there: it is unfinished, as
  ## `if (( x` above `then`.
  const CommandGoesOn = ["then", "do", "done", "fi", "else", "elif", "esac"]
  if not g.inArithmetic or g.buf[position] notin {'t', 'd', 'f', 'e'} or
      not g.lineStartsBefore(position).line:
    return
  let word = g.plainWordAt(position)
  if word in CommandGoesOn and not g.operandEndsAt(position + word.len):
    g.dropFrames({'a', '['})
    g.lang.shell.next = wrCommand
    g.lang.shell.inWord = false

proc commentInArithmetic(
    g: GeneralTokenizer, dialect: ShellDialect, position: int
): bool =
  ## Whether the `#` at `position`, in arithmetic, starts a comment: the `((` is
  ## unfinished, or opens two subshells. Neither shell takes a `#` there in
  ## arithmetic, but for Zsh's `#x`, the code of a character, where a value may
  ## stand: not after another or a `;`, but after a base, as `[##16] ##x`. A
  ## subscript may hold one after a blank.
  const ValueEnds =
    {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '\x80' .. '\xFF'} +
    {')', '}', '"', '\'', '`', ';'}
  let before = g.lineStartsBefore(position)
  if not g.inArithmetic or not (before.line or (before.blanks and g.scope == 'a')):
    return false
  if dialect == sdShell or g.buf[position + 1] in wsChars + {'\0'}:
    return true
  # What a line above ends with is not known here.
  var last = position - 1
  while last >= 0 and g.buf[last] in wsChars - {'\n'}:
    dec(last)
  last >= 0 and g.buf[last] in ValueEnds

proc noteBlanksBefore(
    g: var GeneralTokenizer, dialect: ShellDialect, position: int, continued: bool
) =
  ## Before a token at `position`: blanks end a word and a line break ends a
  ## command, unless the words go on, as in a `[[ ]]`, an array or a `case`'s
  ## patterns. A `[[ ]]` that Bash would reject going on there is dropped. Seen
  ## here, as another lexer may take the blanks (Markdown around a code block's
  ## tokens), and from the token's line only, as a parse resumed there sees.
  template s(): untyped =
    g.lang.shell

  let before = g.lineStartsBefore(position)
  if before.blanks and g.topFrame != 'g':
    s.inWord = false
  if before.line and not continued:
    s.inWord = false
    s.redirect = false
    if g.frameAct(dialect, ftLineBreak) == faTermBreak and s.next != wrTestTerm and
        not g.closesTest(position):
      # Unfinished, as `if [[ -f x` above `then`.
      g.dropFrames(TestFrames)
    if g.topFrame == '\0':
      s.inBracket = false
      s.next = ShellSlots[dialect][s.next].lineBreak

proc noteOperator(
    g: var GeneralTokenizer, dialect: ShellDialect, position, length: int
) =
  ## The word state after the operator `operatorAt` found at `position`.
  template s(): untyped =
    g.lang.shell

  let c = g.buf[position]
  if c in {'$', '='} or (c == '+' and length == 2):
    discard g.beginWord(dialect, position)
    if c != '$' and s.word == wrAssignment:
      s.word = wrValue
    return
  var op = newString(length)
  for i in 0 ..< length:
    op[i] = g.buf[position + i]
  if op == "!" and g.topFrame in TestFrames:
    # Negates the term after it.
    s.next = wrTestTerm
    return
  if op == "!":
    let (reserved, next) = reservedWord(dialect, s.next, op)
    if reserved:
      # Negates the pipeline after it.
      s.next = next
      return
  if op in TestOperators:
    discard g.beginWord(dialect, position)
    return
  if op in ["<", ">"] and g.buf[position + length] == '(' and g.topFrame notin TestFrames:
    # A process substitution, a word.
    discard g.beginWord(dialect, position)
    return
  let
    token =
      case op
      of "|": ftPipe
      of "&&": ftAnd
      of "||": ftOr
      of "&", "|&", "&|", "&!": ftAmpersand
      else: ftRedirect
    act = g.frameAct(dialect, token)
  if act == faText:
    return
  if token == ftRedirect:
    if act == faDrop:
      g.dropFrames(WordFrames)
    s.inWord = false
    if act == faDrop and dialect == sdShell and s.next != wrCaseIn and
        ShellSlots[dialect][s.next].word == wrCommand:
      s.next = wrPrefixed
    # `<` and `>` in a test compare.
    s.redirect = op notin ["<&-", ">&-"] and not (act == faGoOn and length == 1)
  elif act == faGoOn:
    s.inWord = false
    if token in {ftAnd, ftOr}:
      s.next = wrTestTerm
  elif token == ftPipe and s.next in {wrPattern, wrAlternative}:
    s.next = wrAlternative
    s.inWord = false
  else:
    g.separate(ShellSlots[dialect][s.next].separator)

proc shellLikeNextToken*(g: var GeneralTokenizer, dialect: ShellDialect) =
  ## Shared Bash/Zsh/Fish tokenizer. `dialect` selects the rules that differ
  ## between the three. Fish looks words up in `fishKeywords`, does not highlight
  ## numbers, takes `[` `]` `{` `}` as punctuation and has the `$var` special
  ## variable; it excludes `/`, `-` and `$` from its operator runs. Bash and Zsh
  ## color words by the roles they take (`ShellReserved`, `isBuiltin`), not by
  ## `shellKeywords` and `zshKeywords`; brackets are keywords in arithmetic,
  ## subscripts and `${ }`, and elsewhere part of words. They read C-like
  ## operator runs only in arithmetic and `${ }`, and elsewhere only the
  ## operators `operatorAt` knows.
  const
    hexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
    symChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '\x80' .. '\xFF'}
  var
    pos = g.pos
    piece = wpOwn # What the token is to the word it joins.
    began = false # The token started that word.
  template join(position: int, what: WordPiece) =
    began = g.beginWord(dialect, position)
    piece = what

  g.start = g.pos
  # Only blanks keep a `\` line continuation's mark for the token after them.
  let continued = g.lang.shell.continued
  g.lang.shell.continued = false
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
    # Words take roles outside arithmetic and `${ }`.
    if dialect != sdFish and not continued:
      g.dropArithmetic(pos)
    let roles = dialect != sdFish and g.takesRoles
    if roles and g.buf[pos] notin wsChars + {'\0'}:
      g.noteBlanksBefore(dialect, pos, continued)
    case g.buf[pos]
    of ' ', '\t' .. '\r':
      g.kind = gtWhitespace
      var broken = false # Past a line break.
      if g.lang.shell.heredocMarker.len > 0 or continued:
        # Up to the line break, where a heredoc's body starts or a continued
        # line ends.
        while g.buf[pos] in {' ', '\t' .. '\r'} - {'\n'}:
          inc(pos)
        if g.buf[pos] == '\n':
          inc(pos)
          broken = true
          if g.lang.shell.heredocMarker.len > 0:
            g.state = gtLongStringLit
      else:
        while g.buf[pos] in {' ', '\t' .. '\r'}:
          inc(pos)
      # A line break is seen at the next line's first token. Only the one right
      # after a `\` continues the command.
      g.lang.shell.continued = continued and not broken
      if roles and g.topFrame != 'g':
        g.lang.shell.inWord = false
    of '#':
      # Only a word's first `#` starts a comment: not `$#`, `${#x}` or `10#7`.
      let comments =
        if dialect == sdFish:
          # Also after a `\` line continuation, as a parse resumed there sees.
          pos == 0 or g.buf[pos - 1] in {'\n', '\r'} or (
            g.buf[pos - 1] in wsChars + {';', '|', '&', '(', ')', '<', '>'} and
            not g.isEscaped(pos - 1)
          )
        else:
          (roles and not g.lang.shell.inWord) or
            (not continued and g.commentInArithmetic(dialect, pos))
      if comments:
        pos = g.lexHash(pos, flagsShell)
        if '`' in g.lang.shell.contexts:
          # A backquoted substitution's text ends at its backquote, and so does
          # a comment in it.
          for i in g.start ..< pos:
            if g.buf[i] == '`':
              pos = i
              break
      else:
        inc(pos)
        g.kind = gtPunctuation
        if roles:
          join(g.start, wpText)
    of 'a' .. 'z', 'A' .. 'Z', '_', '\x80' .. '\xFF':
      var id = ""
      while g.buf[pos] in symChars:
        add(id, g.buf[pos])
        inc(pos)
      if dialect == sdFish:
        g.kind = if isKeyword(fishKeywords, id) >= 0: gtKeyword else: gtIdentifier
      elif not roles or g.expandsNameAt(g.start, dialect):
        # A variable's name.
        g.kind = gtIdentifier
        if roles:
          join(g.start, wpOwn)
      else:
        g.kind = gtIdentifier
        join(g.start, wpText)
        if g.lang.shell.word == wrKeyword and g.inSubstitution:
          # In a substitution, a `case` pattern's `)` must not close it.
          if id == "case":
            g.pushContext('c')
          elif id == "esac":
            discard g.closeContext({'c'})
    of '0' .. '9':
      pos = g.scanRadixNumber(pos)
      let suffixed = g.buf[pos] in {'A' .. 'Z', 'a' .. 'z'}
      if suffixed:
        inc(pos)
      if dialect == sdFish:
        # Fish does not highlight numeric literals; the scan above only advances
        # past the digits.
        g.kind = gtNone
      elif roles and g.expandsNameAt(g.start, dialect):
        # A positional parameter.
        join(g.start, wpOwn)
      elif roles and (suffixed or g.lang.shell.inWord or g.buf[pos] notin {'<', '>'}):
        # Not the file descriptor of a redirection.
        # `7z` is no number.
        join(g.start, if suffixed: wpText else: wpNumber)
    of '\"', '\'':
      if dialect != sdFish:
        # A string goes on across lines, one token per line, so a line's
        # entering state says it starts inside the string.
        # `$'` opens an ANSI-C string, but not after the `$$` variable.
        if roles:
          join(g.start, wpOwn)
        g.pushContext(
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
      g.kind = gtPunctuation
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
          inc(pos, g.openParen(dialect, pos) - 1)
        elif g.buf[pos] == ')':
          g.closeParen(pos)
        elif roles and g.buf[pos] == ';':
          if g.buf[pos + 1] in {';', '&'} or (
            dialect == sdZsh and g.buf[pos + 1] == '|'
          ):
            # `;;`, `;&`, `;;&` and Zsh's `;|` end a `case` arm, one token as
            # one operator; a pattern comes next.
            inc(pos)
            if g.buf[pos] == ';' and g.buf[pos + 1] == '&':
              inc(pos)
            if g.frameAct(dialect, ftArmEnd) == faDrop:
              g.separate(wrPattern)
          else:
            case g.frameAct(dialect, ftSemicolon)
            of faText:
              discard
            of faGoOn:
              g.lang.shell.inWord = false
            of faDrop, faTermBreak:
              g.separate(ShellSlots[dialect][g.lang.shell.next].semicolon)
        elif roles:
          join(pos, wpText)
      inc(pos)
    of '[', ']', '{', '}':
      # Fish treats brackets/braces as punctuation. In Bash/Zsh those of `${ }`,
      # `$[ ]`, subscripts and arithmetic are keywords, and the others are
      # words: the `[` command, `[[ ]]` and `{ }` grouping are keywords.
      g.kind = if dialect == sdFish: gtPunctuation else: gtKeyword
      var opens = false # Or closes: the bracket belongs to a context.
      if dialect != sdFish:
        # `$[ ]` is arithmetic too; brackets inside arithmetic nest with it.
        if g.buf[pos] == '[':
          if g.inArithmetic or g.startsExpansion(pos - 1) or g.subscriptAt(dialect, pos):
            g.pushContext('[')
            opens = true
        elif g.buf[pos] == ']':
          discard g.closeContext({'['})
        # And `${ }`, whose quotes nest.
        elif g.buf[pos] == '{':
          if g.startsExpansion(pos - 1):
            g.pushContext('e')
            opens = true
        elif g.buf[pos] == '}':
          # The `}` of a `${ }`, past what was left open in it.
          opens = g.closeContext({'e'})
      if roles and not opens:
        g.kind = gtNone
        if dialect == sdZsh and g.lang.shell.inWord and g.topFrame == '\0' and
            g.buf[pos] == '}' and g.lang.shell.braces == 0 and g.buf[pos + 1] in WordEnds:
          # Last in a word that did not open it: it closes a list, `{ ls a}`.
          g.lang.shell.inWord = false
        join(pos, wpText)
        if dialect == sdZsh and g.lang.shell.inWord and g.lang.shell.braces >= 0:
          if g.buf[pos] == '{':
            inc(g.lang.shell.braces)
          elif g.buf[pos] == '}' and g.lang.shell.braces > 0:
            dec(g.lang.shell.braces)
      inc(pos)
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
          if g.continuationAt(pos):
            g.lang.shell.continued = true
          elif roles:
            join(pos, wpText)
          inc(pos)
          if g.buf[pos] == '\r' and g.buf[pos + 1] == '\n':
            inc(pos, 2)
          elif g.buf[pos] != '\0':
            pos = g.skipRune(pos)
        elif g.buf[pos] in opChars and (g.inArithmetic or g.inExpansion):
          g.kind = gtOperator
          while g.buf[pos] in opChars - {'\\'}:
            inc(pos)
        elif dialect == sdZsh and (let length = g.rangeAt(pos); length > 0):
          g.kind = gtNone
          if roles:
            join(pos, wpText)
          inc(pos, length)
        elif (let length = g.operatorAt(pos, dialect); length > 0):
          g.kind = gtOperator
          if roles:
            g.noteOperator(dialect, pos, length)
          if g.topFrame != 'g':
            g.noteHeredoc(pos)
          inc(pos, length)
        elif g.buf[pos] in opChars:
          # Part of a word: a path, an option or a glob.
          g.kind = gtNone
          if roles:
            join(pos, wpText)
          inc(pos)
          while g.buf[pos] in WordChars and g.operatorAt(pos, dialect) == 0:
            inc(pos)
        else:
          g.kind = gtNone
          if g.buf[pos] == '`':
            if not g.closeContext({'`'}):
              if roles:
                join(pos, wpOwn)
              g.pushContext('`')
          elif roles:
            join(pos, wpText)
          inc(pos)
  case piece
  of wpText:
    g.kind = g.wordKind(g.kind)
  of wpNumber:
    if not (began and g.buf[pos] in WordEnds):
      # Part of a word, as `gcc-12`, `2to3`.
      g.kind = g.wordKind(g.kind)
  of wpOwn:
    discard
  g.length = pos - g.pos
  if g.kind != gtEof and g.length <= 0:
    assert false, "shellLikeNextToken: produced an empty token"
  g.pos = pos
