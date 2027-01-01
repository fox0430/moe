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

## Public types for the KeyRouter dispatcher.
##
## KeyRouter owns runtime-mapping dispatch decisions. Built-in command
## resolution (sequence / single binding / numeric prefix / `f t r` operand
## waits) is wrapped by `resolveBuiltin` (key_router.nim), which maps
## `KeyBindingRegistry.processKey` onto the `rrCommand` variant carrying the
## resolved `Command`. `Command` is intentionally *not* re-exported (only
## `options` is) so the `editor_types` `except Command` guard keeps working
## through `import key_router`.

import std/[options, deques]

import ../key_bindings
from ../types import InsertResume
from ../command_line/types import ExecLine

# Re-export support libs only; deliberately *not* re-exporting `Command` or
# other `key_bindings` types so callers must import them explicitly and the
# editor_types `except Command` guard keeps working through `import key_router`.
export options

type
  ReplayDepths* = object ## How deep in replays an input runs.
    playback*: int ## Registers and mappings' right-hand sides it runs in
    executing*: int ## Registers it runs in, as Vim's reg_executing
    repeating*: bool
      ## It types an Insert record again, which the record does not take (see
      ## `InsertTyping.repeating`)
    stuffed*: int ## Keys a prompt's Ctrl-R stuffed that it runs in

  RepeatedInsert* = ref object ## An Insert record `.`, Ctrl-A or a count types again.
    typed*: seq[TypedInput] ## What one round types
    newLine*: Option[int]
      ## Each round starts with Enter on the line above the last this many, as
      ## the count of o and O does
    leave*: bool ## Leave Insert after the last round
    outer*: ReplayDepths ## The depths it was put in at, which leaving runs at

  QueuedKind* = enum
    qkKey
    qkBreak
      ## Where a register's recording had an input that is not a key, which
      ## ended the command before it.
    qkClick ## A click a register's recording ended a waiting operator with
    qkSelection
      ## Where a register's recording had the mouse select, which stops the
      ## replays there
    qkError ## What a register cannot run, which stops the replays there
    qkRegister ## A register `@x` runs, which puts its inputs in front once read
    qkExecLine ## The `:` line `@:` runs
    qkResumeInsert
      ## The Insert Ctrl-o waits for, set aside while what is in front of it
      ## runs, as Vim's put_reedit_in_typebuf. An error drops it with them.
    qkPaste ## A paste, which runs after the inputs before it as Vim's K_PS
    qkRepeatInsert ## The next step of an Insert record typed again

  QueuedKey* = object ## An input waiting in the typeahead, with the depths it runs at.
    depths*: ReplayDepths
    stuffed*: bool ## Put in as Vim's stuff buffer is, not its typebuf
    case kind*: QueuedKind
    of qkKey:
      input*: KeyInput
    of qkBreak, qkSelection:
      discard
    of qkClick:
      row*, cell*: int
    of qkError:
      message*: string
    of qkRegister:
      register*: seq[string] ## Its recorded inputs
      registerTimes*: int
    of qkExecLine:
      line*: ExecLine
      lineTimes*: int
      lineTyped*: bool ## The key that ran `@:` was typed
      lineAsRegister*: bool ## `@:`'s, which the count repeats
      lineAsksHost*: bool
        ## The host has not been asked yet whether it takes the line, as keys
        ## were put in front of it
    of qkResumeInsert:
      resume*: InsertResume ## What the wait was before it was set aside
    of qkPaste:
      text*: string
      letsHeldGo*: bool ## It came while keys were held for a mapping, which it ends
    of qkRepeatInsert:
      repeated*: RepeatedInsert
      repeatRounds*: int ## Rounds left, this one too; none when leaving is next
      repeatStep*: int ## The step of the round next, the new line first if any

  TimeoutPolicy* = object
    timeoutlen*: int ## Milliseconds; mirror of config.standard.timeoutlen
    enabled*: bool

  RouteResultKind* = enum
    rrRunMapping
      ## A runtime mapping fired. Its left-hand side took `lhsKeys` off the
      ## typeahead, the last of them at `depths`; the caller records their
      ## typed keys and runs `mapping`.
    rrWaiting
      ## The keys at the head of the typeahead start a longer mapping: the
      ## router holds them for more. `waitsForTimeout` is true for
      ## runtime-mapping prefixes (`nextTimeoutMs` says whether to arm the
      ## timer); built-in sequence prefixes never time out (Vim spec).
    rrCancelled ## Escape consumed pending state.
    rrUnhandled
      ## From `routeHead`: no mapping takes the key at the head of the
      ## typeahead, which runs as it is. From `resolveBuiltin`: the key may
      ## already have been *consumed* as an invalid-sequence terminator — see
      ## that proc's note; do not blindly re-process `key`.
    rrCommand
      ## A built-in binding/sequence was resolved. `command` carries the
      ## resolved `Command`; the caller executes it (Normal-mode dispatcher).

  RouteResult* = object
    case kind*: RouteResultKind
    of rrRunMapping:
      mapping*: RuntimeKeyMapping
      lhsKeys*: seq[KeyInput]
      depths*: ReplayDepths
    of rrWaiting:
      waitsForTimeout*: bool
    of rrUnhandled:
      key*: KeyCombo
    of rrCancelled:
      discard
    of rrCommand:
      command*: Command

  KeyRouter* = ref object
    registry*: KeyBindingRegistry
    policy*: TimeoutPolicy
    held*: int
      ## How many keys at the head of the typeahead the router holds for a
      ## longer mapping, as Vim leaves them in its typebuf. The typeahead holds
      ## nothing else then.
    stuffedDepth*: int ## See `ReplayDepths.stuffed`
    breakcheckSliceMs*: int = 30
      ## How long a drain runs between looks for a typed Ctrl-C.
    mapExpandDepth*: int
      ## Mappings expanded since an input last ran, as Vim's mapdepth, which
      ## `MaxMapDepth` bounds.
    typeahead*: Deque[QueuedKey]
      ## Inputs waiting to run, the next first, as Vim's typeahead. A replay
      ## puts its keys in front of the keys already there.
