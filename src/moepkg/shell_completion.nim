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

## Shell completion helpers: candidate sources and word classification.
## Independent of the completion popup and runs no commands.

import std/[options, os, strutils]

import highlight
import syntax/[tokenizer, dispatch, syntax_shelllike]

const CompletionShellLanguages* = {langBash, langZsh}
  ## Languages whose words complete as shell words. Fish has no lexer context
  ## to tell where `$` expands.

proc isVariableName*(s: string): bool =
  s.len > 0 and s[0] in IdentStartChars and s.allCharsInSet(IdentChars)

proc environmentVariables*(): seq[string] =
  ## The names of the environment variables, in no order.
  for name, _ in envPairs():
    if name.isVariableName:
      result.add name

proc expandsVariable*(
    line: sink string,
    stop: int,
    state: Option[TokenizerState],
    language: SourceLanguage,
): bool =
  ## Whether the word at byte `stop` of `line` names an expanded shell variable,
  ## reading `line` from `state` as the tokenizer does. Quotes, comments and
  ## heredoc markers do not count; when a token crosses `stop`, the line is cut
  ## there as the highlight reads it. Bash and Zsh.
  ##
  ## Misses single-quoted expansions inside a double-quoted `${ }` and escaped
  ## `$` inside backquotes.
  let dialect = if language == langZsh: sdZsh else: sdShell
  var text = line
  var g = GeneralTokenizer()
  g.initGeneralTokenizer(text)
  if state.isSome:
    g.restoreTokenizerState(state.get)
  var
    lastKind = gtNone
    markerEnd = g.carriedMarkerEnd(0) ## End of a carried or last heredoc marker.
    cut = stop >= text.len
  while true:
    let before = g
    g.getNextToken(language)
    if not cut and (g.start >= stop or g.start + g.length > stop):
      text[stop] = '\0'
      cut = true
      g = before
      g.buf = text.cstring
      continue
    if g.kind == gtEof or g.start >= stop:
      break
    lastKind = g.kind
    if g.kind == gtOperator:
      let e = g.heredocMarkerEnd(g.start)
      if e >= 0:
        markerEnd = e
  if lastKind in {gtComment, gtPreprocessor}:
    # `#!` is tokenized as gtPreprocessor on any line.
    return false
  if markerEnd >= stop or g.lang.shell.markerText.len > 0:
    # Heredoc end markers do not expand.
    return false
  if g.state == gtLongStringLit and g.lang.shell.heredocMarker.len > 0:
    return g.inExpandingHeredoc and g.expandsNameAt(stop, dialect)
  let contexts = g.lang.shell.contexts
  let inner =
    if contexts.len > 0:
      contexts[^1]
    else:
      '\0'
  inner notin {'\'', '$'} and g.expandsNameAt(stop, dialect)
