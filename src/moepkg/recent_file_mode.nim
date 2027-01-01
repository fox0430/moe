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

## The recent files: the ones ~/.local/share/recently-used.xbel records, listed
## in Normal mode.

import std/[options, os, sequtils, strutils, uri]

import pkg/results

import buffer/core, unicode_utils
import types/recent_file_mode_types

export recent_file_mode_types

proc newRecentFileModeState*(): RecentFileModeState =
  RecentFileModeState()

proc getRecentUsedXbelPath*(): string =
  ## Return the path to the recently-used.xbel file
  getHomeDir() / ".local/share/recently-used.xbel"

proc getRecentUsedFiles*(xbelPath: string): Result[seq[string], string] =
  ## Return file paths from recently-used.xbel
  ##
  ## The xbel file is in freedesktop.org bookmark format:
  ## <bookmark href="file:///home/user/file.txt" ...>

  if not fileExists(xbelPath):
    return Result[seq[string], string].ok @[]

  var xbelBuffer: string
  try:
    xbelBuffer = readFile(xbelPath)
  except CatchableError as e:
    return Result[seq[string], string].err e.msg

  var files: seq[string]
  # Parse bookmark href attributes containing file:// URIs
  # Format: <bookmark href="file:///path/to/file" ...>
  const hrefPrefix = "href=\"file://"
  var pos = 0
  while true:
    pos = xbelBuffer.find(hrefPrefix, pos)
    if pos == -1:
      break
    pos += hrefPrefix.len
    let endPos = xbelBuffer.find('"', pos)
    if endPos == -1:
      break
    let rawPath = xbelBuffer[pos ..< endPos]
    # Decode URL-encoded characters (e.g., %20 -> space)
    files.add decodeUrl(rawPath)
    pos = endPos

  return Result[seq[string], string].ok files

proc loadRecentFiles*(state: RecentFileModeState): Result[void, string] =
  ## Load recent files into state
  let xbelPath = getRecentUsedXbelPath()
  let filesResult = getRecentUsedFiles(xbelPath)
  if filesResult.isErr:
    return Result[void, string].err filesResult.error

  state.items = @[]
  for path in filesResult.get:
    state.items.add RecentFileEntry(path: path)

  return Result[void, string].ok()

proc entryAt*(state: RecentFileModeState, row: int): Option[RecentFileEntry] =
  if row in 0 ..< state.items.len:
    some(state.items[row])
  else:
    none(RecentFileEntry)

proc createRecentFileTextBuffer*(state: RecentFileModeState): TextBuffer =
  ## Create a TextBuffer from the recent files, a row for each. The paths are
  ## sanitized, as a line break in one would take a second row.
  result = newListingBuffer(state.items.mapIt(sanitizeForDisplay(it.path)).join("\n"))
  result.isUtilityBuffer = true
