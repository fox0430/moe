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

## The keys of an open picker. Its mappings (`cmap`, as for Vim's input(),
## and none in its Normal mode) have had the key. A key that reads the list
## first brings it up to the query, so keys typed or replayed ahead of the
## frame act on what was typed; the rest edit the query as the command line's
## keys do, or in Normal mode, which Esc goes to, as Vim's keys do
## (`picker_normal`).

import std/[monotimes, options]

import ../[editor, types, key_bindings, prompt_line]
import ../picker/[session, render, layout, files]
import result_processor, handler_result, picker_normal

const PickerKeys = [
  (KeyCombo(isSpecial: true, special: skDown), paNext),
  (KeyCombo(isSpecial: false, char: "n", modifiers: {kmCtrl}), paNext),
  (KeyCombo(isSpecial: true, special: skUp), paPrevious),
  (KeyCombo(isSpecial: false, char: "p", modifiers: {kmCtrl}), paPrevious),
  (KeyCombo(isSpecial: true, special: skPageDown), paPageDown),
  (KeyCombo(isSpecial: true, special: skPageUp), paPageUp),
  (KeyCombo(isSpecial: false, char: "x", modifiers: {kmCtrl}), paSplit),
  (KeyCombo(isSpecial: false, char: "v", modifiers: {kmCtrl}), paVSplit),
  (KeyCombo(isSpecial: true, special: skDown, modifiers: {kmShift}), paPreviewDown),
  (KeyCombo(isSpecial: true, special: skUp, modifiers: {kmShift}), paPreviewUp),
]
  ## The keys a picker takes before its prompt does. Up and Down, Ctrl-P and
  ## Ctrl-N go through the list as in Vim's popup menu, round from one end to
  ## the other, not the history (Ctrl-Up and Ctrl-Down do that), and PageUp
  ## and PageDown page it, stopping at the ends.
  ## Shift-Down and Shift-Up scroll the preview, so only a picker showing none
  ## (nothing to preview, `[Picker] preview` off, or no room on the screen)
  ## leaves them to the prompt's unfiltered history; a literal character is
  ## Ctrl-Q's.

proc pickerAction(key: KeyCombo, previews: bool): Option[PickerAction] =
  for (k, action) in PickerKeys:
    if not previews and action in {paPreviewDown, paPreviewUp}:
      continue
    let same =
      if not k.isSpecial and k.modifiers == {kmCtrl}:
        key.isCtrl(k.char[0])
      else:
        key == k
    if same:
      return some(action)
  none(PickerAction)

proc syncPicker(e: Editor): bool =
  ## Bring the list up to the query before a key reads it. A key the user gave
  ## (typed, or mapped from one) acts on the list as last drawn, or on a query
  ## typed ahead of the frame, on what was listed by then. A live search's
  ## items not yet for the prompt are searched for at once, the hits come so
  ## far taken; until they come the key acts on the list shown, not waited
  ## for (`confirmPicker` beeps). A register's key waits for all the items
  ## first, as each command of a Vim macro ends before the next, so a replay
  ## does not depend on how fast they came; unless Ctrl-C cannot stop the
  ## wait. False when Ctrl-C stopped it.
  let
    s = e.state.picker
    prompt = e.state.input.line.text
  if e.state.pendingInput.macroState.executingDepth == 0 or
      e.blockingWait.interrupted.isNil:
    if not s.itemsAnswer(prompt):
      s.advanceListing(prompt, none(MonoTime))
      if not s.itemsAnswer(prompt):
        return true
    if s.answers(s.matchQuery(prompt), e.config.picker.fuzzy):
      return true
  elif not e.waitForListing():
    return false
  e.waitForMatches()

proc screenLayout(e: Editor): PickerLayout =
  ## The picker on the screen as it last was.
  e.state.pickerScreenLayout(e.screenSize.width, e.screenSize.height)

proc listHeight(e: Editor): int =
  max(1, e.screenLayout.list.height)

proc previewOnScreen(e: Editor): bool =
  e.screenLayout.previewShown

