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

## Shared helpers for tokenizer tests that run one case table in several modes
## of a shared lexer. Each mode names its public entry point so a case checks
## the wrapper a user would call, not the shared engine directly.

import std/[sequtils, strutils, unittest]

import ../src/moepkg/syntax/tokenizer

type
  SyntaxMode* = object
    ## One public tokenizer entry point plus the word tables the tests inspect.
    name*: string
    nextToken*: proc(g: var GeneralTokenizer) {.nimcall.}
    keywords*: seq[string]
    booleans*: seq[string]
    builtins*: seq[string]
    builtinTypes*: seq[string]
    specialVars*: seq[string]

  TokenExpect* = object
    ## Expected first token of `src` after skipping `skip` tokens.
    ## `length` is unchecked when negative; `modes` is empty when the case
    ## applies to every mode that runs its table.
    src*: string
    kind*: TokenClass
    length*: int
    skip*: int
    modes*: seq[string]

const ModeNames* = [
  "c", "cpp", "csharp", "javascript", "typescript", "tsx", "json", "jsonc", "shell",
  "fish", "zsh",
]
  ## Every `SyntaxMode.name`; `token` rejects other names so a typo in `modes`
  ## fails to compile instead of skipping the case.

func token*(
    src: string, kind: TokenClass, length = -1, skip = 0, modes: seq[string] = @[]
): TokenExpect =
  for m in modes:
    doAssert m in ModeNames, "unknown mode: " & m
  TokenExpect(src: src, kind: kind, length: length, skip: skip, modes: modes)

template checkToken*(mode: SyntaxMode, expectation: TokenExpect) =
  if expectation.modes.len == 0 or mode.name in expectation.modes:
    block:
      var g: GeneralTokenizer
      g.initGeneralTokenizer(expectation.src)
      for _ in 0 ..< expectation.skip:
        mode.nextToken(g)
      mode.nextToken(g)
      let wantLength = if expectation.length < 0: g.length else: expectation.length
      if g.kind != expectation.kind or g.length != wantLength:
        # unittest clears checkpoints on each failure, so the label reaches only
        # this case's single check.
        checkpoint(mode.name & ": " & expectation.src.escape)
        let
          actual = (kind: g.kind, length: g.length)
          expected = (kind: expectation.kind, length: wantLength)
        check actual == expected

template checkCases*(
    mode: SyntaxMode, cases: openArray[TokenExpect], runs: openArray[SyntaxMode]
) =
  ## Checks `cases` in `mode`, one of the modes `runs` the table in. Fails on a
  ## case whose `modes` names none of `runs`, which would otherwise never run.
  block:
    var runNames: seq[string]
    for r in runs:
      runNames.add r.name
    check mode.name in ModeNames
    check mode.name in runNames
    for c in cases:
      if c.modes.len > 0 and not c.modes.anyIt(it in runNames):
        checkpoint("modes " & $c.modes & " not run: " & c.src.escape)
        fail()
      mode.checkToken(c)

template checkStrictlySorted*(table: openArray[string]) =
  ## Sorted with no duplicates, as the binary-search word tables need.
  for i in 0 ..< table.high:
    check table[i] < table[i + 1]

proc tokenLimit(src: string): int =
  ## Bound on tokens per source so a tokenizer that stops advancing fails
  ## instead of hanging the test.
  src.len * 2 + 8

proc tokenKinds*(mode: SyntaxMode, src: string): seq[TokenClass] =
  ## Token classes of `src`, excluding the final EOF.
  var g: GeneralTokenizer
  g.initGeneralTokenizer(src)
  for _ in 0 .. tokenLimit(src):
    mode.nextToken(g)
    if g.kind == gtEof:
      return
    result.add g.kind
  raiseAssert mode.name & ": no EOF for " & src.escape

proc kindOf*(mode: SyntaxMode, src, word: string): TokenClass =
  ## Token class of the first token in `src` whose text is `word`; `gtEof` when
  ## no token matches.
  var g: GeneralTokenizer
  g.initGeneralTokenizer(src)
  for _ in 0 .. tokenLimit(src):
    mode.nextToken(g)
    if g.kind == gtEof:
      return gtEof
    if src[g.start ..< g.start + g.length] == word:
      return g.kind
  raiseAssert mode.name & ": no EOF for " & src.escape

proc tokens*(mode: SyntaxMode, src: string): seq[(string, TokenClass)] =
  ## Text and class of each token of `src`, blanks left out.
  var g: GeneralTokenizer
  g.initGeneralTokenizer(src)
  for _ in 0 .. tokenLimit(src):
    mode.nextToken(g)
    if g.kind == gtEof:
      return
    if g.kind != gtWhitespace:
      result.add (src[g.start ..< g.start + g.length], g.kind)
  raiseAssert mode.name & ": no EOF for " & src.escape

proc langStateAfter*(mode: SyntaxMode, src: string): LangState =
  ## The language state at the end of `src`.
  var g: GeneralTokenizer
  g.initGeneralTokenizer(src)
  for _ in 0 .. tokenLimit(src):
    mode.nextToken(g)
    if g.kind == gtEof:
      return g.lang
  raiseAssert mode.name & ": no EOF for " & src.escape
