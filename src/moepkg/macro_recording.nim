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

## One `q<reg>...q` recording session over typed keys. Typed keys are recorded
## as they are read, as Vim's gotchars, and the key that stops the session
## drops what its read took, so the keys that start or stop a recording stay
## out of it. Replayed keys never reach it.

import std/[options, strscans, strutils, tables]

import types, key_bindings

proc isRecording*(m: MacroState): bool =
  m.recording.isSome

proc recordingRegister*(m: MacroState): Option[char] =
  if m.recording.isSome:
    some(m.recording.get.register)
  else:
    none(char)

proc startRecording*(m: var MacroState, register: char) =
  m.recording = some(MacroRecording(register: register))

proc endRead(r: var MacroRecording) =
  r.fetched = 0
  r.fetchGoesOn = false

proc endRead*(m: var MacroState) =
  ## An input that is not a key was read: the keys before it stay when the
  ## session stops, and the next read starts anew.
  if m.recording.isSome:
    m.recording.get.endRead()

proc addOutsideRead(r: var MacroRecording, key: string) =
  ## Record `key`, which no read takes, so it ends the one before.
  r.keys.add(key)
  r.endRead()

proc recordTypedKeys*(m: var MacroState, keys: openArray[KeyCombo]) =
  ## Append typed keys that no read takes, as an interrupt's Ctrl-C.
  if m.recording.isNone:
    return
  for key in keys:
    m.recording.get.addOutsideRead(keyComboToString(key))

proc fetchTypedKeys*(
    m: var MacroState, keys: openArray[KeyCombo], expands: bool = false
) =
  ## Record `keys` as a read takes them, after what the read before took if
  ## it only expanded a mapping, as Vim's vgetc goes on over mappings. A read
  ## that `expands` a mapping lets the next one go on with it.
  if m.recording.isNone:
    return
  if not m.recording.get.fetchGoesOn:
    m.recording.get.fetched = 0
  m.recording.get.fetchGoesOn = expands
  for key in keys:
    m.recording.get.keys.add(keyComboToString(key))
  m.recording.get.fetched += keys.len

proc unfetchTypedKeys*(m: var MacroState, count: int) =
  ## Take back the last `count` keys a read took, which go back unread, as
  ## Vim's ungetchars. Their next read goes on with this one.
  if m.recording.isNone:
    return
  let n = min(count, m.recording.get.fetched)
  m.recording.get.keys.setLen(m.recording.get.keys.len - n)
  m.recording.get.fetched -= n
  m.recording.get.fetchGoesOn = true

const BreakMark* = "<InputBreak>"
  ## Recorded where an input that is not a key came between the keys and ended
  ## what they had begun, so the playback ends it there too. It is no key, as
  ## Vim's K_PS is none.

proc recordBreak*(m: var MacroState) =
  ## Nothing to end for the playback before the first recorded key.
  if m.recording.isSome and m.recording.get.keys.len > 0:
    m.recording.get.addOutsideRead(BreakMark)

const ClickMarkStart = "<InputClick:"

proc clickMark*(row, cell: int): string =
  ## Recorded where a click ended an operator: the cell it was on, counted from
  ## the text area's top left, as `.` keeps it. No key, as `BreakMark`.
  ClickMarkStart & $row & "," & $cell & ">"

proc parseClickMark*(key: string): Option[tuple[row, cell: int]] =
  if not key.startsWith(ClickMarkStart):
    return
  var row, cell: int
  if key.scanf("<InputClick:$i,$i>$.", row, cell):
    result = some((row, cell))

proc recordClick*(m: var MacroState, row, cell: int) =
  ## As for a break, no operator of the playback's waits before its first key.
  if m.recording.isSome and m.recording.get.keys.len > 0:
    m.recording.get.addOutsideRead(clickMark(row, cell))

const SelectionMark* = "<InputSelection>"
  ## Recorded where the mouse selected text. The playback stops there
  ## in Normal mode: the keys after it would act on other text. No key, as `BreakMark`.

proc recordSelection*(m: var MacroState) =
  ## Also before the first recorded key, which acts on the selection.
  if m.recording.isSome:
    m.recording.get.addOutsideRead(SelectionMark)

proc stopRecording*(m: var MacroState, afterCtrlO: bool) =
  ## Save the session into its register, without the keys the read of the
  ## key that stops it took, as Vim's get_recorded.
  if m.recording.isNone:
    return
  let register = m.recording.get.register
  var keys = move m.recording.get.keys
  keys.setLen(max(0, keys.len - m.recording.get.fetched))
  m.recording = none(MacroRecording)
  # Like Vim, stopping with `<C-o>q` from Insert mode drops the `<C-o>` too.
  if afterCtrlO and keys.len > 0:
    let last = stringToKeyCombo(keys[^1])
    if last.isSome and last.get.isCtrlO:
      keys.setLen(keys.len - 1)
  m.registers[register] = keys

proc recordingLabel*(m: MacroState): string =
  ## Vim's "recording @a", read from state on every draw, so it shows again
  ## once a message that covered it is gone.
  if m.recording.isSome:
    "recording @" & m.recording.get.register
  else:
    ""
