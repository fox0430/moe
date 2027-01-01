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

## The items each source lists, and how. A source collects them all when the
## picker opens, so a key typed right after `:picker` finds them there; the
## files and a search's hits come over time (`files.nim`, `grep.nim`), from
## the listing it names.

import std/[options, strutils]

when not defined(moe.embedded):
  import std/[algorithm, sequtils, tables]

import pkg/results

import ../types/[buffer_manager_types, editor_types]
import ../[types, buffer, editor_persist, unicode_utils, display_path, viewer_mode]
import files, grep
from ../editor_window import sidebarTarget
from ../editor_window_state import isSidebar

when not defined(moe.embedded):
  import ../editor_buffers

type
  PickerListingKind* = enum
    plkNone ## All the items are there when the picker opens
    plkFiles
    plkSearch
    plkLive ## A search for what is typed at the prompt

  PickerListing* = object
    ## What a source lists on other threads once the picker is open.
    scope*: PickerScope
    case kind*: PickerListingKind
    of plkNone, plkFiles:
      discard
    of plkSearch:
      pattern*: string
      fixed*: bool
      caseMode*: PickerSearchCase
    of plkLive:
      liveCase*: PickerSearchCase

  PickerContents* = object
    title*: string
    items*: seq[PickerEntry]
    message*: string ## Why there are no items, when it is not that none matched
    previews*: bool ## Whether the items name files or buffers to preview
    listing*: PickerListing

proc item(prefix, name: string, target: PickerTarget): PickerEntry =
  ## An item showing `name` after `prefix`, matched on `name`.
  let key = name.forDisplay
  PickerEntry(key: key, display: prefix & key, keyAt: prefix.charLen, target: target)

proc bufferItems(buffers: seq[TextBuffer], current: BufferId): PickerContents =
  ## `buffers`, as `:ls` lists them: the number, `%` for the window's own and
  ## `+` for a modified one, and the name.
  result.title = "Buffers"
  result.previews = true
  var width = 0
  for b in buffers:
    width = max(width, ($b.id.int).len)
  for b in buffers:
    let prefix =
      align($b.id.int, width) & " " & (if b.id == current: CurrentBufferMark else: " ") &
      (if b.isModified: "+" else: " ") & " "
    result.items.add item(
      prefix, b.canonicalLabel, PickerTarget(kind: ptkBuffer, buffer: b.id)
    )

proc terminalItems(e: Editor, current: BufferId): Result[PickerContents, string] =
  ## The Terminal sessions, the last shown first but for the window's own, so
  ## that Enter goes to another.
  when defined(moe.embedded):
    err(TerminalUnavailable)
  else:
    proc rank(b: TextBuffer): int =
      if b.id == current:
        -1
      else:
        e.bufferUse.shown.getOrDefault(b.id)

    let terminals = e.buffers.filterIt(e.isTerminalBuffer(it.id)).sortedByIt(-it.rank)
    var contents = bufferItems(terminals, current)
    contents.title = "Terminals"
    if terminals.len == 0:
      contents.message = "No terminals"
    ok(contents)

proc fileStillThere*(path: string): bool =
  ## Whether `path` is still a regular file, as telescope's oldfiles checks.
  ## Not a pipe or a device, which a read may block on.
  regularFileSize(path) >= 0

proc oldfileItems(e: Editor): PickerContents =
  ## The files the cursor positions file would hold if the editor saved now,
  ## the last used first, as telescope's oldfiles puts this session's ahead:
  ## without the window's own file, nor those gone.
  result.title = "Old files"
  result.previews = true
  if not e.config.persist.cursorPosition:
    result.message = "Cursor positions are not saved ([Persist] cursorPosition)"
    return
  let records = e.oldfiles
  if records.isErr:
    result.message = records.error.forDisplay
    return
  let current = e.tabBuffer(e.activeWindow).fullPath
  var gone = false
  for full in records.get:
    if current == some(full):
      continue
    let path = $full
    # The record keeps the gone ones, for a disk plugged in again.
    if not path.fileStillThere:
      gone = true
      continue
    result.items.add item("", path.homeReplace, PickerTarget(kind: ptkFile, path: path))
  if result.items.len == 0 and gone:
    result.message = "None of the files edited before are there"

proc sourceItems(): PickerContents =
  result.title = "Pickers"
  var width = 0
  for source in OfferedPickerSources:
    width = max(width, ($source).len)
  for source in OfferedPickerSources:
    var it =
      item("", $source, PickerTarget(kind: ptkExCommand, command: "picker " & $source))
    it.display = alignLeft($source, width) & "  " & PickerSourceDescriptions[source]
    result.items.add it

