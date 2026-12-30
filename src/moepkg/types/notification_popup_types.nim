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

## Lightweight type definitions for the notification popup.
##
## Split out from `notification_popup` so modules that only need its manager
## type (notably `types` and its importers) do not transitively pull in the
## popup rendering procs.

import std/monotimes

type
  NotificationLevel* = enum
    nlInfo
    nlWarning
    nlError

  NotificationLog* = enum
    ## The log that holds a notification in full, as the command that opens it
    nlgMessages = ":messages"
    nlgLsp = ":lsplog"

  NotificationItem* = object
    messages*: seq[string] ## One, or those of a report, in full
    level*: NotificationLevel
    log*: NotificationLog
    createdAt*: MonoTime
    lines*: seq[string] ## The rows for the size of the popups

  NotificationPopupPosition* = enum
    nppTopRight
    nppTopLeft
    nppBottomRight
    nppBottomLeft

  NotificationPopupManager* = ref object
    queue*: seq[NotificationItem]
    maxVisible*: int
    timeoutMs*: int
    position*: NotificationPopupPosition
    maxWidth*: int ## Of the whole popup
    minWidth*: int ## Of the whole popup; 0 for none
    maxRows*: int ## Rows of text a popup shows; 0 for what fits the screen
    reportRows*: int ## Rows of text a report is laid out in, within the screen
    showBorder*: bool
    generation*: int ## Advanced whenever `queue` changes
