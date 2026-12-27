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

## The text a yank took, lit for a moment (`[Highlight] yank`), as Neovim's
## `vim.hl.on_yank`. Only the window that yanked lights it, and an edit of its
## buffer ends it.

import std/[monotimes, options, times]

import types, modes, registers, visual_block
import buffer/core

proc lightsYank(state: EditorState, register: Option[char]): bool =
  ## Whether a yank to `register` changes what is lit. The black hole register
  ## keeps nothing, and a macro's yanks would light only its last.
  state.config.highlight.yank and state.pendingInput.macroState.executingDepth == 0 and
    not register.get('0').isBlackHoleRegisterName

proc lightYank*(
    state: EditorState, buffer: TextBuffer, sel: VisualSelection, register: Option[char]
) =
  ## Light `sel`, which a yank to `register` took, in place of the yank lit
  ## before. One that took no text only puts that out.
  if not state.lightsYank(register):
    return
  var sel = sel
  if sel.kind == vskChar:
    # The buffer's last line has no line break to take.
    var (first, last) = (sel.start, sel.current)
    if last < first:
      swap(first, last)
    if last.line >= buffer.len - 1:
      last = BufferPosition(
        line: buffer.len - 1,
        column: min(last.column, buffer.getLineLen(buffer.len - 1) - 1),
      )
    if last < first:
      state.yankHighlight = none(YankHighlight)
      return
    sel.start = first
    sel.current = last
  state.yankHighlight = some(
    YankHighlight(
      window: state.activeWindow,
      buffer: buffer,
      contentVersion: buffer.contentVersion,
      selection: sel,
      area:
        if sel.kind == vskBlock:
          buffer.blockArea(sel, state.tabStop, measureWidest = false)
        else:
          BlockArea(),
    )
  )

proc lightYank*(
    state: EditorState, buffer: TextBuffer, range: OperatorRange, register: Option[char]
) =
  ## Light the text of `range`, as for a selection.
  if range.isEmpty:
    if state.lightsYank(register):
      state.yankHighlight = none(YankHighlight)
    return
  let sel = VisualSelection(
    start: range.start,
    current: range.endPos,
    active: true,
    kind: if range.isLinewise: vskLine else: vskChar,
  )
  state.lightYank(buffer, sel, register)

proc yankShownIn*(state: EditorState, window: EditorWindow): Option[YankHighlight] =
  ## The yank `window` shows lit. Its own selection hides it, as does turning
  ## the option off.
  if state.yankHighlight.isNone or not state.config.highlight.yank or
      window.mode.isVisualAllMode:
    return
  let yank = state.yankHighlight.get
  if yank.window == window and yank.buffer == window.buffer and
      yank.contentVersion == window.buffer.contentVersion:
    result = some(yank)

proc tickYankHighlight*(state: EditorState, now = getMonoTime()) =
  ## Put the light out once its time is over. The time starts at the
  ## first tick after a frame drew it, so that a slow frame takes none of it.
  if state.yankHighlight.isNone or not state.yankHighlight.get.drawn:
    return
  let until = state.yankHighlight.get.until
  if until.isNone:
    state.yankHighlight.get.until =
      some(now + initDuration(milliseconds = state.config.highlight.yankTimeout))
  elif now >= until.get:
    state.yankHighlight = none(YankHighlight)
