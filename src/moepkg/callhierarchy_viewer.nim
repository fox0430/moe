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

## The call hierarchy: the callers of a function or what it calls, as the
## language server reports them, listed in Normal mode.

import std/[strformat, options, os, strutils, tables]

import buffer/core, lsp_service, unicode_utils
import lsp/protocol/types as lspTypes
import types/callhierarchy_viewer_types

export callhierarchy_viewer_types

proc newCallHierarchyViewerState*(
    items: seq[lspTypes.CallHierarchyItem], viewKind: CallHierarchyViewKind
): CallHierarchyViewerState =
  ## Create a new call hierarchy viewer state
  let title =
    case viewKind
    of chvkPrepare: "Call Hierarchy"
    of chvkIncoming: "Incoming Calls"
    of chvkOutgoing: "Outgoing Calls"
  CallHierarchyViewerState(items: items, viewKind: viewKind, title: title)

proc entryAt*(
    state: CallHierarchyViewerState, row: int
): Option[lspTypes.CallHierarchyItem] =
  if row in 0 ..< state.items.len:
    some(state.items[row])
  else:
    none(lspTypes.CallHierarchyItem)

proc uriToPath(uri: string): string =
  ## Convert file:// URI to path
  lsp_service.uriToPath(uri)

proc formatLine*(item: lspTypes.CallHierarchyItem, lineText: string = ""): string =
  ## Format a call hierarchy item as a display line. `lineText` is the raw
  ## text of the target line, used to translate the LSP UTF-16 character
  ## offset into a rune-index column; pass "" to fall back to the raw offset.
  ## The server's texts are sanitized, as a line break in one would take a
  ## second row.
  let path = uriToPath(item.uri)
  let detail =
    if item.detail.isSome:
      " " & item.detail.get
    else:
      ""
  let line = item.selectionRange.start.line + 1
  let col =
    if lineText.len > 0:
      utf16ToCharIndex(lineText, item.selectionRange.start.character) + 1
    else:
      item.selectionRange.start.character + 1
  sanitizeForDisplay(item.name & detail & " (" & path) & fmt":{line}:{col})"

proc createCallHierarchyTextBuffer*(state: CallHierarchyViewerState): TextBuffer =
  ## Create a TextBuffer from the functions, a row for each. It is named by what
  ## they are.
  var fileCache = initTable[string, seq[string]]()
  proc formatItem(item: lspTypes.CallHierarchyItem): string =
    var lineText = ""
    if item.uri.startsWith("file://"):
      let path = uriToPath(item.uri)
      if not fileCache.hasKey(path):
        var lines: seq[string] = @[]
        if fileExists(path):
          try:
            lines = readFile(path).splitLines()
          except CatchableError:
            discard
        fileCache[path] = lines
      let lines = fileCache[path]
      let lineIdx = item.selectionRange.start.line
      if lineIdx >= 0 and lineIdx < lines.len:
        lineText = lines[lineIdx]
    formatLine(item, lineText)

  var rows: seq[string]
  for item in state.items:
    rows.add formatItem(item)
  result = newListingBuffer(rows.join("\n"))
  result.displayName = some(state.title)
