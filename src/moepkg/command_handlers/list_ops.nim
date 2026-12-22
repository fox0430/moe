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

## Listing and jump side effects (jump list, change list, version, git conflicts),
## split out of result_processor.nim.

import std/[os, unicode]
from std/strutils import splitLines

import pkg/results

import
  ../[
    app_info, buffer, editor, git_conflict, hit_enter, read_only_registers,
    register_listing, registers, types, unicode_utils,
  ]

import editor_ops, handler_result

proc listingName(win: EditorWindow): string =
  ## A viewer's listing in `:jumps`, by the viewer, as Vim names a buffer with
  ## no file by its kind. A DiffViewer goes in the backup manager's entry.
  let mode =
    if win.modeState.kind == mskDiffViewer:
      EditorMode.DiffViewer
    else:
      win.viewerEntry.get.mode
  "[" & $mode & "]"

proc showListing*(e: Editor, lines: seq[string]) =
  e.state.ui.showTempMessages(lines, tempMessageRows(e.screenSize.height))

proc processJumpResult*(e: Editor, r: HandlerResult): bool =
  ## Show the jump list in a temp message. Returns true to continue.
  case r.kind
  of hrJumpList:
    if e.state.jumpList.len == 0:
      e.state.statusMessage = "Jump list is empty"
    else:
      var lines = @[" jump  line  col  file"]
      for row in e.state.jumpList.rows:
        let pos = row.jump
        let marker = if row.walked: ">" else: " "
        let lineNum = pos.line + 1
        let colNum = pos.column + 1
        let bufOpt = e.bufferById(pos.bufferId)
        let win = e.activeWindow
        let fileName =
          if win.viewerEntry.isSome and pos.bufferId == win.shownBufferId:
            win.listingName
          elif bufOpt.isSome:
            let buf = bufOpt.get
            if buf.fullPath.isSome:
              ($buf.fullPath.get).extractFilename
            else:
              "[No Name]"
          else:
            "[Invalid]"
        lines.add(
          marker & ($row.distance).align(4) & " " & ($lineNum).align(5) & " " &
            ($colNum).align(4) & "  " & fileName
        )
      # Not walking: where Ctrl-o starts, past the newest, as Vim's ex_jumps.
      if e.state.jumpList.index < 0:
        lines.add(">")
      e.showListing(lines)
    return true
  else:
    return true # Not the jump-list kind; caller misrouted (defensive)

proc processChangeResult*(e: Editor, r: HandlerResult): bool =
  ## Show the active buffer's change list in a temp message.
  ## Returns true to continue.
  case r.kind
  of hrChanges:
    let buf = e.activeBuffer()
    let live = buf.changeList.len
    if live == 0:
      e.state.statusMessage = "No changes"
    else:
      var lines = @["change  line  col  text"]
      let current = min(buf.changeListPos, live)
      for i in 0 ..< live:
        let pos = buf.changeList[i]
        let lineNum = pos.line + 1
        let colNum = pos.column + 1
        let marker = if i == current: ">" else: " "
        let text =
          if pos.line < buf.len:
            buf.getLine(pos.line).truncateToCharsWithSuffix(40)
          else:
            ""
        let changeNum = abs(current - i)
        lines.add(
          marker & ($changeNum).align(4) & " " & ($lineNum).align(5) & " " &
            ($colNum).align(4) & "  " & text
        )
      # As Vim's ex_changes, the end of the list is a bare marker.
      if current >= live:
        lines.add(">")
      e.showListing(lines)
    return true
  else:
    return true # Not the change-list kind; caller misrouted (defensive)

proc showRegisters*(e: Editor, names: string) =
  ## Show the registers in `names`, all when empty, in a temp message.
  var readOnly: seq[(char, Register)]
  for name in ReadOnlyRegisterNames:
    if names.len == 0 or name in names:
      let text = e.state.readOnlyRegisterText(e.activeBuffer, name)
      if text.isOk and text.get.len > 0:
        readOnly.add (name, toRegister(text.get, isLine = false))
  e.showListing(
    e.state.registers.registerListing(
      names, e.state.config.clipboard.enable, e.screenSize.width, readOnly
    )
  )

proc showVersion*(e: Editor) =
  ## Show the version information in a temp message.
  e.showListing(generateVersionInfoMessage().splitLines)

proc processConflictJumpResult*(e: Editor, r: HandlerResult): bool =
  ## Jump to the next or previous git conflict marker. Returns true to continue.
  case r.kind
  of hrConflictNext:
    let buf = e.activeBuffer()
    let fromLine = e.activeWindow.cursor.line
    let nxt = buf.findNextConflict(fromLine)
    if nxt.isSome:
      e.activeWindow.cursor.line = nxt.get.startLine
      e.activeWindow.cursor.column = 0
      e.updateViewportForCursor(e.cursor)
    else:
      e.state.statusMessage = "No next git conflict"
    return true
  of hrConflictPrev:
    let buf = e.activeBuffer()
    let fromLine = e.activeWindow.cursor.line
    let prv = buf.findPrevConflict(fromLine)
    if prv.isSome:
      e.activeWindow.cursor.line = prv.get.startLine
      e.activeWindow.cursor.column = 0
      e.updateViewportForCursor(e.cursor)
    else:
      e.state.statusMessage = "No previous git conflict"
    return true
  else:
    return true # Not a conflict-jump kind; caller misrouted (defensive)
