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

## Jumping to a file: the LSP jumps, the list viewers, document links, `gx`
## and a picker all go through `jumpToFile`, which opens the file as `:e`
## does, or `jumpTo`, which takes a buffer too.

import std/[options, os]

import pkg/results

import types/editor_types, editor_window, editor_buffers, viewer_mode, buffer

export
  editor_buffers.addToJumpList, editor_buffers.ColumnUnit, editor_buffers.TargetPosition

type OpenOutcome* = enum
  ## How `jumpToFile` ended.
  ooOpened ## The window shows another buffer now.
  ooMoved ## The cursor moved in the buffer the window already showed.
  ooStayed
    ## No position, and the window showed the file already: no jump is
    ## recorded. A window opened for the jump stays, as Vim's `:sb` on the
    ## current buffer still splits.

type JumpWindow = object
  opened: bool ## A window was opened for the jump.
  splitFrom: EditorWindow ## The window it was split off, nil when it was not.

proc splitForJump(e: Editor, placement: ViewerPlacement): Result[JumpWindow, string] =
  ## Make the window a jump lands in: from the FileTree sidebar the one it
  ## serves (opened beside it when it is alone), then a `placement` split of
  ## it.
  let opened = ?e.leaveSidebar()
  if opened:
    # That window is new already: jump into it rather than split it again.
    return ok(JumpWindow(opened: true))
  let origin = e.activeWindow
  case placement
  of vpInPlace:
    return ok(JumpWindow())
  of vpVSplit:
    discard ?e.vsplit()
  of vpHSplit:
    discard ?e.hsplit()
  ok(JumpWindow(opened: true, splitFrom: origin))

type JumpSubject* = object ## What a jump shows: a file, or a buffer of the editor.
  case isBuffer*: bool
  of false:
    path*: string
  of true:
    id*: BufferId

proc shows(e: Editor, subject: JumpSubject): bool =
  if subject.isBuffer:
    e.activeBuffer().id == subject.id
  else:
    e.activeBuffer().bufferHoldsFile(subject.path)

proc resolve(e: Editor, subject: JumpSubject): Result[Landing, string] =
  ## The move that shows `subject`, as `:b` or `:e` would make it.
  if subject.isBuffer:
    e.resolveBuffer(subject.id)
  else:
    let landing = e.resolveFile(subject.path)
    if landing.isErr:
      return err("Failed to open file: " & landing.error)
    landing

proc jumpTo*(
    e: Editor,
    subject: JumpSubject,
    at: Option[TargetPosition],
    placement: ViewerPlacement,
    asSplitFile = false,
): Result[OpenOutcome, string] =
  ## `jumpToFile` for a file or a buffer of the editor, a buffer shown as `:b`
  ## shows it. As with `:b` and in Vim, going to another buffer is a jump.
  ## With `asSplitFile`, a split onto a file makes it the alternate of the
  ## window split, as `:split file` does and Vim's `:sb` and `<C-w>]` do not.
  let
    side = e.activeWindow
    previous = e.windowManager.previousWindow
  let split = e.splitForJump(placement)
  if split.isErr:
    e.restoreSidebarFocus(side, previous)
    return err("Failed to open window: " & split.error)

  var landing = none(Landing)
  if not e.shows(subject):
    let resolved = e.resolve(subject)
    if resolved.isErr:
      if split.get.opened:
        # Don't leave the window opened for the jump behind
        discard e.closeInTabPage(e.activeWindow)
      e.restoreSidebarFocus(side, previous)
      return err(resolved.error)
    landing = some(resolved.get)
  elif at.isNone:
    return ok(ooStayed)

  # Nothing can refuse the move now. Where it starts is a jump, as Vim's
  # setpcmark, taken in the window the jump lands in: a jump from the sidebar
  # starts on the file it serves, not the listing. Recorded before the move,
  # so an empty [No Name] the file takes the place of hands the jump on.
  e.addToJumpList(e.state.jumpHere)
  if landing.isNone:
    if e.activeWindow.placesJumpCursor:
      e.placeCursor(at.get)
    return ok(ooMoved)
  e.land(landing.get, at)
  if asSplitFile and not subject.isBuffer and split.get.splitFrom != nil:
    split.get.splitFrom.splitOntoFile(e.tabBuffer(e.activeWindow))
  ok(ooOpened)

proc jumpToFile*(
    e: Editor,
    path: string,
    at = none(TargetPosition),
    placement: ViewerPlacement = vpInPlace,
): Result[OpenOutcome, string] =
  ## Show `path` in the active window, or in a `placement` split of it, with the
  ## cursor `at` a position, or where `:e` puts it without one. A jump that
  ## lands joins the jump list. With no position and the file shown there
  ## already, no jump is recorded, as with Vim's `:b` and `:sb` on the current
  ## buffer; a split asked for still opens. On failure the focus goes back
  ## where it was.
  e.jumpTo(JumpSubject(isBuffer: false, path: path), at, placement)

proc followFileLink*(e: Editor, path: string): bool =
  ## Jump to `path`, the target of a link, as `gx` and an LSP document link do,
  ## and say in the status line how it went. False when it failed.
  let jumped = e.jumpToFile(path)
  if jumped.isErr:
    e.state.statusMessage = jumped.error
    return false
  e.state.statusMessage =
    if jumped.get == ooStayed:
      "Already in this file"
    else:
      "Opened: " & path.extractFilename
  true
