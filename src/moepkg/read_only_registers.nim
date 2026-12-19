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

## The read-only registers, as Vim's: what they hold is read where it lives
## (the Insert record, the last command line run, the buffer, the last
## search), not kept in a register of its own.

import std/[options, strutils]

import pkg/results

import types, registers, insert_record, unicode_utils
import buffer/core
import key_bindings/registry

const ReadOnlyRegisterNames* = ".:%/"
  ## The read-only registers in the order `:registers` lists them, as Vim's
  ## ex_display.

type
  TypedStepKind* = enum
    tsText # Text put in at the cursor, line breaks and tabs among it
    tsKey
      # A key that edits: Backspace, Delete, Left and Right with no modifier,
      # or one only Insert knows

  TypedStep* = object ## One step of typing an Insert record again
    case kind*: TypedStepKind
    of tsText:
      text*: string
    of tsKey:
      key*: KeyCombo

proc controlChar(k: KeyCombo): Option[char] =
  ## The control character a Ctrl key types, as Vim's register holds it.
  if k.isSpecial or k.modifiers != {kmCtrl} or k.char.len != 1:
    return none(char)
  let c = k.char[0].toUpperAscii
  if c in '@' .. '_':
    some(chr(ord(c) - 0x40))
  else:
    none(char)

proc typedAgain*(typed: openArray[TypedInput]): seq[TypedStep] =
  ## `typed` as the text and the edits typing it again makes, the one reading of
  ## the record that `:registers` and Ctrl-R share. Text that replaced some
  ## around the cursor, or left the cursor inside it (a pair put in whole), has
  ## Backspace and Delete before it and Left after it; a step over a closer is
  ## Right. What an edit took after the cursor that the record had not put there
  ## is left out, as it is not there where it is typed again. As Insert does,
  ## Enter, Tab and the erasing keys count with any modifier.
  var
    steps: seq[TypedStep]
    ahead = 0 # Characters the steps have put after the cursor
  template key(s: SpecialKey) =
    steps.add TypedStep(kind: tsKey, key: KeyCombo(isSpecial: true, special: s))

  template text(s: string) =
    if steps.len > 0 and steps[^1].kind == tsText:
      steps[^1].text.add s
    else:
      steps.add TypedStep(kind: tsText, text: s)

  template textAround(s: string, behind: int) =
    # `s` with its last `behind` characters after the cursor.
    text s
    for _ in 1 .. behind:
      key skLeft
      ahead.inc

  template deleteOwn() =
    if ahead > 0:
      key skDelete
      ahead.dec

  for t in typed:
    case t.kind
    of tiKey:
      let k =
        if t.does.isSome:
          KeyCombo(isSpecial: true, special: t.does.get)
        else:
          t.key
      if k.isSpecial:
        case k.special
        of skEnter:
          if t.splitPair:
            textAround("\n\n", 1)
          else:
            text "\n"
        of skTab:
          text "\t"
        of skBackspace:
          key skBackspace
        of skDelete:
          key skDelete
          ahead = max(0, ahead - 1)
        else:
          steps.add TypedStep(kind: tsKey, key: k)
      elif k.modifiers == {}:
        text k.char
      elif k.controlChar == some('\b'):
        key skBackspace
      else:
        steps.add TypedStep(kind: tsKey, key: k)
      if t.tookCloser:
        deleteOwn()
    of tiText:
      for _ in 1 .. t.removeBefore:
        key skBackspace
      for _ in 1 .. t.removeAfter:
        deleteOwn()
      if t.text.len > 0:
        textAround(t.text, t.text.charLen - t.cursorAt)
    of tiRight:
      key skRight
      ahead = max(0, ahead - 1)
    of tiReindent:
      discard
  steps

proc insertedText*(typed: openArray[TypedInput]): string =
  ## `typed` as `:registers` shows it and Ctrl-R Ctrl-R puts it in: what typing
  ## it again leaves on an empty line, but for a key only Insert knows. That
  ## goes in as its control character, as Vim's register holds the keys, or its
  ## `<...>` name, and so does a Backspace right after one, as what it erased
  ## is not known. A Tab is one character and a Backspace takes one, whatever
  ## 'expandtab' and 'softtabstop' made of them in the buffer.
  var
    before, after = "" # Around the cursor
    keyEnd = -1 # Where the last key put in as itself ends in `before`
  for step in typed.typedAgain:
    if step.kind == tsText:
      before.add step.text
      continue
    let k = step.key
    if k.isSpecial and k.modifiers == {} and
        k.special in {skBackspace, skDelete, skLeft, skRight}:
      case k.special
      of skBackspace, skLeft:
        if before.len == keyEnd:
          if k.special == skBackspace:
            before.add '\b'
            keyEnd = before.len
        elif before.len > 0:
          let at = before.prevCharStart(before.len)
          if k.special == skLeft:
            after.insert before[at ..^ 1]
          before.setLen at
      else:
        if after.len > 0:
          let size = min(after.runeSizeAt(0), after.len)
          if k.special == skRight:
            before.add after[0 ..< size]
          after.delete 0 ..< size
    else:
      if k.controlChar.isSome:
        before.add k.controlChar.get
      else:
        before.add keyComboToString(k)
      keyEnd = before.len
  before & after

proc lastInsertedTyped*(state: EditorState): Result[seq[TypedInput], string] =
  ## What `.` holds, to type again, or Vim's E29 before any Insert.
  if state.editState.lastInserted.isNone:
    return err(NoInsertedText)
  ok(state.editState.lastInserted.get)

proc readOnlyRegisterText*(
    state: EditorState, buffer: TextBuffer, name: char
): Result[string, string] =
  ## What the read-only register `name` holds for `buffer`, or Vim's error
  ## when it holds nothing yet; `.` as `:registers` shows it.
  case name
  of '.':
    ok((?state.lastInsertedTyped).insertedText)
  of ':':
    if state.input.commandState.lastRun.len == 0:
      return err("E30: No previous command line")
    ok(state.input.commandState.lastRun)
  of '%':
    if buffer.isNil or buffer.fullPath.isNone:
      return err("E32: No file name")
    ok(buffer.bufferName.get)
  of '/':
    if state.input.search.last.pattern.len == 0:
      return err("E35: No previous regular expression")
    ok(state.input.search.last.pattern)
  else:
    err("Not a read-only register: " & name)

proc readOnlyRegisterError*(
    state: EditorState, buffer: TextBuffer, name: char
): Option[string] =
  ## Vim's error when the read-only register `name` holds nothing yet, without
  ## making the text of `.`.
  if name == '.':
    if state.editState.lastInserted.isNone:
      return some(NoInsertedText)
    return none(string)
  let text = state.readOnlyRegisterText(buffer, name)
  if text.isErr:
    some(text.error)
  else:
    none(string)

proc readOnlyRegister*(
    state: EditorState, buffer: TextBuffer, name: char
): Result[Register, string] =
  ## The read-only register `name` as characters, as Vim puts it. `.` is not
  ## put but typed again (`putInserted`). A line feed in the others stands for
  ## a NUL, which a put does not break the line at.
  if name == '.':
    return err("\".\" is typed again, not put")
  let text = ?state.readOnlyRegisterText(buffer, name)
  ok(toRegister(text.replace('\n', '\0'), isLine = false))
