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

## Validation for the [Picker] settings.

import std/[options, strutils]

import pkg/shirabe/ignore/glob as shirabeGlob
import pkg/shirabe/ignore/override

import ../setting_issue

const
  PickerIgnoreKey = "Picker.ignore"
  MaxGlobPatterns = 65536 ## Most patterns all globs of one walk may expand to together.

proc globLabel(index: int): string =
  PickerIgnoreKey & "[" & $index & "]"

proc globHasContent(prefixed: string): bool =
  ## Whether the glob leaves a pattern to match, not only separators and
  ## empty alternate groups.
  let parsed = shirabeGlob.parseGlobLine(prefixed)
  if parsed.isNone:
    return false
  var depth = 0
  for c in parsed.get.text:
    case c
    of '\\':
      return true
    of '{':
      inc depth
    of '}':
      if depth == 0:
        return true
      dec depth
    of ',':
      if depth == 0:
        return true
    of '/':
      discard
    else:
      return true
  false

proc isEscapedSlashOnly(glob: string): bool =
  ## Whether `glob` is the empty escaped-slash pattern shirabe turns into a
  ## dir-only `**` matching every directory; trailing spaces are ignored.
  var stop = glob.len
  while stop > 0 and glob[stop - 1] == ' ':
    dec stop
  stop == 2 and glob[0] == '\\' and glob[1] == '/'

proc refusalReason(msg: string): string =
  ## Why shirabe refused a glob, without the glob it quotes first: the report
  ## already shows it.
  const Marker = "': "
  let at = msg.rfind(Marker)
  if at >= 0:
    msg[at + Marker.len .. ^1]
  else:
    msg

proc checkGlob(glob: string): tuple[ok: bool, reason: string, patterns: int] =
  ## Whether `glob` is accepted alone; `reason` says why not, and `patterns`
  ## is how many patterns it expands to.
  if glob.len == 0:
    return (false, "the glob is empty", 0)
  if glob[0] == '!':
    return (
      false,
      "a leading '!' is not allowed (write \\! for a name starting with '!'; in TOML, \"\\\\!name\" or '\\!name')",
      0,
    )
  if isEscapedSlashOnly(glob):
    return (false, "no pattern to match", 0)
  let prefixed = "!" & glob
  try:
    let overrides = parseOverrides([prefixed])
    if overrides.len == 0 or not globHasContent(prefixed):
      return (false, "no pattern to match", 0)
    (true, "", overrides.len)
  except GlobError as error:
    (false, refusalReason(error.msg), 0)

proc fittingPrefix(globs: seq[string]): int =
  ## How many of the first `globs`, which fail together but not alone, fit
  ## under shirabe's caps.
  var failing = globs.len
  result = 1
  while failing - result > 1:
    let mid = (result + failing) div 2
    try:
      discard parseOverrides(globs.toOpenArray(0, mid - 1))
      result = mid
    except GlobError:
      failing = mid

proc validatePickerIgnore*(ignore: var seq[string], vr: var ValidationResult) =
  ## Keep only the globs that shirabe accepts as exclusions, reporting each
  ## one left out. Over its cap on patterns, a later glob that still fits is
  ## kept; from the first one over its cap on bytes, none is.
  var
    rejected = newSeq[string](ignore.len)
    valid: seq[int] = @[]
    prefixed: seq[string] = @[]
    counts: seq[int] = @[]
  for i, glob in ignore:
    let checked = checkGlob(glob)
    if checked.ok:
      valid.add i
      prefixed.add "!" & glob
      counts.add checked.patterns
    else:
      rejected[i] = checked.reason
  try:
    discard parseOverrides(prefixed)
  except GlobError as error:
    # Each passes alone, so together they are over a cap.
    let reason = refusalReason(error.msg)
    var
      selected: seq[int] = @[]
      globs: seq[string] = @[]
      used = 0
    for p, count in counts:
      if count <= MaxGlobPatterns - used:
        used += count
        selected.add valid[p]
        globs.add prefixed[p]
      else:
        rejected[valid[p]] = reason
    try:
      discard parseOverrides(globs)
    except GlobError:
      # Only the cap on bytes is left to be over.
      for k in fittingPrefix(globs) ..< selected.len:
        rejected[selected[k]] = reason
  var kept: seq[string] = @[]
  for i, glob in ignore:
    if rejected[i].len > 0:
      vr.addRefused(globLabel(i), glob, rejected[i])
    else:
      kept.add glob
  ignore = kept
