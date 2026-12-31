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

## Requests for a frame, for the changes a frame cannot tell from what it
## compares (`FrameKey`): they come from outside the editor's state, such as a
## terminal's output, or leave nothing to compare, such as a cache an LSP
## request failed to fill.

type
  RedrawReason* = enum
    ## Why a frame was requested, for the redraw check's log.
    rrKeyTimeout ## A key held for a mapping ran once the wait ran out
    rrPendingOps ## Queued external commands started
    rrLspCache ## An LSP cache was dropped or filled outside a response's frame
    rrAutoHover ## The diagnostic hover opened or closed
    rrTerminal ## A terminal printed, resized or exited
    rrReload ## The config was read again
    rrHighlight ## Highlighting went on over frames
    rrScroll ## A smooth scroll is under way
    rrPicker ## The picker's preview read or colored more, or its matches were found

  WindowFrameKey* = object
    ## What a window shows, as far as a frame can tell without drawing it.
    bufferId*: int
    contentVersion*: int
    decorationVersion*: int
    folds*: tuple[shapeGen, flagGen, level: int, disabled: bool]
    modified*: bool
    mode*: int
    view*: int ## The listing it shows, which may be in Normal mode
    cursor*: tuple[line, column: int]
    top*: tuple[line, wrapOffset, leftCell: int]
    rect*: tuple[x, y, width, height: int]

  FrameKeyPart* = enum
    ## A part of `FrameKey`, for the redraw check's log.
    fkWindows
    fkBuffers
    fkMode
    fkMessages
    fkSearchCount
    fkGit
    fkLsp
    fkNotifications
    fkYankHighlight
    fkScreenCursor
    fkPicker

  FrameKey* = object
    ## What a frame shows that can change without a key, gathered every frame
    ## and compared to the one of the frame last drawn.
    windows*: seq[WindowFrameKey] ## The current tab page's.
    activeWindow*: int
    tabPages*: tuple[active, count: int]
    buffers*: tuple[count: int, modified: int]
      ## Every buffer the tab line lists, and a hash of which are modified
    mode*: tuple[mode, overlay: int]
    messages*: tuple[status, commandLine, waitNotice, lspProgress: string]
    tempMessages*: seq[string]
    tempMessagesTop*: int
    tempMessagePrompt*: string
    commandLineCursor*: int
    searchCount*: tuple[current, total: int, complete, shown: bool]
    gitRevision*: uint64
    lspActivity*: int
    notifications*: int
    yankLit*: bool
    screenCursor*: tuple[x, y: int, visible: bool]
    picker*:
      tuple[
        open: bool,
        items, gen, covered, rows, state: int,
        note: string,
        matchedAll: bool,
      ]
    pickerPreview*: tuple[bufferId, contentVersion, decorationVersion: int]
      ## The editor's buffer the picker previews, which no window may show

  RedrawState* = object
    reasons*: set[RedrawReason] ## Requested since the last frame drawn
    drawn*: FrameKey ## The key of the frame last drawn

proc request*(r: var RedrawState, reason: RedrawReason) =
  ## Ask for the next frame to be drawn.
  r.reasons.incl reason

proc requested*(r: RedrawState): bool =
  r.reasons != {}