proc scrollPreview(e: Editor, direction: int) =
  ## Scroll the preview half its height, as telescope does. A frame drawn
  ## since the key was read may have left it no room.
  let height = e.screenLayout.preview.height
  if height > 0:
    e.scrollPickerPreview(direction * max(1, height div 2), getMonoTime(), height)

proc closePicker(e: Editor) =
  ## Close the picker. A query typed at it goes into its history, opened or
  ## not, as one typed at Vim's input() does.
  let line = e.state.input.line
  if line.typed:
    e.state.input.pickerHistory.addToHistory(
      line.text, e.config.persist.commandHistoryLimit
    )
  e.state.exitOverlay(okPicker)
  e.setMode(e.state.mode)

proc confirmPicker(e: Editor, placement: ViewerPlacement): ReplayOutcome =
  ## Open the selected item from the window the picker was over, once it
  ## closed. With none to open, or a split of a command, it beeps and stays
  ## open. Ctrl-C stopping the wait for the items stops the replay too.
  if not e.syncPicker():
    e.state.beep()
    return roAbort
  if not e.state.picker.itemsAnswer(e.state.input.line.text):
    # The hits of an earlier search: not what was asked for.
    e.state.beep()
    return roContinue
  let item = e.state.picker.selectedItem
  if item.isNone or (placement != vpInPlace and item.get.target.kind == ptkExCommand):
    e.state.beep()
    return roContinue
  let origin = e.state.picker.origin
  e.closePicker()
  let queued = e.hostResultRequestCount
  let opens = HandlerResult(
    kind: hrPickerOpen,
    pickerTarget: item.get.target,
    pickerPlacement: placement,
    pickerOrigin: origin,
  )
  if not e.processResult(opens, e.activeBuffer):
    return roQuit
  if e.hostResultRequestCount > queued: roAbort else: roContinue

proc editPickerLine(e: Editor, key: KeyCombo) =
  ## Edit the query with `key`. Erasing on an empty one leaves the picker
  ## open, as Vim's input() with a prompt of its own.
  if e.state.editPrompt(e.activeBuffer, key, e.state.input.pickerHistory) == leBeep:
    e.state.beep()

proc insertPastedTextInPicker*(e: Editor, text: string) =
  if e.state.picker.normal:
    discard e.state.input.line.pasteInNormal(text)
  else:
    discard e.state.input.line.insertPasted(text)

proc runPickerAction(e: Editor, action: PickerAction): ReplayOutcome =
  case action
  of paSplit:
    return e.confirmPicker(vpHSplit)
  of paVSplit:
    return e.confirmPicker(vpVSplit)
  else:
    discard
  if not e.syncPicker():
    e.state.beep()
    return roAbort
  let s = e.state.picker
  # The keys move down and up the screen, so toward the best on a list sorted
  # descending.
  let down = if e.config.picker.sortOrder == psoDescending: -1 else: 1
  case action
  of paNext:
    s.moveSelection(down, wrap = true)
  of paPrevious:
    s.moveSelection(-down, wrap = true)
  of paPageDown:
    s.moveSelection(down * e.listHeight)
  of paPageUp:
    s.moveSelection(-down * e.listHeight)
  of paHalfPageDown:
    s.moveSelection(down * max(1, e.listHeight div 2))
  of paHalfPageUp:
    s.moveSelection(-down * max(1, e.listHeight div 2))
  of paTop:
    s.moveSelection(-down * s.rowCount)
  of paBottom:
    s.moveSelection(down * s.rowCount)
  of paSplit, paVSplit:
    discard
  of paPreviewDown:
    e.scrollPreview(1)
  of paPreviewUp:
    e.scrollPreview(-1)
  roContinue

proc isHistoryKey(key: KeyCombo): bool =
  ## Ctrl-Up and Ctrl-Down, and Shift-Up and Shift-Down when no preview takes
  ## them, which recall the query history in Normal mode as in Insert.
  key.isSpecial and key.special in {skUp, skDown} and
    key.modifiers * {kmShift, kmCtrl} != {}

