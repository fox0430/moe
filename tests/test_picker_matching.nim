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

import std/[options, os, times, unittest]

import ../src/moepkg/types
import ../src/moepkg/picker/[session, matching]

proc sessionOf(keys: varargs[string]): PickerSession =
  result = PickerSession()
  for key in keys:
    result.items.add PickerEntry(
      key: key, target: PickerTarget(kind: ptkFile, path: key)
    )

# First, before any test starts the thread.
suite "picker matching: the thread":
  test "An empty query in the source's order makes no thread":
    let s = sessionOf("b", "a")
    s.advancePicker("", fuzzy = true)
    check s.matchedAll
    check not matchingStarted()

suite "picker matching: the pipe that wakes the main thread":
  test "Lists taken without a wait leave no bytes to pile up":
    let s = sessionOf("foo", "fob", "bar")
    discard pendingWakes()
    for i in 0 ..< 200:
      let query = if i mod 2 == 0: "fo" else: "o"
      s.askPicker(query, fuzzy = true)
      var waited = 0
      while matchingFor(s.matchState) and waited < 1000:
        sleep(1)
        inc waited
      sleep(1)
      # Taken as a frame takes a list made since: without waiting.
      s.advancePicker(query, fuzzy = true, budget = some(initDuration(nanoseconds = 1)))
    check pendingWakes() <= 2
    stopMatching(s.matchState)

suite "picker matching: a session that went":
  test "Its list is no other session's":
    block:
      let s = sessionOf("foo", "fob", "bar", "afo", "xfo")
      s.askPicker("fo", fuzzy = true)
      var waited = 0
      while waited < 1000:
        sleep(1)
        inc waited
        if not matchingFor(s.matchState):
          break
      sleep(5)
    # The list made for the session that went is not taken; its state may be
    # freed, and a new one made where it was.
    var states: seq[PickerMatchState]
    var taken = 0
    for _ in 0 ..< 1000:
      states.add PickerMatchState()
      if takeMade(states[^1]).isSome:
        inc taken
    check taken == 0
