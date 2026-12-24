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

## The keys of Vim's more-prompt and hit-enter prompt under the temporary
## messages (e.g. :jump output).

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
  ui.tempMessagesMore = showsMore(0, lines.len, rows)
  ui.tempMessagesKeys = false

proc clearTempMessages*(ui: var UiState) =
  ui.tempMessages = @[]
  ui.tempMessagesTop = 0
  ui.tempMessagesMore = false
  ui.tempMessagesKeys = false

proc morePromptUp*(ui: UiState): bool =
  ## Vim's more-prompt is up over the messages.
  ui.tempMessages.len > 0 and ui.tempMessagesMore

const MorePromptKeys* =
  "-- More -- SPACE/d/j: screen/page/line down, b/u/k: up, q: quit "

proc tempMessagePrompt*(ui: UiState): string =
  ## The prompt under the messages.
  if not ui.tempMessagesMore:
    "Press ENTER or type command to continue"
  elif ui.tempMessagesKeys:
    MorePromptKeys
  else:
    "-- More --"

type
  PromptAnswerKind* = enum
    paScroll ## Show the messages from `top`.
    paIgnore ## Use the key up and stay as it is.
    paListKeys ## Use the key up and list the more-prompt's keys.
    paDismiss ## Dismiss the messages, using the key up.
    paRunKey ## Dismiss the messages and put the key back to run.

  PromptAnswer* = object
    case kind*: PromptAnswerKind
    of paScroll:
      top*: int
      more*: bool ## The more-prompt is up after it.
    else:
      discard

  ScrollKey = enum
    scNone
    scLineDown
    scHalfDown
    scScreenDown
    scToEnd
    scLineUp
    scHalfUp
    scScreenUp
    scToStart

proc isSpecialKey(key: KeyCombo, special: SpecialKey): bool =
  ## `special`, also with Shift or Ctrl, as Vim 9.2's prompts take <CR> and
  ## <BS>.
  key.isSpecial and key.special == special and key.modifiers <= {kmShift, kmCtrl}

proc isEnterOrNl(key: KeyCombo): bool =
  ## <CR> or <NL>, also as the character or Ctrl-M / Ctrl-J.
  key.isSpecialKey(skEnter) or key.isPlainChar("\r") or key.isPlainChar("\n") or
    key.isCtrl('m') or key.isCtrl('j')

proc hitEnterScrollKey(key: KeyCombo): ScrollKey =
  ## The scroll keys Vim's hit-enter prompt takes too (`wait_return`).
  if key.isSpecial:
    if key.modifiers != {}:
      return scNone
    case key.special
    of skDown: scLineDown
    of skPageDown: scScreenDown
    of skUp: scLineUp
    of skPageUp: scScreenUp
    else: scNone
  elif key.isPlainKey:
    case key.char
    of "j": scLineDown
    of "d": scHalfDown
    of "f": scScreenDown
    of "k": scLineUp
    of "u": scHalfUp
    of "b": scScreenUp
    of "g": scToStart
    else: scNone
  else:
    scNone

proc morePromptScrollKey(key: KeyCombo): ScrollKey =
  ## The scroll keys of Vim's more-prompt (`:h more-prompt`).
  if key.isEnterOrNl:
    scLineDown
  elif key.isPlainChar(" ") or key.isCtrl('f'):
    scScreenDown
  elif key.isPlainChar("G"):
    scToEnd
  elif key.isCtrl('h') or key.isSpecialKey(skBackspace):
    scLineUp
  elif key.isCtrl('b'):
    scScreenUp
  else:
    key.hitEnterScrollKey

proc scrolled(k: ScrollKey, top, lineCount, rows: int): PromptAnswer =
  let
    last = lastTempMessageTop(lineCount, rows)
    # Half the screen, as Vim's, which the border and the prompt are part of.
    half = max(1, (rows + 2) div 2)
    target =
      case k
      of scNone:
        top
      of scLineDown:
        top + 1
      of scHalfDown:
        top + half
      of scScreenDown:
        top + rows
      of scToEnd:
        last
      of scLineUp:
        top - 1
      of scHalfUp:
        top - half
      of scScreenUp:
        top - rows
      of scToStart:
        0
    newTop = clamp(target, 0, last)
  # Going up never leaves the more-prompt, even on a screen grown to fit the
  # messages, as in Vim 9.2.
  PromptAnswer(
    kind: paScroll,
    top: newTop,
    more: k >= scLineUp or showsMore(newTop, lineCount, rows),
  )

proc endsPrompt(key: KeyCombo): bool =
  ## The keys both prompts only end on.
  key.isPlainChar("q") or key.isCtrlC

proc answerMoreKey(key: KeyCombo, top, lineCount, rows: int): PromptAnswer =
  let scroll = key.morePromptScrollKey
  if scroll != scNone:
    scroll.scrolled(top, lineCount, rows)
  elif key.endsPrompt or
      (key.isSpecial and key.modifiers == {} and key.special == skEscape):
    PromptAnswer(kind: paDismiss)
  elif key.isPlainChar(":"):
    PromptAnswer(kind: paRunKey)
  else:
    PromptAnswer(kind: paListKeys)

proc answerHitEnterKey(key: KeyCombo, top, lineCount, rows: int): PromptAnswer =
  if key.isEnterOrNl or key.isPlainChar(" ") or key.endsPrompt:
    return PromptAnswer(kind: paDismiss)
  let scroll = key.hitEnterScrollKey
  if scroll == scNone:
    PromptAnswer(kind: paRunKey)
  elif scroll >= scLineUp:
    # Vim 9.2 scrolls back only when more than one line went off the top.
    if rows > 0 and lastTempMessageTop(lineCount, rows) > 1:
      scroll.scrolled(top, lineCount, rows)
    else:
      PromptAnswer(kind: paIgnore)
  elif showsMore(top, lineCount, rows):
    # A screen shrunk since hides lines again.
    scroll.scrolled(top, lineCount, rows)
  elif rows > 0 and lineCount >= rows:
    # Vim 9.2 ignores these once the messages fill the rows over the prompt.
    PromptAnswer(kind: paIgnore)
  else:
    PromptAnswer(kind: paRunKey)

proc answerPromptKey*(ui: UiState, key: KeyCombo, rows: int): PromptAnswer =
  ## What typed `key` does at the prompt under the messages.
  let
    lineCount = ui.tempMessages.len
    top = shownTempMessageTop(ui.tempMessagesTop, lineCount, rows)
  if ui.morePromptUp:
    key.answerMoreKey(top, lineCount, rows)
  else:
    key.answerHitEnterKey(top, lineCount, rows)

proc scrollTempMessages*(ui: var UiState, top: int, more: bool) =
  ui.tempMessagesTop = top
  ui.tempMessagesMore = more
  ui.tempMessagesKeys = false

proc listMorePromptKeys*(ui: var UiState) =
  ## List the more-prompt's keys, as Vim does after input it does not take.
  ui.tempMessagesKeys = true