proc runNormalKey(e: Editor, key: PromptKey, keyCombo: KeyCombo): ReplayOutcome =
  ## Esc ends a pending `d`, `c` or `g`, or else closes the picker, as Ctrl-C
  ## does at any time. Ctrl-J moves down, as in Vim's Normal mode.
  let s = e.state.picker
  case key
  of pkEnter:
    if not (keyCombo.isCtrl('j') or not keyCombo.isSpecial and keyCombo.char == "\n"):
      if s.pendingKeys.len > 0:
        # A `d`, `c` or `g` takes no Enter, as Vim's `g<CR>` beeps.
        s.pendingKeys = ""
        e.state.beep()
        return roContinue
      return e.confirmPicker(vpInPlace)
  of pkLeave, pkRun:
    if s.pendingKeys.len > 0 and not keyCombo.isCtrlC:
      s.pendingKeys = ""
    else:
      e.closePicker()
    return roContinue
  of pkOther, pkArgument:
    discard

  if keyCombo.isHistoryKey:
    if s.pendingKeys.len > 0:
      s.pendingKeys = ""
      e.state.beep()
    else:
      # The whole query is what it recalls by, the character under the
      # cursor too.
      if e.state.input.line.lookfor.isNone:
        e.state.input.line.lookfor = some(e.state.input.line.text)
      e.editPickerLine(keyCombo)
      e.state.input.line.clampToChar
    return roContinue

  let action =
    case e.state.input.line.pickerNormalKey(s.pendingKeys, keyCombo)
    of pnkWait, pnkStay:
      return roContinue
    of pnkBeep:
      e.state.beep()
      return roContinue
    of pnkInsert:
      s.normal = false
      return roContinue
    of pnkClose:
      e.closePicker()
      return roContinue
    of pnkDown:
      paNext
    of pnkUp:
      paPrevious
    of pnkHalfPageDown:
      paHalfPageDown
    of pnkHalfPageUp:
      paHalfPageUp
    of pnkPageDown:
      paPageDown
    of pnkPageUp:
      paPageUp
    of pnkTop:
      paTop
    of pnkBottom:
      paBottom
  e.runPickerAction(action)

proc handlePickerKey(e: Editor, keyCombo: KeyCombo): ReplayOutcome =
  let key = e.state.input.line.takeKey(keyCombo, e.state.keyTyped, e.state.interrupted)
  if key == pkArgument:
    # What a Ctrl-R or a Ctrl-V waits for, whatever key it is.
    e.editPickerLine(keyCombo)
    return roContinue
  # Only Shift-Up and Shift-Down need the layout.
  let scrollKey =
    keyCombo.isSpecial and keyCombo.special in {skUp, skDown} and
    keyCombo.modifiers == {kmShift}
  let action = pickerAction(keyCombo, scrollKey and e.previewOnScreen)
  if action.isSome:
    if e.state.picker.pendingKeys.len > 0:
      # A `d`, `c` or `g` takes none of the list's keys, as Vim's operators
      # take no Down.
      e.state.picker.pendingKeys = ""
      e.state.beep()
      return roContinue
    return e.runPickerAction(action.get)
  if e.state.picker.normal:
    return e.runNormalKey(key, keyCombo)
  case key
  of pkEnter:
    e.confirmPicker(vpInPlace)
  of pkLeave, pkRun:
    if keyCombo.isCtrlC:
      e.closePicker()
    else:
      e.state.picker.normal = true
      e.state.input.line.leaveInsert
    roContinue
  of pkOther, pkArgument:
    e.editPickerLine(keyCombo)
    roContinue

proc handlePickerKeyCombo*(e: Editor, keyCombo: KeyCombo): ReplayOutcome =
  ## Run `keyCombo` on the open picker. Enter opens the selected item, Esc
  ## goes to Normal mode and Ctrl-C closes it. An Esc a mapping or a register
  ## puts in goes to Normal mode too, not opening the item as on the command
  ## line, so a recording that went to Normal mode does so when replayed. A
  ## query the key changed is matched from now, not from the next frame.
  result = e.handlePickerKey(keyCombo)
  if e.state.isPickerOverlay and not e.state.picker.isNil:
    let s = e.state.picker
    s.askPicker(s.matchQuery(e.state.input.line.text), e.config.picker.fuzzy)
