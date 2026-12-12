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

## Scrolling the temporary messages (e.g. :jump output) at the hit-enter
## prompt when they do not fit on the screen.

import std/options

import types, types/key_combo_types, key_bindings

proc tempMessageRows*(screenHeight: int): int =
  ## The rows left for the messages under their border and over the prompt.
  max(0, screenHeight - 2)

proc lastTempMessageTop*(lineCount, rows: int): int =
  max(0, lineCount - rows)

proc shownTempMessageTop*(top, lineCount, rows: int): int =
  ## The first message line shown: `top`, unless a screen grown since it was
  ## set fits more lines below it.
  clamp(top, 0, lastTempMessageTop(lineCount, rows))

proc showsMore*(top, lineCount, rows: int): bool =
  ## Lines are left below the shown ones, so Vim's more-prompt is up rather
  ## than its hit-enter prompt.
  rows > 0 and top < lastTempMessageTop(lineCount, rows)

proc showTempMessages*(ui: var UiState, lines: seq[string], rows: int) =
  ## Show `lines` from their first, as a fresh listing. The screen decides
  ## whether Vim's more-prompt is up as they go out, and as they scroll; then
  ## it stays as the screen resizes, as Vim's waits there for a typed key.
  ui.tempMessages = lines
  ui.tempMessagesTop = 0
  ui.tempMessagesMore = some(showsMore(0, lines.len, rows))

proc clearTempMessages*(ui: var UiState) =
  ui.tempMessages = @[]
  ui.tempMessagesTop = 0
  ui.tempMessagesMore = none(bool)

proc morePromptUp*(ui: UiState, rows: int): bool =
  ## Vim's more-prompt is up over the messages. `rows` decides only for
  ## messages not shown with `showTempMessages`.
  ui.tempMessages.len > 0 and
    ui.tempMessagesMore.get(showsMore(ui.tempMessagesTop, ui.tempMessages.len, rows))

proc scrollTempMessages*(ui: var UiState, top, rows: int) =
  ui.tempMessagesTop = top
  ui.tempMessagesMore = some(showsMore(top, ui.tempMessages.len, rows))

proc tempMessagePrompt*(ui: UiState, top, rows: int): string =
  ## The prompt under the messages, `top` the first shown.
  if ui.tempMessagesMore.get(showsMore(top, ui.tempMessages.len, rows)):
    "-- More --"
  else:
    "Press ENTER or type command to continue"

proc hitEnterScroll*(key: KeyCombo, top, lineCount, rows: int): Option[int] =
  ## The first message line to show after `key`, none when `key` does not
  ## scroll. Only messages taller than `rows` scroll, with the keys of Vim's
  ## more-prompt; Enter and Space keep dismissing them.
  let last = lastTempMessageTop(lineCount, rows)
  if rows <= 0 or last == 0:
    return none(int)
  let top = shownTempMessageTop(top, lineCount, rows)
  # Half the screen, as Vim's, which the border and the prompt are part of.
  let half = max(1, (rows + 2) div 2)
  var delta: int
  if key.isSpecial:
    if key.modifiers != {}:
      return none(int)
    case key.special
    of skDown:
      delta = 1
    of skUp:
      delta = -1
    of skPageDown:
      delta = rows
    of skPageUp:
      delta = -rows
    else:
      return none(int)
  elif key.char == "G" and key.modifiers - {kmShift} == {}:
    # At the hit-enter prompt Vim puts G back to run.
    return
      if top < last:
        some(last)
      else:
        none(int)
  elif key.modifiers != {}:
    return none(int)
  else:
    case key.char
    of "j":
      delta = 1
    of "k":
      delta = -1
    of "d":
      delta = half
    of "u":
      delta = -half
    of "f":
      delta = rows
    of "b":
      delta = -rows
    of "g":
      return some(0)
    else:
      return none(int)
  some(clamp(top + delta, 0, last))

proc endsMorePrompt*(key: KeyCombo): bool =
  ## The keys Vim's more-prompt ends on. It ignores the others.
  if key.isSpecial:
    key.modifiers == {} and key.special in {skEnter, skEscape}
  elif key.modifiers - {kmShift} == {} and key.char == ":":
    true
  elif key.modifiers == {}:
    key.char in [" ", "q"]
  else:
    key.isCtrlC or key.isCtrl('j')

proc dismissUsesKey*(key: KeyCombo, more: bool): bool =
  ## True when dismissing the messages uses `key` up rather than putting it
  ## back to run. `more` is whether the more-prompt was up.
  if key.isSpecial:
    key.modifiers == {} and
      (key.special == skEnter or (more and key.special == skEscape))
  elif key.modifiers == {}:
    key.char in [" ", "q"]
  else:
    key.isCtrlC or key.isCtrl('j')
