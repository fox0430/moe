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

## Lightweight type definitions for editor persistence entries.
##
## Split out from `persist` so modules that only need these types (notably
## `types/editor_types` for the `Editor.persisted*` fields) do not
## transitively pull in the JSON / appdirs / file I/O of the full `persist`
## module. The save/load procs stay in `persist`.

import std/tables

import ../path_key

export path_key.FullName

type CursorPositionEntry* = object
  line*: int
  column*: int

type PersistedRecords*[T] = object
  ## Per-file records kept across sessions, keyed by full name. Saving merges
  ## `changes` into the file as it is then, so other sessions' entries survive.
  changes*: Table[FullName, T] ## This session's writes, merged on save.
  restored*: Table[FullName, T]
    ## The value each path was last opened with. A value equal to it is not a
    ## change, so it never overwrites a value another session saved since. A
    ## file shown without a change is saved with it when the file has no entry,
    ## so an entry another session removed comes back: the price of keeping
    ## every shown file in the record.
  unreadableReported*: bool
    ## Whether the user was told the file cannot be read. Saving skips such a
    ## file, so it is reported once rather than lost silently.
