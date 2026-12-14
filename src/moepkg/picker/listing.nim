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

## What the sources listed on shirabe's threads share: where they list, and
## taking in the end of a run.

import std/[monotimes, options, os]

import ../[types, unicode_utils, logger]

proc rootPrefix*(root: string): string =
  ## `root` ending in a separator; an empty root stays empty.
  if root.len == 0 or root[^1] in {DirSep, AltSep}:
    root
  else:
    root & DirSep

proc outOfTime*(deadline: Option[MonoTime]): bool =
  deadline.isSome and getMonoTime() >= deadline.get

proc takeRoot*(s: PickerSession, kind: PickerRunKind): bool =
  ## Make the working directory `s`'s root. False, with the session failed,
  ## when there is none.
  try:
    s.root = getCurrentDir()
    true
  except OSError as error:
    s.run = failedRun(kind, "Cannot get the working directory: " & error.msg.forDisplay)
    false

proc liveListing*(s: PickerSession): bool =
  ## Whether `s`'s run may still list files or hits, as last told.
  not s.run.isNil and s.run.ended == preNone

proc finishListing*(s: PickerSession) =
  ## Once the run ended and all of it is taken, log what the tool said, the
  ## once it is seen to end. How it went follows from `run`.
  if not s.liveListing or s.run.state == preNone:
    return
  let run = s.run
  let said = run.messages
  for warning in said.warnings:
    logWarn("picker", warning)
  # A refused start is the session's to show, not the log's.
  let skip = if run.failure.len > 0: 1 else: 0
  for diagnostic in said.diagnostics[skip ..^ 1]:
    logWarn("picker", diagnostic)
  for link in run.passedLinks:
    logWarn("picker", link)
