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

## The references: the locations an LSP request found, when there are several,
## listed in Normal mode.

import std/[options, sequtils, strformat, strutils]

import buffer/core, unicode_utils
import types/references_viewer_types

export references_viewer_types

proc newReferencesViewerState*(
    items: seq[ReferenceItem], title: string = "References"
): ReferencesViewerState =
  ReferencesViewerState(items: items, title: title)

proc entryAt*(state: ReferencesViewerState, row: int): Option[ReferenceItem] =
  if row in 0 ..< state.items.len:
    some(state.items[row])
  else:
    none(ReferenceItem)

proc formatLine*(item: ReferenceItem): string =
  ## Format a location for display. The path is sanitized, as a line break in it
  ## would take a second row.
  fmt"{sanitizeForDisplay(item.path)} {item.line + 1} Line {item.column + 1} Col"

proc createReferencesTextBuffer*(state: ReferencesViewerState): TextBuffer =
  ## Create a TextBuffer from the locations, a row for each. It is named by what
  ## they are.
  result = newListingBuffer(state.items.map(formatLine).join("\n"))
  result.displayName = some(state.title)
