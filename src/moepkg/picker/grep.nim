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

## The grep sources: the lines of the files under the working directory that
## hold a string, all of them, as telescope's grep_string lists them, searched
## by `picker_run` on shirabe's threads. The hits come in no set order between
## files, so they go by file and line (`poLocation`).

import std/[monotimes, options]

import ../[types, unicode_utils]
import listing

const TakeBatch = 256 ## Lines taken between looks at the clock.

proc locationItem(file: PickerFile, shown: string, hit: PickerSearchLine): PickerItem =
  ## `locationItem` with `shown`, `file`'s relative path made fit to display,
  ## made once for all of the file's hits.
  let text = hit.text
  var trimmed = 0
  while trimmed < text.len and text[trimmed] in {' ', '\t', '\v', '\f'}:
    inc trimmed
  let
    lead = if hit.textStart > 0: "…" else: ""
    tail = if hit.truncated and hit.textStart == 0: "…" else: ""
    head = shown & ":" & $hit.line & ":" & $(hit.column + 1) & ":" & lead
  result.key = head & text[trimmed ..^ 1].forDisplay & tail
  result.target = PickerTarget(
    kind: ptkLocation, locFile: file, locLine: hit.line - 1, locColumn: hit.column
  )

proc locationItem*(file: PickerFile, hit: PickerSearchLine): PickerItem =
  ## The hit `hit` in `file`: shown with its path relative to the root and
  ## matched as `path:line:column:text`, the column 1-based in bytes and
  ## the text without its leading blanks, as rg's `--trim`. A cut text shows `…`
  ## where it was cut: at its start for a part around a match far into the
  ## line, else at its end.
  locationItem(file, file.relPath.forDisplay, hit)

proc startGrep*(
    s: PickerSession,
    pattern: string,
    fixed: bool,
    caseMode: PickerSearchCase,
    scope: PickerScope,
) =
  ## Start searching the files of `scope` under the working directory for
  ## `pattern` into `s`, whose root it becomes: the files `startFiles` lists.
  s.order = poLocation
  if not s.takeRoot(prkSearch):
    return
  let run = startSearch(
    PickerSearchSpec(
      root: s.root,
      scope: scope,
      pattern: pattern,
      fixed: fixed,
      caseMode: caseMode,
      crlf: true,
    )
  )
  s.run = run

proc addHits(s: PickerSession, prefix: string, hits: var seq[PickerSearchHits]) =
  # shirabe hands a file's groups over in a row, also across takes, and never
  # between another file's: the last item's file is reused when it is the same.
  # The last item's shown path is made only once a group is of its file.
  var
    last: PickerFile = nil
    shown = ""
  if s.items.len > 0 and s.items[s.items.len - 1].target.kind == ptkLocation:
    last = s.items[s.items.len - 1].target.locFile
  for group in hits.mitems:
    if last.isNil or not last.isAt(prefix, group.path):
      last = newPickerFile(prefix & group.path, prefix.len)
      shown = group.path.forDisplay
    elif shown.len == 0:
      shown = group.path.forDisplay
    for hit in group.lines:
      s.items.add locationItem(last, shown, hit)

proc takeHits*(s: PickerSession, deadline: Option[MonoTime]) =
  ## Add the hits found so far, until `deadline`. With none, only what is
  ## queued now: the searchers may fill the queue as fast as it is taken.
  let prefix = s.root.rootPrefix
  if deadline.isNone:
    var hits = s.run.takeHits(int.high)
    s.addHits(prefix, hits)
    return
  while true:
    var hits = s.run.takeHits(TakeBatch)
    if hits.len == 0:
      return
    s.addHits(prefix, hits)
    if deadline.outOfTime:
      return
