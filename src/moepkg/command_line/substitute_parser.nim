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

## Substitute (:s) command parser and extraction helpers.

import std/strutils

import range_parser, ../regex_syntax

type SubstituteFlags* = object
  global*: bool
  countOnly*: bool # The `n` flag: report the matches, replace nothing
  confirm*: bool # The `c` flag
  ignoreCase*: bool
  noError*: bool # The `e` flag: finding nothing is no error
  trailing*: string # What follows the flags, which Vim refuses (E488)

proc parseSubstituteFlags*(text: string, optionsIgnoreCase = false): SubstituteFlags =
  ## `text` as do_sub reads it: an `&` may start it, flags follow up to the
  ## first character that is no flag, and a `"` ends the command. `g`, `c` and
  ## `e` toggle, and the last of `i` and `I` decides the case for this :s alone,
  ## `optionsIgnoreCase` being what it is without them.
  const IgnoredFlags = {'p', '#', 'l', 'r'}
  result.ignoreCase = optionsIgnoreCase
  var i = if text.len > 0 and text[0] == '&': 1 else: 0
  while i < text.len:
    case text[i]
    of 'g':
      result.global = not result.global
    of 'c':
      result.confirm = not result.confirm
    of 'n':
      result.countOnly = true
    of 'i':
      result.ignoreCase = true
    of 'I':
      result.ignoreCase = false
    of 'e':
      result.noError = not result.noError
    of IgnoredFlags:
      discard
    else:
      break
    i.inc
  let rest = text[i ..^ 1].strip
  if not rest.startsWith('"'):
    result.trailing = rest

proc refusal*(flags: SubstituteFlags): string =
  ## Why a :s with `flags` does not run, empty when it does.
  if flags.trailing.len > 0:
    "E488: Trailing characters: " & flags.trailing
  elif flags.confirm and not flags.countOnly:
    "The `c` flag of :s is not supported"
  else:
    ""

type SubstituteParseResult* = object ## Result of parsing a substitute command
  isValid*: bool # Whether this is a valid substitute command
  pattern*: string # Search pattern
  replacement*: string # Replacement text
  flags*: string # Flags (e.g., "g" for global within line)
  hasReplacement*: bool # Whether we've reached the replacement section
  range*: ExLineRange # The lines in front of `s`, unresolved

proc skipReplacement(s: string, start: int): int =
  ## The index of the `/` ending the :s replacement that starts at `start`,
  ## `s.len` without one. As Vim's skip_substitute, a `/` after a backslash
  ## does not end it.
  var i = start
  while i < s.len and s[i] != '/':
    i += (if s[i] == '\\': 2 else: 1)
  min(i, s.len)

proc parseSubstituteArgs*(args: string): SubstituteParseResult =
  ## Read what follows the name of a :s, `/pattern/replacement/flags`, which may
  ## still be being typed. The pattern and the replacement are kept as typed,
  ## backslashes and all, as Vim keeps them: the regex reads `\/` as `/`, and so
  ## does the replacement.
  if not args.startsWith('/'):
    return
  result.isValid = true

  let patternEnd = args.skipPattern(1)
  result.pattern = args[1 ..< patternEnd]
  if patternEnd == args.len:
    return
  result.hasReplacement = true

  let replacementEnd = args.skipReplacement(patternEnd + 1)
  result.replacement = args[patternEnd + 1 ..< replacementEnd]
  if replacementEnd < args.len:
    result.flags = args[replacementEnd + 1 ..^ 1]