proc visualText(b: TextBuffer, area: VisualArea): Result[string, string] =
  ## The text of the Visual area `area` on its one line, as Vim's
  ## getregion() takes it: without the line break, a block to the line's end
  ## when it followed the ends.
  if area.start.line != area.cursor.line:
    return err("Cannot grep for text over more than one line")
  if area.start.line < 0 or area.start.line >= b.len:
    return ok("")
  let line = b.getLine(area.start.line)
  case area.kind
  of vskLine:
    ok(line)
  of vskChar, vskBlock:
    let first = min(area.start.column, area.cursor.column)
    var last = max(area.start.column, area.cursor.column)
    if area.kind == vskBlock and area.wanted.cell == LineEnd:
      last = int.high
    if first >= line.charLen:
      return ok("")
    ok(line.charSubStr(first, min(last, line.charLen - 1) - first + 1))

proc grepStringPattern*(e: Editor, visual: bool): Result[string, string] =
  ## What `:picker grep_string` searches for in the active window: the
  ## identifier under the cursor as `*` takes it, or with `visual` the text of
  ## the last Visual selection.
  let b = e.activeBuffer
  let text =
    if visual:
      if b.lastVisual.isNone:
        return err("E348: No string under cursor")
      ?b.visualText(b.lastVisual.get)
    else:
      let cursor = e.activeWindow.cursor
      let found = b.identUnderCursor(cursor)
      if found.isNone:
        ""
      else:
        b.getLine(cursor.line).charSubStr(
          found.get.startCol, found.get.endCol - found.get.startCol
        )
  if text.len == 0:
    return err("E348: No string under cursor")
  ok(text)

proc pickerScope(e: Editor): PickerScope =
  ## The files under the working directory the files and grep sources go
  ## through, as `[Picker]` says.
  PickerScope(
    hidden: e.config.picker.showHiddenFiles,
    ignored: e.config.picker.showIgnoredFiles,
    follow: e.config.picker.followSymlinks,
    ignore: e.config.picker.ignore,
  )

proc currentTab(e: Editor): BufferId =
  ## The tab marked as the window's own. A lone sidebar serves no window, so
  ## it has none.
  if e.activeWindow.isSidebar and e.sidebarTarget() < 0:
    BufferId(0)
  else:
    e.commandTab().id

proc collectPickerItems*(e: Editor, spec: PickerSpec): Result[PickerContents, string] =
  ## What `spec`'s source lists for the active window, or why it lists
  ## nothing to pick from.
  if spec.source.isNone:
    return ok(sourceItems())
  case spec.source.get
  of psFiles:
    ok(
      PickerContents(
        title: "Files",
        previews: true,
        listing: PickerListing(kind: plkFiles, scope: e.pickerScope),
      )
    )
  of psBuffers:
    ok(bufferItems(e.buffers, e.currentTab))
  of psTerms:
    e.terminalItems(e.currentTab)
  of psOldfiles:
    ok(e.oldfileItems())
  of psGrepString:
    let pattern = ?e.grepStringPattern(spec.visual)
    # 'ignorecase' alone, as `*` leaves 'smartcase' out.
    let caseMode = if e.state.ignorecase: pscInsensitive else: pscSensitive
    ok(
      PickerContents(
        title: "Grep: " & pattern.forDisplay,
        previews: true,
        listing: PickerListing(
          kind: plkSearch,
          scope: e.pickerScope,
          pattern: pattern,
          fixed: true,
          caseMode: caseMode,
        ),
      )
    )
  of psLiveGrep:
    # As `/` takes 'ignorecase' and 'smartcase', the upper case judged in the
    # regex dialect the search reads.
    let caseMode =
      if not e.state.ignorecase:
        pscSensitive
      elif e.state.smartcase:
        pscSmart
      else:
        pscInsensitive
    ok(
      PickerContents(
        title: "Live Grep",
        previews: true,
        listing: PickerListing(kind: plkLive, scope: e.pickerScope, liveCase: caseMode),
      )
    )

proc startListing*(s: PickerSession, listing: PickerListing, query: string) =
  ## Start what `listing` lists into `s`, if anything; a live search for the
  ## initial `query`.
  case listing.kind
  of plkNone:
    discard
  of plkFiles:
    s.startFiles(listing.scope)
  of plkSearch:
    s.startGrep(listing.pattern, listing.fixed, listing.caseMode, listing.scope)
  of plkLive:
    s.startLiveGrep(query, listing.liveCase, listing.scope)
