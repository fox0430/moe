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

## The jump list (Ctrl-o / Ctrl-i) and the rules every change to it keeps, as
## Vim's mark.c: one jump per line once cleaned up, at most `MaxJumpListLen`,
## and the walk either off (-1) or on an entry. Only this module changes it.

import std/sequtils

import buffer/core, buffer/span_edit

type
  JumpPosition* = object ## Represents a position in the jump list
    bufferId*: BufferId # BufferId of the target buffer (stable across buffer deletes)
    line*: int # Line number
    column*: int # Column position

  JumpListState* = object ## Jump list navigation state (Ctrl-o / Ctrl-i).
    entries: seq[JumpPosition] # Oldest first
    walkIndex: int = -1 # The entry Ctrl-o / Ctrl-i stands on, -1 when not walking

  JumpWalk* = enum
    ## How a step along the list went.
    jwMoved ## `walked` is the entry to go to.
    jwEmpty ## There is no jump at all.
    jwNotWalking ## Ctrl-i before any Ctrl-o.
    jwAtOldest
    jwAtNewest

  JumpRow* = tuple[walked: bool, distance: int, jump: JumpPosition]
    ## A line of `:jumps`: `distance` is the count Ctrl-o / Ctrl-i takes there.

  JumpClamp* = proc(line, column: int): tuple[line, column: int] {.closure.}

const MaxJumpListLen* = 100

proc initJumpList*(entries: seq[JumpPosition] = @[], index = -1): JumpListState =
  ## A list of `entries`, oldest first, walked at `index` (-1: not walking).
  JumpListState(entries: entries, walkIndex: index)

proc list*(jumps: JumpListState): lent seq[JumpPosition] =
  ## The jumps, oldest first.
  jumps.entries

proc index*(jumps: JumpListState): int =
  ## The entry the walk stands on, -1 when not walking.
  jumps.walkIndex

proc len*(jumps: JumpListState): int =
  jumps.entries.len

proc walked*(jumps: JumpListState): JumpPosition =
  ## The entry a step landed on.
  jumps.entries[jumps.walkIndex]

proc cleanupJumps*(jumps: var JumpListState) =
  ## Drop each jump with a newer one to the same line, as Vim's
  ## cleanup_jumplist, so going back and forth between two places does not
  ## fill the list. A dropped jump being walked hands the walk to the next one
  ## kept, as Vim does.
  var kept: seq[JumpPosition]
  var index = jumps.walkIndex
  for i, jump in jumps.entries:
    if i == jumps.walkIndex:
      index = kept.len
    var newer = false
    for j in i + 1 ..< jumps.entries.len:
      if jumps.entries[j].bufferId == jump.bufferId and
          jumps.entries[j].line == jump.line:
        newer = true
        break
    if not newer:
      kept.add jump
  jumps.entries = kept
  jumps.walkIndex =
    if jumps.walkIndex < 0:
      -1
    else:
      min(index, kept.high)

proc dropOldest(jumps: var JumpListState) =
  ## Keep the newest `MaxJumpListLen`, the walk on the same entry.
  let over = jumps.entries.len - MaxJumpListLen
  if over > 0:
    jumps.entries = jumps.entries[over .. ^1]
    if jumps.walkIndex >= 0:
      jumps.walkIndex = max(0, jumps.walkIndex - over)

proc addJump*(jumps: var JumpListState, pos: JumpPosition) =
  ## Add `pos`, where a jump started, as the newest jump and stop walking the
  ## list, as Vim's setpcmark: what Ctrl-o went past stays.
  jumps.entries.add pos
  jumps.cleanupJumps()
  jumps.walkIndex = -1
  jumps.dropOldest()

proc walkBack*(jumps: var JumpListState, current: JumpPosition, count = 1): JumpWalk =
  ## Ctrl-o: step `count` (1 or more) jumps older, as Vim's movemark. The
  ## first step adds `current`, so Ctrl-i comes back to it. A step past the
  ## oldest moves nothing, but once `current` is added it stays: on a full
  ## list that drops the oldest, and the walk stands on `current`.
  if jumps.entries.len == 0:
    return jwEmpty
  # Duplicates go before moving, not after the first step adds where it
  # starts, so it can still go back along the line.
  jumps.cleanupJumps()
  # Not walking, the walk stands past the newest, as Vim's.
  let start = if jumps.walkIndex < 0: jumps.entries.len else: jumps.walkIndex
  if start - count < 0:
    return jwAtOldest
  if jumps.walkIndex < 0:
    jumps.entries.add current
    jumps.walkIndex = jumps.entries.high
    jumps.dropOldest()
    # With the oldest gone, the step may now fall short of it.
    if jumps.walkIndex - count < 0:
      return jwAtOldest
  jumps.walkIndex -= count
  jwMoved

proc walkForward*(jumps: var JumpListState, count = 1): JumpWalk =
  ## Ctrl-i: step `count` (1 or more) jumps newer. A step past the newest
  ## moves nothing.
  jumps.cleanupJumps()
  if jumps.entries.len == 0 or jumps.walkIndex < 0:
    return jwNotWalking
  if jumps.walkIndex + count > jumps.entries.high:
    return jwAtNewest
  jumps.walkIndex += count
  jwMoved

iterator rows*(jumps: var JumpListState): JumpRow =
  ## The lines of `:jumps`, oldest first, as Vim's ex_jumps: duplicates
  ## cleaned up first, each numbered by its distance from the walk. Not
  ## walking, the walk stands past the newest.
  jumps.cleanupJumps()
  let at = if jumps.walkIndex < 0: jumps.entries.len else: jumps.walkIndex
  for i, jump in jumps.entries:
    yield (walked: i == at, distance: abs(at - i), jump: jump)

proc retargetJumps*(jumps: var JumpListState, src, dest: BufferId) =
  ## Point the jumps into `src` at `dest`, which took its place.
  for jump in jumps.entries.mitems:
    if jump.bufferId == src:
      jump.bufferId = dest
  # Both may now be jumps to one line of `dest`.
  jumps.cleanupJumps()

proc dropJumpsTo*(jumps: var JumpListState, gone: BufferId) =
  ## Forget the jumps into `gone`, which nothing here can show again, as
  ## Neovim's mark_forget_file on `:bwipe`. Losing the jump being walked ends
  ## the walk: the window is on neither neighbour, and any index would skip
  ## one of them.
  if not jumps.entries.anyIt(it.bufferId == gone):
    return
  var kept: seq[JumpPosition]
  var index = -1
  for i, jump in jumps.entries:
    if jump.bufferId == gone:
      continue
    if i == jumps.walkIndex:
      index = kept.len
    kept.add jump
  jumps.entries = kept
  jumps.walkIndex = index

proc clampJumps*(jumps: var JumpListState, bufferId: BufferId, clamp: JumpClamp) =
  ## Bring the jumps into `bufferId` back onto its text, as `clamp` does, once
  ## it shrank under them.
  for jump in jumps.entries.mitems:
    if jump.bufferId == bufferId:
      (jump.line, jump.column) = clamp(jump.line, jump.column)
  # Jumps past the end may now be on one line.
  jumps.cleanupJumps()

proc moveAcross*(jumps: var JumpListState, bufferId: BufferId, move: RowMove) =
  ## Move the jumps into `bufferId` with its text, as Vim's mark_adjust moves
  ## the jump list.
  for jump in jumps.entries.mitems:
    if jump.bufferId == bufferId:
      jump.line = jump.line.moved(move)
