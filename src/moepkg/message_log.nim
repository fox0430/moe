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

## Message log for editor messages displayed on the command line.
## These messages are stored for later viewing in the log viewer.

import std/tables

const MaxLspMessageLogLen* = 20000
  ## Cap on retained LSP log lines. Raw-JSON logging can append a full
  ## pretty-printed document per keystroke, so the log must be bounded or it
  ## grows without limit over a long session.

const MaxMessageLogLen* = 20000
  ## Cap on retained editor messages: a replay that runs itself can log one
  ## each round until a Ctrl-C stops it.

var messageLog {.threadvar.}: seq[string]
var lspMessageLog {.threadvar.}: seq[string]

proc trimLog(log: var seq[string], maxLen: int) =
  ## Drop the oldest half once the cap is exceeded. Halving (rather than
  ## trimming one line at a time) amortizes the cost to O(1) per add.
  if log.len > maxLen:
    log = log[^(maxLen div 2) .. ^1]

proc addMessageLog*(message: string) =
  ## Add a message to the log.
  messageLog.add(message)
  messageLog.trimLog(MaxMessageLogLen)

proc addMessageLog*(messages: seq[string]) =
  ## Add multiple messages to the log.
  for m in messages:
    messageLog.add(m)
  messageLog.trimLog(MaxMessageLogLen)

proc getMessageLog*(): seq[string] =
  ## Return all messages in the log.
  messageLog

proc clearMessageLog*() =
  ## Clear all messages from the log.
  messageLog = @[]

proc messageLogLen*(): int =
  ## Returns the number of messages in the log.
  messageLog.len

# LSP message log functions

proc addLspMessageLog*(message: string) =
  ## Add a message to the LSP log.
  lspMessageLog.add(message)
  lspMessageLog.trimLog(MaxLspMessageLogLen)

proc addLspMessageLog*(messages: seq[string]) =
  ## Add multiple messages to the LSP log.
  for m in messages:
    lspMessageLog.add(m)
  lspMessageLog.trimLog(MaxLspMessageLogLen)

var degradedStreaks {.threadvar.}: Table[string, string]
  ## Last logged message per key; suppresses repeats from timer-driven checks.

proc addLspMessageLogOnce*(key, message: string): bool {.discardable.} =
  ## Log unless the same message already stands for `key`. Returns whether it was added.
  if degradedStreaks.getOrDefault(key, "") == message:
    return false
  degradedStreaks[key] = message
  addLspMessageLog(message)
  true

proc addLspMessageLogForKey*(key, message: string): bool {.discardable.} =
  ## Log only the first message per key; use Once when a changed message is a new fact.
  if key in degradedStreaks:
    return false
  degradedStreaks[key] = message
  addLspMessageLog(message)
  true

proc clearLspMessageLogStreak*(key: string) =
  ## Forget `key` so its next message logs again.
  degradedStreaks.del(key)

proc getLspMessageLog*(): seq[string] =
  ## Return all messages in the LSP log.
  lspMessageLog

proc clearLspMessageLog*() =
  ## Clear the log and the dedup record with it.
  lspMessageLog = @[]
  degradedStreaks.clear()

proc lspMessageLogLen*(): int =
  ## Returns the number of messages in the LSP log.
  lspMessageLog.len
