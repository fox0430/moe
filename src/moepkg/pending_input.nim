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

## Single-entry API for the aggregated pending-input FSMs. Callers must not
## poke individual fields when resetting; cancelAll keeps the list in one place
## for Escape, Ctrl-C and a failed command.

import std/options

import types, key_bindings

const CtrlW = KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl})

const AnswerDiscard* = Command(
  name: "recovery-manager-answer-discard",
  description: "Answer whether to discard a preserved copy",
  kind: ctOperatorPending,
  operatorType: "recovery-discard",
) ## The key `D` of the recovery manager waits for. Not bindable on its own.

proc question*(registry: KeyBindingRegistry): string =
  ## What the key waited for answers, or "". Read from the wait on every draw,
  ## so it shows as long as the next key answers it and no longer.
  let waiting = registry.operandCommand
  if waiting.isSome and waiting.get.name == AnswerDiscard.name:
    "D again discards this preserved copy, any other key cancels"
  else:
    ""

proc isActive*(pi: PendingInputState, registry: KeyBindingRegistry): bool =
  ## True iff any pending-input FSM is active.
  pi.pendingOperator.isSome or pi.pendingTextObject.isSome or
    pi.pendingCommand != PendingNone or registry.hasActiveSequence()

proc waitsForOperand*(pi: PendingInputState, registry: KeyBindingRegistry): bool =
  ## The next key ends a command already begun: a later key of a sequence
  ## (`gg`, `<C-w>j`) or its argument (f/t/r, a register, a text object), which
  ## Vim reads without mappings. After a count or an operator comes a command
  ## of its own, which mappings may take.
  pi.pendingTextObject.isSome or pi.pendingCommand != PendingNone or
    registry.isWaitingForChar or registry.isMidSequence

proc typedKeys*(pi: PendingInputState, registry: KeyBindingRegistry): string =
  ## The keys typed for the command being built, as Vim's showcmd shows them.
  if pi.pendingOperator.isSome:
    result.add(pi.pendingOperator.get.typedKeys)
  if pi.pendingTextObject.isSome:
    result.add(pi.pendingTextObject.get.typedKeys)
  if pi.pendingCommand in {PendingWindowCmd, PendingWindowGCmd}:
    result.add(CtrlW.keyComboLabel)
  if pi.pendingCommand == PendingWindowGCmd:
    result.add("g")
  result.add(registry.typedKeys)

proc cancelOperatorPending*(pi: var PendingInputState): bool {.discardable.} =
  ## Drop the operator-pending gesture whole, as Vim's clearop does: the
  ## operator with the register named for it, and the text object that is the
  ## second half of it. Returns true iff an operator or text object was pending.
  var cleared = false
  if pi.pendingOperator.isSome:
    pi.pendingOperator = none(PendingOperator)
    cleared = true
  if pi.pendingTextObject.isSome:
    pi.pendingTextObject = none(PendingTextObject)
    cleared = true
  cleared

proc cancelAll*(
    pi: var PendingInputState, registry: KeyBindingRegistry
): bool {.discardable.} =
  ## Reset every pending-input FSM. Returns true iff something was actually
  ## cleared (callers use this for double-Escape UX).
  var cleared = false
  if pi.cancelOperatorPending():
    cleared = true
  if registry.clearAllPending():
    cleared = true
  if pi.pendingCommand != PendingNone:
    pi.pendingCommand = PendingNone
    cleared = true
  cleared
